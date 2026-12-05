# Huehuecoyotl for Apple platforms

The macOS development build opens local audio and video files and direct HTTPS
media links, including HLS streams. Playback uses the macOS controls for seeking,
volume, fullscreen video, and audio and subtitle selection when tracks are available.

## Run on macOS

Use macOS 13 Ventura or newer and Xcode 15.2 or newer. Open `apple/Huehuecoyotl.xcodeproj`
in Xcode, select **Huehuecoyotl** and **My Mac**, and press **⌘R**. The project uses ad hoc
signing for local development and needs no Apple Developer account.

To build and open the app from the repository root:

```sh
xcodebuild -project apple/Huehuecoyotl.xcodeproj -scheme Huehuecoyotl \
  -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath build/apple/DerivedData build
open build/apple/DerivedData/Build/Products/Debug/Huehuecoyotl.app
```

Press **⌘O** to pick a file, use Finder’s **Open With** for registered formats,
or press **⌘L** to enter a media URL. The app has read-only access to user-selected files.
The development bundle and build products live under the repository’s ignored `build/` directory.

Try an H.264/AAC MP4 or an MP3 first. Container and codec support follows the OS and
hardware. The native client is at the playback stage. Library scanning, watch history,
metadata and direct network-share protocols are future work. Files selected on drives or
shares already mounted in Finder use the same local playback path.

## Code and tests

- `Huehuecoyotl/` contains the SwiftUI app, file picker, sandbox configuration,
  and the macOS AVKit player view.
- `Playback/` is a local Swift package containing media-source validation, a playback
  session, and security-scoped file access. It depends only on Apple frameworks
  and has no AppKit or UI dependency.

```sh
swift test --package-path apple/Playback --scratch-path build/apple/SwiftPM
```

The package supports macOS 13, iOS/iPadOS 16, and tvOS 16. Future iPhone and iPad
targets can provide a Files picker and AVKit player controller. An Apple TV target can
provide a remote-friendly source browser and use AVKit’s tvOS controls. Each client
can pass a local file or a direct stream to the same playback session.

The Apple client uses AVFoundation for its first playback milestone. To share the
existing Rust library and network features in a later milestone, start with the
headless core API and assess an Apple-compatible bridge. Validate codec compatibility
with real media when deciding whether to support a second playback engine.
