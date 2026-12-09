import AppKit
import SwiftUI

/// Mac pilot for archives on a NAS (working name). Shares the compressor with the iPhone app.
///
/// Command line (used by CI and for unattended runs):
///   SlashArchive --source /Volumes/Archiv/2019 --target /Volumes/Archiv-klein/2019 [--quality max]
@main
struct ArchiveMain {
    static func main() {
        let args = CommandLine.arguments
        if let s = value("--source", in: args), let t = value("--target", in: args) {
            Task { @MainActor in
                let engine = ArchiveEngine()
                engine.echo = true
                engine.source = URL(fileURLWithPath: s, isDirectory: true)
                engine.target = URL(fileURLWithPath: t, isDirectory: true)
                if value("--quality", in: args) == "max" { engine.quality = .maxSavings }
                engine.start()
                await engine.wait()
                exit(0)
            }
            dispatchMain()
        }
        ArchiveApp.main()
    }

    static func value(_ flag: String, in args: [String]) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
}

struct ArchiveApp: App {
    @StateObject private var engine = ArchiveEngine()

    var body: some Scene {
        Window("Slash Archive", id: "main") {
            ArchiveView(engine: engine)
                .frame(minWidth: 720, minHeight: 560)
                .preferredColorScheme(.dark)
        }
        .windowResizability(.contentMinSize)
    }
}

struct ArchiveView: View {
    @ObservedObject var engine: ArchiveEngine
    private let blue = Color(red: 0x1F / 255, green: 0x57 / 255, blue: 0xB5 / 255)

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                Text("Slash Archive").font(.system(size: 28, weight: .heavy))
                Text("pilot").font(.caption.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(blue.opacity(0.35), in: Capsule())
                Spacer()
                Text("Originals are only read. Nothing is ever changed or deleted.")
                    .font(.callout).foregroundStyle(.secondary)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    folderRow("Originals", engine.source) { engine.source = $0 }
                    folderRow("Smaller copies", engine.target) { engine.target = $0 }
                    Picker("Level", selection: $engine.quality) {
                        Text("Best quality (recommended for archives)").tag(CompressionQuality.bestQuality)
                        Text("Max savings").tag(CompressionQuality.maxSavings)
                    }
                    .pickerStyle(.radioGroup)
                    .disabled(busy)
                }
                .padding(6)
            }

            if let warning = sameFolderWarning {
                Label(warning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }

            HStack {
                Button(busy ? "Stop" : "Start") { busy ? engine.stop() : engine.start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!busy && (engine.source == nil || engine.target == nil || sameFolderWarning != nil))
                    .controlSize(.large)
                Text(statusText).foregroundStyle(.secondary)
            }

            if engine.state != .idle { progress }

            List(engine.log) { e in
                HStack {
                    Image(systemName: e.outputBytes == nil ? "minus.circle" : "checkmark.circle.fill")
                        .foregroundStyle(e.outputBytes == nil ? Color.secondary : blue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.relPath).lineLimit(1).truncationMode(.middle)
                        Text(e.note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if let out = e.outputBytes {
                        Text("\(Format.bytes(e.inputBytes)) → \(Format.bytes(out))").monospacedDigit()
                    }
                }
            }
            .listStyle(.inset)
            .overlay { if engine.log.isEmpty { Text("Results appear here").foregroundStyle(.tertiary) } }

            Text("Report: <copies>/.slash/report-<this Mac>.csv · several Macs can run on the same folders at once")
                .font(.caption).foregroundStyle(.tertiary)
        }
        .padding(24)
        .tint(blue)
    }

    private var busy: Bool { engine.state == .running || engine.state == .scanning || engine.state == .stopping }

    private var sameFolderWarning: String? {
        guard let s = engine.source?.standardizedFileURL.path, let t = engine.target?.standardizedFileURL.path
        else { return nil }
        if s == t || t.hasPrefix(s + "/") { return "Copies must go to a different folder, outside the originals." }
        return nil
    }

    private var statusText: String {
        switch engine.state {
        case .idle: return ""
        case .scanning: return "Looking for videos…"
        case .running: return "Working · Mac stays awake"
        case .stopping: return "Stopping…"
        case .finished: return "Finished"
        }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProgressView(value: engine.totalBytes > 0 ? Double(engine.doneBytes) / Double(engine.totalBytes) : 0)
            HStack {
                Text("\(engine.doneFiles) of \(engine.totalFiles) files · \(Format.bytes(engine.doneBytes)) of \(Format.bytes(engine.totalBytes))")
                Spacer()
                if engine.inBytes > 0 {
                    Text("Saved \(Format.bytes(engine.inBytes - engine.outBytes)) (−\(Int(Double(engine.inBytes - engine.outBytes) / Double(engine.inBytes) * 100))%)")
                        .fontWeight(.semibold)
                }
            }
            .monospacedDigit()
            if !engine.current.isEmpty {
                HStack {
                    Text(engine.current).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(engine.phase).foregroundStyle(.secondary)
                }
                .font(.callout)
                ProgressView(value: engine.fraction).controlSize(.small)
            }
        }
    }

    private func folderRow(_ title: String, _ url: URL?, set: @escaping (URL) -> Void) -> some View {
        HStack {
            Text(title).frame(width: 120, alignment: .leading)
            Text(url?.path ?? "Not chosen").lineLimit(1).truncationMode(.middle)
                .foregroundStyle(url == nil ? .secondary : .primary)
            Spacer()
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.canCreateDirectories = true
                if panel.runModal() == .OK, let u = panel.url { set(u) }
            }
            .disabled(busy)
        }
    }
}
