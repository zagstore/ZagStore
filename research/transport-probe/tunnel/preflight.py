#!/usr/bin/env python3
"""Read-only provisioning preflight; no signing or entitlement alteration."""
import argparse
import datetime
import plistlib
import subprocess
import sys

BASE = "app.zagstore.research.transportprobe"
NE = "com.apple.developer.networking.networkextension"

def decode(path, ca_file):
    # Verify CMS integrity and chain with explicitly supplied trusted Apple CAs.
    p = subprocess.run(
        ["openssl", "cms", "-verify", "-inform", "DER", "-in", path,
         "-CAfile", ca_file, "-purpose", "any"], capture_output=True, check=False)
    if p.returncode:
        raise ValueError("profile CMS signature or trust-chain verification failed")
    return plistlib.loads(p.stdout)

def validate_pair(app, extension, now):
    teams = []
    prefixes = []
    for profile, bundle in [(app, BASE), (extension, BASE + ".Tunnel")]:
        e = profile.get("Entitlements", {})
        team = profile.get("TeamIdentifier", [])
        prefix = profile.get("ApplicationIdentifierPrefix", [])
        if len(team) != 1 or len(prefix) != 1:
            raise ValueError("profile requires a single team and App ID prefix")
        if e.get("com.apple.developer.team-identifier") != team[0]:
            raise ValueError("profile team entitlement mismatch")
        if e.get("application-identifier") != prefix[0] + "." + bundle:
            raise ValueError("profile does not authorise exact bundle: " + bundle)
        if "packet-tunnel-provider" not in e.get(NE, []):
            raise ValueError("packet tunnel capability missing for " + bundle)
        if not profile.get("ProvisionedDevices"):
            raise ValueError("device-specific development/ad hoc profile required")
        expiry = profile.get("ExpirationDate")
        if not isinstance(expiry, datetime.datetime) or expiry <= now:
            raise ValueError("expired or missing profile expiration")
        teams.append(team[0])
        prefixes.append(prefix[0])
    if teams[0] != teams[1] or prefixes[0] != prefixes[1]:
        raise ValueError("profiles must use the same team and App ID prefix")
    if not set(app["ProvisionedDevices"]) & set(extension["ProvisionedDevices"]):
        raise ValueError("profiles have no common authorised device")
    if not set(app.get("DeveloperCertificates", [])) & set(extension.get("DeveloperCertificates", [])):
        raise ValueError("profiles have no common authorised signing certificate")

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("app_profile")
    p.add_argument("extension_profile")
    p.add_argument("--apple-ca-file", required=True, help="trusted Apple CA bundle, PEM")
    a = p.parse_args()
    try:
        app = decode(a.app_profile, a.apple_ca_file)
        extension = decode(a.extension_profile, a.apple_ca_file)
        validate_pair(app, extension, datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None))
    except (ValueError, OSError, plistlib.InvalidFileException) as exc:
        print("STOP:", exc, file=sys.stderr)
        return 1
    print("PASS: profiles match both exact bundle IDs, capability, team, common device and certificate")
    print("This is preflight only; signing identity, code signatures and target device still require validation.")
    return 0

if __name__ == "__main__":
    sys.exit(main())
