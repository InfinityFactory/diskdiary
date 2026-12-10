// Self-checks for DiskdiaryCore. Run by gui/build-app.sh; exits non-zero on failure.
import DiskdiaryCore
import DiskdiaryEngine
import Foundation

var failures = 0
func check(_ name: String, _ cond: @autoclosure () -> Bool) {
    if cond() { print("  ok    \(name)") } else { failures += 1; print("  FAIL  \(name)") }
}

print("rsync progress")
let p = RsyncProgress.parse("      1.23G  42%   38.12MB/s    0:00:12 (xfr#5, to-chk=10/100)")
check("parses progress2 line", p == RsyncProgress(transferred: "1.23G", percent: 42, rate: "38.12MB/s", eta: "0:00:12", filesLeft: 10, filesTotal: 100))
let resumed = RsyncProgress.parse("     50,000,000B  25%   20.5MB/s    0:00:02 (xfr#1, to-chk=0/5)")
check("files already in place count as done", resumed?.percent == 100 && resumed?.bytePercent == 25)
let next = RsyncProgress.parse("     60,000,000B  30%   20.5MB/s    0:00:09")?.merged(with: RsyncProgress.parse("  1B 1% 1B/s 0:00:01 (xfr#1, to-chk=50/100)"))
check("keeps file counts from earlier lines", next?.percent == 50 && !(next?.summary.contains("left") ?? true))
let totals = RsyncTotals.parse("diskdiary-total: 208000000 40000000")
check("parses dry-run totals", totals == RsyncTotals(total: 208000000, toCopy: 40000000))
check("ignores lines that are not totals", RsyncTotals.parse("      1.23G  42%   38.12MB/s    0:00:12") == nil)
// A resumed backup: 168 MB of 208 MB already in place, 21 MB of the last 40 MB copied.
var mid = RsyncProgress.parse("          21.1MB  10%   21.0MB/s    0:00:08")!
mid.totals = totals
check("files in place count as done before any file finishes", mid.percent == 90)
var slow = RsyncProgress.parse("          10.0MB   4%    1.00MB/s    0:03:18")!
slow.totals = totals
check("time left counts only what is still to copy", slow.percent == 85 && slow.summary == "85% · 1.00MB/s · 0:00:30 left")
let later = RsyncProgress.parse("          30.0MB  14%   21.0MB/s    0:00:08")!.merged(with: mid)
check("keeps totals from earlier lines", later.totals == totals && later.percent == 95)
var emptyRun = RsyncProgress.parse("  0B 0% 0B/s 0:00:00")!
emptyRun.totals = RsyncTotals(total: 0, toCopy: 0)
check("empty backup is complete", emptyRun.percent == 100)
check("reads human-readable sizes", RsyncProgress.bytes("1.23G") == 1.23 * 1024 * 1024 * 1024 && RsyncProgress.bytes("40.0MB") == 40_000_000 && RsyncProgress.bytes("20,000B") == 20000)
check("ignores other lines", RsyncProgress.parse("data: backing up /a -> /b") == nil)
var sp = LineSplitter()
check("splits on CR and LF", sp.feed(Data("a\rb\nc".utf8)) == ["a", "b"] && sp.flush() == ["c"])

print("review fixes")
let crlf = IniDocument(text: "[global]\r\nnotify = no\r\n[job a]\r\nsource = /x\r\n")
check("CRLF config: sections and values read", crlf.sections(.job) == ["a"] && crlf.value(.init(.job, "a"), "source") == "/x")
let quoted = IniDocument(text: "[job a]\nrsync_options = '--exclude=My Folder'\nsource = \"/a b\"\n")
check("rsync_options keeps its quotes", quoted.value(.init(.job, "a"), "rsync_options") == "'--exclude=My Folder'")
check("other values lose their quotes", quoted.value(.init(.job, "a"), "source") == "/a b")
var tilde = JobConfig(name: "t"); tilde.source = "~/Documents"; tilde.dest = "/Volumes/B/t"
check("a source under ~ is accepted", tilde.problems().isEmpty)
var orig = JobConfig(name: "j"); orig.source = "/s"; orig.dest = "/d"
var edited = orig; edited.keepLast = "5"
var onDisk = orig; onDisk.excludes = ["*.big"]
let merged = edited.changes(since: orig, appliedTo: onDisk)
check("saving keeps excludes added elsewhere meanwhile", merged.keepLast == "5" && merged.excludes == ["*.big"])

check("nearest existing folder", Paths.existingAncestor("/private/tmp/no/such/folder") == "/private/tmp"
      && Paths.existingAncestor("~/no-such-folder-here") == FileManager.default.homeDirectoryForCurrentUser.path)

let home = FileManager.default.homeDirectoryForCurrentUser
check("the UUID of a folder is its volume's, also on the startup disk", Volume.uuid(for: home.path) != nil
      && Volume.uuid(for: home.path) == (try? home.resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString)

print("INI editing")
let original = """
# my config
[global]
notify = yes

# the main job
[job data]
source = /Volumes/A
dest = "/Volumes/B/x"
exclude = /Caches/
# keep_last = 3
exclude = *.tmp

# disk keeper
[keepalive b]
volume = /Volumes/B
"""
var doc = IniDocument(text: original)
check("lists sections", doc.sections(.job) == ["data"] && doc.sections(.keepalive) == ["b"])
check("strips quotes", doc.value(.init(.job, "data"), "dest") == "/Volumes/B/x")
check("repeatable keys", doc.values(.init(.job, "data"), "exclude") == ["/Caches/", "*.tmp"])
check("unchanged round trip", doc.text == original + "\n")

var job = JobConfig(from: doc, name: "data")
check("typed job read", job.source == "/Volumes/A" && job.excludes.count == 2 && job.auto && job.keepLast.isEmpty)
job.keepLast = "5"
job.excludes = ["/Caches/"]
job.auto = false
job.write(to: &doc)
let t = doc.text
check("comments kept", t.contains("# my config") && t.contains("# keep_last = 3") && t.contains("# disk keeper"))
check("new keys added in section", JobConfig(from: doc, name: "data").keepLast == "5")
check("auto written", doc.value(.init(.job, "data"), "auto") == "no")
check("exclude replaced", doc.values(.init(.job, "data"), "exclude") == ["/Caches/"])
check("keepalive untouched", doc.value(.init(.keepalive, "b"), "volume") == "/Volumes/B")
check("defaults not written", doc.value(.init(.job, "data"), "allow_internal") == nil)

var j2 = JobConfig(name: "photos")
j2.source = "/Volumes/P"; j2.dest = "/Volumes/Q/p"
j2.write(to: &doc)
check("new job appended", doc.sections(.job) == ["data", "photos"] && doc.text.hasSuffix("[job photos]\nsource = /Volumes/P\ndest = /Volumes/Q/p\n"))
doc.removeSection(.init(.job, "data"))
check("job removed", doc.sections(.job) == ["photos"] && !doc.text.contains("/Volumes/A"))
check("next section's comment kept", doc.text.contains("# disk keeper\n[keepalive b]"))

var empty = IniDocument(text: "")
var g = GlobalConfig(); g.notify = false
g.write(to: &empty)
check("global created", empty.value(.init(.global), "notify") == "no")
var plain = IniDocument(text: "[job a]\nsource = /s\n")
GlobalConfig().write(to: &plain)
check("default global settings add no [global]", !plain.hasSection(.init(.global)))
var withLog = GlobalConfig(); withLog.rsyncLog = true
withLog.write(to: &plain)
check("rsync_log is written", plain.value(.init(.global), "rsync_log") == "yes" && GlobalConfig(from: plain).rsyncLog
      && plain.value(.init(.global), "notify") == nil)
withLog.rsyncLog = false
withLog.write(to: &plain)
check("rsync_log off is written as no once present", plain.value(.init(.global), "rsync_log") == "no" && !GlobalConfig(from: plain).rsyncLog)

print("rsync log")
check("rsync log path", RsyncLog.path(logDir: "/L", job: "main") == "/L/rsync/main.log")
check("drops rsync's prefix", RsyncLog.stripPrefix("2026/11/13 18:13:02 [24486] >f+++++++++ a b.txt") == ">f+++++++++ a b.txt"
      && RsyncLog.stripPrefix("(the start was removed)") == "(the start was removed)")
check("line kinds", RsyncLog.kind(">f.s....... d/f2") == .copied && RsyncLog.kind("cd+++++++++ d/") == .copied
      && RsyncLog.kind("*deleting   old.txt") == .deleted && RsyncLog.kind("rsync: [sender] read errors") == .error
      && RsyncLog.kind("Number of files: 5") == .other)
let rl = Data("t [1] one\n2026/11/13 18:13:02 [9] two\nthree\n".utf8)
check("last lines", RsyncLog.lastLines(rl, count: 2, partialStart: false) == ["two", "three"])
check("a partial first line is dropped", RsyncLog.lastLines(rl, count: 9, partialStart: true) == ["two", "three"])
let rlPath = NSTemporaryDirectory() + "dd-rsynclog-\(getpid()).log"
let big = (1...5000).map { "2026/11/13 18:13:02 [1] >f+++++++++ file\($0)" }.joined(separator: "\n") + "\n"
try? big.write(toFile: rlPath, atomically: true, encoding: .utf8)
let rlTail = RsyncLog.tail(path: rlPath, lines: 200, maxBytes: 4096)
check("tail reads only the end", (80...91).contains(rlTail?.lines.count ?? 0) && rlTail?.lines.last == ">f+++++++++ file5000"
      && rlTail?.lines.first?.hasPrefix(">f") == true && rlTail?.size == UInt64(big.utf8.count))
check("tail keeps the last lines", RsyncLog.tail(path: rlPath, lines: 3)?.lines == [">f+++++++++ file4998", ">f+++++++++ file4999", ">f+++++++++ file5000"])
try? FileManager.default.removeItem(atPath: rlPath)
check("no file, no tail", RsyncLog.tail(path: rlPath) == nil)

check("name validation", JobConfig.isValidName("my-job_1.x") && !JobConfig.isValidName("bad name") && !JobConfig.isValidName("é")
      && !JobConfig.isValidName("..") && !JobConfig.isValidName(".x") && !JobConfig.isValidName("-x") && !JobConfig.isValidName(""))
check("age wording", humanAge(seconds: 7200) == "2 h ago" && humanAge(seconds: 86400) == "1 day ago")
check("snapshot dates", SnapshotName.date("2026-11-12_101533") != nil && SnapshotName.date("latest") == nil)

let json = #"{"version":"0.1.0","config":"/c","log_dir":"/l","now":1,"jobs":[{"name":"main","source":"/s","dest":"/d","state":"ready","reason_code":"","reason":"","dest_available":true,"initialised":true,"snapshots":3,"latest":"2026-11-12_101533","latest_epoch":1,"free_gb":5,"running":false,"pid":null,"resume_pending":false,"auto":true,"min_interval":60}],"keepalives":[],"agents":{"auto":false,"keepalive":false}}"#
let st = try? JSON.decode(StatusReport.self, from: Data(json.utf8))
check("decodes status JSON", st?.jobs.first?.snapshots == 3 && st?.jobs.first?.pid == nil && st?.logDir == "/l")

check("status JSON without dest_spotlight", st?.jobs.first?.destSpotlight == nil)
check("launchctl print: running service",
      Launchd.isRunning(printOutput: "gui/501/x = {\n\tstate = running\n\tendpoints = {\n\t\tstate = active\n\t}\n}\n"))
check("launchctl print: a service waiting to start is not running",
      !Launchd.isRunning(printOutput: "gui/501/x = {\n\tstate = spawn scheduled\n\tendpoints = {\n\t\tstate = active\n\t}\n}\n")
      && !Launchd.isRunning(printOutput: ""))
check("mdutil -s output parsed",
      Volume.spotlightState(mdutilOutput: "/Volumes/X:\n\tIndexing enabled. \n") == "on"
      && Volume.spotlightState(mdutilOutput: "/Volumes/X:\n\tIndexing disabled.\n") == "off"
      && Volume.spotlightState(mdutilOutput: "/Volumes/X:\n\tIndexing and searching disabled.\n") == "off"
      && Volume.spotlightState(mdutilOutput: "Error: invalid path") == "unknown")
let ch = try? JSON.decode(ChangesReport.self, from: Data(#"{"job":"main","backups":4,"total_kb":2048,"items":[{"path":"/a b/c","kb":1024}]}"#.utf8))
check("decodes changes JSON", ch?.totalKb == 2048 && ch?.items.first?.path == "/a b/c")
let chc = try? JSON.decode(ChangesReport.self, from: Data(#"{"job":"ipd","backups":2,"total_kb":12,"items":[],"note":"Sizes by folder are not available"}"#.utf8))
check("decodes changes JSON of clone snapshots", ch?.note == nil && chc?.totalKb == 12 && chc?.items.isEmpty == true && chc?.note?.hasPrefix("Sizes by folder") == true)
check("exclude pattern escapes wildcards", ChangesReport.excludePattern(for: "/x[1]/y*") == #"/x\[1\]/y\*/"#)
var jdoc = IniDocument(text: "[job j]\nsource = /a\ndest = /b\n")
var jc = JobConfig(from: jdoc, name: "j")
check("skip_caches defaults on", jc.skipCaches && !jc.skipBackupExcluded)
jc.skipCaches = false; jc.skipBackupExcluded = true; jc.write(to: &jdoc)
check("skip settings written", jdoc.text.contains("skip_caches = no") && jdoc.text.contains("skip_backup_excluded = yes"))
check("cross_mounts defaults off and is not written", !jc.crossMounts && !jdoc.text.contains("cross_mounts"))
jc.crossMounts = true; jc.write(to: &jdoc)
check("cross_mounts written", jdoc.text.contains("cross_mounts = yes") && JobConfig(from: jdoc, name: jc.name).crossMounts)

print("last result")
let lrJSON = #"{"version":"0.3.0","config":"/c","log_dir":"/l","now":7300,"jobs":[{"name":"main","source":"/s","dest":"/d","state":"ready","reason_code":"","reason":"","dest_available":true,"initialised":true,"snapshots":3,"latest":null,"latest_epoch":null,"free_gb":5,"running":false,"pid":null,"resume_pending":false,"auto":true,"min_interval":60,"last_result":{"result":"failed","mode":"auto","epoch":100,"seconds":5,"snapshot":"","code":"source_vanished","message":"the source disappeared"}}],"keepalives":[],"agents":{"auto":true,"keepalive":false}}"#
let lrs = try? JSON.decode(StatusReport.self, from: Data(lrJSON.utf8))
let lr = lrs?.jobs.first?.lastResult
check("decodes last_result", lr?.failed == true && lr?.code == "source_vanished")
check("failed automatic run needs attention", lr?.attention(now: 7300) == "Last automatic backup failed 2 h ago: the source disappeared")
check("warnings need attention", LastResult(result: "warnings", mode: "manual", epoch: 0, message: "x").attention(now: 120) == "Last backup finished with warnings 2 min ago: x")
check("ok and skipped need none", LastResult(result: "ok", mode: "auto", epoch: 0, message: "").attention(now: 1) == nil
      && LastResult(result: "skipped", mode: "auto", epoch: 0, message: "y").attention(now: 1) == nil)
check("status without last_result", st?.jobs.first?.lastResult == nil)
check("agents without error", st?.agents.error == nil)
let ae = try? JSON.decode(StatusReport.self, from: Data(lrJSON.replacingOccurrences(of: #""keepalive":false}"#, with: #""keepalive":false,"error":"rsync 3 or newer is required"}"#).utf8))
check("decodes the agents' error", ae?.agents.error == "rsync 3 or newer is required")

var shrinkDoc = IniDocument(text: "[job j]\nsource = /a\ndest = /b\n")
var shrinkJob = JobConfig(from: shrinkDoc, name: "j"); shrinkJob.maxShrink = "30"; shrinkJob.write(to: &shrinkDoc)
check("max_shrink written and read", JobConfig(from: shrinkDoc, name: "j").maxShrink == "30" && JobConfig.defaults["max_shrink"] == "50")

print("versions")
let vr = try? JSON.decode(VersionsReport.self, from: Data(#"{"job":"main","path":"docs/a.txt","kind":"file","versions":[{"snapshot":"2026-11-13_114405","last":"2026-11-13_120000","epoch":1,"size":4,"mtime":2,"path":"/d/2026-11-13_120000/docs/a.txt"}]}"#.utf8))
check("decodes versions JSON", vr?.versions.first?.last == "2026-11-13_120000" && vr?.kind == "file")
check("restore target with \" to \" in it", restoredTarget("j: restored a to b from 2026-11-13_114405 to /x/go to/a.txt") == "/x/go to/a.txt")
check("reads where restore put the copy", restoredTarget("main: restored docs/a.txt from 2026-11-13_114405 to /Volumes/S/docs/a (restored 2026-11-13_114405).txt\n") == "/Volumes/S/docs/a (restored 2026-11-13_114405).txt")

print("risky options")
let risky = try? JSON.decode(JobStatus.self, from: Data(#"{"name":"a","source":"/s","dest":"/d","state":"ready","reason_code":"","reason":"","dest_available":true,"initialised":true,"snapshots":1,"latest":null,"latest_epoch":null,"free_gb":1,"running":false,"pid":null,"resume_pending":false,"dest_spotlight":null,"last_result":null,"option_warnings":["--inplace: why"],"auto":true,"min_interval":60}"#.utf8))
check("option warnings decode", risky?.optionWarnings == ["--inplace: why"])

print("doctor")
let doctorRep = try? JSON.decode(DoctorReport.self, from: Data(#"{"version":"0.3.0","config":"/c","problems":[{"level":"error","job":"","title":"The auto agent starts a program that is gone","detail":"d","fix":"diskdiary install auto","action":"reinstall"},{"level":"warning","job":"a","title":"t","detail":"d","fix":"diskdiary prune a","action":"prune"},{"level":"info","job":"a","title":"A backup is running","detail":"d","fix":"diskdiary stop a","action":""}]}"#.utf8))
check("doctor report decodes", doctorRep?.problems.count == 3 && doctorRep?.errors == 1)
check("reinstall names its agent", doctorRep?.problems[0].agent == "auto" && doctorRep?.problems[0].actionLabel == "Reinstall Agent")
check("prune has a button, info without action has none", doctorRep?.problems[1].actionLabel == "Clean Up" && doctorRep?.problems[2].actionLabel == nil)

print("diff")
let diffRep = try? JSON.decode(DiffReport.self, from: Data(#"{"job":"a","from":"2026-01-01_000000","to":"2026-01-02_000000","added":1,"changed":0,"deleted":1,"bytes":4,"items":[{"change":"added","path":"docs/c.txt","size":4},{"change":"deleted","path":"docs/b.txt","size":null}]}"#.utf8))
check("diff report decodes", diffRep?.items.count == 2 && diffRep?.items[1].size == nil)
check("a deleted file is found in the older snapshot", diffRep.map { $0.items[1].snapshot(in: $0) } == "2026-01-01_000000"
      && diffRep.map { $0.items[0].snapshot(in: $0) } == "2026-01-02_000000")

print("pause")
check("not paused", st?.agents.paused == false && st?.agents.pauseText() == nil)
let pausedAgents = try? JSON.decode(StatusReport.Agents.self, from: Data(#"{"auto":true,"keepalive":false,"paused_until":0}"#.utf8))
check("paused until resumed", pausedAgents?.paused == true && pausedAgents?.pauseText() == "Automatic backups paused until you resume them")
let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
let pausedLater = try? JSON.decode(StatusReport.Agents.self, from: Data(#"{"auto":true,"keepalive":false,"paused_until":\#(Int(noon.timeIntervalSince1970) + 5400)}"#.utf8))
check("paused until a time today", pausedLater?.pauseText(now: noon) == "Automatic backups paused until 13:30")

print("verify")
let verifiedJob = try? JSON.decode(JobStatus.self, from: Data(#"{"name":"a","source":"/s","dest":"/d","state":"ready","reason_code":"","reason":"","dest_available":true,"initialised":true,"snapshots":1,"latest":null,"latest_epoch":null,"free_gb":1,"running":false,"pid":null,"resume_pending":false,"dest_spotlight":null,"last_result":null,"auto":true,"min_interval":60,"verifying":false,"verify":{"epoch":1000,"snapshot":"2026-01-01_000000","depth":"sample","sample_percent":5,"snapshot_only":false,"files":40,"bytes":4000,"changed":2,"corrupted":1,"unreadable":0,"problems":[{"kind":"corrupted","path":"docs/a.txt","detail":"different content"}]},"verify_pending":{"snapshot":"2026-01-01_000000","depth":"full","sample_percent":null,"snapshot_only":false,"files_done":25,"files_total":100}}"#.utf8))
check("verify result decodes", verifiedJob?.verify?.bad == 1 && verifiedJob?.verify?.problems.first?.path == "docs/a.txt")
check("verify summary names the damage", verifiedJob?.verify?.summary(now: 1000 + 2 * 86400) == "Checked a 5% sample \(humanAge(seconds: 2 * 86400)): 1 damaged file")
var fullCheck = verifiedJob?.verify
fullCheck?.depth = "full"; fullCheck?.corrupted = 0; fullCheck?.problems = []
check("a clean full check says so", fullCheck?.summary(now: 1000) == "Verified in full \(humanAge(seconds: 0)), no problems")
check("a stopped check knows how far it got", verifiedJob?.verifyPending?.percent == 25)
check("jobs without a check decode", risky?.verify == nil && risky?.verifyPending == nil)

print("forecast")
check("no forecast without data", risky?.forecastDays == nil && risky?.forecastText == nil)
var nearlyFull = risky
nearlyFull?.forecastDays = 60
check("forecast in weeks", nearlyFull?.forecastText == "Backup disk full in about 9 weeks at the current rate")
nearlyFull?.forecastDays = 0
check("forecast within a day", nearlyFull?.forecastText == "Backup disk full within a day at the current rate")
nearlyFull?.forecastDays = 91
check("a far forecast is not shown", nearlyFull?.forecastText == nil && JobStatus.forecastWhen(days: 200) == "in about 7 months")
let forecastJob = try? JSON.decode(JobStatus.self, from: Data(#"{"name":"a","source":"/s","dest":"/d","state":"ready","reason_code":"","reason":"","dest_available":true,"initialised":true,"snapshots":1,"latest":null,"latest_epoch":null,"free_gb":1,"forecast_days":5,"running":false,"pid":null,"resume_pending":false,"dest_spotlight":null,"last_result":null,"auto":true,"min_interval":60}"#.utf8))
check("forecast_days decodes", forecastJob?.forecastDays == 5 && forecastJob?.forecastText == "Backup disk full in about 5 days at the current rate")

print("history")
let historyRep = try? JSON.decode(HistoryReport.self, from: Data(#"{"job":"data","runs":[{"epoch":1763050000,"result":"skipped","mode":"auto","seconds":0,"snapshot":"","bytes":null,"code":"source_missing","message":"the source is not connected"},{"epoch":1763040000,"result":"failed","mode":"manual","seconds":3700,"snapshot":"","bytes":null,"code":"rsync_error","message":"rsync failed"},{"epoch":1763000000,"result":"ok","mode":"auto","seconds":192,"snapshot":"2025-11-13_031320","bytes":12345678,"code":"","message":""}]}"#.utf8))
check("history decodes", historyRep?.runs.count == 3 && historyRep?.runs[2].bytes == 12345678 && historyRep?.runs[0].bytes == nil)
check("history durations", historyRep?.runs.map(\.durationText) == [nil, "1 h 01 min", "3 min"])

print("locks")
let lockedJob = try? JSON.decode(JobStatus.self, from: Data(#"{"name":"a","source":"/s","dest":"/d","state":"running","reason_code":"","reason":"","dest_available":true,"initialised":true,"snapshots":1,"latest":null,"latest_epoch":null,"free_gb":1,"running":true,"pid":42,"lock_since":1000,"resume_pending":false,"dest_spotlight":null,"last_result":null,"auto":true,"min_interval":60}"#.utf8))
check("lock_since decodes", lockedJob?.lockSince == 1000 && risky?.lockSince == nil)
let unlockRep = try? JSON.decode(DoctorReport.self, from: Data(#"{"version":"0.3.0","config":"/c","problems":[{"level":"info","job":"a","title":"A stale lock is left","detail":"d","fix":"diskdiary unlock a","action":"unlock"}]}"#.utf8))
check("a stale lock has a Remove Lock button", unlockRep?.problems.first?.actionLabel == "Remove Lock")

print("backup progress")
let linked = RsyncItem.parse("@dd hf                   2 Photos/2026/May/a b.txt")
check("an unchanged file counts, and is not logged", linked == RsyncItem(flags: "hf         ", name: "Photos/2026/May/a b.txt")
      && linked?.changed == false && linked?.folder == "Photos/2026")
check("a folder, a file in place and a new link are not changes", ["@dd cd                   224 d/", "@dd .f          2 d/f1", "@dd hL          1 l -> x"].allSatisfy { RsyncItem.parse($0)?.changed == false })
check("copied, changed and deleted entries are changes", ["@dd >f+++++++++ 3 new.bin", "@dd >f.s....... 3 d/f3", "@dd cd+++++++++ 64 n/", "@dd .d..t...... 64 d/", "@dd *deleting   0 old"].allSatisfy { RsyncItem.parse($0)?.changed == true })
check("other lines are not entries", RsyncItem.parse("Number of files: 9") == nil && RsyncItem.parse("@dd") == nil && RsyncItem.parse("@dd nonsense here it is") == nil)
check("the top folder has no name", RsyncItem.parse("@dd .d          160 ./")?.folder == "")
let bp = BackupProgress(pid: 1, phase: "Looking for changes", done: 500, total: 1000, folder: "a/b")
check("progress counts files that did not change", bp.percent == 50 && bp.headline == "Looking for changes: \(500.formatted()) of about \(1000.formatted()) checked (50%)"
      && bp.detail == "nothing new to copy yet · in a/b")
var bpCopy = bp; bpCopy.copied = 2_000_000; bpCopy.toCopy = 4_000_000; bpCopy.rate = 1_000_000
check("progress while copying", bpCopy.headline.hasPrefix("Copying new files: ") && bpCopy.detail?.contains("/s") == true && bpCopy.detail?.contains(" of ") == true)
check("the menu's amounts line keeps the speed and leaves out the folder", bpCopy.amounts?.contains("/s") == true && bpCopy.amounts?.contains(" in ") == false)
var bpOver = bp; bpOver.done = 1200
check("more files than last time: no wrong total, never 100%", bpOver.percent == 99 && !bpOver.headline.contains("of about"))
check("a step's own percentage is used", BackupProgress(pid: 1, phase: "Backing up the iPhone 42%").percent == 42 && BackupProgress(pid: 1, phase: "Deleting old snapshots").percent == nil)
check("progress survives its line", BackupProgress.parse(BackupProgress.prefix + bpCopy.json) == bpCopy && BackupProgress.parse("diskdiary-progress: {") == nil)
check("a status without progress decodes", lockedJob?.progress == nil)

print("iPhone")
let iphoneJob = try? JSON.decode(JobStatus.self, from: Data(#"{"name":"ip","source":"/m/Backup/U1","dest":"/d","state":"waiting","reason_code":"iphone_waiting","reason":"waiting for the next Finder backup","dest_available":true,"initialised":true,"snapshots":2,"latest":null,"latest_epoch":null,"free_gb":1,"running":false,"pid":null,"resume_pending":false,"dest_spotlight":null,"last_result":null,"auto":true,"min_interval":60,"kind":"iphone","iphone":{"mode":"finder","device":"U1","device_name":"Anna's iPhone","delete_source":true,"encrypted":false,"tools":true}}"#.utf8))
check("an iPhone job decodes", iphoneJob?.isIPhone == true && iphoneJob?.iphone?.deviceName == "Anna's iPhone" && iphoneJob?.iphone?.deleteSource == true)
check("an iPhone job says what it backs up", iphoneJob?.sourceText == "Finder's backup of “Anna's iPhone”")
check("an unencrypted iPhone backup has a note", iphoneJob?.iphone?.encryptionNote != nil)
check("a files job from an older diskdiary decodes", risky?.isIPhone == false && risky?.iphone == nil && risky?.sourceText == "/s")
let devices = try? JSON.decode(IPhoneDevicesReport.self, from: Data(#"{"mobilesync":"/m","access":true,"tools":false,"finder":[{"udid":"U1","name":"Anna's iPhone","product":"iPhone15,2","last_backup":"2026-11-01T10:00:00Z","encrypted":null,"finished":true}],"connected":[{"udid":"U2","name":"","connection":"wifi"}]}"#.utf8))
check("iphone-devices decodes", devices?.finder.first?.encrypted == nil && devices?.tools == false)
check("Finder backups are offered with their date", devices?.choices(mode: "finder").map(\.label) == ["Anna's iPhone, last backup 2026-11-01"])
check("connected devices are offered with how", devices?.choices(mode: "direct").map(\.label) == ["U2 (Wi-Fi)"])
check("phase lines parse", RunPhase.parse("diskdiary-phase: Backing up the iPhone 42%") == RunPhase(text: "Backing up the iPhone 42%", percent: 42)
      && RunPhase.parse("diskdiary-phase: Comparing with the last snapshot")?.percent == nil
      && RunPhase.parse("      1.23G  42%   38.12MB/s    0:00:12") == nil)
// idevicebackup2: only the whole backup's bar counts, not each batch's.
let ib2Out = "Receiving files\n[=====      ]  12% Finished\n[===        ]  30% (1.2 MB/4.0 MB)\r[===========] 100% (4.0 MB/4.0 MB)\n[=======    ]  70% Finished\n[=          ]   2% (0.1 MB/5.0 MB)\r"
check("iPhone backup progress ignores each batch's bar", iphoneBackupPercent(ib2Out) == "70"
      && iphoneBackupPercent("[==         ]   5% (1 MB/20 MB)") == "" && iphoneBackupPercent("[====] 100% Finished\nBackup Successful.") == "100")
let scanHead = FileScan.parse("diskdiary-scan: 109730 checksum")
var scanning = scanHead; scanning?.done = FileScan.count(" 54,800 files...") ?? 0
check("rsync's file list is counted against the total", scanHead == FileScan(total: 109730, checksum: true)
      && scanning?.percent == 49 && scanning?.text.hasPrefix("Checking every file (checksum): ") == true
      && FileScan.count("109,730 files to consider") == 109730 && FileScan.count("      0B   0%   0B/s  0:00:00 (xfr#0, to-chk=0/1501)") == nil
      && FileScan.parse("diskdiary-scan: 0 list")?.percent == nil && FileScan.parse("diskdiary-scan: 5 other") == nil)
let restoreSteps = IPhoneRestore.instructions(from: ["ip: snapshot x is ready in /m", "To restore: connect the iPhone, select it.", "Finder asks for the backup's password: the one set."])
check("restore instructions are read from the output", restoreSteps == "Connect the iPhone, select it.\n\nFinder asks for the backup's password: the one set.")
var ipDoc = IniDocument(text: "[job ip]\nsource = /old\ndest = /d\nexclude = *.tmp\n")
var ipCfg = JobConfig(from: ipDoc, name: "ip")
ipCfg.isIPhone = true; ipCfg.device = "00008110-ABC"; ipCfg.deleteSource = true
ipCfg.write(to: &ipDoc)
let ipID = IniDocument.SectionID(.job, "ip")
check("an iPhone job is written without a source", ipDoc.value(ipID, "source") == nil && ipDoc.value(ipID, "kind") == "iphone"
      && ipDoc.value(ipID, "device") == "00008110-ABC" && ipDoc.value(ipID, "delete_source") == "yes" && ipDoc.value(ipID, "iphone_mode") == nil)
let ipBack = JobConfig(from: ipDoc, name: "ip")
check("an iPhone job reads back", ipBack.isIPhone && ipBack.iphoneMode == "finder" && ipBack.device == "00008110-ABC" && ipBack.deleteSource && ipBack.problems().isEmpty)
var ipDirect = ipBack; ipDirect.iphoneMode = "direct"
ipDirect.write(to: &ipDoc)
check("direct mode drops delete_source and runs daily", ipDoc.value(ipID, "delete_source") == nil && ipDoc.value(ipID, "iphone_mode") == "direct"
      && ipDirect.defaultValue("min_interval") == "1440" && ipBack.defaultValue("min_interval") == "60")
var ipBad = ipBack; ipBad.device = "../x"
check("a bad device ID is refused", !ipBad.problems().isEmpty && JobConfig.isValidDevice("00008110-001A") && !JobConfig.isValidDevice("-x"))
var noDevice = JobConfig(name: "n"); noDevice.isIPhone = true; noDevice.dest = "/d"
check("an iPhone job needs a device, not a source", noDevice.problems() == ["Choose the iPhone to back up."])
var backToFiles = ipBack; backToFiles.isIPhone = false; backToFiles.source = "/s"
backToFiles.write(to: &ipDoc)
check("a files job drops the iPhone keys", ipDoc.value(ipID, "kind") == nil && ipDoc.value(ipID, "device") == nil && ipDoc.value(ipID, "source") == "/s")

photoChecks()

print("engine")
check("device file names are one safe name", PhotoItem.safeName("IMG_0001.HEIC") == "IMG_0001.HEIC"
      && PhotoItem.safeName("../../Library/x.plist") == "_._.._Library_x.plist" && PhotoItem.safeName("..") == "untitled"
      && PhotoItem.safeName("") == "untitled" && PhotoItem.safeName("a\nb") == "ab" && PhotoItem.safeName(".hidden") == "_hidden")
var nl = IniDocument(text: "[job a]\nsource = /s\n")
nl.set(.init(.job, "a"), "source", ["/x\n[global]\nrsync = /evil"])
check("a newline in a value stays in its line", nl.values(.init(.job, "a"), "source") == ["/x[global]rsync = /evil"] && !nl.hasSection(.init(.global, "")))
print("full disk access")
let fh = "/Users/tester"
func fda(_ s: String) -> String? { FullDiskAccess.reason(source: s, home: fh) }
check("a folder of documents doesn't need Full Disk Access", fda(fh + "/Documents") == nil && fda(fh + "/Projects/") == nil
      && fda("/Volumes/Work") == nil && fda(fh + "/Library/Fonts") == nil && fda("") == nil)
check("the whole disk needs it", fda("/")?.hasPrefix("The startup disk includes Mail, Messages, Safari, the Photos library and more") == true
      && fda("/System/Volumes/Data") != nil && fda("/Users") != nil)
check("the home folder needs it", fda(fh)?.hasPrefix("Your home folder includes") == true && fda(fh + "/") != nil && fda(fh + "/Library") != nil)
check("Pictures needs it for the Photos library", fda(fh + "/Pictures") == "This folder includes the Photos library, which macOS shows only to apps with Full Disk Access.")
check("a folder inside Mail needs it", fda(fh + "/Library/Mail/V10") == "This folder is part of Mail, which macOS shows only to apps with Full Disk Access.")
check("an iPhone job needs it", FullDiskAccess.reason(source: "", iphone: true, home: fh) != nil)

print("update check")
check("reads versions with or without v", UpdateCheck.parse("v1.3.8") == [1, 3, 8] && UpdateCheck.parse("1.4") == [1, 4])
check("refuses what is not a plain version", UpdateCheck.parse("1.3.8-beta") == nil && UpdateCheck.parse("1") == nil
      && UpdateCheck.parse("1..3") == nil && UpdateCheck.parse("1.3.8; rm -rf ~") == nil && UpdateCheck.parse("１.２") == nil
      && UpdateCheck.parse("1.2.3.4.5") == nil && UpdateCheck.parse("") == nil)
check("compares versions as numbers", UpdateCheck.isNewer("1.3.10", than: "1.3.9") && UpdateCheck.isNewer("v2.0", than: "1.9.9")
      && UpdateCheck.isNewer("1.3.7.1", than: "1.3.7"))
check("same or older is not newer", !UpdateCheck.isNewer("1.3.7", than: "1.3.7") && !UpdateCheck.isNewer("1.3.0", than: "1.3")
      && !UpdateCheck.isNewer("1.3.6", than: "1.3.7") && !UpdateCheck.isNewer("junk", than: "1.0"))
check("reads tag_name from GitHub's answer",
      UpdateCheck.latestVersion(fromJSON: Data(#"{"tag_name":"v1.4.0","name":"x"}"#.utf8)) == "1.4.0"
      && UpdateCheck.latestVersion(fromJSON: Data(#"{"tag_name":"v1.4.0\n"}"#.utf8)) == nil
      && UpdateCheck.latestVersion(fromJSON: Data(#"{"message":"Not Found"}"#.utf8)) == nil
      && UpdateCheck.latestVersion(fromJSON: Data("<html>".utf8)) == nil)
engineChecks { check($0, $1) }

print(failures == 0 ? "core checks passed" : "core checks: \(failures) failed")
exit(failures == 0 ? 0 : 1)
