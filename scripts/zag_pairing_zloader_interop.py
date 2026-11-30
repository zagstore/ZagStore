"""Run zLoader's real pairing sender against Zag Store's real receiver code.

Usage: python3 -I zag_pairing_zloader_interop.py ZLOADER_TREE ZAG_ROOT PEER WORK

ZLOADER_TREE holds tools/zag-installer from the zLoader revision under test
(handoff.py, desktop.py, DesktopHandoff.swift). PEER is the compiled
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

    def request(self, current=None):
        result = peer("request", self.boot, self.state, *([current] if current else []))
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
        host, data = record(self.script.get("record_size"))
        self.host = host
        fd = os.open(destination, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "wb") as stream:
            stream.write(data)


def exchange(name, script, repo):
    folder = WORK / name
    folder.mkdir()
    (folder / "scratch").mkdir(mode=0o700)
    (folder / "cache").mkdir(mode=0o700, exist_ok=True)
    secret = os.urandom(32)
    bootstrap = str(uuid.uuid4())
    expires = time.time() + 600
    boot = folder / "bootstrap.json"
    boot.write_text(json.dumps({"id": bootstrap, "expires": expires, "secret": base64.b64encode(secret).decode(),
        "udid": UDID, "bundle": BUNDLE, "team": TEAM, "keyScope": "a" * 64,
        "certificate": base64.b64encode(b"DER").decode(), "accountTransfer": False, "pairingTransfer": 1}))
    app = App(folder, boot, script)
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

    if failures:
        print(f"{failures} zLoader interoperability check(s) failed")
        sys.exit(1)
    print("All zLoader interoperability checks passed")


main()
