# Contributing

Thanks for your interest! Bug reports and ideas are welcome.

## Pull requests and patches

DiskDiary does not accept code contributions: pull requests are closed
without being merged, and patches or diffs pasted into an issue are not
applied, copied or used as a starting point. Every change is written from
scratch by the maintainer. This keeps the copyright of all the code in one
hand, and it keeps code that nobody here wrote out of a program that reads
your disks and deletes old snapshots.

So the most useful report is a description, not a fix: what happened, what
you expected, and the steps to make it happen. A fix that comes from your
report is credited to you in the [changelog](CHANGELOG.md).

## Reporting a bug

Open an [issue](https://github.com/InfinityFactory/diskdiary/issues/new/choose)
with:

- your macOS version and Mac model (Apple Silicon or Intel);
- the output of `diskdiary --version`, `diskdiary check` and
  `diskdiary status` (remove volume names or paths you consider private);
- the relevant lines of `~/Library/Logs/diskdiary/`.

## Working on the code (maintainer notes)

- The `diskdiary` command is a Swift program (`gui/Sources/DiskdiaryEngine`,
  built as the `diskdiary-cli` product) with no dependencies other than
  rsync 3 and tools that ship with macOS. Please keep it that way.
- Run the tests before every change is committed:

  ```sh
  tests/run-tests.zsh
  ```

  They create small temporary disk images and need `brew install rsync`.
- For the menu-bar app, run `DD_TESTHOOKS=1 gui/build-app.sh` (core checks,
  test build) and `gui/selftest.zsh` (app self-test against disk images).
- Update `README.md`, `docs/` and `config.example` when behaviour changes,
  and add a line to `CHANGELOG.md`.
- Never point tests or the self-test at real backups.

## Style

- English for code, comments, messages and docs.
- Keep user-facing messages short and say what to do next.
- New settings need a default, a line in `config.example` and validation
  in `diskdiary check`.

DiskDiary is released under the [GNU General Public License, version
3](LICENSE). The name and the logo are not covered by it: see
[TRADEMARKS.md](TRADEMARKS.md).
