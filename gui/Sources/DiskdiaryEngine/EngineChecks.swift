import Foundation

/// Checks of the engine's pure logic, run by core-checks (the engine's
/// functions are internal, so they are checked from inside the module).
public func engineChecks(_ check: (String, Bool) -> Void) {
    check("ages in text", humanAge(59) == "just now" && humanAge(-120) == "just now" && humanAge(300) == "5 min ago"
          && humanAge(7200) == "2 h ago" && humanAge(86400) == "1 day ago" && humanAge(3 * 86400) == "3 days ago")
    check("numbers from files as JSON", jsonInt("42") == "42" && jsonInt("0099") == "99" && jsonInt("-3") == "-3"
          && jsonInt(nil) == "0" && jsonInt("") == "0" && jsonInt("12abc") == "0" && jsonInt("1,\"x\":2") == "0"
          && jsonInt("99999999999999999999999") == "0" && jsonInt("x", or: "null") == "null")
    check("durations in text", humanDuration(45) == "45 s" && humanDuration(180) == "3 min" && humanDuration(7500) == "2 h 05 min")
    check("sizes in text", humanSize(512) == "512 B" && humanSize(1500) == "1.5 KB" && humanSize(3_200_000_000) == "3.2 GB")
    check("forecasts in text", forecastText(0) == "within a day" && forecastText(1) == "in about 1 day"
          && forecastText(5) == "in about 5 days" && forecastText(60) == "in about 9 weeks" && forecastText(120) == "in about 4 months")
    check("rsync_options split like zsh", shellWords("--inplace -bv '--exclude=My Folder' \"a\\\"b\" c\\ d") == ["--inplace", "-bv", "--exclude=My Folder", "a\"b", "c d"])
    check("snapshot names", isSnapshotName("2026-11-16_093000") && !isSnapshotName("2026-11-16_0930") && !isSnapshotName("2026-11-16-093000"))
    let e = snapEpoch("2026-01-02_030405")
    check("snapshot times are local", e != nil && strftime("%Y-%m-%d_%H%M%S", e!) == "2026-01-02_030405")
    var a = ZshAssoc()
    for k in "--inplace --append --remove-source-files --link-dest --backup -xx --dry-run --size-only --no-W --del".split(separator: " ") { a[String(k)] = String(k) }
    check("associative arrays list in zsh's order", a.values.joined(separator: " ") == "--dry-run --backup --size-only --link-dest --remove-source-files --del --no-W --append -xx --inplace")
    check("rsync 3 is told apart", isRsync3("rsync  version 3.4.1  protocol version 32") && !isRsync3("openrsync: protocol version 29")
          && !isRsync3("rsync  version 2.6.9  protocol version 29"))
    check("JSON strings", jsonStr("a\"b\\c\nd\te\u{01}") == "\"a\\\"b\\\\c\\nd\\te\"")
    check("paths: head and tail", dirname("/a/b/") == "/a" && dirname("/a") == "/" && dirname("a") == "." && basename("/a/b/") == "b")
    check("quoting like zsh's (q-)", shellQuoteMinimal("My Folder/b (1).txt") == "'My Folder/b (1).txt'" && shellQuoteMinimal("a'b") == "a\\'b"
          && shellQuoteMinimal("a b'c") == "'a b'\\'c" && shellQuoteMinimal("x=y,z@%+:") == "x=y,z@%+:" && shellQuoteMinimal("~x") == "'~x'" && shellQuoteMinimal("") == "''")
    check("paths: absolute", absolutePath("/a/./b/../c") == "/a/c")

    // The config, as load_config reads it.
    let saved = (CFG, JOBS, KEEPALIVES, PHOTOS)
    defer { (CFG, JOBS, KEEPALIVES, PHOTOS) = saved }
    let file = NSTemporaryDirectory() + "diskdiary-check-\(getpid()).conf"
    defer { unlink(file) }
    func load(_ text: String) -> String? {
        resetConfig()
        writeText(file, text)
        do { try loadConfig(file); return nil } catch let e as DieError { return e.message } catch { return "\(error)" }
    }
    check("config: values, quotes, ~ and numbers", load("[job a]\r\nsource = \"/s x\"\ndest = ~/d\nmin_interval = 060\nexclude = x\nexclude = y\nrsync_options = '--a b'") == nil
          && CFG["job.a.source"] == "/s x" && CFG["job.a.dest"] == HOME + "/d" && CFG["job.a.min_interval"] == "60"
          && CFG["job.a.exclude"] == "x\ny\n" && CFG["job.a.rsync_options"] == "'--a b'")
    check("config: unknown setting", load("[job a]\nsourc = /x") == "\(file):2: unknown setting 'sourc' in [job]")
    check("config: bad header", load("[jobs a]") == "\(file):1: invalid section header: [jobs a]")
    check("config: whole numbers", load("[job a]\nkeep_last = -1") == "\(file):2: 'keep_last' must be a whole number")
    check("config: yes or no", load("[global]\nnotify = maybe") == "\(file):2: 'notify' must be yes or no")
    check("config: absolute paths", load("[job a]\nsource = /x\ndest = y") == "job 'a': 'source' and 'dest' must be absolute paths")
    check("config: iPhone jobs need a device", load("[job p]\nkind = iphone\ndest = /d\ndevice = -x") == "job 'p': 'device' must be the iPhone's UDID (see: diskdiary iphone-devices)")
    check("config: iphone_clone is yes or no, for iPhone jobs", load("[job p]\nkind = iphone\ndest = /d\ndevice = 00008110-ABC\niphone_mode = direct\niphone_clone = no") == nil
          && load("[job p]\nkind = iphone\ndest = /d\ndevice = 00008110-ABC\niphone_clone = off") == "\(file):5: 'iphone_clone' must be yes or no"
          && load("[job a]\nsource = /s\ndest = /d\niphone_clone = no") == "job 'a': 'iphone_clone' is only for iPhone jobs (kind = iphone)")
    let cdir = NSTemporaryDirectory() + "diskdiary-check-counts-\(getpid())"
    defer { removeTree(cdir) }
    _ = makeDirs(cdir + "/2026-01-01_000000"); _ = makeDirs(cdir + "/2026-01-02_000000")
    saveCounts(cdir, "2026-01-01_000000", 10, 100, "abc")
    saveCounts(cdir, "2026-01-02_000000", 12, 5, "abc", clone: true)
    check("counts: clone snapshots are marked", !isCloneSnapshot(cdir, "2026-01-01_000000") && isCloneSnapshot(cdir, "2026-01-02_000000")
          && snapshotCounts(cdir, "2026-01-02_000000")?.prefix(3) == ["12", "5", "abc"])
    check("changes: sizes in KB", humanKB(300) == "300 KB" && humanKB(2048) == "2 MB" && humanKB(1_572_864) == "1.5 GB")
    check("config: photo imports", load("[photos p]\nfolder = /f") == nil && JOBS == ["p"] && PHOTOS == ["p"] && CFG["job.p.dest"] == "/f")
    check("history columns pad and cut like zsh", padRight("ok", 4) == "ok  " && padRight("skipped!x", 8) == "skipped!")
    check("numbers as awk reads them", awkNumber("12") == 12 && awkNumber(" 7x") == 7 && awkNumber("x") == 0 && awkNumber("-3.5") == -3.5)
    check("positive numbers (<1->)", isPositiveNumber("1") && isPositiveNumber("007") && !isPositiveNumber("0") && !isPositiveNumber("") && !isPositiveNumber("-1"))
    check("lock holders: diskdiary, also run inside the app",
          isDiskdiaryCommand("/opt/homebrew/bin/diskdiary run main") && isDiskdiaryCommand("diskdiary")
          && isDiskdiaryCommand("/Applications/DiskDiary.app/Contents/MacOS/DiskDiary --cli --config /c auto")
          && !isDiskdiaryCommand("/Applications/DiskDiary.app/Contents/MacOS/DiskDiary")
          && !isDiskdiaryCommand("vim notes-about-diskdiary.txt")
          && !isDiskdiaryCommand("/Applications/X.app/Contents/MacOS/X /tmp/a --cli"))
    // The config still holds the photo import "p" with folder /f.
    let appRun = ["/Applications/DiskDiary.app/Contents/MacOS/DiskDiary", "--cli", "--config", "/c"]
    check("lock holders: a run inside the app holds its job's lock, a keepalive none",
          load("[photos p]\nfolder = /f") == nil
          && lockCommandFits(appRun + ["run", "p"], "/f", ".diskdiary.lock")
          && lockCommandFits(appRun + ["auto"], "/f", ".diskdiary.lock")
          && lockCommandFits(["/opt/homebrew/bin/diskdiary", "run", "--", "p"], "/f", ".diskdiary.lock")
          && !lockCommandFits(appRun + ["run", "p"], "/other", ".diskdiary.lock")
          && !lockCommandFits(appRun + ["keepalive"], "/f", ".diskdiary.lock")
          && !lockCommandFits(["/Applications/DiskDiary.app/Contents/MacOS/DiskDiary"], "/f", ".diskdiary.lock"))
    let systemDirs = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    check("system programs: fixed paths in the system's folders that exist", SYSTEM_PROGRAMS.allSatisfy { name, path in
        systemDirs.contains(dirname(path)) && path.hasSuffix("/" + name) && isExecutableFile(path)
    })
}
