"""Run zLoader's real pairing sender against Zag Store's real receiver code.

Usage: python3 -I zag_pairing_zloader_interop.py ZLOADER_TREE ZAG_ROOT PEER WORK

ZLOADER_TREE holds tools/zag-installer (tools/zag-loader from be9b84aa, copied
under the earlier name) from the zLoader revision under test (handoff.py,
desktop.py, DesktopHandoff.swift). PEER is the compiled
ZagPairingInteropPeer. The device is simulated: its container files are
handled by the app's own protocol code, and nothing touches a real device.
"""
import base64
import hashlib
import json
import os
import plistlib
import subprocess
import sys
import time
import uuid
from pathlib import Path

ZLOADER, ROOT, PEER, WORK = (Path(p) for p in sys.argv[1:5])
sys.path.insert(0, str(ZLOADER / "tools/zag-installer"))
import desktop  # noqa: E402
import handoff  # noqa: E402

UDID = "00008020-001A2B3C4D5E6F70"
TEAM = "ABCDE12345"
BUNDLE = "app.zagstore.ios." + TEAM
failures = 0


def expect(condition, label):
    global failures
    print(("PASS  " if condition else "FAIL  ") + label)
    if not condition:
        failures += 1


def note(condition, label):
    print(("NOTE  " if condition else "FAIL  ") + label)
    if not condition:
        global failures
        failures += 1


def peer(*args, stdin=None):
    return subprocess.run([str(PEER), *map(str, args)], capture_output=True, input=stdin, timeout=30)


def record(size=None):
    """A lockdown pair record shaped like IDeviceKitten's pair() output."""
    pem = lambda tag: (f"-----BEGIN {tag}-----\n".encode() + base64.encodebytes(os.urandom(900))
                       + f"-----END {tag}-----\n".encode())
    value = {"DeviceCertificate": pem("CERTIFICATE"), "HostCertificate": pem("CERTIFICATE"),
             "RootCertificate": pem("CERTIFICATE"), "HostPrivateKey": pem("PRIVATE KEY"),
             "RootPrivateKey": pem("PRIVATE KEY"), "HostID": str(uuid.uuid4()).upper(),
             "SystemBUID": str(uuid.uuid4()).upper(), "WiFiMACAddress": "aa:bb:cc:dd:ee:ff",
             "EscrowBag": os.urandom(256), "UDID": UDID}
    data = plistlib.dumps(value, fmt=plistlib.FMT_XML)
    if size is not None:
        value["EscrowBag"] = os.urandom(256)
        while len(data) < size:
            value["EscrowBag"] += os.urandom(min(3 * (size - len(data)) // 4, 4096) or 1)
            data = plistlib.dumps(value, fmt=plistlib.FMT_XML)
        while len(data) > size:
            value["EscrowBag"] = value["EscrowBag"][:-1]
            data = plistlib.dumps(value, fmt=plistlib.FMT_XML)
    return value["HostID"], data


class App:
    """The Zag Store container as the Mac sees it over AFC, with the app's
    behaviour driven by the real receiver protocol code."""

    def __init__(self, folder, boot, script):
        self.folder, self.boot, self.script = folder, boot, script
        self.files = {}
        self.state = folder / "peer-state.json"
        self.writes = []
        self.opened = None
        self.ack_reads = 0
        script.get("before", lambda app: None)(self)

    def request(self, current=None, legacy=False):
        result = peer("request-legacy" if legacy else "request", self.boot, self.state, *([current] if current else []))
        assert result.returncode == 0, result.stderr
        self.files[handoff.PAIRING_REQUEST] = result.stdout

    def ack(self, status, digest="-", reason="-", verified=False):
        result = peer("ack", self.boot, self.state, status, digest, reason, "true" if verified else "false")
        assert result.returncode == 0, result.stderr
        self.files[handoff.PAIRING_ACK] = result.stdout

    def copy_from_app(self, target, bundle, remote, local):
        assert (target, bundle) == ("target", BUNDLE)
        if remote not in self.files:
            raise ValueError("No such file")
        if remote == handoff.PAIRING_ACK:
            self.ack_reads += 1
            self.script.get("on_ack_read", lambda app: None)(self)
        Path(local).write_bytes(self.files[remote])

    def copy_to_app(self, target, bundle, local, remote):
        assert (target, bundle, remote) == ("target", BUNDLE, handoff.PAIRING_RESPONSE)
        wire = Path(local).read_bytes()
        self.writes.append(wire)
        if self.script.get("interrupt_first") and len(self.writes) == 1:
            # AFC wrote part of the file in place before USB dropped.
            self.receive(wire[: len(wire) // 2])
            raise ValueError("USB disconnected")
        self.receive(wire)

    def receive(self, wire):
        response = self.folder / "response.json"
        response.write_bytes(wire)
        # As the app: a failure notice for exactly this request ends the setup.
        failure = peer("failure", self.boot, self.state, response)
        if failure.returncode == 0:
            self.files.pop(handoff.PAIRING_REQUEST, None)
            self.failure = failure.stdout.decode().strip()
            return
        result = peer("open", self.boot, self.state, response)
        if result.returncode != 0:
            # Unauthenticated (still arriving): the app leaves it and waits.
            self.rejected_partial = True
            return
        self.files.pop(handoff.PAIRING_REQUEST, None)
        host, claimed = result.stdout.decode().split()
        self.opened = host
        self.script["on_open"](self, hashlib.sha256(host.encode()).hexdigest())

    def prepare_zag_pairing(self, target, destination):
        self.prepared = getattr(self, "prepared", 0) + 1
        if self.script.get("prepare_fails"):
            # For example the user tapped Don't Trust; nothing was exported.
            raise ValueError("Pair refused")
        host, data = record(self.script.get("record_size"))
        self.host = host
        fd = os.open(destination, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "wb") as stream:
            stream.write(data)


def make_boot(folder, lifetime=600):
    secret = os.urandom(32)
    bootstrap = str(uuid.uuid4())
    expires = time.time() + lifetime
    boot = folder / "bootstrap.json"
    boot.write_text(json.dumps({"id": bootstrap, "expires": expires, "secret": base64.b64encode(secret).decode(),
        "udid": UDID, "bundle": BUNDLE, "team": TEAM, "keyScope": "a" * 64,
        "certificate": base64.b64encode(b"DER").decode(), "accountTransfer": False, "pairingTransfer": 1}))
    return boot, secret, bootstrap, expires


def exchange(name, script, repo):
    folder = WORK / name
    folder.mkdir()
    (folder / "scratch").mkdir(mode=0o700)
    (folder / "cache").mkdir(mode=0o700, exist_ok=True)
    boot, secret, bootstrap, expires = make_boot(folder)
    app = App(folder, boot, script)
    app.secret, app.bootstrap = secret, bootstrap
    phases, notes = [], []
    original_sleep = time.sleep
    time.sleep = lambda seconds: original_sleep(0.05)
    try:
        result = handoff.pairing_exchange(repo, desktop.BuildCache(WORK / "cache"), folder / "scratch", app,
            "target", UDID, BUNDLE, secret, bootstrap, expires, time.monotonic() + script.get("window", 20),
            lambda: None, notes.append, phases.append)
    finally:
        time.sleep = original_sleep
    leftovers = list((folder / "scratch").iterdir())
    return result, app, phases, leftovers


def main():
    (WORK / "cache").mkdir(mode=0o700, exist_ok=True)
    for label, repo in (("zLoader envelope", ZLOADER), ("Zag Store envelope", ROOT)):
        suffix = "zl" if repo == ZLOADER else "zs"
        # 1. Fresh device, confirmed at once, ownership verified.
        result, app, phases, left = exchange(f"fresh-{suffix}", {
            "before": lambda app: app.request(),
            "on_open": lambda app, digest: app.ack("activated", digest, verified=True)}, repo)
        expect(result == {"pairing_transfer": "activated", "installation_verified": True},
               f"[{label}] fresh pairing: the Mac's sealed record opens in Zag Store and activation is reported")
        expect(app.prepared == 1 and len(app.writes) == 1 and not left,
               f"[{label}] one dedicated host per request and no record left on the Mac")

    # 2. Staged (LocalDevVPN off), then activated after Check Again.
    def staged_open(app, digest):
        app.digest = digest
        app.ack("staged", digest)
    def staged_read(app):
        if app.ack_reads == 3:
            app.ack("activated", app.digest, verified=False)
    result, app, phases, _ = exchange("staged", {"before": lambda app: app.request(), "on_open": staged_open,
                                                 "on_ack_read": staged_read}, ROOT)
    expect(result == {"pairing_transfer": "activated", "installation_verified": False} and "pairing_staged" in phases,
           "staged is reported as not final, then activated without claiming self-renewal")

    # 3. Staged until the setup window closes.
    result, _, _, _ = exchange("staged-only", {"before": lambda app: app.request(), "window": 3,
                                               "on_open": lambda app, d: app.ack("staged", d)}, ROOT)
    expect(result == {"pairing_transfer": "staged", "installation_verified": False},
           "a pairing never confirmed on the device stays staged, not activated")

    # 4. Interrupted USB write of the response.
    result, app, _, _ = exchange("interrupted", {"before": lambda app: app.request(), "interrupt_first": True,
        "on_open": lambda app, d: app.ack("activated", d, verified=True)}, ROOT)
    expect(getattr(app, "rejected_partial", False) and len(app.writes) == 2 and app.writes[0] == app.writes[1]
           and app.prepared == 1 and result["pairing_transfer"] == "activated",
           "a partial response is ignored by the app and the Mac resends the identical wire")

    # 5. Largest permitted pair record.
    result, app, _, _ = exchange("max-record", {"before": lambda app: app.request(), "record_size": 32768,
        "on_open": lambda app, d: app.ack("activated", d, verified=True)}, ROOT)
    expect(result["pairing_transfer"] == "activated" and len(app.writes[0]) <= handoff.PAIRING_WIRE,
           f"a 32,768-byte record fits every limit on both sides ({len(app.writes[0])}-byte wire)")

    # 6. Declined before any request: Swift omits the nil transaction.
    def declined(app):
        result = peer("ack-null", app.boot, "declined")
        app.files[handoff.PAIRING_ACK] = result.stdout
    result, app, _, _ = exchange("declined", {"before": declined, "on_open": None}, ROOT)
    expect(result == {"pairing_transfer": "declined", "installation_verified": False} and not hasattr(app, "prepared"),
           "Not Now is honoured and no host is created on the device")

    # 7. A different pairing exists and the user keeps it.
    result, app, _, _ = exchange("kept", {"before": lambda app: app.request("b" * 64),
        "on_open": lambda app, d: app.ack("kept")}, ROOT)
    expect(result["pairing_transfer"] == "kept", "Keep Current Pairing is reported as kept")
    note(app.prepared == 1, "the dedicated host the Mac created stays trusted on the device after kept")

    # 8. Replacement could not be confirmed and was rolled back.
    result, _, _, _ = exchange("busy", {"before": lambda app: app.request("b" * 64),
        "on_open": lambda app, d: app.ack("rejected", reason="busy")}, ROOT)
    expect(result["pairing_transfer"] == "rejected", "a rolled-back replacement is reported as rejected")

    # 9. A pairing from an earlier zLoader run is installed and verified.
    def existing(app):
        app.request(hashlib.sha256(b"EARLIER-ZLOADER-HOST").hexdigest())
    result, app, _, _ = exchange("rerun", {"before": existing,
        "on_open": lambda app, d: app.ack("kept")}, ROOT)
    note(app.prepared == 1 and app.opened != "EARLIER-ZLOADER-HOST",
         "a rerun always creates a new host, so the app can never answer unchanged")

    # 10. The Mac refuses a request from another setup or device.
    for name, change in (("other-setup", {"bootstrap": str(uuid.uuid4())}), ("other-device", {"udid": "1" * 40})):
        folder = WORK / name
        folder.mkdir()
        boot = folder / "bootstrap.json"
        boot.write_text(json.dumps({"id": str(uuid.uuid4()), "expires": time.time() + 600,
            "secret": base64.b64encode(os.urandom(32)).decode(), "udid": UDID, "bundle": BUNDLE, "team": TEAM,
            "keyScope": "a" * 64, "certificate": base64.b64encode(b"DER").decode(), "pairingTransfer": 1}))
        peer("request", boot, folder / "state.json")
        raw = json.loads((folder / "state.json").read_text())["request"]
        request = base64.b64decode(raw)
        data = json.loads(request)
        expected = {"bootstrap": data["bootstrap"], "udid": UDID}
        expected.update(change)
        try:
            handoff.pairing_request(request, expected["bootstrap"], expected["udid"], BUNDLE, data["expires"])
            refused = False
        except ValueError:
            refused = True
        expect(refused, f"the Mac refuses a request bound to a different {name.split('-')[1]}")

    # 11. An existing verified pairing is kept before any request, so the Mac
    # creates no host. Every sender accepts only declined or unsupported
    # without a transaction, so Keep Current Pairing is sent as declined.
    result, app, _, _ = exchange("keep-existing", {"before": declined, "on_open": None}, ROOT)
    expect(result["pairing_transfer"] == "declined" and not hasattr(app, "prepared") and not app.writes,
           "Keep Current Pairing before any request creates no trusted host on the device")
    kept = json.dumps({"protocolVersion": 1, "transaction": None, "status": "kept", "reason": None,
                       "hostIDDigest": None, "installationVerified": False}).encode()
    try:
        handoff.pairing_ack(kept, None, None)
        refuses_kept = False
    except ValueError:
        refuses_kept = True
    expect(refuses_kept, "this sender refuses a request-less kept, so declined is the compatible answer")

    # 12. Replacement after explicit consent: the request names the current pairing.
    result, app, _, _ = exchange("replace-consented", {"before": lambda app: app.request("b" * 64),
        "on_open": lambda app, d: app.ack("activated", d, verified=True)}, ROOT)
    expect(result["pairing_transfer"] == "activated" and app.prepared == 1,
           "a consented replacement request is served with exactly one dedicated host")

    # 12a. Cleanup evidence (pairing-disposition-v1) and the retained outcome
    # (pairing-retained-v1). A sender that predates them must accept the
    # extra request token and read every request-less outcome as declined; a
    # sender that implements pairing-retained-v1 (f2e807e6 onwards) must
    # report exactly the outcome Zag Store authenticated.
    previous = hashlib.sha256(b"PREVIOUS-HOST").hexdigest()
    def evidence(status, reason):
        def on_open(app, digest):
            result = peer("ack-evidence", app.boot, app.state, status, reason, digest, previous, "true")
            assert result.returncode == 0, result.stderr
            app.files[handoff.PAIRING_ACK] = result.stdout
        return on_open
    for status, reason in (("kept", "-"), ("rejected", "busy")):
        result, app, _, _ = exchange(f"evidence-{status}", {
            "before": lambda app: app.files.update({handoff.PAIRING_REQUEST: peer("request-cleanup", app.boot, app.state, previous).stdout}),
            "on_open": evidence(status, reason)}, ROOT)
        expect(result == {"pairing_transfer": status, "installation_verified": False} and app.prepared == 1,
               f"a request advertising pairing-disposition-v1 is served, and {status} with evidence is read as {status}")
    retained_capable = hasattr(handoff, "PAIRING_RETAINED_CAPABILITY")
    print(f"INFO  sender {'supports' if retained_capable else 'does not support'} pairing-retained-v1")
    for outcome in ("retained", "declined", "failed"):
        def before(app, outcome=outcome):
            result = peer("ack-outcome", app.boot, outcome, previous)
            assert result.returncode == 0, result.stderr
            app.files[handoff.PAIRING_ACK] = result.stdout
        result, app, _, _ = exchange(f"outcome-{outcome}", {"before": before, "on_open": None}, ROOT)
        reported = outcome if retained_capable else "declined"
        expect(result == {"pairing_transfer": reported, "installation_verified": False} and not hasattr(app, "prepared")
               and not app.writes, f"request-less {outcome} is reported as {reported} and no host is created")

    capable = hasattr(handoff, "PAIRING_FAILURE_CAPABILITY")
    print(f"INFO  sender {'supports' if capable else 'does not support'} pairing-failure-v1")

    # 13. Preparation fails on an old receiver (no capability) or an old sender.
    for name, legacy in (("fail-old-receiver", True), ("fail-new-receiver", False)):
        if not legacy and capable:
            continue
        try:
            exchange(name, {"before": lambda app, legacy=legacy: app.request(legacy=legacy),
                            "prepare_fails": True, "on_open": None}, ROOT)
            raised = False
        except (ValueError, OSError):
            raised = True
        app_writes = list((WORK / name).glob("response.json"))
        expect(raised and not app_writes,
               f"{'an older receiver' if legacy else 'a new receiver with this sender'} never receives a failure notice; the sender stops as before")

    if capable:
        # 14. Authenticated failure for exactly the pending request.
        result, app, phases, left = exchange("failure", {"before": lambda app: app.request(),
            "prepare_fails": True, "on_open": None}, ROOT)
        expect(result == {"pairing_transfer": "unconfirmed", "installation_verified": False},
               "a delivered failure is reported as unconfirmed and never as a verified installation")
        expect(getattr(app, "failure", None) == "preparation-failed" and app.prepared == 1 and len(app.writes) == 1
               and not app.state.exists() and handoff.PAIRING_REQUEST not in app.files and not left,
               "Zag Store accepts it once, discards the one-time key and request, and no second host is created")
        good = app.writes[0]

        # 15. Replay: the same notice again, and against a later request.
        replay = app.folder / "replay.json"
        replay.write_bytes(good)
        expect(peer("failure", app.boot, app.state, replay).returncode != 0,
               "a replayed failure is refused once the setup has ended (state discarded)")
        app.request()
        expect(peer("failure", app.boot, app.state, replay).returncode != 0,
               "a failure for one request cannot end a later request in the same setup")

        # 16. Forged or mismatched notices under the real setup secret.
        request_raw = base64.b64decode(json.loads(app.state.read_text())["request"])
        request = json.loads(request_raw)
        body = {"protocolVersion": 1, "transaction": request["transaction"],
                "requestSHA256": hashlib.sha256(request_raw).hexdigest(), "reason": "preparation-failed"}
        def notice(label="pairing-failure", secret=None, **change):
            payload = dict(body, **change)
            payload = {k: v for k, v in payload.items() if v is not ...}
            wire = handoff.wrap(secret or app.secret, app.bootstrap, label,
                                json.dumps(payload, separators=(",", ":")).encode())
            path = app.folder / "forged.json"
            path.write_bytes(wire)
            # Each check gets its own copy of the pending state, so one wrongly
            # accepted notice cannot make the following checks pass.
            pending = app.folder / "pending-copy.json"
            pending.write_bytes(app.state.read_bytes())
            return peer("failure", app.boot, pending, path).returncode == 0
        expect(handoff.pairing_failure_wire(app.secret, app.bootstrap, request, request_raw)
               and notice(), "control: the sender's own notice for this request is accepted")
        app.request()
        request_raw = base64.b64decode(json.loads(app.state.read_text())["request"])
        request = json.loads(request_raw)
        body.update(transaction=request["transaction"], requestSHA256=hashlib.sha256(request_raw).hexdigest())
        for label, accepted in (
                ("the response label", notice(label="pairing-response")),
                ("the acknowledgement label", notice(label="pairing-ack")),
                ("another setup's secret", notice(secret=os.urandom(32))),
                ("a different request digest", notice(requestSHA256=hashlib.sha256(b"other").hexdigest())),
                ("an uppercase request digest", notice(requestSHA256=body["requestSHA256"].upper())),
                ("a re-spelled transaction", notice(transaction=request["transaction"].lower())),
                ("another transaction", notice(transaction=str(uuid.uuid4()).upper())),
                ("an unknown reason", notice(reason="Pair refused")),
                ("an extra field", notice(detail="x")),
                ("a missing field", notice(reason=...)),
                ("protocol version 2", notice(protocolVersion=2))):
            expect(not accepted, f"a failure notice with {label} is refused")

        # 17. Expiry: a notice that arrives after the request expired.
        folder = WORK / "failure-expired"
        folder.mkdir()
        boot, secret, bootstrap, _ = make_boot(folder, lifetime=3)
        state = folder / "state.json"
        peer("request", boot, state)
        request_raw = base64.b64decode(json.loads(state.read_text())["request"])
        late = folder / "late.json"
        late.write_bytes(handoff.pairing_failure_wire(secret, bootstrap, json.loads(request_raw), request_raw))
        time.sleep(3.5)
        expect(peer("failure", boot, state, late).returncode != 0, "a failure notice after the request expired is refused")

        # 18. USB drops while the notice is written: resend of identical bytes.
        result, app, _, _ = exchange("failure-interrupted", {"before": lambda app: app.request(),
            "prepare_fails": True, "interrupt_first": True, "on_open": None}, ROOT)
        expect(getattr(app, "rejected_partial", False) and len(app.writes) == 2 and app.writes[0] == app.writes[1]
               and app.failure == "preparation-failed" and app.prepared == 1 and result["pairing_transfer"] == "unconfirmed",
               "a partial notice is ignored and the identical resend ends the setup")

    if failures:
        print(f"{failures} zLoader interoperability check(s) failed")
        sys.exit(1)
    print("All zLoader interoperability checks passed")


main()
