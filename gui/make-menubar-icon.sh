#!/bin/zsh
# Render the menu-bar icons in gui/Support/MenuBar from their SVGs, at 1x
# and 2x. Only needed after changing an SVG; the PNGs are kept in the
# repository and gui/build-app.sh copies them into the app.
emulate -R zsh
setopt err_exit pipe_fail no_unset

readonly SUP=${0:A:h}/Support
for svg in $SUP/MenuBar/*.svg; do
  base=${svg:r}
  swift "$SUP/icon-tools/render-svg.swift" "$svg" "$base.png" 18
  swift "$SUP/icon-tools/render-svg.swift" "$svg" "$base@2x.png" 36
  print "wrote ${base:t}.png, ${base:t}@2x.png"
done
