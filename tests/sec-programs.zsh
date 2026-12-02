# Sourced by tests/run-tests.zsh: a shipped build (without DD_TESTHOOKS)
# starts system programs from their fixed paths and ignores the test-only
# overrides, so another program cannot make it run one of its choice.

print "programs a shipped build runs"
readonly NOHOOKS_BUILD=$ROOT/gui/.build/nohooks
if ! (cd "$ROOT/gui" && swift build -c release --product diskdiary-cli --build-path "$NOHOOKS_BUILD" 2>&1 \
      | grep -v "ld: warning: search path" > "$TMP/nohooks-build.log"); then
  cat "$TMP/nohooks-build.log"
fi
readonly NOHOOKS=$(cd "$ROOT/gui" && swift build -c release --product diskdiary-cli --build-path "$NOHOOKS_BUILD" --show-bin-path)/diskdiary-cli
check "a build without test hooks is made" test -x "$NOHOOKS"

# Stand-ins that leave a witness file when they run.
mkdir -p "$TMP/evil"
for p in mv diskutil awk; do
  print -l '#!/bin/zsh' "print -r -- $p >> ${(q)TMP}/witness" > "$TMP/evil/$p"
  chmod 755 "$TMP/evil/$p"
done
evil() { env PATH="$TMP/evil:$PATH" DISKDIARY_DISKUTIL="$TMP/evil/diskutil" "$@"; }

check "a test build says so" eval '[[ $("$DD" version) == *"(test build)"* ]]'
check "a build without hooks does not say test build" eval '[[ $("$NOHOOKS" version) == "diskdiary "<->.<->.<->* && $("$NOHOOKS" version) != *test* ]]'

write_conf
rm -f "$TMP/witness"
evil "$DD" --config "$CONF" status --json >/dev/null 2>&1
check "the test build does use DISKDIARY_DISKUTIL (the check below means something)" grep -q diskutil "$TMP/witness"

rm -f "$TMP/witness"
for c in "status" "status --json" "list" "list --json" "doctor"; do
  evil "$NOHOOKS" --config "$CONF" ${=c} >/dev/null 2>&1
done
check "without hooks, programs in PATH and DISKDIARY_DISKUTIL are not run" test ! -e "$TMP/witness"
check "without hooks, status still works" eval '[[ $(evil "$NOHOOKS" --config "$CONF" status --json | plutil -extract jobs.0.name raw -o - -) == main ]]'
