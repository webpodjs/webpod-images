#!/bin/sh
# Builds the built-in images into dist/images/<name>/ (root.erofs, root.erofs.wpim, root.erofs.wpz,
# image.json, build.json). Usage: build.sh [name...]   (default: all, the directories with a source)
# <name>/source: the OCI image, pinned by digest; <name>/add/: a tree layered on top (root-owned).
# <name>/shares: host shares the image declares, one per line (webpod-build build --share; their 9P
# devices are in its boot snapshot's device layout).
# <name>/env: KEY=VALUE lines over the image's environment (webpod-build build --env).
# <name>/wpm: the image carries wpm at /usr/local/lib/node_modules/@webpodjs/wpm, and /usr/local/bin/wpm: from
# WPM (default: webpod's packages/host-exec/dist/wpm, npm run build -w @webpodjs/host-exec; or package/dist/wpm of a
# release's webpodjs-host-exec-<version>.tgz).
# <name>/tools: tool packages its pods get launchers for (webpod-build build --tools; a JSON list).
# Needs mkfs.erofs (erofs-utils >= 1.7) and network access to Docker Hub (blobs are cached).
# ENGINE=<engine dist>: also a boot snapshot of each, in <name>/boot/ (webpod-build snapshot; needs
# qemu-system-x86_64 8.2 and node), after <name>/warmup when there is one. It is tied to that
# engine build: make it again with each. <name>/boot-variants: guest RAMs (MiB, one per line) of more
# boot snapshots, in <name>/boot-<ram>m/, the same machine otherwise (the SDK takes the least one on a
# phone or tablet).
# webpod-build (crates/webpod-build) is built from a webpodjs/webpod checkout: WEBPOD (default ../webpod; the
# release's tag for a release, release.sh); WEBPOD_BUILD: a webpod-build binary instead.
set -eu
cd "$(dirname "$0")"
webpod=$(cd "${WEBPOD:-../webpod}" 2> /dev/null && pwd) || webpod=
out=${OUT:-dist/images}
names=${*:-$(for d in */; do if [ -f "$d/source" ]; then echo "${d%/}"; fi; done)}
mkdir -p "$out"
if [ -n "${WEBPOD_BUILD:-}" ]; then
  build=$WEBPOD_BUILD
else
  [ -f "$webpod/Cargo.toml" ] || { echo "no webpodjs/webpod checkout at ${WEBPOD:-../webpod} (WEBPOD), nor WEBPOD_BUILD" >&2; exit 1; }
  cargo build -q --release -p webpod-build --manifest-path "$webpod/Cargo.toml"
  build=$webpod/target/release/webpod-build
fi
for name in $names; do
  [ -f "$name/source" ] || { echo "no image $name ($name/source)" >&2; exit 1; }
  ref=$(grep -v '^#' "$name/source" | head -n 1)
  echo "== $name ($ref)"
  log="$out/$name.log"
  add=""
  [ -d "$name/add" ] && add="--add $name/add"
  if [ -f "$name/shares" ]; then
    for s in $(grep -v '^#' "$name/shares"); do add="$add --share $s"; done
  fi
  if [ -f "$name/wpm" ]; then
    wpm=${WPM:-$webpod/packages/host-exec/dist/wpm}
    [ -f "$wpm/bin/wpm.cjs" ] || { echo "$name carries wpm: no $wpm/bin/wpm.cjs (WPM; webpod: npm run build -w @webpodjs/host-exec)"; exit 1; }
    layer="$out/.wpm-$name"
    rm -rf "$layer"
    mkdir -p "$layer/usr/local/lib/node_modules/@webpodjs" "$layer/usr/local/bin"
    cp -R "$wpm" "$layer/usr/local/lib/node_modules/@webpodjs/wpm"
    ln -s ../lib/node_modules/@webpodjs/wpm/bin/wpm.cjs "$layer/usr/local/bin/wpm"
    add="$add --add $layer"
  fi
  [ -f "$name/tools" ] && add="$add --tools $name/tools"
  set --
  if [ -f "$name/env" ]; then
    while IFS= read -r kv; do case $kv in '#'* | '') ;; *) set -- "$@" --env "$kv" ;; esac; done < "$name/env"
  fi
  # shellcheck disable=SC2086
  "$build" build "$ref" -o "$out/$name" $add "$@" > "$log" 2>&1 || { cat "$log"; exit 1; }
  rm -rf "$out/.wpm-$name"
  rm -f "$log"
  if [ -n "${ENGINE:-}" ]; then
    # <name>/warmup: a command run before the snapshot, whose page cache it keeps.
    warmup=""
    [ -f "$name/warmup" ] && warmup=$(grep -v '^#' "$name/warmup" | head -n 1)
    snapshot() { # snapshot [--ram MIB]: <name>/boot/
      set -- snapshot "$out/$name" --engine "$ENGINE" "$@"
      [ -n "$warmup" ] && set -- "$@" --warmup "$warmup"
      "$build" "$@" > "$log" 2>&1 || { cat "$log"; exit 1; }
      rm -f "$log"
    }
    # The variants first (webpod-build snapshot writes boot/), each moved to boot-<ram>m/, then boot/ itself.
    if [ -f "$name/boot-variants" ]; then
      for ram in $(grep -v '^#' "$name/boot-variants"); do
        echo "   boot snapshot of ${ram} MiB"
        snapshot --ram "$ram"
        rm -rf "$out/$name/boot-${ram}m"
        mv "$out/$name/boot" "$out/$name/boot-${ram}m"
      done
    fi
    snapshot
  fi
  python3 - "$out/$name/build.json" <<'EOF' 2>/dev/null || cat "$out/$name/build.json"
import json, sys
b = json.load(open(sys.argv[1]))
print(f"   {b['rootSize'] / 2**20:.1f} MiB, {b['entries']} entries, {b['layers']} layers, {b['mkfs']}")
EOF
  for b in "$out/$name"/boot/boot.json "$out/$name"/boot-*/boot.json; do
    [ -f "$b" ] && python3 - "$b" <<'EOF' 2>/dev/null || true
import json, sys
b = json.load(open(sys.argv[1]))
t, hot = b['timing'], b['ram'].get('hot') or {}
# (pre-root: taken at the initramfs' hold, webpod 0.5 on; else with the agent up)
at = f"held in {t['holdMs'] / 1000:.1f} s" if 'holdMs' in t else f"agent ready in {t['agentReadyMs'] / 1000:.1f} s"
print(f"   boot snapshot ({b['boot']['memory']}, {b.get('point', 'agent up')}): {at}, RAM {b['ram']['packedBytes'] / 1e6:.1f} MB packed, {hot.get('chunks', 0)} chunks first ({hot.get('packedBytes', 0) / 1e6:.1f} MB), data disk {b['data']['size'] >> 20} MiB")
EOF
  done
done
