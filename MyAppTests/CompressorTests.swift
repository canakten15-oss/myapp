import AVFoundation
import Photos
import XCTest
@testable import MyApp

/// Encoder + quality check on real video files (Fixtures/).
final class CompressorTests: XCTestCase {

    func fixture(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "mov"), "missing fixture \(name)")
    }

    func bytes(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// Copy of a fixture with iPhone-style QuickTime metadata (GPS, make, model, date).
    /// ffmpeg writes its tags where AVFoundation reads them as iTunes tags, so add them the Apple way.
    func iPhoneStyle(_ name: String) async throws -> URL {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-iphone-\(UUID().uuidString).mov")
        let session = try XCTUnwrap(AVAssetExportSession(asset: AVURLAsset(url: try fixture(name)),
                                                         presetName: AVAssetExportPresetPassthrough))
        func item(_ id: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let m = AVMutableMetadataItem()
            m.identifier = id
            m.value = value as NSString
            m.dataType = kCMMetadataBaseDataType_UTF8 as String
            return m
        }
        session.metadata = [
            item(.quickTimeMetadataLocationISO6709, "+53.5511+009.9937+010.000/"),
            item(.quickTimeMetadataMake, "Apple"),
            item(.quickTimeMetadataModel, "iPhone 16 Pro"),
            item(.quickTimeMetadataCreationDate, "2026-08-01T12:00:00+0200"),
        ]
        try await session.export(to: out, as: .mov)
        return out
    }

    func compress(_ name: String, _ quality: CompressionQuality,
                  file: StaticString = #filePath, line: UInt = #line) async throws -> (VideoCompressor.Result, AVURLAsset) {
        let src = name == "sdr_1080p" ? try await iPhoneStyle(name) : try fixture(name)
        let compressor = VideoCompressor()
        let outcome = try await compressor.compress(
            asset: AVURLAsset(url: src), originalBytes: bytes(src), quality: quality, progress: { _ in })
        guard case .compressed(let result) = outcome else {
            XCTFail("\(name) was skipped as already efficient", file: file, line: line)
            throw XCTSkip("no output")
        }
        print("[TEST] \(name) \(quality.label) rung=\(result.rung) \(result.bitrate / 1000) kbit/s "
              + "\(result.inputBytes) -> \(result.outputBytes) bytes "
              + "(\(100 - result.outputBytes * 100 / max(result.inputBytes, 1))% smaller) ssim=\(String(format: "%.4f", result.similarity))")
        return (result, AVURLAsset(url: result.url))
    }

    func testSDRBothLevels() async throws {
        for q in CompressionQuality.allCases {
            let (r, out) = try await compress("sdr_1080p", q)
            defer { try? FileManager.default.removeItem(at: r.url) }

            XCTAssertLessThan(r.outputBytes, r.inputBytes * 8 / 10, "not ≥20% smaller")
            XCTAssertGreaterThanOrEqual(r.similarity, q.minSSIM)

            let track = try await XCTUnwrapAsync(try await out.loadTracks(withMediaType: .video).first)
            let format = try await XCTUnwrapAsync(try await track.load(.formatDescriptions).first)
            XCTAssertEqual(CMFormatDescriptionGetMediaSubType(format), kCMVideoCodecType_HEVC, "not HEVC")

            let srcDur = try await AVURLAsset(url: fixture("sdr_1080p")).load(.duration).seconds
            let outDur = try await out.load(.duration).seconds
            XCTAssertEqual(outDur, srcDur, accuracy: 0.1, "duration changed")

            let audio = try await out.loadTracks(withMediaType: .audio)
            XCTAssertEqual(audio.count, 1, "audio track lost")

            let meta = try await out.load(.metadata)
            let ids = meta.compactMap { $0.identifier?.rawValue }
            XCTAssertTrue(ids.contains { $0.contains("location.ISO6709") }, "GPS lost. Metadata: \(ids)")
            XCTAssertTrue(ids.contains { $0.contains("quicktime.model") }, "camera model lost. Metadata: \(ids)")
        }
    }

    func testSizeRuleNeverKeepsABigCopy() async throws {
        let src = try fixture("sdr_1080p")
        let strict = VideoCompressor()
        strict.maxSizeRatio = 0.01   // impossible: copy can never be 99% smaller
        let outcome = try await strict.compress(asset: AVURLAsset(url: src), originalBytes: bytes(src),
                                                quality: .bestQuality, progress: { _ in })
        if case .compressed = outcome { XCTFail("kept a copy that broke the size rule") }
    }

    func testBestIsBetterThanMax() async throws {
        let (best, _) = try await compress("sdr_1080p", .bestQuality)
        let (maxS, _) = try await compress("sdr_1080p", .maxSavings)
        defer { try? FileManager.default.removeItem(at: best.url); try? FileManager.default.removeItem(at: maxS.url) }
        XCTAssertGreaterThan(best.outputBytes, maxS.outputBytes, "Best quality must spend more bits than Max savings")
        XCTAssertGreaterThanOrEqual(best.similarity, maxS.similarity - 0.001)
    }

    func testHDRStaysHDR() async throws {
        let srcTrack = try await XCTUnwrapAsync(
            try await AVURLAsset(url: fixture("hdr_hlg")).loadTracks(withMediaType: .video).first)
        let srcHDR = try await srcTrack.load(.mediaCharacteristics).contains(.containsHDRVideo)
        XCTAssertTrue(srcHDR, "fixture not detected as HDR - test setup problem")

        let (r, out) = try await compress("hdr_hlg", .bestQuality)
        defer { try? FileManager.default.removeItem(at: r.url) }
        let track = try await XCTUnwrapAsync(try await out.loadTracks(withMediaType: .video).first)
        let chars = try await track.load(.mediaCharacteristics)
        XCTAssertTrue(chars.contains(.containsHDRVideo), "HDR lost")
        let format = try await XCTUnwrapAsync(try await track.load(.formatDescriptions).first)
        let transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
        XCTAssertEqual(transfer, kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
    }

    func testPortraitOrientationKept() async throws {
        let srcTrack = try await XCTUnwrapAsync(
            try await AVURLAsset(url: fixture("portrait")).loadTracks(withMediaType: .video).first)
        let srcT = try await srcTrack.load(.preferredTransform)
        XCTAssertNotEqual(srcT, .identity, "fixture has no rotation - test setup problem")

        let (r, out) = try await compress("portrait", .bestQuality)
        defer { try? FileManager.default.removeItem(at: r.url) }
        let track = try await XCTUnwrapAsync(try await out.loadTracks(withMediaType: .video).first)
        let t = try await track.load(.preferredTransform)
        XCTAssertEqual(t, srcT, "orientation changed")
    }

    // MARK: quality check

    /// Constant-quality mode: either the encoder supports it (higher value → bigger file) or it says so cleanly.
    func testConstantQualityModeWorksOrFallsBack() async throws {
        let asset = AVURLAsset(url: try fixture("sdr_1080p"))
        let compressor = VideoCompressor()
        do {
            let low = try await compressor.encode(asset: asset, bitrate: 0, constantQuality: 0.35, progress: { _ in })
            let high = try await compressor.encode(asset: asset, bitrate: 0, constantQuality: 0.75, progress: { _ in })
            defer { try? FileManager.default.removeItem(at: low.url); try? FileManager.default.removeItem(at: high.url) }
            print("[TEST] CQ supported: q0.35 \(low.bytes) bytes, q0.75 \(high.bytes) bytes")
            XCTAssertGreaterThan(high.bytes, low.bytes, "a higher quality value should give a bigger file")
        } catch AppError.constantQualityUnsupported {
            print("[TEST] CQ not supported here (falls back to average bitrate)")
        }
    }

    /// Safety nets from the red-flare video (124 MB → 6 MB at 2 Mbit/s 4K, blocks, SSIM still 0.97).
    func testSafetyNets() {
        let k4_30 = VideoCompressor.minimumBitrate(width: 3840, height: 2160, fps: 30)
        let k4_60 = VideoCompressor.minimumBitrate(width: 3840, height: 2160, fps: 60)
        let hd30 = VideoCompressor.minimumBitrate(width: 1920, height: 1080, fps: 30)
        XCTAssert((7_000_000...8_000_000).contains(k4_30), "\(k4_30)")
        XCTAssert((10_500_000...12_000_000).contains(k4_60), "\(k4_60)")
        XCTAssert((1_700_000...2_100_000).contains(hd30), "\(hd30)")
        XCTAssertGreaterThan(k4_30, 2_000_000, "the red-flare copy (2 Mbit/s 4K30) must be below the floor")
        // red-flare CQ probes: 0.45 → 0.977, 0.33 → 0.974 at much lower bitrate: flat
        XCTAssertTrue(VideoCompressor.isFlat(higher: (9_000_000, 0.977), lower: (4_000_000, 0.974)))
        // normal: 0.45 → 0.972, 0.33 → 0.948: steep, not flat
        XCTAssertFalse(VideoCompressor.isFlat(higher: (9_000_000, 0.972), lower: (5_000_000, 0.948)))
        // small step down: not judged
        XCTAssertFalse(VideoCompressor.isFlat(higher: (9_000_000, 0.977), lower: (8_000_000, 0.976)))
    }

    func testQualityCheckScores() async throws {
        let src = AVURLAsset(url: try fixture("sdr_1080p"))
        let same = try await XCTUnwrapAsync(await QualityCheck.similarity(original: src, compressed: src))
        XCTAssertGreaterThan(same, 0.999, "identical video should score ~1")

        // A heavily degraded copy of a DETAILED clip must fail both thresholds
        // (flat synthetic patterns stay clean even at tiny bitrates)
        let detail = AVURLAsset(url: try fixture("detail"))
        let bad = try await degradedCopy(of: try fixture("detail"))
        defer { try? FileManager.default.removeItem(at: bad) }
        let score = try await XCTUnwrapAsync(await QualityCheck.similarity(original: detail, compressed: AVURLAsset(url: bad)))
        print("[TEST] degraded ssim=\(score)")
        XCTAssertLessThan(score, CompressionQuality.maxSavings.minSSIM, "quality check did not catch a bad copy")
    }

    /// Produces a visibly bad, blocky copy: same size, 0.06 Mbit/s (the synthetic pattern is mostly flat, so it needs to be extreme).
    func degradedCopy(of url: URL) async throws -> URL {
        try await VideoCompressor().encode(asset: AVURLAsset(url: url), bitrate: 60_000, progress: { _ in }).url
    }
}

/// XCTUnwrap for async contexts.
func XCTUnwrapAsync<T>(_ value: T?, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) async throws -> T {
    try XCTUnwrap(value, message, file: file, line: line)
}
