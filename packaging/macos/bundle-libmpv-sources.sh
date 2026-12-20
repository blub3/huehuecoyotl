#!/bin/sh
set -eu

root=$(cd "$(dirname "$0")/../.." && pwd)
output=${1:-"$root/build/apple/dist"}
mkdir -p "$output"
output=$(cd "$output" && pwd)

# Match the runtime archives and the mpv version string embedded in both dylibs.
export MPV_REF=v0.42.3
export LC_ALL=C
recipe_commit=648c00e4a5b5fb47548bd14007bfc43005d242df
mpv_commit=5004f7948b8c74792f823e24bd992d32b2fdf996
libplacebo_commit=275f7dea27924cdd34ab2e6c20e448b6bc4fab65
for arch in arm64 x86_64; do
    library="$root/build/apple/libmpv/libmpv-$MPV_REF-macos-$arch/lib/libmpv.2.dylib"
    if ! strings "$library" | grep -Fx 'mpv v0.42.0-dev-g5004f7948' >/dev/null; then
        echo "Build the universal DMG with the pinned libmpv runtime before collecting sources." >&2
        exit 1
    fi
done

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT

recipe="$stage/libmpv-macos-source"
git clone --depth 1 --branch "$MPV_REF" https://github.com/178meorg/libmpv-macos-build.git "$recipe"
test "$(git -C "$recipe" rev-parse HEAD)" = "$recipe_commit"

# Seed the recipe's Git source cache with the exact source revisions. The
# upstream workflow fetched mpv from the moving master branch.
fetch_git_source() {
    source_dir="$recipe/third_party/src/extracted/$1"
    git init -q "$source_dir"
    git -C "$source_dir" fetch --depth 1 "$2" "$3"
    git -C "$source_dir" checkout --detach "$3"
    git -C "$source_dir" submodule update --init --recursive --depth 1
    printf '%s\n' "$4" > "$source_dir/.git-fetch-ref"
}
fetch_git_source "mpv-${MPV_REF#v}" https://github.com/178meorg/mpv.git "$mpv_commit" master
fetch_git_source libplacebo-7.387.0 https://github.com/haasn/libplacebo.git "$libplacebo_commit" v7.387.0
MPV_SOURCE_REF=master "$recipe/third_party/scripts/fetch.sh"
printf 'Build recipe: %s\nmpv: %s\nlibplacebo: %s\n' \
    "$recipe_commit" "$mpv_commit" "$libplacebo_commit" > "$recipe/SOURCE-REVISIONS.txt"

# The working trees include the submodule sources. Omit local Git metadata
# and duplicate download archives from the distributable archive.
archive=huehuecoyotl-macos-libmpv-sources.tar.gz
COPYFILE_DISABLE=1 tar --exclude=.git -czf "$stage/$archive" -C "$stage" \
    libmpv-macos-source/README.md \
    libmpv-macos-source/SOURCE-REVISIONS.txt \
    libmpv-macos-source/third_party/manifest \
    libmpv-macos-source/third_party/scripts \
    libmpv-macos-source/third_party/src/extracted
mv "$stage/$archive" "$output/$archive"
