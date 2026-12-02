import Foundation

/// Overrides only the tests use: stand-in programs, fake devices, shorter
/// waits. They exist only in a test build (`swift build -Xswiftc -DDD_TESTHOOKS`).
/// In a shipped build nothing reads them, so another program cannot steer
/// DiskDiary, which may hold Full Disk Access, through the environment.
public enum TestHooks {
    #if DD_TESTHOOKS
    public static let enabled = true

    /// The test-only variable NAME; nil when unset or empty.
    public static func env(_ name: String) -> String? {
        ProcessInfo.processInfo.environment[name].flatMap { $0.isEmpty ? nil : $0 }
    }
    #else
    public static let enabled = false

    /// Always nil: a shipped build has no test overrides.
    @inline(__always) public static func env(_ name: String) -> String? { nil }
    #endif

    /// The environment variables only tests set.
    public static func isTestVariable(_ name: String) -> Bool {
        let names: Set<String> = [
            "DISKDIARY_DISKUTIL", "DISKDIARY_DISKUTIL_TIMEOUT", "DISKDIARY_AGENTS_DIR",
            "DISKDIARY_MOBILESYNC", "DISKDIARY_AUTO_DELAY", "DISKDIARY_IPHONE_SETTLE",
            "DISKDIARY_VERIFY_CHUNK", "DISKDIARY_TEST_CLONE_DELAY_MS",
        ]
        return names.contains(name) || name.hasPrefix("DISKDIARY_SELFTEST") || name.hasPrefix("DISKDIARY_PHOTOS_FAKE_")
    }

    /// ENV for a program DiskDiary starts: in a shipped build without the
    /// test-only variables, so they never reach a test build of the command.
    public static func cleaned(_ env: [String: String]) -> [String: String] {
        enabled ? env : env.filter { !isTestVariable($0.key) }
    }

    /// The PATH DiskDiary gives the programs it starts: the system's folders
    /// first, so no program from a folder the user can write (Homebrew's)
    /// stands in for a system one; then Homebrew's, for rsync and the
    /// helpers it starts (ssh).
    public static let childPath = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"

    #if DD_TESTHOOKS
    /// True when P, links resolved, is inside this user's temporary folder or
    /// /tmp. The system's folder, not $TMPDIR: the environment may say anything.
    public static func inTemp(_ p: String?) -> Bool {
        guard let p, p.hasPrefix("/") else { return false }
        func real(_ p: String) -> String { URL(fileURLWithPath: p).standardizedFileURL.resolvingSymlinksInPath().path }
        var roots = ["/private/tmp/"]
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        if confstr(_CS_DARWIN_USER_TEMP_DIR, &buf, buf.count) > 0 {
            let t = String(cString: buf)
            if t.hasPrefix("/") { roots.append(real(t) + "/") }
        }
        let r = real(p)
        return roots.contains { r.hasPrefix($0) && r.count > $0.count }
    }
    #endif
}
