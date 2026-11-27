import Foundation

/// The values of a zsh associative array in the order zsh lists them
/// (${(@v)array}): by hash bucket (17 buckets for a small array), newest
/// first within a bucket; a key set again keeps its place.
struct ZshAssoc {
    private var buckets = [[(key: String, value: String)]](repeating: [], count: 17)
    private(set) var count = 0

    private static func hash(_ s: String) -> Int {
        var h: UInt32 = 0
        for c in s.utf8 { h = h &+ (h << 5) &+ UInt32(c) }
        return Int(h % 17)
    }

    subscript(key: String) -> String? {
        get { buckets[Self.hash(key)].first(where: { $0.key == key })?.value }
        set {
            let b = Self.hash(key)
            if let i = buckets[b].firstIndex(where: { $0.key == key }) {
                if let v = newValue { buckets[b][i].value = v } else { buckets[b].remove(at: i); count -= 1 }
            } else if let v = newValue {
                buckets[b].insert((key, v), at: 0); count += 1
            }
        }
    }

    var values: [String] { buckets.flatMap { $0.map(\.value) } }
    var keys: [String] { buckets.flatMap { $0.map(\.key) } }
}

/// rsync options in a job's rsync_options that work against how diskdiary
/// keeps snapshots, each with why.
func riskyOptions(_ job: String) -> [String] {
    let opts = shellWords(jcfg(job, "rsync_options"))
    var seen = ZshAssoc()
    for o in opts {
        switch o {
        case "--inplace", "--append", "--append-verify":
            seen[o] = "\(o): changes files where they are instead of replacing them; files shared with older snapshots (hard links) change there too, which damages the history"
        case "--remove-source-files":
            seen[o] = "\(o): deletes the files from the source after copying them"
        case _ where o.hasPrefix("--link-dest=") || o == "--link-dest" || o.hasPrefix("--compare-dest=") || o == "--compare-dest"
            || o.hasPrefix("--copy-dest=") || o == "--copy-dest":
            let k = o.components(separatedBy: "=")[0]
            seen[k] = "\(k): diskdiary already links each snapshot to the previous one; another one breaks the sharing of unchanged files"
        case _ where o == "--backup" || o.hasPrefix("--backup-dir=") || o == "--backup-dir" || o.hasPrefix("--suffix="):
            seen["--backup"] = "--backup: keeps replaced files as extra copies inside the snapshots; the older snapshots already keep them"
        case "--no-whole-file", "--no-W":
            seen[o] = "\(o): rsync's delta transfer only helps over a network; on local disks it is slower and rewrites more data"
        case "--delete-before", "--delete-during", "--delete-delay", "--delete-after", "--del":
            seen[o] = "\(o): not needed: every backup goes into a new folder, and diskdiary already removes deleted files from it"
        case "--dry-run", "--list-only":
            seen[o] = "\(o): nothing is copied, so the backup would save an empty snapshot"
        case "--size-only":
            seen[o] = "\(o): a file changed without changing its size is not backed up"
        case "--one-file-system":
            if opts.filter({ $0 == "--one-file-system" }).count > 1 {
                seen["-xx"] = "-xx: also skips the folders where other disks are mounted, so they are missing from the snapshots"
            }
        case _ where o.count >= 2 && o.hasPrefix("-") && o.dropFirst().unicodeScalars.allSatisfy({ ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122) }):
            let letters = o.dropFirst()
            if letters.contains("b") { seen["--backup"] = "--backup (-b): keeps replaced files as extra copies inside the snapshots; the older snapshots already keep them" }
            if letters.contains("n") { seen["--dry-run"] = "--dry-run (-n): nothing is copied, so the backup would save an empty snapshot" }
            if letters.filter({ $0 == "x" }).count >= 2 { seen["-xx"] = "-xx: also skips the folders where other disks are mounted, so they are missing from the snapshots" }
        default: break
        }
    }
    return seen.values
}

func cmdCheck() {
    info("config OK: \(JOBS.count) job(s), \(KEEPALIVES.count) keepalive(s)")
    orDie { try findRsync() }
    let ver = capture([RSYNC, "--version"]).out.chompingNewlines
    info("rsync: \(RSYNC) (\(ver.components(separatedBy: "\n")[0]))")
    for j in JOBS {
        if isPhotos(j) { info("\(j): photo import into \(jcfg(j, "folder"))"); continue }
        for w in riskyOptions(j) where !w.isEmpty { warn("\(j): rsync_options \(w)") }
        for vol in [jcfg(j, "source"), jcfg(j, "dest")] {
            if exists(vol) {
                info("\(j): \(vol)  volume '\(volInfo(vol, "VolumeName") ?? "")' UUID \(volInfo(vol, "VolumeUUID") ?? "") internal=\(volInfo(vol, "Internal") ?? "")")
            } else {
                info("\(j): \(vol)  (not present)")
            }
        }
    }
}
