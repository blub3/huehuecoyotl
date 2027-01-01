# Huehuecoyotl for Apple platforms

The macOS development build opens local audio and video files and direct HTTPS
media links, including HLS streams. Playback uses the macOS controls for seeking,
volume, fullscreen video, and audio and subtitle selection when tracks are available.

Local MKV files, including files on Finder-mounted shares, use libmpv and FFmpeg.
This follows the Linux player’s renderer and keeps playback in the same Mac window.
The libmpv controls support pause, seek, ten-second jumps, volume, and fullscreen.
Open **Audio Tracks** or **Subtitles** to choose a track by language and title,
or choose **Off** to hide subtitles. The player lists matching subtitle files
next to the video when it can read the folder. Choose **Add Subtitle File…** to
open a separate subtitle file for the current video. For videos playing in
AVKit, this action opens the video in libmpv at its current position. The
library remembers libmpv audio and subtitle languages and the **Off** setting.

Open **Chapters** to browse the current video's chapter titles and start times.
Choose a chapter to jump to it, or use **Previous Chapter** and **Next Chapter**
with the buttons or the Page Up and Page Down keys. The libmpv seek bar marks
chapter starts.

Use the speed menu for the Linux presets from 0.5× to 2×, or choose **Normal**
to return to 1×. The **Playback** menu and ⌘[ / ⌘] change speed in 0.25× steps
within the player's supported range. Changing speed while paused keeps playback
paused and sets the speed for when it resumes.

Use **Play Next** or **Add to Queue** on a library video to add it to the
**Playback Queue**. Open it from the Playback menu or mini player to play, reorder, or
remove upcoming entries. Select the title in the mini player to return to Now
Playing. The app remembers upcoming entries across launches.
After a video finishes, queued entries play first. With **Automatically Play Next
Episode** enabled, the next available episode in the show plays when the queue
is empty.

Linux is the reference for macOS feature and playback behavior. The Mac app uses
the same Rust core and SQLite catalog to scan movie and show folders. In
**Settings → Sources**, add a folder, rescan, or remove it from the catalog. Open a movie or
show from the corresponding library view to play a local file supported by AVKit or libmpv.
The app remembers read-only access to the folders you choose.

Use **Search Library** in the toolbar or press **⌘F**. Choose **Library**, a media
type, or **This Collection** from the search suggestions. Search includes
episodes and music playlists. Choose **Show All Results** to open the full
results in the library. Press Escape to dismiss suggestions, or use the clear
button to start another search.

The row below the toolbar names your previous page. Select it or press **⌘←**
outside a text field to go back. Press **⌘→** to go forward. Open **View** for
sorting and filters and **Playback** for queue and player actions. In a video
collection, combine search with **All**, **Unwatched**, or **Saved Offline** and
sort by **A–Z**, **Recently Added**, or **Year**. A show is unwatched while it has
a regular episode in the catalog that you have yet to watch.

In **Settings → Sources**, choose **Add Source…** and select **Music** as the
folder’s media type. Browse, search, or sort albums, then open an album to
see its artwork and tracks by disc. **Play Album** starts at the beginning.
Select a track to start there, and playback continues in album order. Use
**Next Track** in Now Playing to skip ahead. Catalog music uses the shared
libmpv engine to preload the next track for gapless playback when consecutive
tracks use a compatible audio format. A format change may reopen the audio
output. AVFoundation still plays supported files opened outside the catalog.

In **Settings → Playback → Music**, set **ReplayGain** to **Off**, **Track**, or
**Album**. Track mode uses each track’s gain tag, while Album mode preserves
volume differences within an album. **Bit-perfect Music** requests exclusive
access to the system audio output and plays at 1× and 100% app volume with
ReplayGain bypassed. Turning it off during playback restores the previous music
speed, volume, and ReplayGain selection. Now Playing shows the source and
output sample rates and channel counts, and whether the output is exclusive,
converted, or shared. If exclusive access is unavailable, playback continues in
shared mode.

Use **Music Output** to follow **System Default** or choose a connected Core
Audio device for catalog music. You can switch devices during playback, and
the app remembers the selection. Settings and Now Playing show the active
device and whether Core Audio granted exclusive access. If the device can't
open exclusively, the app tries it in shared mode. If the device is unavailable,
playback uses the system default in shared mode and the app remembers the
preferred device for when it reconnects.

In **Music → Artists**, search artist names and open an artist to browse releases
by type and find albums they appear on. **Music → Tracks** lists artist, album,
duration, audio format, and play count. Search, sort, or filter the track list,
then select a track or use **Play Tracks** to play the current results in order.

Choose **Edit Tags…** on a track, album, or artist. Pick the scope and edit
the fields that apply to it. When a MusicBrainz match has values, you can fill
in those tags and choose to write its identifiers. **Review Changes** shows
the before and after values and flags offline, read-only, and archived files.
For local folders, including shares mounted in Finder, select the original
source folder to authorize writes for the edit. **Save Tags** updates the
files and refreshes the catalog. The results list any skipped or failed files.

In **Settings → Metadata → Artist Pictures and Biographies**, save a
TheAudioDB key for pictures and biographies, or a Fanart.tv key for pictures,
backgrounds, and logos. Enable **Look Up Metadata Online** to download artist
information. The providers use the artist’s MusicBrainz ID, so a portrait or
biography appears when a matched artist has one in the chosen provider.
Existing matches are picked up in the background when a provider key is saved.

Choose **Fix MusicBrainz Match…** on an album to search by title and optional
artist, or paste a MusicBrainz release or release-group link. Compare editions by
date, country, label, and format, and review their track titles and lengths
alongside the library. **Use This Release** saves a manual match in the catalog.
MusicBrainz matching uses **Look Up Metadata Online** in **Settings → Metadata**.
Choose **Fix MusicBrainz Match…** on an artist, or Control-click a track and
choose the same action. Artist results show disambiguation and how many of your
albums match. Recording results compare title, credits, and duration. Search
by name or title, or paste a MusicBrainz artist or recording link. Choosing a
match locks it in the catalog and preserves the original audio files and tags.

Choose **Match Again Automatically…** on an album or artist page, or by
Control-clicking an album, artist, or track. MusicBrainz updates confident
matches and opens the manual picker when several candidates fit. A manually
chosen match requires confirmation before the retry.

In **Settings → Metadata → MusicBrainz Matching**, choose **Match Music Again…**
to retry unmatched and uncertain items or all albums and artists. **Keep Manual
Matches** is selected by default. The section shows progress, results, and a
**Stop Rematching** button while a run is active.

Choose **Review Matches…** in the same section to see albums with uncertain
MusicBrainz matches. Open an album to compare its saved suggestions with the
library’s track list, or search for a different release. Saving a choice locks
that match and clears the album from the review list.

The macOS Gallery shows artwork and playback actions on dedicated title pages.
Choose a season under **Episodes** and open an episode for its details.
On an album page, the audio format control beside **Tracks** selects the files
for playback and queue actions. **Other Releases** opens a separate edition
with its own track list.

Choose **Edit Artist Name…** on an artist page to display the MusicBrainz name,
the spelling from your files, or a custom name. The choice applies to artist
lists, search, and credits in the library.

Choose **Merge with…** on an artist page to find a duplicate in your library.
Choose the entry to keep and review the combined albums, tracks, playlist
entries, and play counts before merging. Artists with different MusicBrainz
matches are blocked. **Undo Merge** is available for 30 seconds after merging.

Control-click a track, album, or artist to **Play Next** or **Add to Queue**.
Open **Music Queue** from the Playback menu or Now Playing to drag tracks into a
new order, move them from the context menu, play from a specific track, or
remove entries. The queue is saved across launches. Use **Resume Queue** to
pick up playback.

Use **Shuffle** in Music Queue or Now Playing to mix the queue around the current
track. Turning it off restores the original order at that track. The repeat
button cycles through **Repeat Off**, **Repeat All**, and **Repeat One**.
**Next Track** skips ahead even with Repeat One enabled. Both settings are
remembered with the queue.

In **Music → Playlists**, create a personal playlist or use **Add to Playlist…**
on an album or track. Rename, reorder, remove tracks, or delete a playlist from
its page. The six smart playlists follow the Linux rules for hi-res music, play
history, recently added albums, and offline copies. Play in order, shuffle, or
start from a specific track. **Save Offline** downloads the playlist’s network
tracks and shows their progress in **Downloads**.

Choose **Save Offline** on a network movie or episode to keep it on this Mac.
This works with shares in **Sources** and network volumes mounted in
Finder. **Downloads** shows progress and offers pause, resume, retry, and removal
of the local copy. Completed downloads appear under **Saved Offline** and keep
the same watched status and resume position as the original.

On a show’s detail page, use **Save Show Offline** to save its available network
episodes, or select a season and choose **Save Season Offline**. The batch
control shows the number of episodes saved and lets you pause, resume, retry,
or remove the copies for that show or season. Use **Play Season** to start its
next episode. Individual episodes remain available in **Downloads**.

In **Settings → Storage**, choose a folder on this Mac or an attached drive
for new downloads, or switch back to the default. **Space Used** includes
copies in previous download locations. **Clear Offline Copies** removes the
app's saved files from those locations and keeps the original media.

Use **Save As…** on a movie or episode to export a copy. Choose the destination
folder and enter the filename in the save dialog. Use **Save Season As…** for
the selected season or **Save Show As…** for every available episode of a show.
Those exports put the episode files in the chosen folder. The app asks before
replacing existing files. **Downloads → Exports** shows progress for each file,
lets you pause or cancel an export, and can reveal the finished file in Finder.
Removing a completed export entry keeps the exported file.

In **Settings → Sources**, select **Add Source…** to choose a local folder or
connect to SMB, NFS, WebDAV, SFTP, FTP/FTPS, or S3. **Nearby Servers** discovers
servers with Bonjour. Choose a server to fill in its address and protocol or
use **Connect by Address…**. For SMB, enter your credentials and choose **List
Shares**, or enter the share name. SFTP requires the server's SHA-256 fingerprint.

Expand a saved share to see its **Folders to Scan**. Use **Add Folder…** or
**Remove…** to change the scan list. These actions reuse the saved share
connection, and the share stays saved when the scan list is empty. The app
stores share passwords in Keychain. Use **Update Sign-In…** in the share’s
management menu when the password changes. A scan folder’s **Browse Files…**
action opens audio or video through libmpv. Catalog videos retain resume and
watched state.

Huehuecoyotl checks Keychain silently at startup. When macOS requires approval
for a saved credential, use **Use Saved Sign-In…** in the share’s **Manage…**
menu or **Use Saved Key…** in **Settings → Metadata**.

Select a movie or show to open its details. Shows open on the season containing
the next episode. Use the season picker to browse other seasons, and select an
episode to see its details or play it. To download posters, episode stills, and
metadata, add a TMDB API key in **Huehuecoyotl → Settings**. Titles and episode
numbers come from the filenames until online metadata is available.

Open **Fix Match…** on a movie or show to search TMDB by title and year or
paste a TMDB link or IMDb ID. Review the selected match before applying it.
If the entry belongs in the other collection, switch between Movie and TV Show
and review which files will move. Manual choices survive rescans. Use
**Match Automatically Again** to ask TMDB for a fresh automatic match.

**Continue Watching** on Home lists unfinished videos. Choose a title to resume,
or use its context menu to start over or mark it watched. Movies and shows also
have a watched toggle. Like Linux, the app remembers video positions from 30
seconds onward and marks a video watched at 92% or when playback ends.

## Audiobooks

In **Settings → Sources**, add a local or network scan folder and select
**Audiobooks**. Browse books, authors, series and narrators in the Audiobooks
sidebar. The shared scanner groups audio files into books and reads embedded
chapters, tags, covers and local sidecars such as `metadata.opf`.

The player keeps one timeline across a book’s files, remembers the listening
position and speed, and supports chapter jumps, skip controls and a sleep timer.
Save network books for offline playback or export their files with **Save As…**.
Use **Settings → Playback** to change the default audiobook speed or the skip
intervals. A book with a saved speed keeps it until you choose **Use Default
Speed** in the player. Enable lookups in **Settings → Metadata** to fetch or
correct a book match through Open Library.

## Run on macOS

Use macOS 13 Ventura or newer, Xcode 15.2 or newer, and Rust 1.95 or newer.
Install Rust with [rustup](https://rust-lang.org/tools/install/). For a universal
build, install both desktop targets with `rustup target add x86_64-apple-darwin aarch64-apple-darwin`.
Open `apple/Huehuecoyotl.xcodeproj`
in Xcode, select **Huehuecoyotl** and **My Mac**, and press **⌘R**. The project uses ad hoc
signing for local development and needs no Apple Developer account.

The first build downloads a checksum-pinned [LGPL libmpv development runtime](https://github.com/178meorg/libmpv-macos-build/releases/tag/v0.42.3)
for each requested Mac architecture. Xcode embeds its libraries and build
notices in the app. The download includes the same major libmpv and FFmpeg
versions used by the Linux reference player.

To build and open the app from the repository root:

```sh
xcodebuild -project apple/Huehuecoyotl.xcodeproj -scheme Huehuecoyotl \
  -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath build/apple/DerivedData build
open build/apple/DerivedData/Build/Products/Debug/Huehuecoyotl.app
```

Press **⌘O** to pick a file, use Finder’s **Open With** for registered formats,
or press **⌘L** to enter a media URL. The player opens selected media for reading,
and remembered media-source bookmarks grant read-only access.
The development bundle and build products live under the repository’s ignored `build/` directory.
Build and validate a fresh Carved Stone DMG after each completed macOS milestone.
See the [macOS DMG workflow](../packaging/macos/README.md) for the build command,
installation, and distribution signing.

Try an H.264/AAC MP4 or an MP3 first. Container and codec support follows the OS and
hardware. The first library views list movies and shows from local folders, drives,
and network shares mounted in Finder or added through the network browser.

## Code and tests

- `Huehuecoyotl/` contains the SwiftUI app, file picker, sandbox configuration,
  and the macOS AVKit player view.
- `crates/apple-api/` connects the SwiftUI library views to the existing Rust core
  for folder scans, the catalog, and local and network playback requests.
- `Playback/` is a local Swift package containing media-source validation, a playback
  session, and security-scoped file access. It depends only on Apple frameworks
  and has no AppKit or UI dependency.

```sh
swift test --package-path apple/Playback --scratch-path build/apple/SwiftPM
cargo test --locked -p huehuecoyotl-apple-api
```

The package supports macOS 13, iOS/iPadOS 16, and tvOS 16. Future iPhone and iPad
targets can provide a Files picker and AVKit player controller. An Apple TV target can
provide a remote-friendly source browser and use AVKit’s tvOS controls. Each client
can pass a local file or a direct stream to the same playback session.

The Apple client uses AVFoundation for its native playback path, libmpv for
local MKV and direct network streams, and the shared Rust core for the catalog.

## Mac App Store metadata configuration

Set `COYOTL_MAC_APP_STORE=YES` as an Xcode build setting to select key-free artist
metadata and its credits. The packaging script accepts the same environment
variable for a local Store-configuration DMG. This selects the provider and UI
configuration. App Store distribution signing and submission are separate.

When **Look Up Metadata Online** is enabled, MusicBrainz identifies artists and
releases. Matched artists can receive a Wikipedia introduction and a Wikimedia
Commons portrait via Wikidata. The queries send MusicBrainz IDs, Wikidata IDs,
article titles and file names to those services. The biography and portrait
retain their source and license in the local cache. The existing music and
audiobook lookup preference also controls these requests. A stored opt-out
continues to block online lookups.

The Store configuration excludes TheAudioDB and Fanart.tv lookups and their
credential controls. It preserves any existing local artwork and keeps source
credits available for cached images. Commons portraits appear in credited artist
views. Export and background assignment for those portraits require an
attribution-aware workflow. The direct configuration uses its existing providers.
