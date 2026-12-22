#!/usr/bin/env python3
"""Independent recovery: renew the expired 1.1.0 Beta 2 (Build 15) manifests.

Renewal only: the live beta.json and beta-vpn.json are copied field for field
(version, build, SHA-256, asset URLs, notes) with a higher shared sequence and
a fresh seven-day window. Both are signed with the existing production key
(zag-v2-2026-b, passphrase prompted) and verified with the trusted public key.
Nothing is published: the signed files are written to the stage directory.

Usage (release venv): prepare-beta2-renewal.py STAGE [--sign]
"""
import argparse, base64, datetime as dt, importlib.util, json, pathlib, subprocess, sys

ROOT = pathlib.Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location("unified", ROOT / "ops/releases/zag-release-unified.py")
u = importlib.util.module_from_spec(spec); sys.modules["unified"] = u; spec.loader.exec_module(u)
KEY = pathlib.Path.home() / "ZagStore-Keys/zag-v2-2026-b/zag-v2-2026-b.private.pem"


def main():
    a = argparse.ArgumentParser(); a.add_argument("stage", type=pathlib.Path); a.add_argument("--sign", action="store_true")
    args = a.parse_args()
    stage = args.stage; stage.mkdir(mode=0o700, parents=True, exist_ok=True)
    parent = u.release_head()
    blob, raw = u.live_manifest("beta", parent)
    vblob, vraw = u.live_manifest("beta-vpn", parent)
    u.require(raw and vraw, "Both live Beta manifests are required")
    primary = json.loads(base64.b64decode(json.loads(raw)["payload"]))
    vpn = json.loads(base64.b64decode(json.loads(vraw)["payload"]))
    u.require((primary["version"], primary["build"]) == ("1.1.0", "15"), "Live beta.json is not 1.1.0 Build 15; nothing to renew")
    u.verify_vpn_payload(primary, vpn)
    for c in u.COMPANIONS[1:]:
        u.require(u.live_manifest("beta" + c, parent)[1] is None, f"beta{c}.json exists; renew every configuration together")
    published = dt.datetime.now(dt.timezone.utc).replace(microsecond=0)
    renewed = {**primary, "sequence": max(primary["sequence"], vpn["sequence"]) + 1,
               "publishedAt": u.stamp(published), "expiresAt": u.stamp(published + dt.timedelta(days=7))}
    u.signing.validate_payload(renewed)
    companion = u.make_vpn_payload(renewed, vpn["sha256"])
    for k in ("version", "build", "sha256", "ipaURL", "releaseNotes", "minimumIOSVersion", "appId", "channel"):
        u.require(renewed[k] == primary[k] and companion[k] == vpn[k], f"Renewal changed {k}")
    (stage / "beta.payload.json").write_text(json.dumps(renewed, indent=2) + "\n")
    (stage / "beta-vpn.payload.json").write_text(json.dumps(companion, indent=2) + "\n")
    (stage / "live-snapshot.json").write_text(json.dumps({"parent": parent, "betaBlob": blob, "betaVPNBlob": vblob,
        "betaSHA256": u.snapshot_digest(raw), "betaVPNSHA256": u.snapshot_digest(vraw)}, indent=2) + "\n")
    print(f"PASS: renewal drafts, sequence {primary['sequence']} -> {renewed['sequence']}, valid {renewed['publishedAt']} to {renewed['expiresAt']}")
    if not args.sign:
        print("Drafts only. Rerun with --sign to sign (passphrase prompt)."); return
    for name in ("beta", "beta-vpn"):
        subprocess.run([sys.executable, ROOT / "scripts/zag-sign-metadata-v2.py", "sign", "--payload", stage / f"{name}.payload.json",
                        "--private-key", KEY, "--key-id", u.KEY_ID, "--output", stage / f"{name}.json"], check=True)
    signed, _ = u.verify_envelope((stage / "beta.json").read_bytes(), "beta")
    u.require(signed == renewed, "Signed beta payload differs")
    u.require(u.verify_vpn_envelope((stage / "beta-vpn.json").read_bytes(), signed) == companion, "Signed VPN payload differs")
    print(f"PASS: both manifests signed and verified (sequence {signed['sequence']}); not published")
    print(f"Publish (after approval): commit {stage}/beta.json and beta-vpn.json to releases/v2/ together in one commit.")


if __name__ == "__main__":
    main()
