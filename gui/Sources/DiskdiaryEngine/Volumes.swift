import Darwin
import Foundation

// Volumes and disks: what `diskutil info` says about the disk holding a path.

/// The device name of the volume holding PATH (stat -f %Sd), or nil.
func deviceName(_ path: String) -> String? {
    var st = stat()
    guard stat(path, &st) == 0, let n = devname(st.st_dev, S_IFBLK) else { return nil }
    let s = String(cString: n)
    return s.isEmpty || s == "??" || s == "???" ? nil : s
}

/// How long diskutil may take to answer, in seconds.
var DISKUTIL_TIMEOUT: Double = Double(envNonEmpty("DISKDIARY_DISKUTIL_TIMEOUT") ?? "") ?? 15

/// diskutil's answers by device, kept for 30 s: a status or a backup asks
/// about the same disk many times, and a disk that does not answer costs
/// the time limit once, not at every question.
nonisolated(unsafe) private var diskInfoCache: [String: (at: Date, info: [String: Any]?)] = [:]
/// Devices diskutil did not answer about in time (shown as "not responding").
nonisolated(unsafe) var DISKS_NOT_RESPONDING: Set<String> = []

/// The `diskutil info -plist` dictionary of the volume holding PATH. Nil
/// when it is unknown, also when diskutil does not answer in time: a disk
/// that does not answer is treated as not available.
func diskInfo(_ path: String) -> [String: Any]? {
    guard let dev = deviceName(path) else { return nil }
    if let c = diskInfoCache[dev], -c.at.timeIntervalSinceNow < 30 { return c.info }
    let (st, data) = captureData([envNonEmpty("DISKDIARY_DISKUTIL") ?? "diskutil", "info", "-plist", dev],
                                 stdin: .null, stderr: .null, timeout: DISKUTIL_TIMEOUT)
    if st == TIMED_OUT {
        DISKS_NOT_RESPONDING.insert(dev)
        diskInfoCache[dev] = (Date(), nil)
        return nil
    }
    DISKS_NOT_RESPONDING.remove(dev)
    guard !data.isEmpty,
          let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    else { return nil }
    diskInfoCache[dev] = (Date(), plist)
    return plist
}

/// True when diskutil did not answer in time about the disk holding PATH
/// (or the nearest folder above it that exists).
func diskNotResponding(_ path: String) -> Bool {
    guard !DISKS_NOT_RESPONDING.isEmpty, let dev = deviceName(existingParent(path)) else { return false }
    return DISKS_NOT_RESPONDING.contains(dev)
}

/// A value as `plutil -extract KEY raw` prints it.
func plistRaw(_ v: Any) -> String? {
    if let n = v as? NSNumber {
        if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
        return n.stringValue
    }
    if let s = v as? String { return s }
    if let d = v as? Date {
        let f = ISO8601DateFormatter()
        return f.string(from: d)
    }
    return nil
}

/// vol_info PATH KEY: a field of `diskutil info` for the volume holding PATH
/// (VolumeUUID, MountPoint, Internal, VolumeName, ...); nil when unknown.
func volInfo(_ path: String, _ key: String) -> String? {
    guard let d = diskInfo(path), let v = d[key] else { return nil }
    return plistRaw(v)
}

/// The first folder that exists at or above P.
func existingParent(_ path: String) -> String {
    var p = path
    while !isDir(p) {
        let h = dirname(p)
        if h == p { break }
        p = h
    }
    return p
}

/// True when PATH sits on a mounted volume that is not the startup disk's
/// root, i.e. "/Volumes/Backup/x" with the Backup disk really mounted rather
/// than a stale empty folder left behind on the internal disk.
func onMountedVolume(_ p: String) -> Bool {
    guard exists(p), let mp = volInfo(p, "MountPoint"), !mp.isEmpty else { return false }
    if p.hasPrefix("/Volumes/") {
        let a = resolvedPath(p)
        return mp.hasPrefix("/Volumes/") && (a == mp || a.hasPrefix(mp + "/"))
    }
    return true
}

/// True when the volume that DEST will live on is mounted. For a path under
/// /Volumes/NAME the volume NAME itself must be mounted, so a destination is
/// never created on the startup disk because its backup disk is unplugged.
func destVolumeMounted(_ dest: String) -> Bool {
    let parent = existingParent(dest)
    if dest.hasPrefix("/Volumes/") && dest.count > "/Volumes/".count {
        let name = dest.dropFirst("/Volumes/".count).split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        let vol = "/Volumes/\(name)"
        guard isDir(vol), volInfo(vol, "MountPoint") == vol else { return false }
    }
    return onMountedVolume(parent)
}

/// PATH EXPECTED_UUID (empty = no check).
func uuidMatches(_ path: String, _ expected: String) -> Bool {
    if expected.isEmpty { return true }
    return (volInfo(path, "VolumeUUID") ?? "").uppercased() == expected.uppercased()
}

func isInternal(_ path: String) -> Bool { volInfo(path, "Internal") == "true" }

/// Free space in KB (df -k's Available), or nil.
func freeKB(_ path: String) -> Int? {
    var s = statfs()
    guard statfs(path, &s) == 0 else { return nil }
    return Int(UInt64(s.f_bavail) * UInt64(s.f_bsize) / 1024)
}

/// Free space in whole GB (1 GB = 1048576 KB), or "" when unknown.
func freeGB(_ path: String) -> String {
    guard let kb = freeKB(path) else { return "" }
    return String(kb / 1048576)
}

// ---------------------------------------------------------------- rsync

/// Finds rsync 3 or newer: the configured one, then Homebrew's.
func findRsync() throws {
    if !RSYNC.isEmpty { return }
    let configured = CFG["global.rsync"] ?? ""
    var candidates = [String]()
    if !configured.isEmpty { candidates.append(configured) }
    candidates += ["/opt/homebrew/bin/rsync", "/usr/local/bin/rsync"]
    for c in candidates {
        guard isExecutableFile(c) else { continue }
        let (_, ver) = capture([c, "--version"], stderr: .null)
        let first = ver.nonEmptyLines.first ?? ""
        if isRsync3(first) { RSYNC = c; return }
        if c == configured { throw DieError(message: "configured rsync (\(c)) is not rsync 3 or newer") }
    }
    throw DieError(message: "rsync 3 or newer is required; install it with: brew install rsync")
}

/// The first line of `rsync --version` matches 'rsync +version +([3-9]|[1-9][0-9])\.'.
func isRsync3(_ line: String) -> Bool {
    guard let r = line.range(of: #"rsync +version +([3-9]|[1-9][0-9])\."#, options: .regularExpression) else { return false }
    return !r.isEmpty
}
