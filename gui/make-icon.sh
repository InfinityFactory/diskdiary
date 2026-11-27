#!/bin/zsh
# Rebuild gui/Support/AppIcon.icns from gui/Support/AppIcon.svg.
# Only needed after changing the SVG; the .icns is kept in the repository.
emulate -R zsh
setopt err_exit pipe_fail no_unset

readonly SUP=${0:A:h}/Support
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
swift "$SUP/icon-tools/render-svg.swift" "$SUP/AppIcon.svg" "$tmp/1024.png" 1024
mkdir "$tmp/AppIcon.iconset"
for s in 16 32 128 256 512; do
  sips -z $s $s "$tmp/1024.png" --out "$tmp/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s * 2)) $((s * 2)) "$tmp/1024.png" --out "$tmp/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns -o "$SUP/AppIcon.icns" "$tmp/AppIcon.iconset"
print "wrote $SUP/AppIcon.icns"
