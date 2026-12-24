"""Read-only IPA preview; never extract or execute archive members."""
import base64
import json
import plistlib
import re
import stat
import struct
import sys
import unicodedata
import zipfile
from pathlib import Path

MAX_IPA = 512 * 1024 * 1024
MAX_PLIST = 1024 * 1024
MAX_ICON = 256 * 1024

def clean(value, limit=120):
    if not isinstance(value, str):
        return ""
    return "".join(c for c in value if not unicodedata.category(c).startswith("C")).strip()[:limit]

def bounded_read(archive, info, limit):
    if not 0 < info.file_size <= limit or info.flag_bits & 1:
        raise ValueError("Unsupported archive member")
    with archive.open(info) as stream:
        data = stream.read(limit + 1)
    if len(data) != info.file_size or len(data) > limit:
        raise ValueError("Invalid archive member length")
    return data

# Read the XML entitlement slot of a thin 64-bit Mach-O signature, without
# executing or extracting code. Unsupported formats are explicitly unknown.
# Bound decompression as well as the load-command and signature allocations.
MAX_SIGNATURE_OFFSET = 64 * 1024 * 1024
MAX_SIGNATURE = 4 * 1024 * 1024

def inspect_entitlements(archive, entries, prefix, info):
    executable = info.get("CFBundleExecutable")
    if not isinstance(executable, str) or not re.fullmatch(r"[A-Za-z0-9_.@+ -]{1,128}", executable):
        return None
    matches = [entry for entry in entries if entry.filename == prefix + executable]
    if len(matches) != 1 or matches[0].flag_bits & 1:
        return None
    member = matches[0]
    try:
        with archive.open(member) as stream:
            header = stream.read(32)
            if len(header) != 32 or header[:4] != b"\xcf\xfa\xed\xfe":
                return None
            count, size = struct.unpack_from("<II", header, 16)
            if not 0 < count <= 4096 or not 0 < size <= 1024 * 1024:
                return None
            commands = stream.read(size)
            if len(commands) != size:
                return None
            offset = 0
            signatures = []
            for _ in range(count):
                cmd, length = struct.unpack_from("<II", commands, offset)
                if length < 8 or length % 4 or offset + length > size:
                    return None
                if cmd == 0x1d:
                    if length != 16:
                        return None
                    signatures.append(struct.unpack_from("<II", commands, offset + 8))
                offset += length
            if offset != size or len(signatures) != 1:
                return None
            start, length = signatures[0]
            if not (32 + size <= start <= MAX_SIGNATURE_OFFSET and 12 <= length <= MAX_SIGNATURE
                    and start + length <= member.file_size):
                return None
            stream.seek(start)
            blob = stream.read(length)
        magic, total, count = struct.unpack_from(">III", blob)
        if magic != 0xfade0cc0 or not 12 <= total <= len(blob) or count > 4096 or 12 + count * 8 > total:
            return None
        offsets = [pos for slot, pos in struct.iter_unpack(">II", blob[12:12 + count * 8]) if slot == 5]
        if len(offsets) != 1:
            return None
        pos = offsets[0]
        if not 12 + count * 8 <= pos <= total - 8:
            return None
        magic, size = struct.unpack_from(">II", blob, pos)
        if magic != 0xfade7171 or not 8 < size <= MAX_PLIST or pos + size > total:
            return None
        values = plistlib.loads(blob[pos + 8:pos + size])
        if not isinstance(values, dict) or len(values) > 256:
            return None
        # Show keys only. Values can include identifiers or sensitive data.
        if any(not isinstance(key, str) or not re.fullmatch(r"[A-Za-z0-9_.-]{1,160}", key) for key in values):
            return None
        return sorted(values)
    except (ValueError, TypeError, OSError, RuntimeError, OverflowError, struct.error,
            plistlib.InvalidFileException, zipfile.BadZipFile):
        return None

def inspect(path):
    path = Path(path)
    meta = path.stat()
    if path.suffix.lower() != ".ipa" or not stat.S_ISREG(meta.st_mode) or not 0 < meta.st_size <= MAX_IPA:
        raise ValueError("Invalid IPA")
    with zipfile.ZipFile(path) as archive:
        entries = archive.infolist()
        if len(entries) > 100000:
            raise ValueError("Too many archive members")
        plists = [item for item in entries if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", item.filename)]
        if len(plists) != 1:
            raise ValueError("Expected exactly one main application")
        info = plistlib.loads(bounded_read(archive, plists[0], MAX_PLIST))
        if not isinstance(info, dict):
            raise ValueError("Invalid metadata")
        bundle = info.get("CFBundleIdentifier")
        if not isinstance(bundle, str) or len(bundle) > 255 or not re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", bundle):
            raise ValueError("Invalid bundle identifier")
        name = clean(info.get("CFBundleDisplayName")) or clean(info.get("CFBundleName")) or bundle
        result = {"name": name, "bundle": bundle, "version": clean(info.get("CFBundleShortVersionString"), 64),
                  "build": clean(info.get("CFBundleVersion"), 64)}
        result["minimumOS"] = clean(info.get("MinimumOSVersion"), 64)
        families = info.get("UIDeviceFamily", [])
        result["deviceFamilies"] = [v for v in families if type(v) is int and v in (1, 2, 3)] if isinstance(families, list) else []
        platforms = info.get("CFBundleSupportedPlatforms")
        result["platforms"] = [p for p in platforms if isinstance(p, str) and re.fullmatch(r"[A-Za-z0-9]{1,32}", p)] if isinstance(platforms, list) else []
        prefix = plists[0].filename.rsplit("/", 1)[0] + "/"
        result["entitlements"] = inspect_entitlements(archive, entries, prefix, info)
        component_plists = [e for e in entries if re.fullmatch(
            re.escape(plists[0].filename.rsplit("/", 1)[0]) + r"/PlugIns/[^/]+\.appex/Info\.plist", e.filename)]
        if len(component_plists) > 31:
            raise ValueError("Too many application extensions")
        result["extensions"] = []
        result["unreadableExtensions"] = 0
        seen_paths = set()
        seen_ids = set()
        for member in sorted(component_plists, key=lambda e: e.filename):
            try:
                extension = plistlib.loads(bounded_read(archive, member, MAX_PLIST))
                identifier = extension.get("CFBundleIdentifier") if isinstance(extension, dict) else None
                if (not isinstance(identifier, str) or len(identifier) > 255
                        or not identifier.startswith(bundle + ".")
                        or not re.fullmatch(r"(?:\.[A-Za-z0-9-]+)+", identifier[len(bundle):])
                        or member.filename in seen_paths or identifier.casefold() in seen_ids):
                    raise ValueError("Invalid extension metadata")
                seen_paths.add(member.filename)
                seen_ids.add(identifier.casefold())
                result["extensions"].append(identifier)
            except (ValueError, TypeError, OSError, RuntimeError, OverflowError, plistlib.InvalidFileException, zipfile.BadZipFile):
                # The preview must remain useful even when signing is not possible.
                result["unreadableExtensions"] += 1
        result["fileSharing"] = info.get("UIFileSharingEnabled") is True
        icons = info.get("CFBundleIcons")
        primary = icons.get("CFBundlePrimaryIcon") if isinstance(icons, dict) else None
        names = primary.get("CFBundleIconFiles") if isinstance(primary, dict) else None
        if not isinstance(names, list):
            names = info.get("CFBundleIconFiles", [])
        if not isinstance(names, list):
            names = []
        prefix = plists[0].filename.rsplit("/", 1)[0] + "/"
        candidates = set()
        for item in names[:32]:
            if isinstance(item, str) and re.fullmatch(r"[A-Za-z0-9_.@~-]{1,128}", item):
                stem = item[:-4] if item.endswith(".png") else item
                candidates.update(prefix + stem + suffix for suffix in (".png", "@2x.png", "@3x.png"))
        matches = [item for item in entries if item.filename in candidates and item.file_size <= MAX_ICON]
        for member in sorted(matches, key=lambda item: item.file_size, reverse=True)[:8]:
            if sum(item.filename == member.filename for item in matches) != 1:
                continue
            try:
                data = bounded_read(archive, member, MAX_ICON)
                if data[:8] != b"\x89PNG\r\n\x1a\n" or data[12:16] != b"IHDR":
                    continue
                width, height = struct.unpack(">II", data[16:24])
                if 0 < width <= 512 and 0 < height <= 512:
                    result["icon"] = base64.b64encode(data).decode("ascii")
                    break
            except (ValueError, OSError, RuntimeError, struct.error, zipfile.BadZipFile):
                continue
        return result


def stage_for_signing(source, destination, artifact):
    """Snapshot an explicitly selected IPA; reject protected identities and unsupported layouts.
    No portal requests, signing or device writes occur here.
    """
    import os
    import hashlib
    source, destination = Path(source), Path(destination)
    digest = hashlib.sha256()
    if os.name == "nt":
        from windows_files import open_regular_input
        stream = open_regular_input(source)
    else:
        stream = os.fdopen(os.open(source, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb")
    with stream:
        meta = os.fstat(stream.fileno())
        if not stat.S_ISREG(meta.st_mode) or not 0 < meta.st_size <= MAX_IPA:
            raise ValueError("Invalid IPA source")
        size = 0
        with destination.open("xb") as output:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                size += len(chunk)
                if size > MAX_IPA:
                    raise ValueError("IPA exceeds staging limit")
                digest.update(chunk)
                output.write(chunk)
    destination.chmod(0o600)
    preview = inspect(destination)
    if preview["unreadableExtensions"]:
        raise ValueError("Invalid imported extension metadata")
    original = preview["bundle"]
    protected = ("app.zagstore.ios", "com.cwd43.gu29", "app.zloader.instance", "app.zloader.imported")
    if any(original.casefold() == value or original.casefold().startswith(value + ".") for value in protected):
        raise ValueError("Protected Zag Store identity")
    with zipfile.ZipFile(destination) as archive:
        entries = archive.infolist()
        if len(entries) > 100000 or sum(e.file_size for e in entries) > 2 * 1024**3:
            raise ValueError("Archive exceeds staging bounds")
        relative, info = artifact.main_bundle(archive)
        if info.get("CFBundleIdentifier") != original:
            raise ValueError("Application identity changed")
        for item in entries:
            if item.flag_bits & 1:
                raise ValueError("Encrypted ZIP member")
        folder = destination.parent / "imported-unsigned"
        folder.mkdir(mode=0o700)
        artifact.extract(archive, folder)
    app = folder / relative
    components = imported_components(app, original)
    return {"metadata": preview, "sha256": digest.hexdigest(), "app": app,
            "relative": relative, "info": info, "components": components}


def apply_customization(staged, *, name=None, version=None, build=None, file_sharing=None):
    """Modify only extracted, private staging files before provisioning or signing."""
    info = dict(staged["info"])
    if name is not None and (not name or clean(name) != name):
        raise ValueError("Invalid display name")
    for value in (version, build):
        if value is not None and (not isinstance(value, str) or not re.fullmatch(r"[0-9]{1,9}(?:\.[0-9]{1,9}){0,3}", value)):
            raise ValueError("Invalid version or build")
    if file_sharing is not None and type(file_sharing) is not bool:
        raise ValueError("Invalid file sharing setting")
    if name is not None:
        info["CFBundleDisplayName"] = name
        info["CFBundleName"] = name
    if version is not None:
        info["CFBundleShortVersionString"] = version
    if build is not None:
        info["CFBundleVersion"] = build
    if file_sharing is not None:
        info["UIFileSharingEnabled"] = file_sharing
    if any(value is not None for value in (name, version, build, file_sharing)):
        (staged["app"] / "Info.plist").write_bytes(plistlib.dumps(info))
    # Keep retained app extensions aligned with an explicitly overridden version/build.
    if version is not None or build is not None:
        for component in staged["components"]:
            if not component:
                continue
            path = staged["app"] / component / "Info.plist"
            extension = plistlib.loads(path.read_bytes())
            if version is not None:
                extension["CFBundleShortVersionString"] = version
            if build is not None:
                extension["CFBundleVersion"] = build
            path.write_bytes(plistlib.dumps(extension))
    return info


def configure_instance(staged, *, instance=None, remove_extensions=False):
    """Customize only the validated private staging tree."""
    import hashlib
    import shutil
    original = staged["info"]["CFBundleIdentifier"]
    mapped_import_bundle(original, "AAAAAAAAAA")
    if any(original.casefold() == prefix or original.casefold().startswith(prefix + ".")
           for prefix in ("app.zloader.instance", "app.zloader.imported")):
        raise ValueError("Reserved zLoader identity")
    if type(remove_extensions) is not bool:
        raise ValueError("Invalid extension option")
    if instance is not None:
        if not isinstance(instance, str) or not re.fullmatch(r"[A-Za-z0-9-]{1,48}", instance):
            raise ValueError("Invalid instance identifier")
        digest = hashlib.sha256((original.casefold() + ":" + instance.casefold()).encode("ascii")).hexdigest()
        logical = "app.zloader.instance." + digest
    else:
        logical = original
    app = staged["app"]
    components = imported_components(app, original)
    if components != staged["components"]:
        raise ValueError("Imported component inventory changed")
    if remove_extensions:
        for component in components:
            if component:
                shutil.rmtree(app / component)
        components = {"": ""}
    info = dict(staged["info"])
    if logical != original:
        info["CFBundleIdentifier"] = logical
        (app / "Info.plist").write_bytes(plistlib.dumps(info))
        for component, suffix in components.items():
            if not component:
                continue
            path = app / component / "Info.plist"
            child = plistlib.loads(path.read_bytes())
            child["CFBundleIdentifier"] = logical + suffix
            path.write_bytes(plistlib.dumps(child))
    if imported_components(app, logical) != components:
        raise ValueError("Customized component inventory changed")
    staged["info"] = info
    staged["components"] = components
    return logical


def imported_components(app, original):
    """Only direct PlugIns/*.appex with unique child identifiers; never strip code."""
    mapped_import_bundle(original, "AAAAAAAAAA")
    components = {"": ""}
    for path in sorted(app.rglob("*")):
        if path.suffix.casefold() not in (".app", ".appex", ".xpc"):
            continue
        relative = path.relative_to(app)
        if (not path.is_dir() or path.is_symlink() or path.suffix != ".appex"
                or len(relative.parts) != 2 or relative.parts[0] != "PlugIns"):
            raise ValueError("Unsupported imported nested application layout")
        plist = path / "Info.plist"
        if not plist.is_file() or plist.is_symlink() or not 0 < plist.stat().st_size <= MAX_PLIST:
            raise ValueError("Invalid imported extension metadata")
        info = plistlib.loads(plist.read_bytes())
        identifier = info.get("CFBundleIdentifier") if isinstance(info, dict) else None
        if not isinstance(identifier, str) or not identifier.startswith(original + "."):
            raise ValueError("Imported extension identifier is not a child of the main app")
        suffix = identifier[len(original):]
        if (not re.fullmatch(r"(?:\.[A-Za-z0-9-]+)+", suffix) or len(suffix) > 180
                or suffix.casefold() in {v.casefold() for v in components.values()}):
            raise ValueError("Invalid or duplicate imported extension identifier")
        components[relative.as_posix()] = suffix
    validate_imported_components(components)
    return components


def validate_imported_components(components):
    if (not isinstance(components, dict) or not 1 <= len(components) <= 32
            or components.get("") != ""):
        raise ValueError("Invalid imported component list")
    seen = {""}
    for path, suffix in components.items():
        if path == "":
            continue
        if (not isinstance(path, str) or not re.fullmatch(r"PlugIns/[^/]+\.appex", path)
                or not isinstance(suffix, str) or not re.fullmatch(r"(?:\.[A-Za-z0-9-]+)+", suffix)
                or len(suffix) > 180 or suffix.casefold() in seen):
            raise ValueError("Invalid or duplicate imported extension identifier")
        seen.add(suffix.casefold())

def mapped_import_bundle(original, team):
    """Separate namespace from official Zag Store; deterministic per app and team."""
    import hashlib
    if not re.fullmatch(r"[A-Z0-9]{10}", team):
        raise ValueError("Invalid Personal Team")
    if not isinstance(original, str) or not re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", original):
        raise ValueError("Invalid bundle identifier")
    if any(original.casefold() == value or original.casefold().startswith(value + ".")
           for value in ("app.zagstore.ios", "com.cwd43.gu29")):
        raise ValueError("Protected Zag Store identity")
    return "app.zloader.imported." + hashlib.sha256(original.casefold().encode("ascii")).hexdigest()[:32] + "." + team


if __name__ == "__main__":
    try:
        if len(sys.argv) != 2:
            raise ValueError("Expected IPA path")
        print(json.dumps(inspect(sys.argv[1]), ensure_ascii=True))
    except Exception:
        sys.exit(1)
