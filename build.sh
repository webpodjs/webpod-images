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
# apk_layer NAME REF: $out/.apk-NAME/layer, the Alpine packages of NAME/apk as the image's own apk adds them
# (its /sbin/apk, run on the host through its own musl, on the image's package database and repositories), what
# they change in the image: their files, /lib/apk/db and /etc/apk/world, so that apk in the guest knows them.
# What they add, dependencies too, must be NAME/apk.lock (name=version lines): a build fails when Alpine moved on
# (bump deliberately: APK_LOCK=update rewrites it). apk runs no scripts here: bash's post-install (add-shell) is
# done here, a package with other scripts fails. Needs the network (Alpine's mirror) and an x86_64 Linux host.
apk_layer() {
  w="$out/.apk-$1"
  rm -rf "$w"
  mkdir -p "$w/layer/lib/apk" "$w/layer/etc"
  "$build" build "$2" -o "$w/image" > "$log" 2>&1 || { cat "$log"; exit 1; }
  fsck.erofs --extract="$w/root" --preserve-perms --no-preserve-owner "$w/image/root.erofs" > /dev/null
  r=$w/root
  cp -R "$r/lib/apk/db" "$w/layer/lib/apk/db"
  cp -R "$r/etc/apk" "$w/layer/etc/apk"
  # shellcheck disable=SC2046
  "$r/lib/ld-musl-x86_64.so.1" --library-path "$r/lib:$r/usr/lib" "$r/sbin/apk" --root "$w/layer" --scripts=no \
    --cache=no --quiet add $(grep -v '^#' "$1/apk") > "$log" 2>&1 || { cat "$log"; exit 1; }
  pv() { sed -n 's/^P://p; s/^V://p' "$1" | paste -d= - - | LC_ALL=C sort; }
  pv "$r/lib/apk/db/installed" > "$w/before"
  pv "$w/layer/lib/apk/db/installed" | LC_ALL=C comm -13 "$w/before" - > "$w/added"
  if [ "${APK_LOCK:-}" = update ]; then
    { echo "# What $1/apk adds to the image, dependencies too (build.sh; APK_LOCK=update sh build.sh $1 rewrites it)."; cat "$w/added"; } > "$1/apk.lock"
  elif ! grep -v '^#' "$1/apk.lock" 2> /dev/null | cmp -s - "$w/added"; then
    echo "$1/apk adds other packages than $1/apk.lock (Alpine moved on? APK_LOCK=update sh build.sh $1):" >&2
    grep -v '^#' "$1/apk.lock" 2> /dev/null | diff - "$w/added" >&2
    exit 1
  fi
  for s in $(tar -tzf "$w/layer/lib/apk/db/scripts.tar.gz"); do
    p=$(echo "$s" | sed 's/\.[^.]*\.[^.]*$//')
    case $p in bash-[0-9]*) continue ;; esac
    if grep -qx "$(echo "$p" | sed 's/-\([^-]*-r[0-9]*\)$/=\1/')" "$w/added"; then
      echo "$1/apk: $s, a script apk does not run in build.sh" >&2
      exit 1
    fi
  done
  if [ -f "$w/layer/bin/bash" ]; then
    { cat "$r/etc/shells"; grep -qx /bin/bash "$r/etc/shells" || echo /bin/bash; } > "$w/layer/etc/shells"
  fi
  # what is the image's as it was
  rm -rf "$w/layer/lib/apk/db/lock" "$w/layer/var/log/apk.log" "$w/layer/etc/apk/keys" "$w/layer/etc/apk/arch" \
    "$w/layer/etc/apk/repositories" "$w/layer/etc/apk/protected_paths.d"
  rmdir "$w/layer/var/log" "$w/layer/var" 2> /dev/null || true
  for f in lib/apk/db/triggers lib/apk/db/installed lib/apk/db/scripts.tar.gz etc/apk/world; do
    if cmp -s "$r/$f" "$w/layer/$f"; then rm -f "$w/layer/$f"; fi
  done
  rm -rf "$w/image" "$w/root"
}
for name in $names; do
  [ -f "$name/source" ] || { echo "no image $name ($name/source)" >&2; exit 1; }
  ref=$(grep -v '^#' "$name/source" | head -n 1)
  echo "== $name ($ref)"
  log="$out/$name.log"
  add=""
  if [ -f "$name/apk" ]; then
    apk_layer "$name" "$ref"
    add="--add $out/.apk-$name/layer"
  fi
  [ -d "$name/add" ] && add="$add --add $name/add"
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
  rm -rf "$out/.wpm-$name" "$out/.apk-$name"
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
