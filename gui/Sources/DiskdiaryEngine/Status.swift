import Darwin
import Foundation

// status, list, init, pause, resume and spotlight.

func cmdStatus() {
    info("diskdiary \(ddVersion)  config: \(resolvedPath(CONFIG))")
    for j in JOBS {
        if isPhotos(j) { statusPhotos(j); continue }
        let src = jcfg(j, "source"), dest = jcfg(j, "dest")
        info("")
        if isIphone(j) {
            let iname = iphoneName(j)
            info("job \(j): iPhone \(iname.isEmpty ? "" : "\"\(printable(iname))\" ")\(jcfg(j, "device")) (\(iphoneMode(j) == "direct" ? "direct backups" : "Finder's backups")) -> \(dest)")
        } else {
            info("job \(j): \(src) -> \(dest)")
        }
        let r = jobReady(j)
        if r == 0 {
            let snaps = snapshots(dest)
            if let latest = snaps.last {
                info("  ready; \(snaps.count) snapshot(s), latest \(latest) (\(humanAge(now() - (snapEpoch(latest) ?? 0)))), \(freeGB(dest)) GB free")
            } else {
                info("  ready; no snapshots yet, \(freeGB(dest)) GB free")
            }
            if iphoneWorkPending(j) {
                info("  the working copy holds a finished iPhone backup not saved yet: the next run saves it, without the iPhone")
            } else if isDir("\(dest)/\(INPROGRESS)") { info("  an interrupted backup will be resumed") }
            if let fd = spaceForecast(j), fd <= FORECAST_SHOWN {
                info("  the backup disk will be full \(forecastText(fd)) at the current rate (see: diskdiary changes \(j))")
            }
        } else if r == 1 && REASON_CODE.hasPrefix("iphone_") {
            info("  \(printable(REASON))")
        } else {
            info("  not ready: \(printable(REASON))")
        }
        if let h = historyEntry(j) {
            info(printable("  last run: \(h[1]) \(humanAge(now() - (Int(h[0]) ?? 0)))\(h[7].isEmpty ? "" : ": \(h[7])")"))
        }
        if let vr = verifyResult(dest) {
            let vbad = vr.int("corrupted") + vr.int("unreadable")
            info("  checked (\(verifyDepthText(vr["depth"] ?? "", vr["mode"] ?? ""))) \(humanAge(now() - vr.int("epoch"))): \(vbad != 0 ? "\(vr["corrupted"] ?? "") corrupted, \(vr["unreadable"] ?? "") unreadable" : "no problems")")
        }
        if isDir("\(dest)/\(VERIFY_STATE)") && lockPid(dest, VERIFY_LOCK) == nil { info("  a stopped check will resume") }
        if let lsince = lockSince(dest) {
            if let lpid = lockPid(dest) {
                info("  backing up since \(dateMinutes(lsince)) (PID \(lpid))")
                if let p = readProgress(j, pid: lpid) {
                    info("  \(p.headline)")
                    if let d = p.detail { info("  \(d)") }
                }
            } else {
                info("  a stale lock is left from \(dateMinutes(lsince)); the next backup removes it (or: diskdiary unlock \(j))")
            }
        }
    }
    for k in KEEPALIVES {
        info("")
        let vol = CFG["keepalive.\(k).volume"] ?? ""
        if keepaliveReady(k) {
            info("keepalive \(k): \(vol) mounted, every \(CFG["keepalive.\(k).interval"] ?? "60") s")
        } else {
            info("keepalive \(k): \(vol) not mounted")
        }
    }
    info("")
    for k in [LABEL_AUTO, LABEL_KEEPALIVE] {
        info("launchd \(k): \(agentLoaded(k) ? "loaded" : "not loaded")")
    }
    let ae = logDir() + "/.agent-error"
    if isNonEmpty(ae) { info("launchd agents stopped by: \(fileValue(ae))") }
    if let pu = pausedUntil() { info("automatic backups paused \(pauseText(pu))") }
}

func statusPhotos(_ j: String) {
    let folder = jcfg(j, "folder"), dname = photosGet(j, "device_name") ?? "", dev = jcfg(j, "device")
    info("")
    info("photos \(j): \(dname.isEmpty ? "" : "\"\(printable(dname))\" ")\(dev.isEmpty ? "any iPhone" : dev) -> \(folder)\(jcfg(j, "by_year", "no") == "yes" ? " (by year)" : "")")
    if photosReady(j) == 0 {
        let imported = photosGet(j, "imported") ?? ""
        info("  ready; \(imported.isEmpty ? "0" : imported) item(s) imported so far; imports when the iPhone is connected by cable")
    } else {
        info("  not ready: \(printable(REASON))")
    }
    if jcfg(j, "delete_from_device", "no") == "yes" { info("  deletes imported items from the iPhone (delete_from_device = yes)") }
    if let note = photosGet(j, "note"), !note.isEmpty { info("  note: \(printable(note))") }
    if let h = historyEntry(j) { info(printable("  last run: \(h[1]) \(humanAge(now() - (Int(h[0]) ?? 0)))\(h[7].isEmpty ? "" : ": \(h[7])")")) }
    if let since = lockSince(folder) {
        if let pid = lockPid(folder) {
            info("  importing since \(dateMinutes(since)) (PID \(pid))")
        } else {
            info("  a stale lock is left from \(dateMinutes(since)); the next import removes it (or: diskdiary unlock \(j))")
        }
    }
}

// ---------------------------------------------------------------- JSON

/// The last run in JSON (null if none); SNAPSHOT false for photo imports.
func lastResultJSON(_ j: String, snapshot: Bool = true) -> String {
    guard let h = historyEntry(j) else { return "null" }
    return "{\"result\":\(jsonStr(h[1])),\"mode\":\(jsonStr(h[2])),\"epoch\":\(jsonInt(h[0])),\"seconds\":\(jsonInt(h[3])),\"snapshot\":\(snapshot ? jsonStr(h[4]) : "null"),\"code\":\(jsonStr(h[6])),\"message\":\(jsonStr(h[7]))}"
}

func jsonJob(_ j: String) -> String {
    if isPhotos(j) { return jsonPhotos(j) }
    let src = jcfg(j, "source"), dest = jcfg(j, "dest")
    var latest = "", pid = "", fgb = ""
    var initialised = false, available = false, resume = false
    var nsnaps = 0, epoch = 0
    let r = jobReady(j)
    if onMountedVolume(dest) && isFile("\(dest)/\(MARKER)") && markerMatches(dest, j) {
        initialised = true; available = true
        let s = snapshots(dest); nsnaps = s.count; latest = s.last ?? ""
        if !latest.isEmpty { epoch = snapEpoch(latest) ?? 0 }
        fgb = freeGB(dest)
        pid = lockPid(dest) ?? ""
        resume = isDir("\(dest)/\(INPROGRESS)") || iphoneWorkPending(j)
    } else if destVolumeMounted(dest) {
        available = true
        fgb = freeGB(existingParent(dest))
    }
    var lsince = "null"
    if !pid.isEmpty { lsince = lockSince(dest).map(String.init) ?? "" }
    let fdays = initialised ? (spaceForecast(j).map(String.init) ?? "null") : "null"
    var state = "ready"
    if r == 1 { state = "unavailable" }
    if r == 2 { state = "error" }
    if REASON_CODE == "not_initialised" { state = "uninitialised" }
    // An iPhone job with nothing to back up yet: not a problem.
    if r == 1 && ["iphone_waiting", "iphone_busy", "iphone_not_connected"].contains(REASON_CODE) { state = "waiting" }
    if !pid.isEmpty { state = "running" }
    var o = "{\"name\":\(jsonStr(j)),\"source\":\(jsonStr(src)),\"dest\":\(jsonStr(dest))"
    o += ",\"state\":\(jsonStr(state)),\"reason_code\":\(jsonStr(REASON_CODE)),\"reason\":\(jsonStr(REASON))"
    o += ",\"dest_available\":\(jsonBool(available)),\"initialised\":\(jsonBool(initialised))"
    o += ",\"snapshots\":\(nsnaps),\"latest\":\(latest.isEmpty ? "null" : jsonStr(latest))"
    o += ",\"latest_epoch\":\(latest.isEmpty ? "null" : String(epoch)),\"free_gb\":\(fgb.isEmpty ? "null" : fgb),\"forecast_days\":\(fdays)"
    o += ",\"running\":\(jsonBool(!pid.isEmpty)),\"pid\":\(pid.isEmpty ? "null" : pid),\"lock_since\":\(lsince.isEmpty ? "null" : lsince),\"resume_pending\":\(jsonBool(resume))"
    o += ",\"progress\":\(readProgress(j, pid: pid)?.json ?? "null")"
    var sp = "null"
    if available { sp = jsonStr(spotlightState(volInfo(existingParent(dest), "MountPoint") ?? "")) }
    o += ",\"dest_spotlight\":\(sp)"
    o += ",\"last_result\":\(lastResultJSON(j))"
    o += ",\"verify\":\(verifyJSON(dest)),\"verify_pending\":\(verifyPendingJSON(dest))"
    o += ",\"verifying\":\(jsonBool(lockPid(dest, VERIFY_LOCK) != nil))"
    o += ",\"option_warnings\":[\(riskyOptions(j).filter { !$0.isEmpty }.map(jsonStr).joined(separator: ","))]"
    if isIphone(j) {
        var enc = iphoneEncrypted(j) ?? ""
        if enc != "true" && enc != "false" { enc = "null" }
        var tools = true
        if iphoneMode(j) == "direct" && !(ideviceTool("idevicebackup2") != nil && ideviceTool("idevice_id") != nil) { tools = false }
        o += ",\"kind\":\"iphone\",\"iphone\":{\"mode\":\(jsonStr(iphoneMode(j))),\"device\":\(jsonStr(jcfg(j, "device"))),\"device_name\":\(jsonStr(iphoneName(j))),\"delete_source\":\(jsonBool(jcfg(j, "delete_source", "no") == "yes")),\"encrypted\":\(enc),\"tools\":\(jsonBool(tools))}"
    } else {
        o += ",\"kind\":\"files\",\"iphone\":null"
    }
    o += ",\"auto\":\(jsonBool(jcfg(j, "auto", "yes") == "yes")),\"min_interval\":\(minInterval(j))}"
    return o
}

func jsonPhotos(_ j: String) -> String {
    let folder = jcfg(j, "folder")
    var pid = "", fgb = "", available = false
    let r = photosReady(j)
    if isDir(folder) && onMountedVolume(folder) {
        available = true; fgb = freeGB(folder); pid = lockPid(folder) ?? ""
    } else if destVolumeMounted(folder) {
        available = true; fgb = freeGB(existingParent(folder))
    }
    var state = "ready", lsince = "null"
    if r == 1 { state = "unavailable" }
    if r == 2 { state = "error" }
    // The import can end between lockPid and lockSince: null then.
    if !pid.isEmpty { state = "running"; lsince = lockSince(folder).map(String.init) ?? "null" }
    var imported = photosGet(j, "imported") ?? ""
    if !imported.isDigits { imported = "0" }
    var o = "{\"name\":\(jsonStr(j)),\"source\":\"\",\"dest\":\(jsonStr(folder))"
    o += ",\"state\":\(jsonStr(state)),\"reason_code\":\(jsonStr(REASON_CODE)),\"reason\":\(jsonStr(REASON))"
    o += ",\"dest_available\":\(jsonBool(available)),\"initialised\":true,\"snapshots\":0,\"latest\":null,\"latest_epoch\":null"
    o += ",\"free_gb\":\(fgb.isEmpty ? "null" : fgb),\"forecast_days\":null,\"running\":\(jsonBool(!pid.isEmpty)),\"pid\":\(pid.isEmpty ? "null" : pid),\"lock_since\":\(lsince),\"resume_pending\":false,\"dest_spotlight\":null"
    o += ",\"last_result\":\(lastResultJSON(j, snapshot: false)),\"verify\":null,\"verify_pending\":null,\"verifying\":false,\"option_warnings\":[]"
    o += ",\"kind\":\"photos\",\"iphone\":null,\"photos\":{\"device\":\(jsonStr(jcfg(j, "device"))),\"device_name\":\(jsonStr(photosGet(j, "device_name") ?? "")),\"folder\":\(jsonStr(folder))"
    o += ",\"by_year\":\(jsonBool(jcfg(j, "by_year", "no") == "yes")),\"delete_from_device\":\(jsonBool(jcfg(j, "delete_from_device", "no") == "yes"))"
    o += ",\"imported\":\(imported),\"note\":\(jsonStr(photosGet(j, "note") ?? "")),\"app\":\(jsonBool(notifyApp() != nil))}"
    o += ",\"auto\":\(jsonBool(jcfg(j, "auto", "yes") == "yes")),\"min_interval\":\(minInterval(j))}"
    return o
}

/// The last finished check of DEST as JSON (null if never checked).
func verifyJSON(_ dest: String) -> String {
    guard let vr = verifyResult(dest) else { return "null" }
    var d = vr["depth"] ?? "", pct = "null"
    if d.hasPrefix("sample:") { pct = jsonInt(String(d.dropFirst(7)), or: "null"); d = "sample" }
    let items = vr.problems.prefix(100).map { pr -> String in
        let k = pr.components(separatedBy: "\t")[0]
        let rest = pr.contains("\t") ? String(pr[pr.index(after: pr.firstIndex(of: "\t")!)...]) : pr
        let p = rest.components(separatedBy: "\t")[0]
        let det = pr.components(separatedBy: "\t").last!
        return "{\"kind\":\(jsonStr(k)),\"path\":\(jsonStr(p)),\"detail\":\(jsonStr(det))}"
    }
    func n(_ k: String) -> String { jsonInt(vr[k]) }
    var o = "{\"epoch\":\(jsonInt(vr["epoch"])),\"snapshot\":\(jsonStr(vr["snapshot"] ?? "")),\"depth\":\(jsonStr(d)),\"sample_percent\":\(pct)"
    o += ",\"snapshot_only\":\(jsonBool(vr["mode"] == "snapshot")),\"files\":\(n("files")),\"bytes\":\(n("bytes"))"
    o += ",\"changed\":\(n("changed")),\"corrupted\":\(n("corrupted")),\"unreadable\":\(n("unreadable")),\"problems\":[\(items.joined(separator: ","))]}"
    return o
}

/// A stopped check that will resume, as JSON (null if none).
func verifyPendingJSON(_ dest: String) -> String {
    let st = "\(dest)/\(VERIFY_STATE)"
    guard isFile("\(st)/params"), isFile("\(st)/acc") else { return "null" }
    let words: (String) -> [String] = { fileValue($0).split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).map(String.init) }
    let pa = words("\(st)/params"), acc = words("\(st)/acc")
    var d = pa.count > 1 ? pa[1] : "", pct = "null"
    if d.hasPrefix("sample:") { pct = jsonInt(String(d.dropFirst(7)), or: "null"); d = "sample" }
    let total = (readText("\(st)/list") ?? "").reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
    return "{\"snapshot\":\(jsonStr(pa.first ?? "")),\"depth\":\(jsonStr(d)),\"sample_percent\":\(pct),\"snapshot_only\":\(jsonBool(pa.count > 2 && pa[2] == "snapshot")),\"files_done\":\(jsonInt(acc.count > 1 ? acc[1] : nil)),\"files_total\":\(total)}"
}

func cmdStatusJSON() {
    let jobs = JOBS.map(jsonJob)
    let kas = KEEPALIVES.map { k in
        "{\"name\":\(jsonStr(k)),\"volume\":\(jsonStr(CFG["keepalive.\(k).volume"] ?? "")),\"interval\":\(CFG["keepalive.\(k).interval"] ?? "60"),\"mounted\":\(jsonBool(keepaliveReady(k)))}"
    }
    let ae = logDir() + "/.agent-error"
    let agentErr = isNonEmpty(ae) ? jsonStr(fileValue(ae)) : "null"
    let auto = jsonBool(agentLoaded(LABEL_AUTO)), ka = jsonBool(agentLoaded(LABEL_KEEPALIVE))
    let pu = pausedUntil().map(String.init) ?? "null"
    out("{\"version\":\(jsonStr(ddVersion)),\"config\":\(jsonStr(resolvedPath(CONFIG))),\"log_dir\":\(jsonStr(logDir())),\"now\":\(now()),\"jobs\":[\(jobs.joined(separator: ","))],\"keepalives\":[\(kas.joined(separator: ","))],\"agents\":{\"auto\":\(auto),\"keepalive\":\(ka),\"error\":\(agentErr),\"paused_until\":\(pu)}}")
}

// ---------------------------------------------------------------- list

func cmdList(_ names: [String]) {
    for j in selectBackupJobs(names) {
        let dest = jcfg(j, "dest")
        if !isFile("\(dest)/\(MARKER)") { info("\(j): destination not available (\(dest))"); continue }
        if !markerMatches(dest, j) { info("\(j): \(dest) is not this job's backup"); continue }
        let snaps = snapshots(dest)
        let latest = readLink("\(dest)/latest") ?? ""
        info("\(j): \(snaps.count) snapshot(s) in \(dest)")
        for name in snaps { info(name == latest ? "  \(name)  <- latest" : "  \(name)") }
    }
}

func cmdListJSON(_ names: [String]) {
    var o: [String] = []
    for j in selectBackupJobs(names) {
        let dest = jcfg(j, "dest")
        if isFile("\(dest)/\(MARKER)") && markerMatches(dest, j) {
            let names = snapshots(dest).map(jsonStr)
            let l = readLink("\(dest)/latest") ?? ""
            o.append("{\"name\":\(jsonStr(j)),\"dest\":\(jsonStr(dest)),\"available\":true,\"latest\":\(l.isEmpty ? "null" : jsonStr(l)),\"snapshots\":[\(names.joined(separator: ","))]}")
        } else {
            o.append("{\"name\":\(jsonStr(j)),\"dest\":\(jsonStr(dest)),\"available\":false,\"latest\":null,\"snapshots\":[]}")
        }
    }
    out("{\"jobs\":[\(o.joined(separator: ","))]}")
}

// ---------------------------------------------------------------- init

func cmdInit(_ job: String, force: Bool) {
    guard !job.isEmpty else { die("usage: diskdiary init JOB") }
    guard JOBS.contains(job) else { die("unknown job '\(job)'") }
    notForPhotos(job)
    let dest = jcfg(job, "dest")
    if isFile("\(dest)/\(MARKER)") {
        if markerMatches(dest, job) {
            saveJobSettings(job)
            info("\(job): \(dest) is already initialised")
            return
        }
        let owner = fileValue("\(dest)/\(MARKER)").allLines.filter { $0.hasPrefix("job=") }.joined(separator: "\n")
        die("\(dest) belongs to another job: \(owner)")
    }
    let parent = existingParent(dest)
    guard destVolumeMounted(dest) else { die("the volume for \(dest) is not mounted") }
    if jcfg(job, "allow_internal", "no") != "yes" && isInternal(parent) {
        die("\(dest) is on an internal disk (set allow_internal = yes to permit)")
    }
    guard uuidMatches(parent, jcfg(job, "dest_uuid")) else { die("destination volume UUID does not match dest_uuid") }
    let fs = volInfo(parent, "FilesystemType") ?? ""
    guard fs == "apfs" || fs == "hfs" else {
        die("\(dest) is on a '\(fs.isEmpty ? "unknown" : fs)' volume; snapshots need hard links, so format it as APFS (or Mac OS Extended)")
    }
    if !(listDir(dest) ?? []).isEmpty && !force {
        die("\(dest) is not empty; use 'diskdiary init --force \(job)' to use it anyway")
    }
    guard makeDirs(dest) else { die("cannot create \(dest)") }
    guard writeText("\(dest)/\(MARKER)", "# diskdiary backup destination - do not delete this file\njob=\(job)\ncreated=\(strftime("%Y-%m-%d %H:%M:%S", now()))\n") else {
        die("cannot write \(dest)/\(MARKER)")
    }
    saveJobSettings(job)
    info("\(job): initialised \(dest)")
    info("volume UUID (optional dest_uuid): \(volInfo(dest, "VolumeUUID") ?? "")")
}

// ---------------------------------------------------------------- pause

/// pause [DURATION]: 30m, 2h, 1d, tomorrow (midnight), or nothing for
/// "until resumed". Manual backups still run.
func cmdPause(_ args: [String]) {
    let d = args.first ?? ""
    var until: Int
    let num = String(d.dropLast())
    let positive = num.isDigits && num.contains(where: { $0 != "0" })
    if d.isEmpty { until = 0 }
    else if d.hasSuffix("m") && positive { until = now() + (Int(num) ?? 0) * 60 }
    else if d.hasSuffix("h") && positive { until = now() + (Int(num) ?? 0) * 3600 }
    else if d.hasSuffix("d") && positive { until = now() + (Int(num) ?? 0) * 86400 }
    else if d == "tomorrow" {
        var t = time_t(now()); var tm = tm(); localtime_r(&t, &tm)
        tm.tm_mday += 1; tm.tm_hour = 0; tm.tm_min = 0; tm.tm_sec = 0; tm.tm_isdst = -1
        until = Int(mktime(&tm))
    } else { die("usage: diskdiary pause [30m|2h|1d|tomorrow]  (nothing: until 'diskdiary resume')") }
    let f = logDir() + "/.paused-until"
    guard makeDirs(dirname(f)), writeText(f, "\(until)\n") else { die("cannot write \(f)") }
    info("automatic backups paused \(pauseText(until)); manual backups still run")
}

func cmdResume() {
    removeFile(logDir() + "/.paused-until")
    info("automatic backups resumed")
}

// ---------------------------------------------------------------- spotlight

func cmdSpotlight(_ args: [String]) {
    let action = args.first ?? "status"
    guard ["status", "on", "off"].contains(action) else { die("spotlight: use status, on or off") }
    var seen = Set<String>()
    for j in selectBackupJobs(Array(args.dropFirst())) {
        let dest = jcfg(j, "dest")
        if !destVolumeMounted(dest) { info("\(j): backup disk not connected"); continue }
        let mp = volInfo(existingParent(dest), "MountPoint") ?? ""
        guard !mp.isEmpty, !seen.contains(mp) else { continue }
        seen.insert(mp)
        if action != "status" {
            // Without a password first: enough on disks that ignore ownership,
            // where root's mdutil may not even see the disk (macOS privacy).
            runCommand(["mdutil", "-i", action, mp], stdout: .null, stderr: .null)
            if spotlightState(mp) != action && geteuid() != 0 {
                runCommand(["/usr/bin/sudo", "/usr/bin/mdutil", "-i", action, mp], stdout: .null)
            }
            // mdutil can exit 0 and leave the state as it was.
            if spotlightState(mp) != action {
                warn("could not change Spotlight on \(mp): add the disk in System Settings > Spotlight > Search Privacy")
                continue
            }
        }
        info("\(mp): Spotlight indexing \(spotlightState(mp))")
    }
}
