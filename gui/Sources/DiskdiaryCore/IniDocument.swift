import Foundation

/// The diskdiary config file, edited in place: only the keys and sections
/// that change are touched, so comments and layout survive.
public struct IniDocument: Sendable, Equatable {
    public enum Kind: String, Sendable { case global, job, keepalive, photos }

    public struct SectionID: Hashable, Sendable {
        public var kind: Kind
        public var name: String  // empty for [global]
        public init(_ kind: Kind, _ name: String = "") { self.kind = kind; self.name = name }

        var header: String { name.isEmpty ? "[\(kind.rawValue)]" : "[\(kind.rawValue) \(name)]" }
    }

    public private(set) var lines: [String]

    public init(text: String) {
        // Files saved with CRLF line endings: the CLI accepts them, so drop the \r.
        var l = text.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        if l.last == "" { l.removeLast() }
        lines = l
    }

    public var text: String { lines.joined(separator: "\n") + "\n" }

    // MARK: parsing

    static func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces) }

    static func parseHeader(_ line: String) -> SectionID? {
        let t = trimmed(line)
        guard t.hasPrefix("["), t.hasSuffix("]") else { return nil }
        let inner = t.dropFirst().dropLast().split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard let first = inner.first, let kind = Kind(rawValue: String(first)) else { return nil }
        if inner.count == 1 { return SectionID(kind) }
        if inner.count == 2 { return SectionID(kind, String(inner[1])) }
        return nil
    }

    /// (key, value) for a setting line; nil for comments, blanks and headers.
    static func parseSetting(_ line: String) -> (key: String, value: String)? {
        let t = trimmed(line)
        guard !t.isEmpty, !t.hasPrefix("#"), !t.hasPrefix(";"), !t.hasPrefix("["),
              let eq = t.firstIndex(of: "=") else { return nil }
        let key = trimmed(String(t[..<eq]))
        var val = trimmed(String(t[t.index(after: eq)...]))
        // rsync_options keeps its quotes: like the CLI, they group words for rsync.
        if key != "rsync_options", val.count >= 2,
           (val.hasPrefix("\"") && val.hasSuffix("\"")) || (val.hasPrefix("'") && val.hasSuffix("'")) {
            val = String(val.dropFirst().dropLast())
        }
        return (key, val)
    }

    /// Line range of a section: header line ..< next header (or end).
    func range(of id: SectionID) -> Range<Int>? {
        guard let start = lines.firstIndex(where: { Self.parseHeader($0) == id }) else { return nil }
        var end = start + 1
        while end < lines.count, Self.parseHeader(lines[end]) == nil { end += 1 }
        return start..<end
    }

    public func sections(_ kind: Kind) -> [String] {
        lines.compactMap { Self.parseHeader($0) }.filter { $0.kind == kind }.map(\.name)
    }

    public func hasSection(_ id: SectionID) -> Bool { range(of: id) != nil }

    /// A backup job or a photo import called NAME: they share one namespace
    /// (the engine refuses a [job x] and a [photos x] as "duplicate job").
    public func hasJobNamed(_ name: String) -> Bool {
        hasSection(.init(.job, name)) || hasSection(.init(.photos, name))
    }

    /// All values of KEY in a section, in file order.
    public func values(_ id: SectionID, _ key: String) -> [String] {
        guard let r = range(of: id) else { return [] }
        return lines[r].dropFirst().compactMap { Self.parseSetting($0) }.filter { $0.key == key }.map(\.value)
    }

    public func value(_ id: SectionID, _ key: String) -> String? { values(id, key).last }

    // MARK: editing

    /// Replace every value of KEY in the section with VALUES (empty removes the key).
    /// The first existing line is reused, so the key stays where it was.
    public mutating func set(_ id: SectionID, _ key: String, _ values: [String]) {
        if range(of: id) == nil {
            if values.isEmpty { return }
            addSection(id)
        }
        guard let r = range(of: id) else { return }
        let existing = r.dropFirst().filter { Self.parseSetting(lines[$0])?.key == key }
        // One line per value: a newline in a value (a folder name can have
        // one) must not start a section or a setting of its own.
        let newLines = values.map { v in
            "\(key) = " + v.unicodeScalars.filter { $0 != "\n" && $0 != "\r" && $0.properties.generalCategory != .lineSeparator
                && $0.properties.generalCategory != .paragraphSeparator }.map(String.init).joined()
        }
        if let first = existing.first {
            for i in existing.reversed() { lines.remove(at: i) }
            lines.insert(contentsOf: newLines, at: first)
        } else if !newLines.isEmpty {
            // After the last setting of the section, or right after the header.
            let lastSetting = r.dropFirst().last(where: { Self.parseSetting(lines[$0]) != nil }) ?? r.lowerBound
            lines.insert(contentsOf: newLines, at: lastSetting + 1)
        }
    }

    public mutating func set(_ id: SectionID, _ key: String, _ value: String?) {
        let v = value.map(Self.trimmed) ?? ""
        set(id, key, v.isEmpty ? [] : [v])
    }

    /// Write a yes/no key, but leave the file alone when it is at its default and not present.
    public mutating func setBool(_ id: SectionID, _ key: String, _ value: Bool, default def: Bool) {
        if value == def && self.value(id, key) == nil { return }
        set(id, key, [value ? "yes" : "no"])
    }

    public mutating func addSection(_ id: SectionID) {
        guard range(of: id) == nil else { return }
        if id.kind == .global {
            // [global] goes first so that it reads naturally.
            let at = lines.firstIndex(where: { Self.parseHeader($0) != nil }) ?? lines.count
            lines.insert(contentsOf: [id.header, ""], at: at)
            return
        }
        while let last = lines.last, Self.trimmed(last).isEmpty { lines.removeLast() }
        if !lines.isEmpty { lines.append("") }
        lines.append(id.header)
    }

    public mutating func removeSection(_ id: SectionID) {
        guard var r = range(of: id) else { return }
        // Take trailing blank lines with it, but keep comments that introduce the next section.
        var end = r.upperBound
        while end > r.lowerBound + 1, !Self.trimmed(lines[end - 1]).isEmpty,
              Self.parseSetting(lines[end - 1]) == nil { end -= 1 }
        // Lines between the last setting and the next header that are comments stay.
        r = r.lowerBound..<end
        lines.removeSubrange(r)
        while let last = lines.last, Self.trimmed(last).isEmpty { lines.removeLast() }
    }
}

// MARK: - typed views used by the settings editor

/// A job as edited in Settings. Numbers are strings: empty means "use the default".
public struct JobConfig: Equatable, Sendable, Identifiable {
    public var name: String
    public var source = ""
    public var dest = ""
    public var sourceUUID = ""
    public var destUUID = ""
    public var excludes: [String] = []
    public var defaultExcludes = true
    public var skipCaches = true
    public var skipBackupExcluded = false
    public var crossMounts = false
    public var keepLast = ""
    public var keepHourly = ""
    public var keepDaily = ""
    public var keepWeekly = ""
    public var keepMonthly = ""
    public var keepYearly = ""
    public var auto = true
    public var minInterval = ""
    public var minFreeGB = ""
    public var maxShrink = ""
    public var verifyEvery = ""
    public var allowInternal = false
    public var rsyncOptions = ""
    /// An iPhone backup (`kind = iphone`) instead of a folder or disk.
    public var isIPhone = false
    /// finder (snapshots of Finder's backups) or direct (idevicebackup2).
    public var iphoneMode = "finder"
    /// The iPhone's UDID.
    public var device = ""
    /// Finder mode: delete Finder's backup from the Mac once a snapshot holds it.
    public var deleteSource = false

    public var id: String { name }

    /// The default for KEY in this job: iPhone backups in direct mode run at most daily.
    public func defaultValue(_ key: String) -> String {
        if key == "min_interval", isIPhone, iphoneMode == "direct" { return "1440" }
        return Self.defaults[key] ?? ""
    }

    public init(name: String) { self.name = name }

    public static let defaults: [String: String] = [
        "keep_last": "10", "keep_hourly": "24", "keep_daily": "30", "keep_weekly": "12",
        "keep_monthly": "24", "keep_yearly": "10", "min_interval": "60", "max_shrink": "50",
        "verify_every": "30",
    ]

    static let numberKeys: [(String, WritableKeyPath<JobConfig, String>)] = [
        ("keep_last", \.keepLast), ("keep_hourly", \.keepHourly), ("keep_daily", \.keepDaily),
        ("keep_weekly", \.keepWeekly), ("keep_monthly", \.keepMonthly), ("keep_yearly", \.keepYearly),
        ("min_interval", \.minInterval), ("min_free_gb", \.minFreeGB), ("max_shrink", \.maxShrink),
        ("verify_every", \.verifyEvery),
    ]

    static let stringKeys: [(String, WritableKeyPath<JobConfig, String>)] = [
        ("source", \.source), ("dest", \.dest), ("source_uuid", \.sourceUUID),
        ("dest_uuid", \.destUUID), ("rsync_options", \.rsyncOptions),
    ]

    public init(from doc: IniDocument, name: String) {
        self.name = name
        let id = IniDocument.SectionID(.job, name)
        for (k, p) in Self.stringKeys + Self.numberKeys { self[keyPath: p] = doc.value(id, k) ?? "" }
        excludes = doc.values(id, "exclude")
        defaultExcludes = doc.value(id, "default_excludes") != "no"
        skipCaches = doc.value(id, "skip_caches") != "no"
        skipBackupExcluded = doc.value(id, "skip_backup_excluded") == "yes"
        crossMounts = doc.value(id, "cross_mounts") == "yes"
        auto = doc.value(id, "auto") != "no"
        allowInternal = doc.value(id, "allow_internal") == "yes"
        isIPhone = doc.value(id, "kind") == "iphone"
        iphoneMode = doc.value(id, "iphone_mode") ?? "finder"
        device = doc.value(id, "device") ?? ""
        deleteSource = doc.value(id, "delete_source") == "yes"
    }

    public func write(to doc: inout IniDocument) {
        let id = IniDocument.SectionID(.job, name)
        doc.addSection(id)
        for (k, p) in Self.stringKeys + Self.numberKeys { doc.set(id, k, self[keyPath: p]) }
        doc.set(id, "exclude", excludes.map(IniDocument.trimmed).filter { !$0.isEmpty })
        doc.setBool(id, "default_excludes", defaultExcludes, default: true)
        doc.setBool(id, "skip_caches", skipCaches, default: true)
        doc.setBool(id, "skip_backup_excluded", skipBackupExcluded, default: false)
        doc.setBool(id, "cross_mounts", crossMounts, default: false)
        doc.setBool(id, "auto", auto, default: true)
        doc.setBool(id, "allow_internal", allowInternal, default: false)
        if isIPhone {
            // The CLI works out the source of an iPhone job and refuses one in the file.
            doc.set(id, "source", nil)
            doc.set(id, "kind", "iphone")
            doc.set(id, "iphone_mode", iphoneMode == "finder" && doc.value(id, "iphone_mode") == nil ? nil : iphoneMode)
            doc.set(id, "device", device)
            if iphoneMode == "finder" { doc.setBool(id, "delete_source", deleteSource, default: false) }
            else { doc.set(id, "delete_source", nil) }
        } else {
            for k in ["kind", "iphone_mode", "device", "delete_source"] { doc.set(id, k, nil) }
        }
    }

    /// Problems the CLI would also reject, phrased for the editor.
    public func problems() -> [String] {
        var p: [String] = []
        if !JobConfig.isValidName(name) { p.append("Name can only use letters, digits, dots, dashes and underscores, and cannot start with a dot or a dash.") }
        if isIPhone {
            if device.isEmpty { p.append("Choose the iPhone to back up.") }
            else if !Self.isValidDevice(device) { p.append("The device ID can only use letters, digits and dashes.") }
            if iphoneMode != "finder" && iphoneMode != "direct" { p.append("Choose how to back up the iPhone.") }
        } else if !Self.isAbsolute(source) { p.append("Choose a source folder.") }
        if !Self.isAbsolute(dest) { p.append("Choose a destination folder.") }
        for (k, path) in Self.numberKeys where !self[keyPath: path].isEmpty && Int(self[keyPath: path]) == nil {
            p.append("\(k) must be a whole number.")
        }
        return p
    }

    /// A UDID, as the CLI accepts it.
    public static func isValidDevice(_ s: String) -> Bool {
        guard let f = s.unicodeScalars.first, CharacterSet.alphanumerics.contains(f), f.isASCII else { return false }
        return s.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-") }
    }

    /// An absolute path, or one under ~ (the CLI expands it; `adopt` writes these).
    public static func isAbsolute(_ s: String) -> Bool {
        s.hasPrefix("/") || s == "~" || s.hasPrefix("~/")
    }

    /// This draft's changes since ORIGINAL, applied to CURRENT (the job as the
    /// file has it now), so edits made elsewhere meanwhile, such as an exclude
    /// added from What Changes Most, are not overwritten.
    public func changes(since original: JobConfig, appliedTo current: JobConfig) -> JobConfig {
        var r = current
        r.name = name
        func take<T: Equatable>(_ p: WritableKeyPath<JobConfig, T>) {
            if self[keyPath: p] != original[keyPath: p] { r[keyPath: p] = self[keyPath: p] }
        }
        for (_, p) in Self.stringKeys + Self.numberKeys { take(p) }
        take(\.excludes); take(\.defaultExcludes); take(\.skipCaches)
        take(\.skipBackupExcluded); take(\.auto); take(\.allowInternal); take(\.crossMounts)
        take(\.isIPhone); take(\.iphoneMode); take(\.device); take(\.deleteSource)
        return r
    }

    /// Letters, digits, '.', '_' and '-', not starting with '.' or '-' (the
    /// engine refuses those: '..' or an option-like name as a file name).
    public static func isValidName(_ s: String) -> Bool {
        guard let f = s.first, f != ".", f != "-" else { return false }
        return s.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII || "._-".unicodeScalars.contains($0)
        }
    }
}

/// A photo import (`[photos NAME]`) as edited in Settings.
public struct PhotosConfig: Equatable, Sendable, Identifiable {
    public var name: String
    /// The iPhone's UDID; empty: any iPhone.
    public var device = ""
    public var folder = ""
    public var byYear = false
    public var deleteFromDevice = false
    /// compare_contents: compare the bytes of files already in the folder
    /// instead of the quick check (name, size, date taken).
    public var compareContents = false
    public var auto = true
    public var minInterval = ""
    public var id: String { name }

    public static let defaultMinInterval = "60"

    public init(name: String) { self.name = name }

    public init(from doc: IniDocument, name: String) {
        self.name = name
        let id = IniDocument.SectionID(.photos, name)
        device = doc.value(id, "device") ?? ""
        folder = doc.value(id, "folder") ?? ""
        byYear = doc.value(id, "by_year") == "yes"
        deleteFromDevice = doc.value(id, "delete_from_device") == "yes"
        compareContents = doc.value(id, "compare_contents") == "yes"
        auto = doc.value(id, "auto") != "no"
        minInterval = doc.value(id, "min_interval") ?? ""
    }

    public func write(to doc: inout IniDocument) {
        let id = IniDocument.SectionID(.photos, name)
        doc.addSection(id)
        doc.set(id, "device", device)
        doc.set(id, "folder", folder)
        doc.setBool(id, "by_year", byYear, default: false)
        doc.setBool(id, "delete_from_device", deleteFromDevice, default: false)
        doc.setBool(id, "compare_contents", compareContents, default: false)
        doc.setBool(id, "auto", auto, default: true)
        doc.set(id, "min_interval", minInterval)
    }

    public func problems() -> [String] {
        var p: [String] = []
        if !JobConfig.isValidName(name) { p.append("Name can only use letters, digits, dots, dashes and underscores, and cannot start with a dot or a dash.") }
        if !device.isEmpty && !JobConfig.isValidDevice(device) { p.append("The device ID can only use letters, digits and dashes.") }
        if !JobConfig.isAbsolute(folder) { p.append("Choose the folder for the photos.") }
        if !minInterval.isEmpty && Int(minInterval) == nil { p.append("min_interval must be a whole number.") }
        return p
    }

    /// The folder with ~ expanded, as the CLI reads it.
    public var folderPath: String { (folder as NSString).expandingTildeInPath }

    /// This draft's changes since ORIGINAL, applied to CURRENT (see JobConfig).
    public func changes(since original: PhotosConfig, appliedTo current: PhotosConfig) -> PhotosConfig {
        var r = current
        r.name = name
        func take<T: Equatable>(_ p: WritableKeyPath<PhotosConfig, T>) {
            if self[keyPath: p] != original[keyPath: p] { r[keyPath: p] = self[keyPath: p] }
        }
        take(\.device); take(\.folder); take(\.byYear); take(\.deleteFromDevice); take(\.compareContents); take(\.auto); take(\.minInterval)
        return r
    }
}

public struct KeepaliveConfig: Equatable, Sendable, Identifiable {
    public var name: String
    public var volume = ""
    public var volumeUUID = ""
    public var interval = ""
    public var id: String { name }

    public init(name: String) { self.name = name }

    public init(from doc: IniDocument, name: String) {
        self.name = name
        let id = IniDocument.SectionID(.keepalive, name)
        volume = doc.value(id, "volume") ?? ""
        volumeUUID = doc.value(id, "volume_uuid") ?? ""
        interval = doc.value(id, "interval") ?? ""
    }

    public func write(to doc: inout IniDocument) {
        let id = IniDocument.SectionID(.keepalive, name)
        doc.addSection(id)
        doc.set(id, "volume", volume)
        doc.set(id, "volume_uuid", volumeUUID)
        doc.set(id, "interval", interval)
    }

    public func problems() -> [String] {
        var p: [String] = []
        if !JobConfig.isValidName(name) { p.append("Name can only use letters, digits, dots, dashes and underscores, and cannot start with a dot or a dash.") }
        if !volume.hasPrefix("/") { p.append("Choose a volume.") }
        if !interval.isEmpty && Int(interval) == nil { p.append("interval must be a whole number.") }
        return p
    }
}

public struct GlobalConfig: Equatable, Sendable {
    public var rsync = ""
    public var logDir = ""
    public var notify = true
    /// Keep rsync's own output of each backup (`rsync_log`), for the app's
    /// rsync Output window.
    public var rsyncLog = false

    public init() {}

    public init(from doc: IniDocument) {
        let id = IniDocument.SectionID(.global)
        rsync = doc.value(id, "rsync") ?? ""
        logDir = doc.value(id, "log_dir") ?? ""
        notify = doc.value(id, "notify") != "no"
        rsyncLog = doc.value(id, "rsync_log") == "yes"
    }

    public func write(to doc: inout IniDocument) {
        let id = IniDocument.SectionID(.global)
        doc.set(id, "rsync", rsync)
        doc.set(id, "log_dir", logDir)
        if !doc.hasSection(id) && notify && !rsyncLog { return }
        doc.setBool(id, "notify", notify, default: true)
        doc.setBool(id, "rsync_log", rsyncLog, default: false)
    }
}
