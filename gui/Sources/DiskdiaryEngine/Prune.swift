import Darwin
import Foundation

// Pruning snapshots by the retention policy, and rotating the logs.

/// The snapshots of JOB that the retention policy no longer keeps, newest
/// first.
func prunePlan(_ job: String) -> [String] {
    let snaps = pastSnapshots(jcfg(job, "dest"))
    guard !snaps.isEmpty else { return [] }
    let kinds = ["hourly", "daily", "weekly", "monthly", "yearly"]
    let defaults = ["hourly": "24", "daily": "30", "weekly": "12", "monthly": "24", "yearly": "10"]
    var limit: [String: Int] = [:]
    for t in kinds { limit[t] = Int(jcfg(job, "keep_\(t)", defaults[t]!)) ?? 0 }
    var count: [String: Int] = [:], last: [String: String] = [:]
    let keepLast = max(1, Int(jcfg(job, "keep_last", "10")) ?? 0)
    var victims: [String] = []
    for i in stride(from: snaps.count, through: 1, by: -1) {
        let name = snaps[i - 1]
        var keep = snaps.count - i < keepLast     // the N most recent
        for t in kinds {
            guard limit[t]! > 0 else { continue }
            let key: String
            switch t {
            case "hourly": key = name.zslice(1, 13)
            case "daily": key = name.zslice(1, 10)
            case "weekly": key = snapEpoch(name).map { strftime("%G-%V", $0) } ?? ""
            case "monthly": key = name.zslice(1, 7)
            default: key = name.zslice(1, 4)
            }
            if key != (last[t] ?? "") && (count[t] ?? 0) < limit[t]! {
                keep = true
                count[t] = (count[t] ?? 0) + 1
                last[t] = key
            }
        }
        if !keep { victims.append(name) }
    }
    return victims
}

/// Finishes deletes that were interrupted (see deleteSnapshot).
func removeHalfDeleted(_ dest: String) {
    for d in halfDeleted(dest) { _ = removeTreeChecked(d) }
}

/// Deletes one snapshot safely: renamed first, so a half-deleted folder
/// never looks like a valid snapshot.
@discardableResult
func deleteSnapshot(_ dest: String, _ name: String) -> Bool {
    guard isSnapshotName(name), isDir("\(dest)/\(name)"), isFile("\(dest)/\(MARKER)") else { return false }
    if readLink("\(dest)/latest") == name { return false }
    let from = "\(dest)/\(name)", to = "\(dest)/.deleting-\(name)"
    // Something already there (a link would make mv move the snapshot into
    // the folder it points to): it goes first.
    if existsOrLink(to) { _ = removeTreeChecked(to) }
    if existsOrLink(to) { return false }
    if rename(from, to) != 0 {
        // mv's own way (into a folder of that name) and messages.
        guard runCommand(["/bin/mv", "--", from, to]) == 0 else { return false }
    }
    return removeTreeChecked(to)
}

func pruneJob(_ job: String, dry: Bool) {
    let dest = jcfg(job, "dest")
    removeHalfDeleted(dest)
    let future = snapshots(dest).count - pastSnapshots(dest).count
    if future > 0 {
        warn("\(job): \(future) snapshot(s) dated in the future are left alone; check the Mac's clock")
        jobLog(job, "warning: \(future) snapshot(s) dated in the future are left alone")
    }
    let victims = prunePlan(job)
    if victims.isEmpty { info("\(job): nothing to prune"); return }
    for name in victims {
        if dry {
            info("\(job): would delete \(name)")
        } else {
            info("\(job): deleting \(name)")
            if !PROGRESS_JOB.isEmpty { phase("Deleting old snapshots") }
            if deleteSnapshot(dest, name) { jobLog(job, "pruned \(name)") } else { warn("\(job): could not delete \(name)") }
        }
    }
}

/// prune [-n] [JOB...]; its status is 1 when a job could not be pruned.
func cmdPrune(dry: Bool, _ names: [String]) -> Int32 {
    var failed: Int32 = 0
    for j in selectBackupJobs(names) {
        if jobReady(j) != 0 { warn("\(j): \(REASON)"); failed = 1; continue }
        if dry {
            pruneJob(j, dry: true)
        } else {
            guard acquireLock(jcfg(j, "dest")) else { warn("\(j): a backup is running, try later"); failed = 1; continue }
            pruneJob(j, dry: false)
            releaseLocks()
        }
    }
    return failed
}

// ---------------------------------------------------------------- logs

/// NAME.log.DIGITS-DIGITS (zsh: *.log.<->-<->), not hidden.
func isRotatedLog(_ name: String) -> Bool {
    guard !name.hasPrefix("."), let r = name.range(of: ".log.", options: .backwards) else { return false }
    let tail = name[r.upperBound...].split(separator: "-", omittingEmptySubsequences: false)
    return tail.count == 2 && tail.allSatisfy { String($0).isDigits }
}

func isPlainFile(_ p: String) -> Bool { var st = stat(); return lstat(p, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG }

/// A log over 1 MB or a day old is renamed NAME.log.STAMP; renamed logs
/// are deleted after 14 days, and only the newest 20 of each are kept.
func rotateLogs() {
    let dir = logDir()
    guard isDir(dir) else { return }
    let stamp = strftime("%Y%m%d-%H%M%S", now())
    let names = (listDir(dir) ?? []).sorted { $0.cLess($1) }
    for n in names where n.hasSuffix(".log") && !n.hasPrefix(".") {
        let f = "\(dir)/\(n)"
        var st = stat()
        guard lstat(f, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0 else { continue }
        let born = Int(st.st_birthtimespec.tv_sec)
        if st.st_size > 1_048_576 || now() - born > 86400 { _ = movePath(f, "\(f).\(stamp)") }
    }
    for n in (listDir(dir) ?? []) where isRotatedLog(n) {
        let f = "\(dir)/\(n)"
        var st = stat()
        guard lstat(f, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }
        if (now() - Int(st.st_mtimespec.tv_sec)) / 86400 > 14 { unlink(f) }
    }
    var bases: [String: [String]] = [:]
    for n in (listDir(dir) ?? []) where isRotatedLog(n) && isPlainFile("\(dir)/\(n)") {
        let base = String(n[..<n.range(of: ".", options: .backwards)!.lowerBound])
        bases[base, default: []].append(n)
    }
    for (_, files) in bases {
        let newestFirst = files.sorted { $1.cLess($0) }
        for n in newestFirst.dropFirst(20) { unlink("\(dir)/\(n)") }
    }
}

/// Deletes the oldest snapshots (never the last keep_last) until
/// min_free_gb is free on the backup disk.
func ensureFreeSpace(_ job: String) {
    let dest = jcfg(job, "dest"), min = jcfg(job, "min_free_gb", "0")
    guard (Int(min) ?? 0) > 0 else { return }
    removeHalfDeleted(dest)   // they still use space
    // Never below keep_last: with hard links, deleting old snapshots frees
    // only what is unique to them, so an unreachable goal would erase all
    // history.
    let keep = max(1, Int(jcfg(job, "keep_last", "10")) ?? 0)
    while true {
        let free = freeGB(dest)
        if (Int(free) ?? 0) >= (Int(min) ?? 0) { return }
        let snaps = pastSnapshots(dest)
        guard snaps.count > keep else {
            warn("\(job): only \(free) GB free (min_free_gb = \(min)); keeping the last \(keep) snapshot(s)"); return
        }
        phase("Deleting old snapshots to make room")
        info("\(job): \(free) GB free (< \(min) GB), deleting oldest snapshot \(snaps[0])")
        jobLog(job, "low space (\(free) GB), pruned \(snaps[0])")
        guard deleteSnapshot(dest, snaps[0]) else { warn("\(job): could not delete \(snaps[0])"); return }
    }
}
