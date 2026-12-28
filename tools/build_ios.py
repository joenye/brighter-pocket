#!/usr/bin/env python3
"""Build the app with Xcode's toolchain: the unsigned .ipa for External JIT, as the
platform's tools/package_ipa.sh builds it, named Brighter Pocket; or, with --simulator,
the same app for the iOS Simulator (tools/run_simulator.py runs it).

usage: tools/build_ios.py [--simulator] [--companion windows] [--for-client [DIR]] [--write-plan [FILE]]
                          [--out PATH]

Needs Xcode (DEVELOPER_DIR in local.env when xcode-select names another developer
folder). It follows the platform's TolkaraDiagnostics target (project.yml, AppBase): the
launcher, the runtime and the shader-container rewrap compiled for arm64 iOS 17; the
compatibility libraries built by the platform's own tools/build_shims.py, generic (one
adapter per translation/<Framework>, this layer's included) or, with --for-client, made
for the client (tools/classify.py plans each import); every profile, checked by the
platform's tools/check_profile.py; Info.plist written from launcher/Info.plist with the
keys Xcode would generate; the app icon from the asset catalog's PNGs as loose files. As
package_ipa.sh does, everything is signed ad hoc (codesign -s -) only to declare the two
memory capabilities, the execution mode is preset to External JIT, and the system root
certificates are left out. A sideloading tool (SideStore, AltStore, Sideloadly) signs the
.ipa again with your Apple ID; open it with JIT enabled (StikDebug or the sideloader) to
run a game. The simulator needs no JIT: memory it maps executes.

--companion windows builds the app the companion for Windows carries (windows/, docs/windows.md):
execution mode Local signing, its own bundle identifier (never the Mac companion's app), and
the compatibility libraries made from the profile's imports.json, so that the release can be
built where no client is: what the client imports, planned as --for-client does. --write-plan
writes that file; the Mac companion's build uses it too (pocket/patches/0022).

The device build lands in build/ios/Payload (the emulator loads the adapters from there)
and is zipped to build/BrighterPocket-unsigned.ipa; the simulator build is the app folder
build/ios-simulator/Payload/BrighterPocket.app.
"""
from __future__ import annotations

import argparse
import concurrent.futures
import json
import os
import plistlib
import shutil
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import common  # noqa: E402
import prepare  # noqa: E402

MINIMUM_OS = "17.0"
# What the client imports: names of Apple's and Steam's functions, nothing of the game.
PLAN = common.ROOT / "pocket/profiles/brighter-shores/imports.json"
# The app the companion for Windows carries: its bundle identifier before the companion adds the
# player's team, and what its Info.plist says beyond the Mac's (launcher/Pocket/PocketCompanion.h).
WINDOWS_BUNDLE_ID = "local.brighterpocket.pc"
WINDOWS_KEYS = {"PocketCompanionComputer": "PC"}
# The app's full name, and its executable and folder (build/ios*/Payload/BrighterPocket.app),
# whatever its Home Screen name (TOLKARA_DISPLAY_NAME).
APP_NAME = "Brighter Pocket"
EXECUTABLE = "BrighterPocket"
# launcher/App.entitlements as project.yml generates it: the two memory capabilities.
ENTITLEMENTS = {"com.apple.developer.kernel.increased-memory-limit": True,
                "com.apple.developer.kernel.extended-virtual-addressing": True}
DEVICE = {"sdk": "iphoneos", "target": f"arm64-apple-ios{MINIMUM_OS}", "shims": "ios",
          "platform": "iPhoneOS", "build": "ios"}
SIMULATOR = {"sdk": "iphonesimulator", "target": f"arm64-apple-ios{MINIMUM_OS}-simulator", "shims": "iossim",
             "platform": "iPhoneSimulator", "build": "ios-simulator"}


def toolchain(simulator: bool) -> dict:
    tools = dict(SIMULATOR if simulator else DEVICE)
    tools["sdk_path"] = common.sdk_path(tools["sdk"])
    tools["sdk_version"] = common.xcrun("--sdk", tools["sdk"], "--show-sdk-version")
    tools["env"] = common.xcode_env()
    return tools


def run(command: list, **kwargs) -> None:
    kwargs.setdefault("env", common.xcode_env())
    result = subprocess.run(command, capture_output=True, text=True, **kwargs)
    if result.returncode:
        raise SystemExit(f"failed: {' '.join(map(str, command))}\n{result.stdout}{result.stderr}")


def sources(tree: Path) -> list[Path]:
    """The AppBase target's sources: launcher/ and runtime/ whole, and the shader-container rewrap."""
    found = []
    for folder in ("launcher", "runtime"):
        found += [p for p in sorted((tree / folder).rglob("*")) if p.suffix in (".c", ".m", ".S")]
    return found + [tree / "translation/Metal/LibraryContainer.m"]


def compile_app(tree: Path, tools: dict, objects: Path, executable: Path) -> None:
    clang = ["xcrun", "--sdk", tools["sdk"], "clang", "-target", tools["target"], "-isysroot", str(tools["sdk_path"]),
             "-O2", "-g", "-fmodules", "-fobjc-arc", "-Wno-deprecated-declarations",
             "-I", str(tree / "runtime"), "-I", str(tree / "translation/Metal")]
    objects.mkdir(parents=True, exist_ok=True)
    jobs = []
    for source in sources(tree):
        out = objects / (str(source.relative_to(tree)).replace("/", "_") + ".o")
        jobs.append([*clang, "-c", str(source), "-o", str(out)])
    with concurrent.futures.ThreadPoolExecutor(max_workers=os.cpu_count() or 4) as pool:
        for job in pool.map(lambda j: subprocess.run(j, env=tools["env"], capture_output=True, text=True), jobs):
            if job.returncode:
                raise SystemExit(f"compile failed: {job.args[-3]}\n{job.stderr}")
    run([*clang, *[j[-1] for j in jobs], "-o", str(executable),
         "-Wl,-rpath,@executable_path/Frameworks", "-framework", "Security", "-lz"])


def info_plist(tree: Path, tools: dict, bundle_id: str, icons: list[str], mode: str) -> dict:
    """launcher/Info.plist with its build settings filled in, and what Xcode generates beside it
    (project.yml: GENERATE_INFOPLIST_FILE and the INFOPLIST_KEY_ settings of AppBase)."""
    text = (tree / "launcher/Info.plist").read_text()
    for key, value in {"CURRENT_PROJECT_VERSION": "1", "MARKETING_VERSION": common.app_version(), "GUEST_RUNTIME": "emulated",
                       "TOLKARA_MODE": mode, "POCKET_SIGNING_PASSPHRASE": ""}.items():
        text = text.replace(f"$({key})", value)
    plist = plistlib.loads(text.encode())
    if "$(" in text:
        raise SystemExit("launcher/Info.plist names a build setting this builder does not know")
    plist.update({
        "CFBundleDevelopmentRegion": "en", "CFBundleExecutable": EXECUTABLE, "CFBundleIdentifier": bundle_id,
        "CFBundleInfoDictionaryVersion": "6.0", "CFBundleName": APP_NAME, "CFBundleDisplayName": common.setting("TOLKARA_DISPLAY_NAME"),
        "CFBundlePackageType": "APPL", "CFBundleSupportedPlatforms": [tools["platform"]], "MinimumOSVersion": MINIMUM_OS,
        "DTPlatformName": tools["sdk"], "DTSDKName": tools["sdk"] + tools["sdk_version"],
        "LSRequiresIPhoneOS": True, "UIDeviceFamily": [1, 2], "UIRequiredDeviceCapabilities": ["arm64"],
        "UIApplicationSceneManifest": {"UIApplicationSupportsMultipleScenes": False},
        "UILaunchScreen": {}, "UIRequiresFullScreen": False, "LSSupportsOpeningDocumentsInPlace": True,
        "UISupportedInterfaceOrientations~iphone": ["UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight",
                                                   "UIInterfaceOrientationPortrait"],
        "UISupportedInterfaceOrientations~ipad": ["UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight",
                                                 "UIInterfaceOrientationPortrait", "UIInterfaceOrientationPortraitUpsideDown"],
    })
    if icons:
        primary = {"CFBundlePrimaryIcon": {"CFBundleIconFiles": icons, "CFBundleIconName": "AppIcon"}}
        plist["CFBundleIcons"] = primary
        plist["CFBundleIcons~ipad"] = primary
    return plist


def icons(tree: Path, app: Path) -> list[str]:
    """The asset catalog's light app icons as loose files (CFBundleIconFiles): each size as
    AppIcon<size>@<scale>.png, and again with ~ipad, the names iOS looks up without a catalog."""
    catalog = tree / "launcher/Assets.xcassets/AppIcon.appiconset"
    contents = json.loads((catalog / "Contents.json").read_text())
    names = []
    for image in contents.get("images", []):
        filename, size, scale = image.get("filename"), image.get("size", ""), image.get("scale")
        if not filename or not scale or image.get("appearances") or image.get("idiom") not in ("universal", "iphone", "ipad"):
            continue
        base = f"AppIcon{size}"
        for suffix in ("", "~ipad"):
            shutil.copy2(catalog / filename, app / f"{base}@{scale}{suffix}.png")
        if base not in names:
            names.append(base)
    return names


def asset_images(tree: Path, tools: dict, build: Path, app: Path) -> None:
    """The asset catalog's images (the loading screen's lockup) compiled into Assets.car, as
    Xcode's build does, for UIImage imageNamed:. The app icon stays loose files (icons above),
    so its set is left out here."""
    catalog = build / "Assets.xcassets"
    shutil.copytree(tree / "launcher/Assets.xcassets", catalog, ignore=shutil.ignore_patterns("*.appiconset"))
    if not any(catalog.glob("*.imageset")):
        return
    run(["xcrun", "--sdk", tools["sdk"], "actool", "--compile", str(app), "--platform", tools["sdk"],
         "--minimum-deployment-target", MINIMUM_OS, "--target-device", "iphone", "--target-device", "ipad",
         "--output-partial-info-plist", str(build / "assets-info.plist"), "--errors", "--warnings", str(catalog)])
    if not (app / "Assets.car").exists():
        raise SystemExit("actool made no Assets.car from launcher/Assets.xcassets")


def sign(app: Path, build: Path, simulator: bool) -> None:
    """Ad hoc. A device build declares the two memory capabilities; the simulator's taskgated
    kills an ad hoc app that claims them (and the simulator needs neither)."""
    entitlements = build / "entitlements.plist"
    entitlements.write_bytes(plistlib.dumps(ENTITLEMENTS))
    for library in sorted((app / "Frameworks").glob("*.dylib")):
        run(["codesign", "--force", "--sign", "-", "--timestamp=none", str(library)])
    claims = [] if simulator else ["--entitlements", str(entitlements)]
    run(["codesign", "--force", "--sign", "-", "--timestamp=none", *claims, str(app)])


def client_plan(tree: Path, client: Path) -> dict:
    """What the client imports from each system library and what answers it here (tools/classify.py): the
    platform's own library map and surface, in one. Planned against the iOS SDK whichever platform the
    adapters are for, as tools/build_emulated_guest.sh does."""
    work = common.BUILD / "plan"
    work.mkdir(parents=True, exist_ok=True)
    sdk = str(common.sdk_path("iphoneos"))
    run([sys.executable, "tools/classify.py", "--bundled", str(client), "--sdk", sdk,
         "--out", str(work / "SURFACE.md"), "--map", str(work / "map.json"), "--raw", str(work / "surface.json")], cwd=tree)
    planned = {"libraries": json.loads((work / "map.json").read_text()), "imports": json.loads((work / "surface.json").read_text())}
    # The SDK by a name of its own: build_shims.py puts its own in place of whatever the plan calls it, and where
    # this Mac keeps Xcode is nobody's business.
    return json.loads(json.dumps(planned).replace(sdk, "/SDK"))


def compatibility_libraries(tree: Path, tools: dict, app: Path, plan: dict | None) -> None:
    """The platform's own builder, as tools/build_emulated_guest.sh runs it: made for a plan (the library map goes
    to Guest/libraries.json, and an import nothing provides stops the launch instead of becoming a stub), or
    without one generic: one adapter per translation/<Framework>, resolved by name on the device."""
    guest, frameworks = app / "Guest", str(app / "Frameworks")
    if plan is None:
        made_for = ["generic", frameworks, str(guest / "absent.json")]
    else:
        surface = common.BUILD / f"native-{tools['build']}" / "surface.json"
        surface.parent.mkdir(parents=True, exist_ok=True)
        surface.write_text(json.dumps(plan["imports"]))
        (guest / "libraries.json").write_text(json.dumps(plan["libraries"]))
        made_for = [str(surface), frameworks]
    result = subprocess.run([sys.executable, "tools/build_shims.py", tools["shims"], *made_for],
                            cwd=tree, env=tools["env"], capture_output=True, text=True)
    if result.returncode:
        raise SystemExit(f"tools/build_shims.py failed:\n{result.stdout}{result.stderr}")
    print(result.stdout.rstrip())


def build(out: Path | None = None, client: Path | None = None, simulator: bool = False, windows: bool = False,
          write_plan: Path | None = None) -> Path:
    """Builds the app, for the client's executable when one is given; returns the .ipa (device) or the .app (simulator)."""
    tools = toolchain(simulator)
    build_dir = common.BUILD / tools["build"]
    tree = common.BUILD / "platform"
    prepare.prepare(tree)
    if build_dir.exists():
        shutil.rmtree(build_dir)
    app = build_dir / "Payload" / f"{EXECUTABLE}.app"
    (app / "Frameworks").mkdir(parents=True)
    profiles = app / "Guest/Profiles"
    profiles.mkdir(parents=True)

    print(f"compiling the launcher and runtime ({tools['target']})")
    compile_app(tree, tools, build_dir / "objects", app / EXECUTABLE)

    print(f"building the compatibility libraries ({'for the client' if client else 'from its imports.json' if windows else 'generic'})")
    plan = client_plan(tree, client) if client else json.loads(PLAN.read_text()) if windows else None
    if write_plan:
        write_plan.parent.mkdir(parents=True, exist_ok=True)
        write_plan.write_text(json.dumps(plan, indent=1, sort_keys=True) + "\n")
        print(f"wrote {write_plan}")
    compatibility_libraries(tree, tools, app, plan)

    # TOLKARA_PROFILES (pocket/layer.env) names the profiles the app carries, as in the platform's own build.
    for name in common.setting("TOLKARA_PROFILES").split(":"):
        profile = tree / "profiles" / name / "profile.json"
        run([sys.executable, str(tree / "tools/check_profile.py"), str(profile)])
        shutil.copy2(profile, profiles / f"{name}.json")

    asset_images(tree, tools, build_dir, app)
    bundle_id = WINDOWS_BUNDLE_ID if windows else common.setting("TOLKARA_BUNDLE_ID", "local.tolkara.app")
    plist = info_plist(tree, tools, bundle_id, icons(tree, app), "local-signing" if windows else "external-jit")
    if windows:
        plist.update(WINDOWS_KEYS)
    # (as text for Windows: whoever sets it up by hand edits it there, docs/manual-windows.md)
    (app / "Info.plist").write_bytes(plistlib.dumps(plist, fmt=plistlib.FMT_XML if windows else plistlib.FMT_BINARY))
    (app / "PkgInfo").write_text("APPL????")

    sign(app, build_dir, simulator)
    if simulator:
        print(f"simulator build: {app}")
        return app
    out = out or common.BUILD / ("BrighterPocket-windows.ipa" if windows else "BrighterPocket-unsigned.ipa")
    out.parent.mkdir(parents=True, exist_ok=True)
    out.unlink(missing_ok=True)
    run(["zip", "-qry", str(out.resolve()), "Payload"], cwd=build_dir)
    print(f"unsigned build: {out} ({out.stat().st_size / 1e6:.1f} MB)")
    return out


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", type=Path, help="the .ipa (default: build/BrighterPocket-unsigned.ipa)")
    parser.add_argument("--simulator", action="store_true", help="build for the iOS Simulator instead of a device")
    parser.add_argument("--for-client", nargs="?", const="newest", metavar="DIR",
                        help="make the compatibility libraries for the downloaded client (default: the newest) "
                             "instead of generic ones")
    parser.add_argument("--companion", choices=["windows"], help="the app the companion for Windows carries")
    parser.add_argument("--write-plan", nargs="?", type=Path, const=PLAN, metavar="FILE",
                        help=f"with --for-client: write what the client imports to {PLAN.relative_to(common.ROOT)}, or to FILE")
    args = parser.parse_args()
    if args.write_plan and not args.for_client:
        parser.error("--write-plan needs --for-client")
    if args.out and args.simulator:
        parser.error("--out names the .ipa; the simulator build stays in build/ios-simulator/Payload")
    client = None
    if args.for_client:
        client = common.client_app(None if args.for_client == "newest" else Path(args.for_client)) / common.BUNDLE_EXECUTABLE
    build(args.out, client, args.simulator, args.companion == "windows", args.write_plan)


if __name__ == "__main__":
    main()
