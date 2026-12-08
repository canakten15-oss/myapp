import Foundation
import Photos
import SwiftUI
import UIKit

@MainActor
final class LibraryViewModel: ObservableObject {

    // MARK: published state

    @Published var authorization: PHAuthorizationStatus = PhotoLibraryService.currentStatus
    /// "To do": videos that can still be shrunk.
    @Published var items: [VideoItem] = []
    /// "Shrunk": persisted successes (stay separate, never come back to To do).
    @Published private(set) var shrunk: [ShrunkRecord] = []
    /// "Can't shrink": persisted rejections (greyed out, retry possible).
    @Published private(set) var rejected: [RejectedRecord] = []

    @Published var isScanning = false
    /// Library overview (all videos, not just the big ones).
    @Published private(set) var allVideosBytes: Int64 = 0
    @Published private(set) var allVideosCount = 0
    /// Shown while a batch waits for the phone to cool down or charge.
    @Published private(set) var pauseText: String?
    /// Videos left over from a batch that was interrupted (app closed, phone restarted).
    @Published private(set) var resumableIDs: [String] = UserDefaults.standard.stringArray(forKey: "batchQueue") ?? []
    /// Set after a successful delete; the view asks for an App Store rating once.
    @Published var shouldAskForReview = false
    @Published var isRunning = false
    @Published var errorMessage: String?

    // batch progress (working screen)
    @Published private(set) var batchTotal = 0
    @Published private(set) var batchDone = 0
    @Published private(set) var batchStarted = Date()
    @Published private(set) var lastBatchSaved: Int64 = 0

    // v0.10 UI
    /// The videos of the running (or last) batch, in order, for the queue strip.
    @Published private(set) var batchIDs: [String] = []
    /// Sizes of finished videos in this batch: id → (before, after).
    @Published private(set) var batchSizes: [String: (Int64, Int64)] = [:]
    struct Finished: Equatable { let id: String; let before: Int64; let after: Int64 }
    /// Set when a video is done: drives the "size reveal" moment on the working screen.
    @Published private(set) var lastFinished: Finished?
    /// Seconds left, smoothed, never jumps up (nil = still estimating).
    @Published private(set) var etaSeconds: Double?
    struct Celebration: Identifiable { let id = UUID(); let freed: Int64 }
    /// Set after deleting originals frees ≥ 1 GB.
    @Published var celebration: Celebration?

    // MARK: photos (experimental, Settings → Photos; only counts)
    @Published private(set) var photoStats: PhotoStats?
    @Published private(set) var photoScanProgress: Double?
    /// Estimate at the start of a batch, shown until the first video is done.
    @Published private(set) var batchExpectedSaved: Int64 = 0
    /// Set when the app goes to the background while working: iOS stops the video encoder then.
    private var wentToBackground = false
    private var backgroundObserver: NSObjectProtocol?
    @Published private(set) var etaText = String(localized: "Estimating…")
    /// Shown after a finished batch (result screen).
    @Published var batchResult: BatchResult?

    struct BatchResult: Identifiable {
        let id = UUID()
        let shrunkIDs: [String]       // originals that now have a copy
        let savedBytes: Int64         // freed once those originals are deleted
        let rejectedCount: Int
        let failedCount: Int
    }

    // MARK: settings (plain @Published + UserDefaults; @AppStorage doesn't refresh inside an ObservableObject)

    @Published var minSizeMB: Int = UserDefaults.standard.object(forKey: "minSizeMB") != nil
        ? UserDefaults.standard.integer(forKey: "minSizeMB") : 100 {
        didSet { UserDefaults.standard.set(minSizeMB, forKey: "minSizeMB") }
    }
    @Published var qualityRaw: String = UserDefaults.standard.string(forKey: "quality")
        ?? CompressionQuality.maxSavings.rawValue {
        didSet { UserDefaults.standard.set(qualityRaw, forKey: "quality") }
    }
    @Published var totalSavedBytes: Double = UserDefaults.standard.double(forKey: "totalSavedBytes") {
        didSet { UserDefaults.standard.set(totalSavedBytes, forKey: "totalSavedBytes") }
    }

    var quality: CompressionQuality {
        get { CompressionQuality(rawValue: qualityRaw) ?? .maxSavings }
        set { qualityRaw = newValue.rawValue }
    }

    private let defaults = UserDefaults.standard
    private var runTask: Task<Void, Never>?
    private var etaTask: Task<Void, Never>?
    private let compressor = VideoCompressor()

    init() {
        shrunk = Self.load([ShrunkRecord].self, key: "shrunkRecords") ?? []
        rejected = Self.load([RejectedRecord].self, key: "rejectedRecords") ?? []
        Self.cleanTemporaryFiles()
        reportObserver = NotificationCenter.default.addObserver(forName: .slashReportLine, object: nil, queue: .main) { [weak self] note in
            guard let line = note.object as? String else { return }
            MainActor.assumeIsolated { self?.appendReport(line) }
        }
    }
    private var reportObserver: NSObjectProtocol?

    // MARK: derived

    var selectedItems: [VideoItem] { items.filter { $0.isSelected && !$0.status.isFinished } }
    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.fileSize } }
    var estimatedSavings: Int64 { Int64(Double(selectedBytes) * quality.typicalSavings) }
    /// Part of the estimate that frees space on this iPhone (originals stored locally).
    var estimatedSavingsOnPhone: Int64 {
        Int64(Double(selectedItems.filter(\.isLocal).reduce(0) { $0 + $1.fileSize }) * quality.typicalSavings)
    }
    /// Rough overview estimate: what shrinking every listed video could free.
    var potentialSavings: Int64 { Int64(Double(items.reduce(0) { $0 + $1.fileSize }) * quality.typicalSavings) }

    // MARK: smart selection

    var years: [Int] {
        Array(Set(items.compactMap { $0.asset.creationDate.map { Calendar.current.component(.year, from: $0) } })).sorted(by: >)
    }

    func selectBiggest(_ n: Int) {
        let top = Set(items.sorted { $0.fileSize > $1.fileSize }.prefix(n).map(\.id))
        for i in items.indices { items[i].isSelected = top.contains(items[i].id) && !items[i].status.isFinished }
    }

    func selectOver(_ bytes: Int64) {
        for i in items.indices { items[i].isSelected = items[i].fileSize >= bytes && !items[i].status.isFinished }
    }

    func selectYear(_ year: Int) {
        for i in items.indices {
            let y = items[i].asset.creationDate.map { Calendar.current.component(.year, from: $0) }
            items[i].isSelected = y == year && !items[i].status.isFinished
        }
    }

    /// Originals that have a verified copy and are still in the library.
    /// Originals that may go: copy saved and Photos recognised it as the same kind (slo-mo stays slo-mo …).
    private var deletable: [ShrunkRecord] { shrunk.filter { !$0.originalDeleted && $0.lostFeature == nil } }
    var pendingDeleteIDs: [String] { deletable.map(\.originalID) }
    var pendingDeleteBytes: Int64 { deletable.reduce(0) { $0 + $1.inputBytes } }
    var pendingSavedBytes: Int64 { deletable.reduce(0) { $0 + $1.savedBytes } }
    /// Really freed: only counts once the original is gone.
    var freedBytes: Int64 { shrunk.filter(\.originalDeleted).reduce(0) { $0 + $1.savedBytes } }

    // MARK: access + scan

    func requestAccess() async {
        authorization = await PhotoLibraryService.requestAccess()
        if authorization == .authorized || authorization == .limited { await scan() }
    }

    /// Counts photos by type in the background. Changes nothing.
    func scanPhotos() async {
        guard photoScanProgress == nil else { return }
        photoScanProgress = 0
        let stats = await Task.detached(priority: .utility) {
            PhotoScanner.scan { p in Task { @MainActor [weak self] in self?.photoScanProgress = p } }
        }.value
        photoStats = stats
        photoScanProgress = nil
        appendReport(stats.reportLine)
    }

    func scan() async {
        guard !isScanning, !isRunning else { return }
        if items.isEmpty { loadCachedScan() }
        isScanning = true
        refreshRecords()
        let minBytes = Int64(minSizeMB) * 1_048_576
        var exclude = Set(defaults.stringArray(forKey: "processedAssetIDs") ?? [])
        for r in shrunk { exclude.insert(r.originalID); exclude.insert(r.copyID) }
        for r in rejected { exclude.insert(r.originalID) }
        let excluded = exclude
        let result = await Task.detached(priority: .userInitiated) {
            PhotoLibraryService.scanLibrary(minBytes: minBytes, excluding: excluded)
        }.value
        allVideosBytes = result.allVideosBytes
        allVideosCount = result.allVideosCount
        // a batch started while scanning (from the cached list): keep its items and statuses
        if isRunning { isScanning = false; return }
        // keep the user's selection across rescans
        let selected = Set(items.filter(\.isSelected).map(\.id))
        // a batch may have finished while this scan ran: drop what was done since
        var doneNow = Set(defaults.stringArray(forKey: "processedAssetIDs") ?? [])
        for r in shrunk { doneNow.insert(r.originalID); doneNow.insert(r.copyID) }
        for r in rejected { doneNow.insert(r.originalID) }
        items = result.items.filter { !doneNow.contains($0.id) }
            .map { var i = $0; i.isSelected = selected.contains(i.id); return i }
        let present = Set(items.map(\.id))
        resumableIDs = resumableIDs.filter { present.contains($0) }
        isScanning = false
        saveScanCache()
    }

    /// Last scan, shown instantly on launch while the real scan runs quietly.
    private struct ScanCache: Codable { let total: Int64; let count: Int; let ids: [String]; let sizes: [Int64]; let local: [Bool] }

    private func saveScanCache() {
        let c = ScanCache(total: allVideosBytes, count: allVideosCount, ids: items.map(\.id),
                          sizes: items.map(\.fileSize), local: items.map(\.isLocal))
        if let data = try? JSONEncoder().encode(c) { defaults.set(data, forKey: "scanCache") }
    }

    private func loadCachedScan() {
        guard let data = defaults.data(forKey: "scanCache"),
              let c = try? JSONDecoder().decode(ScanCache.self, from: data), !c.ids.isEmpty else { return }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: c.ids, options: nil)
        var byID: [String: PHAsset] = [:]
        assets.enumerateObjects { a, _, _ in byID[a.localIdentifier] = a }
        items = c.ids.indices.compactMap { i in
            byID[c.ids[i]].map { VideoItem(asset: $0, fileSize: c.sizes[i], isLocal: c.local[i], variant: VideoVariants.fromAsset($0)) }
        }
        allVideosBytes = c.total
        allVideosCount = c.count
    }

    func toggle(_ item: VideoItem) {
        guard !isRunning, let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[i].isSelected.toggle()
    }

    func setAll(selected: Bool) {
        for i in items.indices where !items[i].status.isFinished { items[i].isSelected = selected }
    }

    /// Moves a "can't shrink" video back to To do (e.g. to try Best quality).
    func retry(_ record: RejectedRecord) {
        rejected.removeAll { $0.id == record.id }
        save(rejected, key: "rejectedRecords")
        Task { await scan() }
    }

    // MARK: batch

    func start() {
        guard !isRunning, !selectedItems.isEmpty else { return }
        runTask = Task { await runBatch() }
    }

    func cancel() {
        userCancelled = true
        runTask?.cancel()
    }
    private var userCancelled = false

    /// Continues an interrupted batch: selects the videos that were left and starts again.
    func resume() {
        let ids = Set(resumableIDs)
        for i in items.indices { items[i].isSelected = ids.contains(items[i].id) && !items[i].status.isFinished }
        start()
    }

    func dismissResume() {
        resumableIDs = []
        defaults.removeObject(forKey: "batchQueue")
    }

    private func runBatch() async {
        var queue = selectedItems
        // Tight on space: smallest first, so deleting their originals makes room for the big ones.
        let free = Self.freeSpace()
        if let biggest = queue.map(\.fileSize).max(), free < biggest * 5 / 2 {
            queue.sort { $0.fileSize < $1.fileSize }
        } else {
            queue.sort { $0.fileSize > $1.fileSize }
        }

        userCancelled = false
        resumableIDs = []
        defaults.set(queue.map(\.id), forKey: "batchQueue")   // survives the app being closed
        // Background work is off for now: iOS stops the hardware encoder in the background
        // (needs Apple's background-GPU permission). Leaving the app pauses; coming back continues.
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.wentToBackground = true }
        }
        SafetyMonitor.start()
        isRunning = true
        lastBatchSaved = 0
        batchExpectedSaved = estimatedSavings
        batchTotal = queue.count
        batchIDs = queue.map(\.id)
        batchSizes = [:]
        lastFinished = nil
        etaSeconds = nil
        batchDone = 0
        batchStarted = Date()
        progressHistory = []
        displayedETA = nil
        etaText = String(localized: "Estimating…")
        AdService.shared.batchStarted()
        UIApplication.shared.isIdleTimerDisabled = true
        startETALoop()

        var doneIDs: [String] = []
        var saved: Int64 = 0
        var rejectedCount = 0, failedCount = 0
        for item in queue {
            if Task.isCancelled { break }
            await SafetyMonitor.waitUntilSafe { [weak self] reason in self?.pauseText = reason?.label }
            if Task.isCancelled { break }
            await SafetyMonitor.coolDownIfWarm()
            var outcome = await process(item)
            // Interrupted because the app went to the background: wait until it's back, then redo this video.
            var tries = 0
            while case .failed = outcome, wentToBackground, tries < 3, !Task.isCancelled {
                tries += 1
                pauseText = String(localized: "Paused: Slash was in the background. Continues now that you're back.")
                await Self.waitUntilActive()
                wentToBackground = false
                update(item.id, .pending)
                outcome = await process(item)
                pauseText = nil
            }
            if case .pending = outcome {} else {
                var left = defaults.stringArray(forKey: "batchQueue") ?? []
                left.removeAll { $0 == item.id }
                defaults.set(left, forKey: "batchQueue")
            }
            switch outcome {
            case .done(let s):
                doneIDs.append(item.id); saved += s
                batchSizes[item.id] = (item.fileSize, item.fileSize - s)
                lastFinished = Finished(id: item.id, before: item.fileSize, after: item.fileSize - s)
            case .skipped: rejectedCount += 1
            case .failed: failedCount += 1
            default: break
            }
            batchDone += 1
        }

        etaTask?.cancel()
        pauseText = nil
        if let backgroundObserver { NotificationCenter.default.removeObserver(backgroundObserver) }
        backgroundObserver = nil
        wentToBackground = false
        UIApplication.shared.isIdleTimerDisabled = false
        AdService.shared.batchEnded()   // ads only while working: never after a job
        isRunning = false
        let wasCancelled = Task.isCancelled
        BackgroundRunner.shared.batchEnded(success: !wasCancelled)
        if userCancelled || !wasCancelled {
            defaults.removeObject(forKey: "batchQueue")
        } else {
            // stopped by iOS (background time over): offer to continue next time
            resumableIDs = defaults.stringArray(forKey: "batchQueue") ?? []
        }
        if !wasCancelled {
            BackgroundRunner.shared.playFinished()
            BackgroundRunner.shared.notifyFinishedIfInBackground(savedBytes: saved, count: doneIDs.count)
        }
        await scan()
        if !wasCancelled && (!doneIDs.isEmpty || rejectedCount + failedCount > 0) {
            batchResult = BatchResult(shrunkIDs: doneIDs, savedBytes: saved,
                                      rejectedCount: rejectedCount, failedCount: failedCount)
        }
    }

    private func process(_ item: VideoItem) async -> ItemStatus {
        let id = item.id
        let started = Date()
        let q = quality
        let retryStart = Box<Double?>(nil)   // where the bar was when a second pass began
        let abNotes = Box<[String]>([])       // A/B test (Lab): both modes, for the report

        func log(_ result: String) {
            let a = item.asset
            let res = max(a.pixelWidth, a.pixelHeight) >= 3800 ? "4K" : "\(min(a.pixelWidth, a.pixelHeight))p"
            let all = abNotes.value.isEmpty ? compressor.attempts : abNotes.value
            let attempts = all.isEmpty ? "" : " · [" + all.joined(separator: ", ") + "]"
            let info = compressor.sourceInfo.isEmpty ? "" : " · " + compressor.sourceInfo
            appendReport("\(res) · \(Format.duration(a.duration))\(info) · \(q.label) · \(result)\(attempts) · \(Int(Date().timeIntervalSince(started))) s")
        }

        // Space check before starting: copy + margin, plus the original if it must come from iCloud.
        let estimatedCopy = Int64(Double(item.fileSize) * (q.bitrateRatios.last ?? 0.7) * 1.2)
        let needsDownload = !PhotoLibraryService.isLocallyAvailable(item.asset)
        let needed = estimatedCopy + (needsDownload ? item.fileSize : 0) + 300_000_000
        if Self.freeSpace() < needed {
            let status = ItemStatus.skipped(String(localized: "Needs \(Format.bytes(needed)) free space"))
            update(id, status)
            appendReportLine(item, q, "\(Format.bytes(item.fileSize)) skipped: needs \(Format.bytes(needed)) free", started)
            return status
        }

        do {
            setProgress(id, .downloading, 0)
            let avAsset = try await PhotoLibraryService.loadOriginal(item.asset) { [weak self] p in
                Task { @MainActor in self?.setProgress(id, .downloading, 0.05 * p) }
            }

            compressor.useConstantQuality = UserDefaults.standard.bool(forKey: "constantQuality")
            compressor.keepSpecialAudio = UserDefaults.standard.object(forKey: "keepSpatialAudio") as? Bool ?? true
            let probeCount = Box(0), lastProbeP = Box(0.0)
            var outcome = try await compressor.compress(asset: avAsset, originalBytes: item.fileSize, quality: q) { [weak self] event in
                Task { @MainActor in
                    guard let self else { return }
                    switch event {
                    case .probing(let p):
                        // several 3 s test pieces: spread them over the Test step instead of restarting
                        if p < lastProbeP.value { probeCount.value += 1 }
                        lastProbeP.value = p
                        let n = Double(min(probeCount.value, 4))
                        self.setProgress(id, .testing, 0.02 + 0.08 * min((n + p) / 5, 1))
                    case .encoding(let rung, let p):
                        if rung == 0 {
                            self.setProgress(id, .compressing, 0.10 + 0.75 * p)
                        } else {
                            // second full pass: continue from where the bar is, never jump back
                            let start = retryStart.value ?? self.progress(of: id)
                            retryStart.value = start
                            self.setProgress(id, .retrying, start + (0.85 - start) * p)
                        }
                    case .finishing:
                        self.setProgress(id, .finishing, 0.87)
                    case .checking:
                        self.setProgress(id, .checking, 0.92)
                    }
                }
            }

            // ---- Lab: A/B test. Run the other encoder mode on the same video, keep the smaller passing copy.
            if UserDefaults.standard.bool(forKey: "abTest"), case .compressed(let first) = outcome {
                let firstMode = compressor.useConstantQuality ? "CQ" : "bitrate"
                let firstAttempts = compressor.attempts
                compressor.useConstantQuality.toggle()
                let otherMode = compressor.useConstantQuality ? "CQ" : "bitrate"
                var note = ""
                do {
                    let second = try await compressor.compress(asset: avAsset, originalBytes: item.fileSize, quality: q) { _ in }
                    if case .compressed(let other) = second {
                        let otherWins = other.outputBytes < first.outputBytes
                        note = String(format: "A/B %@ %@ %.3f vs %@ %@ %.3f → kept %@", firstMode, Format.bytes(first.outputBytes),
                                      first.similarity, otherMode, Format.bytes(other.outputBytes), other.similarity,
                                      otherWins ? otherMode : firstMode)
                        if otherWins { try? FileManager.default.removeItem(at: first.url); outcome = second }
                        else { try? FileManager.default.removeItem(at: other.url) }
                    } else {
                        note = "A/B \(otherMode): not smaller → kept \(firstMode)"
                    }
                } catch {
                    note = "A/B \(otherMode): \(error.localizedDescription) → kept \(firstMode)"
                }
                abNotes.value = [note] + firstAttempts.map { "\(firstMode): \($0)" }
                    + compressor.attempts.map { "\(otherMode): \($0)" }
                compressor.useConstantQuality.toggle()
            }

            switch outcome {
            case .alreadyEfficient:
                markProcessed(id)
                log("\(Format.bytes(item.fileSize)) skipped: already efficient")
                let s = ItemStatus.skipped(String(localized: "Already small, nothing to gain"))
                update(id, s)
                return s

            case .compressed(let result):
                setProgress(id, .saving, 0.97)
                let newID = try await PhotoLibraryService.saveCompressed(fileURL: result.url, basedOn: item.asset)
                try? FileManager.default.removeItem(at: result.url)
                markProcessed(newID)
                markProcessed(id)
                // v0.11: did Photos take the copy as the same kind? If not, the original is never offered for deletion.
                let lost = VideoVariants.lostInLibrary(copyID: newID, variant: result.variant)
                let record = ShrunkRecord(originalID: id, copyID: newID, inputBytes: result.inputBytes,
                                          outputBytes: result.outputBytes, level: q.label, date: Date(),
                                          droppedAudio: result.droppedAudioTracks, score: result.similarity,
                                          kind: result.variant.labels.isEmpty ? nil : result.variant.labels.joined(separator: " · "),
                                          lostFeature: lost)
                shrunk.insert(record, at: 0)
                save(shrunk, key: "shrunkRecords")
                let saved = result.inputBytes - result.outputBytes
                lastBatchSaved += saved
                log("\(Format.bytes(result.inputBytes)) → \(Format.bytes(result.outputBytes)) (−\(record.savedPercent)%)"
                    + (result.isHDR ? " · HDR" : "")
                    + (result.constantQuality.map { String(format: " · CQ %.2f ≈ %d Mbit/s", $0, result.bitrate / 1_000_000) }
                       ?? " · @ \(result.bitrate / 1_000_000) Mbit/s")
                    + String(format: " · SSIM %.3f", result.similarity)
                    + (result.droppedAudioTracks > 0 ? " · dropped \(result.droppedAudioTracks) audio" : "")
                    + (lost.map { " · ⚠︎ \($0), original kept" } ?? ""))
                let s = ItemStatus.done(savedBytes: saved)
                update(id, s)
                return s
            }
        } catch is CancellationError {
            update(id, .pending)
            return .pending
        } catch let reason as VideoVariants.Unsupported {
            // Log, ProRes RAW, spatial on iOS 17, or a kind switched off: left alone, not an error
            log("\(Format.bytes(item.fileSize)) skipped: \(reason.localizedDescription)")
            let s = ItemStatus.skipped(reason.localizedDescription)
            update(id, s)
            return s
        } catch AppError.qualityTooLow(let score) {
            // copy discarded, original untouched; remembered so nobody repeats the attempt
            log(String(format: "\(Format.bytes(item.fileSize)) rejected: SSIM %.3f", score))
            let reason = String(localized: "\(Int((score * 100).rounded()))% similar with \(q.label)")
            rejected.insert(RejectedRecord(originalID: id, fileSize: item.fileSize, level: q.label,
                                           reason: reason, date: Date()), at: 0)
            save(rejected, key: "rejectedRecords")
            let s = ItemStatus.skipped(String(localized: "Can't shrink without visible loss"))
            update(id, s)
            return s
        } catch {
            if wentToBackground {
                log("\(Format.bytes(item.fileSize)) interrupted (app in background), will redo · \(error.localizedDescription)")
                let s = ItemStatus.failed(String(localized: "Interrupted. Redoing when Slash is open."))
                update(id, s)
                return s
            }
            log("\(Format.bytes(item.fileSize)) FAILED: \(error.localizedDescription)")
            let s = ItemStatus.failed(error.localizedDescription)
            update(id, s)
            return s
        }
    }

    /// Returns once the app is in the foreground again.
    private static func waitUntilActive() async {
        while UIApplication.shared.applicationState != .active {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    private func appendReportLine(_ item: VideoItem, _ q: CompressionQuality, _ result: String, _ started: Date) {
        let a = item.asset
        let res = max(a.pixelWidth, a.pixelHeight) >= 3800 ? "4K" : "\(min(a.pixelWidth, a.pixelHeight))p"
        appendReport("\(res) · \(Format.duration(a.duration)) · \(q.label) · \(result) · \(Int(Date().timeIntervalSince(started))) s")
    }

    // MARK: per-item progress (monotonic)

    private func progress(of id: String) -> Double {
        if let item = items.first(where: { $0.id == id }), case .working(_, let p) = item.status { return p }
        return 0
    }

    private func setProgress(_ id: String, _ phase: WorkPhase, _ value: Double) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        var current = 0.0
        if case .working(_, let p) = items[i].status { current = p }
        else if items[i].status.isFinished { return }   // a late tick must not undo a result
        items[i].status = .working(phase, max(current, min(value, 1)))
    }

    private func update(_ id: String, _ status: ItemStatus) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].status = status
    }

    /// The item currently being worked on.
    var currentItem: VideoItem? { items.first { $0.status.isWorking } }

    /// 0...1 across the whole batch.
    var batchProgress: Double {
        guard batchTotal > 0 else { return 0 }
        return min((Double(batchDone) + progress(of: currentItem?.id ?? "")) / Double(batchTotal), 1)
    }

    // MARK: ETA: speed from the last 30 s, smoothed, never jumps around

    private var progressHistory: [(Date, Double)] = []
    private var displayedETA: Double?

    private func startETALoop() {
        etaTask?.cancel()
        etaTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                await MainActor.run { self?.tickETA() }
            }
        }
    }

    private func tickETA() {
        let now = Date()
        let p = batchProgress
        progressHistory.append((now, p))
        progressHistory.removeAll { now.timeIntervalSince($0.0) > 30 }
        guard now.timeIntervalSince(batchStarted) >= 20,
              let first = progressHistory.first, now.timeIntervalSince(first.0) >= 10,
              p - first.1 > 0.0005 else {
            if displayedETA == nil { etaText = String(localized: "Estimating…") }
            return
        }
        let rate = (p - first.1) / now.timeIntervalSince(first.0)   // progress per second
        let target = (1 - p) / rate
        if var shown = displayedETA {
            shown -= 1                                // count down in real time…
            // …drift toward the measured value: down freely, up only very slowly (never a jump up)
            let step = (target - shown) * 0.15
            shown += step > 0 ? min(step, 0.6) : step
            displayedETA = max(shown, 1)
        } else {
            displayedETA = target
        }
        etaSeconds = displayedETA
        etaText = Format.eta(displayedETA!)
        BackgroundRunner.shared.update(
            progress: p,
            subtitle: String(localized: "Video \(min(batchDone + 1, batchTotal)) of \(batchTotal) · \(etaText)"))
    }

    // MARK: delete originals

    /// Deletes originals that have a verified copy. iOS shows its own confirmation.
    func deleteOriginals(_ ids: [String]? = nil) async {
        // never an original whose copy Photos didn't recognise as the same kind (v0.11)
        let keep = Set(shrunk.filter { $0.lostFeature != nil }.map(\.originalID))
        let targets = (ids ?? pendingDeleteIDs).filter { !keep.contains($0) }
        guard !targets.isEmpty else { return }
        let freedBefore = freedBytes
        do {
            try await PhotoLibraryService.deleteAssets(withIdentifiers: targets)
            refreshRecords()
            batchResult = nil
            let freedNow = freedBytes - freedBefore
            if freedNow >= 1_000_000_000 { celebration = Celebration(freed: freedNow) }
            let key = "reviewAsked-" + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
            if freedBytes > 0 && !defaults.bool(forKey: key) {
                defaults.set(true, forKey: key)
                shouldAskForReview = true   // happy moment: space just freed
            }
        } catch {
            errorMessage = String(localized: "Nothing was deleted.")
        }
    }

    /// Marks records whose original is gone (deleted here or in the Photos app); drops records whose copy is gone.
    private func refreshRecords() {
        let ids = shrunk.flatMap { [$0.originalID, $0.copyID] }
        let alive = PhotoLibraryService.existingIDs(ids)
        shrunk = shrunk.compactMap { r in
            guard alive.contains(r.copyID) else { return nil }   // copy deleted by the user
            var r = r
            r.originalDeleted = !alive.contains(r.originalID)
            return r
        }
        save(shrunk, key: "shrunkRecords")
        let rejAlive = PhotoLibraryService.existingIDs(rejected.map(\.originalID))
        rejected.removeAll { !rejAlive.contains($0.originalID) }
        save(rejected, key: "rejectedRecords")
    }

    // MARK: test report (Settings → Test report)

    @Published private(set) var report: [String] = UserDefaults.standard.stringArray(forKey: "testReport") ?? []

    private func appendReport(_ line: String) {
        let stamp = Date().formatted(date: .numeric, time: .shortened)
        report.insert("\(stamp) · \(line)", at: 0)
        if report.count > 300 { report.removeLast(report.count - 300) }
        defaults.set(report, forKey: "testReport")
    }

    func clearReport() {
        report = []
        defaults.removeObject(forKey: "testReport")
    }

    var reportText: String {
        let d = UIDevice.current
        var sys = utsname(); uname(&sys)
        let model = withUnsafeBytes(of: &sys.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return (["Slash \(version) (\(build)) · \(model) · \(d.systemName) \(d.systemVersion)"] + report).joined(separator: "\n")
    }

    // MARK: persistence + housekeeping

    private func markProcessed(_ id: String) {
        guard !id.isEmpty else { return }
        var set = defaults.stringArray(forKey: "processedAssetIDs") ?? []
        if !set.contains(id) { set.append(id) }
        defaults.set(set, forKey: "processedAssetIDs")
    }

    private func save<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    private static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func freeSpace() -> Int64 {
        let values = try? FileManager.default.temporaryDirectory
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? .max
    }

    /// Leftovers from an interrupted run (app killed mid-encode) would eat space forever.
    static func cleanTemporaryFiles() {
        let tmp = FileManager.default.temporaryDirectory
        let files = (try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? []
        for f in files where ["mov", "mp4"].contains(f.pathExtension.lowercased()) {
            try? FileManager.default.removeItem(at: f)
        }
    }
}
