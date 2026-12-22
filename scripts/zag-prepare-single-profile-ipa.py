#!/usr/bin/env python3
"""Create the ordinary-Store unsigned distribution variant, before signing.
Use in the signing service for one-profile accounts, not on installed apps.
Never modifies the input, requests credentials or creates profiles.
"""
import argparse
from pathlib import Path, PurePosixPath
import plistlib
import stat
import zipfile

def stage(source: Path, output: Path) -> None:
    if source.resolve() == output.resolve() or output.exists():
        raise ValueError("Use a new output filename")
    with zipfile.ZipFile(source) as src:
        infos = src.infolist()
        names = [i.filename for i in infos]
        if len(names) != len(set(names)):
            raise ValueError("Duplicate entries")
        for i in infos:
            path = PurePosixPath(i.filename)
            if path.is_absolute() or ".." in path.parts or "\\" in i.filename or stat.S_ISLNK(i.external_attr >> 16):
                raise ValueError("Unsafe archive entry")
        roots = [n[:-len("Info.plist")] for n in names if n.startswith("Payload/") and n.endswith(".app/Info.plist") and n.count("/") == 2]
        if len(roots) != 1:
            raise ValueError("Expected one top-level Store app")
        root = roots[0]
        info = plistlib.loads(src.read(root + "Info.plist"))
        if not (info.get("CFBundleExecutable") == "Feather" and "ZagRuntimeAppGroup" in info and info.get("ZagAutomaticSigningSetup") is True and info.get("ZagDesktopAccountBootstrap") is True):
            raise ValueError("Not a Zag Store runtime source archive")
        if root + "embedded.mobileprovision" in names or any(n.startswith(root + "_CodeSignature/") for n in names):
            raise ValueError("Expected an unsigned package, not an installed/signed copy")
        ext = root + "PlugIns/LiveProcess.appex/"
        extension_info = plistlib.loads(src.read(ext + "Info.plist"))
        if extension_info.get("CFBundleIdentifier") != info["CFBundleIdentifier"] + ".LiveProcess" or extension_info.get("CFBundleExecutable") != "LiveProcess":
            raise ValueError("Unexpected runtime identity")
        others = [n for n in names if n.startswith((root + "PlugIns/",root+"Extensions/")) and ".appex/" in n and not n.startswith(ext)]
        if others:
            raise ValueError("Additional extensions require individual profiles")
        # Stream rather than extract an archive onto the filesystem.
        try:
            with zipfile.ZipFile(output, "x") as dst:
                for i in infos:
                    if i.filename.startswith(ext) or i.filename == ext.rstrip("/"):
                        continue
                    if i.is_dir():
                        dst.writestr(i, b"")
                    else:
                        import shutil
                        with src.open(i) as inp, dst.open(i, "w", force_zip64=True) as out:
                            shutil.copyfileobj(inp, out)
        except Exception:
            output.unlink(missing_ok=True)
            raise
    with zipfile.ZipFile(output) as result:
        if result.testzip() is not None:
            output.unlink(missing_ok=True)
            raise ValueError("Output archive verification failed")
    print(f"Prepared ordinary unsigned Store: {output}")

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    stage(args.source, args.output)
