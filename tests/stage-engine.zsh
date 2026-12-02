#!/bin/zsh
# Builds the Swift engine and puts it where the tests can run it:
#   gui/.build/engine/diskdiary   (it must be named diskdiary)
# Prints that path last. tests/run-tests.zsh runs this when DD is not set.
# A test build (DD_TESTHOOKS): the tests' stand-ins and overrides work only there.

emulate -R zsh
setopt err_exit pipe_fail

readonly ROOT=${0:A:h:h}
readonly OUT=$ROOT/gui/.build/engine
cd "$ROOT/gui"
swift build -c release -Xswiftc -DDD_TESTHOOKS --product diskdiary-cli 2>&1 | { grep -v "ld: warning: search path" || true; }
readonly BIN=$(swift build -c release --show-bin-path)
mkdir -p "$OUT"
rm -f "$OUT/diskdiary-legacy"
cp -f "$BIN/diskdiary-cli" "$OUT/diskdiary"
chmod 755 "$OUT/diskdiary"
print -r -- "$OUT/diskdiary"
