#!/usr/bin/env python3
"""Isolated staging check of the signed translation catalogue.

Serves the prepared directory at http://127.0.0.1:<port>/translations/v1/ (the
production layout), then fetches every manifest and pack over HTTP the way
Zag Store does and checks: production key and signature domain, the Build 16
schema, digest and size, 30-day validity, keys known to the bundled defaults,
and the official Bulgarian translations unchanged. Nothing leaves this Mac.
"""
import base64, datetime as dt, functools, hashlib, http.server, json, sys, threading, urllib.request
from pathlib import Path
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey

ROOT = Path(__file__).resolve().parents[3]
DEFAULTS = ROOT / "Feather/Resources/TranslationDefaults"
KEY = Ed25519PublicKey.from_public_bytes(bytes.fromhex("97d3cdfae45c59280ad546bcd48f43bdb20b503cadc1d7c018b4a45893b3109b"))
DOMAIN = b"ZagStore.translation-manifest.v1\n"
BG = Path.home() / "Documents/ZagStore-Official-Translations-Beta1/bg.json"
BG_SHA = "fdf404897a69773a"


def check(ok, message):
    if not ok:
        raise SystemExit("FAIL: " + message)


def main(out):
    schema = hashlib.sha256((DEFAULTS / "ZagTranslationDefaults-en-GB.json").read_bytes()).hexdigest()
    check(hashlib.sha256(BG.read_bytes()).hexdigest().startswith(BG_SHA), "official Bulgarian file changed")
    site = Path(out).parent / ".stage-site"
    check(not site.exists(), f"{site} exists")
    (site / "translations").mkdir(parents=True)
    (site / "translations/v1").symlink_to(Path(out).resolve())
    class Quiet(http.server.SimpleHTTPRequestHandler):
        def log_message(self, *args):
            pass
    handler = functools.partial(Quiet, directory=str(site))
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base = f"http://127.0.0.1:{server.server_port}/translations/v1/{schema}/"
    try:
        langs = sorted(p.name for p in (Path(out) / schema).iterdir())
        check(len(langs) == 16, f"expected 16 languages, found {len(langs)}")
        official = json.loads(BG.read_text())
        for lang in langs:
            envelope = json.loads(urllib.request.urlopen(base + f"{lang}/manifest.json", timeout=5).read())
            check(envelope["keyID"] == "zag-v2-2026-b", "key id")
            body = base64.b64decode(envelope["payload"])
            KEY.verify(base64.b64decode(envelope["signature"]), DOMAIN + body)
            m = json.loads(body)
            check(m["language"] == lang and m["schema"] == schema and m["schemaVersion"] == 1, f"{lang} identity")
            now = dt.datetime.now(dt.timezone.utc)
            exp = dt.datetime.fromisoformat(m["expiresAt"].replace("Z", "+00:00"))
            check(now < exp <= now + dt.timedelta(days=31), f"{lang} validity")
            pack = urllib.request.urlopen(base + f"{lang}/{m['sha256']}.json", timeout=5).read()
            check(hashlib.sha256(pack).hexdigest() == m["sha256"] and len(pack) == m["byteCount"], f"{lang} digest")
            words = json.loads(pack)
            bundled = json.loads((DEFAULTS / f"ZagTranslationDefaults-{lang}.json").read_text())
            check(set(words) <= set(bundled), f"{lang} unknown keys")
            check(all(words[k] == bundled[k] for k in words), f"{lang} differs from the bundled translations")
            if lang == "bg":
                shared = [k for k in words if k in official and official[k] is not None]
                check(shared and all(words[k] == official[k] for k in shared), "Bulgarian differs from the official pack")
                print(f"PASS: bg {len(shared)} official translations delivered unchanged")
            print(f"PASS: {lang} manifest signed, revision {m['revision']}, {len(words)} entries, expires {m['expiresAt']}")
        print(f"PASS: catalogue for schema {schema} delivered over HTTP from the isolated staging server")
    finally:
        server.shutdown()
        (site / "translations/v1").unlink(); (site / "translations").rmdir(); site.rmdir()


if __name__ == "__main__":
    main(sys.argv[1])
