import Darwin
import DiskdiaryCore
import Foundation

// The launchd agents (automatic backups, keepalive) and the keepalive itself.

// ---------------------------------------------------------------- keepalive

/// Writes a tiny file every `interval` seconds so the enclosure never sees
/// the disk idle long enough to spin it down.
func keepaliveLoop(once: Bool) -> Int32 {
    if KEEPALIVES.isEmpty {
        // Under launchd: nothing to do is not an error (see cmdInstall).
        if envNonEmpty("DISKDIARY_LAUNCHD") != nil { return 0 }
        die("no [keepalive NAME] sections in \(CONFIG)")
    }
    var next: [String: Int] = [:], failed: [String: Bool] = [:]
    let me = executableIdentity()
    while true {
        // Updated (a new app or a brew upgrade): exit so launchd starts the
        // new version; otherwise this one would run the old code for days.
        if !once, let me, executableIdentity() != me {
            info("keepalive: diskdiary was updated, restarting")
            return 75
        }
        for k in KEEPALIVES {
            guard now() >= (next[k] ?? 0) else { continue }
            next[k] = now() + (Int(CFG["keepalive.\(k).interval"] ?? "60") ?? 60)
            guard keepaliveReady(k) else { continue }
            let vol = CFG["keepalive.\(k).volume"] ?? ""
            let text = "diskdiary keepalive \(strftime("%Y-%m-%d %H:%M:%S", now()))\n"
            var err = ""
            let fd = open("\(vol)/\(KEEPALIVE_FILE)", O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o644)
            if fd < 0 {
                err = String(cString: strerror(errno))
            } else {
                let d = Array(text.utf8)
                if d.withUnsafeBytes({ write(fd, $0.baseAddress, d.count) }) != d.count { err = String(cString: strerror(errno)) }
                close(fd)
            }
            if err.isEmpty {
                runCommand(["/bin/sync"])
                failed[k] = false
                if once { info("keepalive \(k): touched \(vol)") }
            } else if once || failed[k] != true {
                // Under launchd, report once per failure, not every interval.
                failed[k] = true
                var why = "cannot write to \(vol)"
                if err.contains("not permitted") {
                    why = "macOS blocked writing to \(vol): give Full Disk Access to DiskDiary (or to the diskdiary program when you use only the command line)"
                }
                warn("keepalive \(k): \(why)")
                if !once { notify("DiskDiary keepalive", why) }
            }
        }
        if once { return 0 }
        sleepSeconds(5)
    }
}

/// Inode and modification time of this program's file; nil when unknown.
func executableIdentity() -> String? {
    guard let path = Bundle.main.executablePath else { return nil }
    var st = stat()
    guard stat(path, &st) == 0 else { return "gone" }
    return "\(st.st_dev):\(st.st_ino):\(st.st_mtimespec.tv_sec)"
}

// ---------------------------------------------------------------- launchd

/// Path the launchd agents should run. A Homebrew install lives in a
/// versioned Cellar folder that disappears on upgrade; use its stable opt/
/// link instead.
func agentSelf() -> String {
    // zsh: (#b)(*)/Cellar/diskdiary/[^/]##/(*), the first * as long as it can be.
    let mark = "/Cellar/diskdiary/"
    var search = SELF.startIndex..<SELF.endIndex
    var best: (String, String)? = nil
    while let r = SELF.range(of: mark, range: search) {
        let after = SELF[r.upperBound...]
        if let slash = after.firstIndex(of: "/"), slash > after.startIndex {
            best = (String(SELF[..<r.lowerBound]), String(after[after.index(after: slash)...]))
        }
        search = SELF.index(after: r.lowerBound)..<SELF.endIndex
    }
    if let (head, tail) = best { return "\(head)/opt/diskdiary/\(tail)" }
    return SELF
}

/// The program launchd starts. Inside DiskDiary.app the agents run through
/// the app (`DiskDiary --cli ...`), so macOS checks the app's Full Disk
/// Access; otherwise this program itself.
func agentProgram() -> [String] {
    if IN_APP { return [SELF, "--cli"] }
    let me = agentSelf()
    let tail = "/Contents/Resources/diskdiary"
    if me.hasSuffix(tail) {
        let app = String(me.dropLast(tail.count))
        if app.hasSuffix(".app") {
            let exe = shellValue(["/usr/libexec/PlistBuddy", "-c", "Print :CFBundleExecutable", "\(app)/Contents/Info.plist"]) ?? ""
            if !exe.isEmpty && access("\(app)/Contents/MacOS/\(exe)", X_OK) == 0 {
                return ["\(app)/Contents/MacOS/\(exe)", "--cli"]
            }
        }
    }
    return [me]
}

func xmlEscape(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
}

/// Writes the agent's plist. False when FILE already has this content and
/// the agent is loaded, so the caller can skip the reload: reloading stops
/// a backup the agent is running (the app reinstalls the agents after every
/// saved change).
func writePlist(_ file: String, _ label: String, _ cmd: String, _ extra: String) -> Bool {
    let logd = logDir()
    runCommand(["mkdir", "-p", "--", logd, dirname(file)])
    let new = "\(file).new-\(PID)"
    var x = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>Label</key><string>\(label)</string>
          <key>ProgramArguments</key>
          <array>

        """
    for a in agentProgram() where !a.isEmpty { x += "    <string>\(xmlEscape(a))</string>\n" }
    x += """
            <string>--config</string>
            <string>\(xmlEscape(resolvedPath(CONFIG)))</string>
            <string>\(cmd)</string>
          </array>
          <key>EnvironmentVariables</key>
          <dict>
            <key>DISKDIARY_LAUNCHD</key><string>1</string>
            <key>PATH</key><string>\(TestHooks.childPath)</string>
          </dict>
          <key>StandardOutPath</key><string>\(xmlEscape("\(logd)/launchd-\(cmd).log"))</string>
          <key>StandardErrorPath</key><string>\(xmlEscape("\(logd)/launchd-\(cmd).log"))</string>
        \(extra)
        </dict>
        </plist>

        """
    if !writeText(new, x) { errOut("diskdiary: cannot create \(new)") }
    if runCommand(["plutil", "-lint", "-s", new]) != 0 { removeFile(new); die("generated an invalid plist: \(file)") }
    if isFile(file), readData(file) == readData(new), agentLoaded(label) {
        removeFile(new)
        return false
    }
    if !(rename(new, file) == 0 || runCommand(["mv", "-f", "--", new, file]) == 0) { die("cannot write \(file)") }
    return true
}

func loadAgent(_ label: String, _ file: String) {
    var attempts = 1
    if agentLoaded(label) {
        runCommand(["launchctl", "bootout", "gui/\(getuid())/\(label)"], stderr: .null)
        // bootout returns before launchd has removed the service, and a
        // bootstrap until then fails: wait for it to go (up to 5 s), and
        // allow a few more attempts in case it is still being torn down.
        for _ in 0..<25 where agentLoaded(label) { sleepSeconds(0.2) }
        attempts = 4
    }
    for i in 1...attempts {
        let last = i == attempts
        if runCommand(["launchctl", "bootstrap", "gui/\(getuid())", file], stderr: last ? .inherit : .null) == 0 { return }
        if !last { sleepSeconds(1) }
    }
    die("launchctl could not load \(file)")
}

func unloadAgent(_ label: String) {
    let file = agentsDir() + "/\(label).plist"
    if agentLoaded(label) { runCommand(["launchctl", "bootout", "gui/\(getuid())/\(label)"], stderr: .null) }
    if isFile(file) { removeFile(file); info("removed \(file)") }
}

/// install [auto|keepalive] (both when not given).
func cmdInstall(_ args: [String]) {
    let dir = agentsDir(), which = args.first ?? ""
    guard ["", "auto", "keepalive"].contains(which) else { die("usage: diskdiary install [auto|keepalive]") }
    switch which {
    case "auto": if JOBS.isEmpty { die("nothing to install: no jobs in \(CONFIG)") }
    case "keepalive": if KEEPALIVES.isEmpty { die("nothing to install: no keepalives in \(CONFIG)") }
    default: if JOBS.isEmpty && KEEPALIVES.isEmpty { die("nothing to install: no jobs or keepalives in \(CONFIG)") }
    }
    if which != "keepalive" && !JOBS.isEmpty {
        orDie { try findRsync() }
        if writePlist("\(dir)/\(LABEL_AUTO).plist", LABEL_AUTO, "auto", """
              <key>StartOnMount</key><true/>
              <key>StartInterval</key><integer>900</integer>
            """) {
            loadAgent(LABEL_AUTO, "\(dir)/\(LABEL_AUTO).plist")
        }
        info("installed \(LABEL_AUTO): backups start when a disk is mounted (and every 15 min)")
    }
    if which == "auto" {
    } else if !KEEPALIVES.isEmpty {
        // Restarted only when it fails: with no keepalives left in the
        // config it exits 0 and stays stopped instead of restarting every 30 s.
        if writePlist("\(dir)/\(LABEL_KEEPALIVE).plist", LABEL_KEEPALIVE, "keepalive", """
              <key>RunAtLoad</key><true/>
              <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
              <key>ThrottleInterval</key><integer>30</integer>
            """) {
            loadAgent(LABEL_KEEPALIVE, "\(dir)/\(LABEL_KEEPALIVE).plist")
        }
        info("installed \(LABEL_KEEPALIVE): keeps the configured disks spinning")
    } else {
        unloadAgent(LABEL_KEEPALIVE)
    }
    info("config: \(resolvedPath(CONFIG))  logs: \(logDir())")
    info("note: if backups fail with 'Operation not permitted', see README (Full Disk Access).")
}

/// uninstall [auto|keepalive] (both when not given).
func cmdUninstall(_ args: [String]) {
    let which = args.first ?? ""
    guard ["", "auto", "keepalive"].contains(which) else { die("usage: diskdiary uninstall [auto|keepalive]") }
    if which != "keepalive" { unloadAgent(LABEL_AUTO) }
    if which != "auto" { unloadAgent(LABEL_KEEPALIVE) }
    info("launchd agents removed; snapshots and config were not touched")
}
