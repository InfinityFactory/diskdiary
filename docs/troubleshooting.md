# Troubleshooting

Start with:

```sh
diskdiary doctor
diskdiary status
diskdiary check
```

`doctor` (in the app: Settings → General → **Check Setup…**) looks for the
problems below and says how to fix each one: Full Disk Access, launchd
agents that point to a moved app or to another config, setup errors that
stop the agents, a pause, stale locks, half-deleted snapshots, an
interrupted backup left for days, Spotlight on a backup disk, a backup
disk that will be full within a month, risky `rsync_options` and failed
last backups. It exits 1 when it finds an error. `status` shows each job's state and why it cannot run; `check` validates
the config and shows volume names, UUIDs and whether they are internal.
Logs are in `~/Library/Logs/diskdiary/` (in the app: **Logs** at the bottom of the menu).
Older days are in `JOB.log.YYYYMMDD-HHMMSS` next to them, kept for 14 days.

## "Operation not permitted"

macOS privacy protection is blocking access to a disk or folder. Only
jobs that back up the whole disk, your home folder, `~/Library`,
`~/Pictures` or Finder's iPhone backups need Full Disk Access; for a
folder such as `~/Documents`, macOS asks once on its own instead. Open
**System Settings → Privacy & Security → Full Disk Access** and add:

- `DiskDiary.app`: for backups started from its menu and for automatic
  backups, which run through the app (`DiskDiary --cli auto`). The app
  updates agents installed by older versions the next time it starts.
- Terminal (or your terminal app) for backups started from the command line.
- The `diskdiary` program only if you use the command line without the
  app: the agents then run it directly. (In the file dialog press ⌘⇧G and
  type its path, for example `/opt/homebrew/bin/diskdiary`.)

When macOS blocks the backup folder, `diskdiary status` and the
notification say "macOS blocked access to ..." and name what to allow.

If you installed the ready-made download from the Releases page (or used
`install.sh --no-sign`), every new version looks like a different app to
macOS: remove the old entry and add the app again. Apps installed with
Homebrew or `install.sh` keep the permission across updates.

## The app "cannot be opened" or "is damaged"

The app is not notarized. See [Installing](app.md#installing).

## "rsync 3 or newer is required"

Install it with `brew install rsync`. If it is somewhere else, set
`rsync = /path/to/rsync` in the `[global]` section.

## A job is "uninitialised"

The destination folder has no `.diskdiary` marker yet. Run
`diskdiary init JOB` (in the app: **Prepare backup folder…** in the job's menu). DiskDiary never
writes into a folder it did not prepare itself.

## A job is "unavailable"

The source or the backup disk is not connected, or its UUID does not match
`source_uuid` / `dest_uuid`. `diskdiary status` says which.

If the UUID of a folder on the startup disk does not match, it may have been
saved by a version before 1.3.3: in the job's settings, under **Advanced**,
press **Use current** again and save.

## The backup disk is exFAT or FAT

`init` and backups refuse it ("format it as APFS (or Mac OS Extended)"):
exFAT and FAT disks cannot store hard links. Reformat the backup disk as
APFS in Disk Utility (this erases it).

## Automatic backups do not run

- `diskdiary status` shows whether the `auto` agent is loaded. If not, run
  `diskdiary install` (in the app: Settings → General).
- The job needs `auto = yes`, and its last snapshot must be older than
  `min_interval` minutes.
- If you moved the app or the `diskdiary` program after installing, run
  `diskdiary install` again: the agents point to the old path.
- `~/Library/Logs/diskdiary/launchd-auto.log` shows the agent's output.
- If the config stops loading or rsync 3 goes missing, the agents report it
  once with a notification, and `diskdiary status` and the app's menu show
  "Automatic backups can't run: …" until the problem is fixed.

## A disk still spins down

Check that its `[keepalive]` section points to the right volume and that
the keepalive agent is loaded (`diskdiary status`). Try
`diskdiary keepalive --once`: it touches each disk once and reports errors.
Some enclosures sleep after less than a minute; lower `interval`.

## Backups "finished with warnings"

Some files could not be read or disappeared while copying (rsync exit 23 or
24). The snapshot is complete for everything else. The job's log lists the
files.

## Backups are slow

- The first backup copies everything; later ones only copy what changed.
- Many small files are much slower than a few large ones: 30-40 MB/s
  for a folder of small files is normal even on a fast disk.
- Spotlight may be indexing the backup disk while DiskDiary writes to it.
  Check with `diskdiary spotlight` and turn it off with
  `diskdiary spotlight off` (or **Turn Off…** in the app).
- `diskdiary changes JOB` shows which folders take new space in every
  backup; exclude the ones you don't need.

## "Backup not saved: the source has N files, X% fewer than the last snapshot"

The source has lost more than `max_shrink` percent of its files since the
last backup. Check the source disk first: is it the right disk, and are
your files there? If you deleted or moved those files on purpose, run
`diskdiary run --accept-shrink JOB`, or click **Save Anyway…** in the app.
The copy made so far is kept, so this does not start from scratch.

## The backup disk is full

A backup that runs out of space first deletes the snapshots outside the
retention policy and tries once more (see
[A full backup disk](how-it-works.md#a-full-backup-disk)). If it still
fails, lower the retention settings and run `diskdiary prune`, or set
`min_free_gb` so the oldest snapshots are deleted before each backup.

## Notifications show a generic icon

They come from the `diskdiary` command alone (Homebrew or a plain install
without the app), or DiskDiary is not allowed to send notifications: allow
it in System Settings → Notifications → DiskDiary. To see why the app
could not post one:

```bash
DISKDIARY_NOTIFY_DEBUG=1 /Applications/DiskDiary.app/Contents/MacOS/DiskDiary --notify DiskDiary Test
```

## iPhone backups

- **"Waiting for Finder" / "waiting for the next Finder backup"** / **"no
  Finder backup of this iPhone on this Mac yet"**: not a
  problem. There is no new Finder backup to save: back up the iPhone in
  Finder (or wait for the next one) and the job takes a snapshot
  afterwards, once nothing has changed for 5 minutes.
- **"Finder is backing up the iPhone"** stays for hours: Finder's
  `Status.plist` does not say the backup finished. Open Finder, select
  the iPhone and back it up again until it completes.
- **"macOS blocked access to Finder's iPhone backups"**: give
  Full Disk Access to DiskDiary (and to the terminal for command-line
  runs), see ["Operation not permitted"](#operation-not-permitted).
- **"Finder's copy was kept on this Mac: …"** (with `delete_source`): one
  of the checks before deleting failed, so Finder's backup was not
  deleted. The reason follows: the snapshot had warnings, its files differ
  from Finder's, a file read back differently (check the backup disk with
  `diskdiary verify --full`), or Finder wrote meanwhile. The next backup
  tries again.
- **"libimobiledevice is missing"** (direct mode): `brew install
  libimobiledevice`.
- **"Unlock the iPhone and tap Trust, then back up again"**: the iPhone is
  not paired with this Mac. Unlock it, tap **Trust** in the dialog and
  enter its passcode, then back up again.
- **"iPhone not connected"** (direct mode): connect it with a cable and
  unlock it. Over Wi-Fi it must be on the same network and set up once in
  Finder ("Show this iPhone when on Wi-Fi").
- **"the iPhone was disconnected during the backup"**: nothing was saved.
  The next backup starts again from the working copy, so it only
  transfers what changed.
- **"Finder already has a backup of this iPhone"** when preparing a
  restore: confirm in the app, or run `diskdiary iphone-restore --overwrite
  JOB SNAPSHOT`, to move Finder's backup aside first.
- Each iPhone snapshot shares unchanged files with the last one, so a new
  snapshot usually takes far less than the backup's size; `diskdiary
  history` shows the new data of each backup. In direct mode the working
  copy (`.iphone-work` in the job's folder) takes one backup's size.

## A backup seems stuck

`diskdiary status` and the menu say how many files were checked, what was
copied and which folder the backup is in. Every unchanged file becomes a
hard link in the new snapshot and every folder is created again: on a hard
disk, hundreds of thousands of them take many minutes while almost nothing
is copied. Excluding folders that can be downloaded again makes every
backup faster.

## "A backup is already running"

`diskdiary status` says since when and which process holds the lock
("backing up since 2026-11-13 09:12 (PID 4321)"); `diskdiary stop JOB`
stops it. A lock left by a backup that crashed is recognised (its process
is gone, or a newer process got its number after a reboot) and removed by
the next backup. To remove it now, run `diskdiary unlock JOB`, which
refuses while the backup is still running; in the app, **Check Setup…**
has a **Remove Lock** button.
