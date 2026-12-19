# macOS test DMG

Build and validate a fresh DMG after each completed macOS milestone. From the repository root, with the Xcode and Rust versions in the [macOS build guide](../../apple/README.md#run-on-macos), run:

```sh
COYOTL_DMG_OUTPUT="$PWD/build/apple/dist/milestone" packaging/macos/build-dmg.sh
```

The build produces a signed Release app for the Mac's architecture by default. Choose a new output directory for each milestone when the app version and build number are unchanged. The output includes a versioned DMG, a SHA-256 checksum, and a JSON build record. Pass `--install` to install from the validated read-only mount. Installation uses the regular Applications path and preserves the previous app bundle in a hidden backup directory there. Catalogue data and preferences are stored outside the app bundle.

`carved-stone.swift` renders the approved background at 1× and 2× and the matching volume icon from the original stone carving. Run `packaging/macos/render-artwork.sh` to refresh the bundled artwork after an approved design change. `settings.py` defines the Finder window, icon positions and Applications shortcut. The validator checks the image checksum, the mounted signature and library architecture, the installer's Finder metadata and Retina background, and the custom volume icon. The local package can be installed from its mount on the build Mac. See the [tester guide](TESTER.md) for installation and feedback instructions.

For CI, dispatch **Release** with **Build and attach an internal macOS test DMG** selected. The macOS job validates the mount and attaches the artifacts to that run. Draft GitHub releases have their existing platform inputs. The local test DMG uses ad hoc signing and carries the `internal` suffix.

## Developer ID distribution

Use a hardened Release app that has been signed with Developer ID, including its embedded dylibs. With the dependencies in `requirements.txt` installed in your packaging environment, build and notarize the image with:

```sh
python packaging/macos/package.py --app /path/to/Huehuecoyotl.app \
  --output build/apple/dist/public --sign-identity 'Developer ID Application: …' \
  --notary-profile huehuecoyotl-notary
```

The named Keychain profile is supplied locally. An accepted submission is stapled and verified before the public-named artifact is emitted. Before publication, validate the supported slices on the target hardware, test on a clean Mac, and include the corresponding libmpv source and licence material with the release. Publish only after maintainer approval. [Apple distribution and notarization guidance](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).
