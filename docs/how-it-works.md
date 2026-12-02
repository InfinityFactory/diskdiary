# How DiskDiary works

## Snapshots

Every backup creates a new folder named after the date and time it started,
for example `2026-11-12_101533`. Each folder shows the whole source disk as
it was at that moment, and the newest one is also reachable as `latest`.

```
/Volumes/BackupDisk/diskdiary/data/
├── .diskdiary              marker: this folder belongs to job "data"
├── .diskdiary-job.conf     the job's settings, for moving to a new Mac
├── 2026-11-10_184501/
├── 2026-11-12_101533/
└── latest -> 2026-11-12_101533
```

The first backup copies everything. Every later backup uses
`rsync --link-dest` against the previous snapshot:

- a file that did not change becomes a **hard link** to the copy already in
  the previous snapshot: it shows up in both folders but is stored once;
- a file that changed is copied again, so the new snapshot has the new
  version and the older snapshots keep the old one;
- a new file is copied into the new snapshot only;
- a file deleted from the source is simply not in the new snapshot. It
  stays in every older snapshot.

So each snapshot looks like a full copy, but only the changes use space.

## What happens when you change or delete files

| On the source disk | Newest snapshot | Older snapshots | Extra space |
|---|---|---|---|
| Nothing changed | file present | file present | none (hard link) |
| File changed | new version | old version kept | size of that file |
| File deleted | absent | still there | none |
| File added | present | absent | size of the new file |

A deleted or overwritten file can be recovered as long as at least one
snapshot from before the change still exists. Snapshots are only removed by
the retention rules below.

## Retention

After each backup DiskDiary prunes old snapshots, much like Time Machine.
A snapshot is kept if any rule keeps it:

| Setting | Default | Keeps |
|---|---|---|
| `keep_last` | 10 | the 10 most recent snapshots |
| `keep_hourly` | 24 | the newest snapshot of each of the last 24 hours that have one |
| `keep_daily` | 30 | the newest of each of the last 30 days that have one |
| `keep_weekly` | 12 | the newest of each of the last 12 weeks |
| `keep_monthly` | 24 | the newest of each of the last 24 months |
| `keep_yearly` | 10 | the newest of each of the last 10 years |

Periods without a snapshot are not counted, so a disk you connect once a
month still keeps 24 monthly snapshots. The latest snapshot is never
deleted. `0` turns a rule off (`keep_last` is at least 1).

To see what would be removed without deleting anything:

```sh
diskdiary prune -n      # or --dry-run
```

If `min_free_gb` is set, the oldest snapshots are also deleted before a
backup until that much space is free, never going below `keep_last` snapshots.

Once the last snapshot that contains a deleted file is pruned, that file is
gone for good.

## Interrupted backups

A backup in progress is written to `.inprogress/` inside the destination.
Only when rsync finishes is it renamed to its date and `latest` moved to it.
If the backup is stopped, the disk is unplugged or the Mac sleeps, the next
run continues in the same `.inprogress/` folder: files already copied are
not copied again.
A half-written or half-deleted snapshot is never treated as a valid one.

rsync exit codes 23 and 24 (some files could not be read, or vanished while
copying) still produce a snapshot, reported as "finished with warnings".

## A full backup disk

When rsync stops because the backup disk is full ("No space left on
device"), DiskDiary deletes the snapshots outside the retention policy and,
if `min_free_gb` is set, the oldest ones down to `keep_last`, then tries
once more; the partial copy is kept, so the second try resumes. If nothing
could be deleted, or the disk is still full, the run fails with code
`disk_full` and says what to change: set `min_free_gb`, keep fewer
snapshots, or exclude what changes most. `doctor` and the app point to the
job's settings.

## Safety checks

Before writing anything DiskDiary checks that:

- the destination folder contains the `.diskdiary` marker for this job,
  created by `diskdiary init`. When the backup disk is not connected, the
  path does not exist and nothing is written, so your internal disk never
  fills up by mistake;
- the destination is not on the internal disk, unless `allow_internal = yes`;
- the destination is APFS or Mac OS Extended (exFAT and FAT have no hard
  links);
- the source is not empty (an unmounted disk would otherwise look like
  "everything was deleted");
- source and destination do not overlap;
- the volume UUIDs match, if `source_uuid` / `dest_uuid` are set;
- no other backup of the same job is running (lock).

After the copy, before the snapshot is saved, DiskDiary compares the number
of files in the source with the previous snapshot. If more than
`max_shrink` percent of them are gone (default 50, for sources of at least
100 files), the copy is kept as a partial copy and the run fails: a source
that is mounted but nearly empty (a failing disk, another disk with the same
name and no UUID set) would otherwise become `latest` and the base of every
later backup. If you deleted those files on purpose, run
`diskdiary run --accept-shrink JOB` (in the app: **Save Anyway…** in the
job's row). A change to the excludes or `rsync_options` turns the check off
for that one backup, since it may drop files on purpose. The counts are kept
in `.diskdiary-counts` in the backup folder.

## Checking the backup

A backup copies a file only when its size or date changes, so a copy that
is damaged later on the backup disk (a bad sector, a failing cable) would
go unnoticed until the day you need it. `diskdiary verify JOB` reads the
files of the last snapshot back and compares their contents with the
source:

- by default a random 5% of the files (`--sample N%` for another share),
  `--full` for all of them;
- a file whose content differs although its size and date are the same as
  in the source is **corrupted**: the source is fine, the copy is not;
- a file that can't be read on either side is **unreadable**;
- a file whose size or date differs simply **changed** since the backup and
  is not a problem.

`--snapshot-only` reads the snapshot without the source (the source disk is
not needed); it finds unreadable files but not corrupted ones. It is
implied when you name an older snapshot.

The result is written to `.diskdiary-verified` in the backup folder and
shown by `status` and the app. A long check can be stopped (`diskdiary
stop`, or **Stop** in the app) and continues from where it left off the
next time the same check is run; its state is kept in `.diskdiary-verify`.
Automatic backups run the 5% check after a backup once every
`verify_every` days (default 30, `0` turns it off). `verify` exits with 1
when it finds a problem, and sends a notification.

To repair a corrupted copy, save the original again (or `touch` it) so the
next backup copies it afresh. Older snapshots that share the damaged copy
by hard link keep it.

## Automatic backups

`diskdiary install` creates two launchd agents in `~/Library/LaunchAgents`:

- `local.diskdiary.auto` runs `diskdiary auto` whenever a disk is mounted
  and every 15 minutes (after a 20-second pause, so a newly connected disk
  can settle). `auto` backs up each job with `auto = yes` whose
  disks are connected and whose last snapshot is older than `min_interval`
  minutes (default 60). If a job can't run (wrong disk, blocked
  access, ...), you get one notification; the next one only comes when
  the problem changes or after a backup has worked again.
- `local.diskdiary.keepalive` (only if the config has `[keepalive]`
  sections) keeps the configured disks from spinning down; see the README.

`diskdiary pause [DURATION]` stops automatic backups for a while without
removing the agents: `30m`, `2h`, `1d`, `tomorrow` (until midnight) or,
with no argument, until `diskdiary resume`. The end time is kept in
`.paused-until` in the log folder; `auto` does nothing while it is in the
future, and `status` shows it. Manual runs are not affected.

`diskdiary uninstall` removes both. `install auto`, `install keepalive`,
`uninstall auto` and `uninstall keepalive` act on one agent only, so the
keepalive can run while automatic backups are off. Snapshots and config
are not touched.

## Settings stored on the backup disk

`.diskdiary-job.conf`, next to the marker, holds the job's section of the
config and the keepalives for that disk. It is written by `init` and updated
after a backup when the settings changed. `diskdiary adopt` reads it on a
new Mac to set the job up again. Settings tied to one Mac (rsync path, log
folder) are not stored there, and paths inside your home folder are saved
as `~/...`.

A disk can come from someone else, so `adopt` takes from that file only the
job its marker names and its keepalives, never `[global]` settings, and it
leaves out `rsync_options` and `delete_source`, the settings that could
delete files on this Mac. Set them again in the config if you want them.

## What is copied

By default `rsync -rlt`: file contents, folders, symlinks and modification
times. Permissions, owners, extended attributes, ACLs and hard links inside
the source are not kept unless you add them with `rsync_options`, for
example `--perms --hard-links --xattrs`.

When the source is a whole disk (`/Volumes/Data`, not a folder on it, and
not the startup disk `/`), DiskDiary adds `--one-file-system`: a disk
mounted inside it, or with some layouts the backup disk itself, is not
copied into the backup; only its empty mount-point folder is. Set
`cross_mounts = yes` to follow such mounts on purpose. A folder source and
`/` are never limited (the startup disk reaches your data through firmlinks
to another volume). An `-x` already in `rsync_options` is not added twice.

Some rsync options work against snapshots, and `diskdiary check`, the job
log, `status --json` (`option_warnings`) and the app's job settings warn
about them: `--inplace`, `--append` and `--append-verify` change files where
they are, so a file shared with older snapshots changes there too;
`--remove-source-files` deletes the source; `--link-dest`, `--compare-dest`
and `--copy-dest` break the sharing of unchanged files; `--backup` adds
extra copies inside the snapshots; `--dry-run` would save an empty snapshot;
`--size-only` misses changes that keep the size; `--no-whole-file` is
slower on local disks; `-xx` leaves out folders where disks are mounted; the
`--delete-*` variants are not needed.

The default excludes skip macOS housekeeping folders such as
`.Spotlight-V100`, `.fseventsd`, `.Trashes`, `.TemporaryItems`,
`.DocumentRevisions-V100` (and its `-bad-N` copies) and the keepalive file. Add your own with `exclude = PATTERN` (repeatable).

`skip_caches` (on by default) also skips caches that apps rebuild by
themselves, at any depth: `Library/Caches/`, `.Trash/`, `.cache/`,
`.npm/_cacache/`, Xcode `DerivedData` and simulator caches, and `*.tmp`.

With `skip_backup_excluded = yes`, the items that apps mark as "do not
back up" (the flag Time Machine honours) are skipped too. DiskDiary asks
Spotlight for them before each backup, so this only works on a source that
Spotlight indexes.

## Finding what to exclude

`diskdiary status` warns when the backup disk will be full within 90 days
at the current rate ("the backup disk will be full in about 9 weeks"), and
`status --json` has `forecast_days` for every job. The rate is the trend of
the free space on the backup disk over the last ten backups (at least
three, over at least a day), recorded in `.diskdiary-counts`, so deleted
snapshots and other files on the disk count too.

`diskdiary changes JOB` measures the last five backups and lists the
folders that took their new space. It uses `du`, which counts a file with
several hard links only once, so each snapshot only adds what it really
stored. A cache or a virtual machine image that changes every time shows
up at the top; add it to `exclude` if you don't need its history.
`du` can't see what APFS clones share, so for iPhone snapshots made as
clones (direct mode) `changes` gives the total measured when each snapshot
was made, the size of the files that changed, without the folders.

## Spotlight on the backup disk

Spotlight indexes every new file on the backup disk, which slows backups
down and fills search results with old copies. `diskdiary spotlight off`
turns indexing off on the backup disks (it asks for an administrator
password only when macOS needs one: on most external disks it doesn't);
`diskdiary spotlight on` turns it back on, and
`diskdiary spotlight` shows the current state. In the app the same switch
is in **Settings** → **Jobs** → *job* → **Spotlight on the backup disk**.

## iPhone backups

An iPhone job (`kind = iphone`) backs up one iPhone or iPad, named by its
UDID in `device`. It works in one of two ways, `iphone_mode`:

- **`finder`** (the default): you back up the iPhone with Finder, to this
  Mac, as usual. Finder keeps one backup per device in
  `~/Library/Application Support/MobileSync/Backup/UDID` and replaces it
  every time. DiskDiary turns each of those backups into a snapshot on the
  backup disk, so you get the history Finder doesn't keep. Reading that
  folder needs Full Disk Access (for DiskDiary, or for the terminal).
- **`direct`**: DiskDiary backs up the iPhone itself with
  `idevicebackup2` from libimobiledevice (`brew install libimobiledevice`)
  while it is connected by cable, or on the same Wi-Fi once it was set up
  for Wi-Fi syncing in Finder. Finder is not involved. The first time,
  unlock the iPhone and tap **Trust**. It backs up at most once a day
  (`min_interval = 1440`).

The snapshots are the same as for any other job: dated folders with
`latest`, the same retention, locks, history, notifications, `verify`
and `doctor`. `diskdiary iphone-devices` lists Finder's backups on this
Mac and the iPhones connected now, with their UDIDs; in the app,
Settings → Jobs → **+** → **New iPhone Backup…** does it for you.

### When a Finder backup becomes a snapshot

A snapshot is only taken from a finished, quiet backup:

- Finder's `Status.plist` says the backup is finished (`SnapshotState`
  is `finished`). While Finder is backing up, the job waits ("Finder is
  backing up the iPhone");
- nothing in the folder was written or changed in the last 5 minutes;
- it is a backup the snapshots don't have yet: its `Status.plist` is not
  the same as the one in any snapshot. Otherwise the run says "nothing
  new" and does nothing.

While there is no new backup the job is **waiting**: `status` says so,
automatic runs skip it without a notification, and the app shows "Waiting
for Finder". That is normal, not a problem.

### Copying by content

Finder rewrites every file of the backup each time, with new dates, even
those whose content did not change. With the usual `rsync -t` such files
would never be linked to the last snapshot, and every snapshot would take
the full size of the backup. So iPhone jobs are copied with `--checksum`
and without file dates (`rsync -rl --checksum`): a file whose content is
the same as in the last snapshot becomes a hard link, whatever its date.
The files in an iPhone snapshot carry the date of the backup that first
stored them, not Finder's. Comparing by content reads the whole backup
each time: about 10 to 35 minutes for 50 to 256 GB, shown as a progress
bar in the app.

### Deleting Finder's copy (`delete_source`)

Finder's backups take a lot of space on the Mac. With
`delete_source = yes` (Finder mode only; in the app a switch with a
warning), DiskDiary deletes Finder's backup of that iPhone from the Mac
after it is safely in a snapshot. The snapshot on the backup disk is then
the only copy: if that disk fails, the backup is lost. Keep a second
backup disk if that matters to you.

It deletes only after all of these:

1. the snapshot was saved without warnings;
2. the snapshot has the same files, with the same sizes, as Finder's
   backup (an rsync dry run finds no difference);
3. every file this backup wrote anew (not shared with an older snapshot)
   is read back from the backup disk and compared with Finder's, byte by
   byte. The others were already compared by checksum during the copy;
4. just before deleting, Finder's backup is still finished, unchanged
   since the snapshot started, and its `Status.plist` is the one in the
   snapshot.

If one of them fails, Finder's copy stays, the run ends with warnings
("Finder's copy was kept on this Mac: …") and the next backup tries again.
Only the device's folder `Backup/UDID` is deleted, never `Backup` itself.
The deletion is written to the job's log and history and notified.

Afterwards Finder's backup is missing, and that is the normal state until
Finder backs up the iPhone again: the job is waiting, with no "source not
connected" notification, and the shrink guard is not involved. A backup
put back with `iphone-restore` is never deleted again, since a snapshot
already has it.

### Direct mode

`idevicebackup2` keeps its own copy of the backup and updates it in
place, which would change files shared with older snapshots. So it never
writes into a snapshot: it backs up into a working copy on the backup
disk, `DEST/.iphone-work/UDID`, and the snapshot is made from that copy.
The working copy stays: it makes the next backup faster, since only what
changed on the iPhone is transferred.

How the snapshot is made depends on the backup disk:

- **APFS** (the usual format of a Mac disk): the snapshot is an **APFS
  clone** of the working copy. A clone shares the data of the working copy
  instead of copying it, so it takes seconds, not hours, and almost no
  space; when `idevicebackup2` later rewrites a file of the working copy,
  APFS keeps the old data for the snapshot, which never changes. The
  menu shows "Cloning the backup: 54,800 of 109,730 files, 50%".
  The trade-off: the snapshots and the working copy are one physical copy
  of the data on the disk, not two. That is how every snapshot already
  shares the files that did not change; a damaged block of the disk
  damages every snapshot that holds it, so the backup disk is still one
  copy of your iPhone, as with any other job.
  **Sizes:** Finder's **Get Info** and `du` don't see what clones share:
  they show each snapshot, and the working copy, at the full size of the
  iPhone's backup, so the folder seems to hold many times what the disk
  has. The space really used is what the backup disk's free space says:
  a new snapshot takes only the data that changed since the last one.
- **Other formats** (Mac OS Extended, exFAT…), or with `iphone_clone = no`
  in the job: the snapshot is copied from the working copy with
  `rsync --checksum --link-dest`, as above. The working copy then takes the
  size of one more backup on the backup disk.

The job's log says which one made each snapshot ("making the snapshot as
an APFS clone of the working copy", or "making the snapshot with rsync:"
and why). DiskDiary tries a real clone of a small file on the disk first,
since some APFS volumes (on a network share, for example) can't make
clones.

A run that is stopped (or fails) while making the snapshot leaves a
finished backup in the working copy that is not a snapshot yet. The next
run saves that one first, without the iPhone: it only needs the backup
disk, and does not wait for `min_interval`; the iPhone is backed up again
at the run after it. DiskDiary tells it apart by `Status.plist`, which
differs for every backup, and `diskdiary status` says "the working copy
holds a finished iPhone backup not saved yet".

- The iPhone must be connected (by USB, or by Wi-Fi with `idevice_id -n`).
  When it isn't, the job is waiting, quietly.
- If the iPhone was never paired with this Mac, DiskDiary asks it to pair:
  "Unlock the iPhone and tap Trust, then back up again".
- A disconnect during the backup ends the run as failed, with no
  snapshot; the working copy is kept and the next backup continues from
  it.
- DiskDiary never asks for or stores a backup password. If the backup is
  not encrypted, it says so once: passwords, Health and Wi-Fi settings are
  then left out of iPhone backups. Turn on encryption in Finder ("Encrypt
  local backup") to include them; libimobiledevice follows the iPhone's
  setting.

### Restoring an iPhone

iPhones are restored by Finder, from a backup in Finder's folder.
`diskdiary iphone-restore JOB SNAPSHOT` (in the app: **Prepare for
Restore…** next to each snapshot) copies a snapshot there, as a real copy
that shares nothing with the backup disk:

- if Finder already has a backup of that iPhone, it refuses, unless you
  confirm (in the app) or add `--overwrite`: the existing backup is then
  moved aside to `MobileSync/UDID (moved aside DATE)`, outside Finder's
  `Backup` folder, never deleted. Delete it yourself once the iPhone is
  restored;
- it first checks there is enough free space on the Mac;
- the copy goes to a temporary folder and is renamed into place only when
  complete, so Finder never sees half a backup.

Then connect the iPhone, select it in Finder's sidebar, click **Restore
Backup…** and choose the backup by its date. For an encrypted backup
Finder asks for the password set when encryption was turned on.

## Photo imports

A photo import (`[photos NAME]`) copies the photos and videos of an iPhone
connected by cable into one folder, as plain files, the way Image Capture
does, but automatically and remembering what it already copied:

```ini
[photos iphone-photos]
device = 00008110-001A2B3C4D5E6F70   # optional: any iPhone when empty
folder = /Volumes/Photos/iPhone
by_year = no
delete_from_device = no
compare_contents = no
```

The folder can be the source of a normal job, so photos deleted or
overwritten there by mistake come back from a snapshot.

The import is done by the app, with Apple's ImageCaptureCore framework
(the one Image Capture and Photos use): `diskdiary run NAME` and the
launchd agent start `DiskDiary --import-photos NAME`, show its progress
and record the result in the history, the log and the notifications like
any other run. ImageCaptureCore works only over USB, and only while the
iPhone is unlocked and trusts this Mac. When the iPhone is locked the
import waits ("unlock the iPhone and tap Trust", notified once); when no
iPhone is connected an automatic import does nothing and says nothing. An
automatic import runs at most every `min_interval` minutes (default 60)
after the last one that reached the iPhone.

- **One folder.** Everything goes into `folder` itself. `by_year = yes`
  makes one folder per year (`2025`, `2026`, …), by the date taken.
- **Names.** The name from the iPhone is kept (`IMG_1234.HEIC`). The
  iPhone starts again at `IMG_0001` after `IMG_9999`, and with iCloud
  Photos or several iPhones sharing a folder names repeat. A different item
  with a name already in the folder gets ` 1`, ` 2`… (`IMG_1234 1.HEIC`),
  as Image Capture names it. Nothing is overwritten. Each file is named on
  its own, also the photo and the video of a Live Photo: when only the
  photo's name is taken, the photo becomes `IMG_0001 1.HEIC` and the video
  stays `IMG_0001.MOV`, as with Image Capture.
- **Photos already in the folder.** DiskDiary looks for a copy under the
  item's name and its numbered names, all of them (`IMG_1234.HEIC`,
  `IMG_1234 1.HEIC`, `IMG_1234 2.HEIC`…), so a folder filled by Image
  Capture is recognised. A file there with the item's exact size and the
  date it was taken (as its creation or modification date, within 2
  seconds) is taken as the copy without downloading the item, as rsync's
  quick check does for backups. When none matches, the item is downloaded
  and compared byte by byte with each of them: identical, that file is
  taken as the copy; otherwise the item is saved under the first free name.
  `compare_contents = yes` always downloads and compares, for a folder
  where a different photo might have the same name, size and date. Files
  already there are never renamed or moved, and a file the list gives to
  one item is never taken as the copy of a different photo.
- **Duplicates on the iPhone.** The iPhone's library can hold the same
  photo more than once (Photos lists them in Utilities → Duplicates). Items
  with the same name, date taken and size are saved as one file, which the
  list gives to each of them; with `compare_contents = yes` only when their
  bytes are the same too. The summary says "2 duplicates on the iPhone,
  saved once". With `delete_from_device`, each of them is deleted once that
  file checks out.
- **Dates.** Each file gets the date it was taken as its creation and
  modification date, so Finder's Date Created sorts the folder in order.
- **What was imported.** `.diskdiary-photos.json` in the folder lists each
  item by its name on the iPhone, date taken and size, with where it was
  saved and a SHA-256 of the copy (none yet for a copy taken by the quick
  check). An item in the list is skipped even if
  its copy was renamed, moved or deleted, so photos you deleted on purpose
  don't come back. To import everything again, move that file away. If it
  can't be read the import stops rather than copying everything again. The
  list is saved every 25 items, so a stopped import goes on from there.
- **Copying.** Each item is downloaded into `.diskdiary-incoming` in the
  folder, its size checked, then moved to its name. A failed item is
  reported (the import ends with warnings) and tried again next time.

**Formats.** For the original HEIC, HEVC and ProRAW files, DiskDiary asks
the iPhone for originals, and the iPhone setting Settings → Photos →
Transfer to Mac or PC should be **Keep Originals**; with **Automatic** the
iPhone may convert to JPEG and H.264. When an import finds only JPEG files,
it says so.

**iCloud Photos.** With **Optimise iPhone Storage** the iPhone holds only
small versions of many items; like Image Capture, DiskDiary can copy only
what is on the iPhone. With iCloud Photos on, the import says that this
feature works best with **Download and Keep Originals**.

### Deleting from the iPhone

`delete_from_device = yes` (off by default) frees space on the iPhone.
After the import, DiskDiary deletes from the iPhone only items that:

- were copied by an **earlier** import (never the ones copied in the same
  run: they are deleted the next time, after you could look at them);
- are still in the folder with the same size and the same SHA-256 as when
  they were copied, read back from the disk now. A copy the quick check
  took (see above) has no SHA-256 yet: the item is downloaded again and
  compared byte by byte with it first. If they differ, the item is saved
  under a free name and deleted the next time;
- belong to a photo whose files are all in that state: a Live Photo is
  deleted only with its video, an edited photo only with its original.

Anything else stays on the iPhone, and the import says why. When the
import was stopped, nothing is deleted.

With iCloud Photos on, deleting an item on the iPhone deletes it from
iCloud Photos and from every device signed in to the same Apple Account.
The app says so and asks a second time before it turns this on; written
by hand in the config, the setting counts as confirmed. Deleted items may
go to the iPhone's Recently Deleted album or be gone at once (not checked
yet on a real iPhone): keep the folder backed up.

### Not included

Albums, favourites, people, captions and edit history live in the Photos
library, not in the files. Messages, apps and settings are only in a full
iPhone backup (see [iPhone backups](#iphone-backups)). The two work well
together.
