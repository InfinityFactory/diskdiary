import Darwin
import Foundation

// Reading a job's state: its snapshots, locks, readiness, history and checks.

/// Snapshot names in DEST, oldest first.
func snapshots(_ dest: String) -> [String] {
    (listDir(dest) ?? []).filter { name in
        guard isSnapshotName(name) else { return false }
        var st = stat()
        return lstat("\(dest)/\(name)", &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }.sorted { $0.cLess($1) }
}

/// How far in the future a snapshot's name may be. Names are local time:
/// in the hour repeated when summer time ends a name reads up to an hour
/// later than it was made, plus a few minutes of clock difference.
let FUTURE_SLACK = 3600 + 300

/// The snapshots dated no later than FUTURE_SLACK from now, oldest first. A
/// folder dated further in the future (a wrong clock, or made by someone
/// else) never takes the place of the newest snapshot, and never fills the
/// retention slots so that real snapshots are pruned; it is left alone.
/// (After a move to a time zone further west, the last snapshots made
/// before it count as future for at most the difference: they are only
/// left alone meanwhile.)
func pastSnapshots(_ dest: String) -> [String] {
    let limit = now() + FUTURE_SLACK
    return snapshots(dest).filter { (snapEpoch($0) ?? 0) <= limit }
}

/// The marker of DEST and whether it says it belongs to JOB (grep -qxF job=JOB).
enum MarkerState { case matches, other, blocked }
func markerState(_ dest: String, _ job: String) -> MarkerState {
    let f = "\(dest)/\(MARKER)"
    let fd = open(f, O_RDONLY)
    if fd < 0 { return errno == EPERM ? .blocked : .other }
    close(fd)
    guard let text = readText(f) else { return .other }
    var lines = text.components(separatedBy: "\n")
    if lines.last == "" { lines.removeLast() }
    return lines.contains("job=\(job)") ? .matches : .other
}
func markerMatches(_ dest: String, _ job: String) -> Bool { markerState(dest, job) == .matches }

/// The jobs named (all jobs when none), or die for an unknown one.
func selectJobs(_ names: [String]) -> [String] {
    if names.isEmpty { return JOBS }
    for j in names where !JOBS.contains(j) {
        die("unknown job '\(j)' (known: \(JOBS.isEmpty ? "none" : JOBS.joined(separator: " ")))")
    }
    return names
}

/// selectJobs for the commands that only work on backups: all backup jobs
/// when none is named; a photo import named is refused.
func selectBackupJobs(_ names: [String]) -> [String] {
    if names.isEmpty { return JOBS.filter { !PHOTOS.contains($0) } }
    let r = selectJobs(names)
    for j in names { notForPhotos(j) }
    return r
}

/// A command that is only for backups, given a photo import.
func notForPhotos(_ job: String) {
    if isPhotos(job) { die("'\(job)' is a photo import, not a backup: this command is only for backups") }
}

// ---------------------------------------------------------------- readiness

let NO_ACCESS_DEST = "give Full Disk Access to DiskDiary (or to the diskdiary program when you use only the command line)"

/// 0 if source and destination are usable; otherwise sets REASON and
/// returns 1 (volume missing) or 2 (configuration/safety problem).
func jobReady(_ job: String) -> Int {
    if isPhotos(job) { return photosReady(job) }
    let src = jcfg(job, "source"), dest = jcfg(job, "dest")
    REASON = ""; REASON_CODE = ""

    if isIphone(job) {
        let ir = iphoneSourceReady(job)
        if ir != 0 { return ir }
    } else if !onMountedVolume(src) || !isDir(src) {
        if diskNotResponding(src) {
            REASON_CODE = "disk_not_responding"; REASON = notRespondingReason(src); return 1
        }
        REASON_CODE = "source_missing"; REASON = "source not available: \(src)"; return 1
    }
    if !onMountedVolume(dest) || !isDir(dest) {
        if destVolumeMounted(dest) {
            // macOS privacy can hide the folder: then say so instead of "not initialised".
            if accessBlocked(existingParent(dest)) {
                REASON_CODE = "no_access"; REASON = "macOS blocked access to \(dest): \(NO_ACCESS_DEST)"
                return 2
            }
            // The disk is there but the folder was never created by `init`.
            REASON_CODE = "not_initialised"; REASON = "destination is not initialised for job '\(job)' (run: diskdiary init \(job))"
            return 2
        }
        if diskNotResponding(dest) {
            REASON_CODE = "disk_not_responding"; REASON = notRespondingReason(dest); return 1
        }
        REASON_CODE = "dest_missing"; REASON = "destination not available: \(dest)"
        return 1
    }
    if !uuidMatches(src, jcfg(job, "source_uuid")) {
        REASON_CODE = "source_uuid"; REASON = "source volume UUID does not match source_uuid"; return 2
    }
    if !uuidMatches(dest, jcfg(job, "dest_uuid")) {
        REASON_CODE = "dest_uuid"; REASON = "destination volume UUID does not match dest_uuid"; return 2
    }
    switch markerState(dest, job) {
    case .matches: break
    case .blocked:
        REASON_CODE = "no_access"; REASON = "macOS blocked access to \(dest): \(NO_ACCESS_DEST)"
        return 2
    case .other:
        REASON_CODE = "not_initialised"; REASON = "destination is not initialised for job '\(job)' (run: diskdiary init \(job))"; return 2
    }
    if jcfg(job, "allow_internal", "no") != "yes" && isInternal(dest) {
        REASON_CODE = "internal"; REASON = "destination is on an internal disk (set allow_internal = yes to permit)"; return 2
    }
    // Direct iPhone backups: the working copy is on the backup disk on purpose.
    if isIphone(job) && iphoneMode(job) == "direct" { return 0 }
    let s = resolvedPath(src), d = resolvedPath(dest)
    let s0 = s.hasSuffix("/") ? String(s.dropLast()) : s
    let d0 = d.hasSuffix("/") ? String(d.dropLast()) : d
    // s0 + "/" so that a source of / still contains everything below it.
    if d == s || d.hasPrefix(s0 + "/") || s.hasPrefix(d0 + "/") {
        REASON_CODE = "overlap"; REASON = "source and destination overlap"; return 2
    }
    // Empty means: nothing besides macOS housekeeping folders.
    let entries = (listDir(src) ?? []).filter { name in !DEFAULT_EXCLUDE_NAMES.contains { fnmatch($0, name, 0) == 0 } }
    if entries.isEmpty {
        REASON_CODE = "source_empty"; REASON = "source is empty, refusing to back it up: \(src)"; return 2
    }
    return 0
}

/// The source checks of jobReady for an iPhone job: 1 to wait quietly, 2
/// for a problem to report.
func iphoneSourceReady(_ job: String) -> Int {
    let src = jcfg(job, "source"), dest = jcfg(job, "dest")
    if iphoneMode(job) == "direct" {
        // A finished backup to save first: no iPhone needed for that.
        if iphoneWorkPending(job) { return 0 }
        if ideviceTool("idevicebackup2") == nil || ideviceTool("idevice_id") == nil {
            REASON_CODE = "iphone_tools"; REASON = "direct iPhone backups need libimobiledevice; install it with: brew install libimobiledevice"
            return 2
        }
        if iphoneConnection(jcfg(job, "device")) == nil {
            REASON_CODE = "iphone_not_connected"; REASON = "the iPhone is not connected (by USB, or on Wi-Fi when it is set up for that in Finder)"
            return 1
        }
        return 0
    }
    let bdir = dirname(src)
    if isDir(bdir) && accessBlocked(bdir) {
        REASON_CODE = "no_access"; REASON = "macOS blocked access to Finder's iPhone backups (\(bdir)): give Full Disk Access to DiskDiary (or to Terminal when you use only the command line)"
        return 2
    }
    if !isDir(src) {
        REASON_CODE = "iphone_waiting"
        if snapshots(dest).isEmpty {
            REASON = "no Finder backup of this iPhone on this Mac yet: back it up in Finder first"
        } else if jcfg(job, "delete_source", "no") == "yes" {
            REASON = "waiting for the next Finder backup (Finder's copy was deleted after the last snapshot)"
        } else {
            REASON = "waiting for the next Finder backup (there is none on this Mac now)"
        }
        return 1
    }
    if !backupFinished(src) {
        REASON_CODE = "iphone_busy"; REASON = "Finder is backing up the iPhone; the snapshot waits until it has finished"
        return 1
    }
    return 0
}

/// jobReady for a photo import: 1 when the folder's disk is not connected,
/// 2 for a problem to report.
func photosReady(_ job: String) -> Int {
    let folder = jcfg(job, "folder")
    REASON = ""; REASON_CODE = ""
    if notifyApp() == nil {
        REASON_CODE = "no_app"; REASON = "photo imports are done by the DiskDiary app, which is not installed here"
        return 2
    }
    if isDir(folder) {
        if onMountedVolume(folder) { return 0 }
    } else if destVolumeMounted(folder) {
        return 0                       // the first import creates it
    }
    if diskNotResponding(folder) {
        REASON_CODE = "disk_not_responding"; REASON = notRespondingReason(folder); return 1
    }
    REASON_CODE = "dest_missing"; REASON = "the photos folder is not available: \(folder)"
    return 1
}

func notRespondingReason(_ path: String) -> String {
    "the disk holding \(path) is not responding (diskutil gave no answer in \(Int(DISKUTIL_TIMEOUT)) s); try again later, or unplug it and plug it in again"
}

// ---------------------------------------------------------------- iPhone and photos

/// plutil -extract KEY raw for a plist FILE; nil when it is not there.
func plistGet(_ file: String, _ key: String) -> String? {
    guard let data = FileManager.default.contents(atPath: file),
          let p = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
          let v = p[key] else { return nil }
    return plistRaw(v)
}

/// A plist date (2026-11-01T10:00:00Z, UTC) in local time: 2026-11-01 11:00.
func plistDate(_ s: String) -> String {
    var tm = tm()
    guard s.withCString({ strptime($0, "%Y-%m-%dT%H:%M:%SZ", &tm) }) != nil else { return s }
    return strftime("%Y-%m-%d %H:%M", Int(timegm(&tm)))
}

func backupDeviceName(_ dir: String) -> String? {
    plistGet("\(dir)/Info.plist", "Device Name") ?? plistGet("\(dir)/Info.plist", "Display Name")
}

/// The name of the iPhone of JOB: from its newest snapshot, else its source.
func iphoneName(_ job: String) -> String {
    backupDeviceName(jcfg(job, "dest") + "/latest") ?? backupDeviceName(jcfg(job, "source")) ?? ""
}

/// "true", "false", or nil: whether the newest snapshot (else the source) is encrypted.
func iphoneEncrypted(_ job: String) -> String? {
    plistGet(jcfg(job, "dest") + "/latest/Manifest.plist", "IsEncrypted") ?? plistGet(jcfg(job, "source") + "/Manifest.plist", "IsEncrypted")
}

/// True when a backup folder says it is complete (Status.plist: finished).
func backupFinished(_ dir: String) -> Bool { plistGet("\(dir)/Status.plist", "SnapshotState") == "finished" }

/// libimobiledevice's tools, for direct mode: in Homebrew's folders, never
/// through PATH (a test build looks in PATH first, for tests/fake-idevice).
func ideviceTool(_ name: String) -> String? {
    #if DD_TESTHOOKS
    let found = [commandPath(name), "/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)"]
    #else
    let found: [String?] = ["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)"]
    #endif
    for c in found {
        if let c, !c.isEmpty, isExecutableFile(c) { return c }
    }
    return nil
}

/// How UDID is connected: usb or wifi; nil when it is not.
func iphoneConnection(_ udid: String) -> String? {
    guard let idid = ideviceTool("idevice_id") else { return nil }
    func listed(_ flag: String) -> Bool {
        let (_, o) = capture([idid, flag], stderr: .null)
        return o.components(separatedBy: "\n").contains { $0.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) == udid }
    }
    if listed("-l") { return "usb" }
    if listed("-n") { return "wifi" }
    return nil
}

/// What the last photo import learnt, kept in the log folder (key=value lines).
func photosFile(_ job: String) -> String { logDir() + "/\(job).photos" }
func photosGet(_ job: String, _ key: String) -> String? {
    let f = photosFile(job)
    guard isReadable(f) else { return nil }
    for l in fileValue(f).allLines where l.hasPrefix(key + "=") {
        return String(l[l.index(after: l.firstIndex(of: "=")!)...])
    }
    return nil
}

// ---------------------------------------------------------------- locks

/// 0 if PID is a running diskdiary process. The lock lives on the backup
/// disk, so after a crash, a reboot or a move to another Mac its PID can
/// belong to an unrelated process.
func isDiskdiaryPid(_ pid: String) -> Bool {
    guard pid.isDigits else { return false }
    guard let cmd = shellValue(["ps", "-p", pid, "-o", "command="]) else { return false }
    return isDiskdiaryCommand(cmd)
}

/// True when the command line CMD (ps -o command=) runs diskdiary.
func isDiskdiaryCommand(_ cmd: String) -> Bool {
    // The program itself (".../diskdiary ARGS"), not just any command line
    // that mentions the word.
    let isSpace: (Character) -> Bool = { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "\u{0B}" || $0 == "\u{0C}" }
    var search = cmd.startIndex
    while let r = cmd.range(of: "diskdiary", range: search..<cmd.endIndex) {
        let before = r.lowerBound == cmd.startIndex ? nil : cmd[cmd.index(before: r.lowerBound)]
        let after = r.upperBound == cmd.endIndex ? nil : cmd[r.upperBound]
        let okBefore = before == nil || before == "/" || isSpace(before!)
        let okAfter = after == nil || isSpace(after!)
        if okBefore && okAfter { return true }
        search = cmd.index(after: r.lowerBound)
    }
    // The command run inside the app: ".../NAME.app/Contents/MacOS/EXE --cli ARGS".
    if let m = cmd.range(of: ".app/Contents/MacOS/") {
        let rest = cmd[m.upperBound...]
        if let c = rest.range(of: " --cli"), !rest[..<c.lowerBound].contains("/"),
           c.upperBound == rest.endIndex || isSpace(rest[c.upperBound]) { return true }
    }
    return false
}

/// Start time of process PID, in epoch seconds.
func procStart(_ pid: String) -> Int? {
    guard let s = shellValue(["ps", "-o", "lstart=", "-p", pid], env: ["LC_ALL": "C"]) else { return nil }
    let words = s.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).joined(separator: " ")
    guard !words.isEmpty else { return nil }
    return parseLocalTime(words, "%a %b %e %T %Y")
}

/// The arguments of process PID (argv), when it runs as this user; nil
/// otherwise or when they cannot be read.
func procArgs(_ pid: pid_t) -> [String]? {
    var kp = kinfo_proc(), ksize = MemoryLayout<kinfo_proc>.stride
    var kmib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&kmib, 4, &kp, &ksize, nil, 0) == 0, ksize > 0, kp.kp_eproc.e_ucred.cr_uid == getuid() else { return nil }
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
    var buf = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return nil }
    // argc, the program's path, NUL padding, then argc NUL-ended arguments.
    let argc = Int(buf.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
    var i = 4
    while i < size && buf[i] != 0 { i += 1 }
    while i < size && buf[i] == 0 { i += 1 }
    var args: [String] = []
    while args.count < argc && i < size {
        let start = i
        while i < size && buf[i] != 0 { i += 1 }
        args.append(String(decoding: buf[start..<i], as: UTF8.self))
        i += 1
    }
    return args.count == argc ? args : nil
}

/// Where the engine's own arguments start in ARGV: after "--cli" when the
/// engine runs inside the app (".../X.app/Contents/MacOS/X --cli ARGS", as
/// the app and its agents start it), else after ".../diskdiary". Nil when
/// ARGV is neither.
func engineArgsStart(_ argv: [String]) -> Int? {
    if argv.count >= 2, argv[0].contains(".app/Contents/MacOS/"), argv[1] == "--cli" { return 2 }
    if let me = argv.firstIndex(where: { basename($0) == "diskdiary" }) { return me + 1 }
    return nil
}

/// The engine's commands that never take a lock: a process running one of
/// them (the keepalive agent, a status) never holds one.
private let LOCKLESS_COMMANDS: Set<String> = [
    "check", "init", "list", "status", "changes", "diff", "history", "spotlight", "versions", "pause",
    "resume", "stop", "restore", "adopt", "install", "uninstall", "keepalive", "unlock", "doctor",
    "iphone-devices", "version", "help",
]

/// True when ARGV (a diskdiary command line) can be a run that takes the lock
/// NAME of DEST: a backup, prune, import or iPhone restore for the backup
/// lock, a check for the check lock, of a job of this config that uses DEST
/// (or of every job). A pid file on a disk can name any process; this keeps
/// one naming the keepalive agent, or a run of another job, from blocking
/// backups or being stopped by `diskdiary stop`.
func lockCommandFits(_ argv: [String], _ dest: String, _ name: String) -> Bool {
    guard let start = engineArgsStart(argv) else { return false }
    var a = argv[start...]
    // The global options (see Dispatcher).
    while let o = a.first {
        if o == "--config" { a = a.dropFirst(2) }
        else if o.hasPrefix("--config=") || o == "-q" || o == "--quiet" { a = a.dropFirst() }
        else if o == "--" { a = a.dropFirst(); break }
        else { break }
    }
    guard let cmd = a.first else { return false }
    if LOCKLESS_COMMANDS.contains(cmd) { return false }
    let checkLock = name == VERIFY_LOCK
    var named: [String] = []
    var rest = a.dropFirst()
    switch cmd {
    case "auto": return true                         // backs up, then checks
    case "verify": if !checkLock { return false }
    case "run", "iphone-restore": if checkLock { return false }
    case "prune":
        if checkLock || rest.first == "-n" || rest.first == "--dry-run" { return false }
    default: return true    // not a command of this engine: kept as it always was
    }
    while let w = rest.first {
        rest = rest.dropFirst()
        if w == "--sample" { rest = rest.dropFirst(); continue }
        if w == "--" { named += rest; break }
        if !w.hasPrefix("-") { named.append(w) }
    }
    // verify and iphone-restore: JOB then SNAPSHOT.
    if cmd == "verify" || cmd == "iphone-restore" { named = Array(named.prefix(1)) }
    if named.isEmpty { return true }                 // every job
    func trimmed(_ p: String) -> String { p.count > 1 && p.hasSuffix("/") ? String(p.dropLast()) : p }
    return named.contains { j in
        JOBS.contains(j) && [jcfg(j, "dest"), jcfg(j, "folder")].contains { !$0.isEmpty && trimmed($0) == trimmed(dest) }
    }
}

/// The PID of the diskdiary process that holds the lock LOCKDIR: the one it
/// names, still running diskdiary as this user, with a command line that
/// takes this lock, and started before the lock was taken.
func lockHolder(_ lockdir: String) -> String? {
    guard let pidText = readText("\(lockdir)/pid") else { return nil }
    let pid = pidText.chompingNewlines
    guard isDiskdiaryPid(pid), let t = mtime("\(lockdir)/pid") else { return nil }
    guard let p = pid_t(pid), let argv = procArgs(p), lockCommandFits(argv, dirname(lockdir), basename(lockdir)) else { return nil }
    // A pid file dated in the future would pass the start-time check below.
    if t > now() + 60 { return nil }
    if let s = procStart(pid), s > t + 2 { return nil }
    return pid
}

/// The PID of the diskdiary process holding the lock in DEST, if any.
func lockPid(_ dest: String, _ name: String = ".diskdiary.lock") -> String? { lockHolder("\(dest)/\(name)") }

/// When the lock in DEST was taken (epoch), if there is one.
func lockSince(_ dest: String, _ name: String = ".diskdiary.lock") -> Int? {
    let l = "\(dest)/\(name)"
    guard isDir(l) else { return nil }
    return mtime("\(l)/pid") ?? mtime(l)
}

/// date -r EPOCH '+%Y-%m-%d %H:%M'
func dateMinutes(_ e: Int) -> String { strftime("%Y-%m-%d %H:%M", e) }

// ---------------------------------------------------------------- counts and forecasts

/// The files, new bytes and settings saved for SNAPSHOT in DEST; nil if none.
func snapshotCounts(_ dest: String, _ snap: String) -> [String]? {
    guard let text = readText("\(dest)/\(COUNTS)") else { return nil }
    guard let line = text.components(separatedBy: "\n").first(where: { $0.hasPrefix(snap + " ") }) else { return nil }
    let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init).dropFirst()
    return f.count >= 3 ? Array(f) : nil
}

let FORECAST_SHOWN = 90

/// Days until the backup disk of JOB is full at the current rate: the trend
/// of the free space measured after each backup, over at least a day and
/// three backups. nil with too little history or when it is not shrinking.
func spaceForecast(_ job: String) -> Int? {
    let dest = jcfg(job, "dest")
    guard let text = readText("\(dest)/\(COUNTS)") else { return nil }
    var pts: [(t: Double, y: Double, line: String)] = []
    var lines = text.components(separatedBy: "\n")
    if lines.last == "" { lines.removeLast() }
    for line in lines {
        let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard f.count >= 5, f[4].isDigits else { continue }
        if let e = snapEpoch(f[0]) {
            pts.append((Double(e), Double(f[4]) ?? 0, "\(e) \(f[4])"))
        } else {
            pts.append((Double(f[4]) ?? 0, 0, " \(f[4])"))
        }
    }
    guard pts.count >= 3 else { return nil }
    // The last ten backups: the current rate, not the one of a year ago.
    pts.sort { $0.t != $1.t ? $0.t < $1.t : $0.line.cLess($1.line) }
    let last = Array(pts.suffix(10))
    guard let now = freeKB(dest) else { return nil }
    let t = last.map { $0.t / 86400 }, y = last.map(\.y)
    let n = Double(last.count)
    if t[t.count - 1] - t[0] < 1 { return nil }
    let mt = t.reduce(0, +) / n, my = y.reduce(0, +) / n
    var num = 0.0, den = 0.0
    for i in 0..<last.count { num += (t[i] - mt) * (y[i] - my); den += (t[i] - mt) * (t[i] - mt) }
    if den == 0 || num >= 0 { return nil }
    let days = Double(now) / -(num / den)
    return Int(days)
}

// ---------------------------------------------------------------- checks (verify)

/// The result of the last finished check of DEST: its key=value lines and
/// problems; nil if never checked.
struct VerifyResult {
    var values: [String: String] = [:]
    var problems: [String] = []
    subscript(_ k: String) -> String? { values[k] }
    func int(_ k: String) -> Int { Int(values[k] ?? "") ?? 0 }
}
func verifyResult(_ dest: String) -> VerifyResult? {
    let f = "\(dest)/\(VERIFIED)"
    guard isFile(f), let text = readText(f) else { return nil }
    var r = VerifyResult()
    var lines = text.components(separatedBy: "\n")
    if lines.last == "" { lines.removeLast() }
    for line in lines {
        if line.hasPrefix("problem=") { r.problems.append(String(line.dropFirst(8))) }
        else if let eq = line.firstIndex(of: "=") { r.values[String(line[..<eq])] = String(line[line.index(after: eq)...]) }
    }
    return (r["epoch"] ?? "").isDigits ? r : nil
}

func verifyDepthText(_ depth: String, _ mode: String) -> String {
    var t = depth
    if t.hasPrefix("sample:") { t = "sample \(t.dropFirst(7))%" }
    if mode == "snapshot" { t += ", snapshot only" }
    return t
}

/// True when JOB is due for its automatic sample check (verify_every days)
/// and can have it now: both disks connected and a snapshot to check.
func verifyDue(_ job: String) -> Bool {
    let every = Int(jcfg(job, "verify_every", "30")) ?? 0
    guard every > 0 else { return false }
    if isIphone(job) {
        // Needs only the backup disk: without a matching source the snapshot is read alone.
        let d = jcfg(job, "dest")
        guard onMountedVolume(d), isFile("\(d)/\(MARKER)"), markerMatches(d, job) else { return false }
    } else {
        guard jobReady(job) == 0 else { return false }
    }
    guard !snapshots(jcfg(job, "dest")).isEmpty else { return false }
    guard let vr = verifyResult(jcfg(job, "dest")) else { return true }
    return now() - vr.int("epoch") >= every * 86400
}

// ---------------------------------------------------------------- keepalive, agents, pause

/// True when the keepalive's volume is mounted (and its UUID matches).
func keepaliveReady(_ k: String) -> Bool {
    let vol = CFG["keepalive.\(k).volume"] ?? ""
    guard isDir(vol), volInfo(vol, "MountPoint") == resolvedPath(vol) else { return false }
    return uuidMatches(vol, CFG["keepalive.\(k).volume_uuid"] ?? "")
}

func agentLoaded(_ label: String) -> Bool {
    runCommand(["launchctl", "print", "gui/\(getuid())/\(label)"], stdout: .null, stderr: .null) == 0
}

/// When the pause of automatic backups ends (0: until resumed), while they
/// are paused. An expired pause is removed.
func pausedUntil() -> Int? {
    let f = logDir() + "/.paused-until"
    guard isFile(f) else { return nil }
    let until = fileValue(f)
    guard until.isDigits, let u = Int(until) else { removeFile(f); return nil }
    if u != 0 && u <= now() { removeFile(f); return nil }
    return u
}

func pauseText(_ until: Int) -> String { until == 0 ? "until resumed" : "until \(strftime("%Y-%m-%d %H:%M", until))" }

/// on / off / unknown for the volume at MOUNTPOINT.
func spotlightState(_ mp: String) -> String {
    guard !mp.isEmpty else { return "unknown" }
    let (_, o) = capture(["mdutil", "-s", mp], stdin: .null, stderr: .null, timeout: DISKUTIL_TIMEOUT)
    if o.contains("Indexing enabled") { return "on" }
    if o.contains("Indexing disabled") || o.contains("Indexing and searching disabled") { return "off" }
    return "unknown"
}
