# Sourced by release.sh and files.sh: an image's files as release assets of their own, which webpodexec.top serves
# the versions it keeps out of R2 from (webpodjs/webpod-exec's README, "Images in R2"): each file of the image
# directory as webpod-image-<name>-<version>--<path>, its path's slashes as --.
# image_assets <image dir> <name> <version> <out dir>: copies them into <out dir>, prints their names.
image_assets() {
  (cd "$1" && find . -type f | sed 's|^\./||' | LC_ALL=C sort) | while read -r rel; do
    case "$rel" in *--*) echo "image_assets: $1/$rel: a path with -- cannot be an asset name" >&2; exit 1 ;; esac
    a="webpod-image-$2-$3--$(echo "$rel" | sed 's|/|--|g')"
    cp "$1/$rel" "$4/$a"
    echo "$a"
  done
}
