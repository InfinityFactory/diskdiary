import CryptoKit
import Foundation

// Importing photos and videos from an iPhone (`[photos NAME]` in the config).
// The device sits behind PhotoDevice: the app implements it with
// ImageCaptureCore, core-checks with a fake. Everything that decides what is
// copied, under which name, and what may be deleted from the device is here.

/// One photo or video on the device.
public struct PhotoItem: Sendable, Equatable, Hashable {
    /// The device adapter's handle for the item (opaque here).
    public var id: String
    /// Its name on the device, e.g. IMG_0001.HEIC.
    public var name: String
    /// The device folder it is in, e.g. 100APPLE (not part of the key: it can change).
    public var folder: String
    public var size: Int64
    /// When the photo or video was taken.
    public var date: Date?

    public init(id: String, name: String, folder: String, size: Int64, date: Date?) {
        self.id = id; self.name = Self.safeName(name); self.folder = folder; self.size = size; self.date = date
    }

    /// The device's name for a file, made safe to use as one file name in
    /// the import folder: no "/" (a camera could report "../x"), no control
    /// characters, never "", "." or "..".
    public static func safeName(_ name: String) -> String {
        var s = String(String.UnicodeScalarView(name.unicodeScalars.map { u in
            u == "/" || u == ":" ? "_" : u
        }.filter { $0.properties.generalCategory != .control }))
        s = s.trimmingCharacters(in: .whitespaces)
        if s.isEmpty || s == "." || s == ".." { s = "untitled" }
        if s.hasPrefix(".") { s = "_" + s.dropFirst() }
        return s
    }

    /// How the imported list knows the item: name on the device, date taken and size.
    public var key: String { "\(name)|\(date.map { Int($0.timeIntervalSince1970.rounded(.down)) } ?? 0)|\(size)" }

    var baseName: String { (name as NSString).deletingPathExtension }
    var ext: String { (name as NSString).pathExtension }

    /// The Live Photo pair: the photo and its video share folder and base name.
    var pairKey: String { "\(folder)/\(baseName)".lowercased() }

    /// The asset on the iPhone: a Live Photo pair together with its edited
    /// version (IMG_E0001.HEIC, IMG_E0001.MOV). Deleting one file of an asset
    /// can delete the whole asset, so they are only deleted together.
    var assetKey: String {
        var b = baseName
        if let r = b.range(of: #"_E(?=[0-9]+$)"#, options: .regularExpression) { b.replaceSubrange(r, with: "_") }
        return "\(folder)/\(b)".lowercased()
    }
}

/// The device side, as the importer needs it.
public protocol PhotoDevice: AnyObject {
    /// The device's name, e.g. "Anna's iPhone".
    var name: String { get }
    var udid: String { get }
    /// The device lets files be deleted.
    var canDelete: Bool { get }
    /// iCloud Photos is on (deleting deletes from iCloud too), when known.
    var iCloudPhotos: Bool { get }
    /// The photos and videos on the device, once its catalog is complete.
    func items() async throws -> [PhotoItem]
    /// Download ITEM into DIR under any name; returns the file.
    func download(_ item: PhotoItem, into dir: URL) async throws -> URL
    /// Delete ITEMS from the device; returns the ids that were deleted.
    func delete(_ items: [PhotoItem]) async throws -> Set<String>
    /// Stop a download in progress (after Stop).
    func cancel()
}

/// The list of what was imported, `.diskdiary-photos.json` in the folder.
public struct ImportedList: Codable, Sendable, Equatable {
    public static let fileName = ".diskdiary-photos.json"

    public struct Entry: Codable, Sendable, Equatable {
        public var key: String
        /// Name on the device.
        public var name: String
        /// Date taken (epoch), nil when the device gave none.
        public var taken: Int?
        public var size: Int64
        public var device: String
        /// Where it was saved, relative to the folder.
        public var saved: String
        /// When it was imported (epoch).
        public var imported: Int
        /// The import run that saved it.
        public var run: String
        /// SHA-256 of the saved file, read back from the disk after saving.
        /// nil when the quick check took a file already in the folder (same
        /// name, size and date taken) as its copy: compared before deleting.
        public var sha256: String?
        /// The device item (its id) whose own bytes were found equal to the
        /// saved file; nil while no download of it was compared.
        public var item: String?
        /// When it was deleted from the device (epoch), nil while it is there.
        public var deletedFromDevice: Int?

        public init(key: String, name: String, taken: Int?, size: Int64, device: String, saved: String,
                    imported: Int, run: String, sha256: String?, item: String? = nil, deletedFromDevice: Int? = nil) {
            self.key = key; self.name = name; self.taken = taken; self.size = size; self.device = device
            self.saved = saved; self.imported = imported; self.run = run; self.sha256 = sha256
            self.item = item; self.deletedFromDevice = deletedFromDevice
        }
    }

    public var version = 1
    public var items: [Entry] = []

    public init() {}

    public static func url(in folder: URL) -> URL { folder.appendingPathComponent(fileName) }

    /// The list in FOLDER; empty when there is none yet. Throws when it can't be read.
    /// An entry saved outside the folder (an absolute path, a "..") counts as
    /// not imported: the list is on a disk someone else may have written.
    public static func load(from folder: URL) throws -> ImportedList {
        let u = url(in: folder)
        guard FileManager.default.fileExists(atPath: u.path) else { return ImportedList() }
        var l: ImportedList
        do {
            l = try JSONDecoder().decode(ImportedList.self, from: Data(contentsOf: u))
        } catch {
            throw PhotoImportError.badList(u.path)
        }
        l.items.removeAll { !isInsideFolder($0.saved) }
        return l
    }

    /// PATH names a file inside the folder: relative, without "..".
    public static func isInsideFolder(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.contains("\0")
            && !path.split(separator: "/", omittingEmptySubsequences: false).contains("..")
    }

    /// Written to a new file of its own first (never through a link left
    /// there), then renamed over the list, so an interruption never leaves half a list.
    public func save(to folder: URL) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        let data = try e.encode(self)
        let u = Self.url(in: folder)
        let tmp = folder.appendingPathComponent("\(Self.fileName).\(UUID().uuidString).tmp").path
        let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try h.write(contentsOf: data)
            try h.close()
        } catch {
            unlink(tmp)
            throw error
        }
        // rename replaces a link at the list's name; it does not follow it.
        guard rename(tmp, u.path) == 0 else {
            let err = errno
            unlink(tmp)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }
    }
}

public enum PhotoImportError: Error, Equatable, LocalizedError {
    case badList(String)
    case folder(String)

    public var errorDescription: String? {
        switch self {
        case .badList(let p): "the list of imported photos can't be read: \(p). Move it away to import everything again."
        case .folder(let m): m
        }
    }
}

public struct PhotoImportSettings: Sendable, Equatable {
    public var folder: URL
    public var byYear: Bool
    public var deleteFromDevice: Bool
    /// compare_contents: download an item even when a file with its name,
    /// size and date taken is already in the folder, and compare the bytes.
    public var compareContents: Bool

    public init(folder: URL, byYear: Bool = false, deleteFromDevice: Bool = false, compareContents: Bool = false) {
        self.folder = folder; self.byYear = byYear; self.deleteFromDevice = deleteFromDevice
        self.compareContents = compareContents
    }
}

public struct PhotoImportResult: Sendable, Equatable {
    /// Photos and videos on the device.
    public var found = 0
    /// Skipped: in the imported list already.
    public var alreadyImported = 0
    /// New files saved in the folder.
    public var imported = 0
    public var importedBytes: Int64 = 0
    /// Already in the folder under the same name and identical (or, by the
    /// quick check, with the same size and date taken): recorded, not copied again.
    public var adopted = 0
    /// The same photo as another item on the device (same name, date taken
    /// and size: a duplicate in its library), recorded with that item's file.
    public var duplicates = 0
    /// "IMG_0001.HEIC: why", for items that could not be imported.
    public var failed: [String] = []
    /// Deleted from the device (delete_from_device).
    public var deleted = 0
    /// Why items imported earlier were kept on the device.
    public var kept: [String] = []
    /// Advice for the user (Keep Originals, iCloud Optimise Storage).
    public var notes: [String] = []
    public var stopped = false
    /// Items in the imported list afterwards.
    public var listed = 0

    public init() {}

    /// ok, warnings or stopped.
    public var outcome: String {
        if stopped { return "stopped" }
        return failed.isEmpty && kept.isEmpty ? "ok" : "warnings"
    }

    /// "imported 12 photos and videos (34.5 MB); deleted 30 from the iPhone"
    public var summary: String {
        var parts: [String] = []
        if imported > 0 {
            parts.append("imported \(imported) \(imported == 1 ? "photo or video" : "photos and videos") (\(Self.size(importedBytes)))")
        } else {
            parts.append(stopped ? "nothing imported" : "nothing new on the iPhone")
        }
        if adopted > 0 { parts.append("\(adopted) already in the folder") }
        if duplicates > 0 { parts.append("\(duplicates) \(duplicates == 1 ? "duplicate" : "duplicates") on the iPhone, saved once") }
        if !failed.isEmpty { parts.append("\(failed.count) could not be copied (first: \(failed[0]))") }
        if deleted > 0 { parts.append("deleted \(deleted) from the iPhone") }
        if !kept.isEmpty { parts.append("\(kept.count) kept on the iPhone (\(kept[0]))") }
        if stopped { parts.append("stopped; the rest is imported next time") }
        return parts.joined(separator: "; ")
    }

    /// The line `DiskDiary --import-photos` ends with, read by the diskdiary command:
    /// `diskdiary-photos-result: RESULT CODE IMPORTED BYTES DELETED DEVICE MESSAGE NOTE LISTED` (tab-separated).
    public func resultLine(device: String) -> String {
        let code = !failed.isEmpty ? "photos_partial" : (!kept.isEmpty ? "photos_kept" : "")
        return Self.resultLine(outcome, code: code, imported: imported, bytes: importedBytes, deleted: deleted,
                               device: device, message: summary, note: notes.joined(separator: " "), listed: listed)
    }

    public static func resultLine(_ result: String, code: String, imported: Int = 0, bytes: Int64 = 0, deleted: Int = 0,
                                  device: String = "", message: String, note: String = "", listed: Int = 0) -> String {
        let fields = [result, code, String(imported), String(bytes), String(deleted), device, message, note, String(listed)]
            .map { $0.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ") }
        return "diskdiary-photos-result: " + fields.joined(separator: "\t")
    }

    static func size(_ b: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }
}

/// Copies new items from a PhotoDevice into the folder.
public final class PhotoImporter: @unchecked Sendable {
    public static let incoming = ".diskdiary-incoming"

    let settings: PhotoImportSettings
    let device: PhotoDevice
    let now: () -> Date
    let progress: (String) -> Void
    let runID: String
    private let lock = NSLock()
    private var _cancelled = false
    /// How often the list is saved while importing (a stopped run then re-imports little).
    var saveEvery = 25
    /// The folders' files by name (see FolderIndex), read once per import.
    private var indexes: [String: FolderIndex] = [:]
    /// How many items the device lists with each key. Items that share one
    /// (a duplicate in the library, or another photo with the same name,
    /// size and date) are told apart only by their bytes.
    private var listed: [String: Int] = [:]

    public init(settings: PhotoImportSettings, device: PhotoDevice, now: @escaping () -> Date = Date.init,
                progress: @escaping (String) -> Void = { _ in }) {
        self.settings = settings
        self.device = device
        self.now = now
        self.progress = progress
        runID = UUID().uuidString
    }

    public var cancelled: Bool { lock.withLock { _cancelled } }

    /// Stop after the current item (Stop, launchd's SIGTERM).
    public func cancel() {
        lock.withLock { _cancelled = true }
        device.cancel()
    }

    var fm: FileManager { .default }
    var folder: URL { settings.folder }

    public func run() async throws -> PhotoImportResult {
        var result = PhotoImportResult()
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw PhotoImportError.folder("cannot create \(folder.path): \(error.localizedDescription)")
        }
        let incoming = folder.appendingPathComponent(Self.incoming)
        try? fm.removeItem(at: incoming)   // left by a run that was stopped
        do {
            try fm.createDirectory(at: incoming, withIntermediateDirectories: true)
        } catch {
            throw PhotoImportError.folder("cannot write to \(folder.path): \(error.localizedDescription)")
        }
        defer { try? fm.removeItem(at: incoming) }

        var list = try ImportedList.load(from: folder)
        // Files some item in the list was saved as: never taken for another photo.
        var claims = Self.claims(list.items)

        progress("Reading the iPhone's library")
        let items = try await device.items()
        result.found = items.count
        listed = Dictionary(items.map { ($0.key, 1) }, uniquingKeysWith: +)

        // An item counts as imported when the list has an entry still on the
        // device for each item with its key. With fewer, one of them is new,
        // and only their bytes can tell which: they all go through the import
        // again, which compares them with the copies there.
        var onDevice: [String: Int] = [:]
        for e in list.items where e.deletedFromDevice == nil { onDevice[e.key, default: 0] += 1 }
        func imported(_ it: PhotoItem) -> Bool { onDevice[it.key, default: 0] >= listed[it.key, default: 0] }
        // What may be deleted is decided before anything is copied: only
        // items an earlier import saved, never one from this run.
        let earlier = items.filter(imported)
        let fresh = items.filter { !imported($0) }
        result.alreadyImported = items.count - fresh.count
        result.notes = notes(for: items)

        // Group the new items by Live Photo pair, oldest first.
        var groups: [[PhotoItem]] = []
        var index: [String: Int] = [:]
        for it in fresh.sorted(by: Self.oldestFirst) {
            if let g = index[it.pairKey] { groups[g].append(it) } else { index[it.pairKey] = groups.count; groups.append([it]) }
        }

        var sinceSave = 0
        for (n, group) in groups.enumerated() {
            if cancelled { result.stopped = true; break }
            let pct = groups.count > 0 ? n * 100 / groups.count : 0
            progress("Importing \(n + 1) of \(groups.count) \(pct)%")
            let entries = await importGroup(group, incoming: incoming, claims: claims, result: &result)
            for e in entries {
                list.items.append(e)
                claims[e.saved, default: []].insert(e.key)
            }
            sinceSave += 1
            if sinceSave >= saveEvery { try list.save(to: folder); sinceSave = 0 }
        }
        if cancelled { result.stopped = true }
        try list.save(to: folder)
        result.listed = list.items.count

        if settings.deleteFromDevice && !result.stopped && !earlier.isEmpty {
            progress("Checking the copies before deleting from the iPhone")
            try await deleteEarlier(earlier, all: items, list: &list, incoming: incoming, result: &result)
            try list.save(to: folder)
        }
        return result
    }

    static func oldestFirst(_ a: PhotoItem, _ b: PhotoItem) -> Bool {
        let da = a.date ?? .distantPast, db = b.date ?? .distantPast
        if da != db { return da < db }
        return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }

    func notes(for items: [PhotoItem]) -> [String] {
        var n: [String] = []
        let exts = items.map { $0.ext.lowercased() }
        let jpg = exts.filter { $0 == "jpg" || $0 == "jpeg" }.count
        let heic = exts.filter { $0 == "heic" || $0 == "heif" }.count
        if jpg >= 10 && heic == 0 {
            n.append("The photos arrive as JPEG. To get the original HEIC, HEVC and ProRAW files, set Settings → Photos → Transfer to Mac or PC to Keep Originals on the iPhone.")
        }
        if device.iCloudPhotos {
            n.append("iCloud Photos is on: with Optimise iPhone Storage only the photos stored on the iPhone can be copied. Choose Download and Keep Originals on the iPhone to import everything.")
        }
        return n
    }

    // MARK: import

    /// Import the files of one Live Photo pair (or one single item). Each file
    /// is handled on its own, as Image Capture does: a pair split across names
    /// in the folder stays as it is. Returns the entries for the list.
    func importGroup(_ group: [PhotoItem], incoming: URL, claims: [String: Set<String>] = [:],
                     result: inout PhotoImportResult) async -> [ImportedList.Entry] {
        var claims = claims
        var dir = folder
        // The year of the first file, so a pair stays in one year's folder.
        if settings.byYear, let d = group.compactMap(\.date).first {
            dir = folder.appendingPathComponent(String(Calendar.current.component(.year, from: d)))
        }
        do { try fm.createDirectory(at: dir, withIntermediateDirectories: true) } catch {
            for m in group { result.failed.append("\(m.name): cannot create \(dir.path)") }
            return []
        }
        var entries: [ImportedList.Entry] = []
        for m in group {
            if cancelled { break }
            if let e = await importItem(m, dir: dir, incoming: incoming, claims: claims, result: &result) {
                entries.append(e)
                claims[e.saved, default: []].insert(e.key)
            }
        }
        return entries
    }

    /// One file. A copy already in DIR under its name or a numbered one
    /// ("IMG_0001 1.HEIC") is taken as the copy: by the quick check (same
    /// size and date taken) without downloading, unless compare_contents,
    /// otherwise when the download is identical. Else the download is saved
    /// under the first free name. A file another item was saved as is taken
    /// only for a duplicate of that item (same name, date taken and size).
    func importItem(_ m: PhotoItem, dir: URL, incoming: URL, claims: [String: Set<String>],
                    result: inout PhotoImportResult) async -> ImportedList.Entry? {
        let existing = existingCopies(of: m, in: dir, claims: claims)
        func took(_ u: URL) {
            if claims[relative(u)] != nil { result.duplicates += 1 } else { result.adopted += 1 }
        }
        // Not for an item that shares its key with another (it could be
        // either), nor for a file the list already gives to an item.
        if !settings.compareContents, listed[m.key, default: 1] <= 1,
           let u = existing.first(where: { claims[relative($0)] == nil && sameSizeAndDate($0, m) }) {
            took(u)
            return entry(m, saved: u, sha256: nil)
        }
        let temp: URL
        do { temp = try await device.download(m, into: incoming) } catch {
            if !cancelled { result.failed.append("\(m.name): \(error.localizedDescription)") }
            return nil
        }
        defer { try? fm.removeItem(at: temp) }
        // A stopped download is not saved: it is imported next time.
        if cancelled { return nil }
        let size = (try? fm.attributesOfItem(atPath: temp.path)[.size] as? NSNumber)?.int64Value ?? -1
        guard size == m.size || m.size <= 0 else {
            result.failed.append("\(m.name): the copy has \(size) bytes instead of \(m.size)")
            return nil
        }
        do {
            let target: URL
            if let same = existing.first(where: { Self.identical($0, temp) }) {
                // Copied before (by Image Capture, by hand, or by an import whose list was lost),
                // or a duplicate of an item already saved: keep that file.
                target = same
                took(same)
            } else {
                guard let free = freeName(m, in: dir) else {
                    result.failed.append("\(m.name): no free name in \(dir.path)")
                    return nil
                }
                target = free
                try save(temp, m, to: target, result: &result)
            }
            // Read back from the disk: this is what a later deletion compares with.
            return entry(m, saved: target, sha256: try Self.sha256(target))
        } catch {
            result.failed.append("\(m.name): \(error.localizedDescription)")
            return nil
        }
    }

    /// The files in DIR that may be ITEM's copy: its name, then its numbered
    /// names in order, never a file the list gives to another photo. A file
    /// given to items with ITEM's key (a duplicate in the device's library:
    /// same name, date taken and size) may be shared.
    func existingCopies(of item: PhotoItem, in dir: URL, claims: [String: Set<String>]) -> [URL] {
        index(of: dir).files(base: item.baseName, ext: item.ext)
            .map { dir.appendingPathComponent($0) }
            .filter { claims[relative($0)]?.allSatisfy { $0 == item.key } ?? true }
    }

    /// Saved path -> the keys of the items saved as it.
    static func claims(_ entries: [ImportedList.Entry]) -> [String: Set<String>] {
        var c: [String: Set<String>] = [:]
        for e in entries { c[e.saved, default: []].insert(e.key) }
        return c
    }

    /// The first name for ITEM that is free in DIR: "IMG_0001.HEIC",
    /// "IMG_0001 1.HEIC", "IMG_0001 2.HEIC", ... as Image Capture names them.
    func freeName(_ item: PhotoItem, in dir: URL) -> URL? {
        for n in 0...9999 {
            let u = dir.appendingPathComponent(Self.name(n == 0 ? item.baseName : "\(item.baseName) \(n)", item.ext))
            if !fm.fileExists(atPath: u.path) { return u }
        }
        return nil
    }

    /// Move a download to its name, dated when it was taken.
    func save(_ temp: URL, _ item: PhotoItem, to target: URL, result: inout PhotoImportResult) throws {
        try fm.moveItem(at: temp, to: target)
        if let d = item.date {
            try? fm.setAttributes([.creationDate: d, .modificationDate: d], ofItemAtPath: target.path)
        }
        index(of: target.deletingLastPathComponent()).add(target.lastPathComponent)
        result.imported += 1
        result.importedBytes += item.size
    }

    func entry(_ item: PhotoItem, saved: URL, sha256: String?) -> ImportedList.Entry {
        .init(key: item.key, name: item.name, taken: item.date.map { Int($0.timeIntervalSince1970.rounded(.down)) },
              size: item.size, device: device.udid, saved: relative(saved),
              imported: Int(now().timeIntervalSince1970), run: runID, sha256: sha256,
              item: sha256 == nil ? nil : item.id)
    }

    /// The folder's files by name, read once per import.
    func index(of dir: URL) -> FolderIndex {
        let key = dir.standardizedFileURL.path
        if let i = indexes[key] { return i }
        let i = FolderIndex((try? fm.contentsOfDirectory(atPath: key)) ?? [])
        indexes[key] = i
        return i
    }

    // MARK: quick check

    /// How far apart a file's date and the date taken may be: FAT and exFAT
    /// disks keep dates to 2 seconds.
    static let dateSlack: TimeInterval = 2

    /// FILE has ITEM's size, and its creation or modification date is when ITEM was taken.
    func sameSizeAndDate(_ file: URL, _ item: PhotoItem) -> Bool {
        guard item.size > 0, let taken = item.date, let a = try? fm.attributesOfItem(atPath: file.path),
              (a[.type] as? FileAttributeType) == .typeRegular,
              (a[.size] as? NSNumber)?.int64Value == item.size else { return false }
        return [a[.creationDate], a[.modificationDate]].contains { d in
            (d as? Date).map { abs($0.timeIntervalSince(taken)) <= Self.dateSlack } ?? false
        }
    }

    static func name(_ base: String, _ ext: String) -> String { ext.isEmpty ? base : "\(base).\(ext)" }

    func relative(_ u: URL) -> String {
        let f = folder.standardizedFileURL.path, p = u.standardizedFileURL.path
        return p.hasPrefix(f + "/") ? String(p.dropFirst(f.count + 1)) : p
    }

    // MARK: delete

    /// The outcome of checking one item before deleting it.
    enum Verdict {
        /// Its bytes are in the folder, in the list's entry at this index.
        case copied(Int)
        /// Kept on the device, and why.
        case kept(String)
    }

    /// delete_from_device: delete the items an earlier import saved, once
    /// that very item's bytes are found in the folder. A Live Photo and its
    /// edited version go only all together.
    func deleteEarlier(_ earlier: [PhotoItem], all: [PhotoItem], list: inout ImportedList,
                       incoming: URL, result: inout PhotoImportResult) async throws {
        guard device.canDelete else {
            result.kept.append("this iPhone does not let DiskDiary delete photos")
            return
        }
        var verified: [String: Int] = [:]     // id -> the entry with its bytes
        var problem: [String: String] = [:]   // id -> why kept
        for it in earlier {
            if cancelled { result.stopped = true; return }
            switch await verify(it, list: &list, incoming: incoming, result: &result) {
            case .copied(let i): verified[it.id] = i
            case .kept(let why):
                if cancelled { result.stopped = true; return }
                problem[it.id] = why
            }
        }
        var assets: [String: [PhotoItem]] = [:]
        for it in all { assets[it.assetKey, default: []].append(it) }
        var toDelete: [PhotoItem] = []
        var keptAssets: Set<String> = []
        for (key, members) in assets where members.contains(where: { verified[$0.id] != nil }) {
            if let bad = members.first(where: { verified[$0.id] == nil }) {
                keptAssets.insert(key)
                // Only worth saying when the copy itself is the problem.
                if let why = problem[bad.id] { result.kept.append("\(bad.name): \(why)") }
            } else {
                toDelete.append(contentsOf: members)
            }
        }
        for it in earlier where problem[it.id] != nil && !keptAssets.contains(it.assetKey) {
            result.kept.append("\(it.name): \(problem[it.id]!)")
        }
        guard !toDelete.isEmpty else { return }
        progress("Deleting \(toDelete.count) from the iPhone")
        let gone = try await device.delete(toDelete.sorted(by: Self.oldestFirst))
        let t = Int(now().timeIntervalSince1970)
        for it in toDelete {
            guard let i = verified[it.id] else { continue }
            if gone.contains(it.id) { list.items[i].deletedFromDevice = t; result.deleted += 1 }
            else { result.kept.append("\(it.name): the iPhone did not delete it") }
        }
    }

    /// Finds the copy of IT, an item imported earlier. Without downloading
    /// only when the list records that this very item's bytes were compared
    /// with its copy, and no other item on the device has its key; the copy
    /// must then be unchanged. Otherwise IT is downloaded and compared.
    func verify(_ it: PhotoItem, list: inout ImportedList, incoming: URL,
                result: inout PhotoImportResult) async -> Verdict {
        let mine = list.items.indices.filter { list.items[$0].key == it.key && list.items[$0].deletedFromDevice == nil }
        if listed[it.key, default: 0] == 1,
           let i = mine.first(where: { list.items[$0].item == it.id && list.items[$0].sha256 != nil }) {
            if let why = check(list.items[i], it) { return .kept(why) }
            return .copied(i)
        }
        return await compare(it, mine, list: &list, incoming: incoming, result: &result)
    }

    /// Download IT and look for its bytes (by SHA-256) among the copies of
    /// the entries MINE. When none has them (a quick check was wrong, or
    /// another photo has the same name, size and date), its copy is another
    /// file already there, identical, or the download saved under a free
    /// name; the item stays on the iPhone until next time.
    func compare(_ it: PhotoItem, _ mine: [Int], list: inout ImportedList, incoming: URL,
                 result: inout PhotoImportResult) async -> Verdict {
        guard let first = mine.first else { return .kept("it is not in the list of imported items") }
        let present = mine.filter { fm.fileExists(atPath: savedURL(list.items[$0]).path) }
        guard !present.isEmpty else { return .kept("its copy \(list.items[first].saved) is gone from the folder") }
        progress("Comparing \(it.name) with its copy before deleting it from the iPhone")
        let temp: URL
        do { temp = try await device.download(it, into: incoming) } catch {
            return .kept("it could not be downloaded to compare it with its copy: \(error.localizedDescription)")
        }
        defer { try? fm.removeItem(at: temp) }
        guard let sum = try? Self.sha256(temp) else { return .kept("it could not be read after downloading it") }
        // Its own entry first, then one no download was compared with yet.
        func rank(_ i: Int) -> Int { list.items[i].item == it.id ? 0 : list.items[i].item == nil ? 1 : 2 }
        for i in present.sorted(by: { rank($0) < rank($1) }) where (try? Self.sha256(savedURL(list.items[i]))) == sum {
            list.items[i].sha256 = sum
            if list.items[i].item == nil { list.items[i].item = it.id }
            return .copied(i)
        }
        let size = (try? fm.attributesOfItem(atPath: temp.path)[.size] as? NSNumber)?.int64Value ?? -1
        guard size == it.size || it.size <= 0 else { return .kept("the copy has \(size) bytes instead of \(it.size)") }
        // A quick check's guess that proved wrong is replaced; otherwise the item gets an entry of its own.
        let guess = present.first { list.items[$0].sha256 == nil }
        let e = list.items[guess ?? present[0]]
        let dir = savedURL(e).deletingLastPathComponent()
        let others = existingCopies(of: it, in: dir, claims: Self.claims(list.items))
        let target: URL
        if let same = others.first(where: { Self.identical($0, temp) }) {
            target = same
        } else if let free = freeName(it, in: dir) {
            target = free
        } else {
            return .kept("\(e.saved) is a different file, and there is no free name in \(dir.path)")
        }
        do {
            if !fm.fileExists(atPath: target.path) { try save(temp, it, to: target, result: &result) }
            let new = entry(it, saved: target, sha256: try Self.sha256(target))
            if let guess { list.items[guess] = new } else { list.items.append(new) }
        } catch {
            return .kept("\(e.saved) is a different file, and it could not be saved: \(error.localizedDescription)")
        }
        return .kept("\(e.saved) is a different file with the same name, size and date: its copy is \(relative(target)), deleted from the iPhone next time")
    }

    /// Entries are inside the folder: ImportedList.load drops any other.
    func savedURL(_ e: ImportedList.Entry) -> URL {
        folder.appendingPathComponent(e.saved)
    }

    /// Why the copy of an item imported earlier is not good enough to delete it, nil when it is.
    func check(_ e: ImportedList.Entry, _ it: PhotoItem) -> String? {
        guard let sum = e.sha256 else { return "its copy was never checked" }
        let u = savedURL(e)
        guard fm.fileExists(atPath: u.path) else { return "its copy \(e.saved) is gone from the folder" }
        let size = (try? fm.attributesOfItem(atPath: u.path)[.size] as? NSNumber)?.int64Value ?? -1
        guard size == e.size, size == it.size else { return "its copy \(e.saved) changed size" }
        guard let now = try? Self.sha256(u) else { return "its copy \(e.saved) can't be read" }
        guard now == sum else { return "its copy \(e.saved) changed" }
        return nil
    }

    // MARK: files

    public static func sha256(_ url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        while let d = try h.read(upToCount: 1 << 20), !d.isEmpty { hasher.update(data: d) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Same size and same bytes.
    static func identical(_ a: URL, _ b: URL) -> Bool {
        let fm = FileManager.default
        guard let sa = (try? fm.attributesOfItem(atPath: a.path)[.size] as? NSNumber)?.int64Value,
              let sb = (try? fm.attributesOfItem(atPath: b.path)[.size] as? NSNumber)?.int64Value, sa == sb,
              let ha = try? FileHandle(forReadingFrom: a), let hb = try? FileHandle(forReadingFrom: b)
        else { return false }
        defer { try? ha.close(); try? hb.close() }
        while true {
            let da = (try? ha.read(upToCount: 1 << 20)) ?? nil, db = (try? hb.read(upToCount: 1 << 20)) ?? nil
            if da != db { return false }
            if da == nil || da!.isEmpty { return true }
        }
    }
}

/// A folder's files by the name they would have on the iPhone, for finding
/// copies already there: "IMG_0001.HEIC" under itself, "IMG_0001 1.HEIC"
/// (Image Capture) and "IMG_0001 (2).HEIC" (DiskDiary before 0.6.1)
/// also under IMG_0001.HEIC. Case-insensitive, as the Mac's disks usually are.
final class FolderIndex {
    private var byName: [String: [(n: Int, file: String)]] = [:]

    init(_ files: [String]) { for f in files { add(f) } }

    func add(_ file: String) {
        guard !file.hasPrefix(".") else { return }
        let ext = (file as NSString).pathExtension, stem = (file as NSString).deletingPathExtension
        put(stem, ext, 0, file)
        if let r = stem.range(of: #" (\(([0-9]+)\)|[0-9]+)$"#, options: .regularExpression) {
            let digits = stem[r].filter(\.isNumber)
            if let n = Int(digits), !stem[..<r.lowerBound].isEmpty { put(String(stem[..<r.lowerBound]), ext, n, file) }
        }
    }

    /// The files that may be the copy of BASE.EXT, plain name first, then by number.
    func files(base: String, ext: String) -> [String] {
        (byName[Self.key(base, ext)] ?? []).sorted { ($0.n, $0.file) < ($1.n, $1.file) }.map(\.file)
    }

    private func put(_ base: String, _ ext: String, _ n: Int, _ file: String) {
        let k = Self.key(base, ext)
        if byName[k]?.contains(where: { $0.file == file }) == true { return }
        byName[k, default: []].append((n, file))
    }

    private static func key(_ base: String, _ ext: String) -> String { "\(base)\u{0}\(ext)".lowercased() }
}
