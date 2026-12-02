import Darwin
import Foundation

// The engine's state: what the zsh script kept in global variables.

let MARKER = ".diskdiary"
let KEEPALIVE_FILE = ".diskdiary-keepalive"
let JOBFILE = ".diskdiary-job.conf"       // job settings saved next to the marker
let INPROGRESS = ".inprogress"
let COUNTS = ".diskdiary-counts"          // per snapshot: files, new bytes, settings
let IPHONE_WORK = ".iphone-work"          // direct iPhone backups: idevicebackup2's working copy
let LABEL_AUTO = "local.diskdiary.auto"
let LABEL_KEEPALIVE = "local.diskdiary.keepalive"
let VERIFY_LOCK = ".diskdiary-verify.lock"
let VERIFY_STATE = ".diskdiary-verify"
let VERIFIED = ".diskdiary-verified"
let DEFAULT_EXCLUDES = [
    "/.Spotlight-V100", "/.fseventsd", "/.Trashes", "/.DocumentRevisions-V100",
    "/.DocumentRevisions-V100-bad-*", "/.TemporaryItems", "/" + KEEPALIVE_FILE,
]
let DEFAULT_EXCLUDE_NAMES = DEFAULT_EXCLUDES.map { String($0.dropFirst()) }
// Caches that apps rebuild by themselves (skip_caches). Without a leading /
// they match at any depth, so they also work for a whole disk.
let CACHE_EXCLUDES = [
    "Library/Caches/", ".Trash/", ".cache/", ".npm/_cacache/",
    "Library/Developer/Xcode/DerivedData/", "Library/Developer/CoreSimulator/Caches/",
    "*.tmp",
]

var CFG: [String: String] = [:]     // "section.key" -> value (exclude: newline-separated)
var JOBS: [String] = []
var KEEPALIVES: [String] = []
var PHOTOS: [String] = []           // [photos NAME] sections; also in JOBS (kind photos)
var LOCKS: [String] = []
var CONFIG = env("DISKDIARY_CONFIG") ?? (HOME + "/.config/diskdiary/config")
var RSYNC = ""
var REASON = ""
var REASON_CODE = ""
var QUIET = false
var PROGRESS = false
var VERBOSE = false
var RSYNC_PID: pid_t = 0
var RUN_JOB = ""
var RUN_MODE = ""
var RUN_T0 = 0
var ACCEPT_SHRINK = false
var EJECT = false
var VERIFY_JOB = ""
var TMPFILES: [String] = []          // removed if the run is stopped
var DD_CMD = ""

let HOME = ProcessInfo.processInfo.environment["HOME"] ?? ""
let PID = getpid()

/// An environment variable; nil when unset.
func env(_ name: String) -> String? { ProcessInfo.processInfo.environment[name] }
/// An environment variable; nil when unset or empty.
func envNonEmpty(_ name: String) -> String? { env(name).flatMap { $0.isEmpty ? nil : $0 } }

/// This program's own path, symlinks resolved (zsh's ${0:A}).
let SELF: String = {
    var size: UInt32 = 0
    _NSGetExecutablePath(nil, &size)
    var buf = [CChar](repeating: 0, count: Int(size) + 1)
    guard _NSGetExecutablePath(&buf, &size) == 0 else { return CommandLine.arguments[0] }
    return resolvedPath(String(cString: buf))
}()

/// True when the engine runs inside DiskDiary.app (`DiskDiary --cli`), not
/// as the separate diskdiary command: SELF is then the app's executable.
let IN_APP = dirname(SELF).hasSuffix(".app/Contents/MacOS")

// ---------------------------------------------------------------- output

/// Writes TEXT to a descriptor at once, unbuffered, so it keeps its place
/// among what rsync and other children write.
func writeFD(_ fd: Int32, _ text: String) {
    let bytes = Array(text.utf8)
    let count = bytes.count
    var off = 0
    while off < count {
        let n = bytes.withUnsafeBytes { write(fd, $0.baseAddress! + off, count - off) }
        if n > 0 { off += n; continue }
        if n == -1 && errno == EINTR { continue }
        return
    }
}

/// print -r -- LINE
func out(_ line: String) { writeFD(1, line + "\n") }
/// print -r -- LINE >&2
func errOut(_ line: String) { writeFD(2, line + "\n") }
/// print -rn -- TEXT
func outRaw(_ text: String) { writeFD(1, text) }

func info(_ s: String) { if !QUIET { out(s) } }
func warn(_ s: String) { errOut("diskdiary: warning: \(s)") }

/// Ends the program as the script did: its locks are released on the way out.
func finish(_ code: Int32) -> Never {
    releaseLocks()
    exit(code)
}

func die(_ s: String) -> Never {
    errOut("diskdiary: error: \(s)")
    agentError(s)
    finish(1)
}

/// What a `die` inside a zsh subshell `$(...)` did: it ended only that part.
struct DieError: Error { let message: String }

/// Runs BODY; a DieError ends the program like `die`.
func orDie<T>(_ body: () throws -> T) -> T {
    do { return try body() } catch let e as DieError { die(e.message) } catch { die("\(error)") }
}

// Under launchd, a setup problem (config that does not load, rsync missing)
// stops every automatic backup and the keepalive, and its only trace would
// be a line in launchd-*.log. Report it once with a notification, and keep
// it in .agent-error for status and the app until a run starts cleanly.
func agentError(_ msg: String) {
    guard env("DISKDIARY_LAUNCHD").map({ !$0.isEmpty }) == true, DD_CMD == "auto" || DD_CMD == "keepalive" else { return }
    let f = logDir() + "/.agent-error"
    if isFile(f) && fileValue(f) == msg { return }
    if makeDirs(dirname(f)) { writeText(f, msg + "\n") }
    notify("DiskDiary", "Automatic backups can't run: \(msg)")
}

func logDir() -> String { CFG["global.log_dir"] ?? (HOME + "/Library/Logs/diskdiary") }

// ---------------------------------------------------------------- notifications

/// The DiskDiary app binary that can post notifications with its own icon:
/// set by `DiskDiary --cli` (DISKDIARY_APP), or the app around this program
/// when it is the copy inside DiskDiary.app. nil without the app.
func notifyApp() -> String? {
    var a = env("DISKDIARY_APP") ?? ""
    if a.isEmpty && IN_APP { a = SELF }
    if a.isEmpty && SELF.hasSuffix("/Contents/Resources/diskdiary") { a = dirname(dirname(SELF)) + "/MacOS/DiskDiary" }
    return !a.isEmpty && isExecutableFile(a) ? a : nil
}

/// A macOS notification: through the app when there is one, so it shows
/// DiskDiary's icon; otherwise, or when the app could not post, with
/// osascript, so a failed backup is never silent. Only `notify = no` turns
/// them all off. Text is passed as arguments, never put into AppleScript.
func notify(_ title: String, _ body: String) {
    guard (CFG["global.notify"] ?? "yes") == "yes" else { return }
    if let app = notifyApp(), runCommand([app, "--notify", title, body], stdout: .null, stderr: .null) == 0 { return }
    runCommand(["osascript", "-e", "on run argv",
                "-e", "display notification (item 2 of argv) with title (item 1 of argv)",
                "-e", "end run", title, body], stdout: .null, stderr: .null)
}

// ---------------------------------------------------------------- signals

/// Removes the locks this run holds.
func releaseLocks() {
    endProgress()
    for l in LOCKS { removeTree(l) }
    LOCKS = []
}

/// Runs the signal "trap" when a signal came in.
func handlePendingSignal() {
    if pendingSignal != 0 { onSignal() }
}

/// On INT/TERM also stop a running rsync; the partial copy is kept and
/// resumed next time.
func onSignal() -> Never {
    pendingSignal = 0
    if RSYNC_PID > 0 {
        // rsync forks a receiver and a generator: stop all of them and wait,
        // so nothing writes to the destination after the lock is released.
        var pids = [RSYNC_PID]
        var i = 0
        while i < pids.count { pids += childPids(pids[i]); i += 1 }
        for p in pids { kill(p, SIGTERM) }
        // Nobody reads rsync's output any more: it must not wait to write it.
        if WATCH_FD >= 0 { close(WATCH_FD); WATCH_FD = -1 }
        var st: Int32 = 0
        while waitpid(RSYNC_PID, &st, 0) == -1 && errno == EINTR {}
        for _ in 0..<50 {
            if !pids.contains(where: { processAlive($0) }) { break }
            usleep(100_000)
        }
        if !RUN_JOB.isEmpty && VERIFY_JOB.isEmpty {
            if isPhotos(RUN_JOB) {
                // RSYNC_PID is the app's import here: there is no partial copy.
                jobLog(RUN_JOB, "stopped: the photo import was interrupted; the next import copies what is still missing")
                recordResult(RUN_JOB, "stopped", RUN_MODE, String(now() - RUN_T0), "", "", "stopped", "stopped; the next import copies what is still missing")
            } else {
                jobLog(RUN_JOB, "stopped: the backup was interrupted; partial copy kept for resume")
                recordResult(RUN_JOB, "stopped", RUN_MODE, String(now() - RUN_T0), "", "", "stopped", "stopped; it will resume next time")
            }
        }
    }
    if !VERIFY_JOB.isEmpty { jobLog(VERIFY_JOB, "check stopped; it resumes next time") }
    for f in TMPFILES { removeFile(f) }
    finish(130)
}

// ---------------------------------------------------------------- logs

/// Appends a timestamped line to the job's log file.
func jobLog(_ job: String, _ msg: String) {
    let dir = logDir()
    guard makeDirs(dir) else { return }
    // A file name with a newline cannot start a line of its own.
    let one = msg.replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "\\r")
    appendText("\(dir)/\(job).log", strftime("%Y-%m-%d %H:%M:%S", now()) + " " + one + "\n")
}

/// Records the outcome of a run in JOB.history, one tab-separated line per
/// run, newest last: epoch, result, mode, seconds, snapshot, new bytes, code,
/// message.
func recordResult(_ job: String, _ result: String, _ mode: String, _ seconds: String, _ snapshot: String,
                  _ bytes: String, _ code: String, _ message: String) {
    let f = logDir() + "/\(job).history"
    guard makeDirs(dirname(f)) else { return }
    let msg = message.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
    guard appendText(f, [String(now()), result, mode, seconds, snapshot, bytes, code, msg].joined(separator: "\t") + "\n") else { return }
    let lines = fileValue(f).allLines
    if lines.count > 220 {
        if writeText(f + ".tmp", lines.suffix(200).joined(separator: "\n") + "\n") { movePath(f + ".tmp", f) }
    }
}

/// Line N from the end of JOB.history (1 = the last run), as its fields
/// (at least 8); nil when there is none.
func historyEntry(_ job: String, _ n: Int = 1) -> [String]? {
    let f = logDir() + "/\(job).history"
    guard isReadable(f), let text = readText(f) else { return nil }
    var lines = text.components(separatedBy: "\n")
    if lines.last == "" { lines.removeLast() }
    guard !lines.isEmpty else { return nil }
    // tail -n N | head -n 1
    let line = lines[max(0, lines.count - n)]
    guard !line.isEmpty else { return nil }
    let r = line.components(separatedBy: "\t")
    return r.count >= 8 ? r : nil
}
