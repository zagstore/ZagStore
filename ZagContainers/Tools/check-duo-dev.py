"""Check a cached Xcode 27.2 dev Store app and its build log without building or signing."""
import argparse
import plistlib
import re
import subprocess
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("app", type=Path)
parser.add_argument("log", type=Path)
args = parser.parse_args()


def require(condition, message):
    if not condition:
        raise SystemExit(message)


info = plistlib.loads((args.app / "Info.plist").read_bytes())
require(info["CFBundleIdentifier"] == "app.zagstore.containers.storedev", "Expected isolated Store")
require(info["MinimumOSVersion"] == "16.4", "Deployment target changed")
log = args.log.read_text(errors="replace")
require("** BUILD SUCCEEDED **" in log, "Missing successful build")
commands = [line for line in log.splitlines()
            if "builtin-Swift-Compilation --" in line and "-module-name Feather " in line]
require(commands, "Missing Feather compiler invocation")
compiled = [line for line in log.splitlines() if line.startswith("SwiftCompile normal arm64")]
for unit in ("ZagContainerRefresh", "ZagContainerSecurity", "ZagContainerStyle", "ZagFoldableDisplay"):
    require(any(unit + ".swift" in line for line in compiled), f"Missing ARM64 compile evidence for {unit}")
print("PASS: dev identity, deployment target and integrated ARM64 sources")
require(re.fullmatch(r"272\d", info["DTXcode"]) and re.fullmatch(r"iphoneos27\.2(?:\.\d+)?", info["DTSDKName"]),
        f"Requires Xcode 27.2 and iOS SDK 27.2. Found {info['DTXcode']} and {info['DTSDKName']}")
binary = args.app / info["CFBundleExecutable"]
build = subprocess.check_output(["xcrun", "vtool", "-show-build", str(binary)], text=True)
versions = re.findall(r"^\s*sdk\s+(\d+\.\d+)", build, re.MULTILINE)
require(versions and all(v == "27.2" for v in versions), "Mach-O SDK mismatch")
for flag in ("ZAG_FOLDABLE_SDK", "ZAG_ZSIGN_STRICT", "ZAG_APPLE_BRIDGE"):
    require(all(re.search(r"(?:^|\s)-D\s*" + flag + r"\b", c) for c in commands), f"Missing {flag}")
print("PASS: Xcode 27.2 native Duo compilation. Physical layout verification remains pending.")
