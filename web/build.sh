#!/bin/sh
# Usage: web/build.sh IMAGE OUTDIR — assemble the static site: page, unkernel's browser files, disk image.
set -eu
web=$(cd "$(dirname "$0")" && pwd); img=$(realpath "$1"); out=$2
(cd "$web" && npm ci --silent)
rm -rf "$out" && mkdir -p "$out/unkernel/_chunks"
# The image gets a content-addressed name, so a browser can never mix cached ranges of two builds.
name=jlpaint-$(sha256sum "$img" | cut -c1-16).img
cp "$web/index.html" "$out/"
sed "s/\"jlpaint.img\"/\"$name\"/" "$web/main.js" > "$out/main.js"
grep -q "$name" "$out/main.js"
cp "$img" "$out/$name"
d=$web/node_modules/unkernel/dist
cp "$d/web.mjs" "$d/unkernel.wasm" "$out/unkernel/"
cp "$d/_chunks/core.mjs" "$d/_chunks/client.mjs" "$out/unkernel/_chunks/"
