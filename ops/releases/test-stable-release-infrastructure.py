#!/usr/bin/env python3
"""Stable and beta release infrastructure: identity, signing rehearsal and the
official source synchroniser, offline.

Usage (release Python environment, read-only fixtures in FIXTURES):
    ~/.venvs/zagstore-release/bin/python ops/releases/test-stable-release-infrastructure.py \
        FIXTURES FINAL_IPA BETA9_IPA

FIXTURES holds what production serves now (fetched read-only): the live
signed beta manifest (sequence 17), the Beta 9 GitHub release record, the live
repo.json and the six source screenshots. Manifests for 1.0.1 are signed with
a disposable key generated here; the production key is never read. Nothing is
published and no production file is touched.
"""
import base64, contextlib, copy, datetime as dt, functools, hashlib, importlib.util, io, json, os, pathlib, plistlib, shutil, subprocess, sys, tempfile, types, zipfile

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey, Ed25519PublicKey

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[1]
FIXTURES, FINAL_IPA, BETA9_IPA = (pathlib.Path(p) for p in sys.argv[1:4])
PRODUCTION_KEY = bytes.fromhex("97d3cdfae45c59280ad546bcd48f43bdb20b503cadc1d7c018b4a45893b3109b")
failures = 0


def check(ok, name):
    global failures
    print(("PASS  " if ok else "FAIL  ") + name, flush=True)
    failures += 0 if ok else 1


def raises(fn, *args, contains="", **kw):
    try:
        fn(*args, **kw)
    except Exception as error:
        return contains in str(error)
    return False


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec); sys.modules[name] = module; spec.loader.exec_module(module)
    return module


def sha(path):
    return hashlib.sha256(pathlib.Path(path).read_bytes()).hexdigest()


ids = load("zag_release_identity", HERE / "zag_release_identity.py")
signing = load("zag_signing", ROOT / "scripts/zag-sign-metadata-v2.py")
policy = load("zag_release_policy", HERE / "zag-public-release-policy.py")

# --- 1. Release identity --------------------------------------------------
stable = ids.ReleaseIdentity("1.0.1", "10", "stable")
beta9 = ids.ReleaseIdentity("1.0.0", "90010", "beta", 9)
check((stable.tag, stable.asset, stable.title, stable.label, stable.prerelease) ==
      ("v1.0.1", "ZagStore-1.0.1.ipa", "Zag Store 1.0.1", "Zag Store 1.0.1", False), "stable 1.0.1: tag v1.0.1, asset, title, not a prerelease")
check((beta9.tag, beta9.asset, beta9.title, beta9.marketing_version, beta9.prerelease) ==
      ("v1.0.0-beta.9", "ZagStore-1.0.0-beta.9.ipa", "Zag Store 1.0.0 - Beta 9", "1.0.0 Beta 9", True), "Beta 9 keeps its published names")
for n in (5, 6, 7, 8):
    url = f"https://github.com/zagorskey/zag-store-releases/releases/download/v1.0.0-beta.{n}/ZagStore-1.0.0-beta.{n}.ipa"
    check(ids.from_download_url("1.0.0", str(n), url) == ids.ReleaseIdentity("1.0.0", str(n), "beta", n), f"Beta {n} download link still resolves")
check(ids.from_download_url("1.0.0", "90010", beta9.download_url("zagstore")) == beta9, "Beta 9 link resolves on both repository owners")
check(ids.from_download_url("1.0.1", "10", stable.download_url()) == stable, "the stable link classifies as Stable")
check(raises(ids.from_download_url, "1.0.1", "10", "https://github.com/zagorskey/zag-store-releases/releases/download/v1.0.1/ZagStore-1.0.1-beta.10.ipa"), "a stable tag with a beta asset is rejected")
check(raises(ids.from_download_url, "1.0.1", "10", "https://github.com/zagorskey/zag-store-releases/releases/download/v1.0.0/ZagStore-1.0.0.ipa"), "a tag for another version is rejected")
check(raises(ids.from_download_url, "1.0.1", "10", "https://github.com/someone/zag-store-releases/releases/download/v1.0.1/ZagStore-1.0.1.ipa"), "another repository is rejected")
check(stable.deliverable_on("stable") and stable.deliverable_on("beta"), "a stable release reaches stable and beta subscribers")
check(not beta9.deliverable_on("stable") and beta9.deliverable_on("beta"), "a beta release never reaches stable subscribers")
check(stable.order() > beta9.order(), "1.0.1 (10) orders after 1.0.0 (90010)")
with zipfile.ZipFile(FINAL_IPA) as z:
    final_info = plistlib.loads(z.read("Payload/Feather.app/Info.plist"))
with zipfile.ZipFile(BETA9_IPA) as z:
    beta9_info = plistlib.loads(z.read("Payload/Feather.app/Info.plist"))
check(ids.from_ipa_info(final_info) == stable, "the final IPA declares Stable 1.0.1 (10)")
check(ids.from_ipa_info(beta9_info, 9) == beta9, "the Beta 9 IPA declares a beta")

# --- 2. Signing rehearsal with a disposable key ----------------------------
work = pathlib.Path(tempfile.mkdtemp(prefix="zag-release-rehearsal-"))
disposable = Ed25519PrivateKey.generate()
(work / "disposable.pem").write_bytes(disposable.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
DISPOSABLE_PUB = disposable.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
check(DISPOSABLE_PUB != PRODUCTION_KEY, "rehearsal key is disposable, not the production key")

live17 = (FIXTURES / "beta-seq17.json").read_bytes()
env17 = signing.strict_json(live17)
p17 = signing.verify(env17, Ed25519PublicKey.from_public_bytes(PRODUCTION_KEY), "beta")
check((p17["sequence"], p17["version"], p17["build"]) == (17, "1.0.0", "90010"), "live beta manifest: production signature, sequence 17, Beta 9")

public_ipa = work / stable.asset
shutil.copyfile(FINAL_IPA, public_ipa)
final_sha = sha(public_ipa)
notes = ("Zag Store 1.0.1 is the first stable release.\n\n- Stable is now the default update channel. "
         "The beta channel remains available as an opt-in in Settings.")
published = dt.datetime.now(dt.timezone.utc).replace(microsecond=0)
expires = published + dt.timedelta(days=6)
envelopes = {}
for channel, sequence in (("beta", p17["sequence"] + 1), ("stable", 1)):
    payload = {"schema": 2, "appId": "app.zagstore.ios", "channel": channel, "sequence": sequence, "version": "1.0.1", "build": "10",
               "minimumIOSVersion": "16.4", "ipaURL": stable.download_url(), "sha256": final_sha, "releaseNotes": notes,
               "publishedAt": published.isoformat().replace("+00:00", "Z"), "expiresAt": expires.isoformat().replace("+00:00", "Z")}
    (work / f"{channel}.payload.json").write_text(json.dumps(payload))
    subprocess.run([sys.executable, ROOT / "scripts/zag-sign-metadata-v2.py", "sign", "--payload", work / f"{channel}.payload.json",
                    "--private-key", work / "disposable.pem", "--key-id", "zag-v2-2026-b", "--output", work / f"{channel}.json"], check=True, stdout=subprocess.DEVNULL)
    envelopes[channel] = (work / f"{channel}.json").read_bytes()
    verified = signing.verify(signing.strict_json(envelopes[channel]), disposable.public_key(), channel)
    check(verified == payload, f"{channel} sequence {sequence}: signed by the signing tool and verified")
    previous = p17 if channel == "beta" else None
    fails, _, notes_out = policy.evaluate(10, final_info, final_sha, public_ipa.name, payload, previous=previous,
                                          exceptions=policy.load_exceptions(policy.DEFAULT_EXCEPTIONS), release="stable")
    check(not fails, f"{channel} sequence {sequence}: public release policy passes" + (f" ({fails})" if fails else ""))
    if channel == "beta":
        check(any("Beta 9 1.0.0 (90010) -> 1.0.1 (10): offered" in n for n in notes_out), "policy: Beta 9 is offered 1.0.1 through the beta manifest")
check(raises(signing.verify, signing.strict_json(envelopes["beta"]), Ed25519PublicKey.from_public_bytes(PRODUCTION_KEY), "beta"), "a rehearsal manifest never verifies under the production key")
check(raises(signing.verify, signing.strict_json(envelopes["stable"]), disposable.public_key(), "beta"), "a stable-channel manifest is refused on the beta endpoint")

tool = load("zag_release_tool", HERE / "zag-release-unified.py")
tool.PUBLIC_KEY = DISPOSABLE_PUB
for channel in ("beta", "stable"):
    payload, release = tool.verify_envelope(envelopes[channel], channel)
    check((release.tag, release.asset, release.classification) == (stable.tag, stable.asset, "stable") and payload["channel"] == channel,
          f"release tool: {channel} manifest names Stable 1.0.1")
beta_on_stable = dict(json.loads((work / "stable.payload.json").read_text()), ipaURL=ids.ReleaseIdentity("1.0.2", "11", "beta", 1).download_url(), version="1.0.2", build="11")
(work / "bad.payload.json").write_text(json.dumps(beta_on_stable))
subprocess.run([sys.executable, ROOT / "scripts/zag-sign-metadata-v2.py", "sign", "--payload", work / "bad.payload.json", "--private-key", work / "disposable.pem",
                "--key-id", "zag-v2-2026-b", "--output", work / "bad.json"], check=True, stdout=subprocess.DEVNULL)
check(raises(tool.verify_envelope, (work / "bad.json").read_bytes(), "stable", contains="never published to the stable channel"), "release tool: a beta named by the stable manifest is refused")
tool.PUBLIC_KEY = PRODUCTION_KEY
payload, release = tool.verify_envelope(live17, "beta")
check((release.tag, release.beta, release.classification) == (beta9.tag, 9, "beta"), "release tool: the live production manifest still verifies (Beta 9)")

# --- 3. Official source synchroniser, end to end ----------------------------
def load_sync(path):
    source = pathlib.Path(path).read_text().replace("if __name__=='__main__': main()", "")
    module = types.ModuleType("zag_sync_" + pathlib.Path(path).stem.replace("-", "_").replace(".", "_"))
    exec(compile(source, str(path), "exec"), module.__dict__)
    return module


def sandbox(module, site, keys, releases, manifests):
    """Point a sync module at a temporary site. Production-only checks that
    cannot hold here are replaced: root ownership, the OpenSSL CLI (the same
    Ed25519 check through cryptography) and the network."""
    module.SITE = site; module.BACKUPS = site / "backups"; (site / "backups").mkdir(exist_ok=True)
    def trusted_file(path):
        assert path.is_file() and not path.is_symlink() and path.resolve() == path, path
    module.trusted_file = trusted_file
    def verify_signature(key, signature, message):
        # The scenario's trusted keys stand in for the pinned production key.
        module.require(any(_ok(k, signature, message) for k in keys), 'Invalid Ed25519 signature')
    module.verify_signature = verify_signature
    def fetch(url):
        for suffix, body in list(manifests.items()) + list(releases.items()):
            if url.endswith(suffix):
                return json.loads(body) if isinstance(body, (bytes, str)) else copy.deepcopy(body)
        raise RuntimeError("unexpected fetch " + url)
    module.fetch = fetch
    real_open = open
    def redirect(path, *a, **kw):
        if isinstance(path, str) and path.startswith(("/var/lock/", "/run/lock/")):
            path = str(site / pathlib.Path(path).name)
        return real_open(path, *a, **kw)
    module.open = redirect
    if hasattr(module, "check_approved"):
        module.check_approved = functools.partial(module.check_approved, site_root=site)
    if "zag_release_identity" in sys.modules:
        module.release_identity = lambda: ids
    return module


def _ok(key, signature, message):
    try:
        Ed25519PublicKey.from_public_bytes(key).verify(signature, message); return True
    except Exception:
        return False


def make_site(name, registry_channels, approved_files, repo):
    site = work / name; (site / "public/source/screenshots-255098e56f413c80").mkdir(parents=True)
    (site / "zag-approved-ipas").mkdir()
    for prefix, ipa in approved_files:
        shutil.copyfile(ipa, site / "zag-approved-ipas" / f"{prefix}-{sha(ipa)}.ipa")
    channels = {}
    for channel, entry in registry_channels.items():
        e = dict(entry); e["ipa_path"] = str((site / "zag-approved-ipas" / e.pop("file")).resolve()); channels[channel] = e
    (site / "zag-approved-releases.json").write_text(json.dumps({"channels": channels}, indent=2))
    (site / "public/repo.json").write_bytes(repo)
    (site / "public/source/index.html").write_text("<!-- zag-source-managed-v1 -->\n")
    for png in (FIXTURES / "screens").glob("*.png"):
        shutil.copyfile(png, site / "public/source/screenshots-255098e56f413c80" / png.name)
    return site.resolve()


def run_sync(module, check_only=False):
    buffer = io.StringIO()
    try:
        with contextlib.redirect_stdout(buffer):
            module.sync(check_only)
        return True, buffer.getvalue()
    except Exception as error:
        return False, buffer.getvalue() + f"ERROR: {error}"


repo_live = (FIXTURES / "repo-live.json").read_bytes()
release9 = json.loads((FIXTURES / "release-beta9.json").read_text())
beta9_entry = {"version": "1.0.0", "build": 90010, "beta": 9, "sha256": sha(BETA9_IPA), "minimum_ios": "16.4",
               "released": release9["published_at"], "file": f"beta-{sha(BETA9_IPA)}.ipa"}
stable_release = {"draft": False, "prerelease": False, "tag_name": "v1.0.1", "name": "Zag Store 1.0.1", "published_at": published.isoformat().replace("+00:00", "Z"),
                  "assets": [{"name": "ZagStore-1.0.1.ipa", "state": "uploaded", "size": public_ipa.stat().st_size, "digest": "sha256:" + final_sha,
                              "browser_download_url": stable.download_url("zagstore")}]}
stable_entry = {"version": "1.0.1", "build": 10, "beta": None, "classification": "stable", "sha256": final_sha, "minimum_ios": "16.4",
                "released": stable_release["published_at"], "file": f"stable-{final_sha}.ipa"}

deployed = HERE / "zag-official-source-sync.deployed-af0d049c.py"
new_sync = HERE / "zag-official-source-sync.py"

# 3a. Today: the deployed synchroniser rejects the live Beta 9 source.
site = make_site("today-deployed", {"beta": beta9_entry}, [("beta", BETA9_IPA)], repo_live)
ok, out = run_sync(sandbox(load_sync(deployed), site, [PRODUCTION_KEY], {"/releases/tags/v1.0.0-beta.9": release9}, {"/v2/beta.json": live17}))
check(not ok and "Unsafe existing version" in out, "deployed synchroniser: fails on today's Beta 9 source (reproduces the failing timer)")

# 3b. Today, with the new synchroniser: Beta 9 still verifies end to end with the real production signature.
site = make_site("today-new", {"beta": beta9_entry}, [("beta", BETA9_IPA)], repo_live)
module = sandbox(load_sync(new_sync), site, [PRODUCTION_KEY], {"/releases/tags/v1.0.0-beta.9": release9}, {"/v2/beta.json": live17})
ok, out = run_sync(module, check_only=True)
check(ok and "check only" in out, "new synchroniser: today's Beta 9 passes every check (production signature, approval, IPA, screenshots)")

# 3c. After activating 1.0.1: the source moves to Stable 1.0.1.
site = make_site("stable", {"stable": stable_entry, "beta": stable_entry}, [("beta", BETA9_IPA), ("stable", public_ipa)], repo_live)
releases = {"/releases/tags/v1.0.1": stable_release}
manifests = {"/v2/stable.json": envelopes["stable"], "/v2/beta.json": envelopes["beta"]}
module = sandbox(load_sync(new_sync), site, [DISPOSABLE_PUB], releases, manifests)
ok, out = run_sync(module)
feed = json.loads((site / "public/repo.json").read_text())
versions = feed["apps"][0]["versions"]
check(ok and "source updated to v1.0.1" in out, "new synchroniser: publishes Stable 1.0.1 from the stable manifest")
check([(v["version"], v["buildVersion"], v["marketingVersion"]) for v in versions] == [("1.0.1", "10", "1.0.1")], "official source lists 1.0.1 only; no beta in a stable source")
check(versions[0]["downloadURL"] == stable.download_url("zagstore") and versions[0]["sha256"] == final_sha and versions[0]["size"] == public_ipa.stat().st_size, "official source names v1.0.1/ZagStore-1.0.1.ipa with its digest and size")
check([n["title"] for n in feed["news"]] == ["Zag Store 1.0.1"] and feed["news"][0]["url"].endswith("/releases/tag/v1.0.1"), "release news: Zag Store 1.0.1, never called a beta")
check(len(list((site / "backups").iterdir())) == 1, "the previous repo.json was backed up")
ok2, out2 = run_sync(module)
check(ok2 and "no change" in out2, "a second run changes nothing")

# 3d. Never reverts: a registry pointing back at Beta 9 leaves 1.0.1 in place.
reverted = make_site("revert", {"beta": beta9_entry}, [("beta", BETA9_IPA)], (site / "public/repo.json").read_bytes())
module = sandbox(load_sync(new_sync), reverted, [PRODUCTION_KEY], {"/releases/tags/v1.0.0-beta.9": release9}, {"/v2/beta.json": live17})
ok, out = run_sync(module)
check(not ok and "older than published source" in out and json.loads((reverted / "public/repo.json").read_text())["apps"][0]["versions"][0]["version"] == "1.0.1",
      "never reverts: an older approval leaves Stable 1.0.1 published")

# 3e. Refusals.
bad = make_site("prerelease", {"stable": stable_entry, "beta": stable_entry}, [("stable", public_ipa)], repo_live)
module = sandbox(load_sync(new_sync), bad, [DISPOSABLE_PUB], {"/releases/tags/v1.0.1": dict(stable_release, prerelease=True)}, manifests)
ok, out = run_sync(module)
check(not ok and "classification" in out, "a stable release marked as a GitHub prerelease is refused")
mislabelled = dict(stable_entry, classification="beta", beta=10)
bad = make_site("mislabelled", {"stable": mislabelled}, [("stable", public_ipa)], repo_live)
module = sandbox(load_sync(new_sync), bad, [DISPOSABLE_PUB], releases, manifests)
ok, out = run_sync(module)
check(not ok and "classification" in out, "a registry entry classified differently from the signed release is refused")
bad = make_site("beta-on-stable", {"stable": stable_entry}, [("stable", public_ipa)], repo_live)
module = sandbox(load_sync(new_sync), bad, [DISPOSABLE_PUB], releases, {"/v2/stable.json": (work / "bad.json").read_bytes()})
ok, out = run_sync(module)
check(not ok, "a beta named by the stable manifest never reaches the official source")
check(json.loads((bad / "public/repo.json").read_bytes()) == json.loads(repo_live), "refused runs leave repo.json untouched")

# 3f. The deployed synchroniser could not have published 1.0.1.
site = make_site("stable-deployed", {"stable": stable_entry, "beta": stable_entry}, [("stable", public_ipa)], repo_live)
ok, out = run_sync(sandbox(load_sync(deployed), site, [DISPOSABLE_PUB], releases, manifests))
check(not ok, "deployed synchroniser: cannot publish Stable 1.0.1 (it must be replaced)")

shutil.rmtree(work)
print("FAIL: %d release infrastructure check(s)" % failures if failures else "SUCCESS: stable release infrastructure checks passed")
sys.exit(1 if failures else 0)
