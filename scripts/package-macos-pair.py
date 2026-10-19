#!/usr/bin/env python3
"""Package the matching local Apple Silicon builds without personal settings."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
from datetime import datetime
from zoneinfo import ZoneInfo


HOST = Path(__file__).resolve().parents[1]
MACH_MAGICS = {b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf"}


def run(*args, **kwargs):
    """Run one packaging command, stopping on any failure."""
    return subprocess.run([str(arg) for arg in args], check=True, **kwargs)


def output(*args):
    """Read a command's text output without invoking a shell."""
    return subprocess.check_output([str(arg) for arg in args], text=True).strip()


def mach_files(app):
    """Return each real Mach-O file once, ignoring framework symlink aliases."""
    files = set()
    for p in app.rglob("*"):
        if p.is_file():
            with p.open("rb") as stream:
                if stream.read(4) in MACH_MAGICS:
                    files.add(p.resolve())
    return sorted(files)


def load_commands(binary):
    """Extract arm64 load commands used to validate relocation and minimum OS."""
    commands = []
    current = {}
    for line in output("/usr/bin/otool", "-arch", "arm64", "-l", binary).splitlines():
        text = line.strip()
        if text.startswith("Load command "):
            if current:
                commands.append(current)
            current = {}
        elif " " in text:
            key, value = text.split(None, 1)
            if key in {"cmd", "name", "path", "minos", "version"}:
                current[key] = value.split(" (offset ")[0]
    if current:
        commands.append(current)
    return commands


def audit(app):
    """Reject missing, external, non-arm64, or too-new runtime dependencies."""
    files = mach_files(app)
    if not files:
        raise RuntimeError(f"No executable code: {app}")
    with (app / "Contents/Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    main = app / "Contents/MacOS" / info["CFBundleExecutable"]
    commands = {p: load_commands(p) for p in files}
    executable_dir = main.parent

    def expand(value, loader):
        return Path(value.replace("@loader_path", str(loader.parent)).replace("@executable_path", str(executable_dir)))

    count = 0
    for binary, entries in commands.items():
        if "arm64" not in output("/usr/bin/lipo", "-archs", binary).split():
            raise RuntimeError(f"Missing arm64: {binary}")
        rpaths = [expand(c["path"], binary) for c in entries if c.get("cmd") == "LC_RPATH"]
        rpaths += [expand(c["path"], main) for c in commands[main.resolve()] if c.get("cmd") == "LC_RPATH"]
        for entry in entries:
            version = entry.get("minos") if entry.get("cmd") == "LC_BUILD_VERSION" else entry.get("version") if entry.get("cmd") == "LC_VERSION_MIN_MACOSX" else None
            if version and tuple(map(int, version.split("."))) > (26, 0, 0):
                raise RuntimeError(f"Requires newer than macOS 26.0: {binary}: {version}")
            if entry.get("cmd") not in {"LC_LOAD_DYLIB", "LC_LOAD_WEAK_DYLIB", "LC_REEXPORT_DYLIB", "LC_LOAD_UPWARD_DYLIB"}:
                continue
            name = entry["name"]
            if name.startswith(("/usr/lib/", "/System/Library/")):
                continue
            if name.startswith("@rpath/"):
                candidates = [p / name[len("@rpath/"):] for p in rpaths]
            else:
                candidates = [expand(name, binary)]
            resolved = [p.resolve() for p in candidates if p.is_file()]
            if not any(p.is_relative_to(app.resolve()) for p in resolved):
                raise RuntimeError(f"External or missing dependency: {binary.relative_to(app)} -> {name}")
            count += 1
    return {"mach_o_files": len(files), "embedded_dependency_references": count, "external_dependencies": 0}


def relocate(app):
    """Resolve deployed libraries explicitly instead of relying on stale vendor rpaths."""
    # macdeployqt copies the optional PDF image reader without its QtPdf framework.
    # Neither application loads PDF images; omit this unused codec rather than shipping a broken plugin.
    pdf_plugin = app / "Contents/PlugIns/imageformats/libqpdf.dylib"
    if pdf_plugin.exists() and not (app / "Contents/Frameworks/QtPdf.framework").exists():
        pdf_plugin.unlink()
    # Both applications use native macOS text input, not Qt's embedded virtual keyboard.
    keyboard_plugin = app / "Contents/PlugIns/platforminputcontexts/libqtvirtualkeyboardplugin.dylib"
    if keyboard_plugin.exists():
        keyboard_plugin.unlink()
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    executable_dir = app / "Contents/MacOS"
    main = executable_dir / info["CFBundleExecutable"]
    main_entries = load_commands(main)
    for binary in mach_files(app):
        entries = load_commands(binary)
        changes = []
        for entry in entries:
            if entry.get("cmd") not in {"LC_LOAD_DYLIB", "LC_LOAD_WEAK_DYLIB", "LC_REEXPORT_DYLIB", "LC_LOAD_UPWARD_DYLIB"}:
                continue
            name = entry["name"]
            if name.startswith(("/usr/lib/", "/System/Library/")):
                continue

            def expand(value, loader):
                return Path(value.replace("@loader_path", str(loader.parent)).replace("@executable_path", str(executable_dir)))

            candidates = []
            if name.startswith("@rpath/"):
                suffix = name[len("@rpath/"):]
                candidates.append(app / "Contents/Frameworks" / suffix)
                for loader, commands in [(binary, entries), (main, main_entries)]:
                    candidates.extend(expand(c["path"], loader) / suffix for c in commands if c.get("cmd") == "LC_RPATH")
            else:
                candidates.append(expand(name, binary))
                candidates.append(app / "Contents/Frameworks" / Path(name).name)
            target = next((p.resolve() for p in candidates if p.is_file() and p.resolve().is_relative_to(app.resolve())), None)
            if target is None:
                raise RuntimeError(f"Library not deployed: {binary} -> {name}")
            replacement = "@loader_path/" + os.path.relpath(target, binary.parent)
            if replacement != name:
                changes += ["-change", name, replacement]
        if changes:
            run("/usr/bin/install_name_tool", *changes, binary, stderr=subprocess.DEVNULL)


def sign(app, identity, entitlements=None):
    """Sign embedded code first, then seal the enclosing application bundle."""
    common = ["/usr/bin/codesign", "--force", "--sign", identity, "--options", "runtime", "--timestamp"]
    main_name = plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleExecutable"]
    main = (app / "Contents/MacOS" / main_name).resolve()
    for binary in mach_files(app):
        if binary != main:
            run(*common, binary)
    for framework in sorted(app.rglob("*.framework"), key=lambda p: len(p.parts), reverse=True):
        run(*common, framework)
    args = common + (["--entitlements", str(entitlements)] if entitlements else [])
    run(*args, app)
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", app)


def main():
    """Create deployed applications, installation helpers, audit report, and DMG."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--client", type=Path, default=HOST.parent / "moonlight-macos")
    parser.add_argument("--output", type=Path, required=True, help="New output directory; must not exist")
    parser.add_argument("--identity", default=os.environ.get("SIGNING_IDENTITY"), required=not bool(os.environ.get("SIGNING_IDENTITY")))
    parser.add_argument("--deployed-stage", type=Path, help="Reuse a stage with sunshine/Sunshine.app and moonlight/Moonlight.app")
    parser.add_argument("--notary-profile", help="Optional existing notarytool keychain profile")
    args = parser.parse_args()
    destination = args.output.resolve()
    destination.mkdir(parents=True, exist_ok=False)
    payload = destination / "Sunshine-Moonlight-Custom"
    payload.mkdir()
    client = args.client.resolve()
    common = output("git", "-C", HOST / "third-party/moonlight-common-c", "rev-parse", "HEAD")
    assert common == output("git", "-C", client / "moonlight-common-c/moonlight-common-c", "rev-parse", "HEAD"), "Shared library revisions differ"
    with tempfile.TemporaryDirectory(prefix="macos-pair-") as temporary:
        stage = args.deployed_stage.resolve() if args.deployed_stage else Path(temporary)
        if not args.deployed_stage:
            run("cmake", "--install", HOST / "cmake-build-macos-release", "--component", "Runtime", "--prefix", stage / "sunshine")
            app = stage / "moonlight/Moonlight.app"
            app.parent.mkdir()
            run("/usr/bin/ditto", client / "cmake-build-macos-release/app/Moonlight.app", app)
            run("macdeployqt", app, f"-qmldir={client / 'app/gui'}", "-no-codesign")
        reports = {}
        for name in ["Sunshine", "Moonlight"]:
            app = payload / f"{name} Custom.app"
            run("/usr/bin/ditto", stage / name.lower() / f"{name}.app", app)
            plist = app / "Contents/Info.plist"
            info = plistlib.loads(plist.read_bytes())
            info["LSMinimumSystemVersion"] = "26.0"
            info["CFBundleDisplayName"] = f"{name} Custom"
            info["CFBundleShortVersionString"] = datetime.now(ZoneInfo("Asia/Tokyo")).strftime("%Y.%m.%d")
            info["CFBundleVersion"] = info["CFBundleShortVersionString"]
            plist.write_bytes(plistlib.dumps(info))
            run("/usr/bin/xattr", "-cr", app)
            relocate(app)
            reports[name] = audit(app)
            sign(app, args.identity, HOST / "src_assets/macos/entitlements.plist" if name == "Sunshine" else None)
    for source in (HOST / "scripts/macos-pair").iterdir():
        if source.is_dir():
            shutil.copytree(source, payload / source.name)
            continue
        shutil.copy2(source, payload / source.name)
        if source.suffix == ".command":
            (payload / source.name).chmod(0o755)
            run("/bin/zsh", "-n", payload / source.name)
    licenses = payload / "LICENSES"
    licenses.mkdir(exist_ok=True)
    for name, root in [("Sunshine", HOST), ("Moonlight", client)]:
        shutil.copy2(root / "LICENSE", licenses / f"{name}.txt")
    for relative in ["moonlight-common-c/moonlight-common-c/LICENSE.txt", "moonlight-common-c/moonlight-common-c/enet/LICENSE", "moonlight-common-c/moonlight-common-c/nanors/LICENSE", "qmdnsengine/qmdnsengine/LICENSE.txt", "h264bitstream/LICENSE", "app/SDL_GameControllerDB/LICENSE"]:
        source = client / relative
        shutil.copy2(source, licenses / (relative.replace("/", "-") + ".txt"))
    # Keep bundled third-party license notices where present; do not copy local credentials or settings.
    for dep in ["openssl@3", "opus", "miniupnpc", "icu4c@77", "freetype", "harfbuzz", "libpng", "pcre2", "double-conversion", "webp", "jpeg-turbo", "brotli", "zstd", "dbus", "glib", "libb2"]:
        root = Path("/opt/homebrew/opt") / dep
        for source in root.iterdir() if root.is_dir() else []:
            if source.is_file() and source.name.lower().startswith(("license", "copying", "copyright")):
                shutil.copy2(source, licenses / f"{dep}-{source.name}")
    info = {"architecture": "arm64", "minimum_macos": "26.0", "common_commit": common,
            "host_commit": output("git", "-C", HOST, "rev-parse", "HEAD"),
            "client_commit": output("git", "-C", client, "rev-parse", "HEAD"),
            "host_packaging_changes_uncommitted": bool(output("git", "-C", HOST, "status", "--porcelain")),
            "audits": reports, "notarized": bool(args.notary_profile), "end_to_end_on_other_mac": "not_tested"}
    (payload / "release-info.json").write_text(json.dumps(info, indent=2) + "\n")
    run("/bin/zsh", payload / "Install Apps.command", "--check")
    dmg = destination / "Sunshine-Moonlight-Custom-arm64-macOS26.dmg"
    run("/usr/bin/hdiutil", "create", "-volname", "Sunshine Moonlight Custom", "-srcfolder", payload, "-format", "UDZO", dmg)
    run("/usr/bin/codesign", "--sign", args.identity, "--timestamp", dmg)
    if args.notary_profile:
        run("xcrun", "notarytool", "submit", dmg, "--keychain-profile", args.notary_profile, "--wait")
        run("xcrun", "stapler", "staple", dmg)
        run("xcrun", "stapler", "validate", dmg)
    digest = hashlib.sha256(dmg.read_bytes()).hexdigest()
    (destination / "SHA256SUMS.txt").write_text(f"{digest}  {dmg.name}\n")
    print(dmg, flush=True)


if __name__ == "__main__":
    main()
