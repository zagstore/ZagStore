"""Test-only runner: executes a helper confined to one disposable keychain.

The helper is started directly with DYLD_INSERT_LIBRARIES (never through a
SIP-protected launcher, which would strip it). The isolation library writes
"loaded" from its constructor, before main(); a fresh log per call proves the
confinement was active in that very process, otherwise the run is refused.
A second guard: every call is preceded by a zero-Keychain canary of the same
binary through the same launcher.
"""
import os
import pathlib
import secrets
import subprocess
import tempfile


class NotIsolated(RuntimeError):
    pass


class Isolated:
    def __init__(self, root, shim):
        self.root = pathlib.Path(root).resolve()
        self.shim = pathlib.Path(shim).resolve()
        if "/Library/Keychains" in str(self.root):
            raise NotIsolated("test root inside the user Keychain folder")

    def keychain(self, name, password="test-pass"):
        path = self.root / (name + "-" + secrets.token_hex(4) + ".keychain-db")
        subprocess.run(["security", "create-keychain", "-p", password, str(path)], check=True)
        listed = subprocess.run(["security", "list-keychains", "-d", "user"], capture_output=True, text=True).stdout
        if str(self.root) in listed:
            raise NotIsolated("a test keychain entered the user search list")
        return path

    def _env(self, keychain, log):
        env = {k: v for k, v in os.environ.items() if not k.startswith("DYLD_")}
        env.update(ZAG_TEST_ROOT=str(self.root), ZAG_TEST_KEYCHAIN=str(keychain), ZAG_TEST_LOG=str(log),
                   DYLD_INSERT_LIBRARIES=str(self.shim))
        return env

    def run(self, helper, keychain, *args, data=None, timeout=30):
        keychain = pathlib.Path(keychain).resolve()
        if not (keychain.is_file() and keychain.parent == self.root):
            raise NotIsolated("keychain outside the test root")
        with tempfile.TemporaryDirectory(dir=self.root) as scratch:
            canary = pathlib.Path(scratch) / "canary.log"
            subprocess.run([str(helper), "read-session", "not-a-scope"], env=self._env(keychain, canary),
                           capture_output=True, timeout=timeout)
            if not canary.is_file() or canary.read_text().splitlines()[:1] != ["loaded"]:
                raise NotIsolated(f"isolation library did not load into {helper}")
            log = pathlib.Path(scratch) / "call.log"
            result = subprocess.run([str(helper), *args], input=data, env=self._env(keychain, log),
                                    capture_output=True, timeout=timeout)
            calls = log.read_text().splitlines() if log.is_file() else []
            if calls[:1] != ["loaded"]:
                raise NotIsolated(f"isolation library missing from the {args[0]} call")
            result.calls = calls[1:]
            return result
