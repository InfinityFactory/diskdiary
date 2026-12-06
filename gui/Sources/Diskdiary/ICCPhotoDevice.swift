import DiskdiaryCore
import Foundation
import ImageCaptureCore
import Observation

/// An iPhone connected by USB, through ImageCaptureCore (the framework
/// Image Capture and Photos use). ImageCaptureCore calls back on the main
/// thread, so every request is made there too; the importer awaits them
/// from its own task while the main run loop turns.
final class ICCPhotoDevice: NSObject, PhotoDevice, @unchecked Sendable {
    let camera: ICCameraDevice
    private var files: [String: ICCameraFile] = [:]
    private var ready: CheckedContinuation<Void, Error>?
    /// The browser that found the camera. It keeps browsing until `close`:
    /// once a browser stops, macOS drops the devices it found, and a session
    /// can no longer be opened on them.
    private var browser: Finder?
    private var opened = false
    private var openedAt: Date?
    private var stop = false
    /// The iPhone was unplugged (or closed the session) during the import.
    private(set) var disconnected = false

    var name: String { camera.name ?? "iPhone" }
    var udid: String { ICCPhotoDevice.udid(of: camera) }
    var canDelete: Bool { camera.capabilities.contains(ICDeviceCapability.cameraDeviceCanDeleteOneFile.rawValue) }
    var iCloudPhotos: Bool { camera.iCloudPhotosEnabled }
    /// Locked, or "Trust This Computer" not answered yet.
    var restricted: Bool { camera.isAccessRestrictedAppleDevice }

    init(camera: ICCameraDevice) {
        self.camera = camera
        super.init()
        camera.delegate = self
    }

    // MARK: finding devices

    struct Found: Sendable, Equatable {
        var name: String
        var udid: String
    }

    /// The iPhones and iPads connected by USB, by name and UDID. Must run on
    /// the main thread with its run loop turning (the app, or
    /// `PhotoImportRunner`).
    @MainActor
    static func list(timeout: Double = 6) async -> [Found] {
        let finder = Finder()
        let cams = await finder.find(timeout: timeout)
        let found = cams.map { Found(name: $0.name ?? "iPhone", udid: udid(of: $0)) }
        finder.stop()
        return found
    }

    /// The connected iPhone with this UDID (any iPhone when it is empty),
    /// ready to `open`. Its browser keeps running until `close`.
    @MainActor
    static func connected(_ udid: String, timeout: Double = 6) async -> ICCPhotoDevice? {
        let finder = Finder()
        let cams = await finder.find(timeout: timeout)
        guard let cam = cams.first(where: { matches($0, udid) }) else {
            finder.stop()
            return nil
        }
        let d = ICCPhotoDevice(camera: cam)
        d.browser = finder
        return d
    }

    /// ImageCaptureCore's serial number for an iPhone is its UDID, possibly
    /// without the dash newer UDIDs have (00008110-001A…); the config keeps
    /// whatever the picker showed, and `matches` ignores the difference.
    static func udid(of d: ICDevice) -> String { d.serialNumberString ?? "" }

    static func normalized(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static func matches(_ d: ICDevice, _ udid: String) -> Bool {
        udid.isEmpty || normalized(Self.udid(of: d)) == normalized(udid)
    }

    @MainActor
    fileprivate final class Finder: NSObject, ICDeviceBrowserDelegate {
        let browser = ICDeviceBrowser()
        var found: [ICCameraDevice] = []
        var enumerated = false

        func find(timeout: Double) async -> [ICCameraDevice] {
            browser.delegate = self
            browser.browsedDeviceTypeMask = ICDeviceTypeMask(
                rawValue: ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue) ?? .camera
            browser.start()
            let end = Date(timeIntervalSinceNow: timeout)
            // Local devices are listed at once; give a just-plugged iPhone a moment more.
            while Date() < end && !(enumerated && !found.isEmpty) {
                if enumerated && Date(timeIntervalSinceNow: timeout - 2) > end { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            return found
        }

        /// Call before letting go of the Finder. The browser's delegate is
        /// `assign`: ImageCaptureCore keeps calling it (didRemove, when the
        /// devices go) after the Finder is gone, and crashed the app.
        func stop() {
            browser.delegate = nil
            browser.stop()
        }

        nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
            MainActor.assumeIsolated {
                guard let cam = device as? ICCameraDevice, cam.usbVendorID == 0x05AC,
                      cam.transportType == ICDeviceTransport.transportTypeUSB.rawValue else { return }
                if !found.contains(where: { $0 === cam }) { found.append(cam) }
            }
        }

        nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
            MainActor.assumeIsolated { found.removeAll { $0 === device } }
        }

        nonisolated func deviceBrowserDidEnumerateLocalDevices(_ browser: ICDeviceBrowser) {
            MainActor.assumeIsolated { enumerated = true }
        }
    }

    // MARK: session

    enum OpenError: LocalizedError {
        case locked, failed(String)

        var errorDescription: String? {
            switch self {
            case .locked: "the iPhone is locked: unlock it and tap Trust if it asks"
            case .failed(let why): why
            }
        }
    }

    /// ImageCaptureCore's ICReturnDeviceIsPasscodeLocked.
    static let passcodeLocked = -9943

    /// Opens a session and waits for the whole catalog. PROGRESS gets the
    /// catalog's percentage and the items listed so far; LOCKED is called
    /// once if the iPhone is locked.
    /// Throws `.locked` when the iPhone stays locked (or untrusted) for
    /// `unlockWait` seconds.
    @MainActor
    func open(unlockWait: Double = 30, stallLimit: Double = 180, locked: @escaping () -> Void = {},
              progress: @escaping (Int, Int) -> Void) async throws {
        // Originals (HEIC, HEVC) rather than JPEG/H.264 copies made on the fly.
        if camera.capabilities.contains(ICDeviceCapability.cameraDeviceSupportsHEIF.rawValue) {
            camera.mediaPresentation = .originalAssets
        }
        let unlockBy = Date(timeIntervalSinceNow: unlockWait)
        var saidLocked = false
        // A locked iPhone refuses the session: ask again until it is unlocked.
        while true {
            let err: Error? = await withCheckedContinuation { (c: CheckedContinuation<Error?, Never>) in
                camera.requestOpenSession(options: [:]) { e in c.resume(returning: e) }
            }
            guard let err else { break }
            let ns = err as NSError
            guard ns.code == Self.passcodeLocked || restricted else {
                throw OpenError.failed("\(ns.localizedDescription) (\(ns.domain) \(ns.code))")
            }
            if !saidLocked { saidLocked = true; locked() }
            if stop { throw CocoaError(.userCancelled) }
            if disconnected { throw OpenError.failed("the iPhone was disconnected") }
            if Date() > unlockBy { throw OpenError.locked }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        opened = true
        openedAt = Date()
        // The percentage may stay at 0 for a long time with a large library:
        // the number of items listed shows that the iPhone is being read.
        let ticker = Task { @MainActor [camera] in
            var last = (-1, -1)
            while !Task.isCancelled {
                let now = (Int(camera.contentCatalogPercentCompleted), camera.mediaFiles?.count ?? 0)
                if now != last { progress(now.0, now.1); last = now }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        defer { ticker.cancel() }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            ready = c
            if camera.contentCatalogPercentCompleted >= 100 && !restricted && camera.mediaFiles != nil {
                ready = nil; c.resume()
                return
            }
            Task { @MainActor in
                // Neither the percentage nor the items listed changing for
                // STALL_LIMIT seconds: the library is not being read.
                var seen = (-1, -1), changed = Date()
                while ready != nil {
                    let now = (Int(camera.contentCatalogPercentCompleted), camera.mediaFiles?.count ?? 0)
                    if now != seen { seen = now; changed = Date() }
                    if !restricted && Date().timeIntervalSince(changed) > stallLimit {
                        finish(OpenError.failed("reading the iPhone's library stopped (\(catalogSummary))")); return
                    }
                    if restricted && Date() > unlockBy { finish(OpenError.locked); return }
                    if stop { finish(CocoaError(.userCancelled)); return }
                    // In case the "catalog complete" call came before `ready` was set.
                    if camera.contentCatalogPercentCompleted >= 100 && !restricted && camera.mediaFiles != nil {
                        finish(nil); return
                    }
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
            }
        }
    }

    /// For the job log: how far reading the iPhone's library got.
    @MainActor
    var catalogSummary: String {
        let secs = openedAt.map { Int(Date().timeIntervalSince($0)) } ?? 0
        return "iPhone library: \(camera.contentCatalogPercentCompleted)% read, "
            + "\(camera.mediaFiles?.count ?? 0) items listed, after \(secs) s; "
            + "session open: \(opened ? "yes" : "no"), restricted: \(restricted ? "yes" : "no"), "
            + "locked: \(camera.isLocked ? "yes" : "no")"
    }

    @MainActor
    private func finish(_ error: Error?) {
        guard let c = ready else { return }
        ready = nil
        if let error { c.resume(throwing: error) } else { c.resume() }
    }

    @MainActor
    func close() async {
        defer {
            // Both delegates are `assign`: clear them before this object goes.
            camera.delegate = nil
            browser?.stop()
            browser = nil
        }
        guard opened else { return }
        opened = false
        let _: Void = await withCheckedContinuation { c in
            camera.requestCloseSession(options: [:]) { _ in c.resume() }
        }
    }

    // MARK: PhotoDevice

    func items() async throws -> [PhotoItem] {
        await MainActor.run {
            var out: [PhotoItem] = []
            var seen: [String: Int] = [:]
            for case let f as ICCameraFile in camera.mediaFiles ?? [] {
                let name = f.name ?? "untitled"
                let folder = f.parentFolder?.name ?? ""
                var id = "\(folder)/\(name)"
                if let n = seen[id] { seen[id] = n + 1; id += "#\(n + 1)" } else { seen[id] = 1 }
                files[id] = f
                // creationDate is the date taken for an iPhone's files.
                let date = f.creationDate ?? f.exifCreationDate ?? f.fileCreationDate
                out.append(PhotoItem(id: id, name: name, folder: folder, size: Int64(f.fileSize), date: date))
            }
            return out
        }
    }

    func download(_ item: PhotoItem, into dir: URL) async throws -> URL {
        let saveAs = UUID().uuidString + "-" + item.name
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<URL, Error>) in
            DispatchQueue.main.async { [self] in
                guard !stop else { c.resume(throwing: CocoaError(.userCancelled)); return }
                guard !disconnected else { c.resume(throwing: CocoaError(.fileReadNoSuchFile)); return }
                guard let f = files[item.id] else { c.resume(throwing: CocoaError(.fileNoSuchFile)); return }
                let options: [ICDownloadOption: Any] = [
                    .downloadsDirectoryURL: dir,
                    .saveAsFilename: saveAs,
                    .overwrite: true,
                    .sidecarFiles: false,
                ]
                let p = f.requestDownload(options: options) { name, error in
                    if let error { c.resume(throwing: error); return }
                    c.resume(returning: dir.appendingPathComponent(name ?? saveAs))
                }
                if p == nil { c.resume(throwing: CocoaError(.fileReadUnknown)) }
            }
        }
    }

    func delete(_ items: [PhotoItem]) async throws -> Set<String> {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Set<String>, Error>) in
            DispatchQueue.main.async { [self] in
                var ids: [ObjectIdentifier: String] = [:]
                var list: [ICCameraItem] = []
                for it in items { if let f = files[it.id] { ids[ObjectIdentifier(f)] = it.id; list.append(f) } }
                guard !list.isEmpty else { c.resume(returning: []); return }
                let p = camera.requestDeleteFiles(list, deleteFailed: { _ in }) { result, error in
                    let ok = result[.successful] ?? []
                    let gone = Set(ok.compactMap { ids[ObjectIdentifier($0)] })
                    if gone.isEmpty, let error { c.resume(throwing: error) } else { c.resume(returning: gone) }
                }
                if p == nil { c.resume(throwing: CocoaError(.fileWriteUnknown)) }
            }
        }
    }

    func cancel() {
        DispatchQueue.main.async { [self] in
            stop = true
            camera.cancelDownload()
        }
    }
}

extension ICCPhotoDevice: ICCameraDeviceDelegate {
    func didRemove(_ device: ICDevice) {
        disconnected = true
        MainActor.assumeIsolated { finish(OpenError.failed("the iPhone was disconnected")) }
    }
    func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {}
    func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {
        if opened { disconnected = true }
    }
    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        MainActor.assumeIsolated { if !restricted { finish(nil) } }
    }
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {
        // Unlocked: the catalog follows, then deviceDidBecomeReady.
        MainActor.assumeIsolated {
            if camera.contentCatalogPercentCompleted >= 100 && camera.mediaFiles != nil { finish(nil) }
        }
    }
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    func cameraDevice(_ cameraDevice: ICCameraDevice, shouldGetThumbnailOf item: ICCameraItem) -> Bool { false }
    func cameraDevice(_ cameraDevice: ICCameraDevice, shouldGetMetadataOf item: ICCameraItem) -> Bool { false }
}

/// The iPhones connected by USB right now, kept up to date for the menu, so
/// a photo import's Import Now is offered only when its iPhone is there.
/// Only lists devices: it opens no session, so the iPhone is not asked
/// anything.
@MainActor @Observable
final class ConnectedIPhones {
    static let shared = ConnectedIPhones()

    /// Normalized UDIDs of the connected iPhones and iPads.
    private(set) var udids: Set<String> = []
    /// The first listing has arrived: before it, nothing is known.
    private(set) var known = false
    @ObservationIgnored private var watcher: Watcher?

    /// Starts watching (once); called when a photo import is shown.
    func start() {
        guard watcher == nil, !SelfTest.active else { return }
        let w = Watcher()
        watcher = w
        w.start()
        // Should ImageCaptureCore never say it has listed the local devices,
        // what it has found by then is the answer.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            ConnectedIPhones.shared.enumerated()
        }
    }

    /// The iPhone of a photo import is connected (any iPhone when `udid` is
    /// empty). True while that is not known yet, and in the self-test.
    func isConnected(_ udid: String) -> Bool {
        if SelfTest.active || !known { return true }
        return udid.isEmpty ? !udids.isEmpty : udids.contains(ICCPhotoDevice.normalized(udid))
    }

    fileprivate func update(_ cams: [ICCameraDevice]) {
        let now = Set(cams.map { ICCPhotoDevice.normalized(ICCPhotoDevice.udid(of: $0)) })
        if now != udids { udids = now }
    }

    fileprivate func enumerated() { if !known { known = true } }

    /// Never let go (the app keeps it): ImageCaptureCore's delegate is
    /// `assign`, see Finder.stop.
    @MainActor
    private final class Watcher: NSObject, ICDeviceBrowserDelegate {
        let browser = ICDeviceBrowser()
        var cams: [ICCameraDevice] = []

        func start() {
            browser.delegate = self
            browser.browsedDeviceTypeMask = ICDeviceTypeMask(
                rawValue: ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue) ?? .camera
            browser.start()
        }

        nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
            MainActor.assumeIsolated {
                guard let cam = device as? ICCameraDevice, cam.usbVendorID == 0x05AC,
                      cam.transportType == ICDeviceTransport.transportTypeUSB.rawValue else { return }
                if !cams.contains(where: { $0 === cam }) { cams.append(cam) }
                ConnectedIPhones.shared.update(cams)
            }
        }

        nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
            MainActor.assumeIsolated {
                cams.removeAll { $0 === device }
                ConnectedIPhones.shared.update(cams)
            }
        }

        nonisolated func deviceBrowserDidEnumerateLocalDevices(_ browser: ICDeviceBrowser) {
            MainActor.assumeIsolated { ConnectedIPhones.shared.enumerated() }
        }
    }
}
