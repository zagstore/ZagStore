"""Build the native Windows update rehearsal kit (run on the Mac).

Produces two isolated test copies of Zag Loader — the real 1.2.0 (5) and a
test-only 1.2.0 (6) that exists only in this kit — plus a feed signed with a
fresh rehearsal key and a one-click local feed server for the Windows PC.

Isolation from production:
  * the rehearsal key is generated per kit, kept in WORK/private and never shipped;
  * only the kit's staged engine copies trust it, and only for channel "rehearsal"
    served from http://127.0.0.1:47851 (production clients reject both);
  * the test copies install as "Zag Loader Update Rehearsal" with their own
    installer ID and folder, so an installed production Zag Loader is untouched;
  * the repository version (1.2.0, build 5) and production trust are unchanged.

    python3 build-update-rehearsal-kit.py WORK KIT BASE_PORTABLE_ZIP WINE INNO_PREFIX DOTNET
"""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import zipfile

HERE = Path(__file__).resolve().parent
LOADER = HERE.parent
PORT = 47851
FEED = f"http://127.0.0.1:{PORT}/feed/"
ENGINE_FILES = ["zag_loader.py", "desktop.py", "handoff.py", "releases.py", "ui_protocol.py",
                "native_preflight.py", "ipa_preview.py", "renewal.py", "usb_discovery.py", "windows_account.py",
                "windows_anisette.py", "windows_credentials.py", "windows_files.py", "windows_release.py",
                "windows_update.py", "tvos_gui.py", "tvos_signing.py", "tvos_extensions.py", "adi_recovery.py"]
REHEARSAL_APP_ID = "{{7B0C2E5A-3F7D-4C1B-9E1A-5A2D7C4E9B61}"


def windows_path(path):
    return "Z:" + str(path).replace("/", "\\")


def zip_folder(folder, target):
    with zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED) as archive:
        for path in sorted(folder.rglob("*")):
            if path.is_file():
                archive.write(path, path.relative_to(folder).as_posix())


def main():
    work, kit, base_zip, wine, inno_prefix, dotnet = map(Path, sys.argv[1:7])
    for folder in (work, kit):
        if folder.exists():
            raise SystemExit(f"Choose a new folder: {folder}")
    (work / "private").mkdir(parents=True, mode=0o700)
    kit.mkdir(parents=True)
    tool = HERE / "zag-windows-update-key.swift"
    key = work / "private" / "rehearsal.key"
    subprocess.run(["swift", tool, "generate", "--key-file", key], check=True, capture_output=True)
    described = json.loads(subprocess.run(["swift", tool, "public", "--key-file", key], check=True,
                                          capture_output=True, text=True).stdout)
    rehearsal = (f'_REHEARSAL = {{"feed": "{FEED}release.json", '
                 f'"keys": {{"{described["keyId"]}": bytes.fromhex("{described["publicKeyHex"]}")}}}}')

    env = {**os.environ, "DOTNET_CLI_HOME": "/private/tmp/zag-dotnet-cli", "NUGET_PACKAGES": "/private/tmp/zag-nuget"}
    inno = {**os.environ, "WINEPREFIX": str(inno_prefix), "WINEDEBUG": "-all"}
    packages = {}
    for build in (5, 6):
        published = work / f"wpf-{build}"
        subprocess.run([dotnet, "publish", HERE / "app" / "ZagLoader.csproj", "-c", "Release", "-r", "win-x64",
                        "--self-contained", "true", "-p:EnableWindowsTargeting=true", "-p:VisualReview=false", "-p:DefineConstants=UPDATE_REHEARSAL",
                        f"-p:AssemblyVersion=1.2.0.{build}", f"-p:FileVersion=1.2.0.{build}", "-o", published],
                       check=True, env=env, stdout=subprocess.DEVNULL)
        payload = work / f"payload-{build}"
        with zipfile.ZipFile(base_zip) as archive:
            archive.extractall(payload)
        shutil.copytree(published, payload, dirs_exist_ok=True)
        for symbols in payload.glob("*.pdb"):
            symbols.unlink()
        engine = payload / "tools" / "zag-loader"
        for name in ENGINE_FILES:
            shutil.copyfile(LOADER / name, engine / name)
        shutil.rmtree(engine / "__pycache__", ignore_errors=True)
        for name in ("windows_account.py", "windows_credentials.py", "windows_update.py"):
            module = engine / name
            data = module.read_text()
            marker = 'os.environ["LOCALAPPDATA"]) / "Zag Loader"'
            if data.count(marker) != 1:
                raise RuntimeError(f"Review rehearsal storage in {name}")
            module.write_text(data.replace(marker, marker[:-1] + ' Update Rehearsal"'))
        source = (engine / "windows_update.py").read_text()
        assert source.count("\n_REHEARSAL = None\n") == 1
        (engine / "windows_update.py").write_text(source.replace("\n_REHEARSAL = None\n", "\n" + rehearsal + "\n"))

        script = work / f"rehearsal-{build}.iss"
        text = (HERE / "ZagLoader.iss").read_text()
        for old, new in (("AppId={{44AAFEDA-AF30-4C04-A89C-4A5F1475C012}", f"AppId={REHEARSAL_APP_ID}"),
                         ("AppName=Zag Loader", "AppName=Zag Loader Update Rehearsal"),
                         ("AppVersion=1.2.0 (5)", f"AppVersion=1.2.0 ({build})"),
                         ("VersionInfoVersion=1.2.0.5", f"VersionInfoVersion=1.2.0.{build}"),
                         (r"DefaultDirName={localappdata}\Programs\Zag Loader", r"DefaultDirName={localappdata}\Programs\Zag Loader Update Rehearsal"),
                         ("DefaultGroupName=Zag Loader", "DefaultGroupName=Zag Loader Update Rehearsal"),
                         ("OutputBaseFilename=ZagLoader-1.2.0-build.5-windows-x64-unsigned",
                          f"OutputBaseFilename=ZagLoader-1.2.0-build.{build}-windows-x64-unsigned"),
                         (r'Name: "{group}\Zag Loader"', r'Name: "{group}\Zag Loader Update Rehearsal"'),
                         (r'Name: "{autodesktop}\Zag Loader"', r'Name: "{autodesktop}\Zag Loader Update Rehearsal"')):
            assert text.count(old) == 1, old
            text = text.replace(old, new)
        script.write_text(text)
        out = work / f"installer-{build}"
        out.mkdir()
        subprocess.run([wine, r"C:\Inno\ISCC.exe", "/Q", f"/DPayload={windows_path(payload)}",
                        f"/DOutput={windows_path(out)}", windows_path(script)], check=True, env=inno,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        stem = f"ZagLoader-1.2.0-build.{build}-windows-x64"
        zip_folder(payload, work / f"{stem}.zip")
        packages[build] = (out / f"{stem}-unsigned.exe", work / f"{stem}.zip", payload)

        if not packages[build][0].is_file():
            raise RuntimeError(f"Inno Setup did not produce installer {build}")
    assemble(work, kit, packages, key, described["keyId"])


def assemble(work, kit, packages, key, key_id):
    notes = work / "notes.txt"
    notes.write_text("Update rehearsal 1.2.0 (6). This test build exists only for the native update test.\n\n"
                     "• Signed automatic updates for installed and portable copies\n"
                     "• Verified download, install and relaunch\n")
    subprocess.run([sys.executable, HERE / "publish-windows-update.py", "--key-file", key,
                    "--installer", packages[6][0], "--portable", packages[6][1], "--version", "1.2.0", "--build", "6",
                    "--sequence", "1", "--notes", notes, "--rehearsal-base", FEED, "--output", kit / "feed"],
                   check=True, stdout=subprocess.DEVNULL)
    # Kit contents for the Windows PC.
    shutil.copyfile(packages[5][0], kit / "1 Install old test version (1.2.0 build 5).exe")
    shutil.copyfile(packages[5][1], kit / "3 Portable old test version (1.2.0 build 5).zip")
    shutil.copytree(packages[5][2] / "python", kit / "tools" / "python")
    (kit / "tools" / "serve_feed.py").write_text(f'''"""Serve this kit's signed test feed on 127.0.0.1:{PORT} only."""
import functools, http.server, os, sys
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
class FeedOnly(http.server.SimpleHTTPRequestHandler):
    def translate_path(self, path):
        if path.startswith("/feed/") and path[6:] in os.listdir(self.directory) and path.endswith((".json", ".zip", ".exe")):
            return os.path.join(self.directory, path[6:])
        return os.path.join(self.directory, "unavailable")
handler = functools.partial(FeedOnly, directory=os.path.join(root, "feed"))
server = http.server.ThreadingHTTPServer(("127.0.0.1", {PORT}), handler)
print("Zag Loader test feed running at {FEED}release.json")
print("Leave this window open during the test. Close it to stop the feed.")
sys.stdout.flush()
server.serve_forever()
''')
    (kit / "0 Start test feed.cmd").write_text(
        "@echo off\r\ntitle Zag Loader update rehearsal feed\r\n"
        "\"%~dp0tools\\python\\python.exe\" -I -B \"%~dp0tools\\serve_feed.py\"\r\npause\r\n")
    (kit / "4 Collect update log.cmd").write_text(
        "@echo off\r\nset \"OUT=%~dp0update-log.txt\"\r\n"
        "if exist \"%LOCALAPPDATA%\\Zag Loader Update Rehearsal\\Updates\\update.log\" (copy /y \"%LOCALAPPDATA%\\Zag Loader Update Rehearsal\\Updates\\update.log\" \"%OUT%\" >nul) else (echo No update log yet.> \"%OUT%\")\r\n"
        "echo Saved %OUT%\r\npause\r\n")
    (kit / "5 Tamper test package.cmd").write_text(
        "@echo off\r\ncd /d \"%~dp0feed\"\r\n"
        "if not exist ZagLoader-1.2.0-build.6-windows-x64.zip.original copy /y ZagLoader-1.2.0-build.6-windows-x64.zip ZagLoader-1.2.0-build.6-windows-x64.zip.original >nul\r\n"
        "if not exist ZagLoader-1.2.0-build.6-windows-x64-unsigned.exe.original copy /y ZagLoader-1.2.0-build.6-windows-x64-unsigned.exe ZagLoader-1.2.0-build.6-windows-x64-unsigned.exe.original >nul\r\n"
        "\"%~dp0tools\\python\\python.exe\" -I -B -c \"import sys;[open(p,'r+b').write(b'X') for p in sys.argv[1:]]\" ZagLoader-1.2.0-build.6-windows-x64.zip ZagLoader-1.2.0-build.6-windows-x64-unsigned.exe\r\n"
        "echo Both test packages are now damaged. Zag Loader must refuse them.\r\npause\r\n")
    (kit / "6 Restore test package.cmd").write_text(
        "@echo off\r\ncd /d \"%~dp0feed\"\r\n"
        "copy /y ZagLoader-1.2.0-build.6-windows-x64.zip.original ZagLoader-1.2.0-build.6-windows-x64.zip >nul\r\n"
        "copy /y ZagLoader-1.2.0-build.6-windows-x64-unsigned.exe.original ZagLoader-1.2.0-build.6-windows-x64-unsigned.exe >nul\r\n"
        "echo Test packages restored.\r\npause\r\n")
    shutil.copyfile(HERE / "Update-Rehearsal.md", kit / "README - Update rehearsal.md")
    manifest = []
    for path in sorted(kit.rglob("*")):
        if path.is_file():
            manifest.append(f"{hashlib.sha256(path.read_bytes()).hexdigest()}  {path.relative_to(kit).as_posix()}")
    (kit / "SHA256SUMS.txt").write_text("\n".join(manifest) + "\n")
    expires = json.loads(__import__("base64").b64decode(json.loads((kit / "feed" / "release.json").read_text())["payload"]))["expiresAt"]
    print(json.dumps({"kit": str(kit), "rehearsalKeyId": key_id, "feedExpires": expires}))


if __name__ == "__main__":
    main()
