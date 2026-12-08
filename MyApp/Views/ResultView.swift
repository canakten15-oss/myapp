import Photos
import SwiftUI

// MARK: - Result screen after a batch: watch first, then share or delete (full screen)

struct ResultScreen: View {
    @EnvironmentObject private var model: LibraryViewModel
    @Environment(\.theme) private var theme
    let result: LibraryViewModel.BatchResult
    @State private var compare: ShrunkRecord?
    @State private var shareImage: Image?
    @State private var appeared = false

    private var records: [ShrunkRecord] {
        let ids = Set(result.shrunkIDs)
        return model.shrunk.filter { ids.contains($0.originalID) }
    }
    private var before: Int64 { records.reduce(0) { $0 + $1.inputBytes } }
    private var after: Int64 { records.reduce(0) { $0 + $1.outputBytes } }

    var body: some View {
        ZStack(alignment: .bottom) {
            Palette.background.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        SlashWordmark(size: 22)
                        Spacer()
                        Button { close() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 15, weight: .bold))
                                .frame(width: 40, height: 40)
                                .background(Palette.surface2, in: Circle())
                                .foregroundStyle(Palette.text)
                        }
                        .accessibilityLabel("Later")
                    }
                    if result.shrunkIDs.isEmpty {
                        Text("Nothing to save this time").font(.slashDisplay(34)).padding(.top, 20)
                    } else {
                        Text("\(result.shrunkIDs.count) videos slashed · ready to free")
                            .font(.subheadline).foregroundStyle(Palette.secondary)
                        RevealValue(from: 0, to: Double(result.savedBytes), duration: 1.4, delay: 0.3,
                                    font: .slashNumber(84), color: theme.text, ticks: true, format: Format.bytesD)
                            .lineLimit(1).minimumScaleFactor(0.5)
                        ShrinkBar(before: before, after: appeared ? after : before, height: 40)
                        Text("Watch the copies first. They're in your library with the same date, place and albums.")
                            .font(.subheadline)
                            .foregroundStyle(Palette.secondary)
                    }
                    let spatial = records.filter { ($0.droppedAudio ?? 0) > 0 }.count
                    if spatial > 0 {
                        Label("\(spatial) copies have normal stereo sound instead of spatial audio. Keep the original if you need spatial audio.",
                              systemImage: "speaker.wave.2")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    if result.rejectedCount + result.failedCount > 0 {
                        Text("\(result.rejectedCount + result.failedCount) kept as they are (see “Can't shrink”).")
                            .font(.footnote)
                            .foregroundStyle(Palette.secondary)
                    }
                    ForEach(records) { r in
                        Button { compare = r } label: { ResultRow(record: r) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("compareButton")
                    }
                    Spacer(minLength: 150)
                }
                .padding(20)
            }
            .scrollIndicators(.hidden)

            bottomBar
        }
        .foregroundStyle(Palette.text)
        .sheet(item: $compare) { r in CompareView(originalID: r.originalID, copyID: r.copyID) }
        .task {
            withAnimation(.spring(duration: 1.2).delay(0.4)) { appeared = true }
            guard !result.shrunkIDs.isEmpty else { return }
            var thumbs: [UIImage] = []
            for r in records.prefix(5) {
                if let a = PhotoLibraryService.asset(r.copyID), let img = await Self.thumb(a) { thumbs.append(img) }
            }
            shareImage = ShareCard(savedBytes: result.savedBytes, count: result.shrunkIDs.count, theme: theme,
                                   before: before, after: after, thumbnails: thumbs).render()
        }
    }

    /// Fixed at the bottom: never scrolls away.
    private var bottomBar: some View {
        VStack(spacing: 8) {
            if !result.shrunkIDs.isEmpty {
                HStack(spacing: 10) {
                    if let image = shareImage {
                        ShareLink(item: image, preview: SharePreview("I freed \(Format.bytes(result.savedBytes)) with Slash", image: image)) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 20, weight: .semibold))
                                .frame(width: 56, height: 56)
                                .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .foregroundStyle(Palette.text)
                        }
                        .accessibilityLabel("Share")
                    }
                    Button {
                        Task { await model.deleteOriginals(result.shrunkIDs) }
                    } label: {
                        Text("Delete \(result.shrunkIDs.count) originals")
                    }
                    .buttonStyle(SlashButtonStyle())
                    .accessibilityIdentifier("deleteOriginals")
                }
                Text("iOS asks you to confirm. Deleted videos stay in “Recently Deleted” for 30 days.")
                    .font(.caption2)
                    .foregroundStyle(Palette.secondary)
            }
            Button { close() } label: {
                Text("Later").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.secondary)
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .background(
            LinearGradient(colors: [Palette.background.opacity(0), Palette.background, Palette.background],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .bottom)
        )
    }

    private func close() { withAnimation { model.batchResult = nil } }

    private static func thumb(_ asset: PHAsset) async -> UIImage? {
        await withCheckedContinuation { cont in
            let o = PHImageRequestOptions()
            o.deliveryMode = .highQualityFormat
            o.isNetworkAccessAllowed = true
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 400, height: 400),
                                                  contentMode: .aspectFill, options: o) { img, _ in cont.resume(returning: img) }
        }
    }
}

private struct ResultRow: View {
    @Environment(\.theme) private var theme
    let record: ShrunkRecord

    var body: some View {
        HStack(spacing: 12) {
            Thumbnail(asset: PhotoLibraryService.asset(record.copyID), size: 64)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(Format.bytes(record.inputBytes)) → \(Format.bytes(record.outputBytes))")
                    .font(.slashNumber(21))
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text(verbatim: "−\(record.savedPercent)%").font(.caption.weight(.bold)).foregroundStyle(theme.text)
            }
            Spacer()
            Label("Compare", systemImage: "play.fill")
                .font(.subheadline.weight(.bold))
                .padding(.horizontal, 14).frame(height: 38)
                .background(Palette.surface2, in: Capsule())
                .foregroundStyle(theme.text)
        }
        .padding(10)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

// MARK: - Delete celebration (≥ 1 GB freed)

struct CelebrationView: View {
    @Environment(\.theme) private var theme
    let freed: Int64
    let onDone: () -> Void
    @State private var cut = false
    @State private var capacity = StorageBar.read()

    var body: some View {
        ZStack {
            Palette.background.opacity(0.96).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 20) {
                Spacer()
                SlashMark(size: 54)
                Text("Freed").font(.title3.weight(.semibold)).foregroundStyle(Palette.secondary)
                RevealValue(from: 0, to: Double(freed), duration: 1.8, delay: 0.2,
                            font: .slashNumber(96), color: theme.text, ticks: true, format: Format.bytesD)
                    .lineLimit(1).minimumScaleFactor(0.5)
                if let c = capacity, c.total > 0 {
                    // the iPhone's storage shrinking live
                    let usedBefore = Double(c.total - c.free + freed)
                    let usedAfter = Double(c.total - c.free)
                    VStack(alignment: .leading, spacing: 6) {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Palette.track)
                                Capsule().fill(theme.color)
                                    .frame(width: geo.size.width * CGFloat((cut ? usedAfter : usedBefore) / Double(c.total)))
                            }
                        }
                        .frame(height: 14)
                        Text("iPhone storage: \(Format.bytes(c.free)) free now")
                            .font(.footnote).foregroundStyle(Palette.secondary)
                    }
                }
                Spacer()
                Button("Nice") { onDone() }
                    .buttonStyle(SlashButtonStyle())
                    .accessibilityIdentifier("celebrationDone")
            }
            .padding(28)
            .foregroundStyle(Palette.text)
        }
        .task {
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
            BackgroundRunner.shared.playFinished()
            try? await Task.sleep(nanoseconds: 600_000_000)
            withAnimation(.spring(duration: 1.6)) { cut = true }
        }
    }
}

// MARK: - Shrunk tab: detail card

struct ShrunkDetail: View {
    @EnvironmentObject private var model: LibraryViewModel
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    let record: ShrunkRecord
    @State private var compare = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PosterImage(asset: PhotoLibraryService.asset(record.copyID))
                .frame(height: 220)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    Text(verbatim: "−\(record.savedPercent)%")
                        .font(.slashNumber(22)).foregroundStyle(.white)
                        .padding(.horizontal, 10).frame(height: 32)
                        .background(theme.color, in: Capsule())
                        .padding(10)
                }
            Text("\(Format.bytes(record.inputBytes)) → \(Format.bytes(record.outputBytes))").font(.slashNumber(34))
            ShrinkBar(before: record.inputBytes, after: record.outputBytes, height: 34)
            VStack(spacing: 8) {
                row("Level", record.level)
                if let s = record.score { row("Quality score", String(format: "%.3f", s)) }
                row("Slashed", record.date.formatted(date: .abbreviated, time: .shortened))
                row("Original", record.originalDeleted ? String(localized: "deleted") : String(localized: "still in library"))
                if (record.droppedAudio ?? 0) > 0 { row("Sound", String(localized: "Stereo · spatial audio removed")) }
                if let kind = record.kind { row("Kind", kind) }
                if let lost = record.lostFeature { row("Kept original", lost) }
            }
            Spacer()
            HStack(spacing: 10) {
                Button { compare = true } label: {
                    Label("Compare", systemImage: "play.fill").font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .background(Palette.surface2, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.text)
                if !record.originalDeleted {
                    Button {
                        Task { await model.deleteOriginals([record.originalID]); dismiss() }
                    } label: { Text("Delete original") }
                        .buttonStyle(SlashButtonStyle())
                }
            }
        }
        .padding(20)
        .foregroundStyle(Palette.text)
        .background(Palette.background.ignoresSafeArea())
        .presentationDetents([.large])
        .sheet(isPresented: $compare) { CompareView(originalID: record.originalID, copyID: record.copyID) }
    }

    private func row(_ label: LocalizedStringKey, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(Palette.secondary)
            Spacer()
            Text(verbatim: value).fontWeight(.semibold)
        }
        .font(.subheadline)
    }
}

// MARK: - First wow: right after photo access, once

struct FirstWowView: View {
    @EnvironmentObject private var model: LibraryViewModel
    @Environment(\.theme) private var theme
    let onDone: () -> Void
    @State private var landed = false

    var body: some View {
        ZStack {
            Palette.background.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 18) {
                Spacer()
                SlashWordmark(size: 30)
                Text("Slash could free").font(.title2.weight(.semibold)).foregroundStyle(Palette.secondary)
                RevealValue(from: 0, to: Double(model.potentialSavings), duration: 2.0, delay: 0.4,
                            font: .slashNumber(100), color: theme.text, ticks: true, format: Format.bytesD) {
                    withAnimation(.spring(duration: 0.5)) { landed = true }
                }
                .lineLimit(1).minimumScaleFactor(0.4)
                Text("in \(model.items.count) videos on this iPhone and in iCloud, without visible loss.")
                    .font(.body).foregroundStyle(Palette.secondary)
                    .opacity(landed ? 1 : 0)
                Spacer()
                Button("Let's go") { onDone() }
                    .buttonStyle(SlashButtonStyle())
                    .opacity(landed ? 1 : 0.3)
                    .accessibilityIdentifier("firstWowDone")
            }
            .padding(28)
            .foregroundStyle(Palette.text)
        }
    }
}
