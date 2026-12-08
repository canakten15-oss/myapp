import Photos
import SwiftUI

/// Experimental (Settings → Photos): what's in the photo library by type, and what HEIC could free.
/// Only counts; nothing is changed.
struct PhotoOverviewCard: View {
    @EnvironmentObject private var model: LibraryViewModel
    @Environment(\.theme) private var theme

    var body: some View {
        Panel(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Photos", systemImage: "photo.on.rectangle")
                        .font(.subheadline.weight(.bold))
                    Spacer()
                    Text("Test").font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8).frame(height: 22)
                        .background(Palette.surface2, in: Capsule())
                        .foregroundStyle(Palette.secondary)
                }
                if let p = model.photoScanProgress {
                    ProgressView(value: p) { Text("Counting photos…").font(.caption) }
                } else if let s = model.photoStats {
                    Text("\(s.totalCount) photos · \(Format.bytes(s.totalBytes))")
                        .font(.footnote).foregroundStyle(Palette.secondary)
                    ForEach(PhotoKind.allCases) { kind in
                        if let g = s.groups[kind], g.count > 0 {
                            PhotoKindRow(kind: kind, group: g, total: s.totalBytes)
                        }
                    }
                    if s.liveCount > 0 {
                        Text("Live Photos: \(s.liveCount) short videos · \(Format.bytes(s.liveVideoBytes))")
                            .font(.caption2).foregroundStyle(Palette.secondary)
                    }
                    if s.skippedCount > 0 {
                        Text("Edited and Portrait photos are skipped: \(s.skippedCount) · \(Format.bytes(s.skippedBytes))")
                            .font(.caption2).foregroundStyle(Palette.secondary)
                    }
                    HStack(alignment: .firstTextBaseline) {
                        Text("As HEIC, about").font(.subheadline)
                        Text(Format.bytes(s.potentialSavings)).font(.slashNumber(26)).foregroundStyle(theme.text)
                        Text("could be freed").font(.subheadline)
                    }
                    Button("Count again") { Task { await model.scanPhotos() } }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.text)
                    PhotoActions()
                }
            }
            .foregroundStyle(Palette.text)
        }
        .accessibilityIdentifier("photoOverview")
    }
}

private struct PhotoKindRow: View {
    @Environment(\.theme) private var theme
    let kind: PhotoKind
    let group: PhotoStats.Group
    let total: Int64

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(kind.label).font(.footnote.weight(.semibold))
                Spacer()
                Text("\(group.count) · \(Format.bytes(group.bytes))").font(.footnote.monospacedDigit())
                    .foregroundStyle(Palette.secondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.track)
                    Capsule().fill(kind.estimatedSavings > 0 ? theme.color : Palette.stroke)
                        .frame(width: max(4, geo.size.width * Double(group.bytes) / Double(max(total, 1))))
                }
            }
            .frame(height: 6)
        }
    }
}


struct Thumbnail: View {
    let asset: PHAsset?
    var size: CGFloat = 64
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Palette.surface2
            if let image { Image(uiImage: image).resizable().scaledToFill() }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onAppear {
            guard image == nil, let asset else { return }
            PhotoLibraryService.thumbnail(for: asset, size: CGSize(width: size * 3, height: size * 3)) { image = $0 }
        }
    }
}

/// Fills its frame with the video's poster image.
struct PosterImage: View {
    let asset: PHAsset?
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Palette.surface2
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                }
            }
            .onAppear {
                guard image == nil, let asset else { return }
                let px = max(geo.size.width, geo.size.height) * 2.5
                PhotoLibraryService.thumbnail(for: asset, size: CGSize(width: px, height: px)) { image = $0 }
            }
        }
    }
}

let tileShape = RoundedRectangle(cornerRadius: 18, style: .continuous)


struct Badge<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 5) { content }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(.black.opacity(0.55), in: Capsule())
    }
}

struct ShrunkTile: View {
    @Environment(\.theme) private var theme
    let record: ShrunkRecord

    var body: some View {
        ZStack {
            PosterImage(asset: PhotoLibraryService.asset(record.copyID))
            LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .center, endPoint: .bottom)
            VStack(alignment: .leading) {
                HStack {
                    Badge {
                        Image(systemName: record.originalDeleted ? "checkmark.seal.fill" : "play.fill")
                        Text(record.originalDeleted ? "Done" : "Compare")
                    }
                    Spacer()
                    Text(verbatim: "−\(record.savedPercent)%")
                        .font(.slashNumber(20))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8).frame(height: 26)
                        .background(theme.color, in: Capsule())
                }
                Spacer()
                Text("\(Format.bytes(record.inputBytes)) → \(Format.bytes(record.outputBytes))")
                    .font(.slashNumber(20)).foregroundStyle(.white)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text(record.originalDeleted ? "\(record.level) · original deleted"
                                            : "\(record.level) · original still in library")
                    .font(.caption2).foregroundStyle(.white.opacity(0.8))
                if record.lostFeature != nil {
                    Text("Original kept: copy not recognised as \(record.kind ?? "")")
                        .font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                }
                if (record.droppedAudio ?? 0) > 0 {
                    Text("Stereo sound · spatial audio removed")
                        .font(.caption2).foregroundStyle(.white.opacity(0.8))
                }
            }
            .padding(10)
        }
        .frame(height: 214)
        .clipShape(tileShape)
        .contentShape(tileShape)
    }
}

struct RejectedTile: View {
    @EnvironmentObject private var model: LibraryViewModel
    @Environment(\.theme) private var theme
    let record: RejectedRecord

    var body: some View {
        ZStack {
            PosterImage(asset: PhotoLibraryService.asset(record.originalID)).opacity(0.45)
            LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 4) {
                Spacer()
                Text(Format.bytes(record.fileSize)).font(.slashNumber(24)).foregroundStyle(.white)
                Text(record.reason).font(.caption2).foregroundStyle(.white.opacity(0.8)).lineLimit(2)
                Button { model.retry(record) } label: {
                    Text("Try again")
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background(Palette.surface2, in: Capsule())
                        .foregroundStyle(theme.text)
                }
                .buttonStyle(.plain)
            }
            .padding(10)
        }
        .frame(height: 214)
        .clipShape(tileShape)
    }
}

struct StatusLine: View {
    let status: ItemStatus

    var body: some View {
        switch status {
        case .pending, .done:
            EmptyView()
        case .working(let phase, let p):
            VStack(alignment: .leading, spacing: 3) {
                ProgressView(value: p)
                Text(phase.label).font(.caption2)
            }
            .foregroundStyle(.white)
        case .skipped(let reason):
            Label(reason, systemImage: "minus.circle").font(.caption2).foregroundStyle(.white.opacity(0.85)).lineLimit(2)
        case .failed(let reason):
            Label(reason, systemImage: "exclamationmark.triangle").font(.caption2).foregroundStyle(.orange).lineLimit(2)
        }
    }
}


// MARK: - Access

struct AccessView: View {
    @EnvironmentObject private var model: LibraryViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Spacer()
            SlashWordmark(size: 40)
            Text("Slash the size. Keep the shot.").font(.slashDisplay(36))
            Text("Slash makes smaller copies of your biggest videos on this iPhone. Nothing is uploaded, and nothing is deleted without your confirmation.")
                .foregroundStyle(Palette.secondary)
            Spacer()
            Button("Allow access to videos") { Task { await model.requestAccess() } }
                .buttonStyle(SlashButtonStyle())
                .accessibilityIdentifier("allowAccess")
        }
        .foregroundStyle(Palette.text)
        .padding(28)
    }
}

struct DeniedView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Spacer()
            SlashWordmark()
            Text("No access to your library").font(.slashDisplay(30))
            Text("Allow full access in Settings to find and shrink large videos.")
                .foregroundStyle(Palette.secondary)
            Spacer()
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(SlashButtonStyle())
        }
        .foregroundStyle(Palette.text)
        .padding(28)
    }
}
