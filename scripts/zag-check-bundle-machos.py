#!/usr/bin/env python3
"""Refuse an iOS app bundle that carries build leftovers or unloaded binaries.

Fails when the bundle contains:
  * Xcode debug or preview artifacts (*.debug.dylib, __preview.dylib) or an
    embedded .dSYM;
  * any Mach-O that nothing loads: not the main executable, not an app
    extension's executable, not reachable through load commands from those,
    and not one of the libraries the runtime loads explicitly by path.

A stale product left in an install folder (for example Build 50-65's
Feather.debug.dylib from 18 Dec) is unreferenced, so it fails here even if its
name were ordinary.

Usage: zag-check-bundle-machos.py <App.app>
"""
import os
import plistlib
import subprocess
import sys

FORBIDDEN_SUFFIXES = (".debug.dylib",)
FORBIDDEN_NAMES = {"__preview.dylib"}
# Loaded by path at run time (dlopen / DYLD insertion), never by a load command.
DYNAMICALLY_LOADED = {"Frameworks/TweakLoader.dylib"}
MACHO_MAGICS = {b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca"}


def is_macho(path):
    try:
        with open(path, "rb") as f:
            return f.read(4) in MACHO_MAGICS
    except OSError:
        return False


def load_commands(path):
    """(dylib paths, rpaths) from otool -l."""
    out = subprocess.run(["otool", "-l", path], capture_output=True, text=True).stdout.splitlines()
    dylibs, rpaths, cmd = [], [], None
    for line in out:
        s = line.strip()
        if s.startswith("cmd "):
            cmd = s.split()[1]
        elif s.startswith("name ") and cmd in ("LC_LOAD_DYLIB", "LC_LOAD_WEAK_DYLIB", "LC_REEXPORT_DYLIB",
                                               "LC_LAZY_LOAD_DYLIB", "LC_LOAD_UPWARD_DYLIB"):
            dylibs.append(s[5:].rsplit(" (offset", 1)[0])
        elif s.startswith("path ") and cmd == "LC_RPATH":
            rpaths.append(s[5:].rsplit(" (offset", 1)[0])
    return dylibs, rpaths


def main(app):
    app = os.path.realpath(app)
    info_path = os.path.join(app, "Info.plist")
    if not os.path.isfile(info_path):
        print(f"Mach-O check skipped (not an iOS app bundle): {app}")
        return 0
    problems = []
    machos = set()
    for dirpath, dirnames, filenames in os.walk(app):
        for d in list(dirnames):
            if d.lower().endswith(".dsym"):
                problems.append(f"embedded debug symbols: {os.path.relpath(os.path.join(dirpath, d), app)}")
        for name in filenames:
            p = os.path.join(dirpath, name)
            rel = os.path.relpath(p, app)
            if name in FORBIDDEN_NAMES or name.endswith(FORBIDDEN_SUFFIXES):
                problems.append(f"Xcode debug/preview artifact: {rel}")
            if not os.path.islink(p) and is_macho(p):
                machos.add(os.path.realpath(p))

    try:
        with open(info_path, "rb") as f:
            exe = plistlib.load(f).get("CFBundleExecutable")
    except (OSError, plistlib.InvalidFileException, ValueError, AttributeError) as e:
        print(f"Refusing {app}: unreadable Info.plist ({e.__class__.__name__})", file=sys.stderr)
        return 1
    roots = []
    if exe:
        roots.append((os.path.join(app, exe), app))
    plugins = os.path.join(app, "PlugIns")
    if os.path.isdir(plugins):
        for appex in sorted(os.listdir(plugins)):
            pinfo = os.path.join(plugins, appex, "Info.plist")
            if os.path.isfile(pinfo):
                try:
                    with open(pinfo, "rb") as f:
                        pexe = plistlib.load(f).get("CFBundleExecutable")
                except (OSError, plistlib.InvalidFileException, ValueError, AttributeError) as e:
                    print(f"Refusing {app}: unreadable {appex} Info.plist ({e.__class__.__name__})", file=sys.stderr)
                    return 1
                if pexe:
                    roots.append((os.path.join(plugins, appex, pexe), os.path.join(plugins, appex)))
    for rel in DYNAMICALLY_LOADED:
        p = os.path.join(app, rel)
        if os.path.isfile(p):
            roots.append((p, app))

    reached = set()
    queue = [(os.path.realpath(p), os.path.dirname(os.path.realpath(p)), exe_dir) for p, exe_dir in roots]
    while queue:
        path, loader_dir, exe_dir = queue.pop()
        if path in reached or not os.path.isfile(path):
            continue
        reached.add(path)
        dylibs, rpaths = load_commands(path)

        def expand(p):
            return p.replace("@executable_path", exe_dir).replace("@loader_path", os.path.dirname(path))

        for dylib in dylibs:
            candidates = []
            if dylib.startswith("@rpath/"):
                candidates = [os.path.join(expand(r), dylib[len("@rpath/"):]) for r in rpaths]
            elif dylib.startswith(("@executable_path", "@loader_path")):
                candidates = [expand(dylib)]
            for c in candidates:
                c = os.path.realpath(c)
                if c.startswith(app + os.sep) and os.path.isfile(c):
                    queue.append((c, os.path.dirname(c), exe_dir))
                    break

    for p in sorted(machos - reached):
        problems.append(f"binary that nothing in the app loads: {os.path.relpath(p, app)}")
    if problems:
        print(f"Refusing {app}:", file=sys.stderr)
        for p in problems:
            print(f"  {p}", file=sys.stderr)
        print("Build from a clean install folder (see scripts/build-runtime-lab-candidate.sh).", file=sys.stderr)
        return 1
    print(f"Mach-O check passed: {len(reached)} binaries, all loaded: {app}")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    sys.exit(main(sys.argv[1]))
