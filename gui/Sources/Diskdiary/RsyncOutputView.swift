import AppKit
import DiskdiaryCore
import SwiftUI

/// The advanced view of a backup: what rsync is copying, from the log rsync
/// writes itself (`rsync_log = yes`). Works for backups started here and
/// automatic ones alike. Reads only the end of the file, once a second, so a
/// backup of millions of files costs the same as a small one, and rsync
/// never waits for the app.
struct RsyncOutputView: View {
    @Environment(AppModel.self) private var model
    let job: String

    static let lineCount = 200

    @State private var tail: RsyncLog.Tail?
    @State private var loaded = false
    @State private var follow = true

    private var status: JobStatus? { model.status?.jobs.first { $0.name == job } }
    private var run: RunState? { model.runs[job] }
    private var running: Bool { (run != nil && run?.verifying != true) || status?.running == true }
    private var path: String { model.rsyncLogPath(job) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if !model.rsyncLogEnabled {
                notice("rsync's output is not kept",
                       "Turn on \u{201C}Keep rsync's output of each backup\u{201D} in Settings → General. It shows from the next backup.",
                       button: ("Open Settings", { SettingsWindow.show() }))
            }
            if let tail, !tail.lines.isEmpty {
                lines(tail.lines)
            } else if loaded {
                ContentUnavailableView(running ? "Waiting for rsync" : "No rsync output yet", systemImage: "terminal",
                                       description: Text(model.rsyncLogEnabled
                                           ? "It appears here when a backup of \(job) starts."
                                           : "Backups don't keep rsync's output now."))
                    .frame(maxHeight: .infinity)
            } else {
                Spacer()
            }
            footer
        }
        .padding(14)
        .frame(minWidth: 560, minHeight: 360)
        .task(id: path) {
            while !Task.isCancelled {
                let p = path, n = Self.lineCount
                let t = await Task.detached(priority: .utility) { RsyncLog.tail(path: p, lines: n) }.value
                if t != tail { tail = t }
                loaded = true
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("rsync output of \(job)").font(.headline)
                Text(stateLine).font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            if running, let run, run.process != nil {
                Button { model.stop(job) } label: { Label("Stop", systemImage: "stop.fill") }
                    .disabled(run.stopping)
            }
        }
    }

    private var stateLine: String {
        if let run, run.verifying != true { return run.stopping ? "Stopping…" : "Backing up · \(run.detail)" }
        if status?.running == true { return status?.progress.map { "\($0.headline) (started automatically)" } ?? "Backing up (started automatically)" }
        if let m = tail?.modified {
            return "Last backup, finished \(m.formatted(date: .abbreviated, time: .shortened))"
        }
        return "Not backing up"
    }

    private func lines(_ ls: [String]) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(ls.enumerated()), id: \.offset) { i, l in
                        Text(l.isEmpty ? " " : l)
                            .foregroundStyle(color(l))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(l)
                            .id(i)
                    }
                }
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
            .onAppear { if follow { proxy.scrollTo(ls.count - 1, anchor: .bottom) } }
            .onChange(of: ls) { _, new in
                if follow { proxy.scrollTo(new.count - 1, anchor: .bottom) }
            }
        }
    }

    private func color(_ line: String) -> Color {
        switch RsyncLog.kind(line) {
        case .copied: return .primary
        case .deleted: return .orange
        case .error: return .red
        case .other: return .secondary
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Toggle("Follow", isOn: $follow).toggleStyle(.checkbox)
            if let tail {
                Text("Last \(min(tail.lines.count, Self.lineCount)) lines · \(ByteCountFormatter.string(fromByteCount: Int64(tail.size), countStyle: .file))")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                .disabled(tail == nil)
            Button("Open Whole Log") {
                if !SafeOpen.file(path) { Alerts.show(title: "Can't open the log", text: "\(path) isn't a plain file.") }
            }
                .disabled(tail == nil)
        }
        .controlSize(.small)
    }

    private func notice(_ title: String, _ text: String, button: (String, () -> Void)) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(button.0, action: button.1).controlSize(.small)
        }
        .padding(8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
    }
}
