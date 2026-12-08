import AVFoundation
#if canImport(Cinematic)
import Cinematic   // device SDK only, not in the simulator
#endif
import CoreMedia
import Photos

/// The special kinds of iPhone video (v0.11). Each one keeps something a plain re-encode would lose,
/// so each has its own rule and its own check before a copy is accepted.
struct VideoVariant: OptionSet, Hashable {
    let rawValue: Int
    /// Slow motion (120/240 fps). Every frame must survive, or the slow part stutters.
    static let slowMo = VideoVariant(rawValue: 1 << 0)
    /// Cinematic mode: depth (disparity) track + focus decisions must be carried over untouched.
    static let cinematic = VideoVariant(rawValue: 1 << 1)
    /// Spatial video (MV-HEVC, two eyes). Both views must be encoded, or it becomes flat 2D.
    static let spatial = VideoVariant(rawValue: 1 << 2)
    /// ProRes: huge source bitrate; the target is measured against what HEVC needs, not the source.
    static let proRes = VideoVariant(rawValue: 1 << 3)
    /// Dolby Vision / HLG / PQ (already handled since v0.4; listed for the report).
    static let hdr = VideoVariant(rawValue: 1 << 4)

    var labels: [String] {
        var out: [String] = []
        if contains(.slowMo) { out.append("Slo-mo") }
        if contains(.cinematic) { out.append("Cinematic") }
        if contains(.spatial) { out.append("Spatial") }
        if contains(.proRes) { out.append("ProRes") }
        if contains(.hdr) { out.append("HDR") }
        return out
    }

    /// Short badge for tiles, nil for ordinary videos.
    var badge: String? {
        if contains(.spatial) { return "3D" }
        if contains(.cinematic) { return "CINEMATIC" }
        if contains(.slowMo) { return "SLO-MO" }
        if contains(.proRes) { return "PRORES" }
        return nil
    }
}

enum VideoVariants {

    // MARK: settings (Settings → Videos). All on by default; every one has its own check.

    static var slowMoEnabled: Bool { UserDefaults.standard.object(forKey: "variantSlowMo") as? Bool ?? true }
    static var cinematicEnabled: Bool { UserDefaults.standard.object(forKey: "variantCinematic") as? Bool ?? true }
    static var spatialEnabled: Bool { UserDefaults.standard.object(forKey: "variantSpatial") as? Bool ?? true }

    // MARK: from the library record (cheap, no file access)

    static func fromAsset(_ asset: PHAsset) -> VideoVariant {
        var v: VideoVariant = []
        if asset.mediaSubtypes.contains(.videoHighFrameRate) { v.insert(.slowMo) }
        if asset.mediaSubtypes.contains(.videoCinematic) { v.insert(.cinematic) }
        if #available(iOS 18.0, *), asset.mediaSubtypes.contains(.spatialMedia) { v.insert(.spatial) }
        return v
    }

    /// Whether the scan may offer this video at all.
    static func isAllowed(_ v: VideoVariant) -> Bool {
        if v.contains(.slowMo) && !slowMoEnabled { return false }
        if v.contains(.cinematic) && !cinematicEnabled { return false }
        if v.contains(.spatial) && !spatialEnabled { return false }
        return true
    }

    // MARK: from the file

    /// The picture track. Cinematic files carry a second video-like track (depth), so "the first video
    /// track" is not safe: take the enabled one with the most pixels.
    static func mainVideoTrack(_ asset: AVAsset) async throws -> AVAssetTrack? {
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard tracks.count > 1 else { return tracks.first }
        var best: (AVAssetTrack, Double)?
        for t in tracks {
            let (enabled, size) = try await t.load(.isEnabled, .naturalSize)
            let area = Double(abs(size.width * size.height)) * (enabled ? 1 : 0.001)
            if best == nil || area > best!.1 { best = (t, area) }
        }
        return best?.0
    }

    enum Unsupported: LocalizedError {
        case log, proResRaw, spatialNeedsNewerIOS, variantOff(String)
        var errorDescription: String? {
            switch self {
            case .log: return String(localized: "Log video (for colour grading) is kept as it is")
            case .proResRaw: return String(localized: "ProRes RAW is kept as it is")
            case .spatialNeedsNewerIOS: return String(localized: "Spatial video needs iOS 18")
            case .variantOff(let name): return String(localized: "\(name) is switched off in Settings")
            }
        }
    }

    /// Reads codec, transfer function and track layout. Throws for footage we must not touch.
    static func inspect(_ asset: AVAsset, track: AVAssetTrack) async throws -> VideoVariant {
        var v: VideoVariant = []
        let (characteristics, formats) = try await track.load(.mediaCharacteristics, .formatDescriptions)
        let fd = formats.first
        let codec = fd.map { CMFormatDescriptionGetMediaSubType($0) } ?? 0

        if Self.proResRawCodecs.contains(codec) { throw Unsupported.proResRaw }
        if Self.proResCodecs.contains(codec) { v.insert(.proRes) }

        let transfer = fd.flatMap {
            CMFormatDescriptionGetExtension($0, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
        }
        // Apple Log: tagging it as Rec.709 or HLG would change every colour. Leave it alone.
        if let transfer, transfer.localizedCaseInsensitiveContains("log") { throw Unsupported.log }

        if characteristics.contains(.containsHDRVideo) { v.insert(.hdr) }
        if characteristics.contains(.containsStereoMultiviewVideo) { v.insert(.spatial) }

        if let mfd = try? await track.load(.minFrameDuration), mfd.isValid, mfd.seconds > 0, 1 / mfd.seconds >= 100 {
            v.insert(.slowMo)
        }
        if await isCinematic(asset) { v.insert(.cinematic) }
        return v
    }

    /// Apple's own test for a Cinematic file (depth track + focus decisions). The simulator has no Cinematic framework.
    static func isCinematic(_ asset: AVAsset) async -> Bool {
        #if canImport(Cinematic)
        return await CNAssetInfo.checkIfCinematic(asset: asset)
        #else
        return false
        #endif
    }

    /// 'apcn' 'apch' 'apcs' 'apco' 'ap4h' 'ap4x'
    static let proResCodecs: Set<FourCharCode> = [0x6170_636E, 0x6170_6368, 0x6170_6373, 0x6170_636F, 0x6170_3468, 0x6170_3478]
    /// 'aprn' 'aprh' (ProRes RAW / RAW HQ): AVAssetReader can't decode them into normal frames.
    static let proResRawCodecs: Set<FourCharCode> = [0x6170_726E, 0x6170_7268]

    /// ProRes (and other intermediate codecs) spend 5–15× what HEVC needs. Bitrate ratios are taken
    /// from this reference instead of the source, else "25 % of ProRes" would still be 175 Mbit/s for 4K30.
    /// 0.2 bits per pixel per frame ≈ a normal iPhone HEVC recording (4K30 ≈ 50 Mbit/s).
    static func referenceBitrate(source: Double, width: Double, height: Double, fps: Double, variant: VideoVariant) -> Double {
        let pps = abs(width * height) * (fps > 0 ? fps : 30)
        let typical = pps * 0.2
        if variant.contains(.proRes) || (pps > 0 && source / pps > 0.6) { return min(source, typical) }
        return source
    }

    // MARK: checks on the finished copy, before it is saved

    /// nil = fine, else the reason the copy is thrown away.
    static func checkCopy(original: AVAsset, copy: AVAsset, variant: VideoVariant) async -> String? {
        guard let ct = try? await mainVideoTrack(copy) else { return "copy has no picture" }
        if variant.contains(.spatial) {
            let c = (try? await ct.load(.mediaCharacteristics)) ?? []
            if !c.contains(.containsStereoMultiviewVideo) { return "copy lost the second eye (3D)" }
        }
        if variant.contains(.slowMo),
           let ot = try? await mainVideoTrack(original),
           let a = try? await ot.load(.minFrameDuration), let b = try? await ct.load(.minFrameDuration),
           a.isValid, b.isValid, a.seconds > 0, b.seconds > 0,
           (1 / b.seconds) < (1 / a.seconds) * 0.9 {
            return String(format: "copy has %.0f fps instead of %.0f", 1 / b.seconds, 1 / a.seconds)
        }
        if variant.contains(.cinematic) {
            if !(await isCinematic(copy)) { return "copy lost the Cinematic depth" }
        }
        return nil
    }

    /// After saving: did Photos recognise the copy as the same kind? nil = yes.
    static func lostInLibrary(copyID: String, variant: VideoVariant) -> String? {
        guard let copy = PHAsset.fetchAssets(withLocalIdentifiers: [copyID], options: nil).firstObject else { return nil }
        if variant.contains(.slowMo) && !copy.mediaSubtypes.contains(.videoHighFrameRate) {
            return String(localized: "Photos doesn't show the copy as slo-mo")
        }
        if variant.contains(.cinematic) && !copy.mediaSubtypes.contains(.videoCinematic) {
            return String(localized: "Photos doesn't show the copy as Cinematic")
        }
        if #available(iOS 18.0, *), variant.contains(.spatial), !copy.mediaSubtypes.contains(.spatialMedia) {
            return String(localized: "Photos doesn't show the copy as spatial")
        }
        return nil
    }
}
