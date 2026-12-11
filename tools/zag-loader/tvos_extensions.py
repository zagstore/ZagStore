"""Private tvOS extension preflight, per-component signing and validation.

No Apple operations are initiated by this module. The caller must provision
exactly the suffixes returned by component_plan after explicit approval.
"""
import hashlib
import plistlib
import re
import shutil
import sys
import tempfile
import zipfile
from pathlib import Path

import desktop
import tvos_signing as tv
from desktop import require

MAX_COMPONENTS = 32


def component_plan(app, suffix, *, device_os=None, signed=False):
    """Validate the complete bundle and map extension paths to App ID suffixes."""
    require(isinstance(suffix, str) and tv.SUFFIX.fullmatch(suffix), "Invalid tvOS root App ID suffix")
    summary = tv.check_tvos_bundle(app, device_os=device_os, signed=signed, allow_extensions=True)
    original = summary["bundle"]
    components = {"": suffix}
    seen = {suffix.casefold()}
    for path in sorted(app.rglob("*")):
        if not path.is_dir() or path.suffix != ".appex":
            continue
        relative = path.relative_to(app)
        require(len(relative.parts) == 2 and relative.parts[0] == "PlugIns"
                and re.fullmatch(r"[A-Za-z0-9_. -]{1,120}\.appex", relative.name),
                "Unsupported tvOS extension layout")
        info = tv.check_tvos_bundle(path, device_os=device_os, signed=signed)
        child_id = info["bundle"]
        require(child_id.startswith(original + "."), "Extension bundle ID must belong to the main tvOS application")
        child = suffix + child_id[len(original):]
        require(tv.SUFFIX.fullmatch(child) and child.casefold() not in seen,
                "Invalid or duplicate tvOS extension App ID suffix")
        require(len(tv.PREFIX) + 1 + 10 + len(child) <= 155, "Mapped tvOS extension bundle ID is too long")
        seen.add(child.casefold())
        components[relative.as_posix()] = child
        require(len(components) <= MAX_COMPONENTS, "Too many tvOS application components")
    return summary, components


def imported_suffix(bundle):
    require(isinstance(bundle, str) and tv.BUNDLE.fullmatch(bundle), "Invalid tvOS source bundle identifier")
    if bundle == "app.zagstore.tvos.fixture":
        return ".fixture"
    return ".app-" + hashlib.sha256(bundle.encode("ascii")).hexdigest()[:24]


def remove_extensions(app, suffix, *, device_os=None):
    """Only use on a private extracted copy, after explicit user opt-in."""
    _, components = component_plan(app, suffix, device_os=device_os)
    for path in components:
        if path:
            shutil.rmtree(app / path)
    return component_plan(app, suffix, device_os=device_os)


def sign_components(app, relative, team, udid, identity, profiles, components,
                    suffix, root, helper, scratch, *, device_os=None):
    require(tv.artifact().TEAM.fullmatch(team), "Invalid Personal Team")
    _, actual = component_plan(app, suffix, device_os=device_os)
    require(actual == components and set(profiles) == set(actual.values()),
            "tvOS component or provisioning profile set mismatch")
    destination = f"{tv.PREFIX}.{team}{suffix}"
    manifest = {}
    for index, (path, child_suffix) in enumerate(actual.items()):
        raw = profiles[child_suffix]
        require(isinstance(raw, bytes) and 0 < len(raw) <= 4 * 1024 * 1024, "Invalid tvOS provisioning profile data")
        trusted = tv.verified_profile(raw, root, scratch, f"component-{index}.mobileprovision")
        identifier = f"{tv.PREFIX}.{team}{child_suffix}"
        entitlements = tv.profile_entitlements(trusted, identity.certificate, team, identifier, udid)
        manifest[path] = {"provision": raw, "entitlements": plistlib.dumps(entitlements)}
    leaf = scratch / "leaf.der"
    leaf.write_bytes(identity.certificate)
    manifest_path = scratch / "components.plist"
    manifest_path.write_bytes(plistlib.dumps(manifest))
    desktop.command([helper, "sign", app, destination, leaf, manifest_path], identity.key,
                    "Strict desktop Zsign tvOS component signing")
    summary, signed_components = component_plan(app, suffix, device_os=device_os, signed=True)
    require(summary["bundle"] == destination and signed_components == actual,
            "Signed tvOS component mapping mismatch")
    for path, child_suffix in actual.items():
        target = app / path
        info = plistlib.loads((target / "Info.plist").read_bytes())
        require(info.get("CFBundleIdentifier") == f"{tv.PREFIX}.{team}{child_suffix}",
                "Signed tvOS component bundle ID mismatch")
        require((target / "embedded.mobileprovision").read_bytes() == profiles[child_suffix],
                "Signed tvOS component profile mismatch")
    signed = scratch / "signed.ipa"
    with zipfile.ZipFile(signed, "x", compression=zipfile.ZIP_DEFLATED, compresslevel=3) as archive:
        for path in sorted(app.rglob("*")):
            require(not path.is_symlink(), "Unexpected symbolic link after signing")
            archive.write(path, relative.joinpath(*path.relative_to(app).parts).as_posix())
    return signed, destination


def validate_signed_components(ipa, team, udid, certificate, device_os, root,
                               expected_bundle, components, suffix, profiles):
    require(tv.artifact().TEAM.fullmatch(team) and expected_bundle == f"{tv.PREFIX}.{team}{suffix}",
            "Invalid signed tvOS bundle scope")
    require(set(profiles) == set(components.values()), "Unexpected signed component profile set")
    with tempfile.TemporaryDirectory(prefix="zag-tvos-components-") as tmp:
        scratch = Path(tmp)
        app, relative = tv.extract_ipa(ipa, scratch / "x")
        summary, found = component_plan(app, suffix, device_os=device_os, signed=True)
        require(summary["bundle"] == expected_bundle and found == components,
                "Signed tvOS component inventory mismatch")
        windows = sys.platform == "win32"
        manifest = {}
        if not windows:
            tv.artifact().command("codesign", "--verify", "--deep", "--strict", str(app),
                                  stage="Verify signed tvOS bundle", component=relative)
        for index, (path, child_suffix) in enumerate(found.items()):
            target = app / path
            identifier = f"{tv.PREFIX}.{team}{child_suffix}"
            info = plistlib.loads((target / "Info.plist").read_bytes())
            require(info.get("CFBundleIdentifier") == identifier, "Signed tvOS component identifier mismatch")
            raw = (target / "embedded.mobileprovision").read_bytes()
            require(raw == profiles[child_suffix], "Embedded tvOS profile does not match approved profile")
            profile = tv.verified_profile(raw, root, scratch, f"verified-{index}.mobileprovision")
            expected = tv.profile_entitlements(profile, certificate, team, identifier, udid)
            if windows:
                manifest[path] = {"provision": raw, "entitlements": plistlib.dumps(expected)}
            else:
                tv.artifact().command("codesign", "--verify", "--strict", str(target),
                                      stage="Verify signed tvOS component", component=relative / path)
                entitlements = tv.artifact().read_signed_entitlements(target, relative / path)
                require(isinstance(entitlements, dict) and all(entitlements.get(k) == v for k, v in expected.items())
                        and tv.artifact().grants(entitlements, profile.get("Entitlements")),
                        "Signed tvOS component entitlements do not match the approved profile")
        if windows:
            tv.verify_windows_signed_bundle(app, certificate, manifest, scratch)
        return summary
