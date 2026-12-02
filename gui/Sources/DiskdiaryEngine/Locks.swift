import Darwin
import Foundation

// Locks: one run at a time per destination, and the commands that end them.

/// mtime as `stat -f %m` reads it (the link itself, not what it points to).
func lmtime(_ p: String) -> Int? { var st = stat(); return lstat(p, &st) == 0 ? Int(st.st_mtimespec.tv_sec) : nil }

/// Takes the lock LOCKNAME in DEST for this run; false when another run
/// holds it. A lock whose holder is gone is cleared first.
@discardableResult
func acquireLock(_ dest: String, _ name: String = ".diskdiary.lock") -> Bool {
    let lock = "\(dest)/\(name)"
    if mkdir(lock, 0o777) != 0 {
        let pid = (readText("\(lock)/pid") ?? "").chompingNewlines
        if !pid.isEmpty {
            if lockHolder(lock) != nil { return false }
        } else {
            // No pid yet: another run may have just created the lock. Only a
            // lock left like this for more than a minute is stale, and so is
            // one dated in the future (beyond a few seconds of clock
            // difference with a network disk), which would never age.
            guard let m = lmtime(lock) else { return false }
            let age = now() - m
            if age > -10 && age < 60 { return false }
        }
        // Move the stale lock aside before deleting it: if two runs clear it
        // at the same time, only one of them wins the rename.
        let aside = "\(lock).stale-\(PID)"
        if rename(lock, aside) != 0 {
            guard runCommand(["/bin/mv", "--", lock, aside], stderr: .null) == 0 else { return false }
        }
        removeTree(aside)
        if mkdir(lock, 0o777) != 0 { return false }
    }
    if !writeText("\(lock)/pid", "\(PID)\n") { errOut("diskdiary: cannot write \(lock)/pid") }
    LOCKS.append(lock)
    return true
}

/// unlock JOB: removes the locks of a job that no running process holds.
func cmdUnlock(_ args: [String]) {
    guard args.count == 1 else { die("usage: diskdiary unlock JOB") }
    let j = args[0]
    _ = selectJobs([j])
    let dest = jcfg(j, "dest")
    var any = false
    for l in [".diskdiary.lock", VERIFY_LOCK] {
        guard isDir("\(dest)/\(l)") else { continue }
        any = true
        let what = l == ".diskdiary.lock" ? "backup" : "check"
        let since = lockSince(dest, l).map(dateMinutes) ?? ""
        if let pid = lockPid(dest, l) {
            die("\(j): a \(what) is running (PID \(pid), since \(since)); stop it with: diskdiary stop \(j)")
        }
        let pid = (readText("\(dest)/\(l)/pid") ?? "").chompingNewlines
        if !removeTreeChecked("\(dest)/\(l)") { die("\(j): cannot remove \(dest)/\(l)") }
        jobLog(j, "removed a stale \(what) lock\(pid.isEmpty ? "" : " (PID \(pid))")")
        info("\(j): removed a stale \(what) lock\(pid.isEmpty ? "" : " of PID \(pid)") from \(since)")
    }
    if !any { info("\(j): not locked") }
}

/// stop [JOB...]: asks the running backups and checks of the jobs to stop.
func cmdStop(_ args: [String]) {
    var any = false
    for j in selectJobs(args) {
        let dest = jcfg(j, "dest")
        if let pid = lockPid(dest), let p = pid_t(pid), kill(p, SIGTERM) == 0 {
            info("\(j): stopping backup (pid \(pid))"); any = true
        }
        if let pid = lockPid(dest, VERIFY_LOCK), let p = pid_t(pid), kill(p, SIGTERM) == 0 {
            info("\(j): stopping check (pid \(pid))"); any = true
        }
    }
    if !any { info("no backup is running") }
}

/// rm -rf PATH, with rm's own messages when something cannot be removed;
/// true when nothing is left.
func removeTreeChecked(_ p: String) -> Bool {
    guard existsOrLink(p) else { return true }
    if isDir(p) && !isSymlink(p) {
        if (try? FileManager.default.removeItem(atPath: p)) == nil {
            _ = runCommand(["/bin/rm", "-rf", "--", p], stdout: .null)
        }
    } else {
        unlink(p)
    }
    return !existsOrLink(p)
}
