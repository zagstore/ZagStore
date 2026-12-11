"""Prepare isolated research bundle metadata. No signing or credential access."""
import pathlib
import plistlib
import sys

IDENTITY = "app.zagstore.research.vpn"

def prepare(app, template):
    main_path = app / "Info.plist"
    with main_path.open("rb") as stream:
        info = plistlib.load(stream)
    if info.get("CFBundleIdentifier") != IDENTITY or info.get("ZagReleaseChannel") != "nightly":
        raise ValueError("Not an isolated compiled research app")
    executable = info.get("CFBundleExecutable")
    if not isinstance(executable, str) or "/" in executable or not (app / executable).is_file():
        raise ValueError("Missing app executable")
    if b"Zag VPN Research" not in (app / executable).read_bytes():
        raise ValueError("Research pairing identity missing from executable")
    info["CFBundleDisplayName"] = "Zag VPN Test"
    info["CFBundleName"] = "Zag VPN Test"
    info["ZagAutomaticSigningSetup"] = False
    info["ZagDesktopAccountBootstrap"] = False
    # Do not register the production deep links, document handlers or background tasks.
    for key in ("CFBundleURLTypes", "CFBundleDocumentTypes", "UTExportedTypeDeclarations",
                "BGTaskSchedulerPermittedIdentifiers"):
        info.pop(key, None)
    info["UIBackgroundModes"] = [x for x in info.get("UIBackgroundModes", []) if x != "fetch"]
    ext = app / "PlugIns/ZagTunnel.appex"
    if not (ext / "ZagProbeTunnel").is_file():
        raise ValueError("Missing VPN executable")
    with template.open("rb") as stream:
        extension = plistlib.load(stream)
    extension.update(CFBundleIdentifier=IDENTITY + ".Tunnel", CFBundleDisplayName="Zag VPN",
                     CFBundleShortVersionString=info["CFBundleShortVersionString"],
                     CFBundleVersion=info["CFBundleVersion"], MinimumOSVersion=info["MinimumOSVersion"])
    if extension["NSExtension"]["NSExtensionPointIdentifier"] != "com.apple.networkextension.packet-tunnel":
        raise ValueError("Wrong extension type")
    for path, value in ((main_path, info), (ext / "Info.plist", extension)):
        with path.open("wb") as stream:
            plistlib.dump(value, stream, fmt=plistlib.FMT_BINARY)

if __name__ == "__main__":
    prepare(pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]))
