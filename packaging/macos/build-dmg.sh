#!/bin/sh
set -eu

root=$(cd "$(dirname "$0")/../.." && pwd)
build="$root/build/apple"
python=${COYOTL_PACKAGING_PYTHON:-"$build/dmg-venv/bin/python"}
derived=${COYOTL_MACOS_DERIVED_DATA:-"$build/DerivedData"}
output=${COYOTL_DMG_OUTPUT:-"$build/dist"}
arches=${COYOTL_MACOS_ARCHS:-"arm64 x86_64"}
tag=${COYOTL_RELEASE_TAG:-}
release=
version=
build_number=

if [ -n "$tag" ]; then
    if ! printf '%s\n' "$tag" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+(-(alpha|beta|rc)\.[1-9][0-9]*)?$'; then
        echo "Expected a release tag like v3.2.0 or v3.2.0-beta.1." >&2
        exit 2
    fi
    case "$arches" in
        "arm64 x86_64"|"x86_64 arm64") ;;
        *) echo "Tagged macOS releases require arm64 and x86_64." >&2; exit 2 ;;
    esac
    version=${tag#v}
    version=${version%%-*}
    case "$tag" in
        *-*) build_number=${tag##*.} ;;
        *) build_number=1 ;;
    esac
    release=--ad-hoc-release
fi

if [ ! -x "$python" ]; then
    if [ -n "${COYOTL_PACKAGING_PYTHON:-}" ]; then
        echo "COYOTL_PACKAGING_PYTHON must point to an executable Python interpreter." >&2
        exit 2
    fi
    python3 -m venv "$build/dmg-venv"
fi
if ! "$python" -c 'import dmgbuild, ds_store, mac_alias'; then
    "$python" -m pip install -r "$root/packaging/macos/requirements.txt"
fi

xcodebuild -project "$root/apple/Huehuecoyotl.xcodeproj" -scheme Huehuecoyotl \
    -configuration Release -destination 'platform=macOS' -derivedDataPath "$derived" \
    ARCHS="$arches" ONLY_ACTIVE_ARCH=NO COYOTL_MAC_APP_STORE="${COYOTL_MAC_APP_STORE:-NO}" \
    CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM= \
    ${version:+MARKETING_VERSION="$version"} ${build_number:+CURRENT_PROJECT_VERSION="$build_number"}

app="$derived/Build/Products/Release/Huehuecoyotl.app"
xcrun lipo -info "$app/Contents/MacOS/Huehuecoyotl"
# Sign nested code first, then seal the app with its sandbox entitlements.
/usr/bin/codesign --force --deep --sign - --timestamp=none "$app"
/usr/bin/codesign --force --sign - --timestamp=none \
    --entitlements "$root/apple/Huehuecoyotl/Huehuecoyotl.entitlements" "$app"
/usr/bin/codesign --verify --deep --strict --verbose=2 "$app"

# The release flag is supplied only for a validated version tag.
"$python" "$root/packaging/macos/package.py" \
    --app "$app" --output "$output" ${release:+"$release"} "$@"
