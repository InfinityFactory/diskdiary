import DiskdiaryCore
import Foundation

/// Runs an async import to the end (the fake device needs no run loop).
func blocking<T>(_ f: @escaping () async throws -> T) -> Result<T, Error> {
    let sem = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var r: Result<T, Error>?
    Task.detached {
        do { r = .success(try await f()) } catch { r = .failure(error) }
        sem.signal()
    }
    sem.wait()
    return r!
}

/// A temporary folder with an "iPhone" (folders of files) and a photos folder.
final class PhotoLab {
    let base: URL
    let phone: URL
    let photos: URL
    let fm = FileManager.default

    init() {
        base = fm.temporaryDirectory.appendingPathComponent("dd-photos-\(UUID().uuidString)")
        phone = base.appendingPathComponent("phone")
        photos = base.appendingPathComponent("Photos")
        try? fm.createDirectory(at: phone, withIntermediateDirectories: true)
    }

    deinit { try? fm.removeItem(at: base) }

    /// Put a file on the "iPhone", taken at DATE (epoch).
    func add(_ id: String, _ content: String, taken: Int = 1_700_000_000) {
        let u = phone.appendingPathComponent(id)
        try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(content.utf8).write(to: u)
        try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: TimeInterval(taken))], ofItemAtPath: u.path)
    }

    func device() -> FolderPhotoDevice { FolderPhotoDevice(root: phone) }

    func run(_ d: FolderPhotoDevice? = nil, byYear: Bool = false, delete: Bool = false,
             compare: Bool = false) -> (PhotoImportResult?, FolderPhotoDevice, Error?) {
        let dev = d ?? device()
        let imp = PhotoImporter(settings: PhotoImportSettings(folder: photos, byYear: byYear, deleteFromDevice: delete,
                                                              compareContents: compare), device: dev)
        switch blocking({ try await imp.run() }) {
        case .success(let r): return (r, dev, nil)
        case .failure(let e): return (nil, dev, e)
        }
    }

    func files(_ sub: String = "") -> [String] {
        let d = sub.isEmpty ? photos : photos.appendingPathComponent(sub)
        return ((try? fm.contentsOfDirectory(atPath: d.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    func text(_ name: String) -> String? { try? String(contentsOf: photos.appendingPathComponent(name), encoding: .utf8) }

    func list() -> ImportedList? { try? ImportedList.load(from: photos) }

    func write(_ name: String, _ content: String, taken: Int? = nil) {
        let u = photos.appendingPathComponent(name)
        try? Data(content.utf8).write(to: u)
        if let taken { try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: TimeInterval(taken))], ofItemAtPath: u.path) }
    }
}

/// A FolderPhotoDevice whose items have no date taken.
final class UndatedDevice: PhotoDevice, @unchecked Sendable {
    let base: FolderPhotoDevice
    init(_ base: FolderPhotoDevice) { self.base = base }
    var name: String { base.name }
    var udid: String { base.udid }
    var canDelete: Bool { base.canDelete }
    var iCloudPhotos: Bool { base.iCloudPhotos }
    func items() async throws -> [PhotoItem] {
        try await base.items().map { PhotoItem(id: $0.id, name: $0.name, folder: $0.folder, size: $0.size, date: nil) }
    }
    func download(_ item: PhotoItem, into dir: URL) async throws -> URL { try await base.download(item, into: dir) }
    func delete(_ items: [PhotoItem]) async throws -> Set<String> { try await base.delete(items) }
    func cancel() { base.cancel() }
}

func photoChecks() {
    print("photo import")
    let fm = FileManager.default

    // New items, original names, dates.
    let a = PhotoLab()
    a.add("100APPLE/IMG_0001.HEIC", "photo one", taken: 1_600_000_000)
    a.add("100APPLE/IMG_0002.MOV", "video two", taken: 1_600_000_100)
    let (r1, _, _) = a.run()
    check("new items are imported under their own names", a.files() == ["IMG_0001.HEIC", "IMG_0002.MOV"] && r1?.imported == 2 && r1?.outcome == "ok")
    let attrs = try? fm.attributesOfItem(atPath: a.photos.appendingPathComponent("IMG_0001.HEIC").path)
    check("a file gets the date taken as creation and modification date",
          (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 == 1_600_000_000
          && (attrs?[.creationDate] as? Date)?.timeIntervalSince1970 == 1_600_000_000)
    check("no temporary files are left", !fm.fileExists(atPath: a.photos.appendingPathComponent(PhotoImporter.incoming).path))
    let l1 = a.list()
    check("the imported list records name, date, size, place and checksum",
          l1?.items.count == 2 && l1?.items.first?.key == "IMG_0001.HEIC|1600000000|9" && l1?.items.first?.saved == "IMG_0001.HEIC"
          && l1?.items.first?.taken == 1_600_000_000 && l1?.items.first?.sha256?.count == 64 && l1?.items.first?.device == "FAKE-0001")
    let (r2, d2, _) = a.run()
    check("a second import copies nothing", r2?.imported == 0 && r2?.alreadyImported == 2 && d2.downloads == 0 && r2?.summary == "nothing new on the iPhone")
    try? fm.removeItem(at: a.photos.appendingPathComponent("IMG_0001.HEIC"))
    try? fm.moveItem(at: a.photos.appendingPathComponent("IMG_0002.MOV"), to: a.photos.appendingPathComponent("Holiday.MOV"))
    let (r3, _, _) = a.run()
    check("items deleted or renamed in the folder do not come back", r3?.imported == 0 && a.files() == ["Holiday.MOV"])
    a.add("100APPLE/IMG_0003.HEIC", "photo three")
    let (r4, _, _) = a.run()
    check("only the new item is imported", r4?.imported == 1 && r4?.found == 3 && a.files() == ["Holiday.MOV", "IMG_0003.HEIC"])

    // Name clashes.
    let b = PhotoLab()
    b.add("100APPLE/IMG_0001.HEIC", "first phone's photo")
    _ = b.run()
    let b2 = PhotoLab()   // another iPhone, same name, other photo, into the same folder
    b2.add("100APPLE/IMG_0001.HEIC", "second phone's photo", taken: 1_700_000_500)
    b2.add("100APPLE/IMG_0001.MOV", "second phone's live video", taken: 1_700_000_500)
    let dev2 = FolderPhotoDevice(root: b2.phone, name: "Other", udid: "FAKE-0002")
    let imp = PhotoImporter(settings: PhotoImportSettings(folder: b.photos), device: dev2)
    let rb = try? blocking({ try await imp.run() }).get()
    check("a clash with a different photo adds 1, as Image Capture does, never overwrites",
          b.text("IMG_0001.HEIC") == "first phone's photo" && b.text("IMG_0001 1.HEIC") == "second phone's photo")
    check("each file of a Live Photo gets its own name", b.text("IMG_0001.MOV") == "second phone's live video" && rb?.imported == 2)
    let b3 = PhotoLab()
    b3.add("101APPLE/IMG_0001.HEIC", "third", taken: 1_700_000_900)
    let rb3 = try? blocking({ try await PhotoImporter(settings: PhotoImportSettings(folder: b.photos), device: FolderPhotoDevice(root: b3.phone, udid: "FAKE-0003")).run() }).get()
    check("the next clash gets 2", b.text("IMG_0001 2.HEIC") == "third" && rb3?.imported == 1)

    let c = PhotoLab()
    c.add("100APPLE/IMG_0007.HEIC", "photo")
    c.add("100APPLE/IMG_0007.MOV", "live part")
    try? fm.createDirectory(at: c.photos, withIntermediateDirectories: true)
    c.write("IMG_0007.MOV", "an unrelated video")
    _ = c.run()
    check("a clash on only the video renames only the video",
          c.files() == ["IMG_0007 1.MOV", "IMG_0007.HEIC", "IMG_0007.MOV"] && c.text("IMG_0007.MOV") == "an unrelated video"
          && c.text("IMG_0007 1.MOV") == "live part")

    let e = PhotoLab()
    e.add("100APPLE/IMG_0001.HEIC", "same photo")
    e.add("100APPLE/IMG_0001.MOV", "same video")
    _ = e.run()
    try? fm.removeItem(at: ImportedList.url(in: e.photos))
    let (re, _, _) = e.run()
    check("files already there and identical are not copied twice (a lost list)",
          e.files() == ["IMG_0001.HEIC", "IMG_0001.MOV"] && re?.adopted == 2 && re?.imported == 0 && e.list()?.items.count == 2)
    let e2 = PhotoLab()
    e2.add("100APPLE/IMG_0004.HEIC", "photo four")
    e2.add("100APPLE/IMG_0004.MOV", "video four")
    try? fm.createDirectory(at: e2.photos, withIntermediateDirectories: true)
    e2.write("IMG_0004.HEIC", "photo four")   // copied by hand before
    _ = e2.run()
    check("an identical photo already there keeps its pair together", e2.files() == ["IMG_0004.HEIC", "IMG_0004.MOV"])

    // The quick check: same name, size and date taken is the same item, not downloaded.
    let q = PhotoLab()
    q.add("100APPLE/IMG_0001.HEIC", "same photo")
    q.add("100APPLE/IMG_0001.MOV", "same video")
    q.add("100APPLE/IMG_0002.HEIC", "other photo")
    try? fm.createDirectory(at: q.photos, withIntermediateDirectories: true)
    q.write("IMG_0001.HEIC", "same photo", taken: 1_700_000_000)
    q.write("IMG_0001.MOV", "same video", taken: 1_700_000_001)    // within 2 seconds
    q.write("IMG_0002.HEIC", "other photo", taken: 1_700_000_000)
    q.add("100APPLE/IMG_0003.HEIC", "photo three")
    q.write("IMG_0003.HEIC", "photo 3", taken: 1_700_000_000)       // other size
    q.add("100APPLE/IMG_0004.HEIC", "photo four")
    q.write("IMG_0004.HEIC", "photo four", taken: 1_600_000_000)    // other date
    let (rq, dq, _) = q.run()
    check("the quick check takes a file with the same name, size and date taken without downloading it",
          rq?.adopted == 4 && dq.downloads == 2 && q.list()?.items.filter({ $0.sha256 == nil }).count == 3)
    check("a file with another size or date taken is compared byte by byte",
          q.files() == ["IMG_0001.HEIC", "IMG_0001.MOV", "IMG_0002.HEIC", "IMG_0003 1.HEIC", "IMG_0003.HEIC", "IMG_0004.HEIC"]
          && rq?.imported == 1 && q.list()?.items.first(where: { $0.name == "IMG_0004.HEIC" })?.sha256 != nil)

    let qc = PhotoLab()
    qc.add("100APPLE/IMG_0001.HEIC", "same photo")
    try? fm.createDirectory(at: qc.photos, withIntermediateDirectories: true)
    qc.write("IMG_0001.HEIC", "same phot0", taken: 1_700_000_000)   // same size and date, other bytes
    let (rqc, dqc, _) = qc.run(compare: true)
    check("compare_contents downloads and compares every item already in the folder",
          dqc.downloads == 1 && rqc?.adopted == 0 && rqc?.imported == 1 && qc.files() == ["IMG_0001 1.HEIC", "IMG_0001.HEIC"])

    // A folder filled by Image Capture: numbered names, pairs split across names.
    let ic = PhotoLab()
    ic.add("100APPLE/IMG_0145.HEIC", "march photo")
    ic.add("100APPLE/IMG_0009.HEIC", "live photo")
    ic.add("100APPLE/IMG_0009.MOV", "live video")
    ic.add("100APPLE/IMG_0010.HEIC", "photo ten")
    ic.add("100APPLE/IMG_0011.HEIC", "photo eleven")
    try? fm.createDirectory(at: ic.photos, withIntermediateDirectories: true)
    ic.write("IMG_0145.HEIC", "a june photo", taken: 1_710_000_000)        // the same name, another photo
    ic.write("IMG_0145 1.HEIC", "march photo", taken: 1_700_000_000)
    ic.write("IMG_0009.HEIC", "an older photo", taken: 1_600_000_000)
    ic.write("IMG_0009 1.HEIC", "live photo", taken: 1_700_000_000)        // the pair split by Image Capture
    ic.write("IMG_0009.MOV", "live video", taken: 1_700_000_000)
    ic.write("IMG_0010.HEIC", "another ten", taken: 1_600_000_000)
    ic.write("IMG_0010 2.HEIC", "photo ten", taken: 1_700_000_000)         // "IMG_0010 1" was deleted
    ic.write("IMG_0011 (2).HEIC", "photo eleven", taken: 1_700_000_000)    // named by DiskDiary 0.5
    let before = ic.files()
    let (ric, dic, _) = ic.run()
    check("Image Capture's numbered copies are found, also past a gap and in a split pair, without downloading",
          ric?.adopted == 5 && ric?.imported == 0 && dic.downloads == 0 && ic.files() == before
          && ic.list()?.items.first(where: { $0.name == "IMG_0145.HEIC" })?.saved == "IMG_0145 1.HEIC"
          && ic.list()?.items.first(where: { $0.name == "IMG_0009.MOV" })?.saved == "IMG_0009.MOV"
          && ic.list()?.items.first(where: { $0.name == "IMG_0010.HEIC" })?.saved == "IMG_0010 2.HEIC")
    try? fm.removeItem(at: ImportedList.url(in: ic.photos))
    let (ric2, dic2, _) = ic.run(compare: true)
    check("with compare_contents they are found by their bytes",
          ric2?.adopted == 5 && ric2?.imported == 0 && dic2.downloads == 5 && ic.files() == before
          && ic.list()?.items.allSatisfy({ $0.sha256 != nil }) == true)
    let ic2 = PhotoLab()
    ic2.add("100APPLE/IMG_0145.HEIC", "march photo")
    try? fm.createDirectory(at: ic2.photos, withIntermediateDirectories: true)
    ic2.write("IMG_0145 1.HEIC", "march photo", taken: 1_700_000_000)
    _ = ic2.run()
    let ic3 = PhotoLab()   // another item with the same bytes, taken at another time
    ic3.add("100APPLE/IMG_0145.HEIC", "march photo", taken: 1_700_000_100)
    let (ric3, _, _) = ic2.run(ic3.device())
    check("a file the list already gives to another item is not taken again",
          ic2.list()?.items.count == 2 && ric3?.adopted == 0 && ric3?.imported == 1
          && ic2.files() == ["IMG_0145 1.HEIC", "IMG_0145.HEIC"])

    // Duplicates in the iPhone's library: the same photo listed more than
    // once (same name, date taken, size and bytes) is saved once.
    let dup = PhotoLab()
    for f in ["100APPLE", "101APPLE", "102APPLE"] { dup.add("\(f)/IMG_7234.HEIC", "the same photo", taken: 1_744_615_298) }
    dup.add("103APPLE/IMG_7234.HEIC", "another photo, same name and date", taken: 1_744_615_298)
    let (rdup, ddup, _) = dup.run()
    check("a photo listed three times by the iPhone is saved once, and the other photo with its name apart",
          dup.files() == ["IMG_7234 1.HEIC", "IMG_7234.HEIC"]
          && Set([dup.text("IMG_7234.HEIC"), dup.text("IMG_7234 1.HEIC")]) == ["the same photo", "another photo, same name and date"]
          && rdup?.imported == 2 && rdup?.duplicates == 2 && rdup?.adopted == 0 && ddup.downloads == 4)
    check("the list records each of the three items, with the one file",
          dup.list()?.items.filter({ $0.size == 14 }).map(\.saved).count == 3
          && Set(dup.list()?.items.filter({ $0.size == 14 }).map(\.saved) ?? []).count == 1 && dup.list()?.items.count == 4)
    check("the summary says so", rdup?.summary == "imported 2 photos and videos (47 bytes); 2 duplicates on the iPhone, saved once")
    let (rdup2, ddup2, _) = dup.run()
    check("the next import copies nothing", rdup2?.imported == 0 && rdup2?.alreadyImported == 4 && ddup2.downloads == 0)
    let (rdup3, ddup3, _) = dup.run(delete: true)
    check("the duplicates are deleted from the iPhone once the file checks out",
          rdup3?.deleted == 4 && Set(ddup3.deleted).count == 4 && rdup3?.outcome == "ok" && dup.files().count == 2)

    let dupc = PhotoLab()
    for f in ["100APPLE", "101APPLE"] { dupc.add("\(f)/IMG_0050.HEIC", "same bytes", taken: 1_700_000_000) }
    dupc.add("102APPLE/IMG_0050.HEIC", "diff bytes", taken: 1_700_000_000)   // same name, date and size
    let (rdupc, ddupc, _) = dupc.run(compare: true)
    check("with compare_contents a duplicate shares the file only when its bytes are the same",
          dupc.files() == ["IMG_0050 1.HEIC", "IMG_0050.HEIC"] && rdupc?.duplicates == 1 && rdupc?.imported == 2
          && ddupc.downloads == 3 && Set([dupc.text("IMG_0050.HEIC"), dupc.text("IMG_0050 1.HEIC")]) == ["same bytes", "diff bytes"])

    // Deleting an item the quick check took: compared byte by byte first.
    let qd = PhotoLab()
    qd.add("100APPLE/IMG_0001.HEIC", "same photo")
    qd.add("100APPLE/IMG_0002.HEIC", "the photo")
    try? fm.createDirectory(at: qd.photos, withIntermediateDirectories: true)
    qd.write("IMG_0001.HEIC", "same photo", taken: 1_700_000_000)
    qd.write("IMG_0002.HEIC", "the phot0", taken: 1_700_000_000)    // the quick check is fooled
    let (rqd1, dqd1, _) = qd.run(delete: true)
    let (rqd2, dqd2, _) = qd.run(delete: true)
    check("an item the quick check took is downloaded and compared before it is deleted",
          rqd1?.adopted == 2 && dqd1.downloads == 0 && dqd1.deleted.isEmpty
          && dqd2.downloads == 2 && dqd2.deleted == ["100APPLE/IMG_0001.HEIC"]
          && qd.list()?.items.first(where: { $0.name == "IMG_0001.HEIC" })?.sha256 != nil)
    check("when it differs, it is saved under a free name and stays on the iPhone until next time",
          qd.files() == ["IMG_0001.HEIC", "IMG_0002 1.HEIC", "IMG_0002.HEIC"] && qd.text("IMG_0002 1.HEIC") == "the photo"
          && rqd2?.imported == 1 && rqd2?.kept.count == 1 && rqd2?.outcome == "warnings"
          && qd.list()?.items.first(where: { $0.name == "IMG_0002.HEIC" })?.saved == "IMG_0002 1.HEIC")
    let (_, dqd3, _) = qd.run(delete: true)
    check("and it is deleted the next time", dqd3.deleted == ["100APPLE/IMG_0002.HEIC"])

    // Items with the same key (name, date taken, size) are told apart by their bytes.
    let sk = PhotoLab()
    sk.add("100APPLE/IMG_0060.HEIC", "aaaa")
    sk.add("101APPLE/IMG_0060.HEIC", "bbbb")    // same name, date and size, other bytes
    let (rsk1, dsk1, _) = sk.run(delete: true)
    check("two items with the same key in one run are both downloaded and both saved",
          dsk1.downloads == 2 && rsk1?.imported == 2 && dsk1.deleted.isEmpty
          && Set([sk.text("IMG_0060.HEIC"), sk.text("IMG_0060 1.HEIC")]) == ["aaaa", "bbbb"])
    let (rsk2, dsk2, _) = sk.run(delete: true)
    check("they are deleted only after each one's download is compared with a copy",
          dsk2.downloads == 2 && Set(dsk2.deleted) == ["100APPLE/IMG_0060.HEIC", "101APPLE/IMG_0060.HEIC"] && rsk2?.outcome == "ok")

    let lk = PhotoLab()
    lk.add("100APPLE/IMG_0061.HEIC", "aaaa")
    _ = lk.run(delete: true)
    lk.add("101APPLE/IMG_0061.HEIC", "bbbb")    // appears later with the same key
    let (rlk2, dlk2, _) = lk.run(delete: true)
    check("an item that later appears with an imported item's key is copied, and nothing is deleted on the key",
          dlk2.deleted.isEmpty && rlk2?.imported == 1 && Set(lk.files().compactMap { lk.text($0) }) == ["aaaa", "bbbb"])
    let (_, dlk3, _) = lk.run(delete: true)
    check("both are deleted the next time, after comparing",
          Set(dlk3.deleted) == ["100APPLE/IMG_0061.HEIC", "101APPLE/IMG_0061.HEIC"])

    let rk = PhotoLab()
    rk.add("100APPLE/IMG_0062.HEIC", "aaaa")
    _ = rk.run()
    try? fm.removeItem(at: rk.phone.appendingPathComponent("100APPLE/IMG_0062.HEIC"))   // deleted by hand
    rk.add("101APPLE/IMG_0062.HEIC", "bbbb")    // another photo, the same key
    let (rrk, drk, _) = rk.run(delete: true)
    check("a photo with the key of one deleted by hand is compared, copied and kept on the iPhone",
          drk.downloads == 1 && drk.deleted.isEmpty && rrk?.kept.count == 1
          && Set(rk.files().compactMap { rk.text($0) }) == ["aaaa", "bbbb"])
    let (_, drk2, _) = rk.run(delete: true)
    check("and it is deleted the next time", drk2.deleted == ["101APPLE/IMG_0062.HEIC"])

    let nd0 = PhotoLab()
    nd0.add("100APPLE/IMG_0063.HEIC", "aaaa")
    nd0.add("101APPLE/IMG_0063.HEIC", "bbbb")
    let undated = UndatedDevice(nd0.device())
    let imp0 = { PhotoImporter(settings: PhotoImportSettings(folder: nd0.photos, deleteFromDevice: true), device: undated) }
    let rnd0 = try? blocking({ try await imp0().run() }).get()
    check("items without a date taken get the same key and are both saved",
          rnd0?.imported == 2 && nd0.list()?.items.allSatisfy { $0.key == "IMG_0063.HEIC|0|4" && $0.taken == nil } == true
          && Set(nd0.files().compactMap { nd0.text($0) }) == ["aaaa", "bbbb"])
    _ = try? blocking({ try await imp0().run() }).get()
    check("and deleted only after comparing each", Set(undated.base.deleted) == ["100APPLE/IMG_0063.HEIC", "101APPLE/IMG_0063.HEIC"])

    // The list is on the backup disk: it can't point outside the folder.
    let ol = PhotoLab()
    ol.add("100APPLE/IMG_0070.HEIC", "photo")
    try? fm.createDirectory(at: ol.photos, withIntermediateDirectories: true)
    let outside = ol.base.appendingPathComponent("outside.HEIC")
    try? Data("photo".utf8).write(to: outside)
    var planted = ImportedList()
    for saved in [outside.path, "../outside.HEIC", "a/../../outside.HEIC"] {
        planted.items.append(.init(key: "IMG_0070.HEIC|1700000000|5", name: "IMG_0070.HEIC", taken: 1_700_000_000, size: 5,
                                   device: "FAKE-0001", saved: saved, imported: 0, run: "x", sha256: nil))
    }
    try? JSONEncoder().encode(planted).write(to: ImportedList.url(in: ol.photos))
    check("entries saved outside the folder are dropped when the list is read", ol.list()?.items.isEmpty == true)
    let (rol, dol, _) = ol.run(delete: true)
    check("so the item counts as not imported and is copied, not deleted",
          rol?.imported == 1 && dol.deleted.isEmpty && ol.files() == ["IMG_0070.HEIC"])
    let victim = ol.base.appendingPathComponent("victim")
    let victimText = #"{"items":[],"version":1}"#   // a list, so the import gets as far as writing
    try? Data(victimText.utf8).write(to: victim)
    let listURL = ImportedList.url(in: ol.photos)
    try? fm.removeItem(at: listURL)
    try? fm.createSymbolicLink(at: listURL, withDestinationURL: victim)
    _ = ol.run()
    let listAttrs = try? fm.attributesOfItem(atPath: listURL.path)
    check("the list is written over a link left at its name, not through it",
          (try? String(contentsOf: victim, encoding: .utf8)) == victimText && (listAttrs?[.type] as? FileAttributeType) == .typeRegular
          && !(((try? fm.contentsOfDirectory(atPath: ol.photos.path)) ?? []).contains { $0.hasSuffix(".tmp") }))

    // by_year.
    let y = PhotoLab()
    y.add("100APPLE/IMG_0001.HEIC", "2019", taken: 1_560_000_000)   // June 2019
    y.add("100APPLE/IMG_0001.MOV", "2019 video", taken: 1_560_000_000)
    y.add("100APPLE/IMG_0002.HEIC", "2023", taken: 1_690_000_000)   // July 2023
    _ = y.run(byYear: true)
    check("by_year puts each item in a folder for its year", y.files() == ["2019", "2023"]
          && y.files("2019") == ["IMG_0001.HEIC", "IMG_0001.MOV"] && y.files("2023") == ["IMG_0002.HEIC"])
    check("by_year: the list records the year folder", y.list()?.items.contains { $0.saved == "2023/IMG_0002.HEIC" } == true)
    let flat = PhotoLab()
    flat.add("100APPLE/IMG_0001.HEIC", "x", taken: 1_560_000_000)
    flat.add("101APPLE/IMG_0002.HEIC", "y", taken: 1_690_000_000)
    _ = flat.run()
    check("by default everything goes into the folder itself", flat.files() == ["IMG_0001.HEIC", "IMG_0002.HEIC"])

    // Failures.
    let f = PhotoLab()
    f.add("100APPLE/IMG_0001.HEIC", "ok")
    f.add("100APPLE/IMG_0002.HEIC", "broken")
    let fd = f.device(); fd.failing = ["IMG_0002.HEIC"]
    let (rf, _, _) = f.run(fd)
    check("a failed download is a warning and is tried again next time",
          rf?.outcome == "warnings" && rf?.failed.count == 1 && f.list()?.items.map(\.name) == ["IMG_0001.HEIC"])
    let (rf2, _, _) = f.run()
    check("the next import copies what failed", rf2?.imported == 1 && f.files() == ["IMG_0001.HEIC", "IMG_0002.HEIC"])
    let bad = PhotoLab()
    bad.add("100APPLE/IMG_0001.HEIC", "x")
    try? fm.createDirectory(at: bad.photos, withIntermediateDirectories: true)
    bad.write(ImportedList.fileName, "{not json")
    let (_, _, badErr) = bad.run()
    check("a damaged list stops the import instead of copying everything again",
          (badErr as? PhotoImportError).map { if case .badList = $0 { true } else { false } } == true && bad.files().isEmpty)

    // Deleting from the device.
    let d = PhotoLab()
    d.add("100APPLE/IMG_0001.HEIC", "live photo", taken: 1_600_000_000)
    d.add("100APPLE/IMG_0001.MOV", "live video", taken: 1_600_000_000)
    d.add("100APPLE/IMG_0002.HEIC", "plain")
    let (rd1, dd1, _) = d.run(delete: true)
    check("nothing is deleted in the run that copied it", rd1?.deleted == 0 && dd1.deleted.isEmpty && rd1?.imported == 3)
    let (rd2, dd2, _) = d.run(delete: true)
    check("an earlier import's checked items are deleted", rd2?.listed == 3 && rd2?.deleted == 3 && Set(dd2.deleted).count == 3 && rd2?.outcome == "ok")
    check("the list says when they were deleted", d.list()?.items.allSatisfy { $0.deletedFromDevice != nil } == true)
    check("the copies stay in the folder", d.files() == ["IMG_0001.HEIC", "IMG_0001.MOV", "IMG_0002.HEIC"])

    let off = PhotoLab()
    off.add("100APPLE/IMG_0001.HEIC", "x")
    _ = off.run()
    let (ro, dof, _) = off.run()
    check("without delete_from_device nothing is deleted", ro?.deleted == 0 && dof.deleted.isEmpty)

    let g = PhotoLab()
    g.add("100APPLE/IMG_0001.HEIC", "aaaa")
    g.add("100APPLE/IMG_0002.HEIC", "bbbb")
    g.add("100APPLE/IMG_0003.HEIC", "cccc")
    g.add("100APPLE/IMG_0004.HEIC", "dddd")
    _ = g.run(delete: true)
    g.write("IMG_0001.HEIC", "AAAA")                                    // same size, other content
    g.write("IMG_0002.HEIC", "bbbbbb")                                  // other size
    try? fm.removeItem(at: g.photos.appendingPathComponent("IMG_0003.HEIC"))   // gone
    let (rg, dg, _) = g.run(delete: true)
    check("a copy that changed, changed size or is gone keeps the item on the iPhone",
          dg.deleted == ["100APPLE/IMG_0004.HEIC"] && rg?.kept.count == 3 && rg?.outcome == "warnings")

    let lp = PhotoLab()
    lp.add("100APPLE/IMG_0005.HEIC", "live photo")
    lp.add("100APPLE/IMG_0005.MOV", "live video")
    _ = lp.run(delete: true)
    lp.write("IMG_0005.MOV", "LIVE VIDEO")
    let (_, dlp, _) = lp.run(delete: true)
    check("a Live Photo is deleted only when both files check out", dlp.deleted.isEmpty)
    let ed = PhotoLab()
    ed.add("100APPLE/IMG_0006.HEIC", "original")
    _ = ed.run(delete: true)
    ed.add("100APPLE/IMG_E0006.HEIC", "edited")   // edited after the first import
    let (red, ded, _) = ed.run(delete: true)
    check("a photo is kept while its edited version is new", ded.deleted.isEmpty && red?.imported == 1)
    let (_, ded2, _) = ed.run(delete: true)
    check("then the photo and its edited version go together", Set(ded2.deleted) == ["100APPLE/IMG_0006.HEIC", "100APPLE/IMG_E0006.HEIC"])

    let nd = PhotoLab()
    nd.add("100APPLE/IMG_0001.HEIC", "x")
    _ = nd.run(delete: true)
    let ndd = nd.device(); ndd.canDelete = false
    let (rnd, _, _) = nd.run(ndd, delete: true)
    check("a device that can't delete is said so", rnd?.deleted == 0 && rnd?.kept.first?.contains("does not let") == true)

    // Notes and the result line.
    let j = PhotoLab()
    for i in 1...10 { j.add("100APPLE/IMG_\(1000 + i).JPG", "jpeg \(i)") }
    let jd = j.device(); jd.iCloudPhotos = true
    let (rj, _, _) = j.run(jd)
    check("JPEG only: the Keep Originals note", rj?.notes.first?.contains("Keep Originals") == true)
    check("iCloud Photos: the Optimise Storage note", rj?.notes.contains { $0.contains("Optimise iPhone Storage") } == true)
    var res = PhotoImportResult(); res.imported = 2; res.importedBytes = 2_000_000; res.deleted = 1
    let line = res.resultLine(device: "Anna's\tiPhone")
    check("the result line has nine tab-separated fields",
          line.hasPrefix("diskdiary-photos-result: ok\t\t2\t2000000\t1\tAnna's iPhone\timported 2 photos and videos")
          && line.split(separator: "\t", omittingEmptySubsequences: false).count == 9 && line.hasSuffix("\t0"))

    // Stop.
    let s = PhotoLab()
    for i in 1...5 { s.add("100APPLE/IMG_\(2000 + i).HEIC", "photo \(i)") }
    let sd = s.device(); sd.delay = 0.3
    let si = PhotoImporter(settings: PhotoImportSettings(folder: s.photos), device: sd)
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.45) { si.cancel() }
    let rs = try? blocking({ try await si.run() }).get()
    check("Stop keeps what was imported and lists it", rs?.stopped == true && rs?.outcome == "stopped"
          && (1...2).contains(rs?.imported ?? 0) && s.list()?.items.count == rs?.imported && s.files().count == rs?.imported)
    let (rs2, _, _) = s.run()
    check("the next import copies the rest", (rs2?.imported ?? 0) + (rs?.imported ?? 0) == 5 && s.files().count == 5)

    // Config.
    var pdoc = IniDocument(text: "[job a]\nsource = /s\ndest = /d\n")
    var pc = PhotosConfig(name: "iphone")
    pc.folder = "/Volumes/Photos/iPhone"; pc.device = "00008110-ABC"; pc.byYear = true
    pc.write(to: &pdoc)
    let pid = IniDocument.SectionID(.photos, "iphone")
    check("a photo import is written as [photos NAME]", pdoc.text.contains("[photos iphone]\ndevice = 00008110-ABC\nfolder = /Volumes/Photos/iPhone\nby_year = yes")
          && pdoc.value(pid, "delete_from_device") == nil && pdoc.sections(.photos) == ["iphone"] && pdoc.sections(.job) == ["a"])
    let pback = PhotosConfig(from: pdoc, name: "iphone")
    check("a photo import reads back", pback == pc && pback.problems().isEmpty)
    var pbad = PhotosConfig(name: "x"); pbad.device = "../x"
    check("a photo import needs a folder and a valid device", pbad.problems().count == 2 && PhotosConfig(name: "y").problems() == ["Choose the folder for the photos."])
    let pjob = try? JSON.decode(JobStatus.self, from: Data(#"{"name":"iphone","source":"","dest":"/P","state":"ready","reason_code":"","reason":"","dest_available":true,"initialised":true,"snapshots":0,"latest":null,"latest_epoch":null,"free_gb":10,"running":false,"pid":null,"resume_pending":false,"dest_spotlight":null,"last_result":null,"auto":true,"min_interval":60,"kind":"photos","iphone":null,"photos":{"device":"","device_name":"Anna's iPhone","folder":"/P","by_year":false,"delete_from_device":true,"imported":12,"note":"","app":true}}"#.utf8))
    check("a photo import's status decodes", pjob?.isPhotos == true && pjob?.photos?.imported == 12 && pjob?.sourceText == "Photos and videos from “Anna's iPhone”")
}
