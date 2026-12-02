import AppKit
import DiskdiaryCore
import SwiftUI

/// Developer self-test, run by gui/selftest.zsh against throwaway disk images:
/// `DISKDIARY_SELFTEST=1 Diskdiary -configPath CONFIG`. It drives the app model
/// (prepare folder, back up, stop, resume, browse, edit the config), prints
/// ok/FAIL lines and quits. Confirmation dialogs are answered "yes".
/// With DISKDIARY_SELFTEST_KEEP=1 every screen is also left open in its own
/// window and the app keeps running, so the screens can be looked at.
/// Never point it at real backups.
@MainActor
enum SelfTest {
    static var active: Bool { ProcessInfo.processInfo.environment["DISKDIARY_SELFTEST"] == "1" }
    static var keep: Bool { ProcessInfo.processInfo.environment["DISKDIARY_SELFTEST_KEEP"] == "1" }
    /// A folder to save a PNG of every screen into, drawn off screen.
    static var shotsDir: String? { ProcessInfo.processInfo.environment["DISKDIARY_SELFTEST_SHOTS"] }

    /// The self-test answers yes to every confirmation, backs up, edits the
    /// config and reinstalls the launchd agents: it may only run against the
    /// throwaway setup gui/selftest.zsh makes. True when the config and the
    /// agents folder are inside the temporary folder and launchctl is the
    /// stand-in, never the real one.
    static func isSandboxed(configPath: String) -> Bool {
        let env = ProcessInfo.processInfo.environment
        guard inTemp(configPath), inTemp(env["DISKDIARY_AGENTS_DIR"]), let shim = env["DISKDIARY_SELFTEST_PATH"],
              inTemp(shim), FileManager.default.isExecutableFile(atPath: shim + "/launchctl") else { return false }
        return true
    }

    /// True when P, links resolved, is inside the temporary folder.
    static func inTemp(_ p: String?) -> Bool {
        guard let p, p.hasPrefix("/") else { return false }
        func real(_ p: String) -> String { URL(fileURLWithPath: p).standardizedFileURL.resolvingSymlinksInPath().path }
        let env = ProcessInfo.processInfo.environment
        let roots = [NSTemporaryDirectory(), env["TMPDIR"] ?? "", "/tmp"].filter { !$0.isEmpty }.map { real($0) + "/" }
        let r = real(p)
        return roots.contains { r.hasPrefix($0) && r.count > $0.count }
    }

    /// Quits the app when the self-test was asked for outside its sandbox,
    /// before anything has run.
    static func refuseUnlessSandboxed(configPath: String) {
        guard active, !isSandboxed(configPath: configPath) else { return }
        FileHandle.standardError.write(Data("""
            DiskDiary self-test refused: it runs only on a temporary config and agents folder, as gui/selftest.zsh sets them up \
            (-configPath, DISKDIARY_AGENTS_DIR and DISKDIARY_SELFTEST_PATH inside the temporary folder).

            """.utf8))
        exit(2)
    }

    private static var failures = 0
    private static func check(_ name: String, _ ok: Bool) {
        if !ok { failures += 1 }
        print(ok ? "  ok    \(name)" : "  FAIL  \(name)")
        fflush(stdout)
    }

    static func run() {
        if keep { NSApp.setActivationPolicy(.regular) }
        Task { @MainActor in
            await steps()
            print(failures == 0 ? "self-test passed" : "self-test: \(failures) failed")
            fflush(stdout)
            if keep { print("windows left open; quit the app to finish"); return }
            exit(failures == 0 ? 0 : 1)
        }
    }

    private static func wait(_ timeout: Double, _ cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if cond() { return true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return cond()
    }

    private static func job(_ m: AppModel, _ name: String) -> JobStatus? {
        m.status?.jobs.first { $0.name == name }
    }

    private static func steps() async {
        let m = AppModel.shared
        await m.refresh()
        check("status loaded", m.status != nil && m.loadError == nil)
        check("menu-bar icons are bundled templates",
              [AppModel.MenuBarState.idle, .running, .error].allSatisfy {
                  guard let i = MenuBarIcon.image($0) else { return false }
                  return i.isTemplate && i.size == NSSize(width: 18, height: 18)
                      && i.representations.contains { $0.pixelsWide == 36 }
              })
        guard let first = m.status?.jobs.first else { check("config has a job", false); return }
        let name = first.name
        await render(MenuPanel(), "menu panel (live)")

        if first.state == "uninitialised" {
            m.initialise(first)
            check("prepare folder makes the job ready",
                  await wait(20) { job(m, name)?.state == "ready" && !m.busyJobs.contains(name) })
        }

        // Back up, stop while running, then resume.
        m.backUp(name)
        check("backup shows progress", await wait(30) { (m.runs[name]?.progress?.percent ?? 0) > 0 })
        m.stop(name)
        check("stop ends the run", await wait(20) { m.runs[name] == nil })
        await m.refresh()
        check("stopped run leaves no error", m.lastErrors[name] == nil)
        check("interrupted backup will resume", job(m, name)?.resumePending == true)
        check("no snapshot from the stopped run", job(m, name)?.snapshots == first.snapshots)
        check("stopped run is the last result", job(m, name)?.lastResult?.result == "stopped")

        // A backup the app did not start, as launchd's: it still shows what it does.
        let outside = m.cli.start(["--quiet", "run", name], onLines: { _ in }, onExit: { _ in })
        var seen = false
        for _ in 0..<60 where !seen {
            try? await Task.sleep(for: .milliseconds(500))
            await m.refresh()
            let j = job(m, name)
            seen = m.runs[name] == nil && j?.running == true && (j?.progress?.copied ?? 0) > 0 && (j?.progress?.done ?? 0) > 0
        }
        check("a backup started elsewhere shows progress", outside != nil && seen)
        await render(MenuPanel(), "menu panel (automatic backup)")
        m.stop(name)
        var ended = false
        for _ in 0..<40 where !ended {
            try? await Task.sleep(for: .milliseconds(500))
            await m.refresh()
            ended = job(m, name)?.running == false
        }
        check("a backup started elsewhere can be stopped", ended && job(m, name)?.progress == nil)

        m.backUp(name)
        check("resumed backup finishes", await wait(240) { m.runs[name] == nil })
        await m.refresh()
        check("snapshot created", (job(m, name)?.snapshots ?? 0) == first.snapshots + 1)
        check("no error after backup", m.lastErrors[name] == nil)
        check("no risky rsync options", job(m, name)?.optionWarnings == [])
        check("last result is ok", job(m, name)?.lastResult?.result == "ok" && job(m, name)?.lastResult?.attention(now: 0) == nil)
        let rlog = RsyncLog.tail(path: m.rsyncLogPath(name))
        check("rsync's output is kept", m.rsyncLogEnabled && rlog?.lines.contains { RsyncLog.kind($0) == .copied } == true
              && rlog?.lines.last?.hasPrefix("total size is") == true)
        await render(RsyncOutputView(job: name), "rsync output", size: CGSize(width: 720, height: 420))

        let snaps = await m.snapshots(name)
        if case .success(let s) = snaps {
            check("snapshot list has latest", s.latest != nil && s.snapshots.last == s.latest)
        } else { check("snapshot list loads", false) }
        if case .success(let s) = snaps, let last = s.latest {
            let d = await m.diff(name, snapshot: last)
            if s.snapshots.count >= 2 {
                check("diff of the last backup", (try? d.get())?.from == s.snapshots.dropLast().last)
            } else {
                check("diff of the only snapshot is refused", (try? d.get()) == nil)
            }
            await render(DiffView(job: name, dest: s.dest, snapshot: last), "what changed", size: CGSize(width: 600, height: 480))
        }
        await render(SnapshotsView(job: name), "snapshots", size: CGSize(width: 680, height: 420))
        if case .success(let h) = await m.history(name) {
            check("history lists the runs, newest first", h.runs.first?.result == "ok" && h.runs.contains { $0.result == "stopped" })
        } else { check("history loads", false) }
        await render(HistoryView(job: name), "history", size: CGSize(width: 620, height: 420))

        // Verify the whole backup, as the job menu does.
        m.verifyWholeBackup(name)
        check("verify shows as running", m.runs[name]?.verifying == true)
        check("verify finishes", await wait(240) { m.runs[name] == nil })
        await m.refresh()
        check("full check finds no problems", job(m, name)?.verify?.depth == "full" && job(m, name)?.verify?.bad == 0
              && job(m, name)?.verifyPending == nil)
        check("no error after verify", m.lastErrors[name] == nil)
        await render(VerifyProblemsView(job: name, inSheet: true), "last check", size: CGSize(width: 600, height: 360))

        // Versions of a file, and restoring one into a temporary folder.
        if case .success(let v) = await m.versions(name, path: "docs/a.txt"), let newest = v.versions.first {
            check("versions of a file", v.kind == "file" && newest.size > 0)
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("dd-restore-\(getpid())")
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            let r = await m.restore(name, snapshot: newest.snapshot, path: "docs/a.txt", to: out.path)
            check("restore to a folder", (try? r.get()) == out.appendingPathComponent("a.txt").path
                  && FileManager.default.fileExists(atPath: out.appendingPathComponent("a.txt").path))
            try? FileManager.default.removeItem(at: out)
        } else { check("versions of a file load", false) }
        await render(VersionsView(target: VersionsTarget(job: name, path: "docs/a.txt")), "versions", size: CGSize(width: 560, height: 360))

        // Config editing keeps comments and rejects invalid values.
        let before = (try? String(contentsOfFile: m.configPath, encoding: .utf8)) ?? ""
        var doc = m.loadDocument()
        var jc = JobConfig(from: doc, name: name)
        jc.keepDaily = "7"
        jc.write(to: &doc)
        do { try await m.save(doc); check("save valid config", true) } catch { check("save valid config: \(error)", false) }
        let after = (try? String(contentsOfFile: m.configPath, encoding: .utf8)) ?? ""
        check("value written", JobConfig(from: IniDocument(text: after), name: name).keepDaily == "7")
        let comments = before.split(separator: "\n").filter { $0.hasPrefix("#") }
        check("comments kept", comments.allSatisfy { after.contains($0) })
        check("backup copy written", FileManager.default.fileExists(atPath: m.configPath + ".bak"))

        var bad = m.loadDocument()
        bad.set(.init(.job, name), "keep_last", "lots")
        var rejected = false
        do { try await m.save(bad) } catch { rejected = "\(error)".contains("whole number") }
        check("invalid config rejected by check", rejected)
        check("config unchanged after rejection", (try? String(contentsOfFile: m.configPath, encoding: .utf8)) == after)

        // Backups brought from another Mac: a fresh config finds and adopts
        // the backup; the app's own config already has it, so nothing changes.
        if let dest = job(m, name)?.dest {
            let volume = "/Volumes/" + (dest.split(separator: "/").dropFirst().first.map(String.init) ?? "")
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dd-adopt-\(getpid())")
            let fresh = CLI(executable: m.cliPath, config: dir.appendingPathComponent("config").path)
            let r = await fresh.run(["adopt", "--json", volume])
            let found = try? JSON.decode(AdoptReport.self, from: Data(r.stdout.utf8))
            check("adopt --json finds the backup as new",
                  found?.backups.contains { $0.job == name && $0.status == "new" && $0.sourceAvailable } == true)
            let a = await fresh.run(["adopt", volume])
            let st = await fresh.run(["status", "--json"])
            let rep = try? JSON.decode(StatusReport.self, from: Data(st.stdout.utf8))
            check("adopted job is ready in a new config", a.ok && rep?.jobs.first { $0.name == name }?.state == "ready")
            try? FileManager.default.removeItem(at: dir)
            let cfg = try? String(contentsOfFile: m.configPath, encoding: .utf8)
            await m.offerFoundBackups(on: volume)
            check("no offer for a backup already set up", (try? String(contentsOfFile: m.configPath, encoding: .utf8)) == cfg)
        }

        // The setup check finds nothing wrong with the test job.
        if case .success(let d) = await m.doctor() {
            check("doctor finds no problem with the job", !d.problems.contains { $0.job == name && $0.level != "info" })
        } else { check("doctor report loads", false) }
        await render(DoctorView(), "setup check", size: CGSize(width: 600, height: 420))

        // Pause and resume automatic backups.
        _ = await m.cli.run(["pause", "1h"])
        await m.refresh()
        check("pause shows in status", m.status?.agents.paused == true)
        _ = await m.cli.run(["resume"])
        await m.refresh()
        check("resume ends the pause", m.status?.agents.paused == false)

        if let udid = ProcessInfo.processInfo.environment["DISKDIARY_SELFTEST_IPHONE"], let dest = job(m, name)?.dest {
            await iphoneSteps(m, udid: udid, dest: URL(fileURLWithPath: dest).deletingLastPathComponent().appendingPathComponent("iphone").path)
        }
        if let device = ProcessInfo.processInfo.environment["DISKDIARY_PHOTOS_FAKE_DEVICE"], let dest = job(m, name)?.dest {
            await photoSteps(m, device: device, folder: URL(fileURLWithPath: dest).deletingLastPathComponent().appendingPathComponent("iphone-photos").path)
        }

        await render(MenuPanel(), "menu panel (after backups)")
        await render(JobsTab(), "settings: jobs", size: CGSize(width: 760, height: 1300))
        await render(KeepalivesTab(), "settings: keepalives", size: CGSize(width: 760, height: 420))
        await render(GeneralTab(), "settings: general", size: CGSize(width: 640, height: 640))
        await render(AboutTab(), "settings: about", size: CGSize(width: 640, height: 720))

        // Last: back up and eject the backup disk.
        if let dest = job(m, name)?.dest {
            m.backUp(name, eject: true)
            check("back up and eject finishes", await wait(120) { m.runs[name] == nil })
            await m.refresh()
            check("no error after back up and eject", m.lastErrors[name] == nil)
            check("backup disk ejected", !FileManager.default.fileExists(atPath: dest) && job(m, name)?.destAvailable == false)
        }
    }

    /// An iPhone job on the Finder backup selftest.zsh made: add it as
    /// New iPhone Backup… does, snapshot it, then prepare it for a restore.
    private static func iphoneSteps(_ m: AppModel, udid: String, dest: String) async {
        let ip = "iphone"
        guard case .success(let devs) = await m.iphoneDevices() else { check("iphone-devices loads", false); return }
        check("the Finder backup is offered", devs.access && devs.choices(mode: "finder").first?.udid == udid
              && devs.finder.first?.name == "Self-test iPhone")
        await render(IPhoneJobSheet(existing: [], added: { _ in }), "new iPhone backup", size: CGSize(width: 560, height: 600))
        var jc = JobConfig(name: ip)
        jc.isIPhone = true
        jc.device = udid
        jc.dest = dest
        jc.rsyncOptions = "--bwlimit=4000"
        check("the iPhone job is valid", jc.problems().isEmpty)
        var doc = m.loadDocument()
        jc.write(to: &doc)
        do { try await m.save(doc); check("save the iPhone job", true) } catch { check("save the iPhone job: \(error)", false); return }
        await m.refresh()
        if let j = job(m, ip), j.state == "uninitialised" {
            m.initialise(j)
            _ = await wait(20) { job(m, ip)?.state != "uninitialised" && !m.busyJobs.contains(ip) }
        }
        check("the iPhone job is ready", job(m, ip)?.state == "ready" && job(m, ip)?.isIPhone == true
              && job(m, ip)?.iphone?.deviceName == "Self-test iPhone" && job(m, ip)?.iphone?.encrypted == false)
        m.backUp(ip)
        check("the iPhone backup shows its step", await wait(30) { m.runs[ip]?.phase != nil })
        check("the iPhone backup finishes", await wait(120) { m.runs[ip] == nil })
        await m.refresh()
        check("the iPhone backup made a snapshot", job(m, ip)?.snapshots == 1 && m.lastErrors[ip] == nil
              && job(m, ip)?.lastResult?.result == "ok")
        await render(SnapshotsView(job: ip), "snapshots: iPhone", size: CGSize(width: 680, height: 360))
        guard let snap = job(m, ip)?.latest else { check("the iPhone job has a latest snapshot", false); return }
        // Finder still has its backup: the app asks, then moves it aside.
        m.prepareIPhoneRestore(ip, snapshot: snap)
        check("prepare for restore shows as running", m.runs[ip]?.restoring == true)
        check("prepare for restore finishes", await wait(120) { m.runs[ip] == nil && m.runs.isEmpty })
        check("prepare for restore works", m.lastErrors[ip] == nil)
        let ms = ProcessInfo.processInfo.environment["DISKDIARY_MOBILESYNC"] ?? ""
        let items = (try? FileManager.default.contentsOfDirectory(atPath: ms)) ?? []
        check("Finder's backup was moved aside, the snapshot put in its place",
              items.contains { $0.hasPrefix("\(udid) (moved aside ") }
              && FileManager.default.fileExists(atPath: "\(ms)/Backup/\(udid)/00/media"))
        await render(MenuPanel(), "menu panel (iPhone)")
    }

    /// A photo import from the fake iPhone selftest.zsh made (a folder,
    /// DISKDIARY_PHOTOS_FAKE_DEVICE): add it as New Photo Import… does,
    /// import, then import again, which deletes what the first one copied.
    private static func photoSteps(_ m: AppModel, device: String, folder: String) async {
        let ph = "iphone-photos"
        let fm = FileManager.default
        func onDevice() -> Int {
            ((try? fm.subpathsOfDirectory(atPath: device)) ?? []).filter { $0.contains("IMG_") }.count
        }
        let before = onDevice()
        await render(PhotosJobSheet(existing: [], added: { _ in }), "new photo import", size: CGSize(width: 560, height: 620))
        var pc = PhotosConfig(name: ph)
        pc.folder = folder
        pc.deleteFromDevice = true
        check("the photo import is valid", pc.problems().isEmpty)
        var doc = m.loadDocument()
        pc.write(to: &doc)
        do { try await m.save(doc); check("save the photo import", true) } catch { check("save the photo import: \(error)", false); return }
        await m.refresh()
        check("the photo import is ready", job(m, ph)?.isPhotos == true && job(m, ph)?.state == "ready"
              && job(m, ph)?.photos?.app == true && job(m, ph)?.photos?.deleteFromDevice == true)
        m.backUp(ph)
        check("the photo import shows its step", await wait(30) { m.runs[ph]?.phase != nil || m.runs[ph] == nil })
        check("the photo import finishes", await wait(60) { m.runs[ph] == nil })
        await m.refresh()
        let names = ((try? fm.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix(".") }
        check("the photos and videos are in the folder", m.lastErrors[ph] == nil && job(m, ph)?.lastResult?.result == "ok"
              && names.count == before && job(m, ph)?.photos?.imported == before
              && job(m, ph)?.photos?.deviceName == "Self-test iPhone")
        check("the first import deletes nothing from the iPhone", onDevice() == before)
        m.backUp(ph)
        check("the second photo import finishes", await wait(60) { m.runs[ph] == nil })
        await m.refresh()
        check("the second import deletes what the first one copied", onDevice() == 0 && m.lastErrors[ph] == nil
              && job(m, ph)?.lastResult?.message.contains("deleted \(before) from the iPhone") == true)
        check("the folder still has everything", ((try? fm.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix(".") }.count == before)
        await render(MenuPanel(), "menu panel (photos)")
    }

    // MARK: screens

    private static var windows: [NSWindow] = []

    /// In keep mode, open VIEW in its own titled window (cascaded) and leave it
    /// open. With a shots folder, draw it off screen and save it as NAME.png.
    private static func render<V: View>(_ view: V, _ name: String,
                                        size: CGSize? = nil) async {
        if let dir = shotsDir { await shot(view, name, size: size, dir: dir) }
        guard keep else { return }
        let host = NSHostingView(rootView: view.environment(AppModel.shared))
        // Keep the requested size; by default the window follows the view's
        // ideal size, which for wrapped text can be thousands of points tall.
        if size != nil { host.sizingOptions = [] }
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size ?? host.fittingSize),
                         styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = "self-test: \(name)"
        w.contentView = host
        if let size { w.setContentSize(size) }
        w.isReleasedWhenClosed = false
        w.setFrameTopLeftPoint(NSPoint(x: 40 + 30 * windows.count, y: 900 - 30 * windows.count))
        w.orderFrontRegardless()
        windows.append(w)
    }

    private static func shot<V: View>(_ view: V, _ name: String, size: CGSize?, dir: String) async {
        // cacheDisplay leaves out the window's own background: draw it in the view.
        let host = NSHostingView(rootView: view.environment(AppModel.shared)
            .background(Color(nsColor: .windowBackgroundColor)))
        if size != nil { host.sizingOptions = [] }
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size ?? host.fittingSize),
                         styleMask: [.titled], backing: .buffered, defer: false)
        w.contentView = host
        if let size { w.setContentSize(size) }
        w.isReleasedWhenClosed = false
        w.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        w.orderFrontRegardless()
        // Let .task load its data and the List lay out.
        try? await Task.sleep(for: .seconds(2))
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            let file = URL(fileURLWithPath: dir).appendingPathComponent(name.replacingOccurrences(of: ":", with: "") + ".png")
            try? rep.representation(using: .png, properties: [:])?.write(to: file)
        }
        // Done with it: a live off-screen window would keep following the
        // model and laying itself out (AppKit gave up on one during eject).
        w.orderOut(nil)
        w.contentView = nil
        w.close()
    }
}
