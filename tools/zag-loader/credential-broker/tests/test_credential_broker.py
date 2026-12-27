"""Credential broker tests: throwaway keychains and synthetic credentials only.

Each simulated Mac account is a throwaway HOME whose login keychain is made by
tests/mkkeychain (outside the user's search list). The broker disables Keychain
UI in-process, so a would-be macOS dialog is reported as status 4 (or 12 for an
earlier credential). The user's keychain search list and default keychain are
checked before and after every test. Build first: tests/build-tests.sh <dir>,
then run with ZAG_BROKER_TEST_BUILD=<dir>.
"""
import base64
import hashlib
import json
import os
import random
import shutil
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

BUILD = Path(os.environ.get("ZAG_BROKER_TEST_BUILD", "")).resolve()
V1, V2 = BUILD / "v1/zag-credential-broker", BUILD / "v2/zag-credential-broker"
REAL_HOME = Path(os.path.expanduser("~")).resolve()
PASSWORD = "synthetic-test-keychain-password"
OK, MISSING, PERMISSION, LOCKED, TAMPER, CALLER, SUCCESSOR, LEGACY = 0, 3, 4, 5, 7, 10, 11, 12
HELPERS = "Contents/Resources/DesktopEngine/helpers"


def scope(name):
    return hashlib.sha256(name.encode()).hexdigest()


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def b64(data):
    return base64.b64encode(data).decode()


def user_keychain_state():
    run = lambda *a: subprocess.run(["security", *a], capture_output=True, text=True).stdout
    return run("list-keychains", "-d", "user"), run("default-keychain", "-d", "user")


def sign_app(app, key=True):
    subprocess.run(["codesign", "--force", "--sign", "-", "--options", "runtime", str(app)], check=True, capture_output=True)
    if key:
        subprocess.run([str(BUILD / "releasekey"), "sign-caller", str(BUILD / "test-release.key"), str(app)], check=True)


class World:
    """One simulated Mac account: a throwaway HOME with its own login keychain."""

    def __init__(self, root, name, staged=False):
        self.root = Path(root) / name
        self.home = self.root / "home"
        (self.home / "Library/Keychains").mkdir(parents=True)
        # macOS ties any file named login.keychain-db to the account password, so a
        # synthetic "earlier" keychain is prepared under another name, then renamed.
        self.login = self.home / "Library/Keychains/login.keychain-db"
        self.keychain = self.home / "Library/Keychains/staging.keychain-db" if staged else self.login
        assert REAL_HOME not in self.home.parents and self.home != REAL_HOME
        subprocess.run([str(BUILD / "mkkeychain"), str(self.keychain), PASSWORD], check=True,
                       env={"HOME": str(self.home), "PATH": "/usr/bin:/bin"})

    def finalize(self):
        os.rename(self.keychain, self.login)
        self.keychain = self.login

    def app(self, label, broker=V1, sign=True):
        app = self.root / "apps" / label / "Zag Loader.app"
        (app / HELPERS).mkdir(parents=True)
        (app / "Contents/MacOS").mkdir(parents=True)
        shutil.copy2(BUILD / "app-shim", app / "Contents/MacOS/ZagLoader")
        (app / "Contents/Info.plist").write_text(
            '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleExecutable</key><string>ZagLoader</string>'
            '<key>CFBundleIdentifier</key><string>app.zagstore.installer.test</string></dict></plist>')
        shutil.copy2(BUILD / "app-shim", app / HELPERS / "python3")      # another in-bundle executable
        shutil.copy2(broker, app / HELPERS / "zag-credential-broker")
        if sign:
            sign_app(app)
        return app

    def env(self):
        env = {k: v for k, v in os.environ.items() if not k.startswith("DYLD_")}
        env["HOME"] = str(self.home)
        return env

    def requests(self, app, requests, caller=None, timeout=120):
        """Send requests through the app's main executable (or another caller)."""
        caller = caller or Path(app) / "Contents/MacOS/ZagLoader"
        wire = "".join(json.dumps(r) + "\n" for r in requests).encode()
        result = subprocess.run([str(caller), str(Path(app) / HELPERS / "zag-credential-broker")], input=wire,
                                env=self.env(), capture_output=True, timeout=timeout)
        return [json.loads(line) for line in result.stdout.splitlines()]

    def call(self, app, op, kind="item", name="acct", data=None, **extra):
        request = {"op": op, "kind": kind, "scope": scope(name), **extra}
        if data is not None:
            request["data"] = b64(data)
        response = self.requests(app, [request])[0]
        value = base64.b64decode(response["data"]) if "data" in response else None
        return response["status"], value

    def legacy(self, kind, name, value, allow_all):
        service = {"item": "app.zagstore.desktop-installer.v1", "session": "app.zagstore.desktop-installer.session.v1"}[kind]
        trust = ["-A"] if allow_all else ["-T", "/usr/bin/true"]
        subprocess.run(["security", "add-generic-password", "-s", service, "-a", scope(name), "-w", value, *trust,
                        str(self.keychain)], check=True, env=self.env(), capture_output=True)
        return service

    def grant_broker(self, kind, service=None):
        """Simulate an earlier item that the broker may read: add the broker's
        cdhash to the synthetic item's partition list with the throwaway
        keychain's password (no UI). Real earlier items are never changed."""
        out = subprocess.run(["codesign", "-dvvv", "-a", subprocess.run(["uname", "-m"], capture_output=True, text=True)
                              .stdout.strip(), str(V1)], capture_output=True, text=True).stderr
        cdhash = next(l.split("=", 1)[1] for l in out.splitlines() if l.startswith("CDHash="))
        command = (["set-generic-password-partition-list", "-s", service] if kind == "password" else ["set-key-partition-list"])
        subprocess.run(["security", *command, "-S", f"apple-tool:,apple:,cdhash:{cdhash}", "-k", PASSWORD,
                        str(self.keychain)], check=True, env=self.env(), capture_output=True)

    def legacy_attributes(self, service, name):
        # Attributes only (never -w): no secret is read and no dialog can appear.
        return subprocess.run(["security", "find-generic-password", "-s", service, "-a", scope(name), str(self.keychain)],
                              env=self.env(), capture_output=True, text=True).stdout


class CredentialBrokerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        assert V1.is_file() and V2.is_file(), "run tests/build-tests.sh first"
        cls.before = user_keychain_state()
        cls.root = Path(tempfile.mkdtemp(prefix="zag-broker-tests.")).resolve()
        cls.frozen = sha(V1)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.root, ignore_errors=True)
        assert user_keychain_state() == cls.before, "user keychain search list or default keychain changed"

    def setUp(self):
        self.world = World(self.root, self._testMethodName)

    def tearDown(self):
        self.assertEqual(user_keychain_state(), self.before)

    # --- strict caller authentication -------------------------------------------------
    def test_only_the_release_signed_app_can_call(self):
        app = self.world.app("a")
        broker = app / HELPERS / "zag-credential-broker"
        self.assertEqual(self.world.call(app, "put", data=b"secret")[0], OK)
        # The bundled Python (any other in-bundle executable) is refused.
        self.assertEqual(self.world.requests(app, [{"op": "version"}], caller=app / HELPERS / "python3")[0]["status"], CALLER)
        # Running the broker directly: its peer is not the app.
        direct = subprocess.run([str(broker), "serve"], input=b'{"op":"version"}\n', env=self.world.env(), capture_output=True)
        self.assertEqual(direct.returncode, CALLER)
        # A copy of the app re-signed without the release key is refused.
        copy = self.world.root / "copy/Zag Loader.app"
        shutil.copytree(app, copy, symlinks=True)
        (copy / "Contents/Resources/ZagRelease.lproj/locversion.plist").unlink()
        sign_app(copy, key=False)
        self.assertEqual(self.world.call(copy, "get")[0], CALLER)
        # An app whose resources were modified after signing is refused.
        tampered = self.world.root / "tampered/Zag Loader.app"
        shutil.copytree(app, tampered, symlinks=True)
        (tampered / "Contents/Resources/DesktopEngine/desktop.py").write_text("print('modified')\n")
        self.assertEqual(self.world.call(tampered, "get")[0], CALLER)
        # A release signature from another app does not transfer.
        other = self.world.app("other")
        shutil.copy2(app / "Contents/Resources/ZagRelease.lproj/locversion.plist",
                     other / "Contents/Resources/ZagRelease.lproj/locversion.plist")
        (other / "Contents/Resources/extra.txt").write_text("x")
        sign_app(other, key=False)
        self.assertEqual(self.world.call(other, "get")[0], CALLER)
        self.assertEqual(self.world.call(app, "get"), (OK, b"secret"))

    def test_single_architecture_app_is_accepted(self):
        app = self.world.app("thin", sign=False)
        main = app / "Contents/MacOS/ZagLoader"
        native = subprocess.run(["uname", "-m"], capture_output=True, text=True).stdout.strip()
        subprocess.run(["lipo", str(main), "-thin", native, "-output", str(main)], check=True)
        sign_app(app)
        self.assertEqual(self.world.call(app, "put", data=b"thin")[0], OK)
        self.assertEqual(self.world.call(app, "get"), (OK, b"thin"))

    # --- silent creation, reads, relaunch --------------------------------------------------
    def test_silent_creation_reads_and_relaunch(self):
        app = self.world.app("a")
        self.assertEqual(self.world.call(app, "get")[0], MISSING)
        self.assertEqual(self.world.call(app, "put", data=b"synthetic-session-1")[0], OK)
        for _ in range(4):
            self.assertEqual(self.world.call(app, "get"), (OK, b"synthetic-session-1"))
        responses = self.world.requests(app, [{"op": "get", "kind": "item", "scope": scope("acct")}] * 20)
        self.assertEqual([r["status"] for r in responses], [OK] * 20)

    # --- bundle replacement, upgrades, re-signing, packaging ------------------------------
    def test_upgrade_with_the_frozen_broker(self):
        old = self.world.app("1.2.4")
        self.assertEqual(self.world.call(old, "put", data=b"secret")[0], OK)
        new = self.world.app("1.2.5", sign=False)
        (new / "Contents/Resources/version.txt").write_text("1.2.5")        # different app, same frozen broker
        sign_app(new)
        shutil.rmtree(old.parent)
        self.assertEqual(sha(new / HELPERS / "zag-credential-broker"), self.frozen)
        self.assertEqual(self.world.call(new, "get"), (OK, b"secret"))

    def test_re_signing_the_app_keeps_access(self):
        app = self.world.app("a")
        self.assertEqual(self.world.call(app, "put", data=b"secret")[0], OK)
        subprocess.run(["codesign", "--force", "--sign", "-", "--options", "runtime", str(app)], check=True, capture_output=True)
        self.assertEqual(sha(app / HELPERS / "zag-credential-broker"), self.frozen)
        subprocess.run([str(BUILD / "releasekey"), "sign-caller", str(BUILD / "test-release.key"), str(app)], check=True)
        self.assertEqual(self.world.call(app, "get"), (OK, b"secret"))

    def test_re_signing_the_broker_loses_access_without_a_dialog(self):
        app = self.world.app("a")
        self.assertEqual(self.world.call(app, "put", data=b"secret")[0], OK)
        subprocess.run(["codesign", "--force", "--sign", "-", "--options", "runtime", "--identifier", "x.changed",
                        str(app / HELPERS / "zag-credential-broker")], check=True, capture_output=True)
        sign_app(app)
        self.assertNotEqual(sha(app / HELPERS / "zag-credential-broker"), self.frozen)
        self.assertEqual(self.world.call(app, "get")[0], PERMISSION)

    def test_packaging_preserves_the_broker_byte_for_byte(self):
        app = self.world.app("a")
        self.assertEqual(self.world.call(app, "put", data=b"secret")[0], OK)
        staged = self.world.root / "staged"
        staged.mkdir()
        subprocess.run(["ditto", str(app), str(staged / "Zag Loader.app")], check=True)
        archive, unzipped = self.world.root / "release.zip", self.world.root / "unzipped"
        subprocess.run(["ditto", "-c", "-k", "--keepParent", str(staged / "Zag Loader.app"), str(archive)], check=True)
        subprocess.run(["ditto", "-x", "-k", str(archive), str(unzipped)], check=True)
        dmg, mount, installed = self.world.root / "release.dmg", self.world.root / "mnt", self.world.root / "installed"
        subprocess.run(["hdiutil", "create", "-quiet", "-fs", "HFS+", "-format", "UDZO", "-srcfolder", str(staged),
                        "-volname", "ZagBrokerTest", str(dmg)], check=True)
        mount.mkdir(); installed.mkdir()
        subprocess.run(["hdiutil", "attach", "-quiet", "-nobrowse", "-readonly", "-mountpoint", str(mount), str(dmg)], check=True)
        try:
            subprocess.run(["ditto", str(mount / "Zag Loader.app"), str(installed / "Zag Loader.app")], check=True)
        finally:
            subprocess.run(["hdiutil", "detach", "-quiet", str(mount)], check=True)
        shutil.rmtree(app.parent)
        for copy in (unzipped / "Zag Loader.app", installed / "Zag Loader.app"):
            self.assertEqual(sha(copy / HELPERS / "zag-credential-broker"), self.frozen)
            self.assertEqual(self.world.call(copy, "get"), (OK, b"secret"))

    # --- successor handover ------------------------------------------------------------------
    def successor_app(self, label, sign_successor=True, harden=True):
        app = self.world.app(label, broker=V2, sign=False)
        broker = app / HELPERS / "zag-credential-broker"
        shutil.copy2(V1, app / HELPERS / "zag-credential-broker-previous")
        shutil.copy2(BUILD / "attack", app / HELPERS / "attack")
        if not harden:
            subprocess.run(["codesign", "--force", "--sign", "-", str(broker)], check=True, capture_output=True)
        if sign_successor:
            subprocess.run([str(BUILD / "releasekey"), "sign-successor", str(BUILD / "test-release.key"), str(broker)],
                           check=harden, capture_output=True)       # releasekey refuses unhardened code
        sign_app(app)
        return app

    def test_successor_adopts_the_vault_silently_and_refuses_impostors(self):
        old = self.world.app("1.2.4")
        self.assertEqual(self.world.call(old, "put", data=b"secret")[0], OK)
        for label, app in {"unsigned successor": self.successor_app("unsigned", sign_successor=False),
                           "unhardened successor": self.successor_app("unhardened", harden=False)}.items():
            self.assertEqual(self.world.call(app, "get")[0], PERMISSION, label)
        new = self.successor_app("2.0")
        helpers = new / HELPERS
        attack = subprocess.run([str(new / "Contents/MacOS/ZagLoader"), str(helpers / "attack")], input=b"",
                                env=self.world.env(), capture_output=True)
        direct = subprocess.run([str(helpers / "attack"), "direct", str(helpers / "zag-credential-broker-previous")],
                                env=self.world.env(), capture_output=True, text=True, timeout=60)
        self.assertEqual(direct.stdout.split()[0], "0")            # the previous broker gave an impostor nothing
        self.assertEqual(self.world.call(new, "get"), (OK, b"secret"))
        self.assertEqual(self.world.call(new, "put", name="acct2", data=b"v2")[0], OK)
        self.assertEqual(self.world.call(old, "get", name="acct2"), (OK, b"v2"))
        shutil.rmtree(old.parent)
        (helpers / "zag-credential-broker-previous").unlink()
        sign_app(new)                                     # the next release is a newly signed bundle
        self.assertEqual(self.world.call(new, "get"), (OK, b"secret"))
        del attack

    # --- vault -----------------------------------------------------------------------------------
    def vault(self):
        return self.world.home / "Library/Application Support/Zag Loader/Credentials/vault.v1"

    def test_encryption_kind_and_account_isolation(self):
        app = self.world.app("a")
        self.assertEqual(self.world.call(app, "put", name="alice", data=b"ALICE-SYNTHETIC")[0], OK)
        self.assertEqual(self.world.call(app, "put", kind="session", name="alice", data=b"ALICE-SESSION-SYNTHETIC")[0], OK)
        self.assertEqual(self.world.call(app, "put", name="bob", data=b"BOB-SYNTHETIC")[0], OK)
        self.assertNotIn(b"SYNTHETIC", self.vault().read_bytes())
        self.assertEqual(oct(self.vault().stat().st_mode & 0o777), "0o600")
        self.assertEqual(oct(self.vault().parent.stat().st_mode & 0o777), "0o700")
        self.assertEqual(self.world.call(app, "get", name="alice"), (OK, b"ALICE-SYNTHETIC"))
        self.assertEqual(self.world.call(app, "get", kind="session", name="alice"), (OK, b"ALICE-SESSION-SYNTHETIC"))
        self.assertEqual(self.world.call(app, "get", kind="session", name="bob")[0], MISSING)
        self.assertEqual(self.world.call(app, "delete", kind="session", name="alice")[0], OK)
        self.assertEqual(self.world.call(app, "exists", kind="session", name="alice")[0], MISSING)
        self.assertEqual(self.world.call(app, "get", name="alice"), (OK, b"ALICE-SYNTHETIC"))
        self.assertEqual(self.world.requests(app, [{"op": "get", "kind": "item", "scope": "x"}])[0]["status"], 2)
        self.assertEqual(self.world.requests(app, [{"op": "get", "kind": "other", "scope": scope("a")}])[0]["status"], 2)

    def test_tamper_detection(self):
        app = self.world.app("a")
        for name in ("alice", "bob"):
            self.assertEqual(self.world.call(app, "put", name=name, data=name.encode() * 4)[0], OK)
        original = self.vault().read_bytes()
        document = json.loads(original)

        def variant(change):
            value = json.loads(original)
            change(value)
            return value

        def flip(value):
            record = bytearray(base64.b64decode(value["records"][scope("alice")]))
            record[20] ^= 1
            value["records"][scope("alice")] = b64(bytes(record))

        cases = {
            "flipped ciphertext": variant(flip),
            "records swapped": variant(lambda v: v["records"].update({scope("alice"): document["records"][scope("bob")],
                                                                        scope("bob"): document["records"][scope("alice")]})),
            "record removed": variant(lambda v: v["records"].pop(scope("bob"))),
            "forged tag": variant(lambda v: v.update(mac=b64(b"\0" * 32))),
        }
        for label, value in cases.items():
            self.vault().write_text(json.dumps(value))
            os.chmod(self.vault(), 0o600)
            self.assertEqual(self.world.call(app, "get", name="alice")[0], TAMPER, label)
            self.assertEqual(self.world.call(app, "put", name="carol", data=b"x")[0], TAMPER, label)
        self.vault().write_bytes(original)
        os.chmod(self.vault(), 0o644)
        self.assertEqual(self.world.call(app, "get", name="alice")[0], TAMPER)
        os.chmod(self.vault(), 0o600)
        self.assertEqual(self.world.call(app, "get", name="alice"), (OK, b"alice" * 4))

    def test_a_vault_without_its_key_is_never_overwritten(self):
        app = self.world.app("a")
        self.assertEqual(self.world.call(app, "put", data=b"secret")[0], OK)
        other = World(self.root, self._testMethodName + "-other")
        target = other.home / "Library/Application Support/Zag Loader/Credentials"
        target.mkdir(parents=True)
        os.chmod(target, 0o700)
        shutil.copy2(self.vault(), target / "vault.v1")
        before = (target / "vault.v1").read_bytes()
        other_app = other.app("a")
        self.assertEqual(other.call(other_app, "get")[0], TAMPER)
        self.assertEqual(other.call(other_app, "put", data=b"x")[0], TAMPER)
        self.assertEqual((target / "vault.v1").read_bytes(), before)

    def test_concurrent_access(self):
        app = self.world.app("a")
        self.assertEqual(self.world.call(app, "put", name="seed", data=b"seed")[0], OK)
        shim, broker = app / "Contents/MacOS/ZagLoader", app / HELPERS / "zag-credential-broker"
        processes = []
        for index in range(16):
            request = ({"op": "put", "kind": "item", "scope": scope(f"acct{index}"), "data": b64(f"value-{index}".encode())}
                       if index % 3 else {"op": "get", "kind": "item", "scope": scope("seed")})
            process = subprocess.Popen([str(shim), str(broker)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=self.world.env())
            processes.append((index, process, json.dumps(request).encode() + b"\n"))
        for index, process, wire in processes:
            out, _ = process.communicate(wire, timeout=120)
            response = json.loads(out)
            self.assertEqual(response["status"], OK, index)
            if index % 3 == 0:
                self.assertEqual(base64.b64decode(response["data"]), b"seed")
        for index in range(16):
            if index % 3:
                self.assertEqual(self.world.call(app, "get", name=f"acct{index}"), (OK, f"value-{index}".encode()))

    def test_interrupted_writes_leave_a_consistent_vault(self):
        app = self.world.app("a")
        shim, broker = app / "Contents/MacOS/ZagLoader", app / HELPERS / "zag-credential-broker"
        self.assertEqual(self.world.call(app, "put", name="sentinel", data=b"stable")[0], OK)
        values, killed = {b"start"}, 0
        self.assertEqual(self.world.call(app, "put", name="big", data=b"start")[0], OK)
        random.seed(7)
        for attempt in range(20):
            value = (f"round-{attempt}-".encode() * 60000)[:700_000]
            values.add(value)
            process = subprocess.Popen([str(shim), str(broker)], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL,
                                       env=self.world.env())
            process.stdin.write(json.dumps({"op": "put", "kind": "item", "scope": scope("big"), "data": b64(value)}).encode() + b"\n")
            process.stdin.flush()
            time.sleep(random.uniform(0.0, 0.15))
            if process.poll() is None:
                subprocess.run(["pkill", "-9", "-P", str(process.pid)])
                killed += 1
            process.stdin.close()
            process.wait(timeout=60)
        self.assertGreater(killed, 0)
        self.assertEqual(self.world.call(app, "get", name="sentinel"), (OK, b"stable"))
        code, value = self.world.call(app, "get", name="big")
        self.assertEqual(code, OK)
        self.assertIn(value, values)

    def test_locked_keychain_is_reported_without_a_dialog(self):
        app = self.world.app("a")
        self.assertEqual(self.world.call(app, "put", data=b"secret")[0], OK)
        subprocess.run(["security", "lock-keychain", str(self.world.keychain)], check=True, env=self.world.env())
        for op in ("get", "put", "exists"):
            self.assertEqual(self.world.call(app, op, data=b"x")[0], LOCKED, op)

    # --- earlier (legacy) credentials --------------------------------------------------------
    def test_earlier_items_from_another_program_are_never_read_silently(self):
        # Even "allow all applications" items carry their creator's partition: no
        # other binary can read them without a dialog. Reported (12), never changed.
        app = self.world.app("a")
        service = self.world.legacy("session", "alice", "LEGACY-SESSION", allow_all=True)
        before = self.world.legacy_attributes(service, "alice")
        self.assertIn("acct", before)
        self.assertEqual(self.world.call(app, "get", kind="session", name="alice")[0], LEGACY)
        self.assertEqual(self.world.call(app, "exists", kind="session", name="alice")[0], LEGACY)
        self.assertEqual(self.world.legacy_attributes(service, "alice"), before)
        # Only an explicit Sign Out removes a saved session; macOS allows that silently here.
        response = self.world.requests(app, [{"op": "delete", "kind": "session", "scope": scope("alice")}])[0]
        self.assertEqual((response["status"], response.get("legacy")), (OK, "removed"))
        self.assertEqual(self.world.legacy_attributes(service, "alice"), "")

    def test_inaccessible_legacy_credentials_are_reported_and_left_untouched(self):
        app = self.world.app("a")
        service = self.world.legacy("item", "adi", "PROTECTED-ADI", allow_all=False)
        session_service = self.world.legacy("session", "bob", "PROTECTED-SESSION", allow_all=False)
        before = (self.world.legacy_attributes(service, "adi"), self.world.legacy_attributes(session_service, "bob"))
        self.assertEqual(self.world.call(app, "get", name="adi")[0], LEGACY)
        self.assertEqual(self.world.call(app, "get", kind="session", name="bob")[0], LEGACY)
        self.assertEqual(self.world.call(app, "exists", kind="session", name="bob")[0], LEGACY)
        response = self.world.requests(app, [{"op": "delete", "kind": "session", "scope": scope("bob")}])[0]
        self.assertEqual((response["status"], response.get("legacy")), (OK, "inaccessible"))   # protected: untouched
        self.assertEqual(self.world.call(app, "put", name="adi", data=b"x")[0], OK)       # a new value goes to the vault
        self.assertEqual(self.world.call(app, "get", name="adi"), (OK, b"x"))
        self.assertEqual((self.world.legacy_attributes(service, "adi"),
                          self.world.legacy_attributes(session_service, "bob")), before)
        self.assertFalse(self.vault().exists() and b"PROTECTED" in self.vault().read_bytes())

    def test_recover_key_never_exports_another_programs_key(self):
        app = self.world.app("a")
        work = self.world.root / "identity"
        work.mkdir()
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=Zag Synthetic",
                        "-days", "2", "-keyout", str(work / "k.pem"), "-out", str(work / "c.pem")], check=True, capture_output=True)
        subprocess.run(["openssl", "pkcs12", "-export", "-inkey", str(work / "k.pem"), "-in", str(work / "c.pem"),
                        "-passout", "pass:synthetic", "-out", str(work / "i.p12")], check=True, capture_output=True)
        subprocess.run(["security", "import", str(work / "i.p12"), "-k", str(self.world.keychain), "-P", "synthetic", "-A"],
                       check=True, env=self.world.env(), capture_output=True)
        der = subprocess.run(["openssl", "x509", "-in", str(work / "c.pem"), "-outform", "DER"], check=True, capture_output=True).stdout
        # The identity exists but its key belongs to another program: reported, not exported.
        self.assertEqual(self.world.requests(app, [{"op": "recover-key", "data": b64(der)}])[0]["status"], LEGACY)
        other = subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=Other",
                                "-days", "2", "-keyout", "/dev/null", "-outform", "DER"], check=True, capture_output=True).stdout
        self.assertEqual(self.world.requests(app, [{"op": "recover-key", "data": b64(other)}])[0]["status"], MISSING)


if __name__ == "__main__":
    unittest.main(verbosity=2)
