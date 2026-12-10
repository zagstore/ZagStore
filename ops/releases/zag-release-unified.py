#!/usr/bin/env python3
"""Zag Store release tool: stable and beta releases, from a frozen IPA to production.

Classification (Stable or Beta: what the release is) is separate from the
channel (the signed manifest that delivers it). A stable release is published
to the stable and beta channels; a beta release to the beta channel only.
Names come from ops/releases/zag_release_identity.py.

    verify CHANNEL                      validate the published release a channel names
    create-release --ipa F --notes N    create the GitHub release (never a draft or rewrite)
    prepare --stage D --ipa F --notes N draft signed-manifest payloads at the live floors
    sign --stage D [--private-key K]    sign the drafts at deployment time, then verify them
    activate --stage D                  run the production activation over SSH (typed confirmation)
    publish-manifest --stage D CHANNEL  publish one signed manifest with an optimistic lock
    post-check --stage D                verify website, manifests, official source and GitHub

Legacy form, kept for existing runbooks: CHANNEL [--dry-run] verifies, and
without --dry-run also activates the release in production.

Nothing here restores a lower manifest sequence: recovery from a bad release
is a newer release or a renewal at a higher sequence.
"""
import argparse, base64, datetime as dt, hashlib, html, importlib.util, json, pathlib, plistlib, re, shlex, subprocess, sys, tempfile, zipfile

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey

ROOT = pathlib.Path(__file__).resolve().parents[2]
REPO = "zagstore/zag-store-releases"
KEY_ID = "zag-v2-2026-b"
PUBLIC_KEY = bytes.fromhex("97d3cdfae45c59280ad546bcd48f43bdb20b503cadc1d7c018b4a45893b3109b")
DEFAULT_PRIVATE_KEY = pathlib.Path.home() / "ZagStore-Keys/zag-v2-2026-b/zag-v2-2026-b.private.pem"
LIFETIME = dt.timedelta(days=6)          # existing convention; clients accept at most 7 days
WEBSITE = "https://zagstore.app"


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


signing = load("zag_signing", ROOT / "scripts/zag-sign-metadata-v2.py")
policy = load("zag_release_policy", ROOT / "ops/releases/zag-public-release-policy.py")
ids = load("zag_release_identity", ROOT / "ops/releases/zag_release_identity.py")


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def run(*args, **kw):
    return subprocess.run([str(a) for a in args], check=True, **kw)


def output(*args, **kw):
    return subprocess.check_output([str(a) for a in args], **kw)


def digest(path):
    with open(path, "rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def now():
    return dt.datetime.now(dt.timezone.utc).replace(microsecond=0)


def stamp(value):
    return value.isoformat().replace("+00:00", "Z")


# --- Signed manifests -----------------------------------------------------

def live_manifest(channel):
    """(blob sha, raw bytes) of releases/v2/CHANNEL.json on main, or (None, None)."""
    result = subprocess.run(["gh", "api", f"repos/{REPO}/contents/releases/v2/{channel}.json?ref=main"],
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if result.returncode != 0:
        require("404" in result.stderr or "Not Found" in result.stderr, "GitHub read failed: " + result.stderr.strip())
        return None, None
    record = json.loads(result.stdout)
    require(record["encoding"] == "base64" and re.fullmatch("[0-9a-f]{40}", record["sha"]), "Invalid GitHub content record")
    return record["sha"], base64.b64decode(record["content"])


def verify_envelope(raw, channel, at=None):
    envelope = signing.strict_json(raw)
    require(envelope["keyId"] == KEY_ID, "Untrusted signing key")
    payload = signing.verify(envelope, Ed25519PublicKey.from_public_bytes(PUBLIC_KEY), channel, now=at)
    release = ids.from_download_url(payload["version"], payload["build"], payload["ipaURL"])
    require(payload["ipaURL"] == release.download_url("zagorskey"), "Unexpected signed asset URL")
    require(release.deliverable_on(channel), f"A {release.classification} release is never published to the {channel} channel")
    return payload, release


def floor(channel):
    """The live sequence floor of a channel; 0 when none was ever published."""
    _, raw = live_manifest(channel)
    if raw is None:
        return 0, None
    # An expired live manifest still sets the floor clients have accepted;
    # its signature is checked as of its own publication time.
    envelope = signing.strict_json(raw)
    require(envelope["keyId"] == KEY_ID, "Untrusted signing key on the live manifest")
    claimed = json.loads(base64.b64decode(envelope["payload"], validate=True))
    at = dt.datetime.fromisoformat(claimed["publishedAt"].replace("Z", "+00:00")) + dt.timedelta(seconds=1)
    payload = signing.verify(envelope, Ed25519PublicKey.from_public_bytes(PUBLIC_KEY), channel, now=at)
    return payload["sequence"], payload


# --- GitHub release and IPA -------------------------------------------------

def github_release(release):
    record = json.loads(output("gh", "api", f"repos/{REPO}/releases/tags/{release.tag}"))
    require(record["draft"] is False and record["tag_name"] == release.tag, "Release missing or still a draft")
    require(record["prerelease"] is release.prerelease, f"GitHub prerelease must be {release.prerelease} for a {release.classification} release")
    require(record["name"] == release.title, f"GitHub release title must be {release.title!r}")
    return record


def release_asset(record, release, sha):
    assets = [a for a in record["assets"] if a["name"] == release.asset]
    require(len(assets) == 1, f"Expected exactly one {release.asset}")
    asset = assets[0]
    require(asset["state"] == "uploaded" and asset.get("digest") == f"sha256:{sha}", "GitHub asset digest mismatch")
    return asset


def inspect_ipa(path, sha=None):
    if sha:
        require(digest(path) == sha, "IPA checksum mismatch")
    with zipfile.ZipFile(path) as z:
        names = z.namelist()
        require(len(names) == len(set(names)), "Duplicate ZIP entries")
        apps = {n.split("/")[1] for n in names if n.startswith("Payload/") and len(n.split("/")) > 2 and n.split("/")[1].endswith(".app")}
        require(apps == {"Feather.app"}, "Unexpected application layout")
        info = plistlib.loads(z.read("Payload/Feather.app/Info.plist"))
        require(not any(n.endswith("/embedded.mobileprovision") for n in names), "IPA contains a provisioning profile")
        require(not any(n.endswith("/ZagInstallAttribution.json") for n in names), "IPA contains installation attribution")
        executable = z.read("Payload/Feather.app/" + info["CFBundleExecutable"])
    require(b"ZAG-FIRST-LAUNCH-TEST-BUILD-NOT-FOR-RELEASE" not in executable, "Test executable rejected")
    require(b"https://zagstore.app/api/zag/v1/first-launch" in executable, "Production attribution endpoint missing")
    require(info["CFBundleIdentifier"] == "app.zagstore.ios", "Bundle identifier mismatch")
    return info


def identity_of(info, beta):
    return ids.from_ipa_info(info, beta)


def policy_gate(release, info, sha, name, payload, previous=None, record=None, report_only=False):
    number = release.beta if not release.is_stable else int(release.build)
    failures, warnings, notes = policy.evaluate(number, info, sha, name, payload, previous=previous, github_release=record,
                                                exceptions=policy.load_exceptions(policy.DEFAULT_EXCEPTIONS),
                                                release=release.classification)
    for line in notes + warnings:
        print("NOTE:", line)
    if report_only:
        # An existing publication is reported, not rejected: the gate
        # applies to new releases (prepare), and Beta 9 predates it.
        for line in failures:
            print("POLICY (published before this gate):", line)
        return
    require(not failures, "Public release policy: " + "; ".join(failures))


# --- Commands ----------------------------------------------------------------

def cmd_verify(args):
    channel = args.channel
    _, raw = live_manifest(channel)
    require(raw is not None, f"No {channel} manifest is published")
    payload, release = verify_envelope(raw, channel)
    print(f"PASS: signed {channel} manifest, sequence {payload['sequence']}: {release.label} ({release.build}), expires {payload['expiresAt']}")
    record = github_release(release)
    asset = release_asset(record, release, payload["sha256"])
    with tempfile.TemporaryDirectory(prefix="zag-release-") as tmp:
        run("gh", "release", "download", release.tag, "--repo", REPO, "--pattern", release.asset, "--dir", tmp)
        ipa = pathlib.Path(tmp) / release.asset
        require(ipa.stat().st_size == asset["size"], "IPA size mismatch")
        info = inspect_ipa(ipa, payload["sha256"])
    require(identity_of(info, release.beta) == release, "IPA identity differs from the signed release")
    require((info["CFBundleShortVersionString"], str(info["CFBundleVersion"]), info["MinimumOSVersion"]) ==
            (payload["version"], payload["build"], payload["minimumIOSVersion"]), "IPA metadata mismatch")
    policy_gate(release, info, payload["sha256"], release.asset, payload, record=record, report_only=True)
    print(f"PASS: GitHub release {release.tag}, asset and IPA identity")
    return payload, release, record


def cmd_create_release(args):
    ipa = pathlib.Path(args.ipa)
    info = inspect_ipa(ipa)
    release = identity_of(info, args.beta)
    require(ipa.name == release.asset, f"Publish the frozen IPA under its public name {release.asset}")
    notes = pathlib.Path(args.notes).read_text()
    # The GitHub body may recount earlier betas; the signed in-app notes are
    # held to the release policy by prepare.
    require(release.version in notes and "internal build" not in notes.lower(), "Release notes do not name the release")
    existing = subprocess.run(["gh", "api", f"repos/{REPO}/releases/tags/{release.tag}"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    require(existing.returncode != 0, f"{release.tag} already exists; releases are never rewritten")
    sha = digest(ipa)
    checksum = ipa.with_name(ipa.name + ".sha256")
    checksum.write_text(f"{sha}  {ipa.name}\n")
    command = ["gh", "release", "create", release.tag, str(ipa), str(checksum), "--repo", REPO, "--target", "main",
               "--title", release.title, "--notes-file", args.notes]
    command += ["--prerelease"] if release.prerelease else ["--latest"]
    print("$", shlex.join(command))
    if args.dry_run:
        print("Dry run: nothing created."); return
    require(input(f"Type CREATE {release.tag} to publish the GitHub release: ").strip() == f"CREATE {release.tag}", "Cancelled")
    run(*command)
    record = github_release(release)
    release_asset(record, release, sha)
    print(f"PASS: GitHub release {release.tag} published at {record['published_at']}")


def cmd_prepare(args):
    stage = pathlib.Path(args.stage); stage.mkdir(mode=0o700, parents=True, exist_ok=True)
    ipa = pathlib.Path(args.ipa)
    info = inspect_ipa(ipa)
    release = identity_of(info, args.beta)
    require(ipa.name == release.asset, f"Prepare from the frozen IPA under its public name {release.asset}")
    sha = digest(ipa)
    notes = pathlib.Path(args.notes).read_text().strip()
    published = now()
    expires = published + dt.timedelta(days=args.lifetime_days)
    require(dt.timedelta(0) < expires - published <= dt.timedelta(days=7), "Clients accept at most a seven-day window")
    channels = ["stable", "beta"] if release.is_stable else ["beta"]
    plan = {"release": release.tag, "sha256": sha, "ipa": str(ipa.resolve()), "channels": {}}
    for channel in channels:
        blob, raw = live_manifest(channel)
        sequence, previous = floor(channel)
        payload = {
            "schema": 2, "appId": "app.zagstore.ios", "channel": channel, "sequence": sequence + 1,
            "version": release.version, "build": release.build, "minimumIOSVersion": info["MinimumOSVersion"],
            "ipaURL": release.download_url("zagorskey"), "sha256": sha, "releaseNotes": notes,
            "publishedAt": stamp(published), "expiresAt": stamp(expires),
        }
        signing.validate_payload(payload)
        policy_gate(release, info, sha, ipa.name, payload, previous=previous)
        (stage / f"{channel}.payload.json").write_text(json.dumps(payload, indent=2) + "\n")
        plan["channels"][channel] = {"sequence": payload["sequence"], "liveFloor": sequence, "liveBlob": blob,
                                     "liveSHA256": hashlib.sha256(raw).hexdigest() if raw else None}
        print(f"PASS: {channel} draft, sequence {sequence} -> {payload['sequence']}, valid {payload['publishedAt']} to {payload['expiresAt']}")
    (stage / "plan.json").write_text(json.dumps(plan, indent=2) + "\n")


def cmd_sign(args):
    stage = pathlib.Path(args.stage); plan = json.loads((stage / "plan.json").read_text())
    for channel, entry in plan["channels"].items():
        payload_file, out = stage / f"{channel}.payload.json", stage / f"{channel}.json"
        payload = json.loads(payload_file.read_text())
        require(dt.datetime.fromisoformat(payload["publishedAt"].replace("Z", "+00:00")) > now() - dt.timedelta(minutes=30),
                "Draft is older than 30 minutes; prepare again so the full validity window is kept")
        sequence, _ = floor(channel)
        require(sequence == entry["liveFloor"], f"The live {channel} floor moved from {entry['liveFloor']} to {sequence}; prepare again")
        run(sys.executable, ROOT / "scripts/zag-sign-metadata-v2.py", "sign", "--payload", payload_file,
            "--private-key", args.private_key, "--key-id", KEY_ID, "--output", out)
        signed, _ = verify_envelope(out.read_bytes(), channel)
        require(signed == payload, "Signed payload differs from the draft")
        print(f"PASS: {channel} sequence {signed['sequence']} signed and verified with the trusted public key")


def cmd_activate(args):
    stage = pathlib.Path(args.stage); plan = json.loads((stage / "plan.json").read_text())
    ipa = pathlib.Path(plan["ipa"]); info = inspect_ipa(ipa, plan["sha256"])
    release = identity_of(info, args.beta)
    record = github_release(release); release_asset(record, release, plan["sha256"])
    remote = output("ssh", "zagstore", "mktemp -d /tmp/zag-release.XXXXXXXX").decode().strip()
    require(re.fullmatch(r"/tmp/zag-release\.[A-Za-z0-9]+", remote), "Unexpected remote stage")
    try:
        run("scp", ROOT / "ops/releases/zag-production-activate.py", f"zagstore:{remote}/activate.py")
        run("scp", ipa, f"zagstore:{remote}/{release.asset}")
        base = ["python3", "-I", "-B", f"{remote}/activate.py"]
        common = ["--ipa", f"{remote}/{release.asset}", "--version", release.version, "--build", release.build,
                  "--classification", release.classification, "--minimum-ios", info["MinimumOSVersion"], "--released", record["published_at"]]
        if release.beta: common += ["--beta", str(release.beta)]
        for mode in ("check", "apply"):
            run("ssh", "-tt", "zagstore", "sudo -v && sudo -n " + shlex.join(base + [mode] + common))
    finally:
        run("ssh", "zagstore", "rm -f -- " + shlex.quote(f"{remote}/activate.py") + " " + shlex.quote(f"{remote}/{release.asset}") + " && rmdir -- " + shlex.quote(remote))


def cmd_publish_manifest(args):
    stage = pathlib.Path(args.stage); plan = json.loads((stage / "plan.json").read_text()); channel = args.channel
    entry = plan["channels"][channel]
    raw = (stage / f"{channel}.json").read_bytes()
    payload, release = verify_envelope(raw, channel)
    record = github_release(release); release_asset(record, release, payload["sha256"])
    blob, live = live_manifest(channel)
    if live == raw:
        print(f"PASS: the exact {channel} manifest is already published"); return
    # Optimistic lock: the file must be exactly what prepare saw.
    require(blob == entry["liveBlob"] and (hashlib.sha256(live).hexdigest() if live else None) == entry["liveSHA256"],
            f"The live {channel} manifest changed since prepare; refusing to overwrite")
    sequence, _ = floor(channel)
    require(payload["sequence"] > sequence, f"Sequence {payload['sequence']} does not exceed the live floor {sequence}")
    request = {"message": f"Publish {release.label} signed update metadata ({channel} sequence {payload['sequence']})",
               "content": base64.b64encode(raw).decode(), "branch": "main"}
    if blob:
        request["sha"] = blob
    if not args.yes:
        require(input(f"Type PUBLISH {channel.upper()} {payload['sequence']} to publish: ").strip() == f"PUBLISH {channel.upper()} {payload['sequence']}", "Cancelled")
    result = json.loads(output("gh", "api", "--method", "PUT", f"repos/{REPO}/contents/releases/v2/{channel}.json", "--input", "-", input=json.dumps(request).encode()))
    print("Manifest commit:", result["commit"]["sha"])
    _, published = live_manifest(channel)
    require(published == raw, "Published manifest bytes mismatch")
    print(f"PASS: {channel} sequence {payload['sequence']} published and verified")


def cmd_post_check(args):
    stage = pathlib.Path(args.stage); plan = json.loads((stage / "plan.json").read_text())
    for channel in plan["channels"]:
        _, raw = live_manifest(channel)
        require(raw == (stage / f"{channel}.json").read_bytes(), f"Live {channel} manifest is not the staged one")
        payload, release = verify_envelope(raw, channel)
        print(f"PASS: {channel} manifest sequence {payload['sequence']} live")
    page = output("curl", "--fail", "--silent", "--show-error", "--location", "--max-time", "45",
                  f"{WEBSITE}/install/?release-check={plan['sha256'][:16]}").decode()
    text = " ".join(html.unescape(re.sub(r"<[^>]*>", " ", page)).split())
    served = f"{release.label} Build {release.build} "
    if release.is_stable:
        require(served in text, f"Installation page does not show {release.label}, Build {release.build}")
        print(f"PASS: installation page shows {release.label}, Build {release.build}")
    source = json.loads(output("curl", "--fail", "--silent", "--show-error", "--max-time", "30", f"{WEBSITE}/repo.json"))
    newest = source["apps"][0]["versions"][0]
    if release.is_stable:
        require((newest["version"], newest["buildVersion"], newest["sha256"], newest["downloadURL"]) ==
                (release.version, release.build, plan["sha256"], release.download_url("zagstore")),
                "Official source does not list the release yet (the sync runs every five minutes)")
        print("PASS: official source lists", release.label)
    print("PASS: post-deployment checks")


def main():
    argv = sys.argv[1:]
    if argv and argv[0] in ("stable", "beta"):
        # Legacy form: CHANNEL [--dry-run]
        legacy = argparse.ArgumentParser(); legacy.add_argument("channel", choices=["stable", "beta"]); legacy.add_argument("--dry-run", action="store_true")
        a = legacy.parse_args(argv)
        cmd_verify(a)
        if a.dry_run:
            print("SUCCESS: Dry run passed. No server changes."); return
        print("Activation now goes through: prepare, sign, activate, publish-manifest (see README).")
        return
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    p = sub.add_parser("verify"); p.add_argument("channel", choices=["stable", "beta"]); p.set_defaults(func=cmd_verify)
    p = sub.add_parser("create-release"); p.add_argument("--ipa", required=True); p.add_argument("--notes", required=True); p.add_argument("--beta", type=int); p.add_argument("--dry-run", action="store_true"); p.set_defaults(func=cmd_create_release)
    p = sub.add_parser("prepare"); p.add_argument("--stage", required=True); p.add_argument("--ipa", required=True); p.add_argument("--notes", required=True); p.add_argument("--beta", type=int); p.add_argument("--lifetime-days", type=float, default=LIFETIME.days); p.set_defaults(func=cmd_prepare)
    p = sub.add_parser("sign"); p.add_argument("--stage", required=True); p.add_argument("--private-key", type=pathlib.Path, default=DEFAULT_PRIVATE_KEY); p.set_defaults(func=cmd_sign)
    p = sub.add_parser("activate"); p.add_argument("--stage", required=True); p.add_argument("--beta", type=int); p.set_defaults(func=cmd_activate)
    p = sub.add_parser("publish-manifest"); p.add_argument("--stage", required=True); p.add_argument("channel", choices=["stable", "beta"]); p.add_argument("--yes", action="store_true"); p.set_defaults(func=cmd_publish_manifest)
    p = sub.add_parser("post-check"); p.add_argument("--stage", required=True); p.set_defaults(func=cmd_post_check)
    args = parser.parse_args(argv)
    args.func(args)


if __name__ == "__main__":
    main()
