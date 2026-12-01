import SwiftUI

/// Numbers that roll like an odometer: every digit is a little wheel that turns to its new value.
/// Thin and calm: no bounce, edges fade so the turning digits look soft. Non-digits (",", "GB", "%") just sit.
struct Odometer: View {
    let text: String
    var font: Font
    var color: Color = Palette.text

    var body: some View {
        HStack(spacing: 0) {
            // ids count from the right, so the units stay put when a number gets a digit longer
            ForEach(chars, id: \.id) { c in
                if let d = c.ch.wholeNumberValue, c.ch.isASCII {
                    DigitWheel(digit: d)
                } else {
                    Text(verbatim: String(c.ch))
                }
            }
        }
        .font(font)
        .monospacedDigit()
        .foregroundStyle(color)
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: text))
    }

    private var chars: [(id: Int, ch: Character)] {
        let a = Array(text)
        return a.enumerated().map { (a.count - $0.offset, $0.element) }
    }
}

private struct DigitWheel: View {
    let digit: Int

    var body: some View {
        Text(verbatim: "0").hidden()
            .overlay {
                GeometryReader { g in
                    VStack(spacing: 0) {
                        ForEach(0..<10, id: \.self) { n in
                            Text(verbatim: "\(n)").frame(height: g.size.height)
                        }
                    }
                    .offset(y: -CGFloat(digit) * g.size.height)
                }
            }
            .clipped()
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                         .init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .animation(.spring(duration: 0.5, bounce: 0), value: digit)
    }
}

/// A value that counts smoothly to its new target (fast first, slow at the end) and shows it as an odometer.
/// `ticks`: light haptic ticks while counting, a firm one when it lands.
struct RollingValue: View {
    let value: Double
    var duration: Double = 0.8
    var font: Font
    var color: Color = Palette.text
    var ticks = false
    let format: (Double) -> String

    @State private var shown: Double?
    @State private var task: Task<Void, Never>?

    var body: some View {
        Odometer(text: format(shown ?? value), font: font, color: color)
            .onChange(of: value) { old, new in run(from: shown ?? old, to: new) }
            .onDisappear { task?.cancel() }
    }

    private func run(from: Double, to: Double) {
        task?.cancel()
        guard from != to else { shown = to; return }
        task = Task { @MainActor in
            let start = Date()
            let tick = UISelectionFeedbackGenerator()
            tick.prepare()
            var frame = 0
            while !Task.isCancelled {
                let t = min(Date().timeIntervalSince(start) / duration, 1)
                let eased = 1 - pow(1 - t, 3)   // fast first, slows down towards the end
                shown = from + (to - from) * eased
                frame += 1
                if ticks && frame % 4 == 0 && t < 0.95 { tick.selectionChanged() }
                if t >= 1 { break }
                try? await Task.sleep(nanoseconds: 33_000_000)
            }
            if ticks && !Task.isCancelled { UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 1) }
        }
    }
}

/// Plays a RollingValue from `from` to `to` once when it appears (for reveals).
struct RevealValue: View {
    let from: Double
    let to: Double
    var duration: Double = 1.6
    var delay: Double = 0
    var font: Font
    var color: Color = Palette.text
    var ticks = false
    let format: (Double) -> String
    var onLanded: (() -> Void)? = nil

    @State private var target: Double?

    var body: some View {
        RollingValue(value: target ?? from, duration: duration, font: font, color: color, ticks: ticks, format: format)
            .task {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                target = to
                try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
                onLanded?()
            }
    }
}

extension Format {
    /// Bytes as a Double, for rolling values.
    static func bytesD(_ v: Double) -> String { bytes(Int64(max(v, 0))) }
}
