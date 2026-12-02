import Darwin
import DiskdiaryCore
import Foundation

// iPhone jobs: the backups an iPhone makes on this Mac, kept as snapshots.
//   finder  snapshots of the backup Finder keeps in MobileSync/Backup/UDID;
//           Finder and macOS are not changed in any way.
//   direct  idevicebackup2 (Homebrew libimobiledevice) updates a working
//           copy on the backup disk, $dest/.iphone-work/UDID, which is then
//           saved as a snapshot. It never writes into a snapshot: they share
//           files through hard links.

/// How long nothing in Finder's backup may change before it counts as finished.
func iphoneSettle() -> String { TestHooks.env("DISKDIARY_IPHONE_SETTLE") ?? "300" }

/// True when nothing in DIR was modified or changed after EPOCH.
func unchangedSince(_ dir: String, _ epoch: Int) -> Bool {
    guard let ref = makeTemp("diskdiary-ref") else { return false }
    runCommand(["touch", "-t", strftime("%Y%m%d%H%M.%S", epoch), "--", ref])
    let hit = capture(["find", dir, "(", "-newer", ref, "-o", "-cnewer", ref, ")", "-print", "-quit"], stderr: .null).out
    removeFile(ref)
    return hit.chompingNewlines.isEmpty
}

/// mv -- FROM TO, with mv's own error message.
private func mvPath(_ from: String, _ to: String) -> Bool { runCommand(["mv", "--", from, to]) == 0 }

/// The copy of Finder's backup an interrupted delete_source left behind.
private func deletingPath(_ src: String) -> String { dirname(dirname(src)) + "/.diskdiary-deleting-" + basename(src) }

/// Finder mode, before taking a snapshot: 0 when Finder's backup is new and
/// Finder stopped writing it. 1: nothing new (it is already in a snapshot,
/// for instance after a restore); 2: Finder wrote to it moments ago.
func iphoneFinderDue(_ job: String) -> Int {
    let src = jcfg(job, "source"), dest = jcfg(job, "dest")
    // A copy half-deleted by an interrupted delete_source.
    let trash = deletingPath(src)
    if isDir(trash) { removeTree(trash) }
    for s in snapshots(dest).reversed() {
        if runCommand(["cmp", "-s", "--", "\(src)/Status.plist", "\(dest)/\(s)/Status.plist"]) == 0 {
            REASON_CODE = "iphone_unchanged"; REASON = "nothing new: Finder's backup is already in snapshot \(s)"
            return 1
        }
    }
    let settle = Int(iphoneSettle()) ?? 0
    if !unchangedSince(src, now() - settle) {
        REASON_CODE = "iphone_busy"
        REASON = "Finder wrote to the backup in the last \((settle + 59) / 60) min; the snapshot waits until it has finished"
        return 2
    }
    return 0
}

/// A failed direct backup: log, warn, notify (once per reason in automatic
/// runs, which retry every 15 minutes) and record it.
func iphoneFail(_ job: String, _ mode: String, _ code: String, _ msg: String, _ secs: Int) {
    jobLog(job, "FAILED: \(msg)")
    warn("\(job): backup failed: \(msg)")
    let seen = logDir() + "/.iphone-failed-\(job)"
    if mode != "auto" || fileValue(seen) != msg {
        notify("DiskDiary: \(job)", "iPhone backup FAILED: \(msg)")
    }
    if mode == "auto" { _ = writeText(seen, msg + "\n") }
    recordResult(job, "failed", mode, String(secs), "", "", code, msg)
}

/// Direct mode: say once that an unencrypted backup leaves things out.
func iphoneCheckEncryption(_ job: String, _ dev: String, _ net: [String]) {
    guard let tool = ideviceTool("ideviceinfo") else { return }
    let enc = capture([tool, "-u", dev] + net + ["-q", "com.apple.mobile.backup", "-k", "WillEncrypt"], stderr: .null).out.chompingNewlines
    let f = logDir() + "/.iphone-unencrypted-\(job)"
    if enc == "true" { removeFile(f); return }
    guard !enc.isEmpty && !isFile(f) else { return }
    if makeDirs(dirname(f)) { _ = writeText(f, "") }
    let msg = "the iPhone's backups are not encrypted, so they don't include Health data, saved passwords and Wi-Fi settings; turn on \"Encrypt local backup\" for the iPhone in Finder (DiskDiary never handles backup passwords)"
    jobLog(job, "note: \(msg)")
    warn("\(job): \(msg)")
    notify("DiskDiary: \(job)", "iPhone backups are not encrypted: Health data and passwords are not included. Turn on encryption in Finder.")
}

/// How far the whole backup is, from idevicebackup2's output: the last
/// "[====] 42% Finished" line, as its whole number ("" before the first).
/// The tool also prints a bar for each batch of files it receives
/// ("[====] 100% (1.2 MB/1.2 MB)"), which starts again at 0% every time:
/// that one is left out, or the bar would jump back and forth.
public func iphoneBackupPercent(_ text: String) -> String {
    guard let re = try? NSRegularExpression(pattern: "\\] *([0-9]+)(\\.[0-9]+)?% +Finished") else { return "" }
    let ns = text as NSString
    guard let m = re.matches(in: text, range: NSRange(location: 0, length: ns.length)).last else { return "" }
    return ns.substring(with: m.range(at: 1))
}

/// The last 64 KB of FILE: enough for the latest progress lines, without
/// reading the whole output of a long backup every second.
private func tailText(_ file: String) -> String {
    guard let h = FileHandle(forReadingAtPath: file) else { return "" }
    defer { try? h.close() }
    let end = (try? h.seekToEnd()) ?? 0
    try? h.seek(toOffset: end > 65536 ? end - 65536 : 0)
    return String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self)
}

/// The text of FILE with \r made a line break, as `tr '\r' '\n' < FILE`.
private func crText(_ file: String) -> String {
    String(decoding: readData(file) ?? Data(), as: UTF8.self).replacingOccurrences(of: "\r", with: "\n")
}

/// Direct mode: true when the working copy holds a finished backup that is
/// not a snapshot yet, because the run that made it was stopped (or failed)
/// while making the snapshot. That backup is saved first, without asking
/// the iPhone again. Told by Status.plist, which differs for every backup.
func iphoneWorkPending(_ job: String) -> Bool {
    guard isIphone(job) && iphoneMode(job) == "direct" else { return false }
    let work = jcfg(job, "source"), dest = jcfg(job, "dest")
    // Only a real working copy: a link would make a folder elsewhere a snapshot.
    guard isPlainDir(dirname(work)), isPlainDir(work) else { return false }
    guard backupFinished(work), let w = readData("\(work)/Status.plist") else { return false }
    guard let last = snapshots(dest).last else { return true }
    return readData("\(dest)/\(last)/Status.plist") != w
}

/// Direct mode: DEST/.iphone-work and its UDID folder must be real folders,
/// as .inprogress must: idevicebackup2 writes into them and rsync copies
/// from them, so a link put there by someone who can write to the backup
/// disk would send both elsewhere. A link (or a file) there is removed,
/// never what it points to; false when it cannot be.
func iphoneWorkPlain(_ job: String) -> Bool {
    let work = "\(jcfg(job, "dest"))/\(IPHONE_WORK)"
    for p in [work, "\(work)/\(jcfg(job, "device"))"] where existsOrLink(p) && !isPlainDir(p) {
        jobLog(job, "removed \(p), which was not a folder")
        removeFile(p)
        if existsOrLink(p) { return false }
    }
    return true
}

/// Direct mode: let idevicebackup2 update the working copy. True when it
/// holds a finished backup; otherwise the failure is recorded.
func iphoneDirectBackup(_ job: String, _ mode: String) -> Bool {
    let t0 = now()
    let dev = jcfg(job, "device"), dest = jcfg(job, "dest"), work = "\(dest)/\(IPHONE_WORK)"
    let ib2 = ideviceTool("idevicebackup2") ?? "/opt/homebrew/bin/idevicebackup2"
    guard let conn = iphoneConnection(dev) else {
        iphoneFail(job, mode, "iphone_disconnected", "the iPhone was disconnected", 0); return false
    }
    let net = conn == "wifi" ? ["-n"] : []
    phase("Connecting to the iPhone")
    // Not paired yet: `pair` shows the Trust question on the iPhone.
    if conn == "usb", let pair = ideviceTool("idevicepair"),
       runCommand([pair, "-u", dev, "validate"], stdout: .null, stderr: .null) != 0 {
        runCommand([pair, "-u", dev, "pair"], stdout: .null, stderr: .null)
        if runCommand([pair, "-u", dev, "validate"], stdout: .null, stderr: .null) != 0 {
            iphoneFail(job, mode, "iphone_not_trusted", "Unlock the iPhone and tap Trust, then back up again", 0); return false
        }
    }
    iphoneCheckEncryption(job, dev, net)
    if !iphoneWorkPlain(job) {
        iphoneFail(job, mode, "write_error", "\(work) is not a folder and cannot be removed", 0); return false
    }
    if runCommand(["mkdir", "-p", "--", work]) != 0 {
        iphoneFail(job, mode, "write_error", "cannot create \(work)", 0); return false
    }
    let outf = tempFile("diskdiary-ib2") ?? "/dev/null"
    jobLog(job, "backing up the iPhone \(dev) (\(conn)) with idevicebackup2 into \(work)/\(dev)")
    phase("Backing up the iPhone")
    var rc: Int32 = 127
    if let pid = spawn([ib2, "-u", dev] + net + ["backup", work], stdin: .null,
                       stdout: .file(outf, append: false), stderr: .toStdout, background: true) {
        RSYNC_PID = pid
        if PROGRESS || !PROGRESS_JOB.isEmpty {
            var last = -1
            var st: Int32 = 0
            polling: while true {
                let r = waitpid(pid, &st, WNOHANG)
                if r == pid {
                    rc = st & 0x7f == 0 ? (st >> 8) & 0xff : 128 + (st & 0x7f)
                    break polling
                }
                if r == -1 && errno == EINTR { handlePendingSignal(); continue }
                if r == -1 { rc = 127; break polling }
                // Forward only: the bar never goes back.
                if let pct = Int(iphoneBackupPercent(tailText(outf))), pct > last {
                    phase("Backing up the iPhone \(min(pct, 100))%"); last = pct
                }
                sleepSeconds(1)
            }
        } else {
            rc = waitChild(pid)
        }
    }
    RSYNC_PID = 0
    let txt = crText(outf).chompingNewlines
    var tail = txt.components(separatedBy: "\n").filter { !$0.isEmpty }
    // The last 20 lines.
    if tail.count > 20 { tail = Array(tail.suffix(20)) }
    for l in tail where l.contains(where: { $0.isLetter || $0.isNumber }) && !l.contains("%") {
        jobLog(job, "idevicebackup2: \(l)")
    }
    removeFile(outf)
    let secs = now() - t0
    if rc != 0 {
        var code = "iphone_backup_failed", why = ""
        if txt.contains("No space left") {
            code = "disk_full"
            why = "the backup disk is full; set min_free_gb so older snapshots are deleted first, or keep fewer snapshots"
        } else if txt.contains("No device found") || txt.contains("Disconnect") || txt.contains("disconnect")
                    // The connection dropped mid-backup (a USB hub resetting, a loose cable).
                    || txt.contains("Could not receive from mobilebackup2")
                    || iphoneConnection(dev) == nil {
            code = "iphone_disconnected"
            why = "the iPhone was disconnected during the backup; the next backup starts again"
        } else if txt.contains("Device locked") || txt.contains("MBErrorDomain/208") {
            why = "the iPhone was locked: unlock it, then back up again"
        } else if txt.contains("Pairing") || txt.contains("pairing") || txt.contains("Trust") || txt.contains("trust")
                    || txt.contains("lockdownd") {
            code = "iphone_not_trusted"
            why = "Unlock the iPhone and tap Trust, then back up again"
        } else {
            let err = txt.components(separatedBy: "\n").filter { $0.contains("ERROR") }.last ?? ""
            why = "idevicebackup2 failed (code \(rc))"
            if !err.isEmpty {
                let e = err.range(of: "ERROR: ").map { String(err[$0.upperBound...]) } ?? err
                why += ": \(e)"
            }
        }
        iphoneFail(job, mode, code, why, secs)
        return false
    }
    if !backupFinished("\(work)/\(dev)") {
        iphoneFail(job, mode, "iphone_backup_failed", "idevicebackup2 ended without a complete backup; the next backup starts again", secs)
        return false
    }
    removeFile(logDir() + "/.iphone-failed-\(job)")
    jobLog(job, "idevicebackup2 finished in \(humanDuration(secs))")
    return true
}

/// Finder mode with delete_source = yes, after a snapshot without warnings:
/// delete Finder's copy once the snapshot is proven to hold it. Sets REASON
/// and is false when Finder's copy is kept.
func iphoneDeleteSource(_ job: String, _ snap: String, _ src: String, _ t0: Int) -> Bool {
    if basename(dirname(src)) != "Backup" || basename(src) != jcfg(job, "device") {
        REASON = "unexpected source folder \(src)"; return false
    }
    phase("Checking the snapshot before deleting Finder's copy")
    // 1. The same files with the same sizes.
    let cmp = capture([RSYNC, "-rln", "--delete", "--size-only", "--no-human-readable", "--out-format=%i|%n",
                       "--", "\(src)/", "\(snap)/"], stderr: .toStdout)
    if cmp.status != 0 { REASON = "the snapshot could not be compared with Finder's backup"; return false }
    let diffs = cmp.out.components(separatedBy: "\n").filter { !$0.isEmpty && !$0.hasPrefix(".d") }
    if let first = diffs.first {
        let name = first.firstIndex(of: "|").map { String(first[first.index(after: $0)...]) } ?? first
        REASON = "the snapshot does not hold the same files as Finder's backup (\(name))"; return false
    }
    // 2. Read back what this run wrote: files not shared with an older
    // snapshot (one link). The others were compared by checksum during the run.
    let found = captureData(["find", ".", "-type", "f", "-links", "1", "-print0"], cwd: snap).out
    let fresh = found.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
    let total = fresh.count
    var n = 0
    for f in fresh {
        let p = f.hasPrefix("./") ? String(f.dropFirst(2)) : f
        if runCommand(["cmp", "-s", "--", "\(src)/\(p)", "\(snap)/\(p)"]) != 0 {
            REASON = "\(p) differs between the snapshot and Finder's backup"; return false
        }
        n += 1
        if n % 500 == 0 { phase("Checking the new files: \(n) of \(total)") }
    }
    // 3. Finder did not start writing again.
    if !backupFinished(src) || runCommand(["cmp", "-s", "--", "\(src)/Status.plist", "\(snap)/Status.plist"]) != 0
        || !unchangedSince(src, t0) {
        REASON = "Finder wrote to its backup during the snapshot"; return false
    }
    let trash = deletingPath(src)
    let size = capturePipeline([stage(["du", "-sk", "--", src], stderr: .null),
                                stage(["awk", "{ printf \"%.0f\", $1 * 1024 }"])]).out
    let bytes = Int(String(decoding: size, as: UTF8.self).chompingNewlines) ?? 0
    removeTree(trash)
    // Moved out of Backup first, so Finder never sees half a backup.
    if !mvPath(src, trash) { REASON = "Finder's backup could not be moved away to delete it"; return false }
    removeTree(trash)
    let name = iphoneName(job)
    jobLog(job, "deleted Finder's backup of \(name.isEmpty ? "the iPhone" : name) from this Mac (\(humanSize(bytes)), \(total) file(s) read back); the only copy is now \(basename(snap)) on the backup disk")
    info("\(job): deleted Finder's backup from this Mac (\(humanSize(bytes))); the only copy is now \(basename(snap)) on the backup disk")
    return true
}

// ---------------------------------------------------------------- iphone-devices, iphone-restore

/// The iPhone backups this Mac knows of: Finder's, and devices connected now.
func cmdIphoneDevices(_ args: [String]) {
    let json = args.first == "--json"
    let ms = mobilesync()
    let access = !(isDir("\(ms)/Backup") && capture(["ls", "--", "\(ms)/Backup"], stdout: .null, stderr: .pipe).out.contains("not permitted"))
    var tools = false
    var fitems: [String] = [], citems: [String] = [], seen: [String] = []
    let dirs = (listDir("\(ms)/Backup") ?? []).filter { name in
        guard !name.hasPrefix(".") else { return false }
        var st = stat()
        return lstat("\(ms)/Backup/\(name)", &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }.sorted { $0.cLess($1) }
    for udid in dirs {
        let d = "\(ms)/Backup/\(udid)"
        guard isFile("\(d)/Info.plist") else { continue }
        let name = backupDeviceName(d) ?? "", prod = plistGet("\(d)/Info.plist", "Product Type") ?? ""
        let date = plistGet("\(d)/Info.plist", "Last Backup Date") ?? "", enc = plistGet("\(d)/Manifest.plist", "IsEncrypted") ?? ""
        let fin = backupFinished(d)
        if json {
            fitems.append("{\"udid\":\(jsonStr(udid)),\"name\":\(jsonStr(name)),\"product\":\(jsonStr(prod)),\"last_backup\":\(jsonStr(date)),\"encrypted\":\(enc == "true" || enc == "false" ? enc : "null"),\"finished\":\(jsonBool(fin))}")
        } else {
            fitems.append(printable("  \(udid)  \(name.isEmpty ? "unknown" : name)\(prod.isEmpty ? "" : " (\(prod))")\(date.isEmpty ? "" : ", last backup \(plistDate(date))")\(enc == "true" ? ", encrypted" : "")"))
        }
    }
    if let idid = ideviceTool("idevice_id") {
        tools = true
        let infoTool = ideviceTool("ideviceinfo") ?? ""
        for conn in ["usb", "wifi"] {
            let listed = String(decoding: capturePipeline([stage([idid, conn == "usb" ? "-l" : "-n"], stderr: .null),
                                                         stage(["awk", "{ print $1 }"])]).out, as: UTF8.self)
            for udid in listed.components(separatedBy: "\n") where !udid.isEmpty && !seen.contains(udid) {
                seen.append(udid)
                var name = ""
                if !infoTool.isEmpty {
                    name = capture([infoTool, "-u", udid] + (conn == "wifi" ? ["-n"] : []) + ["-k", "DeviceName"], stderr: .null).out.chompingNewlines
                }
                if json {
                    citems.append("{\"udid\":\(jsonStr(udid)),\"name\":\(jsonStr(name)),\"connection\":\(jsonStr(conn))}")
                } else {
                    citems.append(printable("  \(udid)  \(name.isEmpty ? "unknown (not paired yet)" : name), \(conn)"))
                }
            }
        }
    }
    if json {
        out("{\"mobilesync\":\(jsonStr(ms)),\"access\":\(jsonBool(access)),\"tools\":\(jsonBool(tools)),\"finder\":[\(fitems.joined(separator: ","))],\"connected\":[\(citems.joined(separator: ","))]}")
        return
    }
    if !access { warn("macOS blocked access to \(ms)/Backup: give Full Disk Access to DiskDiary (or to Terminal)") }
    info("Finder backups in \(ms)/Backup:")
    if fitems.isEmpty { info("  none") } else { fitems.forEach { out($0) } }
    if tools {
        info("connected devices (for iphone_mode = direct):")
        if citems.isEmpty { info("  none") } else { citems.forEach { out($0) } }
    } else {
        info("direct mode needs libimobiledevice: brew install libimobiledevice")
    }
}

/// Copy an iPhone snapshot back where Finder looks for backups, so Finder
/// can restore the iPhone from it. A real copy (no hard links into the
/// snapshots), never over an existing backup unless --overwrite, which
/// moves the existing one aside.
func cmdIphoneRestore(_ args: [String]) {
    var overwrite = false, pos: [String] = []
    for a in args {
        switch a {
        case "--overwrite": overwrite = true
        case "--progress": PROGRESS = true
        case _ where a.hasPrefix("-"): die("iphone-restore: unknown option \(a)")
        default: pos.append(a)
        }
    }
    guard pos.count == 2 else { die("usage: diskdiary iphone-restore [--overwrite] JOB SNAPSHOT") }
    let job = pos[0]
    var snap = pos[1]
    _ = selectBackupJobs([job])
    guard isIphone(job) else { die("\(job) is not an iPhone job; restore files with: diskdiary restore") }
    let dest = jcfg(job, "dest")
    guard isFile("\(dest)/\(MARKER)") && markerMatches(dest, job) else { die("\(job): destination not available (\(dest))") }
    if snap == "latest" { snap = readLink("\(dest)/latest") ?? "" }
    guard isSnapshotName(snap) && isPlainDir("\(dest)/\(snap)") else { die("\(job): no snapshot '\(pos[1])' (see: diskdiary list \(job))") }
    let from = "\(dest)/\(snap)", dev = jcfg(job, "device"), ms = mobilesync()
    let target = "\(ms)/Backup/\(dev)"
    guard isFile("\(from)/Manifest.db") || isFile("\(from)/Info.plist") else {
        die("\(job): snapshot \(snap) does not look like an iPhone backup")
    }
    let name = printable(backupDeviceName(from) ?? "the iPhone")
    runCommand(["mkdir", "-p", "--", "\(ms)/Backup"], stderr: .null)
    if capture(["ls", "--", "\(ms)/Backup"], stdout: .null, stderr: .pipe).out.contains("not permitted") {
        die("macOS blocked access to \(ms)/Backup: give Full Disk Access to DiskDiary (or to Terminal)")
    }
    guard isDir("\(ms)/Backup") else { die("cannot create \(ms)/Backup") }
    if existsOrLink(target) && !overwrite {
        die("Finder already has a backup of this iPhone in \(target); move it away first, or replace it with --overwrite (the existing backup is moved aside, not deleted)")
    }
    func firstNumber(_ cmds: [(argv: [String], env: [String: String?], stderr: Output)]) -> Int {
        Int(String(decoding: capturePipeline(cmds).out, as: UTF8.self).chompingNewlines) ?? 0
    }
    let need = firstNumber([stage(["du", "-sk", "--", from], stderr: .null), stage(["awk", "{ print $1 }"])])
    let free = firstNumber([stage(["df", "-k", "--", ms], stderr: .null), stage(["awk", "NR==2 { print $4 }"])])
    if free < need + 1_048_576 {
        die("not enough space on this Mac: the backup needs \(humanSize(need * 1024)) plus 1 GB to spare, and \(humanSize(free * 1024)) is free")
    }
    guard acquireLock(dest) else { die("\(job): a backup is running; try again when it has finished") }
    orDie { try findRsync() }
    let tmp = "\(ms)/.diskdiary-restoring-\(dev)"
    removeTree(tmp)
    info("\(job): copying snapshot \(snap) of \(name) (\(humanSize(need * 1024))) to this Mac")
    phase("Copying the backup to this Mac")
    // No -H and a copy across disks: the files are new, not linked to the snapshot.
    // -rt, no -l: a Finder backup has no links, and links in a snapshot are
    // never put into MobileSync.
    let opts = PROGRESS ? ["-rt", "--info=progress2", "--no-inc-recursive"] : ["-rt"]
    let rc = runRsync(opts + ["--", "\(from)/", "\(tmp)/"], stdout: .inherit, stderr: .inherit)
    if rc != 0 {
        removeTree(tmp)
        die("copying the backup failed (rsync code \(rc)); nothing was changed in \(ms)/Backup")
    }
    if existsOrLink(target) {
        let aside = "\(ms)/\(dev) (moved aside \(strftime("%Y-%m-%d %H%M%S", now())))"
        if !mvPath(target, aside) { removeTree(tmp); die("cannot move the existing backup aside") }
        info("\(job): the backup Finder had was moved to \(aside)")
        jobLog(job, "iphone-restore: moved Finder's backup aside to \(aside)")
    }
    if !mvPath(tmp, target) { die("cannot move the copy into \(target)") }
    releaseLocks()
    jobLog(job, "iphone-restore: copied snapshot \(snap) to \(target)")
    let when = plistDate(plistGet("\(target)/Info.plist", "Last Backup Date") ?? "")
    info("\(job): snapshot \(snap) is ready in \(target)")
    info("To restore: connect the iPhone, select it in the Finder sidebar, click Restore Backup… and choose the backup of \(name)\(when.isEmpty ? "" : " from \(when)").")
    if plistGet("\(target)/Manifest.plist", "IsEncrypted") == "true" {
        info("Finder asks for the backup's password: the one set when encryption was turned on.")
    }
}
