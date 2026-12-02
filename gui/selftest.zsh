#!/bin/zsh
# End-to-end self-test of the menu-bar app on throwaway APFS disk images.
# Usage: gui/selftest.zsh [--keep | --shots DIR]
#   --keep        also leave every screen open in its own window (quit the app to finish)
#   --shots DIR   save a PNG of every screen into DIR, drawn off screen
# Build a test build first: DD_TESTHOOKS=1 gui/build-app.sh. Nothing outside the temporary images and a
# temporary config is touched.

emulate -R zsh
setopt pipe_fail no_unset

readonly GUI=${0:A:h}
readonly APPBIN=$GUI/build/DiskDiary.app/Contents/MacOS/DiskDiary
readonly TMP=$(mktemp -d -t diskdiary-guitest)
readonly SRC=/Volumes/DDGuiSrc$$ DST=/Volumes/DDGuiDst$$ KEEP=/Volumes/DDGuiKeep$$

[[ -x $APPBIN ]] || { print "build the app first: DD_TESTHOOKS=1 gui/build-app.sh"; exit 1; }
# The self-test exists only in a test build of the app.
if [[ $($GUI/build/DiskDiary.app/Contents/Resources/diskdiary --version 2>/dev/null) != *"test build"* ]]; then
  print "the app in gui/build was built without test hooks, so it has no self-test."
  print "build a test build first: DD_TESTHOOKS=1 gui/build-app.sh"
  exit 1
fi

cleanup() {
  for v in $SRC $DST $KEEP; do hdiutil detach -force "$v" >/dev/null 2>&1; done
  rm -rf -- "$TMP"
}
trap cleanup EXIT

for v in $SRC $DST $KEEP; do
  hdiutil create -quiet -size 300m -fs APFS -volname ${v:t} -type SPARSE "$TMP/${v:t}" || exit 1
  hdiutil attach -quiet -nobrowse "$TMP/${v:t}.sparseimage" || exit 1
done
mkdir -p "$SRC/photos" "$SRC/docs"
head -c 60000000 /dev/urandom > "$SRC/photos/big.bin"
print hello > "$SRC/docs/a.txt"

cat > "$TMP/config" <<EOF
# self-test config
[global]
notify = no
rsync_log = yes
log_dir = $TMP/logs

# the job under test (slowed down so it can be stopped)
[job photos]
source = $SRC
dest = $DST/diskdiary/photos
allow_internal = yes
rsync_options = --bwlimit=4000

# a job whose backup disk is not connected
[job archive]
source = $SRC/docs
dest = /Volumes/DDGuiMissing$$/diskdiary/archive

[keepalive keep]
volume = $KEEP
EOF

# A Finder backup of an iPhone, for the iPhone job the self-test adds.
readonly UDID=00008110-00AA11BB22CC33DD
readonly MS=$TMP/MobileSync
mkdir -p "$MS/Backup/$UDID/00"
pl() { print -r -- '<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict>'"$1"'</dict></plist>'; }
pl "<key>SnapshotState</key><string>finished</string><key>Date</key><date>2026-11-01T10:00:00Z</date>" > "$MS/Backup/$UDID/Status.plist"
pl "<key>Device Name</key><string>Self-test iPhone</string><key>Product Type</key><string>iPhone15,2</string><key>Last Backup Date</key><date>2026-11-01T10:00:00Z</date>" > "$MS/Backup/$UDID/Info.plist"
pl "<key>IsEncrypted</key><false/>" > "$MS/Backup/$UDID/Manifest.plist"
print manifest > "$MS/Backup/$UDID/Manifest.db"
head -c 20000000 /dev/urandom > "$MS/Backup/$UDID/00/media"
export DISKDIARY_MOBILESYNC=$MS DISKDIARY_IPHONE_SETTLE=1 DISKDIARY_SELFTEST_IPHONE=$UDID

# A fake iPhone for the photo import the self-test adds: a Live Photo pair and a photo.
readonly PHOTODEV=$TMP/photo-device
mkdir -p "$PHOTODEV/100APPLE"
head -c 300000 /dev/urandom > "$PHOTODEV/100APPLE/IMG_0001.HEIC"
head -c 900000 /dev/urandom > "$PHOTODEV/100APPLE/IMG_0001.MOV"
head -c 200000 /dev/urandom > "$PHOTODEV/100APPLE/IMG_0002.HEIC"
touch -t 202605011200 "$PHOTODEV/100APPLE/IMG_0001.HEIC" "$PHOTODEV/100APPLE/IMG_0001.MOV"
touch -t 202605021200 "$PHOTODEV/100APPLE/IMG_0002.HEIC"
export DISKDIARY_PHOTOS_FAKE_DEVICE=$PHOTODEV DISKDIARY_PHOTOS_FAKE_NAME="Self-test iPhone"

# launchd agents: a temporary agents folder and a stand-in launchctl, so the
# self-test never rewrites, loads or unloads the real ones (it once replaced
# the user's keepalive agent with one pointing to this temporary config).
mkdir -p "$TMP/shim" "$TMP/agents" "$TMP/lstate"
cat > "$TMP/shim/launchctl" <<SHIM
#!/bin/zsh
case \$1 in
  print) [[ -f "$TMP/lstate/\${2:t}" ]] ;;
  bootstrap) touch "$TMP/lstate/\${\${3:t}%.plist}" ;;
  bootout) rm -f "$TMP/lstate/\${2:t}" ;;
  *) exit 0 ;;
esac
SHIM
chmod 755 "$TMP/shim/launchctl"
export DISKDIARY_AGENTS_DIR=$TMP/agents DISKDIARY_SELFTEST_PATH=$TMP/shim

# What the real agents look like now, to check nothing touched them.
real_agents() {
  local f
  for f in ~/Library/LaunchAgents/local.diskdiary.*.plist(N); do print -r -- "$f $(shasum < $f)"; done
  launchctl list 2>/dev/null | awk '$3 ~ /^local\.diskdiary\./ { print $3 }' | sort
}
readonly AGENTS_BEFORE=$(real_agents)

print "running the app self-test..."
if [[ ${1-} == --keep ]]; then
  DISKDIARY_SELFTEST=1 DISKDIARY_SELFTEST_KEEP=1 "$APPBIN" -configPath "$TMP/config"
elif [[ ${1-} == --shots ]]; then
  [[ -n ${2-} ]] || { print "usage: selftest.zsh --shots DIR"; exit 2; }
  mkdir -p -- "$2"
  DISKDIARY_SELFTEST=1 DISKDIARY_SELFTEST_SHOTS=${2:A} "$APPBIN" -configPath "$TMP/config"
else
  DISKDIARY_SELFTEST=1 "$APPBIN" -configPath "$TMP/config"
fi
rc=$?
if [[ $(real_agents) != "$AGENTS_BEFORE" ]]; then
  print "FAIL  the self-test changed the real launchd agents"
  exit 1
fi
print "  ok    the real launchd agents were not touched"
exit $rc
