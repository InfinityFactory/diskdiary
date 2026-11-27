import AppKit
import DiskdiaryCore
import SwiftUI

/// Snapshots of one job, newest first. Each one opens in Finder.
struct SnapshotsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    let job: String

    @State private var result: Result<ListReport.JobSnapshots, AppError>?
    @State private var selection: String?
    @State private var showChanges = false
    @State private var showHistory = false
    @State private var diffOf: DiffTarget?

    var body: some View {
        Group {
            switch result {
            case nil:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failure(let e):
                ContentUnavailableView("Can't list snapshots", systemImage: "exclamationmark.triangle",
                                       description: Text(e.message))
            case .success(let j) where !j.available:
                ContentUnavailableView("Backup disk not connected", systemImage: "externaldrive.badge.xmark",
                                       description: Text("Connect the disk that holds \(j.dest) to browse its snapshots."))
            case .success(let j) where j.snapshots.isEmpty:
                ContentUnavailableView("No snapshots yet", systemImage: "square.stack",
                                       description: Text("Back up \(job) to create the first one."))
            case .success(let j):
                list(j)
            }
        }
        .navigationTitle("Snapshots: \(job)")
        .frame(minWidth: 640, minHeight: 360)
        .task(id: job) { await load() }
        .toolbar {
            ToolbarItem {
                Button { Task { await load() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            }
        }
        .sheet(isPresented: $showChanges) { ChangesView(job: job).environment(model) }
        .sheet(isPresented: $showHistory) { HistoryView(job: job).environment(model) }
        .sheet(item: $diffOf) { t in DiffView(job: job, dest: t.dest, snapshot: t.id).environment(model) }
    }

    private func list(_ j: ListReport.JobSnapshots) -> some View {
        VStack(spacing: 0) {
            List(j.snapshots.reversed(), id: \.self, selection: $selection) { name in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.pretty(name))
                        Text(name).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if name == j.latest {
                        Text("latest").font(.caption)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.green.opacity(0.18), in: Capsule())
                    }
                    if isIPhone {
                        Button("Prepare for Restore…") { prepareRestore(name) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(model.runs[job] != nil)
                            .help("Copy this backup to where Finder keeps iPhone backups, to restore the iPhone from Finder")
                    } else if name != j.snapshots.first {
                        Button("What Changed") { diffOf = DiffTarget(id: name, dest: j.dest) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("Files added, changed and deleted by this backup")
                    }
                    Button("Show in Finder") { open(j, name) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { open(j, name) }
            }
            Divider()
            HStack {
                if !isIPhone { fileButtons(j) }
                Button { showHistory = true } label: { Label("History", systemImage: "list.bullet.rectangle") }
                    .help("The last 20 runs: result, duration, new data and why one failed")
                Spacer()
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: j.dest)]) }
                    label: { Label("Show All in Finder", systemImage: "folder") }
            }
            .padding(10)
            Text(isIPhone
                 ? "\(j.snapshots.count) snapshot\(j.snapshots.count == 1 ? "" : "s") of the iPhone's backup. To put the iPhone back as it was, choose Prepare for Restore… and then restore from Finder. Don't edit files inside a snapshot. Finder's Get Info shows each snapshot at the full size of the backup, but data shared between snapshots is stored once: the backup disk's free space shows the space really used."
                 : "\(j.snapshots.count) snapshot\(j.snapshots.count == 1 ? "" : "s") · double-click one to see it in Finder. Don't edit files inside a snapshot: unchanged files are shared with other snapshots.")
                .fixedSize(horizontal: false, vertical: true)
                .font(.caption).foregroundStyle(.secondary)
                .padding([.horizontal, .bottom], 10)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var status: JobStatus? { model.status?.jobs.first { $0.name == job } }
    private var isIPhone: Bool { status?.isIPhone ?? false }

    @ViewBuilder private func fileButtons(_ j: ListReport.JobSnapshots) -> some View {
                Button { showChanges = true } label: { Label("What Changes Most", systemImage: "chart.bar.doc.horizontal") }
                    .help("Where new data went in the last backups")
                Button {
                    let source = model.status?.jobs.first { $0.name == job }?.source ?? j.dest
                    model.chooseVersions(of: job, source: source) { openWindow(id: "versions", value: $0) }
                } label: { Label("Versions of a File…", systemImage: "clock.arrow.circlepath") }
                    .help("Every version of a file or folder in the snapshots, to restore one")
    }

    private func prepareRestore(_ name: String) {
        let who = status?.iphone.map { $0.deviceName.isEmpty ? "the iPhone" : $0.deviceName } ?? "the iPhone"
        guard Alerts.confirm(
            title: "Prepare the backup of \(Self.pretty(name)) for restoring?",
            text: "DiskDiary copies this snapshot of \(who) to the folder where Finder keeps iPhone backups (it needs as much free space on this Mac as the backup takes). Then you restore the iPhone from Finder: it erases what is on the iPhone now and puts this backup on it.",
            ok: "Copy to This Mac")
        else { return }
        model.prepareIPhoneRestore(job, snapshot: name)
    }

    private func load() async {
        result = await model.snapshots(job)
    }

    private func open(_ j: ListReport.JobSnapshots, _ name: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: j.dest).appendingPathComponent(name))
    }

    private static let display: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .full
        f.timeStyle = .short
        return f
    }()

    static func pretty(_ name: String) -> String {
        SnapshotName.date(name).map { display.string(from: $0) } ?? name
    }
}

/// Where new data went in the last backups, with a button to exclude a folder.
struct ChangesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let job: String

    @State private var result: Result<ChangesReport, AppError>?
    @State private var excluded: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What changes most in \(job)").font(.headline)
            switch result {
            case nil:
                HStack { ProgressView().controlSize(.small); Text("Measuring the last backups…").foregroundStyle(.secondary) }
                    .frame(maxWidth: .infinity, minHeight: 200)
            case .failure(let e):
                Text(e.message).foregroundStyle(.orange).frame(maxWidth: .infinity, minHeight: 200)
            case .success(let r) where r.note != nil:
                // Clone snapshots: the total only.
                Text("\(size(r.totalKb)) of new data in the last \(r.backups) backup\(r.backups == 1 ? "" : "s"), about \(size(r.totalKb / max(r.backups, 1))) each.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(r.note ?? "").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
            case .success(let r):
                Text("\(size(r.totalKb)) of new data in the last \(r.backups) backup\(r.backups == 1 ? "" : "s"), about \(size(r.totalKb / max(r.backups, 1))) each. Folders that change on every backup but that you don't need are worth excluding.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                List(r.items, id: \.self) { item in
                    HStack {
                        Text(size(item.kb)).monospacedDigit().frame(width: 70, alignment: .trailing)
                        Text(item.path == "/" ? "(files at the top)" : item.path)
                            .lineLimit(1).truncationMode(.middle).help(item.path)
                        Spacer()
                        if item.path != "/" {
                            let pattern = ChangesReport.excludePattern(for: item.path)
                            if excluded.contains(pattern) {
                                Label("Excluded", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
                            } else {
                                Button("Exclude") { exclude(pattern) }.controlSize(.small)
                            }
                        }
                    }
                }
                .frame(minHeight: 220)
                Text("Excluded folders are left out from the next backup on; older snapshots keep them.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(16)
        .frame(width: 560)
        .task {
            excluded = Set(JobConfig(from: model.loadDocument(), name: job).excludes)
            result = await model.changes(job)
        }
    }

    private func exclude(_ pattern: String) {
        Task {
            do { try await model.addExclude(pattern, to: job); excluded.insert(pattern) }
            catch { Alerts.show(title: "Couldn't add the exclude", text: error.localizedDescription) }
        }
    }

    private func size(_ kb: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(kb) * 1024, countStyle: .file)
    }
}

/// Every version of one file or folder, with Show in Finder and Restore.
struct VersionsView: View {
    @Environment(AppModel.self) private var model
    let target: VersionsTarget

    @State private var result: Result<VersionsReport, AppError>?
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch result {
            case nil:
                ProgressView("Looking through the snapshots…").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failure(let e):
                ContentUnavailableView("Can't list the versions", systemImage: "exclamationmark.triangle",
                                       description: Text(e.message))
            case .success(let r) where r.versions.isEmpty:
                ContentUnavailableView("Not in any snapshot", systemImage: "questionmark.folder",
                                       description: Text("\(r.path) has not been backed up yet."))
            case .success(let r):
                Text("\(r.versions.count) version\(r.versions.count == 1 ? "" : "s") of \(r.path)")
                    .font(.headline).lineLimit(1).truncationMode(.middle)
                List(r.versions) { v in row(r, v) }
                Text("Restoring copies the version next to the original, under a new name, unless you choose another place. Nothing in the snapshots changes.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(minWidth: 480, minHeight: 320)
        .navigationTitle("Versions: \((target.path as NSString).lastPathComponent)")
        .task(id: target) { result = await model.versions(target.job, path: target.path) }
    }

    private func row(_ r: VersionsReport, _ v: VersionsReport.Version) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(SnapshotsView.pretty(v.snapshot))
                Text(detail(v)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: v.path)])
            }
            .controlSize(.small)
            Menu("Restore") {
                Button("Next to the Original") { restore(r, v, to: nil) }
                Button("To…") {
                    if let dir = Alerts.chooseFolder(message: "Choose where to restore \((r.path as NSString).lastPathComponent)",
                                                     start: nil, canCreate: true) {
                        restore(r, v, to: dir)
                    }
                }
                Divider()
                Button("Replace the Original…") {
                    if Alerts.confirm(title: "Replace \((r.path as NSString).lastPathComponent) with this version?",
                                      text: "The current \(r.kind) in the source is overwritten with the copy from \(SnapshotsView.pretty(v.snapshot)). Files that were added since are kept.",
                                      ok: "Replace") {
                        restore(r, v, to: nil, overwrite: true)
                    }
                }
            }
            .fixedSize()
            .controlSize(.small)
            .disabled(working)
        }
        .padding(.vertical, 2)
    }

    private func detail(_ v: VersionsReport.Version) -> String {
        var parts = [ByteCountFormatter.string(fromByteCount: v.size, countStyle: .file),
                     "modified " + Date(timeIntervalSince1970: TimeInterval(v.mtime)).formatted(date: .abbreviated, time: .shortened)]
        if v.last != v.snapshot { parts.append("unchanged until \(SnapshotsView.pretty(v.last))") }
        return parts.joined(separator: " · ")
    }

    private func restore(_ r: VersionsReport, _ v: VersionsReport.Version, to: String?, overwrite: Bool = false) {
        working = true
        Task {
            let res = await model.restore(r.job, snapshot: v.snapshot, path: r.path, to: to, overwrite: overwrite)
            working = false
            switch res {
            case .success(let where_):
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: where_)])
            case .failure(let e):
                Alerts.show(title: "Couldn't restore", text: e.message)
            }
        }
    }
}

private struct DiffTarget: Identifiable { let id: String; let dest: String }

/// Files added, changed and deleted by one backup.
struct DiffView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let job: String
    let dest: String
    let snapshot: String

    @State private var result: Result<DiffReport, AppError>?
    @State private var filter = "all"

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What changed on \(SnapshotsView.pretty(snapshot))").font(.headline)
            switch result {
            case nil:
                HStack { ProgressView().controlSize(.small); Text("Comparing with the backup before…").foregroundStyle(.secondary) }
                    .frame(maxWidth: .infinity, minHeight: 260)
            case .failure(let e):
                Text(e.message).foregroundStyle(.orange).frame(maxWidth: .infinity, minHeight: 260)
            case .success(let r):
                Text("Since \(SnapshotsView.pretty(r.from)): \(r.added) added, \(r.changed) changed, \(r.deleted) deleted · \(ByteCountFormatter.string(fromByteCount: r.bytes, countStyle: .file)) of new data")
                    .font(.callout).foregroundStyle(.secondary)
                Picker("Show", selection: $filter) {
                    Text("All").tag("all")
                    Text("Added").tag("added")
                    Text("Changed").tag("changed")
                    Text("Deleted").tag("deleted")
                }
                .pickerStyle(.segmented).labelsHidden()
                let items = filter == "all" ? r.items : r.items.filter { $0.change == filter }
                if items.isEmpty {
                    Text("Nothing").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 220)
                } else {
                    List(items) { item in row(r, item) }.frame(minHeight: 220)
                }
            }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(16)
        .frame(width: 600, height: 480)
        .task { result = await model.diff(job, snapshot: snapshot) }
    }

    private func row(_ r: DiffReport, _ item: DiffReport.Item) -> some View {
        HStack {
            Image(systemName: item.change == "added" ? "plus.circle" : item.change == "changed" ? "pencil.circle" : "minus.circle")
                .foregroundStyle(item.change == "added" ? .green : item.change == "changed" ? .blue : .red)
            Text(item.path).lineLimit(1).truncationMode(.middle).help(item.path)
            Spacer()
            if let s = item.size {
                Text(ByteCountFormatter.string(fromByteCount: s, countStyle: .file))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Button { reveal(r, item) } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.borderless)
                .help(item.change == "deleted" ? "Show the last copy in Finder" : "Show in Finder")
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { reveal(r, item) }
    }

    private func reveal(_ r: DiffReport, _ item: DiffReport.Item) {
        let url = URL(fileURLWithPath: dest).appendingPathComponent(item.snapshot(in: r)).appendingPathComponent(item.path)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

/// The last 20 runs of a job (`diskdiary history`).
struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let job: String

    @State private var result: Result<HistoryReport, AppError>?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Last runs of \(job)").font(.headline)
            switch result {
            case nil:
                HStack { ProgressView().controlSize(.small); Text("Loading…").foregroundStyle(.secondary) }
                    .frame(maxWidth: .infinity, minHeight: 200)
            case .failure(let e):
                Text(e.message).foregroundStyle(.orange).frame(maxWidth: .infinity, minHeight: 200)
            case .success(let r) where r.runs.isEmpty:
                ContentUnavailableView("No runs yet", systemImage: "clock",
                                       description: Text("Backups, manual and automatic, are listed here once they have run."))
                    .frame(minHeight: 200)
            case .success(let r):
                List(r.runs) { run in row(run) }
                    .frame(minHeight: 280)
            }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(16)
        .frame(width: 620)
        .task { result = await model.history(job) }
    }

    private func row(_ run: HistoryReport.Run) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon(run.result)).foregroundStyle(color(run.result)).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(Date(timeIntervalSince1970: TimeInterval(run.epoch)).formatted(date: .abbreviated, time: .shortened))
                    Text(run.mode == "auto" ? "automatic" : "manual").foregroundStyle(.secondary)
                    Spacer()
                    if let d = run.durationText { Text(d).monospacedDigit().foregroundStyle(.secondary) }
                    if let b = run.bytes, b > 0 {
                        Text("\(ByteCountFormatter.string(fromByteCount: b, countStyle: .file)) new")
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                if !run.message.isEmpty {
                    Text(run.message).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func icon(_ result: String) -> String {
        switch result {
        case "ok": "checkmark.circle.fill"
        case "warnings": "exclamationmark.triangle.fill"
        case "failed": "xmark.octagon.fill"
        case "stopped": "stop.circle"
        default: "forward.end.circle"
        }
    }

    private func color(_ result: String) -> Color {
        switch result {
        case "ok": .green
        case "warnings": .orange
        case "failed": .red
        default: .secondary
        }
    }
}
