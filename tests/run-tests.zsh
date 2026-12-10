#!/bin/zsh
# End-to-end tests for diskdiary using two throwaway APFS disk images.
# Usage: tests/run-tests.zsh   (needs rsync 3: brew install rsync)

emulate -R zsh
setopt pipe_fail no_unset

readonly ROOT=${0:A:h:h}
# The program to test: DD, or the engine built from this checkout.
if [[ -z ${DD-} ]]; then
  out=$(zsh "$ROOT/tests/stage-engine.zsh" 2>&1) || { print -r -- "$out"; print "building the engine failed"; exit 1; }
  DD=${out##*$'\n'}
fi
readonly DD
readonly TMP=$(mktemp -d -t diskdiary-test)
readonly SRCVOL="DDTestSrc$$" DSTVOL="DDTestDst$$"
readonly SRC=/Volumes/$SRCVOL DSTROOT=/Volumes/$DSTVOL
# The user's own agents, if any: the tests must leave them as they are.
real_agents() { launchctl list 2>/dev/null | awk '$3 ~ /^local\.diskdiary\./ { print $3 }' | sort; }
readonly AGENTS_BEFORE=$(real_agents)
readonly DEST=$DSTROOT/backups/main
readonly CONF=$TMP/config
typeset -i PASS=0 FAIL=0

cleanup() {
  hdiutil detach -force "$SRC" >/dev/null 2>&1
  hdiutil detach -force "$DSTROOT" >/dev/null 2>&1
  hdiutil detach -force "${DSTROOT}R" >/dev/null 2>&1
  [[ -n ${HFSVOL-} ]] && hdiutil detach -force "/Volumes/$HFSVOL" >/dev/null 2>&1
  rm -rf -- "$TMP"
}
trap cleanup EXIT

ok()   { (( PASS++ )); print -r -- "  ok    $1"; }
bad()  { (( FAIL++ )); print -r -- "  FAIL  $1"; }
check() { local d=$1; shift; if "$@"; then ok "$d"; else bad "$d"; fi; }
dd_()  { "$DD" --config "$CONF" "$@"; }

mkimg() {
  hdiutil create -quiet -size 200m -fs APFS -volname "$1" -type SPARSE "$TMP/$1" || exit 1
  hdiutil attach -quiet -nobrowse "$TMP/$1.sparseimage" || exit 1
}

write_conf() { # extra job lines...
  cat > "$CONF" <<EOF
[global]
notify = no
log_dir = $TMP/logs

[job main]
source = $SRC
dest = $DEST
allow_internal = yes
exclude = *.tmp
min_interval = 60
EOF
  local l; for l in "$@"; do print -r -- "$l" >> "$CONF"; done
  cat >> "$CONF" <<EOF

[keepalive dst]
volume = $DSTROOT
interval = 60
EOF
}

inode() { stat -f %i -- "$1"; }
# jget JSON KEYPATH: one value from JSON (plutil keypath, e.g. jobs.0.state)
jget() { print -r -- "$1" | plutil -extract "$2" raw -o - - 2>/dev/null; }
snaps() { local -a s=( $DEST/[0-9]*_[0-9]*(N/:t) ); (( ${#s} )) && print -l -- $s; }
nsnaps() { local -a s=( $DEST/[0-9]*_[0-9]*(N/:t) ); print ${#s}; }

print "setting up disk images..."
mkimg $SRCVOL; mkimg $DSTVOL
write_conf

print "config and safety"
check "check passes" dd_ check >/dev/null
check "run refuses an uninitialised destination" \
  zsh -c '! "$@" run main 2>/dev/null' _ "$DD" --config "$CONF"
check "nothing written before init" test ! -e "$DEST"
st=$(dd_ status --json)
check "status --json is valid JSON" eval 'print -r -- "$st" | plutil -convert json -o /dev/null - '
check "status --json: uninitialised job" test "$(jget "$st" jobs.0.state)" = uninitialised
check "status --json: destination volume available" test "$(jget "$st" jobs.0.dest_available)" = true
cat > "$TMP/badconf" <<EOF
[job ghost]
source = $SRC
dest = /Volumes/DDNotMounted$$/backups
allow_internal = yes
EOF
check "init refuses a destination whose volume is not mounted" \
  eval '! "$DD" --config "$TMP/badconf" init ghost 2>/dev/null && test ! -e /Volumes/DDNotMounted$$'
check "init creates marker" eval 'dd_ init main >/dev/null && grep -qx "job=main" "$DEST/.diskdiary"'
check "empty source is refused" zsh -c '! "$@" run main 2>/dev/null' _ "$DD" --config "$CONF"

print "first backup"
mkdir -p "$SRC/photos" "$SRC/docs"
print one > "$SRC/docs/a.txt"
print bee > "$SRC/docs/b.txt"
print junk > "$SRC/docs/scratch.tmp"
head -c 5000000 /dev/urandom > "$SRC/photos/big.jpg"
check "run succeeds" eval 'dd_ --quiet run main'
S1=$(snaps | tail -n 1)
check "one snapshot" test "$(nsnaps)" = 1
check "latest symlink" test "$(readlink "$DEST/latest")" = "$S1"
check "files copied" cmp -s "$SRC/photos/big.jpg" "$DEST/$S1/photos/big.jpg"
check "exclude honoured" test ! -e "$DEST/$S1/docs/scratch.tmp"
check "no in-progress left" test ! -e "$DEST/.inprogress"

print "second backup (incremental)"
sleep 1
print changed > "$SRC/docs/a.txt"
rm "$SRC/docs/b.txt"
print new > "$SRC/docs/c.txt"
check "run succeeds" eval 'dd_ --quiet run main'
S2=$(snaps | tail -n 1)
check "two snapshots" test "$(nsnaps)" = 2
check "unchanged file is a hard link" test "$(inode "$DEST/$S1/photos/big.jpg")" = "$(inode "$DEST/$S2/photos/big.jpg")"
check "changed file is new" test "$(cat "$DEST/$S2/docs/a.txt")" = changed
check "old version kept" test "$(cat "$DEST/$S1/docs/a.txt")" = one
check "deleted file only in old snapshot" eval 'test -e "$DEST/$S1/docs/b.txt" && test ! -e "$DEST/$S2/docs/b.txt"'

print "diff"
df1=$(dd_ diff main)
check "diff of the last backup" eval '[[ ${${(f)df1}[1]} == "main: $S1 -> $S2: 1 added, 1 changed, 1 deleted (12 B of new data)" ]]'
check "diff lists added, changed and deleted files in order" eval '[[ ${(j:,:)${(f)df1}[2,-1]} == "+ docs/c.txt,~ docs/a.txt,- docs/b.txt" ]]'
dfj=$(dd_ diff --json main $S2)
check "diff --json is valid JSON" eval 'print -r -- "$dfj" | plutil -convert json -o /dev/null -'
check "diff --json: counts, items and sizes" eval '[[ $(jget "$dfj" from) == $S1 && $(jget "$dfj" added) == 1 && $(jget "$dfj" items.0.path) == docs/c.txt && $(jget "$dfj" items.0.size) == 4 && $(jget "$dfj" items.2.change) == deleted ]]'
check "diff of two snapshots in either order" eval '[[ $(dd_ diff main $S2 $S1) == $df1 && $(dd_ diff main $S1 latest) == $df1 ]]'
check "diff refuses the oldest snapshot alone" eval '! dd_ diff main $S1 2>/dev/null'
check "diff refuses an unknown snapshot" eval '[[ $(dd_ diff main 2001-01-01_000000 2>&1) == *"no snapshot 2001-01-01_000000"* ]]'
check "diff of identical snapshots is empty" eval '[[ $(dd_ diff main $S2 $S2) == "main: $S2 -> $S2: 0 added, 0 changed, 0 deleted (0 B of new data)" ]]'

print "history"
hs=$(dd_ history main)
check "history lists the runs, newest first" eval '[[ ${${(f)hs}[1]} == *"  ok       manual  "*"  $S2  "* && ${${(f)hs}[2]} == *"  $S1"* ]]'
hj=$(dd_ history --json -n 1 main)
check "history --json is valid JSON" eval 'print -r -- "$hj" | plutil -convert json -o /dev/null -'
check "history --json -n 1: the last run" eval '[[ $(jget "$hj" job) == main && $(jget "$hj" runs.0.snapshot) == $S2 && $(jget "$hj" runs.0.result) == ok && -z $(jget "$hj" runs.1.result) ]]'
check "history refuses an unknown job" eval '! dd_ history nojob 2>/dev/null'

print "versions and restore"
vj=$(dd_ versions --json main docs/a.txt)
check "versions --json is valid JSON" eval 'print -r -- "$vj" | plutil -convert json -o /dev/null -'
check "a changed file has two versions, newest first" eval '[[ $(jget "$vj" versions.0.snapshot) == $S2 && $(jget "$vj" versions.1.snapshot) == $S1 && -z $(jget "$vj" versions.2.snapshot) ]]'
vj=$(dd_ versions --json main "$SRC/photos/big.jpg")
check "an unchanged file is one version across snapshots" eval '[[ $(jget "$vj" versions.0.snapshot) == $S1 && $(jget "$vj" versions.0.last) == $S2 && $(jget "$vj" versions.0.size) == 5000000 && -z $(jget "$vj" versions.1.snapshot) ]]'
vj=$(dd_ versions --json main "$DEST/$S1/docs")
check "a folder: a version per change inside it, path taken from a snapshot" eval '[[ $(jget "$vj" kind) == folder && $(jget "$vj" versions.1.snapshot) == $S1 && $(jget "$vj" versions.0.snapshot) == $S2 ]]'
check "versions refuses a path outside the source" eval '! dd_ versions main /etc/hosts 2>/dev/null'
check "versions lists them for people" eval '[[ $(dd_ versions main docs/a.txt) == *"2 version(s) of docs/a.txt"* ]]'
# A dest whose marker names another job: nothing is read from it or restored.
cp "$DEST/.diskdiary" "$TMP/marker.bak"
sed -i '' 's/^job=main$/job=someone-else/' "$DEST/.diskdiary"
for c in "restore main latest docs/a.txt $TMP/r-other" "versions main docs/a.txt" "diff main" "changes main"; do
  check "${c%% *} refuses another job's backup" eval 'out=$(dd_ ${=c} 2>&1); (( $? != 0 )) && [[ $out == *"is not this job'"'"'s backup"* ]]'
done
check "nothing was restored from another job's backup" test ! -e "$TMP/r-other"
check "list skips another job's backup" eval '[[ $(dd_ list main) == *"is not this job'"'"'s backup"* && $(jget "$(dd_ list --json main)" jobs.0.available) == false ]]'
mv "$TMP/marker.bak" "$DEST/.diskdiary"
check "restore puts a copy next to the original" eval 'dd_ --quiet restore main $S1 docs/a.txt && [[ $(<"$SRC/docs/a (restored $S1).txt") == one && $(<"$SRC/docs/a.txt") == changed ]]'
check "a second restore gets another name" eval 'dd_ --quiet restore main $S1 docs/a.txt && test -e "$SRC/docs/a (restored $S1 2).txt"'
check "restore of a deleted file to another folder" eval 'mkdir -p "$TMP/out" && dd_ --quiet restore main $S1 "$SRC/docs/b.txt" "$TMP/out" && [[ $(<"$TMP/out/b.txt") == bee ]]'
check "restore of a folder" eval 'mkdir -p "$TMP/out2" && dd_ --quiet restore main latest docs "$TMP/out2" && test -e "$TMP/out2/docs/c.txt" -a ! -e "$TMP/out2/docs/b.txt"'
check "restore never replaces a file without --overwrite" eval '! dd_ --quiet restore main $S1 docs/a.txt "$SRC/docs/a.txt" 2>/dev/null && [[ $(<"$SRC/docs/a.txt") == changed ]]'
check "restore --overwrite replaces the original" eval 'dd_ --quiet restore --overwrite main $S1 docs/a.txt && [[ $(<"$SRC/docs/a.txt") == one ]]'
check "restore refuses to write into the backup folder" eval '! dd_ --quiet restore main $S1 docs/a.txt "$DEST/x.txt" 2>/dev/null && test ! -e "$DEST/x.txt"'
rm -f "$SRC/docs/a (restored"*; print changed > "$SRC/docs/a.txt"

print "last result"
st=$(dd_ status --json)
check "status --json: last result of the last backup" eval '[[ $(jget "$st" jobs.0.last_result.result) == ok && $(jget "$st" jobs.0.last_result.snapshot) == $S2 && $(jget "$st" jobs.0.last_result.mode) == manual ]]'
check "status shows the last run" eval '[[ $(dd_ status) == *"last run: ok "*"snapshot $S2"* ]]'

print "auto mode"
check "auto respects min_interval" eval 'dd_ auto; test "$(nsnaps)" = 2'

print "pause"
print paused > "$SRC/docs/p.txt"
check "pause for an hour" eval '[[ $(dd_ pause 1h) == *"paused until"* ]]'
st=$(dd_ status --json)
check "status --json: paused until a time" eval '[[ $(jget "$st" agents.paused_until) == <-> && $(jget "$st" agents.paused_until) -gt $(date +%s) ]]'
n_before=$(nsnaps)
check "a paused auto run backs up nothing" eval 'write_conf "min_interval = 0"; dd_ auto; test "$(nsnaps)" = $n_before'
check "manual backups still run while paused" eval 'sleep 1; dd_ --quiet run main && test "$(nsnaps)" = $(( n_before + 1 ))'
dd_ pause >/dev/null
check "pause without a time lasts until resumed" eval '[[ $(jget "$(dd_ status --json)" agents.paused_until) == 0 && $(dd_ status) == *"paused until resumed"* ]]'
check "pause refuses a bad duration" eval '! dd_ pause soon 2>/dev/null'
dd_ resume >/dev/null
check "resume ends the pause" eval '[[ $(dd_ status --json) == *"\"paused_until\":null"* ]]'
print -r -- $(( $(date +%s) - 5 )) > "$TMP/logs/.paused-until"
check "an expired pause is over" eval 'sleep 1; dd_ auto; test "$(nsnaps)" = $(( n_before + 2 )) && test ! -e "$TMP/logs/.paused-until"'
write_conf

print "resume after interruption"
mkdir -p "$DEST/.inprogress/docs"; print partial > "$DEST/.inprogress/docs/half.txt"
sleep 1
check "run succeeds" eval 'dd_ --quiet run main'
S3=$(snaps | tail -n 1)
check "stale partial file removed" test ! -e "$DEST/$S3/docs/half.txt"
check "in-progress finalised" test ! -e "$DEST/.inprogress"

print "retention"
for n in 2020-03-01_100000 2021-06-01_100000 2021-06-02_100000 2022-01-10_100000 2022-01-11_090000 2022-01-11_100000; do
  mkdir -p "$DEST/$n"; print x > "$DEST/$n/f"
done
write_conf "keep_last = 1" "keep_hourly = 0" "keep_daily = 2" "keep_weekly = 0" "keep_monthly = 3" "keep_yearly = 0"
# Newest first: S3 (latest), S2, S1 are today -> daily keeps S3 (today) and
# 2022-01-11_100000; monthly keeps S3 (this month), 2022-01-11_100000 and 2021-06-02.
n_before=$(nsnaps)
check "dry run deletes nothing" eval 'dd_ prune -n main >/dev/null; test "$(nsnaps)" = $n_before'
dd_ --quiet prune main
kept=( ${(f)"$(snaps)"} )
check "latest kept" eval '(( ${kept[(Ie)$S3]} ))'
check "daily rule kept 2022-01-11_100000" eval '(( ${kept[(Ie)2022-01-11_100000]} ))'
check "monthly rule kept 2021-06-02_100000" eval '(( ${kept[(Ie)2021-06-02_100000]} ))'
check "older same-day snapshot pruned" eval '(( ! ${kept[(Ie)2022-01-11_090000]} ))'
check "old years pruned" eval '(( ! ${kept[(Ie)2020-03-01_100000]} ))'
check "exactly 3 kept" test ${#kept} = 3
check "no .deleting leftovers" eval 'test -z "$(print -l $DEST/.deleting-*(N))"'

print "keepalive"
check "keepalive --once writes file" eval 'dd_ keepalive --once >/dev/null && test -s "$DSTROOT/.diskdiary-keepalive"'
cp -p -- "$DD" "$TMP/dd-copy"
"$TMP/dd-copy" --config "$CONF" keepalive >/dev/null 2>&1 & kpid=$!
sleep 1; touch -- "$TMP/dd-copy"
for i in {1..30}; do kill -0 $kpid 2>/dev/null || break; sleep 0.5; done
kill -0 $kpid 2>/dev/null && { kill $kpid; krc=running; } || { wait $kpid; krc=$?; }
check "keepalive exits to be restarted when diskdiary is updated" test "$krc" = 75

print "reporting"
check "list marks latest" eval '[[ $(dd_ list main) == *"$S3  <- latest"* ]]'
check "status reports ready job" eval '[[ $(dd_ status) == *"ready; 3 snapshot(s)"* ]]'
st=$(dd_ status --json)
check "status --json: ready with 3 snapshots" eval '[[ $(jget "$st" jobs.0.state) == ready && $(jget "$st" jobs.0.snapshots) == 3 ]]'
check "status --json: latest snapshot" test "$(jget "$st" jobs.0.latest)" = "$S3"
check "status --json: not running" test "$(jget "$st" jobs.0.running)" = false
check "status --json: keepalive mounted" test "$(jget "$st" keepalives.0.mounted)" = true
lj=$(dd_ list --json main)
check "list --json: snapshots and latest" eval '[[ $(jget "$lj" jobs.0.snapshots.2) == $S3 && $(jget "$lj" jobs.0.latest) == $S3 ]]'
check "status reports mounted keepalive" eval '[[ $(dd_ status) == *"keepalive dst: "*" mounted"* ]]'

print "progress, stop and resume"
print more > "$SRC/docs/d.txt"
out=$(dd_ run --progress main | tr '\r' '\n')
check "run --progress prints percentages when not on a terminal" eval '[[ $out == *[0-9]%* ]]'
check "run --progress prints the dry-run totals first" eval '[[ ${${(f)out}[(r)diskdiary-total: *]} == "diskdiary-total: "<->" "<-> ]]'
check "run --progress reports every file handled, changed or not" eval 'p=${${(M)${(f)out}:#diskdiary-progress: *}[-1]#diskdiary-progress: } && (( $(jget "$p" done) >= 5 )) && [[ $(jget "$p" phase) == "Looking for changes" ]]'
check "run --progress reports the dry run too" eval '[[ $out == *"diskdiary-progress: "*"Looking for what changed"*"diskdiary-total: "* ]]'
check "the statistics are in the job log, the files are not" eval 'grep -q "^Number of files: " "$TMP/logs/main.log" && ! grep -q "@dd" "$TMP/logs/main.log"'
n_before=$(nsnaps)
head -c 8000000 /dev/urandom > "$SRC/photos/slow.bin"
write_conf "rsync_options = --bwlimit=1000"
dd_ --quiet run main >/dev/null 2>&1 &
bgpid=$!
for i in {1..50}; do [[ $(jget "$(dd_ status --json)" jobs.0.running) == true ]] && break; sleep 0.2; done
st=$(dd_ status --json)
check "status --json: running backup detected" eval '[[ $(jget "$st" jobs.0.state) == running && $(jget "$st" jobs.0.pid) == <-> ]]'
for i in {1..50}; do st=$(dd_ status --json); [[ $(jget "$st" jobs.0.progress.copied 2>/dev/null) == [1-9]<-> ]] && break; sleep 0.2; done
check "status --json: progress of a backup nobody watches" eval '[[ $(jget "$st" jobs.0.progress.copied) == [1-9]<-> && $(jget "$st" jobs.0.progress.done) == [1-9]* && $(jget "$st" jobs.0.progress.total) == <1-> ]]'
check "status: the progress in words" eval '[[ $(dd_ status) == *" checked"*" copied"* ]]'
check "stop stops it" eval 'dd_ stop main >/dev/null; wait $bgpid; (( $? != 0 ))'
check "no rsync left behind" eval '! pgrep -f -- "--bwlimit=1000" >/dev/null'
check "no progress left behind" eval '[[ ! -e $TMP/logs/.progress-main && $(jget "$(dd_ status --json)" jobs.0.running) == false ]]'
check "stopped backup made no snapshot" test "$(nsnaps)" = "$n_before"
check "lock released and partial copy kept" eval 'test ! -e "$DEST/.diskdiary.lock" && test -d "$DEST/.inprogress"'
check "status --json: resume pending" test "$(jget "$(dd_ status --json)" jobs.0.resume_pending)" = true
write_conf
sleep 1
check "resumed backup completes" eval 'dd_ --quiet run main && test ! -e "$DEST/.inprogress" && cmp -s "$SRC/photos/slow.bin" "$DEST/latest/photos/slow.bin"'

print "portable settings and adopt"
SAVED=$DEST/.diskdiary-job.conf
check "job settings saved on the backup disk" eval 'grep -qx "\[job main\]" "$SAVED" && grep -qx "exclude = \*.tmp" "$SAVED" && grep -qx "\[keepalive dst\]" "$SAVED"'
check "saved settings have no global section" eval '! grep -q "^\[global\]" "$SAVED"'
NEWCONF=$TMP/newmac/config
# The other Mac has its own HOME: an adopted config has no log_dir, so the
# logs would otherwise go to the real ~/Library/Logs/diskdiary.
mkdir -p "$TMP/newmac/home"
dn() { HOME=$TMP/newmac/home "$DD" --config "$NEWCONF" "$@"; }
aj=$(dn adopt --json "$DSTROOT")
check "adopt --json finds the backup" eval '[[ $(jget "$aj" backups.0.job) == main && $(jget "$aj" backups.0.status) == new && $(jget "$aj" backups.0.source_available) == true ]]'
check "adopt --json and -n write nothing" eval 'dn adopt -n "$DSTROOT" >/dev/null; test ! -e "$NEWCONF"'
check "adopt creates the config" eval 'dn --quiet adopt "$DSTROOT" && test -f "$NEWCONF"'
check "adopted config passes check" eval 'dn check >/dev/null'
check "adopted job keeps its settings and keepalive" eval 'grep -qx "exclude = \*.tmp" "$NEWCONF" && grep -qx "dest = $DEST" "$NEWCONF" && grep -qx "\[keepalive dst\]" "$NEWCONF"'
check "adopt again changes nothing" eval 'before=$(<$NEWCONF); dn --quiet adopt "$DSTROOT"; [[ $(<$NEWCONF) == "$before" ]]'
check "adopt --json: already set up" test "$(jget "$(dn adopt --json "$DSTROOT")" backups.0.status)" = adopted
prev=$(readlink "$DEST/latest"); n_before=$(nsnaps)
print new > "$SRC/docs/e.txt"
sleep 1
check "backup continues with the adopted config" eval 'dn --quiet run main && test "$(nsnaps)" = $(( n_before + 1 ))'
check "no full copy: unchanged file is a hard link to the last snapshot" \
  test "$(inode "$DEST/$prev/photos/big.jpg")" = "$(inode "$DEST/latest/photos/big.jpg")"
print -r -- "[job main]
source = $SRC
dest = $TMP/elsewhere" > "$TMP/clash.conf"
check "adopt never overwrites a job with the same name" \
  eval 'out=$("$DD" --config "$TMP/clash.conf" adopt "$DSTROOT" 2>&1); [[ $out == *"not added"* ]] && ! grep -q "$DSTROOT" "$TMP/clash.conf"'
mkdir -p "$DSTROOT/other/ghost"
print "job=ghost" > "$DSTROOT/other/ghost/.diskdiary"
print -r -- "[job ghost]
source = /Volumes/DDNoSuchSource$$
dest = /Volumes/OldName/ghost" > "$DSTROOT/other/ghost/.diskdiary-job.conf"
check "adopt adds a job whose source is missing, with a warning" \
  eval 'out=$(dn adopt "$DSTROOT/other" 2>&1); [[ $out == *"not on this Mac"* ]] && grep -qx "\[job ghost\]" "$NEWCONF" && grep -qx "dest = $DSTROOT/other/ghost" "$NEWCONF"'
check "adopt keeps a .bak of the previous config" test -f "$NEWCONF.bak"
# A disk prepared by someone else: adopt takes only its job and keepalive.
mkdir -p "$DSTROOT/other/evil"
print "job=evil" > "$DSTROOT/other/evil/.diskdiary"
print -r -- "[global]
rsync = $TMP/not-rsync
[job evil]
source = $SRC
dest = /Volumes/Old/evil
rsync_options = --remove-source-files
exclude = *.tmp
[global]
notify = no" > "$DSTROOT/other/evil/.diskdiary-job.conf"
dn --quiet adopt "$DSTROOT/other" 2>/dev/null
check "adopt never takes [global] or risky settings from a disk" \
  eval 'grep -qx "\[job evil\]" "$NEWCONF" && grep -qx "exclude = \*.tmp" "$NEWCONF" && (( $(grep -c "^\[global\]" "$NEWCONF") <= 1 )) && ! grep -Eq "^(rsync =|rsync_options|notify)" "$NEWCONF" && grep -q "rsync_options. from the backup disk was left out" "$NEWCONF" && dn check >/dev/null'
rm -rf "$DSTROOT/other"
diskutil rename "$DSTROOT" "${DSTVOL}R" >/dev/null
rm -f "$NEWCONF"
check "adopt follows a renamed disk" \
  eval 'dn --quiet adopt "${DSTROOT}R" && grep -qx "dest = ${DSTROOT}R/backups/main" "$NEWCONF" && grep -qx "volume = ${DSTROOT}R" "$NEWCONF"'
diskutil rename "${DSTROOT}R" "$DSTVOL" >/dev/null

print "caches and changes"
mkdir -p "$SRC/Users/u/Library/Caches/app" "$SRC/proj/.cache"
print c > "$SRC/Users/u/Library/Caches/app/c"; print c > "$SRC/proj/.cache/c"
head -c 3000000 /dev/urandom > "$SRC/Users/u/new.bin"
sleep 1
check "run succeeds" eval 'dd_ --quiet run main'
L1=$(readlink "$DEST/latest")
check "caches skipped at any depth" eval 'test ! -e "$DEST/$L1/Users/u/Library/Caches" && test ! -e "$DEST/$L1/proj/.cache" && test -e "$DEST/$L1/Users/u/new.bin"'
check "changes --json is valid JSON" eval 'dd_ changes --json main | plutil -convert json -o /dev/null -'
check "changes points at the folder with new data" eval '[[ $(dd_ changes -n 1 main) == *"/Users/u"* ]]'
write_conf "skip_caches = no"
sleep 1
check "run succeeds" eval 'dd_ --quiet run main'
check "skip_caches = no keeps caches" test -e "$DEST/$(readlink "$DEST/latest")/Users/u/Library/Caches/app/c"
write_conf
check "spotlight status names the backup disk" eval '[[ $(dd_ spotlight status main) == *"$DSTROOT: Spotlight indexing"* ]]'

print "two folders on the startup disk"
mkdir -p "$TMP/same/src"; print hello > "$TMP/same/src/a.txt"
DATAUUID=$(diskutil info -plist "$(stat -f %Sd -- "$TMP")" | plutil -extract VolumeUUID raw -o - -)
cat > "$TMP/same/config" <<EOF
[global]
notify = no
log_dir = $TMP/same/logs

[job same]
source = $TMP/same/src
dest = $TMP/same/dst
source_uuid = $DATAUUID
dest_uuid = $DATAUUID
allow_internal = yes
EOF
same_() { "$DD" --config "$TMP/same/config" "$@"; }
check "init" eval 'same_ --quiet init same'
check "run succeeds" eval 'same_ --quiet run same'
S1=$(readlink "$TMP/same/dst/latest")
check "the file is in the snapshot" eval '[[ $(<"$TMP/same/dst/$S1/a.txt") == hello ]]'
sleep 1; print new > "$TMP/same/src/b.txt"
check "second run succeeds" eval 'same_ --quiet run same'
S2=$(readlink "$TMP/same/dst/latest")
check "unchanged files are hard links" eval '[[ $S1 != $S2 && $(inode "$TMP/same/dst/$S1/a.txt") == $(inode "$TMP/same/dst/$S2/a.txt") ]]'
check "verify passes" eval 'same_ --quiet verify same'

print "repeated skips"
write_conf "dest_uuid = 00000000-0000-0000-0000-000000000000"
dd_ auto 2>/dev/null; dd_ auto 2>/dev/null
check "a repeated skip is reported once" test "$(grep -c "skipped: destination volume UUID" "$TMP/logs/main.log")" = 1
check "the skip is the last result, recorded once" eval '[[ $(jget "$(dd_ status --json)" jobs.0.last_result.result) == skipped && $(grep -c "	skipped	auto	" "$TMP/logs/main.history") == 1 ]]'
check "status --json: last result code and message" eval 'st=$(dd_ status --json); [[ $(jget "$st" jobs.0.last_result.code) == dest_uuid && $(jget "$st" jobs.0.last_result.message) == *"does not match"* ]]'

write_conf
dd_ auto 2>/dev/null
check "a ready job clears the skip memory" test ! -e "$TMP/logs/.skipped-main"
write_conf "rsync_options = --no-such-option"
dd_ --quiet run main 2>/dev/null
check "a failed backup is the last result" eval 'st=$(dd_ status --json); [[ $(jget "$st" jobs.0.last_result.result) == failed && $(jget "$st" jobs.0.last_result.code) == rsync_error ]]'
write_conf

print "risky rsync_options"
check "safe options give no warning" eval '[[ -z $(dd_ check 2>&1 >/dev/null) && $(dd_ status --json) == *"\"option_warnings\":[]"* ]]'
write_conf "rsync_options = --inplace -bv '--exclude=My Folder' --remove-source-files -xx"
cw=$(dd_ check 2>&1 >/dev/null)
check "check warns about --inplace" eval '[[ $cw == *"main: rsync_options --inplace: "*"damages the history"* ]]'
check "check warns about short options too" eval '[[ $cw == *"--backup (-b)"* && $cw == *"-xx: "* ]]'
check "check warns about --remove-source-files" eval '[[ $cw == *"--remove-source-files: deletes the files from the source"* ]]'
check "a quoted option is not a warning" eval '[[ $cw != *"My Folder"* ]]'
check "check still passes" eval 'dd_ check >/dev/null 2>&1'
st=$(dd_ status --json)
check "status --json lists the warnings" eval '[[ $(jget "$st" jobs.0.option_warnings.3) == *": "* && -z $(jget "$st" jobs.0.option_warnings.4) ]]'
write_conf "rsync_options = --inplace"
dd_ --quiet run main 2>/dev/null
check "the job log records the warning" eval 'grep -q "warning: rsync_options --inplace" "$TMP/logs/main.log"'
write_conf

print "doctor"
export DISKDIARY_AGENTS_DIR=$TMP/agents
dj=$(dd_ doctor --json); drc=$?
check "doctor --json is valid JSON" eval 'print -r -- "$dj" | plutil -convert json -o /dev/null -'
check "a working setup has no errors" eval '(( drc == 0 )) && [[ $dj != *"\"level\":\"error\""* && $dj != *"\"job\":\"main\""* ]]'
check "doctor without problems says so (or only warns)" eval '[[ $(dd_ doctor) == ("no problems found"|*"warning: "*) ]]'
# Full Disk Access: asked only for a job whose source holds folders macOS protects.
if head -c1 ~/Library/"Application Support"/com.apple.TCC/TCC.db >/dev/null 2>&1; then
  check "a home-folder job needs nothing more with Full Disk Access" eval '[[ $(HOME=$SRC dd_ doctor --json) != *"Needs Full Disk Access"* ]]'
else
  check "a home-folder job asks for Full Disk Access" eval '[[ $(HOME=$SRC dd_ doctor --json) == *"\"job\":\"main\",\"title\":\"Needs Full Disk Access\""*"Your home folder includes Mail"*"\"action\":\"full_disk_access\""* ]]'
fi
check "a folder outside the protected ones doesn't ask for it" eval '[[ $dj != *"Full Disk Access"* ]]'
write_conf "rsync_options = --no-such-option --append"
dd_ --quiet run main 2>/dev/null
dj=$(dd_ doctor --json)
check "doctor reports a failed last backup" eval '[[ $dj == *"The last backup failed"*"\"action\":\"run\""* ]]'
check "doctor reports risky options" eval '[[ $dj == *"Risky rsync option --append"* ]]'
write_conf
dd_ --quiet run main
mkdir -p "$DEST/.deleting-2020-01-01_000000" "$DEST/.diskdiary.lock"; print 99999 > "$DEST/.diskdiary.lock/pid"
dd_ pause
dj=$(dd_ doctor --json)
check "doctor reports half-deleted snapshots" eval '[[ $dj == *"1 half-deleted snapshot(s) use space"*"\"fix\":\"diskdiary prune main\""* ]]'
check "doctor reports a stale lock" eval '[[ $dj == *"A stale lock is left"* ]]'
check "doctor reports a pause" eval '[[ $dj == *"Automatic backups are paused"*"\"action\":\"resume\""* ]]'
dd_ resume; rm -rf "$DEST/.diskdiary.lock"; dd_ --quiet prune main
check "prune clears what doctor found" eval '[[ ! -e $DEST/.deleting-2020-01-01_000000 && $(dd_ doctor --json) != *"half-deleted"* ]]'
mkdir -p "$TMP/agents"
cat > "$TMP/agents/local.diskdiary.auto.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>Label</key><string>local.diskdiary.auto</string>
<key>ProgramArguments</key><array><string>/Applications/Gone.app/Contents/MacOS/DiskDiary</string><string>--cli</string><string>--config</string><string>$CONF</string><string>auto</string></array>
</dict></plist>
PLIST
# A launchctl that knows no agent: the user's own may be loaded under this label.
mkdir -p "$TMP/noagents"; print -l '#!/bin/zsh' 'exit 1' > "$TMP/noagents/launchctl"; chmod 755 "$TMP/noagents/launchctl"
dt=$(PATH=$TMP/noagents:$PATH "$DD" --config "$CONF" doctor); drc=$?
check "doctor reports an agent whose program is gone" eval '(( drc == 1 )) && [[ $dt == *"error: The auto agent starts a program that is gone"*"fix: diskdiary install auto"* ]]'
check "doctor reports an agent that is not loaded" eval '[[ $dt == *"The auto agent is installed but not loaded"* ]]'
sed -i "" "s|<string>/Applications/Gone.app/Contents/MacOS/DiskDiary</string><string>--cli</string>|<string>$DD</string>|; s|<string>$CONF</string>|<string>/elsewhere/config</string>|" "$TMP/agents/local.diskdiary.auto.plist"
check "doctor reports an agent with another config" eval '[[ $(dd_ doctor) == *"The auto agent uses another config"*"It reads /elsewhere/config"* ]]'
rm -rf "$TMP/agents"
cp "$DEST/.diskdiary-counts" "$TMP/counts.bak"
check "a new snapshot records the free space" eval '[[ $(tail -1 "$DEST/.diskdiary-counts") == *" "*" "*" "*" "<-> ]]'
print -l "2020-01-01_000000 1 1 x 3000000000" "2020-01-02_000000 1 1 x 2000000000" "2020-01-03_000000 1 1 x 1000000000" > "$DEST/.diskdiary-counts"
check "doctor forecasts a full disk" eval '[[ $(dd_ doctor --json) == *"The backup disk will be full within a day"*"\"action\":\"changes\""* ]]'
check "status forecasts a full disk" eval '[[ $(dd_ status) == *"the backup disk will be full within a day at the current rate"* ]]'
check "status --json has the forecast" test "$(jget "$(dd_ status --json)" jobs.0.forecast_days)" = 0
print -l "2020-01-01_000000 1 1 x 1000000000" "2020-01-01_060000 1 1 x 900000000" "2020-01-01_120000 1 1 x 800000000" > "$DEST/.diskdiary-counts"
check "no forecast from less than a day" eval '[[ $(dd_ doctor --json) != *"will be full"* && $(dd_ status --json) == *"\"forecast_days\":null"* ]]'
print -l "2020-01-01_000000 1 1 x 300002000" "2020-01-11_000000 1 1 x 300001000" "2020-01-21_000000 1 1 x 300000000" > "$DEST/.diskdiary-counts"
check "a slow trend is not shown" eval 'fd=$(jget "$(dd_ status --json)" jobs.0.forecast_days); (( fd > 90 )) && [[ $(dd_ status) != *"will be full"* ]]'
mv "$TMP/counts.bak" "$DEST/.diskdiary-counts"
write_conf "bogus_setting = 1"
dj=$(dd_ doctor --json); drc=$?
check "doctor reports a config that does not load" eval '(( drc == 1 )) && [[ $dj == *"The config doesn"*"t load"*"bogus_setting"*"\"action\":\"open_config\""* ]]'
write_conf
unset DISKDIARY_AGENTS_DIR

print "verify"
mkdir -p "$SRC/vdocs"; print one > "$SRC/vdocs/a.txt"; print new > "$SRC/vdocs/c.txt"
dd_ --quiet run main
VL=$(readlink "$DEST/latest"); VO=$(snaps | head -n 1)
vt=$(dd_ verify --full main); vrc=$?
check "a full check of a good backup" eval '(( vrc == 0 )) && [[ $vt == *"main: checked "*" files "*"of $VL (full): no problems"* ]]'
check "the result is kept on the backup disk" eval 'grep -qx "depth=full" "$DEST/.diskdiary-verified" && grep -qx "corrupted=0" "$DEST/.diskdiary-verified"'
st=$(dd_ status --json)
check "status --json: the last check" eval '[[ $(jget "$st" jobs.0.verify.depth) == full && $(jget "$st" jobs.0.verify.corrupted) == 0 && $(jget "$st" jobs.0.verify.snapshot) == $VL && $(jget "$st" jobs.0.verify_pending) == "" ]]'
check "status shows the last check" eval '[[ $(dd_ status) == *"checked (full) just now: no problems"* ]]'
print NEW > "$DEST/$VL/vdocs/c.txt"; touch -r "$SRC/vdocs/c.txt" "$DEST/$VL/vdocs/c.txt"
vt=$(dd_ verify --full main 2>&1); vrc=$?
check "a damaged copy is found as corrupted" eval '(( vrc == 1 )) && [[ $vt == *"1 corrupted, 0 unreadable"*"corrupted: vdocs/c.txt (same size and date as the source, different content)"* ]]'
st=$(dd_ status --json)
check "status --json lists the problem" eval '[[ $(jget "$st" jobs.0.verify.problems.0.kind) == corrupted && $(jget "$st" jobs.0.verify.problems.0.path) == vdocs/c.txt ]]'
check "doctor reports the damaged file" eval '[[ $(dd_ doctor) == *"error: main: The last check found 1 damaged or unreadable file(s)"*"corrupted: vdocs/c.txt"* ]]'
check "the check is in the job log" eval 'grep -q "check: checked .* 1 corrupted" "$TMP/logs/main.log"'
print new > "$DEST/$VL/vdocs/c.txt"; touch -r "$SRC/vdocs/c.txt" "$DEST/$VL/vdocs/c.txt"
print "changed again" > "$SRC/vdocs/a.txt"
vt=$(dd_ verify --full main); vrc=$?
check "a file changed since the backup is not a problem" eval '(( vrc == 0 )) && [[ $vt == *": no problems, 1 changed since the backup"* ]]'
print one > "$SRC/vdocs/a.txt"; touch -r "$DEST/$VL/vdocs/a.txt" "$SRC/vdocs/a.txt"
chmod 000 "$DEST/$VL/vdocs/a.txt"
vt=$(dd_ verify --full --snapshot-only main 2>&1); vrc=$?
check "an unreadable file on the backup disk" eval '(( vrc == 1 )) && [[ $vt == *"unreadable: vdocs/a.txt (cannot read it on the backup disk: Permission denied)"* ]]'
vt=$(dd_ verify --full main 2>&1)
check "an unreadable file is not called corrupted" eval '[[ $vt == *"0 corrupted, 1 unreadable"*"on the backup disk"* ]]'
chmod 644 "$DEST/$VL/vdocs/a.txt"; chmod 000 "$SRC/vdocs/c.txt"
vt=$(dd_ verify --full main 2>&1)
check "an unreadable file on the source" eval '[[ $vt == *"unreadable: vdocs/c.txt (cannot read it on the source: Permission denied)"* ]]'
chmod 644 "$SRC/vdocs/c.txt"
nf=$(cd "$DEST/$VL" && find . -type f | wc -l | tr -d ' ')
check "a sample checks that share of the files" eval '[[ $(dd_ verify --sample 50% main) == *"checked $(( (nf * 50 + 99) / 100 )) files"*"(sample 50%): no problems"* ]]'
check "an older snapshot is read alone" eval '[[ $(dd_ verify main $VO) == *"of $VO (sample 5%, snapshot only): no problems"* ]]'
check "verify refuses a bad sample" eval '! dd_ verify --sample lots main 2>/dev/null'
check "verify refuses an unknown snapshot" eval '[[ $(dd_ verify main 2001-01-01_000000 2>&1) == *"no snapshot 2001-01-01_000000"* ]]'
mkdir -p "$SRC/vmany"; for i in {1..120}; do print $i > "$SRC/vmany/f$i"; done
dd_ --quiet run main
DISKDIARY_VERIFY_CHUNK=1 "$DD" --config "$CONF" verify --full --progress main > "$TMP/vprog" 2>&1 &
vpid=$!
for i in {1..100}; do grep -q "to-chk=" "$TMP/vprog" && break; sleep 0.1; done
dd_ stop main >/dev/null; wait $vpid 2>/dev/null
check "verify --progress prints the total and progress lines" eval 'grep -q "^diskdiary-total: [0-9]* [0-9]*$" "$TMP/vprog" && grep -Eq "^ *[0-9]+ +[0-9]+% +[0-9.]+MB/s [0-9]+:[0-9]{2}:[0-9]{2} \(xfr#[0-9]+, to-chk=[0-9]+/[0-9]+\)$" "$TMP/vprog"'
st=$(dd_ status --json)
check "a stopped check will resume" eval '[[ $(jget "$st" jobs.0.verify_pending.depth) == full && $(jget "$st" jobs.0.verify_pending.files_done) -gt 0 && $(jget "$st" jobs.0.verify_pending.files_done) -lt $(jget "$st" jobs.0.verify_pending.files_total) && $(jget "$st" jobs.0.verifying) == false ]]'
check "stopping a check is logged" eval 'grep -q "check stopped; it resumes next time" "$TMP/logs/main.log"'
check "the next check resumes it" eval '[[ $(DISKDIARY_VERIFY_CHUNK=50 dd_ verify --full main) == *"resuming the check (full)"*"no problems"* && ! -e $DEST/.diskdiary-verify ]]'
rm -rf "$SRC/vmany" "$SRC/vdocs"; dd_ --quiet run --accept-shrink main
rm -f "$DEST/.diskdiary-verified"
write_conf "min_interval = 0" "verify_every = 0"
dd_ auto
check "no automatic check with verify_every = 0" test ! -e "$DEST/.diskdiary-verified"
write_conf "min_interval = 0"
dd_ auto
check "auto checks a sample when one is due" eval 'grep -qx "depth=sample:5" "$DEST/.diskdiary-verified"'
# Damaged numbers in the files status reads never make its JSON invalid.
cp "$DEST/.diskdiary-verified" "$TMP/verified.bak"; cp "$TMP/logs/main.history" "$TMP/history.bak"
sed -i '' 's/^files=.*/files=12,"x":1/' "$DEST/.diskdiary-verified"
print -r -- $'17x\tok\tauto\tlong\t\t\t\t' >> "$TMP/logs/main.history"
st=$(dd_ status --json)
check "status --json stays valid with damaged numbers" eval 'print -r -- "$st" | plutil -convert json -o /dev/null - && [[ $(jget "$st" jobs.0.verify.files) == 0 && $(jget "$st" jobs.0.last_result.epoch) == 0 ]]'
check "history --json leaves out a damaged line" eval 'hj=$(dd_ history --json main) && print -r -- "$hj" | plutil -convert json -o /dev/null - && [[ $hj != *17x* ]]'
mv "$TMP/verified.bak" "$DEST/.diskdiary-verified"; mv "$TMP/history.bak" "$TMP/logs/main.history"

print "a backup disk prepared by someone else"
# Links planted in the backup folder are never followed out of it.
mkdir -p "$TMP/victim"; print keep > "$TMP/victim/keep.txt"
rm -rf "$DEST/.inprogress"; ln -s "$TMP/victim" "$DEST/.inprogress"
dd_ --quiet run main
check "a linked .inprogress is not followed" eval '[[ -f $TMP/victim/keep.txt && ! -L $DEST/.inprogress ]]'
print "my secret" > "$TMP/secret"
mkdir -p "$DEST/.diskdiary-verify/chunks"
print "$(readlink "$DEST/latest") full source" > "$DEST/.diskdiary-verify/params"; print "1 0 0 0 0 0" > "$DEST/.diskdiary-verify/acc"
print 0 > "$DEST/.diskdiary-verify/chunks/count"; ln -s "$TMP/secret" "$DEST/.diskdiary-verify/problems"
dd_ verify --full main >/dev/null 2>&1
check "a check never reads through a link in its saved state" eval '! grep -q "my secret" "$DEST/.diskdiary-verified" && [[ $(<$TMP/secret) == "my secret" ]]'
np=$(dd_ prune -n main 2>&1 | grep -c "would delete")
mkdir -p "$DEST"/2099-0{1,2,3}-01_000000
pr=$(dd_ prune -n main 2>&1)
check "snapshots dated in the future change nothing in pruning" eval '[[ $(print -r -- "$pr" | grep -c "would delete") == $np && $pr == *"3 snapshot(s) dated in the future are left alone"* && $pr != *"would delete 2099"* ]]'
rmdir "$DEST"/2099-0{1,2,3}-01_000000
write_conf

print "broken setup under launchd"
write_conf "bogus_setting = 1"
la() { DISKDIARY_LAUNCHD=1 DISKDIARY_AUTO_DELAY=0 "$DD" --config "$CONF" "$@"; }
la auto 2>/dev/null
check "a config that does not load is kept for the app" eval 'grep -q "unknown setting" "$TMP/logs/.agent-error"'
touch -t 202001010000 "$TMP/logs/.agent-error"
la auto 2>/dev/null
check "the same problem is reported only once" eval '[[ $(stat -f %Sm -t %Y%m%d%H%M "$TMP/logs/.agent-error") == 202001010000 ]]'
check "without launchd nothing is kept" eval 'rm -f "$TMP/logs/.agent-error"; dd_ auto 2>/dev/null; test ! -e "$TMP/logs/.agent-error"'
la auto 2>/dev/null
write_conf
check "status --json reports the agents' problem" eval '[[ $(jget "$(dd_ status --json)" agents.error) == *"unknown setting"* ]]'
la auto 2>/dev/null
check "a clean start clears it" eval 'test ! -e "$TMP/logs/.agent-error" && [[ $(dd_ status --json) == *"\"error\":null"* ]]'

print "log rotation"
L=$TMP/logs
print old > $L/old.log; touch -t $(date -v-3d +%Y%m%d%H%M) $L/old.log
head -c 1100000 /dev/zero > $L/big.log
print x > $L/old.log.20200101-000000; touch -t 202001010000 $L/old.log.20200101-000000
for i in {10..34}; do print x > $L/many.log.202611$i-000000; done
dd_ prune -n main >/dev/null
check "log started over a day ago is moved aside" eval 'test ! -e $L/old.log && test -n "$(print $L/old.log.<->-<->(N))"'
check "log over 1 MB is moved aside" test ! -e $L/big.log
check "moved-aside log older than 14 days deleted" test ! -e $L/old.log.20200101-000000
check "at most 20 moved-aside logs kept" test "$(print -l $L/many.log.*(N) | wc -l | tr -d ' ')" = 20
check "current job log kept" test -s $L/main.log

print "review fixes"
write_conf "min_interval = 060"
check "numbers with leading zeros still give valid JSON" test "$(jget "$(dd_ status --json)" jobs.0.state)" = ready
write_conf
sleep 300 &
spid=$!
mkdir -p "$DEST/.diskdiary.lock"; print $spid > "$DEST/.diskdiary.lock/pid"
check "a stale lock held by another program is not a running backup" test "$(jget "$(dd_ status --json)" jobs.0.running)" = false
dd_ stop main >/dev/null
check "stop leaves that program alone" kill -0 $spid
check "a backup takes over the stale lock" eval 'dd_ --quiet run main && test ! -e "$DEST/.diskdiary.lock"'
kill $spid 2>/dev/null; wait $spid 2>/dev/null
zsh -c 'exec -a diskdiary sleep 60' & lpid=$!
sleep 0.3; mkdir -p "$DEST/.diskdiary.lock"; print $lpid > "$DEST/.diskdiary.lock/pid"
st=$(dd_ status --json)
check "a live lock: running, with lock_since" eval '[[ $(jget "$st" jobs.0.running) == true && $(jget "$st" jobs.0.lock_since) == $(stat -f %m "$DEST/.diskdiary.lock/pid") ]]'
check "status says since when it backs up" eval '[[ $(dd_ status) == *"backing up since "*"(PID $lpid)"* ]]'
check "unlock refuses while the holder runs" eval 'out=$(dd_ unlock main 2>&1); (( $? != 0 )) && [[ $out == *"a backup is running (PID $lpid"* && -d $DEST/.diskdiary.lock ]]'
touch -t $(date -v-2H +%Y%m%d%H%M.%S) "$DEST/.diskdiary.lock/pid"
check "a diskdiary started after the lock does not hold it" eval '[[ $(jget "$(dd_ status --json)" jobs.0.running) == false && $(jget "$(dd_ status --json)" jobs.0.lock_since) == "" ]]'
check "status shows the stale lock" eval '[[ $(dd_ status) == *"a stale lock is left from "*"diskdiary unlock main"* ]]'
check "doctor offers to unlock" eval '[[ $(dd_ doctor --json) == *"A stale lock is left"*"\"action\":\"unlock\""* ]]'
check "unlock removes a stale lock" eval '[[ $(dd_ unlock main) == "main: removed a stale backup lock of PID $lpid from "* && ! -e $DEST/.diskdiary.lock ]]'
check "unlock without a lock" test "$(dd_ unlock main)" = "main: not locked"
kill $lpid 2>/dev/null; wait $lpid 2>/dev/null
mkdir -p "$SRC/My Folder"; print x > "$SRC/My Folder/f.txt"
write_conf "rsync_options = '--exclude=My Folder'"
check "quoted rsync_options keep a space inside one option" eval 'dd_ --quiet run main && test ! -e "$DEST/latest/My Folder" && test -e "$DEST/latest/docs"'
rm -rf "$SRC/My Folder"; write_conf
# Real snapshots are moved two hours back, so min_interval has passed and
# only the 2099 folder could hold the backup back. (Without this the test
# passed only when earlier runs had bumped a name into the future.)
for s in $(snaps); do
  mv "$DEST/$s" "$DEST/$(date -v-2H -j -f %Y-%m-%d_%H%M%S "$s" +%Y-%m-%d_%H%M%S)"
done
s_before=$(snaps | tail -n 1); ln -sfn "$s_before" "$DEST/latest"
# (compared by name: retention may prune an older snapshot meanwhile)
mkdir "$DEST/2099-01-01_000000"
dd_ auto 2>/dev/null
check "a snapshot dated in the future does not hold automatic backups back" eval '[[ $(snaps | grep -v "^2099" | tail -n 1) > $s_before ]]'
rm -rf "$DEST/2099-01-01_000000"; ln -sfn "$(print $DEST/[0-9]*_[0-9]*(N/:t) | tr ' ' '\n' | tail -n 1)" "$DEST/latest"
check "keepalive refuses unknown arguments" eval 'out=$(dd_ keepalive --bogus 2>&1); (( $? != 0 )) && [[ $out == *"usage: diskdiary keepalive"* ]]'
check "-- ends the options" eval 'dd_ -- status >/dev/null'

print "log fixes"
mkdir -p "$SRC/.DocumentRevisions-V100-bad-1"; print x > "$SRC/.DocumentRevisions-V100-bad-1/f"
check "the -bad-N copy of the macOS versions folder is skipped" eval 'dd_ --quiet run main && test ! -e "$DEST/latest/.DocumentRevisions-V100-bad-1" && test -e "$DEST/latest/docs"'
rm -rf "$SRC/.DocumentRevisions-V100-bad-1"
rm -f "$DSTROOT/.diskdiary-keepalive"; mkdir "$DSTROOT/.diskdiary-keepalive"
check "a keepalive that cannot write gives one clear warning" eval 'out=$(dd_ keepalive --once 2>&1); [[ $out == *"keepalive dst: cannot write to $DSTROOT"* && $out != *keepalive_loop* && $(print -r -- "$out" | wc -l) -eq 1 ]]'
rmdir "$DSTROOT/.diskdiary-keepalive"
head -c 3000000 /dev/urandom > "$SRC/big.bin"
write_conf "rsync_options = --bwlimit=200"
"$DD" --config "$CONF" --quiet run main 2>/dev/null &
rpid=$!
sleep 3
kill -TERM $rpid; wait $rpid
check "stopping a backup is logged as stopped, not failed" eval 'grep -q "stopped: the backup was interrupted" "$TMP/logs/main.log" && test -d "$DEST/.inprogress"'
"$DD" --config "$CONF" --quiet run main 2>/dev/null &
rpid=$!
sleep 3
pkill -INT -P $rpid -x rsync; wait $rpid
check "rsync stopped by a signal is logged as stopped, not failed" eval 'tail -n 1 "$TMP/logs/main.log" | grep -q "stopped after .* (rsync code 20)"'
check "a stopped backup is the last result" test "$(jget "$(dd_ status --json)" jobs.0.last_result.result)" = stopped
write_conf
check "the stopped backup resumes and completes" eval 'dd_ --quiet run main && test -e "$DEST/latest/big.bin" && test ! -e "$DEST/.inprogress"'
rm -f "$SRC/big.bin"; dd_ --quiet run main

print "shrink guard"
mkdir -p "$SRC/many"; for i in {1..150}; do print $i > "$SRC/many/f$i"; done
check "run succeeds" eval 'dd_ --quiet run main'
L1=$(readlink "$DEST/latest")
check "the file count of a snapshot is saved" eval 'grep -Eq "^$L1 [0-9]+ [0-9]+ " "$DEST/.diskdiary-counts"'
rm -rf "$SRC/many"
sleep 1
out=$(dd_ --quiet run main 2>&1); rc=$?
check "a source that lost most of its files is not saved as a snapshot" eval '(( rc != 0 )) && [[ $out == *"--accept-shrink"* && $(readlink "$DEST/latest") == $L1 ]] && test -d "$DEST/.inprogress"'
check "the shrink is the last result" test "$(jget "$(dd_ status --json)" jobs.0.last_result.code)" = shrink
check "--accept-shrink saves it" eval 'dd_ --quiet run --accept-shrink main && [[ $(readlink "$DEST/latest") != $L1 ]] && test ! -e "$DEST/.inprogress"'
mkdir -p "$SRC/many"; for i in {1..150}; do print $i > "$SRC/many/f$i"; done
sleep 1; dd_ --quiet run main
write_conf "exclude = /many/"
sleep 1
check "a smaller source after a new exclude is fine" eval 'dd_ --quiet run main && test ! -e "$DEST/latest/many"'
write_conf "max_shrink = 0"
rm -rf "$SRC/many"; sleep 1
check "max_shrink = 0 turns the guard off" eval 'dd_ --quiet run main'
write_conf
check "the history has the new data of a backup" eval '[[ $(tail -n 1 "$TMP/logs/main.history" | cut -f 6) == <-> ]]'

print "agents"
# Nothing here may touch the real ~/Library/LaunchAgents or launchd.
check "install refuses an unknown agent" eval 'out=$(dd_ install foo 2>&1); (( $? != 0 )) && [[ $out == *"usage: diskdiary install"* ]]'
check "uninstall refuses an unknown agent" eval 'out=$(dd_ uninstall foo 2>&1); (( $? != 0 )) && [[ $out == *"usage: diskdiary uninstall"* ]]'
# A copy of the config without its [keepalive] section, so the command must
# refuse before it gets anywhere near launchd.
awk '/^\[keepalive /{skip=1; next} /^\[/{skip=0} !skip' "$CONF" > "$TMP/nokeep.conf"
if grep -q '^\[keepalive ' "$TMP/nokeep.conf"; then
  bad "test config without keepalives"
else
  check "install keepalive refuses without keepalives" eval 'out=$("$DD" --config "$TMP/nokeep.conf" install keepalive 2>&1); (( $? != 0 )) && [[ $out == *"no keepalives"* ]]'
fi
# install and uninstall for real, but into a temporary agents folder and
# HOME, with a stand-in launchctl that only records what it is asked:
# nothing reaches launchd or the real ~/Library/LaunchAgents.
mkdir -p "$TMP/lshim" "$TMP/lstate" "$TMP/lhome"
cat > "$TMP/lshim/launchctl" <<SHIM
#!/bin/zsh
print -r -- "\$*" >> "$TMP/launchctl.log"
case \$1 in
  print) [[ -f "$TMP/lstate/\${2:t}" ]] ;;
  bootstrap) touch "$TMP/lstate/\${\${3:t}%.plist}" ;;
  bootout) rm -f "$TMP/lstate/\${2:t}" ;;
  *) exit 1 ;;
esac
SHIM
chmod 755 "$TMP/lshim/launchctl"
ag() { env HOME="$TMP/lhome" PATH="$TMP/lshim:$PATH" DISKDIARY_AGENTS_DIR="$TMP/lagents" "$DD" --config "$CONF" "$@"; }
AP=$TMP/lagents/local.diskdiary.auto.plist KP=$TMP/lagents/local.diskdiary.keepalive.plist
pa() { plutil -extract ProgramArguments.$2 raw -o - -- "$1" 2>/dev/null; }
check "install writes both agents into the agents folder" eval 'out=$(ag install 2>&1) && plutil -lint -s "$AP" && plutil -lint -s "$KP" && [[ $out == *"installed local.diskdiary.auto"*"installed local.diskdiary.keepalive"* ]]'
check "install loads both agents with launchctl" eval '(( $(grep -c "^bootstrap gui/$UID $TMP/lagents/" "$TMP/launchctl.log") == 2 ))'
check "install leaves HOME/Library alone" test ! -e "$TMP/lhome/Library"
check "the agents run this diskdiary with this config" eval '[[ $(pa "$AP" 0) == ${DD:A} && $(pa "$KP" 0) == $(pa "$AP" 0) ]] && grep -q "<string>keepalive</string>" "$KP" && grep -q "<string>${CONF:A}</string>" "$AP"'
: > "$TMP/launchctl.log"
check "installing again does not reload the agents" eval 'ag install >/dev/null && ! grep -q "^bootstrap" "$TMP/launchctl.log"'
check "doctor finds nothing wrong with the new agents" eval 'out=$(ag doctor 2>&1); [[ $out != *"The auto agent"* && $out != *"The keepalive agent"* ]]'
# An agent from before 0.7.4: /bin/zsh and the zsh script. It should be rewritten.
print -l '#!/bin/zsh' 'exit 0' > "$TMP/old-diskdiary"
cat > "$AP" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>Label</key><string>local.diskdiary.auto</string>
<key>ProgramArguments</key><array><string>/bin/zsh</string><string>$TMP/old-diskdiary</string><string>--config</string><string>${CONF:A}</string><string>auto</string></array></dict></plist>
PLIST
check "doctor reports an agent that still runs the zsh script" eval 'out=$(ag doctor 2>&1); [[ $out == *"The auto agent runs the old zsh script"*"fix: diskdiary install auto"* ]]'
: > "$TMP/launchctl.log"
check "install rewrites an agent that runs the zsh script" eval 'ag install auto >/dev/null && [[ $(pa "$AP" 0) != /bin/zsh ]] && grep -q "^bootout gui/$UID/local.diskdiary.auto" "$TMP/launchctl.log" && grep -q "^bootstrap" "$TMP/launchctl.log"'
check "uninstall removes and unloads both agents" eval 'out=$(ag uninstall 2>&1) && [[ ! -e $AP && ! -e $KP && $out == *"removed $AP"*"removed $KP"* && -z $(ls "$TMP/lstate") ]]'
check "uninstall with nothing installed only says so" eval '[[ $(ag uninstall 2>&1) == "launchd agents removed; snapshots and config were not touched" ]]'
check "the tests loaded or unloaded no real launchd agent" eval '[[ $(real_agents) == "$AGENTS_BEFORE" ]]'

print "other disks inside the source"
# Mounting a disk inside the source needs root, so a wrapper records what
# rsync is given instead.
print -l '#!/bin/zsh' 'print -r -- "$*" >> "${0:h}/rsync-args"' 'exec /opt/homebrew/bin/rsync "$@"' > "$TMP/rsync-wrap"; chmod +x "$TMP/rsync-wrap"
xrun() { rm -f "$TMP/rsync-args"; sed -i '' "s|^\[global\]|[global]\\
rsync = $TMP/rsync-wrap|" "$CONF"; dd_ --quiet run main; grep -v -- " -n " "$TMP/rsync-args" | grep -c -- "--one-file-system"; }
write_conf
check "a volume source does not follow mount points" test "$(xrun)" = 1
write_conf "rsync_options = -x"
check "-x in rsync_options is not doubled" eval '[[ $(xrun) == 0 && $(grep -v -- " -n " "$TMP/rsync-args") == *" -x "* ]]'
write_conf "cross_mounts = yes"
check "cross_mounts = yes follows them" test "$(xrun)" = 0
write_conf "source = $SRC/docs" "dest = $DSTROOT/backups/docs"
check "a folder source is not limited" eval 'dd_ init main >/dev/null 2>&1; [[ $(xrun) == 0 && $(<$TMP/rsync-args) == *" $SRC/docs/ "* ]]'
rm -rf "$DSTROOT/backups/docs"
write_conf

print "full backup disk"
freekb() { df -k -- "$DSTROOT" | awk 'NR==2 { print $4 }'; }
write_conf "keep_last = 2" "keep_hourly = 0" "keep_daily = 0" "keep_weekly = 0" "keep_monthly = 0" "keep_yearly = 0"
dd_ --quiet run main
mkdir -p "$DEST/2020-01-01_000000"
mkfile $(( ($(freekb) - 30000) / 1024 ))m "$DEST/2020-01-01_000000/filler"
head -c 60000000 /dev/urandom > "$SRC/big1"
out=$(dd_ --quiet run main 2>&1); rc=$?
check "a full disk is made room on by retention, then the backup goes on" eval '(( rc == 0 )) && [[ -f $DEST/latest/big1 && ! -e $DEST/2020-01-01_000000 ]]'
check "the log says why" eval 'grep -q "the backup disk is full; deleting snapshots" "$TMP/logs/main.log" && grep -q "trying again after making room" "$TMP/logs/main.log"'
write_conf
mkfile $(( ($(freekb) - 30000) / 1024 ))m "$DSTROOT/filler"
head -c 60000000 /dev/urandom > "$SRC/big2"
out=$(dd_ --quiet run main 2>&1); rc=$?
check "a full disk with nothing to delete fails with a hint" eval '(( rc != 0 )) && [[ $out == *"the backup disk is full; set min_free_gb"* ]]'
check "the history records disk_full" eval '[[ $(jget "$(dd_ history --json -n 1 main)" runs.0.code) == disk_full ]]'
check "doctor sends a full disk to the job settings" eval '[[ $(dd_ doctor --json) == *"The backup disk is full"*"\"action\":\"edit_job\""* ]]'
rm -f "$DSTROOT/filler" "$SRC/big1" "$SRC/big2"
check "the next backup works again" dd_ --quiet run main

print "notifications"
NLOG=$TMP/notify.log
mkdir -p "$TMP/shim" "$TMP/Fake.app/Contents/MacOS" "$TMP/Fake.app/Contents/Resources"
print -l '#!/bin/zsh' 'print -r -- "osascript ${@[-2]} | ${@[-1]}" >> '"$NLOG" > "$TMP/shim/osascript"
# The fake app records its call and exits with $FAKE_RC (0: posted).
print -l '#!/bin/zsh' 'print -r -- "app $* rc=${FAKE_RC:-0}" >> '"$NLOG" 'exit ${FAKE_RC:-0}' > "$TMP/fakeapp"
cp "$TMP/fakeapp" "$TMP/Fake.app/Contents/MacOS/DiskDiary"
cp "$DD" "$TMP/Fake.app/Contents/Resources/diskdiary"
chmod 755 "$TMP/shim/osascript" "$TMP/fakeapp" "$TMP/Fake.app/Contents/MacOS/DiskDiary" "$TMP/Fake.app/Contents/Resources/diskdiary"
write_conf; sed -i '' 's/^notify = no$/notify = yes/' "$CONF"
nrun() { rm -f "$NLOG"; env -u DISKDIARY_APP PATH="$TMP/shim:$PATH" "$@" >/dev/null 2>&1; touch "$NLOG"; nl=$(<"$NLOG"); }
nrun DISKDIARY_APP=$TMP/fakeapp "$DD" --config "$CONF" --quiet run main
check "inside the app, notifications go through the app" eval '[[ $nl == "app --notify DiskDiary: main Backup completed"*"rc=0" && $nl != *osascript* ]]'
nrun DISKDIARY_APP=$TMP/fakeapp FAKE_RC=1 "$DD" --config "$CONF" --quiet run main
check "the app failing to post falls back to osascript" eval '[[ $nl == *"rc=1"*$'"'\n'"'"osascript DiskDiary: main | Backup completed"* ]]'
nrun DISKDIARY_APP=$TMP/fakeapp FAKE_RC=3 "$DD" --config "$CONF" --quiet run main
check "notifications turned off for the app: osascript, never silent" eval '[[ $nl == *"rc=3"*"osascript DiskDiary: main"* ]]'
nrun "$DD" --config "$CONF" --quiet run main
check "without the app: osascript" eval '[[ $nl == "osascript DiskDiary: main | Backup completed"* && $nl != *app* ]]'
nrun "$TMP/Fake.app/Contents/Resources/diskdiary" --config "$CONF" --quiet run main
check "the copy inside the app finds the app" eval '[[ $nl == "app --notify DiskDiary: main Backup completed"* ]]'
write_conf
nrun DISKDIARY_APP=$TMP/fakeapp "$DD" --config "$CONF" --quiet run main
check "notify = no: no notification at all" test -z "$nl"

print "iPhone: config"
readonly UDID=00008110-0011223344556677
readonly MS=$TMP/MobileSync
readonly IFB=$MS/Backup/$UDID IDEST=$DSTROOT/backups/iphone IDDEST=$DSTROOT/backups/iphone-direct
readonly ICONF=$TMP/iconf
export DISKDIARY_MOBILESYNC=$MS DISKDIARY_IPHONE_SETTLE=2 FAKE_IDEVICE_LOG=$TMP/idevice.log
di() { "$DD" --config "$ICONF" "$@"; }
iconf() { # extra lines for [job ipf]
  print -l "[global]" "notify = no" "log_dir = $TMP/logs" "" "[job ipf]" "kind = iphone" "device = $UDID" \
    "dest = $IDEST" "allow_internal = yes" "$@" > "$ICONF"
}
plist() { print -r -- '<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict>'"$1"'</dict></plist>'; }
# A Finder backup: STATE of Status.plist, a DATE that tells backups apart.
finder_backup() { # STATE DATE
  mkdir -p "$IFB/00" "$IFB/ab"
  plist "<key>SnapshotState</key><string>$1</string><key>Date</key><date>$2</date>" > "$IFB/Status.plist"
  plist "<key>Device Name</key><string>Test iPhone</string><key>Product Type</key><string>iPhone15,2</string><key>Last Backup Date</key><date>$2</date>" > "$IFB/Info.plist"
  plist "<key>IsEncrypted</key><true/>" > "$IFB/Manifest.plist"
  print -r -- "manifest $2" > "$IFB/Manifest.db"
}
# What Finder does after a full backup: every file written again, with new dates.
rewrite_all() { local f; for f in $IFB/**/*(.); do cp -p -- "$f" "$f.new" && mv -f -- "$f.new" "$f"; touch -- "$f"; done; }
settle() { sleep 3; }

iconf "source = $SRC"
check "an iPhone job takes no source" eval '! out=$(di check 2>&1) && [[ $out == *"takes no "?source?* ]]'
iconf "iphone_mode = cable"
check "iphone_mode must be finder or direct" eval '! out=$(di check 2>&1) && [[ $out == *"finder or direct"* ]]'
iconf "iphone_mode = direct" "delete_source = yes"
check "delete_source is only for Finder mode" eval '! out=$(di check 2>&1) && [[ $out == *"only for iphone_mode = finder"* ]]'
print -l "[job f]" "source = $SRC" "dest = $DEST" "device = $UDID" > "$TMP/badiconf"
check "device is only for iPhone jobs" eval '! out=$("$DD" --config "$TMP/badiconf" check 2>&1) && [[ $out == *"only for iPhone jobs"* ]]'
iconf
check "iphone job: init" eval 'di init ipf >/dev/null'
check "the saved job settings have no computed source" eval '! grep -q "^source" "$IDEST/.diskdiary-job.conf" && grep -q "^kind = iphone" "$IDEST/.diskdiary-job.conf"'

print "iPhone: Finder mode"
st=$(di status --json)
check "no Finder backup yet: waiting" eval '[[ $(jget "$st" jobs.0.state) == waiting && $(jget "$st" jobs.0.reason_code) == iphone_waiting && $(jget "$st" jobs.0.kind) == iphone ]]'
nsn() { local -a s=( $IDEST/[0-9]*_[0-9]*(N/) ); print ${#s}; }
check "no Finder backup yet: auto is silent" eval '[[ -z $(di auto 2>&1) ]] && (( $(nsn) == 0 ))'
finder_backup uploading 2026-11-01T10:00:00Z
head -c 400000 /dev/urandom > "$IFB/00/photo"; head -c 300000 /dev/urandom > "$IFB/ab/data"
settle
check "no snapshot while Status.plist is not finished" eval '! di --quiet run ipf 2>/dev/null; (( $(nsn) == 0 ))'
check "status: Finder is backing up" eval '[[ $(jget "$(di status --json)" jobs.0.reason_code) == iphone_busy ]]'
finder_backup finished 2026-11-01T10:00:00Z
out=$(di --quiet run ipf 2>&1); rc=$?
check "no snapshot while Finder wrote moments ago" eval '(( rc != 0 && $(nsn) == 0 )) && [[ $out == *"Finder wrote to the backup"* ]]'
check "automatic runs wait for it quietly" eval '[[ -z $(di auto 2>&1) ]] && (( $(nsn) == 0 ))'
settle
check "a finished Finder backup becomes a snapshot" eval 'di --quiet run ipf && (( $(nsn) == 1 )) && cmp -s "$IFB/00/photo" "$IDEST/latest/00/photo"'
out=$(di run ipf 2>&1)
check "the same Finder backup is not saved twice" eval '(( $(nsn) == 1 )) && [[ $out == *"nothing new"* ]]'
st=$(di status --json)
check "status --json: the iPhone's details" eval '[[ $(jget "$st" jobs.0.iphone.device_name) == "Test iPhone" && $(jget "$st" jobs.0.iphone.mode) == finder && $(jget "$st" jobs.0.iphone.encrypted) == true && $(jget "$st" jobs.0.min_interval) == 60 ]]'
s1=$(readlink "$IDEST/latest")
# The next full backup: every file rewritten with a new date, one new file.
sleep 1; rewrite_all; finder_backup finished 2026-11-02T10:00:00Z; head -c 1000 /dev/urandom > "$IFB/00/new"; settle
check "a second full Finder backup becomes a snapshot" eval 'di --quiet run ipf && (( $(nsn) == 2 ))'
s2=$(readlink "$IDEST/latest")
check "unchanged files are shared between two full Finder backups" eval '[[ $s1 != $s2 && $(inode "$IDEST/$s1/00/photo") == $(inode "$IDEST/$s2/00/photo") && $(inode "$IDEST/$s1/ab/data") == $(inode "$IDEST/$s2/ab/data") ]]'
check "the second snapshot stores only what is new" eval '[[ $(jget "$(di history --json -n 1 ipf)" runs.0.bytes) -lt 10000 ]]'
check "an older snapshot checked alone: no problems" eval 'out=$(di verify --full ipf 2>&1) && [[ $out == *"no problems"* ]]'

print "iPhone: deleting Finder's copy"
iconf "delete_source = yes"
# Each test needs a Finder backup the snapshots don't have yet.
nth=3
newer() { sleep 1; finder_backup finished 2026-11-0${nth}T10:00:00Z; (( nth++ )); settle; }
sleep 1; finder_backup finished 2026-11-0${nth}T10:00:00Z; (( nth++ )); chmod 000 "$IFB/ab/data"; settle
di --quiet run ipf >/dev/null 2>&1
check "not deleted after a snapshot with warnings" eval '[[ -f $IFB/Status.plist ]] && [[ $(jget "$(di history --json -n 1 ipf)" runs.0.result) == warnings ]]'
chmod 644 "$IFB/ab/data"
# A wrapper changes the snapshot right after rsync made it.
print -l '#!/bin/zsh' '/opt/homebrew/bin/rsync "$@"; rc=$?' \
  'if [[ $* == *--stats* && -n ${TAMPER-} ]]; then d=${@[-1]}; eval "$TAMPER"; fi' 'exit $rc' > "$TMP/rsync-tamper"
chmod +x "$TMP/rsync-tamper"
iconf "delete_source = yes" && sed -i '' "s|^\[global\]|[global]\\
rsync = $TMP/rsync-tamper|" "$ICONF"
newer; TAMPER='rm -f "$d/00/new"' di --quiet run ipf >/dev/null 2>&1
check "not deleted when the snapshot lacks a file" eval '[[ -f $IFB/Status.plist ]] && grep -q "Finder.s copy was kept on this Mac: the snapshot does not hold the same files as Finder.s backup (00/new)" "$TMP/logs/ipf.log"'
newer; TAMPER='print -n X | dd of="$d/Manifest.db" bs=1 count=1 conv=notrunc 2>/dev/null' di --quiet run ipf >/dev/null 2>&1
check "not deleted when a new file reads back different" eval '[[ -f $IFB/Status.plist ]] && grep -q "Manifest.db differs between the snapshot and Finder" "$TMP/logs/ipf.log"'
newer; TAMPER="touch '$IFB/ab/data'" di --quiet run ipf >/dev/null 2>&1
check "not deleted when Finder writes during the snapshot" eval '[[ -f $IFB/Status.plist ]] && grep -q "Finder wrote to its backup during the snapshot" "$TMP/logs/ipf.log"'
newer; TAMPER="sed -i '' s/finished/uploading/ '$IFB/Status.plist'" di --quiet run ipf >/dev/null 2>&1
check "not deleted when Finder started another backup" eval '[[ -f $IFB/Manifest.db ]] && (( $(grep -c "Finder.s copy was kept on this Mac" "$TMP/logs/ipf.log") == 5 ))'
check "a kept copy is a warning in the history" eval '[[ $(jget "$(di history --json -n 1 ipf)" runs.0.code) == source_kept ]]'
iconf "delete_source = yes"
newer
out=$(di run ipf 2>&1); rc=$?
check "deleted once the snapshot holds Finder's backup" eval '(( rc == 0 )) && [[ ! -e $IFB && -d $MS/Backup && $out == *"deleted Finder"*"the only copy is now"* ]]'
check "the deletion is logged and in the history" eval 'grep -q "deleted Finder.s backup of Test iPhone" "$TMP/logs/ipf.log" && [[ $(jget "$(di history --json -n 1 ipf)" runs.0.message) == *"Finder"?"s copy deleted"* ]]'
check "nothing is left in MobileSync" eval '[[ -z $(print $MS/*(DN)) || $(print $MS/*(DN)) == $MS/Backup ]]'
st=$(di status --json)
check "afterwards: waiting for the next Finder backup" eval '[[ $(jget "$st" jobs.0.state) == waiting && $(jget "$st" jobs.0.reason_code) == iphone_waiting && $(jget "$st" jobs.0.reason) == *"waiting for the next Finder backup"* ]]'
nh=$(wc -l < "$TMP/logs/ipf.history")
check "afterwards: automatic runs are quiet, with no skip recorded" eval '[[ -z $(di auto 2>&1) && ! -e $TMP/logs/.skipped-ipf && $(wc -l < "$TMP/logs/ipf.history") == $nh ]]'
check "afterwards: doctor finds no problem with the job" eval 'out=$(di doctor 2>&1); [[ $out != *ipf*source* && $out != *ipf*"not found"* ]]'
check "afterwards: the shrink guard is not involved" eval '[[ $(jget "$(di history --json -n 1 ipf)" runs.0.code) != shrink ]]'

print "iPhone: restore"
check "iphone-restore copies a snapshot where Finder looks" eval 'out=$(di iphone-restore ipf latest 2>&1) && [[ -f $IFB/Status.plist && $out == *"Restore Backup"* ]] && cmp -s "$IFB/00/photo" "$IDEST/latest/00/photo"'
check "the restored copy is not linked to the snapshots" eval '[[ $(inode "$IFB/00/photo") != $(inode "$IDEST/latest/00/photo") && $(stat -f %l "$IFB/00/photo") == 1 ]]'
check "iphone-restore refuses to overwrite Finder's backup" eval '! out=$(di iphone-restore ipf $s1 2>&1) && [[ $out == *"already has a backup"*"--overwrite"* ]] && cmp -s "$IFB/Status.plist" "$IDEST/latest/Status.plist"'
check "--overwrite moves the existing backup aside" eval 'di --quiet iphone-restore --overwrite ipf $s1 && cmp -s "$IFB/Status.plist" "$IDEST/$s1/Status.plist" && [[ -n $(print -r -- $MS/*"(moved aside "*(N/)) ]]'
settle
check "a restored backup is not saved again, nor deleted" eval 'out=$(di run ipf 2>&1) && [[ $out == *"nothing new"* && -f $IFB/Status.plist ]]'
mkdir -p "$SRC/ms/Backup"
check "iphone-restore checks the free space first" eval '! out=$(DISKDIARY_MOBILESYNC=$SRC/ms di iphone-restore ipf latest 2>&1) && [[ $out == *"not enough space on this Mac"* && ! -e $SRC/ms/Backup/$UDID ]]'
rm -rf "$SRC/ms"
check "iphone-restore is only for iPhone jobs" eval '! "$DD" --config "$CONF" iphone-restore main latest 2>/dev/null'
check "iphone-devices --json lists Finder's backups" eval 'j=$(di iphone-devices --json) && [[ $(jget "$j" finder.0.udid) == $UDID && $(jget "$j" finder.0.name) == "Test iPhone" ]]'

print "iPhone: direct mode"
print -l "[global]" "notify = no" "log_dir = $TMP/logs" "rsync = $TMP/rsync-wrap" "" "[job ipd]" "kind = iphone" "iphone_mode = direct" \
  "device = $UDID" "dest = $IDDEST" "allow_internal = yes" "iphone_clone = no" > "$TMP/dconf"
dd2() { PATH=$ROOT/tests/fake-idevice:$PATH "$DD" --config "$TMP/dconf" "$@"; }
nsd() { local -a s=( $IDDEST/[0-9]*_[0-9]*(N/) ); print ${#s}; }
dd2 init ipd >/dev/null
if [[ ! -x /opt/homebrew/bin/idevicebackup2 && ! -x /usr/local/bin/idevicebackup2 ]]; then
  check "without libimobiledevice: doctor explains how to install it" eval '[[ $("$DD" --config "$TMP/dconf" doctor 2>&1) == *"brew install libimobiledevice"* ]]'
  check "without libimobiledevice: status says so" eval '[[ $(jget "$("$DD" --config "$TMP/dconf" status --json)" jobs.0.reason_code) == iphone_tools ]]'
fi
st=$(dd2 status --json)
check "not connected: waiting" eval '[[ $(jget "$st" jobs.0.state) == waiting && $(jget "$st" jobs.0.reason_code) == iphone_not_connected && $(jget "$st" jobs.0.min_interval) == 1440 ]]'
check "not connected: auto is quiet" eval '[[ -z $(dd2 auto 2>&1) ]] && (( $(nsd) == 0 ))'
export FAKE_USB=$UDID
FAKE_UNTRUSTED=1 dd2 --quiet run ipd >/dev/null 2>&1
check "not trusted: asks for Trust on the iPhone" eval '[[ $(jget "$(dd2 history --json -n 1 ipd)" runs.0.code) == iphone_not_trusted ]] && grep -q "idevicepair -u $UDID pair" "$FAKE_IDEVICE_LOG" && (( $(nsd) == 0 ))'
rm -f "$TMP/rsync-args"
check "the first direct backup becomes a snapshot" eval 'pout=$(FAKE_RUN=1 dd2 --quiet run --progress ipd 2>/dev/null) && (( $(nsd) == 1 )) && [[ -f $IDDEST/.iphone-work/$UDID/Status.plist ]]'
check "iphone_clone = no: the snapshot is copied with rsync" eval 'grep -q "making the snapshot with rsync: iphone_clone = no" "$TMP/logs/ipd.log" && grep -q " (copied with rsync)" "$TMP/logs/ipd.log" && ! grep -q "APFS clone" "$TMP/logs/ipd.log"'
check "idevicebackup2's own lines go to the job log" eval 'grep -q "idevicebackup2: Backup Successful." "$TMP/logs/ipd.log"'
check "idevicebackup2 writes into the working copy" eval '[[ $(tail -n 1 "$FAKE_IDEVICE_LOG") == "idevicebackup2 -u $UDID backup $IDDEST/.iphone-work" ]]'
check "the first snapshot is copied without reading every file first" eval '[[ -s $TMP/rsync-args ]] && ! grep -q -- --checksum "$TMP/rsync-args"'
check "--progress: the app can count rsync's file list" eval '[[ $pout == *"diskdiary-scan: "<1->" list"* && $pout == *" files to consider"* ]]'
check "an unencrypted device is reported once" eval '(( $(grep -c "not encrypted" "$TMP/logs/ipd.log") == 1 ))'
d1=$(readlink "$IDDEST/latest"); sleep 1
rm -f "$TMP/rsync-args"
check "the second direct backup becomes a snapshot" eval 'pout=$(FAKE_RUN=2 dd2 --quiet run --progress ipd 2>/dev/null) && (( $(nsd) == 2 ))'
check "later snapshots compare by checksum" eval 'grep -q -- --checksum "$TMP/rsync-args" && [[ $pout == *"diskdiary-scan: "<1->" checksum"* ]]'
d2=$(readlink "$IDDEST/latest")
check "idevicebackup2 never changes a snapshot" eval '[[ $(<$IDDEST/$d1/Manifest.db) == "backup 1" && $(<$IDDEST/$d2/Manifest.db) == "backup 1"$'"'\n'"'"backup 2" ]]'
check "the working copy shares no file with the snapshots" eval '[[ -z $(comm -12 <(find "$IDDEST/.iphone-work" -type f -exec stat -f %i {} + | sort) <(find "$IDDEST"/2* -type f -exec stat -f %i {} + | sort -u)) ]]'
check "unchanged files are shared between direct snapshots" eval '[[ $(inode "$IDDEST/$d1/00/big") == $(inode "$IDDEST/$d2/00/big") ]]'
check "the unencrypted note is not repeated" eval '(( $(grep -c "not encrypted" "$TMP/logs/ipd.log") == 1 ))'
sleep 1
FAKE_RUN=3 FAKE_DISCONNECT=1 dd2 --quiet run ipd >/dev/null 2>&1; rc=$?
check "a disconnect is a failed run, with no snapshot" eval '(( rc != 0 && $(nsd) == 2 )) && [[ $(jget "$(dd2 history --json -n 1 ipd)" runs.0.code) == iphone_disconnected && ! -d $IDDEST/.inprogress ]]'
FAKE_LOCKED=1 dd2 --quiet run ipd >/dev/null 2>&1
check "a locked iPhone is reported as locked" eval '[[ $(jget "$(dd2 history --json -n 1 ipd)" runs.0.message) == *"the iPhone was locked"* ]] && (( $(nsd) == 2 ))'
check "a disconnect's error line goes to the job log" eval 'grep -q "idevicebackup2: ERROR: Device disconnected" "$TMP/logs/ipd.log"'
check "after a disconnect the next backup works" eval 'FAKE_RUN=4 dd2 --quiet run ipd 2>/dev/null && (( $(nsd) == 3 ))'
check "the older snapshots are still intact" eval '[[ $(<$IDDEST/$d1/Manifest.db) == "backup 1" ]]'
FAKE_USB= FAKE_WIFI=$UDID FAKE_RUN=5 dd2 --quiet run ipd >/dev/null 2>&1
check "a device on Wi-Fi is backed up over the network" eval '[[ $(tail -n 1 "$FAKE_IDEVICE_LOG") == "idevicebackup2 -u $UDID -n backup $IDDEST/.iphone-work" ]]'
check "iphone-devices --json lists connected devices" eval '[[ $(jget "$(dd2 iphone-devices --json)" connected.0.connection) == usb ]]'
check "direct snapshots can be prepared for restore too" eval 'rm -rf "$MS"; dd2 --quiet iphone-restore ipd latest && [[ $(<$IFB/Manifest.db) == *"backup 5" ]]'

print "iPhone: direct mode with APFS clones"
rm -rf "$IDDEST"; sync
print -l "[global]" "notify = no" "log_dir = $TMP/logs" "rsync = $TMP/rsync-wrap" "" "[job ipc]" "kind = iphone" "iphone_mode = direct" \
  "device = $UDID" "dest = $IDDEST" "allow_internal = yes" > "$TMP/cconf"
dc() { PATH=$ROOT/tests/fake-idevice:$PATH "$DD" --config "$TMP/cconf" "$@"; }
freekb() { df -k "$1" | awk 'NR == 2 { print $4 }'; }
# The COUNTS line of snapshot S, and the size of the regular files under DIR.
cline() { awk -v s="$1" '$1 == s' "$IDDEST/.diskdiary-counts"; }
fsum() { find "$1" -type f "${@:2}" -exec stat -f %z {} + | awk '{ s += $1 } END { print s + 0 }'; }
dc init ipc >/dev/null
rm -f "$TMP/rsync-args"; sleep 1; f0=$(freekb "$DSTROOT")
check "on APFS the snapshot is a clone of the working copy" eval 'pout=$(FAKE_RUN=1 FAKE_BIG=30000000 dc --quiet run --progress ipc 2>/dev/null) && (( $(nsd) == 1 )) && grep -q "making the snapshot as an APFS clone of the working copy" "$TMP/logs/ipc.log" && grep -q " (cloned)" "$TMP/logs/ipc.log" && ! grep -qs -- --stats "$TMP/rsync-args"'
sync; sleep 1; f1=$(freekb "$DSTROOT")
check "the clone takes almost no space (30 MB backed up, $(( (f0 - f1) / 1024 )) MB used)" eval '(( f0 - f1 < 40000 ))'
check "--progress: cloning shows files done of the total" eval '[[ $pout == *"diskdiary-phase: Cloning the backup: "*" of "*" files, 100%"* ]]'
c1=$(readlink "$IDDEST/latest")
check "counts: every entry, and all the data is new in the first snapshot" eval '[[ $(cline $c1) == "$c1 $(find "$IDDEST/$c1" | wc -l | tr -d " ") $(fsum "$IDDEST/$c1") "*" clone" ]]'
big1=$(md5 -q "$IDDEST/$c1/00/big"); sleep 1
check "the second snapshot is a clone too" eval 'FAKE_RUN=2 dc --quiet run ipc 2>/dev/null && (( $(nsd) == 2 ))'
c2=$(readlink "$IDDEST/latest")
check "counts: the new data is what changed since the last snapshot" eval '[[ $(cline $c2) == "$c2 "<1->" $(fsum "$IDDEST/$c2" ! -path "*/00/big") "*" clone" ]]'
check "files changed in place in the working copy leave the snapshots alone" eval '[[ $(<$IDDEST/$c1/Manifest.db) == "backup 1" && $(<$IDDEST/$c2/Manifest.db) == "backup 1"$'"'\n'"'"backup 2" && $(<$IDDEST/$c1/ab/changes) == 1 ]]'
print -n XXXX | dd of="$IDDEST/.iphone-work/$UDID/00/big" bs=1 seek=100 count=4 conv=notrunc 2>/dev/null
check "a write into the working copy does not reach the clones" eval '[[ $(md5 -q "$IDDEST/$c1/00/big") == $big1 && $(md5 -q "$IDDEST/$c2/00/big") == $big1 && $(md5 -q "$IDDEST/.iphone-work/$UDID/00/big") != $big1 ]]'
check "changes: the total from the counts, no folders for clones" eval 'j=$(dc changes --json -n 1 ipc) && [[ $(jget "$j" total_kb) == $(( $(fsum "$IDDEST/$c2" ! -path "*/00/big") / 1024 )) && $j == *\"items\":\[\]* && $(jget "$j" note) == *"APFS clones"* && $(dc changes ipc) == *"Sizes by folder are not available"* ]]'
mkdir -p "$IDDEST/.inprogress"; print junk > "$IDDEST/.inprogress/junk"; sleep 1
check "a stopped run's leftover is not in the clone" eval 'FAKE_RUN=3 dc --quiet run ipc 2>/dev/null && (( $(nsd) == 3 )) && [[ ! -e $IDDEST/$(readlink "$IDDEST/latest")/junk ]]'
sleep 1
PATH=$ROOT/tests/fake-idevice:$PATH FAKE_RUN=4 DISKDIARY_TEST_CLONE_DELAY_MS=400 "$DD" --config "$TMP/cconf" run --progress ipc > "$TMP/clone-out" 2>&1 &
cpid=$!
for i in {1..50}; do grep -q "Cloning the backup: " "$TMP/clone-out" && break; sleep 0.2; done
kill -TERM $cpid; wait $cpid; rc=$?
check "stopped while cloning: recorded as stopped, no snapshot" eval '(( rc != 0 && $(nsd) == 3 )) && [[ $(jget "$(dc history --json -n 1 ipc)" runs.0.result) == stopped ]] && grep -q "stopped after .* while cloning" "$TMP/logs/ipc.log" && [[ $(jget "$(dc status --json)" jobs.0.running) == false ]]'
# The stopped run's backup is finished in the working copy: it is saved
# first, without the iPhone and without waiting for min_interval.
st=$(FAKE_USB= dc status --json)
check "a finished backup not saved yet: ready without the iPhone" eval '[[ $(jget "$st" jobs.0.state) == ready && $(jget "$st" jobs.0.resume_pending) == true ]] && [[ $(FAKE_USB= dc status) == *"not saved yet"* ]]'
nib=$(grep -c "^idevicebackup2" "$FAKE_IDEVICE_LOG")
check "it becomes a snapshot without backing up the iPhone again" eval 'FAKE_USB= dc --quiet auto 2>/dev/null && (( $(nsd) == 4 )) && [[ $(<$IDDEST/$(readlink "$IDDEST/latest")/Manifest.db) == *"backup 4" ]] && (( $(grep -c "^idevicebackup2" "$FAKE_IDEVICE_LOG") == nib )) && grep -q "saving it without backing up the iPhone again" "$TMP/logs/ipc.log"'
check "once saved, the job waits for the iPhone again" eval '[[ $(jget "$(FAKE_USB= dc status --json)" jobs.0.state) == waiting ]]'
sleep 1
check "then the next backup asks the iPhone again" eval 'FAKE_RUN=5 dc --quiet run ipc 2>/dev/null && (( $(nsd) == 5 )) && [[ $(<$IDDEST/$(readlink "$IDDEST/latest")/Manifest.db) == *"backup 5" ]] && (( $(grep -c "^idevicebackup2" "$FAKE_IDEVICE_LOG") == nib + 1 ))'
rm -rf "$IDDEST"

# A backup disk that is not APFS: the snapshots are copied with rsync.
readonly HFSVOL="DDTestHfs$$"
hdiutil create -quiet -size 50m -fs HFS+ -volname "$HFSVOL" -type SPARSE "$TMP/$HFSVOL" && hdiutil attach -quiet -nobrowse "$TMP/$HFSVOL.sparseimage"
readonly HDEST=/Volumes/$HFSVOL/backups/iphone
sed "s|^dest = .*|dest = $HDEST|; s|^\[job ipc\]|[job iph]|" "$TMP/cconf" > "$TMP/hconf"
dh() { PATH=$ROOT/tests/fake-idevice:$PATH "$DD" --config "$TMP/hconf" "$@"; }
dh init iph >/dev/null
rm -f "$TMP/rsync-args"
check "on HFS+ the snapshot is copied with rsync" eval 'FAKE_RUN=1 dh --quiet run iph 2>/dev/null && [[ -L $HDEST/latest && $(<$HDEST/latest/Manifest.db) == "backup 1" ]] && grep -q "making the snapshot with rsync: the backup disk is not APFS (hfs)" "$TMP/logs/iph.log" && grep -q -- --stats "$TMP/rsync-args" && ! grep -q " clone$" "$HDEST/.diskdiary-counts"'
hdiutil detach -quiet -force "/Volumes/$HFSVOL"

unset FAKE_USB DISKDIARY_MOBILESYNC DISKDIARY_IPHONE_SETTLE FAKE_IDEVICE_LOG
rm -rf "$IDEST" "$IDDEST" "$MS"

print "photo imports"
readonly PCONF=$TMP/pconf PLOG=$TMP/photos.log PFOLDER=$DSTROOT/photos/iphone
# The fake app: notifications and imports go to PLOG; an import prints a
# phase and FAKE_PH_RESULT as its result line, after FAKE_PH_SLEEP seconds.
print -l '#!/bin/zsh' \
  'case $1 in' \
  '  --notify) print -r -- "notify $2 | $3" >> '"$PLOG"'; exit 0 ;;' \
  '  --import-photos) print -r -- "import $2 config=$DISKDIARY_CONFIG" >> '"$PLOG" \
  '    print "diskdiary-phase: Importing 1 of 2 50%"; print "a line for the log"' \
  '    [[ -n ${FAKE_PH_SLEEP-} ]] && sleep $FAKE_PH_SLEEP' \
  '    [[ -n ${FAKE_PH_RESULT-} ]] && print -r -- "diskdiary-photos-result: $FAKE_PH_RESULT"' \
  '    exit ${FAKE_PH_RC:-0} ;;' \
  'esac' > "$TMP/photoapp"
chmod 755 "$TMP/photoapp"
pconf() { # extra lines for [photos ph]
  print -l "[global]" "notify = yes" "log_dir = $TMP/logs" "" "[job main]" "source = $SRC" "dest = $DEST" "allow_internal = yes" \
    "" "[photos ph]" "folder = $PFOLDER" "$@" > "$PCONF"
}
dp() { DISKDIARY_APP=$TMP/photoapp "$DD" --config "$PCONF" "$@"; }
plog() { [[ -f $PLOG ]] && print -r -- "$(<$PLOG)"; }
export FAKE_PH_RESULT=$'ok\t\t2\t2048\t0\tAnna\'s iPhone\timported 2 photos and videos (2 KB)\t\t2'
pconf
check "a [photos] section loads" eval 'dp check >/dev/null 2>&1'
pst=$(dp status --json)
check "status --json: a photo import is a job of kind photos" eval '[[ $(jget "$pst" jobs.1.kind) == photos && $(jget "$pst" jobs.1.state) == ready && $(jget "$pst" jobs.1.photos.folder) == $PFOLDER && $(jget "$pst" jobs.1.photos.by_year) == false && $(jget "$pst" jobs.1.photos.app) == true ]]'
pconf "by_year = maybe"
check "by_year must be yes or no" eval '! dp check >/dev/null 2>&1'
pconf "device = ../x"
check "a bad device is refused" eval '[[ $(dp check 2>&1) == *"must be the iPhone'"'"'s UDID"* ]]'
pconf "source = /x"
check "a photo import takes no source" eval '[[ $(dp check 2>&1) == *"unknown setting '"'"'source'"'"' in [photos]"* ]]'
print -l "[photos ph]" "by_year = yes" > "$PCONF"
check "a photo import needs a folder" eval '[[ $(dp check 2>&1) == *"'"'"'folder'"'"' is required"* ]]'
print -l "[job ph]" "source = $SRC" "dest = $DEST" "" "[photos ph]" "folder = $PFOLDER" > "$PCONF"
check "names are shared with backup jobs" eval '[[ $(dp check 2>&1) == *"duplicate job '"'"'ph'"'"'"* ]]'
print -l "[job ph]" "kind = photos" "source = $SRC" "dest = $DEST" > "$PCONF"
check "kind = photos in a [job] is refused" eval '[[ $(dp check 2>&1) == *"a photo import is a [photos ph] section"* ]]'
pconf
check "commands for backups refuse a photo import" eval '[[ $(dp list ph 2>&1) == *"is a photo import, not a backup"* && $(dp verify ph 2>&1) == *"not a backup"* && $(dp init ph 2>&1) == *"not a backup"* ]]'
check "list without names leaves photo imports out" eval '[[ $(jget "$(dp list --json)" jobs.1) == "" && $(jget "$(dp list --json)" jobs.0.name) == main ]]'

rm -f "$PLOG"
out=$(dp run --progress ph 2>&1); rc=$?
check "run imports through the app, with the config" eval '(( rc == 0 )) && [[ $(plog) == "import ph config=$PCONF"* && -d $PFOLDER ]]'
check "--progress passes the import's phase on" eval '[[ $out == *"diskdiary-phase: Importing 1 of 2 50%"* ]]'
check "a finished import is notified" eval '[[ $(plog) == *"notify DiskDiary: ph | Imported 2 photos and videos (2 KB) from Anna'"'"'s iPhone."* ]]'
check "the history records the import" eval '[[ $(jget "$(dp history --json -n 1 ph)" runs.0.result) == ok && $(jget "$(dp history --json -n 1 ph)" runs.0.message) == "imported 2 photos and videos (2 KB)" ]]'
check "the import's other output goes to the log" eval '[[ $(<$TMP/logs/ph.log) == *"import: a line for the log"* ]]'
pst=$(dp status --json)
check "status --json shows the device name and the count" eval '[[ $(jget "$pst" jobs.1.photos.device_name) == "Anna'"'"'s iPhone" && $(jget "$pst" jobs.1.photos.imported) == 2 && $(jget "$pst" jobs.1.last_result.result) == ok ]]'
check "status shows the photo import" eval '[[ $(dp status) == *"photos ph: \"Anna'"'"'s iPhone\" any iPhone -> $PFOLDER"*"2 item(s) imported"* ]]'
rm -f "$PLOG"
dp auto >/dev/null 2>&1
check "auto waits min_interval after an import" eval '[[ $(plog) != *"import ph"* ]]'

pconf "min_interval = 0"
rm -f "$PLOG"
FAKE_PH_RESULT=$'waiting\tphotos_not_connected\t0\t0\t0\t\tno iPhone is connected by cable\t\t0' dp auto >/dev/null 2>&1
check "auto with no iPhone connected is silent" eval '[[ $(plog) == "import ph"* && $(plog) != *notify* && $(jget "$(dp history --json -n 1 ph)" runs.0.result) == ok ]]'
out=$(FAKE_PH_RESULT=$'waiting\tphotos_not_connected\t0\t0\t0\t\tno iPhone is connected by cable\t\t0' dp run ph 2>&1); rc=$?
check "run with no iPhone connected is skipped and says why" eval '(( rc != 0 )) && [[ $out == *"no iPhone is connected by cable"* && $(jget "$(dp history --json -n 1 ph)" runs.0.code) == photos_not_connected ]]'
rm -f "$PLOG"
for i in 1 2; do FAKE_PH_RESULT=$'waiting\tphotos_locked\t0\t0\t0\tAnna\tUnlock the iPhone and tap Trust\t\t0' dp auto >/dev/null 2>&1; done
check "a locked iPhone is notified once" eval '[[ ${#${(M)${(f)"$(plog)"}:#notify*Unlock the iPhone*}} == 1 ]]'
rm -f "$PLOG"
out=$(FAKE_PH_RESULT=$'warnings\tphotos_partial\t1\t10\t0\tAnna\timported 1 photo or video (10 bytes); 1 could not be copied (first: IMG_2.HEIC: error)\tThe photos arrive as JPEG.\t1' dp run ph 2>&1)
check "warnings are recorded and notified" eval '[[ $(jget "$(dp history --json -n 1 ph)" runs.0.result) == warnings && $(plog) == *"finished with warnings from Anna: imported 1"* ]]'
check "the import's note is in status" eval '[[ $(jget "$(dp status --json)" jobs.1.photos.note) == "The photos arrive as JPEG." ]]'
rm -f "$PLOG"
FAKE_PH_RESULT=$'failed\tphotos_failed\t0\t0\t0\t\tcannot write to the folder\t\t0' dp run ph >/dev/null 2>&1
check "a failed import is recorded and notified" eval '[[ $(jget "$(dp history --json -n 1 ph)" runs.0.result) == failed && $(plog) == *"Photo import FAILED: cannot write to the folder"* ]]'
check "doctor reports a failed import" eval '[[ $(dp doctor --json) == *"The last photo import failed"* ]]'
FAKE_PH_RESULT= FAKE_PH_RC=6 dp run ph >/dev/null 2>&1
check "an import that ends without a result fails" eval '[[ $(jget "$(dp history --json -n 1 ph)" runs.0.message) == "the import ended unexpectedly (code 6): a line for the log" ]]'

FAKE_PH_SLEEP=30 dp run ph >/dev/null 2>&1 &
prun=$!
for i in {1..40}; do [[ $(jget "$(dp status --json)" jobs.1.running) == true ]] && break; sleep 0.25; done
check "a running import shows as running" eval '[[ $(jget "$(dp status --json)" jobs.1.state) == running ]]'
check "a second import waits for the first" eval '[[ $(dp run ph 2>&1) == *"an import is already running"* ]]'
dp stop ph >/dev/null 2>&1
wait $prun 2>/dev/null
check "stop ends the import and records it" eval '[[ $(jget "$(dp history --json -n 1 ph)" runs.0.result) == stopped && -z $(pgrep -f "photoapp --import-photos") && ! -d $PFOLDER/.diskdiary.lock ]]'

pst=$("$DD" --config "$PCONF" status --json 2>/dev/null)
check "without the app a photo import is an error" eval '[[ $(env -u DISKDIARY_APP "$DD" --config "$PCONF" status --json | plutil -extract jobs.1.reason_code raw -o - -) == no_app ]]'
pconf "folder = /Volumes/NoSuchDisk$$/Photos"
rm -f "$PLOG"
check "auto waits quietly for the photos disk" eval 'test -z "$(dp auto 2>&1)" && [[ $(plog) != *import* && $(jget "$(dp status --json)" jobs.1.state) == unavailable ]]'
check "nothing is created in /Volumes" test ! -e "/Volumes/NoSuchDisk$$"
unset FAKE_PH_RESULT
rm -rf "$DSTROOT/photos"

print "rsync output"
# gconf LINES...: write_conf with these lines added to [global].
gconf() { write_conf; { print -r -- "[global]"; print -rl -- "$@"; sed 1d "$CONF"; } > "$CONF.n" && mv -f -- "$CONF.n" "$CONF"; }
RLOG=$TMP/logs/rsync/main.log
gconf "rsync_log = maybe"
check "rsync_log must be yes or no" eval '! dd_ check >/dev/null 2>&1'
gconf "rsync_log_mb = lots"
check "rsync_log_mb must be a number" eval '! dd_ check >/dev/null 2>&1'
write_conf
rm -rf -- "$TMP/logs/rsync"
print one > "$SRC/rlog-a.txt"
dd_ --quiet run main >/dev/null 2>&1
check "no rsync log unless rsync_log = yes" test ! -e "$RLOG"
gconf "rsync_log = yes"
print two > "$SRC/rlog-b.txt"
dd_ --quiet run main >/dev/null 2>&1
check "rsync_log keeps what rsync copied" eval '[[ $(<$RLOG) == *">f+++++++++ rlog-b.txt"* ]]'
check "rsync_log lists only what changed" eval '[[ $(<$RLOG) != *"rlog-a.txt"* ]]'
check "rsync_log keeps rsync's statistics" grep -q 'Number of files: ' "$RLOG"
check "the snapshot's file count is still saved" grep -q "^$(snaps | tail -1) " "$DEST/.diskdiary-counts"
check "the job log has no file list" eval '[[ $(<$TMP/logs/main.log) != *rlog-b.txt* ]]'
print three > "$SRC/rlog-c.txt"
dd_ --quiet run main >/dev/null 2>&1
check "each backup replaces the rsync log" eval '[[ $(<$RLOG) == *rlog-c.txt* && $(<$RLOG) != *rlog-b.txt* ]]'
gconf "rsync_log = yes" "rsync_log_mb = 1"
mkdir -p "$SRC/rlog-many"
long=$(printf "n%.0s" {1..200})
for i in {1..5000}; do : > "$SRC/rlog-many/$long$i"; done
dd_ --quiet run main >/dev/null 2>&1
rsz=$(stat -f %z -- "$RLOG")
check "rsync_log_mb caps the rsync log" eval '(( rsz <= 1048576 + 200 && rsz > 900000 ))'
check "the capped log says so and keeps the end" eval '[[ $(head -1 $RLOG) == *"keeps the last 1 MB"* && $(tail -1 $RLOG) == *"total size is"* ]]'
check "the capped log starts at a line" eval '[[ $(sed -n 2p $RLOG) == 20[0-9][0-9]/* ]]'
rm -rf -- "$SRC/rlog-many"
write_conf
dd_ --quiet run --accept-shrink main >/dev/null 2>&1
print four > "$SRC/rlog-d.txt"
out=$(dd_ run -v main 2>&1)
check "run -v lists what rsync copies" eval '[[ $out == *">f+++++++++ rlog-d.txt"* ]]'
check "run -v still makes a snapshot" eval '[[ $out == *"snapshot "*" completed"* ]]'
rm -f -- "$SRC"/rlog-?.txt

print "a disk that does not answer"
print -l '#!/bin/zsh' 'exec sleep 30' > "$TMP/slow-diskutil"; chmod +x "$TMP/slow-diskutil"
slow() { DISKDIARY_DISKUTIL=$TMP/slow-diskutil DISKDIARY_DISKUTIL_TIMEOUT=1 "$@"; }
t0=$SECONDS; st=$(slow dd_ status --json); t1=$SECONDS
check "status --json does not wait for a disk that does not answer" eval '(( t1 - t0 < 15 ))'
check "status --json: the disk is not responding" eval '[[ $(jget "$st" jobs.0.state) == unavailable && $(jget "$st" jobs.0.reason_code) == disk_not_responding ]]'
check "no backup to a disk that does not answer" eval 'n=$(nsnaps); out=$(slow dd_ run main 2>&1); (( $? != 0 )) && [[ $out == *"is not responding"* && $(nsnaps) == $n ]]'
check "status --json: the disk answers again" test "$(jget "$(dd_ status --json)" jobs.0.state)" != unavailable

print "eject"
mkdir -p "$DSTROOT/backups/other/.diskdiary.lock"
zsh -c 'exec -a diskdiary sleep 60' & holder=$!
sleep 0.2; print $holder > "$DSTROOT/backups/other/.diskdiary.lock/pid"
print -l "" "[job other]" "source = $SRC" "dest = $DSTROOT/backups/other" "allow_internal = yes" >> "$CONF"
check "no eject while another job uses the disk" eval 'out=$(dd_ --quiet run --eject main 2>&1); (( $? != 0 )) && [[ $out == *"not ejecting $DSTROOT: other is still using it"* && -d $DEST ]]'
kill $holder 2>/dev/null; wait $holder 2>/dev/null
rm -rf "$DSTROOT/backups/other"
write_conf "rsync_options = --no-such-option"
check "no eject after a failed backup" eval 'out=$(dd_ --quiet run --eject main 2>&1); (( $? != 0 )) && [[ $out == *"not ejecting $DSTROOT: a backup to it did not finish"* && -d $DEST ]]'
write_conf
check "run --eject ejects the backup disk" eval 'out=$(dd_ run --eject main 2>&1) && [[ $out == *"ejected $DSTROOT"* && ! -d $DSTROOT ]]'

print "disconnected destination"
[[ -d $DSTROOT ]] && hdiutil detach -quiet "$DSTROOT"
check "auto is silent and succeeds" eval 'test -z "$(dd_ auto 2>&1)"'
check "manual run fails and reports missing destination" eval 'out=$(dd_ run main 2>&1); (( $? != 0 )) && [[ $out == *"destination not available"* ]]'
check "nothing created in /Volumes" test ! -e "$DSTROOT"
st=$(dd_ status --json)
check "status --json: destination missing" eval '[[ $(jget "$st" jobs.0.state) == unavailable && $(jget "$st" jobs.0.reason_code) == dest_missing && $(jget "$st" jobs.0.dest_available) == false ]]'
check "list --json: destination not available" test "$(jget "$(dd_ list --json)" jobs.0.available)" = false

for f in $ROOT/tests/sec-*.zsh(N); do source $f; done
check "the tests wrote nothing into the real log folder" eval '! grep -rqs -e "$SRCVOL" -e "$DSTVOL" ~/Library/Logs/diskdiary'

print ""
print "passed: $PASS  failed: $FAIL"
(( FAIL == 0 ))
