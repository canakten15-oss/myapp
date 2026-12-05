import AVFoundation

/// Counts frames and finds gaps in a video track without decoding it (reads only timestamps).
/// Used to prove a copy has every frame of the original: same count, no new holes.
enum FrameCheck {

    struct Stats {
        let frames: Int
        /// Typical distance between frames (median), in seconds.
        let typicalGap: Double
        /// Distances clearly longer than typical (> 1.5×): a frame is missing there.
        let holes: Int
        let longestGap: Double

        var summary: String {
            String(format: "%d fr · %d holes · max %.1f ms", frames, holes, longestGap * 1000)
        }
    }

    static func stats(_ asset: AVAsset) async -> Stats? {
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let duration = try? await asset.load(.duration),
              let reader = try? AVAssetReader(asset: asset) else { return nil }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)   // no decoding
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }

        var times: [Double] = []
        times.reserveCapacity(8000)
        while let buffer = output.copyNextSampleBuffer() {
            var count: CMItemCount = 0
            CMSampleBufferGetSampleTimingInfoArray(buffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
            if count > 1 {
                var timing = [CMSampleTimingInfo](repeating: .invalid, count: count)
                CMSampleBufferGetSampleTimingInfoArray(buffer, entryCount: count, arrayToFill: &timing, entriesNeededOut: &count)
                times.append(contentsOf: timing.map(\.presentationTimeStamp.seconds))
            } else if CMSampleBufferGetNumSamples(buffer) > 0 {
                times.append(CMSampleBufferGetPresentationTimeStamp(buffer).seconds)
            }
        }
        guard reader.status == .completed else { return nil }

        // only frames that are actually shown (hidden lead-in frames sit outside 0…duration)
        let end = duration.seconds + 0.001
        let shown = times.filter { $0.isFinite && $0 >= -0.001 && $0 <= end }.sorted()
        guard shown.count > 2 else { return Stats(frames: shown.count, typicalGap: 0, holes: 0, longestGap: 0) }

        var gaps: [Double] = []
        gaps.reserveCapacity(shown.count)
        for i in 1..<shown.count { gaps.append(shown[i] - shown[i - 1]) }
        let typical = gaps.sorted()[gaps.count / 2]
        let holes = gaps.filter { $0 > typical * 1.5 }.count
        return Stats(frames: shown.count, typicalGap: typical, holes: holes, longestGap: gaps.max() ?? 0)
    }

    /// Frames missing in the copy compared to the original (0 = nothing lost).
    /// A copy is bad if it has fewer frames or more holes than the original.
    static func lostFrames(original: Stats, copy: Stats) -> Int {
        let missing = original.frames - copy.frames
        let newHoles = copy.holes - original.holes
        return max(missing, newHoles, 0)
    }
}
