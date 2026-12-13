import AppKit
import DiskdiaryCore
import Foundation

/// Looks for a newer DiskDiary on GitHub and updates in Terminal.
///
/// The app is built and signed on this Mac, so an update is a new build:
/// the button opens Terminal with the same commands the README gives
/// (Homebrew, or install.sh), where the user sees what runs. The app never
/// replaces itself in the background: it may hold Full Disk Access.
///
/// The check asks GitHub for the latest release, at most about once a day,
/// and sends nothing about the user or their backups.
@MainActor @Observable
final class Updater {
    static let shared = Updater()

    /// The running app's version (CFBundleShortVersionString).
    let current: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    /// The latest release, when it is newer than this app.
    var available: String? {
        guard let l = latest, UpdateCheck.isNewer(l, than: current) else { return nil }
        return l
    }
    /// The latest release GitHub reported (remembered between launches).
    private(set) var latest: String? { didSet { save(latest, "latestRelease") } }
    private(set) var lastChecked: Date? { didSet { save(lastChecked, "lastUpdateCheck") } }
    private(set) var checking = false
    /// Why the last check asked from Settings failed.
    private(set) var checkError: String?

    var automatic: Bool { didSet { save(automatic, "checkForUpdates"); if automatic { checkIfDue() } } }

    /// Only an installed app updates: not a build run in place, not the self-test.
    var enabled: Bool { Bundle.main.bundleIdentifier != nil && !SelfTest.active }

    private var timer: Timer?

    private init() {
        automatic = Self.saved("checkForUpdates") as? Bool ?? true
        latest = (Self.saved("latestRelease") as? String).flatMap(UpdateCheck.clean)
        lastChecked = Self.saved("lastUpdateCheck") as? Date
    }

    /// As AppModel.saved: only what the app saved, not launch arguments.
    private static func saved(_ key: String) -> Any? {
        let domain = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
        return UserDefaults.standard.persistentDomain(forName: domain)?[key]
    }

    private func save(_ value: Any?, _ key: String) {
        if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
    }

    func start() {
        guard enabled else { return }
        checkIfDue()
        timer = Timer.scheduledTimer(withTimeInterval: 3 * 3600, repeats: true) { _ in
            Task { @MainActor in Updater.shared.checkIfDue() }
        }
    }

    /// Checks when automatic checks are on and the last one is a day old.
    func checkIfDue() {
        guard enabled, automatic, !checking else { return }
        if let t = lastChecked, Date().timeIntervalSince(t) < 20 * 3600, t <= Date() { return }
        Task { await check(explicit: false) }
    }

    /// Asks GitHub for the latest release. `explicit`: asked from Settings,
    /// so a failure is shown.
    func check(explicit: Bool) async {
        guard enabled, !checking else { return }
        checking = true
        defer { checking = false }
        if explicit { checkError = nil }
        guard let url = URL(string: UpdateCheck.latestReleaseAPI) else { return }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("DiskDiary", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200, let v = UpdateCheck.latestVersion(fromJSON: data) else {
                if explicit { checkError = "GitHub did not say which version is the latest (HTTP \(code)). Try again later." }
                return
            }
            latest = v
            lastChecked = Date()
        } catch {
            if explicit { checkError = "Couldn't reach GitHub: \(error.localizedDescription)" }
        }
    }

    // MARK: updating

    /// The Homebrew prefix when DiskDiary was installed with Homebrew
    /// (its `diskdiary-app` command is there), else nil.
    var homebrewPrefix: String? {
        ["/opt/homebrew", "/usr/local"].first { p in
            let fm = FileManager.default
            return fm.isExecutableFile(atPath: p + "/bin/brew") && fm.isExecutableFile(atPath: p + "/bin/diskdiary-app")
        }
    }

    /// Asks, then opens Terminal with the update commands.
    func update(backupRunning: Bool) {
        guard let version = available else { return }
        let how = homebrewPrefix != nil
            ? "Terminal opens and runs Homebrew (brew upgrade diskdiary), then builds the new app on this Mac."
            : "Terminal opens and runs DiskDiary's installer, which downloads the new version and builds it on this Mac."
        let running = backupRunning
            ? "\n\nA backup is running: DiskDiary quits during the update. Wait for it to finish, or it continues at the next backup."
            : ""
        guard Alerts.confirm(
            title: "Update DiskDiary to \(version)?",
            text: how + " This takes a minute or two; DiskDiary then quits and opens again."
                + "\n\nWhile the app is signed, macOS asks twice for your login password, so that DiskDiary's signing key can be used. This is expected: enter it and choose Allow (not Always Allow) both times."
                + running,
            ok: "Update in Terminal") else { return }
        do {
            try openInTerminal(script())
        } catch {
            Alerts.show(title: "Couldn't open Terminal", text: error.localizedDescription
                        + "\n\nTo update by hand, run in Terminal:\n" + manualCommand)
        }
    }

    /// What to run by hand (shown when Terminal can't be opened).
    var manualCommand: String {
        homebrewPrefix != nil
            ? "brew update && brew upgrade diskdiary && diskdiary-app"
            : "curl -fsSL https://raw.githubusercontent.com/InfinityFactory/diskdiary/main/install.sh | zsh"
    }

    private static func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// The script Terminal runs. Only fixed text, paths of this Mac and the
    /// running app's own version (a plain number) go into it: nothing that
    /// came from the network.
    private func script() throws -> String {
        let dest = Bundle.main.bundleURL.deletingLastPathComponent().path
        let app = (dest as NSString).appendingPathComponent("DiskDiary.app")
        let mine = UpdateCheck.clean(current) ?? "0"
        var s = """
        #!/bin/zsh
        # Written by DiskDiary to update itself; removed as soon as it starts.
        rm -f -- "$0"
        setopt pipe_fail
        fail() { print -u2 -r -- "$1"; print "\\nThe update did not finish. You can close this window."; exit 1 }

        """
        if let p = homebrewPrefix {
            let brew = Self.q(p + "/bin/brew"), cli = Self.q(p + "/bin/diskdiary"), build = Self.q(p + "/bin/diskdiary-app")
            s += """
            print "==> Updating DiskDiary with Homebrew"
            \(brew) update || fail "brew update failed"
            \(brew) upgrade diskdiary || fail "brew upgrade diskdiary failed"
            v=$(\(cli) --version 2>/dev/null | awk '{ print $2 }')
            [[ $v != \(Self.q(mine)) ]] || fail "Homebrew does not have the new version yet (it has $v, the app is \(mine)). Try again later."
            \(build) --dest \(Self.q(dest)) || fail "building the app failed"

            """
        } else {
            s += """
            print "==> Updating DiskDiary with its installer"
            curl -fsSL https://raw.githubusercontent.com/InfinityFactory/diskdiary/main/install.sh | zsh -s -- --dest \(Self.q(dest)) \\
              || fail "the installer stopped (see above)"

            """
        }
        s += """
        open -- \(Self.q(app))
        print "\\nDiskDiary is up to date. You can close this window."

        """
        return s
    }

    private func openInTerminal(_ script: String) throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("diskdiary-update-" + UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let file = dir.appendingPathComponent("Update DiskDiary.command")
        guard fm.createFile(atPath: file.path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o700]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "Terminal was not found."])
        }
        NSWorkspace.shared.open([file], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error {
                Task { @MainActor in
                    Alerts.show(title: "Couldn't open Terminal", text: error.localizedDescription
                                + "\n\nTo update by hand, run in Terminal:\n" + Updater.shared.manualCommand)
                }
            }
        }
    }
}
