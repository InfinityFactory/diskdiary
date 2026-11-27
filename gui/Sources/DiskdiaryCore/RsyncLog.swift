import Foundation

/// rsync's own log of a job's last backup (`rsync_log = yes`), written by
/// rsync to `LOG_DIR/rsync/JOB.log`: one `--itemize-changes` line per file
/// it copied, then its statistics. The file can grow to millions of lines,
/// so only its end is ever read.
public enum RsyncLog {
    public static func path(logDir: String, job: String) -> String {
        (logDir as NSString).appendingPathComponent("rsync/\(job).log")
    }

    /// The last `lines` lines of the file, read from at most its last
    /// `maxBytes`, without rsync's "2026/11/13 18:13:02 [24486] " prefix.
    /// Nil when there is no file.
    public static func tail(path: String, lines: Int = 200, maxBytes: Int = 64 * 1024) -> Tail? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        guard let size = try? h.seekToEnd() else { return nil }
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        guard (try? h.seek(toOffset: start)) != nil, let data = try? h.readToEnd() ?? Data() else { return nil }
        let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        return Tail(size: size, modified: modified, lines: lastLines(data, count: lines, partialStart: start > 0))
    }

    public struct Tail: Sendable, Equatable {
        /// Size of the whole file, in bytes.
        public var size: UInt64
        public var modified: Date?
        public var lines: [String]
    }

    /// The last COUNT lines of DATA. PARTIALSTART: DATA begins mid-line, so its
    /// first line is dropped.
    public static func lastLines(_ data: Data, count: Int, partialStart: Bool) -> [String] {
        var parts = data.split(separator: 0x0A, omittingEmptySubsequences: false)
        if partialStart, !parts.isEmpty { parts.removeFirst() }
        if parts.last?.isEmpty == true { parts.removeLast() }
        return parts.suffix(count).map { stripPrefix(String(decoding: $0, as: UTF8.self)) }
    }

    /// "2026/11/13 18:13:02 [24486] >f+++++++++ a.txt" -> ">f+++++++++ a.txt".
    public static func stripPrefix(_ line: String) -> String {
        guard let r = line.range(of: #"^\d{4}/\d\d/\d\d \d\d:\d\d:\d\d \[\d+\] "#, options: .regularExpression)
        else { return line }
        return String(line[r.upperBound...])
    }

    public enum Kind: Sendable { case copied, deleted, error, other }

    /// What a line is about, for its colour.
    public static func kind(_ line: String) -> Kind {
        if line.hasPrefix("*deleting") { return .deleted }
        if line.hasPrefix("rsync:") || line.hasPrefix("rsync error") || line.hasPrefix("ERROR") { return .error }
        if line.range(of: #"^[<>ch.][fdLDS]\S{9} "#, options: .regularExpression) != nil { return .copied }
        return .other
    }
}
