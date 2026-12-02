import CryptoKit
import Darwin
import Foundation

// What the backups hold: history, changes, diff and versions.

/// zsh's <1->: digits with a value of at least 1.
func isPositiveNumber(_ s: String?) -> Bool {
    guard let s = s, s.isDigits, let n = Int(s) else { return false }
    return n >= 1
}

/// The one job a command works on: the one named, or the only one.
func onlyJob(_ cmd: String) -> String {
    guard JOBS.count == 1 else { die("\(cmd): which job? (known: \(JOBS.isEmpty ? "none" : JOBS.joined(separator: " ")))") }
    return JOBS[0]
}

/// The job's destination, which must be connected and set up for this job:
/// its marker must name the job, as for a backup, so a dest that points at
/// another job's backup is never read or restored from.
func availableDest(_ job: String) -> String {
    let dest = jcfg(job, "dest")
    if !isFile("\(dest)/\(MARKER)") { die("\(job): destination not available (\(dest))") }
    switch markerState(dest, job) {
    case .matches: return dest
    case .blocked: die("\(job): macOS blocked access to \(dest): \(NO_ACCESS_DEST)")
    case .other: die("\(job): \(dest) is not this job's backup")
    }
}

// ---------------------------------------------------------------- history

/// The last runs of a job from JOB.history, newest first.
func cmdHistory(_ argv: [String]) -> Int32 {
    var job = "", json = false, count = 20
    var args = argv[...]
    while let a = args.first {
        if a == "--json" { json = true; args = args.dropFirst(); continue }
        if a == "-n" {
            let v = args.dropFirst().first
            guard isPositiveNumber(v) else { die("history: -n needs a number") }
            count = Int(v!)!; args = args.dropFirst(2); continue
        }
        if a.hasPrefix("-n") && isPositiveNumber(String(a.dropFirst(2))) {
            count = Int(a.dropFirst(2))!; args = args.dropFirst(); continue
        }
        if a.hasPrefix("-") { die("history: unknown option \(a)") }
        if !job.isEmpty { die("usage: diskdiary history [--json] [-n COUNT] JOB") }
        job = a; args = args.dropFirst()
    }
    if job.isEmpty { die("usage: diskdiary history [--json] [-n COUNT] JOB") }
    _ = selectJobs([job])
    let f = logDir() + "/\(job).history"
    var lines: [String] = []
    if isReadable(f) {
        // "${(@f)$(tail -n COUNT -- FILE)}": at least one, maybe empty, line.
        var all = (readText(f) ?? "").components(separatedBy: "\n")
        if all.last == "" { all.removeLast() }
        let text = all.suffix(count).joined(separator: "\n").chompingNewlines
        lines = text.components(separatedBy: "\n")
    }
    lines.reverse()
    if json {
        var items: [String] = []
        for line in lines {
            let r = line.components(separatedBy: "\t")
            // A damaged line (no time) is left out rather than breaking the JSON.
            guard r.count >= 8, Int(r[0]) != nil else { continue }
            let bytes = r[5].isDigits ? jsonInt(r[5], or: "null") : "null"
            items.append("{\"epoch\":\(jsonInt(r[0])),\"result\":\(jsonStr(r[1])),\"mode\":\(jsonStr(r[2])),\"seconds\":\(jsonInt(r[3])),\"snapshot\":\(jsonStr(r[4])),\"bytes\":\(bytes),\"code\":\(jsonStr(r[6])),\"message\":\(jsonStr(r[7]))}")
        }
        out("{\"job\":\(jsonStr(job)),\"runs\":[\(items.joined(separator: ","))]}")
        return 0
    }
    if lines.isEmpty { info("\(job): no runs recorded yet"); return 0 }
    for line in lines {
        let r = line.components(separatedBy: "\t")
        guard r.count >= 8 else { continue }
        let what = "\(padRight(r[1], 8)) \(padRight(r[2], 6))"
        var more = ""
        if r[1] != "skipped" { more += "  \(humanDuration(Int(r[3]) ?? 0))" }
        if !r[4].isEmpty { more += "  \(r[4])" }
        if isPositiveNumber(r[5]) { more += "  \(humanSize(Int(r[5])!)) new" }
        if !r[7].isEmpty { more += "  \(r[7])" }
        out(printable("\(strftime("%Y-%m-%d %H:%M", Int(r[0]) ?? 0))  \(what)\(more)"))
    }
    return 0
}

/// zsh's ${(r:N:)s}: padded with spaces, or cut, to N characters.
func padRight(_ s: String, _ n: Int) -> String {
    s.count >= n ? String(s.prefix(n)) : s + String(repeating: " ", count: n - s.count)
}

// ---------------------------------------------------------------- changes

/// Which folders took the new data of the last backups.
func cmdChanges(_ argv: [String]) -> Int32 {
    var job = "", json = false, count = 5
    var args = argv[...]
    while let a = args.first {
        switch a {
        case "--json": json = true; args = args.dropFirst()
        case "-n", "--count":
            let v = args.dropFirst().first
            guard isPositiveNumber(v) else { die("\(a) needs a number of backups") }
            count = Int(v!)!; args = args.dropFirst(2)
        case _ where a.hasPrefix("-"): die("changes: unknown option \(a)")
        default:
            if !job.isEmpty { die("changes: one job at a time") }
            job = a; args = args.dropFirst()
        }
    }
    if job.isEmpty { job = onlyJob("changes") }
    _ = selectBackupJobs([job])
    let dest = availableDest(job)
    let all = snapshots(dest)
    if all.count < 2 { die("\(job): needs at least two snapshots") }
    let snaps = Array(all.suffix(min(count + 1, all.count)))
    let n = snaps.count - 1
    // du counts every APFS clone in full, as if nothing were shared: for
    // clone snapshots the new data measured when each was made is used, and
    // there is no breakdown by folder.
    if snaps.dropFirst().contains(where: { isCloneSnapshot(dest, $0) }) {
        var bytes = 0
        for s in snaps.dropFirst() {
            guard let c = snapshotCounts(dest, s), let b = Int(c[1]) else {
                die("\(job): the size of the new data is not available (snapshot \(s) has no saved counts)")
            }
            bytes += b
        }
        let kb = bytes / 1024
        let note = "Sizes by folder are not available: the snapshots are APFS clones of the working copy."
        if json {
            out("{\"job\":\(jsonStr(job)),\"backups\":\(n),\"total_kb\":\(kb),\"items\":[],\"note\":\(jsonStr(note))}")
        } else {
            out("\(job): \(humanKB(kb)) of new data in the last \(n) backup(s), about \(humanKB(kb / n)) each")
            out("  " + note)
        }
        return 0
    }
    let paths = snaps.map { "\(dest)/\($0)" }
    return textPipeline(json, [
        stage(["du", "-k", "--"] + paths, stderr: .null),
        stage(["awk", "-F\t", "-v", "dest=\(dest)/", "-v", "first=\(snaps[0])", "-v", "n=\(n)",
               "-v", "json=\(json ? 1 : 0)", "-v", "job=\(job)", AWK_CHANGES]),
    ])
}

/// pipeline for a command's output: JSON as it comes; text with the
/// control characters in names from the disk made harmless (printable).
func textPipeline(_ json: Bool, _ cmds: [(argv: [String], env: [String: String?], stderr: Output)]) -> Int32 {
    if json { return pipeline(cmds) }
    let r = capturePipeline(cmds)
    outRaw(printable(String(decoding: r.out, as: UTF8.self), lines: true))
    return r.status
}

// ---------------------------------------------------------------- diff

/// What changed between two snapshots: files added, changed and deleted.
/// With one snapshot: what that backup changed since the one before it.
func cmdDiff(_ argv: [String]) -> Int32 {
    var json = false
    var pos: [String] = []
    for a in argv {
        if a == "--json" { json = true; continue }
        if a.hasPrefix("-") { die("diff: unknown option \(a)") }
        pos.append(a)
    }
    guard (1...3).contains(pos.count) else { die("usage: diskdiary diff [--json] JOB [SNAPSHOT [SNAPSHOT]]") }
    let job = pos[0]
    _ = selectBackupJobs([job])
    let dest = availableDest(job)
    let all = snapshots(dest)
    for s in pos.dropFirst() where s != "latest" {
        if !all.contains(s) { die("\(job): no snapshot \(s)") }
    }
    for i in 1..<pos.count where pos[i] == "latest" { pos[i] = all.last ?? "" }
    var old = "", new = ""
    switch pos.count {
    case 1:
        if all.count < 2 { die("\(job): needs at least two snapshots") }
        old = all[all.count - 2]; new = all[all.count - 1]
    case 2:
        new = pos[1]
        let i = all.lastIndex(of: new).map { $0 + 1 } ?? 0
        if i < 2 { die("\(job): \(new) is the oldest snapshot; nothing to compare it with") }
        old = all[i - 2]
    default:
        old = pos[1]; new = pos[2]
        if new.cLess(old) { swap(&old, &new) }
    }
    orDie { try findRsync() }
    // A dry run that would turn OLD into NEW lists exactly what differs.
    // Unchanged files are hard links with the same size and time: skipped fast.
    return textPipeline(json, [
        stage([RSYNC, "-rlt", "-n", "--delete", "--no-human-readable", "--out-format=%i|%l|%n", "--",
               "\(dest)/\(new)/", "\(dest)/\(old)/"], stderr: .null),
        stage(["awk", "-F|", AWK_DIFF_LIST]),
        stage(["sort", "-t\t", "-k1,1", "-k3"], env: ["LC_ALL": "C"]),
        stage(["awk", "-F\t", "-v", "json=\(json ? 1 : 0)", "-v", "job=\(job)", "-v", "old=\(old)", "-v", "new=\(new)",
               AWK_DIFF_REPORT]),
    ])
}

// ---------------------------------------------------------------- versions

/// PATH as a path inside the job's source ("" for the whole source); nil
/// when it is not in it. PATH can also be in a snapshot, or relative.
func jobRelpath(_ job: String, _ path: String) -> String? {
    let src = resolvedPath(jcfg(job, "source")), dest = resolvedPath(jcfg(job, "dest"))
    var p = path
    if p.hasPrefix("/") {
        p = resolvedPath(dirname(p)) + "/" + basename(p)
        if p.hasSuffix("/.") { p.removeLast(2) }
        let srcBase = src.hasSuffix("/") ? String(src.dropLast()) : src
        if p.hasPrefix(dest + "/") {
            p = String(p.dropFirst(dest.count + 1))
            let snap = p.components(separatedBy: "/")[0]
            guard isSnapshotName(snap) || snap == "latest" else { return nil }
            if let i = p.firstIndex(of: "/") { p = String(p[p.index(after: i)...]) } else { p = "" }
        } else if p == src {
            p = ""
        } else if p.hasPrefix(srcBase + "/") {
            p = String(p.dropFirst(srcBase.count + 1))
        } else {
            return nil
        }
    }
    if p.hasPrefix("./") { p.removeFirst(2) }
    if p.hasSuffix("/") { p.removeLast() }
    if p.hasPrefix("../") || p == ".." || p.contains("/../") || p.hasSuffix("/..") { return nil }
    return p
}

/// "SIGNATURE SIZE MTIME KIND" of a file or folder in a snapshot, as its
/// words. Unchanged files are hard links to the same inode in every
/// snapshot, so the inodes tell versions apart; a folder's signature covers
/// every file inside it.
func pathSignature(_ p: String) -> [String] {
    var st = stat()
    if isDir(p) && !isSymlink(p) {
        let r = capturePipeline([
            stage(["find", ".", "!", "-type", "d", "-print0"], stderr: .null),
            stage(["xargs", "-0", "/usr/bin/stat", "-f", "%i %z %m %N"], stderr: .null),
        ], cwd: p)
        let out = String(decoding: r.out, as: UTF8.self).chompingNewlines
        let digest = Insecure.MD5.hash(data: Data((out + "\n").utf8))
        let sig = digest.map { String(format: "%02x", $0) }.joined()
        var size = 0.0, newest = 0.0
        for line in out.components(separatedBy: "\n") {
            let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            if f.count > 1 { size += awkNumber(f[1]) }
            if f.count > 2, awkNumber(f[2]) > newest { newest = awkNumber(f[2]) }
        }
        let d = lstat(p, &st) == 0 ? Int(st.st_mtimespec.tv_sec) : 0
        return [sig, String(Int(size)), String(newest != 0 ? Int(newest) : d), "folder"]
    }
    guard lstat(p, &st) == 0 else { return ["file"] }
    return [String(st.st_ino), String(st.st_size), String(st.st_mtimespec.tv_sec), "file"]
}

/// A string as awk reads it as a number: its leading number, else 0.
func awkNumber(_ s: String) -> Double {
    var t = Substring(s)
    while let c = t.first, c == " " || c == "\t" { t = t.dropFirst() }
    var end = t.startIndex, seenDigit = false, seenDot = false
    if end < t.endIndex, t[end] == "-" || t[end] == "+" { end = t.index(after: end) }
    while end < t.endIndex {
        let c = t[end]
        if c.isASCII && c.isNumber { seenDigit = true } else if c == "." && !seenDot { seenDot = true } else { break }
        end = t.index(after: end)
    }
    return seenDigit ? Double(t[t.startIndex..<end]) ?? 0 : 0
}

/// Every version of a file or folder in a job's snapshots, newest first.
func cmdVersions(_ argv: [String]) -> Int32 {
    var job = "", what = "", json = false
    for a in argv {
        if a == "--json" { json = true; continue }
        if a.hasPrefix("-") { die("versions: unknown option \(a)") }
        if job.isEmpty { job = a } else if what.isEmpty { what = a } else { die("usage: diskdiary versions [--json] JOB PATH") }
    }
    if job.isEmpty || what.isEmpty { die("usage: diskdiary versions [--json] JOB PATH") }
    _ = selectBackupJobs([job])
    let dest = jcfg(job, "dest")
    guard let rel = jobRelpath(job, what) else { die("\(what) is not in the source of \(job) (\(jcfg(job, "source")))") }
    if rel.isEmpty { die("choose a file or folder inside the source, not the whole source") }
    _ = availableDest(job)
    let all = snapshots(dest)
    var prev = "", kind = "file"
    var first: [String] = [], last: [String] = [], size: [String] = [], mtimes: [String] = []
    for snap in all {
        let p = "\(dest)/\(snap)/\(rel)"
        // A folder on the way that is a link out of the snapshot: not a version.
        let root = resolvedPath("\(dest)/\(snap)"), parent = resolvedPath(dirname(p))
        if !existsOrLink(p) || !(parent == root || parent.hasPrefix(root + "/")) { prev = ""; continue }
        let sig = pathSignature(p)
        func w(_ i: Int) -> String { i < sig.count ? sig[i] : "" }
        kind = w(3)
        if w(0) == prev {
            last[last.count - 1] = snap
        } else {
            first.append(snap); last.append(snap); size.append(w(1)); mtimes.append(w(2))
        }
        prev = w(0)
    }
    let n = first.count
    if json {
        var items: [String] = []
        for i in stride(from: n - 1, through: 0, by: -1) {
            let epoch = snapEpoch(first[i]).map(String.init) ?? "0"
            items.append("{\"snapshot\":\(jsonStr(first[i])),\"last\":\(jsonStr(last[i])),\"epoch\":\(epoch),\"size\":\(jsonInt(size[i])),\"mtime\":\(jsonInt(mtimes[i])),\"path\":\(jsonStr("\(dest)/\(last[i])/\(rel)"))}")
        }
        out("{\"job\":\(jsonStr(job)),\"path\":\(jsonStr(rel)),\"kind\":\(jsonStr(kind)),\"versions\":[\(items.joined(separator: ","))]}")
        return 0
    }
    if n == 0 { info("\(job): \(printable(rel)) is in none of the \(all.count) snapshot(s)"); return 0 }
    info("\(job): \(n) version(s) of \(printable(rel)), newest first")
    for i in stride(from: n - 1, through: 0, by: -1) {
        var span = first[i]
        if last[i] != first[i] { span += " to \(last[i])" }
        info("  \(span)  \(humanSize(Int(size[i]) ?? 0)), modified \(strftime("%Y-%m-%d %H:%M", Int(mtimes[i]) ?? 0))")
    }
    info("restore one with: diskdiary restore \(job) SNAPSHOT \(printable(shellQuoteMinimal(rel))) [TO]")
    return 0
}
