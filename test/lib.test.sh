#!/bin/sh
# lib.sh's image_assets: an image directory's files as flat asset names (its path's slashes as --), in order; a path
# with -- is refused. sh test/lib.test.sh
set -eu
cd "$(dirname "$0")/.."
. ./lib.sh
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/img/boot" "$t/out"
printf a > "$t/img/root.erofs"; printf b > "$t/img/boot/boot.json"; printf c > "$t/img/boot/ram.img.wpz"
got=$(image_assets "$t/img" node-fast 0.3.4 "$t/out" | tr '\n' ' ')
want="webpod-image-node-fast-0.3.4--boot--boot.json webpod-image-node-fast-0.3.4--boot--ram.img.wpz webpod-image-node-fast-0.3.4--root.erofs "
[ "$got" = "$want" ] || { echo "names: $got"; exit 1; }
[ "$(cat "$t/out/webpod-image-node-fast-0.3.4--boot--boot.json")" = b ] || { echo "content"; exit 1; }
printf d > "$t/img/bad--name"
if image_assets "$t/img" node-fast 0.3.4 "$t/out" > /dev/null 2>&1; then echo "a path with -- was taken"; exit 1; fi
echo "lib.test.sh: ok"
