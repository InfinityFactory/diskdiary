# Name and logo

DiskDiary's code is free software, released under the
[GNU General Public License, version 3 only](LICENSE). The GPL covers the
code. It does not cover the name "DiskDiary" or the DiskDiary logo; this
page says what you can do with them.

## The additional term in the licence

As permitted by section 7(e) of the GNU General Public License, version 3,
this term is added to the licence of DiskDiary:

> This license does not grant any rights under trademark law to use the
> name "DiskDiary" or the DiskDiary logo, including the app icon and the
> menu-bar icons.

## The logo files

These files are the DiskDiary logo. They are **not** covered by the GPL:

- `gui/Support/AppIcon.svg` and `gui/Support/AppIcon.icns` (the app icon);
- `gui/Support/MenuBar/menubar-*.svg` and `gui/Support/MenuBar/menubar-*.png`
  (the menu-bar icons).

Copyright (c) 2026 Infinity Factory. All rights reserved, except that you
may:

- keep these files in a copy of this repository;
- use them to build DiskDiary for your own use;
- share the official DiskDiary releases unmodified, as published by the
  project.

Any other use, including distributing a build you made yourself (modified
or not) that contains them, needs written permission. The scripts that
render them (`gui/make-icon.sh`, `gui/make-menubar-icon.sh` and
`gui/Support/icon-tools/`) are code and are covered by the GPL.

## What you can do without asking

- Talk and write about DiskDiary by name: articles, reviews, tutorials,
  videos, links.
- Say that your project is "based on DiskDiary" or "works with
  DiskDiary", as long as nobody could take it for the official app.
- Build DiskDiary from source and use it yourself.
- Package the unmodified command-line tool (`diskdiary`) under its
  name, for example in a Homebrew formula. That doesn't include the
  logo files.

## Distributing your own version

The GPL lets you change DiskDiary and share your version. If you do, give
it its own identity so nobody takes it for the official app:

- **A different name** for the app: `CFBundleName` and the copyright line
  in `gui/Support/Info.plist`, and the name shown in the app.
- **A different bundle identifier:** `CFBundleIdentifier` in
  `gui/Support/Info.plist`.
- **Your own icons** in place of the logo files listed above.
  `gui/build-app.sh` copies `gui/Support/AppIcon.icns` and
  `gui/Support/MenuBar/menubar-*.png` into the app. `gui/make-icon.sh`
  and `gui/make-menubar-icon.sh` make them from SVG files.

You can still say that your version is based on DiskDiary.

## Questions

To ask for permission, or if you aren't sure whether a use is fine, open an
issue on the project's GitHub page.
