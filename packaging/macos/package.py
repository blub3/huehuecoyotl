#!/usr/bin/env python3
"""Package a signed Release build, validate a read-only mount, and optionally install it."""

import argparse
from contextlib import contextmanager
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile

import dmgbuild
from ds_store import DSStore
from mac_alias import Alias

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
APP = "Huehuecoyotl.app"
VOLUME = "Huehuecoyotl"
BUNDLE_ID = "io.github.blub3.Huehuecoyotl"
EXECUTABLE = "Contents/MacOS/Huehuecoyotl"


def run(*args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def output(*args):
    return subprocess.check_output(args, stderr=subprocess.STDOUT)


def verify_bundle(app):
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if app.name != APP or info.get("CFBundleIdentifier") != BUNDLE_ID:
        raise ValueError("Unexpected app bundle")
    if info.get("CFBundleExecutable") != VOLUME:
        raise ValueError("Unexpected bundle executable")
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", "--verbose=2", app)
    arches = sorted(output("/usr/bin/lipo", "-archs", app / EXECUTABLE).decode().split())
    if not arches or set(arches) - {"arm64", "x86_64"}:
        raise ValueError(f"Unexpected architectures {arches}")
    libraries = list((app / "Contents/Frameworks").glob("*.dylib"))
    if not (app / "Contents/Frameworks/libmpv.2.dylib").is_file() or not libraries:
        raise ValueError("The bundled libmpv runtime is missing")
    for library in libraries:
        library_arches = output("/usr/bin/lipo", "-archs", library).decode().split()
        if not set(arches).issubset(library_arches):
            raise ValueError(f"Missing architecture in {library.name}")
    return info, arches


@contextmanager
def mounted(image):
    with tempfile.TemporaryDirectory(prefix="coyotl-dmg-mount-") as directory:
        mount = Path(directory).resolve()
        result = plistlib.loads(subprocess.check_output([
            "/usr/bin/hdiutil", "attach", "-readonly", "-nobrowse", "-mountpoint", mount, "-plist", image
        ]))
        partition = next(entry for entry in result["system-entities"] if entry.get("mount-point") == str(mount))
        try:
            yield mount
        finally:
            run("/usr/bin/hdiutil", "detach", partition["dev-entry"])


def validate_finder(mount):
    contents = {entry.name for entry in mount.iterdir() if not entry.name.startswith(".")}
    if contents != {APP, "Applications"}:
        raise ValueError(f"Unexpected visible DMG contents {contents}")
    applications = mount / "Applications"
    if not applications.is_symlink() or applications.readlink() != Path("/Applications"):
        raise ValueError("Invalid Applications shortcut")
    if not (mount / ".VolumeIcon.icns").is_file():
        raise ValueError("Missing Carved Stone volume icon")
    flags = output("/usr/bin/xattr", "-px", "com.apple.FinderInfo", mount)
    finder_info = bytes.fromhex(flags.decode())
    if not int.from_bytes(finder_info[8:10], "big") & 0x0400:
        raise ValueError("The volume custom-icon flag is missing")
    background = mount / ".background.tiff"
    if not background.is_file():
        raise ValueError("Missing multi-resolution Finder background")
    tiff_info = output("/usr/bin/tiffutil", "-info", background).decode()
    sizes = re.findall(r"Image Width: (\d+) Image Length: (\d+)", tiff_info)
    if sizes != [("860", "366"), ("1720", "732")]:
        raise ValueError("Unexpected Finder background resolutions")
    with DSStore.open(str(mount / ".DS_Store"), "r") as store:
        expected = {APP: (236, 207), "Applications": (624, 207)}
        if any(store[name]["Iloc"] != location for name, location in expected.items()):
            raise ValueError("Unexpected Finder icon positions")
        browser = store["."]["bwsp"]
        view = store["."]["icvp"]
        alias = Alias.from_bytes(view["backgroundImageAlias"])
        if (view["backgroundType"] != 2 or alias.target.filename != background.name
                or view["iconSize"] != 112
                or any(browser[key] for key in (
                    "ContainerShowSidebar", "ShowSidebar", "ShowToolbar",
                    "ShowPathbar", "ShowStatusBar", "ShowTabView",
                ))
                or browser["WindowBounds"] != "{{120, 110}, {860, 396}}"):
            raise ValueError("Unexpected Finder layout or background")
    print("Verified Carved Stone Finder metadata, Retina artwork, custom volume icon and Applications link.", flush=True)


def install(source):
    applications = Path("/Applications")
    installed = applications / APP
    helper = HERE / "installed-app.swift"
    with tempfile.TemporaryDirectory(prefix=".Huehuecoyotl-update-", dir=applications) as temporary:
        stage = Path(temporary) / APP
        run("/usr/bin/ditto", source, stage)
        verify_bundle(stage)
        backup = None
        if installed.exists():
            run("/usr/bin/swift", helper, "quit")
            backup_dir = Path(tempfile.mkdtemp(prefix=".Huehuecoyotl-previous-", dir=applications))
            backup = backup_dir / APP
            installed.rename(backup)
            print(f"Previous app bundle preserved at {backup}", flush=True)
        try:
            stage.rename(installed)
            verify_bundle(installed)
            run("/usr/bin/cmp", "-s", source / EXECUTABLE, installed / EXECUTABLE)
            run("/usr/bin/open", "-a", installed)
            run("/usr/bin/swift", helper, "verify")
        except BaseException:
            if installed.exists():
                run("/usr/bin/swift", helper, "quit")
                installed.rename(stage)
            if backup is not None:
                backup.rename(installed)
                backup.parent.rmdir()
                run("/usr/bin/open", "-a", installed)
            raise
    print("Installed from the mounted image and verified launch from Applications.", flush=True)


def digest(path):
    with path.open("rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True, help="Signed Xcode Release product")
    parser.add_argument("--output", type=Path, required=True, help="Artifact directory")
    parser.add_argument("--install", action="store_true", help="Install into Applications from the verified mount")
    parser.add_argument("--ad-hoc-release", action="store_true", help="Package a universal ad hoc signed release")
    parser.add_argument("--sign-identity", help="Developer ID Application identity for the DMG")
    parser.add_argument("--notary-profile", help="Explicit notarytool Keychain profile for submission and stapling")
    args = parser.parse_args()
    if args.notary_profile and not args.sign_identity:
        parser.error("--notary-profile requires --sign-identity")
    if args.ad_hoc_release and args.sign_identity:
        parser.error("--ad-hoc-release and --sign-identity are mutually exclusive")
    if args.sign_identity and not args.sign_identity.startswith("Developer ID Application:"):
        parser.error("--sign-identity must name a Developer ID Application identity")
    app = args.app.resolve(strict=True)
    info, arches = verify_bundle(app)
    details = output("/usr/bin/codesign", "-dv", "--verbose=4", app).decode()
    ad_hoc = "Signature=adhoc" in details.splitlines()
    if args.ad_hoc_release and (arches != ["arm64", "x86_64"] or not ad_hoc):
        raise ValueError("An ad hoc release requires an ad hoc signed universal app")
    version = info["CFBundleShortVersionString"]
    build = info["CFBundleVersion"]
    if not all(re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", value) for value in (version, build)):
        raise ValueError("Unexpected bundle version")
    architecture = "universal" if len(arches) == 2 else arches[0]
    channel = "-adhoc" if args.ad_hoc_release else "" if args.notary_profile else "-internal"
    name = f"{VOLUME}-{version}-b{build}-macOS-{architecture}{channel}.dmg"
    args.output.mkdir(parents=True, exist_ok=True)
    result = args.output.resolve() / name
    if result.exists():
        raise FileExistsError(f"Choose an output directory for the fresh build: {result}")
    if args.sign_identity:
        if f"Authority={args.sign_identity}" not in details or "runtime" not in details:
            raise ValueError("The app must be signed with the specified Developer ID and hardened runtime")

    with tempfile.TemporaryDirectory(prefix=".coyotl-package-", dir=result.parent) as temp:
        assets = Path(temp)
        temporary_image = assets / name
        background = HERE / "artwork/background.png"
        icon = HERE / "artwork/CarvedStone.icns"
        dmgbuild.build_dmg(str(temporary_image), VOLUME, settings_file=str(HERE / "settings.py"),
                           defines={"app": str(app), "background": str(background), "icon": str(icon)})
        if args.sign_identity:
            run("/usr/bin/codesign", "--sign", args.sign_identity, "--timestamp", temporary_image)
        if args.notary_profile:
            response = json.loads(output("/usr/bin/xcrun", "notarytool", "submit", temporary_image,
                        "--keychain-profile", args.notary_profile, "--wait", "--output-format", "json"))
            if response["status"] != "Accepted":
                raise ValueError(f"Notarization {response['status']} for submission {response['id']}")
            run("/usr/bin/xcrun", "stapler", "staple", temporary_image)
            run("/usr/bin/xcrun", "stapler", "validate", temporary_image)
        run("/usr/bin/hdiutil", "verify", temporary_image)
        with mounted(temporary_image) as mount:
            validate_finder(mount)
            verify_bundle(mount / APP)
            run("/usr/bin/cmp", "-s", app / EXECUTABLE, mount / APP / EXECUTABLE)
            if args.install:
                install(mount / APP)
        temporary_image.rename(result)
    sha256 = digest(result)
    result.with_name(name + ".sha256").write_text(f"{sha256}  {name}\n")
    result.with_name(name + ".json").write_text(json.dumps({
        "version": version, "build": build, "architectures": arches,
        "minimum_macos": info.get("LSMinimumSystemVersion"),
        "sha256": sha256, "size": result.stat().st_size,
        "app_signing": "ad hoc" if ad_hoc else "Developer ID" if args.sign_identity else "local build",
        "notarized": bool(args.notary_profile), "installed_and_launched": args.install,
        "source_revision": output("git", "-C", ROOT, "rev-parse", "HEAD").decode().strip(),
        "working_tree_dirty": bool(output("git", "-C", ROOT, "status", "--porcelain")),
    }, indent=2) + "\n")
    print(result)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"Packaging failed: {error}")
