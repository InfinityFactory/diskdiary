# Releasing

Every build handed to someone, even for testing, gets its own version:
a fix raises the last number (0.2.0 → 0.2.1), new features the middle one
(0.2.1 → 0.3.0). `gui/make-release.sh` refuses to package a version whose
tag already points to another commit. The app also shows a build number
(the commit count), in Settings → About.

1. Update `ddVersion` in `gui/Sources/DiskdiaryEngine/Version.swift` (the
   app and the `diskdiary` command take their version from there). Move
   the `CHANGELOG.md` entry from "unreleased" to today's date.
2. Run the tests: `tests/run-tests.zsh` (it builds the command first) and
   `gui/selftest.zsh` (after `DD_TESTHOOKS=1 gui/build-app.sh`: the self-test
   needs a test build; the release in step 3 is built without the flag).
3. Commit, then build the release files with `gui/make-release.sh`. It
   writes, in `gui/build`:
   - `diskdiary-VERSION.zip`, the app, and its `.sha256` file;
   - `diskdiary-VERSION-source.tar.gz`, the sources of the commit (for
     Homebrew), and its `.sha256` file.

   It also sets `url` and `sha256` in `packaging/homebrew/diskdiary.rb` to
   that tarball.
4. Tag the commit the release files were built from, then commit the
   formula change on top of it, and push:

   ```sh
   git tag -a vVERSION -m "diskdiary VERSION"
   git commit -m "Homebrew formula for VERSION" packaging/homebrew/diskdiary.rb
   git push origin main vVERSION
   ```

5. Create a GitHub release for the tag, paste the changelog entry and attach
   the zip, the source tarball and both checksum files. `install.sh`
   installs the latest release; the formula downloads the source tarball
   from it.
6. Update the Homebrew tap (repository `InfinityFactory/homebrew-tap`):
   copy `packaging/homebrew/diskdiary.rb` to `Formula/diskdiary.rb`. Check
   it with `brew install --build-from-source infinityfactory/tap/diskdiary`,
   `brew test diskdiary` and `brew audit --strict --formula
   infinityfactory/tap/diskdiary`, then push the tap.

The formula can be tried before anything is published: create a local tap
(`brew tap-new --no-git NAME/local`), copy the formula into its `Formula`
folder with `url` changed to `file:///…/diskdiary-VERSION-source.tar.gz`,
and run the same three commands with `NAME/local/diskdiary`. Remove it
afterwards with `brew uninstall diskdiary` and `brew untap NAME/local`.
