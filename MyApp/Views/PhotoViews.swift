import Photos
import SwiftUI

/// Experimental photo screens (Settings → Photos). Only shown while the switch is on.

/// Buttons under the photo overview: start a batch, delete waiting originals.
struct PhotoActions: View {
    @EnvironmentObject private var photos: PhotoViewModel
    @Environment(\.theme) private var theme
    @State private var sheetKind: PhotoKind?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let r = photos.resumable, photos.batch == nil {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.clockwise.circle.fill").foregroundStyle(theme.text)
                    Text("\(r.ids.count) photos left from your last run").font(.caption.weight(.semibold))
                    Spacer()
                    Button("Continue") { photos.resume(); sheetKind = r.kind }
                        .font(.caption.weight(.bold)).foregroundStyle(theme.text)
                    Button { photos.dismissResume() } label: {
                        Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(Palette.secondary)
                    }
                    .accessibilityLabel("Not now")
                }
                .padding(.horizontal, 12).frame(height: 40)
                .background(Palette.surface2, in: Capsule())
            }
            if photos.isLoadingCandidates && photos.candidates.isEmpty {
                HStack(spacing: 8) { ProgressView(); Text("Finding photos to shrink…").font(.caption) }
            }
            ForEach([PhotoKind.png, .jpeg]) { kind in
                let list = photos.candidates[kind] ?? []
                if !list.isEmpty {
                    Button { sheetKind = kind } label: {
                        HStack {
                            Image(systemName: kind == .png ? "iphone" : "photo")
                            Text(kind == .png ? "Shrink screenshots" : "Shrink JPEG photos")
                                .font(.subheadline.weight(.bold))
                            Spacer()
                            Text("\(list.count) · \(Format.bytes(list.reduce(0) { $0 + $1.bytes }))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(Palette.secondary)
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.text)
                    .accessibilityIdentifier("photoShrink-\(kind.rawValue)")
                }
            }
            if !photos.pendingDelete.isEmpty {
                Text("\(photos.pendingDelete.count) photo originals still in your library. Delete them to free \(Format.bytes(photos.pendingSavedBytes)).")
                    .font(.caption)
                    .foregroundStyle(Palette.secondary)
                Button {
                    Task { await photos.deleteOriginals() }
                } label: {
                    Label("Delete photo originals", systemImage: "trash")
                        .font(.caption.weight(.bold))
                }
                .foregroundStyle(theme.text)
            }
            if photos.freedBytes > 0 {
                Label("\(Format.bytes(photos.freedBytes)) freed from photos", systemImage: "checkmark.seal.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.text)
            }
        }
        .task { if photos.candidates.isEmpty { await photos.loadCandidates() } }
        .sheet(item: $sheetKind) { kind in PhotoBatchSheet(kind: kind).environment(\.theme, theme) }
        .alert("Info", isPresented: Binding(get: { photos.errorMessage != nil },
                                            set: { if !$0 { photos.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(photos.errorMessage ?? "") }
    }
}

/// Choose how many → working → result. One sheet for the whole photo batch.
struct PhotoBatchSheet: View {
    @EnvironmentObject private var photos: PhotoViewModel
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    let kind: PhotoKind
    @State private var limit: Int? = 50
    /// JPEGs: most of the space is in the big ones; the many small (WhatsApp) ones save little and take long.
    @State private var onlyBig = true
    private var minBytes: Int64 { kind == .jpeg && onlyBig ? 1_000_000 : 0 }

    private var list: [PhotoLibraryService.PhotoCandidate] { (photos.candidates[kind] ?? []).filter { $0.bytes >= minBytes } }
    private var chosen: ArraySlice<PhotoLibraryService.PhotoCandidate> { list.prefix(limit ?? .max) }
    private var chosenBytes: Int64 { chosen.reduce(0) { $0 + $1.bytes } }

    var body: some View {
        NavigationStack {
            Group {
                if let b = photos.batch, b.kind == kind {
                    if b.finished { PhotoResultContent(batch: b) } else { PhotoWorkingContent(batch: b) }
                } else {
                    choose
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Palette.background.ignoresSafeArea())
            .foregroundStyle(Palette.text)
            .toolbar {
                if photos.batch == nil || photos.batch?.finished == true {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { photos.batch = nil; dismiss() }
                    }
                }
            }
        }
        .interactiveDismissDisabled(photos.batch != nil && photos.batch?.finished == false)
    }

    private var choose: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(kind == .png ? "Screenshots → HEIC" : "JPEG photos → HEIC").font(.slashDisplay(30))
            Text(kind == .png
                 ? "Each screenshot is converted and checked at full size. Text has to stay sharp, or the original is kept."
                 : "Each photo is converted and checked at full size. If the copy loses visible detail or colour, the original is kept.")
                .font(.subheadline).foregroundStyle(Palette.secondary)
            Picker("How many", selection: $limit) {
                Text("50").tag(Int?.some(50))
                Text("200").tag(Int?.some(200))
                Text("1000").tag(Int?.some(1000))
                Text("All").tag(Int?.none)
            }
            .pickerStyle(.segmented)
            if kind == .jpeg {
                Toggle(isOn: $onlyBig) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Only photos over 1 MB").font(.subheadline.weight(.semibold))
                        Text("Small JPEGs (WhatsApp and the like) are already compressed: little to gain, a lot of time.")
                            .font(.caption).foregroundStyle(Palette.secondary)
                    }
                }
                .tint(theme.color)
            }
            ShrinkBar(before: chosenBytes, after: chosenBytes - Int64(Double(chosenBytes) * kind.estimatedSavings))
            Text("\(chosen.count) biggest first · estimate, the check decides")
                .font(.caption).foregroundStyle(Palette.secondary)
            Spacer()
            Button { photos.start(kind: kind, limit: limit, minBytes: minBytes) } label: { Text("Slash \(chosen.count) photos") }
                .buttonStyle(SlashButtonStyle())
                .disabled(chosen.isEmpty)
                .accessibilityIdentifier("photoStart")
        }
    }
}

private struct PhotoWorkingContent: View {
    @EnvironmentObject private var photos: PhotoViewModel
    @Environment(\.theme) private var theme
    @ObservedObject private var ads = AdService.shared
    let batch: PhotoViewModel.Batch

    private var progress: Double { Double(batch.done) / Double(max(batch.total, 1)) }
    private var eta: String {
        guard batch.done >= 3 else { return String(localized: "Estimating…") }
        let per = Date().timeIntervalSince(batch.started) / Double(batch.done)
        return Format.eta(per * Double(batch.total - batch.done))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Photo \(min(batch.done + 1, batch.total)) of \(batch.total)")
                        .font(.slashDisplay(26)).textCase(.uppercase)
                    Spacer()
                    Button("Stop") { photos.stop() }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 18).frame(height: 40)
                        .background(Palette.surface2, in: Capsule())
                        .foregroundStyle(Palette.text)
                }
                ZStack(alignment: .bottomLeading) {
                    PosterImage(asset: batch.current).id(batch.current?.localIdentifier)
                    SlashCut(progress: progress, slant: 0.25).fill(theme.color.opacity(0.55))
                    SlashEdge(progress: progress, slant: 0.25).stroke(Color.white, lineWidth: 4)
                    Text(verbatim: "\(Int(progress * 100))%").font(.slashNumber(64)).foregroundStyle(.white).padding(16)
                }
                .frame(height: 250)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .animation(.linear(duration: 0.3), value: progress)
                HStack {
                    Text("\(batch.converted) converted · \(batch.rejected) kept as they are")
                    Spacer()
                    Text(eta).foregroundStyle(Palette.secondary)
                }
                .font(.footnote.monospacedDigit())
                if let pause = photos.pauseText {
                    Label(pause, systemImage: "pause.circle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                if batch.savedBytes > 0 {
                    Text("\(Format.bytes(batch.savedBytes)) slashed so far")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(theme.text)
                }
                Text("Keep Slash open. The screen stays on while it works.")
                    .font(.caption).foregroundStyle(Palette.secondary)
                if ads.isEnabled {
                    VStack(spacing: 4) {
                        Text("Advertisement").font(.caption2).foregroundStyle(Palette.secondary)
                        WorkingAdBanner().frame(width: 300, height: 250)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }
}

private struct PhotoResultContent: View {
    @EnvironmentObject private var photos: PhotoViewModel
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    let batch: PhotoViewModel.Batch
    @State private var compare: PhotoViewModel.Record?

    private var records: [PhotoViewModel.Record] {
        let ids = Set(batch.newIDs)
        return photos.records.filter { ids.contains($0.originalID) }
    }
    private let columns = [GridItem(.adaptive(minimum: 100), spacing: 6)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("\(batch.converted) photos converted · \(batch.rejected) kept as they are")
                    .font(.subheadline).foregroundStyle(Palette.secondary)
                Text(Format.bytes(batch.savedBytes)).font(.slashNumber(72)).foregroundStyle(theme.text)
                if batch.inputBytes > 0 {
                    ShrinkBar(before: batch.inputBytes, after: batch.inputBytes - batch.savedBytes, height: 36)
                }
                Text("Tap a photo to compare it with the original. Zoom in on text and fine detail.")
                    .font(.subheadline).foregroundStyle(Palette.secondary)
                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(records.prefix(60)) { r in
                        Button { compare = r } label: {
                            PosterImage(asset: PhotoLibraryService.asset(r.copyID))
                                .frame(height: 100)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("photoCompare")
                    }
                }
                if !records.isEmpty {
                    Button {
                        Task { await photos.deleteOriginals(batch.newIDs); photos.batch = nil; dismiss() }
                    } label: { Text("Delete \(records.count) originals") }
                        .buttonStyle(SlashButtonStyle())
                        .accessibilityIdentifier("photoDeleteOriginals")
                    Text("iOS asks you to confirm. Deleted photos stay in “Recently Deleted” for 30 days.")
                        .font(.caption).foregroundStyle(Palette.secondary)
                }
            }
        }
        .sheet(item: $compare) { r in PhotoCompareView(originalID: r.originalID, copyID: r.copyID) }
    }
}

/// Original vs copy at full resolution, same spot, pinch to zoom.
struct PhotoCompareView: View {
    @Environment(\.dismiss) private var dismiss
    let originalID: String
    let copyID: String
    @State private var showOriginal = false
    /// Hold anywhere = the original, at the same zoom and spot; let go = back to the copy.
    @GestureState private var holding = false
    @State private var original: UIImage?
    @State private var copy: UIImage?
    @State private var zoom: CGFloat = 1
    @State private var lastZoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Picker("Show", selection: $showOriginal) {
                    Text("Copy").tag(false)
                    Text("Original").tag(true)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("photoCompareSwitch")
                GeometryReader { geo in
                    ZStack {
                        Color.black
                        if let image = (showOriginal || holding) ? original : copy {
                            Image(uiImage: image).resizable().scaledToFit()
                                .scaleEffect(zoom).offset(offset)
                                .allowsHitTesting(false)   // the zoomed picture must not cover the switch below
                        } else if showOriginal && original == nil && copy != nil {
                            Text("The original is already deleted.").foregroundStyle(.white)
                        } else {
                            ProgressView()
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                    .contentShape(Rectangle())
                    .overlay(alignment: .topLeading) {
                        Badge { Text((showOriginal || holding) ? "Original" : "Copy") }.padding(10)
                    }
                    .simultaneousGesture(
                        LongPressGesture(minimumDuration: 0.3)
                            .sequenced(before: DragGesture(minimumDistance: 0))
                            .updating($holding) { value, state, _ in
                                if case .second(true, _) = value { state = true }
                            })
                    .gesture(MagnificationGesture()
                        .onChanged { zoom = max(1, lastZoom * $0) }
                        .onEnded { _ in lastZoom = zoom })
                    .simultaneousGesture(DragGesture()
                        .onChanged { offset = CGSize(width: lastOffset.width + $0.translation.width,
                                                     height: lastOffset.height + $0.translation.height) }
                        .onEnded { _ in lastOffset = offset })
                    .onTapGesture(count: 2) {
                        withAnimation { zoom = zoom > 1 ? 1 : 3; lastZoom = zoom; offset = .zero; lastOffset = .zero }
                    }
                }
                Text("Pinch or double-tap to zoom. Hold anywhere or switch to see the original at the same spot.")
                    .font(.caption).foregroundStyle(Palette.secondary)
            }
            .padding()
            .background(Palette.background.ignoresSafeArea())
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .task {
            copy = await Self.load(copyID)
            original = await Self.load(originalID)
        }
    }

    private static func load(_ id: String) async -> UIImage? {
        guard let asset = PhotoLibraryService.asset(id) else { return nil }
        let options = PHImageRequestOptions()
        options.version = .current
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        return await withCheckedContinuation { cont in
            PHImageManager.default().requestImage(for: asset, targetSize: PHImageManagerMaximumSize,
                                                  contentMode: .aspectFit, options: options) { image, _ in
                cont.resume(returning: image)
            }
        }
    }
}
