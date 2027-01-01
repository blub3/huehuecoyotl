# macOS artist artwork implementation

The approved design combines the Soft Horizon artist page and gallery, Stage Wash Ambient transitions, and the Portrait Panel treatment for narrower images.

## 1. Share artwork across artist surfaces

- Extend the existing catalog with stable image IDs, image roles, source information and the local cache location.
- Collect provider artwork and the cached artwork for the artist and credited releases. Reuse a cached original when multiple views request it.
- Test upgrades from an existing catalog, artwork deduplication, and offline access.

## 2. Add the gallery and artist page background

Depends on ticket 1.

- Open a dedicated window from **Artist Artwork…** inside the artist’s **More Actions** menu. Offer category filters, image and page previews, and a background position control.
- Save Automatic, Selected Image and Off by artist identity. Keep a copy of a selected image through rescans and verify that a rematch uses the new artist’s preference.
- Fade the artwork behind the existing artist information and biography. Verify that the fade reaches the window background before the discography at compact, standard and ultrawide sizes.

## 3. Add Ambient artwork rotation

Depends on ticket 1. The preferred first image option also uses ticket 2.

- Add a rotation interval independent of the Ambient activation delay. Include a five-second interval for verification, a five-minute default and a static option.
- Preload each image before swapping, crossfade, honor Reduce Motion and preserve the clock across tracks from the same artist.
- Cover changes between artists, one-image and no-image fallbacks, inclusion of album covers, and continuous playback.

## 4. Export artwork from the gallery

Depends on tickets 1 and 2.

- Use the native Save panel for eligible images and identify whether the file is a provider original or a cached copy.
- Preserve format and bytes, and reject export into the app’s artwork cache.

## 5. Verify the integrated macOS build

Depends on tickets 1–4.

- Test a representative set of artist collections with and without landscape art. Verify artist page preferences through relaunch, metadata refresh and rescan.
- Verify fullscreen transitions using the five-second interval, same-artist track changes and artist changes. Check narrower imagery, profile settings persistence and playback.
- Verify the signed app bundle in Applications and use generic labels in shared test results.
