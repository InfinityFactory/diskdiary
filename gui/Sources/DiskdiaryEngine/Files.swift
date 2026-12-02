import Darwin
import Foundation

// Paths and files, with the meaning zsh's tests and modifiers have.

/// [[ -e P ]] (follows symlinks).
func exists(_ p: String) -> Bool { var st = stat(); return stat(p, &st) == 0 }
/// [[ -L P ]]
func isSymlink(_ p: String) -> Bool { var st = stat(); return lstat(p, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK }
/// [[ -e P || -L P ]]
func existsOrLink(_ p: String) -> Bool { var st = stat(); return lstat(p, &st) == 0 }
/// [[ -d P ]]
func isDir(_ p: String) -> Bool { var st = stat(); return stat(p, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR }
/// [[ -f P ]]
func isFile(_ p: String) -> Bool { var st = stat(); return stat(p, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG }
/// [[ -s P ]]: exists and is not empty.
func isNonEmpty(_ p: String) -> Bool { var st = stat(); return stat(p, &st) == 0 && st.st_size > 0 }
/// [[ -r P ]]
func isReadable(_ p: String) -> Bool { access(p, R_OK) == 0 }
/// [[ -x P ]] for a file.
func isExecutableFile(_ p: String) -> Bool {
    var st = stat()
    return stat(p, &st) == 0 && (st.st_mode & S_IFMT) != S_IFDIR && access(p, X_OK) == 0
}

/// stat -f %m
func mtime(_ p: String) -> Int? { var st = stat(); return stat(p, &st) == 0 ? Int(st.st_mtimespec.tv_sec) : nil }
/// stat -f %z
func fileSize(_ p: String) -> Int? { var st = stat(); return stat(p, &st) == 0 ? Int(st.st_size) : nil }

/// ${P:h}
func dirname(_ p: String) -> String {
    var s = Substring(p)
    while s.count > 1 && s.hasSuffix("/") { s = s.dropLast() }
    guard let i = s.lastIndex(of: "/") else { return "." }
    if i == s.startIndex { return "/" }
    var h = s[..<i]
    while h.count > 1 && h.hasSuffix("/") { h = h.dropLast() }
    return String(h)
}

/// ${P:t}
func basename(_ p: String) -> String {
    var s = Substring(p)
    while s.count > 1 && s.hasSuffix("/") { s = s.dropLast() }
    if s == "/" { return "" }
    guard let i = s.lastIndex(of: "/") else { return String(s) }
    return String(s[s.index(after: i)...])
}

/// ${P:a}: absolute, with . and .. removed (no symlinks resolved).
func absolutePath(_ p: String) -> String {
    var path = p
    if !path.hasPrefix("/") { path = FileManager.default.currentDirectoryPath + "/" + path }
    var parts: [Substring] = []
    for c in path.split(separator: "/", omittingEmptySubsequences: true) {
        if c == "." { continue }
        if c == ".." { if !parts.isEmpty { parts.removeLast() }; continue }
        parts.append(c)
    }
    return "/" + parts.joined(separator: "/")
}

/// ${P:A}: absolute with symlinks resolved; a part that does not exist is kept as written.
func resolvedPath(_ p: String) -> String {
    let a = absolutePath(p)
    if let r = realpathOf(a) { return r }
    // Resolve the longest existing part, then add the rest.
    var head = a
    var rest: [String] = []
    while head != "/" {
        rest.insert(basename(head), at: 0)
        head = dirname(head)
        if let r = realpathOf(head) {
            return absolutePath((r == "/" ? "" : r) + "/" + rest.joined(separator: "/"))
        }
    }
    return a
}

func realpathOf(_ p: String) -> String? {
    guard let r = realpath(p, nil) else { return nil }
    defer { free(r) }
    return String(cString: r)
}

/// readlink: the target of a symlink.
func readLink(_ p: String) -> String? {
    var buf = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
    let n = readlink(p, &buf, buf.count - 1)
    guard n >= 0 else { return nil }
    buf[n] = 0
    return String(cString: buf)
}

/// The names in DIR (with hidden ones), unsorted; nil if it cannot be read.
func listDir(_ dir: String) -> [String]? {
    guard let d = opendir(dir) else { return nil }
    defer { closedir(d) }
    var names: [String] = []
    while let e = readdir(d) {
        let name = withUnsafePointer(to: e.pointee.d_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
        }
        if name == "." || name == ".." { continue }
        names.append(name)
    }
    return names
}

/// True when macOS privacy blocks reading DIR (ls says "Operation not permitted").
func accessBlocked(_ dir: String) -> Bool {
    if let d = opendir(dir) { closedir(d); return false }
    return errno == EPERM
}

/// The text of a file, or nil.
func readText(_ p: String) -> String? {
    guard let d = FileManager.default.contents(atPath: p) else { return nil }
    return String(decoding: d, as: UTF8.self)
}

/// $(<FILE): its text without trailing newlines ("" when it cannot be read).
func fileValue(_ p: String) -> String { (readText(p) ?? "").chompingNewlines }

/// Writes TEXT to a file (print -r -- TEXT > FILE writes TEXT and a newline).
/// It goes to a new file of its own (O_EXCL, O_NOFOLLOW) that is then
/// renamed to P: a link, or a hard link, that someone put at P on a backup
/// disk is replaced, never written through.
@discardableResult
func writeText(_ p: String, _ text: String) -> Bool {
    let tmp = "\(dirname(p))/.diskdiary-write-\(PID)-\(UInt32.random(in: 0...UInt32.max))"
    let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
    guard fd >= 0 else { return false }
    let d = Array(text.utf8)
    var off = 0
    while off < d.count {
        let n = d.withUnsafeBytes { write(fd, $0.baseAddress! + off, d.count - off) }
        if n > 0 { off += n } else if n < 0 && errno == EINTR { continue } else { break }
    }
    close(fd)
    guard off == d.count, rename(tmp, p) == 0 else { unlink(tmp); return false }
    return true
}

/// Appends TEXT to a file, creating it.
@discardableResult
func appendText(_ p: String, _ text: String) -> Bool {
    // O_NOFOLLOW: a link planted on a backup disk never redirects the write.
    let fd = open(p, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW, 0o644)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    let d = Array(text.utf8)
    return d.withUnsafeBytes { write(fd, $0.baseAddress, d.count) } == d.count
}

/// True when P is a real folder, not a link to one.
func isPlainDir(_ p: String) -> Bool { var st = stat(); return lstat(p, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR }

/// True when everything under DIR (itself included) is a real folder or a
/// plain file: no links, so nothing read or written in it leaves DIR. Used
/// for the state the engine keeps on a backup disk, which may have been
/// made by someone else.
func isPlainTree(_ dir: String) -> Bool {
    guard isPlainDir(dir) else { return false }
    guard let e = FileManager.default.enumerator(atPath: dir) else { return false }
    while let rel = e.nextObject() as? String {
        let t = (e.fileAttributes?[.type] as? FileAttributeType) ?? .typeUnknown
        guard t == .typeDirectory || t == .typeRegular else { _ = rel; return false }
    }
    return true
}

/// mkdir -p
@discardableResult
func makeDirs(_ p: String) -> Bool {
    if isDir(p) { return true }
    do { try FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true); return true } catch { return false }
}

/// rm -f (a file or a symlink).
func removeFile(_ p: String) { unlink(p) }

/// rm -rf
func removeTree(_ p: String) {
    guard existsOrLink(p) else { return }
    if isDir(p) && !isSymlink(p) {
        // rm -rf also removes what it may: make folders writable as needed.
        if (try? FileManager.default.removeItem(atPath: p)) != nil { return }
        _ = runCommand(["/bin/rm", "-rf", "--", p], stdout: .null, stderr: .null)
    } else {
        unlink(p)
    }
}

/// mv -f: rename(2); across disks it falls back to /bin/mv.
@discardableResult
func movePath(_ from: String, _ to: String) -> Bool {
    if rename(from, to) == 0 { return true }
    if errno == EXDEV { return runCommand(["/bin/mv", "-f", "--", from, to], stdout: .null, stderr: .null) == 0 }
    return false
}

/// mktemp -t NAME: a new empty file in the temporary folder.
func makeTemp(_ name: String) -> String? {
    var tmpl = Array((NSTemporaryDirectory() + name + ".XXXXXXXX").utf8CString)
    let fd = mkstemp(&tmpl)
    guard fd >= 0 else { return nil }
    close(fd)
    return String(cString: tmpl)
}

/// cmp -s A B: true when both can be read and are the same.
func sameContents(_ a: String, _ b: String) -> Bool {
    guard let fa = FileHandle(forReadingAtPath: a), let fb = FileHandle(forReadingAtPath: b) else { return false }
    defer { try? fa.close(); try? fb.close() }
    while true {
        guard let da = try? fa.read(upToCount: 1 << 20), let db = try? fb.read(upToCount: 1 << 20) else { return false }
        if da != db { return false }
        if da.isEmpty { return true }
    }
}

/// The snapshot-name pattern: YYYY-MM-DD_HHMMSS.
func isSnapshotName(_ s: String) -> Bool {
    let u = Array(s.utf8)
    guard u.count == 17 else { return false }
    for (i, c) in u.enumerated() {
        switch i {
        case 4, 7: if c != 45 { return false }      // -
        case 10: if c != 95 { return false }        // _
        default: if c < 48 || c > 57 { return false }
        }
    }
    return true
}
