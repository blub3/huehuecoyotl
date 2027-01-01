#!/bin/sh
set -eu

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
/usr/bin/swift "$here/carved-stone.swift" "$root/apple/Huehuecoyotl/Resources/SidebarStoneArtwork.png" "$scratch"
/usr/bin/iconutil -c icns "$scratch/CarvedStone.iconset" -o "$scratch/CarvedStone.icns"
mkdir -p "$here/artwork"
cp "$scratch/background.png" "$scratch/background@2x.png" "$scratch/CarvedStone.icns" "$here/artwork/"
