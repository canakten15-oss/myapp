import SwiftUI

/// Three pages before the photo-access question, each with a small live demo:
/// a video being slashed (size rolls down) · nothing leaves the iPhone · the compare split.
struct OnboardingView: View {
    var onDone: () -> Void
    @Environment(\.theme) private var theme
    @State private var page = 0

    private struct Page: Identifiable {
        let id: Int
        let title: LocalizedStringKey
        let text: LocalizedStringKey
    }

    private let pages: [Page] = [
        Page(id: 0, title: "Slash the size. Keep the shot.",
             text: "Slash makes smaller copies of your biggest videos, often half the size or less, with no visible difference on your iPhone."),
        Page(id: 1, title: "Nothing leaves your iPhone",
             text: "Every video is compressed on this iPhone. Nothing is uploaded, there is no account, and HDR, date, place and albums are kept."),
        Page(id: 2, title: "You decide",
             text: "Nothing is selected for you. A copy that looks worse is thrown away. Originals are only deleted after you've watched the copy and confirmed. Free: a small ad only appears while it works."),
    ]

    var body: some View {
        VStack(spacing: 20) {
            SlashWordmark().padding(.top, 12)
            TabView(selection: $page) {
                ForEach(pages) { p in
                    VStack(spacing: 22) {
                        Group {
                            switch p.id {
                            case 0: SlashDemo()
                            case 1: PrivacyDemo()
                            default: SplitDemo()
                            }
                        }
                        .frame(height: 230)
                        .padding(.horizontal, 8)
                        Text(p.title).font(.slashDisplay(32)).multilineTextAlignment(.center)
                        Text(p.text).font(.callout).foregroundStyle(Palette.secondary).multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 28)
                    .tag(p.id)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))

            Button {
                if page < pages.count - 1 { withAnimation { page += 1 } } else { onDone() }
            } label: {
                Text(page < pages.count - 1 ? "Next" : "Get started")
            }
            .buttonStyle(SlashButtonStyle())
            .padding(.horizontal, 24)
            .accessibilityIdentifier(page < pages.count - 1 ? "onboardingNext" : "onboardingDone")

            Button("Skip") { onDone() }
                .font(.subheadline)
                .padding(.bottom, 8)
                .foregroundStyle(Palette.secondary)
                .accessibilityIdentifier("onboardingSkip")
        }
        .foregroundStyle(Palette.text)
    }
}

/// A made-up "video" (gradient scene) for the demos: no real photos needed before access.
private struct DemoScene: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0x2B3A67), Color(hex: 0x0E1A2B)], startPoint: .top, endPoint: .bottom)
            Circle().fill(Color(hex: 0xF4B860)).frame(width: 70).offset(x: 60, y: -40).blur(radius: 1)
            Path { p in
                p.move(to: CGPoint(x: 0, y: 170)); p.addLine(to: CGPoint(x: 90, y: 110))
                p.addLine(to: CGPoint(x: 160, y: 150)); p.addLine(to: CGPoint(x: 250, y: 90))
                p.addLine(to: CGPoint(x: 400, y: 160)); p.addLine(to: CGPoint(x: 400, y: 300)); p.addLine(to: CGPoint(x: 0, y: 300))
            }
            .fill(Color(hex: 0x16223A))
        }
    }
}

/// Page 1: the slash runs across, the size rolls 4.3 GB → 1.7 GB, again and again.
private struct SlashDemo: View {
    @Environment(\.theme) private var theme
    @State private var progress = 0.0
    @State private var size: Double = 4_300_000_000
    @State private var landed = false

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            DemoScene().saturation(0.3).brightness(-0.25)
            DemoScene().mask(SlashCut(progress: progress, slant: 0.3))
            SlashEdge(progress: progress, slant: 0.3).stroke(Color.white, lineWidth: 3)
                .shadow(color: theme.text, radius: 8)
            HStack(alignment: .lastTextBaseline, spacing: 8) {
                RollingValue(value: size, duration: 1.2, font: .slashNumber(44), color: .white, format: Format.bytesD)
                if landed {
                    Text(verbatim: "−60%").font(.slashNumber(20)).foregroundStyle(.white)
                        .padding(.horizontal, 8).frame(height: 28)
                        .background(theme.color, in: Capsule())
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(16)
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .task {
            while !Task.isCancelled {
                progress = 0; size = 4_300_000_000; landed = false
                withAnimation(.easeInOut(duration: 2.2)) { progress = 1 }
                try? await Task.sleep(nanoseconds: 2_300_000_000)
                size = 1_720_000_000
                try? await Task.sleep(nanoseconds: 1_300_000_000)
                withAnimation(.spring(duration: 0.35, bounce: 0.3)) { landed = true }
                try? await Task.sleep(nanoseconds: 1_800_000_000)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Page 2: the phone keeps everything; the cloud stays slashed out.
private struct PrivacyDemo: View {
    @Environment(\.theme) private var theme
    @State private var cut = false

    var body: some View {
        HStack(spacing: 36) {
            ZStack {
                RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(Palette.text, lineWidth: 4)
                    .frame(width: 104, height: 190)
                VStack(spacing: 8) {
                    Image(systemName: "film.stack.fill").font(.system(size: 34))
                    Image(systemName: "lock.fill").font(.system(size: 22)).foregroundStyle(theme.text)
                }
            }
            ZStack {
                Image(systemName: "icloud.and.arrow.up").font(.system(size: 64, weight: .semibold))
                    .foregroundStyle(Palette.secondary.opacity(0.6))
                Rectangle().fill(theme.text)
                    .frame(width: 8, height: cut ? 120 : 0)
                    .rotationEffect(.degrees(24))
                    .shadow(color: theme.color, radius: 6)
            }
            .frame(width: 110, height: 120)
        }
        .task {
            while !Task.isCancelled {
                withAnimation(.spring(duration: 0.5, bounce: 0.2)) { cut = true }
                try? await Task.sleep(nanoseconds: 2_600_000_000)
                withAnimation(.easeOut(duration: 0.3)) { cut = false }
                try? await Task.sleep(nanoseconds: 700_000_000)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Page 3: the compare split sweeping back and forth: copy and original look the same.
private struct SplitDemo: View {
    @State private var split = 0.3

    var body: some View {
        ZStack {
            DemoScene()
            DemoScene().saturation(1.15).mask(DemoSplit(fraction: split))
            DemoSplit(fraction: split, edgeOnly: true).stroke(Color.white, lineWidth: 3)
            VStack {
                HStack {
                    Badge { Text("Copy") }
                    Spacer()
                    Badge { Text("Original") }
                }
                Spacer()
            }
            .padding(10)
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .onAppear { withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true)) { split = 0.7 } }
        .accessibilityHidden(true)
    }
}

private struct DemoSplit: Shape {
    var fraction: Double
    var edgeOnly = false
    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }
    func path(in r: CGRect) -> Path {
        let x = r.width * fraction, run = r.height * 0.15
        var p = Path()
        if edgeOnly {
            p.move(to: CGPoint(x: x + run, y: 0)); p.addLine(to: CGPoint(x: x - run, y: r.height))
        } else {
            p.move(to: .zero); p.addLine(to: CGPoint(x: x + run, y: 0))
            p.addLine(to: CGPoint(x: x - run, y: r.height)); p.addLine(to: CGPoint(x: 0, y: r.height)); p.closeSubpath()
        }
        return p
    }
}
