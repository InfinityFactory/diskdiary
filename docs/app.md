# The menu-bar app

`DiskDiary.app` is an optional menu-bar app for macOS 26 or later. It wraps
the `diskdiary` command: everything it does can also be done in Terminal,
and both use the same config file (`~/.config/diskdiary/config`).

## Installing

The app is built and signed **on your own Mac**, so macOS opens it without
warnings. It is signed with a personal certificate, "diskdiary local
signing 2", created in your login keychain on the first install. Its key
cannot be exported, never leaves your Mac and is not tied to any Apple
account. Because every
update is signed with the same certificate, permissions such as Full Disk
Access keep working after updates. Each install asks twice for your
login password to let `codesign` use the key: choose **Allow**, not
**Always Allow**, so no other program can sign with it without asking (one
that could would look like DiskDiary to macOS and get its permissions).

Versions before 1.3.6 used a certificate named "diskdiary local signing",
whose key other programs could use without asking. The first install of
1.3.6 or later makes the new one, so macOS asks for Full Disk Access once
more (remove the old DiskDiary entry in System Settings → Privacy &
Security → Full Disk Access and turn it on again), and the installer
prints the command that deletes the old certificate.

You need Apple's Command Line Tools (`xcode-select --install`; the
installer offers it). Pick one way:

**Homebrew** (also installs rsync 3):

```sh
brew install infinityfactory/tap/diskdiary
diskdiary-app
```

Run `diskdiary-app` again after `brew upgrade diskdiary`.

**Install script:**

```sh
curl -fsSL https://raw.githubusercontent.com/InfinityFactory/diskdiary/main/install.sh | zsh
```

Run it again to update. Options: `--ref TAG` for a given version,
`--dest DIR` for another folder, `--no-sign` to skip the personal
certificate. From a clone: `./install.sh --source .`

**Ready-made download:** download `diskdiary-VERSION.zip` from the
[Releases](../../releases) page, unzip it and move `DiskDiary.app` to
`/Applications`.

The app is not notarized by Apple, so the first time macOS refuses to open
it. Open **System Settings → Privacy & Security**, scroll down and click
**Open Anyway** next to the message about diskdiary. If that button does not
appear, run:

```sh
xattr -dr com.apple.quarantine /Applications/DiskDiary.app
```

The app also needs Homebrew's rsync (`brew install rsync`); the `openrsync`
that ships with macOS is not supported.

Move the app to `/Applications` **before** turning on automatic backups:
the launchd agents run the copy of `diskdiary` inside the app, so if you
move the app later, turn automatic backups off and on again.

## Updating

About once a day the app asks GitHub which version is the latest (nothing
about you or your backups is sent). When there is a newer one, the menu
shows **DiskDiary X is available** with an **Update…** button; Settings →
About has the same button, **Check Now**, and a switch to turn the check
off.

**Update…** opens Terminal with the commands that update DiskDiary, so you
see everything that runs:

- installed with Homebrew: `brew update`, `brew upgrade diskdiary`, then
  `diskdiary-app` to build the new app;
- otherwise: the install script above, into the folder the app is in.

While the new app is signed, macOS asks twice for your login password
(see above): this is expected, enter it and choose **Allow** both times.
The Terminal window says so just before.

DiskDiary quits while the new app is installed and opens again at the end.
The app never replaces itself in the background. An app from the
ready-made download is replaced by one built on your Mac, so macOS asks for
Full Disk Access once more.

## The menu

DiskDiary lives in the menu bar (top right of the screen). It appears in
the Dock only while one of its windows is open, unless you turn on **Show
in the Dock** in Settings → General. On the first launch, and whenever you
open the app again from Finder or the Dock, it shows its Settings window. On a MacBook with a notch, a crowded
menu bar can hide the icon behind the notch.

The menu-bar icon is the diary from the app icon: the disk on its cover
turns into a circular arrow while a backup runs, and into an exclamation
mark when something needs attention.

Click the menu-bar icon to see every job:

- the last snapshot and how long ago it was made;
- how the last run ended when it needs attention, also for automatic
  backups: "Last automatic backup failed 2 h ago: the source disappeared
  during the backup". The menu-bar icon shows an exclamation mark while a
  job's last run failed;
- whether the source and backup disks are connected. A disk that is
  connected but does not answer macOS's questions about it (`diskutil`)
  within 15 s shows **Disk not responding**: nothing is backed up to it
  until it answers again;
- a backup or import that ends shows as finished at once, even while the
  status of a slow disk is still on its way; if it takes long, the menu
  says "Waiting for a disk to answer" above the jobs;
- **Back Up Now** / **Stop**, with progress while a backup runs, also one
  that started automatically: files checked of about how many (as of the
  last snapshot), new data copied, speed and the current folder. Files
  that did not change are checked and linked to the last snapshot one by
  one: with hundreds of thousands of them on a hard disk this takes many
  minutes, with little or nothing to copy. A stopped
  backup is resumed next time: files already copied are not copied again
  (a direct iPhone backup stopped while making the snapshot is saved by the
  next run without the iPhone);
- **Snapshots**, to browse and restore;
- when the backup disk is filling up, when it will be full at the current
  rate ("Backup disk full in about 9 weeks at the current rate", in orange
  under 30 days), with **What Changes Most…** to find what to exclude;
- the last check of the backup ("Checked a 5% sample 3 days ago, no
  problems"), in orange with **Show…** when it found damaged or unreadable
  files;
- the **⋯** button next to each job (or a right-click on it): show source or
  backups in Finder, open the job's log, edit the job, **Back Up Now and
  Eject** for a disk you plug in only to back up (the disk is ejected when
  the backup worked and no other job is using it), **Verify Whole
  Backup…** (reads every file of the last snapshot and of the source and
  compares them; it takes about as long as the first backup, shows
  progress, and **Stop** keeps what was checked: the menu then offers
  **Resume Verifying Whole Backup**), and **Last Check…** with the files
  it found damaged, each with buttons that show the backup copy and the
  original in Finder;
- with **Keep rsync's output of each backup** turned on (Settings →
  General, `rsync_log = yes`), a terminal button (**>_**) next to **Stop**
  while a backup runs, and **rsync Output…** in the **⋯** menu. It opens
  the job's rsync Output window: the last 200 lines rsync wrote, one per
  file it copies (`>f+++++++++ Documents/new.txt`; deletions in orange,
  errors in red), followed live with **Follow** on, then rsync's
  statistics. It works for automatic backups too, and after a backup it
  keeps showing the last one. **Open Whole Log** opens the whole file
  (`rsync/JOB.log` in the log folder). The window reads only the end of
  the file once a second, so a backup of millions of files costs the app
  no more than a small one;
- when Spotlight is indexing a backup disk, a **Turn Off…** button: macOS
  asks for an administrator password only if the disk needs one. It can be turned back on in
  **Settings** → **Jobs**;
- below the jobs, whether automatic backups are on, with **Pause** (for 1
  hour, until tomorrow, or until you resume them) for a presentation, a
  video call or a slow network. While paused the line says until when,
  with **Resume**. **Back Up Now** still works during a pause. While they
  are off, **Turn On** turns them on (to turn them off: **Settings** →
  **General**).

At the bottom: Settings, Logs and Quit. When there is no config yet,
the menu offers to create one.

## Notifications

Backups started by the app or by its launchd agents send their
notifications through DiskDiary (`DiskDiary --notify TITLE BODY`), so they
show its icon. The first time the app opens, macOS asks whether DiskDiary
may send notifications. If they are not allowed (or turned off for
DiskDiary in System Settings → Notifications), the command falls back to
the generic notifications it uses without the app, so a failed backup is
never silent. To turn them all off, use **Notifications** in Settings →
General (`notify = no`).

## Snapshots

The snapshot list shows every snapshot of a job, newest first. Double-click
one, or click its **Show in Finder** button, to see it in Finder and copy files back.
**Show All in Finder** opens the job's backup folder.

**History** lists the last 20 runs of the job, manual and automatic, with
their result, duration, new data and the reason of any failure or skip
(`diskdiary history`): it shows patterns that the one status line hides.

**What Changed** next to a snapshot lists the files that backup added,
changed and deleted since the one before it (`diskdiary diff`), with a
filter and a button that shows each file in Finder (for a deleted file,
its last copy).

**Versions of a File…** (also in each job's **⋯** menu) asks for a file or
folder in the source, or inside a snapshot, and lists the snapshots where it
differs, with size and date. **Show in Finder** shows that copy; **Restore**
copies it next to the original under a new name, into a folder you choose,
or, after asking, over the original.

**What Changes Most** (at the bottom) measures the last five backups and
lists the folders that took their new space. **Exclude** next to a folder
adds it to the job's excludes, so the next backups leave it out; older
snapshots keep it.

## Settings

- **Jobs**: add, edit and remove jobs: source, destination, excludes,
  skipping caches and items apps mark as not to be backed up, retention, automatic backups, minimum interval, how often automatic
  backups check a 5% sample of the files, free-space limit.
  While the backup disk is connected, **Spotlight on the backup disk**
  shows whether Spotlight indexes it, with **Turn Off…** or **Turn On…**
  (macOS asks for an administrator password only if the disk needs one). After the change the app
  reads the state back and says so if macOS didn't apply it.
  A new destination is prepared from the menu with **Prepare backup
  folder…** (`diskdiary init`). **+** → **New iPhone Backup…** sets up
  an [iPhone backup](#iphone-backups), **+** → **New Photo Import…** a
  [photo import](#photo-imports).
- **Keepalives**: disks to keep spinning, how often to write to them, and
  a **Turn On** / **Turn Off** button for the keepalive, which works whether
  automatic backups are on or off.
- **General**: **Check Setup…** (`diskdiary doctor`) lists problems in
  the setup, each with a button that fixes it where the app can (back up,
  clean up half-deleted snapshots, reinstall an agent, resume, turn off
  Spotlight, open Full Disk Access); notifications, **Keep rsync's output
  of each backup** (advanced: see the rsync Output window above), automatic backups on or off (adds or
  removes the launchd agent that backs up), open at login, show in the Dock, which `diskdiary` command to
  use, and **Find on Connected Disks…** to set up backups that were made on
  another Mac.
- **About**: the version and build number, the author, the licence, links
  to the website, the changelog and the issue tracker. The button next to
  the version puts the versions of DiskDiary and macOS on the clipboard,
  for a bug report.

Changes to the config are checked by the app and then by `diskdiary check`
before they are saved. If a check fails nothing is written and the error is
shown. Comments in the
config file are kept, and the previous version is saved as `config.bak`.

## iPhone backups

Settings → Jobs → **+** → **New iPhone Backup…** asks:

- **How**: **Snapshots of Finder's backups** (you keep backing up the
  iPhone in Finder; DiskDiary keeps a snapshot of each backup on the
  backup disk) or **Directly, with libimobiledevice** (DiskDiary backs up
  the iPhone itself, about once a day, while it is connected and
  unlocked). See [iPhone backups](how-it-works.md#iphone-backups).
- **iPhone**: in Finder mode, the backups Finder has on this Mac, with
  their date; in direct mode, the iPhones connected now, by USB or Wi-Fi.
  When the list is empty the sheet says what to do: give DiskDiary Full
  Disk Access, back up once in Finder, install libimobiledevice
  (`brew install libimobiledevice`) or connect and unlock the iPhone.
  Click ↻ to look again.
- **Name** and **To**: the job's name and the backup folder, as for any job.
- **Delete Finder's copy from this Mac after each snapshot** (Finder mode):
  frees the space Finder's backup takes. With it on, the snapshot is the
  only copy; DiskDiary deletes Finder's copy only after checking the
  snapshot (see [Deleting Finder's copy](how-it-works.md#deleting-finders-copy-delete_source)).

Then prepare the backup folder from the menu as for other jobs. The job's
row names the iPhone ("Finder's backup of “Anna's iPhone”") and says when
it is waiting: "Waiting for Finder" after the last Finder backup was saved
(or deleted), "Finder is backing up" while Finder writes, "iPhone not
connected" in direct mode. Waiting is not a problem and sends no
notification. The row also says when the backup is not encrypted, and
when Finder's copy is deleted after each snapshot. While a backup runs,
the progress bar shows each step: idevicebackup2's percentage in direct
mode, then the comparison with the last snapshot (in direct mode on an
APFS disk, "Cloning the backup", which takes seconds: see
[Direct mode](how-it-works.md#direct-mode)), then the checks before
deleting Finder's copy. For iPhone snapshots made as clones,
**What Changes Most…** shows the total of new data only, without the
folders. Finder's **Get Info** shows each of those snapshots at the full
size of the backup, since it can't see what clones share: the space
really used is what the backup disk's free space says (see
[Direct mode](how-it-works.md#direct-mode)).

To put an iPhone back as it was, open **Snapshots** (or **Prepare for
Restore…** in the job's **⋯** menu) and click **Prepare for Restore…**
next to the snapshot you want. DiskDiary copies it to where Finder keeps
iPhone backups, with progress; if Finder already has a backup of that
iPhone it asks first and moves that one aside (nothing is deleted). Then
it tells you what to do in Finder: connect the iPhone, select it in the
sidebar, click **Restore Backup…** and choose the backup by its date.

## Photo imports

Settings → Jobs → **+** → **New Photo Import…** asks:

- **iPhone**: **Any iPhone connected by cable**, or one iPhone: those
  connected now and those this Mac knows from Finder backups and
  libimobiledevice. Click ↻ to look again.
- **Name**, **Into** (the folder; `~/Pictures/iPhone` to start with) and
  **A folder for each year**.
- **Delete from the iPhone what was imported before**: off by default.
  Turning it on asks twice: once about what it does, once to say that with
  iCloud Photos this also deletes from iCloud and every device. See
  [Deleting from the iPhone](how-it-works.md#deleting-from-the-iphone).

The import has its own row in the menu: where from, how many items were
imported into which folder, **Import Now** and **Show in Finder**. While
it runs the bar shows the step (reading the iPhone's library, then
"Importing 12 of 340"), with **Stop**; a stopped import goes on from
there the next time. Automatic imports run every 15 minutes while the
iPhone is connected and unlocked, at most once an hour by default; with no
iPhone connected nothing happens and nothing is notified. A locked iPhone
is notified once ("unlock the iPhone and tap Trust"). The row shows the
advice from the last import, such as setting the iPhone to Keep Originals.

Photo imports run in the app itself (`DiskDiary --import-photos NAME`),
so the app must be installed, also for imports started with `diskdiary
run` in Terminal.

## Backups from another Mac

When you connect a disk that holds DiskDiary backups not yet in your
config, the app asks whether to set them up on this Mac. This is the same
as `diskdiary adopt` (see the README). For each backup it shows the folder
it would back up and where to, and warns when that is your home folder,
the whole disk or folders macOS protects: the settings come from the disk,
so say yes only for a backup you made. If you answer no, the app does not ask again
for that backup; **Find on Connected Disks…** in Settings → General offers it
again.

## Building

Command Line Tools are enough, Xcode is not needed:

```sh
xcode-select --install   # if not installed yet
gui/build-app.sh
```

The result is `gui/build/DiskDiary.app`, ad-hoc signed, with its own copy
of the `diskdiary` command inside. The script also runs the core unit checks.
`gui/build-app.sh --universal` builds for Apple Silicon and Intel at once
(arm64 + x86_64, checked with `lipo`); `gui/make-release.sh` always does,
then zips the app as `gui/build/diskdiary-VERSION.zip` with its SHA-256
(which shows a download is complete, not who made it).

The menu-bar icons are SVGs in `gui/Support/MenuBar`; after changing
one, `gui/make-menubar-icon.sh` renders the PNGs (1x and 2x) that the build
copies into the app.

Without Xcode the build uses the macOS 26 SDK: the macOS 27 SDK needs a
SwiftUI compiler plugin that only ships with Xcode.

`gui/selftest.zsh` runs the app against throwaway disk images. It needs a
test build, `DD_TESTHOOKS=1 gui/build-app.sh`: the stand-ins the tests use
(fake iPhone, fake launchctl) are compiled only into such a build, which
says "test build" in its version and which `gui/make-release.sh` refuses
to package. It prepares
a folder, backs up, stops, resumes and edits the config, then quits.
`gui/selftest.zsh --keep` leaves every screen open for a look;
`gui/selftest.zsh --shots DIR` saves a PNG of every screen into DIR
instead, drawn off screen.
