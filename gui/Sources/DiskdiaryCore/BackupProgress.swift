import Foundation

/// How far a running backup is, whoever started it. The engine writes it to
/// a file while it works; `status --json` reports it, and with --progress it
/// is also printed as `diskdiary-progress: JSON`.
public struct BackupProgress: Codable, Sendable, Equatable {
    /// The process doing the backup.
    public var pid: Int
    /// What is going on: "Looking for changes", "Deleting old snapshots", ...
    public var phase: String
    /// Files and folders handled so far, 0 when the step doesn't count them.
    public var done: Int
    /// About how many there are (as of the last snapshot); nil when unknown.
    public var total: Int?
    /// Bytes of new data copied so far.
    public var copied: Int
    /// New data this run has to copy; nil when unknown (automatic backups
    /// don't look ahead).
    public var toCopy: Int?
    /// Bytes per second while a file is being copied, nil otherwise.
    public var rate: Int?
    /// The folder being worked on, relative to the source.
    public var folder: String
    /// When this was written (epoch).
    public var updated: Int

    public init(pid: Int, phase: String, done: Int = 0, total: Int? = nil, copied: Int = 0,
                toCopy: Int? = nil, rate: Int? = nil, folder: String = "", updated: Int = 0) {
        self.pid = pid; self.phase = phase; self.done = done; self.total = total; self.copied = copied
        self.toCopy = toCopy; self.rate = rate; self.folder = folder; self.updated = updated
    }

    public static let prefix = "diskdiary-progress: "

    public static func decode(_ data: Data) -> BackupProgress? {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return try? d.decode(BackupProgress.self, from: data)
    }

    public static func parse(_ line: String) -> BackupProgress? {
        guard line.hasPrefix(prefix) else { return nil }
        return decode(Data(line.dropFirst(prefix.count).utf8))
    }

    /// On one line.
    public var json: String {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }

    /// 0-99, by files handled: the total is the last snapshot's, so it is
    /// never shown as finished before the backup is.
    public var percent: Int? {
        if let total, total > 0, done > 0 { return min(99, done * 100 / total) }
        return RunPhase.parse("diskdiary-phase: " + phase)?.percent
    }

    /// "Copying new files: 412,345 of about 667,134 checked (61%)"
    public var headline: String {
        guard done > 0 else { return phase }
        let what = rate != nil ? "Copying new files" : phase
        guard let total, total > 0, done <= total else { return "\(what): \(done.formatted()) checked" }
        return "\(what): \(done.formatted()) of about \(total.formatted()) checked (\(percent ?? 0)%)"
    }

    /// "12.4 GB copied · 88 MB/s · in Photos/2026", nil when there is nothing to add.
    public var detail: String? {
        let parts = [amounts, folder.isEmpty ? nil : "in \(folder)"].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "12.4 GB of 1.09 TB copied · 88 MB/s": the menu shows it on a line of
    /// its own, so a long folder name never hides the speed.
    public var amounts: String? {
        var parts: [String] = []
        if done > 0 {
            if copied > 0 {
                let of = toCopy.map { $0 >= copied ? " of \(Self.size($0))" : "" } ?? ""
                parts.append("\(Self.size(copied))\(of) copied")
            } else {
                parts.append("nothing new to copy yet")
            }
        }
        if let rate, rate > 0 { parts.append("\(Self.size(rate))/s") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func size(_ n: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }
}

/// One line of rsync's `-ii --out-format="@dd %i %l %n%L"`: an entry rsync
/// has handled, changed or not.
public struct RsyncItem: Sendable, Equatable {
    public static let options = ["-ii", "--out-format=@dd %i %l %n%L"]

    /// rsync's 11 characters: ">f+++++++++", "hf", "*deleting", ...
    public var flags: String
    public var name: String

    public init(flags: String, name: String) { self.flags = flags; self.name = name }

    /// Parses a line without its end; nil when it is not such a line.
    public static func parse(_ line: String) -> RsyncItem? {
        guard line.hasPrefix("@dd ") else { return nil }
        let rest = Array(line.utf8.dropFirst(4))
        guard rest.count > 12 else { return nil }
        let flags = String(decoding: rest[0..<11], as: UTF8.self)
        // The size comes next, right-aligned; the name follows one space.
        var i = 11
        while i < rest.count, rest[i] == 0x20 { i += 1 }
        let digits = i
        while i < rest.count, rest[i] >= 0x30, rest[i] <= 0x39 { i += 1 }
        guard i > digits, i < rest.count, rest[i] == 0x20 else { return nil }
        return RsyncItem(flags: flags, name: String(decoding: rest[(i + 1)...], as: UTF8.self))
    }

    public var deleted: Bool { flags.hasPrefix("*") }

    /// Worth a line in rsync's log: copied, created, changed or deleted, not
    /// just linked to the last snapshot or left in place.
    public var changed: Bool {
        guard let c = flags.first else { return false }
        return "<>*".contains(c) || flags.dropFirst(2).contains { $0 != " " && $0 != "." }
    }

    /// The first two folders of NAME.
    public var folder: String {
        // A symlink's name ends with " -> TARGET".
        let name = flags.dropFirst().first == "L" ? name.components(separatedBy: " -> ")[0] : name
        let parts = name.split(separator: "/", omittingEmptySubsequences: true)
        let dirs = name.hasSuffix("/") ? parts[...] : parts.dropLast()
        let f = dirs.prefix(2).joined(separator: "/")
        return f == "." ? "" : f
    }
}
