import AppKit
import DiskdiaryCore
import SwiftUI

/// A photo import in the menu: where from, how many, Import Now, progress and Stop.
struct PhotosRow: View {
    @Environment(AppModel.self) private var model
    let job: JobStatus
    let now: Int

    private var run: RunState? { model.runs[job.name] }
    private var busy: Bool { model.busyJobs.contains(job.name) }
    private var photos: PhotosJob? { job.photos }
    private var isRunning: Bool { run != nil || model.isRunning(job) }
    /// Its iPhone is connected by USB (Import Now needs it).
    private var iPhoneHere: Bool { ConnectedIPhones.shared.isConnected(photos?.device ?? "") }
    /// The last status showed it running, and it has ended since.
    private var endedSinceStatus: Bool { run == nil && job.running && !model.isRunning(job) }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Circle().fill(dotColor).frame(width: 8, height: 8)
                Image(systemName: "photo.on.rectangle").foregroundStyle(.secondary).font(.caption)
                Text(job.name).fontWeight(.medium)
                Spacer()
                Text(headline).font(.callout).foregroundStyle(.secondary)
                Menu { actions } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("More for this photo import")
            }
            VStack(alignment: .leading, spacing: 6) { details }
                .padding(.leading, 16)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .contextMenu { actions }
        .onAppear { ConnectedIPhones.shared.start() }
    }

    @ViewBuilder private var actions: some View {
        Button("Open Log") { model.openLogs(job: job.name) }
        Button("Show Photos in Finder") { reveal(job.dest) }
        if job.state == "ready" && !isRunning {
            Button("Import Now") { model.backUp(job.name) }.disabled(!iPhoneHere)
        }
        Divider()
        Button("Edit Photo Import…") { SettingsWindow.show() }
    }

    private var dotColor: Color {
        if isRunning { return .blue }
        switch job.state {
        case "ready":
            let r = job.lastResult?.result
            return model.lastErrors[job.name] == nil && r != "failed" && r != "warnings" ? (r == nil ? .gray : .green) : .orange
        case "unavailable": return .gray
        default: return .orange
        }
    }

    private var headline: String {
        if let run { return run.stopping ? "Stopping…" : "Importing…" }
        if endedSinceStatus { return "Import finished" }
        if job.running { return "Importing…" }
        switch job.state {
        case "ready": return lastImport.map { "Imported \($0)" } ?? "No imports yet"
        case "unavailable": return job.reasonCode == "disk_not_responding" ? "Disk not responding" : "Folder not available"
        default: return "Can't import"
        }
    }

    /// When the last import that got as far as the iPhone finished.
    private var lastImport: String? {
        guard let r = job.lastResult, ["ok", "warnings"].contains(r.result) else { return nil }
        return humanAge(seconds: now - r.epoch)
    }

    @ViewBuilder private var details: some View {
        if let run {
            if let pct = run.percent {
                ProgressView(value: pct, total: 100).progressViewStyle(.linear)
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            HStack {
                Text(run.detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button { model.stop(job.name) } label: { Label("Stop", systemImage: "stop.fill") }
                    .controlSize(.small)
                    .disabled(run.stopping)
            }
        } else if endedSinceStatus {
            caption(job.sourceText)
            caption("The import has finished. Its result shows as soon as the disk answers.")
        } else if job.running {
            ProgressView().progressViewStyle(.linear)
            HStack {
                Text("Started automatically\(job.lockSince.map { " " + humanAge(seconds: now - $0) } ?? "")")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { model.stop(job.name) } label: { Label("Stop", systemImage: "stop.fill") }
                    .controlSize(.small)
                    .disabled(busy)
            }
        } else {
            caption(job.sourceText)
            caption(counts)
            if photos?.deleteFromDevice == true { caption("Deletes from the iPhone what an earlier import copied") }
            switch job.state {
            case "ready":
                if let n = photos?.note, !n.isEmpty {
                    Text(n).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(4).fixedSize(horizontal: false, vertical: true)
                }
                lastProblem
                if !iPhoneHere {
                    caption("Connect the iPhone with a cable to import")
                }
                HStack(spacing: 6) {
                    if iPhoneHere {
                        Button { model.backUp(job.name) } label: { Label("Import Now", systemImage: "play.fill") }
                            .buttonStyle(.borderedProminent)
                            .help("Unlock the iPhone first")
                    } else {
                        Button { } label: { Label("Import Now", systemImage: "play.fill") }
                            .disabled(true)
                            .help("The iPhone is not connected by cable")
                    }
                    Button("Show in Finder") { reveal(job.dest) }
                }
                .controlSize(.small)
            default:
                Text(job.reason).font(.caption).foregroundStyle(.orange)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var counts: String {
        let n = photos?.imported ?? 0
        var s = "\(n) imported into \((job.dest as NSString).abbreviatingWithTildeInPath)"
        if photos?.byYear == true { s += " (by year)" }
        return s
    }

    /// A failure of Import Now, the last import's warnings or failure, or why it was skipped.
    @ViewBuilder private var lastProblem: some View {
        if let e = model.lastErrors[job.name] {
            Text(e).font(.caption).foregroundStyle(.orange)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
        } else if let r = job.lastResult, r.result == "failed" || r.result == "warnings" {
            let what = r.mode == "auto" ? "Last automatic import" : "Last import"
            Text("\(what) \(r.result == "failed" ? "failed" : "finished with warnings") \(humanAge(seconds: now - r.epoch)): \(r.message)")
                .font(.caption).foregroundStyle(.orange)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func caption(_ s: String) -> some View {
        Text(s).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
    }

    private func reveal(_ path: String) {
        if FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        } else {
            Alerts.show(title: "Not available", text: "\(path) is not available right now.")
        }
    }
}
