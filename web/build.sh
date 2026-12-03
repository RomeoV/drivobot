#!/bin/sh
# Usage: web/build.sh IMAGE OUTDIR — assemble the static site: page, unkernel's browser files, disk image.
set -eu
web=$(cd "$(dirname "$0")" && pwd); img=$(realpath "$1"); out=$2
(cd "$web" && npm ci --silent)
rm -rf "$out" && mkdir -p "$out/unkernel/_chunks"
cp "$web/index.html" "$web/main.js" "$out/"
cp "$img" "$out/jlpaint.img"
d=$web/node_modules/unkernel/dist
cp "$d/web.mjs" "$d/unkernel.wasm" "$out/unkernel/"
cp "$d/_chunks/core.mjs" "$d/_chunks/client.mjs" "$out/unkernel/_chunks/"
