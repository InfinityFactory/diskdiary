import Darwin
import DiskdiaryCore
import Foundation

// Direct iPhone backups: a snapshot made as an APFS clone of the working
// copy. A clone shares the data blocks of the working copy until
// idevicebackup2 rewrites a file, so it takes seconds and almost no space,
// where an rsync copy reads and writes everything.

/// Why the snapshots of the direct iPhone job JOB cannot be clones, or nil
/// when they can: iphone_clone = no, or a backup disk that is not APFS or
/// does not make clones (checked with a real clone of a small file).
func cloneUnavailable(_ job: String) -> String? {
    if jcfg(job, "iphone_clone", "yes") == "no" { return "iphone_clone = no" }
    let dest = jcfg(job, "dest")
    var s = statfs()
    guard statfs(dest, &s) == 0 else { return "the backup disk cannot be read" }
    let fstype = withUnsafeBytes(of: s.f_fstypename) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
    if fstype != "apfs" { return "the backup disk is not APFS (\(fstype))" }
    if !volumeCanClone(dest) { return "the backup disk does not make clones" }
    // COPYFILE_CLONE quietly makes a real copy when cloning fails: try one first.
    let a = "\(dest)/.diskdiary-clone-probe-\(PID)", b = a + "-clone"
    defer { removeFile(a); removeFile(b) }
    guard writeText(a, "probe\n") else { return "the backup disk cannot be written" }
    if clonefile(a, b, 0) != 0 { return "the backup disk does not make clones (\(String(cString: strerror(errno))))" }
    return nil
}

/// The volume's own answer: VOL_CAP_INT_CLONE in its capabilities.
func volumeCanClone(_ path: String) -> Bool {
    struct VolCaps {
        var length: UInt32 = 0
        var caps = vol_capabilities_attr_t()
    }
    var al = attrlist()
    al.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
    al.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_CAPABILITIES)
    var buf = VolCaps()
    let rc = withUnsafeMutableBytes(of: &buf) { getattrlist(path, &al, $0.baseAddress, $0.count, 0) }
    guard rc == 0 else { return false }
    let i = Int(VOL_CAPABILITIES_INTERFACES)
    let cap = withUnsafeBytes(of: buf.caps.capabilities) { $0.load(fromByteOffset: i * 4, as: UInt32.self) }
    let valid = withUnsafeBytes(of: buf.caps.valid) { $0.load(fromByteOffset: i * 4, as: UInt32.self) }
    let bit = UInt32(VOL_CAP_INT_CLONE)
    return valid & bit != 0 && cap & bit != 0
}

/// How a clone ended.
enum CloneOutcome {
    case done(files: Int, newBytes: Int)
    case stopped
    case failed(String)
}

// The copyfile callback is a C function: what it needs lives here.
private var cloneSrc = ""
private var cloneLatest = ""
private var cloneEntries = 0
private var cloneNewBytes = 0
private var cloneTotal = 0
private var cloneShown = -1
private var cloneDelay: UInt32 = 0
private var cloneStopped = false

private let cloneCallback: copyfile_callback_t = { what, stage, _, src, _, _ in
    if pendingSignal != 0 { cloneStopped = true; return COPYFILE_QUIT }
    guard stage == COPYFILE_FINISH && (what == COPYFILE_RECURSE_FILE || what == COPYFILE_RECURSE_DIR) else {
        return COPYFILE_CONTINUE
    }
    // Entries as rsync counts them: every file, folder and link, the top folder too.
    cloneEntries += 1
    if what == COPYFILE_RECURSE_FILE, let src {
        var a = stat()
        if lstat(src, &a) == 0 && (a.st_mode & S_IFMT) == S_IFREG {
            // New data: a file that differs from the same path in the last
            // snapshot by size or date (idevicebackup2 rewrites what changed).
            let p = String(cString: src)
            var b = stat()
            let rel = p.hasPrefix(cloneSrc) ? String(p.dropFirst(cloneSrc.count)) : ""
            if cloneLatest.isEmpty || rel.isEmpty || lstat(cloneLatest + rel, &b) != 0
                || b.st_size != a.st_size || b.st_mtimespec.tv_sec != a.st_mtimespec.tv_sec
                || b.st_mtimespec.tv_nsec != a.st_mtimespec.tv_nsec {
                cloneNewBytes += Int(a.st_size)
            }
        }
    }
    if cloneTotal > 0 {
        let pct = min(100, cloneEntries * 100 / cloneTotal)
        if pct != cloneShown {
            cloneShown = pct
            phase("Cloning the backup: \(cloneEntries.formatted()) of \(cloneTotal.formatted()) files, \(pct)%")
        }
    }
    if cloneDelay > 0 { usleep(cloneDelay) }
    return COPYFILE_CONTINUE
}

/// Makes DST (which must not exist) an APFS clone of the folder SRC. LATEST,
/// the last snapshot or "", is what the new data is measured against.
func cloneTree(_ src: String, _ dst: String, latest: String) -> CloneOutcome {
    // Both are on a disk someone else may write to: a link at either would
    // make the clone copy, or the counts read, from outside the backup folder.
    // (Entries inside SRC that are links are copied as links, not followed.)
    guard isPlainDir(src) else { return .failed("\(src) is not a folder") }
    guard latest.isEmpty || isPlainDir(latest) else { return .failed("\(latest) is not a folder") }
    cloneSrc = src; cloneLatest = latest
    cloneEntries = 0; cloneNewBytes = 0; cloneShown = -1; cloneStopped = false
    cloneTotal = PROGRESS ? countEntries(src) : 0
    // Tests only: a slower clone, to stop one halfway.
    cloneDelay = UInt32(TestHooks.env("DISKDIARY_TEST_CLONE_DELAY_MS").flatMap { Int($0) }.map { $0 * 1000 } ?? 0)
    phase("Cloning the backup")
    guard let st = copyfile_state_alloc() else { return .failed("out of memory") }
    defer { copyfile_state_free(st) }
    copyfile_state_set(st, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(cloneCallback, to: UnsafeRawPointer.self))
    // Not COPYFILE_CLONE_FORCE: with COPYFILE_RECURSIVE it fails with EINVAL.
    let rc = copyfile(src, dst, st, copyfile_flags_t(COPYFILE_CLONE | COPYFILE_RECURSIVE))
    let err = errno
    if cloneStopped || pendingSignal != 0 { return .stopped }
    if rc != 0 { return .failed(String(cString: strerror(err == 0 ? EIO : err))) }
    return .done(files: cloneEntries, newBytes: cloneNewBytes)
}

/// True when SNAPSHOT in DEST was made as a clone (its COUNTS line says so).
func isCloneSnapshot(_ dest: String, _ snap: String) -> Bool {
    guard let c = snapshotCounts(dest, snap) else { return false }
    return c.count >= 5 && c[4] == "clone"
}

/// KB as `diskdiary changes` writes them: "1.5 GB", "12 MB", "300 KB".
func humanKB(_ k: Int) -> String {
    k >= 1_048_576 ? String(format: "%.1f GB", Double(k) / 1_048_576)
        : k >= 1024 ? String(format: "%.0f MB", Double(k) / 1024) : "\(k) KB"
}
