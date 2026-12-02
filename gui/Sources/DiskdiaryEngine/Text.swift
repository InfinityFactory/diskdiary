import Darwin
import Foundation
import DiskdiaryCore

// Text helpers: JSON strings, times, sizes and durations, in the exact
// formats the command has always printed.

extension String {
    /// Without trailing newlines, as a shell's $(...) gives it.
    var chompingNewlines: String {
        var s = Substring(self)
        while s.hasSuffix("\n") { s = s.dropLast() }
        return String(s)
    }

    /// Lines as zsh's ${(f)...} splits them: on newlines, empty ones dropped.
    var nonEmptyLines: [String] {
        split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }

    /// Lines as zsh's "${(@f)...}" splits them: every line, also empty ones;
    /// none for an empty string.
    var allLines: [String] {
        if isEmpty { return [] }
        return components(separatedBy: "\n")
    }

    /// Bytes as C compares them (LC_ALL=C sort).
    func cLess(_ other: String) -> Bool { Array(utf8).lexicographicallyPrecedes(Array(other.utf8)) }

    /// A whole non-negative number (zsh's <->).
    var isDigits: Bool { !isEmpty && unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 } }

    /// Characters 1-based from FROM to TO (zsh's ${s[FROM,TO]}).
    func zslice(_ from: Int, _ to: Int) -> String {
        let a = Array(self)
        let n = a.count
        var f = from < 0 ? n + from + 1 : from
        var t = to < 0 ? n + to + 1 : to
        f = max(f, 1); t = min(t, n)
        if f > t { return "" }
        return String(a[(f - 1)..<t])
    }
}

/// A JSON string literal, as the command writes it: \ " newline tab and
/// return escaped, other control characters dropped.
func jsonStr(_ s: String) -> String {
    var r = "\""
    for u in s.unicodeScalars {
        switch u {
        case "\\": r += "\\\\"
        case "\"": r += "\\\""
        case "\n": r += "\\n"
        case "\t": r += "\\t"
        case "\r": r += "\\r"
        default:
            if u.properties.generalCategory == .control { continue }
            r.unicodeScalars.append(u)
        }
    }
    return r + "\""
}

func jsonBool(_ b: Bool) -> String { b ? "true" : "false" }

/// S for a terminal: control characters (C0 but tab, DEL, C1) become ?, so
/// a name read from a disk or a device cannot send escape sequences. With
/// LINES, line breaks are kept (output made of several lines).
func printable(_ s: String, lines: Bool = false) -> String {
    var r = ""
    r.unicodeScalars.reserveCapacity(s.unicodeScalars.count)
    for u in s.unicodeScalars {
        let v = u.value
        if (v < 0x20 && u != "\t" && !(lines && u == "\n")) || (v >= 0x7f && v < 0xa0) {
            r.unicodeScalars.append("?")
        } else {
            r.unicodeScalars.append(u)
        }
    }
    return r
}

/// A whole number read from a file (history, check results, state), as a
/// JSON number: FALLBACK when it is missing, damaged or out of range, so one
/// bad value never makes the whole output invalid JSON.
func jsonInt(_ s: String?, or fallback: String = "0") -> String {
    guard let s, let n = Int(s) else { return fallback }
    return String(n)
}

/// Epoch seconds now.
func now() -> Int { Int(time(nil)) }

/// strftime FORMAT for EPOCH in local time.
func strftime(_ fmt: String, _ epoch: Int) -> String {
    var t = time_t(epoch)
    var tm = tm()
    localtime_r(&t, &tm)
    var buf = [CChar](repeating: 0, count: 256)
    let n = Darwin.strftime(&buf, buf.count, fmt, &tm)
    return String(cString: Array(buf[0..<n]) + [0])
}

/// The epoch of a time written as FORMAT in local time (date -j -f FORMAT), or nil.
func parseLocalTime(_ s: String, _ fmt: String) -> Int? {
    var tm = tm()
    var nowT = time(nil)
    localtime_r(&nowT, &tm)
    guard let end = s.withCString({ strptime($0, fmt, &tm) }) else { return nil }
    _ = end
    tm.tm_isdst = -1
    let t = mktime(&tm)
    return t == -1 ? nil : Int(t)
}

/// A snapshot name's time (YYYY-MM-DD_HHMMSS, local), or nil.
func snapEpoch(_ name: String) -> Int? { parseLocalTime(name, "%Y-%m-%d_%H%M%S") }

/// "5 min ago", "3 h ago", "2 days ago".
/// "just now", "5 min ago", "1 day ago": the app's wording (DiskdiaryCore).
func humanAge(_ s: Int) -> String { DiskdiaryCore.humanAge(seconds: s) }

/// "45 s", "3 min", "2 h 05 min".
func humanDuration(_ s: Int) -> String {
    if s < 60 { return "\(s) s" }
    if s < 3600 { return "\(s / 60) min" }
    return String(format: "%d h %02d min", s / 3600, s % 3600 / 60)
}

/// Bytes in decimal units: "512 B", "1.5 KB", "3.2 GB".
func humanSize(_ bytes: Double) -> String {
    var b = bytes
    let u = ["B", "KB", "MB", "GB", "TB"]
    var i = 0
    while b >= 1000 && i < 4 { b /= 1000; i += 1 }
    if i == 0 { return "\(Int(b)) \(u[0])" }
    return String(format: "%.1f %@", b, u[i])
}
func humanSize(_ bytes: Int) -> String { humanSize(Double(bytes)) }

/// "within a day", "in about 5 days", "in about 9 weeks", "in about 4 months".
func forecastText(_ d: Int) -> String {
    if d < 1 { return "within a day" }
    if d < 14 { return "in about \(d) day\(d == 1 ? "" : "s")" }
    if d < 120 { return "in about \((d + 3) / 7) weeks" }
    return "in about \((d + 15) / 30) months"
}

/// Splits rsync_options as zsh's ${(Q)${(z)...}} does: shell words, with
/// their quotes removed.
func shellWords(_ s: String) -> [String] {
    var words: [String] = []
    var cur = ""
    var inWord = false
    let c = Array(s)
    var i = 0
    func endWord() { if inWord { words.append(cur) }; cur = ""; inWord = false }
    while i < c.count {
        let ch = c[i]
        if ch == " " || ch == "\t" || ch == "\n" { endWord(); i += 1; continue }
        if ";|&<>()".contains(ch) {
            // Shell operators are words of their own.
            endWord()
            var op = String(ch)
            if i + 1 < c.count, (ch == "|" || ch == "&" || ch == ">" || ch == "<" || ch == ";"), c[i + 1] == ch {
                op.append(c[i + 1]); i += 1
            }
            words.append(op); i += 1; continue
        }
        inWord = true
        if ch == "\\" {
            if i + 1 < c.count { cur.append(c[i + 1]); i += 2 } else { i += 1 }
            continue
        }
        if ch == "'" {
            i += 1
            while i < c.count && c[i] != "'" { cur.append(c[i]); i += 1 }
            i += 1
            continue
        }
        if ch == "\"" {
            i += 1
            while i < c.count && c[i] != "\"" {
                if c[i] == "\\", i + 1 < c.count, "$`\"\\\n".contains(c[i + 1]) { cur.append(c[i + 1]); i += 2; continue }
                cur.append(c[i]); i += 1
            }
            i += 1
            continue
        }
        cur.append(ch); i += 1
    }
    endWord()
    return words
}

/// A word as zsh's ${(q-)...} quotes it for a command line: the parts
/// between single quotes are quoted only when they need it, and the
/// single quotes become \'.
func shellQuoteMinimal(_ s: String) -> String {
    if s.isEmpty { return "''" }
    let special = Set(" \t\n|&;<>()$`\"\\*?[]#{}^")
    let parts = s.components(separatedBy: "'")
    return parts.enumerated().map { i, part -> String in
        let needs = part.contains(where: { special.contains($0) })
            || (i == 0 && (part.hasPrefix("~") || part.hasPrefix("=")))
        return needs ? "'" + part + "'" : part
    }.joined(separator: "\\'")
}
