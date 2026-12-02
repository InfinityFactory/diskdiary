import Darwin
import DiskdiaryCore
import Foundation

// doctor: problems in the setup, each with how to fix it.

/// One finding: level (error, warning, info), job ("" for the whole
/// setup), title, detail, the command that fixes it, and an action name the
/// app turns into a button.
struct Finding { let level, job, title, detail, fix, action: String }
var FINDINGS: [Finding] = []
func finding(_ level: String, _ job: String, _ title: String, _ detail: String, _ fix: String, _ action: String) {
    FINDINGS.append(Finding(level: level, job: job, title: title, detail: detail, fix: fix, action: action))
}

func agentsDir() -> String { TestHooks.env("DISKDIARY_AGENTS_DIR") ?? (HOME + "/Library/LaunchAgents") }

/// The ProgramArguments of a launchd plist.
func agentArguments(_ file: String) -> [String] {
    guard let data = FileManager.default.contents(atPath: file),
          let p = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
          let a = p["ProgramArguments"] as? [Any] else { return [] }
    var r: [String] = []
    // plutil -extract ProgramArguments.N raw, until one is not a value.
    for v in a { guard let s = plistRaw(v) else { break }; r.append(s.chompingNewlines) }
    return r
}

func doctorAgents() {
    for label in [LABEL_AUTO, LABEL_KEEPALIVE] {
        let which = String(label.dropFirst("local.diskdiary.".count))
        let what = which == "keepalive" ? "the disks are not kept awake" : "automatic backups don't run"
        let file = agentsDir() + "/\(label).plist"
        guard isFile(file) else { continue }
        let pa = agentArguments(file)
        let prog = pa.first ?? ""
        let cfg: String = { if let i = pa.firstIndex(of: "--config"), i + 1 < pa.count { return pa[i + 1] }; return "" }()
        if prog.isEmpty || access(prog, X_OK) != 0 {
            finding("error", "", "The \(which) agent starts a program that is gone",
                    "launchd runs \(prog.isEmpty ? "nothing" : prog) (the app or diskdiary was moved or deleted), so \(what).",
                    "diskdiary install \(which)", "reinstall")
        } else if prog == "/bin/zsh" && !isFile(pa.count > 1 ? pa[1] : "") {
            finding("error", "", "The \(which) agent starts a script that is gone",
                    "launchd runs \(pa.count > 1 ? pa[1] : "") with zsh, and it no longer exists.", "diskdiary install \(which)", "reinstall")
        } else if !cfg.isEmpty && cfg != resolvedPath(CONFIG) {
            finding("warning", "", "The \(which) agent uses another config",
                    "It reads \(cfg), not \(resolvedPath(CONFIG)).", "diskdiary install \(which)", "reinstall")
        }
        // Agents from before 0.7.4 ran /bin/zsh and the script.
        if prog == "/bin/zsh" && isFile(pa.count > 1 ? pa[1] : "") {
            finding("warning", "", "The \(which) agent runs the old zsh script",
                    "launchd runs \(pa[1]) with zsh; diskdiary is now a program of its own.",
                    "diskdiary install \(which)", "reinstall")
        }
        if !agentLoaded(label) {
            finding("warning", "", "The \(which) agent is installed but not loaded",
                    "\(file) exists, but launchd is not running it (it was unloaded, or loading it failed).",
                    "diskdiary install \(which)", "reinstall")
        }
    }
    let f = logDir() + "/.agent-error"
    if isNonEmpty(f) { finding("error", "", "Automatic backups can't run", fileValue(f), "", "") }
    if let pu = pausedUntil() {
        finding("info", "", "Automatic backups are paused", "Paused \(pauseText(pu)).", "diskdiary resume", "resume")
    }
}

func doctorJob(_ j: String) {
    let dest = jcfg(j, "dest")
    let r = jobReady(j)
    if r == 2 {
        switch REASON_CODE {
        case "not_initialised": finding("warning", j, "The backup folder is not set up", REASON, "diskdiary init \(j)", "init")
        case "no_access": finding("error", j, "macOS blocks access to the backup", REASON, "", "full_disk_access")
        case "source_empty": finding("error", j, "The source is empty", "\(REASON). A failing disk, or another disk with the same name?", "", "")
        case "iphone_tools": finding("error", j, "libimobiledevice is missing", "Direct iPhone backups use its idevicebackup2. Install it with Homebrew, or switch the job to Finder backups.", "brew install libimobiledevice", "")
        default: finding("error", j, "Can't back up", REASON, "", "edit_job")
        }
    }
    for w in riskyOptions(j) where !w.isEmpty {
        let head = w.components(separatedBy: ": ")[0]
        let rest = w.range(of: ": ").map { String(w[$0.upperBound...]) } ?? w
        finding("warning", j, "Risky rsync option \(head)", rest, "edit rsync_options in the config", "edit_job")
    }
    if let h = historyEntry(j), h[1] == "failed" {
        if h[6] == "shrink" {
            finding("error", j, "The last backup was not saved", h[7], "diskdiary run --accept-shrink \(j)", "accept_shrink")
        } else if h[6] == "disk_full" {
            finding("error", j, "The backup disk is full", h[7], "set min_free_gb (or fewer keep_* snapshots) for \(j) in the config", "edit_job")
        } else {
            finding("warning", j, "The last backup failed \(humanAge(now() - (Int(h[0]) ?? 0)))", h[7], "diskdiary run \(j)", "run")
        }
    }
    if isIphone(j) && iphoneEncrypted(j) == "false" {
        finding("info", j, "The iPhone backups are not encrypted",
                "Unencrypted iPhone backups leave out Health data, saved passwords and Wi-Fi settings. Turn on \"Encrypt local backup\" for the iPhone in Finder; DiskDiary never needs the password.",
                "Finder > the iPhone > General > Encrypt local backup", "")
    }
    // The rest is on the backup disk.
    guard onMountedVolume(dest), isFile("\(dest)/\(MARKER)") else { return }
    var pid = ""
    if isDir("\(dest)/.diskdiary.lock") {
        if let p = lockPid(dest) {
            pid = p
            finding("info", j, "A backup is running", "Process \(p) holds the lock since \(dateMinutes(lockSince(dest) ?? 0)).", "diskdiary stop \(j)", "")
        } else {
            finding("info", j, "A stale lock is left", "A backup that ended without cleaning up left \(dest)/.diskdiary.lock. The next backup removes it.", "diskdiary unlock \(j)", "unlock")
        }
    }
    let half = halfDeleted(dest)
    if !half.isEmpty {
        finding("warning", j, "\(half.count) half-deleted snapshot(s) use space",
                "Deleting \(half.map(basename).joined(separator: ", ")) was interrupted.", "diskdiary prune \(j)", "prune")
    }
    if isDir("\(dest)/\(INPROGRESS)") && pid.isEmpty {
        let age = now() - (mtime("\(dest)/\(INPROGRESS)") ?? 0)
        if age > 7 * 86400 {
            finding("warning", j, "An interrupted backup has been waiting for \(age / 86400) days",
                    "The next backup resumes it; until then the newest snapshot is older than it looks.", "diskdiary run \(j)", "run")
        }
    }
    let mp = volInfo(existingParent(dest), "MountPoint") ?? ""
    if spotlightState(mp) == "on" {
        finding("warning", j, "Spotlight indexes the backup disk",
                "Indexing \(mp) slows backups down and every snapshot shows up in searches. In the app: Settings > Jobs > \(j), Spotlight on the backup disk.", "diskdiary spotlight off \(j)", "spotlight_off")
    }
    if let vr = verifyResult(dest), vr.int("corrupted") + vr.int("unreadable") != 0 {
        let vp = vr.problems.prefix(3).map { p -> String in
            guard let t = p.firstIndex(of: "\t") else { return p }
            return p.replacingCharacters(in: t...t, with: ": ")
        }
        finding("error", j, "The last check found \(vr.int("corrupted") + vr.int("unreadable")) damaged or unreadable file(s)",
                "\(vp.joined(separator: "; ")). Compare them with the source; a disk with read errors may be failing.",
                "diskdiary verify --full \(j)", "verify_problems")
    } else if isDir("\(dest)/\(VERIFY_STATE)") && lockPid(dest, VERIFY_LOCK) == nil {
        let vpa = fileValue("\(dest)/\(VERIFY_STATE)/params").split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).map(String.init)
        var vfix = "diskdiary verify"
        let depth = vpa.count > 1 ? vpa[1] : ""
        // The state is on the backup disk: only values the check could have
        // written go into the command the app runs.
        if depth == "full" { vfix += " --full" }
        if depth.hasPrefix("sample:"), String(depth.dropFirst(7)).isDigits { vfix += " --sample \(depth.dropFirst(7))%" }
        vfix += " \(j)"
        if vpa.count > 2 && vpa[2] == "snapshot" && isSnapshotName(vpa.first ?? "") {
            if let r = vfix.range(of: "verify") { vfix.replaceSubrange(r, with: "verify --snapshot-only") }
            vfix += " \(vpa.first ?? "")"
        }
        finding("info", j, "A stopped check will resume", "Run the same check again to finish it.", vfix, "verify")
    }
    if let days = spaceForecast(j), days < 30 {
        finding("warning", j, "The backup disk will be full \(forecastText(days))",
                "At the rate the free space shrank over the last backups. Exclude what changes most, or keep fewer snapshots.",
                "diskdiary changes \(j)", "changes")
    }
}

func doctorPhotos(_ j: String) {
    if photosReady(j) == 2 {
        finding("error", j, "Photos can't be imported", "\(REASON). Install DiskDiary.app and set up the import there.", "", "")
    }
    if let h = historyEntry(j), h[1] == "failed" {
        finding("error", j, "The last photo import failed", h[7], "diskdiary run \(j)", "run")
    }
}

/// The half-deleted snapshots in DEST (.deleting-*), as paths.
func halfDeleted(_ dest: String) -> [String] {
    (listDir(dest) ?? []).filter { $0.hasPrefix(".deleting-") }.sorted { $0.cLess($1) }
        .map { "\(dest)/\($0)" }.filter { p in var st = stat(); return lstat(p, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR }
}

/// doctor [--json]; CONFIG_ERROR when the config did not load. Its status:
/// 1 when there is an error.
func cmdDoctor(_ args: [String], configError: String) -> Int32 {
    let json = args.first == "--json"
    if !exists(CONFIG) {
        finding("error", "", "No config yet", "\(CONFIG) does not exist.", "open the DiskDiary app, or copy config.example to \(CONFIG)", "open_settings")
    } else if !configError.isEmpty {
        finding("error", "", "The config doesn't load", configError, "edit \(CONFIG)", "open_config")
    }
    do { try findRsync() } catch let e as DieError {
        finding("error", "", "rsync 3 is missing", e.message, "brew install rsync", "")
    } catch {}
    RSYNC = ""   // found in a subshell by the script: not kept
    // Full Disk Access only matters for jobs that back up folders macOS
    // protects; iPhone jobs report a blocked Finder folder themselves.
    if !FullDiskAccess.granted {
        let who = ProcessInfo.processInfo.environment["DISKDIARY_APP"].map { _ in "DiskDiary" } ?? "the app you run diskdiary in (Terminal)"
        for j in JOBS where !isPhotos(j) && !isIphone(j) {
            guard let why = FullDiskAccess.reason(source: jcfg(j, "source"), home: HOME) else { continue }
            finding("warning", j, "Needs Full Disk Access",
                    "\(why) Without it they are left out of the backup, and each backup ends with warnings. Give Full Disk Access to \(who), or back up a folder that doesn't need it.",
                    "System Settings > Privacy & Security > Full Disk Access", "full_disk_access")
        }
    }
    doctorAgents()
    for j in JOBS { if isPhotos(j) { doctorPhotos(j) } else { doctorJob(j) } }

    if json {
        let items = FINDINGS.map {
            "{\"level\":\(jsonStr($0.level)),\"job\":\(jsonStr($0.job)),\"title\":\(jsonStr($0.title)),\"detail\":\(jsonStr($0.detail)),\"fix\":\(jsonStr($0.fix)),\"action\":\(jsonStr($0.action))}"
        }
        out("{\"version\":\(jsonStr(ddVersion)),\"config\":\(jsonStr(resolvedPath(CONFIG))),\"problems\":[\(items.joined(separator: ","))]}")
    } else {
        if FINDINGS.isEmpty { out("no problems found") }
        for f in FINDINGS {
            out("\(f.level): \(f.job.isEmpty ? "" : "\(f.job): ")\(f.title)")
            out("    \(f.detail)")
            if !f.fix.isEmpty { out("    fix: \(f.fix)") }
        }
    }
    return FINDINGS.contains { $0.level == "error" } ? 1 : 0
}

