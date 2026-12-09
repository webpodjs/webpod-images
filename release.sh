#!/bin/sh
# Builds a release's assets into OUT (default dist/release/<version>), for webpod <version>, whose engine the boot
# snapshots are bound to (webpod's docs/design/snapshot.md §2):
#   webpod-image-<name>-<version>.tar.zst   the images with their boot snapshots (boot/, and boot-<ram>m/ variants)
#   webpod-image-<name>-<version>--<path>   each file of an image, its path's slashes as -- (lib.sh): what webpodexec.top
#                                           serves the versions it keeps out of R2 from
#   webpod-npm-tree-<version>.bin           npm's read-only tree for host processes (hostExec.tree): the node image's
#                                           own npm, corepack and yarn 1 (when IMAGES has node)
#   images.json                             index: the engine build, the images, their boot snapshots' bindings
#   SHA256SUMS
# Usage: release.sh <version> [OUT]
#   ENGINE_DIST: that version's engine dist (webpod's release asset webpod-engine-qemu-wasm-<version>.tar.zst,
#     unpacked), required. IMAGES (default "base node node-fast python").
#   WEBPOD: a webpodjs/webpod checkout of that version (default ../webpod): webpod-build, and host-exec's npm-tree.mjs
#     and npm-patches.mjs for npm's tree. WPM: the wpm the node images carry (default: WEBPOD's built
#     packages/host-exec/dist/wpm; a release: package/dist/wpm of its webpodjs-host-exec-<version>.tgz).
#   NODE_VERSION_JSON: host-exec's node-version.json (default WEBPOD's), which node and node-fast's sources must match.
# Needs Rust (webpod-build), node 22, erofs-utils >= 1.7 (mkfs.erofs, fsck.erofs), qemu-system-x86_64 8.2, zstd.
set -eu
cd "$(dirname "$0")"
. ./lib.sh
version=${1:?usage: release.sh <version> [OUT]}
version=${version#v}
out=$(mkdir -p "${2:-dist/release/$version}" && cd "${2:-dist/release/$version}" && pwd)
images=${IMAGES:-base node node-fast python}
engine=$(cd "${ENGINE_DIST:?ENGINE_DIST: the engine dist of webpod $version}" && pwd)
webpod=$(cd "${WEBPOD:-../webpod}" && pwd)
export WEBPOD="$webpod"
[ -f "$engine/engine-manifest.json" ] || { echo "no engine at $engine" >&2; exit 1; }
pack() { # pack <dir> <tar.zst>: deterministic order and owner; world-readable (served as is)
  tar --sort=name --owner=0 --group=0 --numeric-owner --mode=u+rw,go+rX,go-w -C "$1" -cf - "${3:-.}" | zstd -q -19 -T0 -o "$2" -f
}
# node and node-fast are the node of host-exec's Node lib (node-version.json pins its image).
node check-sources.mjs "${NODE_VERSION_JSON:-$webpod/packages/host-exec/node-version.json}"

echo "== images: $images (boot snapshots for engine $engine)"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# shellcheck disable=SC2086
ENGINE="$engine" OUT="$work" sh build.sh $images
for name in $images; do
  dir="$work/$name"
  # The raw RAM and data images of a boot snapshot are sparse and large; the FS Worker reads the
  # packed .wpz (as the Vite plugin's build output does).
  for f in "$dir"/boot/ram.img "$dir"/boot/data.img "$dir"/boot-*/ram.img "$dir"/boot-*/data.img; do [ -f "$f" ] && [ -f "$f.wpz" ] && rm -f "$f"; done
  pack "$dir" "$out/webpod-image-$name-$version.tar.zst"
  image_assets "$dir" "$name" "$version" "$out" > /dev/null
done
# npm's tree for host processes: the node image's npm and corepack, the guest's versions, with
# their links in /usr/local/bin (corepack enable finds its install directory by them; its pnpm and pnpx shims, which
# node and node-fast have, so that the host runs them and `corepack enable pnpm` has nothing to write), its
# wpm, and its yarn 1 (node:22-alpine's /opt/yarn-v<YARN_VERSION>) with the images' yarn and yarnpkg, links to
# its bin/yarn.js, and their /usr/local/etc/yarnrc (yarn 1's settings: no check of its latest version).
if [ -f "$work/node/root.erofs" ]; then
  fsck.erofs --extract="$work/node-root" --preserve-perms --no-preserve-owner "$work/node/root.erofs" > /dev/null
  r="$work/node-root/usr/local"
  yarn=$(readlink "$r/bin/yarn" || true)
  case "$yarn" in /opt/yarn-v*/bin/yarn.js) ;; *) yarn= ;; esac
  [ -n "$yarn" ] && [ -f "$work/node-root$yarn" ] || { echo "the node image's /usr/local/bin/yarn leads to '$(readlink "$r/bin/yarn")', not to a yarn 1 bin/yarn.js it has (<name>/add/usr/local/bin/yarn and yarnpkg: their target names node:22-alpine's YARN_VERSION)" >&2; exit 1; }
  yarn=${yarn%/bin/yarn.js}
  [ -f "$work/node-root/usr/local/etc/yarnrc" ] || { echo "the node image has no /usr/local/etc/yarnrc (<name>/add/usr/local/etc/yarnrc)" >&2; exit 1; }
  node "$webpod/packages/host-exec/test/npm-tree.mjs" "$r/lib/node_modules/npm" /usr/local/lib/node_modules/npm \
    "$r/lib/node_modules/corepack" /usr/local/lib/node_modules/corepack \
    "$r/lib/node_modules/@webpodjs/wpm" /usr/local/lib/node_modules/@webpodjs/wpm \
    "$work/node-root$yarn" "$yarn" "$work/node-root/usr/local/etc/yarnrc" /usr/local/etc/yarnrc \
    "$r/bin/npm" /usr/local/bin/npm "$r/bin/npx" /usr/local/bin/npx "$r/bin/corepack" /usr/local/bin/corepack "$r/bin/wpm" /usr/local/bin/wpm \
    "$r/bin/pnpm" /usr/local/bin/pnpm "$r/bin/pnpx" /usr/local/bin/pnpx "$r/bin/yarn" /usr/local/bin/yarn "$r/bin/yarnpkg" /usr/local/bin/yarnpkg \
    "$out/webpod-npm-tree-$version.bin"
  # npm's changes for host processes (host-exec's scripts/npm-patches.mjs: packuments kept gzipped in its cache),
  # after npm's own files, which they replace
  node "$webpod/packages/host-exec/scripts/npm-patches.mjs" "$r/lib/node_modules/npm" "$work/npm-patches.bin"
  cat "$work/npm-patches.bin" >> "$out/webpod-npm-tree-$version.bin"
fi
# images.json: the index; fails when a boot snapshot is not bound to this engine. The layout is flat, as on the
# GitHub release, so SHA256SUMS checks there too.
node index.mjs "$out" "$version" "$engine/engine-manifest.json" > /dev/null
(cd "$out" && find . -maxdepth 1 -type f \( -name "webpod-image-*-$version.tar.zst" -o -name "webpod-image-*-$version--*" -o -name "webpod-npm-tree-$version.bin" -o -name images.json \) | sed 's|^\./||' | sort | xargs sha256sum > SHA256SUMS)
cat "$out/SHA256SUMS"
