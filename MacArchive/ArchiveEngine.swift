import AVFoundation
import Foundation

/// Shrinks every video in a source folder into a mirrored target folder.
/// Originals are only read, never changed, moved or deleted.
///
/// Several Macs can work on the same folders at once: each file is claimed with a lock file in
/// `<target>/.slash/locks`, a finished copy is written as `.partial` and renamed when complete,
/// and files that can't be shrunk get a marker in `<target>/.slash/kept`, so nobody repeats them.
@MainActor
final class ArchiveEngine: ObservableObject {

    struct Entry: Identifiable {
        let id = UUID()
        let relPath: String
        let inputBytes: Int64
        let outputBytes: Int64?
        let score: Double?
        let note: String
        let seconds: Int
    }

    enum State: Equatable { case idle, scanning, running, stopping, finished }

    @Published var source: URL?
    @Published var target: URL?
    @Published var quality: CompressionQuality = .bestQuality
    @Published private(set) var state: State = .idle
    @Published private(set) var totalFiles = 0
    @Published private(set) var totalBytes: Int64 = 0
    @Published private(set) var doneFiles = 0
    @Published private(set) var doneBytes: Int64 = 0
    @Published private(set) var shrunkFiles = 0
    @Published private(set) var inBytes: Int64 = 0
    @Published private(set) var outBytes: Int64 = 0
    @Published private(set) var current = ""
    @Published private(set) var phase = ""
    @Published private(set) var fraction = 0.0
    @Published private(set) var log: [Entry] = []
    @Published private(set) var started: Date?

    /// Also printed to stdout (command-line mode).
    var echo = false

    static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "mxf", "mts", "m2ts", "avi", "mkv", "3gp"]
    private let host = ProcessInfo.processInfo.hostName.components(separatedBy: ".").first ?? "mac"
    private var task: Task<Void, Never>?
    private var activity: NSObjectProtocol?

    // MARK: control

    func start() {
        guard let source, let target, state != .running else { return }
        state = .scanning
        log = []; doneFiles = 0; doneBytes = 0; shrunkFiles = 0; inBytes = 0; outBytes = 0
        started = Date()
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Shrinking videos")
        task = Task { await run(source: source, target: target) }
    }

    func stop() {
        guard state == .running || state == .scanning else { return }
        state = .stopping
        task?.cancel()
    }

    /// Waits until the batch is over (command-line mode).
    func wait() async { await task?.value }

    // MARK: work

    private struct Item: Sendable { let url: URL; let rel: String; let bytes: Int64 }

    private func run(source: URL, target: URL) async {
        let meta = target.appendingPathComponent(".slash")
        let locks = meta.appendingPathComponent("locks")
        let kept = meta.appendingPathComponent("kept")
        let fm = FileManager.default
        try? fm.createDirectory(at: locks, withIntermediateDirectories: true)
        try? fm.createDirectory(at: kept, withIntermediateDirectories: true)
        releaseOwnLocks(in: locks)   // left over from a crash or a stopped run on this Mac

        let items = await Task.detached { Self.scan(source) }.value
        totalFiles = items.count
        totalBytes = items.reduce(0) { $0 + $1.bytes }
        say("Found \(items.count) videos · \(Format.bytes(totalBytes)) in \(source.path)")
        state = .running

        var prefetch: Task<URL?, Never>?
        var prefetchFor: String?
        for (i, item) in items.enumerated() {
            if Task.isCancelled { break }
            let out = outputURL(for: item, target: target)
            let key = Self.key(item.rel)
            if fm.fileExists(atPath: out.path) || fm.fileExists(atPath: kept.appendingPathComponent(key).path) {
                countDone(item)
                continue
            }
            guard claim(key, in: locks) else { countDone(item); continue }   // another Mac has it

            current = item.rel
            let began = Date()
            // the local copy of this file (prefetched while the last one was encoding), else copy now
            var local: URL?
            if prefetchFor == item.rel { local = await prefetch?.value }
            prefetch = nil; prefetchFor = nil
            if local == nil {
                phase = "Copying to this Mac"; fraction = 0
                local = await Task.detached { await Self.copyLocal(item) }.value
            }
            // start copying the next file in the background
            if let next = items[(i + 1)...].first(where: { !fm.fileExists(atPath: outputURL(for: $0, target: target).path) }) {
                prefetchFor = next.rel
                prefetch = Task.detached { await Self.copyLocal(next) }
            }

            await process(item, local: local ?? item.url, out: out, keptMarker: kept.appendingPathComponent(key), began: began)
            if let local, local != item.url { try? fm.removeItem(at: local) }
            try? fm.removeItem(at: locks.appendingPathComponent(key))
            countDone(item)
        }
        if let p = prefetch, let u = await p.value { try? fm.removeItem(at: u) }

        let saved = inBytes - outBytes
        say("Done: \(shrunkFiles) shrunk · \(Format.bytes(inBytes)) → \(Format.bytes(outBytes))"
            + (inBytes > 0 ? " (−\(Int(Double(saved) / Double(inBytes) * 100))%)" : ""))
        current = ""; phase = ""; fraction = 0
        state = .finished
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    private func process(_ item: Item, local: URL, out: URL, keptMarker: URL, began: Date) async {
        let fm = FileManager.default
        let compressor = VideoCompressor()
        compressor.maxSizeRatio = 0.8
        let asset = AVURLAsset(url: local)
        do {
            let outcome = try await compressor.compress(asset: asset, originalBytes: item.bytes, quality: quality) { event in
                Task { @MainActor in self.show(event) }
            }
            switch outcome {
            case .alreadyEfficient:
                keep(item, marker: keptMarker, note: "already small, kept", began: began)
            case .compressed(let r):
                phase = "Writing to the server"
                let original = item.url, made = r.url
                try await Task.detached { try Self.writeCopy(made, to: out, datesFrom: original) }.value
                shrunkFiles += 1
                inBytes += r.inputBytes
                outBytes += r.outputBytes
                let pct = Int((1 - Double(r.outputBytes) / Double(max(r.inputBytes, 1))) * 100)
                let note = "−\(pct)% · \(compressor.sourceInfo)" + (r.isHDR ? " · HDR" : "")
                add(Entry(relPath: item.rel, inputBytes: r.inputBytes, outputBytes: r.outputBytes,
                          score: r.similarity, note: note, seconds: Int(Date().timeIntervalSince(began))))
            }
        } catch is CancellationError {
            say("Stopped during \(item.rel)")
        } catch {
            if Task.isCancelled { say("Stopped during \(item.rel)"); return }
            keep(item, marker: keptMarker, note: error.localizedDescription, began: began)
        }
    }

    private func keep(_ item: Item, marker: URL, note: String, began: Date) {
        try? "\(host)\t\(note)".write(to: marker, atomically: true, encoding: .utf8)
        add(Entry(relPath: item.rel, inputBytes: item.bytes, outputBytes: nil, score: nil,
                  note: "kept: " + note, seconds: Int(Date().timeIntervalSince(began))))
    }

    private func show(_ event: VideoCompressor.Event) {
        switch event {
        case .probing(let f): phase = "Testing short pieces"; fraction = f * 0.1
        case .encoding(_, let f): phase = "Shrinking"; fraction = 0.1 + f * 0.8
        case .finishing: phase = "Finishing file"; fraction = 0.9
        case .checking: phase = "Checking quality and frames"; fraction = 0.92
        }
    }

    private func countDone(_ item: Item) {
        doneFiles += 1
        doneBytes += item.bytes
    }

    // MARK: report

    private func add(_ e: Entry) {
        log.insert(e, at: 0)
        if log.count > 200 { log.removeLast() }
        let copy: String = e.outputBytes.map { String($0) } ?? ""
        let score: String = e.score.map { String(format: "%.4f", $0) } ?? ""
        let fields: [String] = [ISO8601DateFormatter().string(from: Date()), host, e.relPath,
                                String(e.inputBytes), copy, score, String(e.seconds), e.note]
        let quoted: [String] = fields.map { (f: String) -> String in "\"" + f.replacingOccurrences(of: "\"", with: "'") + "\"" }
        appendReport(quoted.joined(separator: ","))
        var text = e.relPath + ": "
        if let out = e.outputBytes { text += Format.bytes(e.inputBytes) + " → " + Format.bytes(out) + " · " }
        text += e.note
        if let sc = e.score { text += String(format: " · score %.3f", sc) }
        text += " · \(e.seconds) s"
        say(text)
    }

    /// One CSV per Mac (several Macs appending to one file over SMB can lose lines).
    private func appendReport(_ line: String) {
        guard let target else { return }
        let url = target.appendingPathComponent(".slash/report-\(host).csv")
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? "time,mac,file,original_bytes,copy_bytes,score,seconds,result\n".write(to: url, atomically: true, encoding: .utf8)
        }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write((line + "\n").data(using: .utf8)!)
            try? h.close()
        }
    }

    private func say(_ s: String) { if echo { print(s); fflush(stdout) } }

    // MARK: files

    nonisolated private static func scan(_ root: URL) -> [Item] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var items: [Item] = []
        let base = root.standardizedFileURL.path
        for case let url as URL in e {
            guard videoExtensions.contains(url.pathExtension.lowercased()),
                  let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            var rel = url.standardizedFileURL.path
            if rel.hasPrefix(base) { rel = String(rel.dropFirst(base.count)) }
            if rel.hasPrefix("/") { rel.removeFirst() }
            items.append(Item(url: url, rel: rel, bytes: Int64(v.fileSize ?? 0)))
        }
        return items.sorted { $0.rel < $1.rel }
    }

    /// Mirror path in the target; the copy is always a .mov (HEVC).
    private func outputURL(for item: Item, target: URL) -> URL {
        target.appendingPathComponent(item.rel).deletingPathExtension().appendingPathExtension("mov")
    }

    /// Reading the original from the NAS several times (test pieces, encode, quality check) is slow,
    /// so it is copied to this Mac once. Without enough local space it is read from the NAS directly.
    nonisolated private static func copyLocal(_ item: Item) async -> URL? {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("slash-archive", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if let free = try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, free < item.bytes * 3 + 20_000_000_000 {
            return nil
        }
        let local = dir.appendingPathComponent(UUID().uuidString).appendingPathExtension(item.url.pathExtension)
        do { try fm.copyItem(at: item.url, to: local); return local } catch { return nil }
    }

    /// Copy to the server as .partial, same dates as the original (archive sorts the same way), then rename.
    nonisolated private static func writeCopy(_ made: URL, to out: URL, datesFrom original: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partial = out.appendingPathExtension("partial")
        try? fm.removeItem(at: partial)
        try fm.copyItem(at: made, to: partial)
        try? fm.removeItem(at: made)
        if let a = try? fm.attributesOfItem(atPath: original.path) {
            var dates: [FileAttributeKey: Any] = [:]
            dates[.creationDate] = a[.creationDate]
            dates[.modificationDate] = a[.modificationDate]
            try? fm.setAttributes(dates, ofItemAtPath: partial.path)
        }
        try fm.moveItem(at: partial, to: out)
    }

    nonisolated private static func key(_ rel: String) -> String {
        // file-name-safe and unique per path
        var h: UInt64 = 1469598103934665603
        for b in rel.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return String(h, radix: 16) + "-" + rel.split(separator: "/").last.map(String.init)!.prefix(60)
            .replacingOccurrences(of: ":", with: "_")
    }

    /// Atomic create: only one Mac gets the lock.
    private func claim(_ key: String, in locks: URL) -> Bool {
        let path = locks.appendingPathComponent(key).path
        let fd = open(path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
        guard fd >= 0 else { return false }
        let text = "\(host)\n"
        _ = text.withCString { write(fd, $0, strlen($0)) }
        close(fd)
        return true
    }

    private func releaseOwnLocks(in locks: URL) {
        let fm = FileManager.default
        for url in (try? fm.contentsOfDirectory(at: locks, includingPropertiesForKeys: nil)) ?? [] {
            if let s = try? String(contentsOf: url, encoding: .utf8),
               s.trimmingCharacters(in: .whitespacesAndNewlines) == host {
                try? fm.removeItem(at: url)
            }
        }
    }
}
