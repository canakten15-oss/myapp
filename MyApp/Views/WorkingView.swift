import Photos
import SwiftUI

// MARK: - Working screen (the only place ads ever appear). Spec: docs/UI_SPEC.md

struct WorkingView: View {
    @EnvironmentObject private var model: LibraryViewModel
    @Environment(\.theme) private var theme
    @ObservedObject private var ads = AdService.shared
    @State private var confirmStop = false
    /// The "size reveal" after a video is done: the card holds the finished video for ~2.4 s.
    @State private var reveal: LibraryViewModel.Finished?
    @State private var revealLanded = false
    @State private var flash = false

    private var current: VideoItem? { model.currentItem }
    private var itemProgress: Double {
        if let current, case .working(_, let p) = current.status { return p }
        return 0
    }
    private var cardItem: VideoItem? {
        if let reveal, let item = model.items.first(where: { $0.id == reveal.id }) { return item }
        return current
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                card
                StepsRow(status: reveal == nil ? current?.status : .done(savedBytes: 0))
                totals
                if let pause = model.pauseText {
                    Label(pause, systemImage: "pause.circle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                QueueStrip()
                Text("Keep Slash open. The screen stays on while it works. If you leave, it continues when you come back.")
                    .font(.caption)
                    .foregroundStyle(Palette.secondary)
                ads_
            }
            .padding(16)
        }
        .scrollIndicators(.hidden)
        .foregroundStyle(Palette.text)
        .confirmationDialog("Stop?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Stop", role: .destructive) { model.cancel() }
                .accessibilityIdentifier("stopConfirm")
            Button("Keep going", role: .cancel) {}
        } message: {
            Text("Finished videos are kept. The current one is thrown away.")
        }
        .onChange(of: model.lastFinished) { _, finished in
            guard let finished else { return }
            reveal = finished
            revealLanded = false
            flash = true
            withAnimation(.easeOut(duration: 0.5).delay(0.1)) { flash = false }
            Task {
                try? await Task.sleep(nanoseconds: 2_600_000_000)
                withAnimation(.spring(duration: 0.5)) { reveal = nil }
            }
        }
    }

    // MARK: parts

    private var header: some View {
        HStack {
            Text("Video \(min(model.batchDone + (reveal == nil ? 1 : 0), model.batchTotal)) of \(model.batchTotal)")
                .font(.slashDisplay(26))
                .textCase(.uppercase)
                .contentTransition(.numericText())
                .accessibilityIdentifier("workingTitle")
            Spacer()
            Button { confirmStop = true } label: {
                Text("Stop")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18).frame(height: 40)
                    .background(Palette.surface2, in: Capsule())
                    .foregroundStyle(Palette.text)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("stopButton")
        }
    }

    private var card: some View {
        let p = reveal == nil ? itemProgress : 1
        return ZStack(alignment: .bottomLeading) {
            if let item = cardItem {
                SlashCard(asset: item.asset, progress: p, flash: flash)
                    .id(item.id)
                    .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                            removal: .scale(scale: 0.3, anchor: .bottomLeading).combined(with: .opacity)))
            } else {
                RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Palette.surface)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .center, endPoint: .bottom)
                .allowsHitTesting(false)

            if let reveal {
                // the size reveal: rolls down with suspense, lands, then the saving pops
                VStack(alignment: .leading, spacing: 6) {
                    RevealValue(from: Double(reveal.before), to: Double(reveal.after), duration: 1.5, delay: 0.25,
                                font: .slashNumber(60), color: .white, ticks: true, format: Format.bytesD) {
                        withAnimation(.spring(duration: 0.35, bounce: 0.3)) { revealLanded = true }
                    }
                    if revealLanded {
                        Text(verbatim: "−\(reveal.before > 0 ? Int((1 - Double(reveal.after) / Double(reveal.before)) * 100) : 0)%")
                            .font(.slashNumber(28))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12).frame(height: 38)
                            .background(theme.color, in: Capsule())
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .padding(16)
            } else {
                Odometer(text: "\(Int(itemProgress * 100))%", font: .slashNumber(64), color: .white)
                    .padding(16)
            }

            if reveal == nil, let item = current {
                VStack {
                    HStack {
                        Spacer()
                        Badge {
                            Text(Format.bytes(item.fileSize))
                            Image(systemName: "arrow.right").font(.caption2.weight(.bold))
                            Text(verbatim: "~" + Format.bytes(Int64(Double(item.fileSize) * (1 - model.quality.typicalSavings))))
                        }
                    }
                    Spacer()
                }
                .padding(12)
            }
        }
        .frame(height: 260)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .animation(.spring(duration: 0.5), value: reveal?.id)
    }

    private var totals: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.track)
                    Capsule().fill(theme.color).frame(width: geo.size.width * model.batchProgress)
                }
            }
            .frame(height: 8)
            .animation(.linear(duration: 0.4), value: model.batchProgress)

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(model.batchDone) of \(model.batchTotal)").font(.footnote.monospacedDigit())
                Text(verbatim: "·").foregroundStyle(Palette.secondary)
                if model.lastBatchSaved > 0 {
                    RollingValue(value: Double(model.lastBatchSaved), duration: 1.2,
                                 font: .footnote.weight(.semibold), color: theme.text, format: Format.bytesD)
                    Text("slashed").font(.footnote).foregroundStyle(theme.text)
                } else {
                    Text("≈ \(Format.bytes(model.batchExpectedSaved)) expected").font(.footnote)
                        .foregroundStyle(Palette.secondary)
                }
                Spacer()
                TimeLeft(seconds: model.etaSeconds)
            }
        }
    }

    @ViewBuilder private var ads_: some View {
        if ads.isEnabled && ads.playAdReady {
            Button { ads.showPlayAd() } label: {
                HStack(spacing: 10) {
                    Image(systemName: "gamecontroller.fill")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Play something while you wait").font(.subheadline.weight(.semibold))
                        Text("Optional ad · compression keeps running").font(.caption).foregroundStyle(Palette.secondary)
                    }
                    Spacer()
                }
                .foregroundStyle(Palette.text)
                .padding(14)
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(theme.color, lineWidth: 2))
            }
            .buttonStyle(.plain)
        }
        if ads.isEnabled {
            VStack(spacing: 4) {
                Text("Advertisement").font(.caption2).foregroundStyle(Palette.secondary)
                WorkingAdBanner().frame(width: 300, height: 250)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

/// The video card: the part the slash has passed is sharp and in colour, the rest dimmed; the slash line glows.
/// The picture zooms in very slowly so it never feels frozen.
struct SlashCard: View {
    @Environment(\.theme) private var theme
    let asset: PHAsset
    let progress: Double
    var flash = false
    @State private var image: UIImage?
    @State private var zoom = 1.0

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Palette.surface2
                if let image {
                    let pic = Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(zoom)
                        .clipped()
                    pic.saturation(0.25).brightness(-0.28)
                    pic.mask(SlashCut(progress: progress, slant: 0.25))
                }
                SlashEdge(progress: progress, slant: 0.25)
                    .stroke(Color.white.opacity(0.95), lineWidth: flash ? 7 : 3)
                    .shadow(color: theme.text.opacity(0.9), radius: flash ? 18 : 8)
                    .opacity(progress > 0.001 && progress < 0.999 || flash ? 1 : 0)
            }
            .animation(.linear(duration: 0.4), value: progress)
        }
        .onAppear {
            let px = CGSize(width: 1200, height: 1200)
            PhotoLibraryService.thumbnail(for: asset, size: px) { image = $0 }
            withAnimation(.linear(duration: 40)) { zoom = 1.08 }
        }
    }
}

/// Test · Slash · Check · Save. The current step fills, finished ones get a check.
struct StepsRow: View {
    @Environment(\.theme) private var theme
    let status: ItemStatus?

    private static let steps: [(LocalizedStringKey, ClosedRange<Double>)] = [
        ("Test", 0...0.10), ("Slash", 0.10...0.85), ("Check", 0.85...0.95), ("Save", 0.95...1),
    ]

    private var p: Double {
        switch status {
        case .working(_, let v): return v
        case .done, .skipped, .failed: return 1
        default: return 0
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Self.steps.indices, id: \.self) { i in
                let (name, range) = Self.steps[i]
                let fill = min(max((p - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1)
                VStack(alignment: .leading, spacing: 5) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Palette.track)
                            Capsule().fill(fill >= 1 ? theme.color : theme.text).frame(width: geo.size.width * fill)
                        }
                    }
                    .frame(height: 4)
                    HStack(spacing: 3) {
                        if fill >= 1 { Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)) }
                        Text(name)
                    }
                    .font(.caption.weight(fill > 0 && fill < 1 ? .bold : .medium))
                    .foregroundStyle(fill > 0 ? Palette.text : Palette.secondary)
                }
                .animation(.easeOut(duration: 0.3), value: fill)
            }
        }
    }
}

/// "~4 min" rolling, "done around 17:42" below. Nothing before the estimate is calm.
struct TimeLeft: View {
    let seconds: Double?

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            if let seconds {
                Odometer(text: Format.eta(seconds), font: .footnote.weight(.semibold), color: Palette.text)
                Text("done around \(Date().addingTimeInterval(seconds).formatted(date: .omitted, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(Palette.secondary)
            } else {
                Text("Estimating…").font(.footnote).foregroundStyle(Palette.secondary)
            }
        }
    }
}

/// All videos of the batch: done ones show −XX %, the current one is highlighted, the rest dimmed.
struct QueueStrip: View {
    @EnvironmentObject private var model: LibraryViewModel
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(model.batchIDs, id: \.self) { id in
                        if let item = model.items.first(where: { $0.id == id }) {
                            QueueThumb(item: item, sizes: model.batchSizes[id]).id(id)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
            .onChange(of: model.currentItem?.id) { _, id in
                if let id { withAnimation(.spring(duration: 0.5)) { proxy.scrollTo(id, anchor: .center) } }
            }
        }
        .accessibilityIdentifier("queueStrip")
    }
}

private struct QueueThumb: View {
    @Environment(\.theme) private var theme
    let item: VideoItem
    let sizes: (Int64, Int64)?

    var body: some View {
        ZStack(alignment: .bottom) {
            Thumbnail(asset: item.asset, size: 64)
                .saturation(item.status.isWorking || sizes != nil ? 1 : 0.2)
                .opacity(item.status.isWorking || item.status.isFinished ? 1 : 0.45)
            if let sizes, sizes.0 > 0 {
                Text(verbatim: "−\(Int((1 - Double(sizes.1) / Double(sizes.0)) * 100))%")
                    .font(.slashNumber(15))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).frame(height: 20)
                    .background(theme.color, in: Capsule())
                    .padding(.bottom, 4)
                    .transition(.scale.combined(with: .opacity))
            } else if case .skipped = item.status {
                Image(systemName: "minus.circle.fill").foregroundStyle(.white).padding(.bottom, 6)
            } else if case .failed = item.status {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).padding(.bottom, 6)
            }
        }
        .frame(width: 64, height: 64)
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(item.status.isWorking ? theme.color : .clear, lineWidth: 3))
        .animation(.spring(duration: 0.4), value: sizes?.1)
    }
}
