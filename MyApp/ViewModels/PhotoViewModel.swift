import Photos
import SwiftUI

/// Experimental (Settings → Photos). Converts PNG screenshots and JPEG photos to HEIC, one by one,
/// keeps only copies that pass the strict check, and deletes originals only after confirmation.
/// Kept apart from the video code so switching photos off can't break anything there.
@MainActor
final class PhotoViewModel: ObservableObject {

    struct Record: Codable, Identifiable {
        let originalID: String
        let copyID: String
        let inputBytes: Int64
        let outputBytes: Int64
        let kind: PhotoKind
        let quality: Double
        var originalDeleted = false
        /// Live Photo copy that Photos doesn't show as Live: its original is never deleted (v0.11).
        var lostFeature: String? = nil
        var id: String { originalID }
    }

    struct Batch: Identifiable {
        let id = UUID()
        let kind: PhotoKind
        var total = 0
        var done = 0
        var converted = 0
        var rejected = 0
        var failed = 0
        var savedBytes: Int64 = 0
        var inputBytes: Int64 = 0
        var newIDs: [String] = []
        var finished = false
        var current: PHAsset?
        let started = Date()
    }

    @Published private(set) var records: [Record] = []
    @Published private(set) var rejectedIDs: Set<String> = []
    @Published var batch: Batch?
    @Published private(set) var candidates: [PhotoKind: [PhotoLibraryService.PhotoCandidate]] = [:]
    @Published private(set) var isLoadingCandidates = false
    @Published var errorMessage: String?

    private var runTask: Task<Void, Never>?
    private let storeURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("photo-records.json")

    init() {
        load()
        loadResumable()   // a batch that was interrupted (app closed / killed)
    }

    var pendingDelete: [Record] { records.filter { !$0.originalDeleted && $0.lostFeature == nil } }
    var pendingSavedBytes: Int64 { pendingDelete.reduce(0) { $0 + $1.inputBytes - $1.outputBytes } }
    var freedBytes: Int64 { records.filter(\.originalDeleted).reduce(0) { $0 + $1.inputBytes - $1.outputBytes } }

    func loadCandidates() async {
        guard !isLoadingCandidates else { return }
        isLoadingCandidates = true
        let done = Set(records.map(\.originalID)).union(rejectedIDs)
        let result = await Task.detached(priority: .userInitiated) {
            [PhotoKind.png, .jpeg, .raw, .live].reduce(into: [PhotoKind: [PhotoLibraryService.PhotoCandidate]]()) {
                $0[$1] = PhotoLibraryService.photoCandidates(kind: $1, excluding: done)
            }
        }.value
        candidates = result
        isLoadingCandidates = false
    }

    // MARK: run

    /// Videos-style resume: what's left of an interrupted batch (survives closing the app).
    @Published private(set) var resumable: (kind: PhotoKind, ids: [String])?
    @Published private(set) var pauseText: String?

    func start(kind: PhotoKind, limit: Int?, minBytes: Int64 = 0) {
        guard batch == nil || batch?.finished == true else { return }
        let list = Array((candidates[kind] ?? []).filter { $0.bytes >= minBytes }.prefix(limit ?? .max))
        run(list, kind: kind)
    }

    func resume() {
        guard let r = resumable else { return }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: r.ids, options: nil)
        var list: [PhotoLibraryService.PhotoCandidate] = []
        assets.enumerateObjects { a, _, _ in
            list.append(.init(asset: a, bytes: PhotoLibraryService.candidateBytes(a, kind: r.kind), kind: r.kind))
        }
        run(list.sorted { $0.bytes > $1.bytes }, kind: r.kind)
    }

    func dismissResume() {
        UserDefaults.standard.removeObject(forKey: "photoQueue")
        resumable = nil
    }

    func stop() { userStopped = true; runTask?.cancel() }
    private var userStopped = false

    private func run(_ list: [PhotoLibraryService.PhotoCandidate], kind: PhotoKind) {
        guard !list.isEmpty else { return }
        batch = Batch(kind: kind, total: list.count)
        userStopped = false
        resumable = nil
        saveQueue(kind, list.map(\.id))
        UIApplication.shared.isIdleTimerDisabled = true
        AdService.shared.batchStarted()
        SafetyMonitor.start()
        runTask = Task { await work(list, kind: kind) }
    }

    /// 3 photos at a time: while one is converted, the next ones download (iCloud) and save.
    private func work(_ all: [PhotoLibraryService.PhotoCandidate], kind: PhotoKind) async {
        // safety net: a photo that already has a copy is never converted again
        let done = Set(records.map(\.originalID))
        let list = all.filter { !done.contains($0.id) }
        batch?.done += all.count - list.count
        var qualities: [Double: Int] = [:]
        var worstMean = 1.0
        var next = 0
        var running = 0
        var maxParallel = 1
        await withTaskGroup(of: (String, Outcome).self) { group in
            func addNext() -> Bool {
                guard next < list.count, !Task.isCancelled else { return false }
                let item = list[next]
                next += 1
                group.addTask { await (item.id, Self.convertOne(item, kind: kind)) }
                running += 1
                return true
            }
            // fill up to what the phone's temperature allows (3 when cool, 1 when warm)
            func fill() {
                // RAW: one at a time (a 48 MP RAW is developed in memory); Live: at most 2 (video encoder)
                let allowed = kind == .raw ? 1 : kind == .live ? min(2, SafetyMonitor.photoParallel) : SafetyMonitor.photoParallel
                maxParallel = max(maxParallel, allowed)
                while running < allowed, addNext() {}
            }
            fill()
            while let (id, outcome) = await group.next() {
                running -= 1
                switch outcome {
                case .converted(let record, let q, let mean):
                    if !records.contains(where: { $0.originalID == id }) {
                        records.insert(record, at: 0)
                        batch?.converted += 1
                        batch?.savedBytes += record.inputBytes - record.outputBytes
                        batch?.inputBytes += record.inputBytes
                        batch?.newIDs.append(id)
                        qualities[q, default: 0] += 1
                        worstMean = min(worstMean, mean)
                    }
                case .rejected:
                    rejectedIDs.insert(id)
                    batch?.rejected += 1
                case .failed:
                    batch?.failed += 1   // not marked: tried again next time
                case .skipped:
                    break
                }
                batch?.done += 1
                batch?.current = list.first { $0.id == id }?.asset
                removeFromQueue(id)
                if (batch?.done ?? 0) % 25 == 0 { save() }
                // pause when hot / battery low, like videos
                await SafetyMonitor.waitUntilSafe { [weak self] reason in self?.pauseText = reason?.label }
                pauseText = nil
                if Task.isCancelled { group.cancelAll(); break }
                await SafetyMonitor.coolDownIfWarm()
                fill()
            }
        }
        save()
        let stoppedByIOS = Task.isCancelled && !userStopped
        if !stoppedByIOS { UserDefaults.standard.removeObject(forKey: "photoQueue") }
        loadResumable()
        batch?.finished = true
        batch?.current = nil
        UIApplication.shared.isIdleTimerDisabled = false
        AdService.shared.batchEnded()
        if let b = batch, b.converted > 0 { BackgroundRunner.shared.playFinished() }

        if let b = batch {
            let qs = qualities.sorted { $0.key < $1.key }.map { String(format: "q%.2f×%d", $0.key, $0.value) }.joined(separator: " ")
            let line = "Photos \(kind.label): \(b.converted) of \(b.done) converted · "
                + "\(Format.bytes(b.inputBytes)) → \(Format.bytes(b.inputBytes - b.savedBytes))"
                + (b.inputBytes > 0 ? " (−\(Int(Double(b.savedBytes) / Double(b.inputBytes) * 100))%)" : "")
                + " · \(qs) · lowest score \(String(format: "%.3f", worstMean))"
                + " · kept \(b.rejected), failed \(b.failed) · \(Int(Date().timeIntervalSince(b.started))) s · up to \(maxParallel) at once"
            NotificationCenter.default.post(name: .slashReportLine, object: line)
        }
        await loadCandidates()
    }

    private enum Outcome: Sendable {
        case converted(Record, Double, Double)
        case rejected
        case failed
        case skipped
    }

    private nonisolated static func convertOne(_ item: PhotoLibraryService.PhotoCandidate, kind: PhotoKind) async -> Outcome {
        do {
            if kind == .live {
                switch try await LivePhotoShrinker.shrink(item.asset) {
                case .shrunk(let copyID, let input, let output, let score, let lostLive):
                    var record = Record(originalID: item.id, copyID: copyID, inputBytes: input,
                                        outputBytes: output, kind: kind, quality: score)
                    if lostLive { record.lostFeature = String(localized: "Photos doesn't show the copy as Live") }
                    return .converted(record, 0, score)
                case .rejected:
                    return .rejected
                }
            }
            let data = try await PhotoLibraryService.loadPhotoData(item.asset)
            let result = kind == .raw ? PhotoCompressor.convertRAW(data) : PhotoCompressor.convert(data, kind: kind)
            switch result {
            case .converted(let heic, let q, let score):
                let copyID = try await PhotoLibraryService.savePhoto(heic, basedOn: item.asset)
                let record = Record(originalID: item.id, copyID: copyID, inputBytes: Int64(data.count),
                                    outputBytes: Int64(heic.count), kind: kind, quality: q)
                return .converted(record, q, score.mean)
            case .rejected:
                return .rejected
            }
        } catch {
            return .failed
        }
    }

    // queue, so an interrupted batch can continue
    private func saveQueue(_ kind: PhotoKind, _ ids: [String]) {
        UserDefaults.standard.set(["kind": kind.rawValue, "ids": ids], forKey: "photoQueue")
    }
    private func removeFromQueue(_ id: String) {
        guard var q = UserDefaults.standard.dictionary(forKey: "photoQueue"), var ids = q["ids"] as? [String] else { return }
        ids.removeAll { $0 == id }
        q["ids"] = ids
        UserDefaults.standard.set(q, forKey: "photoQueue")
    }
    private func loadResumable() {
        guard let q = UserDefaults.standard.dictionary(forKey: "photoQueue"),
              let raw = q["kind"] as? String, let kind = PhotoKind(rawValue: raw),
              let ids = q["ids"] as? [String], !ids.isEmpty else { resumable = nil; return }
        let done = Set(records.map(\.originalID)).union(rejectedIDs)
        let left = ids.filter { !done.contains($0) }
        resumable = left.isEmpty ? nil : (kind, left)
    }

    // MARK: delete

    func deleteOriginals(_ ids: [String]? = nil) async {
        let wanted = Set(ids ?? pendingDelete.map(\.originalID))
        let targets = records.filter { wanted.contains($0.originalID) && !$0.originalDeleted && $0.lostFeature == nil }
        guard !targets.isEmpty else { return }
        // only originals whose copy really exists
        let copies = PhotoLibraryService.existingIDs(targets.map(\.copyID))
        let safe = targets.filter { copies.contains($0.copyID) }.map(\.originalID)
        do {
            for chunk in stride(from: 0, to: safe.count, by: 1000).map({ Array(safe[$0..<min($0 + 1000, safe.count)]) }) {
                try await PhotoLibraryService.deleteAssets(withIdentifiers: chunk)
                let done = Set(chunk)
                for i in records.indices where done.contains(records[i].originalID) { records[i].originalDeleted = true }
            }
            save()
        } catch {
            errorMessage = String(localized: "Nothing was deleted.")
        }
    }

    // MARK: storage (a file: can hold thousands of records)

    private struct Stored: Codable { var records: [Record]; var rejected: [String] }

    private func load() {
        guard let data = try? Data(contentsOf: storeURL),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        records = stored.records
        rejectedIDs = Set(stored.rejected)
    }

    private func save() {
        try? FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(Stored(records: records, rejected: Array(rejectedIDs))) {
            try? data.write(to: storeURL, options: .atomic)
        }
    }
}

extension Notification.Name {
    /// A line for the test report from outside the video code.
    static let slashReportLine = Notification.Name("slash.reportLine")
}
