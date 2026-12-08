import Photos
import StoreKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: LibraryViewModel
    @Environment(\.requestReview) private var requestReview
    @AppStorage("onboarded") private var onboarded = false
    @AppStorage("firstWowShown") private var firstWowShown = false
    @AppStorage(AppTheme.storageKey) private var themeRaw = AppTheme.default.rawValue

    private var theme: AppTheme { AppTheme(rawValue: themeRaw) ?? .default }

    /// Right after photo access: a full-screen "Slash could free X" moment, once.
    private var showFirstWow: Bool {
        !firstWowShown && (model.authorization == .authorized || model.authorization == .limited)
            && !model.isScanning && model.allVideosBytes > 0
    }

    var body: some View {
        ZStack {
            if !onboarded && model.authorization == .notDetermined {
                OnboardingView { withAnimation { onboarded = true } }
            } else {
                main
            }
            if showFirstWow {
                FirstWowView { withAnimation(.easeInOut(duration: 0.4)) { firstWowShown = true } }
                    .transition(.opacity)
                    .zIndex(2)
            }
            if let result = model.batchResult {
                // full screen, opening out of the working card
                ResultScreen(result: result)
                    .transition(.asymmetric(insertion: .scale(scale: 0.6, anchor: .top).combined(with: .opacity),
                                            removal: .move(edge: .bottom).combined(with: .opacity)))
                    .zIndex(3)
            }
            if let c = model.celebration {
                CelebrationView(freed: c.freed) { withAnimation { model.celebration = nil } }
                    .transition(.opacity)
                    .zIndex(4)
            }
        }
        .animation(.spring(duration: 0.55, bounce: 0.12), value: model.batchResult?.id)
        .environment(\.theme, theme)
        .tint(theme.color)
        .preferredColorScheme(.dark)
        .background(Palette.background.ignoresSafeArea())
    }

    private var main: some View {
        NavigationStack {
            Group {
                switch model.authorization {
                case .authorized, .limited:
                    LibraryView()
                case .notDetermined:
                    AccessView()
                default:
                    DeniedView()
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .background(Palette.background.ignoresSafeArea())
            .alert("Info", isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
        }
        .onChange(of: model.shouldAskForReview) { _, ask in
            guard ask, model.celebration == nil else { return }
            model.shouldAskForReview = false
            requestReview()
        }
        .onChange(of: model.celebration?.id) { _, id in
            // after the celebration, the review question (once per version)
            if id == nil && model.shouldAskForReview {
                model.shouldAskForReview = false
                requestReview()
            }
        }
    }
}

// MARK: - Library

enum LibraryTab: Hashable { case todo, shrunk, rejected }
enum LibrarySort: String { case biggest, newest, oldest }

struct LibraryView: View {
    @EnvironmentObject private var model: LibraryViewModel
    @Environment(\.theme) private var theme
    @State private var tab: LibraryTab = .todo
    @State private var detail: ShrunkRecord?
    @State private var showSettings = false
    @State private var visible: Set<String> = []
    @State private var heldID: String?
    @AppStorage("photosEnabled") private var photosEnabled = false
    @AppStorage("gridColumns") private var columnsCount = 2
    @AppStorage("librarySort") private var sortRaw = LibrarySort.biggest.rawValue

    var body: some View {
        Group {
            if model.isRunning {
                WorkingView()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        header
                        if !model.resumableIDs.isEmpty { ResumeBanner() }
                        HeroView()
                        if photosEnabled { PhotoOverviewCard() }
                        tabs
                        content
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                }
                .scrollIndicators(.hidden)
                .refreshable { await model.scan() }
                .safeAreaInset(edge: .bottom) {
                    if tab == .todo { ActionPanel() }
                }
            }
        }
        .task { if model.items.isEmpty { await model.scan() } }
        .task(id: photosEnabled) { if photosEnabled && model.photoStats == nil { await model.scanPhotos() } }
        .sheet(isPresented: $showSettings) { SettingsView().environment(\.theme, theme) }
        .sheet(item: $detail) { r in ShrunkDetail(record: r).environment(\.theme, theme) }
    }

    private var header: some View {
        HStack {
            SlashWordmark()
            Spacer()
            Button { showSettings = true } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(Palette.text.opacity(0.8))
                    .frame(width: 44, height: 44)
                    .background(Palette.surface2, in: Circle())
            }
            .accessibilityLabel("Settings")
            .accessibilityIdentifier("settings")
        }
        .padding(.top, 8)
    }

    private var tabs: some View {
        Picker("View", selection: $tab) {
            Text("To do · \(model.items.count)").tag(LibraryTab.todo)
            Text("Shrunk · \(model.shrunk.count)").tag(LibraryTab.shrunk)
            if !model.rejected.isEmpty {
                Text("Can't shrink · \(model.rejected.count)").tag(LibraryTab.rejected)
            }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("libraryTabs")
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 8), count: min(max(columnsCount, 2), 4))
    }
    private var tileHeight: CGFloat { [2: 214, 3: 150, 4: 112][min(max(columnsCount, 2), 4)] ?? 214 }

    /// Pinch the grid: out = bigger tiles (2 columns), in = more (up to 4), like Photos.
    private var pinch: some Gesture {
        MagnifyGesture().onEnded { v in
            withAnimation(.spring(duration: 0.4)) {
                if v.magnification < 0.85 { columnsCount = min(columnsCount + 1, 4) }
                else if v.magnification > 1.15 { columnsCount = max(columnsCount - 1, 2) }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .todo: todo
        case .shrunk: shrunkGrid
        case .rejected: rejectedGrid
        }
    }

    private var sortedItems: [VideoItem] {
        switch LibrarySort(rawValue: sortRaw) ?? .biggest {
        case .biggest: return model.items.sorted { $0.fileSize > $1.fileSize }
        case .newest: return model.items.sorted { ($0.asset.creationDate ?? .distantPast) > ($1.asset.creationDate ?? .distantPast) }
        case .oldest: return model.items.sorted { ($0.asset.creationDate ?? .distantPast) < ($1.asset.creationDate ?? .distantPast) }
        }
    }

    /// The tile that plays its preview: the first fully visible one on the phone (big tiles only), or the one held.
    private var previewID: String? {
        if let heldID { return heldID }
        guard columnsCount == 2 else { return nil }
        return sortedItems.first { visible.contains($0.id) && $0.isLocal && !$0.status.isFinished }?.id
    }

    @ViewBuilder private var todo: some View {
        if model.items.isEmpty && model.isScanning {
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(0..<(columnsCount * 2), id: \.self) { _ in SkeletonTile(height: tileHeight) }
            }
        } else if model.items.isEmpty {
            Text("No videos over \(model.minSizeMB) MB left to shrink.")
                .foregroundStyle(Palette.secondary)
                .padding(.vertical, 30)
        } else {
            HStack(spacing: 8) {
                Text("Tap to select · hold to preview").font(.footnote).foregroundStyle(Palette.secondary)
                Spacer()
                sortMenu
                selectMenu
            }
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(sortedItems) { item in
                    VideoTile(item: item, playing: previewID == item.id, height: tileHeight, compact: columnsCount > 2)
                        .onTapGesture { withAnimation(.spring(duration: 0.3)) { model.toggle(item) } }
                        .onLongPressGesture(minimumDuration: 0.25, pressing: { down in
                            heldID = down && item.isLocal ? item.id : nil
                        }, perform: {})
                        .modifier(VisibilityTracker(id: item.id, visible: $visible))
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAddTraits(item.isSelected ? .isSelected : [])
                        .accessibilityIdentifier("videoRow")
                        .transition(.opacity.combined(with: .scale(scale: 0.95)))
                }
            }
            .simultaneousGesture(pinch)
            .animation(.easeOut(duration: 0.3), value: model.items.count)
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort", selection: $sortRaw) {
                Text("Biggest first").tag(LibrarySort.biggest.rawValue)
                Text("Newest first").tag(LibrarySort.newest.rawValue)
                Text("Oldest first").tag(LibrarySort.oldest.rawValue)
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.text)
                .frame(width: 36, height: 36)
                .background(Palette.surface2, in: Circle())
        }
        .accessibilityLabel("Sort")
    }

    private var selectMenu: some View {
        Menu {
            Button("Biggest 5") { model.selectBiggest(5) }
            Button("Biggest 10") { model.selectBiggest(10) }
            Button("All over 1 GB") { model.selectOver(1_000_000_000) }
            if !model.years.isEmpty {
                Menu("By year") {
                    ForEach(model.years, id: \.self) { y in
                        Button(String(y)) { model.selectYear(y) }
                    }
                }
            }
            Divider()
            Button("All") { model.setAll(selected: true) }
            Button("None") { model.setAll(selected: false) }
        } label: {
            Label("Select", systemImage: "checklist")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.text)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(Palette.surface2, in: Capsule())
        }
        .accessibilityIdentifier("selectMenu")
    }

    @ViewBuilder private var shrunkGrid: some View {
        if model.shrunk.isEmpty {
            Text("Shrunk videos show up here, so you can compare them with the original.")
                .foregroundStyle(Palette.secondary)
                .padding(.vertical, 30)
        } else {
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(model.shrunk) { r in
                    Button { detail = r } label: { ShrunkTile(record: r).frame(height: tileHeight) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("shrunkRow")
                }
            }
            .simultaneousGesture(pinch)
            Text("Copies are also in the album “\(PhotoLibraryService.compressedAlbumTitle)”.")
                .font(.footnote).foregroundStyle(Palette.secondary)
        }
    }

    private var rejectedGrid: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("These would lose visible quality, so the originals were kept.")
                .font(.footnote).foregroundStyle(Palette.secondary)
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(model.rejected) { RejectedTile(record: $0).frame(height: tileHeight) }
            }
        }
    }
}

/// Keeps track of which tiles are fully on screen (iOS 18+; on iOS 17 only hold-to-preview).
private struct VisibilityTracker: ViewModifier {
    let id: String
    @Binding var visible: Set<String>

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollVisibilityChange(threshold: 0.95) { isVisible in
                if isVisible { visible.insert(id) } else { visible.remove(id) }
            }
        } else {
            content
        }
    }
}

// MARK: - Hero: the number + the iPhone's storage

struct HeroView: View {
    @EnvironmentObject private var model: LibraryViewModel
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Slash could free").font(.subheadline).foregroundStyle(Palette.secondary)
            if model.allVideosBytes == 0 && model.isScanning {
                RoundedRectangle(cornerRadius: 10).fill(Palette.surface).frame(width: 220, height: 64)
                    .shimmer()
            } else if model.potentialSavings > 0 || model.isScanning {
                RollingValue(value: Double(model.potentialSavings), duration: 1.0,
                             font: .slashNumber(72), color: theme.text, format: Format.bytesD)
            } else {
                Text("All slashed").font(.slashNumber(60)).foregroundStyle(theme.text)
            }
            StorageBar()
            if model.freedBytes > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.seal.fill")
                    RollingValue(value: Double(model.freedBytes), duration: 1.0,
                                 font: .subheadline.weight(.semibold), color: theme.text, format: Format.bytesD)
                    Text("freed so far")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.text)
            }
            if !model.pendingDeleteIDs.isEmpty {
                Button {
                    Task { await model.deleteOriginals() }
                } label: {
                    HStack {
                        Image(systemName: "trash")
                        Text("\(model.pendingDeleteIDs.count) originals still in your library. Delete them to free \(Format.bytes(model.pendingSavedBytes)).")
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption.weight(.bold))
                    }
                    .font(.footnote.weight(.semibold))
                    .padding(12)
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.text)
                .accessibilityIdentifier("deleteOriginalsAll")
            }
        }
    }
}

/// The iPhone's storage: videos · what Slash could free · everything else · free.
struct StorageBar: View {
    @EnvironmentObject private var model: LibraryViewModel
    @Environment(\.theme) private var theme
    @State private var capacity: (total: Int64, free: Int64)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let c = capacity, c.total > 0 {
                let used = max(c.total - c.free, 0)
                let videos = min(model.allVideosBytes, used)
                let slashable = min(model.potentialSavings, videos)
                GeometryReader { geo in
                    let w = geo.size.width
                    HStack(spacing: 2) {
                        Rectangle().fill(theme.color.opacity(0.45))
                            .frame(width: w * CGFloat(videos - slashable) / CGFloat(c.total))
                        Rectangle().fill(theme.text)
                            .frame(width: max(2, w * CGFloat(slashable) / CGFloat(c.total)))
                        Rectangle().fill(Palette.stroke)
                            .frame(width: w * CGFloat(used - videos) / CGFloat(c.total))
                        Rectangle().fill(Palette.track)
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 10)
                .animation(.spring(duration: 0.6), value: model.potentialSavings)
                HStack(spacing: 10) {
                    legend(theme.color.opacity(0.45), Text("Videos \(Format.bytes(videos))"))
                    legend(theme.text, Text("Slashable"))
                    legend(Palette.stroke, Text("Other"))
                    Spacer()
                    Text(Format.bytes(c.total)).foregroundStyle(Palette.secondary)
                }
                .font(.caption2)
            }
        }
        .onAppear { capacity = Self.read() }
        .onChange(of: model.freedBytes) { _, _ in withAnimation(.spring(duration: 0.8)) { capacity = Self.read() } }
        .accessibilityElement(children: .combine)
    }

    private func legend(_ color: Color, _ text: Text) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            text.foregroundStyle(Palette.secondary)
        }
    }

    static func read() -> (total: Int64, free: Int64)? {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        guard let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
              let total = v.volumeTotalCapacity else { return nil }
        return (Int64(total), v.volumeAvailableCapacityForImportantUsage ?? 0)
    }
}

/// One line: "1 video left from your last run · Continue".
struct ResumeBanner: View {
    @EnvironmentObject private var model: LibraryViewModel
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.clockwise.circle.fill").foregroundStyle(theme.text)
            Text("\(model.resumableIDs.count) videos left from your last run")
                .font(.footnote.weight(.semibold))
                .lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            Button("Continue") { model.resume() }
                .font(.footnote.weight(.bold))
                .foregroundStyle(theme.text)
                .accessibilityIdentifier("resumeButton")
            Button { model.dismissResume() } label: {
                Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(Palette.secondary)
            }
            .accessibilityLabel("Not now")
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
        .background(Palette.surface, in: Capsule())
    }
}

// MARK: - Bottom panel: collapsed until something is selected

struct ActionPanel: View {
    @EnvironmentObject private var model: LibraryViewModel
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.selectedItems.isEmpty {
                HStack {
                    Image(systemName: "hand.tap")
                    Text("Tap videos to select")
                    Spacer()
                    Text(model.quality.label).foregroundStyle(Palette.secondary)
                }
                .font(.subheadline.weight(.semibold))
                .frame(height: 30)
                .transition(.opacity)
            } else {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(model.selectedItems.count) videos · \(Format.bytes(model.selectedBytes))")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("after ≈ \(Format.bytes(model.selectedBytes - model.estimatedSavings))")
                        .font(.subheadline)
                        .foregroundStyle(Palette.secondary)
                }
                ShrinkBar(before: model.selectedBytes, after: model.selectedBytes - model.estimatedSavings)

                HStack(spacing: 10) {
                    ForEach(CompressionQuality.allCases) { q in
                        LevelCard(quality: q, selected: model.quality == q) {
                            withAnimation(.spring(duration: 0.35)) { model.quality = q }
                        }
                    }
                }

                if model.estimatedSavingsOnPhone < model.estimatedSavings {
                    Label(model.estimatedSavingsOnPhone > 0
                          ? "\(Format.bytes(model.estimatedSavingsOnPhone)) on this iPhone, the rest in iCloud"
                          : "Frees iCloud storage. These videos are only stored in iCloud.",
                          systemImage: "icloud")
                        .font(.caption)
                        .foregroundStyle(Palette.secondary)
                }

                Button { model.start() } label: { Text("Slash \(model.selectedItems.count) videos") }
                    .buttonStyle(SlashButtonStyle())
                    .accessibilityIdentifier("compressButton")
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .foregroundStyle(Palette.text)
        .padding(.horizontal, 18)
        .padding(.top, model.selectedItems.isEmpty ? 12 : 18)
        .padding(.bottom, 10)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28, style: .continuous)
                .fill(Palette.surface)
                .shadow(color: .black.opacity(0.55), radius: 20, y: -8)
                .ignoresSafeArea(edges: .bottom)
        )
        .animation(.spring(duration: 0.45, bounce: 0.15), value: model.selectedItems.isEmpty)
    }
}

struct LevelCard: View {
    @Environment(\.theme) private var theme
    let quality: CompressionQuality
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(quality.label).font(.subheadline.weight(.bold))
                    Spacer(minLength: 4)
                    Text(verbatim: "−\(Int(quality.typicalSavings * 100))%")
                        .font(.slashNumber(20))
                        .foregroundStyle(selected ? theme.text : Palette.secondary)
                }
                Text(quality.shortExplanation)
                    .font(.caption2)
                    .foregroundStyle(Palette.secondary)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
            }
            .foregroundStyle(Palette.text)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? theme.color.opacity(0.2) : Palette.surface2,
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(selected ? theme.color : Palette.stroke, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(quality.label))
        .accessibilityHint(Text(quality.shortExplanation))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Video tile: only the size, ⓘ for details, the slash corner as the check mark

struct VideoTile: View {
    @EnvironmentObject private var model: LibraryViewModel
    @Environment(\.theme) private var theme
    let item: VideoItem
    let playing: Bool
    var height: CGFloat = 214
    var compact = false
    @State private var showInfo = false

    var body: some View {
        ZStack {
            PosterImage(asset: item.asset)
            if playing { VideoPreview(asset: item.asset) }
            LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom)
                .allowsHitTesting(false)
            SlashCorner(selected: item.isSelected, size: compact ? 34 : 46)

            VStack {
                HStack(alignment: .top) {
                    Button { showInfo = true } label: {
                        Image(systemName: "info.circle.fill")
                            .font(.system(size: compact ? 15 : 19))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .black.opacity(0.45))
                            .frame(width: 32, height: 32, alignment: .topLeading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Info")
                    .popover(isPresented: $showInfo) {
                        VideoInfo(item: item, saving: model.quality.typicalSavings)
                            .presentationCompactAdaptation(.popover)
                    }
                    if playing && !compact {
                        Badge { Circle().fill(theme.text).frame(width: 6, height: 6); Text("Preview") }
                    }
                    Spacer()
                }
                Spacer()
                if !compact { StatusLine(status: item.status) }
                HStack(alignment: .lastTextBaseline, spacing: 4) {
                    Text(Format.bytes(item.fileSize))
                        .font(.slashNumber(compact ? 17 : 26))
                        .foregroundStyle(.white)
                        .lineLimit(1).minimumScaleFactor(0.7)
                    if let badge = item.variant.badge, !compact {
                        Text(verbatim: badge).font(.caption2.weight(.heavy)).foregroundStyle(.white)
                            .padding(.horizontal, 5).frame(height: 16)
                            .background(.white.opacity(0.22), in: Capsule())
                    }
                    if !item.isLocal {
                        Image(systemName: "icloud").font(.caption2.weight(.bold)).foregroundStyle(.white.opacity(0.85))
                            .accessibilityLabel("Stored in iCloud")
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(compact ? 6 : 10)
        }
        .frame(height: height)
        .clipShape(tileShape)
        .overlay(tileShape.strokeBorder(item.isSelected ? theme.color : .clear, lineWidth: compact ? 2 : 3))
        .contentShape(tileShape)
        .sensoryFeedback(.selection, trigger: item.isSelected)
    }
}

/// The check mark: a diagonal slash cuts the tile's top-right corner off, in the theme colour, with a check.
struct SlashCorner: View {
    @Environment(\.theme) private var theme
    let selected: Bool
    var size: CGFloat = 46

    var body: some View {
        VStack {
            HStack {
                Spacer()
                ZStack(alignment: .topTrailing) {
                    CornerTriangle()
                        .fill(selected ? theme.color : Color.black.opacity(0.28))
                        .frame(width: size, height: size)
                        .scaleEffect(selected ? 1 : 0.62, anchor: .topTrailing)
                    CornerEdge()
                        .stroke(Color.white.opacity(selected ? 0.95 : 0.55), lineWidth: selected ? 2.5 : 1.5)
                        .frame(width: size, height: size)
                        .scaleEffect(selected ? 1 : 0.62, anchor: .topTrailing)
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: size * 0.27, weight: .heavy))
                            .foregroundStyle(.white)
                            .padding(.top, size * 0.12)
                            .padding(.trailing, size * 0.12)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .animation(.spring(duration: 0.3, bounce: 0.25), value: selected)
            }
            Spacer()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct CornerTriangle: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.closeSubpath()
            return p
        }
    }
    private struct CornerEdge: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            return p
        }
    }
}

/// ⓘ on a tile: everything about the video.
struct VideoInfo: View {
    @Environment(\.theme) private var theme
    let item: VideoItem
    let saving: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Format.bytes(item.fileSize)).font(.slashNumber(28))
            row("Saves about", "−" + Format.bytes(Int64(Double(item.fileSize) * saving)), highlight: true)
            if let d = item.asset.creationDate {
                row("Date", d.formatted(date: .abbreviated, time: .shortened))
            }
            row("Length", Format.duration(item.asset.duration))
            row("Resolution", "\(max(item.asset.pixelWidth, item.asset.pixelHeight)) × \(min(item.asset.pixelWidth, item.asset.pixelHeight))")
            if !item.variant.labels.isEmpty { row("Type", item.variant.labels.joined(separator: " · ")) }
            row("Stored", item.isLocal ? String(localized: "On this iPhone") : String(localized: "Only in iCloud"))
        }
        .padding(16)
        .frame(minWidth: 240)
        .foregroundStyle(Palette.text)
        .background(Palette.surface)
    }

    private func row(_ label: LocalizedStringKey, _ value: String, highlight: Bool = false) -> some View {
        HStack {
            Text(label).foregroundStyle(Palette.secondary)
            Spacer()
            Text(verbatim: value).fontWeight(.semibold).foregroundStyle(highlight ? theme.text : Palette.text)
        }
        .font(.footnote)
    }
}

/// Placeholder while the library is scanned.
struct SkeletonTile: View {
    var height: CGFloat
    var body: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(Palette.surface)
            .frame(height: height)
            .shimmer()
    }
}

extension View {
    /// A soft light sweeping across, for placeholders.
    func shimmer() -> some View { modifier(Shimmer()) }
}

private struct Shimmer: ViewModifier {
    @State private var x: CGFloat = -1
    func body(content: Content) -> some View {
        content.overlay(
            GeometryReader { g in
                LinearGradient(colors: [.clear, Color.white.opacity(0.07), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: g.size.width * 0.6)
                    .offset(x: x * g.size.width * 1.6)
            }
            .clipped()
        )
        .onAppear { withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) { x = 1 } }
    }
}
