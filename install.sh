#!/bin/zsh
# Build DiskDiary.app on this Mac and install it in /Applications.
#
#   curl -fsSL https://raw.githubusercontent.com/InfinityFactory/diskdiary/main/install.sh | zsh
#
# The app is built from source with Apple's Command Line Tools and signed
# with a personal certificate that only lives on this Mac (see
# gui/sign-local.sh): no Apple developer account, and macOS does not block
# an app built locally. Run it again to update.
#
# Options:
#   --source DIR   build from this source folder instead of downloading
#   --ref REF      download this tag or branch (default: the latest release)
#   --dest DIR     install into DIR (default: /Applications)
#   --no-sign      keep the ad-hoc signature (Full Disk Access must then be
#                  granted again after every update)

emulate -R zsh
setopt err_exit pipe_fail no_unset

# Everything runs inside main, with stdin from /dev/null: when the script
# is piped into zsh, no command can swallow the rest of it.
main() {
  # Nothing built or installed here may be writable by group or others:
  # whoever could change a file inside the app could run code as DiskDiary
  # (an app that may hold Full Disk Access).
  umask 022
  readonly REPO=InfinityFactory/diskdiary
  src= ref= dest=/Applications sign=1
  while (( $# )); do
    case $1 in
      --source) src=${2:?--source needs a folder}; shift 2 ;;
      --ref) ref=${2:?--ref needs a tag or branch}; shift 2 ;;
      --dest) dest=${2:?--dest needs a folder}; shift 2 ;;
      --no-sign) sign=0; shift ;;
      -h|--help) sed -n '2,17p' "$self" 2>/dev/null | sed 's/^# \{0,1\}//'; exit 0 ;;
      *) print -u2 "install.sh: unknown option $1"; exit 2 ;;
    esac
  done

  say()  { print -r -- "==> $*"; }
  fail() { print -u2 -r -- "install.sh: $*"; exit 1; }

  # ---- requirements
  [[ $(uname -s) == Darwin ]] || fail "DiskDiary runs on macOS only"
  major=$(sw_vers -productVersion | cut -d. -f1)
  (( major >= 26 )) || fail "DiskDiary needs macOS 26 or later (this Mac has $(sw_vers -productVersion))."

  if ! xcode-select -p >/dev/null 2>&1 || ! command -v swift >/dev/null; then
    say "Apple's Command Line Tools are needed to build the app."
    xcode-select --install 2>/dev/null || true
    fail "finish installing the Command Line Tools in the window that opened, then run this again."
  fi

  rsync_ok=0
  for c in /opt/homebrew/bin/rsync /usr/local/bin/rsync; do
    [[ -x $c && $("$c" --version 2>/dev/null) == *"version 3."* ]] && rsync_ok=1
  done

  # ---- source
  work=$(mktemp -d)
  trap 'rm -rf -- "$work"' EXIT
  if [[ -n $src ]]; then
    [[ -f $src/gui/Package.swift && -f $src/gui/build-app.sh ]] || fail "$src is not a diskdiary source folder"
    say "copying the source from $src"
    ditto "$src/gui" "$work/src/gui"
    rm -rf -- "$work/src/gui/.build" "$work/src/gui/build"
  else
    if [[ -z $ref ]]; then
      # Never a silent fallback to the development branch: no release, no install.
      ref=$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" 2>/dev/null |
            sed -n 's/^ *"tag_name": *"\([^"]*\)".*/\1/p' | head -n 1) || true
      [[ $ref == v[0-9]* ]] || fail "could not find the latest release on GitHub; try again later, or pass --ref vX.Y.Z"
    fi
    mkdir -p "$work/src"
    if [[ $ref == v[0-9]* ]]; then
      # A release: its source archive, checked against the SHA-256 file
      # attached to the same release. Both come from the same place, so this
      # catches a damaged or truncated download, not a tampered release:
      # whoever could replace the archive could replace its checksum too.
      # The real protection is HTTPS to github.com and the security of the
      # repository's release assets.
      local tgz=diskdiary-${ref#v}-source.tar.gz
      local base=https://github.com/$REPO/releases/download/$ref
      say "downloading DiskDiary ${ref#v}"
      curl -fsSL -o "$work/$tgz" "$base/$tgz" || fail "download failed"
      curl -fsSL -o "$work/$tgz.sha256" "$base/$tgz.sha256" || fail "could not download the checksum of $tgz"
      local want=$(awk '{ print $1; exit }' "$work/$tgz.sha256")
      local got=$(shasum -a 256 "$work/$tgz" | awk '{ print $1 }')
      [[ -n $want && $want == $got ]] || fail "$tgz does not match the checksum published with it (damaged download?); nothing was installed"
      say "checksum OK (the download is complete and undamaged)"
      tar -xzf "$work/$tgz" -C "$work/src" --strip-components 1 || fail "could not unpack $tgz"
    else
      say "downloading DiskDiary ($ref, not a release: no checksum to check)"
      curl -fsSL "https://github.com/$REPO/archive/$ref.tar.gz" |
        tar -xz -C "$work/src" --strip-components 1 || fail "download failed"
    fi
  fi

  # ---- build and sign
  say "building the app (this takes a minute or two)"
  "$work/src/gui/build-app.sh" > "$work/build.log" 2>&1 || {
    tail -n 20 "$work/build.log" >&2; fail "the build failed (log above)"; }
  app=$work/src/gui/build/DiskDiary.app

  if (( sign )); then
    say "signing with your personal certificate"
    "$work/src/gui/sign-local.sh" "$app"
  fi

  # ---- install
  mkdir -p -- "$dest"
  target=$dest/DiskDiary.app
  if pgrep -xq DiskDiary || pgrep -xq Diskdiary; then
    say "quitting the running app"
    osascript -e 'quit app id "local.diskdiary.app"' >/dev/null 2>&1 || true
    sleep 2
  fi
  # Also remove the app under its old name (diskdiary.app).
  local old
  for old in "$target" "$dest/diskdiary.app"; do
    if [[ -e $old ]]; then rm -rf -- "$old" || fail "cannot replace $old"; fi
  done
  ditto "$app" "$target"
  # umask covers what was built here; this also covers a --source folder
  # whose files were group-writable. Modes are not part of the signature.
  chmod -R -- go-w "$target"
  codesign --verify --strict --deep "$target" || fail "the installed app's signature is not valid: $target"
  version=$("$target/Contents/Resources/diskdiary" version)
  say "installed $target ($version)"

  print
  print "Next:"
  (( rsync_ok )) || print "  - install rsync 3 first:  brew install rsync   (https://brew.sh)"
  print "  - open DiskDiary from $dest; it appears in the menu bar"
  print "  - Full Disk Access is needed only for a job that backs up the whole"
  print "    disk, your home folder or Finder's iPhone backups: DiskDiary says"
  print "    so when you set up such a job (Settings > General > Permissions)"
  print "  - the command line tool is inside the app:"
  print "      $target/Contents/Resources/diskdiary"
}

self=$0
main "$@" </dev/null
