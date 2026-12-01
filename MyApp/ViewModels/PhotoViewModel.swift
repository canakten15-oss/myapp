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

    init() { load() }

    var pendingDelete: [Record] { records.filter { !$0.originalDeleted } }
    var pendingSavedBytes: Int64 { pendingDelete.reduce(0) { $0 + $1.inputBytes - $1.outputBytes } }
    var freedBytes: Int64 { records.filter(\.originalDeleted).reduce(0) { $0 + $1.inputBytes - $1.outputBytes } }

    func loadCandidates() async {
        guard !isLoadingCandidates else { return }
        isLoadingCandidates = true
        let done = Set(records.map(\.originalID)).union(rejectedIDs)
        let result = await Task.detached(priority: .userInitiated) {
            [PhotoKind.png, .jpeg].reduce(into: [PhotoKind: [PhotoLibraryService.PhotoCandidate]]()) {
                $0[$1] = PhotoLibraryService.photoCandidates(kind: $1, excluding: done)
            }
        }.value
        candidates = result
        isLoadingCandidates = false
    }

    // MARK: run

    func start(kind: PhotoKind, limit: Int?) {
        guard batch == nil || batch?.finished == true else { return }
        let list = Array((candidates[kind] ?? []).prefix(limit ?? .max))
        guard !list.isEmpty else { return }
        batch = Batch(kind: kind, total: list.count)
        UIApplication.shared.isIdleTimerDisabled = true
        AdService.shared.batchStarted()
        runTask = Task { await run(list, kind: kind) }
    }

    func stop() { runTask?.cancel() }

    private func run(_ list: [PhotoLibraryService.PhotoCandidate], kind: PhotoKind) async {
        var qualities: [Double: Int] = [:]
        var worstMean = 1.0
        for item in list {
            if Task.isCancelled { break }
            batch?.current = item.asset
            do {
                let data = try await PhotoLibraryService.loadPhotoData(item.asset)
                let outcome = await Task.detached(priority: .userInitiated) {
                    PhotoCompressor.convert(data, kind: kind)
                }.value
                switch outcome {
                case .converted(let heic, let q, let score):
                    let copyID = try await PhotoLibraryService.savePhoto(heic, basedOn: item.asset)
                    let record = Record(originalID: item.id, copyID: copyID, inputBytes: Int64(data.count),
                                        outputBytes: Int64(heic.count), kind: kind, quality: q)
                    records.insert(record, at: 0)
                    batch?.converted += 1
                    batch?.savedBytes += record.inputBytes - record.outputBytes
                    batch?.inputBytes += record.inputBytes
                    batch?.newIDs.append(item.id)
                    qualities[q, default: 0] += 1
                    worstMean = min(worstMean, score.mean)
                case .rejected:
                    rejectedIDs.insert(item.id)
                    batch?.rejected += 1
                }
            } catch {
                batch?.failed += 1
            }
            batch?.done += 1
            if (batch?.done ?? 0) % 25 == 0 { save() }
        }
        save()
        batch?.finished = true
        batch?.current = nil
        UIApplication.shared.isIdleTimerDisabled = false
        AdService.shared.batchEnded()
        if let b = batch, b.converted > 0 { BackgroundRunner.shared.playFinished() }

        // one line for the test report
        if let b = batch {
            let qs = qualities.sorted { $0.key < $1.key }.map { String(format: "q%.2f×%d", $0.key, $0.value) }.joined(separator: " ")
            let line = "Photos \(kind.label): \(b.converted) of \(b.done) converted · "
                + "\(Format.bytes(b.inputBytes)) → \(Format.bytes(b.inputBytes - b.savedBytes))"
                + (b.inputBytes > 0 ? " (−\(Int(Double(b.savedBytes) / Double(b.inputBytes) * 100))%)" : "")
                + " · \(qs) · lowest score \(String(format: "%.3f", worstMean))"
                + " · kept \(b.rejected), failed \(b.failed) · \(Int(Date().timeIntervalSince(b.started))) s"
            NotificationCenter.default.post(name: .slashReportLine, object: line)
        }
        await loadCandidates()
    }

    // MARK: delete

    func deleteOriginals(_ ids: [String]? = nil) async {
        let wanted = Set(ids ?? pendingDelete.map(\.originalID))
        let targets = records.filter { wanted.contains($0.originalID) && !$0.originalDeleted }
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
