import Darwin
import Foundation

// Running other programs (rsync, diskutil, ...) and handling signals.
// System programs are started from their fixed paths, never looked up in
// PATH: a program put in front in PATH (or in a folder the user can write,
// such as Homebrew's) would run with DiskDiary's Full Disk Access. Only a
// test build (DD_TESTHOOKS) looks in PATH first, so tests can put
// stand-ins (osascript, launchctl) in front of the real ones.

/// The system programs the engine starts by name, and where they are.
let SYSTEM_PROGRAMS: [String: String] = [
    "awk": "/usr/bin/awk", "cat": "/bin/cat", "cmp": "/usr/bin/cmp", "cp": "/bin/cp",
    "cut": "/usr/bin/cut", "df": "/bin/df", "diskutil": "/usr/sbin/diskutil", "du": "/usr/bin/du",
    "find": "/usr/bin/find", "grep": "/usr/bin/grep", "head": "/usr/bin/head",
    "launchctl": "/bin/launchctl", "ln": "/bin/ln", "ls": "/bin/ls", "mdfind": "/usr/bin/mdfind",
    "mdutil": "/usr/bin/mdutil", "mkdir": "/bin/mkdir", "mv": "/bin/mv", "osascript": "/usr/bin/osascript",
    "pgrep": "/usr/bin/pgrep", "plutil": "/usr/bin/plutil", "ps": "/bin/ps", "rm": "/bin/rm",
    "sed": "/usr/bin/sed", "sleep": "/bin/sleep", "sort": "/usr/bin/sort", "stat": "/usr/bin/stat",
    "sudo": "/usr/bin/sudo", "sync": "/bin/sync", "tail": "/usr/bin/tail", "touch": "/usr/bin/touch",
    "tr": "/usr/bin/tr", "xargs": "/usr/bin/xargs",
]

/// The path to start for ARGV0: as it is with a slash, else the system
/// program's fixed path. A name not in SYSTEM_PROGRAMS is a mistake in
/// this program: it stops at once rather than search PATH.
func programPath(_ name: String) -> String {
    if name.isEmpty || name.contains("/") { return name }
    guard let fixed = SYSTEM_PROGRAMS[name] else {
        fatalError("diskdiary: internal error: no fixed path for the program '\(name)'")
    }
    #if DD_TESTHOOKS
    if let p = commandPath(name) { return p }
    #endif
    return fixed
}

/// The signal waiting to be handled (0: none). Set by the signal handler
/// only; handled at the next waiting point, as a shell runs its traps.
nonisolated(unsafe) var pendingSignal: Int32 = 0

func installSignalHandlers() {
    for s in [SIGINT, SIGTERM, SIGHUP] {
        var sa = sigaction()
        sa.__sigaction_u.__sa_handler = { sig in pendingSignal = sig }
        sigemptyset(&sa.sa_mask)
        sa.sa_flags = 0   // no SA_RESTART: waitpid and sleeps return at once
        sigaction(s, &sa, nil)
    }
}

/// Where a child's standard input comes from.
enum Input {
    case inherit, null
    case file(String)
    case fd(Int32)
}

/// Where a child's standard output or error goes.
enum Output {
    case inherit, null
    case file(String, append: Bool)
    /// The capture pipe (with `capture`).
    case pipe
    /// Standard error only: wherever standard output goes (2>&1).
    case toStdout
    case fd(Int32)
}

/// The environment for a child: this process's, with CHANGES (nil removes a variable).
func childEnvironment(_ changes: [String: String?]) -> [String] {
    var env = ProcessInfo.processInfo.environment
    for (k, v) in changes { env[k] = v }
    return env.map { "\($0.key)=\($0.value)" }
}

/// Starts ARGV[0] (a system program by name: see programPath). Returns the pid,
/// or nil when it cannot be started (as a shell's "command not found").
func spawn(_ argv: [String], env: [String: String?] = [:], stdin: Input = .inherit,
           stdout: Output = .inherit, stderr: Output = .inherit, cwd: String? = nil,
           pipeWrite: Int32 = -1, background: Bool = false) -> pid_t? {
    var fa: posix_spawn_file_actions_t? = nil
    posix_spawn_file_actions_init(&fa)
    defer { posix_spawn_file_actions_destroy(&fa) }
    var attr: posix_spawnattr_t? = nil
    posix_spawnattr_init(&attr)
    defer { posix_spawnattr_destroy(&attr) }
    // Only the descriptors set up here reach the child.
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
    var all = sigset_t(); sigfillset(&all)
    var none = sigset_t(); sigemptyset(&none)
    // Default dispositions for the signals this process handles; the others
    // (an ignored SIGINT under nohup) are inherited as a shell does.
    var handled = sigset_t(); sigemptyset(&handled)
    for s in [SIGINT, SIGTERM, SIGHUP, SIGPIPE] where !(background && s == SIGINT) { sigaddset(&handled, s) }
    _ = all
    posix_spawnattr_setsigdefault(&attr, &handled)
    posix_spawnattr_setsigmask(&attr, &none)

    switch stdin {
    case .inherit: posix_spawn_file_actions_addinherit_np(&fa, 0)
    case .null: posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0)
    case .file(let p): posix_spawn_file_actions_addopen(&fa, 0, p, O_RDONLY, 0)
    case .fd(let f): posix_spawn_file_actions_adddup2(&fa, f, 0)
    }
    func setOut(_ o: Output, _ fd: Int32) {
        switch o {
        case .inherit: posix_spawn_file_actions_addinherit_np(&fa, fd)
        case .null: posix_spawn_file_actions_addopen(&fa, fd, "/dev/null", O_WRONLY, 0)
        case .file(let p, let append):
            posix_spawn_file_actions_addopen(&fa, fd, p, O_WRONLY | O_CREAT | (append ? O_APPEND : O_TRUNC), 0o644)
        case .pipe: posix_spawn_file_actions_adddup2(&fa, pipeWrite, fd)
        case .toStdout: posix_spawn_file_actions_adddup2(&fa, 1, fd)
        case .fd(let f): posix_spawn_file_actions_adddup2(&fa, f, fd)
        }
    }
    setOut(stdout, 1)
    setOut(stderr, 2)
    if let cwd { posix_spawn_file_actions_addchdir_np(&fa, cwd) }

    var cargs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
    defer { cargs.forEach { free($0) } }
    let envList = childEnvironment(env)
    var cenv: [UnsafeMutablePointer<CChar>?] = envList.map { strdup($0) } + [nil]
    defer { cenv.forEach { free($0) } }
    var pid: pid_t = 0
    // A job zsh starts with `&` ignores SIGINT and SIGQUIT (no job control):
    // ignored here while it starts, so the child inherits that.
    var oldInt = sigaction(), oldQuit = sigaction()
    if background {
        var ign = sigaction()
        ign.__sigaction_u.__sa_handler = SIG_IGN
        sigemptyset(&ign.sa_mask)
        sigaction(SIGINT, &ign, &oldInt)
        sigaction(SIGQUIT, &ign, &oldQuit)
    }
    let rc = posix_spawn(&pid, programPath(argv[0]), &fa, &attr, &cargs, &cenv)
    if background {
        sigaction(SIGINT, &oldInt, nil)
        sigaction(SIGQUIT, &oldQuit, nil)
    }
    return rc == 0 ? pid : nil
}

/// Waits for PID and returns its status the way a shell's $? has it
/// (128 + signal for a killed process). A signal to this process is handled
/// while waiting.
@discardableResult
func waitChild(_ pid: pid_t) -> Int32 {
    var st: Int32 = 0
    while true {
        let r = waitpid(pid, &st, 0)
        if r == pid { break }
        if r == -1 && errno == EINTR { handlePendingSignal(); continue }
        return 127
    }
    if st & 0x7f == 0 { return (st >> 8) & 0xff }
    return 128 + (st & 0x7f)
}

/// Runs ARGV to the end; its status.
@discardableResult
func runCommand(_ argv: [String], env: [String: String?] = [:], stdin: Input = .inherit,
                stdout: Output = .inherit, stderr: Output = .inherit, cwd: String? = nil) -> Int32 {
    guard let pid = spawn(argv, env: env, stdin: stdin, stdout: stdout, stderr: stderr, cwd: cwd) else { return 127 }
    return waitChild(pid)
}

/// Runs ARGV and collects what it writes to the outputs set to `.pipe`
/// (standard output by default), like a shell's $(...) but without
/// removing trailing newlines.
func capture(_ argv: [String], env: [String: String?] = [:], stdin: Input = .inherit,
             stdout: Output = .pipe, stderr: Output = .inherit, cwd: String? = nil,
             timeout: Double? = nil) -> (status: Int32, out: String) {
    let (st, data) = captureData(argv, env: env, stdin: stdin, stdout: stdout, stderr: stderr, cwd: cwd, timeout: timeout)
    return (st, String(decoding: data, as: UTF8.self))
}

/// The status captureData returns when the command was killed at its time limit.
let TIMED_OUT: Int32 = 124

/// Runs ARGV and collects its output. With TIMEOUT (seconds), a command
/// still running then is killed and the status is TIMED_OUT: diskutil and
/// mdutil can hang for minutes on a disk that is slow to answer.
func captureData(_ argv: [String], env: [String: String?] = [:], stdin: Input = .inherit,
                 stdout: Output = .pipe, stderr: Output = .inherit, cwd: String? = nil,
                 timeout: Double? = nil) -> (status: Int32, out: Data) {
    var fds: [Int32] = [0, 0]
    guard pipe(&fds) == 0 else { return (127, Data()) }
    guard let pid = spawn(argv, env: env, stdin: stdin, stdout: stdout, stderr: stderr, cwd: cwd, pipeWrite: fds[1]) else {
        close(fds[0]); close(fds[1])
        return (127, Data())
    }
    close(fds[1])
    var data = Data()
    var buf = [UInt8](repeating: 0, count: 65536)
    let deadline = timeout.map { Date().addingTimeInterval($0) }
    var timedOut = false
    while true {
        if let deadline {
            let left = deadline.timeIntervalSinceNow
            var p = pollfd(fd: fds[0], events: Int16(POLLIN), revents: 0)
            let r = left > 0 ? poll(&p, 1, Int32(min(left * 1000, 60_000)) + 1) : 0
            if r == -1 && errno == EINTR { continue }
            if r == 0 {
                if deadline.timeIntervalSinceNow > 0 { continue }
                timedOut = true
                kill(pid, SIGKILL)
                break
            }
        }
        let n = read(fds[0], &buf, buf.count)
        if n > 0 { data.append(buf, count: n); continue }
        if n == -1 && errno == EINTR { continue }
        break
    }
    close(fds[0])
    let st = waitChild(pid)
    return (timedOut ? TIMED_OUT : st, data)
}

/// $(...): the output without its trailing newlines, or nil when the command failed.
func shellValue(_ argv: [String], env: [String: String?] = [:], stderr: Output = .null) -> String? {
    let (st, out) = capture(argv, env: env, stderr: stderr)
    guard st == 0 else { return nil }
    return out.chompingNewlines
}

/// Sleeps SECONDS; a signal to this process is handled at once.
func sleepSeconds(_ seconds: Double) {
    var req = timespec(tv_sec: Int(seconds), tv_nsec: Int((seconds - Double(Int(seconds))) * 1e9))
    var rem = timespec()
    while nanosleep(&req, &rem) == -1 && errno == EINTR {
        handlePendingSignal()
        req = rem
    }
}

#if DD_TESTHOOKS
/// The full path of program NAME in PATH, like zsh's $commands[NAME].
/// Test builds only: there, stand-ins in PATH replace the real programs.
func commandPath(_ name: String) -> String? {
    let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
    for dir in path.split(separator: ":", omittingEmptySubsequences: true) {
        let p = "\(dir)/\(name)"
        if isExecutableFile(p) { return p }
    }
    return nil
}
#endif

/// kill -0: true while PID runs (or exists and belongs to someone else).
func processAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

/// The PIDs of the children of PID (pgrep -P).
func childPids(_ pid: pid_t) -> [pid_t] {
    let (_, out) = capture(["pgrep", "-P", String(pid)], stderr: .null)
    return out.split(separator: "\n").compactMap { pid_t($0) }
}

/// CMD1 | CMD2 | ...: the last one writes to STDOUT. Each stage has its
/// own standard error (default: inherited). The status, as with zsh's
/// pipe_fail: the last stage's that failed, else 0.
@discardableResult
func pipeline(_ cmds: [(argv: [String], env: [String: String?], stderr: Output)], stdin: Input = .inherit,
              stdout: Output = .inherit, cwd: String? = nil) -> Int32 {
    var pids: [pid_t?] = []
    var input = stdin
    var prevRead: Int32 = -1
    for (i, c) in cmds.enumerated() {
        let last = i == cmds.count - 1
        var fds: [Int32] = [-1, -1]
        if !last { _ = pipe(&fds) }
        let pid = spawn(c.argv, env: c.env, stdin: input, stdout: last ? stdout : .fd(fds[1]), stderr: c.stderr, cwd: cwd)
        pids.append(pid)
        if prevRead >= 0 { close(prevRead) }
        if !last { close(fds[1]); prevRead = fds[0]; input = .fd(fds[0]) }
    }
    var status: Int32 = 0
    for p in pids {
        let st = p.map { waitChild($0) } ?? 127
        if st != 0 { status = st }
    }
    return status
}

/// pipeline, collecting what the last stage writes.
func capturePipeline(_ cmds: [(argv: [String], env: [String: String?], stderr: Output)], stdin: Input = .inherit,
                     cwd: String? = nil) -> (status: Int32, out: Data) {
    final class Box: @unchecked Sendable { var data = Data() }
    var fds: [Int32] = [0, 0]
    guard pipe(&fds) == 0 else { return (127, Data()) }
    let box = Box(), readFD = fds[0]
    let done = DispatchSemaphore(value: 0)
    Thread {
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(readFD, &buf, buf.count)
            if n > 0 { box.data.append(buf, count: n); continue }
            if n == -1 && errno == EINTR { continue }
            break
        }
        done.signal()
    }.start()
    let status = pipeline(cmds, stdin: stdin, stdout: .fd(fds[1]), cwd: cwd)
    close(fds[1])
    done.wait()
    close(readFD)
    return (status, box.data)
}

/// One stage of a pipeline.
func stage(_ argv: [String], env: [String: String?] = [:], stderr: Output = .inherit) -> (argv: [String], env: [String: String?], stderr: Output) {
    (argv, env, stderr)
}
