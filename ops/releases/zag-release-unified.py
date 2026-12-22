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

def live_manifest(channel, ref="main"):
    """(blob sha, raw bytes) of releases/v2/CHANNEL.json on main, or (None, None)."""
    result = subprocess.run(["gh", "api", f"repos/{REPO}/contents/releases/v2/{channel}.json?ref={ref}"],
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
    return floor_from_raw(raw, channel)


def floor_from_raw(raw, channel):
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



# --- Configuration companions (Zag VPN, Containers, Containers + VPN) -------
# One release, one sequence, the same notes and timestamps; each companion
# names its own asset: <primary>.ipa -> <primary><suffix>.ipa.

COMPANIONS = ("-vpn", "-containers", "-containers-vpn")
LABELS = {"-vpn": "Zag VPN", "-containers": "Containers", "-containers-vpn": "Containers + VPN"}


def verify_release_pair(primary, companion):
    validator = load(
        "zag_vpn_release_pair",
        ROOT / "scripts/zag_vpn_release_pair.py"
    )
    validator.verify_pair(primary, companion)


def verify_release_set(primary, companions):
    """companions: {suffix: Path}. VPN alone keeps the established pair rule;
    the Containers configurations are only ever published as the full set."""
    require(set(companions) in ({"-vpn"}, set(COMPANIONS)), "Publish Zag VPN alone or all three companions")
    if set(companions) == {"-vpn"}:
        return verify_release_pair(primary, companions["-vpn"])
    validator = load("zag_release_configurations", ROOT / "scripts/zag_release_configurations.py")
    validator.verify(primary, companions["-vpn"], companions["-containers"], companions["-containers-vpn"])


def companion_asset_name(release, suffix):
    require(suffix in COMPANIONS, "Unknown configuration")
    return release.asset.removesuffix(".ipa") + suffix + ".ipa"


def vpn_asset_name(release):
    return companion_asset_name(release, "-vpn")


def make_companion_payload(primary, sha, suffix):
    require(suffix in COMPANIONS, "Unknown configuration")
    require(primary["ipaURL"].endswith(".ipa"), "Invalid primary IPA URL")
    companion = {
        **primary,
        "ipaURL": primary["ipaURL"].removesuffix(".ipa") + suffix + ".ipa",
        "sha256": sha
    }
    signing.validate_payload(companion)
    require(sha != primary["sha256"], "Identical edition checksums")
    return companion


def make_vpn_payload(primary, sha):
    return make_companion_payload(primary, sha, "-vpn")


def verify_companion_payload(primary, companion, suffix):
    require(
        companion == make_companion_payload(primary, companion["sha256"], suffix),
        f"{LABELS[suffix]} metadata does not belong to the exact primary release"
    )


def verify_vpn_payload(primary, companion):
    verify_companion_payload(primary, companion, "-vpn")


def verify_companion_envelope(raw, primary, suffix):
    envelope = signing.strict_json(raw)
    require(envelope["keyId"] == KEY_ID, f"Untrusted {LABELS[suffix]} signing key")
    payload = signing.verify(
        envelope,
        Ed25519PublicKey.from_public_bytes(PUBLIC_KEY),
        primary["channel"]
    )
    verify_companion_payload(primary, payload, suffix)
    return payload


def verify_vpn_envelope(raw, primary):
    return verify_companion_envelope(raw, primary, "-vpn")


def require_companion_asset(record, release, sha, suffix):
    name = companion_asset_name(release, suffix)
    assets = [a for a in record["assets"] if a["name"] == name]
    require(len(assets) == 1, f"Expected exactly one {name}")
    require(
        assets[0]["state"] == "uploaded"
        and assets[0].get("digest") == f"sha256:{sha}",
        f"{LABELS[suffix]} GitHub asset digest mismatch"
    )


def require_vpn_asset(record, release, sha):
    require_companion_asset(record, release, sha, "-vpn")


def companion_ipas(args, release):
    """The companion IPAs named on the command line, checked by name."""
    found = {}
    for suffix, value in (("-vpn", args.vpn_ipa), ("-containers", args.containers_ipa),
                          ("-containers-vpn", args.containers_vpn_ipa)):
        if value:
            path = pathlib.Path(value)
            require(path.name == companion_asset_name(release, suffix), f"Incorrect {LABELS[suffix]} asset name")
            inspect_ipa(path)
            found[suffix] = path
    return found


def api_json(method, path, data=None):
    command = ["gh", "api", "--method", method, path]
    if data is not None:
        command += ["--input", "-"]
        return json.loads(output(*command, input=json.dumps(data).encode()))
    return json.loads(output(*command))


def release_head():
    return api_json(
        "GET", f"repos/{REPO}/git/ref/heads/main"
    )["object"]["sha"]


def snapshot_digest(raw):
    return hashlib.sha256(raw).hexdigest() if raw is not None else None


def require_snapshot(blob, raw, expected_blob, expected_sha):
    require(
        blob == expected_blob and snapshot_digest(raw) == expected_sha,
        "Live manifest changed since preparation"
    )


def publish_atomic_set(parent, channel, files):
    """Create every manifest of the release in one commit; never force-update main.
    files: [(name, bytes)] such as [("beta", ...), ("beta-vpn", ...)]."""
    commit = api_json(
        "GET", f"repos/{REPO}/git/commits/{parent}"
    )

    tree_entries = []

    for name, content in files:
        blob = api_json(
            "POST", f"repos/{REPO}/git/blobs",
            {
                "content": base64.b64encode(content).decode(),
                "encoding": "base64"
            }
        )

        tree_entries.append({
            "path": f"releases/v2/{name}.json",
            "mode": "100644",
            "type": "blob",
            "sha": blob["sha"]
        })

    tree = api_json(
        "POST", f"repos/{REPO}/git/trees",
        {
            "base_tree": commit["tree"]["sha"],
            "tree": tree_entries
        }
    )

    successor = api_json(
        "POST", f"repos/{REPO}/git/commits",
        {
            "message": f"Publish {channel} release metadata for every configuration ({', '.join(n for n, _ in files)})",
            "tree": tree["sha"],
            "parents": [parent]
        }
    )

    # A concurrent commit causes this non-force update to fail.
    api_json(
        "PATCH", f"repos/{REPO}/git/refs/heads/main",
        {"sha": successor["sha"], "force": False}
    )

    return successor["sha"]


def publish_atomic_pair(parent, channel, primary, companion):
    return publish_atomic_set(parent, channel, [(channel, primary), (channel + "-vpn", companion)])


def publish_paired_manifest(args, stage, plan):
    channel = args.channel
    entry = plan["channels"][channel]
    suffixes = list(plan["companions"])

    raw = (stage / f"{channel}.json").read_bytes()
    payload, release = verify_envelope(raw, channel)
    staged = {s: (stage / f"{channel}{s}.json").read_bytes() for s in suffixes}
    signed = {s: verify_companion_envelope(staged[s], payload, s) for s in suffixes}

    primary_ipa = pathlib.Path(plan["ipa"])
    inspect_ipa(primary_ipa, plan["sha256"])
    ipas = {}
    for s in suffixes:
        ipas[s] = pathlib.Path(plan["companions"][s]["ipa"])
        inspect_ipa(ipas[s], plan["companions"][s]["sha256"])
        require(signed[s]["sha256"] == plan["companions"][s]["sha256"], f"{LABELS[s]} digest mismatch")
    verify_release_set(primary_ipa, ipas)
    require(payload["sha256"] == plan["sha256"], "Primary digest mismatch")

    record = github_release(release)
    release_asset(record, release, payload["sha256"])
    for s in suffixes:
        require_companion_asset(record, release, signed[s]["sha256"], s)

    parent = release_head()
    blob, live = live_manifest(channel, parent)
    lives = {s: live_manifest(channel + s, parent) for s in suffixes}

    if live == raw and all(lives[s][1] == staged[s] for s in suffixes):
        print("PASS: Exact signed release set already published")
        return

    require_snapshot(blob, live, entry["liveBlob"], entry["liveSHA256"])
    for s in suffixes:
        require_snapshot(lives[s][0], lives[s][1], entry["companions"][s]["liveBlob"], entry["companions"][s]["liveSHA256"])

    current, previous = floor_from_raw(live, channel)
    floors = {s: floor_from_raw(lives[s][1], channel) for s in suffixes}
    require(
        payload["sequence"] > max([current] + [f[0] for f in floors.values()]),
        "Manifest sequence must exceed every live floor"
    )

    policy_gate(
        release, inspect_ipa(primary_ipa), payload["sha256"],
        primary_ipa.name, payload, previous=previous
    )

    for s in suffixes:
        previous_companion = floors[s][1]
        if previous_companion:
            same = (previous_companion["version"], previous_companion["build"]) == (signed[s]["version"], signed[s]["build"])
            require(not same or previous_companion["sha256"] == signed[s]["sha256"],
                    f"Cannot replace a published {LABELS[s]} binary")
            if not same:
                require(policy.client_offers(previous_companion["version"], previous_companion["build"],
                                             signed[s]["version"], signed[s]["build"]),
                        f"{LABELS[s]} downgrade rejected")

    confirmation = f"PUBLISH {channel.upper()} SET {payload['sequence']}"

    if not args.yes:
        require(
            input(f"Type {confirmation} to publish {1 + len(suffixes)} manifests: ").strip()
            == confirmation,
            "Cancelled"
        )

    require(release_head() == parent, "Release repository changed")

    revision = publish_atomic_set(parent, channel, [(channel, raw)] + [(channel + s, staged[s]) for s in suffixes])

    require(
        live_manifest(channel)[1] == raw
        and all(live_manifest(channel + s)[1] == staged[s] for s in suffixes),
        "Live signed release set differs from staged metadata"
    )

    print("PASS: Every signed manifest published atomically:", revision)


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
    companions = companion_ipas(args, release)
    if companions:
        verify_release_set(ipa, companions)
    companion_shas = {}
    for suffix, path in companions.items():
        companion_shas[suffix] = digest(path)
        checksum_file = path.with_name(path.name + ".sha256")
        checksum_file.write_text(f"{companion_shas[suffix]}  {path.name}\n")
        command += [str(path), str(checksum_file)]

    command += ["--prerelease"] if release.prerelease else ["--latest"]
    print("$", shlex.join(command))
    if args.dry_run:
        print("Dry run: nothing created."); return
    require(input(f"Type CREATE {release.tag} to publish the GitHub release: ").strip() == f"CREATE {release.tag}", "Cancelled")
    run(*command)
    record = github_release(release)
    release_asset(record, release, sha)
    for suffix, sha_value in companion_shas.items():
        require_companion_asset(record, release, sha_value, suffix)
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
    companions = companion_ipas(args, release)
    if companions:
        verify_release_set(ipa, companions)
        plan["companions"] = {suffix: {"ipa": str(path.resolve()), "sha256": digest(path)}
                              for suffix, path in companions.items()}

    parent = release_head()

    for channel in channels:
        blob, raw = live_manifest(channel, parent)
        sequence, previous = floor_from_raw(raw, channel)

        live_companions = {}
        for suffix in COMPANIONS:
            c_blob, c_raw = live_manifest(channel + suffix, parent)
            c_sequence, c_previous = floor_from_raw(c_raw, channel)
            live_companions[suffix] = (c_blob, c_raw, c_sequence, c_previous)
            require(suffix in companions or c_raw is None,
                    f"This channel already has a {LABELS[suffix]} edition; renew or update every published configuration")

        next_sequence = max([sequence] + [v[2] for v in live_companions.values()]) + 1
        payload = {
            "schema": 2, "appId": "app.zagstore.ios", "channel": channel, "sequence": next_sequence,
            "version": release.version, "build": release.build, "minimumIOSVersion": info["MinimumOSVersion"],
            "ipaURL": release.download_url("zagorskey"), "sha256": sha, "releaseNotes": notes,
            "publishedAt": stamp(published), "expiresAt": stamp(expires),
        }
        signing.validate_payload(payload)
        policy_gate(release, info, sha, ipa.name, payload, previous=previous)
        (stage / f"{channel}.payload.json").write_text(json.dumps(payload, indent=2) + "\n")
        plan["channels"][channel] = {"sequence": payload["sequence"], "liveFloor": sequence, "liveBlob": blob,
                                     "liveSHA256": hashlib.sha256(raw).hexdigest() if raw else None}
        if companions:
            plan["channels"][channel]["companions"] = {}
        for suffix in companions:
            c_blob, c_raw, c_sequence, c_previous = live_companions[suffix]
            companion = make_companion_payload(payload, plan["companions"][suffix]["sha256"], suffix)
            if c_previous:
                same = (c_previous["version"], c_previous["build"]) == (companion["version"], companion["build"])
                require(not same or c_previous["sha256"] == companion["sha256"],
                        f"Cannot replace a published {LABELS[suffix]} binary")
                if not same:
                    require(policy.client_offers(c_previous["version"], c_previous["build"],
                                                 companion["version"], companion["build"]),
                            f"{LABELS[suffix]} downgrade rejected")
            (stage / f"{channel}{suffix}.payload.json").write_text(json.dumps(companion, indent=2) + "\n")
            plan["channels"][channel]["companions"][suffix] = {
                "liveFloor": c_sequence, "liveBlob": c_blob, "liveSHA256": snapshot_digest(c_raw)}
            print(f"PASS: {channel} {LABELS[suffix]} companion sequence {next_sequence}")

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

        for suffix in plan.get("companions", {}):
            c_entry = entry["companions"][suffix]
            c_blob, c_live = live_manifest(channel + suffix)
            require_snapshot(c_blob, c_live, c_entry["liveBlob"], c_entry["liveSHA256"])
            c_file = stage / f"{channel}{suffix}.payload.json"
            c_out = stage / f"{channel}{suffix}.json"
            companion = json.loads(c_file.read_text())
            verify_companion_payload(payload, companion, suffix)
            require(companion["sha256"] == plan["companions"][suffix]["sha256"],
                    f"{LABELS[suffix]} candidate checksum mismatch")
            run(sys.executable, ROOT / "scripts/zag-sign-metadata-v2.py", "sign", "--payload", c_file,
                "--private-key", args.private_key, "--key-id", KEY_ID, "--output", c_out)
            verified = verify_companion_envelope(c_out.read_bytes(), signed, suffix)
            require(verified == companion, f"Signed {LABELS[suffix]} payload mismatch")
            print(f"PASS: {channel} signed {LABELS[suffix]} companion verified")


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
    if plan.get("companions"):
        return publish_paired_manifest(args, stage, plan)

    for suffix in COMPANIONS:
        require(
            live_manifest(channel + suffix)[1] is None,
            f"Single-manifest publication blocked: this channel has a {LABELS[suffix]} edition"
        )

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

        for suffix in plan.get("companions", {}):
            _, c_raw = live_manifest(channel + suffix)
            require(c_raw == (stage / f"{channel}{suffix}.json").read_bytes(),
                    f"Live {LABELS[suffix]} manifest differs from staged metadata")
            companion = verify_companion_envelope(c_raw, payload, suffix)
            require_companion_asset(github_release(release), release, companion["sha256"], suffix)
            print(f"PASS: {channel} {LABELS[suffix]} companion live and verified")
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
    p = sub.add_parser("create-release"); p.add_argument("--vpn-ipa"); p.add_argument("--containers-ipa"); p.add_argument("--containers-vpn-ipa"); p.add_argument("--ipa", required=True); p.add_argument("--notes", required=True); p.add_argument("--beta", type=int); p.add_argument("--dry-run", action="store_true"); p.set_defaults(func=cmd_create_release)
    p = sub.add_parser("prepare"); p.add_argument("--vpn-ipa"); p.add_argument("--containers-ipa"); p.add_argument("--containers-vpn-ipa"); p.add_argument("--stage", required=True); p.add_argument("--ipa", required=True); p.add_argument("--notes", required=True); p.add_argument("--beta", type=int); p.add_argument("--lifetime-days", type=float, default=LIFETIME.days); p.set_defaults(func=cmd_prepare)
    p = sub.add_parser("sign"); p.add_argument("--stage", required=True); p.add_argument("--private-key", type=pathlib.Path, default=DEFAULT_PRIVATE_KEY); p.set_defaults(func=cmd_sign)
    p = sub.add_parser("activate"); p.add_argument("--stage", required=True); p.add_argument("--beta", type=int); p.set_defaults(func=cmd_activate)
    p = sub.add_parser("publish-manifest"); p.add_argument("--stage", required=True); p.add_argument("channel", choices=["stable", "beta"]); p.add_argument("--yes", action="store_true"); p.set_defaults(func=cmd_publish_manifest)
    p = sub.add_parser("post-check"); p.add_argument("--stage", required=True); p.set_defaults(func=cmd_post_check)
    args = parser.parse_args(argv)
    args.func(args)


if __name__ == "__main__":
    main()
