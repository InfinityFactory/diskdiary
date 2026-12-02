// restore (a file or folder out of a snapshot) and adopt (backups found on
// connected disks set up as jobs in this Mac's config).

import Foundation

// ---------------------------------------------------------------- restore

/// Copies a file or folder out of a snapshot. By default next to the
/// original, under a new name; never over an existing file unless --overwrite.
func cmdRestore(_ argv: [String]) {
    var overwrite = false
    var pos: [String] = []
    var rest = argv[...]
    while let a = rest.first {
        if a == "--overwrite" { overwrite = true; rest = rest.dropFirst(); continue }
        if a == "--" { pos += rest.dropFirst(); break }
        if a.hasPrefix("-") { die("restore: unknown option \(a)") }
        pos.append(a); rest = rest.dropFirst()
    }
    guard pos.count == 3 || pos.count == 4 else { die("usage: diskdiary restore [--overwrite] JOB SNAPSHOT PATH [TO]") }
    let job = pos[0], what = pos[2]
    var snap = pos[1], to = pos.count == 4 ? pos[3] : ""
    _ = selectBackupJobs([job])
    let src = jcfg(job, "source"), dest = jcfg(job, "dest")
    _ = availableDest(job)
    if snap == "latest" { snap = readLink("\(dest)/latest") ?? "" }
    guard isSnapshotName(snap) && isDir("\(dest)/\(snap)") else { die("\(job): no snapshot '\(pos[1])' (see: diskdiary list \(job))") }
    guard let rel = jobRelpath(job, what) else { die("\(what) is not in the source of \(job) (\(src))") }
    let from = "\(dest)/\(snap)" + (rel.isEmpty ? "" : "/\(rel)")
    if !existsOrLink(from) { die("\(rel) is not in snapshot \(snap) (see: diskdiary versions \(job) \(shellQuoteMinimal(rel)))") }
    var target: String
    if !to.isEmpty {
        to = absolutePath(to)
        if isDir(to) && !isSymlink(to) && !overwrite { target = to + "/" + basename(rel.isEmpty ? snap : rel) } else { target = to }
    } else {
        if rel.isEmpty { die("restoring the whole source needs a destination: diskdiary restore \(job) \(snap) \"\" TO") }
        if !(onMountedVolume(src) && isDir(src)) {
            die("source not available: \(src); give a destination: diskdiary restore \(job) \(snap) \(shellQuoteMinimal(rel)) TO")
        }
        target = (src.hasSuffix("/") ? String(src.dropLast()) : src) + "/" + rel
        if !overwrite {
            let base = basename(target), dir = dirname(target)
            var stem = base, ext = ""
            // ?*.*: a dot after the first character.
            if !isDir(from), base.count >= 2, let dot = base.lastIndex(of: "."), dot > base.startIndex {
                stem = String(base[..<dot]); ext = String(base[dot...])
            }
            var cand = "\(dir)/\(stem) (restored \(snap))\(ext)"
            var k = 2
            while existsOrLink(cand) { cand = "\(dir)/\(stem) (restored \(snap) \(k))\(ext)"; k += 1 }
            target = cand
        }
    }
    let d = resolvedPath(dest), ta = resolvedPath(target)
    if ta == d || ta.hasPrefix(d + "/") { die("will not restore into the backup folder \(dest)") }
    if existsOrLink(target) && !overwrite {
        die("\(target) already exists; choose another destination, or replace it with --overwrite")
    }
    if runCommand(["mkdir", "-p", "--", dirname(target)]) != 0 { die("cannot create \(dirname(target))") }
    orDie { try findRsync() }
    let rc = isDir(from) && !isSymlink(from)
        ? runCommand([RSYNC, "-rlt", "--", from + "/", target + "/"])
        : runCommand([RSYNC, "-lt", "--", from, target])
    if rc != 0 { die("restore failed (rsync code \(rc))") }
    jobLog(job, "restored \(rel.isEmpty ? "the whole source" : rel) from \(snap) to \(target)")
    info("\(job): restored \(rel.isEmpty ? "the whole source" : rel) from \(snap) to \(target)")
}

// ---------------------------------------------------------------- adopt

/// True if a relative path goes through a snapshot, latest, or a partial copy.
func insideSnapshot(_ rel: String) -> Bool {
    rel.split(separator: "/").contains { c in
        isSnapshotName(String(c)) || c == "latest" || c == Substring(INPROGRESS) || c.hasPrefix(".deleting-")
    }
}

/// The names in DIR a zsh `*` matches (no hidden ones), sorted.
private func globNames(_ dir: String) -> [String] {
    (listDir(dir) ?? []).filter { !$0.hasPrefix(".") }.sorted()
}

/// Folders holding a marker plus saved job settings, up to three levels
/// below each of ROOTS (default: every mounted volume).
func findBackups(_ roots: [String]) -> [String] {
    var rs = roots
    if rs.isEmpty {
        // (/): real folders only, which skips the link to /.
        rs = globNames("/Volumes").map { "/Volumes/" + $0 }.filter { p in
            var st = stat(); return lstat(p, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
        }
    }
    var found: [String] = []
    for r in rs {
        guard isDir(r) else { warn("not a folder: \(r)"); continue }
        let d = resolvedPath(r)
        var level = [d]
        var markers: [String] = []
        for depth in 0...3 {
            if depth > 0 {
                level = level.flatMap { p in globNames(p).map { p == "/" ? "/" + $0 : p + "/" + $0 } }
            }
            for p in level {
                let m = (p == "/" ? "" : p) + "/" + JOBFILE
                var st = stat()
                if lstat(m, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG { markers.append(m) }
            }
        }
        for m in markers {
            let h = dirname(m)
            let rel = h.hasPrefix(d) ? String(h.dropFirst(d.count)) : h
            if insideSnapshot(rel) { continue }         // a copy of a backup, in a backup
            if isFile(h + "/" + MARKER) { found.append(h) }
        }
    }
    var seen = Set<String>()
    return found.filter { seen.insert($0).inserted }
}

/// Runs BODY with the config globals set aside, then puts them back.
private func withConfigAside<T>(keepPhotos: Bool = false, _ body: () -> T) -> T {
    let saved = (CFG, JOBS, KEEPALIVES, PHOTOS)
    CFG = [:]; JOBS = []; KEEPALIVES = []
    if !keepPhotos { PHOTOS = [] }
    defer { (CFG, JOBS, KEEPALIVES, PHOTOS) = saved }
    return body()
}

/// A saved settings file read on its own: the job's source and the
/// keepalive names; nil when it does not load or is not just that job.
func readSaved(_ dir: String, _ job: String) -> (source: String, keepalives: [String])? {
    withConfigAside {
        guard (try? loadConfig(dir + "/" + JOBFILE)) != nil else { return nil }
        guard JOBS.contains(job) && JOBS.count == 1 else { return nil }
        return (CFG["job.\(job).source"] ?? "", KEEPALIVES)
    }
}

/// "[job NAME]" / "[keepalive NAME]" at the start of a line: (section, name).
private func sectionHeader(_ line: String) -> (String, String)? {
    for kind in ["job", "keepalive"] {
        let head = "[" + kind
        guard line.hasPrefix(head) else { continue }
        let rest = line.dropFirst(head.count)
        let isWS: (Character) -> Bool = { $0 == " " || $0 == "\t" || $0 == "\r" || $0 == "\u{0B}" || $0 == "\u{0C}" }
        let ws = rest.prefix(while: isWS)
        guard !ws.isEmpty else { continue }
        let after = rest.dropFirst(ws.count)
        let name = after.prefix { $0 != "]" }
        if !name.isEmpty {
            guard after.dropFirst(name.count).first == "]" else { continue }
            return (kind, String(name))
        }
        // The space run gives its last character to the name: "[job  ]".
        if ws.count >= 2 && after.first == "]" { return (kind, String(ws.last!)) }
    }
    return nil
}

private func settingLine(_ line: String, _ key: String) -> Bool {
    guard line.hasPrefix(key) else { return false }
    let rest = line.dropFirst(key.count).drop { $0 == " " || $0 == "\t" || $0 == "\r" || $0 == "\u{0B}" || $0 == "\u{0C}" }
    return rest.first == "="
}

/// The settings adopt never takes from a disk: they could delete files on
/// this Mac (rsync_options such as --remove-source-files, delete_source).
let ADOPT_LEFT_OUT = ["rsync_options", "delete_source"]

/// The sections to add for the backup in DIR: only the job JOB that its
/// marker names and its keepalives, never [global] or anything else the
/// file holds (it is on a disk that may come from someone else). dest becomes
/// DIR and the keepalives point at DIR's volume (the disk may have a new
/// name here). Keepalives in SKIP are left out.
func adoptText(_ b: String, _ job: String, _ skip: [String]) -> String {
    let mp = volInfo(b, "MountPoint") ?? ""
    var section = "", name = ""
    var lines = (readText(b + "/" + JOBFILE) ?? "").components(separatedBy: "\n")
    if lines.last == "" { lines.removeLast() }
    var out: [String] = []
    for var line in lines {
        if line.hasPrefix("#") { continue }
        if let (s, n) = sectionHeader(line) {
            section = s; name = n
        } else if line.drop(while: { $0 == " " || $0 == "\t" }).hasPrefix("[") {
            section = "other"; name = ""     // [global], [photos] or unknown: dropped
        }
        switch section {
        case "job" where name == job: break
        case "keepalive" where !skip.contains(name): break
        default: continue
        }
        if section == "job", let k = ADOPT_LEFT_OUT.first(where: { settingLine(line, $0) }) {
            out.append("# '\(k)' from the backup disk was left out; set it here again if you want it")
            continue
        }
        if section == "job" && settingLine(line, "dest") {
            line = "dest = \(b)"
        } else if section == "keepalive" && !mp.isEmpty && settingLine(line, "volume") {
            line = "volume = \(mp)"
        }
        out.append(line)
    }
    return out.joined(separator: "\n")
}

/// Sets up the backups found on connected disks (or in the given folders)
/// as jobs in this Mac's config. Existing jobs are never changed.
func cmdAdopt(_ argv: [String]) {
    var dry = false, json = false
    var rest = argv[...]
    while let a = rest.first, a.hasPrefix("-") {
        switch a {
        case "-n", "--dry-run": dry = true
        case "--json": json = true; dry = true
        default: die("unknown option \(a) for adopt")
        }
        rest = rest.dropFirst()
    }
    let roots = Array(rest)
    let found = findBackups(roots)
    var text = ""
    var outj: [String] = [], newJobs: [String] = [], newKas: [String] = [], report: [String] = [], missing: [String] = []
    for b in found {
        let marker = readText(b + "/" + MARKER) ?? ""
        let job = marker.components(separatedBy: "\n").first { $0.hasPrefix("job=") }.map { String($0.dropFirst(4)) } ?? ""
        guard let saved = readSaved(b, job) else { warn("\(b): unreadable saved settings, skipped"); continue }
        let src = saved.source
        let state: String
        if JOBS.contains(job) || newJobs.contains(job) {
            state = resolvedPath(jcfg(job, "dest")) == b ? "adopted" : "clash"
        } else {
            state = "new"
        }
        let n = snapshots(b).count
        if json {
            outj.append("{\"job\":\(jsonStr(job)),\"path\":\(jsonStr(b)),\"source\":\(jsonStr(src)),\"source_available\":\(jsonBool(isDir(src))),\"snapshots\":\(n),\"status\":\(jsonStr(state))}")
            continue
        }
        switch state {
        case "adopted": info("\(job): already set up (\(b))"); continue
        case "clash":
            warn("\(job): a different job with this name already exists here; the backup in \(b) was not added (rename one of them)")
            continue
        default: break
        }
        var skip: [String] = []
        for k in saved.keepalives {
            if KEEPALIVES.contains(k) || newKas.contains(k) { skip.append(k) } else { newKas.append(k) }
        }
        text += "\n# added by 'diskdiary adopt' from \(b)\n" + adoptText(b, job, skip).chompingNewlines + "\n"
        newJobs.append(job)
        report.append("\(job): the backup in \(b) (\(n) snapshot(s))")
        if !isDir(src) { missing.append("\(job): the source \(src) is not on this Mac; connect it, or change 'source' in the config") }
    }
    if json {
        out("{\"backups\":[\(outj.joined(separator: ","))]}")
        return
    }
    if newJobs.isEmpty {
        if found.isEmpty { info("no diskdiary backups found\(roots.isEmpty || roots[0].isEmpty ? "" : " in \(roots.joined(separator: " "))")") }
        return
    }
    if dry {
        for l in report { info("would add \(l)") }
        for l in missing { warn(l) }
        return
    }

    // Write the new config next to the old one, check it, then swap.
    // Through a symlinked config (dotfiles) to the real file, keeping its mode.
    let target = resolvedPath(CONFIG)
    let dir = dirname(target)
    if runCommand(["mkdir", "-p", "--", dir]) != 0 { die("cannot create \(dir)") }
    let tmp = "\(target).adopt-\(PID)"
    let body: String
    if exists(CONFIG) {
        body = (readText(CONFIG) ?? "").chompingNewlines + "\n" + text
    } else {
        body = "# diskdiary configuration (created by 'diskdiary adopt'; see config.example)\n\n[global]\n" + text
    }
    if !writeText(tmp, body) { die("cannot write \(tmp)") }
    let problem: String? = withConfigAside(keepPhotos: true) {
        do { try loadConfig(tmp); return nil } catch let e as DieError { return e.message } catch { return "\(error)" }
    }
    if let problem {
        errOut("diskdiary: error: \(problem)")
        agentError(problem)
        removeFile(tmp)
        die("the combined config is not valid; nothing was changed")
    }
    if exists(target) {
        runCommand(["cp", "-p", "--", target, target + ".bak"])
        var st = stat()
        if stat(target, &st) == 0 { chmod(tmp, st.st_mode & 0o7777) }
    }
    if rename(tmp, target) != 0 && !movePath(tmp, target) { die("cannot write \(CONFIG)") }
    for l in report { info("added \(l)") }
    for l in missing { warn(l) }
    info("config updated: \(CONFIG)")
    if !agentLoaded(LABEL_AUTO) { info("to back up automatically when the disks are connected, run: diskdiary install") }
}
