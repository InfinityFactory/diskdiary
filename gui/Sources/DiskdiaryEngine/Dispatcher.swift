import Darwin
import DiskdiaryCore
import Foundation

/// `diskdiary version`. A test build (DD_TESTHOOKS) says so: it must never
/// be handed out (gui/make-release.sh checks this line).
func versionLine() -> String { "diskdiary \(ddVersion)" + (TestHooks.enabled ? " (test build)" : "") }

func usage() {
    outRaw("""
    diskdiary \(ddVersion) - versioned backups of folders, disks and iPhones

    usage: diskdiary [--config FILE] [--quiet] COMMAND [ARGS]

    commands:
      init [--force] JOB    prepare the destination of JOB (writes a marker file)
      run [-v] [--progress] [--accept-shrink] [--eject] [JOB...]  back up now (all jobs if none given);
                            -v (--verbose) lists what rsync copies as it goes (--itemize-changes);
                            --progress prints rsync progress lines even when not on a terminal;
                            --accept-shrink saves the snapshot even if the source lost many files;
                            --eject ejects the backup disks afterwards if every backup worked
      auto                  back up due jobs whose disks are connected (used by launchd)
      list [--json] [JOB...]  list snapshots
      prune [-n] [JOB...]   delete snapshots outside the retention policy (-n: dry run)
      changes [-n COUNT] [--json] [JOB]  show where new data went in the last
                            COUNT backups (default 5), to find what to exclude
      verify [--sample N% | --full] [--snapshot-only] [--progress] JOB [SNAPSHOT]
                            compare the last snapshot with the source by checksum (default:
                            a 5% sample), or read a snapshot alone, to find damaged files
      diff [--json] JOB [SNAPSHOT [SNAPSHOT]]  files added, changed and deleted between
                            two snapshots (default: what the last backup changed)
      history [--json] [-n COUNT] JOB  the last COUNT runs (default 20), newest first
      unlock JOB            remove a lock left by a backup or check that is no longer running
      spotlight [status|on|off] [JOB...]  show or change Spotlight indexing of the
                            backup disks (on/off asks for an administrator password)
      stop [JOB...]         stop running backups (they resume next time)
      status [--json]       show jobs, disks, keepalives and launchd agents
      versions [--json] JOB PATH  list the versions of a file or folder in the snapshots
      restore [--overwrite] JOB SNAPSHOT PATH [TO]  copy a file or folder out of a
                            snapshot: next to the original under a new name, or to TO
      iphone-devices [--json]  list the iPhone backups Finder keeps and the connected devices
      iphone-restore [--overwrite] JOB SNAPSHOT  copy an iPhone snapshot back where Finder
                            keeps backups, to restore the iPhone from Finder
      check                 validate the config and show volume details
      doctor [--json]       look for problems in the setup, each with how to fix it
      adopt [-n] [--json] [PATH...]  set up backups found on connected disks (or in PATH)
                            as jobs on this Mac; -n: only show what would be added
      pause [30m|2h|1d|tomorrow]  pause automatic backups (until 'resume' when no time is given)
      resume                end a pause
      keepalive [--once]    keep configured disks from spinning down
      install [auto|keepalive]    install launchd agents (both when not given)
      uninstall [auto|keepalive]  remove launchd agents (both when not given)
      version               print the version

    Photo imports ([photos NAME] in the config) copy new photos and videos from
    an iPhone connected by cable into a folder; the DiskDiary app does the
    copying. run, auto, status, history, stop and unlock work for them too.

    config: \(CONFIG) (override with --config or DISKDIARY_CONFIG)

    """)
}

public enum Engine {
    public static func main(_ argv: [String]) -> Never {
        signal(SIGPIPE, SIG_IGN)
        installSignalHandlers()
        let all = Array(argv.dropFirst())
        var args = all[...]
        opts: while let a = args.first {
            switch a {
            case "--config":
                guard args.count >= 2 else { die("--config needs a file") }
                CONFIG = args[args.startIndex + 1]; args = args.dropFirst(2)
            case _ where a.hasPrefix("--config="):
                CONFIG = String(a.dropFirst("--config=".count)); args = args.dropFirst()
            case "-q", "--quiet": QUIET = true; args = args.dropFirst()
            case "-h", "--help", "help": usage(); finish(0)
            case "-V", "--version": out(versionLine()); finish(0)
            case "--": args = args.dropFirst(); break opts
            case _ where a.hasPrefix("-"): die("unknown option \(a)")
            default: break opts
            }
        }
        let cmd = args.first ?? ""
        let rest = Array(args.dropFirst())
        switch cmd {
        case "", "-h", "--help", "help": usage(); finish(0)
        case "version", "--version": out(versionLine()); finish(0)
        default: break
        }
        finish(run(cmd, rest))
    }

    /// Runs a command that has been moved here; its exit status.
    static func run(_ cmd: String, _ args: [String]) -> Int32 {
        DD_CMD = cmd
        if cmd == "doctor" {
            // doctor reports a config that does not load instead of stopping at it.
            var configError = ""
            if exists(CONFIG) {
                do { try loadConfig(CONFIG) } catch let e as DieError {
                    resetConfig()
                    configError = e.message.isEmpty ? "the config does not load" : e.message
                } catch {
                    resetConfig()
                    configError = "the config does not load"
                }
            }
            return cmdDoctor(args, configError: configError)
        }
        // adopt can create the config, and iphone-devices helps set up the
        // first job; everything else needs one.
        if !((cmd == "adopt" || cmd == "iphone-devices") && !exists(CONFIG)) {
            orDie { try loadConfig(CONFIG) }
        }
        if envNonEmpty("DISKDIARY_LAUNCHD") != nil && (cmd == "auto" || cmd == "keepalive") {
            // Checked now, not when a disk is connected, so a missing rsync
            // is reported (once) even while no backup is due.
            if !JOBS.isEmpty && cmd == "auto" { orDie { try findRsync() } }
            removeFile(logDir() + "/.agent-error")
        }
        if ["run", "auto", "prune", "keepalive"].contains(cmd) { rotateLogs() }
        switch cmd {
        case "check": cmdCheck()
        case "init":
            if args.first == "--force" { cmdInit(args.count > 1 ? args[1] : "", force: true) }
            else { cmdInit(args.first ?? "", force: false) }
        case "list":
            if args.first == "--json" { cmdListJSON(Array(args.dropFirst())) } else { cmdList(args) }
        case "status":
            if args.first == "--json" { cmdStatusJSON() } else { cmdStatus() }
        case "changes": return cmdChanges(args)
        case "diff": return cmdDiff(args)
        case "history": return cmdHistory(args)
        case "spotlight": cmdSpotlight(args)
        case "versions": return cmdVersions(args)
        case "pause": cmdPause(args)
        case "resume": cmdResume()
        case "prune":
            if args.first == "-n" || args.first == "--dry-run" { return cmdPrune(dry: true, Array(args.dropFirst())) }
            return cmdPrune(dry: false, args)
        case "run":
            var rest = args[...]
            opts: while let o = rest.first, o.hasPrefix("-") {
                switch o {
                case "--progress": PROGRESS = true
                case "-v", "--verbose": VERBOSE = true
                case "--accept-shrink": ACCEPT_SHRINK = true
                case "--eject": EJECT = true
                case "--": rest = rest.dropFirst(); break opts
                default: die("run: unknown option \(o)")
                }
                rest = rest.dropFirst()
            }
            return cmdRun("manual", Array(rest))
        case "stop": cmdStop(args)
        case "verify": return cmdVerify(args)
        case "iphone-devices": cmdIphoneDevices(args)
        case "iphone-restore": cmdIphoneRestore(args)
        case "restore": cmdRestore(args)
        case "adopt": cmdAdopt(args)
        case "auto":
            if envNonEmpty("DISKDIARY_LAUNCHD") != nil { runCommand(["sleep", TestHooks.env("DISKDIARY_AUTO_DELAY") ?? "20"]) }
            QUIET = true
            return cmdRun("auto", [])
        case "install": cmdInstall(args)
        case "uninstall": cmdUninstall(args)
        case "keepalive":
            switch args.first ?? "" {
            case "--once": return keepaliveLoop(once: true)
            case "": return keepaliveLoop(once: false)
            default: die("usage: diskdiary keepalive [--once]")
            }
        case "unlock": cmdUnlock(args)
        default: die("unknown command '\(cmd)' (see: diskdiary help)")
        }
        return 0
    }
}
