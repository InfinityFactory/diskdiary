import DiskdiaryCore
import Foundation

// The config file: INI-style sections, the keys each one takes, and the
// checks that make a job usable.

let KNOWN_KEYS = ConfigSchema.knownKeys
let NUMERIC_KEYS = ConfigSchema.numericKeys
let BOOL_KEYS = ConfigSchema.boolKeys

private func isSpace(_ c: Character) -> Bool { c == " " || c == "\t" || c == "\n" || c == "\r" || c == "\u{0B}" || c == "\u{0C}" }
private func trimmed(_ s: String) -> String {
    var sub = Substring(s)
    while let f = sub.first, isSpace(f) { sub = sub.dropFirst() }
    while let l = sub.last, isSpace(l) { sub = sub.dropLast() }
    return String(sub)
}

private let nameChars = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-")
private let udidFirst = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
private let udidChars = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-")

/// ^[A-Za-z0-9][A-Za-z0-9-]*$
func isUDIDLike(_ s: String) -> Bool {
    guard let f = s.unicodeScalars.first, udidFirst.contains(f) else { return false }
    return s.unicodeScalars.allSatisfy { udidChars.contains($0) }
}

/// A job or keepalive name: [A-Za-z0-9._-]+, not starting with '.' or '-'.
/// It becomes part of file names and command arguments, so never '..' or
/// something read as an option.
private func isSectionName(_ name: Substring) -> Bool {
    guard let f = name.first, f != ".", f != "-" else { return false }
    return name.unicodeScalars.allSatisfy { nameChars.contains($0) }
}

/// A section header: kind and name (empty when none), or nil when it is not
/// one of ^\[(global|job|keepalive|photos)([[:space:]]+([A-Za-z0-9._-]+))?\]$
/// with a name that isSectionName accepts.
private func parseHeader(_ line: String) -> (String, String)? {
    guard line.hasPrefix("["), line.hasSuffix("]"), line.count >= 2 else { return nil }
    let inner = String(line.dropFirst().dropLast())
    for kind in ["global", "job", "keepalive", "photos"] where inner.hasPrefix(kind) {
        let rest = inner.dropFirst(kind.count)
        if rest.isEmpty { return (kind, "") }
        guard let f = rest.first, isSpace(f) else { continue }
        let name = rest.drop(while: isSpace)
        if isSectionName(name) { return (kind, String(name)) }
    }
    return nil
}

/// Reads the config into CFG, JOBS, KEEPALIVES and PHOTOS. A problem throws
/// with the message `die` prints; what was read until then stays.
func loadConfig(_ file: String) throws {
    guard isReadable(file), let text = readText(file) else {
        throw DieError(message: "config file not found: \(file) (start from config.example)")
    }
    var section = "", skind = ""
    var lines = text.components(separatedBy: "\n")
    if lines.last == "" { lines.removeLast() }
    for (i, raw) in lines.enumerated() {
        let n = i + 1
        let line = trimmed(raw)
        if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }

        if line.hasPrefix("[") && line.hasSuffix("]") {
            guard let (kind, name) = parseHeader(line) else {
                throw DieError(message: "\(file):\(n): invalid section header: \(line)")
            }
            skind = kind
            switch kind {
            case "global":
                guard name.isEmpty else { throw DieError(message: "\(file):\(n): [global] takes no name") }
                section = "global"
            case "photos":
                // A photo import runs like a job (run, auto, status, history,
                // stop), so it shares the jobs' names, logs and locks.
                guard !name.isEmpty else { throw DieError(message: "\(file):\(n): [photos] needs a name, e.g. [photos iphone]") }
                if JOBS.contains(name) { throw DieError(message: "\(file):\(n): duplicate job '\(name)'") }
                JOBS.append(name); PHOTOS.append(name)
                CFG["job.\(name).kind"] = "photos"
                section = "job.\(name)"
            default:
                guard !name.isEmpty else { throw DieError(message: "\(file):\(n): [\(kind)] needs a name, e.g. [\(kind) main]") }
                if kind == "job" {
                    if JOBS.contains(name) { throw DieError(message: "\(file):\(n): duplicate job '\(name)'") }
                    JOBS.append(name)
                } else {
                    if KEEPALIVES.contains(name) { throw DieError(message: "\(file):\(n): duplicate keepalive '\(name)'") }
                    KEEPALIVES.append(name)
                }
                section = "\(kind).\(name)"
            }
            continue
        }

        guard !section.isEmpty else { throw DieError(message: "\(file):\(n): setting outside of a section") }
        guard let eq = line.firstIndex(of: "=") else { throw DieError(message: "\(file):\(n): expected 'key = value'") }
        var key = Substring(line[..<eq])
        while let l = key.last, isSpace(l) { key = key.dropLast() }
        let k = String(key)
        var val = String(line[line.index(after: eq)...].drop(while: isSpace))
        // rsync_options keeps its quotes: they group words for rsync, e.g.
        // '--exclude=My Folder', and are removed when the options are split.
        if k != "rsync_options" && val.count >= 2 &&
            ((val.hasPrefix("\"") && val.hasSuffix("\"")) || (val.hasPrefix("'") && val.hasSuffix("'"))) {
            val = String(val.dropFirst().dropLast())
        }
        if val == "~" || val.hasPrefix("~/") { val = HOME + val.dropFirst() }

        let known = " " + (KNOWN_KEYS[skind] ?? []).joined(separator: " ") + " "
        guard known.contains(" \(k) ") else { throw DieError(message: "\(file):\(n): unknown setting '\(k)' in [\(skind)]") }
        if NUMERIC_KEYS.contains(k) {
            guard val.isDigits else { throw DieError(message: "\(file):\(n): '\(k)' must be a whole number") }
            // "060" -> 60: leading zeros would make invalid JSON
            let stripped = val.drop(while: { $0 == "0" })
            val = stripped.isEmpty ? "0" : String(stripped)
        }
        if BOOL_KEYS.contains(k) && val != "yes" && val != "no" {
            throw DieError(message: "\(file):\(n): '\(k)' must be yes or no")
        }
        if k == "exclude" {
            CFG["\(section).exclude", default: ""] += val + "\n"
        } else {
            CFG["\(section).\(k)"] = val
        }
    }

    for j in JOBS {
        switch CFG["job.\(j).kind"] ?? "files" {
        case "files":
            for ik in ["iphone_mode", "device", "delete_source", "iphone_clone"] where CFG["job.\(j).\(ik)"] != nil {
                throw DieError(message: "job '\(j)': '\(ik)' is only for iPhone jobs (kind = iphone)")
            }
        case "photos":
            guard PHOTOS.contains(j) else {
                throw DieError(message: "job '\(j)': 'kind' must be files or iphone (a photo import is a [photos \(j)] section)")
            }
            guard (CFG["job.\(j).folder"] ?? "").hasPrefix("/") else {
                throw DieError(message: "photo import '\(j)': 'folder' is required and must be an absolute path")
            }
            let dev = CFG["job.\(j).device"] ?? ""
            guard dev.isEmpty || isUDIDLike(dev) else {
                throw DieError(message: "photo import '\(j)': 'device' must be the iPhone's UDID, or empty for any iPhone")
            }
            CFG["job.\(j).dest"] = CFG["job.\(j).folder"]
            continue
        case "iphone":
            guard (CFG["job.\(j).source"] ?? "").isEmpty else {
                throw DieError(message: "job '\(j)': an iPhone job takes no 'source' (set 'device' to the iPhone's UDID)")
            }
            let mode = CFG["job.\(j).iphone_mode"] ?? "finder"
            guard mode == "finder" || mode == "direct" else {
                throw DieError(message: "job '\(j)': 'iphone_mode' must be finder or direct")
            }
            guard isUDIDLike(CFG["job.\(j).device"] ?? "") else {
                throw DieError(message: "job '\(j)': 'device' must be the iPhone's UDID (see: diskdiary iphone-devices)")
            }
            guard (CFG["job.\(j).delete_source"] ?? "no") == "no" || mode == "finder" else {
                throw DieError(message: "job '\(j)': 'delete_source' is only for iphone_mode = finder")
            }
            guard (CFG["job.\(j).dest"] ?? "").hasPrefix("/") else {
                throw DieError(message: "job '\(j)': 'dest' is required and must be an absolute path")
            }
            CFG["job.\(j).source"] = iphoneSource(j)
        default:
            throw DieError(message: "job '\(j)': 'kind' must be files or iphone")
        }
        guard !(CFG["job.\(j).source"] ?? "").isEmpty else { throw DieError(message: "job '\(j)': 'source' is required") }
        guard !(CFG["job.\(j).dest"] ?? "").isEmpty else { throw DieError(message: "job '\(j)': 'dest' is required") }
        guard CFG["job.\(j).source"]!.hasPrefix("/") && CFG["job.\(j).dest"]!.hasPrefix("/") else {
            throw DieError(message: "job '\(j)': 'source' and 'dest' must be absolute paths")
        }
    }
    for k in KEEPALIVES where !(CFG["keepalive.\(k).volume"] ?? "").hasPrefix("/") {
        throw DieError(message: "keepalive '\(k)': 'volume' must be an absolute path")
    }
}

/// Forgets a config read before (doctor tries one first).
func resetConfig() {
    CFG = [:]; JOBS = []; KEEPALIVES = []; PHOTOS = []
}

/// A job setting, or DEFAULT.
func jcfg(_ job: String, _ key: String, _ def: String = "") -> String { CFG["job.\(job).\(key)"] ?? def }
func isIphone(_ job: String) -> Bool { (CFG["job.\(job).kind"] ?? "files") == "iphone" }
func isPhotos(_ job: String) -> Bool { (CFG["job.\(job).kind"] ?? "files") == "photos" }
/// An iPhone job's mode: finder or direct.
func iphoneMode(_ job: String) -> String { CFG["job.\(job).iphone_mode"] ?? "finder" }
/// min_interval in minutes: a day by default for direct iPhone backups.
func minInterval(_ job: String) -> String {
    jcfg(job, "min_interval", isIphone(job) && iphoneMode(job) == "direct" ? "1440" : "60")
}

func mobilesync() -> String { TestHooks.env("DISKDIARY_MOBILESYNC") ?? (HOME + "/Library/Application Support/MobileSync") }

/// What an iPhone job copies into its snapshots.
func iphoneSource(_ job: String) -> String {
    let dev = CFG["job.\(job).device"] ?? ""
    if iphoneMode(job) == "direct" {
        var d = CFG["job.\(job).dest"] ?? ""
        if d.hasSuffix("/") { d.removeLast() }
        return "\(d)/\(IPHONE_WORK)/\(dev)"
    }
    return "\(mobilesync())/Backup/\(dev)"
}

/// Paths under the home folder are written as ~/..., so they still work for
/// a different user name on another Mac.
func homeRel(_ p: String) -> String { p.hasPrefix(HOME + "/") ? "~/" + p.dropFirst(HOME.count + 1) : p }

/// Saves JOB's settings (and the keepalives of its disk) next to its marker,
/// so `diskdiary adopt` can set the backup up again on another Mac.
/// Rewritten only when something changed; failure is only a warning.
func saveJobSettings(_ job: String) {
    let dest = jcfg(job, "dest")
    guard isFile("\(dest)/\(MARKER)"), markerMatches(dest, job) else { return }
    var lines = [
        "# diskdiary job settings, saved automatically after each backup.",
        "# 'diskdiary adopt' reads them to set this backup up on another Mac.",
        "# Edit the config instead: this file is overwritten.",
        "", "[job \(job)]",
    ]
    for key in KNOWN_KEYS["job"] ?? [] {
        guard let v = CFG["job.\(job).\(key)"] else { continue }
        if key == "source" && isIphone(job) { continue }   // computed from the device
        if key == "exclude" {
            for e in v.nonEmptyLines { lines.append("exclude = \(e)") }
        } else {
            lines.append("\(key) = \(homeRel(v))")
        }
    }
    for k in KEEPALIVES {
        let vol = CFG["keepalive.\(k).volume"] ?? ""
        guard dest == vol || dest.hasPrefix(vol + "/") else { continue }
        lines += ["", "[keepalive \(k)]"]
        for key in KNOWN_KEYS["keepalive"] ?? [] {
            if let v = CFG["keepalive.\(k).\(key)"] { lines.append("\(key) = \(homeRel(v))") }
        }
    }
    let text = lines.joined(separator: "\n")
    let file = "\(dest)/\(JOBFILE)"
    if isFile(file) && fileValue(file) == text { return }
    if !(writeText(file + ".tmp", text + "\n") && movePath(file + ".tmp", file)) {
        removeFile(file + ".tmp")
        warn("\(job): cannot save the job settings to \(file)")
    }
}
