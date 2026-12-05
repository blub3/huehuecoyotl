# Huehuecoyotl 3.1 manual

Huehuecoyotl is a desktop media player for Linux and Windows. It plays the films, series, music
and audiobooks you already have, from folders on your computer or on a network share (a NAS, a
home server, another PC), builds a library with posters, covers and descriptions, remembers
where you stopped, and works with a mouse, a keyboard or a remote.

This manual describes version 3.1.0 (5 December 2026). What changed between versions is in the
[changelog](../CHANGELOG.md).

## Contents

1. [What it can do](#1-what-it-can-do)
2. [Supported media](#2-supported-media)
3. [Install](#3-install)
4. [First start](#4-first-start)
5. [Sources: folders and network shares](#5-sources-folders-and-network-shares)
6. [Media inside archives](#6-media-inside-archives)
7. [Movies and shows](#7-movies-and-shows)
8. [The video player](#8-the-video-player)
9. [Music](#9-music)
10. [Audiobooks](#10-audiobooks)
11. [Matching and metadata](#11-matching-and-metadata)
12. [Save and Save as: playing without the network](#12-save-and-save-as-playing-without-the-network)
13. [Your library: named and tagged copies](#13-your-library-named-and-tagged-copies)
14. [Search](#14-search)
15. [Settings](#15-settings)
16. [Keyboard and remote](#16-keyboard-and-remote)
17. [How files should be named](#17-how-files-should-be-named)
18. [Privacy](#18-privacy)
19. [Where your data lives](#19-where-your-data-lives)
20. [Command line](#20-command-line)
21. [Troubleshooting](#21-troubleshooting)
22. [Known limits in 3.1](#22-known-limits-in-31)

## 1. What it can do

| Area | Features |
| --- | --- |
| Video | Movies and shows in poster grids, show pages with seasons and episodes, versions of one film, technical details, resume and watched state, embedded and external subtitles, hardware decoding |
| Music | Albums, artists, genres, songs and playlists, album versions, gapless playback, a play queue, Now Playing with signal path and waveform, bit-perfect output, ReplayGain |
| Audiobooks | Books, authors, series and narrators, chapters, one timeline across many files, speed per book, sleep timer |
| Sources | Folders on this computer, and shares over SMB, NFS, WebDAV, FTP and FTPS, SFTP and S3-compatible storage; servers are found on the local network |
| Archives | Videos, albums and audiobooks inside ZIP, tar, RAR and 7z archives play without unpacking, also split and encrypted ones |
| Metadata | TMDB for films and series, MusicBrainz and the Cover Art Archive for music, Open Library for books, optional TheAudioDB and Fanart.tv for artist images; every match can be corrected |
| Offline | Save keeps a copy of a file from a share on this computer; Save as exports it anywhere |
| Your library | A folder of your own copies, consistently named and tagged, filled by hand or automatically |
| Use | Keyboard and remote on every screen, a Back button with a trail, English and German, no account and no telemetry |

## 2. Supported media

### Files the library picks up

| Kind | File types |
| --- | --- |
| Video | `.mkv` `.mp4` `.m4v` `.avi` `.mov` `.webm` `.ts` `.m2ts` `.mts` `.wmv` `.mpg` `.mpeg` `.vob` `.ogv` `.flv` `.3gp` `.iso` |
| Subtitle files next to a video | `.srt` `.ass` `.ssa` `.vtt` `.sub` `.idx` `.sup` |
| Music | `.flac` `.m4a` `.mp4` (audio only) `.wav` `.aif` `.aiff` `.mp3` `.aac` `.ogg` `.oga` `.opus` `.wv` |
| Audiobooks | `.m4b` `.m4a` `.mp4` `.mp3` `.ogg` `.oga` `.opus` `.flac`; Audible `.aax` and `.aaxc` are listed but cannot be played (copy protection) |
| Covers next to the files | `cover`, `folder`, `front` (and `album` for music) as `.jpg`, `.jpeg` or `.png` |
| Book metadata files | `metadata.opf`, `desc.txt`, `reader.txt`, `.nfo` |

Music formats in words: FLAC, ALAC, WAV, AIFF, MP3, AAC, Ogg Vorbis, Opus and WavPack.

### What plays

Playback is done by libmpv with FFmpeg. Whether a file plays depends on the codecs inside it,
not on its file name:

- **Windows** ships its own FFmpeg (an LGPL build, decoding only).
- **Linux (Flatpak)** uses the FFmpeg of the KDE runtime. H.264, HEVC, VC-1 and E-AC-3 come
  from Flathub's `codecs-extra` extension, which Flatpak normally installs with the runtime.
  Without it those formats do not play (see [Troubleshooting](#21-troubleshooting)).

When a file has no decoder for its picture or its sound, a notice names the missing codec and
the other track keeps playing.

Subtitles inside the video file (SRT, ASS, PGS, VobSub, WebVTT, MP4 timed text and others) are
offered automatically. HDR video is played tone-mapped to the screen.

### Archives

| Format | Read | Split sets | Encrypted | Notes |
| --- | --- | --- | --- | --- |
| ZIP, ZIP64 | stored and compressed (Deflate) | `.z01` … `.zip`, `.zip.001` … | ZipCrypto, AES 128/192/256 | Seeking back is slow in large ZipCrypto archives |
| tar, `.tar.gz`, `.tgz` | yes | – | – | |
| RAR 4 and RAR 5 | stored (no compression) only | `.part1.rar` …, `.rar` + `.r00` … | file data and headers | Compressed RAR is listed as not supported |
| 7z | stored, LZMA, LZMA2, solid | `.7z.001` … | AES-256, also headers | Seeking back is slow in solid archives |

### Network protocols

| Protocol | Sign-in | Encryption |
| --- | --- | --- |
| SMB 2/3 | user and password, or guest | as the server offers |
| NFS | none (export path) | – |
| WebDAV | password or access token, optional client certificate | HTTPS |
| FTP / FTPS | password or anonymous, optional client certificate | none, explicit TLS (port 21) or implicit TLS (port 990) |
| SFTP | password, SSH key (Ed25519, ECDSA, RSA with SHA-2) or OpenSSH user certificate | SSH |
| S3-compatible | access key ID and secret key | HTTPS by default |

## 3. Install

### Linux

Download `io.github.blub3.Huehuecoyotl.flatpak` from the
[releases page](https://github.com/blub3/huehuecoyotl/releases) and install it:

```bash
flatpak install --user io.github.blub3.Huehuecoyotl.flatpak
```

Then start Huehuecoyotl from your application menu, or run:

```bash
flatpak run io.github.blub3.Huehuecoyotl
```

### Windows

Windows 10 (version 2004 or later) and Windows 11, 64-bit. Version 3.1.0 comes as a portable
zip. Unzip `Huehuecoyotl-3.1.0-windows-x64.zip` anywhere, for example into your Documents, and
start `Huehuecoyotl\bin\coyotl.exe`. Nothing is installed, and the Visual C++ runtime is
included. The package is not signed yet, so SmartScreen warns the first time: choose
**More info → Run anyway**.

To update, replace the folder; your library stays where it is
(see [Where your data lives](#19-where-your-data-lives)). To remove the app, delete the folder.

## 4. First start

While the library is empty, Home shows a short setup guide. You need:

1. **A folder** with your films, series, music or audiobooks, on this computer or on a network
   share. Add it under **Sources**.
2. **Optionally a TMDB key** for posters and descriptions of films and series
   (see [Matching and metadata](#11-matching-and-metadata)). Without it everything still plays,
   and titles come from the file names.

The navigation rail on the left has **Home**, **Movies**, **Shows**, **Music**, **Audiobooks**,
**Search**, **Downloads**, **Sources** and **Settings**. A line at its bottom shows when
folders are being scanned or the library is being updated.

**Home** shows *Continue watching*, *Continue listening*, *Recently added*, *Recently added
albums* and *Recently played*, each once you have something for it.

The app follows your system's language: German or English.

## 5. Sources: folders and network shares

**Sources** shows one card per server: each network share, and **This computer**, with their
folders inside. A folder shows what it holds and how many files it has, with **Rescan** and
**Remove…**. Right opens a card, Left closes it; closed cards stay closed. **Rescan all**
scans everything again.

Each folder holds one kind of media: **Movies and shows**, **Music** or **Audiobooks**. If a
folder has more than one, add its subfolders separately.

### A folder on this computer

Choose **Folder on this computer**, pick the folder and choose **Add this folder**, then say
what is in it. It is scanned straight away, subfolders included. **Browse this computer**
opens a folder and plays videos from it without adding it to the library.

A folder on a disk that is not connected (an unplugged USB drive) is shown as unreachable.
Nothing leaves the library until the folder is back and a scan finds the files gone.

### A network share

Choose **Add network share**. It takes three steps; **←** goes back one.

1. **Server.** Servers that announce themselves on your network (most NAS systems) appear at
   the top. Choose one, or choose the protocol and enter the server's name or address. The
   port field shows the standard port of the protocol; type another one if your server uses it.
2. **Sign in.** Enter what the protocol needs (see below). For SMB, **Show shares** lists the
   shares the server offers you.
3. **Folders.** Each folder shows what is inside (for example "12 videos · 4 folders") and a
   guess of what it holds. Tick the folders you want, press a folder's type to change it, and
   choose **Add N folders**.

Nothing is kept if you leave before adding folders. Passwords, secret keys, access tokens and
passphrases are stored in your system's keyring (the Secret Service on Linux, usually GNOME
Keyring or KWallet; the Credential Manager on Windows), never in the library database.

What each protocol asks for:

- **SMB** (Windows shares, Samba, most NAS; the usual choice): user name and password, both
  empty for guest access, then the share.
- **NFS**: the export path, for example `/volume1/media`. The export must allow connections
  from unprivileged ports (the `insecure` option), because the app does not run as root.
- **WebDAV**: user name and password, or an **access token** instead of a password. Tick
  **Use HTTPS** for an encrypted connection.
- **FTP**: user name and password, empty for anonymous. **Encryption** chooses none,
  **FTPS explicit** (the connection starts plain and switches to TLS; most servers) or
  **FTPS implicit** (TLS from the first byte on port 990).
- **SFTP** (any server you can reach with SSH): a password, or a key file such as
  `~/.ssh/id_ed25519` with its passphrase in the password field. Ed25519, ECDSA and RSA keys
  work (RSA is signed with SHA-2, never SHA-1). An OpenSSH user certificate next to the key
  (`id_ed25519-cert.pub`) is found and used by itself, or you choose one; Sign in shows who it
  is for and until when. After **Connect** the server's key fingerprint is shown: compare it
  with the server's own (`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`) before you trust
  it. If the server later presents a different key, the connection is refused.
- **S3-compatible storage** (Amazon S3, MinIO, Garage, Ceph, rclone and others): the
  **access key ID**, the **secret key**, the **bucket** and optionally a folder in it and the
  **region** (`us-east-1` when empty). **Path-style addressing** puts the bucket in the path,
  as most servers of your own expect; AWS does not.

### Certificates (FTPS and WebDAV over HTTPS)

- **A server certificate your system does not trust**, such as the self-signed one of many
  NAS, is shown with its fingerprint, issuer and validity. Compare the fingerprint with the one
  in your server's settings, then choose **Trust this certificate**. It is trusted for this
  share only, and a different certificate later is refused until you trust the new one.
- **CA certificate**: for servers signed by your own authority, name its PEM file.
- **Client certificate**: for servers that ask who you are, choose a PEM file with its key, or
  a PKCS#12 file (`.p12`, `.pfx`). The Security section shows who it was issued to and until
  when. The certificate stays where it is; the share remembers its place.

### Changing a share

- **Add folders** on a share's card adds more folders of that share without signing in again.
  Folders already in your library are marked.
- **Edit share** changes how the share is reached: address, port, share name, user, password,
  encryption and certificates. **Test connection** checks that every folder is still found.
  **Save connection** keeps all folders, what you have watched and your saved copies. A new
  password is kept only when it works. If the same NAS was added twice (once by name, once by
  address), changing one to the other's address joins them.
- In Edit share you can also change what a folder holds (it is scanned again), remove a
  folder, forget a trusted certificate, or **Remove share…** with all its folders.
- Removing a folder or a share asks first. Its titles leave the library and saved copies on
  this computer are deleted; the files on the server stay.

### When a server is off

Its card shows **offline**, and its films, albums and books stay in the library.
Huehuecoyotl checks again every minute and rescans when the server is back. Pressing Play
always tries the server again, and playback rides out short network drops.

## 6. Media inside archives

Archives in your folders are scanned like folders. Videos inside them become library items;
albums and audiobooks inside them are read with their tags, covers and `metadata.opf`.
Everything plays straight from the archive, without unpacking, on local disks and on every
kind of share. A split set counts once. An album or book without tags is named after its
archive. The formats are listed under [Supported media](#archives).

**On the media page**, a movie or episode in an archive shows a badge: **In archive** or
**Split archive · N parts**. It opens the list of parts with their sizes and the last check,
and says whether the file is stored (plays and seeks like a plain file) or compressed (seeking
can be slow).

**Encrypted archives.** **Settings → Archives** keeps your archive passwords in the system
keyring. Each one is tried on locked archives in the background, and the one that fits is
remembered, so their contents appear without a rescan. A locked item shows **Add password…**
in place of Play. The eye button shows a password while its row is focused. Removing a
password that opened archives first names what can no longer play.

**Damaged and incomplete archives.** Sets with missing parts, short parts, broken headers or
an unknown password are noted on their folder in Sources ("N archives need attention"). The
media page names the missing or broken parts and offers **Check again**. By default such an
archive is not opened again until one of its files changes.

Settings → Archives also sets:

- **Buffer for compressed archives** (16 to 1024 MB): more makes seeking back faster and uses
  more memory.
- **Checking archives during a scan**: **Quick** reads only the first part of a split set and
  checks the others by name and size; **Thorough** reads every part, so a damaged one is found
  during the scan.
- **Skip damaged archives until they change**.

**Save** and **Save as** write the media file itself, not the archive. **Edit tags** leaves
files inside archives as they are and says why.

## 7. Movies and shows

**Movies** and **Shows** are poster grids. **Sort** switches between A–Z, recently added and
year. **All / Unwatched / Saved** narrows the grid to what you have not seen or what is saved
on this computer. Cover sizes are set under Settings → Appearance.

**A movie's page** shows the description, the technical summary (for example
"4K · HDR10 · HEVC 10-bit · TrueHD Atmos 7.1 · 3 subtitles"), **Details** with the file, video,
audio and subtitle tracks, **Resume** or **Play**, **Start over**, the **Save** menu,
**Fix match** and **Add to Library**.

**A show's page** has a season switcher and the episodes of the chosen season, including the
ones TMDB knows but you do not have (dimmed). The main button plays the next episode, resumes
a started one, or offers **Play again**. Episodes, seasons or the whole show can be marked as
watched. Press Right on an episode to reach its own buttons: the version to play, **Details**
and the Save menu.

**Versions.** A film or episode that exists as several files (another cut, another
resolution, a copy on a second share) appears once, with a version selector such as
"Director's Cut · 2160p · Dolby Vision · HEVC · TrueHD Atmos · 61 GB · NAS". The page
preselects the version you played last, else the one **Settings → Playback → Preferred
version** asks for. Versions of the same cut share the resume point. **This is a different
movie** splits off a version that was merged wrongly.

**Watched and resume.** A resume point is kept after 30 seconds. A film counts as watched
once you have seen 92 % of it. Moving or renaming a file keeps its watched state.

## 8. The video player

The player has a seek bar with chapter marks and the buffer, ±10 seconds, previous and next
chapter, playback speed, volume, audio and subtitle selection and fullscreen. Video is decoded
by the graphics card where that is safe.

- **Subtitles.** Tracks inside the file are offered, and so are subtitle files next to the
  video with the same name: `Film.srt`, `Film.en.srt`, `Film.de.forced.srt`.
- **Languages are remembered** per series for audio and subtitles, and per video for loose
  files.
- **The screen stays on** while a video plays.
- Starting a video pauses music or an audiobook.

The keys are listed under [Keyboard and remote](#16-keyboard-and-remote).

## 9. Music

Folders added as **Music** appear under **Music**. A menu at the top switches between
**Albums**, **Artists**, **Genres**, **Songs** and **Playlists**, and **Search music** finds
albums, artists and tracks. Albums and artists come from the tags in your files; untagged files
are named after their folders and file names.

### Browsing

- **Albums.** The **Quality lens** shows only albums in **Hi-Res**, **Lossless**, in
  **Several versions** or **Saved**; the lenses combine and each shows its count. **Genre**
  and **Decade** narrow further, and the sort button orders by recently added, A–Z, year or
  most played. Every cover shows the format that would play ("FLAC 24/96"), gold for Hi-Res.
  Sorted A–Z, a letter rail on the right jumps to an initial.
- **Artists** are round pictures with their number of albums. A panel on the right follows
  the artist you are on: **Play all**, **Shuffle**, **Open page**, the start of the biography
  and the albums. Filters: **Album artists**, **Everyone credited**, **With Hi-Res albums**.
- **Genres** lists your genres; choosing one shows its albums.
- **Songs** lists every song with artist, album, length, quality and play count. Column
  headings sort; **Hi-Res**, **Lossless** and **Never played** filter; **Play these** and
  **Shuffle** play exactly the songs shown.
- **An album's page** shows cover, artist, year, length, the format line with a **Hi-Res**
  badge (lossless music above CD quality), the tracks by disc and **Other editions**.
- **An artist's page** lists albums, EPs, singles and compilations by year, and
  **Appears on**.

### Playlists

Six smart playlists fill themselves: **Hi-Res gems**, **Most played**, **Recently added**,
**Not played yet**, **Saved offline** and **Forgotten favourites** (played often, but not in
the last six months). For your own, choose **New playlist**, or **Add to playlist** in the
menu of any album or song. On a playlist's page, Ctrl+↑ and Ctrl+↓ move a song, Delete removes
it, and **Save offline** saves all its songs on this computer. A playlist remembers which copy
of a song you added; if that copy is gone, another version plays.

### Album versions

When the same album is in your library more than once (as FLAC and as MP3, on two shares) it
appears once, with a mark such as "3×" on its cover. On the album page a button chooses the
version, showing format, size and place. Without a choice the album opens with the version
played last, else the one **Preferred version** asks for: **Highest quality**,
**Smallest file** or **Lossless only**. A track that exists twice in one version offers both
files in its menu. **This is a different album** splits off a wrong one for good.

Copies of one MusicBrainz release are versions of one album. A standard and a deluxe edition
are two albums, linked under **Other editions**.

### Playing

**Play** or **Shuffle** starts an album; Enter on a track plays the album from there.
**Play next** and **Add to queue** put an album or a track after the current one or at the
end. Music keeps playing while you browse. Tracks of the same format play without a gap. The
queue and your position come back after a restart.

The **mini player** at the bottom of every screen has shuffle, previous, play or pause, next,
repeat, the times, volume and **Now Playing**. With a keyboard or remote, press Down from the
last entry of the rail to reach it.

**Now Playing** fills the window in the colour of the album cover. It shows:

- the **signal path** from the file through the app to your output, with a plain verdict
  (**Bit-perfect**, **Converted** or **Shared output**) and the reason;
- the song's **waveform** as the seek bar (it appears a moment after a song first plays);
- **Up next** on the right, reordered by dragging or with Ctrl+↑/↓; Menu offers Play now,
  Remove and Add to playlist.

**Full screen** (or F11 on Now Playing) is made for the sofa: a large cover, the title in
large type, big controls and the next song. After five seconds the controls fade out; the
first key or click brings them back without doing anything else.

### Sound quality

- **Bit-perfect music** (Settings → Audio) sends music to the device as it is in the file:
  no resampling by the app, no ReplayGain, volume fixed at 100 % (turn the volume down on
  your amplifier or DAC). **Music output** chooses the device for music; videos always use
  the system default.
- Devices marked **direct** are the hardware itself (ALSA on Linux, WASAPI on Windows). In
  bit-perfect mode the app uses them exclusively, so no other program can play at the same
  time, and the DAC gets each track at its own sample rate.
- Through PipeWire (the system default on Linux, and every device in the Flatpak, which has
  no direct device access) the system's mixer has the last word, and Now Playing never says
  Bit-perfect. To let PipeWire switch to the usual music rates, create
  `~/.config/pipewire/pipewire.conf.d/10-rates.conf` with

  ```text
  context.properties = {
      default.clock.allowed-rates = [ 44100 48000 88200 96000 176400 192000 ]
  }
  ```

  and restart PipeWire:

  ```bash
  systemctl --user restart pipewire
  ```

- If the chosen device cannot be opened, music plays on the system default and Now Playing
  says so. It never stays silent.
- **ReplayGain** (Settings → Playback) evens out loudness from the tags in your files, per
  track or per album.

### Keeping the music library tidy

- **One artist, one name.** Albums whose tags spell an artist differently ("Rosalia",
  "Rosalía") belong to one artist. **Edit name…** on the artist page keeps your spelling or a
  name of your own.
- **Merge with…** on an artist's page joins two entries of one artist. **Undo** reverses it
  for 30 seconds.
- **Edit tags…** in the menu of a song or album, and on an artist's page, changes the tags
  in your files after a preview of every change. Read-only, unreachable and archived files
  are listed and left alone. Files are never renamed or moved.
- **Artist images and biographies** are optional, with your own keys for TheAudioDB and
  Fanart.tv (Settings → Metadata). Without keys artists show their initials.

## 10. Audiobooks

A folder added as **Audiobooks** becomes a library of books, authors, series and narrators.
Each book is one file (an `.m4b`, or an `.mp3` with chapters) or one folder of files that
play in a row. Parts in `CD1`, `CD2` or `Disc 1` subfolders belong to the book above them.

Huehuecoyotl takes what a book says about itself, in this order: a `metadata.opf` file (as
Calibre writes it), `desc.txt` and `reader.txt`, a `.nfo` file, the tags of the first file
(album = title, artist = author, composer = narrator), and last the folder and file names.
Chapters come from the file; a book of many files gets one chapter per file.

**Browsing.** **Audiobooks** has Books, Authors, Series and Narrators. On Books, the filter
shows all, unread, in progress or finished books. A book's page has **Play** or **Resume**,
**Mark as finished**, **Save**, **Add to Library** and the chapters. A series page has
**Continue series**, which plays the next book you have not finished. Home shows
**Continue listening**.

**The player** shows the chapter and the time left in it and in the book. The seek bar covers
the whole book, with a mark for each chapter.

- Skip back 15 and forward 30 seconds (both can be changed under Settings → Playback).
- Speed from 0.5× to 3.0× without a change of pitch; each book keeps its own speed.
- **Sleep timer**: 5 to 120 minutes, or the end of the chapter. When it runs out, the sound
  fades and the book pauses.
- A book remembers its place every few seconds, also inside a book of many files.
- Starting a book pauses the music, and the reverse. The mini player follows whichever you
  started last.

## 11. Matching and metadata

| Media | Service | Needs |
| --- | --- | --- |
| Movies and shows | [TMDB](https://www.themoviedb.org): posters, descriptions, ratings, episode titles | your own free TMDB key |
| Music | MusicBrainz and the Cover Art Archive: release types, dates, IDs, covers | **Music and book information online** turned on |
| Audiobooks | Open Library: description, year, cover (books tagged by MusicBrainz Picard go to MusicBrainz) | the same setting |
| Artist images, logos, biographies | TheAudioDB, Fanart.tv | your own keys (optional) |

What your files, tags, NFO and OPF files say is never replaced by online data.

**The TMDB key.** Create an account at themoviedb.org, open **Settings → API** there and
request a key for personal use. In Huehuecoyotl, open **Settings → Metadata**, paste the
**API Key** or the **API Read Access Token** and choose **Check and save**. The key is stored
in your system's keyring and never shown again; **Replace key**, **Test key** and
**Remove key** manage it. Metadata is downloaded in the app's language, with English as the
fallback.

**Unsure matches.** When the app is not sure which title a file is, the item goes to
**Review matches** under **Settings → Matching**.

**Fix match** on a movie's, show's or episode's page shows the current match and searches by
title and year, or by a pasted TMDB or IMDb link or ID. **Match automatically again** looks it
up once more. Before a change is applied the app says what changes. A **Movie / TV show**
switch fixes items matched as the wrong kind: a film becomes an episode of a show, or
episodes become one film with several versions. Watched state goes with the files.

**Music.** The **⋯** menu of an album, a song or an artist has **Match again** and
**Search MusicBrainz…**. The search lists the exact editions of an album; you compare one
with your files track by track before using it. **Not this artist?** on an artist's page
chooses another artist of the same name.

**Audiobooks.** A book's and an author's page have **Match again** and
**Search Open Library…** (title, author, ISBN or a pasted link). The search shows field by
field what a match would add.

**A whole library again.** **Settings → Matching** lists your movies, TV shows, music and
audiobooks with how many are matched. **Match again…** looks a library up once more: only the
items without a sure match, or everything. Matches you chose yourself stay unless you untick
that. One library runs at a time, in the background, and continues after a restart.

## 12. Save and Save as: playing without the network

- **Save** (in the Save menu of a film, episode, season, show, album, playlist or book) keeps
  a copy of a file from a network share on this computer. It then plays from the copy, also
  when the server is off, with the same resume point and watched state. Copying can be paused
  and cancelled, and continues after a dropped connection or a restart. Saved items carry a
  ⤓ mark.
- **Delete saved copy** removes only the copy on this computer. When the file on the server
  changes, the copy is marked outdated and offers **Save again**.
- **Downloads** in the rail lists copies in progress, failed and done, and the space they use.
  **Settings → Storage** chooses the folder for new copies and deletes all of them.
- **Save as…** copies a film, episode or book to a place you choose (a season or series into
  a folder), for example a USB drive. The app does not keep track of these copies. In the
  Flatpak, a single file picked in the system's dialog is copied without its subtitle files;
  a season copied into a folder includes them.

## 13. Your library: named and tagged copies

**Settings → Library** sets up a folder of your own copies, on this computer or on a network
share you may write to. It holds `Movies`, `TV Shows`, `Music` and `Audiobooks`. Huehuecoyotl
writes only inside this folder; your other folders and shares are never changed.

**Choosing the folder.** The app checks that the place can be reached and written to, that
your copies fit and that no other source overlaps it. If you already have copies,
**Move them there** copies them one at a time, checks each and only then removes the old one;
**Start empty there** leaves them where they are as a normal folder under Sources.

**Add to Library** is in the menu of a song or album and on the pages of artists, movies,
shows and books. Before anything is copied it shows where the copy goes, how the files will
be named and which tags change. The originals stay where they are. Importing the same thing
again copies nothing.

**Names and tags.** Copies get consistent folder and file names from their matched metadata;
Settings → Library shows an example. With **Write the matched tags and IDs into the copies**,
music and audiobook copies (FLAC, Ogg, Opus, MP3, M4A, M4B) get their MusicBrainz IDs, ISRC
and barcode, keeping ReplayGain and chapters. Movies and episodes get an `.nfo` beside the
file.

**Imports** are listed under **Downloads**: **To review**, **Now** and **Done**. An import
waits for you when

- the item is not surely matched: choose the match, or **Import with its own names**;
- the library already has it: **Add as another version**, **Replace the copy in the library**
  (the old files move to a `.trash` folder inside the library) or **Keep the library's copy**;
- the target folder holds other files: **Use another folder name**. A folder with files the
  library did not put there is never written into.

**Automatic import.** Per media type, Settings → Library switches from **Manual import** to
**Automatically import** and lets you choose the folders to watch. New items there are copied
into your library once they are matched; unsure ones wait for you. What was already in a
folder when you started watching it stays where it is.

**Library only.** What is in your library stays when its original is deleted or its source is
removed. Its page then says **In your library only**.

## 14. Search

**Search** in the rail finds movies, shows, artists, albums and tracks, in rows by kind. A
track opens its album with the track selected. **Search music** inside Music searches music
only.

## 15. Settings

Settings has one tab per part. Left and Right move between tabs, Down goes into the one shown.
Settings opens on the tab you used last.

| Tab | What it sets |
| --- | --- |
| **Metadata** | The TMDB key; **Music and book information online** on or off; keys for TheAudioDB and Fanart.tv |
| **Matching** | **Match again…** per library with its progress; **Review matches** |
| **Library** | Where your library lives; manual or automatic import per media type; the folders to watch; writing tags into copies; a naming example |
| **Archives** | Archive passwords; the buffer for compressed archives; quick or thorough checking; skipping damaged archives |
| **Appearance** | Cover size (Small, Medium, Large), separately for window and fullscreen |
| **Playback** | **Preferred version** (Highest quality, Smallest file, Lossless only); **ReplayGain** (Off, Track, Album); audiobook speed and skip times |
| **Audio** | **Bit-perfect music**; **Music output** device |
| **Storage** | The folder for saved copies, the space they use, **Delete all saved copies** |
| **Troubleshooting** | **Export diagnostics** |
| **About** | The version, credits and all third-party licences |

## 16. Keyboard and remote

Everything works with the arrow keys, Enter and Escape. The rail is on the left: press Left
on the first column of any page to reach it.

Every page opened from another has a **Back** button at the top left that names the page it
returns to, for example "‹ Pink Floyd". To go back several pages at once, hold Escape for
half a second, press Down on the Back button or right-click it: the list shows the pages you
came through.

| Anywhere | |
| --- | --- |
| Arrow keys | Move |
| Enter | Open or activate |
| Escape, Backspace, Alt+←, Back, the mouse's back button | Go back (Backspace not while typing) |
| Hold Escape or Back | Go back several pages at once |
| F11 | Fullscreen on or off |

| In a grid or list | |
| --- | --- |
| P or Play | Play the selected item (Shift+P shuffles music) |
| W | Mark as watched or unwatched |
| I | Open an episode's or book's page |
| Right on an episode | Its buttons: version, Details, Save menu |
| Menu | More actions for the selected item |
| S (Songs) | Sort by the column |
| Delete (Continue watching) | Mark the item as watched |
| Ctrl+↑ / Ctrl+↓ | Move a song in a playlist or the queue |
| Delete (playlist, queue) | Remove the song |

| Video playback | |
| --- | --- |
| Space, K, Enter, Play/Pause | Pause or play |
| Left / Right, J / L | Back or forward 10 seconds |
| Up / Down | Show the controls |
| Page Up / Page Down, Previous / Next | Previous or next chapter |
| Home | Start over |
| A | Next audio track |
| S or V | Next subtitle track |
| + / −, the volume keys | Volume |
| M | Mute |
| [ / ] | Slower or faster |
| , / . | One frame back or forward (while paused) |
| F | Fullscreen |
| Escape | Leave the player (your position is saved) |

| Music and audiobooks | |
| --- | --- |
| Space | Pause or play |
| Left / Right on the seek bar | Music: 10 seconds. Audiobooks: back 15, forward 30 seconds |
| Page Up / Page Down (audiobooks) | Previous or next chapter |
| − / + (audiobooks) | Slower or faster |
| F11 on Now Playing | Full screen |

On Linux the media keys of your keyboard or headset and your desktop's media controls
(MPRIS: the panel, KDE Connect and so on) control playback too, and show title, artist and
cover.

## 17. How files should be named

**Movies and shows.** Title, year, season and episode are read from file and folder names:

```text
Movies/Alien (1979)/Alien (1979).mkv
Movies/Blade Runner 1982 1080p BluRay.mkv
Shows/Firefly/Season 1/Firefly S01E01.mkv
Shows/Firefly/Firefly 1x02 The Train Job.mkv
Shows/Show.S06E01.Title-GRP/grp-show.s06e01-1080p.mkv
```

Release-group noise (resolution, codec, group names) is ignored. Files named `sample` and
folders called `Extras` or `Featurettes` are kept out of the library.

**Music** is read from the tags (title, artist, album, album artist, track and disc numbers).
Untagged files are named after their folders and file names.

**Audiobooks:**

```text
Audiobooks/Ursula K. Le Guin/A Wizard of Earthsea.m4b
Audiobooks/Ursula K. Le Guin/Earthsea/Book 2 - The Tombs of Atuan/01.mp3
Audiobooks/Ursula K. Le Guin/The Dispossessed/CD1/01.mp3
```

## 18. Privacy

- No account, no server of ours, no telemetry, no automatic updates.
- TMDB is contacted only when you have entered a key, to look up titles and download artwork.
- For music, album and artist names go to MusicBrainz and covers come from the Cover Art
  Archive. For audiobooks, titles, authors and ISBNs go to Open Library. When you add your
  first music or audiobook folder, the app asks whether to use these services or your files
  only, and sends nothing before you answer. Change it under **Settings → Metadata → Music
  and book information online**.
- TheAudioDB and Fanart.tv receive MusicBrainz IDs of your artists and albums only if you
  entered your own keys.
- Passwords, keys, tokens and passphrases stay in your system's keyring.
- Discovery listens for servers that announce themselves on your local network (mDNS); it
  does not scan the network.
- The diagnostics export removes server names, user names, addresses, keys, passwords and
  your home folder.

## 19. Where your data lives

| | Folder |
| --- | --- |
| Linux (Flatpak) | `~/.var/app/io.github.blub3.Huehuecoyotl/data/coyotl` |
| Linux (other builds) | `~/.local/share/coyotl` |
| Windows (portable zip) | `%APPDATA%\coyotl` |

This folder holds the library database, artwork and the log. Deleting it resets the library;
your media files are never changed or deleted by that. Saved copies are in its `Saved` folder
unless you chose another one under Settings → Storage. Secrets are in the system keyring under
the service name `coyotl`.

Some versions change the database on first start and keep a copy of the old one next to it
(`library.db.before-N`). A library opened by 3.x cannot be opened by 2.9 or older.

## 20. Command line

| | |
| --- | --- |
| `coyotl FILE` | Play a video file |
| `coyotl --fullscreen` | Start in fullscreen |
| `coyotl --data-dir DIR` | Use another data folder |
| `coyotl --version`, `--help` | Version and options |

In the Flatpak, put `flatpak run io.github.blub3.Huehuecoyotl` in place of `coyotl`.

## 21. Troubleshooting

**A share does not connect.** Check the server and share name, try the server's IP address
instead of its name, and make sure the protocol is enabled on the NAS. **Test connection** in
Edit share names the cause where it can: a refused password, secret key, token or client
certificate, or an untrusted server certificate. For NFS, see the `insecure` option above.

**A film, album or book was matched to the wrong title.** Open it and choose **Fix match**,
**Search MusicBrainz…** or **Search Open Library…**.

**Something in an archive does not appear or play.** Look at the folder in Sources for
"archives need attention" and at the badge on the media page. A locked archive needs its
password under Settings → Archives; compressed RAR archives cannot be read.

**Video stutters on a network share.** Over Wi-Fi, 4K films can need more bandwidth than the
connection has. A wired connection, or SMB instead of WebDAV, usually helps. In a compressed
or solid archive, seeking back is slow; a larger buffer under Settings → Archives helps.

**No picture or no sound, with a notice about a decoder (Flatpak).** Install Flathub's codec
extension, then start the app again:

```bash
flatpak install flathub org.freedesktop.Platform.codecs-extra//25.08-extra
```

**The keyring is missing or locked (Linux).** Settings says so. Install or unlock one (GNOME
Keyring or KWallet) and restart the app; until then a key you enter works only until the app
closes.

**Something else.** Open **Settings → Troubleshooting → Export diagnostics**. It saves a text
file to your Downloads folder with the app's log and version information. Read it before you
post it, because bug reports are public and file or album names can remain in it. Then attach
it to a [bug report](https://github.com/blub3/huehuecoyotl/issues). If the app does not start
on Windows, the log is in `%APPDATA%\coyotl\logs\coyotl.log`.

To start the Flatpak from a terminal with more detailed logging:

```bash
COYOTL_LOG=debug COYOTL_LOG_STDERR=1 flatpak run io.github.blub3.Huehuecoyotl
```

## 22. Known limits in 3.1

- Compressed RAR archives are listed but not read; RAR must be stored without compression.
- Audible `.aax` and `.aaxc` audiobooks cannot be played.
- HDR video is tone-mapped; there is no HDR passthrough.
- Media keys and desktop media controls work on Linux only.
- The Windows package is unsigned, and 3.1.0 ships the portable zip only.
- No gamepad support.
- Renaming on S3 copies and deletes, so it is not atomic.
