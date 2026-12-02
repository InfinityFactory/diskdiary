import AppKit
import DiskdiaryCore
import Foundation

/// `DiskDiary --import-photos JOB` imports the photos and videos of the
/// `[photos JOB]` section from an iPhone connected by USB. The diskdiary
/// command starts it (`diskdiary run JOB`, the launchd agents through
/// `--cli`), shows its `diskdiary-phase:` lines and reads the
/// `diskdiary-photos-result:` line it ends with. The config is
/// DISKDIARY_CONFIG, else ~/.config/diskdiary/config.
/// DISKDIARY_PHOTOS_FAKE_DEVICE replaces the iPhone with a folder (test builds only).
enum PhotoImportRunner {
    private final class State: @unchecked Sendable {
        var done = false
        var code: Int32 = 0
        var importer: PhotoImporter?
        var device: PhotoDevice?
        var stop = false
    }

    static func say(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }

    static func phase(_ text: String) { say("diskdiary-phase: " + text) }

    static func result(_ r: String, _ code: String, _ msg: String, device: String = "") {
        say(PhotoImportResult.resultLine(r, code: code, device: device, message: msg))
    }

    static func run(_ args: [String]) -> Never {
        guard args.count == 1, let job = args.first, !job.isEmpty else {
            FileHandle.standardError.write(Data("usage: DiskDiary --import-photos JOB\n".utf8))
            exit(2)
        }
        let env = ProcessInfo.processInfo.environment
        let path = env["DISKDIARY_CONFIG"].flatMap { $0.isEmpty ? nil : $0 }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/diskdiary/config").path
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
            result("failed", "photos_failed", "cannot read the config \(path)"); exit(1)
        }
        let doc = IniDocument(text: text)
        let cfg = PhotosConfig(from: doc, name: job)
        guard doc.value(IniDocument.SectionID(.photos, job), "folder") != nil, !cfg.folder.isEmpty else {
            result("failed", "photos_failed", "there is no [photos \(job)] with a folder in \(path)"); exit(1)
        }
        let settings = PhotoImportSettings(folder: URL(fileURLWithPath: cfg.folderPath),
                                           byYear: cfg.byYear, deleteFromDevice: cfg.deleteFromDevice,
                                           compareContents: cfg.compareContents)

        // A real (if invisible) app: ImageCaptureCore talks to the device
        // through the main run loop, and macOS may need to ask about access.
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()

        let state = State()
        var sources: [DispatchSourceSignal] = []
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            s.setEventHandler {
                state.stop = true
                state.importer?.cancel()
                state.device?.cancel()
            }
            s.resume()
            sources.append(s)
        }

        Task { @MainActor in
            state.code = await importPhotos(cfg: cfg, settings: settings, env: env, state: state)
            state.done = true
        }
        while !state.done { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1)) }
        _ = sources
        exit(state.code)
    }

    @MainActor
    private static func importPhotos(cfg: PhotosConfig, settings: PhotoImportSettings,
                                     env: [String: String], state: State) async -> Int32 {
        let device: PhotoDevice
        var icc: ICCPhotoDevice?
        // The test stand-in for the iPhone reads a folder with the app's
        // permissions: only a folder in the temporary folder, as the tests make.
        #if DD_TESTHOOKS
        let fake = FolderPhotoDevice.fromEnvironment(env).flatMap { TestHooks.inTemp($0.root.path) ? $0 : nil }
        #else
        let fake: FolderPhotoDevice? = nil
        #endif
        if let fake {
            guard cfg.device.isEmpty || ICCPhotoDevice.normalized(cfg.device) == ICCPhotoDevice.normalized(fake.udid),
                  FileManager.default.fileExists(atPath: fake.root.path) else {
                result("waiting", "photos_not_connected", notConnected(cfg)); return 0
            }
            device = fake
        } else {
            phase("Looking for the iPhone")
            guard let d = await ICCPhotoDevice.connected(cfg.device) else {
                result("waiting", "photos_not_connected", notConnected(cfg)); return 0
            }
            icc = d
            state.device = d
            if d.restricted { phase("Waiting for the iPhone to be unlocked") }
            do {
                try await d.open(locked: { phase("Waiting for the iPhone to be unlocked") }) { pct, items in
                    phase("Reading the iPhone's library \(pct)%" + (items > 0 ? " (\(items) items)" : ""))
                }
                say(d.catalogSummary)
            } catch ICCPhotoDevice.OpenError.locked {
                say(d.catalogSummary)
                await d.close()
                result("waiting", "photos_locked",
                       "unlock \(d.name) and tap Trust if it asks, then import again", device: d.name)
                return 0
            } catch {
                say(d.catalogSummary)
                await d.close()
                if state.stop { result("stopped", "stopped", "stopped before importing", device: d.name); return 0 }
                result("failed", "photos_failed", "cannot open \(d.name): \(error.localizedDescription)", device: d.name)
                return 1
            }
            device = d
        }
        state.device = device

        let importer = PhotoImporter(settings: settings, device: device, progress: { phase($0) })
        state.importer = importer
        if state.stop { importer.cancel() }
        let outcome: Result<PhotoImportResult, Error>
        do {
            outcome = .success(try await Task.detached { try await importer.run() }.value)
        } catch {
            outcome = .failure(error)
        }
        await icc?.close()
        switch outcome {
        case .success(let r):
            if icc?.disconnected == true && !r.stopped {
                let msg = "\(device.name) was disconnected during the import" + (r.imported > 0 ? " (\(r.summary))" : "")
                say(PhotoImportResult.resultLine("failed", code: "photos_disconnected", imported: r.imported,
                                                 bytes: r.importedBytes, deleted: r.deleted, device: device.name,
                                                 message: msg, listed: r.listed))
                return 1
            }
            say(r.resultLine(device: device.name))
            return 0
        case .failure(let e):
            let code = (e as? PhotoImportError).map { if case .badList = $0 { "photos_bad_list" } else { "write_error" } } ?? "photos_failed"
            result("failed", code, e.localizedDescription, device: device.name)
            return 1
        }
    }

    private static func notConnected(_ cfg: PhotosConfig) -> String {
        cfg.device.isEmpty ? "no iPhone is connected by cable" : "the iPhone is not connected by cable"
    }
}
