# macOS DMG builds

Build and validate a fresh DMG after each completed macOS milestone. From the repository root, with the Xcode and Rust versions in the [macOS build guide](../../apple/README.md#run-on-macos), run:

```sh
COYOTL_DMG_OUTPUT="$PWD/build/apple/dist/milestone" packaging/macos/build-dmg.sh
```

Install Python 3.11 or later and both Rust targets before building.

```sh
rustup target add aarch64-apple-darwin x86_64-apple-darwin
```

By default the script builds one Release app containing both Apple Silicon and Intel slices, ad hoc
signs the nested libraries and sandboxed app, then packages it into a compressed Carved Stone DMG.
It prints `lipo -info` and verifies the app signature and both slices in all bundled dylibs.
Set `COYOTL_MACOS_ARCHS=$(uname -m)` for a single-architecture local test build.

Choose a new output directory for each milestone when the app version and build number are unchanged.
The output includes a versioned DMG, a SHA-256 checksum, and a JSON build record.
Pass `--install` to install from the validated read-only mount. Installation uses the regular
Applications path and preserves the previous app bundle in a hidden backup directory there.
Catalogue data and preferences are stored outside the app bundle.

`carved-stone.swift` renders the approved background at 1× and 2× and the matching volume icon from the original stone carving. Run `packaging/macos/render-artwork.sh` to refresh the bundled artwork after an approved design change. `settings.py` defines the Finder window, icon positions and Applications shortcut. The validator checks the image checksum, the mounted signature and library architecture, the installer's Finder metadata and Retina background, and the custom volume icon. The local package can be installed from its mount on the build Mac. See the [tester guide](TESTER.md) for installation and feedback instructions.

## GitHub distribution

For CI testing, dispatch **Release** with **Build and attach an internal macOS test DMG** selected.
The validated DMG uses the `internal` suffix and is available as a workflow artifact.

For a version tag such as `v3.2.0` or `v3.2.0-beta.1`, the `macos-latest` job uses the same script
and attaches the universal `-adhoc.dmg`, checksum, and build record to the workflow’s draft GitHub
Release. The draft stays available for maintainer review before publication. Prerelease tags mark the
draft as a prerelease. The macOS build uses no signing secrets or Apple Developer account.

To reproduce the beta build and prepare the bundled playback libraries’ corresponding source locally:

```sh
COYOTL_RELEASE_TAG=v3.2.0-beta.1 packaging/macos/build-dmg.sh
packaging/macos/bundle-libmpv-sources.sh
```

The source bundle includes the pinned build recipe, exact mpv revision, and dependency sources used
by the recipe. Third-party licence texts are in the app’s `Contents/Resources/libmpv/licenses`.
To rebuild the runtime, install Xcode, CMake, and Python 3 on a supported Mac, unpack the source
bundle, and run these commands from its top-level directory on the target architecture.

```sh
arch=$(uname -m)
export MPV_REF=v0.42.3
third_party/scripts/build-all.sh --arch "$arch" --target 11.0 --profile enhanced-lgpl
third_party/scripts/package-libmpv.sh --arch "$arch" --target 11.0 --profile enhanced-lgpl
```

The [installation instructions](../../README.md#install-on-macos) cover the first launch of
an ad hoc signed download.

## Developer ID distribution

Use a hardened Release app that has been signed with Developer ID, including its embedded dylibs. With the dependencies in `requirements.txt` installed in your packaging environment, build and notarize the image with:

```sh
python packaging/macos/package.py --app /path/to/Huehuecoyotl.app \
  --output build/apple/dist/public --sign-identity 'Developer ID Application: …' \
  --notary-profile huehuecoyotl-notary
```

The named Keychain profile is supplied locally. An accepted submission is stapled and verified before the public-named artifact is emitted. Before publication, validate the supported slices on the target hardware, test on a clean Mac, and include the corresponding libmpv source and licence material with the release. Publish only after maintainer approval. [Apple distribution and notarization guidance](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

## Test the Mac App Store configuration

Build an internal DMG from the key-free artist metadata configuration with
`COYOTL_MAC_APP_STORE=YES`. Use a new versioned output directory. With this
setting the Swift UI and Apple Rust bridge both select the Store provider
policy. The default configuration remains the direct edition. This command
produces a local ad hoc signed DMG for testing the Store feature configuration,
with App Store signing and submission handled separately.
