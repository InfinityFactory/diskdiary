import Foundation

/// Sizes from the dry run the CLI makes before copying, printed as
/// `diskdiary-total: TOTAL_BYTES TO_COPY_BYTES`.
public struct RsyncTotals: Sendable, Equatable {
    /// Size of everything in the backup.
    public var total: Int64
    /// The part of it this run has to copy (the rest is already in place).
    public var toCopy: Int64

    public init(total: Int64, toCopy: Int64) {
        self.total = total
        self.toCopy = toCopy
    }

    public static func parse(_ line: String) -> RsyncTotals? {
        let parts = line.split(separator: " ")
        guard parts.count == 3, parts[0] == "diskdiary-total:",
              let t = Int64(parts[1]), let c = Int64(parts[2]), t >= 0, c >= 0
        else { return nil }
        return RsyncTotals(total: t, toCopy: min(c, t))
    }
}

/// One `rsync --info=progress2` line, e.g.
/// `      1.23G  42%   38.12MB/s    0:00:12 (xfr#5, to-chk=10/100)`.
///
/// rsync's own percentage only counts the bytes copied in this run: files
/// already in place (a resumed backup, or unchanged files linked to the
/// previous snapshot) are left out, so it can stay near 0% and end well
/// below 100%. With `totals` (from the CLI's dry run) `percent` counts the
/// files in place as done. Without them it falls back to the share of files
/// already checked (`to-chk`, only printed when a file finishes) and takes
/// whichever is further along.
public struct RsyncProgress: Sendable, Equatable {
    public var transferred: String
    /// rsync's percentage: bytes copied in this run.
    public var bytePercent: Int
    public var rate: String
    public var eta: String
    /// Files left to check and total files, from `to-chk=LEFT/TOTAL`.
    public var filesLeft: Int?
    public var filesTotal: Int?
    public var totals: RsyncTotals?

    public init(transferred: String, percent: Int, rate: String, eta: String,
                filesLeft: Int? = nil, filesTotal: Int? = nil, totals: RsyncTotals? = nil) {
        self.transferred = transferred
        self.bytePercent = percent
        self.rate = rate
        self.eta = eta
        self.filesLeft = filesLeft
        self.filesTotal = filesTotal
        self.totals = totals
    }

    public static func parse(_ line: String) -> RsyncProgress? {
        let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard parts.count >= 4,
              parts[1].hasSuffix("%"),
              let pct = Int(parts[1].dropLast()),
              parts[2].hasSuffix("/s"),
              parts[3].contains(":")
        else { return nil }
        var left: Int?, total: Int?
        if let r = line.range(of: #"to-chk=(\d+)/(\d+)"#, options: .regularExpression) {
            let nums = line[r].dropFirst("to-chk=".count).split(separator: "/")
            left = Int(nums[0]); total = Int(nums[1])
        }
        return RsyncProgress(transferred: String(parts[0]), percent: min(100, max(0, pct)),
                             rate: String(parts[2]), eta: String(parts[3]),
                             filesLeft: left, filesTotal: total)
    }

    /// Keep the file counts and totals of an earlier line when this one has none.
    public func merged(with previous: RsyncProgress?) -> RsyncProgress {
        guard let previous else { return self }
        var p = self
        if p.filesTotal == nil {
            p.filesLeft = previous.filesLeft
            p.filesTotal = previous.filesTotal
        }
        if p.totals == nil { p.totals = previous.totals }
        return p
    }

    /// "1.23G", "40.0MB", "20,000B", "980.5kB/s" -> bytes.
    public static func bytes(_ s: some StringProtocol) -> Double? {
        var t = String(s)
        if t.hasSuffix("/s") { t.removeLast(2) }
        t = t.replacingOccurrences(of: ",", with: "")
        if t.hasSuffix("B") { t.removeLast() }
        let units: [Character: Double] = ["K": 1, "k": 1, "M": 2, "G": 3, "T": 4, "P": 5]
        var mult = 1.0
        if let u = t.last, let power = units[u] {
            t.removeLast()
            // rsync's -h writes "40.0MB" for powers of 1000, "1.23G" for 1024.
            mult = pow(s.contains("B") ? 1000 : 1024, power)
        }
        guard let n = Double(t) else { return nil }
        return n * mult
    }

    var filePercent: Int? {
        guard let left = filesLeft, let total = filesTotal, total > 0 else { return nil }
        return min(100, max(0, (total - left) * 100 / total))
    }

    /// Bytes copied in this run, never more than the dry run said to copy.
    var copied: Double? {
        guard let totals, let b = Self.bytes(transferred) else { return nil }
        return min(b, Double(totals.toCopy))
    }

    /// How far the backup is, 0-100.
    public var percent: Int {
        if let totals, let copied {
            guard totals.total > 0 else { return 100 }
            let done = Double(totals.total - totals.toCopy) + copied
            return min(100, max(0, Int(done * 100 / Double(totals.total))))
        }
        return max(bytePercent, filePercent ?? 0)
    }

    /// Time left from what this run still has to copy, "0:00:12".
    var timeLeft: String? {
        guard let totals, let copied, let rate = Self.bytes(rate), rate > 0 else { return nil }
        let s = Int((Double(totals.toCopy) - copied) / rate)
        guard s > 0 else { return nil }
        return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }

    /// "42% · 38.12MB/s · 0:00:12 left". Without totals rsync's own time
    /// estimate is used, and only while its percentage leads: it ignores the
    /// files already in place.
    public var summary: String {
        var s = "\(percent)% · \(rate)"
        if totals != nil {
            if let left = timeLeft { s += " · \(left) left" }
        } else if eta != "0:00:00" && bytePercent >= (filePercent ?? 0) {
            s += " · \(eta) left"
        }
        return s
    }
}

/// Splits a byte stream into lines on `\n` or `\r` (rsync redraws progress with `\r`).
public struct LineSplitter {
    private var buffer = Data()

    public init() {}

    public mutating func feed(_ data: Data) -> [String] {
        buffer.append(data)
        var lines: [String] = []
        while let i = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            let chunk = buffer[buffer.startIndex..<i]
            buffer.removeSubrange(buffer.startIndex...i)
            if let s = String(data: chunk, encoding: .utf8), !s.isEmpty { lines.append(s) }
        }
        return lines
    }

    public mutating func flush() -> [String] {
        defer { buffer.removeAll() }
        guard let s = String(data: buffer, encoding: .utf8), !s.isEmpty else { return [] }
        return [s]
    }
}

/// A step of a long run that rsync's progress doesn't cover (an iPhone
/// backup with idevicebackup2, checks before deleting Finder's copy),
/// printed as `diskdiary-phase: TEXT`. A text ending in "42%" also gives
/// the share done.
public struct RunPhase: Sendable, Equatable {
    public var text: String
    public var percent: Int?

    public init(text: String, percent: Int? = nil) {
        self.text = text
        self.percent = percent
    }

    public static func parse(_ line: String) -> RunPhase? {
        let prefix = "diskdiary-phase: "
        guard line.hasPrefix(prefix) else { return nil }
        let text = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        var pct: Int?
        if text.hasSuffix("%"), let n = text.dropLast().split(separator: " ").last.flatMap({ Int($0) }), (0...100).contains(n) {
            pct = n
        }
        return RunPhase(text: text, percent: pct)
    }
}

/// rsync's file list, before anything is copied. With `--info=flist2` it
/// prints " 1,200 files..." every 100 files, then "109,730 files to
/// consider"; with --checksum this is when every file is read. The CLI
/// prints `diskdiary-scan: FILES checksum|list` first: how many files there
/// are, and whether they are read for their checksum or only listed.
public struct FileScan: Sendable, Equatable {
    public var total: Int?
    public var checksum: Bool
    public var done: Int = 0

    public init(total: Int?, checksum: Bool, done: Int = 0) {
        self.total = total
        self.checksum = checksum
        self.done = done
    }

    /// A `diskdiary-scan:` line.
    public static func parse(_ line: String) -> FileScan? {
        let parts = line.split(separator: " ")
        guard parts.count == 3, parts[0] == "diskdiary-scan:", ["checksum", "list"].contains(parts[2]) else { return nil }
        let n = Int(parts[1]).flatMap { $0 > 0 ? $0 : nil }
        return FileScan(total: n, checksum: parts[2] == "checksum")
    }

    /// The number of files in one of rsync's file-list lines.
    public static func count(_ line: String) -> Int? {
        let t = line.trimmingCharacters(in: .whitespaces)
        for suffix in [" files...", " files to consider", " file to consider"] where t.hasSuffix(suffix) {
            let n = t.dropLast(suffix.count).filter { $0 != "," && $0 != "." }
            return n.isEmpty ? nil : Int(n)
        }
        return nil
    }

    public var percent: Int? { total.map { min(100, done * 100 / max($0, 1)) } }

    public var text: String {
        let what = checksum ? "Checking every file (checksum)" : "Listing the files"
        guard let total else { return "\(what): \(done.formatted()) files" }
        return "\(what): \(min(done, total).formatted()) of \(total.formatted())"
    }
}
