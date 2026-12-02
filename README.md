# DiskDiary

[![tests](https://github.com/InfinityFactory/diskdiary/actions/workflows/tests.yml/badge.svg)](https://github.com/InfinityFactory/diskdiary/actions/workflows/tests.yml)

Versioned backups on macOS, from any folder or disk to another, and of
your iPhone and its photos. DiskDiary is a command-line tool, `diskdiary`,
plus an optional menu-bar app.

<img src="docs/images/menu-panel.png" width="360" alt="DiskDiary menu-bar panel with one backup in progress, showing files checked and data copied, another job with six snapshots, and a job whose backup disk is not connected">

Every backup is a complete, ordinary folder named after its date. Open any
of them in Finder and you see your disk exactly as it was at that moment.
Files that did not change are hard links to the previous snapshot, so each
new snapshot only takes the space of what actually changed.

```
/Volumes/BackupDisk/diskdiary/data/
├── 2026-10-01_093012/
├── 2026-11-10_184501/
├── 2026-11-12_101533/
└── latest -> 2026-11-12_101533
```

Why not just Time Machine? Time Machine has a single list of what to back
up, shared by every destination. If it already backs up your Mac to one
disk, it cannot back up a different disk to another one, and it does not
back up an iPhone. DiskDiary runs independent jobs alongside it, each from
its own folder or disk to its own destination.

## Features

- **Snapshots you can browse in Finder**: plain files and folders, no
  proprietary archive. Restoring means copying a file back.
- **Space-efficient**: unchanged files are hard links (`rsync --link-dest`).
- **You choose what goes in**: each job backs up one folder or a whole
  disk. Exclude patterns leave out what you don't need, caches are skipped
  by default, and `diskdiary changes` shows which folders take the space.
- **Automatic**: a launchd agent starts the backup when the disks are
  connected, at most once per `min_interval`.
- **Time Machine-like retention**: keep the last N snapshots plus the newest
  one from each of the most recent hours, days, weeks, months and years that
  have a snapshot; older ones are pruned.
- **Resumable**: an interrupted backup continues where it stopped next time.
- **Safe by design**:
  - writes only into a destination that was explicitly initialised (marker
    file), so it never fills your internal disk when the backup disk is
    unplugged;
  - refuses internal destinations unless allowed, refuses an empty source,
    refuses overlapping source and destination;
  - optional volume UUID checks;
  - a lock prevents two backups of the same job at once;
  - a half-deleted snapshot is never mistaken for a valid one.
- **Notifications** when a backup finishes, finishes with warnings, or fails.
- **iPhone backups**: keeps snapshots of Finder's iPhone backups on the
  backup disk (optionally deleting Finder's copy from the Mac), or backs up
  the iPhone directly with libimobiledevice. A snapshot can be put back
  for Finder to restore the iPhone from it. See [iPhone
  backups](docs/how-it-works.md#iphone-backups).
- **Photo imports**: copies the new photos and videos from an iPhone
  connected by cable into one folder, as plain files with their original
  names and the dates they were taken, remembering what it already copied
  (optionally deleting from the iPhone what an earlier import copied). See
  [Photo imports](docs/how-it-works.md#photo-imports).
- **Keepalive**: stops USB enclosures that spin disks down after a few idle
  minutes (common with some JMicron-based multi-bay boxes) from doing so.
- **No hardcoded paths**: everything lives in one config file.

## Requirements

- macOS 26 or newer, on Apple Silicon or Intel (the release app is a
  universal build; tested on Apple Silicon)
- rsync 3 or newer: `brew install rsync`
  (the `openrsync` that ships with macOS is not supported)
- A destination formatted as **APFS** or Mac OS Extended. exFAT/FAT do not
  support hard links.
- Only for iPhone backups in direct mode: libimobiledevice
  (`brew install libimobiledevice`).

## Documentation

- [How it works](docs/how-it-works.md): snapshots, what happens when files
  change or are deleted, retention, safety checks
- [Menu-bar app](docs/app.md): installing, using and building the app
- [Troubleshooting](docs/troubleshooting.md)
- [`config.example`](config.example): every setting, with comments

## Install

**With Homebrew** (recommended: it also installs rsync 3):

```sh
brew install infinityfactory/tap/diskdiary
diskdiary-app        # optional: build and install the menu-bar app
```

**Menu-bar app without Homebrew:** this builds the app on your Mac and puts
it in `/Applications` (it needs Apple's Command Line Tools, and asks to
install them if they are missing):

```sh
curl -fsSL https://raw.githubusercontent.com/InfinityFactory/diskdiary/main/install.sh | zsh
```

Apps built on your own Mac open without Gatekeeper warnings, and no Apple
developer account is involved. See [docs/app.md](docs/app.md) for details,
or for the ready-made download on the Releases page.

**From a clone:**

```sh
git clone https://github.com/InfinityFactory/diskdiary.git
cd diskdiary
mkdir -p ~/.config/diskdiary
cp config.example ~/.config/diskdiary/config
```

`diskdiary` is a Swift program. Build it with Apple's Command Line Tools
(`xcode-select --install`) and put it on your `PATH`, for example:

```sh
(cd gui && swift build -c release --product diskdiary-cli)
install -m 755 gui/.build/release/diskdiary-cli /opt/homebrew/bin/diskdiary
```

The app built with `gui/build-app.sh` also contains it, in
`DiskDiary.app/Contents/Resources/diskdiary`, for use in Terminal. The app
and its automatic backups do not run that file: the engine is part of the
app itself (`DiskDiary --cli`).

## Quick start

1. Edit `~/.config/diskdiary/config`:

   ```ini
   [job data]
   source = /Volumes/DataDisk
   dest = /Volumes/BackupDisk/diskdiary/data
   ```

2. Check the configuration and see the volume details:

   ```sh
   diskdiary check
   ```

3. Prepare the destination (once):

   ```sh
   diskdiary init data
   ```

4. Run the first backup (the first one copies everything and takes a while):

   ```sh
   diskdiary run data
   ```

5. Make it automatic:

   ```sh
   diskdiary install
   ```

## Commands

| Command | What it does |
|---|---|
| `diskdiary init [--force] JOB` | Prepare the destination folder of JOB (writes `.diskdiary`). |
| `diskdiary run [-v] [--progress] [--accept-shrink] [--eject] [JOB...]` | Back up now (or, for a photo import, import now). All jobs if none given. `-v` (`--verbose`) lists what rsync copies as it goes, one `--itemize-changes` line per file (`>f+++++++++ Documents/new.txt`). `--progress` prints rsync's overall progress, after a quick dry run that prints `diskdiary-total: TOTAL TO_COPY` in bytes; `diskdiary-progress: JSON` lines say how many files were handled. `--accept-shrink` saves the snapshot even if the source lost more than `max_shrink` percent of its files. `--eject` ejects the backup disks afterwards, if every backup to them worked and no other job is using them. |
| `diskdiary stop [JOB...]` | Stop running backups (all if no JOB). The next backup resumes it. |
| `diskdiary auto` | Back up the jobs whose disks are connected and that are due. Used by launchd. |
| `diskdiary pause [30m\|2h\|1d\|tomorrow]` / `resume` | Pause automatic backups for a while (until midnight with `tomorrow`, until `resume` with no argument). `run` still works. |
| `diskdiary list [--json] [JOB...]` | List snapshots. |
| `diskdiary prune [-n] [JOB...]` | Apply the retention policy (`-n`: show what would be deleted). |
| `diskdiary status [--json]` | Jobs, disks, last snapshot, free space, keepalives, launchd agents. |
| `diskdiary adopt [-n] [--json] [PATH...]` | Set up the backups found on connected disks (or in PATH) as jobs on this Mac. `-n` / `--dry-run`: only show what would be added; `--json`: report what was found without adopting. |
| `diskdiary versions [--json] JOB PATH` | The versions of a file or folder in the snapshots, newest first (see [Restoring](#restoring)). |
| `diskdiary restore [--overwrite] JOB SNAPSHOT PATH [TO]` | Copy a file or folder out of a snapshot: next to the original under a new name, or into the folder TO. |
| `diskdiary diff [--json] JOB [SNAPSHOT [SNAPSHOT]]` | Files added, changed and deleted between two snapshots; with one snapshot, what that backup changed; with none, what the last backup changed. |
| `diskdiary verify [--full\|--sample N%] [--snapshot-only] [--progress] JOB [SNAPSHOT]` | Read back the files of the last snapshot and compare their contents with the source, to find copies damaged on the backup disk (see [Checking the backup](docs/how-it-works.md#checking-the-backup)). Default: a random 5% sample. `--snapshot-only` (implied for an older SNAPSHOT) only checks that every file can be read. A stopped check resumes. |
| `diskdiary history [--json] [-n COUNT] JOB` | The last COUNT runs of a job (default 20), newest first: result, manual or automatic, duration, snapshot, new data and the reason of a failure or skip. |
| `diskdiary unlock JOB` | Remove a lock left by a backup or check that is no longer running; refused while it runs. `status` shows since when a backup holds its lock. |
| `diskdiary iphone-devices [--json]` | Finder's iPhone backups on this Mac (UDID, name, last backup, encrypted) and the iPhones connected now by USB or Wi-Fi, for setting up an iPhone job. |
| `diskdiary iphone-restore [--overwrite] [--progress] JOB SNAPSHOT` | Copy a snapshot of an iPhone job to where Finder keeps iPhone backups, to restore the iPhone from Finder. Refuses when Finder already has a backup of that iPhone, unless `--overwrite` (which moves it aside, never deletes it). |
| `diskdiary changes [-n COUNT] [--json] [JOB]` | Show which folders took the new space in the last COUNT backups (default 5): candidates for `exclude`. For iPhone snapshots made as APFS clones, only the total (`"items": []` and a `"note"` in JSON). |
| `diskdiary spotlight [status\|on\|off] [JOB...]` | Show or change Spotlight indexing of the backup disks. `on`/`off` ask for your password (`sudo mdutil`) only when macOS needs it. |
| `diskdiary version` | Print the version (also `--version`). |
| `diskdiary doctor [--json]` | Look for problems in the setup (permissions, agents, leftovers on the backup disks, risky options, a disk filling up), each with the command that fixes it. Exits 1 when it finds an error. |
| `diskdiary check` | Validate the config; show volume names, UUIDs and whether they are internal. |
| `diskdiary keepalive [--once]` | Keep configured disks spinning. |
| `diskdiary install` / `uninstall` `[auto\|keepalive]` | Add or remove the launchd agents: both, or only the one named. |

Global options: `--config FILE` (or `DISKDIARY_CONFIG`), `--quiet`.

`--json` prints machine-readable output (used by the menu-bar app). In
`status --json` each job has a `state` (`ready`, `running`, `unavailable`,
`uninitialised`, `error`, or `waiting` for an iPhone job with nothing new
to back up) and a `reason_code` that explains it, plus
`last_result`: how its last run ended (`ok`, `warnings`, `failed`,
`stopped` or `skipped`), when, whether it was automatic, and why. A photo
import is listed with the jobs, with `kind` `photos` and a `photos` object
(device, folder, how many items were imported, advice from the last import).

## Menu-bar app

`gui/` contains an optional SwiftUI menu-bar app for macOS 26 or later. It
wraps the command line tool. It shows each job with its last snapshot and a
Back up / Stop button with progress. It opens snapshots in Finder and edits
the config in a Settings window. Comments are kept, and every change is
validated with `diskdiary check` before it is saved; the previous file is
kept as `config.bak`. It also turns automatic backups on and off and
launches at login.

<img src="docs/images/snapshots.png" width="680" alt="Snapshots window listing dated snapshots of a job, with What Changed and Show in Finder buttons">

<img src="docs/images/settings-jobs.png" width="760" alt="Job settings: source and destination, exclude patterns, and how many snapshots to keep">

Build it (Command Line Tools are enough, no Xcode needed):

```sh
gui/build-app.sh
```

This produces `gui/build/DiskDiary.app`, which contains its own copy of
the `diskdiary` command (Settings > General can point it to another one). Move the
app to `/Applications` **before** turning on automatic backups. The launchd
agents run through the app; if you move it, open it once and it updates them.

Without Xcode, the script builds against the macOS 26 SDK. The macOS 27
SDK needs a compiler plugin for SwiftUI that only ships with Xcode.

`gui/selftest.zsh` runs the app against throwaway disk images; it needs a
test build of the app (`DD_TESTHOOKS=1 gui/build-app.sh`), because the
stand-ins the tests use are left out of a normal build. It prepares
a folder, backs up, stops, resumes and edits the config, sets up an iPhone
backup and a photo import from a fake iPhone, then quits.
`--keep` leaves every screen open for a look.

## Configuration

See [`config.example`](config.example) for every setting with comments. In
short:

| Section / key | Meaning | Default |
|---|---|---|
| `[global] rsync` | rsync 3 binary | Homebrew's |
| `[global] log_dir` | Log folder | `~/Library/Logs/diskdiary` |
| `[global] notify` | macOS notifications (with the app's icon when the app is installed) | `yes` |
| `[global] rsync_log` | Keep rsync's output of each backup in `LOG_DIR/rsync/JOB.log` (see [Logs](#logs)) | `no` |
| `[global] rsync_log_mb` | How much of it to keep, from the end | `20` |
| `[job NAME] source`, `dest` | What to back up and where snapshots go | required |
| `kind` | `files`, or `iphone` for an [iPhone backup](docs/how-it-works.md#iphone-backups) (no `source`) | `files` |
| `iphone_mode` | iPhone jobs: `finder` (snapshots of Finder's backups) or `direct` (libimobiledevice) | `finder` |
| `device` | iPhone jobs: the iPhone's UDID (`diskdiary iphone-devices` lists them) | required |
| `delete_source` | iPhone jobs in Finder mode: delete Finder's backup from the Mac once a snapshot holds it, after checking it | `no` |
| `iphone_clone` | iPhone jobs in direct mode: on an APFS backup disk, make each snapshot as an APFS clone of the working copy (seconds, almost no space; see [Direct mode](docs/how-it-works.md#direct-mode)). `no` copies it with rsync | `yes` |
| `source_uuid`, `dest_uuid` | Only run if the volumes have these UUIDs | off |
| `exclude` | rsync exclude pattern, repeatable | |
| `default_excludes` | Skip `.Spotlight-V100`, `.fseventsd`, `.Trashes`, ... | `yes` |
| `skip_caches` | Skip caches at any depth: `Library/Caches/`, `.Trash/`, `.cache/`, `.npm/_cacache/`, Xcode `DerivedData` and simulator caches, `*.tmp` | `yes` |
| `cross_mounts` | When the source is a whole disk, also copy other disks mounted inside it (by default they are left out with `--one-file-system`) | `no` |
| `skip_backup_excluded` | Skip the items apps marked as not to be backed up (the flag Time Machine honours). Found with Spotlight, so the source must be indexed | `no` |
| `keep_last` | Always keep this many recent snapshots | `10` |
| `keep_hourly` / `daily` / `weekly` / `monthly` / `yearly` | Newest snapshot per period, for this many periods | `24` / `30` / `12` / `24` / `10` |
| `auto` | Include in automatic runs | `yes` |
| `min_interval` | Minutes between automatic runs (photo imports: since the last import) | `60` (`1440` for iPhone jobs in direct mode) |
| `min_free_gb` | Before a backup, delete the oldest snapshots (never below `keep_last`) until this many GB are free; warns if it cannot | off |
| `[photos NAME] folder` | [Photo import](docs/how-it-works.md#photo-imports): the folder for the iPhone's photos and videos | required |
| `device` | Photo imports: only this iPhone (its UDID); empty for any iPhone connected by cable | any |
| `by_year` | Photo imports: one folder per year instead of all in `folder` | `no` |
| `delete_from_device` | Photo imports: delete from the iPhone what an earlier import copied and checked (also from iCloud Photos, if it is on) | `no` |
| `compare_contents` | Photo imports: for a file already in the folder with the item's name, download the item and compare the bytes, instead of trusting the same size and date taken | `no` |
| `verify_every` | Days between the automatic 5% checks after automatic backups (`0`: off) | `30` |
| `allow_internal` | Allow a destination on an internal disk | `no` |
| `max_shrink` | Refuse to save a snapshot when the source lost more than this percent of its files since the last one (`0`: off); see [Safety checks](docs/how-it-works.md#safety-checks) | `50` |
| `rsync_options` | Extra rsync options, e.g. `--perms --hard-links`; quote an option that contains a space: `'--exclude=My Folder'` | |
| `[keepalive NAME] volume` | Volume to keep spinning | required |
| `interval` | Seconds between writes | `60` |
| `volume_uuid` | Only keep this volume alive if it has this UUID | off |

By default DiskDiary copies file contents, folders, symlinks and
modification times (`rsync -rlt`). Add `rsync_options` if you also want
permissions, hard links within the source, or extended attributes
(`--perms --hard-links --xattrs`). `check`, the job log and the app's job
settings warn about options that work against snapshots, such as
`--inplace` (it would change files shared with older snapshots).

## Restoring

Snapshots are normal folders: open the snapshot you want in Finder and copy
files back. To find the right copy, list the versions of a file or folder:
only the snapshots where it changed are shown, since unchanged files are
the same hard link in every snapshot.

```sh
diskdiary versions data Photos/img.jpg
diskdiary restore data 2026-11-10_184501 Photos/img.jpg            # next to the original
diskdiary restore data 2026-11-10_184501 Photos/img.jpg ~/Desktop  # into another folder
```

PATH can be relative to the source, a path in the source, or a path inside
a snapshot. `restore` copies the file or folder next to the original as
`img (restored 2026-11-10_184501).jpg` and never replaces an existing file,
unless you add `--overwrite`. SNAPSHOT can be `latest`. In the app: **Versions
of a File…** in the job's **⋯** menu or in the Snapshots window.

To see what a backup did, `diskdiary diff data` lists the files the last
backup added (`+`), changed (`~`) and deleted (`-`); `diskdiary diff data
SNAPSHOT` does the same for an older backup, and `diskdiary diff data SNAP1
SNAP2` compares any two snapshots. In the app: **What Changed** in the
Snapshots window.

To make sure the copies can still be read back, `diskdiary verify data`
compares a random 5% of the files of the last snapshot with the source,
byte by byte; `--full` reads every file. Automatic backups do the 5% check
once every `verify_every` days. In the app: **Verify Whole Backup…** in the
job's **⋯** menu.

Do not edit files inside a snapshot: a hard-linked file is shared with
other snapshots, so a change would affect all of them.

An iPhone backup is restored through Finder: `diskdiary iphone-restore
iphone latest` (in the app: **Prepare for Restore…** in the Snapshots
window) copies the snapshot to where Finder keeps iPhone backups; then
connect the iPhone, select it in Finder's sidebar and click **Restore
Backup…**. See [Restoring an iPhone](docs/how-it-works.md#restoring-an-iphone).

## Moving to a new Mac

Each backup disk carries its own settings. Next to the `.diskdiary` marker,
DiskDiary keeps `.diskdiary-job.conf`: the job's section of the config, plus
the keepalives for that disk. It is written by `init` and updated after
every backup when something changed. Settings that belong to the Mac (rsync,
log folder) are not included, and paths in your home folder are saved as `~/...`.

On the new Mac, connect the disks and run:

```sh
diskdiary adopt
diskdiary install
```

`adopt` looks for DiskDiary backups on every connected disk, up to three
folder levels deep (or only in the folders you name). It adds each job that
isn't in the config yet, and creates the config if there is none. It
behaves like this:

- It never changes an existing job. If a different job already has the
  same name, it says so and skips that backup.
- If the disk now has a different name, the job and its keepalive point to
  where the backup was found.
- If a job's source isn't on this Mac, the job is still added, with a
  warning. Connect the source, or change `source` in the config.

The previous config is kept as `config.bak`. The next backup continues
from the latest snapshot, so unchanged files are not copied again.

The menu-bar app offers the same thing when such a disk is connected
("Found an existing DiskDiary backup on this disk. Set it up on this
Mac?"). You can also start it from Settings > General.

## Keepalive

Some USB enclosures put disks into standby after a few minutes without
commands, regardless of the macOS energy settings. With a
`[keepalive NAME]` section, `diskdiary install` also starts an agent that
writes a tiny hidden file (`.diskdiary-keepalive`) to the volume every
`interval` seconds while it is mounted. The file is left out of backups
by the default excludes. The two agents can be turned on and off on their
own: `diskdiary install keepalive` / `uninstall keepalive` only touch the
keepalive, `install auto` / `uninstall auto` only automatic backups.

## Permissions

DiskDiary needs **Full Disk Access** only for a job whose source holds
folders macOS protects: the whole startup disk, your home folder,
`~/Library`, `~/Pictures` (the Photos library), and snapshots of
Finder's iPhone backups. Without it macOS hides Mail, Messages, Safari,
the Photos library and other apps' data, so they are left out of the
backup. A job that backs up a folder such as `~/Documents` or a project
folder, or another disk, works without it. The job editor and
**Settings → General → Permissions** say which jobs need it and why, and
`diskdiary doctor` warns only about those jobs.

If backups fail with `Operation not permitted` in the log
(`~/Library/Logs/diskdiary/`), grant **Full Disk Access** in
System Settings → Privacy & Security to:

- `DiskDiary.app`, for backups started from its menu **and** for automatic
  backups: when you use the app, the launchd agents run through it (photo
  imports always run in the app);
- your terminal app, for backups started from the command line;
- the `diskdiary` program itself, only if you use the command line
  without the app: the agents then run it directly.

See [Troubleshooting](docs/troubleshooting.md) for more.

## Logs

- `~/Library/Logs/diskdiary/JOB.log`: one line per backup and prune; rsync
  statistics for automatic runs.
- `~/Library/Logs/diskdiary/JOB.history`: one tab-separated line per run
  (time, result, automatic or manual, duration, snapshot, new data, cause,
  message), the last 200 runs. `status` shows the last one, `history` the
  last 20.
- `~/Library/Logs/diskdiary/launchd-*.log`: output of the launchd agents.
- `~/Library/Logs/diskdiary/rsync/JOB.log`, with `rsync_log = yes`:
  rsync's own output of the job's last backup, one `--itemize-changes`
  line per file copied (unchanged files, hard-linked to the previous
  snapshot, are not listed), then rsync's statistics. rsync writes it
  itself, so it doesn't slow the backup down. Each backup replaces it, and
  at the end only the last `rsync_log_mb` MB are kept (the first backup of
  a disk with millions of files can make it large while it runs). The
  app's **rsync Output** window shows its end live.

Logs are rotated: a log is moved aside (`JOB.log.YYYYMMDD-HHMMSS`) once a
day or when it passes 1 MB, and moved-aside logs are deleted after 14 days
(at most 20 per log), so they never fill the internal disk.

## Uninstall

```sh
diskdiary uninstall
```

This removes the launchd agents only. Your snapshots and config stay where
they are.

## Tests

```sh
tests/run-tests.zsh
```

They build the `diskdiary` program from this checkout first (or test the
one named by `DD`). The tests create two small temporary APFS disk images, run real backups
against them and detach them at the end. iPhone backups are tested with a
fake MobileSync folder and fake libimobiledevice tools
(`tests/fake-idevice/`), so no iPhone is needed. Nothing else on your system is
touched: for `install` and `uninstall` the tests only check that wrong
arguments are refused, and that no launchd agent was left behind.

For the menu-bar app, `gui/build-app.sh` runs the core unit checks and
`DD_TESTHOOKS=1 gui/build-app.sh` followed by `gui/selftest.zsh` runs the
app self-test.

## License

Copyright (c) 2026 Infinity Factory. DiskDiary is free software, released
under the GNU General Public License, version 3 only; see
[LICENSE](LICENSE).

The name "DiskDiary" and the DiskDiary logo (the app icon and the
menu-bar icons) are not covered by the GPL. Under its section 7(e), the
licence grants no trademark rights to them. To share a version you built
yourself, give it a different name and icon. See
[TRADEMARKS.md](TRADEMARKS.md) for what you can do without asking.
