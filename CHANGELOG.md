# Changelog

All notable changes are listed here. The format follows Keep a Changelog; versions follow SemVer.

## Unreleased

- Use the public developer handle in macOS About, hide Home shelf scroll indicators, align empty audiobook navigation, recover corroborated collaboration credits, and rebuild audiobook indexes when scan signatures survive missing catalog files.

- Improve macOS credential field visibility, library navigation and scroll restoration; add a first-run and update setup review, primary artist ownership and secondary release appearances, and edition-aware About links.

- Build and test both macOS editions from the same commit, with key-free artist metadata in the Mac App Store configuration.
- Start the native macOS client with local audio and video playback, direct HTTPS and HLS playback,
  and a shared AVFoundation Swift package for future iOS, iPadOS and tvOS clients.
- Add native macOS Sources, Movies and Shows views using the Linux app's Rust scanner
  and catalog, with remembered read-only folder access and local playback from the library.
- Play local MKV files in the native macOS app with libmpv, including files on mounted shares.
- Resume videos, set watched status, and find unfinished videos on the macOS Continue Watching
  list using the same playback state rules as Linux.
- Browse movie, show, and episode details on macOS, with posters, TMDB metadata, and a season picker.
- Correct movie and show matches on macOS with TMDB search, a preview, and manual match locking.
- Browse network shares on macOS and play audio and video directly through the shared streaming backend.
- Discover nearby file servers on macOS with Bonjour, list SMB shares, and reconnect to saved folders on launch.
- Select audio and subtitle tracks by name on macOS, load external subtitle files, and remember track preferences for cataloged videos.
- Browse chapter titles and timestamps on macOS and jump directly or use the previous and next chapter controls.
- Change playback speed on macOS with preset rates, quarter-speed steps, and a return to normal speed.
- Queue videos on macOS and automatically advance to the next available episode when playback ends.
- Search movies and shows on macOS, with collection filters and sorting from the Linux catalog.
- Save network movies and episodes for offline playback on macOS, with a Downloads view to manage copies.
- Save entire network seasons and shows on macOS, with aggregate progress and controls for their offline copies.
- Choose an offline storage folder, check space used, and clear saved copies in macOS Settings.
- Export a movie or episode to a chosen folder with **Save As…** on macOS and track it in Downloads.
- Export every available episode of a season or show to a chosen folder on macOS.
- Scan music folders on macOS, browse and search albums, and play tracks in album order.
- Browse artists, releases, and tracks on macOS, and play the current track search or filter in order.
- Add music to a persistent macOS queue, reorder or remove tracks, and resume the queue after relaunch.
- Shuffle the macOS music queue and repeat one track or the full queue using the shared Linux queue behavior.
- Create, edit, play, and save personal playlists on macOS, with all six Linux smart playlists.
- Preload the next track in the macOS music queue for gapless playback across compatible tracks.
- Add ReplayGain and exclusive Core Audio playback for macOS catalog music, with signal status in Now Playing.
- Select the macOS catalog music output device and see the active route and exclusive status.
- Edit track, album, and artist music tags on macOS with a preview and per-file results.
- Fix album matches on macOS by comparing MusicBrainz releases and locking the chosen edition.
- Fix artist and recording matches on macOS with album overlap and track comparisons from MusicBrainz.
- Match albums, artists, and tracks again automatically on macOS, with confirmation for manually chosen matches.
- Match the macOS music library again in bulk, with progress, Stop, and manual match protection.
- Review uncertain MusicBrainz album matches in one place on macOS, with saved suggestions and track comparisons.
- Add the macOS Gallery library, with artwork-led title pages, season navigation, and audio format selection beside the album track list.
- Find and merge duplicate music artists on macOS, with a preview and a 30-second undo.
- Choose the MusicBrainz, file, or custom display name for a music artist on macOS.
- Browse books, authors, series and narrators on macOS, with audiobook chapters, resume, speed, and sleep timers.
- Set default audiobook speed and skip intervals in macOS Playback settings.
- Keep macOS Keychain checks silent at launch and let users authorize saved sign-in from Settings.
- Simplify the macOS library sidebar and move source management to Settings. Expand a saved share
  to add or remove scan folders while keeping its connection, even when the scan list is empty.
- Show a single Library back control in macOS Now Playing for music.
- Play tracks directly from macOS library rows, with a current-track indicator and independent More Actions.
- Show the original stone-carved Huehuecoyotl artwork in the macOS sidebar when there is room.
- Package macOS test builds in a Carved Stone drag-and-drop DMG with a custom volume icon.

## 3.1.0 – 2026-12-05 (Linux and Windows)

- Music and audiobooks in archives (#225): albums and audiobooks inside ZIP, tar, RAR and 7z archives are scanned like folders, with their tags, covers and `metadata.opf`, and play without unpacking. A tag-less album or book is named after its archive. Locked archives try your archive passwords. Edit tags leaves files inside archives as they are and says why.
- Archives (#194): archive passwords are hidden in the diagnostics export like share passwords, should one ever reach a log. Split, encrypted RAR sets are now tested on every kind of share (SMB, NFS, WebDAV, FTP, S3, SFTP).
- Scene-named episodes (#212): a short, lower-case file name in a release folder, such as `Show.S06E01.Title-GRP/grp-show.s06e01-1080p.mkv`, is now an episode of its show instead of a movie, also inside an archive. Items grouped wrongly before are corrected at the next scan while they are unmatched and unplayed.
- SMB: the published `smb` 0.12.3 replaces the patched copy in `third_party/smb`. It fixes a connection that could stall for good after many slow requests (credits granted on pending replies were lost) and folder listings that could hang or keep the folder open when stopped early. A hidden temporary file left on a share by a copy that a dropped connection cut off is now removed by the next write into that folder. Building needs Rust 1.93.
- SFTP with RSA keys and OpenSSH certificates (#200): SFTP shares can log in with RSA keys, signed with SHA-2 (never SHA-1), and with OpenSSH user certificates. A certificate next to the key (`id_ed25519-cert.pub`) is found and used, or one can be chosen; Sign in and Edit share show who it is for and until when, and an expired one says so.
- S3-compatible storage (#199): shares on S3 and the servers that speak it, such as MinIO, Garage, Ceph or rclone, with an access key ID and a secret key kept in your system's keyring, a bucket and an optional folder in it, the region and path-style addressing, over HTTPS by default. Videos stream with ranged reads; large files upload in parts. Renaming on S3 copies and deletes, so it is not atomic. A wrong secret key says so.
- Client certificates and access tokens (#198): FTPS and WebDAV shares can sign in with a client certificate, a PEM file with its key or a PKCS#12 file (.p12, .pfx), its passphrase kept in your system's keyring. A Security section in Sign in and Edit share shows who the certificate was issued to and until when. WebDAV shares can use an access token instead of a password. Test connection says "Client certificate refused" or "Token refused" when that is the cause.
- FTPS (#197): FTP shares can be encrypted, explicit (AUTH TLS, port 21) or implicit (port 990), with protected data connections. A server certificate your system does not trust, such as the self-signed one of many NAS, is shown in Sign in with its fingerprint, issuer and validity, and can be trusted for this share only; a different certificate later is refused. The same applies to WebDAV over HTTPS. A share can name a CA certificate file for servers signed by your own authority, and Edit share shows the trusted certificate and can forget it.
- Encrypted ZIP (#215): ZIP archives encrypted with ZipCrypto or AES (128, 192 or 256 bit), stored or compressed, also split, are read without unpacking, and archive passwords open them like RAR and 7z. In large ZipCrypto archives seeking back is slow.
- Archives on the media page (#207): a movie or episode inside an archive shows a badge, In archive or Split archive · N parts, that opens its parts with their sizes, the last check and whether the file is stored or compressed (seeking can be slow). A locked one offers Add password… in place of Play; an incomplete or damaged one names the missing or broken parts, with Check again.
- Archive passwords (#206): Settings → Archives keeps passwords for encrypted RAR and 7z archives in your system's keystore. Locked archives try them in the background and remember the one that fits, so their videos appear without a rescan; the eye button shows a password while its row is focused, and removing one that opened archives names what can no longer play. The tab also sets the buffer for compressed archives (16 to 1024 MB), the scan depth and Skip damaged archives. Schema 20.
- Archives (#204): 7z archives, also cut into `.7z.001` …, stored or compressed with LZMA or LZMA2, solid, and encrypted with AES-256 (also their headers), are read without unpacking and scanned like the other archives. In solid archives seeking back is slow.
- Archives in the library (#205): videos inside ZIP, tar and stored RAR archives in your folders become library items and play without unpacking, also from folders on this computer; Save and Save as write the video file itself, not the archive. A split set counts once. Sets with missing parts (named), parts shorter than their headers, broken headers or a password are noted on their folder in Sources ("N archives need attention") and, by default, not opened again until one of their files changes. Schema 19.
- Archives (#203): RAR 4 and RAR 5 archives stored without compression, also split (`.part1.rar` …, `.rar` + `.r00` …) and encrypted (file data and headers), are read without unpacking; compressed RAR is listed as not supported.
- Archives (#202): a reader for ZIP (also ZIP64, spanned `.z01` … `.zip` and pieces `.zip.001` …), tar, `.tar.gz` and `.tgz` that offers the files inside an archive like a folder, on local disks and shares, without unpacking.
- Network shares (#196): the port field shows the standard port of the chosen protocol (and of HTTPS for WebDAV). A port you type is kept when the protocol changes, clearing the field brings the standard port back, and ports outside 1 to 65535 are refused.
- Governance: while CI is unavailable, packages may be built from the release tag on a maintainer's Linux machine or a dedicated Windows build VM, with passing tests, checksums and a note in the release.
- Windows packages in releases (#23): a portable zip and an MSIX (Start menu, file associations for video files, uninstall in Settings), both unsigned for now (the unsigned MSIX needs Windows 11; Windows 10 uses the zip), plus winget manifests for later. The Visual C++ runtime now ships next to `coyotl.exe`, so the separate `vc_redist.x64.exe` is gone. CI and releases share one Windows workflow, and CI test-installs the MSIX. The release also carries the exact LGPL sources of the Windows libmpv bundle.

## 3.0.1 – 2026-11-23 (Linux)

- Now Playing full screen (#191): the Back bar and its trail fade out with the controls when idle, and come back on a mouse move or key press.
- F11 on Now Playing enters and leaves full screen again (#191).

## 3.0.0 – 2026-11-23 (Linux)

- Your library folder (#150). Settings → Library picks a folder on this computer or a writable share, checks it, and holds Movies, TV Shows, Music and Audiobooks. Changing it moves your copies one by one, each checked before the old one is removed, or starts empty and keeps the old copies as a normal folder. What is in the library stays when its original is deleted or its source removed. Schema 17; a library that 3.0 has opened cannot be opened by 2.9.
- Names for library copies (#152): movies, shows, music and audiobooks get consistent folder and file names from their matched metadata, with IDs, disc numbers and track artists where they belong. Settings → Library shows an example.
- Metadata for library copies (#153): every MusicBrainz ID, ISRC and barcode is stored and can be written into a copy's tags (FLAC, Ogg, Opus, MP3, M4A, M4B), keeping ReplayGain and audiobook chapters. Movies and episodes get an `.nfo` beside the file.
- Add to Library (#154): copy a song, album, artist, movie, show or book into your library, named and tagged, with a preview first. The originals stay where they are. Imports under Downloads shows progress and what waits for you; importing something again copies nothing, and an unsure match or an occupied folder waits instead of being guessed or overwritten. Schema 18.
- Review of imports (#155): an unsure match waits for your choice, or imports with its own names. The same album or film in another quality can become another version, replace the library's copy (the old files go to a `.trash` folder in the library) or be left out. A folder holding other files is never written into.
- Automatic import (#156): per media type, new items in the folders you watch are copied into your library once they are matched. Unsure ones wait for you, and what was already in a folder when you started watching it stays where it is.
- Edit tags (#157): change the tags of a song, an album or all of an artist in your files, after a preview of every change. Read-only and unreachable files are reported and left alone, and a file changed meanwhile is not overwritten. Files are never renamed or moved. Under Flatpak, allowing writes now accepts only the folder that really holds these files.

## 2.9.2 – 2026-11-23 (Linux)

Linux release as a Flatpak bundle. Built locally (GitHub Actions is disabled). A missing codec is explained, new libraries ask before their first online lookup, and the licence notices are completed. No migration: the library stays at schema 16.

- A missing codec is explained (#171). When a video has no decoder for its picture or sound, a notice names the codec while the other track keeps playing; if nothing can play, the error says why. Music and audiobooks do the same. In the Flatpak the notice shows the command that installs the codec extension.
- Online lookups are your choice (#165). When you add your first music or audiobook folder, the app explains what goes to MusicBrainz, the Cover Art Archive and Open Library and asks whether to use them or your files only. Nothing is sent before you answer, and the scan of your files does not wait. Existing libraries are not asked.
- Third-party notices name the authors of the SMB library (#163): the `smb` crates' upstream MIT notice replaces a generic template with placeholders.
- Licence boundaries are documented (#164): `docs/PROVENANCE.md` records the logo, icons, FFmpeg bindings and test fixtures. The notices in every package now include the logo's terms and the licence of the FFmpeg-derived types.
- Settings → About shows TMDB's approved logo (#162), next to the required notice and smaller than the app's logo. The notices name its source and terms.
- Writing to network shares (#151, groundwork for 3.0, not used by the app yet): SMB, NFS, WebDAV, FTP and SFTP can write, rename and create folders. A file is written under a temporary name and replaces the old one only when complete; read-only shares and files changed on the server are reported and left untouched.

## 2.9.1 – 2026-11-22 (Linux)

Linux release as a Flatpak bundle. Built locally (GitHub Actions is disabled). One entry per artist and per MusicBrainz release, the artist's name, Merge with…, and linked album editions. The Flatpak now uses the KDE runtime's FFmpeg and comes with a source bundle. Schema 16; 2.9.0 cannot open a library that 2.9.1 has migrated.

- One artist per MusicBrainz artist ID (#146, part of 2.9.1). Artists spelled differently in different albums' tags ("Rosalia", "Rosalía") become one artist when they share their MusicBrainz ID, and unmatched artists whose names differ only in case or accents are one artist too; artists with different IDs stay apart. Albums, playlists and play counts stay. Schema 14; a copy of the database is kept as `library.db.before-14`, and 2.9.0 cannot open the new one.
- The artist's name (#148, part of 2.9.1): a matched artist shows MusicBrainz's spelling (Rosalía), whatever its files say. **Edit name…** on the artist page keeps the spelling of your files or gives the artist a name of your own; your choice survives every scan and match. Your files are never changed.
- Merge with… (#149, part of 2.9.1): on an artist's page, join it with another artist the automatic joins missed ("Beyonce" and "Beyoncé Knowles"). Likely duplicates are listed first; a preview shows which entry stays and what happens; albums, playlists and play counts stay, and your files are not changed. The merge is remembered through rescans and new albums with the old name, and can be undone for 30 seconds. Artists with different MusicBrainz IDs cannot be merged.
- One album per MusicBrainz release (#147, part of 2.9.1). Standard and deluxe editions are separate albums when their release IDs differ, and copies of one release stay versions of one album. The album page lists **Other editions** of the same release group. Migration 16 splits albums that held several releases and keeps play counts, playlists, the queue and saved copies; the database is copied to `library.db.before-16` first.
- The Linux release includes a companion Flatpak source bundle (`io.github.blub3.Huehuecoyotl.Sources.flatpak`) with the exact sources of the bundled libmpv, libplacebo and libass, and `flatpak-BUILDINFO.txt` with the runtime and SDK commits; `packaging/flatpak/README.md` explains how to rebuild them. The app now finds its libraries through `DT_RUNPATH`, so a rebuilt or modified library can be used with `LD_LIBRARY_PATH`. `libmpv-BUILDINFO.txt` (the separate Docker build) is no longer published (#161).
- The Flatpak no longer contains FFmpeg (#161). Playback uses the KDE runtime's FFmpeg 7.1; H.264, HEVC, VC-1 and E-AC-3 come from Flathub's codecs-extra extension, whose libraries are GPL and are not part of this project's release files. Without the extension those formats do not play.

## 2.9.0 – 2026-11-19 (Linux)

Linux release as a Flatpak bundle. Built locally (GitHub Actions is disabled). One Back button on every page, with a trail to go back several pages at once and more Back keys; the mini player with the Now Playing controls, and skip and speed for audiobooks. No migration.

- One Back button (#133, part of 2.9). Every page opened from another shows a Back button at the top left that names the page it returns to (“‹ Pink Floyd”) and goes back one page, to the page as you left it. A section's first page has none; the rail starts over.
- Every page uses the Back button (#134, part of 2.9): movies, shows, albums, artists, audiobooks, playlists, search, Now Playing and the Sources and Settings pages. Artist → album → Back returns to the artist; Back from Now Playing returns to where you opened it. The pages' own back arrows are gone, and Up from a page's top row reaches the Back button.
- The trail (#135, part of 2.9): hold Esc or Back, press Down on the Back button, or right-click it, to see the pages you came through and go back several at once. The way here is shown next to the button.
- More Back keys (#136, part of 2.9): Backspace (not while typing), Alt+Left and the mouse's back button go back too, like Escape and a remote's Back key.
- The mini player gets the Now Playing controls (#137, part of 2.9): Shuffle, Previous, a round Play/Pause, Next and Repeat in fixed sizes, centred, with the times, plus Volume and Now Playing. Nothing moves any more when Play turns into Pause.
- The mini player for audiobooks (#138, part of 2.9): skip back and ahead by your skip times in the places of Shuffle and Repeat, chapter times, and a speed button; **Player** opens the audiobook player.

## 2.8.0 – 2026-11-19 (Linux)

Linux release as a Flatpak bundle. Built locally (GitHub Actions is disabled). Network shares: one share holds several folders, Sources grouped by server, adding several folders at once, adding a share in three steps, and editing a share. Schema 13; a copy of the database is kept as `library.db.before-13`, and 2.7.1 cannot open the new one.

- Network shares hold several folders (#118, part of 2.8). A share (server, share, user, password) is kept once, and any number of library folders belong to it; they use one connection. Existing folders on the same server, share and user are grouped on first start (schema 13; a copy of the database is kept as `library.db.before-13`), and their passwords move to the share's keystore entry. `coyotl-cli share list|add-folders|remove-folder|remove`.
- Sources grouped by server (#119, part of 2.8). The Sources page shows a card for each network share and one for this computer, with their folders inside: what each holds, its count, Rescan and Remove…. Cards open and close with Right and Left and stay as you left them. Removing a folder asks first and says what happens.
- Add several folders at once (#120, part of 2.8). **Add folders** on a share's card shows the share's folders with a quick look inside each and a guess of what it holds; tick several, change a type with one press, and add them together. Folders already in the library are marked. `coyotl-cli share browse SHARE [PATH]`.
- Add a network share in three steps (#121, part of 2.8): the server (found on the network or typed), signing in (an SMB server lists its shares to choose from), and the folders. A share already added opens its Add folders instead of being added twice; leaving before adding folders keeps nothing, no password either. `coyotl-cli share sign-in|add`.
- Edit a network share (#122, part of 2.8). **Edit share** changes a share's address, share name, user or password without losing anything: folders, watched state and saved copies stay, after a check that every folder is found at the new place; a new password is kept only when it works. A share added twice under two names is joined when one is changed to the other's address. A folder's type can be changed (it is scanned again), folders removed or added, and the whole share removed with its password. `coyotl-cli share test|edit|folder-content`.

## 2.7.1 – 2026-11-18 (Linux)

Linux release as a Flatpak bundle. Built locally (GitHub Actions is disabled). Settings with tabs, and matching the music library again matches artists too.

- Fixed: matching the Music library again from Settings now matches artists too (#124, part of 2.7.1). Before, an artist got a match only from its own **Match again**, or when one of its albums changed its match. The run takes the albums first, then the artists without a match; the dialog counts them in.

- Settings with tabs (#117, part of 2.7.1). Settings shows one part at a time, chosen in a tab bar at the top: Metadata, Matching, Appearance, Playback, Audio, Storage, Troubleshooting and About. Left and Right switch tabs, Down enters the one shown; Settings opens on the tab you used last, and "Set up TMDB" and the match dialogs' "Open Settings" open the right one.

## 2.7.0 – 2026-11-18 (Linux)

Linux release as a Flatpak bundle. Built locally (GitHub Actions is disabled). Matching, again: whole libraries and single items can be matched again, searched by hand and corrected, also when a film was taken for a series or the reverse.

- Matching again: one core for every kind (#92, part of 2.7). Any movie, show, album or audiobook can be matched again as if it were new; a search by hand accepts a title or a pasted id or link (TMDB, IMDb, MusicBrainz, Open Library, ISBN); a whole library can be matched again in the background, one library at a time, also after a restart. A match you chose stays unless you include it, and a match is never dropped for an unsure one. `coyotl-cli match …` and `library rematch …`.
- Settings → Matching (#93 to #96, part of 2.7). Match the movies, TV shows, music or audiobooks library again: only the items without a sure match, or everything, keeping the matches you chose yourself unless you say otherwise. Each library shows how much of it is matched; a running one shows its progress and can be stopped; afterwards it says what changed. **Review matches** moved here.
- Fix match, renewed (#97 to #100, part of 2.7). It shows the current match, searches by title and year or by a pasted TMDB or IMDb link or id, offers **Match automatically again**, and says what a choice changes before it is applied (a merge, episodes the new show does not have). A **Movie / TV show** switch fixes items matched as the wrong kind: a film becomes episodes of a show (with the numbers from the file names, other films in the same folder offered too), or a show or episode becomes a film (several files become its versions). Watched state moves with the files; the choice is kept by later scans. Also on episode pages.
- Music: match again and search (#101 to #107, part of 2.7). Albums, songs and artists can be matched again or searched at MusicBrainz from their menus, the album page and the artist page. Album results are exact editions you can compare with your files track by track; songs are compared by length; artists of the same name are told apart by your albums. A choice you made is kept and asked about before it changes. An artist without a match takes the one its album or song names, says so on its page, and brings its other albums along; a locked artist and "Various Artists" never change this way.
- Audiobooks: match again and search (#108 to #110, part of 2.7). **Match again** and **Search Open Library…** replace "Search again" on a book's page; the search shows field by field what a match would add, and your own metadata always stays. Authors are matched too, with their Open Library photo and biography on the author page: on their own when one of their books is matched, or by **Match again** and **Search Open Library…** there, telling authors of one name apart by your books.

## 2.6.0 – 2026-11-18 (Linux)

Linux release as a Flatpak bundle. Built locally (GitHub Actions is disabled). The Music section is redesigned, with playlists and a new Now Playing.

- Music: a new layout (#78, part of 2.6). A top menu with **Albums**, **Artists** and **Genres**, and **Search music** next to it. The **Quality lens** filters albums by **Hi-Res**, **Lossless**, **Several versions** and **Saved** (they combine, and each shows how many albums it finds), together with a genre and a decade; sort by recently added, A–Z, year or most played. Every cover shows the format of the version that plays, gold for Hi-Res. Play, Shuffle and More appear on the focused cover. Sorted A–Z, a letter rail jumps to an initial. **Genres** lists the genres of your music.
- Music: artists at a glance (#79, part of 2.6). Artists are round pictures with how many albums, and how many in Hi-Res, they have. A panel beside them shows the focused artist with **Play all**, **Shuffle**, **Open page**, the start of the biography and the albums. Filters: **Album artists** (now the default), **Everyone credited** and **With Hi-Res albums**; the letter rail works here too.
- Music: Songs (#80, part of 2.6). All your songs in one list with artist, album, length, quality (gold for Hi-Res) and plays; each column sorts, quality best first. Filter by **Hi-Res**, **Lossless** or **Never played**; **Play these** and **Shuffle** play exactly the songs shown, in their order.
- Music: playlists (#81, part of 2.6). Six smart playlists fill themselves: **Hi-Res gems**, **Most played**, **Recently added**, **Not played yet**, **Saved offline** and **Forgotten favourites**. Make your own: **Add to playlist** in the menu of any album or song (also in Now Playing's queue), reorder with Ctrl+↑/↓, remove with Delete, rename or delete. A playlist plays the exact files you added and another version when one is gone; **Save offline** keeps its songs on this computer.
- Music: a new Now Playing (#82, part of 2.6). It uses the whole window, tinted in the colour of the album's cover, with a large cover, the song's format and the signal path drawn as a chain from the file through the app to the output, with a plain verdict (Bit-perfect, Converted or Shared output) and why. The seek bar shows the song's waveform, worked out once in the background. Volume is a slider. Up next is a panel on the right: drag to reorder, or use Ctrl+↑/↓.
- Music: full-screen Now Playing for the living room (#83, part of 2.6). **Full screen** (or F11) on Now Playing shows a large cover, the title in large type, the progress, big controls and the next song, readable from the sofa. Enter plays or pauses, Left and Right jump 10 seconds, Down opens the queue. After five seconds the controls fade and only the cover, title and progress stay; the first key or click brings them back without acting. Back or F11 leaves.
- The database moves to schema 12 on first start (the playlist tables, Now Playing's cover colours and waveforms).

## 2.5.0 – 2026-11-18 (Linux)

Linux release as a Flatpak bundle. Built locally (GitHub Actions is disabled). Audiobooks: library folders can now hold audiobooks.

- Audiobook library (#65, part of 2.5): library folders can hold audiobooks. Adding a folder asks for **Movies and shows**, **Music** or **Audiobooks**, and a network share's **Contains** offers audiobooks too. Each book is one file (M4B, M4A, MP3, FLAC, Ogg, Opus) or one folder of files, with `CD1`/`Disc 1` subfolders in order, on one timeline. Title, authors, narrators, series and number, publisher, year, language, ISBN and description come from `metadata.opf`, `desc.txt`/`reader.txt`, `.nfo`, the tags and the names, in that order. Chapters come from the files (M4B and MP3 chapters), else one per file. Covers from the tags or `cover.jpg`. Audible `.aax`/`.aaxc` books are listed and marked as protected. Rescans read only changed books, and only file headers. Also through `coyotl-cli library add PATH --audiobooks`, `books`, `authors`, `series` and `book ID`.
- Book information online (#67, part of 2.5): audiobooks are looked up at Open Library, by ISBN when the book's metadata has one (one search), else by title and author, at most one request per second with the app's name in every request. Online data fills only what your files leave empty (description, year, language, subjects) and gives books without a cover one; it never replaces your own metadata. Books tagged by MusicBrainz Picard are looked up at MusicBrainz and the Cover Art Archive. Books with several possible matches wait for a choice: **Search again** on the book's page (or `coyotl-cli book search ID` and `book choose ID WORK`). The setting is now **Music and book information online**; off, nothing is sent. Attribution under Settings → About.
- Audiobooks category and player (#66, part of 2.5): **Audiobooks** in the navigation rail with Books, Authors, Series and Narrators; the book grid shows square and portrait covers side by side; filters for unread, in progress and finished books. Book pages with cover, authors, narrators, series, duration, time left, description and chapters; Play or Resume, Mark as finished, Save and Save as… (all of a book's files) and Search again. Series pages list the books in order with their progress, with **Continue series**. The player keeps one timeline across a book's files without gaps and resumes exactly where you stopped, also inside a later file; chapters (previous, next, list, time left in the chapter); skip back and forward; speed from 0.5× to 3.0× without a change of pitch, remembered per book; a sleep timer (5 to 120 minutes or the end of the chapter) that fades out. Home shows **Continue listening**. Starting a book pauses the music and the reverse; the mini player and the media keys follow what played last. Settings → Playback: audiobook speed, skip back and forward. `coyotl --benchmark books` measures the book grid.
- The database moves to schema 10 on first start (the audiobook tables). A copy of the previous database is kept as `library.db.before-10`.

## 2.1.0 – 2026-11-16 (Linux)

Linux release as a Flatpak bundle. Built locally (GitHub Actions is disabled).

- Album versions (#63, part of 2.1): an album that is in your library more than once — in two formats, on two shares, or as a remaster next to the original — appears once, with a mark showing how many versions it has. The album page chooses the version (format, size and where it is, or the edition such as "2011 Remaster"); Play, Shuffle, the track list, the Hi-Res badge and Save follow it. The album opens with the version played last, else the one **Preferred version** asks for, now also **Lossless only**. A track with two files offers both in its menu. **This is a different album** splits a wrong match off for good. The queue remembers the exact files, also after a restart, and plays another version of a track whose file cannot be reached.
- The database moves to schema 9 on first start: copies of one album are merged, with their play counts, the queue and saved copies. A copy of the previous database is kept as `library.db.before-9`.

## 2.0.0 – 2026-11-16 (Linux)

Linux release as a Flatpak bundle. Built locally (GitHub Actions is disabled). Music: library folders can now hold music.

- Music library (#7, part of 2.0): library folders have a content type, video or music. Music folders are scanned from their tags (FLAC, ALAC, WAV, AIFF, MP3, AAC, Ogg Vorbis, Opus, WavPack) into artists, albums and tracks, reading only the tag blocks of each file, with multi-disc albums, compilations, several artists per track, names from folders and file names for untagged files, and covers from the tags or a `cover.jpg`. So far through `coyotl-cli library add PATH --music` and `coyotl-cli music`; the Music section follows.
- Music information online (#11, part of 2.0): albums are looked up at MusicBrainz, one request for albums tagged with their MusicBrainz id, a search otherwise; an album is matched only when the results clearly agree with it, else it goes to "Review matches". Albums without a cover get one from the Cover Art Archive. Settings → Metadata → "Music information online" turns this off (file tags only, nothing sent). Attribution under Settings → About.
- Music section (#10, part of 2.0): **Music** in the navigation rail with Albums, Artists and Recently added; album pages with the tracks by disc, format line, Hi-Res badge, Play, Shuffle and Save; artist pages with albums by release type and "Appears on". Search shows movies, shows, artists, albums and tracks in rows by kind. Home shows recently added albums. Adding a folder asks whether it holds video or music. Works from the local database alone.
- Grids keep loading while much background work runs: a refresh no longer cancels the page being loaded. Music files are not analysed with the media probe (their format comes from the tags). `coyotl --benchmark music` measures scrolling the Albums grid.
- Music playback (#8, part of 2.0): a play queue that keeps playing while you browse, with Play, Shuffle, Play next and Add to queue on albums and tracks, repeat (all or one), and gapless playback between tracks of the same format, also from network shares. Now Playing shows the cover, the format, the seek bar and the queue (reorder, remove, clear); a mini player at the bottom of every screen leads there. The queue and its position come back after a restart. Media keys and the desktop's media controls (MPRIS) show title, artist, album and cover. Starting a video pauses the music. Plays are counted per track, and Home shows "Recently played". Settings → Playback → ReplayGain (off, track or album).
- Artist images and biographies (#12, part of 2.0): optionally, with your own TheAudioDB and Fanart.tv keys (Settings → Metadata), artist pages show the artist's image, logo, background and biography (in your language, else English), and albums without a cover get one, plus disc art. Keys are checked when entered, kept in the system keystore and never logged; without keys nothing is sent to either service. Credits under Settings → About while in use. `coyotl-cli music keys` and `music key PROVIDER`.
- Bit-perfect music (#9, part of 2.0): Settings → Audio → **Bit-perfect music** sends music to the device unchanged (no resampling by the app, no ReplayGain, volume fixed at 100 %, exclusive access on direct ALSA devices), and **Music output** chooses the device for music. Now Playing shows the signal path: source and output format, "Bit-perfect" only when it is, and what the system does otherwise. A device that cannot be opened falls back to the default with a note, never silence. Music has its own volume (Now Playing, media controls). The user guide explains PipeWire's allowed rates; `docs/testing/hires-audio.md` is the checklist for a USB DAC.
- Settings scroll to the focused control when moving with the keyboard or a remote.
- The database moves to schema 8 on first start (the music tables). A copy of the previous database is kept as `library.db.before-8`.

## 1.6.1 – 2026-11-16 (Linux)

Linux release as a Flatpak bundle. Built locally (GitHub Actions is disabled).

- Fixed (#52): the TMDB key field in Settings was empty after every restart, although the key was stored and in use. The app asked for the key's state before it had read the system keyring and was not told afterwards. Settings now shows "Key stored", where the key comes from and when TMDB last accepted it, with Replace key, Test key and Remove key. If no system keyring is available, Settings explains what to do instead of showing an empty field. The key is never shown or logged.
- `coyotl-cli key status`, `key test` and `key remove`.

## 1.6.0 – 2026-11-16 (Linux)

Linux release as a Flatpak bundle. Built locally (GitHub Actions is disabled).

- Show page (#48): every episode has its own version dropdown (when it has several files), technical summary with badges, "Details" panel and Save menu (Save, Save as…, Delete saved copy), with progress and saved or outdated marks on the episode. The selected version drives Play, the details and saving. Right moves into an episode's buttons, Back returns, Menu opens its Save menu. Long seasons load page by page as you scroll.
- Movie and episode pages: Save, Save as… and Delete saved copy are now one Save menu.
- A version whose server is offline but which has a saved copy can be chosen and plays the copy.
- `coyotl --benchmark episodes` measures scrolling a show's episodes while ten of them save.
- `coyotl-cli episodes SEASON` lists a season's episodes with their versions and saved state.

## 1.5.2 – 2026-11-16 (Linux)

- Fixed: after choosing a file or folder in the "Save as…" or storage-folder dialog, the app no longer reacted to the keyboard or a remote until it was clicked.
- Downloads: a saved copy whose file was removed from the server says so and no longer offers "Save again".

## 1.5.1 – 2026-11-16 (Linux)

- Fixed (Flatpak): "Save as…" of a single file tried to write its subtitle files next to it, which the desktop portal does not allow; a hidden temporary file was left in the target folder. Subtitles are now skipped in that case and the app says so; exporting a season into a folder includes them.
- Fixed: the "Saving a copy to …" notice after "Save as…" did not appear.

## 1.5.0 – 2026-11-16 (Linux)

Linux release as a Flatpak bundle. Built locally (GitHub Actions is disabled).

- Save (#4): keep an offline copy of a movie, an episode, a season or a whole show from a network source. It plays from the copy, also when the server is off, and keeps resume and watched state. The detail page shows progress with pause, resume and cancel; "Delete saved copy" removes only the local copy. Saved items have a mark on their cover, and Movies and Shows filter All, Unwatched or Saved. A new Downloads screen lists copies in progress, failed, outdated and done, with the space used; Settings → Storage sets the folder and deletes all saved copies.
- Save as… (#5): copy a movie or episode to a file you choose, or a season or show into a folder, for example on a USB drive. Subtitles go along under the new name. The app keeps no record of exported files.
- Download engine (#3): copies continue after a dropped connection or a restart, are checked against the library's fingerprint, and never fill the disk (a full disk is its own error and leaves no partial file). Playback reads go before downloads and the media analysis. `coyotl-cli download`, `downloads` and `export` drive it headless.

## 1.2.0 – 2026-11-15 (Linux)

Linux release as a Flatpak bundle. Built locally (GitHub Actions is disabled).

Known limitations: no Windows release; a real Dolby Vision file has not been tested; episodes
with several versions use the movie code path without their own test library.

- Versions (#34): a movie or episode with several files has a version selector with labels such as "Director's Cut · 2160p · Dolby Vision · HEVC · TrueHD Atmos · 61 GB · NAS". The page preselects the version played last, else the highest quality (or the smallest file, Settings → Playback). Offline versions are listed but cannot be played. Versions of the same cut share the resume point; another cut keeps its own. "This is a different movie" splits a wrongly merged version into its own entry.
- Fixed: a switched-off server answering "No route to host" was not marked offline.

- Technical details for movies and episodes (#33): a summary line ("4K · HDR10 · HEVC 10-bit · TrueHD Atmos 7.1 · 3 subtitles") with badges, and a collapsible panel with file, video, audio and subtitle details. Files are analysed in the background with the FFmpeg libraries the app already ships, also on network shares (only the start of each file is read), and playback fills in what the analysis could not read. `coyotl-cli probe FILE` prints the analysis.

## 1.1.0 – 2026-11-12 (Linux)

Linux release as a Flatpak bundle. The Windows release follows without a version number yet.

Known limitations: no Windows release; FTPS, Windows servers and integrated graphics are untested;
no gamepad support; the Flatpak bundle is unsigned and not on Flathub. Built locally rather than
by CI (GitHub Actions was unavailable).

- Development builds show their commit, e.g. "1.1.0 (development build 7870d67)" in Settings → About and `1.1.0-dev+7870d67` for `coyotl --version`; only the tagged release shows the plain version.

- Show page (#32): one page per show with a season switcher (tabs, or a list for many seasons) and the selected season's episodes, including the ones TMDB knows but your library does not have (dimmed). The main button plays the next episode, resumes a started one, or offers "Play again". Mark episodes, seasons or the whole show watched; left/right switch seasons, up/down move through episodes, W marks watched.

- Fixed: shows appeared many times in the Shows grid, once per season release folder or even once per episode (#32). The scanner now names a show after the folder above season, release and per-episode folders (or the release name), and the TMDB id is unique per show and movie. Existing libraries are repaired on upgrade without network access: duplicates are merged, watch state is kept. Show matching now handles punctuation differences, country suffixes ("US", "UK"), folder years, and titles used by several shows (decided by the seasons and episodes on disk).


- The Huehuecoyotl logo replaces the placeholder "H" in the sidebar and appears on the welcome card and in Settings → About (#1). All icon sizes, including the MSIX image assets, are generated from `assets/logo/huehuecoyotl.png`; the logo has its own licence (`assets/logo/LICENSE`).
- Cover sizes for windowed and fullscreen layouts (#2): Settings → Appearance sets Small, Medium or Large for each mode (defaults Medium and Large). Grids and the "Recently added" row work out their columns from it, and the focused cover stays in view when switching modes. A sharper 540 px thumbnail tier is downloaded with new posters and made offline for existing libraries.
- SFTP sources in the app (#26): password or SSH key login (Ed25519, ECDSA; the passphrase is kept in the keystore), and the server's host key fingerprint shown before adding, then pinned. Discovered `_sftp-ssh` servers now appear in the list. To build SFTP together with SMB, `third_party/smb` carries the published `smb` 0.12.1 with only its `sspi` dependency raised (upstream fix pending); CI checks that nothing else differs.

## 1.0.0 – 2026-11-11 (Linux)

First stable release, for Linux, as a Flatpak bundle. Windows follows in 1.1 (milestone M5).

Known limitations: no Windows release yet; SFTP shares are not in the app; Windows servers,
FTPS and integrated graphics are untested; no gamepad support; the Flatpak bundle is unsigned
and not on Flathub.

- Fixed: the app crashed after leaving the player and moving around the menu. The video renderer stayed connected to the window after it was freed.
- Fixed: `packaging/flatpak/build.sh --install` wrote a desktop entry that pointed at the sandboxed builder's `flatpak`, so the app was missing from the application menu.
- New app icon (a coyote with a drum and rattle), installed as PNG sizes from 16 to 512 px for Linux and the Flatpak, set as the window icon, and embedded in `coyotl.exe` on Windows. `tools/make-icons.py` regenerates every size from `packaging/icons/source.webp`.

## 0.9.0 – 2026-11-11 (Linux preview)

First release, for Linux only, as a Flatpak bundle. Windows and HDR follow in 1.0.

Known limitations: no Windows build yet; SFTP shares are not in the app; Windows servers,
FTPS and integrated graphics are untested; no gamepad support; the Flatpak bundle is
unsigned and not on Flathub.

- M4 release work (Linux): Flatpak manifest building the LGPL libmpv stack from pinned sources, desktop entry, AppStream metadata and icon; MPRIS media keys; one rotating log file for Rust and Qt with a redacted "Export diagnostics" action; third-party notices generated at build time and shown under Settings → About; startup and scroll benchmarks with a 5,000-movie seeder, run in CI; an index that cuts the Home screen's "recently added" query from 1.2 s to milliseconds on large libraries; user guide; release workflow with SBOM and checksums.
- M3 network: SMB, NFS, WebDAV and FTP library sources, an "Add network share" page with mDNS discovery and a folder picker, share passwords in the OS keystore, `coyotl://` streaming to mpv with adaptive read-ahead and retry, offline tracking with automatic reconnect, a protocol conformance suite against containerised servers in CI. The SFTP backend is built and tested but not in the app yet.
- M2 library: library folders, scanner with move detection, filename parser with an 89-name corpus, persisted job queue, TMDB matching with a review list and "fix match", poster grids, detail pages for movies, shows, seasons and episodes, full-text search, watched state for whole shows, TMDB key in the OS keystore, navigation rail.
- M1 player: Qt Quick shell with embedded mpv video, local files and folders, tracks, resume, keyboard navigation, Rust core over a `cxx` bridge.
