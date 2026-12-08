import AVFoundation
import Photos

/// Live Photos (v0.11, Photos lab): the still stays byte-for-byte the same, only the ~3 s video part is
/// re-encoded with the normal video pipeline (Best quality check). The video's timed metadata
/// ("still image time") and content identifier are carried over, so Photos pairs the two again.
enum LivePhotoShrinker {

    enum Outcome {
        case shrunk(copyID: String, inputBytes: Int64, outputBytes: Int64, score: Double, lostLive: Bool)
        case rejected(String)
    }

    static func shrink(_ asset: PHAsset) async throws -> Outcome {
        let resources = PHAssetResource.assetResources(for: asset)
        guard let photo = resources.first(where: { $0.type == .photo }),
              let video = resources.first(where: { $0.type == .pairedVideo }) else { return .rejected("not a Live Photo") }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("live-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let photoURL = dir.appendingPathComponent(photo.originalFilename)
        let videoURL = dir.appendingPathComponent("in-" + video.originalFilename)

        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        try await PHAssetResourceManager.default().writeData(for: photo, toFile: photoURL, options: options)
        try await PHAssetResourceManager.default().writeData(for: video, toFile: videoURL, options: options)
        let photoBytes = fileSize(photoURL)
        let videoBytes = fileSize(videoURL)

        let compressor = VideoCompressor()
        let outcome: VideoCompressor.Outcome
        do {
            outcome = try await compressor.compress(asset: AVURLAsset(url: videoURL), originalBytes: videoBytes,
                                                    quality: .bestQuality) { _ in }
        } catch AppError.qualityTooLow(_) {
            return .rejected("video would lose visible quality")
        } catch let reason as VideoVariants.Unsupported {
            return .rejected(reason.localizedDescription)
        }
        guard case .compressed(let result) = outcome else { return .rejected("video part already small") }
        // without its timed metadata the copy would be a plain photo plus a stray video
        if result.droppedExtraTracks > 0 {
            try? FileManager.default.removeItem(at: result.url)
            return .rejected("Live Photo timing could not be kept")
        }
        let copyID: String
        do {
            copyID = try await PhotoLibraryService.saveLivePhoto(photoURL: photoURL, videoURL: result.url, basedOn: asset)
        } catch {
            try? FileManager.default.removeItem(at: result.url)
            throw error
        }
        let copy = PHAsset.fetchAssets(withLocalIdentifiers: [copyID], options: nil).firstObject
        let lostLive = copy.map { !$0.mediaSubtypes.contains(.photoLive) } ?? true
        return .shrunk(copyID: copyID, inputBytes: photoBytes + videoBytes,
                       outputBytes: photoBytes + result.outputBytes, score: result.similarity, lostLive: lostLive)
    }

    private static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }
}
