#!/bin/sh
# Usage: web/build.sh IMAGE OUTDIR — assemble the static site: page, unkernel's browser files, disk image.
set -eu
web=$(cd "$(dirname "$0")" && pwd); img=$(realpath "$1"); out=$2
(cd "$web" && npm ci --silent)
d=$web/node_modules/unkernel/dist
uk=unkernel-$(node -p "require('$web/node_modules/unkernel/package.json').version")   # versioned: cached forever
rm -rf "$out" && mkdir -p "$out/$uk/_chunks"
# The image gets a content-addressed name, so a browser can never mix cached ranges of two builds.
name=jlpaint-$(sha256sum "$img" | cut -c1-16).img
gzip -9 -c "$img" > "$out/$name.gz"   # what sw.js downloads
cp "$web/index.html" "$web/style.css" "$web/sw.js" "$out/"
sed -e "s/\"jlpaint.img\"/\"$name\"/" -e "s|\"./unkernel/web.mjs\"|\"./$uk/web.mjs\"|" "$web/main.js" > "$out/main.js"
grep -q "$name" "$out/main.js" && grep -q "$uk/web.mjs" "$out/main.js"
cp "$img" "$out/$name"
cp "$d/web.mjs" "$d/unkernel.wasm" "$out/$uk/"
cp "$d/_chunks/core.mjs" "$d/_chunks/client.mjs" "$out/$uk/_chunks/"
# The service worker pre-caches the page and unkernel's files (the image is cached as it downloads).
files=$(cd "$out" && find "$uk" -type f | sort | sed 's/.*/"&"/' | paste -sd, -)
sed -i "s|^const PRECACHE = \[\];|const PRECACHE = [\"./\", \"index.html\", \"style.css\", \"main.js\", $files];|" "$out/sw.js"
grep -q "\"$uk/web.mjs\"" "$out/sw.js"
