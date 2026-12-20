# Huehuecoyotl macOS test build

This build is for testing the native media library, playback, and the Carved Stone installer. Use the architecture named in the DMG filename and macOS 13 Ventura or later. The build record lists the version, architecture and notarization status.

1. Open the DMG. In Finder, drag Huehuecoyotl to Applications and eject the mounted image.
2. Launch Huehuecoyotl from Applications. Open **Settings → Sources** to choose a local media folder or network share.
3. Try library browsing, album or episode playback, queue navigation, and playback after a relaunch. Check that the installer showed the carving, both icons, and the Applications shortcut.

An artifact ending in `-internal.dmg` is a local test build. The GitHub beta uses the
`-adhoc.dmg` suffix. See the [macOS installation instructions](../../README.md#install-on-macos)
if macOS asks you to approve the first launch.

Report the app version and build, macOS version, Mac architecture, the shortest steps that reproduce the problem, and what you expected to happen. Use generic labels in shared reports and crop private library names or network addresses out of screenshots.
