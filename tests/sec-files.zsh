# Sourced by tests/run-tests.zsh (uses its helpers and variables): a backup
# disk prepared by someone else. Links, crafted names, state files and dates
# on it never make the engine read, write or delete outside the job's backup
# folder, or silently stop backing up.

print "security: files on the backup disk"
[[ -d $DSTROOT ]] || hdiutil attach -quiet -nobrowse "$TMP/$DSTVOL.sparseimage"
write_conf
check "sec: the backup disk is connected again" eval 'dd_ --quiet run main && test -f "$DEST/.diskdiary"'

# 1. .inprogress swapped for a link while the disk is made room on: the
# second rsync run does not write through it. A wrapper plays both the full
# disk and the other user.
mkdir -p "$TMP/victim1"; print keep > "$TMP/victim1/keep.txt"
rm -f "$TMP/sec-rsync-n"
print -l '#!/bin/zsh' \
  '[[ $1 == --version ]] && exec /opt/homebrew/bin/rsync "$@"' \
  "if [[ ! -e ${(q)TMP}/sec-rsync-n ]]; then" \
  "  : > ${(q)TMP}/sec-rsync-n; rm -rf ${(q)DEST}/.inprogress; ln -s ${(q)TMP}/victim1 ${(q)DEST}/.inprogress" \
  '  print -u2 "rsync: write failed on x: No space left on device (28)"; exit 11' \
  'fi' \
  'exec /opt/homebrew/bin/rsync "$@"' > "$TMP/sec-rsync"
chmod +x "$TMP/sec-rsync"
sed -i '' "s|^\[global\]|[global]\\
rsync = $TMP/sec-rsync|" "$CONF"
mkdir -p "$DEST/.deleting-2020-01-01_000000"
print new1 > "$SRC/docs/sec1.txt"
out=$(dd_ --quiet run main 2>&1); rc=$?
check "sec: the retry after a full disk does not write through a planted .inprogress link" \
  eval '(( rc != 0 )) && [[ $(ls -A "$TMP/victim1") == keep.txt && ! -L $DEST/.inprogress && $out == *"replaced by a link"* ]]'
write_conf
check "sec: the next backup works again" eval 'dd_ --quiet run main && [[ -f $DEST/latest/docs/sec1.txt ]]'

# 2. A "do not back up" item whose path holds a line break never adds a
# rule to the exclude file. mdfind is faked.
mkdir -p "$TMP/fakemd" "$SRC/sec2"; print x > "$SRC/sec2/skip.txt"
print -l '#!/bin/zsh' "printf '%s\\0' ${(q)SRC}/sec2/skip.txt ${(q)SRC}/sec2/x\$'\\n'/docs" > "$TMP/fakemd/mdfind"
chmod +x "$TMP/fakemd/mdfind"
write_conf "skip_backup_excluded = yes"
out=$(PATH=$TMP/fakemd:$PATH dd_ --quiet run main 2>&1)
check "sec: a marked path with a line break adds no exclude rule" \
  eval '[[ -f $DEST/latest/docs/a.txt && ! -e $DEST/latest/sec2/skip.txt && $out == *"1 item(s) marked as not to be backed up have a line break"* ]]'
write_conf; rm -rf "$SRC/sec2"

# 3. A "snapshot" that is a link is never checked.
mkdir -p "$TMP/victim3"; print private > "$TMP/victim3/private.txt"
ln -s "$TMP/victim3" "$DEST/2001-01-01_000000"
out=$(dd_ verify --full main 2001-01-01_000000 2>&1)
check "sec: verify refuses a snapshot that is a link" \
  eval '[[ $out == *"no snapshot 2001-01-01_000000"* && ! -e $DEST/.diskdiary-verify ]] && ! grep -qs private.txt "$DEST/.diskdiary-verified"'
rm -f "$DEST/2001-01-01_000000"

# 4. A saved check state that names files outside the snapshot is thrown away.
L=$(readlink "$DEST/latest")
rm -rf "$DEST/.diskdiary-verify"; mkdir -p "$DEST/.diskdiary-verify/chunks"
print "$L full snapshot" > "$DEST/.diskdiary-verify/params"; print "1 0 0 0 0 0" > "$DEST/.diskdiary-verify/acc"
print "5 /nonexistent-sec-$$" > "$DEST/.diskdiary-verify/list"; cp "$DEST/.diskdiary-verify/list" "$DEST/.diskdiary-verify/chunks/000001"
print 1 > "$DEST/.diskdiary-verify/chunks/count"; : > "$DEST/.diskdiary-verify/problems"
out=$(dd_ verify --full --snapshot-only main 2>&1)
check "sec: a saved check state with an absolute path is not resumed" \
  eval '[[ $out != *resuming* && $out == *"no problems"* ]] && ! grep -q "nonexistent-sec" "$DEST/.diskdiary-verified"'
mkdir -p "$DEST/.diskdiary-verify/chunks"
print "$L full snapshot" > "$DEST/.diskdiary-verify/params"; print "1 0 0 0 0 0" > "$DEST/.diskdiary-verify/acc"
print "5 docs/../../../x" > "$DEST/.diskdiary-verify/list"; cp "$DEST/.diskdiary-verify/list" "$DEST/.diskdiary-verify/chunks/000001"
print 1 > "$DEST/.diskdiary-verify/chunks/count"; : > "$DEST/.diskdiary-verify/problems"
out=$(dd_ verify --full --snapshot-only main 2>&1)
check "sec: a saved check state with a .. part is not resumed" eval '[[ $out != *resuming* && $out == *"no problems"* ]]'

# 5. Direct iPhone backups: a link at .iphone-work or at its UDID folder is
# removed, never written through or saved as a snapshot.
SDEST=$DSTROOT/backups/secphone
print -l "[global]" "notify = no" "log_dir = $TMP/logs" "" "[job sph]" "kind = iphone" "iphone_mode = direct" \
  "device = $UDID" "dest = $SDEST" "allow_internal = yes" "iphone_clone = no" > "$TMP/sconf"
ds() { PATH=$ROOT/tests/fake-idevice:$PATH FAKE_USB=$UDID "$DD" --config "$TMP/sconf" "$@"; }
sn() { local -a s=( $SDEST/[0-9]*_[0-9]*(N/) ); print ${#s}; }
ds init sph >/dev/null
mkdir -p "$TMP/victim5"; ln -s "$TMP/victim5" "$SDEST/.iphone-work"
FAKE_RUN=1 ds --quiet run sph >/dev/null 2>&1
check "sec: a linked .iphone-work is removed, not written through" \
  eval '[[ -z $(ls -A "$TMP/victim5") && ! -L $SDEST/.iphone-work && -d $SDEST/.iphone-work/$UDID ]] && (( $(sn) == 1 ))'
cp -R "$SDEST/.iphone-work/$UDID" "$TMP/victim5b"
print -r -- '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>SnapshotState</key><string>finished</string><key>Date</key><date>2026-11-13T11:00:00Z</date></dict></plist>' > "$TMP/victim5b/Status.plist"
rm -rf "$SDEST/.iphone-work/$UDID"; ln -s "$TMP/victim5b" "$SDEST/.iphone-work/$UDID"
check "sec: a linked working copy is not a finished backup to save" \
  test "$(jget "$(ds status --json)" jobs.0.resume_pending)" = false
sleep 1
FAKE_RUN=2 ds --quiet run sph >/dev/null 2>&1
check "sec: a linked UDID folder is removed, not written through" \
  eval '[[ $(<$TMP/victim5b/Manifest.db) == "backup 1" && ! -L $SDEST/.iphone-work/$UDID && $(<$SDEST/latest/Manifest.db) == *"backup 2" ]] && (( $(sn) == 2 ))'
rm -rf "$SDEST"
# The same with APFS clones: a link at .inprogress when the run starts is
# removed, and the clone is not made through it.
sed '/^iphone_clone = no$/d' "$TMP/sconf" > "$TMP/sconf-clone"
ds init sph >/dev/null
mkdir -p "$TMP/victim5c"; print keep > "$TMP/victim5c/keep.txt"; ln -s "$TMP/victim5c" "$SDEST/.inprogress"
FAKE_RUN=1 PATH=$ROOT/tests/fake-idevice:$PATH FAKE_USB=$UDID "$DD" --config "$TMP/sconf-clone" --quiet run sph >/dev/null 2>&1
check "sec: a linked .inprogress is not cloned into" \
  eval '[[ $(ls -A "$TMP/victim5c") == keep.txt && $(<$TMP/victim5c/keep.txt) == keep && ! -L $SDEST/.inprogress && $(<$SDEST/latest/Manifest.db) == "backup 1" ]] && (( $(sn) == 1 )) && grep -q " (cloned)" "$TMP/logs/sph.log"'
rm -rf "$SDEST" "$TMP/victim5c"

# 6. Files the engine writes on the backup disk replace a link or a hard
# link found at their place; they never write through it.
print "victim" > "$TMP/victim6"
ln -s "$TMP/victim6" "$DEST/.diskdiary-job.conf.tmp"
ln -s "$TMP/victim6" "$DEST/.diskdiary-counts.tmp"
ln -sf "$TMP/victim6" "$DEST/.diskdiary-job.conf"
a6=$(<$DEST/latest/docs/a.txt)
ln -f "$DEST/latest/docs/a.txt" "$DEST/.diskdiary-verified.tmp"
dd_ --quiet run main
dd_ --quiet verify --sample 5% main >/dev/null 2>&1
check "sec: writes on the backup disk do not follow links" \
  eval '[[ $(<$TMP/victim6) == victim && -f $DEST/.diskdiary-job.conf && ! -L $DEST/.diskdiary-job.conf && ! -e $DEST/.diskdiary-job.conf.tmp && ! -e $DEST/.diskdiary-counts.tmp ]]'
check "sec: writes on the backup disk do not write into a hard-linked file" \
  eval '[[ $(<$DEST/$(snaps | grep -v "^2099" | tail -n 2 | head -n 1)/docs/a.txt) == $a6 && ! -e $DEST/.diskdiary-verified.tmp ]]'

# 7a. A lock without a pid dated in the future is stale.
mkdir -p "$DEST/.diskdiary.lock"; touch -t "$(date -v+1d +%Y%m%d%H%M.%S)" "$DEST/.diskdiary.lock"
sleep 1; print new7 > "$SRC/docs/sec7.txt"
check "sec: a lock dated in the future does not stop backups" \
  eval 'dd_ --quiet run main && [[ ! -e $DEST/.diskdiary.lock && -f $DEST/latest/docs/sec7.txt ]]'

# 7b. A pid file naming a diskdiary that is not a run of this job (here a
# keepalive) holds no lock, and stop leaves it alone.
mkdir -p "$TMP/fk"; print -l '#!/bin/zsh' 'while :; do sleep 1; done' > "$TMP/fk/diskdiary"; chmod +x "$TMP/fk/diskdiary"
"$TMP/fk/diskdiary" keepalive & kpid=$!
sleep 0.5; mkdir -p "$DEST/.diskdiary.lock"; print $kpid > "$DEST/.diskdiary.lock/pid"
check "sec: a keepalive named in the lock is not a running backup" test "$(jget "$(dd_ status --json)" jobs.0.running)" = false
dd_ stop main >/dev/null
check "sec: stop leaves the keepalive alone" kill -0 $kpid
check "sec: a backup takes over that lock" eval 'dd_ --quiet run main && test ! -e "$DEST/.diskdiary.lock"'
kill $kpid 2>/dev/null; wait $kpid 2>/dev/null
"$TMP/fk/diskdiary" run nosuchjob & kpid=$!
sleep 0.5; mkdir -p "$DEST/.diskdiary.lock"; print $kpid > "$DEST/.diskdiary.lock/pid"
check "sec: a run of another job named in the lock is not a running backup" test "$(jget "$(dd_ status --json)" jobs.0.running)" = false
kill $kpid 2>/dev/null; wait $kpid 2>/dev/null; rm -rf "$DEST/.diskdiary.lock"
"$TMP/fk/diskdiary" --config "$CONF" run --progress main & kpid=$!
sleep 0.5; mkdir -p "$DEST/.diskdiary.lock"; print $kpid > "$DEST/.diskdiary.lock/pid"
check "sec: a run of this job named in the lock holds it" test "$(jget "$(dd_ status --json)" jobs.0.running)" = true
kill $kpid 2>/dev/null; wait $kpid 2>/dev/null; rm -rf "$DEST/.diskdiary.lock"

# 8. Only a few minutes (and the repeated hour of a summer-time change) of
# future dates count as snapshots.
f2h=$(date -v+2H +%Y-%m-%d_%H%M%S) f10m=$(date -v+10M +%Y-%m-%d_%H%M%S)
mkdir -p "$DEST/$f2h" "$DEST/$f10m"
pr=$(dd_ prune -n main 2>&1)
check "sec: a folder dated two hours ahead is not a snapshot, ten minutes ahead is" \
  eval '[[ $pr == *"1 snapshot(s) dated in the future are left alone"* ]]'
rmdir "$DEST/$f2h" "$DEST/$f10m"
ln -sfn "$(snaps | grep -v '^2099' | tail -n 1)" "$DEST/latest"

# 9. Control characters in names reach the terminal as ?. (rsync already
# escapes the names diff shows; du's folder names and history are raw.)
mkdir -p "$SRC/sec9"$'\e'"[31m"; head -c 3000000 /dev/urandom > "$SRC/sec9"$'\e'"[31m/big"
sleep 1; dd_ --quiet run main
print -r -- "$(date +%s)"$'\tfailed\tmanual\t0\t\t\tx\tname\e[2J' >> "$TMP/logs/main.history"
out=$(dd_ diff main; dd_ changes -n 1 main; dd_ history -n 1 main)
check "sec: diff, changes and history print no control characters" \
  eval '[[ $out != *$'"'\e'"'* && $out == *"sec9?[31m"* && $out == *"name?[2J"* ]]'
# versions: a folder in a snapshot that is a link out of it is not read.
mkdir -p "$TMP/victim10"; print secret > "$TMP/victim10/s.txt"; ln -s "$TMP/victim10" "$SRC/sec10"
dd_ --quiet run main
check "sec: versions does not read through a linked folder in a snapshot" \
  eval '[[ -L $DEST/latest/sec10 && $(dd_ versions main sec10/s.txt) == *"is in none of"* ]]'
rm -f "$SRC/sec10"; rm -rf "$TMP/victim10"
rm -rf "$SRC/sec9" "$SRC/docs/sec1.txt" "$SRC/docs/sec7.txt"
rm -rf "$TMP/victim1" "$TMP/victim3" "$TMP/victim5" "$TMP/victim5b" "$TMP/fk" "$TMP/fakemd"
write_conf
