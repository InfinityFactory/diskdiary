import AppKit
import DiskdiaryCore
import Foundation
import Observation
import ServiceManagement

struct AppError: LocalizedError {
    var message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

/// A backup started from this app.
struct RunState {
    var process: Process?
    var progress: RsyncProgress?
    /// What the backup is doing, including files that only need checking.
    var live: BackupProgress?
    /// From the CLI's dry run, before the first progress line.
    var totals: RsyncTotals?
    /// rsync's file list, before the first progress line (iPhone backups).
    var scan: FileScan?
    var lastLine = ""
    var stopping = false
    /// A check (`diskdiary verify`) rather than a backup.
    var verifying = false
    /// Copying a snapshot back for Finder (`diskdiary iphone-restore`).
    var restoring = false
    var restoreSnapshot = ""
    /// The step the CLI is at, when rsync's progress doesn't cover it.
    var phase: RunPhase?
    /// What the CLI printed (kept for restores, to show its instructions).
    var output: [String] = []

    /// 0-100, nil while there is nothing to measure.
    var percent: Double? {
        if let l = live { return l.percent.map(Double.init) }
        if let p = progress { return Double(p.percent) }
        if let s = scan { return s.percent.map(Double.init) }
        return phase?.percent.map(Double.init)
    }

    /// The line under the progress bar.
    var detail: String {
        if let l = live { return l.headline }
        if let p = progress { return phase.map { "\($0.text) · \(p.summary)" } ?? p.summary }
        if let s = scan { return s.text }
        return phase?.text ?? "Preparing…"
    }
}

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()
    /// diskdiary status gives up on a disk after 15 s; this is the last resort.
    static let statusTimeout: Double = 120

    var status: StatusReport?
    /// Set when the CLI cannot report status (bad config, CLI missing, ...).
    var loadError: String?
    var configMissing = false
    var runs: [String: RunState] = [:]
    /// Last failure of a backup started here, shown in the job's row.
    var lastErrors: [String: String] = [:]
    var busyJobs: Set<String> = []
    /// `rsync_log = yes` in the config: backups keep rsync's output, shown
    /// in the rsync Output window.
    var rsyncLogEnabled = false
    private(set) var lastRefresh = Date.distantPast

    // MARK: settings (UserDefaults)

    private let defaults = UserDefaults.standard

    /// A preference as saved by the app. Not UserDefaults.standard's own
    /// lookup: that also reads the launch arguments (`-configPath X`), which
    /// any program can pass when it opens the app.
    private static func saved(_ key: String) -> Any? {
        let domain = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
        return UserDefaults.standard.persistentDomain(forName: domain)?[key]
    }

    /// Custom config path; empty means ~/.config/diskdiary/config.
    var customConfigPath: String {
        didSet { defaults.set(customConfigPath, forKey: "configPath"); refreshSoon() }
    }

    /// Latest snapshot time per job, remembered for when the disk is unplugged.
    private var lastKnown: [String: Int] {
        didSet { defaults.set(lastKnown, forKey: "lastKnownSnapshot") }
    }

    static var defaultConfigPath: String {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/diskdiary/config").path
    }

    /// The program the app starts the engine with: inside the app, the app
    /// itself (CLI adds --cli; the engine is part of it), so the engine
    /// has the app's Full Disk Access; a build run in place (swift run) uses
    /// the diskdiary-cli built next to it. Never a path from the preferences.
    static let enginePath: String = {
        let me = Bundle.main.executablePath ?? CommandLine.arguments[0]
        if Bundle.main.bundleIdentifier != nil { return me }
        return URL(fileURLWithPath: me).deletingLastPathComponent().appendingPathComponent("diskdiary-cli").path
    }()

    /// The engine is there: inside the app it is the app itself (--cli runs
    /// it in this program, not a separate file); else diskdiary-cli.
    static var engineFound: Bool {
        Bundle.main.bundleIdentifier != nil || FileManager.default.isExecutableFile(atPath: enginePath)
    }

    var cliPath: String { Self.enginePath }
    var configPath: String { customConfigPath.isEmpty ? Self.defaultConfigPath : customConfigPath }
    var cli: CLI { CLI(executable: cliPath, config: configPath) }

    private(set) var refreshing = false
    private var timer: Timer?
    /// When the status call now running started (nil when none is running).
    private var statusAskedAt: Date?
    /// The status call is taking long (a disk slow to answer) or gave up:
    /// what the menu shows may be out of date.
    private(set) var statusStalled = false
    /// Jobs the last status showed running whose process has ended since:
    /// shown as finished until a new status arrives.
    private(set) var endedSinceStatus: Set<String> = []

    /// Running according to the last status, and its process still there.
    func isRunning(_ j: JobStatus) -> Bool { j.running && !endedSinceStatus.contains(j.name) }

    /// Notice, without waiting for the next status, a run that has ended
    /// and a status call that is taking long.
    func checkRuns() {
        if let t = statusAskedAt, Date().timeIntervalSince(t) > 15, !statusStalled { statusStalled = true }
        let ended = Set((status?.jobs ?? []).filter { j in
            guard j.running, let pid = j.pid else { return false }
            return kill(pid_t(pid), 0) != 0 && errno == ESRCH
        }.map(\.name))
        if ended != endedSinceStatus { endedSinceStatus = ended }
    }

    init() {
        #if DD_TESTHOOKS
        // The self-test starts the app with -configPath.
        customConfigPath = defaults.string(forKey: "configPath") ?? ""
        #else
        customConfigPath = Self.saved("configPath") as? String ?? ""
        #endif
        lastKnown = Self.saved("lastKnownSnapshot") as? [String: Int] ?? [:]
        showInDock = Self.saved("showInDock") as? Bool ?? false
    }

    func start() {
        updateDockIcon()
        for n in [NSWindow.didBecomeKeyNotification, NSWindow.willCloseNotification] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { _ in
                // After the window is really gone.
                DispatchQueue.main.async { MainActor.assumeIsolated { AppModel.shared.updateDockIcon() } }
            }
        }
        let nc = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didWakeNotification] {
            nc.addObserver(forName: n, object: nil, queue: .main) { note in
                let mounted = note.name == NSWorkspace.didMountNotification
                    ? (note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.path : nil
                Task { @MainActor in
                    AppModel.shared.refreshSoon(after: 1.5)
                    if let mounted, !SelfTest.active { await AppModel.shared.offerFoundBackups(on: mounted) }
                }
            }
        }
        // Poll often while something is running (also backups started by launchd), otherwise every 30 s.
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            Task { @MainActor in
                let m = AppModel.shared
                m.checkRuns()
                // Skip the tick while a refresh is still going (slow disks):
                // otherwise ticks queue up behind it without limit.
                guard !m.refreshing else { return }
                let active = !m.runs.isEmpty || (m.status?.jobs.contains { $0.running } ?? false)
                if active || Date().timeIntervalSince(m.lastRefresh) >= 30 { await m.refresh() }
            }
        }
        #if DD_TESTHOOKS
        if SelfTest.active { SelfTest.run(); return }
        #endif
        Task { await refresh(); await offerFoundBackups() }
    }

    // MARK: status

    var anyRunning: Bool { !runs.isEmpty || (status?.jobs.contains { $0.running } ?? false) }

    enum MenuBarState: String { case idle, running, error }

    var menuBarState: MenuBarState {
        if anyRunning { return .running }
        if loadError != nil || !lastErrors.isEmpty
            || status?.agents.error != nil
            || (status?.jobs.contains { $0.state == "error" || $0.lastResult?.failed == true } ?? false) {
            return .error
        }
        return .idle
    }

    /// The menu-bar icon: the diary from the app icon (gui/Support/MenuBar,
    /// a template image macOS colours for light and dark menu bars).
    var menuBarImage: NSImage? { MenuBarIcon.image(menuBarState) }

    /// Used only when the app's icons are missing (a build run in place).
    var menuBarSymbol: String {
        switch menuBarState {
        case .running: "arrow.triangle.2.circlepath"
        case .error: "externaldrive.badge.exclamationmark"
        case .idle: "externaldrive.badge.timemachine"
        }
    }

    func refreshSoon(after seconds: Double = 0) {
        Task {
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            await refresh()
        }
    }

    /// Fetch status. Concurrent calls queue up, so a caller always sees status
    /// taken after it asked.
    func refresh() async {
        while refreshing { try? await Task.sleep(for: .milliseconds(50)) }
        refreshing = true
        defer { refreshing = false }
        lastRefresh = Date()
        guard Self.engineFound else {
            loadError = "The diskdiary command is missing from DiskDiary. Install the app again."
            status = nil
            return
        }
        configMissing = !FileManager.default.fileExists(atPath: configPath)
        if configMissing { status = nil; loadError = nil; return }
        let keepsLog = GlobalConfig(from: loadDocument()).rsyncLog
        if keepsLog != rsyncLogEnabled { rsyncLogEnabled = keepsLog }

        statusAskedAt = Date()
        let r = await cli.run(["status", "--json"], timeout: Self.statusTimeout)
        statusAskedAt = nil
        if r.timedOut {
            // Keep what was known; the next tick asks again.
            statusStalled = true
            return
        }
        guard r.ok else {
            loadError = r.message.isEmpty ? "diskdiary status failed (exit \(r.status))" : r.message
            status = nil
            return
        }
        do {
            let s = try JSON.decode(StatusReport.self, from: Data(r.stdout.utf8))
            loadError = nil
            status = s
            statusStalled = false
            endedSinceStatus = []
            var known = lastKnown
            // The newest snapshot; for a photo import, the last import that reached the iPhone.
            func latest(_ j: JobStatus) -> Int? {
                guard j.isPhotos else { return j.latestEpoch }
                return j.lastResult.flatMap { ["ok", "warnings"].contains($0.result) ? $0.epoch : nil }
            }
            for j in s.jobs { if let e = latest(j) { known[j.name] = e } }
            // A newer snapshot (from any run, also automatic) replaces an old error.
            for j in s.jobs where runs[j.name] == nil {
                if let e = latest(j), e > (lastKnown[j.name] ?? 0), lastKnown[j.name] != nil || j.isPhotos { lastErrors[j.name] = nil }
            }
            if known != lastKnown { lastKnown = known }
            await updateAgentsIfNeeded(s)
        } catch {
            loadError = "Unexpected output from diskdiary status --json: \(error.localizedDescription)"
        }
    }

    func lastKnownSnapshot(_ job: String) -> Int? { lastKnown[job] }

    // MARK: backups

    /// ACCEPTSHRINK: save the snapshot even though the source lost many
    /// files since the last one (after the user confirmed that is expected).
    /// EJECT ejects the backup disk when the backup worked (`run --eject`).
    func backUp(_ job: String, acceptShrink: Bool = false, eject: Bool = false) {
        guard runs[job] == nil else { return }
        lastErrors[job] = nil
        runs[job] = RunState()
        // One main-actor hop per chunk read, not per line: rsync prints a
        // line for every file, thousands per second with small files.
        let p = cli.start(["run", "--progress"] + (acceptShrink ? ["--accept-shrink"] : []) + (eject ? ["--eject"] : []) + ["--", job], onLines: { lines in
            Task { @MainActor in AppModel.shared.handle(lines: lines, job: job) }
        }, onExit: { result in
            Task { @MainActor in AppModel.shared.finished(job: job, result: result) }
        })
        if p == nil { return }
        runs[job]?.process = p
    }

    private func handle(lines: [String], job: String) {
        guard var run = runs[job] else { return }
        for line in lines {
            if let l = BackupProgress.parse(line) {
                run.live = l
            } else if let t = RsyncTotals.parse(line) {
                run.totals = t
            } else if let sc = FileScan.parse(line) {
                run.scan = sc
            } else if run.scan != nil, run.progress == nil, let n = FileScan.count(line) {
                run.scan?.done = n
            } else if let ph = RunPhase.parse(line) {
                // A new step: what rsync reported belongs to the one before.
                if ph.text != run.phase?.text, ph.percent == nil || run.phase?.percent == nil { run.progress = nil; run.scan = nil }
                run.phase = ph
                run.live = nil
            } else if var p = RsyncProgress.parse(line) {
                p.totals = run.totals
                run.progress = p.merged(with: run.progress)
            } else {
                let t = line.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty { run.lastLine = t }
                if run.restoring && !t.isEmpty { run.output.append(t) }
            }
        }
        runs[job] = run   // one change for the UI per chunk
    }

    /// Check the whole last snapshot against the source (`verify --full`), with
    /// progress and Stop; a stopped check resumes the next time.
    func verifyWholeBackup(_ job: String) {
        guard runs[job] == nil else { return }
        lastErrors[job] = nil
        runs[job] = RunState(verifying: true)
        let p = cli.start(["verify", "--full", "--progress", "--", job], onLines: { lines in
            Task { @MainActor in AppModel.shared.handle(lines: lines, job: job) }
        }, onExit: { result in
            Task { @MainActor in AppModel.shared.finished(job: job, result: result) }
        })
        if p == nil { return }
        runs[job]?.process = p
    }

    private func finished(job: String, result: CLI.Result) {
        let stopped = runs[job]?.stopping ?? false
        let lastLine = runs[job]?.lastLine ?? ""
        let verifying = runs[job]?.verifying ?? false
        let restoring = runs[job]?.restoring ?? false
        let output = runs[job]?.output ?? []
        let snapshot = runs[job]?.restoreSnapshot ?? ""
        runs[job] = nil
        if restoring {
            restoreFinished(job: job, snapshot: snapshot, result: result, output: output, stopped: stopped)
            return
        }
        if verifying {
            // Exit 1 with nothing on stderr: the check found problems, which
            // the row shows from status. A warning means it could not run.
            let msg = result.message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !result.ok && !stopped && !result.stderr.isEmpty { lastErrors[job] = "The check could not run: \(msg)" }
            Task { await refresh() }
            return
        }
        if !result.ok && !stopped {
            let msg = result.message.trimmingCharacters(in: .whitespacesAndNewlines)
            lastErrors[job] = msg.isEmpty ? "Backup failed (exit code \(result.status)). See the log." : msg
        } else if lastLine.contains("already running") {
            lastErrors[job] = "A backup of this job is already running."
        }
        Task { await refresh() }
    }

    func stop(_ job: String) {
        if let p = runs[job]?.process {
            runs[job]?.stopping = true
            p.terminate()  // SIGTERM: the CLI stops rsync, keeps the partial copy and releases the lock
            return
        }
        busyJobs.insert(job)
        Task {
            _ = await cli.run(["stop", job])
            busyJobs.remove(job)
            await refresh()
        }
    }

    /// Stop everything this app started (used when quitting).
    func stopAllOwnRuns() {
        for (job, r) in runs {
            runs[job]?.stopping = true
            r.process?.terminate()
        }
        for (_, r) in runs { r.process?.waitUntilExit() }
    }

    // MARK: other commands

    func initialise(_ job: JobStatus) {
        guard Alerts.confirm(
            title: "Prepare the backup folder for \"\(job.name)\"?",
            text: "DiskDiary will create \(job.dest) if needed and mark it as the destination of this job. Backups only ever write into a folder prepared this way.",
            ok: "Prepare folder")
        else { return }
        busyJobs.insert(job.name)
        Task {
            var r = await cli.run(["init", job.name])
            if !r.ok && r.message.contains("--force") {
                if Alerts.confirm(title: "The folder isn't empty",
                                  text: "\(job.dest) already contains files. Snapshots will be stored next to them. Use this folder anyway?",
                                  ok: "Use anyway") {
                    r = await cli.run(["init", "--force", job.name])
                } else {
                    busyJobs.remove(job.name); return
                }
            }
            busyJobs.remove(job.name)
            if !r.ok { Alerts.show(title: "Couldn't prepare the folder", text: r.message) }
            await refresh()
        }
    }

    /// The two launchd agents, turned on and off on their own.
    enum Agent: String {
        case auto, keepalive
        var label: String { "local.diskdiary.\(rawValue)" }
        var name: String { self == .auto ? "Automatic backups" : "The keepalive" }
    }

    /// Pause automatic backups: DURATION "1h", "tomorrow", or nil for until resumed.
    func pause(_ duration: String?) {
        Task {
            let r = await cli.run(["pause"] + (duration.map { [$0] } ?? []))
            if !r.ok { Alerts.show(title: "Couldn't pause automatic backups", text: r.message) }
            await refresh()
        }
    }

    func resumeAutomatic() {
        Task {
            _ = await cli.run(["resume"])
            await refresh()
        }
    }

    func install(_ agent: Agent) async {
        let r = await cli.run(["install", agent.rawValue])
        if !r.ok { Alerts.show(title: "Couldn't turn on \(agent.name.lowercased())", text: r.message) }
        await refresh()
    }

    func uninstall(_ agent: Agent) async {
        let r = await cli.run(["uninstall", agent.rawValue])
        if !r.ok { Alerts.show(title: "Couldn't turn off \(agent.name.lowercased())", text: r.message) }
        await refresh()
    }

    private func isOn(_ agent: Agent, in s: StatusReport?) -> Bool {
        guard let a = s?.agents else { return false }
        return agent == .auto ? a.auto : a.keepalive
    }

    func snapshots(_ job: String) async -> Result<ListReport.JobSnapshots, AppError> {
        let r = await cli.run(["list", "--json", job])
        guard r.ok else { return .failure(AppError(r.message)) }
        do {
            let rep = try JSON.decode(ListReport.self, from: Data(r.stdout.utf8))
            guard let j = rep.jobs.first else { return .failure(AppError("No such job")) }
            return .success(j)
        } catch {
            return .failure(AppError(error.localizedDescription))
        }
    }

    func changes(_ job: String, count: Int = 5) async -> Result<ChangesReport, AppError> {
        let r = await cli.run(["changes", "--json", "-n", String(count), job])
        guard r.ok else { return .failure(AppError(r.message)) }
        do { return .success(try JSON.decode(ChangesReport.self, from: Data(r.stdout.utf8))) }
        catch { return .failure(AppError(error.localizedDescription)) }
    }

    func versions(_ job: String, path: String) async -> Result<VersionsReport, AppError> {
        let r = await cli.run(["versions", "--json", job, path])
        guard r.ok else { return .failure(AppError(r.message)) }
        do { return .success(try JSON.decode(VersionsReport.self, from: Data(r.stdout.utf8))) }
        catch { return .failure(AppError(error.localizedDescription)) }
    }

    /// What the backup that made SNAPSHOT changed since the one before it.
    func diff(_ job: String, snapshot: String) async -> Result<DiffReport, AppError> {
        let r = await cli.run(["diff", "--json", job, snapshot])
        guard r.ok else { return .failure(AppError(r.message)) }
        do { return .success(try JSON.decode(DiffReport.self, from: Data(r.stdout.utf8))) }
        catch { return .failure(AppError(error.localizedDescription)) }
    }

    func history(_ job: String) async -> Result<HistoryReport, AppError> {
        let r = await cli.run(["history", "--json", "-n", "20", job])
        guard r.ok else { return .failure(AppError(r.message)) }
        do { return .success(try JSON.decode(HistoryReport.self, from: Data(r.stdout.utf8))) }
        catch { return .failure(AppError(error.localizedDescription)) }
    }

    /// Finder's iPhone backups on this Mac and the devices connected now.
    func iphoneDevices() async -> Result<IPhoneDevicesReport, AppError> {
        let r = await cli.run(["iphone-devices", "--json"])
        guard r.ok else { return .failure(AppError(r.message)) }
        do { return .success(try JSON.decode(IPhoneDevicesReport.self, from: Data(r.stdout.utf8))) }
        catch { return .failure(AppError(error.localizedDescription)) }
    }

    /// Problems in the setup. doctor exits 1 when it found errors; the JSON is there either way.
    func doctor() async -> Result<DoctorReport, AppError> {
        let r = await cli.run(["doctor", "--json"])
        guard let report = try? JSON.decode(DoctorReport.self, from: Data(r.stdout.utf8)) else {
            return .failure(AppError(r.message.isEmpty ? "diskdiary doctor gave no answer" : r.message))
        }
        return .success(report)
    }

    /// Fix a problem doctor found ("changes" and "verify_problems" only show
    /// something: DoctorView handles them).
    func fix(_ p: DoctorReport.Problem) async {
        let job = status?.jobs.first { $0.name == p.job }
        switch p.action {
        case "run": backUp(p.job)
        case "accept_shrink":
            if Alerts.confirm(title: "Save the backup of \"\(p.job)\" anyway?",
                              text: "\(p.detail) Save it only if you deleted or moved those files on purpose.",
                              ok: "Back Up and Save") {
                backUp(p.job, acceptShrink: true)
            }
        case "init": if let job { initialise(job) }
        case "spotlight_off": if let job { turnOffSpotlight(job) }
        case "unlock":
            let r = await cli.run(["unlock", p.job])
            if !r.ok { Alerts.show(title: "Couldn't remove the lock", text: r.message) }
        case "prune":
            let r = await cli.run(["prune", p.job])
            if !r.ok { Alerts.show(title: "Couldn't clean up", text: r.message) }
        case "reinstall":
            let r = await cli.run(["install"] + (p.agent.map { [$0] } ?? []))
            if !r.ok { Alerts.show(title: "Couldn't reinstall the agent", text: r.message) }
        case "resume": _ = await cli.run(["resume"])
        case "verify":
            // Only a check doctor is known to suggest is run; anything else stays text.
            guard let args = Self.verifyArgs(fix: p.fix, job: p.job) else {
                Alerts.show(title: "Run this check in Terminal", text: p.fix)
                break
            }
            if args.contains("--full") && !args.contains("--snapshot-only") { verifyWholeBackup(p.job) }
            // A sample or snapshot check: short enough to run without progress.
            else { _ = await cli.run(args) }
        case "full_disk_access": FullDiskAccessNote.openSettings()
        case "open_config":
            // Through a symlinked config (dotfiles) to the real file, and only a plain file.
            let real = URL(fileURLWithPath: configPath).resolvingSymlinksInPath().path
            if !SafeOpen.file(real) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: configPath)]) }
        default: SettingsWindow.show()
        }
        await refresh()
    }

    /// The arguments of a check doctor suggests for JOB ("diskdiary verify
    /// [--snapshot-only] [--full | --sample N%] JOB [SNAPSHOT]"), nil for any
    /// other text: the fix comes from state on the backup disk.
    static func verifyArgs(fix: String, job: String) -> [String]? {
        let prefix = "diskdiary verify "
        guard fix.hasPrefix(prefix), !job.isEmpty else { return nil }
        var rest = Substring(fix.dropFirst(prefix.count))
        var opts: [String] = []
        while true {
            if rest.hasPrefix("--snapshot-only ") { opts.append("--snapshot-only"); rest = rest.dropFirst(16) }
            else if rest.hasPrefix("--full ") { opts.append("--full"); rest = rest.dropFirst(7) }
            else if let m = rest.prefixMatch(of: #/--sample ([0-9]{1,3})% /#) { opts += ["--sample", "\(m.1)%"]; rest = rest[m.range.upperBound...] }
            else { break }
        }
        if rest == job { return ["verify"] + opts + ["--", job] }
        // A snapshot after the job: YYYY-MM-DD_HHMMSS.
        guard rest.hasPrefix(job + " "), opts.contains("--snapshot-only") else { return nil }
        let snap = rest.dropFirst(job.count + 1)
        guard snap.wholeMatch(of: #/[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}/#) != nil else { return nil }
        return ["verify"] + opts + ["--", job, String(snap)]
    }

    /// Copy SNAPSHOT of an iPhone job back to where Finder keeps its backups,
    /// so Finder can restore the iPhone from it. With progress and Stop.
    func prepareIPhoneRestore(_ job: String, snapshot: String, overwrite: Bool = false) {
        guard runs[job] == nil else { return }
        lastErrors[job] = nil
        runs[job] = RunState(restoring: true, restoreSnapshot: snapshot)
        let p = cli.start(["iphone-restore", "--progress"] + (overwrite ? ["--overwrite"] : []) + [job, snapshot], onLines: { lines in
            Task { @MainActor in AppModel.shared.handle(lines: lines, job: job) }
        }, onExit: { result in
            Task { @MainActor in AppModel.shared.finished(job: job, result: result) }
        })
        if p == nil { return }
        runs[job]?.process = p
    }

    private func restoreFinished(job: String, snapshot: String, result: CLI.Result, output: [String], stopped: Bool) {
        defer { Task { await refresh() } }
        if stopped { return }
        let msg = result.message.trimmingCharacters(in: .whitespacesAndNewlines)
        if !result.ok {
            if msg.contains("already has a backup") {
                NSApp.activate()
                if Alerts.confirm(title: "Finder already has a backup of this iPhone",
                                  text: "DiskDiary can move it aside (it stays in Finder's MobileSync folder, renamed \"moved aside\") and put snapshot \(snapshot) in its place. Nothing is deleted.",
                                  ok: "Move Aside and Continue") {
                    prepareIPhoneRestore(job, snapshot: snapshot, overwrite: true)
                }
                return
            }
            lastErrors[job] = msg.isEmpty ? "The copy for Finder failed (exit code \(result.status)). See the log." : msg
            return
        }
        NSApp.activate()
        Alerts.show(title: "Ready to restore from Finder",
                    text: IPhoneRestore.instructions(from: output) ?? "Connect the iPhone, select it in Finder's sidebar and click Restore Backup, then choose this backup.")
    }

    /// Copy PATH out of SNAPSHOT: next to the original (TO nil), into the
    /// folder TO, or over the original (OVERWRITE). Returns where it went.
    func restore(_ job: String, snapshot: String, path: String, to: String? = nil, overwrite: Bool = false) async -> Result<String, AppError> {
        let r = await cli.run(["restore"] + (overwrite ? ["--overwrite"] : []) + ["--", job, snapshot, path] + (to.map { [$0] } ?? []))
        guard r.ok else { return .failure(AppError(r.message)) }
        return .success(restoredTarget(r.stdout) ?? to ?? path)
    }

    /// Pick a file or folder in a job's source (or in one of its snapshots)
    /// and open its versions.
    func chooseVersions(of job: String, source: String, open: (VersionsTarget) -> Void) {
        NSApp.activate()
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = true
        p.message = "Choose a file or folder of \(job) to see its versions"
        p.prompt = "Show Versions"
        p.directoryURL = URL(fileURLWithPath: Paths.existingAncestor(source))
        guard Alerts.runInFront(p) == .OK, let url = p.url else { return }
        open(VersionsTarget(job: job, path: url.path))
    }

    /// Add an exclude pattern to a job, unless it is already there.
    func addExclude(_ pattern: String, to job: String) async throws {
        var doc = loadDocument()
        var jc = JobConfig(from: doc, name: job)
        guard !jc.excludes.contains(pattern) else { return }
        jc.excludes.append(pattern)
        jc.write(to: &doc)
        try await save(doc)
    }

    /// Turn Spotlight indexing of a job's backup disk off. macOS asks for an
    /// administrator password.
    func turnOffSpotlight(_ job: JobStatus) { setSpotlight(job, on: false) }

    /// Turn Spotlight indexing of a job's backup disk on or off, then read
    /// the state back: mdutil can exit 0 and leave it as it was. It is tried
    /// without a password first: that works on disks that ignore ownership,
    /// and there the administrator's mdutil can fail, because macOS privacy
    /// may hide a removable disk from it ("could not resolve path", exit 0).
    func setSpotlight(_ job: JobStatus, on: Bool) {
        guard let mp = Volume.info(for: Paths.existingAncestor(job.dest))?["MountPoint"] as? String, mp.hasPrefix("/Volumes/") else {
            Alerts.show(title: "Backup disk not connected", text: "Connect the disk that holds \(job.dest) first.")
            return
        }
        let disk = (mp as NSString).lastPathComponent
        guard Alerts.confirm(
            title: on ? "Turn on Spotlight on \(disk)?" : "Turn off Spotlight on \(disk)?",
            text: on
                ? "Spotlight indexes every snapshot, which slows backups down and fills search results with old copies. macOS may ask for an administrator password."
                : "Spotlight indexes every snapshot, which slows backups down and fills search results with old copies. This stops indexing the whole disk. You can turn it back on in Settings > Jobs. macOS may ask for an administrator password.",
            ok: on ? "Turn On" : "Turn Off")
        else { return }
        if Volume.setSpotlight(mp, on: on) { refreshSoon(); return }
        let quoted = mp.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let source = "do shell script \"/usr/bin/mdutil -i \(on ? "on" : "off") \" & quoted form of \"\(quoted)\" & \" 2>&1\" with administrator privileges"
        var err: NSDictionary?
        let said = NSAppleScript(source: source)?.executeAndReturnError(&err).stringValue ?? ""
        if let err {
            if (err[NSAppleScript.errorNumber] as? Int) != -128 {
                Alerts.show(title: on ? "Couldn't turn on Spotlight" : "Couldn't turn off Spotlight",
                            text: err[NSAppleScript.errorMessage] as? String ?? "Unknown error")
            }
        } else if Volume.spotlightState(mp) == (on ? "off" : "on") {
            // mdutil reports its failures on the output and still exits 0.
            let why = said.split(whereSeparator: \.isNewline).first { $0.contains("Error") }.map { " macOS said: \($0.trimmingCharacters(in: .whitespaces))" } ?? ""
            Alerts.show(title: on ? "Spotlight is still off" : "Spotlight is still on",
                        text: (on
                            ? "macOS didn't turn on indexing on \(disk). Check that the disk isn't listed in System Settings > Spotlight > Search Privacy."
                            : "macOS didn't turn off indexing on \(disk). Try again, or add the disk in System Settings > Spotlight > Search Privacy.") + why)
        }
        refreshSoon()
    }

    // MARK: launchd agents

    private var agentsChecked = false

    /// Agents installed by an older version run /bin/zsh, or point to the app
    /// under another name or place. Reinstall them once so they run through
    /// this app, which is the one holding Full Disk Access.
    private func updateAgentsIfNeeded(_ s: StatusReport) async {
        guard !agentsChecked, !SelfTest.active else { return }
        agentsChecked = true
        guard customConfigPath.isEmpty,
              s.agents.auto || s.agents.keepalive,
              Self.isInstalledCopy,
              let exe = Bundle.main.executablePath else { return }
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
        for agent in [Agent.auto, .keepalive] where isOn(agent, in: s) {
            guard let d = NSDictionary(contentsOf: dir.appendingPathComponent("\(agent.label).plist")),
                  let args = d["ProgramArguments"] as? [String], let first = args.first,
                  first != exe else { continue }
            _ = await cli.run(["install", agent.rawValue])
        }
        // A keepalive started by an older version goes on running its code
        // (for days) until it is restarted: restart it once after an update.
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        if isOn(.keepalive, in: s), !build.isEmpty, Self.saved("keepaliveRestartedForBuild") as? String != build {
            defaults.set(build, forKey: "keepaliveRestartedForBuild")
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            p.arguments = ["kickstart", "-k", "gui/\(getuid())/\(Agent.keepalive.label)"]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
            // The restart can fail without a word: launchd has taken up to
            // 40 s to start the new code, so look after a minute.
            let label = Agent.keepalive.label
            let plist = dir.appendingPathComponent("\(label).plist").path
            Task.detached {
                try? await Task.sleep(for: .seconds(60))
                guard !Launchd.isRunning(label) else { return }
                Launchd.reload(label, plist: plist)
                await AppModel.shared.refreshSoon()
            }
        }
    }

    /// True for a copy of the app in /Applications or ~/Applications. Another
    /// copy (a download opened in place, which macOS may run from a random
    /// translocated path, or a build folder) must not take the agents over:
    /// they would point to a path that goes away.
    static var isInstalledCopy: Bool {
        let path = Bundle.main.bundlePath
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return !path.contains("/AppTranslocation/")
            && (path.hasPrefix("/Applications/") || path.hasPrefix(home + "/Applications/"))
    }

    // MARK: Dock

    /// Show the app in the Dock: always when the user chose it, otherwise
    /// only while one of its windows is open.
    var showInDock: Bool {
        didSet { defaults.set(showInDock, forKey: "showInDock"); updateDockIcon() }
    }

    func updateDockIcon() {
        let windowOpen = NSApp.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) && !($0 is NSPanel) }
        let policy: NSApplication.ActivationPolicy = showInDock || windowOpen ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }

    var logDir: String {
        status?.logDir ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/diskdiary").path
    }

    func rsyncLogPath(_ job: String) -> String { RsyncLog.path(logDir: logDir, job: job) }

    func openLogs(job: String? = nil) {
        let dir = status?.logDir ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/diskdiary").path
        if let job, SafeOpen.file(URL(fileURLWithPath: dir).appendingPathComponent("\(job).log").path) { return }
        guard FileManager.default.fileExists(atPath: dir) else {
            Alerts.show(title: "No logs yet", text: "Logs appear in \(dir) after the first backup.")
            return
        }
        SafeOpen.folder(dir)
    }

    // MARK: backups brought from another Mac

    private var lookingForBackups = false
    /// Disks mounted while a lookup was running (several at once from a dock).
    private var pendingBackupVolumes: [String] = []

    /// Backups the user said no to; not offered again unless asked for.
    private var declinedBackups: Set<String> {
        get { Set(Self.saved("declinedBackups") as? [String] ?? []) }
        set { defaults.set(Array(newValue).sorted(), forKey: "declinedBackups") }
    }

    /// Look for diskdiary backups that aren't set up on this Mac (on VOLUME,
    /// or on every connected disk) and offer to set them up with `adopt`.
    /// EXPLICIT: asked for from Settings, so report when nothing is found
    /// and offer backups declined before too.
    func offerFoundBackups(on volume: String? = nil, explicit: Bool = false) async {
        guard Self.engineFound else { return }
        if lookingForBackups {
            if let volume, !explicit { pendingBackupVolumes.append(volume) }
            return
        }
        lookingForBackups = true
        await lookForBackups(on: volume, explicit: explicit)
        while !pendingBackupVolumes.isEmpty {
            await lookForBackups(on: pendingBackupVolumes.removeFirst(), explicit: false)
        }
        lookingForBackups = false
    }

    private func lookForBackups(on volume: String?, explicit: Bool) async {
        let r = await cli.run(["adopt", "--json"] + (volume.map { [$0] } ?? []))
        guard r.ok, let report = try? JSON.decode(AdoptReport.self, from: Data(r.stdout.utf8)) else {
            if explicit { Alerts.show(title: "Couldn't look for backups", text: r.message) }
            return
        }
        let declined = declinedBackups
        // A name or path with control characters is not offered (the engine refuses them too).
        func plain(_ s: String) -> Bool { !s.unicodeScalars.contains { $0.properties.generalCategory == .control } }
        let found = report.backups.filter {
            $0.status == "new" && (explicit || !declined.contains($0.path)) && plain($0.job) && plain($0.path) && plain($0.source)
                && $0.path.hasPrefix("/")   // adopt takes no "--": never an argument that looks like an option
        }
        guard !found.isEmpty else {
            if explicit {
                Alerts.show(title: "No new backups found",
                            text: report.backups.isEmpty
                                ? "There are no DiskDiary backups on the connected disks."
                                : "Every DiskDiary backup on the connected disks is already set up on this Mac.")
            }
            return
        }
        let title = found.count == 1
            ? "Found an existing DiskDiary backup on this disk. Set it up on this Mac?"
            : "Found \(found.count) existing DiskDiary backups. Set them up on this Mac?"
        // The settings come from the disk, which anyone may have prepared: say
        // what each backup would copy, and where to.
        let lines = found.map { b in
            "\(b.job): \(b.snapshots) snapshot(s)\nBacks up: \(b.source)\nTo: \(b.path)"
                + (b.sourceAvailable ? "" : "\nThis folder isn't connected; you can change it in Settings.")
                + (Self.sensitiveSource(b.source).map { "\nWarning: this backs up \($0). Set it up only if you made this backup." } ?? "")
        }
        let text = lines.joined(separator: "\n\n")
            + "\n\nThe settings saved on the disk are added to your configuration, and new backups continue from the latest snapshot. Nothing on the disk changes."
        guard Alerts.confirm(title: title, text: text, ok: "Set Up") else {
            declinedBackups = declined.union(found.map(\.path))
            return
        }
        let a = await cli.run(["adopt"] + found.map(\.path))
        await refresh()
        guard a.ok else { Alerts.show(title: "Couldn't set up the backup", text: a.message); return }
        if status?.agents.auto == false, !SelfTest.active,
           Alerts.confirm(title: "Back up automatically?",
                          text: "Turn on automatic backups, so this Mac backs up whenever the disks are connected, as before.",
                          ok: "Turn On") {
            await install(.auto)
        }
    }

    /// What SOURCE is when copying it to someone's disk would expose a lot:
    /// the startup disk, the home folder, or folders macOS protects. Nil otherwise.
    static func sensitiveSource(_ source: String) -> String? {
        var s = URL(fileURLWithPath: (source as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath().path
        if s == "/System/Volumes/Data" { s = "/" }
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path
        if s == "/" { return "the whole startup disk" }
        if s == home { return "your whole home folder" }
        if FullDiskAccess.reason(source: s) != nil { return "folders macOS protects (such as Mail, Messages or Photos)" }
        return nil
    }

    // MARK: config file

    func loadDocument() -> IniDocument {
        let text = (try? String(contentsOfFile: configPath, encoding: .utf8)) ?? ""
        return IniDocument(text: text)
    }

    static let starterConfig = """
    # diskdiary configuration. See config.example in the diskdiary repository
    # for every setting. The diskdiary app edits this file in place and keeps
    # your comments.

    [global]
    notify = yes

    """

    func createConfig() async {
        do { try await save(IniDocument(text: Self.starterConfig)) } catch {
            Alerts.show(title: "Couldn't create the configuration", text: error.localizedDescription)
        }
    }

    /// Validate with `diskdiary check` on a temporary copy, then replace the
    /// config atomically, keeping the previous version as config.bak.
    func save(_ doc: IniDocument) async throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("diskdiary-config-\(UUID().uuidString)")
        try doc.text.write(to: tmp, atomically: true, encoding: .utf8)
        defer { try? fm.removeItem(at: tmp) }
        let r = await cli.run(["check"], config: tmp.path)
        guard r.ok else {
            throw AppError(r.message.replacingOccurrences(of: tmp.path, with: "config"))
        }
        // Through a symlinked config (dotfiles) to the real file.
        let url = URL(fileURLWithPath: configPath).resolvingSymlinksInPath()
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: url.path) {
            let bak = url.appendingPathExtension("bak")
            try? fm.removeItem(at: bak)
            try fm.copyItem(at: url, to: bak)
        }
        try doc.text.write(to: url, atomically: true, encoding: .utf8)
        await refresh()
        // Agents that are on pick up new jobs, keepalives and intervals.
        let on = [Agent.auto, .keepalive].filter { isOn($0, in: status) }
        for agent in on {
            let r = await cli.run(["install", agent.rawValue])
            if r.ok { continue }
            if r.message.contains("nothing to install") {
                _ = await cli.run(["uninstall", agent.rawValue])   // nothing left for it to do
            } else {
                Alerts.show(title: "Couldn't update \(agent.name.lowercased())", text: r.message)
            }
        }
        if !on.isEmpty { await refresh() }
    }

    // MARK: login item

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                Alerts.show(title: "Couldn't change the login item", text: error.localizedDescription)
            }
        }
    }
}

// MARK: - AppKit helpers

/// Opens what is on a backup disk or in the log folder only when it is what
/// it looks like: a link or a folder named like a snapshot could be an app,
/// which NSWorkspace.open would launch.
@MainActor
enum SafeOpen {
    private static func type(_ path: String) -> mode_t? {
        var st = stat()
        return lstat(path, &st) == 0 ? st.st_mode & S_IFMT : nil
    }

    /// Show a plain folder in a Finder window; false (with an alert) otherwise.
    @discardableResult
    static func folder(_ path: String) -> Bool {
        guard type(path) == S_IFDIR, NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path) else {
            Alerts.show(title: "Can't open \((path as NSString).lastPathComponent)", text: "\(path) isn't a plain folder.")
            return false
        }
        return true
    }

    /// Open a plain file with its app; false when PATH is not one.
    @discardableResult
    static func file(_ path: String) -> Bool {
        guard type(path) == S_IFREG else { return false }
        return NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }
}

@MainActor
enum Alerts {
    static func confirm(title: String, text: String, ok: String) -> Bool {
        if SelfTest.active { print("  (confirm) \(title)"); return true }
        NSApp.activate()
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: ok)
        a.addButton(withTitle: "Cancel")
        return runInFront(a) == .alertFirstButtonReturn
    }

    static func show(title: String, text: String) {
        if SelfTest.active { print("  (alert) \(title): \(text)"); return }
        NSApp.activate()
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        _ = runInFront(a)
    }

    /// Run A modally above every other app's windows. DiskDiary lives in the
    /// menu bar, and macOS may refuse to activate it (another app keeps the
    /// focus): a plain runModal then opens behind that app's windows, and
    /// every DiskDiary control, the menu bar panel's included, only beeps
    /// until the hidden alert is answered.
    static func runInFront(_ a: NSAlert) -> NSApplication.ModalResponse {
        a.layout()
        a.window.level = .floating
        a.window.center()
        a.window.orderFrontRegardless()
        return a.runModal()
    }

    /// The same for an open panel.
    static func runInFront(_ p: NSOpenPanel) -> NSApplication.ModalResponse {
        p.level = .floating
        p.orderFrontRegardless()
        return p.runModal()
    }

    static func chooseFolder(message: String, start: String?, canCreate: Bool) -> String? {
        NSApp.activate()
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = canCreate
        p.allowsMultipleSelection = false
        p.message = message
        p.prompt = "Choose"
        if let start, !start.isEmpty {
            p.directoryURL = URL(fileURLWithPath: Paths.existingAncestor(start))
        }
        return runInFront(p) == .OK ? p.url?.path : nil
    }
}

@MainActor
enum MenuBarIcon {
    private static var cache: [AppModel.MenuBarState: NSImage] = [:]

    /// menubar-STATE.png and @2x from the app's Resources, as a template.
    static func image(_ state: AppModel.MenuBarState) -> NSImage? {
        if let img = cache[state] { return img }
        guard let found = NSImage(named: "menubar-\(state.rawValue)"),
              let img = found.copy() as? NSImage else { return nil }
        img.size = NSSize(width: 18, height: 18)
        img.isTemplate = true
        cache[state] = img
        return img
    }
}
