#!/bin/sh
# files.sh <version> [--repo <owner/repo>] [--only <name>...] [--upload]: adds an image's files as release assets of their own (lib.sh's
# image_assets) to a release that has only the images' .tar.zst, as release.sh makes them from 0.3.5 on: webpodexec.top
# serves the versions it keeps out of R2 from them (webpodjs/webpod-exec's README, "Images in R2").
# The release is webpodjs/webpod-images' from 0.3.3 on, webpodjs/webpod's before (--repo another). Its SHA256SUMS
# and each webpod-image-<name>-<version>.tar.zst are downloaded (public, no login) and checked, then the files go into
# dist/files/<version> with a SHA256SUMS that is the release's with the new assets' lines after its own (which stay as
# they are: webpod-exec's release.sh checks by them). --upload: gh release upload of the new assets, then of that
# SHA256SUMS (--clobber); else the commands are printed. Needs curl, zstd (or node 22.15), tar, sha256sum; gh to upload.
set -eu
cd "$(dirname "$0")"
. ./lib.sh
version=${1:?usage: files.sh <version> [--repo <owner/repo>] [--only <name>...] [--upload]}
version=${version#v}
shift
repo= upload= only=
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) repo=$2; shift 2 ;;
    --upload) upload=1; shift ;;
    # (some of the images: a test, a retry)
    --only) only="$only $2"; shift 2 ;;
    *) echo "files.sh: unknown option $1" >&2; exit 2 ;;
  esac
done
if [ -z "$repo" ]; then
  # (0.3.3 and later: this repository's releases)
  case "$version" in 0.[0-2].*|0.3.[0-2]|0.3.[0-2]-*) repo=webpodjs/webpod ;; *) repo=webpodjs/webpod-images ;; esac
fi
base="https://github.com/$repo/releases/download/v$version"
out=$(mkdir -p "dist/files/$version" && cd "dist/files/$version" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
unzstd() {
  if command -v zstd > /dev/null; then zstd -q -dc "$1"; return; fi
  node -e 'require("node:fs").createReadStream(process.argv[1]).pipe(require("node:zlib").createZstdDecompress()).pipe(process.stdout)' "$1"
}
sum() { sha256sum "$@" 2> /dev/null || shasum -a 256 "$@"; }
curl -fsSL "$base/SHA256SUMS" -o "$work/SHA256SUMS"
names=$(sed -n "s/.*  webpod-image-\(.*\)-$version\.tar\.zst\$/\1/p" "$work/SHA256SUMS" | sort -u)
if [ -n "$only" ]; then names=$(for n in $names; do case " $only " in (*" $n "*) echo "$n" ;; esac; done); fi
[ -n "$names" ] || { echo "files.sh: $base/SHA256SUMS lists no webpod-image-<name>-$version.tar.zst" >&2; exit 1; }
: > "$work/assets"
for name in $names; do
  tz="webpod-image-$name-$version.tar.zst"
  echo "== $base/$tz" >&2
  curl -fsSL --retry 3 "$base/$tz" -o "$work/$tz"
  (cd "$work" && grep "  $tz\$" SHA256SUMS | sha256sum -c - > /dev/null 2>&1 || grep "  $tz\$" SHA256SUMS | shasum -a 256 -c - > /dev/null) || { echo "files.sh: $tz does not match SHA256SUMS" >&2; exit 1; }
  mkdir -p "$work/$name"
  unzstd "$work/$tz" | tar -x -C "$work/$name"
  rm -f "$work/$tz"
  image_assets "$work/$name" "$name" "$version" "$out" >> "$work/assets"
  rm -rf "${work:?}/$name"
done
# The release's SHA256SUMS, its lines as they are, then the new assets' (but those it lists already).
cp "$work/SHA256SUMS" "$out/SHA256SUMS"
(cd "$out" && while read -r a; do grep -q "  $a\$" SHA256SUMS || sum "$a"; done < "$work/assets") > "$work/new"
cat "$work/new" >> "$out/SHA256SUMS"
cp "$work/assets" "$out/.assets"
echo "== $(wc -l < "$work/new" | tr -d ' ') new assets in $out (of $(wc -l < "$work/assets" | tr -d ' ') files), SHA256SUMS: $(wc -l < "$out/SHA256SUMS" | tr -d ' ') lines" >&2
if [ -n "$upload" ]; then
  (cd "$out" && xargs gh release upload "v$version" --repo "$repo" --clobber < .assets)
  (cd "$out" && gh release upload "v$version" SHA256SUMS --repo "$repo" --clobber)
else
  echo "(cd $out && xargs gh release upload v$version --repo $repo --clobber < .assets && gh release upload v$version SHA256SUMS --repo $repo --clobber)"
fi
