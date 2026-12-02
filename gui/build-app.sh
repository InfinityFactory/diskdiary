#!/bin/zsh
# Build DiskDiary.app (menu-bar app) with the Swift command-line tools.
# Usage: gui/build-app.sh [--universal] [--open]
# Output: gui/build/DiskDiary.app (contains the diskdiary command in
# Contents/Resources)
#
# --universal builds for Apple Silicon and Intel (arm64 + x86_64), as the
# release zip is; without it, only for this Mac's architecture (faster).
# Works with only the Command Line Tools installed (no Xcode needed).

emulate -R zsh
setopt err_exit pipe_fail no_unset

readonly GUI=${0:A:h}
readonly ROOT=${GUI:h}
readonly OUT=$GUI/build
readonly APP=$OUT/DiskDiary.app

universal=0 open_app=0
for a in "$@"; do
  case $a in
    --universal) universal=1 ;;
    --open) open_app=1 ;;
    *) print -u2 "usage: build-app.sh [--universal] [--open]"; exit 2 ;;
  esac
done
typeset -a arch=()
(( universal )) && arch=(--arch arm64 --arch x86_64)
# DD_TESTHOOKS=1: a test build, for gui/selftest.zsh (stand-ins and test
# overrides compiled in; `diskdiary version` says "test build"). Never hand one out.
typeset -a hooks=()
[[ ${DD_TESTHOOKS-} == 1 ]] && hooks=(-Xswiftc -DDD_TESTHOOKS)

cd "$GUI"

# The macOS 27 SDK turns SwiftUI's @State into a macro whose compiler plugin
# ships only with Xcode. Without Xcode, build against the newest macOS 26 SDK.
if [[ -z ${SDKROOT-} && $(xcode-select -p 2>/dev/null) == */CommandLineTools ]]; then
  # Newest first: 26.x by numeric version, then a plain MacOSX26.sdk.
  sdks=( /Library/Developer/CommandLineTools/SDKs/MacOSX26.<->*.sdk(NnOn) /Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk(N) )
  (( ${#sdks} )) && export SDKROOT=${sdks[1]}
fi
print "SDK: ${SDKROOT:-default}"

print "building${arch:+ (universal: arm64 + x86_64)}..."
# pipe_fail: the pipeline fails when swift build does (grep finding no line is fine).
swift build -c release $arch $hooks 2>&1 | { grep -v "ld: warning: search path" || true; } || { print "build failed"; exit 1; }
readonly BIN=$(swift build -c release $arch $hooks --show-bin-path)

print "core checks..."
"$BIN/core-checks" | tail -n 1

version=$(sed -n 's/^public let ddVersion = "\(.*\)"$/\1/p' "$GUI/Sources/DiskdiaryEngine/Version.swift")
[[ -n $version ]] || { print "cannot read ddVersion from Sources/DiskdiaryEngine/Version.swift"; exit 1; }

print "assembling $APP..."
rm -rf -- "$APP" "$OUT/diskdiary.app"   # also the name used before 0.1.0
mkdir -p -- "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp -- "$BIN/Diskdiary" "$APP/Contents/MacOS/DiskDiary"
if (( universal )); then
  archs=$(lipo -archs "$APP/Contents/MacOS/DiskDiary")
  [[ $archs == *arm64* && $archs == *x86_64* ]] || { print "not a universal binary: $archs"; exit 1; }
  print "architectures: $archs"
fi
cp -- "$BIN/diskdiary-cli" "$APP/Contents/Resources/diskdiary"
chmod 755 "$APP/Contents/Resources/diskdiary"
if (( universal )); then
  archs=$(lipo -archs "$APP/Contents/Resources/diskdiary")
  [[ $archs == *arm64* && $archs == *x86_64* ]] || { print "the diskdiary command is not universal: $archs"; exit 1; }
fi
# Without debug symbols: they hold the full paths of the sources and object
# files on the Mac that built the app (/Users/NAME/...), which don't belong
# in a release. Function names stay, so crash reports remain readable.
for bin in "$APP/Contents/MacOS/DiskDiary" "$APP/Contents/Resources/diskdiary"; do
  # strip warns that it invalidates the linker's signature; the app is signed below.
  strip -S "$bin" 2>/dev/null || { print "cannot strip $bin"; exit 1; }
  for private in "$ROOT" "$HOME"; do
    if strings -a - "$bin" | grep -qF -- "$private"; then
      print "${bin:t} still contains the path $private"
      exit 1
    fi
  done
done
cp -- "$GUI/Support/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
# Menu-bar icons (template images, 1x and 2x): gui/make-menubar-icon.sh.
cp -- "$GUI"/Support/MenuBar/menubar-*.png "$APP/Contents/Resources/"
# Build number: commits on the current branch, so every build handed out
# is told apart even within one version. Outside a git clone, 0.
build=$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || print 0)
sed -e "s/@VERSION@/$version/g" -e "s/@BUILD@/$build/g" "$GUI/Support/Info.plist" > "$APP/Contents/Info.plist"
plutil -lint -s "$APP/Contents/Info.plist"

# Ad-hoc signature: enough to run locally and to register as a login item.
# Hardened runtime: no other code can be loaded into the app (it may hold
# Full Disk Access). The diskdiary command inside is signed first, the same
# way, so that it carries a real signature (not only the linker's) and the
# bundle's seal covers that signed copy; codesign signs paths in order.
codesign --force --sign - --options runtime --timestamp=none \
  "$APP/Contents/Resources/diskdiary" "$APP"
codesign --verify --strict --deep "$APP"

print "done: $APP (diskdiary $version, build $build)"
(( open_app )) && open "$APP"
exit 0
