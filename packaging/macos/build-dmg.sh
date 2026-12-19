#!/bin/sh
set -eu

root=$(cd "$(dirname "$0")/../.." && pwd)
build="$root/build/apple"
python=${COYOTL_PACKAGING_PYTHON:-"$build/dmg-venv/bin/python"}
derived=${COYOTL_MACOS_DERIVED_DATA:-"$build/DerivedData"}
output=${COYOTL_DMG_OUTPUT:-"$build/dist"}
arches=${COYOTL_MACOS_ARCHS:-$(uname -m)}

if [ ! -x "$python" ]; then
    python3 -m venv "$build/dmg-venv"
    python="$build/dmg-venv/bin/python"
    "$python" -m pip install -r "$root/packaging/macos/requirements.txt"
fi

xcodebuild -project "$root/apple/Huehuecoyotl.xcodeproj" -scheme Huehuecoyotl \
    -configuration Release -destination 'platform=macOS' -derivedDataPath "$derived" \
    ARCHS="$arches" ONLY_ACTIVE_ARCH=NO CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=

"$python" "$root/packaging/macos/package.py" \
    --app "$derived/Build/Products/Release/Huehuecoyotl.app" --output "$output" "$@"
