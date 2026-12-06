import Foundation

/// The pure part of the app's update check: reading GitHub's answer and
/// comparing versions. The app shows a version found here, and puts the
/// running app's own version into a script, so both are taken only when
/// they are plain numbers.
public enum UpdateCheck {
    /// GitHub's latest release of DiskDiary (drafts and pre-releases are not "latest").
    public static let latestReleaseAPI = "https://api.github.com/repos/InfinityFactory/diskdiary/releases/latest"

    /// "1.3.8" or "v1.3.8" → [1, 3, 8]; nil unless it is 2 to 4 plain numbers.
    public static func parse(_ version: String) -> [Int]? {
        var s = Substring(version)
        if s.first == "v" { s = s.dropFirst() }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...4).contains(parts.count) else { return nil }
        var out: [Int] = []
        for p in parts {
            guard (1...6).contains(p.count), p.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(p) else { return nil }
            out.append(n)
        }
        return out
    }

    /// The version without a leading "v", when it is a valid one.
    public static func clean(_ version: String) -> String? {
        parse(version).map { $0.map(String.init).joined(separator: ".") }
    }

    /// `candidate` is a later version than `current`. False when either is not a version.
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard let a = parse(candidate), let b = parse(current) else { return false }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// The release's version from the JSON of `latestReleaseAPI`; nil when
    /// the answer has no tag_name that is a plain version.
    public static func latestVersion(fromJSON data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = obj["tag_name"] as? String else { return nil }
        return clean(tag)
    }
}
