import Photos
import UniformTypeIdentifiers

/// Experimental, behind Settings → Photos. Only COUNTS photos by file type and estimates what a
/// conversion to HEIC could free. Nothing is changed, copied or deleted.
enum PhotoKind: String, CaseIterable, Codable, Identifiable {
    case heic, jpeg, png, raw, other
    var id: String { rawValue }

    var label: String {
        switch self {
        case .heic: return "HEIC"
        case .jpeg: return "JPEG"
        case .png: return String(localized: "PNG / screenshots")
        case .raw: return "RAW / ProRAW"
        case .other: return String(localized: "Other")
        }
    }

    /// Rough share a conversion to HEIC would save at no visible loss (estimate only).
    /// HEIC is already efficient: 0, we wouldn't touch it.
    var estimatedSavings: Double {
        switch self {
        case .heic: return 0
        case .jpeg: return 0.45
        case .png: return 0.70
        case .raw: return 0.90
        case .other: return 0
        }
    }

    static func from(uti: String) -> PhotoKind {
        guard let type = UTType(uti) else { return .other }
        if type.conforms(to: .heic) || type.conforms(to: .heif) { return .heic }
        if type.conforms(to: .jpeg) { return .jpeg }
        if type.conforms(to: .png) { return .png }
        if type.conforms(to: .rawImage) || uti == "com.adobe.raw-image" { return .raw }
        return .other
    }
}

struct PhotoStats: Codable, Equatable {
    struct Group: Codable, Equatable {
        var count = 0
        var bytes: Int64 = 0
    }
    var groups: [PhotoKind: Group] = [:]
    /// Edited and Portrait (depth) photos are counted but never offered.
    var skippedCount = 0
    var skippedBytes: Int64 = 0
    /// Live Photos: the still is counted under its type; the short video part is listed here (not touched).
    var liveCount = 0
    var liveVideoBytes: Int64 = 0
    var date = Date()

    var totalCount: Int { groups.values.reduce(0) { $0 + $1.count } + skippedCount }
    var totalBytes: Int64 { groups.values.reduce(0) { $0 + $1.bytes } + skippedBytes + liveVideoBytes }
    var potentialSavings: Int64 {
        groups.reduce(0) { $0 + Int64(Double($1.value.bytes) * $1.key.estimatedSavings) }
    }

    var reportLine: String {
        let parts = PhotoKind.allCases.compactMap { k -> String? in
            guard let g = groups[k], g.count > 0 else { return nil }
            return "\(k.label) \(g.count) / \(Format.bytes(g.bytes))"
        }
        return "Photos: " + parts.joined(separator: " · ")
            + " · Live video parts \(liveCount) / \(Format.bytes(liveVideoBytes))"
            + " · skipped (edited/portrait) \(skippedCount) / \(Format.bytes(skippedBytes))"
            + " · could free ≈ \(Format.bytes(potentialSavings))"
    }
}

enum PhotoScanner {
    /// Walks all photos once. Reads only file type and size (no image data, no iCloud download).
    static func scan(progress: @escaping (Double) -> Void) -> PhotoStats {
        let options = PHFetchOptions()
        options.includeAssetSourceTypes = [.typeUserLibrary]
        let assets = PHAsset.fetchAssets(with: .image, options: options)
        var stats = PhotoStats()
        let total = max(assets.count, 1)

        assets.enumerateObjects { asset, index, _ in
            let resources = PHAssetResource.assetResources(for: asset)
            guard let main = resources.first(where: { $0.type == .photo }) ?? resources.first else { return }
            func size(_ r: PHAssetResource) -> Int64 { ((r.value(forKey: "fileSize") as? NSNumber)?.int64Value) ?? 0 }
            // the picture itself (plus the RAW of a RAW+JPEG pair)
            let bytes = resources.filter { $0.type == .photo || $0.type == .alternatePhoto }.reduce(Int64(0)) { $0 + size($1) }
            let liveVideo = resources.filter { $0.type == .pairedVideo }.reduce(Int64(0)) { $0 + size($1) }
            let edited = resources.contains { $0.type == .fullSizePhoto || $0.type == .adjustmentData }
            let portrait = asset.mediaSubtypes.contains(.photoDepthEffect)

            if liveVideo > 0 {
                stats.liveCount += 1
                stats.liveVideoBytes += liveVideo
            }
            if edited || portrait {
                stats.skippedCount += 1
                stats.skippedBytes += bytes
            } else {
                // a RAW+JPEG pair counts as RAW (the RAW is where the space is)
                let kind = resources.contains { $0.type == .alternatePhoto } ? .raw : PhotoKind.from(uti: main.uniformTypeIdentifier)
                stats.groups[kind, default: .init()].count += 1
                stats.groups[kind, default: .init()].bytes += bytes
            }
            if index % 200 == 0 { progress(Double(index) / Double(total)) }
        }
        stats.date = Date()
        return stats
    }
}
