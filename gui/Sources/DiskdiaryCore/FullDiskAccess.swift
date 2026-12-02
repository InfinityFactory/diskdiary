import Foundation

/// When a job needs Full Disk Access, and whether this process has it.
///
/// macOS shows some folders only to apps the user gave Full Disk Access:
/// Mail, Messages, Safari, the Photos library, other apps' private data,
/// Finder's iPhone backups. A job that backs up none of them works without
/// it, so DiskDiary asks for it only for jobs that do.
public enum FullDiskAccess {
    /// Folders macOS protects, relative to the home folder, with the name
    /// shown to the user. Not every one (Apple adds some with each macOS),
    /// but the ones with data people back up.
    static let protectedInHome: [(path: String, name: String)] = [
        ("Library/Mail", "Mail"),
        ("Library/Messages", "Messages"),
        ("Library/Safari", "Safari"),
        ("Pictures/Photos Library.photoslibrary", "the Photos library"),
        ("Library/Containers", "other apps' data"),
        ("Library/Group Containers", "other apps' data"),
        ("Library/Application Support/AddressBook", "Contacts"),
        ("Library/Calendars", "Calendar"),
        ("Library/Application Support/CallHistoryDB", "call history"),
        ("Library/Application Support/MobileSync", "Finder's iPhone backups"),
        ("Library/Application Support/com.apple.TCC", "privacy settings"),
        ("Library/Cookies", "cookies"),
        ("Library/HomeKit", "Home"),
        ("Library/Metadata/CoreSpotlight", "Spotlight data"),
        ("Library/Suggestions", "Siri suggestions"),
        ("Library/IdentityServices", "Messages"),
    ]

    /// True when this process can read what macOS protects. The privacy
    /// database is readable only with Full Disk Access.
    public static var granted: Bool {
        // The real home folder, whatever HOME says (the tests change it).
        guard let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir else { return false }
        let fd = open(String(cString: dir) + "/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var b: UInt8 = 0
        return read(fd, &b, 1) >= 0
    }

    /// Why a job backing up SOURCE needs Full Disk Access, as one sentence;
    /// nil when it doesn't. IPHONE: a job that snapshots Finder's backups.
    public static func reason(source: String, iphone: Bool = false, home: String = NSHomeDirectory()) -> String? {
        if iphone { return "Finder keeps iPhone backups in a folder macOS shows only to apps with Full Disk Access." }
        let src = normalized(source), h = normalized(home)
        guard src.hasPrefix("/"), h.hasPrefix("/") else { return nil }
        func contains(_ outer: String, _ inner: String) -> Bool {
            outer == inner || outer == "/" || inner.hasPrefix(outer + "/")
        }
        let protected = protectedInHome.map { (path: h + "/" + $0.path, name: $0.name) }
        // A folder that holds protected ones (the whole disk, the home folder, ~/Library).
        var names: [String] = []
        for p in protected where contains(src, p.path) && !names.contains(p.name) { names.append(p.name) }
        if !names.isEmpty {
            let what = src == "/" ? "The startup disk" : src == h ? "Your home folder" : "This folder"
            let shown = names.count > 4 ? Array(names.prefix(4)) + ["more"] : names
            return "\(what) includes \(list(shown)), which macOS shows only to apps with Full Disk Access."
        }
        // A folder inside a protected one.
        if let p = protected.first(where: { contains($0.path, src) }) {
            return "This folder is part of \(p.name), which macOS shows only to apps with Full Disk Access."
        }
        return nil
    }

    /// The same path as the user sees it: no trailing slash, `~` expanded,
    /// and the data volume's own name for the startup disk taken off.
    static func normalized(_ p: String) -> String {
        var s = (p as NSString).expandingTildeInPath
        s = (s as NSString).standardizingPath
        // /Volumes/Macintosh HD is a link to /.
        if s.hasPrefix("/") { s = URL(fileURLWithPath: s).resolvingSymlinksInPath().path }
        for pre in ["/System/Volumes/Data"] where s == pre || s.hasPrefix(pre + "/") {
            s = String(s.dropFirst(pre.count))
            if s.isEmpty { s = "/" }
        }
        while s.count > 1 && s.hasSuffix("/") { s.removeLast() }
        return s
    }

    static func list(_ xs: [String]) -> String {
        switch xs.count {
        case 0: return ""
        case 1: return xs[0]
        default: return xs.dropLast().joined(separator: ", ") + " and " + xs.last!
        }
    }
}
