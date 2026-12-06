import AppKit
import DiskdiaryCore
import DiskdiaryEngine
import SwiftUI
import UserNotifications

/// Entry point. `DiskDiary --cli ARGS...` runs the diskdiary command inside
/// the app instead of the app: the launchd agents start backups this way,
/// so macOS checks DiskDiary's Full Disk Access rather than the command's own.
/// `--notify` posts a notification and `--import-photos JOB` imports from
/// an iPhone (see PhotoImportRunner).
@main
enum Launcher {
    static func main() {
        let args = CommandLine.arguments
        if args.count > 1 && args[1] == "--cli" { CLIRunner.run(Array(args.dropFirst(2))) }
        if args.count > 1 && args[1] == "--notify" { Notifier.run(Array(args.dropFirst(2))) }
        if args.count > 1 && args[1] == "--import-photos" { PhotoImportRunner.run(Array(args.dropFirst(2))) }
        DiskdiaryApp.main()
    }
}

/// `DiskDiary --cli ARGS...`: the diskdiary command, run inside this
/// process. Not the copy in Contents/Resources (that one is for Terminal):
/// a file in the bundle can be replaced, and whatever ran from it would get
/// the app's Full Disk Access.
enum CLIRunner {
    static func run(_ args: [String]) -> Never {
        // The command posts its notifications through this app, so they
        // show DiskDiary's icon (see Notifier).
        if let me = Bundle.main.executablePath { setenv("DISKDIARY_APP", me, 1) }
        // Whatever PATH launchd was given (launchctl setenv), the programs
        // the command starts are the system's first.
        setenv("PATH", CLI.childPATH, 1)
        if !TestHooks.enabled {
            for k in ProcessInfo.processInfo.environment.keys where TestHooks.isTestVariable(k) { unsetenv(k) }
        }
        // The engine handles SIGTERM itself: launchd stops the agent with
        // it, and the backup stops cleanly (and resumes next time).
        Engine.main(["diskdiary"] + args)
    }
}

/// `DiskDiary --notify TITLE BODY` posts a notification with the app's icon
/// for the diskdiary command (its `notify`), asking for permission the
/// first time. Exit 0: posted; 3: notifications are turned off for
/// DiskDiary; 1: not posted for another reason. The command uses osascript
/// when this fails. DISKDIARY_NOTIFY_DEBUG=1 says why on stderr.
enum Notifier {
    private final class Box: @unchecked Sendable {
        var status = UNAuthorizationStatus.notDetermined
        var answered = false
    }

    /// Runs the main run loop until `done` or the timeout: macOS shows the
    /// permission prompt and answers through it.
    private static func wait(_ seconds: Double, until done: () -> Bool) -> Bool {
        let end = Date(timeIntervalSinceNow: seconds)
        while !done() && Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
        return done()
    }

    static func run(_ args: [String]) -> Never {
        guard args.count == 2 else {
            FileHandle.standardError.write(Data("usage: DiskDiary --notify TITLE BODY\n".utf8))
            exit(2)
        }
        guard Bundle.main.bundleIdentifier != nil else { exit(1) }
        // A real (if invisible) app, so macOS can ask for permission.
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let debug = ProcessInfo.processInfo.environment["DISKDIARY_NOTIFY_DEBUG"] != nil
        func log(_ s: String) { if debug { FileHandle.standardError.write(Data("notify: \(s)\n".utf8)) } }

        let center = UNUserNotificationCenter.current()
        let box = Box()
        center.getNotificationSettings { s in box.status = s.authorizationStatus; box.answered = true }
        guard wait(10, until: { box.answered }) else { log("no settings"); exit(1) }
        log("status \(box.status.rawValue)")
        if box.status == .notDetermined {
            // The first time: macOS asks. Don't hold a backup for long if
            // nobody answers; the command then falls back to osascript.
            box.answered = false
            center.requestAuthorization(options: [.alert, .sound]) { granted, error in
                box.status = granted ? .authorized : .denied
                box.answered = true
                if let error { log("request: \(error)") }
            }
            guard wait(30, until: { box.answered }) else { log("no answer"); exit(1) }
            log("granted \(box.status == .authorized)")
        }
        switch box.status {
        case .denied: exit(3)
        case .authorized, .provisional, .ephemeral: break
        default: exit(1)
        }
        let content = UNMutableNotificationContent()
        content.title = args[0]
        content.body = args[1]
        let id = UUID().uuidString
        box.answered = false
        var posted = false
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { error in
            posted = error == nil
            box.answered = true
            if let error { log("add: \(error)") }
        }
        guard wait(10, until: { box.answered }), posted else { exit(1) }
        // Wait until it is delivered before exiting (a few seconds at most:
        // with Focus on it only reaches Notification Center).
        var delivered = false
        let end = Date(timeIntervalSinceNow: 3)
        while !delivered && Date() < end {
            box.answered = false
            center.getDeliveredNotifications { list in
                delivered = list.contains { $0.request.identifier == id }
                box.answered = true
            }
            _ = wait(2, until: { box.answered })
            if !delivered { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15)) }
        }
        log("delivered \(delivered)")
        exit(0)
    }
}

struct DiskdiaryApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuPanel()
                .environment(model)
        } label: {
            if let icon = model.menuBarImage {
                Image(nsImage: icon)
            } else {
                Image(systemName: model.menuBarSymbol)
            }
        }
        .menuBarExtraStyle(.window)

        WindowGroup("Snapshots", id: "snapshots", for: String.self) { $job in
            SnapshotsView(job: job ?? "")
                .environment(model)
        }
        .defaultSize(width: 680, height: 520)

        WindowGroup("Versions", id: "versions", for: VersionsTarget.self) { $target in
            if let target { VersionsView(target: target).environment(model) }
        }
        .defaultSize(width: 560, height: 420)

        WindowGroup("What Changes Most", id: "changes", for: String.self) { $job in
            ChangesView(job: job ?? "")
                .environment(model)
        }
        .defaultSize(width: 560, height: 480)

        WindowGroup("rsync Output", id: "rsync-output", for: String.self) { $job in
            RsyncOutputView(job: job ?? "")
                .environment(model)
        }
        .defaultSize(width: 720, height: 480)

        WindowGroup("Last Check", id: "verify-problems", for: String.self) { $job in
            VerifyProblemsView(job: job ?? "")
                .environment(model)
        }
        .defaultSize(width: 600, height: 420)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    /// Show the command's notifications also while a DiskDiary window is
    /// in front (macOS hides them by default for the active app).
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .list] }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            let m = AppModel.shared
            #if DD_TESTHOOKS
            SelfTest.refuseUnlessSandboxed(configPath: m.configPath)
            #endif
            m.start()
            Updater.shared.start()
            // Notifications come from `DiskDiary --notify`; asking here
            // shows macOS's permission prompt while the user is at the Mac,
            // not at the first automatic backup.
            if !SelfTest.active {
                let center = UNUserNotificationCenter.current()
                center.delegate = self
                center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
            }
            // A menu-bar app has no window, so a first launch would look like
            // nothing happened: open Settings until there is a config.
            if !SelfTest.active && !FileManager.default.fileExists(atPath: m.configPath) {
                SettingsWindow.show()
            }
        }
    }

    /// Opening the app again (double-click in Finder) shows Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated { SettingsWindow.show() }
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let m = AppModel.shared
            guard !m.runs.isEmpty else { return .terminateNow }
            // Backups started here write their progress to this app; quitting
            // would cut them off, so stop them cleanly (they resume next time).
            guard Alerts.confirm(title: "Stop the running backup and quit?",
                                 text: "The backup stops now and continues from where it left off next time.",
                                 ok: "Stop and quit")
            else { return .terminateCancel }
            m.stopAllOwnRuns()
            return .terminateNow
        }
    }
}

/// The Settings window, managed here so it can be opened from anywhere
/// (the menu, a second launch of the app, the first launch).
@MainActor
enum SettingsWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let host = NSHostingView(rootView: SettingsView().environment(AppModel.shared))
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 600),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
            w.title = "DiskDiary Settings"
            w.contentView = host
            w.isReleasedWhenClosed = false
            w.setFrameAutosaveName("diskdiary.settings")
            if !w.setFrameUsingName("diskdiary.settings") { w.center() }
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}
