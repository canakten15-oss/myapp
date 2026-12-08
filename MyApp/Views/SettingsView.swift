import SwiftUI

struct SettingsView: View {
    @AppStorage("constantQuality") private var constantQuality = false
    @AppStorage("photosEnabled") private var photosEnabled = false
    @AppStorage("abTest") private var abTest = false
    @AppStorage("keepSpatialAudio") private var keepSpatialAudio = true
    @AppStorage("variantSlowMo") private var variantSlowMo = true
    @AppStorage("variantCinematic") private var variantCinematic = true
    @AppStorage("variantSpatial") private var variantSpatial = true
    @EnvironmentObject private var model: LibraryViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    private let repoURL = URL(string: "https://github.com/canakten15-oss/myapp")!
    private let privacyURL = URL(string: "https://github.com/canakten15-oss/myapp/blob/main/PRIVACY.md")!

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    section("Look", footer: "Try all three. Your choice is kept.") {
                        ThemePicker()
                    }

                    section("Videos", footer: "Each kind has its own check: slo-mo must keep every frame, Cinematic its depth, spatial both eyes. If a copy fails, or Photos doesn't show it as the same kind, the original is kept and never offered for deletion. Edited, time-lapse, Log and shared videos are always skipped.") {
                        VStack(alignment: .leading, spacing: 14) {
                            Stepper(value: $model.minSizeMB, in: 20...2000, step: 20) {
                                Text("Only list videos over \(model.minSizeMB) MB").font(.subheadline)
                            }
                            Divider().overlay(Palette.stroke)
                            Toggle("Slo-mo", isOn: $variantSlowMo).font(.subheadline.weight(.semibold))
                                .accessibilityIdentifier("variantSlowMoToggle")
                            Toggle("Cinematic", isOn: $variantCinematic).font(.subheadline.weight(.semibold))
                                .accessibilityIdentifier("variantCinematicToggle")
                            Toggle("Spatial (3D, iOS 18+)", isOn: $variantSpatial).font(.subheadline.weight(.semibold))
                                .accessibilityIdentifier("variantSpatialToggle")
                        }
                        .tint(theme.color)
                    }

                    section("Lab", badge: true, footer: "Test features. Turn them off and everything about them disappears again.") {
                        VStack(alignment: .leading, spacing: 14) {
                            Toggle(isOn: $photosEnabled) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Photos (experimental)").font(.subheadline.weight(.semibold))
                                    Text("Counts your photos by type and can convert screenshots (PNG), JPEG and ProRAW photos to HEIC, and shrink the video part of Live Photos. Every copy is checked; originals are only deleted after you confirm. Turn it off and everything about photos disappears again.")
                                        .font(.caption).foregroundStyle(Palette.secondary)
                                }
                            }
                            .accessibilityIdentifier("photosToggle")
                            Divider().overlay(Palette.stroke)
                            Toggle(isOn: $constantQuality) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Constant quality (experimental)").font(.subheadline.weight(.semibold))
                                    Text("Instead of a fixed average bitrate, the encoder spends bits where the picture needs them. The same quality check applies. Compress the same video once with and once without, then compare size and score in the test report.")
                                        .font(.caption).foregroundStyle(Palette.secondary)
                                }
                            }
                            .accessibilityIdentifier("constantQualityToggle")
                            Divider().overlay(Palette.stroke)
                            Toggle(isOn: $abTest) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("A/B test (slower)").font(.subheadline.weight(.semibold))
                                    Text("Every video is compressed in both modes (average bitrate and constant quality). The smaller copy that passes the check is kept; both results go into the test report.")
                                        .font(.caption).foregroundStyle(Palette.secondary)
                                }
                            }
                            .accessibilityIdentifier("abTestToggle")
                            Divider().overlay(Palette.stroke)
                            Toggle(isOn: $keepSpatialAudio) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Keep spatial audio (test)").font(.subheadline.weight(.semibold))
                                    Text("Copies the iPhone's spatial audio track unchanged instead of removing it. If that fails, the video is redone without it, as before.")
                                        .font(.caption).foregroundStyle(Palette.secondary)
                                }
                            }
                            .accessibilityIdentifier("spatialAudioToggle")
                        }
                        .tint(theme.color)
                    }

                    section("Test report", footer: "Size, savings, quality score and time for each video. No video content or location.") {
                        NavigationLink {
                            ReportView()
                        } label: {
                            HStack {
                                Text("Test report").font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(verbatim: "\(model.report.count)").foregroundStyle(Palette.secondary)
                                Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(Palette.secondary)
                            }
                        }
                        .accessibilityIdentifier("testReportLink")
                    }

                    section("About") {
                        VStack(alignment: .leading, spacing: 12) {
                            Link("Source code (open source)", destination: repoURL)
                            Link("Privacy policy", destination: privacyURL)
                            if AdService.shared.isEnabled {
                                Button("Ad privacy choices") {
                                    Task { await AdService.shared.showPrivacyOptions() }
                                }
                            }
                            HStack {
                                Text("Version").foregroundStyle(Palette.secondary)
                                Spacer()
                                Text(verbatim: Self.version)
                            }
                        }
                        .font(.subheadline)
                        .foregroundStyle(theme.text)
                    }
                }
                .padding(18)
            }
            .foregroundStyle(Palette.text)
            .background(Palette.background.ignoresSafeArea())
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                        Task { await model.scan() }
                    }
                    .fontWeight(.semibold)
                    .tint(Palette.text)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func section<Content: View>(_ title: LocalizedStringKey, badge: Bool = false, footer: LocalizedStringKey? = nil,
                                         @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(title).font(.slashDisplay(20)).textCase(.uppercase)
                if badge {
                    Text("Test").font(.caption2.weight(.bold))
                        .padding(.horizontal, 7).frame(height: 20)
                        .background(theme.color.opacity(0.25), in: Capsule())
                        .foregroundStyle(theme.text)
                }
            }
            Panel(padding: 14) { content() }
            if let footer {
                Text(footer).font(.caption).foregroundStyle(Palette.secondary)
            }
        }
    }

    static var version: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "-"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "-"
        return "\(v) (\(b))"
    }
}

/// The test report as its own page, so a long list doesn't clutter Settings.
struct ReportView: View {
    @EnvironmentObject private var model: LibraryViewModel
    @State private var confirmClear = false

    var body: some View {
        List {
            if model.report.isEmpty {
                Text("Compress some videos, then share this report.").foregroundStyle(.secondary)
            } else {
                ForEach(Array(model.report.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .padding(.vertical, 2)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Palette.background)
        .navigationTitle("Test report")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !model.report.isEmpty {
                    ShareLink(item: model.reportText) { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel("Share report")
                    Button(role: .destructive) { confirmClear = true } label: { Image(systemName: "trash") }
                        .accessibilityLabel("Clear report")
                }
            }
        }
        .confirmationDialog("Clear the test report?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear report", role: .destructive) { model.clearReport() }
        }
    }
}
