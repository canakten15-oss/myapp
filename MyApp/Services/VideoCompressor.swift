import AVFoundation
import CoreMedia
import VideoToolbox

/// Re-encodes a video to HEVC on the device's hardware encoder.
/// Keeps HDR (HLG/PQ, 10-bit), orientation, frame timing, metadata (date, GPS, camera)
/// and stereo/AAC audio. Unsupported audio tracks (e.g. spatial audio) are dropped.
final class VideoCompressor {

    struct Result {
        let url: URL
        let inputBytes: Int64
        let outputBytes: Int64
        let droppedAudioTracks: Int
        /// 0 = first rung of the ladder, 1 = retried at a higher bitrate
        let rung: Int
        let bitrate: Int
        let similarity: Double
        let isHDR: Bool
        /// Set when encoded in constant-quality mode.
        var constantQuality: Double? = nil
        /// Slo-mo, Cinematic, spatial, ProRes, HDR (v0.11).
        var variant: VideoVariant = []
        /// Extra tracks (timed metadata, depth) that could not be carried over.
        var droppedExtraTracks = 0
    }

    enum Outcome {
        case compressed(Result)
        case alreadyEfficient
    }

    /// Progress events for the UI. Fractions are 0...1 within that step.
    enum Event {
        case probing(Double)
        case encoding(rung: Int, Double)
        case finishing
        case checking
    }

    /// Only accept the result if it is at most this fraction of the original size.
    var maxSizeRatio = 0.8
    /// Discard copies below the quality threshold (off only for benchmarks that inspect every result).
    var enforceQualityCheck = true
    /// Test a short piece first to skip rungs (or the whole video) that can't pass.
    var useProbe = true
    /// Encode SDR in 10-bit too (Main10): less banding in skies and walls at the same size.
    var tenBit = true
    /// Seconds between keyframes. Keyframes are the most expensive frames; 4 s instead of 2 s saves ~5–10%.
    /// Reject a copy that is missing frames (counts frames and gaps; reads timestamps only).
    var checkFrames = true
    var keyframeInterval = 4.0

    /// Every attempt of the last compress() call, for the test report ("probe r1 0.981", "r1 0.968 ✗" …).
    private(set) var attempts: [String] = []
    /// Source facts of the last compress() call, for the test report.
    private(set) var sourceInfo = ""

    /// Sources below this many bits per pixel per frame are already efficient (e.g. messenger videos).
    static let efficientSourceBPP = 0.05
    static let probeSeconds = 3.0

    /// Bitrate ladder: try the smallest rung first; if the quality check fails,
    /// retry one rung up; if every rung fails, the original is kept.
    /// With useProbe, a 3-second piece from the middle is tested first, so rungs that
    /// can't pass are skipped without encoding the whole video.
    func compress(
        asset: AVAsset,
        originalBytes: Int64,
        quality: CompressionQuality,
        progress: @escaping (Event) -> Void
    ) async throws -> Outcome {
        attempts = []
        guard let track = try await VideoVariants.mainVideoTrack(asset) else { throw AppError.noVideoTrack }
        let (size, fps) = try await track.load(.naturalSize, .nominalFrameRate)
        let dataRate = try await track.load(.estimatedDataRate)
        let duration = try await asset.load(.duration)
        let pixelsPerSecond = abs(size.width * size.height) * Double(fps > 0 ? fps : 30)
        let realSource = Double(dataRate)

        // ---- what kind of video (v0.11): slo-mo, Cinematic, spatial, ProRes. Throws for Log / ProRes RAW.
        variant = try await VideoVariants.inspect(asset, track: track)
        if variant.contains(.spatial) {
            guard #available(iOS 18.0, *) else { throw VideoVariants.Unsupported.spatialNeedsNewerIOS }
            guard VideoVariants.spatialEnabled else { throw VideoVariants.Unsupported.variantOff("Spatial video") }
        }
        if variant.contains(.cinematic) && !VideoVariants.cinematicEnabled {
            throw VideoVariants.Unsupported.variantOff("Cinematic")
        }
        if variant.contains(.slowMo) && !VideoVariants.slowMoEnabled {
            throw VideoVariants.Unsupported.variantOff("Slo-mo")
        }
        // ratios are taken from what HEVC needs, not from a ProRes source
        let source = VideoVariants.referenceBitrate(source: realSource, width: size.width, height: size.height,
                                                    fps: Double(fps), variant: variant)
        sourceInfo = String(format: "%.0f fps · %.0f Mbit/s", fps, realSource / 1_000_000)
            + (source < realSource ? String(format: " (aims from %.0f)", source / 1_000_000) : "")
            + (variant.labels.isEmpty ? "" : " · " + variant.labels.joined(separator: "+"))
        minBitrate = Self.minimumBitrate(width: size.width, height: size.height, fps: Double(fps))
        // two eyes = roughly 1.5× the data of one (MV-HEVC codes the second view as a difference)
        if variant.contains(.spatial) { minBitrate = minBitrate * 3 / 2 }

        if realSource > 0 && realSource / pixelsPerSecond < Self.efficientSourceBPP { return .alreadyEfficient }
        encodedRungs = 0

        // ---- aim at the target: search the lowest bitrate that reaches the threshold on 3-second pieces
        let probing = useProbe && enforceQualityCheck && source > 0 && duration.seconds > Self.probeSeconds * 3

        // ---- experimental: constant quality instead of an average bitrate (Settings switch)
        if useConstantQuality && probing {
            do {
                if let outcome = try await compressConstantQuality(asset: asset, duration: duration, source: source,
                                                                   originalBytes: originalBytes, quality: quality,
                                                                   progress: progress) {
                    return outcome
                }
            } catch AppError.constantQualityUnsupported {
                attempts.append("CQ not supported on this device, using average bitrate")
            }
        }

        if probing, let found = try await searchBitrate(asset: asset, duration: duration, source: source,
                                                          quality: quality, progress: progress) {
            switch found {
            case .none(let best):
                throw AppError.qualityTooLow(best)
            case .bitrate(let b):
                // full video at the found bitrate; if the whole video is a bit harder than the piece, one step up
                for (i, bitrate) in [b, min(Int(Double(b) * 1.3), Int(source * quality.searchCeiling))].enumerated() {
                    if i == 1 && bitrate <= b { break }
                    switch try await fullAttempt(asset: asset, bitrate: bitrate, rung: i,
                                                 originalBytes: originalBytes, quality: quality, progress: progress) {
                    case .done(let outcome): return outcome
                    case .tooLow(let score): lastFullScore = score
                    }
                }
                throw AppError.qualityTooLow(lastFullScore)
            }
        }

        // ---- short videos (or no probe possible): fixed ladder
        let bitrates: [Int] = source > 0
            ? quality.bitrateRatios.map { max(Int(source * $0), min(minBitrate, Int(source * 0.8))) }
            : quality.fallbackBPP.map { Int(pixelsPerSecond * $0) }
        var lastScore = 0.0
        for (rung, bitrate) in bitrates.enumerated() {
            switch try await fullAttempt(asset: asset, bitrate: bitrate, rung: rung,
                                         originalBytes: originalBytes, quality: quality, progress: progress) {
            case .done(let outcome): return outcome
            case .tooLow(let score): lastScore = score
            }
        }
        throw AppError.qualityTooLow(lastScore)
    }

    /// Lab: copy spatial audio (APAC) untouched instead of dropping it. If the writer fails with it,
    /// the encode is redone once without it (see fullAttempt).
    var keepSpecialAudio = false
    private(set) var lastKeptSpecialAudio = 0

    /// Experimental: search a constant-quality value instead of an average bitrate.
    var useConstantQuality = false

    /// Constant quality: binary search of the encoder's quality value (0…1) on 3-second pieces for the
    /// lowest value that still passes, then the whole video at it (one step up if the whole is harder).
    /// nil = couldn't measure; falls back to the bitrate search.
    private func compressConstantQuality(asset: AVAsset, duration: CMTime, source: Double, originalBytes: Int64,
                                         quality: CompressionQuality,
                                         progress: @escaping (Event) -> Void) async throws -> Outcome? {
        let target = quality.minSSIM + 0.003
        var lo = 0.20, hi = 0.95
        var q = quality.cqStart
        var lowestPass: Double?
        var lowestPassMeasure: (bitrate: Int, score: Double)?
        var bestFail = 0.0
        var floorHit = false
        for _ in 0..<5 {
            guard let m = try await probeMeasured(asset: asset, duration: duration, bitrate: 0, constantQuality: q,
                                                  progress: { progress(.probing($0)) }) else { break }
            let s = m.score
            let belowFloor = m.bitrate < minBitrate
            let ok = s >= target && !belowFloor
            attempts.append(String(format: "probe CQ %.2f %.3f ≈%d Mbit/s%@", q, s, m.bitrate / 1_000_000,
                                   belowFloor ? " ✗ floor" : (ok ? "" : " ✗")))
            if ok, let higher = lowestPassMeasure, Self.isFlat(higher: higher, lower: m) {
                attempts.append("flat: score blind, staying at CQ \(String(format: "%.2f", lowestPass ?? q))")
                break
            }
            if belowFloor { floorHit = true }
            if ok { lowestPass = q; lowestPassMeasure = m; hi = q } else { lo = q; if !belowFloor { bestFail = max(bestFail, s) } }
            if hi - lo < 0.04 { break }
            q = lowestPass == nil && hi >= 0.95 ? min(q + 0.15, 0.95) : (lo + hi) / 2
            if lowestPass == nil && q <= lo { break }
        }
        guard let found = lowestPass else {
            // only the floor stopped it: the normal bitrate search (which starts at the floor) takes over
            if floorHit { attempts.append("CQ hit the floor, using bitrate search"); return nil }
            if bestFail > 0 { throw AppError.qualityTooLow(bestFail) }
            return nil
        }
        var lastScore = 0.0
        for (i, value) in [found, min(found + 0.06, 0.95)].enumerated() {
            if i == 1 && value <= found { break }
            switch try await fullAttempt(asset: asset, bitrate: 0, constantQuality: value, rung: i,
                                         originalBytes: originalBytes, quality: quality, progress: progress) {
            case .done(let outcome): return outcome
            case .tooLow(let score): lastScore = score
            }
        }
        if lastScore < 0 { attempts.append("CQ below the floor, using bitrate search"); return nil }
        throw AppError.qualityTooLow(lastScore)
    }

    private var encodedRungs = 0
    private var lastFullScore = 0.0
    /// Kind of the video in the current compress() call.
    private(set) var variant: VideoVariant = []

    private enum Attempt { case done(Outcome), tooLow(Double) }
    private enum Search { case bitrate(Int), none(Double) }

    /// Probes 3-second pieces and homes in on the lowest bitrate whose piece still reaches the threshold
    /// (plus a small margin): goes down while a piece passes easily, up while it fails, and interpolates
    /// (log bitrate vs. score) once it has one of each. At most 4 pieces. nil = couldn't measure.
    private func searchBitrate(asset: AVAsset, duration: CMTime, source: Double, quality: CompressionQuality,
                               progress: @escaping (Event) -> Void) async throws -> Search? {
        let target = quality.minSSIM + 0.003
        let floor = max(Int(source * quality.searchFloor), minBitrate)
        let ceiling = max(Int(source * quality.searchCeiling), floor)
        var passes: [(b: Int, s: Double)] = []
        var fails: [(b: Int, s: Double)] = []
        var b = max(Int(source * quality.searchStart), floor)

        for _ in 0..<4 {
            guard let s = try await probe(asset: asset, duration: duration, bitrate: b,
                                          progress: { progress(.probing($0)) }) else {
                // a piece couldn't be measured: use what we have, else fall back to the fixed ladder
                if let p = passes.min(by: { $0.b < $1.b }) { return .bitrate(p.b) }
                return nil
            }
            let ok = s >= target
            attempts.append(String(format: "probe %.0f%% %.3f%@", Double(b) / source * 100, s, ok ? "" : " ✗"))
            if ok { passes.append((b, s)) } else { fails.append((b, s)) }

            // flat-curve brake: a much cheaper piece that scores the same → the score is blind here
            if ok, let higher = passes.filter({ $0.b > b }).min(by: { $0.b < $1.b }),
               Self.isFlat(higher: (higher.b, higher.s), lower: (b, s)) {
                passes.removeAll { $0.b == b }
                attempts.append("flat: score blind, staying at \(higher.b / 1_000_000) Mbit/s")
                break
            }
            let lowestPass = passes.min { $0.b < $1.b }
            let highestFail = fails.filter { f in lowestPass.map { f.b < $0.b } ?? true }.max { $0.b < $1.b }
            var next: Int
            if let p = lowestPass, let f = highestFail {
                // between a fail and a pass: interpolate, with 5 % headroom
                let t = (target - f.s) / max(p.s - f.s, 0.0001)
                let lb = log(Double(f.b)) + min(max(t, 0), 1) * (log(Double(p.b)) - log(Double(f.b)))
                next = Int(exp(lb) * 1.05)
                if next >= Int(Double(p.b) * 0.93) || next <= f.b { break }   // not worth another piece
            } else if let p = lowestPass {
                // passes easily: go lower
                if p.s < target + 0.006 || p.b <= floor { break }
                next = max(Int(Double(p.b) * 0.72), floor)
            } else if let f = highestFail {
                // fails: go higher, faster when far off
                if f.b >= ceiling { break }
                next = min(Int(Double(f.b) * (target - f.s > 0.03 ? 1.8 : 1.4)), ceiling)
            } else { break }
            b = next
        }
        if let p = passes.min(by: { $0.b < $1.b }) { return .bitrate(p.b) }
        return .none(fails.map(\.s).max() ?? 0)
    }

    /// Encodes the whole video at one bitrate and checks size, quality and frames.
    private func fullAttempt(asset: AVAsset, bitrate: Int, constantQuality: Double? = nil, rung: Int,
                             originalBytes: Int64, quality: CompressionQuality,
                             progress: @escaping (Event) -> Void) async throws -> Attempt {
        let index = encodedRungs
        let label = constantQuality.map { String(format: "CQ %.2f", $0) } ?? "@ \(bitrate / 1_000_000) Mbit/s"
        var encoded: Encoded
        do {
            encoded = try await encode(asset: asset, bitrate: bitrate, constantQuality: constantQuality, progress: {
                progress(.encoding(rung: index, $0))
            })
            if keepSpecialAudio && lastKeptSpecialAudio > 0 { attempts.append("spatial audio kept") }
            if lastExtraTracks > 0 { attempts.append("\(lastExtraTracks) extra track(s) kept") }
        } catch where (keepSpecialAudio && lastKeptSpecialAudio > 0) || (keepExtraTracks && lastExtraTracks > 0) {
            // the writer didn't take spatial audio or an extra track: same encode again, without them
            let extras = keepExtraTracks ? lastExtraTracks : 0
            attempts.append("writer failed with spatial audio / extra tracks (\(error.localizedDescription)), redone without")
            let (audio, extra) = (keepSpecialAudio, keepExtraTracks)
            keepSpecialAudio = false
            keepExtraTracks = false
            defer { keepSpecialAudio = audio; keepExtraTracks = extra }
            encoded = try await encode(asset: asset, bitrate: bitrate, constantQuality: constantQuality, progress: {
                progress(.encoding(rung: index, $0))
            })
            encoded.droppedExtras += extras
        }
        encodedRungs += 1
        progress(.finishing)

        if originalBytes > 0 && Double(encoded.bytes) > Double(originalBytes) * maxSizeRatio {
            try? FileManager.default.removeItem(at: encoded.url)
            attempts.append("full \(label) not smaller")
            return .done(.alreadyEfficient)
        }

        progress(.checking)
        let score = await QualityCheck.similarity(original: asset, compressed: AVURLAsset(url: encoded.url))
        let pass = !enforceQualityCheck || score == nil || score! >= quality.minSSIM
        attempts.append(String(format: "full %@ %.3f%@", label, score ?? -1, pass ? "" : " ✗"))
        guard pass else {
            try? FileManager.default.removeItem(at: encoded.url)
            return .tooLow(score ?? 0)
        }

        // ---- every frame there? Count frames and gaps in original, encoder input and copy.
        if checkFrames, let out = await FrameCheck.stats(AVURLAsset(url: encoded.url)) {
            let src = await FrameCheck.stats(asset)
            attempts.append("frames \(src?.summary ?? "?") → in \(encoded.framesIn) → \(out.summary)")
            let lostInWriting = encoded.framesIn - out.frames
            let newHoles = src.map { out.holes - $0.holes } ?? 0
            let lost = max(lostInWriting, newHoles, 0)
            if lost > 0 {
                try? FileManager.default.removeItem(at: encoded.url)
                throw AppError.framesLost(lost)
            }
        }
        // ---- slo-mo keeps its frame rate, spatial keeps both eyes, Cinematic keeps its depth (v0.11)
        if let reason = await VideoVariants.checkCopy(original: asset, copy: AVURLAsset(url: encoded.url), variant: variant) {
            try? FileManager.default.removeItem(at: encoded.url)
            attempts.append("variant check: \(reason)")
            throw AppError.verifyFailed(String(localized: "Original kept: \(reason)"))
        }
        if encoded.droppedExtras > 0 { attempts.append("\(encoded.droppedExtras) extra track(s) not carried over") }

        // ---- Dolby Vision level, for the report (a level below the frame rate can make players stutter)
        let dvIn = await Self.dolbyVision(asset)
        let dvOut = await Self.dolbyVision(AVURLAsset(url: encoded.url))
        if dvIn != nil || dvOut != nil { attempts.append("DV \(dvIn ?? "–") → \(dvOut ?? "–")") }

        let seconds = (try? await asset.load(.duration).seconds) ?? 0
        let realBitrate = seconds > 0 ? Int(Double(encoded.bytes) * 8 / seconds) : bitrate
        if constantQuality != nil && realBitrate < minBitrate {
            try? FileManager.default.removeItem(at: encoded.url)
            attempts.append("full \(label) ≈\(realBitrate / 1_000_000) Mbit/s below floor \(minBitrate / 1_000_000)")
            return .tooLow(-1)   // -1 = below the floor, not a quality fail
        }
        return .done(.compressed(Result(url: encoded.url, inputBytes: originalBytes, outputBytes: encoded.bytes,
                                        droppedAudioTracks: encoded.droppedAudio, rung: rung,
                                        bitrate: constantQuality == nil ? bitrate : realBitrate,
                                        similarity: score ?? 1, isHDR: encoded.isHDR,
                                        constantQuality: constantQuality, variant: variant,
                                        droppedExtraTracks: encoded.droppedExtras)))
    }

    /// "p8 L9" from the Dolby Vision configuration record, or nil if not Dolby Vision.
    static func dolbyVision(_ asset: AVAsset) async -> String? {
        guard let track = try? await VideoVariants.mainVideoTrack(asset),
              let fd = try? await track.load(.formatDescriptions).first,
              let atoms = CMFormatDescriptionGetExtension(
                fd, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any]
        else { return nil }
        guard let data = (atoms["dvvC"] ?? atoms["dvcC"]) as? Data, data.count >= 4 else { return nil }
        let b2 = data[data.startIndex + 2], b3 = data[data.startIndex + 3]
        let profile = Int(b2 >> 1)
        let level = Int((b2 & 1) << 5) | Int(b3 >> 3)
        return "p\(profile) L\(level)"
    }

    /// Encodes 3 s from the middle (video only) and returns its similarity, or nil if it couldn't be measured.
    private func probe(asset: AVAsset, duration: CMTime, bitrate: Int, constantQuality: Double? = nil,
                       progress: @escaping (Double) -> Void) async throws -> Double? {
        try await probeMeasured(asset: asset, duration: duration, bitrate: bitrate, constantQuality: constantQuality,
                                progress: progress)?.score
    }

    /// Probe piece: score plus the bitrate the piece really came out at.
    private func probeMeasured(asset: AVAsset, duration: CMTime, bitrate: Int, constantQuality: Double? = nil,
                               progress: @escaping (Double) -> Void) async throws -> (score: Double, bitrate: Int)? {
        let start = CMTime(seconds: max(0, duration.seconds / 2 - Self.probeSeconds / 2), preferredTimescale: 600)
        let range = CMTimeRange(start: start, duration: CMTime(seconds: Self.probeSeconds, preferredTimescale: 600))
        let piece = try await encode(asset: asset, bitrate: bitrate, constantQuality: constantQuality,
                                     timeRange: range, includeAudio: false, progress: progress)
        defer { try? FileManager.default.removeItem(at: piece.url) }
        guard let score = await QualityCheck.similarity(original: asset, compressed: AVURLAsset(url: piece.url),
                                                        originalOffset: start) else { return nil }
        return (score, Int(Double(piece.bytes) * 8 / Self.probeSeconds))
    }

    // MARK: safety nets (v0.10)
    // Found on a real iPhone 7 video: 124 MB → 6 MB at ~2 Mbit/s 4K, SSIM still 0.97, but blocks in smoke at 1:1.
    // SSIM goes blind on dark, smooth, noisy footage. Two nets that don't depend on SSIM:

    /// 1. Minimum bitrate for the picture size: 0.03 bits per pixel per frame up to 30 fps,
    ///    half that for frames above 30 (≈ 7.5 Mbit/s 4K30, ≈ 11 Mbit/s 4K60, ≈ 1.9 Mbit/s 1080p30).
    static func minimumBitrate(width: Double, height: Double, fps: Double) -> Int {
        let px = abs(width * height)
        let f = fps > 0 ? fps : 30
        return Int(px * min(f, 30) * 0.03 + px * max(f - 30, 0) * 0.015)
    }

    /// 2. Flat-curve brake: if a much smaller piece scores about the same, the score has stopped measuring
    ///    what we see. Don't go lower than the bigger of the two.
    static func isFlat(higher: (bitrate: Int, score: Double), lower: (bitrate: Int, score: Double)) -> Bool {
        Double(lower.bitrate) <= Double(higher.bitrate) * 0.65 && higher.score - lower.score < 0.004
    }

    private var minBitrate = 0

    struct Encoded {
        let url: URL
        let bytes: Int64
        let droppedAudio: Int
        let isHDR: Bool
        /// Video frames handed to the encoder.
        let framesIn: Int
        /// Timed metadata / depth tracks the writer did not take.
        var droppedExtras = 0
    }

    /// One HEVC encode at a fixed average bitrate (internal so tests can make deliberately bad copies).
    func encode(
        asset: AVAsset,
        bitrate: Int,
        constantQuality: Double? = nil,
        timeRange: CMTimeRange? = nil,
        includeAudio: Bool = true,
        progress: @escaping (Double) -> Void
    ) async throws -> Encoded {

        // ---- inspect source
        guard let videoTrack = try await VideoVariants.mainVideoTrack(asset) else {
            throw AppError.noVideoTrack
        }
        let (naturalSize, transform) = try await videoTrack.load(.naturalSize, .preferredTransform)
        let (fps, minFrameDuration) = try await videoTrack.load(.nominalFrameRate, .minFrameDuration)
        let (characteristics, formats) = try await videoTrack.load(.mediaCharacteristics, .formatDescriptions)
        let (duration, metadata) = try await asset.load(.duration, .metadata)
        let audioTracks = includeAudio ? try await asset.loadTracks(withMediaType: .audio) : []

        let isHDR = characteristics.contains(.containsHDRVideo)
        // spatial video: both eyes are read and written as MV-HEVC (iOS 18+, checked in compress())
        let isSpatial = characteristics.contains(.containsStereoMultiviewVideo)
        let transfer = formats.first.flatMap {
            CMFormatDescriptionGetExtension($0, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
        }
        let isPQ = transfer == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)

        let width = Int(abs(naturalSize.width))
        let height = Int(abs(naturalSize.height))
        // The HIGHEST frame rate, not the average: iPhone "Auto FPS" videos switch between 30 and 60.
        // With the average (~35) the encoder wrote a Dolby Vision level for 48 fps into 60 fps videos.
        let peakFps = minFrameDuration.isValid && minFrameDuration.seconds > 0 ? 1 / minFrameDuration.seconds : 0
        let frameRate = min(max(peakFps.rounded() > 0 ? peakFps.rounded() : Double(fps > 0 ? fps : 30), Double(fps)), 240)

        // ---- free space check (output is at most ~ the original size)
        let seconds = timeRange?.duration.seconds ?? duration.seconds
        let estimatedBytes = Int64(Double(bitrate) / 8 * max(seconds, 1))
        try Self.ensureFreeSpace(atLeast: Int64(Double(estimatedBytes) * 1.2) + 300_000_000)

        // ---- reader
        let reader = try AVAssetReader(asset: asset)
        if let timeRange { reader.timeRange = timeRange }
        // spatial SDR stays 8-bit: that's what the iPhone records and what MV-HEVC encoders surely take
        let useTenBit = isHDR || (tenBit && !isSpatial)
        let pixelFormat = useTenBit
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        var readerSettings: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: pixelFormat]
        if isSpatial {
            // ask the decoder for both views (layer 0 = left / hero, layer 1 = right)
            readerSettings[AVVideoDecompressionPropertiesKey] = [
                kVTDecompressionPropertyKey_RequestedMVHEVCVideoLayerIDs: [0, 1] as CFArray,
            ] as [CFString: Any]
            readerSettings[kCVPixelBufferIOSurfacePropertiesKey as String] = [String: Any]()
        }
        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: readerSettings)
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else { throw AppError.writerFailed("reader rejected video track") }
        reader.add(videoOutput)

        // ---- writer
        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mov")
        let writer = try AVAssetWriter(outputURL: outURL, fileType: .mov)
        writer.metadata = metadata
        // No "optimize for network use": it rewrites the whole finished file once more,
        // which doubled the free space needed (v0.7 test: "Disk Full" on a 4.8 GB video).
        writer.shouldOptimizeForNetworkUse = false

        var compression: [String: Any] = [
            AVVideoExpectedSourceFrameRateKey: frameRate,
            AVVideoMaxKeyFrameIntervalDurationKey: keyframeInterval,
            AVVideoAllowFrameReorderingKey: true,   // B-frames
        ]
        if useTenBit {
            compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
        }
        if isSpatial {
            // MV-HEVC: two layers, two views, left and right eye, plus the camera facts the headset needs
            compression[kVTCompressionPropertyKey_MVHEVCVideoLayerIDs as String] = [0, 1]
            compression[kVTCompressionPropertyKey_MVHEVCViewIDs as String] = [0, 1]
            compression[kVTCompressionPropertyKey_MVHEVCLeftAndRightViewIDs as String] = [0, 1]
            compression[kVTCompressionPropertyKey_HasLeftStereoEyeView as String] = true
            compression[kVTCompressionPropertyKey_HasRightStereoEyeView as String] = true
            if #available(iOS 18.0, *), let fd = formats.first {
                for (src, dst) in Self.spatialKeys {
                    if let value = CMFormatDescriptionGetExtension(fd, extensionKey: src) { compression[dst as String] = value }
                }
            }
        }
        let colorProperties: [String: Any] = isHDR
            ? [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: isPQ ? AVVideoTransferFunction_SMPTE_ST_2084_PQ
                                                 : AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ]
            : [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ]
        if let constantQuality {
            // constant quality: the encoder spends bits where the picture needs them, no fixed average
            compression[AVVideoQualityKey] = constantQuality
        } else {
            compression[AVVideoAverageBitRateKey] = bitrate
        }
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: colorProperties,
        ]
        // checked first: settings the device doesn't support would otherwise crash the app
        guard writer.canApply(outputSettings: videoSettings, forMediaType: .video) else {
            if constantQuality != nil { throw AppError.constantQualityUnsupported }
            throw AppError.writerFailed("HEVC settings not supported")
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.transform = transform
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else { throw AppError.writerFailed("writer rejected HEVC settings") }
        writer.add(videoInput)
        let stereoAdaptor = isSpatial
            ? AVAssetWriterInputTaggedPixelBufferGroupAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: nil)
            : nil

        // ---- audio: pass through AAC / ALAC / PCM untouched
        var audioPairs: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []
        var dropped = 0
        var keptSpecial = 0
        for track in audioTracks {
            let descriptions = try await track.load(.formatDescriptions)
            guard let description = descriptions.first else { dropped += 1; continue }
            let subtype = CMFormatDescriptionGetMediaSubType(description)
            let standard = [kAudioFormatMPEG4AAC, kAudioFormatAppleLossless, kAudioFormatLinearPCM].contains(subtype)
            // Lab: try to copy other audio (iPhone spatial audio, APAC) untouched too; falls back if the writer refuses
            guard standard || keepSpecialAudio else {
                dropped += 1
                continue
            }
            if !standard { keptSpecial += 1 }
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: description)
            input.expectsMediaDataInRealTime = false
            if reader.canAdd(output) && writer.canAdd(input) {
                reader.add(output)
                writer.add(input)
                audioPairs.append((output, input))
            } else {
                dropped += 1
                if !standard { keptSpecial -= 1 }
            }
        }
        lastKeptSpecialAudio = keptSpecial

        // ---- extra tracks (v0.11): timed metadata (Live Photo still time, slo-mo, camera data) and the
        // Cinematic depth + focus tracks are copied untouched, with their links to the picture track.
        var extraPairs: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []
        var droppedExtras = 0
        lastExtraTracks = 0
        if includeAudio && keepExtraTracks {
            var inputByTrack: [CMPersistentTrackID: AVAssetWriterInput] = [videoTrack.trackID: videoInput]
            var copied: [AVAssetTrack] = []
            let handled = Set(audioTracks.map(\.trackID)).union([videoTrack.trackID])
            for track in try await asset.load(.tracks) where !handled.contains(track.trackID) {
                guard let description = try await track.load(.formatDescriptions).first else { droppedExtras += 1; continue }
                let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                output.alwaysCopiesSampleData = false
                let input = AVAssetWriterInput(mediaType: track.mediaType, outputSettings: nil, sourceFormatHint: description)
                input.expectsMediaDataInRealTime = false
                if reader.canAdd(output) && writer.canAdd(input) {
                    reader.add(output)
                    writer.add(input)
                    lastExtraTracks += 1
                    extraPairs.append((output, input))
                    inputByTrack[track.trackID] = input
                    copied.append(track)
                } else {
                    droppedExtras += 1
                }
            }
            // links like "this metadata describes that picture" or "this depth belongs to that video"
            for track in copied {
                guard let input = inputByTrack[track.trackID] else { continue }
                for type in (try? await track.load(.availableTrackAssociationTypes)) ?? [] {
                    for other in (try? await track.loadAssociatedTracks(ofType: type)) ?? [] {
                        guard let otherInput = inputByTrack[other.trackID],
                              input.canAddTrackAssociation(withTrackOf: otherInput, type: type.rawValue) else { continue }
                        input.addTrackAssociation(withTrackOf: otherInput, type: type.rawValue)
                    }
                }
            }
        }

        // ---- run
        guard reader.startReading() else {
            throw AppError.writerFailed(reader.error?.localizedDescription ?? "reader failed to start")
        }
        guard writer.startWriting() else {
            throw AppError.writerFailed(writer.error?.localizedDescription ?? "writer failed to start")
        }
        let sessionStart = timeRange?.start ?? .zero
        writer.startSession(atSourceTime: sessionStart)

        let totalSeconds = max(seconds, 0.1)
        let videoQueue = DispatchQueue(label: "compress.video")
        let framesIn = Box(0)

        // Cancelling the Swift task stops the reader, which ends both pumps.
        await withTaskCancellationHandler {
          await withTaskGroup(of: Void.self) { group in
            let onFrame: (CMTime) -> Void = { time in
                framesIn.value += 1
                let p = min(max((time.seconds - sessionStart.seconds) / totalSeconds, 0), 1)
                DispatchQueue.main.async { progress(p) }
            }
            if let stereoAdaptor {
                group.addTask {
                    await Self.pumpStereo(output: videoOutput, adaptor: stereoAdaptor, queue: videoQueue, onSample: onFrame)
                }
            } else {
                group.addTask {
                    await Self.pump(output: videoOutput, input: videoInput, queue: videoQueue,
                                    dropSqueezedFirst: 0.7 / max(frameRate, 1), onSample: onFrame)
                }
            }
            for (index, pair) in extraPairs.enumerated() {
                let queue = DispatchQueue(label: "compress.extra.\(index)")
                group.addTask {
                    await Self.pump(output: pair.0, input: pair.1, queue: queue, onSample: nil)
                }
            }
            for (index, pair) in audioPairs.enumerated() {
                let queue = DispatchQueue(label: "compress.audio.\(index)")
                group.addTask {
                    await Self.pump(output: pair.0, input: pair.1, queue: queue, onSample: nil)
                }
            }
          }
        } onCancel: {
            reader.cancelReading()
        }

        if Task.isCancelled {
            reader.cancelReading()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: outURL)
            throw CancellationError()
        }
        if reader.status == .failed {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: outURL)
            throw AppError.writerFailed(reader.error?.localizedDescription ?? "read error")
        }

        await writer.finishWriting()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: outURL)
            throw AppError.writerFailed(writer.error?.localizedDescription ?? "unknown")
        }

        // ---- verify
        let outBytes = (try? FileManager.default.attributesOfItem(atPath: outURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        let outDuration = try await AVURLAsset(url: outURL).load(.duration).seconds
        if abs(outDuration - seconds) > 1.0 {
            try? FileManager.default.removeItem(at: outURL)
            throw AppError.verifyFailed("Length changed - result discarded")
        }
        return Encoded(url: outURL, bytes: outBytes, droppedAudio: dropped, isHDR: isHDR, framesIn: framesIn.value,
                       droppedExtras: droppedExtras)
    }

    // MARK: helpers

    /// Copy timed metadata and Cinematic depth tracks (v0.11). Off only for tests.
    var keepExtraTracks = true
    private(set) var lastExtraTracks = 0

    /// Spatial video facts carried from the source track to the encoder: camera distance,
    /// disparity adjustment, field of view, hero eye. Without them the headset shows wrong depth.
    @available(iOS 18.0, *)
    private static var spatialKeys: [(CFString, CFString)] { [
        (kCMFormatDescriptionExtension_StereoCameraBaseline, kVTCompressionPropertyKey_StereoCameraBaseline),
        (kCMFormatDescriptionExtension_HorizontalDisparityAdjustment, kVTCompressionPropertyKey_HorizontalDisparityAdjustment),
        (kCMFormatDescriptionExtension_HorizontalFieldOfView, kVTCompressionPropertyKey_HorizontalFieldOfView),
        (kCMFormatDescriptionExtension_HeroEye, kVTCompressionPropertyKey_HeroEye),
    ] }

    /// Spatial video: each decoded sample carries two tagged pictures (left / right eye). Both go to the
    /// MV-HEVC encoder together.
    private static func pumpStereo(
        output: AVAssetReaderOutput,
        adaptor: AVAssetWriterInputTaggedPixelBufferGroupAdaptor,
        queue: DispatchQueue,
        onSample: @escaping (CMTime) -> Void
    ) async {
        let input = adaptor.assetWriterInput
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let finished = Box(false)
            input.requestMediaDataWhenReady(on: queue) {
                guard !finished.value else { return }
                func finish() {
                    finished.value = true
                    input.markAsFinished()
                    continuation.resume()
                }
                while input.isReadyForMoreMediaData {
                    guard let sample = output.copyNextSampleBuffer() else { finish(); return }
                    guard CMSampleBufferGetNumSamples(sample) > 0, let tagged = sample.taggedBuffers else { continue }
                    let time = CMSampleBufferGetPresentationTimeStamp(sample)
                    var left: CVPixelBuffer?, right: CVPixelBuffer?
                    for t in tagged {
                        guard case let .pixelBuffer(pb) = t.buffer else { continue }
                        if t.tags.contains(.stereoView(.leftEye)) { left = pb }
                        else if t.tags.contains(.stereoView(.rightEye)) { right = pb }
                    }
                    guard let left, let right else { finish(); return }   // only one eye: the copy check rejects it
                    let group = [
                        CMTaggedBuffer(tags: [.stereoView(.leftEye), .videoLayerID(0)], pixelBuffer: left),
                        CMTaggedBuffer(tags: [.stereoView(.rightEye), .videoLayerID(1)], pixelBuffer: right),
                    ]
                    onSample(time)
                    if (try? adaptor.appendTaggedBuffers(group, withPresentationTime: time)) != true { finish(); return }
                }
            }
        }
    }

    /// Moves samples from reader output to writer input until done.
    private static func pump(
        output: AVAssetReaderOutput,
        input: AVAssetWriterInput,
        queue: DispatchQueue,
        dropSqueezedFirst: Double? = nil,
        onSample: ((CMTime) -> Void)?
    ) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let finished = Box(false)
            let index = Box(0)
            let pending = Box<CMSampleBuffer?>(nil)
            input.requestMediaDataWhenReady(on: queue) {
                guard !finished.value else { return }
                while input.isReadyForMoreMediaData {
                    var sample: CMSampleBuffer
                    if let held = pending.value {
                        sample = held
                        pending.value = nil
                    } else if let next = output.copyNextSampleBuffer() {
                        sample = next
                    } else {
                        finished.value = true
                        input.markAsFinished()
                        continuation.resume()
                        return
                    }
                    // A frame from the hidden lead-in can come out squeezed in right before the first real
                    // frame (seen: 0 ms and 10 ms). Skip it so the copy starts at the same frame as the original.
                    if index.value == 0, let limit = dropSqueezedFirst,
                       CMSampleBufferGetNumSamples(sample) > 0,
                       let next = output.copyNextSampleBuffer() {
                        let gap = CMSampleBufferGetPresentationTimeStamp(next).seconds
                                - CMSampleBufferGetPresentationTimeStamp(sample).seconds
                        if gap >= 0 && gap < limit { sample = next } else { pending.value = next }
                    }
                    index.value += 1
                    onSample?(CMSampleBufferGetPresentationTimeStamp(sample))
                    if !input.append(sample) {
                        finished.value = true
                        input.markAsFinished()
                        continuation.resume()
                        return
                    }
                }
            }
        }
    }

    private static func ensureFreeSpace(atLeast bytes: Int64) throws {
        let values = try FileManager.default.temporaryDirectory
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let free = values.volumeAvailableCapacityForImportantUsage, free < bytes {
            throw AppError.notEnoughSpace(needed: bytes)
        }
    }
}
