import AppKit
import DiskdiaryCore
import SwiftUI

/// The window that opens from the menu-bar icon.
struct MenuPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var turningOn = false
    /// The height the jobs need, measured: the scroll view is given it.
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            updateRow
            // With many jobs the panel would run past the bottom of the
            // screen and hide the footer: then the jobs scroll instead. The
            // scroll view gets the height of what it holds, up to the
            // screen's room: left to itself in the menu's window it takes
            // no height at all, and the jobs vanished (1.3.8).
            ScrollView {
                content
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(max(contentHeight, 40), maxContentHeight))
            Divider()
            footer
        }
        .frame(width: 360)
        .onAppear { model.refreshSoon() }
    }

    private var header: some View {
        HStack {
            Label("DiskDiary", systemImage: "externaldrive.badge.timemachine")
                .font(.headline)
            Spacer()
            Button { model.refreshSoon() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Refresh")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    /// Room for the jobs: the screen's usable height (without menu bar and
    /// Dock) less the header, footer and a margin.
    private var maxContentHeight: CGFloat {
        let screen = NSScreen.main?.visibleFrame.height ?? 800
        let update: CGFloat = Updater.shared.available != nil ? 40 : 0
        return max(200, screen - 120 - update - 24)
    }

    /// A newer DiskDiary on GitHub (Settings → About can turn the check off).
    @ViewBuilder private var updateRow: some View {
        let u = Updater.shared
        if u.enabled, let v = u.available {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(.tint)
                Text("DiskDiary \(v) is available").lineLimit(1)
                Spacer()
                if let url = URL(string: AboutTab.homepage + "/blob/main/CHANGELOG.md") {
                    Link("What's New", destination: url).font(.callout)
                }
                Button("Update…") { u.update(backupRunning: model.anyRunning) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            Divider()
        }
    }

    @ViewBuilder private var content: some View {
        if let err = model.loadError {
            notice(icon: "exclamationmark.triangle", title: "DiskDiary can't read its status", text: err) {
                Button("Open Settings") { openSettings() }
            }
        } else if model.configMissing {
            notice(icon: "doc.badge.plus", title: "No configuration yet",
                   text: "Create a configuration file, then add a backup job.") {
                Button("Create configuration") {
                    Task { await model.createConfig(); openSettings() }
                }
            }
        } else if let status = model.status {
            if status.jobs.isEmpty {
                notice(icon: "plus.circle", title: "Add your first backup job",
                       text: "A job copies one disk or folder into dated snapshots on another disk.") {
                    Button("Add job…") { openSettings() }
                }
            } else {
                if model.statusStalled {
                    Label("Waiting for a disk to answer: what you see here may be out of date.", systemImage: "hourglass")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14).padding(.top, 8)
                        .help("diskdiary status is still asking a disk about itself; a disk that does not answer within 15 s is shown as not responding")
                }
                VStack(spacing: 0) {
                    ForEach(status.jobs) { job in
                        if job.isPhotos {
                            PhotosRow(job: job, now: status.now)
                        } else {
                            JobRow(job: job, now: status.now)
                        }
                        Divider().padding(.leading, 14)
                    }
                    ForEach(status.keepalives) { k in
                        KeepaliveRow(k: k)
                    }
                }
                agentsRow(status)
            }
        } else {
            HStack { ProgressView().controlSize(.small); Text("Loading…").foregroundStyle(.secondary) }
                .padding(14)
        }
    }

    @ViewBuilder private func agentsRow(_ s: StatusReport) -> some View {
        if let e = s.agents.error {
            Label("Automatic backups can't run: \(e)", systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14).padding(.top, 8)
        }
        HStack(spacing: 6) {
            if s.agents.auto, let paused = s.agents.pauseText() {
                Image(systemName: "pause.circle.fill").foregroundStyle(.orange)
                Text(paused).lineLimit(1)
                Spacer()
                Button("Resume") { model.resumeAutomatic() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else if s.agents.auto {
                Image(systemName: "checkmark.circle").foregroundStyle(.green)
                Text("Automatic backups on")
                Spacer()
                Menu("Pause") {
                    Button("For 1 Hour") { model.pause("1h") }
                    Button("Until Tomorrow") { model.pause("tomorrow") }
                    Button("Until I Resume") { model.pause(nil) }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Pause automatic backups without turning them off. Back Up Now still works.")
            } else {
                Image(systemName: "pause.circle").foregroundStyle(.secondary)
                Text("Automatic backups off")
                Spacer()
                // Turns them on here: Settings opens on the Jobs tab, where
                // there is no switch for this and nothing to save.
                Button("Turn On") {
                    turningOn = true
                    Task { await model.install(.auto); turningOn = false }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(turningOn)
                .help("Back up whenever the disks are connected. Turn it off in Settings > General.")
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button { openSettings() } label: { Label("Settings…", systemImage: "gearshape") }
            Button { model.openLogs() } label: { Label("Logs", systemImage: "doc.text") }
                .help("Open the folder with the backup logs")
            Spacer()
            Button { NSApp.terminate(nil) } label: { Label("Quit", systemImage: "power") }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private func notice<B: View>(icon: String, title: String, text: String,
                                 @ViewBuilder buttons: () -> B) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.body.weight(.medium))
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            buttons()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func openSettings() {
        SettingsWindow.show()
    }
}

/// One job: status dot, state, and the actions that make sense right now.
struct JobRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    let job: JobStatus
    let now: Int

    private var run: RunState? { model.runs[job.name] }
    private var busy: Bool { model.busyJobs.contains(job.name) }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Circle().fill(dotColor).frame(width: 8, height: 8)
                Text(job.name).fontWeight(.medium)
                Spacer()
                Text(headline).font(.callout).foregroundStyle(.secondary)
                Menu { actions } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("More for this job")
            }
            VStack(alignment: .leading, spacing: 6) { details }
                .padding(.leading, 16)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .contextMenu { actions }
    }

    @ViewBuilder private var actions: some View {
        Button("Open Log") { model.openLogs(job: job.name) }
        if model.rsyncLogEnabled { Button("rsync Output…") { showRsyncOutput() } }
        if !job.isIPhone { Button("Show Source in Finder") { reveal(job.source) } }
        Button("Show Backups in Finder") { reveal(job.dest) }
        if job.state == "ready" && !isRunning && job.dest.hasPrefix("/Volumes/") {
            Button("Back Up Now and Eject") { model.backUp(job.name, eject: true) }
        }
        if job.initialised && job.destAvailable {
            if job.isIPhone {
                Button("Prepare for Restore…") { openWindow(id: "snapshots", value: job.name); NSApp.activate() }
            } else {
                Button("Versions of a File…") {
                    model.chooseVersions(of: job.name, source: job.source) { openWindow(id: "versions", value: $0) }
                }
            }
            if job.state == "ready" && run == nil && job.verifying != true {
                Button(resumesFullCheck ? "Resume Verifying Whole Backup" : "Verify Whole Backup…") { verifyWhole() }
            }
            if job.verify != nil {
                Button("Last Check…") { openWindow(id: "verify-problems", value: job.name); NSApp.activate() }
            }
        }
        if job.destSpotlight == "on" {
            Divider()
            Button("Turn Off Spotlight on the Backup Disk…") { model.turnOffSpotlight(job) }
        }
        Divider()
        Button("Edit Job…") { SettingsWindow.show() }
    }

    private var isRunning: Bool { run != nil || model.isRunning(job) }
    /// The last status showed it running, and it has ended since.
    private var endedSinceStatus: Bool { run == nil && job.running && !model.isRunning(job) }

    private func showRsyncOutput() { openWindow(id: "rsync-output", value: job.name); NSApp.activate() }

    /// The advanced view's button, beside Stop while a backup runs.
    @ViewBuilder private var rsyncOutputButton: some View {
        if model.rsyncLogEnabled {
            Button { showRsyncOutput() } label: { Image(systemName: "terminal") }
                .controlSize(.small)
                .help("Show rsync's output")
        }
    }

    private var dotColor: Color {
        if isRunning { return .blue }
        switch job.state {
        case "ready": return model.lastErrors[job.name] == nil && job.lastResult?.failed != true ? .green : .orange
        case "unavailable": return job.reasonCode == "disk_not_responding" ? .orange : .gray
        case "waiting": return job.snapshots > 0 && job.lastResult?.failed != true && model.lastErrors[job.name] == nil ? .green : .gray
        default: return .orange
        }
    }

    private var headline: String {
        if let run { return run.stopping ? "Stopping…" : run.verifying ? "Verifying…" : run.restoring ? "Copying for restore…" : "Backing up…" }
        if job.verifying == true { return "Verifying…" }
        if endedSinceStatus { return "Backup finished" }
        if job.running { return "Backing up…" }
        switch job.state {
        case "ready": return age(job.latestEpoch) ?? "No backups yet"
        case "unavailable":
            if job.reasonCode == "disk_not_responding" { return "Disk not responding" }
            return job.reasonCode == "source_missing" ? "Source not connected" : "Backup disk not connected"
        case "uninitialised": return "Needs setup"
        case "waiting":
            switch job.reasonCode {
            case "iphone_busy": return "Finder is backing up"
            case "iphone_not_connected": return "iPhone not connected"
            default: return age(job.latestEpoch) ?? "Waiting for Finder"
            }
        default: return "Can't back up"
        }
    }

    private func age(_ epoch: Int?) -> String? {
        guard let epoch else { return nil }
        return humanAge(seconds: now - epoch)
    }

    /// The second line of a backup's progress: what it copied, how fast, where.
    @ViewBuilder private func progressDetail(_ p: BackupProgress?) -> some View {
        if let a = p?.amounts {
            Text(a)
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                .lineLimit(1).truncationMode(.tail)
                .help(a)
        }
        if let f = p?.folder, !f.isEmpty {
            Text("in \(f)")
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
                .help(f)
        }
    }

    @ViewBuilder private var details: some View {
        if let run {
            if let pct = run.percent {
                ProgressView(value: pct, total: 100).progressViewStyle(.linear)
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(run.detail)
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                    progressDetail(run.live)
                }
                Spacer()
                if !run.verifying && !run.restoring { rsyncOutputButton }
                Button { model.stop(job.name) } label: { Label("Stop", systemImage: "stop.fill") }
                    .controlSize(.small)
                    .disabled(run.stopping)
            }
        } else if endedSinceStatus {
            caption("The backup has finished. Its result shows as soon as the disk answers.")
        } else if job.running || job.verifying == true {
            let live = job.running ? job.progress : nil
            if let pct = live?.percent {
                ProgressView(value: Double(pct), total: 100).progressViewStyle(.linear)
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            if let live {
                Text(live.headline)
                    .font(.caption).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                progressDetail(live)
            }
            HStack {
                Text(job.running ? "Started automatically\(job.lockSince.map { " " + humanAge(seconds: now - $0) } ?? "")" : "Checking the backup")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if job.running { rsyncOutputButton }
                Button { model.stop(job.name) } label: { Label("Stop", systemImage: "stop.fill") }
                    .controlSize(.small)
                    .disabled(busy)
            }
        } else {
            switch job.state {
            case "ready":
                if job.isIPhone { caption(job.sourceText) }
                caption("\(job.snapshots) snapshot\(job.snapshots == 1 ? "" : "s") · \(job.freeGb.map { "\($0) GB free" } ?? "")")
                if job.resumePending { caption("An interrupted backup will resume") }
                if let f = job.forecastText {
                    HStack(spacing: 6) {
                        Text(f).font(.caption).foregroundStyle((job.forecastDays ?? 99) < 30 ? .orange : .secondary)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("What Changes Most…") { openWindow(id: "changes", value: job.name); NSApp.activate() }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                    }
                }
                verifyLine
                iphoneNotes
                if job.destSpotlight == "on" {
                    HStack(spacing: 6) {
                        caption("Spotlight is indexing the backup disk")
                        Spacer()
                        Button("Turn Off…") { model.turnOffSpotlight(job) }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                    }
                }
                lastError
                HStack(spacing: 6) {
                    Button { model.backUp(job.name) } label: { Label("Back Up Now", systemImage: "play.fill") }
                        .buttonStyle(.borderedProminent)
                    if job.lastResult?.code == "shrink" {
                        Button("Save Anyway…") { acceptShrink() }
                            .help("The source has far fewer files than the last snapshot. Save the backup if you deleted them on purpose.")
                    }
                    snapshotsButton
                }
                .controlSize(.small)
            case "unavailable":
                if let a = age(job.latestEpoch ?? model.lastKnownSnapshot(job.name)) { caption("Last backup \(a)") }
                lastError   // e.g. the disk was unplugged during the backup
                if job.initialised { snapshotsButton.controlSize(.small) }
            case "waiting":
                caption(job.sourceText)
                Text(job.reason).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                if job.snapshots > 0 {
                    caption("\(job.snapshots) snapshot\(job.snapshots == 1 ? "" : "s") · \(job.freeGb.map { "\($0) GB free" } ?? "")")
                }
                iphoneNotes
                lastError
                if job.initialised { snapshotsButton.controlSize(.small) }
            case "uninitialised":
                caption(job.dest)
                if job.destAvailable {
                    Button { model.initialise(job) } label: { Label("Prepare backup folder…", systemImage: "sparkles") }
                        .controlSize(.small)
                        .disabled(busy)
                } else {
                    caption("Connect the backup disk to set it up.")
                }
            default:
                Text(job.reason).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                lastError
                if job.initialised { snapshotsButton.controlSize(.small) }
            }
        }
    }

    /// iPhone jobs: whether Finder's copy is deleted, and a backup that is not encrypted.
    @ViewBuilder private var iphoneNotes: some View {
        if let i = job.iphone {
            if i.deleteSource { caption("Finder's copy is deleted from this Mac after each snapshot") }
            if let n = i.encryptionNote {
                Text(n).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// A failure of a backup started here, or else the last run's result
    /// when it needs attention (also for automatic backups).
    @ViewBuilder private var lastError: some View {
        if let e = model.lastErrors[job.name] ?? job.lastResult?.attention(now: now) {
            Text(e).font(.caption).foregroundStyle(.orange)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The last check of the backup, and a stopped one that will resume.
    @ViewBuilder private var verifyLine: some View {
        if let v = job.verify {
            if v.bad > 0 {
                HStack(spacing: 6) {
                    Text(v.summary(now: now)).font(.caption).foregroundStyle(.orange)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Show…") { openWindow(id: "verify-problems", value: job.name); NSApp.activate() }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
            } else {
                caption(v.summary(now: now))
            }
        }
        if let p = job.verifyPending, job.verifying != true {
            caption("A \(p.depth == "full" ? "full check" : "check") stopped at \(p.percent)% will resume")
        }
    }

    private var resumesFullCheck: Bool {
        job.verifyPending.map { $0.depth == "full" && !$0.snapshotOnly } ?? false
    }

    private func verifyWhole() {
        if !resumesFullCheck {
            guard Alerts.confirm(
                title: "Verify the whole backup of \"\(job.name)\"?",
                text: "DiskDiary reads every file of the last snapshot and of the source and compares their contents, to find copies that were damaged on the disk. It takes about as long as the first backup. You can stop it and it continues from where it left off next time.",
                ok: "Verify")
            else { return }
        }
        model.verifyWholeBackup(job.name)
    }

    private var snapshotsButton: some View {
        Button {
            openWindow(id: "snapshots", value: job.name)
            NSApp.activate()
        } label: { Label("Snapshots", systemImage: "square.stack") }
    }

    private func acceptShrink() {
        guard Alerts.confirm(
            title: "Save the backup of \"\(job.name)\" anyway?",
            text: "\(job.lastResult?.message ?? "The source lost many files.") Save it only if you deleted or moved those files on purpose. If the source disk may be failing, or the wrong disk is connected, cancel and check it first: the new snapshot becomes the base of the next backups.",
            ok: "Back Up and Save")
        else { return }
        model.backUp(job.name, acceptShrink: true)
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

struct KeepaliveRow: View {
    let k: KeepaliveStatus

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "waveform.path.ecg")
            Text(k.mounted ? "Keeping \(volumeName) awake, every \(k.interval) s" : "\(volumeName) not connected (keepalive)")
                .lineLimit(1).truncationMode(.middle)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var volumeName: String { (k.volume as NSString).lastPathComponent }
}
