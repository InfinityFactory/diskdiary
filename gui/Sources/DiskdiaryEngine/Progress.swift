import Darwin
import DiskdiaryCore
import Foundation

// The progress of a running backup, for the app and `status`, also when
// launchd started it. rsync says nothing about files that did not change,
// and handling those (a hard link each) can take many minutes before the
// first new file: so it is asked to list every entry it handles.

/// The job whose progress this run writes; empty: none.
var PROGRESS_JOB = ""
/// The read end of rsync's output while it is being watched, else -1.
var WATCH_FD: Int32 = -1
private var progressWritten = 0.0
private var progressPhase = ""

func progressFile(_ job: String) -> String { logDir() + "/.progress-\(job)" }

func monotonic() -> Double { ProcessInfo.processInfo.systemUptime }

/// From here this run's progress is that of JOB.
func startProgress(_ job: String) {
    guard makeDirs(logDir()) else { return }
    PROGRESS_JOB = job
    progressWritten = 0; progressPhase = ""
    TMPFILES += [progressFile(job), progressFile(job) + ".tmp"]
}

func endProgress() {
    if !PROGRESS_JOB.isEmpty { removeFile(progressFile(PROGRESS_JOB)) }
    PROGRESS_JOB = ""
}

/// Writes P for `status`, at most once a second unless the step changed
/// (on the startup disk: the log folder).
func writeProgress(_ p: BackupProgress) {
    guard !PROGRESS_JOB.isEmpty else { return }
    let step = p.phase.filter { !$0.isNumber }, t = monotonic()
    guard step != progressPhase || t - progressWritten >= 1 else { return }
    progressPhase = step; progressWritten = t
    let f = progressFile(PROGRESS_JOB)
    var p = p
    p.updated = now()
    if !(writeText(f + ".tmp", p.json + "\n") && rename(f + ".tmp", f) == 0) { removeFile(f + ".tmp") }
}

/// The progress of JOB's backup, run by process PID; nil when there is none.
func readProgress(_ job: String, pid: String) -> BackupProgress? {
    guard !pid.isEmpty, let d = readData(progressFile(job)), let p = BackupProgress.decode(d), String(p.pid) == pid else { return nil }
    return p
}

/// A step of a backup: printed for the app with --progress
/// ("diskdiary-phase: TEXT") and written for `status`.
func phase(_ text: String) {
    if PROGRESS { out("diskdiary-phase: \(text)") }
    writeProgress(BackupProgress(pid: Int(PID), phase: text))
}

/// Splits bytes into lines on \n and \r, as rsync redraws its progress.
struct ByteLines {
    private var rest: [UInt8] = []

    mutating func feed(_ bytes: ArraySlice<UInt8>, _ line: (String) -> Void) {
        var start = bytes.startIndex
        for i in bytes.indices where bytes[i] == 0x0A || bytes[i] == 0x0D {
            if rest.isEmpty {
                if i > start { line(String(decoding: bytes[start..<i], as: UTF8.self)) }
            } else {
                rest += bytes[start..<i]
                line(String(decoding: rest, as: UTF8.self))
                rest.removeAll()
            }
            start = i + 1
        }
        rest += bytes[start...]
    }

    mutating func flush(_ line: (String) -> Void) {
        if !rest.isEmpty { line(String(decoding: rest, as: UTF8.self)) }
        rest.removeAll()
    }
}

/// What rsync's watched output goes to, besides the progress.
struct RsyncWatch {
    /// The step's name.
    var phase: String
    /// Entries the source is thought to have, nil if unknown.
    var total: Int?
    var toCopy: Int?
    /// Where the other lines go (statistics, messages): a file, appended to...
    var file: String
    /// ...or, with --progress, standard output, rsync's own progress included.
    var toStdout = false
    /// rsync's log (`rsync_log = yes`), for the entries that changed; empty: none.
    var log = ""
}

/// runRsync, following every entry rsync handles. ARGS must not include
/// --out-format or rsync's progress options.
func runRsyncWatched(_ args: [String], _ w: RsyncWatch, progress2: Bool = true, stderr: Output) -> Int32 {
    var fds: [Int32] = [-1, -1]
    guard pipe(&fds) == 0 else { return 127 }
    // Before the paths: the last out-format given is the one used.
    let cut = args.firstIndex(of: "--") ?? args.count
    let argv = [RSYNC] + args[..<cut] + RsyncItem.options + ["--outbuf=L"] + (progress2 ? ["--info=progress2"] : []) + args[cut...]
    guard let pid = spawn(argv, stdout: .pipe, stderr: stderr, pipeWrite: fds[1], background: true) else {
        close(fds[0]); close(fds[1])
        return 127
    }
    close(fds[1])
    RSYNC_PID = pid
    WATCH_FD = fds[0]

    var p = BackupProgress(pid: Int(PID), phase: w.phase, total: w.total, toCopy: w.toCopy)
    var lines = ByteLines()
    var copiedAt = -100.0, shownAt = 0.0
    var fileText = "", logText = "", outText = ""
    func handle(_ line: String) {
        if let item = RsyncItem.parse(line) {
            if !item.deleted { p.done += 1 }
            p.folder = item.folder
            if !w.log.isEmpty && item.changed {
                logText += strftime("%Y/%m/%d %H:%M:%S", now()) + " [\(pid)] \(item.flags) \(item.name)\n"
            }
            return
        }
        if line.utf8.allSatisfy({ $0 == 0x20 }) { return }
        if let r = RsyncProgress.parse(line) {
            let bytes = Int(RsyncProgress.bytes(r.transferred) ?? 0)
            if bytes > p.copied { copiedAt = monotonic() }
            p.copied = max(p.copied, bytes)
            p.rate = RsyncProgress.bytes(r.rate).map { Int($0) }
            if w.toStdout { outText += line + "\n" }
            return
        }
        if w.toStdout { outText += line + "\n" } else { fileText += line + "\n" }
    }
    func flush(force: Bool = false) {
        if !logText.isEmpty { appendText(w.log, logText); logText = "" }
        if !fileText.isEmpty { appendText(w.file, fileText); fileText = "" }
        if !outText.isEmpty { outRaw(outText); outText = "" }
        let t = monotonic()
        guard force || t - shownAt >= 1 else { return }
        shownAt = t
        // No new bytes for a while: rsync is going through unchanged files.
        if t - copiedAt > 4 { p.rate = nil }
        writeProgress(p)
        if PROGRESS { out(BackupProgress.prefix + p.json) }
    }
    flush(force: true)
    var buf = [UInt8](repeating: 0, count: 65536)
    while true {
        var pf = pollfd(fd: fds[0], events: Int16(POLLIN), revents: 0)
        let r = poll(&pf, 1, 1000)
        if r == -1 && errno == EINTR { handlePendingSignal(); continue }
        if r == 0 { handlePendingSignal(); flush(); continue }
        let n = read(fds[0], &buf, buf.count)
        if n == -1 && errno == EINTR { handlePendingSignal(); continue }
        if n <= 0 { break }
        lines.feed(buf[0..<n], handle)
        flush()
        handlePendingSignal()
    }
    lines.flush(handle)
    WATCH_FD = -1
    close(fds[0])
    flush(force: true)
    let rc = waitChild(pid)
    RSYNC_PID = 0
    return rc
}
