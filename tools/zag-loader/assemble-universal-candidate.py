#!/usr/bin/env python3
"""Assemble matching native private launch candidates, not production releases.

The entire Python runtime and embedded helpers must agree on resource layout.
Never choose one architecture's differing data or silently discard files.
"""
import argparse
import filecmp
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys
import tempfile

ARCHES = {"arm64", "x86_64"}
ROOT_SIGNATURE = Path("Contents/_CodeSignature")
SPARKLE = Path("Contents/Frameworks/Sparkle.framework")
MAIN = Path("Contents/MacOS/ZagLoader")
ENGINE = Path("Contents/Resources/DesktopEngine")
REVISION = Path("Contents/Resources/ThirdPartyNotices/SourceRevision.txt")

def run(*args):
    return subprocess.run([str(a) for a in args], check=True, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, text=True).stdout.strip()

def require(ok, message):
    if not ok:
        raise ValueError(message)

def tree(root):
    result = {}
    for directory, dirs, files in os.walk(root, followlinks=False):
        for name in sorted(dirs + files):
            path = Path(directory) / name
            relative = path.relative_to(root)
            if relative == ROOT_SIGNATURE or ROOT_SIGNATURE in relative.parents:
                continue
            mode = path.lstat().st_mode
            if stat.S_ISLNK(mode):
                # Do not let symlinks point beyond the application.
                target = os.readlink(path)
                require(not os.path.isabs(target) and path.resolve().is_relative_to(root),
                        f"External symlink: {relative}")
                result[relative] = ("link", target)
            elif stat.S_ISDIR(mode):
                result[relative] = ("directory", None)
            elif stat.S_ISREG(mode):
                result[relative] = ("file", bool(mode & 0o111))
            else:
                raise ValueError(f"Unsupported bundle entry: {relative}")
    return result

def slices(path):
    kind = run("/usr/bin/file", "-b", path)
    if "Mach-O" not in kind:
        return set()
    return set(run("/usr/bin/lipo", "-archs", path).split())

def validate_metadata(app):
    require(app.is_dir() and not app.is_symlink(), "Expected existing native app")
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    require(info.get("CFBundleIdentifier") == "app.zagstore.installer"
            and info.get("CFBundleShortVersionString") == "1.0.0"
            and info.get("CFBundleVersion") == "1"
            and info.get("LSMinimumSystemVersion") == "13.0"
            and info.get("ZagLaunchPreview") is True
            and info.get("ZagNativeInstallDevelopment") is True
            and info.get("ZagEngineBundled") is True
            and info.get("SURequireSignedFeed") is True
            and info.get("SUVerifyUpdateBeforeExtraction") is True
            and info.get("SUFeedURL") == "https://zloader.zagstore.app/updates/private-test/launch-appcast.xml",
            "Expected an isolated zLoader 1.0.0 (1) launch candidate")
    revision = (app / REVISION).read_text().strip()
    require(re.fullmatch(r"[0-9a-f]{40}", revision), "Missing source revision")
    return info, revision

CALLER_SIGNATURE = Path("Contents/Resources/ZagRelease.lproj/locversion.plist")


def plan(intel, arm, *, classify=slices):
    """Return exact relative paths needing a two-slice merge; reject ambiguity."""
    left, right = tree(intel), tree(arm)
    mismatches = []
    if left.keys() != right.keys():
        for path in sorted(left.keys() ^ right.keys()):
            if path == CALLER_SIGNATURE:
                continue
            mismatches.append(f"Only in one architecture: {path}")
    merge = []
    for path in sorted(left.keys() & right.keys()):
        if path == CALLER_SIGNATURE:
            continue      # regenerated for the universal app after its final signing
        if left[path] != right[path]:
            mismatches.append(f"Entry type, executable bit or symlink differs: {path}")
            continue
        if left[path][0] != "file":
            continue
        a, b = intel / path, arm / path
        if filecmp.cmp(a, b, shallow=False):
            continue
        # Sparkle's complete pinned framework and common resources must be
        # identical. Only our main executable and staged engine are mergeable.
        if path != MAIN and ENGINE not in path.parents:
            mismatches.append(f"Common resource differs: {path}")
            continue
        sa, sb = classify(a), classify(b)
        if sa == {"x86_64"} and sb == {"arm64"}:
            merge.append(path)
        else:
            mismatches.append(f"Not matching thin Mach-O binaries: {path}")
    if mismatches:
        raise ValueError("Universal assembly blocked by resource differences:\n"
                         + "\n".join(mismatches[:100])
                         + (f"\n... {len(mismatches)-100} more" if len(mismatches)>100 else ""))
    require(MAIN in merge, "Expected separately compiled Intel and ARM main executables")
    return merge

def audit(app, arch):
    script = Path(__file__).with_name("audit-desktop-architectures.py")
    subprocess.run([sys.executable, str(script), str(app), "--require", arch,
                    "--deployment", "13.0", "--strict-deployment"], check=True)

def smoke(app, arch):
    engine = app / ENGINE
    python = engine / "python/bin/python3"
    helpers = engine / "helpers"
    env = {"HOME": os.environ["HOME"], "PATH": "/usr/bin:/bin",
           "PYTHONDONTWRITEBYTECODE": "1"}
    def probe(*args):
        return subprocess.run(["/usr/bin/arch", "-" + arch, *map(str, args)],
            check=True, timeout=45, env=env, capture_output=True, text=True).stdout.strip()
    require(probe(helpers / "zag-usb", "capabilities") == '{"native_install_dev":true}',
            "Native USB capability mismatch")
    require(probe(helpers / "openssl", "version").startswith("OpenSSL 3."),
            "OpenSSL runtime mismatch")
    probe(python, "-I", "-B", "-c",
        "import sys,ssl,hashlib,plistlib,zipfile,fcntl,ctypes; "
        "assert sys.version_info[:3] == (3,14,10); "
        "assert hashlib.sha256(b'').hexdigest() == 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'")
    probe(python, "-B", engine / "tools/zag-loader/zag_loader.py", "--help")
    print(f"PASS: {arch} offline runtime probes (no device writes)")

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("intel", type=Path)
    parser.add_argument("arm", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--plan-only", action="store_true")
    args = parser.parse_args()
    require(sys.platform == "darwin", "macOS required")
    intel, arm = args.intel.absolute(), args.arm.absolute()
    output = args.output.absolute()
    require(not intel.is_symlink() and not arm.is_symlink(), "Symlink app input not allowed")
    intel, arm = intel.resolve(strict=True), arm.resolve(strict=True)
    require(intel != arm and output.suffix == ".app" and not output.exists()
            and not output.is_symlink() and output.parent.is_dir()
            and not any(app in output.resolve().parents for app in (intel, arm)),
            "Choose two different input apps and a new output outside both")
    require(validate_metadata(intel) == validate_metadata(arm),
            "Source revision or bundle configuration differs (including Sparkle public key)")
    for app, arch in ((intel, "x86_64"), (arm, "arm64")):
        run("/usr/bin/codesign", "--verify", "--deep", "--strict", app)
        audit(app, arch)
    paths = plan(intel, arm)
    print(f"PASS: matching resources; {len(paths)} thin binaries to merge")
    if args.plan_only:
        for path in paths:
            print(path)
        return
    # Assemble in a temporary sibling directory; never modify the inputs.
    with tempfile.TemporaryDirectory(prefix=".zloader-universal-", dir=output.parent) as tmp:
        candidate = Path(tmp) / "zLoader.app"
        run("/usr/bin/ditto", intel, candidate)
        for path in paths:
            destination = candidate / path
            pending = destination.with_name(destination.name + ".universal-pending")
            require(not pending.exists() and not pending.is_symlink(), "Unexpected merge temporary file")
            run("/usr/bin/lipo", "-create", intel / path, arm / path, "-output", pending)
            require(slices(pending) == ARCHES, f"Incomplete universal binary: {path}")
            pending.chmod(stat.S_IMODE(destination.stat().st_mode))
            pending.replace(destination)
            if path != MAIN:
                run("/usr/bin/codesign", "--force", "--sign", "-", destination)
        # The frozen credential broker is identical in both inputs and was copied
        # unchanged; sign-desktop-app.sh verifies it and never re-signs it.
        run("/bin/bash", Path(__file__).with_name("sign-desktop-app.sh"), candidate)
        audit(candidate, "universal")
        native = os.uname().machine
        smoke(candidate, native)
        require(not output.exists() and not output.is_symlink(), "Output appeared during assembly")
        candidate.rename(output)
    print("PASS: universal private candidate assembled and native runtime probed.")
    print("Other architecture runtime, physical tests and notarization remain separate.")
    print(output)

if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        print(f"FAIL: {error}", file=sys.stderr)
        if isinstance(error, subprocess.CalledProcessError) and error.stderr:
            print(error.stderr, file=sys.stderr)
        sys.exit(1)
