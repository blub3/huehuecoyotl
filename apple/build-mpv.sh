#!/bin/sh
set -eu

version=v0.42.3
release="https://github.com/178meorg/libmpv-macos-build/releases/download/$version"
cache="$SRCROOT/../build/apple/libmpv"
frameworks="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
notices="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/libmpv"
mkdir -p "$cache" "$frameworks" "$notices" "$DERIVED_FILE_DIR/mpv"

set --
for arch in $ARCHS; do
    case "$arch" in
        x86_64) digest=72d70bc0bfd63d51f228ab13e08bc3d6383df35df37e81168d9df4474fae2376 ;;
        arm64) digest=714241dbd09f6fc867abcdd3f756c8e89d9164b6296c525c6f15ba87b5ab65eb ;;
        *) echo "error: No libmpv runtime for architecture $arch" >&2; exit 1 ;;
    esac
    name="libmpv-$version-macos-$arch"
    if [ ! -f "$cache/$name/include/mpv/client.h" ]; then
        incoming=$(mktemp -d "$cache/.download.XXXXXX")
        trap 'rm -rf "$incoming"' EXIT HUP INT TERM
        curl --proto '=https' --fail --silent --show-error --location --retry 2 \
            --output "$incoming/$name.tar.gz" "$release/$name.tar.gz"
        printf '%s  %s\n' "$digest" "$incoming/$name.tar.gz" | LC_ALL=C shasum -a 256 -c -
        LC_ALL=C tar -xf "$incoming/$name.tar.gz" -C "$incoming"
        mv "$incoming/$name" "$cache/"
        rm -rf "$incoming"
        trap - EXIT HUP INT TERM
    fi
    set -- "$@" "$cache/$name"
    ditto "$cache/$name/licenses" "$notices/licenses"
    cp "$cache/$name/build-info.json" "$notices/build-info-$arch.json"
done

ditto "$1/include" "$DERIVED_FILE_DIR/mpv/include"
ditto "$1/lib" "$frameworks"
for library in "$1"/lib/*.dylib; do
    [ ! -L "$library" ] || continue
    name=$(basename "$library")
    if [ "$#" -eq 2 ]; then
        xcrun lipo -create "$library" "$2/lib/$name" -output "$frameworks/$name"
    fi
    if [ "${CODE_SIGNING_ALLOWED:-YES}" = YES ]; then
        codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" --timestamp=none "$frameworks/$name"
    fi
done
