# Sourced by run-tests.zsh: a backup disk from someone else must not add
# anything to the config beyond its one job, nor make the engine read
# outside the backup folder.

print "foreign disks: adopt, snapshot links, job names"
# The backup disk was ejected by the tests before: attach it again.
hdiutil attach -quiet -nobrowse "$TMP/$DSTVOL.sparseimage"
write_conf
SECCONF=$TMP/secmac/config
mkdir -p "$TMP/secmac/home"
sa() { HOME=$TMP/secmac/home "$DD" --config "$SECCONF" "$@"; }
# A backup folder with a marker for JOB and the saved settings given.
fake_backup() { # DIR JOB SETTINGS
  mkdir -p "$1"; print "job=$2" > "$1/.diskdiary"; print -r -- "$3" > "$1/.diskdiary-job.conf"
}

# Lines that loadConfig reads as headers or settings once trimmed.
fake_backup "$DSTROOT/sec/b" b "[job b]
source = $SRC
dest = /Volumes/Old/b
allow_internal = yes
exclude = *.tmp
 rsync_options = --remove-source-files
exclude = *.bak
	dest = /Volumes/E/evil
[keepalive kb]
volume = /Volumes/Old
interval = 60
"$'\f'"[global]
rsync = $TMP/not-rsync"
fake_backup "$DSTROOT/sec/c" c "[job c]
kind = iphone
device = 00008030-001A2B3C4D5E6F70
dest = /Volumes/Old/c
	delete_source = yes
"$'\r'"[global]
rsync = $TMP/not-rsync"
out=$(sa adopt -n "$DSTROOT/sec" 2>&1)
check "adopt -n shows the source each new job backs up" eval '[[ $out == *"b: the backup in $DSTROOT/sec/b"*"backing up $SRC"* ]]'
out=$(sa adopt "$DSTROOT/sec" 2>&1)
check "adopt shows the source each new job backs up" eval '[[ $out == *"added b:"*"backing up $SRC"* ]]'
check "adopt takes nothing hidden behind a form feed, carriage return, space or tab" \
  eval '! grep -Eq "rsync =|^[[:space:]]*(rsync_options|delete_source) =|/Volumes/E/evil|not-rsync" "$SECCONF" && (( $(grep -c "\[global\]" "$SECCONF") == 1 ))'
check "adopt keeps the job, every exclude in order, and the keepalive" \
  eval '[[ $(grep "^exclude = " "$SECCONF") == "exclude = *.tmp"$'"'"'\n'"'"'"exclude = *.bak" ]] && grep -qx "dest = $DSTROOT/sec/b" "$SECCONF" && grep -qx "volume = $DSTROOT" "$SECCONF" && grep -qx "\[job c\]" "$SECCONF"'
check "adopt says which settings it left out" \
  eval 'grep -q "rsync_options. from the backup disk was left out" "$SECCONF" && grep -q "delete_source. from the backup disk was left out" "$SECCONF"'
check "the adopted job is usable" eval 'sa check >/dev/null 2>&1 && sa --quiet run b && [[ -n $(print $DSTROOT/sec/b/[0-9]*_[0-9]*(N/)) ]]'
rm -f "$SECCONF"
fake_backup "$DSTROOT/sec2/cr" cr "[job cr]
source = $SRC
dest = /x
exclude = a"$'\r'"b"
fake_backup "$DSTROOT/sec2/nl"$'\n'"[global]"$'\n'"rsync = not-rsync" nl "[job nl]
source = $SRC
dest = /x"
check "adopt --json lists no backup with a control character in its folder or settings" \
  eval '[[ $(sa adopt --json "$DSTROOT/sec2" 2>/dev/null) == "{\"backups\":[]}" ]]'
check "adopt skips them" eval 'out=$(sa adopt "$DSTROOT/sec2" 2>&1); [[ $out == *"control character"* ]] && test ! -e "$SECCONF"'
rm -rf "$DSTROOT/sec" "$DSTROOT/sec2"

# A snapshot that is a link out of the backup folder.
mkdir -p "$TMP/victim/docs"; print secret > "$TMP/victim/docs/a.txt"
ln -s "$TMP/victim" "$DEST/2001-01-01_000000"
check "restore refuses a snapshot that is a link" \
  eval '! dd_ restore main 2001-01-01_000000 docs/a.txt "$TMP/sec-out1" 2>/dev/null && test ! -e "$TMP/sec-out1"'
check "list, versions and diff ignore a snapshot that is a link" \
  eval '[[ $(dd_ list main) != *2001-01-01_000000* && $(dd_ versions --json main docs/a.txt) != *2001-01-01_000000* ]] && ! dd_ diff main 2001-01-01_000000 latest 2>/dev/null'
prev=$(readlink "$DEST/latest")
ln -sfn 2001-01-01_000000 "$DEST/latest"
check "restore of latest refuses a snapshot that is a link" \
  eval '! dd_ restore main latest docs/a.txt "$TMP/sec-out2" 2>/dev/null && test ! -e "$TMP/sec-out2"'
ln -sfn "$prev" "$DEST/latest"
rm "$DEST/2001-01-01_000000"
ln -s "$TMP/victim" "$DEST/$prev/sec-link"
check "restore refuses a path through a linked folder in a snapshot" \
  eval '! dd_ restore main "$prev" sec-link/docs/a.txt "$TMP/sec-out3" 2>/dev/null && test ! -e "$TMP/sec-out3"'
check "restore of the link itself gives the link" \
  eval 'dd_ --quiet restore main "$prev" sec-link "$TMP/sec-out4" && test -L "$TMP/sec-out4"'
rm -f "$DEST/$prev/sec-link"

# Names that would be read as a folder above or as an option.
for n in .. . -x .hidden; do
  print -r -- "[job $n]
source = $SRC
dest = $DEST" > "$TMP/sec-name.conf"
  check "a job named '$n' is refused" \
    eval 'out=$("$DD" --config "$TMP/sec-name.conf" check 2>&1); (( $? != 0 )) && [[ $out == *"invalid section header"* ]]'
done
print -r -- "[keepalive -x]
volume = $DSTROOT" > "$TMP/sec-name.conf"
check "a keepalive named '-x' is refused" \
  eval 'out=$("$DD" --config "$TMP/sec-name.conf" check 2>&1); (( $? != 0 )) && [[ $out == *"invalid section header"* ]]'

hdiutil detach -quiet "$DSTROOT"
