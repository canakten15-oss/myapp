import AVKit
import Photos
import SwiftUI

/// Watch the copy before deleting anything.
/// Split (default): one picture, cut by a diagonal slash you drag: copy on the left, original on the right,
/// both playing in sync; pinch zooms both. Hold anywhere = the full original. Copy / Original = one of them.
struct CompareView: View {
    let originalID: String
    let copyID: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    enum Mode: Hashable { case split, copy, original }

    @StateObject private var players = ComparePlayers()
    @State private var mode: Mode = .split
    @State private var split: CGFloat = 0.5
    /// Hold anywhere (≥ 0.35 s) = full original; lets go = back. Doesn't start on the slash handle.
    @GestureState private var holding = false
    @State private var zoom: CGFloat = 1
    @State private var lastZoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var lastPan: CGSize = .zero

    private var shown: Mode { holding ? .original : (players.originalMissing ? .copy : mode) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                GeometryReader { geo in
                    ZStack {
                        Color.black
                        if let copy = players.copy {
                            let original = players.original
                            Group {
                                if shown != .copy, let original {
                                    PlayerLayerView(player: original, gravity: .resizeAspect)
                                }
                                if shown != .original {
                                    PlayerLayerView(player: copy, gravity: .resizeAspect)
                                        .mask(shown == .split ? AnyView(SplitMask(fraction: split)) : AnyView(Rectangle()))
                                }
                            }
                            .scaleEffect(zoom)
                            .offset(pan)
                            .allowsHitTesting(false)   // zoomed video must not cover the buttons below
                            if shown == .split { divider(in: geo.size) }
                            labels
                        } else {
                            ProgressView().tint(.white)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .contentShape(Rectangle())
                    .coordinateSpace(name: "compare")
                    .gesture(MagnifyGesture()
                        .onChanged { zoom = min(max(1, lastZoom * $0.magnification), 6) }
                        .onEnded { _ in lastZoom = zoom; if zoom <= 1.01 { withAnimation { pan = .zero; lastPan = .zero } } })
                    .simultaneousGesture(DragGesture(minimumDistance: 10)
                        .onChanged { v in
                            guard zoom > 1 else { return }
                            pan = CGSize(width: lastPan.width + v.translation.width, height: lastPan.height + v.translation.height)
                        }
                        .onEnded { _ in lastPan = pan })
                    .onTapGesture(count: 2) {
                        withAnimation(.spring(duration: 0.35)) {
                            zoom = zoom > 1 ? 1 : 3; lastZoom = zoom; pan = .zero; lastPan = .zero
                        }
                    }
                    .simultaneousGesture(
                        LongPressGesture(minimumDuration: 0.35)
                            .sequenced(before: DragGesture(minimumDistance: 0))
                            .updating($holding) { value, state, _ in
                                if case .second(true, _) = value { state = true }
                            })
                    .animation(.easeOut(duration: 0.12), value: holding)
                }

                controls

                if players.originalMissing {
                    Text("The original is already deleted. You're watching the copy.")
                        .font(.footnote).foregroundStyle(Palette.secondary)
                } else {
                    Picker("Show", selection: $mode) {
                        Text("Split").tag(Mode.split)
                        Text("Copy").tag(Mode.copy)
                        Text("Original").tag(Mode.original)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("compareSwitch")
                    Text("Drag the slash to compare. Hold anywhere for the original. Pinch to zoom.")
                        .font(.footnote)
                        .foregroundStyle(Palette.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding()
            .background(Palette.background.ignoresSafeArea())
            .navigationTitle("Compare")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.fontWeight(.semibold).tint(Palette.text)
                }
            }
        }
        .preferredColorScheme(.dark)
        .task { await players.load(originalID: originalID, copyID: copyID) }
        .onDisappear { players.stop() }
    }

    private func divider(in size: CGSize) -> some View {
        let run = size.height * 0.15
        let x = size.width * split
        return ZStack {
            Path { p in
                p.move(to: CGPoint(x: x + run, y: 0))
                p.addLine(to: CGPoint(x: x - run, y: size.height))
            }
            .stroke(Color.white, lineWidth: 3)
            .shadow(color: theme.text.opacity(0.8), radius: 6)
            .allowsHitTesting(false)
            Circle()
                .fill(theme.color)
                .overlay(Image(systemName: "chevron.left.chevron.right").font(.caption.weight(.heavy)).foregroundStyle(.white))
                .frame(width: 40, height: 40)
                .shadow(radius: 6)
                .position(x: x, y: size.height / 2)
                .highPriorityGesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("compare")).onChanged { v in
                    split = min(max(v.location.x / size.width, 0.05), 0.95)
                })
                .accessibilityLabel("Split position")
        }
    }

    private var labels: some View {
        VStack {
            HStack {
                if shown != .original { Badge { Text("Copy") } }
                Spacer()
                if shown != .copy && !players.originalMissing { Badge { Text("Original") } }
            }
            Spacer()
        }
        .padding(10)
        .allowsHitTesting(false)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button { players.togglePlay() } label: {
                Image(systemName: players.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 18, weight: .bold))
                    .frame(width: 44, height: 44)
                    .background(Palette.surface2, in: Circle())
                    .foregroundStyle(Palette.text)
            }
            .accessibilityLabel(players.playing ? "Pause" : "Play")
            Slider(value: Binding(get: { players.time }, set: { players.seek(to: $0) }),
                   in: 0...max(players.duration, 0.1))
            Text(Format.duration(players.time)).font(.caption.monospacedDigit()).foregroundStyle(Palette.secondary)
        }
    }
}

/// Left part up to a diagonal cut at `fraction` of the width.
private struct SplitMask: Shape {
    var fraction: CGFloat
    func path(in r: CGRect) -> Path {
        let run = r.height * 0.15
        let x = r.width * fraction
        var p = Path()
        p.move(to: .zero)
        p.addLine(to: CGPoint(x: x + run, y: 0))
        p.addLine(to: CGPoint(x: x - run, y: r.height))
        p.addLine(to: CGPoint(x: 0, y: r.height))
        p.closeSubpath()
        return p
    }
}

@MainActor
final class ComparePlayers: ObservableObject {
    @Published var copy: AVPlayer?
    @Published var original: AVPlayer?
    @Published var originalMissing = false
    @Published var playing = false
    @Published var time: Double = 0
    @Published var duration: Double = 0
    private var observer: Any?

    func load(originalID: String, copyID: String) async {
        if let c = PhotoLibraryService.asset(copyID), let item = await Self.playerItem(for: c) {
            copy = AVPlayer(playerItem: item)
            duration = c.duration
        }
        if let o = PhotoLibraryService.asset(originalID), let item = await Self.playerItem(for: o) {
            let p = AVPlayer(playerItem: item)
            p.isMuted = true   // sound from the copy only
            original = p
        } else {
            originalMissing = true
        }
        // keep the original in step with the copy: small drift → nudge its speed (smooth),
        // big drift (> 0.25 s) → pause both, line up, restart on the same clock tick
        copy?.automaticallyWaitsToMinimizeStalling = false
        original?.automaticallyWaitsToMinimizeStalling = false
        observer = copy?.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.2, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.time = t.seconds
                guard self.playing, !self.syncing, let o = self.original else { return }
                let drift = o.currentTime().seconds - t.seconds
                if abs(drift) > 0.25 {
                    self.startTogether()
                } else if abs(drift) > 0.012 {
                    o.rate = Float(min(max(1 - drift * 1.5, 0.9), 1.1))
                } else if o.rate != 1 {
                    o.rate = 1
                }
            }
        }
        startTogether()
    }

    private var syncing = false
    private var resumeAfterScrub: Task<Void, Never>?

    /// Both players start at the same position on the same clock tick.
    private func startTogether() {
        guard let c = copy else { return }
        syncing = true
        c.pause(); original?.pause()
        let t = c.currentTime()
        let group = DispatchGroup()
        for p in [c, original].compactMap({ $0 }) {
            group.enter()
            p.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero) { _ in group.leave() }
        }
        group.notify(queue: .main) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                // v0.10.1 used setRate(_:time:atHostTime:), which can raise an exception (crash) when an item
                // isn't fully ready. Plain play() on both in the same tick is safe; the drift nudging does the rest.
                c.play()
                self.original?.play()
                self.playing = true
                self.syncing = false
            }
        }
    }

    func togglePlay() {
        if playing {
            copy?.pause(); original?.pause()
            playing = false
        } else {
            startTogether()
        }
    }

    func seek(to seconds: Double) {
        let t = CMTime(seconds: seconds, preferredTimescale: 600)
        time = seconds
        let wasPlaying = playing || resumeAfterScrub != nil
        copy?.pause(); original?.pause()
        playing = false
        copy?.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
        original?.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
        resumeAfterScrub?.cancel()
        resumeAfterScrub = nil
        if wasPlaying {
            resumeAfterScrub = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled else { return }
                self.resumeAfterScrub = nil
                self.startTogether()
            }
        }
    }

    func stop() {
        copy?.pause()
        original?.pause()
        if let observer { copy?.removeTimeObserver(observer) }
        observer = nil
        playing = false
    }

    private static func playerItem(for asset: PHAsset) async -> AVPlayerItem? {
        await withCheckedContinuation { cont in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            options.version = .current
            PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in
                cont.resume(returning: item)
            }
        }
    }
}
