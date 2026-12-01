import Foundation

/// Output of `diskdiary status --json`.
public struct StatusReport: Codable, Sendable, Equatable {
    public var version: String
    public var config: String
    public var logDir: String
    public var now: Int
    public var jobs: [JobStatus]
    public var keepalives: [KeepaliveStatus]
    public var agents: Agents

    public struct Agents: Codable, Sendable, Equatable {
        public var auto: Bool
        public var keepalive: Bool
        /// A setup problem that stopped the agents' last run (config that
        /// does not load, rsync missing), nil when they start cleanly.
        public var error: String?
        /// While automatic backups are paused: when the pause ends, 0 for
        /// "until resumed". nil when not paused.
        public var pausedUntil: Int?

        public var paused: Bool { pausedUntil != nil }

        /// "Automatic backups paused until 14:30" (today), "… until Fri 09:00", "… until you resume them".
        public func pauseText(now: Date = Date()) -> String? {
            guard let u = pausedUntil else { return nil }
            if u == 0 { return "Automatic backups paused until you resume them" }
            let end = Date(timeIntervalSince1970: TimeInterval(u))
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = Calendar.current.isDate(end, inSameDayAs: now) ? "HH:mm" : "EEE HH:mm"
            return "Automatic backups paused until \(f.string(from: end))"
        }
    }
}

public struct JobStatus: Codable, Sendable, Equatable, Identifiable {
    public var name: String
    public var source: String
    public var dest: String
    /// ready, running, unavailable, uninitialised, error, or waiting (an
    /// iPhone job with nothing to back up yet: not a problem).
    public var state: String
    /// Machine-readable reason (source_missing, dest_missing, not_initialised, ...), empty when ready.
    public var reasonCode: String
    public var reason: String
    public var destAvailable: Bool
    public var initialised: Bool
    public var snapshots: Int
    public var latest: String?
    public var latestEpoch: Int?
    public var freeGb: Int?
    public var running: Bool
    public var pid: Int?
    /// When the running backup took its lock (epoch), nil when none is running.
    public var lockSince: Int?
    /// How far the running backup is; nil when none is running or its start
    /// is not reported yet.
    public var progress: BackupProgress?
    public var resumePending: Bool
    /// Spotlight indexing of the backup disk: "on", "off", "unknown", or nil when not connected.
    public var destSpotlight: String?
    public var auto: Bool
    public var minInterval: Int
    /// Outcome of the last run, automatic or manual (nil before the first one).
    public var lastResult: LastResult?
    /// The options in rsync_options that work against snapshots, "OPTION: why".
    public var optionWarnings: [String]?
    /// The last finished check (`diskdiary verify`), nil if never checked.
    public var verify: VerifyResult?
    /// A stopped check that will resume.
    public var verifyPending: VerifyPending?
    /// A check is running now.
    public var verifying: Bool?
    /// Days until the backup disk is full at the rate its free space shrank
    /// over the last backups; nil when it doesn't shrink or there is too little data.
    public var forecastDays: Int?
    /// "files" or "iphone" (nil from an older diskdiary).
    public var kind: String?
    /// The iPhone's details, for iPhone jobs.
    public var iphone: IPhoneJob?
    /// A photo import (`[photos NAME]`, kind "photos").
    public var photos: PhotosJob?

    public var id: String { name }

    public var isIPhone: Bool { kind == "iphone" }
    public var isPhotos: Bool { kind == "photos" }

    /// What the job backs up, for the menu: a path, or "iPhone “Anna's iPhone”".
    public var sourceText: String {
        if let p = photos {
            let from = p.deviceName.isEmpty ? (p.device.isEmpty ? "an iPhone" : "the iPhone") : "“\(p.deviceName)”"
            return "Photos and videos from \(from)"
        }
        guard let i = iphone else { return source }
        let n = i.deviceName.isEmpty ? "iPhone" : "“\(i.deviceName)”"
        return i.mode == "direct" ? "\(n) with libimobiledevice" : "Finder's backup of \(n)"
    }

    /// "Backup disk full in about 9 weeks at the current rate", only when it
    /// is close enough to matter (90 days, as `diskdiary status`).
    public var forecastText: String? {
        guard let d = forecastDays, d <= 90 else { return nil }
        return "Backup disk full \(Self.forecastWhen(days: d)) at the current rate"
    }

    /// "within a day", "in about 5 days", "in about 9 weeks", "in about 4 months"
    public static func forecastWhen(days d: Int) -> String {
        if d < 1 { return "within a day" }
        if d < 14 { return "in about \(d) day\(d == 1 ? "" : "s")" }
        if d < 120 { return "in about \((d + 3) / 7) weeks" }
        return "in about \((d + 15) / 30) months"
    }
}

/// The iPhone side of an iPhone job (`status --json`, `iphone`).
public struct IPhoneJob: Codable, Sendable, Equatable {
    /// finder or direct.
    public var mode: String
    /// The UDID.
    public var device: String
    /// From the backup's Info.plist, empty before the first backup.
    public var deviceName: String
    public var deleteSource: Bool
    /// Whether the backup is encrypted; nil when not known yet.
    public var encrypted: Bool?
    /// Direct mode: libimobiledevice is installed.
    public var tools: Bool

    /// Said once in the job row: an unencrypted backup leaves out passwords, Health and more.
    public var encryptionNote: String? {
        encrypted == false
            ? "Not encrypted: passwords, Health and Wi-Fi settings are not in the backup. Turn on encryption in Finder to include them."
            : nil
    }
}

/// The photo side of a photo import (`status --json`, `photos`).
public struct PhotosJob: Codable, Sendable, Equatable {
    /// The iPhone's UDID, empty for any iPhone.
    public var device: String
    /// From the last import, empty before the first one.
    public var deviceName: String
    public var folder: String
    public var byYear: Bool
    public var deleteFromDevice: Bool
    /// Items in the imported list.
    public var imported: Int
    /// Advice from the last import (Keep Originals, iCloud), empty when none.
    public var note: String
    /// The DiskDiary app is there to do the import.
    public var app: Bool
}

/// Output of `diskdiary iphone-devices --json`.
public struct IPhoneDevicesReport: Codable, Sendable, Equatable {
    public var mobilesync: String
    /// The app can read Finder's backups (Full Disk Access).
    public var access: Bool
    /// libimobiledevice is installed.
    public var tools: Bool
    public var finder: [FinderBackup]
    public var connected: [Connected]

    public struct FinderBackup: Codable, Sendable, Equatable, Hashable, Identifiable {
        public var udid: String
        public var name: String
        public var product: String
        public var lastBackup: String
        public var encrypted: Bool?
        public var finished: Bool
        public var id: String { udid }
    }

    public struct Connected: Codable, Sendable, Equatable, Hashable, Identifiable {
        public var udid: String
        public var name: String
        /// usb or wifi.
        public var connection: String
        public var id: String { udid }
    }

    /// The devices to offer for MODE, as (UDID, label).
    public func choices(mode: String) -> [(udid: String, label: String)] {
        if mode == "direct" {
            return connected.map { ($0.udid, "\($0.name.isEmpty ? $0.udid : $0.name) (\($0.connection == "wifi" ? "Wi-Fi" : "USB"))") }
        }
        return finder.map { b in
            let n = b.name.isEmpty ? b.udid : b.name
            let d = b.lastBackup.isEmpty ? "" : ", last backup \(b.lastBackup.prefix(10))"
            return (b.udid, "\(n)\(d)")
        }
    }
}

/// The last line of the job's history: what happened the last time it ran.
public struct LastResult: Codable, Sendable, Equatable {
    /// ok, warnings, failed, stopped or skipped.
    public var result: String
    /// auto or manual.
    public var mode: String
    public var epoch: Int
    public var seconds: Int?
    public var snapshot: String?
    /// Machine-readable cause (rsync_error, source_vanished, shrink, a skip's reason code, ...).
    public var code: String?
    public var message: String

    public init(result: String, mode: String, epoch: Int, code: String? = nil, message: String) {
        self.result = result; self.mode = mode; self.epoch = epoch; self.code = code; self.message = message
    }

    public var failed: Bool { result == "failed" }

    /// A line for the job row when the last run needs attention, else nil:
    /// "Last automatic backup failed 2 h ago: the source disappeared".
    public func attention(now: Int) -> String? {
        let what = mode == "auto" ? "Last automatic backup" : "Last backup"
        let age = humanAge(seconds: now - epoch)
        let detail = message.isEmpty ? "" : ": \(message)"
        switch result {
        case "failed": return "\(what) failed \(age)\(detail)"
        case "warnings": return "\(what) finished with warnings \(age)\(detail)"
        default: return nil
        }
    }
}

public struct KeepaliveStatus: Codable, Sendable, Equatable, Identifiable {
    public var name: String
    public var volume: String
    public var interval: Int
    public var mounted: Bool
    public var id: String { name }
}

/// Output of `diskdiary list --json`.
public struct ListReport: Codable, Sendable {
    public var jobs: [JobSnapshots]

    public struct JobSnapshots: Codable, Sendable {
        public var name: String
        public var dest: String
        public var available: Bool
        public var latest: String?
        public var snapshots: [String]
    }
}

/// Output of `diskdiary adopt --json`: backups found on connected disks.
public struct AdoptReport: Codable, Sendable {
    public var backups: [FoundBackup]

    public struct FoundBackup: Codable, Sendable, Equatable {
        public var job: String
        public var path: String
        public var source: String
        public var sourceAvailable: Bool
        public var snapshots: Int
        /// "new" (not set up here), "adopted" (already set up) or "clash"
        /// (a different job with the same name exists here).
        public var status: String
    }
}

/// Output of `diskdiary changes --json`: where new data went in the last backups.
public struct ChangesReport: Codable, Sendable {
    public var job: String
    public var backups: Int
    public var totalKb: Int
    public var items: [Item]
    /// Why there are no folders: the snapshots are APFS clones, which du
    /// can't measure (absent otherwise).
    public var note: String?

    public struct Item: Codable, Sendable, Hashable {
        /// Folder relative to the source ("/" for files at the top).
        public var path: String
        public var kb: Int
    }

    /// rsync pattern that excludes PATH (a folder at the top of the source).
    public static func excludePattern(for path: String) -> String {
        var p = ""
        for c in path { if "[]*?".contains(c) { p.append("\\") }; p.append(c) }
        return p.hasSuffix("/") ? p : p + "/"
    }
}

/// Output of `diskdiary versions --json`: the versions of a file or folder,
/// newest first. A version lasts from `snapshot` to `last`.
public struct VersionsReport: Codable, Sendable {
    public var job: String
    /// Relative to the source.
    public var path: String
    /// "file" or "folder".
    public var kind: String
    public var versions: [Version]

    public struct Version: Codable, Sendable, Hashable, Identifiable {
        public var snapshot: String
        public var last: String
        public var epoch: Int
        public var size: Int64
        public var mtime: Int
        /// The copy in the newest snapshot that has this version.
        public var path: String
        public var id: String { snapshot }
    }
}

/// A file or folder of a job, as shown in a Versions window.
public struct VersionsTarget: Codable, Sendable, Hashable {
    public var job: String
    public var path: String
    public init(job: String, path: String) { self.job = job; self.path = path }
}

/// The destination printed by `diskdiary restore`: "JOB: restored X from S to TARGET".
public func restoredTarget(_ output: String) -> String? {
    guard let line = output.split(separator: "\n").last(where: { $0.contains(": restored ") }),
          let re = try? Regex("from [0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6} to (.+)$"),
          let m = try? re.firstMatch(in: String(line)), let target = m.output[1].substring else { return nil }
    return String(target)
}

public enum JSON {
    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(type, from: data)
    }
}

/// Snapshot folder names are `YYYY-MM-DD_HHMMSS` in local time.
public enum SnapshotName {
    private static let parser: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HHmmss"
        return f
    }()

    public static func date(_ name: String) -> Date? { parser.date(from: name) }
}

/// "5 min ago", "3 h ago", "2 days ago" - same wording as the CLI.
public func humanAge(seconds: Int) -> String {
    let s = max(0, seconds)
    if s < 60 { return "just now" }
    if s < 3600 { return "\(s / 60) min ago" }
    if s < 86400 { return "\(s / 3600) h ago" }
    let d = s / 86400
    return d == 1 ? "1 day ago" : "\(d) days ago"
}

/// `diskdiary doctor --json`: problems in the setup, each with its fix.
public struct DoctorReport: Codable, Sendable {
    public var version: String
    public var config: String
    public var problems: [Problem]

    public struct Problem: Codable, Sendable, Hashable, Identifiable {
        /// "error", "warning" or "info".
        public var level: String
        /// The job it is about, "" for the whole setup.
        public var job: String
        public var title: String
        public var detail: String
        /// The command that fixes it, for people ("" when there is none).
        public var fix: String
        /// What the app's button does: "run", "prune", "reinstall", ... ("" for no button).
        public var action: String

        public var id: String { "\(job)|\(title)" }

        /// The label of the button that fixes it, nil when the app has none.
        public var actionLabel: String? {
            switch action {
            case "run": "Back Up Now"
            case "accept_shrink": "Save Anyway…"
            case "init": "Prepare Backup Folder…"
            case "prune": "Clean Up"
            case "unlock": "Remove Lock"
            case "reinstall": "Reinstall Agent"
            case "resume": "Resume"
            case "spotlight_off": "Turn Off Spotlight…"
            case "changes": "What Changes Most"
            case "verify": "Resume Check"
            case "verify_problems": "Show Problems"
            case "full_disk_access": "Open Full Disk Access"
            case "edit_job", "open_settings": "Open Settings"
            case "open_config": "Open Config"
            default: nil
            }
        }

        /// The agent a "reinstall" fix is about ("auto" or "keepalive").
        public var agent: String? {
            guard action == "reinstall", let last = fix.split(separator: " ").last,
                  last == "auto" || last == "keepalive" else { return nil }
            return String(last)
        }
    }

    public var errors: Int { problems.filter { $0.level == "error" }.count }
}

/// `diskdiary history --json JOB`: the last runs of a job, newest first.
public struct HistoryReport: Codable, Sendable {
    public var job: String
    public var runs: [Run]

    public struct Run: Codable, Sendable, Hashable, Identifiable {
        public var epoch: Int
        /// ok, warnings, failed, stopped or skipped.
        public var result: String
        /// auto or manual.
        public var mode: String
        public var seconds: Int
        /// The snapshot it made, "" if none.
        public var snapshot: String
        /// Size of the new data it stored, nil when unknown.
        public var bytes: Int64?
        public var code: String
        public var message: String

        public var id: String { "\(epoch)|\(result)|\(mode)" }

        /// "45 s", "3 min", "1 h 05 min"; nil for a skipped run.
        public var durationText: String? {
            if result == "skipped" { return nil }
            if seconds < 60 { return "\(seconds) s" }
            if seconds < 3600 { return "\(seconds / 60) min" }
            return String(format: "%d h %02d min", seconds / 3600, seconds % 3600 / 60)
        }
    }
}

/// `diskdiary diff --json JOB [SNAP [SNAP]]`: what differs between two snapshots.
public struct DiffReport: Codable, Sendable {
    public var job: String
    public var from: String
    public var to: String
    public var added: Int
    public var changed: Int
    public var deleted: Int
    /// Size of the added and changed files.
    public var bytes: Int64
    public var items: [Item]

    public struct Item: Codable, Sendable, Hashable, Identifiable {
        /// "added", "changed" or "deleted".
        public var change: String
        /// Relative to the snapshot; folders end with "/".
        public var path: String
        /// Size of a file in the newer snapshot, nil for folders, links and deleted files.
        public var size: Int64?

        public var id: String { change + "|" + path }
        /// The snapshot that has it: the older one for a deleted file.
        public func snapshot(in r: DiffReport) -> String { change == "deleted" ? r.from : r.to }
    }
}

/// The last finished `diskdiary verify` of a job.
public struct VerifyResult: Codable, Sendable, Equatable {
    public var epoch: Int
    public var snapshot: String
    /// "full" or "sample".
    public var depth: String
    public var samplePercent: Int?
    public var snapshotOnly: Bool
    public var files: Int
    public var bytes: Int64
    public var changed: Int
    public var corrupted: Int
    public var unreadable: Int
    public var problems: [Problem]

    public struct Problem: Codable, Sendable, Equatable, Hashable, Identifiable {
        /// "corrupted" or "unreadable".
        public var kind: String
        public var path: String
        public var detail: String
        public var id: String { kind + "|" + path }
    }

    public var bad: Int { corrupted + unreadable }

    /// "Verified in full 12 days ago, no problems", "Checked a 5% sample 2 h ago: 1 damaged file".
    public func summary(now: Int) -> String {
        let what = depth == "full" ? "Verified in full" : "Checked a \(samplePercent ?? 5)% sample"
        let age = humanAge(seconds: now - epoch)
        guard bad > 0 else { return "\(what) \(age), no problems" }
        var parts: [String] = []
        if corrupted > 0 { parts.append("\(corrupted) damaged file\(corrupted == 1 ? "" : "s")") }
        if unreadable > 0 { parts.append("\(unreadable) unreadable file\(unreadable == 1 ? "" : "s")") }
        return "\(what) \(age): \(parts.joined(separator: ", "))"
    }
}

/// A check that was stopped and resumes where it left off.
public struct VerifyPending: Codable, Sendable, Equatable {
    public var snapshot: String
    public var depth: String
    public var samplePercent: Int?
    public var snapshotOnly: Bool
    public var filesDone: Int
    public var filesTotal: Int

    public var percent: Int { filesTotal > 0 ? min(100, filesDone * 100 / filesTotal) : 0 }
}

/// Reading what `diskdiary iphone-restore` printed.
public enum IPhoneRestore {
    /// The steps to take in Finder, from the CLI's output; nil if missing.
    public static func instructions(from output: [String]) -> String? {
        let steps = output.filter { $0.hasPrefix("To restore:") || $0.hasPrefix("Finder asks for") }
        guard !steps.isEmpty else { return nil }
        return steps.map { $0.hasPrefix("To restore: ") ? String($0.dropFirst("To restore: ".count)) : $0 }
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: "\n\n")
    }
}
