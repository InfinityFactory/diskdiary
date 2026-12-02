import Darwin
import DiskdiaryCore
import Foundation

// A check reads files to prove the backup can be restored. Against the
// source (rsync -c compares checksums) each difference is sorted into:
//   changed     size or date differ, or the file is gone: normal
//   corrupted   same size and date, different content
//   unreadable  a read error, on the source or on the backup disk
// With --snapshot-only every file of the snapshot is read, without the
// source. The work is split into chunks; the state in $dest/$VERIFY_STATE
// lets a stopped check resume. The result goes to $dest/$VERIFIED.

/// The counters of a check: files, bytes, changed, corrupted, unreadable.
private struct VerifyCounts {
    var files = 0, bytes = 0, changed = 0, corrupted = 0, unreadable = 0
}

/// The lines of a file that end with a newline, as zsh's `while read` sees them.
private func fileLines(_ p: String) -> [String] {
    guard let d = readData(p) else { return [] }
    var lines = String(decoding: d, as: UTF8.self).components(separatedBy: "\n")
    lines.removeLast()
    return lines
}

/// ${s##*: }: what follows the last ": ".
private func afterLastColon(_ s: String) -> String {
    guard let r = s.range(of: ": ", options: .backwards) else { return s }
    return String(s[r.upperBound...])
}

/// "N B" of awk '{ n++; b += $1 } END { printf "%d %.0f", n, b }' FILE.
private func countAndBytes(_ file: String) -> (Int, Int) {
    let (_, out) = capture(["awk", "{ n++; b += $1 } END { printf \"%d %.0f\", n, b }", file])
    let w = out.split(separator: " ")
    return (w.count > 0 ? Int(w[0]) ?? 0 : 0, w.count > 1 ? Int(w[1]) ?? 0 : 0)
}

/// KIND PATH DETAIL, one problem, to the state's problem list.
private func verifyProblem(_ vstate: String, _ kind: String, _ path: String, _ detail: String) {
    appendText("\(vstate)/problems", "\(kind)\t\(path)\t\(detail)\n")
}

/// One chunk against the source. False when rsync failed.
private func verifyChunkSource(_ cf: String, _ src: String, _ snap: String, _ vflags: String,
                               _ vstate: String, _ c: inout VerifyCounts) -> Bool {
    guard let list = tempFile("diskdiary-vlist"), let out = tempFile("diskdiary-vout"),
          let errf = tempFile("diskdiary-verr") else { return false }
    runCommand(["cut", "-d", " ", "-f2-", "--", cf], stdout: .file(list, append: false))
    var rc: Int32 = 127
    if let pid = spawn([RSYNC, vflags, "-i", "--no-human-readable", "--files-from=\(list)", "--out-format=%i|%n",
                        "--", "\(src)/", "\(snap)/"],
                       stdout: .file(out, append: false), stderr: .file(errf, append: false), background: true) {
        RSYNC_PID = pid
        rc = waitChild(pid)
    }
    RSYNC_PID = 0
    guard rc == 0 || rc == 23 || rc == 24 else {
        for f in [list, out, errf] { removeFile(f) }
        return false
    }
    for line in fileLines(out) {
        let flags = line.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? line
        let p = line.firstIndex(of: "|").map { String(line[line.index(after: $0)...]) } ?? line
        guard flags.hasPrefix(">f") else { continue }
        let fc = Array(flags)
        if (fc.count > 3 && fc[3] == "s") || (fc.count > 4 && fc[4] == "t") {
            c.changed += 1
            continue
        }
        // Same size and date, different checksum: read both to tell a damaged
        // copy from a file that cannot be read (rsync reports both alike).
        var side = "", err = ""
        let rs = capture(["cat", "--", "\(snap)/\(p)"], stdout: .null, stderr: .pipe)
        err = rs.out.chompingNewlines
        if rs.status != 0 { side = "backup disk" }
        if runCommand(["cat", "--", "\(src)/\(p)"], stdout: .null, stderr: .null) != 0 {
            if side.isEmpty { err = capture(["cat", "--", "\(src)/\(p)"], stdout: .null, stderr: .pipe).out.chompingNewlines }
            side = (side.isEmpty ? "" : "\(side) and ") + "source"
        }
        if !side.isEmpty {
            c.unreadable += 1
            verifyProblem(vstate, "unreadable", p, "cannot read it on the \(side): \(afterLastColon(err))")
        } else if runCommand(["cmp", "-s", "--", "\(src)/\(p)", "\(snap)/\(p)"]) != 0 {
            c.corrupted += 1
            verifyProblem(vstate, "corrupted", p, "same size and date as the source, different content")
        }
    }
    for line in fileLines(errf) {
        guard let q1 = line.firstIndex(of: "\""), line[line.index(after: q1)...].contains("\"") else { continue }
        let after = line[line.index(after: q1)...]
        let p = String(after[..<after.firstIndex(of: "\"")!])
        if let r = line.range(of: "link_stat"), line[r.upperBound...].contains("No such file or directory") {
            c.changed += 1                       // deleted from the source since
        } else if p.hasPrefix("\(src)/") {
            c.unreadable += 1
            verifyProblem(vstate, "unreadable", String(p.dropFirst(src.count + 1)), "cannot read it on the source: \(afterLastColon(line))")
        } else if p.hasPrefix("\(snap)/") {
            c.unreadable += 1
            verifyProblem(vstate, "unreadable", String(p.dropFirst(snap.count + 1)), "cannot read it on the backup disk: \(afterLastColon(line))")
        }
    }
    for f in [list, out, errf] { removeFile(f) }
    return true
}

/// One chunk of the snapshot alone: read every file.
private func verifyChunkSnapshot(_ cf: String, _ snap: String, _ vstate: String, _ c: inout VerifyCounts) {
    guard let errf = tempFile("diskdiary-verr") else { return }
    // cut -d' ' -f2- CF | tr '\n' '\0' | (cd SNAP && xargs -0 cat -- > /dev/null) 2> ERRF &
    var p1: [Int32] = [-1, -1], p2: [Int32] = [-1, -1]
    var pids: [pid_t] = []
    if pipe(&p1) == 0 && pipe(&p2) == 0 {
        if let a = spawn(["cut", "-d", " ", "-f2-", "--", cf], stdout: .fd(p1[1]), background: true) { pids.append(a) }
        close(p1[1])
        if let b = spawn(["tr", "\\n", "\\0"], stdin: .fd(p1[0]), stdout: .fd(p2[1]), background: true) { pids.append(b) }
        close(p1[0]); close(p2[1])
        if let x = spawn(["xargs", "-0", "/bin/cat", "--"], stdin: .fd(p2[0]), stdout: .null,
                         stderr: .file(errf, append: false), cwd: snap, background: true) {
            RSYNC_PID = x
            waitChild(x)
        }
        close(p2[0])
        RSYNC_PID = 0
        for p in pids { waitChild(p) }
    }
    for var line in fileLines(errf) {
        guard line.hasPrefix("cat: "), line.dropFirst(5).contains(": ") else { continue }
        line = String(line.dropFirst(5))
        let p = String(line[..<line.range(of: ": ", options: .backwards)!.lowerBound])
        c.unreadable += 1
        verifyProblem(vstate, "unreadable", p, "cannot read it on the backup disk: \(afterLastColon(line))")
    }
    removeFile(errf)
}

/// True when a "SIZE PATH" line names a file inside the snapshot: PATH is
/// relative, has no . or .. part and no control characters.
private func safeListLine(_ line: Substring) -> Bool {
    guard let sp = line.firstIndex(of: " ") else { return false }
    let size = line[..<sp], path = line[line.index(after: sp)...]
    guard !size.isEmpty, size.allSatisfy({ $0.isASCII && $0.isNumber }), !path.isEmpty, !path.hasPrefix("/") else { return false }
    if path.unicodeScalars.contains(where: { $0.value < 0x20 || ($0.value >= 0x7f && $0.value < 0xa0) }) { return false }
    return !path.split(separator: "/", omittingEmptySubsequences: false).contains { $0 == ".." || $0 == "." || $0.isEmpty }
}

/// True when a saved check state can be resumed. It is on the backup disk,
/// where someone else may have written it: every name its lists give to
/// cat and rsync must stay inside the snapshot. Checking the lists
/// themselves also catches a state this Mac made and someone changed later.
private func verifyStateSafe(_ vstate: String) -> Bool {
    guard let names = listDir("\(vstate)/chunks"), (readText("\(vstate)/chunks/count") ?? "").chompingNewlines.isDigits else { return false }
    var files = ["\(vstate)/list"]
    for n in names where n != "count" {
        guard n.count == 6, n.isDigits else { return false }
        files.append("\(vstate)/chunks/\(n)")
    }
    for f in files {
        guard let d = readData(f) else { return false }
        let text = String(decoding: d, as: UTF8.self)
        guard text.isEmpty || text.hasSuffix("\n") else { return false }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).dropLast() where !safeListLine(line) { return false }
    }
    return true
}

/// IFS=$'\t' read -r kind p detail: tab is IFS white space, so runs of
/// tabs separate and tabs at either end are dropped.
private func splitProblem(_ line: String) -> (String, String, String) {
    func trimTabs<S: StringProtocol>(_ s: S) -> Substring {
        var t = Substring(s)
        while t.first == "\t" { t = t.dropFirst() }
        return t
    }
    var rest = trimTabs(line)
    let kind = rest.firstIndex(of: "\t").map { rest[..<$0] } ?? rest
    rest = rest.firstIndex(of: "\t").map { trimTabs(rest[$0...]) } ?? ""
    let p = rest.firstIndex(of: "\t").map { rest[..<$0] } ?? rest
    rest = rest.firstIndex(of: "\t").map { trimTabs(rest[$0...]) } ?? ""
    while rest.last == "\t" { rest = rest.dropLast() }
    return (String(kind), String(p), String(rest))
}

/// run_verify JOB DEPTH(full|sample:N) MODE(source|snapshot) [SNAPSHOT]:
/// 0 no problems, 1 problems found, 2 the check could not run.
func runVerify(_ job: String, _ depth: String, _ mode: String, _ snapshot: String = "") -> Int32 {
    var vmode = mode, snapname = snapshot
    let src = jcfg(job, "source"), dest = jcfg(job, "dest")
    guard onMountedVolume(dest) && isFile("\(dest)/\(MARKER)") else { warn("\(job): backup disk not available (\(dest))"); return 2 }
    guard markerMatches(dest, job) else { warn("\(job): \(dest) is not this job's backup"); return 2 }
    let snaps = snapshots(dest)
    guard !snaps.isEmpty else { warn("\(job): no snapshots to check yet"); return 2 }
    // A real folder, never a link: a "snapshot" linked to a folder elsewhere
    // would be read and listed into the check's state on the disk.
    if snapname.isEmpty || snapname == "latest" {
        snapname = readLink("\(dest)/latest") ?? ""
        if !isSnapshotName(snapname) || !isPlainDir("\(dest)/\(snapname)") { snapname = snaps.last! }
    }
    guard isSnapshotName(snapname) && isPlainDir("\(dest)/\(snapname)") else { warn("\(job): no snapshot \(snapname)"); return 2 }
    let snap = "\(dest)/\(snapname)"
    var vflags = "-rltcn"
    if vmode == "source" && isIphone(job) {
        // An iPhone backup changes as a whole, and its snapshots keep no file
        // dates: compare with the source only while it is still the backup in
        // this snapshot (the same Status.plist).
        vflags = "-rlcn"
        if isFile("\(src)/Status.plist") && runCommand(["cmp", "-s", "--", "\(src)/Status.plist", "\(snap)/Status.plist"]) == 0 {
            orDie { try findRsync() }
        } else {
            vmode = "snapshot"
            info("\(job): the source is no longer the backup in \(snapname); reading the snapshot alone")
        }
    } else if vmode == "source" {
        guard jobReady(job) == 0 else { warn("\(job): \(REASON)"); return 2 }
        orDie { try findRsync() }
    }
    if !acquireLock(dest, VERIFY_LOCK) {
        info("\(job): a check is already running")
        return 0
    }
    VERIFY_JOB = job
    let vstate = "\(dest)/\(VERIFY_STATE)"
    let params = "\(snapname) \(depth) \(vmode)"

    // The state is on the backup disk: links in it (to files elsewhere)
    // are never followed. Such a state is thrown away.
    if existsOrLink(vstate) && !isPlainTree(vstate) {
        jobLog(job, "check: the saved state was not plain files; starting over")
        removeTree(vstate)
    }
    // Resume a stopped check with the same settings; otherwise start over.
    var c = VerifyCounts(), next = 1, resumed = false
    var resumable = isFile("\(vstate)/params") && (readText("\(vstate)/params") ?? "").chompingNewlines == params && isFile("\(vstate)/acc")
    if resumable && !verifyStateSafe(vstate) {
        jobLog(job, "check: the saved state names files outside the snapshot; starting over")
        resumable = false
    }
    if resumable {
        let acc = (readText("\(vstate)/acc") ?? "").split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).map { Int($0) ?? 0 }
        func at(_ i: Int) -> Int { i < acc.count ? acc[i] : 0 }
        next = max(1, at(0))
        c = VerifyCounts(files: at(1), bytes: at(2), changed: at(3), corrupted: at(4), unreadable: at(5))
        resumed = true
    } else {
        removeTree(vstate)
        guard makeDirs("\(vstate)/chunks") else {
            warn("\(job): cannot write \(vstate)"); releaseLocks(); VERIFY_JOB = ""; return 2
        }
        _ = writeText("\(vstate)/params", params + "\n")
        _ = writeText("\(vstate)/started", "\(now())\n")
        _ = writeText("\(vstate)/problems", "")
        // "SIZE PATH" of every file (names with a newline are left out).
        pipeline([stage(["find", ".", "-type", "f", "-print0"]),
                  stage(["xargs", "-0", "/usr/bin/stat", "-f", "%z %N"], stderr: .null),
                  stage(["sed", "s|^\\([0-9]*\\) \\./|\\1 |"])],
                 stdout: .file("\(vstate)/all", append: false), cwd: snap)
        if depth.hasPrefix("sample:") {
            let nall = (readData("\(vstate)/all") ?? Data()).reduce(0) { $1 == 10 ? $0 + 1 : $0 }
            let pct = Int(depth.dropFirst(7)) ?? 0
            var k = (nall * pct + 99) / 100
            if k < 1 && nall > 0 { k = 1 }
            pipeline([stage(["sort", "-R", "--", "\(vstate)/all"]), stage(["head", "-n", String(k)]),
                      stage(["sort", "-t", " ", "-k2"], env: ["LC_ALL": "C"])],
                     stdout: .file("\(vstate)/list", append: false))
        } else {
            _ = movePath("\(vstate)/all", "\(vstate)/list")
        }
        removeFile("\(vstate)/all")
        // Chunks of at most 500 files or 1 GB, so a stop loses little and
        // progress moves. (DISKDIARY_VERIFY_CHUNK: files per chunk, in test builds.)
        runCommand(["awk", "-v", "d=\(vstate)/chunks", "-v", "max=\(TestHooks.env("DISKDIARY_VERIFY_CHUNK") ?? "500")", """

                  { if (!c || n >= max || b >= 1e9) { if (c) close(f); c++; f = sprintf("%s/%06d", d, c); n = 0; b = 0 }
                    print > f; n++; b += $1 }
                  END { print c + 0 > (d "/count") }
            """, "\(vstate)/list"])
    }
    let nchunks = Int((readText("\(vstate)/chunks/count") ?? "").chompingNewlines) ?? 0
    let (totalFiles, totalBytes) = countAndBytes("\(vstate)/list")
    let what = verifyDepthText(depth, vmode)
    if resumed {
        info("\(job): resuming the check (\(what)) of \(snapname) at \(c.files) of \(totalFiles) files")
        jobLog(job, "check resumed (\(what)) of \(snapname)")
    } else {
        info("\(job): checking \(snapname) (\(what)): \(totalFiles) files, \(humanSize(totalBytes))")
        jobLog(job, "check started (\(what)) of \(snapname): \(totalFiles) files")
    }
    let doneBefore = c.bytes, t0 = now()
    if PROGRESS { out("diskdiary-total: \(totalBytes) \(totalBytes - c.bytes)") }
    var i = next
    while i <= nchunks {
        let cf = "\(vstate)/chunks/" + String(format: "%06d", i)
        if vmode == "source" {
            if !verifyChunkSource(cf, src, snap, vflags, vstate, &c) {
                warn("\(job): the check stopped: rsync failed (the disk may have been disconnected); it resumes next time")
                jobLog(job, "check failed: rsync error; it resumes next time")
                releaseLocks(); VERIFY_JOB = ""
                return 2
            }
        } else {
            verifyChunkSnapshot(cf, snap, vstate, &c)
        }
        let (n, b) = countAndBytes(cf)
        c.files += n; c.bytes += b
        _ = writeText("\(vstate)/acc", "\(i + 1) \(c.files) \(c.bytes) \(c.changed) \(c.corrupted) \(c.unreadable)\n")
        if PROGRESS {
            let el = max(now() - t0, 1), runb = c.bytes - doneBefore, left = totalBytes - c.bytes
            let rate = runb / el
            let eta = rate > 0 ? left / rate : 0
            let pct = totalBytes - doneBefore > 0 ? runb * 100 / (totalBytes - doneBefore) : 100
            var r = String(format: "%.2fMB", Double(rate) / 1e6)
            if r.count < 10 { r = String(repeating: " ", count: 10 - r.count) + r }
            out(String(format: "%15ld %3ld%% ", runb, pct) + r
                + String(format: "/s %ld:%02ld:%02ld (xfr#%ld, to-chk=%ld/%ld)",
                         eta / 3600, eta / 60 % 60, eta % 60, c.files, totalFiles - c.files, totalFiles))
        }
        i += 1
    }

    // Finished: keep the result, drop the state.
    let problems = fileLines("\(vstate)/problems")
    var result = """
        epoch=\(now())
        snapshot=\(snapname)
        depth=\(depth)
        mode=\(vmode)
        files=\(c.files)
        bytes=\(c.bytes)
        changed=\(c.changed)
        corrupted=\(c.corrupted)
        unreadable=\(c.unreadable)

        """
    for p in problems.prefix(500) { result += "problem=\(p)\n" }
    let tmp = "\(dest)/\(VERIFIED).tmp"
    if writeText(tmp, result) { _ = movePath(tmp, "\(dest)/\(VERIFIED)") }
    let bad = c.corrupted + c.unreadable
    var summary = "checked \(c.files) files (\(humanSize(c.bytes))) of \(snapname) (\(what))"
    summary += bad > 0 ? ": \(c.corrupted) corrupted, \(c.unreadable) unreadable" : ": no problems"
    if c.changed > 0 { summary += ", \(c.changed) changed since the backup" }
    info("\(job): \(summary)")
    jobLog(job, "check: \(summary)")
    for line in problems.prefix(50) {
        let (kind, p, detail) = splitProblem(line)
        info(printable("  \(kind): \(p) (\(detail))"))
        jobLog(job, "  \(kind): \(p) (\(detail))")
    }
    if bad > 0 { notify("DiskDiary: \(job)", "The check found \(bad) damaged or unreadable file(s). See the log.") }
    removeTree(vstate)
    releaseLocks(); VERIFY_JOB = ""
    return bad == 0 ? 0 : 1
}

/// "<1-100>(|%)": 1 to 100, with an optional %; the number as given.
private func samplePercent(_ a: String) -> String? {
    let n = a.hasSuffix("%") ? String(a.dropLast()) : a
    guard n.isDigits, let v = Int(n), v >= 1 && v <= 100 else { return nil }
    return n
}

/// verify [--sample N% | --full] [--snapshot-only] [--progress] JOB [SNAPSHOT]
func cmdVerify(_ args: [String]) -> Int32 {
    var depth = "sample:5", vmode = "source", pos: [String] = []
    var rest = args[...]
    while let a = rest.first {
        switch a {
        case "--full": depth = "full"; rest = rest.dropFirst()
        case "--sample":
            guard let n = samplePercent(rest.dropFirst().first ?? "") else { die("--sample needs a percentage, e.g. --sample 5%") }
            depth = "sample:\(n)"; rest = rest.dropFirst(2)
        case _ where a.hasPrefix("--sample="):
            guard let n = samplePercent(String(a.dropFirst(9))) else { die("--sample needs a percentage, e.g. --sample=5%") }
            depth = "sample:\(n)"; rest = rest.dropFirst()
        case "--snapshot-only": vmode = "snapshot"; rest = rest.dropFirst()
        case "--progress": PROGRESS = true; rest = rest.dropFirst()
        case "--": pos += rest.dropFirst(); rest = []
        case _ where a.hasPrefix("-"): die("verify: unknown option \(a)")
        default: pos.append(a); rest = rest.dropFirst()
        }
    }
    guard pos.count >= 1 && pos.count <= 2 else {
        die("usage: diskdiary verify [--sample N% | --full] [--snapshot-only] [--progress] JOB [SNAPSHOT]")
    }
    let job = pos[0], snapname = pos.count > 1 ? pos[1] : ""
    _ = selectBackupJobs([job])
    // An older snapshot is not compared with today's source: read it alone.
    if !snapname.isEmpty && snapname != "latest" { vmode = "snapshot" }
    let rc = runVerify(job, depth, vmode, snapname)
    return rc == 2 ? 1 : rc
}
