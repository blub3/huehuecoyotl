# macOS beta 17 follow-up

[Interactive before-and-after mockups](macos-beta17-followup.html)

The maintainer reported five findings in the installed application. The maintainer approved all four visual corrections. All examples use generic labels.

## Findings and implementation order

1. **Developer identity.** The About view currently contains a personal-name string. Use the public developer handle `blub3` in app-facing credits in both editions. Preserve the existing website and edition-specific sponsor link. Audit the app-facing strings and add a contributor note about the public handle.
2. **Home horizontal scrollbar.** The shared `GalleryShelf` creates a horizontal `ScrollView` with `.scrollIndicators(.automatic)`. The visible indicator in the supplied screenshot is consistent with that code and macOS scrollbar preferences. Apply the approved hidden-indicator option to Home shelves while keeping horizontal gesture and keyboard access. Test with short and long shelves, both scrollbar preference modes, and Back restoration elsewhere.
3. **Empty audiobook alignment.** `LibraryCatalogView.browsePage` uses a compact `VStack` with the section picker and an intrinsic-size empty/loading view. Its outer frame expands, leaving the compact stack centered. Give the browsing stack its available height, anchor the section picker at the top, and center the empty state in the remaining region. Test Books, Authors, Series and Narrators for empty, loading, error and populated states.
4. **Primary artist and Appears On.** The installed catalog has Artist A and Artist B as separately matched artist rows, plus one unlocked unmatched combined artist owning one unlocked unmatched release with one track. The release has a barcode but no MusicBrainz release ID; there is one album-artist credit. The scanner deliberately preserves a single comma-separated artist value because punctuation can belong to a real band name. Beta 17 reconciles ownership only after a confirmed MusicBrainz release or recording credit. Its current release search queries the combined artist as one phrase, which can fail to find a collaboration. Investigate candidate retrieval using the existing artist identities and release evidence, including barcode, title and track count. Reconcile only confirmed credits, retain locks, and safely retire an unused unmatched composite artist once it no longer has references. Test on a private copy of the existing catalog before changing live data; verify Artist A owns the canonical release and Artist B has it exactly once in Appears On.
5. **Audiobook discovery.** Read-only inspection of the installed catalog shows five source rows, including one SMB audiobook source with a recorded scan and zero indexed files. The catalog contains zero audiobook rows. The audiobook scanner recognizes M4B, M4A, MP4, MP3, OGG, OGA, Opus, FLAC and Audible DRM extensions, as well as compatible archives. A scan can record success with zero supported files, and unreadable nested directories are skipped. The installed app’s SMB logs confirmed 256 supported files grouped into 57 plans. The initial scan read 57 books, subsequent scans read zero. Read-only inspection confirmed 57 cached signatures and zero indexed book/file rows. A stale signature was sufficient to skip a plan even when none of its files were still indexed. The same configured NAS folder was accessible through the existing AFP mount and contained 256 supported audio files. The scanner now checks that every expected path still belongs to the cached book before skipping it, and source removal clears obsolete scan signatures. An isolated copy of the installed catalog recovered all 57 books and 256 files through the AFP mount. After one-time authorization for the saved SMB credentials, a separate isolated catalog also recovered all 57 books and 256 files over direct SMB; both unchanged repeat scans performed zero rereads. No media file changes were made.

The native computer-control service failed to start, so interactive checks of the wizard, Back and artist scrolling remain pending. Direct SMB recovery has been verified through an isolated scanner fixture. The catalog findings are from read-only queries and the supplied screenshots. Do not treat them as a completed live interaction test.

The four approved visual corrections and the audiobook scan repair are implemented as separate build milestones. No external publication is authorized for the follow-up builds.

## Verification and DMGs


Generic labels only. The approved visual adjustments and audiobook repair use the existing Store feature configuration in the local universal ad hoc signed DMGs. No external publishing was requested.

| Build | Milestone | Test |
| ---: | --- | --- |
| 18 | Public developer handle | Native About view compiled and rendered in both editions. Public handle verified in both; sponsor link direct only. |
| 19 | Home shelf scrollbar | Native hosted view verified no horizontal scroller and preserved scroll position movement. The preliminary hidden-indicator option failed; the corrected never-visible option passed. |
| 20 | Audiobook section alignment | Native hosted empty layout passed top picker and centered empty content at three viewport sizes. |
| 21 | Artist ownership | Shared library, metadata and scanner unit suites passed (104, 28, 26). A private catalog copy passed primary release exactly once, secondary Appears On exactly once, and preserved unmatched release status. The installed beta 22 live catalog also confirms the composite artist disappeared, the original release and file remain, and the two ordered credits are present with one primary release and one secondary appearance. |
| 22 | Audiobook index recovery | Installed app SMB logs listed 256 supported files / 57 planned books; 57 stale signatures existed with zero file rows. Private copies recovered all 57 books and 256 files both via the existing AFP mount and authenticated direct SMB, with zero rereads on either repeat. Regression tests passed stale partial/all file rows and source removal; muted native Book A playback and seek passed via the mounted NAS archive. |

## Branded DMGs

| Build | Architectures | SHA-256 | Signing | Notarized | Installed and launched |
| ---: | --- | --- | --- | --- | --- |
| 18 | arm64, x86_64 | `04a8fc5e9eba3245f7935435b31c27e6a83ae1e923ad7505ee0b9e3e0fa5c06f` | ad hoc | No | Yes |
| 19 | arm64, x86_64 | `21709625bb9e2197dca9568b27af3c8fb853b39002384deb7bb240ecf84d42ee` | ad hoc | No | Yes |
| 20 | arm64, x86_64 | `7576ebadec0851ac2ebf1a5155aa6b921fa07fe2488ab2c11ddbc8316175737a` | ad hoc | No | Yes |
| 21 | arm64, x86_64 | `0d031884e66a43856be2bee3aa9ce9d6d61c4bd47916a3fc3435fe93169c7b2d` | ad hoc | No | Yes |
| 22 | arm64, x86_64 | `c1c68b8d35b9f66a8e9ba3a4d9c365c49c1f5205eb82ca39e73fb24c01e3341c` | ad hoc | No | Yes |

Live installed-window interaction and native Apple Silicon runtime remain unverified. Direct SMB scan history was verified from the installed app’s logs, and authenticated direct SMB recovery and rescan passed in an isolated catalog. The AFP mount also passed isolated recovery and muted Book A playback. No media file writes were performed. MusicBrainz returned intermittent HTTP 503; local ownership was recovered from the matching artist identities and corroborated file credits without falsely marking the release as provider-matched. The setup wizard blocked normal automatic quit on some intermediate validation builds. Consistent private database backups passed integrity checks before terminating those validation instances; subsequent installation and verified launch succeeded. After the maintainer reconnected the source and started a scan in installed beta 22, the SMB scan read all 57 books and indexed 256 files. Read-only comparison confirmed exactly the same 57 book identities and 256 associated file paths as the authenticated isolated SMB scan, with no missing or extra links. All 57 books have chapter records. The live catalog integrity check passed. Interactive playback of every individual book and installed-window inspection remain pending.
