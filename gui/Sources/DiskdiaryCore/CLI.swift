import Foundation

/// Runs the diskdiary command-line tool. The GUI never touches backups
/// itself: every action goes through the CLI so its safety checks apply.
public struct CLI: Sendable {
    public var executable: String
    public var config: String

    public init(executable: String, config: String) {
        self.executable = executable
        self.config = config
    }

    public struct Result: Sendable {
        public var status: Int32
        public var stdout: String
        public var stderr: String
        /// Killed at the time limit given to run.
        public var timedOut = false
        public var ok: Bool { status == 0 && !timedOut }

        /// The CLI's own error lines without the "diskdiary: error: " prefix.
        public var message: String {
            let text = stderr.isEmpty ? stdout : stderr
            return text.split(separator: "\n")
                .map { $0.replacingOccurrences(of: "diskdiary: error: ", with: "")
                         .replacingOccurrences(of: "diskdiary: warning: ", with: "") }
                .joined(separator: "\n")
        }
    }

    /// How to start the command at PATH. The app's own program runs the
    /// engine with --cli (as the launchd agents do), so the engine gets the
    /// app's Full Disk Access; any other path is the engine itself.
    public static func commandLine(_ path: String) -> [String] {
        if Bundle.main.bundleIdentifier != nil, let me = Bundle.main.executablePath, path == me { return [path, "--cli"] }
        return [path]
    }

    /// The PATH the command runs with: TestHooks.childPath. The app self-test
    /// (test builds only) puts stand-ins (launchctl) in front, so the command
    /// never reaches the real launchd agents.
    public static var childPATH: String {
        if TestHooks.env("DISKDIARY_SELFTEST") == "1", let pre = TestHooks.env("DISKDIARY_SELFTEST_PATH") {
            return pre + ":" + TestHooks.childPath
        }
        return TestHooks.childPath
    }

    func makeProcess(_ args: [String], config: String? = nil) -> Process {
        let p = Process()
        let argv = Self.commandLine(executable)
        p.executableURL = URL(fileURLWithPath: argv[0])
        p.arguments = Array(argv.dropFirst()) + ["--config", config ?? self.config] + args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = Self.childPATH
        env = TestHooks.cleaned(env)
        // Started from DiskDiary.app: the command posts its notifications
        // through the app (`DiskDiary --notify`), so they show its icon.
        if Bundle.main.bundleIdentifier != nil, let me = Bundle.main.executablePath {
            env["DISKDIARY_APP"] = me
        }
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        return p
    }

    /// Run to completion and collect output.
    /// Run the command to the end. With TIMEOUT (seconds), it is stopped
    /// when still running then, and the result says timedOut.
    public func run(_ args: [String], config: String? = nil, timeout: Double? = nil) async -> Result {
        let p = makeProcess(args, config: config)
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        final class Flag: @unchecked Sendable { var set = false }
        let killed = Flag()
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                do { try p.run() } catch {
                    cont.resume(returning: Result(status: -1, stdout: "", stderr: "cannot start \(executable): \(error.localizedDescription)"))
                    return
                }
                if let timeout {
                    let pid = p.processIdentifier
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                        guard p.isRunning, p.processIdentifier == pid else { return }
                        killed.set = true
                        p.terminate()
                        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                            if p.isRunning { kill(pid, SIGKILL) }
                        }
                    }
                }
                // Read both pipes concurrently so a full stderr buffer cannot block the child.
                var errData = Data()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global().async {
                    errData = err.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                let outData = out.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                p.waitUntilExit()
                cont.resume(returning: Result(status: p.terminationStatus,
                                              stdout: String(decoding: outData, as: UTF8.self),
                                              stderr: String(decoding: errData, as: UTF8.self),
                                              timedOut: killed.set))
            }
        }
    }

    /// Start a long-running command, calling `onLines` with the stdout lines
    /// (split on \n and \r) of each chunk read, and `onExit` at the end.
    /// Returns the process so it can be stopped.
    public func start(_ args: [String],
                      onLines: @escaping @Sendable ([String]) -> Void,
                      onExit: @escaping @Sendable (Result) -> Void) -> Process? {
        let p = makeProcess(args)
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        let state = StreamState()
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            let lines = state.feedOut(d)
            if !lines.isEmpty { onLines(lines) }
        }
        err.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            state.appendErr(d)
        }
        p.terminationHandler = { proc in
            // Drain whatever is left before reporting, without waiting: an
            // rsync that outlives the CLI (stuck on a slow disk after Stop)
            // still holds the pipes open, and a blocking read would wait for it.
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            let lines = state.feedOut(drain(out.fileHandleForReading)) + state.flushOut()
            if !lines.isEmpty { onLines(lines) }
            state.appendErr(drain(err.fileHandleForReading))
            onExit(Result(status: proc.terminationStatus, stdout: "", stderr: state.errText))
        }
        do { try p.run() } catch {
            onExit(Result(status: -1, stdout: "", stderr: "cannot start \(executable): \(error.localizedDescription)"))
            return nil
        }
        return p
    }
}

/// What can be read from H right now, without blocking.
private func drain(_ h: FileHandle) -> Data {
    let fd = h.fileDescriptor
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    var data = Data()
    var buf = [UInt8](repeating: 0, count: 65536)
    while true {
        let n = read(fd, &buf, buf.count)
        if n <= 0 { break }   // 0: end of file; -1: nothing more for now (EAGAIN)
        data.append(buf, count: n)
    }
    return data
}

private final class StreamState: @unchecked Sendable {
    private let lock = NSLock()
    private var splitter = LineSplitter()
    private var err = Data()

    func feedOut(_ d: Data) -> [String] { lock.withLock { splitter.feed(d) } }
    func flushOut() -> [String] { lock.withLock { splitter.flush() } }
    func appendErr(_ d: Data) { lock.withLock { err.append(d) } }
    var errText: String { lock.withLock { String(decoding: err, as: UTF8.self) } }
}

public enum Paths {
    /// PATH (with ~ expanded), or its nearest folder that exists: a backup
    /// folder may not be created yet, or its disk may be missing.
    public static func existingAncestor(_ path: String) -> String {
        var u = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        while !FileManager.default.fileExists(atPath: u.path), u.path != "/" { u.deleteLastPathComponent() }
        return u.path
    }
}

/// Volume details via `diskutil info -plist`.
public enum Volume {
    /// The device name of the volume holding PATH (stat -f %Sd), or nil.
    public static func deviceName(_ path: String) -> String? {
        var st = stat()
        guard stat(path, &st) == 0, let n = devname(st.st_dev, S_IFBLK) else { return nil }
        let s = String(cString: n)
        return s.isEmpty || s == "??" || s == "???" ? nil : s
    }

    /// PATH can be any folder on the volume. It is looked up by device, as the
    /// engine does: for a folder on the startup disk the mount point would be
    /// "/", the system volume, which has another UUID than the Data volume
    /// the folder is really on.
    public static func info(for path: String) -> [String: Any]? {
        guard let device = deviceName((path as NSString).expandingTildeInPath) else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        p.arguments = ["info", "-plist", device]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        // diskutil can hang for minutes on a disk that is slow to answer.
        let pid = p.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 15) { if p.isRunning { kill(pid, SIGKILL) } }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    public static func uuid(for path: String) -> String? { info(for: path)?["VolumeUUID"] as? String }

    /// Spotlight indexing of the volume at MOUNTPOINT: "on", "off" or
    /// "unknown". Reading it needs no administrator password.
    public static func spotlightState(_ mountPoint: String) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/mdutil")
        p.arguments = ["-s", mountPoint]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "unknown" }
        // mdutil can hang for minutes on a disk that is slow to answer.
        let pid = p.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 15) { if p.isRunning { kill(pid, SIGKILL) } }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return spotlightState(mdutilOutput: String(decoding: data, as: UTF8.self))
    }

    /// Turn Spotlight indexing of the volume at MOUNTPOINT on or off without
    /// an administrator password; true when the state read back is the one
    /// asked for. macOS allows it on volumes that ignore ownership, which is
    /// how most external disks are mounted.
    public static func setSpotlight(_ mountPoint: String, on: Bool) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/mdutil")
        p.arguments = ["-i", on ? "on" : "off", mountPoint]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        let pid = p.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 15) { if p.isRunning { kill(pid, SIGKILL) } }
        p.waitUntilExit()
        return spotlightState(mountPoint) == (on ? "on" : "off")
    }

    /// Parse `mdutil -s` output the same way the engine does.
    public static func spotlightState(mdutilOutput o: String) -> String {
        if o.contains("Indexing enabled") { return "on" }
        if o.contains("Indexing disabled") || o.contains("Indexing and searching disabled") { return "off" }
        return "unknown"
    }
}

/// The app's launchd agents, as launchctl sees them.
public enum Launchd {
    /// True when `launchctl print` output says the service itself is
    /// running (its sub-entries have states of their own, indented deeper).
    public static func isRunning(printOutput o: String) -> Bool {
        o.split(whereSeparator: \.isNewline).contains { $0 == "\tstate = running" }
    }

    @discardableResult
    private static func launchctl(_ args: [String]) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return (127, "") }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    public static func isRunning(_ label: String) -> Bool {
        isRunning(printOutput: launchctl(["print", "gui/\(getuid())/\(label)"]).output)
    }

    /// Register the agent again from its plist. After an update macOS can
    /// refuse to start an agent registered for the app's previous code
    /// signature (OS_REASON_CODESIGNING); a restart does not clear that.
    public static func reload(_ label: String, plist: String) {
        launchctl(["bootout", "gui/\(getuid())/\(label)"])
        // bootout returns before the service is gone: bootstrap then fails.
        for _ in 0..<5 {
            if launchctl(["bootstrap", "gui/\(getuid())", plist]).status == 0 { return }
            Thread.sleep(forTimeInterval: 1)
        }
    }
}
