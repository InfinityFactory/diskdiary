import CryptoKit
import Darwin
import Foundation

// Backing up files: one rsync run into .inprogress, saved as a snapshot.

/// The bytes of a file (cat FILE).
func readData(_ p: String) -> Data? { FileManager.default.contents(atPath: p) }

/// cat >> FILE
func appendData(_ p: String, _ d: Data) {
    let fd = open(p, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW, 0o644)
    guard fd >= 0 else { return }
    defer { close(fd) }
    writeDataFD(fd, d)
}

/// Writes all of D to FD.
func writeDataFD(_ fd: Int32, _ d: Data) {
    d.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
        var off = 0
        while off < b.count {
            let n = write(fd, b.baseAddress! + off, b.count - off)
            if n > 0 { off += n } else if n < 0 && errno == EINTR { continue } else { return }
        }
    }
}

/// md5 -q of TEXT.
func md5Hex(_ text: String) -> String {
    Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
}

/// After rsync ran out of space: delete the snapshots outside the retention
/// policy, and with min_free_gb the oldest ones down to keep_last. True when
/// something was deleted.
func freeAfterFull(_ job: String) -> Bool {
    let dest = jcfg(job, "dest")
    let half = halfDeleted(dest)
    let before = snapshots(dest).count
    jobLog(job, "the backup disk is full; deleting snapshots outside the retention policy")
    pruneJob(job, dry: false)
    ensureFreeSpace(job)
    return snapshots(dest).count < before || !half.isEmpty
}

/// The itemized lines of rsync_log name files, and a file name may say it too.
func diskFull(_ files: [String]) -> Bool {
    pipeline([
        stage(["grep", "-hs", "--", "No space left on device"] + files),
        stage(["grep", "-qvE", #"^[0-9/]+ [0-9:]+ \[[0-9]+\] ([<>ch.][fdLDS][^ ]{9}|\*deleting) "#]),
    ]) == 0
}

/// rsync's own log of a backup (rsync_log = yes): the files it copied, as
/// --itemize-changes lines, and its statistics. Replaced by every backup.
func rsyncLogFile(_ job: String) -> String { logDir() + "/rsync/\(job).log" }

/// Keeps the last rsync_log_mb MB of FILE, from the start of a line.
func trimRsyncLog(_ f: String) {
    let mb = CFG["global.rsync_log_mb"] ?? "20"
    let cap = (Int(mb) ?? 0) * 1_048_576
    guard let size = fileSize(f), cap > 0, size > cap else { return }
    let tmp = "\(f).trim-\(PID)"
    guard writeText(tmp, "(the start of rsync's output was removed: this file keeps the last \(mb) MB)\n"),
          pipeline([stage(["tail", "-c", String(cap), "--", f]), stage(["tail", "-n", "+2"])],
                   stdout: .file(tmp, append: true)) == 0,
          movePath(tmp, f) else { removeFile(tmp); return }
}

/// True when a backup of SRC should not follow mount points: SRC is the
/// root of a volume other than the startup disk (whose root "/" reaches the
/// user's data through firmlinks to another volume), cross_mounts is not
/// yes, and rsync_options don't already have -x (twice would skip the mount
/// points).
func staysOnVolume(_ job: String, _ src: String, _ opts: [String]) -> Bool {
    if jcfg(job, "cross_mounts", "no") == "yes" || resolvedPath(src) == "/" { return false }
    for o in opts {
        if o == "--one-file-system" { return false }
        let u = Array(o.unicodeScalars)
        if u.count >= 2, u[0] == "-", u.dropFirst().allSatisfy({ ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122) }),
           u.dropFirst().contains("x") { return false }
    }
    guard let mp = volInfo(src, "MountPoint"), !mp.isEmpty else { return false }
    return resolvedPath(src) == resolvedPath(mp)
}

/// Items that apps marked "do not back up" (the flag Time Machine honours),
/// as rsync patterns anchored at the top of SRC. Found with Spotlight, so
/// nothing is found on a source that is not indexed. SKIPPED: how many were
/// left out because their path holds a line break.
func backupExcludedPatterns(_ src: String) -> (patterns: [String], skipped: Int) {
    let base = src.hasSuffix("/") ? String(src.dropLast()) : src
    // -0: paths end in NUL, so they are split right.
    let found = String(decoding: captureData(["mdfind", "-0", "-onlyin", src, "com_apple_backup_excludeItem = 'com.apple.backupd'"],
                                            stderr: .null).out, as: UTF8.self)
    let lines = found.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
    var out: [String] = [], skipped = 0
    for p in lines {
        guard p.hasPrefix(base + "/"), p.count > base.count + 1 else { continue }
        // Each pattern is one line of the exclude file: a name with a line
        // break would add a line, a rule of its own. Such an item is backed up.
        if p.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\r" }) { skipped += 1; continue }
        var rel = ""
        for c in p.dropFirst(base.count) {
            if "[]*?".contains(c) { rel.append("\\") }
            rel.append(c)
        }
        if isDir(p) && !isSymlink(p) { rel += "/" }
        out.append(rel)
    }
    return (out, skipped)
}

/// "FILES NEW_BYTES" from an rsync --log-file with --stats: the number of
/// files in the source and the size of the files copied (the new data).
func statsFromLog(_ f: String) -> String {
    let prog = """
        function num(s,  m) {
                 gsub(/,/, "", s); m = 1
                 if (s ~ /K$/) m = 1e3; else if (s ~ /M$/) m = 1e6; else if (s ~ /G$/) m = 1e9; else if (s ~ /T$/) m = 1e12
                 return sprintf("%.0f", (s + 0) * m)
               }
               / Number of files: / { sub(/.* Number of files: /, ""); split($0, a, " "); f = num(a[1]) }
               / Total transferred file size: / { sub(/.* Total transferred file size: /, ""); split($0, a, " "); b = num(a[1]) }
               END { if (f != "") print f, (b == "" ? 0 : b) }
        """
    return String(decoding: captureData(["awk", prog, f], stderr: .null).out, as: UTF8.self).chompingNewlines
}

/// The number of files, their size, and the size of those to copy, from a
/// dry run's --stats (without --human-readable).
func rsyncTotals(_ f: String) -> (files: Int?, total: Int, toCopy: Int)? {
    func value(_ label: String, _ text: String) -> Int? {
        guard let line = text.components(separatedBy: "\n").first(where: { $0.hasPrefix(label) }) else { return nil }
        // "Number of files: 1,234 (reg: 1,000, dir: 234)"
        let v = line.dropFirst(label.count).split(separator: " ").first ?? ""
        return Int(v.filter { $0.isASCII && $0.isNumber })
    }
    guard let text = readText(f), let t = value("Total file size:", text), let c = value("Total transferred file size:", text) else { return nil }
    return (value("Number of files:", text), t, c)
}

/// Remembers the counts of a new snapshot, with the free space on the disk
/// (in KB) for the forecast, and "clone" for a snapshot made as an APFS
/// clone (du can't measure its new data); lines of deleted snapshots go.
func saveCounts(_ dest: String, _ snap: String, _ files: Int, _ bytes: Int, _ settings: String, clone: Bool = false) {
    var keep: [String] = []
    let f = "\(dest)/\(COUNTS)"
    if isFile(f), let text = readText(f) {
        var lines = text.components(separatedBy: "\n")
        lines.removeLast()   // read drops a last line without a newline
        for line in lines {
            let first = line.components(separatedBy: " ")[0]
            if isDir("\(dest)/\(first)") && first != snap { keep.append(line) }
        }
    }
    let free = freeKB(dest).map(String.init) ?? (clone ? "-" : "")
    keep.append("\(snap) \(files) \(bytes) \(settings) \(free)" + (clone ? " clone" : ""))
    keep = keep.filter { !$0.isEmpty }
    if !(writeText(f + ".tmp", keep.joined(separator: "\n") + "\n") && movePath(f + ".tmp", f)) { removeFile(f + ".tmp") }
}

/// True when .inprogress (TMP) is still a real folder (or, with ABSENTOK,
/// not there at all). rsync writes into it with --delete and an APFS clone
/// writes into it by path, so this is checked right before every rsync run
/// and right before and after a clone: someone who can write to the backup
/// disk may have put a link there meanwhile. A link is removed (never what
/// it points to) and logged. A narrow race remains between this check and
/// rsync or the clone opening the folder.
func inprogressStillPlain(_ job: String, _ tmp: String, absentOK: Bool = false) -> Bool {
    if isPlainDir(tmp) || (absentOK && !existsOrLink(tmp)) { return true }
    jobLog(job, "\(INPROGRESS) is no longer a folder (\(isSymlink(tmp) ? "a link was put there" : "it was replaced or removed") during the backup); it was not used")
    if existsOrLink(tmp) { removeFile(tmp) }   // a link or a file: not a real folder
    return false
}

/// A new empty temporary file (mktemp -t NAME), removed if the run stops.
func tempFile(_ name: String) -> String? {
    guard let t = makeTemp(name) else { return nil }
    TMPFILES.append(t)
    return t
}

/// One job's backup. Its status: 0 when it was saved, or there was nothing
/// to do; 1 when it failed or was skipped.
func runJob(_ job: String, _ mode: String) -> Int32 {
    let src = jcfg(job, "source"), dest = jcfg(job, "dest")
    let r = jobReady(job)
    if r != 0 {
        if mode == "auto" && r == 1 { return 0 }       // disks not connected: nothing to do
        if mode == "auto" {
            // The agent runs every 15 minutes: report a problem once, not each time.
            let seen = logDir() + "/.skipped-\(job)"
            if fileValue(seen) == REASON { return 1 }
            if makeDirs(dirname(seen)) { writeText(seen, REASON + "\n") }
            notify("DiskDiary: \(job)", "Backup skipped: \(REASON)")
        }
        warn("\(job): \(REASON)")
        jobLog(job, "skipped: \(REASON)")
        recordResult(job, "skipped", mode, "0", "", "", REASON_CODE, REASON)
        return 1
    }
    removeFile(logDir() + "/.skipped-\(job)")
    if isPhotos(job) { return runPhotos(job, mode) }

    let latest = pastSnapshots(dest).last ?? ""
    let iphoneDirect = isIphone(job) && iphoneMode(job) == "direct"
    // Direct mode: a finished backup that a stopped run did not save yet is
    // saved now, without waiting for min_interval or asking the iPhone.
    let workPending = iphoneDirect && iphoneWorkPending(job)
    if mode == "auto" && !latest.isEmpty && !workPending {
        let age = now() - (snapEpoch(latest) ?? 0)
        // A snapshot dated in the future (the clock was wrong once) must not
        // hold automatic backups back until that date.
        if age >= 0 && age < (Int(minInterval(job)) ?? 0) * 60 { return 0 }
    }
    let iphoneFinder = isIphone(job) && !iphoneDirect
    if iphoneFinder {
        let fr = iphoneFinderDue(job)
        if fr == 1 {                                  // nothing new to save
            if mode == "manual" { info("\(job): \(REASON)") }
            return 0
        } else if fr == 2 {                           // Finder is still writing
            if mode == "auto" { return 0 }
            warn("\(job): \(REASON)")
            jobLog(job, "skipped: \(REASON)")
            recordResult(job, "skipped", mode, "0", "", "", REASON_CODE, REASON)
            return 1
        }
    }

    orDie { try findRsync() }
    guard acquireLock(dest) else { info("\(job): a backup is already running"); return 0 }

    startProgress(job)
    ensureFreeSpace(job)
    let t0 = now()
    if workPending {
        let date = plistGet("\(src)/Status.plist", "Date").map { " (\(plistDate($0)))" } ?? ""
        jobLog(job, "the working copy holds a finished backup\(date) that is not a snapshot yet: saving it without backing up the iPhone again")
        info("\(job): saving the finished iPhone backup\(date) that the last run did not save")
    } else if iphoneDirect {
        RUN_JOB = job; RUN_MODE = mode; RUN_T0 = t0
        if !iphoneDirectBackup(job, mode) { RUN_JOB = ""; releaseLocks(); return 1 }
    }
    // The working copy is copied from next: checked again, as idevicebackup2
    // may have run for a long time.
    if iphoneDirect && !(iphoneWorkPlain(job) && isPlainDir(src)) {
        iphoneFail(job, mode, "write_error", "the working copy \(src) is not a folder; the next backup starts again", now() - t0)
        RUN_JOB = ""; releaseLocks(); return 1
    }
    let tmp = "\(dest)/\(INPROGRESS)"
    // rsync copies into it with --delete: a link (or a file) left there is
    // removed, never followed out of the backup folder.
    if existsOrLink(tmp) && !isPlainDir(tmp) {
        jobLog(job, "removed \(INPROGRESS), which was not a folder")
        removeTree(tmp)
    }
    if !isPlainDir(tmp) && runCommand(["mkdir", "-p", "--", tmp]) != 0 {
        warn("\(job): cannot create \(tmp)")
        recordResult(job, "failed", mode, "0", "", "", "write_error", "cannot create \(tmp)")
        releaseLocks(); return 1
    }

    var args = ["-rlt", "--delete", "--delete-excluded", "--human-readable", "--stats"]
    var exf = ""
    if isIphone(job) {
        // No -t: after a full backup Finder gives every file a new date, and
        // rsync makes a new copy of a file whose date differs even when
        // --checksum finds the same content. Without -t it is a hard link.
        args = ["-rl", "--checksum", "--delete", "--human-readable", "--stats"]
    } else {
        if jcfg(job, "default_excludes", "yes") == "yes" { args += DEFAULT_EXCLUDES.map { "--exclude=\($0)" } }
        if jcfg(job, "skip_caches", "yes") == "yes" { args += CACHE_EXCLUDES.map { "--exclude=\($0)" } }
        for pat in jcfg(job, "exclude").chompingNewlines.nonEmptyLines { args.append("--exclude=\(pat)") }
        if jcfg(job, "skip_backup_excluded", "no") == "yes", let t = tempFile("diskdiary-excluded") {
            exf = t
            let (pats, odd) = backupExcludedPatterns(src)
            writeText(exf, pats.map { $0 + "\n" }.joined())
            args.append("--exclude-from=\(exf)")
            jobLog(job, "skipping \(pats.count) item(s) marked as not to be backed up")
            if odd > 0 {
                let why = "\(odd) item(s) marked as not to be backed up have a line break in their path; they are backed up anyway"
                warn("\(job): \(why)")
                jobLog(job, "warning: \(why)")
            }
        }
    }
    let xopts = shellWords(jcfg(job, "rsync_options")).filter { !$0.isEmpty }
    if !isIphone(job) && staysOnVolume(job, src, xopts) { args.append("--one-file-system") }
    args += xopts
    // What decides which files are copied: when it changes, the number of
    // files may drop on purpose, so the shrink guard below does not apply.
    let settings = md5Hex(args.filter { !$0.hasPrefix("--exclude-from=") }.joined(separator: " ") + "\n")
    if !latest.isEmpty { args.append("--link-dest=\(dest)/\(latest)") }
    // An iPhone's first snapshot, started from nothing: --checksum has
    // nothing to compare with, and would make rsync read the whole backup
    // before copying a byte, with no progress meanwhile. (A partial copy
    // left by a stopped run keeps it, so the files already copied are not
    // copied again.)
    if isIphone(job) && latest.isEmpty && ((try? FileManager.default.contentsOfDirectory(atPath: tmp))?.isEmpty ?? false) {
        args.removeAll { $0 == "--checksum" }
    }

    info("\(job): backing up \(src) -> \(dest)")
    jobLog(job, "start: \(src) -> \(dest)\(latest.isEmpty ? "" : " (previous: \(latest))")")
    for risk in riskyOptions(job) where !risk.isEmpty { jobLog(job, "warning: rsync_options \(risk)") }
    RUN_JOB = job; RUN_MODE = mode; RUN_T0 = t0

    // Direct mode on an APFS disk: the snapshot is a clone of the working
    // copy, made in seconds and sharing its data. Otherwise rsync copies it.
    var cloned: (files: Int, newBytes: Int)? = nil
    var swapped = false        // .inprogress stopped being a real folder
    if iphoneDirect {
        if let why = cloneUnavailable(job) {
            jobLog(job, "making the snapshot with rsync: \(why)")
        } else {
            jobLog(job, "making the snapshot as an APFS clone of the working copy")
            // A stopped run's partial copy: the clone is made from scratch.
            removeTree(tmp)
            // The clone creates .inprogress and writes into it by path: a link
            // put there since the check above would take it out of the backup
            // folder. Checked again once it is done, before anything uses it.
            // (A link swapped in while the clone runs is still written
            // through: only its result is checked.)
            let res: CloneOutcome? = inprogressStillPlain(job, tmp, absentOK: true)
                ? cloneTree(src, tmp, latest: latest.isEmpty ? "" : "\(dest)/\(latest)") : nil
            switch res {
            case nil:
                swapped = true
            case .done(let f, let b)?:
                if inprogressStillPlain(job, tmp) { cloned = (f, b) } else { swapped = true }
            case .stopped?:
                let took = "\((now() - t0) / 60) min"
                jobLog(job, "stopped after \(took) while cloning; the snapshot is made again next time")
                warn("\(job): backup stopped; the snapshot is made again next time")
                recordResult(job, "stopped", mode, String(now() - t0), "", "", "stopped", "stopped after \(took); the snapshot is made again next time")
                RUN_JOB = ""
                for f in TMPFILES { removeFile(f) }
                finish(130)
            case .failed(let e)?:
                jobLog(job, "cloning failed (\(e)); making the snapshot with rsync instead")
                removeTree(tmp)
                if runCommand(["mkdir", "-p", "--", tmp]) != 0 {
                    warn("\(job): cannot create \(tmp)")
                    recordResult(job, "failed", mode, String(now() - t0), "", "", "write_error", "cannot create \(tmp)")
                    RUN_JOB = ""; releaseLocks(); return 1
                }
            }
        }
    }

    // rsync's statistics (and errors) also go to a file of their own, in
    // every mode, for the file count and the size of the new data.
    var stl = "", statargs: [String] = [], rlog = false
    var madeRoom = false
    // rsync's errors, per attempt: the receiver's ("No space left on
    // device") only reach stderr, not --log-file. They are added to the log
    // afterwards.
    var rerr = "/dev/null"
    var rc: Int32 = 0
    if cloned == nil && !swapped {
        if (CFG["global.rsync_log"] ?? "no") == "yes" {
            let l = rsyncLogFile(job)
            if makeDirs(dirname(l)) && writeText(l, "") { stl = l; rlog = true }
        }
        if rlog {
            // rsync writes it itself: nothing between rsync and the disk to slow it down.
            statargs = ["--log-file=\(stl)", "--log-file-format=%i %n%L"]
        } else {
            stl = tempFile("diskdiary-run") ?? ""
            statargs = ["--log-file=\(stl)", "--log-file-format="]
        }
        // Watched runs: rsync would also log every unchanged entry, so it only
        // writes its messages and statistics there, and this program adds the
        // entries that changed.
        let watchargs = ["--log-file=\(stl)", "--log-file-format="]
        // About as many entries as the last snapshot, for the progress.
        let lastTotal = latest.isEmpty ? nil : snapshotCounts(dest, latest).flatMap { Int($0[0]) }
        let checking = latest.isEmpty ? "Copying the first backup" : "Looking for changes"
        // -v: what rsync copies, on stdout as it goes.
        if VERBOSE { statargs.append("--itemize-changes") }

        let logf = logDir() + "/\(job).log"
        var tries = 0
        rerr = tempFile("diskdiary-rerr") ?? "/dev/null"
        let terminal = isatty(1) == 1 && mode == "manual" && !QUIET
        while true {
            // Also before the second try after making room.
            guard inprogressStillPlain(job, tmp) else { swapped = true; break }
            let paths = ["--", "\(src)/", "\(tmp)/"]
            if PROGRESS && mode == "manual" && isIphone(job) {
                // No dry run for the total size: with --checksum it would read
                // everything twice. The app shows the share of files checked.
                phase(latest.isEmpty ? "Copying the first backup" : "Comparing with the last snapshot")
                // Before copying, rsync goes through every file (and with
                // --checksum reads it): the app counts those files against the
                // total (rsync's "1,200 files..." lines, from flist2).
                out("diskdiary-scan: \(countEntries(src)) \(args.contains("--checksum") ? "checksum" : "list")")
                rc = runRsync(args + statargs + ["--info=progress2,flist2", "--no-inc-recursive"] + paths, stdout: .inherit, stderr: .file(rerr, append: false))
            } else if PROGRESS && mode == "manual" {
                // rsync's percentage only counts bytes copied in this run, so
                // files already in place (resumed or unchanged) are missing from
                // it. A dry run first gives the total size and how much is left
                // to copy, printed as "diskdiary-total: TOTAL_BYTES TO_COPY_BYTES"
                // for the GUI. Its errors go nowhere: the real run below reports
                // the same ones.
                let stf = tempFile("diskdiary-stats") ?? "/dev/null"
                _ = runRsyncWatched(args + ["-n", "--no-human-readable", "--no-inc-recursive"] + paths,
                                    RsyncWatch(phase: "Looking for what changed", total: lastTotal, file: stf), progress2: false, stderr: .null)
                let tot = rsyncTotals(stf)
                removeFile(stf)
                if let t = tot { out("diskdiary-total: \(t.total) \(t.toCopy)") }
                guard inprogressStillPlain(job, tmp) else { swapped = true; break }
                // Machine-readable progress on stdout (used by the GUI); errors to the log.
                rc = runRsyncWatched(args + watchargs + ["--no-inc-recursive"] + paths,
                                     RsyncWatch(phase: checking, total: tot?.files ?? lastTotal, toCopy: tot?.toCopy, file: logf, toStdout: true, log: rlog ? stl : ""),
                                     stderr: .file(rerr, append: false))
            } else if terminal {
                rc = runRsync(args + statargs + ["--info=progress2"] + paths, stdout: .inherit, stderr: .file(rerr, append: false))
            } else if VERBOSE && mode == "manual" {
                rc = runRsync(args + statargs + paths, stdout: .inherit, stderr: .file(rerr, append: false))
            } else {
                // Automatic backups too: what they are doing shows in the app.
                rc = runRsyncWatched(args + watchargs + paths,
                                     RsyncWatch(phase: checking, total: lastTotal, file: logf, log: rlog ? stl : ""),
                                     stderr: .file(rerr, append: false))
            }
            if isNonEmpty(rerr), let e = readData(rerr) {
                appendData(logf, e)
                if terminal && !PROGRESS { writeDataFD(2, e) }
            }
            // A full backup disk: make room by the retention policy and try once
            // more. The partial copy stays, so the second run resumes.
            if rc != 0 && rc != 19 && rc != 20 && tries == 0 && diskFull([stl, rerr]) {
                tries = 1
                if freeAfterFull(job) {
                    madeRoom = true
                    jobLog(job, "trying again after making room")
                    writeText(stl, "")
                    continue
                }
            }
            break
        }
        if rlog { trimRsyncLog(stl) }
    }
    RUN_JOB = ""
    if !exf.isEmpty { removeFile(exf) }
    let took = "\((now() - t0) / 60) min"
    let secs = String(now() - t0)

    if swapped {
        let why = "\(INPROGRESS) in the backup folder was replaced by a link or removed during the backup; nothing was copied into it"
        warn("\(job): backup failed: \(why)")
        notify("DiskDiary: \(job)", "Backup FAILED: something else changed the backup folder during the backup. See the log.")
        recordResult(job, "failed", mode, secs, "", "", "write_error", why)
        if !rlog { removeFile(stl) }
        releaseLocks()
        return 1
    }

    // rsync reports a source that vanished mid-run (disk unplugged) as code
    // 23, like a few unreadable files: finalising would make a snapshot
    // missing most of the disk. Keep the partial copy for resume instead.
    if (rc == 23 || rc == 24) && !(onMountedVolume(src) && isDir(src) && uuidMatches(src, jcfg(job, "source_uuid"))) {
        jobLog(job, "FAILED: the source disappeared during the backup after \(took); partial copy kept for resume")
        warn("\(job): backup failed (the source disappeared); it will resume next time")
        notify("DiskDiary: \(job)", "Backup FAILED: the source disk disappeared during the backup.")
        recordResult(job, "failed", mode, secs, "", "", "source_vanished", "the source disappeared during the backup")
        releaseLocks()
        return 1
    }

    let statusMsg: String
    switch rc {
    case 0: statusMsg = "completed"
    case 23, 24: statusMsg = "completed with warnings (rsync code \(rc), some files were not copied; see log)"
    case 19, 20:
        // rsync was stopped by a signal (Stop, logout, the app quitting): not a failure.
        jobLog(job, "stopped after \(took) (rsync code \(rc)); partial copy kept for resume")
        warn("\(job): backup stopped; it will resume next time")
        recordResult(job, "stopped", mode, secs, "", "", "stopped", "stopped after \(took); it will resume next time")
        releaseLocks()
        return 1
    default:
        if diskFull([stl, rerr]) {
            let hint = "set min_free_gb so older snapshots are deleted first, keep fewer snapshots, or exclude what changes most (diskdiary changes \(job))"
            let still = madeRoom ? " even after deleting the snapshots outside the retention policy" : ""
            jobLog(job, "FAILED: the backup disk is full after \(took)\(still); \(hint)")
            warn("\(job): backup failed: the backup disk is full; \(hint)")
            notify("DiskDiary: \(job)", "Backup FAILED: the backup disk is full. Set a free-space limit or keep fewer snapshots.")
            recordResult(job, "failed", mode, secs, "", "", "disk_full", "the backup disk is full; \(hint)")
            releaseLocks()
            return 1
        }
        jobLog(job, "FAILED: rsync exit code \(rc) after \(took); partial copy kept for resume")
        warn("\(job): backup failed (rsync exit code \(rc)); it will resume next time")
        notify("DiskDiary: \(job)", "Backup FAILED (rsync code \(rc)). See the log in \(logDir()).")
        recordResult(job, "failed", mode, secs, "", "", "rsync_error", "rsync exit code \(rc); see the log")
        releaseLocks()
        return 1
    }

    // Shrink guard: a source that is mounted but nearly empty (a failing
    // disk, another volume with the same name) must not become `latest` and
    // the base of the next backup. Kept as a partial copy until the user
    // agrees.
    var nfiles = -1, newbytes = -1
    if let c = cloned {
        nfiles = c.files; newbytes = c.newBytes
    } else {
        let st = statsFromLog(stl)
        let parts = st.components(separatedBy: " ")
        if parts.count == 2, parts[0].isDigits, parts[1].isDigits, let a = Int(parts[0]), let b = Int(parts[1]) {
            nfiles = a; newbytes = b
        }
        if !rlog { removeFile(stl) }
    }
    let maxs = Int(jcfg(job, "max_shrink", "50")) ?? 0
    if nfiles >= 0 && maxs > 0 && !ACCEPT_SHRINK && !latest.isEmpty, let c = snapshotCounts(dest, latest),
       c[2] == settings, let prevn = Int(c[0]), prevn >= 100, nfiles * 100 < prevn * (100 - maxs) {
        let why = "the source has \(nfiles) files, \(100 - nfiles * 100 / prevn)% fewer than the last snapshot (\(prevn))"
        jobLog(job, "FAILED: \(why); not saved as a snapshot (partial copy kept). If that is expected: diskdiary run --accept-shrink \(job)")
        warn("\(job): backup not saved: \(why). If that is expected, run: diskdiary run --accept-shrink \(job)")
        let seen = logDir() + "/.shrink-\(job)"
        if fileValue(seen) != latest {
            writeText(seen, latest + "\n")
            notify("DiskDiary: \(job)", "Backup not saved: \(why). Check the source disk.")
        }
        recordResult(job, "failed", mode, secs, "", "", "shrink", why)
        releaseLocks()
        return 1
    }

    // Named after the time the backup started: the moment it shows.
    var te = t0
    var ts = strftime("%Y-%m-%d_%H%M%S", te)
    while existsOrLink("\(dest)/\(ts)") { te += 1; ts = strftime("%Y-%m-%d_%H%M%S", te) }
    // What becomes the snapshot must be the folder rsync filled, not a link
    // put there since (the same narrow race as above remains).
    if !inprogressStillPlain(job, tmp) {
        warn("\(job): cannot finalise snapshot: \(INPROGRESS) is no longer a folder")
        recordResult(job, "failed", mode, secs, "", "", "write_error", "cannot finalise the snapshot: \(INPROGRESS) is no longer a folder")
        releaseLocks(); return 1
    }
    if rename(tmp, "\(dest)/\(ts)") != 0 && runCommand(["mv", "--", tmp, "\(dest)/\(ts)"]) != 0 {
        warn("\(job): cannot finalise snapshot")
        recordResult(job, "failed", mode, secs, "", "", "write_error", "cannot finalise the snapshot")
        releaseLocks(); return 1
    }
    runCommand(["touch", "--", "\(dest)/\(ts)"])
    // ln -sfn would put the link inside a real folder called latest.
    if existsOrLink("\(dest)/latest") && !isSymlink("\(dest)/latest") {
        warn("\(job): \(dest)/latest is not a link; it was not updated")
        jobLog(job, "warning: \(dest)/latest is not a link; it was not updated")
    } else {
        runCommand(["ln", "-sfn", "--", ts, "\(dest)/latest"])
    }
    if nfiles >= 0 { saveCounts(dest, ts, nfiles, newbytes, settings, clone: cloned != nil) }
    removeFile(logDir() + "/.shrink-\(job)")

    saveJobSettings(job)
    jobLog(job, "snapshot \(ts) \(statusMsg) in \(took)\(cloned != nil ? " (cloned)" : iphoneDirect ? " (copied with rsync)" : "")")
    info("\(job): snapshot \(ts) \(statusMsg) in \(took)")
    // Finder mode, delete_source: Finder's copy goes once the snapshot holds it.
    var kept = "", deleted = ""
    if iphoneFinder && jcfg(job, "delete_source", "no") == "yes" {
        if rc != 0 {
            kept = "the snapshot has warnings"
        } else if iphoneDeleteSource(job, "\(dest)/\(ts)", src, t0) {
            deleted = "; Finder's copy deleted from this Mac"
        } else {
            kept = REASON
        }
        if !kept.isEmpty {
            jobLog(job, "Finder's copy was kept on this Mac: \(kept)")
            warn("\(job): Finder's copy was kept on this Mac: \(kept)")
        }
    }
    let nb = newbytes == -1 ? "" : String(newbytes)
    if rc == 0 && kept.isEmpty {
        recordResult(job, "ok", mode, secs, ts, nb, "", "snapshot \(ts) in \(took)\(deleted)")
    } else if rc == 0 {
        recordResult(job, "warnings", mode, secs, ts, nb, "source_kept", "snapshot \(ts) saved, but Finder's copy was kept on this Mac: \(kept)")
    } else {
        recordResult(job, "warnings", mode, secs, ts, nb, "partial", "some files were not copied (rsync code \(rc)); see the log")
    }
    pruneJob(job, dry: false)
    releaseLocks()
    if rc == 0 && !deleted.isEmpty {
        notify("DiskDiary: \(job)", "Backup completed (\(ts), \(took)). Finder's copy of the iPhone backup was deleted from this Mac: the only copy is now on the backup disk.")
    } else if rc == 0 && !kept.isEmpty {
        notify("DiskDiary: \(job)", "Backup completed (\(ts)), but Finder's copy was kept on this Mac: \(kept).")
    } else if rc == 0 {
        notify("DiskDiary: \(job)", "Backup completed (\(ts), \(took)).")
    } else {
        notify("DiskDiary: \(job)", "Backup completed with warnings (\(ts)). See the log.")
    }
    return 0
}

/// How many entries rsync's file list of DIR/ holds: everything under it,
/// plus DIR itself. 0 when it can't be read.
func countEntries(_ dir: String) -> Int {
    guard let e = FileManager.default.enumerator(atPath: dir) else { return 0 }
    var n = 1
    while e.nextObject() != nil { n += 1 }
    return n
}

/// Runs rsync as the script ran it in the background (`&` then `wait`):
/// it ignores SIGINT and SIGQUIT, and a signal to this process stops it.
func runRsync(_ args: [String], stdout: Output, stderr: Output) -> Int32 {
    guard let pid = spawn([RSYNC] + args, stdout: stdout, stderr: stderr, background: true) else { return 127 }
    RSYNC_PID = pid
    let rc = waitChild(pid)
    RSYNC_PID = 0
    return rc
}

// ---------------------------------------------------------------- eject

/// The mount point of PATH's volume when it can be ejected (under /Volumes).
func ejectableMount(_ path: String) -> String? {
    guard onMountedVolume(path), let mp = volInfo(path, "MountPoint"), mp.hasPrefix("/Volumes/"), mp.count > 9 else { return nil }
    return mp
}

/// Ejects the backup disks of the jobs that just backed up. A disk is left
/// alone if one of its jobs failed in this run, or if another job is still
/// backing up to or from it, or checking it.
func ejectDisks(_ done: [(job: String, rc: Int32)]) -> Int32 {
    var okMp = ZshAssoc()
    var failed: Int32 = 0
    for (j, rc) in done {
        guard let mp = ejectableMount(jcfg(j, "dest")) else {
            if rc == 0 { warn("\(j): the backup disk can't be ejected (it is not an external disk)") }
            continue
        }
        if rc != 0 { okMp[mp] = "0" } else if okMp[mp] == nil { okMp[mp] = "1" }
    }
    for mp in okMp.keys {
        if okMp[mp] == "0" { warn("not ejecting \(mp): a backup to it did not finish"); failed = 1; continue }
        var holder = ""
        for k in JOBS {
            let kd = jcfg(k, "dest")
            guard let kpid = lockPid(kd) ?? lockPid(kd, VERIFY_LOCK) else { continue }
            if kpid == String(PID) { continue }
            for kmp in [ejectableMount(kd) ?? "", ejectableMount(jcfg(k, "source")) ?? ""] where kmp == mp { holder = k }
            if !holder.isEmpty { break }
        }
        if !holder.isEmpty { warn("not ejecting \(mp): \(holder) is still using it"); failed = 1; continue }
        let r = captureOutput(["diskutil", "eject", mp])
        if r.status == 0 {
            info("ejected \(mp)")
        } else {
            let last = r.text.components(separatedBy: "\n").last ?? ""
            warn("could not eject \(mp): \(last.isEmpty ? "diskutil failed" : last)"); failed = 1
        }
    }
    return failed
}

/// $(CMD 2>&1) and its status.
func captureOutput(_ argv: [String]) -> (status: Int32, text: String) {
    let r = capturePipeline([stage(argv, stderr: .toStdout)])
    return (r.status, String(decoding: r.out, as: UTF8.self).chompingNewlines)
}

// ---------------------------------------------------------------- run

/// run [JOB...]: the backups of the jobs named (all when none). Its status
/// is 1 when one of them failed.
func cmdRun(_ mode: String, _ names: [String]) -> Int32 {
    var failed: Int32 = 0
    if mode == "auto" && pausedUntil() != nil { return 0 }
    let sel = selectJobs(names)
    var done: [(job: String, rc: Int32)] = []
    for j in sel {
        if mode == "auto" && jcfg(j, "auto", "yes") != "yes" { continue }
        let rc = runJob(j, mode)
        if rc != 0 { failed = 1 }
        if !isPhotos(j) { done.append((j, rc)) }
    }
    if EJECT && !done.isEmpty && ejectDisks(done) != 0 { failed = 1 }
    // The monthly sample check, after the backups. Its problems are reported
    // by notification and in status, not as a failed run.
    if mode == "auto" {
        for j in sel where !isPhotos(j) && jcfg(j, "auto", "yes") == "yes" && verifyDue(j) {
            _ = runVerify(j, "sample:5", "source")
        }
    }
    return failed
}
