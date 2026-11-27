// Photo imports ([photos NAME] sections): the DiskDiary app copies new
// photos and videos of an iPhone with ImageCaptureCore
// (`DiskDiary --import-photos NAME`); this runs it like a backup: schedule,
// lock, last result, history, notifications, stop.

import Foundation

/// Keeps what the last import learnt in the log folder (key=value lines):
/// device_name, imported (items in the list), note, last_import (epoch).
func photosSave(_ job: String, _ deviceName: String, _ imported: String, _ note: String) {
    let f = photosFile(job)
    guard makeDirs(dirname(f)) else { return }
    let n = deviceName.isEmpty ? (photosGet(job, "device_name") ?? "") : deviceName
    let text = [
        "device_name=" + n.replacingOccurrences(of: "\n", with: " "),
        "imported=" + (imported.isEmpty ? "0" : imported),
        "note=" + note.replacingOccurrences(of: "\n", with: " "),
        "last_import=\(now())",
    ].joined(separator: "\n") + "\n"
    if writeText(f + ".tmp", text) { _ = movePath(f + ".tmp", f) }
}

/// A failed import: log, warn, notify (once per message for automatic runs)
/// and record it.
func photosFail(_ job: String, _ mode: String, _ code: String, _ msg: String, _ secs: Int) {
    jobLog(job, "FAILED: \(msg)")
    warn("\(job): photo import failed: \(msg)")
    let seen = logDir() + "/.photos-failed-\(job)"
    if mode != "auto" || fileValue(seen) != msg {
        notify("DiskDiary: \(job)", "Photo import FAILED: \(msg)")
    }
    if mode == "auto" { _ = writeText(seen, msg + "\n") }
    recordResult(job, "failed", mode, String(secs), "", "", code, msg)
}

private func lastPhaseLine(_ lines: [String]) -> String {
    lines.last { $0.hasPrefix("diskdiary-phase: ") } ?? ""
}

/// After jobReady: runs the app's import and records what it did.
func runPhotos(_ job: String, _ mode: String) -> Int32 {
    let t0 = now()
    let folder = jcfg(job, "folder")
    if mode == "auto", let last = photosGet(job, "last_import"), last.isDigits, let l = Int(last) {
        let age = now() - l
        if age >= 0 && age < (Int(minInterval(job)) ?? 0) * 60 { return 0 }
    }
    guard makeDirs(folder) else {
        photosFail(job, mode, "write_error", "cannot create \(folder)", 0); return 1
    }
    guard acquireLock(folder) else { info("\(job): an import is already running"); return 0 }
    let app = notifyApp() ?? ""
    let outf = tempFile("diskdiary-photos") ?? ""
    RUN_JOB = job; RUN_MODE = mode; RUN_T0 = t0
    phase("Looking for the iPhone")
    var rc: Int32 = 127
    var shown = ""
    if let pid = spawn([app, "--import-photos", job], env: ["DISKDIARY_CONFIG": absolutePath(CONFIG)],
                       stdin: .null, stdout: .file(outf, append: false), stderr: .toStdout, background: true) {
        RSYNC_PID = pid
        var st: Int32 = 0
        polling: while true {
            let r = waitpid(pid, &st, WNOHANG)
            if r == pid {
                rc = st & 0x7f == 0 ? (st >> 8) & 0xff : 128 + (st & 0x7f)
                break polling
            }
            if r == -1 && errno == EINTR { handlePendingSignal(); continue }
            if r == -1 { rc = 127; break polling }
            if PROGRESS {
                let line = lastPhaseLine((readText(outf) ?? "").chompingNewlines.components(separatedBy: "\n"))
                if !line.isEmpty && line != shown { out(line); shown = line }
            }
            sleepSeconds(0.5)
        }
    }
    RSYNC_PID = 0; RUN_JOB = ""
    let secs = now() - t0
    let lines = (readText(outf) ?? "").chompingNewlines.components(separatedBy: "\n")
    removeFile(outf)
    releaseLocks()
    if PROGRESS {                       // a short import ends before the first poll
        let line = lastPhaseLine(lines)
        if !line.isEmpty && line != shown { out(line) }
    }
    let res = lines.last { $0.hasPrefix("diskdiary-photos-result: ") }
    let otherAll = lines.filter { !$0.hasPrefix("diskdiary-phase: ") && !$0.hasPrefix("diskdiary-photos-result: ") }
    for line in otherAll.suffix(20) where line.contains(where: { $0.isLetter || $0.isNumber }) {
        jobLog(job, "import: \(line)")
    }
    guard let res else {
        let err = otherAll.last ?? ""
        photosFail(job, mode, "photos_failed", "the import ended unexpectedly (code \(rc))\(err.isEmpty ? "" : ": \(err)")", secs)
        return 1
    }
    let f = String(res.dropFirst("diskdiary-photos-result: ".count)).components(separatedBy: "\t")
    func field(_ i: Int, _ def: String? = nil) -> String {
        let v = i < f.count ? f[i] : nil
        if let def { return (v ?? "").isEmpty ? def : v! }
        return v ?? ""
    }
    let result = f[0], code = field(1), n = Int(field(2, "0")) ?? 0, bytes = field(3, "0")
    let del = Int(field(4, "0")) ?? 0, dname = field(5), msg = field(6), note = field(7), listed = field(8, "0")
    let from = dname.isEmpty ? "" : " from \(dname)"
    switch result {
    case "waiting":                     // no iPhone, or locked: like a disk that is not connected
        if mode == "auto" {
            // "Unlock the iPhone" is worth saying once; "not connected" never.
            let seen = logDir() + "/.photos-waiting-\(job)"
            if code == "photos_locked" && fileValue(seen) != msg {
                notify("DiskDiary: \(job)", "Photo import waiting: \(msg)")
                _ = writeText(seen, msg + "\n")
            }
            return 0
        }
        warn("\(job): \(msg)")
        jobLog(job, "skipped: \(msg)")
        recordResult(job, "skipped", mode, "0", "", "", code, msg)
        return 1
    case "ok", "warnings":
        removeFile(logDir() + "/.photos-failed-\(job)")
        removeFile(logDir() + "/.photos-waiting-\(job)")
        photosSave(job, dname, listed, note)
        jobLog(job, "imported\(from): \(msg) (in \(humanDuration(secs)))")
        if !note.isEmpty { jobLog(job, "note: \(note)") }
        info("\(job): \(msg)")
        recordResult(job, result, mode, String(secs), "", bytes, code, msg)
        if result == "warnings" {
            notify("DiskDiary: \(job)", "Photo import finished with warnings\(from): \(msg)")
        } else if n > 0 || del > 0 {
            let cap = msg.isEmpty ? "" : msg.prefix(1).uppercased() + msg.dropFirst()
            notify("DiskDiary: \(job)", "\(cap)\(from).")
        }
        return 0
    case "stopped":
        jobLog(job, "stopped: \(msg)")
        recordResult(job, "stopped", mode, String(secs), "", bytes, "stopped", msg)
        return 0
    default:
        photosFail(job, mode, code.isEmpty ? "photos_failed" : code, msg.isEmpty ? "the import failed (code \(rc))" : msg, secs)
        return 1
    }
}
