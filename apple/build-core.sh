#!/bin/sh
set -eu

workspace=$(cd "$SRCROOT/.." && pwd)
local_rust="$workspace/build/apple/rust-toolchain"

if command -v cargo >/dev/null 2>&1; then
    cargo=$(command -v cargo)
elif [ -x "$HOME/.cargo/bin/cargo" ]; then
    cargo="$HOME/.cargo/bin/cargo"
elif [ -x "$local_rust/cargo/bin/cargo" ]; then
    export CARGO_HOME="$local_rust/cargo"
    export RUSTUP_HOME="$local_rust/rustup"
    cargo="$CARGO_HOME/bin/cargo"
else
    echo "error: The shared library requires Rust 1.95 or newer. Install Rust with rustup." >&2
    exit 1
fi

case "$CONFIGURATION" in
    Debug) profile=debug ;;
    *) profile=release ;;
esac
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$workspace/target}"

# Cargo's C dependencies need the SDK path when Xcode places the toolchain's
# compiler on PATH directly, bypassing the system's xcrun compiler shim.
if [ ! -d "${SDKROOT:-}" ]; then
    SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
fi
export SDKROOT

set --

for architecture in $ARCHS; do
    case "$architecture" in
        x86_64) target=x86_64-apple-darwin ;;
        arm64) target=aarch64-apple-darwin ;;
        *) echo "error: Unsupported macOS architecture: $architecture" >&2; exit 1 ;;
    esac

    features=
    if [ "${COYOTL_MAC_APP_STORE:-NO}" = YES ]; then
        features=mac-app-store
    fi
    release=
    if [ "$profile" = release ]; then
        release=--release
    fi
    "$cargo" build --locked --manifest-path "$workspace/Cargo.toml" --target "$target" \
        --package huehuecoyotl-apple-api ${features:+--features "$features"} ${release:+"$release"}
    set -- "$@" "$CARGO_TARGET_DIR/$target/$profile/libhuehuecoyotl_apple_api.a"
done

mkdir -p "$DERIVED_FILE_DIR"
xcrun lipo -create "$@" -output "$DERIVED_FILE_DIR/libhuehuecoyotl_apple_api.a"
