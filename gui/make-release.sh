#!/bin/zsh
# Build the menu-bar app and package it for a GitHub release:
# gui/build/diskdiary-VERSION.zip plus its SHA-256 checksum.
emulate -L zsh
setopt err_exit no_unset pipe_fail

cd "${0:A:h}"
# Universal, so the zip also runs on Intel Macs with macOS 26.
./build-app.sh --universal
# A test build (DD_TESTHOOKS=1) lets other programs steer the app: never release one.
if [[ $(build/DiskDiary.app/Contents/Resources/diskdiary --version) == *"test build"* ]]; then
  print -u2 "this is a test build (DD_TESTHOOKS): unset DD_TESTHOOKS and run make-release.sh again"
  exit 1
fi
readonly VERSION=$(build/DiskDiary.app/Contents/Resources/diskdiary --version | awk '{print $2}')
# A version is handed out once: if it is already tagged on another commit,
# raise ddVersion in Sources/DiskdiaryEngine/Version.swift and add a
# CHANGELOG entry first.
if tagged=$(git rev-parse -q --verify "refs/tags/v$VERSION^{commit}" 2>/dev/null) \
   && [[ $tagged != $(git rev-parse HEAD) ]]; then
  print -u2 "version $VERSION was already released (tag v$VERSION, ${tagged[1,7]}): raise the version"
  exit 1
fi
[[ -z $(git status --porcelain -uno 2>/dev/null) ]] || print -u2 "warning: uncommitted changes are in this build"
readonly ZIP=build/diskdiary-$VERSION.zip
rm -f -- "$ZIP" "$ZIP.sha256"
# Without resource forks and extended attributes (com.apple.provenance,
# quarantine): ditto would store them as ._ files inside the zip.
# In UTC: a zip stores each file's time twice, as local time and as UTC, and
# the difference between the two is the time zone of the Mac that made it.
TZ=UTC ditto -c -k --norsrc --noextattr --noqtn --keepParent build/DiskDiary.app "$ZIP"
# The zip must hold the app and nothing else.
if unzip -Z1 "$ZIP" | grep -qE '(^|/)(\._|__MACOSX/|\.DS_Store$)'; then
  print -u2 "the zip holds Finder metadata files (._*, __MACOSX, .DS_Store)"
  exit 1
fi
(cd build && shasum -a 256 -- "${ZIP:t}" > "${ZIP:t}.sha256")
print -r -- "release: ${ZIP:A}"
cat -- "$ZIP.sha256"

# The source tarball for the Homebrew formula. It is attached to the GitHub
# release, so its checksum is known here, before anything is published
# (the archive GitHub makes of a tag is only known after the push).
readonly SRC_TGZ=$PWD/build/diskdiary-$VERSION-source.tar.gz
git -C .. archive --format=tar.gz --prefix="diskdiary-$VERSION/" -o "$SRC_TGZ" HEAD
(cd build && shasum -a 256 -- "${SRC_TGZ:t}" > "${SRC_TGZ:t}.sha256")
readonly SRC_SHA=$(cut -d ' ' -f 1 < "$SRC_TGZ.sha256")
readonly FORMULA=${PWD:h}/packaging/homebrew/diskdiary.rb   # PWD is gui/ (cd above)
sed -i '' \
  -e "s|^  url \".*\"\$|  url \"https://github.com/InfinityFactory/diskdiary/releases/download/v$VERSION/${SRC_TGZ:t}\"|" \
  -e "s|^  sha256 \".*\"\$|  sha256 \"$SRC_SHA\"|" "$FORMULA"
print -r -- "source: $SRC_TGZ"
cat -- "$SRC_TGZ.sha256"
print -r -- "formula updated: $FORMULA (commit it, then copy it to the tap)"
