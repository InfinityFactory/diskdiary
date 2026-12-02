import Foundation

/// A PhotoDevice made of a folder, for tests: ROOT/100APPLE/IMG_0001.HEIC
/// and so on. The date taken is each file's modification date. Used by
/// core-checks, and by `DiskDiary --import-photos` when
/// DISKDIARY_PHOTOS_FAKE_DEVICE names such a folder (tests/run-tests.zsh,
/// gui/selftest.zsh), so the whole import runs without an iPhone.
public final class FolderPhotoDevice: PhotoDevice, @unchecked Sendable {
    public let root: URL
    public var name: String
    public var udid: String
    public var canDelete = true
    public var iCloudPhotos = false
    /// Names whose download fails.
    public var failing: Set<String> = []
    /// Seconds each download takes (to test Stop).
    public var delay: Double = 0
    public private(set) var downloads = 0
    public private(set) var deleted: [String] = []
    private var stop = false

    public init(root: URL, name: String = "Test iPhone", udid: String = "FAKE-0001") {
        self.root = root; self.name = name; self.udid = udid
    }

    #if DD_TESTHOOKS
    /// From the environment of `DiskDiary --import-photos`, nil when not set.
    /// DISKDIARY_PHOTOS_FAKE_{NAME,UDID,ICLOUD,NODELETE,FAIL,DELAY} adjust it.
    /// Test builds only (see TestHooks).
    public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> FolderPhotoDevice? {
        guard let p = env["DISKDIARY_PHOTOS_FAKE_DEVICE"], !p.isEmpty else { return nil }
        let d = FolderPhotoDevice(root: URL(fileURLWithPath: p),
                                  name: env["DISKDIARY_PHOTOS_FAKE_NAME"] ?? "Test iPhone",
                                  udid: env["DISKDIARY_PHOTOS_FAKE_UDID"] ?? "FAKE-0001")
        d.iCloudPhotos = env["DISKDIARY_PHOTOS_FAKE_ICLOUD"] == "1"
        d.canDelete = env["DISKDIARY_PHOTOS_FAKE_NODELETE"] != "1"
        d.failing = Set((env["DISKDIARY_PHOTOS_FAKE_FAIL"] ?? "").split(separator: ",").map(String.init))
        d.delay = Double(env["DISKDIARY_PHOTOS_FAKE_DELAY"] ?? "") ?? 0
        return d
    }
    #endif

    public func items() async throws -> [PhotoItem] {
        let fm = FileManager.default
        var out: [PhotoItem] = []
        let folders = (try? fm.contentsOfDirectory(atPath: root.path))?.filter { !$0.hasPrefix(".") }.sorted() ?? []
        for f in folders {
            let dir = root.appendingPathComponent(f)
            for n in ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() where !n.hasPrefix(".") {
                let p = dir.appendingPathComponent(n).path
                guard let a = try? fm.attributesOfItem(atPath: p), a[.type] as? FileAttributeType == .typeRegular else { continue }
                out.append(PhotoItem(id: "\(f)/\(n)", name: n, folder: f,
                                     size: (a[.size] as? NSNumber)?.int64Value ?? 0,
                                     date: a[.modificationDate] as? Date))
            }
        }
        return out
    }

    public func download(_ item: PhotoItem, into dir: URL) async throws -> URL {
        if delay > 0 {
            let end = Date().addingTimeInterval(delay)
            while Date() < end && !stop { try await Task.sleep(nanoseconds: 50_000_000) }
            if stop { throw CocoaError(.userCancelled) }
        }
        if failing.contains(item.name) { throw CocoaError(.fileReadUnknown) }
        let to = dir.appendingPathComponent(UUID().uuidString + "-" + item.name)
        try FileManager.default.copyItem(at: root.appendingPathComponent(item.id), to: to)
        downloads += 1
        return to
    }

    public func delete(_ items: [PhotoItem]) async throws -> Set<String> {
        var gone: Set<String> = []
        for it in items where (try? FileManager.default.removeItem(at: root.appendingPathComponent(it.id))) != nil {
            gone.insert(it.id)
            deleted.append(it.id)
        }
        return gone
    }

    public func cancel() { stop = true }
}
