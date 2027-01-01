# Round 4 · Six targeted corrections

[Interactive before-and-after mockups](macos-round-4-open-points.html)

All six proposals have been approved for implementation. The existing sidebar, settings layout, branding and playback surface are the baseline.

## 1 · Visible credentials

The network connection sheet in `Library/NetworkBrowser.swift` uses SwiftUI grouped-form TextField and SecureField rows without explicit field boundaries or all required placeholders. The Connect by Address screenshot demonstrates how hard it is to identify editable areas. The same issue can affect provider credentials and password renewal.

Use visible focused and unfocused field borders, consistent labels, and meaningful placeholders. Apply the same treatment to `SourcesSettings.swift` and `LibrarySettings.swift`. Retain protocol-specific fields (including SFTP fingerprints, S3 keys and NFS), existing validation and Keychain flow. Test in dark and light mode using generic credentials, keyboard Tab order, saved-share reauthorization and compact windows.

## 2 · Meaningful navigation

`LibraryWindow.swift` now has a root-opening path that clears history, including activation of the already selected section. The remaining cross-section problem is that search results call `submitSearch()` and then inherit the current destination in `openDetail`. A global music result can therefore carry a movie or search-results return path. Check the installed version against the local in-progress changes before editing.

Treat a sidebar destination click as a fresh navigation to that section. When opening a global search result, construct the content's canonical destination and meaningful parent stack managed by `LibraryWindow.swift`. Music search track → selected track context in album → album → Music Library. An episode → season/show → Shows. A movie → Movies. An audiobook → relevant book or series context → Audiobooks. Downloads → Downloads root. Keep the existing inline track information and avoid new standalone player pages. Existing within-section Back restores scroll and selection, and player Library return restores the originating page. A root has no unrelated Back history. Test global search and keyboard Back/Forward, repeated sidebar clicks and playback continuity.

## 3 · First-run and update wizard

`HuehuecoyotlApp.swift` starts the library and opens separate Settings windows. The proposal adds one guided review per fresh install or newly installed app version/build, using a local completion/dismissal marker. The existing Sources, Metadata and Storage settings remain available. On an update, load current state, distinguish valid credentials from items needing attention, and let the user change only selected settings. Later and Back are available. No keychain prompt or authentication request occurs solely because the review opens. Reopen the wizard from Settings. Reuse existing library/credential and storage APIs, respecting the app edition and any provider restrictions. A dismissed wizard does not repeatedly appear on every launch.

## 4 · Main artist and Appears On

The Linux and macOS shared scanner in `crates/scanner/src/music.rs` sets one album parent from the first album-artist credit. Without album-artist tags, a common first track artist is used or a compilation is created. `crates/library/src/music.rs` already displays primary albums based on that parent, while Appears On checks track credits. Release matching enriches artist identifiers, so actual duplicate releases, combined artist tags, credit roles, and the ownership after a rematch need isolated inspection. The screenshot/report does not establish which of these caused the example.

Determine primary release ownership from the matched release's ordered album artists, then file album-artist tags and ordered track credits, preserving manual decisions. Store a stable primary artist for a track without replacing the full credit list. Secondary artists get the canonical album or single in Appears On, including secondary album artists even when not in track credits. Various Artists and real compilations keep their group owner. Consolidate only confirmed duplicate logical releases, preserving distinct formats, file versions, playlists, locks, queue entries and playback history. A manual correction affordance needs a separately approved design if additional interaction is needed.

Verify a generic two-artist single, reverse credit order, a full collaboration, album tracks with guest credits, multiple quality versions and a Various Artists compilation, including rescanning and matching. Do not assign primary ownership in the user's example until confirmed from available credits.

## 5 · Artist page scrolling

`ArtistGalleryPage` hosts `GalleryPage` through a geometry reader. The artist header uses a decorative clipped geometry background that already disables hit testing. `GalleryPage` uses a single vertical ScrollView and the native scroll restoration bridge in `LibraryNavigation.swift`. Live scroll cancels pending restoration; investigate whether delayed restoration, sizing during lazy-grid changes, scroll event routing or another interaction is interfering. The precise root cause remains unverified.

Preserve header artwork and proportions. Give the page's native scrolling first priority, restore saved scroll only on Back, and avoid snapping to older positions when artwork loads. Test a long generic artist page with trackpad, wheel, scrollbar and keyboard, short/narrow/fullscreen windows and repeated Back. The mockup demonstrates the intended scrolling behavior rather than asserting a specific native failure.

## 6 · About Huehuecoyotl

Use the existing macOS About command/panel and the existing app icon. Add the developer website in both editions and the sponsor link in the direct-download edition only. Existing `COYOTL_MAC_APP_STORE` edition guards already distinguish provider settings and credits; reuse the same guard for the sponsor link. Keep legal/provider credits accessible. Verify link targets and verify absence of the sponsor link in the App Store binary's About UI. The proposed link destinations are https://blub3.com and https://github.com/sponsors/blub3.

## Proposed order

1. Credentials and navigation (independent, individually reviewable).
2. Scrolling (test restoration together with navigation).
3. Wizard (reuse the approved credential fields).
4. Primary ownership and Appears On (shared core and both desktop platforms).
5. About (small edition-aware milestone).

After each approved, completed milestone, validate and install a new branded DMG. Apply generic test labels in Git and PRs. Publish only after explicit authorization.

## Implementation and verification


Generic fixtures only. These local universal macOS 3.2.0 builds retain the previously installed Mac App Store feature configuration. The About panel was also tested in the direct-download configuration. The maintainer subsequently authorized publication of beta 17.

| Milestone | Build | Passed | Live checks pending |
| --- | ---: | --- | --- |
| Visible credentials | 12 | Native isolated form rendered in light and dark mode; visible field borders and placeholders inspected. | Live credential entry, keyboard focus traversal and saved-share authentication. |
| Navigation | 13 | Extracted navigation-method fixture passed sidebar root reset, track and album, episode and selected season, audiobook series context, Forward and player return. | Installed-window interaction and live playback continuity. |
| Scrolling | 14 | Native hosted page with 40 generic releases passed delayed layout, Back anchor restoration and scrolling to end. | Original intermittent library issue, hardware trackpad and wheel, and full window-size matrix. |
| Setup wizard | 15 | Isolated setup view passed step sequence, version identity and first-launch/update state. | Interactive first launch, credential changes and storage selection in the installed app. |
| Primary artist and Appears On | 16 | 102 library and 26 scanner tests passed, including collaboration ownership; a separate combined track-credit resolution test passed. Both Rust release architecture builds completed. | Live rematch and library playback with actual collaboration files. |
| About | 17 | Native About panel compiled and rendered in both direct-download and Store configurations. Website target checked in both; sponsor target present in direct binary and absent in Store binary. | Interactive installed-window links and native Apple Silicon launch. |

## Branded DMG validation

| Build | Architectures | SHA-256 | Signing | Notarized | Installed and launched |
| ---: | --- | --- | --- | --- | --- |
| 12 | arm64, x86_64 | `53d01e3885fbec2d28386f6b3a091bd8e3af9b4e87a8e7a117e56ece31b08acd` | ad hoc | No | Yes |
| 13 | arm64, x86_64 | `6380dae8fbb7897985199071cd0054771e65e65384f204f0ffd4af017788f7c3` | ad hoc | No | Yes |
| 14 | arm64, x86_64 | `bf890c3f6647917327016827948f1fb9ebf8eeca5cf9c29eafef739fe69019d0` | ad hoc | No | Yes |
| 15 | arm64, x86_64 | `354d07db42b7ca8a97da497b5107847bf528b3d781ac558df2b78e76113c9625` | ad hoc | No | Yes |
| 16 | arm64, x86_64 | `c3201e5acf1b2d36240db28ba96c849901d643c3ea1b6595d91d8ee50ef0f282` | ad hoc | No | Yes |
| 17 | arm64, x86_64 | `48d4e79cd235a36fb3e496d38b098ce9c707882b879c3714e251a91769824b07` | ad hoc | No | Yes |

Packaging uses the approved Carved Stone design. The macOS DiskImages service initially stalled; creating the image in a temporary directory within the login session restored the normal mount, validation and installation pipeline. Native Apple Silicon runtime has not been tested for these Round 4 builds. Existing library data and preferences are preserved.

The installer’s normal quit request was blocked while the setup wizard was open in builds 15 and 16. Build 15 was closed manually. Before terminating the idle build 16 validation instance, a consistent private SQLite backup passed an integrity check. Build 17 was then installed from the validated image and launched successfully. Verify ordinary Quit and update behavior with the wizard open during a future interactive check.
