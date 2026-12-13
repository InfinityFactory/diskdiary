# Changelog

All notable changes are listed here. Versions follow
[Semantic Versioning](https://semver.org/).

## 1.4.3 - 2026-12-13

- Installing or updating DiskDiary asks twice for your login password,
  so that the app can be signed with your personal certificate. Terminal
  now says this is expected just before it happens, and the app's
  Update… question says so too (from the next update on, since the
  question comes from the version you have).

## 1.4.2 - 2026-12-13

- A question or message from the app (an alert, or a window to choose a
  folder) could open behind other apps' windows. Until it was answered,
  every button in the app, the menu bar panel's included, only made the
  error sound. These windows now open above every other window.

## 1.4.1 - 2026-12-10

- While a backup compares the files to find what changed, the app now says
  "Looking for changes" instead of "Checking files", which read like the
  backup check (`verify`).

## 1.4.0 - 2026-12-06

- Installing or updating the app asks for your login password twice
  instead of four times: only the app is signed with your personal
  certificate. The `diskdiary` command inside it keeps a plain (ad-hoc)
  signature; it holds no permissions of its own, and the app's signature
  covers it.

## 1.3.9 - 2026-12-06

- The menu showed no jobs after updating to 1.3.8, only its header and
  the Settings…, Logs and Quit buttons (Settings still listed them all).
  The jobs are back; with many of them they still scroll, so the buttons
  stay on screen.

## 1.3.8 - 2026-12-06

- The app tells you when a new version is out: about once a day it asks
  GitHub which version is the latest (nothing about you or your backups is
  sent), and the menu shows "DiskDiary X is available" with an Update…
  button. The button opens Terminal with the update commands: Homebrew's
  (`brew upgrade diskdiary`, then `diskdiary-app`) when DiskDiary was
  installed with Homebrew, otherwise the install script. Settings → About
  has Check Now and a switch to turn the check off. See docs/app.md,
  "Updating".
- With many jobs the menu ran past the bottom of the screen, half hiding
  Settings…, Logs and Quit. The jobs now scroll and the buttons stay in
  view.
- A photo import's Import Now is grey, with "Connect the iPhone with a
  cable to import", while its iPhone is not connected by USB. It used to be
  offered whenever the photos folder's disk was connected.
- The speed of a running backup (MB/s) was cut off in the menu when the
  folder being copied had a long name. The folder now has a line of its
  own, under how much is copied and how fast.

## 1.3.7 - 2026-12-02

- `install.sh` stopped with "chmod: --: No such file or directory" right
  after copying the app: the app was installed, but the final signature
  check was skipped and write permission for group and others was not
  removed from it. Run the installer again to get both.

## 1.3.6 - 2026-12-02

Security: fixes from a second review of the whole codebase.

After this update macOS asks for Full Disk Access once more: the app is
signed with a new certificate (see the first point under "The app's own
permissions").

A backup disk can come from someone else:

- `adopt` rebuilds a backup's settings itself instead of copying lines
  from the disk. A line that began with a space, a tab or another blank
  character got past the 1.3.4 checks, so a prepared disk could still add
  a `[global]` section (and make DiskDiary run a program of its choice as
  rsync), `rsync_options`, `delete_source` or a second `dest`.
- `adopt` ignores backup folders whose names contain line breaks or other
  control characters: such a name added lines to your config.
- `adopt` and the app's offer to set up found backups always show which
  folder each backup would copy and where to, and the app warns when that
  is your home folder, the whole disk or folders macOS protects.
- `restore`, `versions`, `iphone-restore` and checks never follow a
  snapshot, or a folder inside one, that is a link out of the backup.
- A link put in place of the partial backup folder while a backup runs is
  no longer written through, also on the retry after making room.
- Direct iPhone backups remove links planted in their working folder.
- Files DiskDiary writes on the backup disk never go through links.
- A saved check state that names files outside the snapshot is discarded.
- A lock dated in the future no longer blocks backups for good, and a lock
  naming an unrelated DiskDiary process (such as the keepalive) neither
  blocks backups nor gets that process stopped by `diskdiary stop`.
- Folders dated more than about an hour ahead no longer count as
  snapshots (it was 24 hours).
- Opening a snapshot or a log from the app never launches an app placed
  on the backup disk; device and file names cannot send escape sequences
  to the terminal.
- The photo list kept with imported photos can no longer point outside
  the import folder.

The app's own permissions (it may hold Full Disk Access, so nothing else
should be able to borrow it):

- The signing key is now non-extractable and no program may use it
  without asking. Keys made by earlier versions could be used silently
  through `/usr/bin/security`, so a new certificate, "diskdiary local
  signing 2", is created; the installer prints the command that deletes
  the old one.
- The app always runs its own engine, inside its own program
  (`DiskDiary --cli`), also for automatic backups: no separate file in
  the app can be swapped for another. The setting to choose another
  `diskdiary` command is gone, and settings passed on the app's command
  line are ignored. The `diskdiary` command inside the app (for Terminal)
  is properly signed and sealed.
- System tools are started from their fixed system locations, so a
  program placed earlier in `PATH` (for example in Homebrew's folder) is
  not run in their place. rsync and the iPhone tools still come from
  Homebrew.
- Test-only overrides (`DISKDIARY_DISKUTIL` ran any program) and the app
  self-test are no longer in released builds. The tests use a test build:
  `DD_TESTHOOKS=1 gui/build-app.sh`.
- Check Setup runs only the checks it knows; any other suggested command
  is shown, not run.

Photo import:

- An item is deleted from the iPhone only after that item's own bytes
  were found in the folder, even when two photos share a name, size and
  date. Photos imported by earlier versions are downloaded once more
  before they are deleted.

Other:

- Job names can no longer start with a dot or a dash.
- Items marked as not to be backed up whose name holds a line break can
  no longer add exclude rules (`skip_backup_excluded`).
- The installer says what its checksum shows (a complete download, not
  who made the release) and leaves the installed app writable only by you.

## 1.3.5 - 2026-12-02

Full Disk Access only when a job needs it:

- DiskDiary asks for Full Disk Access only for a job whose source holds
  folders macOS protects: the whole startup disk, your home folder,
  `~/Library`, `~/Pictures` (the Photos library), and snapshots of
  Finder's iPhone backups. A job that backs up a folder such as
  `~/Documents`, or another disk, works without it.
- The job editor says why a job needs it, in one line, with a button to
  open the setting; **Settings → General → Permissions** lists the jobs
  that need it, or says that none does.
- `doctor` no longer warns about Full Disk Access on every Mac without it:
  only for the jobs that need it, with what would be left out.

Security (the app holds Full Disk Access, so it gives it to nothing else):

- The app is signed with the hardened runtime: no other code can be
  loaded into it.
- The signing key `install.sh` creates can no longer be used by `codesign`
  without asking: a program that signed itself with it would look like
  DiskDiary to macOS and get its permissions. When asked for your login
  password at install, choose **Allow**, not **Always Allow**.
- `DISKDIARY_CLI` no longer makes the app run another program, and the
  stand-in iPhone of the tests reads only from the temporary folder.

## 1.3.4 - 2026-12-02

Security: a backup disk can come from someone else, so nothing on it is
trusted any more to send the engine outside the backup folder.

- `adopt` takes only the backup's own job and keepalives from the disk's
  saved settings. Before, a `[global]` section there was copied into your
  config, so a prepared disk could make DiskDiary run a program of its
  choice as rsync; and job settings such as `rsync_options =
  --remove-source-files` were taken too. `rsync_options` and
  `delete_source` are now always left out.
- A link named `.inprogress` in the backup folder is removed, not
  followed: rsync copied into the folder it pointed to, with `--delete`.
- A check never follows links in its saved state on the disk: it could
  read a file of yours into the check's result, or append to one.
- Folders dated in the future are left alone by pruning and never used
  as the previous snapshot; before, enough of them made pruning delete
  real snapshots.
- Deleting a snapshot never moves it through a link, `latest` is only
  replaced when it is a link, `stop` ignores a lock dated in the future,
  `iphone-restore` copies no links into Finder's backups, and the
  keepalive file is never written through a link.
- File names cannot add lines to the logs, to the config written by the
  app, or exclusions to a backup (`skip_backup_excluded`); a photo import
  never uses a name from the device that contains "/" or "..".
- `install.sh` checks the release archive against its published SHA-256,
  and stops instead of building the development branch when it cannot
  find the latest release.

Fixes:

- `restore`, `versions`, `diff`, `changes` and `list` check that the
  backup folder belongs to the job, as backups and checks already did.
  When a job's `dest` pointed at another job's backup, they read that
  backup, and `restore` could copy its files back to the Mac. They now
  stop with "… is not this job's backup". (reported by @lgibelli, #3)
- `status --json`, `history --json` and `versions --json` stay valid
  JSON when a number in the run history or in a check's result is
  damaged: that field becomes 0 (a damaged history line is left out).
  Before, one bad value made the menu-bar app show "Unexpected output"
  for every job. A photo import that ends while `status` reads it no
  longer has an empty `lock_since`. (reported by @lgibelli, #1)
- `diskdiary install`, which the app runs after every settings change,
  waits for launchd to remove the old agent before loading the new one.
  It could fail with "launchctl could not load" and leave the agent
  unloaded. (reported by @lgibelli, #2)
- Stopping a photo import is logged as a stopped import, not as an
  interrupted backup with "partial copy kept for resume".
  (reported by @lgibelli, #5)
- The command words ages like the app: "just now" and "1 day ago" instead
  of "0 min ago" and "1 days ago". (reported by @lgibelli, #4)
- New iPhone backup: a name already used by a photo import is caught in
  the sheet, not only when the config is saved. (reported by @lgibelli, #6)
- The developer self-test refuses to start unless its config, agents
  folder and launchctl stand-in are in the temporary folder, so it can
  never run on your own config and agents. (reported by @lgibelli, #7)

## 1.3.3 - 2026-12-01

- Job settings → Advanced: **Use current** saved the wrong volume UUID for
  a folder on the startup disk (the one of the macOS system volume, not of
  the Data volume that holds your files), so the job could not back up:
  "source volume UUID does not match source_uuid". If you have such a job,
  press **Use current** again and save. Disks under `/Volumes` were not
  affected.

## 1.3.2 - 2026-12-01

- Settings → About: the button that copies the version for a bug report
  is next to the version itself. Before, it was a row of its own named
  "Version info" that showed only a **Copy** button, which read as if the
  version were missing.

## 1.3.1 - 2026-12-01

- DiskDiary is described by what it does: versioned backups of folders,
  disks and iPhones, as dated folders you can open in Finder. The About
  tab, `diskdiary help`, the README and the Homebrew formula no longer
  call it "Time Machine-style": it backs up any folder, not only whole
  disks, and the iPhone too.

## 1.3.0 - 2026-12-01

- A running backup shows what it is doing, also when it started
  automatically: files checked of about how many, new data copied, speed
  and the folder it is in. Before, an automatic backup showed only
  "Started automatically" and a bar without an end, so a backup going
  through hundreds of thousands of unchanged files (each becomes a hard
  link, many minutes on a hard disk) looked stuck.
- The same for **Back Up Now**, which also shows the progress of the look
  ahead at what changed; the percentage counts files checked, so it moves
  when there is little to copy. Deleting old snapshots is shown too.
- `diskdiary status` and `status --json` (`progress`) report it, and
  `run --progress` prints `diskdiary-progress:` lines.

## 1.2.3 - 2026-11-27

- Menu: **Turn On** next to "Automatic backups off" turns them on.
  Before, it opened Settings on the Jobs tab, where there is no switch
  for automatic backups and **Save** stays greyed out; the switch was
  only in **Settings** → **General**.

## 1.2.2 - 2026-11-26

- After an update the app restarts the keepalive so that it runs the new
  code. It now looks a minute later whether it is running, and registers
  it again with launchd if it is not. Before, a restart that macOS
  refused went unnoticed and the disks were no longer kept awake.
- The app is built without debug symbols: a smaller download, and the
  programs no longer carry the paths of the Mac that built them.

## 1.2.1 - 2026-11-26

- Turning Spotlight off or on on the backup disk works on external disks
  that ignore ownership, which is how macOS mounts most of them. Before,
  the app and `diskdiary spotlight` ran `mdutil` as administrator, and
  there macOS can hide the disk from it: the change did nothing and the
  app said **Spotlight is still on**.
- The switch is tried without a password first, so macOS asks for an
  administrator password only when the disk needs one.
- `diskdiary spotlight on`/`off` read the state back and warn when macOS
  left it as it was. Before, they trusted `mdutil`'s exit status, which is
  0 even when it fails.
- When the change still doesn't take, the app's alert includes what macOS
  answered.

## 1.2.0 - 2026-11-26

- Settings → Jobs: each job shows whether Spotlight indexes its backup
  disk (**Spotlight on the backup disk**), with **Turn Off…** or
  **Turn On…**. Before, the app offered **Turn Off…** only while
  indexing was on, and had no way to turn it back on.
- After turning Spotlight off or on, the app reads the state back
  (no password needed) and says so if macOS left it as it was. Before, a
  change that didn't take went unnoticed.
- The `doctor` warning about Spotlight and the **Turn Off…** confirmation
  say where the switch is in the app.

## 1.1.2 - 2026-11-17

- iPhone backups: the Snapshots window and the docs now say that Finder's
  **Get Info** (and `du`) show each snapshot at the full size of the
  backup, since they can't see the data that snapshots and APFS clones
  share; the backup disk's free space shows the space really used.

## 1.1.1 - 2026-11-17

- iPhone backups in direct mode: when a run was stopped (or failed) while
  making the snapshot, the finished backup in the working copy is saved as
  a snapshot by the next run, without the iPhone and without waiting for
  `min_interval`: connecting the backup disk is enough. Before, the next
  run first backed up the iPhone again, so the iPhone had to be connected
  and unlocked. `status` and the menu show it as a backup to resume.

## 1.1.0 - 2026-11-17

- iPhone backups in direct mode: on an APFS backup disk each snapshot is
  now an APFS clone of the working copy, made in seconds and taking almost
  no space, instead of an rsync copy that read and wrote the whole backup
  (hours for a large iPhone on a hard disk) and doubled the space used.
  When idevicebackup2 later rewrites a file of the working copy, the
  snapshots keep the old data. The menu shows "Cloning the backup: N of
  TOTAL files". The snapshots and the working copy are now one physical
  copy of the data on the disk.
- On another kind of disk (Mac OS Extended, exFAT), or with the new job
  option `iphone_clone = no`, the snapshot is copied with rsync as before.
  The job's log says which one made each snapshot.
- `diskdiary changes` and **What Changes Most…**: `du` counts every clone
  in full, so for clone snapshots they show the total of new data measured
  when each snapshot was made (the files that changed), without the
  folders. The JSON has `"items": []` and a `"note"`.

## 1.0.0 - 2026-11-17

The first stable version: the same as 0.9.5. From here on the
configuration file, the commands and their `--json` output only change in
ways that keep working with what is there (new options, new fields); a
change that breaks them would mean 2.0.

## 0.9.5 - 2026-11-17

- iPhone backups: while rsync goes through the backup before copying, the
  menu says so, with a percentage: "Checking every file (checksum): 54,800
  of 109,730" (or "Listing the files" for the first snapshot), instead of
  "Comparing with the last snapshot" and a bar moving back and forth.

## 0.9.4 - 2026-11-16

- iPhone backups: the first snapshot is copied straight away, with a
  percentage. Before, rsync first read the whole backup to compare
  checksums with nothing (there is no earlier snapshot), with only a
  moving bar for as long as a full copy. Later snapshots still compare by
  checksum.
- An iPhone backup that fails because the iPhone is locked says so
  ("the iPhone was locked: unlock it, then back up again"), and one cut
  off by a lost connection ("Could not receive from mobilebackup2") counts
  as a disconnect.

## 0.9.3 - 2026-11-16

- iPhone backups: the progress bar follows the whole backup and only moves
  forward. idevicebackup2 also prints a bar for each batch of files it
  receives, which starts again at 0% every time, and the menu showed that
  one too, so the bar jumped back and forth (0%, 100%, 70%…).

## 0.9.2 - 2026-11-16

- A disk that is slow to answer no longer freezes the menu. `diskutil`
  and `mdutil` get 15 s (`DISKDIARY_DISKUTIL_TIMEOUT`); a disk that does
  not answer in time is "not responding" (reason `disk_not_responding`)
  and is treated as not connected, so nothing is backed up to it.
- The menu shows a backup or photo import as finished as soon as it ends,
  instead of "Importing…" with a moving bar until the next status arrives,
  and says "Waiting for a disk to answer" when the status is late. The app
  stops a status that takes more than 2 minutes and asks again.
- The keepalive restarts itself when diskdiary is updated (a new app or
  `brew upgrade`), and the app restarts once a keepalive started by an
  older version: before, the old one kept running for days.

## 0.9.1 - 2026-11-16

- Photo imports: a photo that is in the iPhone's library more than once
  (same name, date taken and size: Photos lists them in Utilities →
  Duplicates) is saved once, not as `IMG_1234 1.HEIC`, `IMG_1234 2.HEIC`…
  with the same contents. The summary counts them ("2 duplicates on the
  iPhone, saved once"). With `compare_contents = yes` they share the file
  only when their bytes are the same.

## 0.9.0 - 2026-11-16

- Settings has an **About** tab: version and build number, author,
  licence, links to the website, the changelog and the issue tracker, and
  **Copy**, which puts the versions of DiskDiary and macOS on the
  clipboard for a bug report. The version moved there from General.
- `gui/make-release.sh` also builds the source tarball for Homebrew
  (`diskdiary-VERSION-source.tar.gz`) and writes its url and checksum into
  `packaging/homebrew/diskdiary.rb`.

## 0.8.0 - 2026-11-16

- The zsh script `bin/diskdiary` is gone: `diskdiary` is now a Swift
  program, built from `gui/` (`swift build --product diskdiary-cli`, or
  `gui/build-app.sh`, which puts it inside the app). Behaviour, output,
  JSON and the files on disk are the same as before.
- The command line tool now needs macOS 26, like the app, and the Command
  Line Tools (or Xcode) to build it. The Homebrew formula builds it with
  `swift build`.
- Without the app, the launchd agents run the `diskdiary` program directly;
  give Full Disk Access to it instead of `/bin/zsh`. `diskdiary install`
  rewrites agents that still run the zsh script, and `doctor` points them
  out. `DISKDIARY_ZSH_AGENTS` is no longer read.
- The tests (`tests/run-tests.zsh`) build the program from the checkout
  when `DD` is not set.

## 0.7.7 - 2026-11-16

- The Swift program now runs photo imports (`run` and `auto` for
  `[photos NAME]` sections), `restore` and `adopt`. Every command now runs
  in Swift; the zsh script is no longer used.
- Fixed: `restore` could write into the backup folder when the path to it
  went through a symbolic link (for example `/var` on the startup disk).
- `restore` with an empty job name now says the job is unknown.

## 0.7.6 - 2026-11-16

- The Swift program now backs up iPhones (through Finder or directly with
  libimobiledevice), including the encryption check, `delete_source` and
  the notifications, and runs `iphone-devices` and `iphone-restore`.
  `run` and `auto` now go to the zsh script only for photo library jobs.

## 0.7.5 - 2026-11-16

- The Swift program now runs `verify` and `auto`, including the monthly
  sample check after the automatic backups. `auto` still goes to the zsh
  script while a job backs up an iPhone or a photo library.
- Fixed: when `auto` checked two jobs in one go, the second job's result
  also counted the files of the first.

## 0.7.4 - 2026-11-16

- The Swift program now runs `install`, `uninstall` and `keepalive`. New
  launchd agents start the program directly (or `DiskDiary --cli` inside
  the app) instead of `/bin/zsh` and the script. `doctor` reports an agent
  that still runs the old zsh script, and `diskdiary install` (which the
  app runs after every saved change) rewrites it.
- `install` and `uninstall` now use `DISKDIARY_AGENTS_DIR` when it is set,
  as `doctor` already did, so the tests can check them without touching
  the real launchd agents.

## 0.7.3 - 2026-11-16

- The Swift program now runs `diskdiary run` for folder and disk backups,
  with `--progress`, `-v`, `--accept-shrink` and `--eject`: the same rsync
  options, snapshots, retention, logs, history and notifications as
  before. Backups of an iPhone or a photo library, and the automatic
  backups started by launchd, still go through the zsh script for now.
- Fixed: closing the terminal (SIGHUP) during `diskdiary run` released the
  lock but left rsync copying. rsync is now stopped and the backup is
  recorded as stopped, as with Ctrl-C.

## 0.7.2 - 2026-11-16

- The Swift program now also runs `prune`, `stop` and `unlock`, with the
  same locks, retention policy and messages as before.

## 0.7.1 - 2026-11-16

- The Swift program now also runs the commands that only read or set up:
  `status`, `list`, `init`, `pause`, `resume`, `spotlight`, `doctor`,
  `history`, `changes`, `diff` and `versions`. Their output, exit codes and
  JSON stay the same.
- Fixed: `status` with more than one job printed stray `lpid=''` and
  `lsince=''` lines (and similar ones in the keepalive and when ejecting
  several disks).

## 0.7.0 - 2026-11-16

- The `diskdiary` command starts moving from a zsh script to a Swift
  program, one group of commands per version, with the same output, exit
  codes, JSON and files on disk. In this version the program runs `check`,
  `help` and `version` itself and hands every other command to the zsh
  script, which DiskDiary.app now carries as `diskdiary-legacy` next to
  the program. Nothing changes in how backups run.
- The app starts the bundled command directly instead of through
  `/bin/zsh`. A custom command that is a script still runs through zsh.
- `tests/compare-engines.zsh` runs the same read-only commands with both
  engines and shows any difference; `tests/stage-engine.zsh` builds the
  program for `tests/run-tests.zsh` (`DD=... zsh tests/run-tests.zsh`).

## 0.6.1 - 2026-11-13

- Photo imports name files as Image Capture does: an item whose name is
  already taken by a different file gets ` 1`, ` 2`… (`IMG_0145 1.HEIC`)
  instead of ` (2)`. Each file is named on its own, also the photo and the
  video of a Live Photo, so a folder filled by Image Capture and then by
  DiskDiary follows one rule.
- Photos already in the folder are found under every numbered name
  (`IMG_0145 1.HEIC`, `IMG_0145 2.HEIC`…, and the ` (2)` names of earlier
  versions), past gaps in the numbers and in Live Photo pairs that Image
  Capture split across names. A first import into a folder filled by Image
  Capture no longer copies those photos again. Files already there are
  never renamed or moved.

## 0.6.0 - 2026-11-13

- Advanced mode: see what rsync is doing. Turn on **Keep rsync's output of
  each backup** in Settings → General (`[global] rsync_log = yes`) and
  each backup keeps rsync's own output in `LOG_DIR/rsync/JOB.log`: one
  `--itemize-changes` line per file copied, then rsync's statistics. The
  new **rsync Output** window (a terminal button next to **Stop**, or
  **rsync Output…** in the job's menu) shows its last 200 lines live, also
  for automatic backups, and the last backup's afterwards. rsync writes
  the file itself and the app reads only its end, so large backups are
  not slowed down. Each backup replaces the file and keeps only its last
  `rsync_log_mb` MB (default 20).
- `diskdiary run -v JOB` (`--verbose`) lists what rsync copies as it goes.

## 0.5.5 - 2026-11-13

- Photo imports into a folder that already holds the photos are much
  faster: a file with the item's name, its exact size and the date it was
  taken is taken as the copy without downloading the item (the quick
  check, as rsync does for backups). When any of the three differs, the
  item is downloaded and compared byte by byte, as before.
- New setting `compare_contents` (Settings → Jobs → the photo import →
  Compare their contents; off by default): always download and compare.
- Before deleting from the iPhone (`delete_from_device`) an item whose copy
  the quick check found, DiskDiary downloads it and compares it byte by
  byte. If they differ, the item is saved under a free name and deleted
  the next time.

## 0.5.4 - 2026-11-13

- Photo imports: while the iPhone's library is read, the progress line
  also shows how many items are listed so far, since the percentage can
  stay at 0 for a long time with a large library. If nothing moves for 3
  minutes the import stops with what it found, in the job log, instead of
  waiting forever.

## 0.5.3 - 2026-11-13

- Photo imports: opening the iPhone failed every time ("OpenError error 0"),
  because the search for devices was stopped before the iPhone was opened.
  It now keeps running until the import ends.
- The app no longer crashes after looking for iPhones in New Photo Import…
  (Look Again, or choosing an iPhone).
- A locked iPhone: the import waits up to 30 seconds for it to be unlocked,
  then says to unlock it and tap Trust, instead of failing. Other errors
  show their real message.

## 0.5.2 - 2026-11-13

- The name "DiskDiary" and the logo (app icon and menu-bar icons) are not
  covered by the GPL: see `TRADEMARKS.md`. A version you build and share
  yourself needs its own name and icon.
- Release zips no longer contain `._` files.
- App icon: the diary is centred, with the same margin on every side (it
  sat 16 px right of centre, and the ribbon almost touched the bottom edge).

## 0.5.1 - 2026-11-13

- License: DiskDiary is now released under the GNU General Public License,
  version 3 only (it was MIT). Pull requests are not accepted for now;
  please open an issue instead.
- iPhone backups in direct mode: idevicebackup2's own messages (such as
  "Backup Successful." or the error of a failed backup) are written to the
  job log again when it prints fewer than 20 lines.

## 0.5.0 - 2026-11-13

- Photo imports: a `[photos NAME]` section copies the new photos and
  videos of an iPhone connected by cable into one `folder`, like Image
  Capture but automatically. In the app: Settings → Jobs → **+** → **New
  Photo Import…**, with the iPhone to import from (or any iPhone). The
  import runs in the app with ImageCaptureCore (`DiskDiary --import-photos
  NAME`); `diskdiary run NAME`, the launchd agent, the history, the log,
  `status`, `doctor` and the notifications treat it like any other job,
  and the menu shows it with Import Now, progress and Stop.
  - Everything goes into the folder itself; `by_year = yes` makes one
    folder per year.
  - Original names are kept; a different item with a name already there
    gets ` (2)`, ` (3)`…, the two files of a Live Photo together. Nothing
    is overwritten. Files get the date taken as their dates.
  - `.diskdiary-photos.json` in the folder lists what was imported, so
    each item is copied once, even if its copy was moved or deleted.
  - `delete_from_device = yes` (off by default; the app asks twice and
    warns that with iCloud Photos this deletes from iCloud too) deletes
    from the iPhone only what an earlier import copied and that is still
    in the folder with the same size and SHA-256, read back from the disk.
  - The import points out JPEG-only imports (set the iPhone to Keep
    Originals) and iCloud Photos with Optimise iPhone Storage.
  - No iPhone connected: automatic imports do nothing, quietly. A locked
    iPhone is notified once. `min_interval` (default 60 minutes) counts
    from the last import that reached the iPhone.

## 0.4.0 - 2026-11-13

- iPhone backups: a job with `kind = iphone` and the iPhone's UDID in
  `device` backs up an iPhone or iPad, with dated snapshots, retention,
  history, verify, notifications and doctor like any other job. In the
  app: Settings → Jobs → **+** → **New iPhone Backup…**, which lists the
  iPhones to choose from. Two ways, `iphone_mode`:
  - `finder` (default): snapshots of the backups Finder makes on this Mac
    (`MobileSync/Backup/UDID`, which needs Full Disk Access). A snapshot
    is taken once Finder's backup is finished, unchanged for 5 minutes and
    not already in a snapshot; until then the job is `waiting`, quietly.
    With `delete_source = yes`, Finder's copy is deleted from the Mac after
    the snapshot, only once the snapshot has no warnings, holds the same
    files, its new files read back identical, and Finder is not writing.
  - `direct`: DiskDiary backs up the iPhone itself with libimobiledevice's
    `idevicebackup2` (`brew install libimobiledevice`) while it is
    connected by USB or Wi-Fi, at most once a day by default. It writes
    into a working copy on the backup disk (`.iphone-work`), never into a
    snapshot. An iPhone that is not paired gets "Unlock the iPhone and tap
    Trust"; a backup that is not encrypted is pointed out once.

  iPhone backups are copied by content (`rsync -rl --checksum`, without
  file dates), because Finder rewrites every file of a backup with new
  dates: unchanged files are still shared with the last snapshot.
- `diskdiary iphone-restore [--overwrite] JOB SNAPSHOT` copies a snapshot
  back to where Finder keeps iPhone backups, after checking the free space,
  and says how to restore the iPhone from Finder. It refuses when Finder
  already has a backup of that iPhone, unless `--overwrite`, which moves
  that one aside (never deletes it). In the app: **Prepare for Restore…**
  next to each snapshot of an iPhone job.
- `diskdiary iphone-devices [--json]` lists Finder's iPhone backups on this
  Mac and the iPhones connected now.
- `status --json` has a new job state, `waiting` (an iPhone job with
  nothing new to back up), and `kind` / `iphone` for each job.
- The app shows the steps of a long run (idevicebackup2's percentage, the
  comparison with the last snapshot, the checks before deleting Finder's
  copy) under the progress bar, which no longer sits at 0% while rsync is
  not copying yet.
- App: turning **Also copy disks mounted inside the source** on or off for
  an existing job is saved; before, Save kept the old setting.

## 0.3.0 - 2026-11-13

- Every job remembers how its last run ended (`ok`, `warnings`, `failed`,
  `stopped`, `skipped`), automatic runs included. `status` and
  `status --json` (`last_result`) show it, and the app's job row says
  "Last automatic backup failed 2 h ago: …" with a warning on the
  menu-bar icon. Before, a failed automatic backup was only visible in a
  notification and in the log. The runs are kept in `JOB.history` in the
  log folder.
- Shrink guard: a backup whose source lost more than half of its files
  since the last snapshot (a failing disk, another disk with the same name)
  is not saved as a snapshot; the copy is kept and the run fails with a
  notification. `diskdiary run --accept-shrink JOB` (in the app: **Save
  Anyway…**) saves it when the files were deleted on purpose. The share is
  set with `max_shrink` (default 50, 0 turns it off); a change of excludes
  or `rsync_options` skips the check once. The counts per snapshot are kept
  in `.diskdiary-counts` in the backup folder, and the history records the
  size of the new data of every backup.
- `diskdiary versions JOB PATH` lists the versions of a file or folder:
  only the snapshots where it changed (by inode, so unchanged hard links
  collapse into one entry), with size and date. `diskdiary restore JOB
  SNAPSHOT PATH [TO]` copies one back, next to the original under a new
  name or into TO, and never over an existing file unless `--overwrite`.
  In the app: **Versions of a File…**, with Show in Finder and Restore.
- A setup problem that stops the launchd agents (a config that no longer
  loads, rsync 3 missing) now sends one notification, and the app's menu
  shows it ("Automatic backups can't run: …") until a run starts cleanly.
  `status` and `status --json` (`agents.error`) report it too. Before, the
  only trace was a line in `launchd-auto.log`.
- `diskdiary check` warns about `rsync_options` that work against
  snapshots: `--inplace`, `--append` (they change files shared with older
  snapshots), `--remove-source-files`, `--link-dest` and its relatives,
  `--backup`, `--dry-run`, `--size-only`, `--no-whole-file`, `-xx` and the
  `--delete-*` variants. Every run records them in the job log, `status
  --json` lists them (`option_warnings`), and the app shows them in the
  job's settings.
- `diskdiary doctor [--json]` checks the whole setup and explains each
  problem with its fix: Full Disk Access, launchd agents that start a
  program that is gone or read another config, agents installed but not
  loaded, setup errors and pauses, stale locks, half-deleted snapshots, an
  interrupted backup waiting for over a week, Spotlight on a backup disk, a
  backup disk that will be full within 30 days (from the trend of its free
  space, now recorded after every backup), risky `rsync_options` and a
  failed last backup. In the app: Settings → General → **Check Setup…**,
  with a button for each fix the app can make.
- `diskdiary diff JOB [SNAPSHOT [SNAPSHOT]]` lists the files added,
  changed and deleted between two snapshots (by default, what the last
  backup did), with `--json` for scripts. In the app: **What Changed**
  next to each snapshot, with a filter and Show in Finder.
- `diskdiary pause [30m|2h|1d|tomorrow]` and `diskdiary resume` pause
  automatic backups without uninstalling the agents (no argument: until
  resumed). `status` shows the pause (`agents.paused_until` in JSON). In
  the app: **Pause** next to "Automatic backups on", then **Resume**.
- `diskdiary verify [--full|--sample N%] [--snapshot-only] JOB [SNAPSHOT]`
  reads the backup back and compares it with the source, to find copies
  damaged on the backup disk. Differences are sorted as changed (not a
  problem), corrupted and unreadable; the result is kept in
  `.diskdiary-verified` and shown in `status`. A stopped check resumes.
  Automatic backups check a 5% sample every `verify_every` days (default
  30). In the app: **Verify Whole Backup…** with progress, Stop and Resume,
  the last check in the job row, and **Last Check…** listing the damaged
  files.
- `diskdiary run --eject` ejects the backup disks when the backups worked,
  unless another job is still backing up to or from them or checking
  them. In the app: **Back Up Now and Eject** in the job's ⋯ menu.
- Space forecast: `status` says when the backup disk will be full at the
  current rate, if that is within 90 days, and `status --json` has
  `forecast_days`. The app's job row shows "Backup disk full in about 9
  weeks at the current rate" with a link to **What Changes Most**.
- `diskdiary history [--json] [-n COUNT] JOB` lists the last runs of a job
  with result, duration, snapshot, new data and the reason of a failure.
  In the app: **History** in the Snapshots window.
- A source that is a whole disk is backed up with `--one-file-system`, so a
  disk mounted inside it (or the backup disk itself) is no longer copied
  into the backup. `cross_mounts = yes` turns this off; folder sources and
  `/` are not affected. In the app: **Also copy disks mounted inside the
  source** in the job's advanced settings.
- A backup that runs out of space deletes the snapshots outside the
  retention policy (and with `min_free_gb` the oldest ones down to
  `keep_last`), then tries once more. Before, it failed again every 15
  minutes until you stepped in. When nothing can be deleted it fails with a
  hint (`disk_full` in the history; `doctor` points to the job settings).
  rsync's errors now also reach the job log in a terminal run.
- `diskdiary unlock JOB` removes a lock that no running backup or check
  holds, and refuses otherwise. `status` says since when a backup holds
  its lock (`lock_since` in `status --json`), or that a stale one is left;
  the app shows "Started automatically 12 min ago", and doctor's stale-lock
  finding has **Remove Lock**. A lock is now held only by a process that
  started before it was taken, so a PID reused after a reboot by another
  diskdiary no longer looks like a running backup.
- Notifications show DiskDiary's icon: when the command runs inside the
  app (the launchd agents, the app's own backups, the copy of `diskdiary`
  in the bundle) it posts them with `DiskDiary --notify TITLE BODY`, which
  asks for permission the first time. Without the app, or when DiskDiary
  may not post, it uses osascript as before. `notify = no` still turns
  them all off.
- The menu-bar icon is a small version of the app icon (the diary with the
  disk on its cover), drawn for light and dark menu bars. While a backup
  runs the disk becomes a circular arrow; when something needs attention,
  an exclamation mark.
- The release app is a universal build (Apple Silicon and Intel):
  `gui/make-release.sh` builds with `gui/build-app.sh --universal`, which
  checks that both architectures are in it. Command Line Tools are enough.

## 0.2.5 - 2026-11-13

- The app's progress bar counts files already in place. Before, a resumed
  backup (or one with mostly unchanged files) could show 8% when it was 80%
  done, because rsync's percentage only counts bytes copied in this run.
  `diskdiary run --progress` now makes a quick dry run first and prints
  `diskdiary-total: TOTAL TO_COPY` (bytes); the time left is worked out
  from what is really still to copy.

Fixes from a code review:

- A backup whose source disk disappears mid-run (rsync code 23) is no
  longer saved as a snapshot missing most of the disk: it fails and resumes
  next time.
- Locks left on the backup disk after a crash or reboot are recognised as
  stale even when their process ID now belongs to another program. `stop`
  never sends a signal to such a program.
- Saving settings in the app no longer restarts the launchd agents when
  nothing in them changed, so it no longer stops a running automatic backup.
- Numbers written with leading zeros (`min_interval = 060`) no longer make
  `status --json` invalid, which broke the app's status display.
- `rsync_options` keeps its quotes, so `'--exclude=My Folder'` is one
  option. A value wrapped whole in quotes (`"--a --b"`) is now one option
  too: remove those quotes.
- `min_free_gb` never deletes below `keep_last` snapshots and first removes
  folders left by an interrupted delete.
- A snapshot dated in the future (wrong clock) no longer stops automatic
  backups; a missing job folder on a connected backup disk is reported.
- A destination inside a source of `/` is refused as overlapping.
- Snapshots are named after the time the backup started, as documented.
- `adopt` no longer offers copies found inside snapshots or `latest`, and
  keeps a symlinked config and its permissions.
- The keepalive agent stays stopped when no keepalives are left, instead of
  restarting every 30 seconds.
- `keepalive` rejects unknown arguments, `--` ends the options, and `prune`
  exits non-zero when a job could not be pruned.
- `gui/build-app.sh` stops when the Swift build fails instead of packaging an
  old binary.
- App: Spotlight's Turn Off… and "Use current" UUID work for folders on a
  disk (diskutil was given the folder instead of the volume).
- App: jobs whose source is under `~` (for example adopted from another Mac)
  can be saved again.
- App: saving a job no longer drops excludes added meanwhile from What
  Changes Most.
- App: an error from the last backup also shows when the disk is no longer
  connected, and a newer snapshot clears it.
- App: only a copy in /Applications (or ~/Applications) points the agents at
  itself on launch, not a download opened in place.
- App: configs with CRLF line endings, symlinked configs, several disks
  mounted at once, fast progress output and a slow status check are
  handled.

Fixes from the logs of the first backups on a MacBook:

- The keepalive no longer fills the agent log with `operation not permitted`
  every few seconds when macOS blocks writing to the disk: it warns once
  (with a notification), says that Full Disk Access is missing, and warns
  again only after a write has worked.
- `.DocumentRevisions-V100-bad-N` folders (copies macOS makes of a damaged
  versions database) are skipped like `.DocumentRevisions-V100`, instead of
  ending every backup "with warnings".
- A stopped backup is logged as `stopped`, not as `FAILED: rsync exit code
  20`, and does not send a failure notification. It resumes next time as
  before.
- A job folder that macOS hides for lack of Full Disk Access is reported as
  missing access, not as "destination is not initialised".

## 0.2.4 - 2026-11-12

- Automatic backups and the keepalive turn on and off separately: in the
  app (General and Keepalives tabs) and with `diskdiary install|uninstall
  [auto|keepalive]`. Before, turning off automatic backups also stopped
  the keepalive.

## 0.2.3 - 2026-11-12

- Snapshots window: What Changes Most and Show All in Finder are buttons at
  the bottom (the toolbar hid them in a narrow window). The + and − under
  the job and keepalive lists look like buttons.

## 0.2.2 - 2026-11-12

- The menu shows every action as a button: Settings, Logs and Quit at the
  bottom, Back Up Now highlighted, and a ⋯ menu on each job for the actions
  that were only on right-click. Snapshots have a Show in Finder button.

## 0.2.1 - 2026-11-12

- Settings → General: automatic backups have one Turn On / Turn Off button
  instead of Remove and Reinstall. Saved changes to jobs and keepalives
  update the agents while they are on.

## 0.2.0 - 2026-11-12

- The app's progress bar counts files already in place (a resumed backup,
  unchanged files), not only the bytes copied in the current run.
- Logs rotate daily or at 1 MB and are kept for 14 days.
- Caches are skipped by default (`skip_caches`); optionally, items apps mark
  as not to be backed up are skipped too (`skip_backup_excluded`).
- `diskdiary changes` shows which folders take new space in every backup;
  the app can exclude them with one click.
- `diskdiary spotlight` shows or turns off Spotlight on the backup disks;
  the app offers to turn it off.
- With the app, automatic backups run through DiskDiary, so only the app
  needs Full Disk Access (no longer /bin/zsh). A blocked backup folder is
  reported as such instead of "not initialised".
- The app is called DiskDiary (the command stays `diskdiary`) and can stay
  in the Dock.
- A whole-disk destination follows the job name while a new job is set up.
- An automatic backup skipped again for the same reason is notified once,
  not every 15 minutes.

## 0.1.0 - 2026-11-12

First version.

- `diskdiary` command: versioned snapshots with `rsync --link-dest`,
  Time Machine-style retention, resumable backups, safety checks (marker
  file, internal-disk guard, empty-source guard, optional volume UUIDs).
- Automatic backups with launchd when disks are mounted, notifications.
- Keepalive agent for USB enclosures that spin disks down.
- Job settings stored on the backup disk; `diskdiary adopt` sets them up on
  a new Mac.
- `--json` output for `status`, `list` and `adopt`.
- Optional SwiftUI menu-bar app (macOS 26+), built and signed on the
  user's Mac by `install.sh` or the Homebrew formula (`diskdiary-app`),
  with a personal certificate so permissions survive updates.
