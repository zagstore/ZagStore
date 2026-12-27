"""Interactive desktop provisioning orchestration and macOS adapters."""

import base64
from contextlib import contextmanager
import datetime as dt
from getpass import GetPassWarning, getpass
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import ssl
import stat
import subprocess
import tempfile
import time
from urllib.parse import urlsplit
import warnings
import uuid
import zipfile


def require(condition, message):
    if not condition:
        raise ValueError(message)


def provider_origin(value):
    url = urlsplit(value)
    require(url.scheme == "https" and url.hostname and url.netloc == url.hostname
            and re.fullmatch(r"[a-z0-9.-]+", url.hostname)
            and url.path in ("", "/") and not url.query and not url.fragment,
            "Set ZAG_ANISETTE_URL to the HTTPS origin of the authorized anisette v3 service")
    return f"https://{url.hostname}"


def scope(*parts):
    return hashlib.sha256(json.dumps(parts, separators=(",", ":")).encode()).hexdigest()


def renewal_receipt_scope(udid, bundle):
    return scope("desktop-renewal-receipt-v1", udid.casefold(), bundle)


def save_renewal_receipt(store, portal, result, evidence):
    """Persist locally after successful installed bundle/version readback only.

    This is historical installation evidence, NOT current executable identity.
    Never use it alone to authorize profile installation or report renewal.
    """
    bundle, build = result["installed_bundle"], result["build"]
    team, udid = portal.team, portal.udid
    require(re.fullmatch(r"[A-Z0-9]{10}", team) and
            re.fullmatch(r"(?:[a-fA-F0-9]{40}|[a-fA-F0-9]{8}-[a-fA-F0-9]{16})", udid),
            "Invalid renewal receipt device or team")
    require(isinstance(portal.account_id, str) and 0 < len(portal.account_id) <= 128
            and isinstance(portal.email, str) and 0 < len(portal.email) <= 320,
            "Invalid renewal receipt owner")
    leaf = hashlib.sha256(portal.identity.certificate).hexdigest()
    require(evidence.get("bundle_identifier") == bundle and evidence.get("build") == build
            and evidence.get("signer_sha256") == leaf, "Renewal receipt signing evidence mismatch")
    rows = evidence.get("renewal_components")
    require(isinstance(rows, list) and 1 <= len(rows) <= 32 and len(rows) == evidence.get("components"),
            "Missing verified renewal components")
    seen = set()
    for row in rows:
        identifier = row.get("identifier")
        require(isinstance(identifier, str) and (identifier == bundle or identifier.startswith(bundle + "."))
                and identifier not in seen, "Invalid renewal component identifier")
        seen.add(identifier)
        require(row.get("cdhash") is None or (isinstance(row["cdhash"], str)
                and re.fullmatch(r"[a-f0-9]{40}", row["cdhash"])), "Invalid code identity")
        require(isinstance(row.get("profile_uuid"), str) and
                re.fullmatch(r"[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}", row["profile_uuid"])
                and re.fullmatch(r"[a-f0-9]{64}", row.get("profile_sha256", "")), "Invalid renewal profile evidence")
        entitlements = plistlib.loads(base64.b64decode(row["signed_entitlements"], validate=True))
        require(entitlements.get("application-identifier") == team + "." + identifier and
                entitlements.get("com.apple.developer.team-identifier") == team,
                "Renewal component signing entitlements mismatch")
        for field in ("profile_expires", "certificate_expires"):
            expiry = dt.datetime.fromisoformat(row[field])
            require(expiry.tzinfo is not None, "Invalid renewal expiration")
    require(bundle in seen, "Missing main application evidence")
    payload = json.dumps({"schema": 1, "device": udid.casefold(), "bundle": bundle,
                          "version": result["version"], "build": build,
                          "team": team, "account_id": portal.account_id, "account": portal.email.casefold(),
                          "signer_sha256": leaf, "components": rows,
                          "artifact_sha256": evidence["sha256"]},
                         separators=(",", ":")).encode()
    require(len(payload) <= 64 * 1024, "Renewal receipt exceeds storage limit")
    key = renewal_receipt_scope(udid, bundle)
    store.write(key, payload)
    require(store.read(key) == payload, "Renewal receipt Keychain readback failed")


def command(args, data=None, stage="Desktop helper"):
    result = subprocess.run(args, input=data, capture_output=True, timeout=120)
    require(result.returncode == 0, f"{stage} failed (exit {result.returncode})")
    return result.stdout


# Helper exit codes (DesktopSigner.swift KeychainExit).
KEYCHAIN_MISSING, KEYCHAIN_PERMISSION, KEYCHAIN_LOCKED, KEYCHAIN_DENIED, KEYCHAIN_CANCELLED = 3, 4, 5, 6, 7
# A quiet call never waits for a person (no dialog is possible), so this bound
# only catches a stuck helper. The interactive repeat has no bound: the user may
# be typing a password into the macOS dialog, which also offers Cancel.
KEYCHAIN_QUIET_TIMEOUT = 60
# The graphical transport's approve (Channel.ask), registered by zag_loader.py.
# Without it, nothing interactive is attempted (command line, session status).
KEYCHAIN_APPROVE = None
KEYCHAIN_OUTCOMES = frozenset({"permission_required", "locked", "granted", "denied", "cancelled",
                               "missing", "removed", "still_present", "failed",
                               "migrated", "legacy_protected", "legacy_untouched"})


class KeychainUnavailable(ValueError):
    """macOS did not give access; nothing was read, written or removed."""

    def __init__(self, message, outcome):
        super().__init__(message)
        self.outcome = outcome


class Keychain:
    """The macOS login keychain through the desktop helper.

    Each call is first made non-interactively. Items saved by an earlier helper
    build need permission once (the helper is unsigned until 1.2.4), and a locked
    keychain needs unlocking: Zag Loader explains that first, and only after the
    user continues does it repeat the call interactively so macOS can ask. One
    explanation per run; a denial or cancellation is not asked again in the run.
    Inaccessible items are never deleted or recreated to work around a refusal."""

    def __init__(self, helper):
        self.helper = helper
        self.explained = False
        self.refused = None

    def _timeline(self, operation, outcome):
        if KEYCHAIN_APPROVE is not None:
            auth_timeline(KEYCHAIN_APPROVE, "keychain_access", operation=operation, keychain=outcome)

    def _refusal(self, code):
        import ui_protocol
        if code == KEYCHAIN_LOCKED:
            return KeychainUnavailable(ui_protocol.KEYCHAIN_LOCKED, "locked")
        if code == KEYCHAIN_CANCELLED:
            return KeychainUnavailable(ui_protocol.KEYCHAIN_CANCELLED, "cancelled")
        return KeychainUnavailable(ui_protocol.KEYCHAIN_DENIED, "denied")

    def _call(self, operation, arguments, data=None):
        quiet = subprocess.run([self.helper, operation, *arguments], input=data,
                               capture_output=True, timeout=KEYCHAIN_QUIET_TIMEOUT)
        if quiet.returncode not in (KEYCHAIN_PERMISSION, KEYCHAIN_LOCKED):
            return quiet
        import ui_protocol
        self._timeline(operation, "locked" if quiet.returncode == KEYCHAIN_LOCKED else "permission_required")
        if self.refused is not None:
            raise self._refusal(self.refused)
        approve = KEYCHAIN_APPROVE
        channel = getattr(approve, "__self__", None)
        if not isinstance(channel, ui_protocol.Channel):
            raise self._refusal(KEYCHAIN_LOCKED if quiet.returncode == KEYCHAIN_LOCKED else KEYCHAIN_DENIED)
        if not self.explained or quiet.returncode == KEYCHAIN_LOCKED:
            explanation = (ui_protocol.KEYCHAIN_EXPLAIN_LOCKED if quiet.returncode == KEYCHAIN_LOCKED
                           else ui_protocol.KEYCHAIN_EXPLAIN_PERMISSION)
            try:
                accepted = confirm_action(approve, explanation, "KEYCHAIN", "Continue") == "KEYCHAIN"
            except ui_protocol.PromptCancelled:
                accepted = False
            if not accepted:
                self.refused = KEYCHAIN_CANCELLED
                self._timeline(operation, "cancelled")
                raise self._refusal(KEYCHAIN_CANCELLED)
            self.explained = True
        channel.keychain("waiting")
        try:
            process = subprocess.Popen([self.helper, operation, *arguments, "--interactive"],
                                       stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            stdout, stderr = process.communicate(data)
        finally:
            channel.keychain("finished")
        result = subprocess.CompletedProcess(process.args, process.returncode, stdout, stderr)
        if result.returncode in (KEYCHAIN_DENIED, KEYCHAIN_CANCELLED, KEYCHAIN_LOCKED, KEYCHAIN_PERMISSION):
            self.refused = result.returncode
            self._timeline(operation, {KEYCHAIN_CANCELLED: "cancelled", KEYCHAIN_LOCKED: "locked"}.get(result.returncode, "denied"))
            raise self._refusal(result.returncode)
        self._timeline(operation, "granted" if result.returncode in (0, KEYCHAIN_MISSING) else "failed")
        return result

    def read(self, item):
        result = self._call("read", [item])
        if result.returncode == KEYCHAIN_MISSING:
            return None
        require(result.returncode == 0, "Could not read desktop installer Keychain item")
        return result.stdout

    def write(self, item, value):
        require(self._call("write", [item], value).returncode == 0, "Keychain write failed")

    def read_session(self, item):
        result = self._call("read-session", [item])
        if result.returncode == KEYCHAIN_MISSING:
            return None
        require(result.returncode == 0, "Could not read saved Apple ID session")
        return result.stdout

    def write_session(self, item, value):
        require(self._call("write-session", [item], value).returncode == 0, "Keychain session write failed")

    def session_exists(self, item):
        """Whether a saved session item exists; its secret is never read."""
        result = subprocess.run([self.helper, "exists-session", item], capture_output=True,
                                timeout=KEYCHAIN_QUIET_TIMEOUT)
        if result.returncode == KEYCHAIN_LOCKED:
            raise self._refusal(KEYCHAIN_LOCKED)
        require(result.returncode in (0, KEYCHAIN_MISSING), "Keychain session check failed")
        return result.returncode == 0

    def delete_session(self, item):
        """Remove a saved session, then confirm it is gone (without reading it)."""
        import ui_protocol
        result = self._call("delete-session", [item])
        require(result.returncode == 0, "Keychain session deletion failed")
        if self.session_exists(item):
            self._timeline("delete-session", "still_present")
            raise ValueError(ui_protocol.KEYCHAIN_NOT_REMOVED)
        self._timeline("delete-session", "removed")

    def recover_key(self, certificate):
        result = self._call("recover-key", [], certificate)
        if result.returncode == KEYCHAIN_MISSING:
            return None
        require(result.returncode == 0 and 0 < len(result.stdout) <= 32768,
                "Could not recover the local signing identity")
        return result.stdout


CREDENTIAL_LEGACY_PROTECTED = 12
CREDENTIAL_RECORD_LIMIT = 1024 * 1024


class LegacyCredentialInaccessible(KeychainUnavailable):
    """A credential saved by an earlier version that macOS will not release
    without a dialog. It is never changed or deleted; the vault may hold a new
    credential for the same scope, which then always takes precedence."""


class BrokerStore:
    """macOS credentials through Zag Loader's credential broker.

    The broker (credential-broker/) is the only Keychain client: one silent
    master-key item, every credential in its authenticated encrypted vault. It
    accepts requests only from the release-signed Zag Loader app, which relays
    this process's requests over its private pipe, so the bundled Python runtime
    started by anything else cannot reach it. No call can show a macOS dialog.
    A credential saved by an earlier version is migrated silently when macOS
    allows it (verified by read-back in the broker) and otherwise reported and
    left untouched: nothing is deleted, reset or re-created to work around it."""

    def __init__(self, transport):
        self.transport = transport

    def _timeline(self, operation, outcome):
        if KEYCHAIN_APPROVE is not None:
            auth_timeline(KEYCHAIN_APPROVE, "keychain_access", operation=operation, keychain=outcome)

    def _request(self, op, kind=None, item=None, data=None):
        request = {"op": op}
        if kind is not None:
            require(isinstance(item, str) and re.fullmatch(r"[0-9a-f]{64}", item), "Invalid credential scope")
            request.update(kind=kind, scope=item)
        if data is not None:
            require(isinstance(data, bytes) and len(data) <= CREDENTIAL_RECORD_LIMIT, "Invalid credential value")
            request["data"] = base64.b64encode(data).decode("ascii")
        reply = self.transport(request)
        require(type(reply) is dict and type(reply.get("status")) is int, "Invalid credential broker reply")
        status = reply["status"]
        import ui_protocol
        if status == KEYCHAIN_LOCKED:
            self._timeline(op, "locked")
            raise KeychainUnavailable(ui_protocol.KEYCHAIN_LOCKED, "locked")
        if status == CREDENTIAL_LEGACY_PROTECTED:
            self._timeline(op, "legacy_protected")
            raise LegacyCredentialInaccessible(ui_protocol.KEYCHAIN_DENIED, "denied")
        if status == KEYCHAIN_PERMISSION:
            self._timeline(op, "permission_required")
            raise KeychainUnavailable(ui_protocol.KEYCHAIN_DENIED, "denied")
        if reply.get("migrated") is True:
            self._timeline(op, "migrated")
        return status, reply

    def _value(self, reply):
        try:
            value = base64.b64decode(reply.get("data", ""), validate=True)
        except (ValueError, TypeError) as error:
            raise ValueError("Invalid credential broker reply") from error
        require(len(value) <= CREDENTIAL_RECORD_LIMIT, "Invalid credential broker reply")
        return value

    def _read(self, kind, item, failure):
        status, reply = self._request("get", kind, item)
        if status == KEYCHAIN_MISSING:
            return None
        require(status == 0 and "data" in reply, failure)
        return self._value(reply)

    def read(self, item):
        return self._read("item", item, "Could not read desktop installer credential")

    def write(self, item, value):
        require(self._request("put", "item", item, value)[0] == 0, "Credential write failed")

    def read_session(self, item):
        try:
            return self._read("session", item, "Could not read saved Apple ID session")
        except LegacyCredentialInaccessible:
            return None           # sign in again; the new session is saved in the vault

    def write_session(self, item, value):
        require(self._request("put", "session", item, value)[0] == 0, "Credential session write failed")

    def session_exists(self, item):
        """Whether a usable saved session exists; its secret is not returned."""
        try:
            status, _ = self._request("exists", "session", item)
        except KeychainUnavailable as error:
            if error.outcome == "locked":
                raise
            return False          # an earlier, protected session cannot be used (left untouched)
        require(status in (0, KEYCHAIN_MISSING), "Credential session check failed")
        return status == 0

    def delete_session(self, item):
        """Remove a saved session from the vault (and an earlier copy when macOS
        allows it silently), then confirm Zag Loader can no longer use it."""
        import ui_protocol
        status, reply = self._request("delete", "session", item)
        require(status == 0, "Credential session deletion failed")
        if self.session_exists(item):
            self._timeline("delete-session", "still_present")
            raise ValueError(ui_protocol.KEYCHAIN_NOT_REMOVED)
        self._timeline("delete-session", "legacy_untouched" if reply.get("legacy") == "inaccessible" else "removed")

    def recover_key(self, certificate):
        require(isinstance(certificate, bytes) and 0 < len(certificate) <= 32768, "Invalid recovery certificate")
        status, reply = self._request("recover-key", data=certificate)
        if status == KEYCHAIN_MISSING:
            return None
        require(status == 0 and "data" in reply, "Could not recover the local signing identity")
        key = self._value(reply)
        require(0 < len(key) <= 32768, "Could not recover the local signing identity")
        return key


def credential_transport():
    """The private relay to the credential broker, provided only by the app."""
    relay = os.environ.get("ZAG_CREDENTIAL_RELAY")
    if relay == "channel":
        import ui_protocol
        channel = ui_protocol.ACTIVE_CHANNEL
        return channel.credential if channel is not None else None
    if relay == "stdio":
        import ui_protocol
        return ui_protocol.stdio_credential
    return None


def bundled_engine():
    return ".app/Contents/Resources/DesktopEngine/" in str(Path(__file__).resolve())


def credential_store(helper):
    if os.name == "nt":
        from windows_credentials import WindowsCredentials
        return WindowsCredentials()
    transport = credential_transport()
    if transport is not None:
        return BrokerStore(transport)
    # A packaged app never falls back to direct Keychain access.
    require(not bundled_engine(), "Zag Loader's saved credentials are available only inside the Zag Loader app")
    return Keychain(helper)       # development checkout only


def read_legacy_local_quiet(helper, item, maximum=32768):
    """Only the verified current packaged signer's documented quiet mode."""
    require(os.name != "nt" and re.fullmatch(r"[0-9a-f]{64}", item)
            and maximum in (32768, 65536), "Invalid original signing key recovery")
    result = subprocess.run([helper, "read", item], stdin=subprocess.DEVNULL,
                            capture_output=True, timeout=KEYCHAIN_QUIET_TIMEOUT)
    if result.returncode in (KEYCHAIN_MISSING, KEYCHAIN_PERMISSION, KEYCHAIN_DENIED):
        return None
    if result.returncode in (KEYCHAIN_LOCKED, KEYCHAIN_CANCELLED):
        raise Keychain(helper)._refusal(result.returncode)
    require(result.returncode == 0 and 0 < len(result.stdout) <= maximum,
            "Could not recover the local signing identity")
    return result.stdout


def _read_legacy_local_once(helper, item, approve, receipt):
    from ui_protocol import Channel
    channel = getattr(approve, "__self__", None)
    require(os.name != "nt" and isinstance(channel, Channel)
            and re.fullmatch(r"[0-9a-f]{64}", item), "Invalid original signing key recovery")
    message = ("Restore the saved installation record from this Mac? macOS may ask for your Mac password. "
               "Choose Allow, not Always Allow. Only this installation record will be read."
               if receipt else
               "Allow one read of the original saved signing key? macOS may ask for your Mac password. "
               "Choose Allow, not Always Allow. No other Keychain item will be accessed.")
    token = "MIGRATE-RECEIPT" if receipt else "MIGRATE-KEY"
    require(confirm_action(approve, message, token, "Continue") == token,
            "Signing identity recovery cancelled")
    legacy = Keychain(helper)
    channel.keychain("waiting")
    try:
        result = subprocess.run([helper, "read", item, "--interactive"],
                                stdin=subprocess.DEVNULL, capture_output=True, timeout=300)
    finally:
        channel.keychain("finished")
    if result.returncode in (KEYCHAIN_PERMISSION, KEYCHAIN_LOCKED, KEYCHAIN_DENIED, KEYCHAIN_CANCELLED):
        legacy._timeline("read", "cancelled" if result.returncode == KEYCHAIN_CANCELLED else
                         "locked" if result.returncode == KEYCHAIN_LOCKED else "denied")
        raise legacy._refusal(result.returncode)
    if result.returncode == KEYCHAIN_MISSING:
        return None
    require(result.returncode == 0 and 0 < len(result.stdout) <= (65536 if receipt else 32768),
            "Could not recover the local signing identity")
    legacy._timeline("read", "granted")
    return result.stdout


def read_legacy_signing_key_once(helper, item, approve):
    """Explicit, scoped import; caller verifies the original certificate."""
    return _read_legacy_local_once(helper, item, approve, False)


def read_legacy_install_receipt_once(helper, item, approve):
    """Explicit, scoped receipt read; never modifies the earlier item."""
    return _read_legacy_local_once(helper, item, approve, True)


def session_scope(email):
    require(isinstance(email, str) and 0 < len(email) <= 320
            and email == email.strip() and all(ord(c) >= 32 and ord(c) != 127 for c in email),
            "Invalid Apple ID session account")
    return scope("native-xcode-auth-v1", email.casefold())


def validate_saved_session(value, email, now=None):
    if now is None:
        now = int(dt.datetime.now(dt.timezone.utc).timestamp())
    require(type(value) is dict and set(value) in ({"account", "accountID", "token", "expires"},
                                                   {"account", "accountID", "token", "expires", "teamName"}),
            "Invalid saved Apple ID session")
    require(value["account"] == email.casefold(), "Saved Apple ID session account mismatch")
    # The authenticated developer service accepts opaque account identifiers
    # and token strings, not just decimal ADSIDs or ASCII-only tokens.
    # Match the already-supported portable credential contract, rejecting
    # control characters and surrogate code points before storing/replaying.
    # Identity is independently bound to the authenticated team in handle().
    def valid_opaque(text, maximum):
        return (isinstance(text, str) and 0 < len(text) <= maximum
                and all(ord(c) >= 32 and ord(c) != 127
                        and not 0xD800 <= ord(c) <= 0xDFFF for c in text))
    require(valid_opaque(value["accountID"], 128), "Invalid saved Apple ID session identifier")
    require(valid_opaque(value["token"], 3500), "Invalid saved Apple ID session token format")
    require(type(value["expires"]) is int and now + 60 < value["expires"] <= 253402300799,
            "Invalid or expired saved Apple ID session lifetime")
    if "teamName" in value:
        require(isinstance(value["teamName"], str) and len(value["teamName"]) <= 120
                and all(ord(c) >= 32 and ord(c) != 127 for c in value["teamName"]),
                "Invalid saved Apple ID session")
    return value


def persist_validated_session(store, email, value, previous, notify):
    """Persist only an authenticated, account-bound session; avoid unchanged writes."""
    item = session_scope(email)
    value = validate_saved_session(value, email)
    payload = json.dumps(value, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    require(len(payload) <= 8192, "Saved Apple ID session exceeds storage limit")

    def readback():
        notify("keychain_readback")
        raw = store.read_session(item)
        require(raw is not None and len(raw) <= 8192,
                "Apple ID authenticated, but the saved Keychain session could not be read back")
        try:
            return validate_saved_session(json.loads(raw), email)
        except (ValueError, TypeError, UnicodeError):
            raise ValueError("Apple ID authenticated, but the saved Keychain session is invalid") from None

    if previous is not None:
        keys = ("account", "accountID", "token", "expires")
        require({key: value[key] for key in keys} == previous,
                "Saved Apple ID session identity changed")
        # The cached credential was validated by Apple. Read the exact item
        # again rather than rewriting an unchanged token or restoring a deleted
        # one. Only the non-secret team display name may need to be updated.
        current = readback()
        require({key: current[key] for key in keys} == previous,
                "Saved Apple ID session changed during authentication")
        if current == value:
            return current

    notify("keychain_write")
    store.write_session(item, payload)
    restored = readback()
    require(restored == value, "Apple ID authenticated, but the saved Keychain session does not match")
    return restored


def local_session_status(store, email):
    """Only local, non-secret metadata; no Apple requests or Keychain writes."""
    try:
        raw = store.read_session(session_scope(email))
    except KeychainUnavailable:
        # Needs macOS permission or an unlocked keychain: never asked at launch.
        # The account is shown as not confirmed; Sign In explains and asks.
        return {"account": email, "expires": None, "name": ""}
    if raw is None:
        return {"account": email, "expires": None, "name": ""}
    try:
        require(len(raw) <= 8192, "Invalid saved Apple ID session")
        value = validate_saved_session(json.loads(raw), email)
    except (ValueError, TypeError, UnicodeError):
        return {"account": email, "expires": None, "name": ""}
    return {"account": email, "expires": value["expires"], "name": value.get("teamName", "")}


class Identity:
    def __init__(self, store, account, team, openssl, approve, upgrade=False, expected_leaf=None, *, legacy_key_reader=None, quiet_legacy_key_reader=None):
        self.store = store
        self.account = account
        self.team = team
        self.upgrade = upgrade
        self.expected_leaf = expected_leaf
        self.exact_vault_upgrade = (isinstance(store, BrokerStore) and upgrade and
                                    isinstance(expected_leaf, str) and re.fullmatch(r"[0-9a-f]{64}", expected_leaf) is not None)
        # The verified wired GUI path supplies these callbacks for ordinary
        # Store installations as well as upgrades. A clean device does not
        # imply that earlier account/team signing keys are missing.
        self.fresh_vault_reuse = (isinstance(store, BrokerStore) and not upgrade
                                 and expected_leaf is None
                                 and (legacy_key_reader is not None or quiet_legacy_key_reader is not None))
        self.legacy_key_reader = legacy_key_reader if self.exact_vault_upgrade or self.fresh_vault_reuse else None
        self.quiet_legacy_key_reader = quiet_legacy_key_reader if self.exact_vault_upgrade or self.fresh_vault_reuse else None
        self.protected_signing_items = set()
        self.legacy_import_attempted = False
        self.primary_key_item = scope("signing-key", account, team)
        self.key_item = self.primary_key_item
        self.retrying_pending = False
        self.replacement_authorized = False
        self.pending_item = scope("pending-csr", account, team)
        self.machine_item = scope("certificate-machine", account, team)
        self.openssl = openssl
        self.approve = approve
        self.key = self.read_reusable_key(self.key_item)
        self.public = (command([openssl, "pkey", "-pubout"], self.key, "Read local signing key")
                       if self.key is not None else None)
        self.certificate = None

    def read_reusable_key(self, item):
        try:
            return self.store.read(item)
        except LegacyCredentialInaccessible:
            if not (self.exact_vault_upgrade or self.fresh_vault_reuse):
                raise
            self.protected_signing_items.add(item)
            return None  # not permission to create a new key

    def matches(self, der):
        return self.matches_public(der, self.public)

    def matches_public(self, der, public):
        if public is None:
            return False
        leaf_public = command([self.openssl, "x509", "-inform", "DER", "-pubkey", "-noout"],
                              der, "Read Apple certificate public key")
        if leaf_public != public:
            return False
        result = subprocess.run([self.openssl, "x509", "-inform", "DER", "-checkend", "0", "-noout"],
                                input=der, capture_output=True, timeout=120)
        return result.returncode == 0

    def imported_item(self, leaf):
        return scope("imported-signing-key", self.account, self.team, hashlib.sha256(leaf).hexdigest())

    def reconcile_issued(self, certificates):
        # The CSR was made using the primary account/team key. An imported
        # identity, even if valid, cannot establish the outcome of that CSR.
        require(self.key_item == self.primary_key_item and self.key is not None,
                "Missing original certificate request key")
        matches = {}
        for index, encoded in enumerate(certificates):
            leaf = base64.b64decode(encoded, validate=True)
            fingerprint = hashlib.sha256(leaf).hexdigest()
            if self.matches(leaf):
                matches[fingerprint] = index
        require(len(matches) <= 1, "Several certificates match the pending request key")
        if matches:
            return {"index": next(iter(matches.values()))}
        return None

    def existing(self, certificates):
        matches = {}
        for index, encoded in enumerate(certificates):
            leaf = base64.b64decode(encoded, validate=True)
            fingerprint = hashlib.sha256(leaf).hexdigest()
            if self.expected_leaf is not None and fingerprint != self.expected_leaf:
                continue
            if self.matches(leaf):
                if not self.upgrade:
                    return {"index": index}
                matches[fingerprint] = (index, self.key, self.public, self.key_item)
                continue
            # A separate, verified identity may be used while the original CSR
            # remains pending. Binding it must not clear the original record.
            key = self.read_reusable_key(self.imported_item(leaf))
            if key:
                public = command([self.openssl, "pkey", "-pubout"], key, "Read imported signing key")
                if self.matches_public(leaf, public):
                    matches[fingerprint] = (index, key, public, self.imported_item(leaf))
        require(not self.upgrade or len(matches) <= 1,
                "Several certificates match the existing key and the installed leaf is unknown")
        if matches:
            index, self.key, self.public, self.key_item = next(iter(matches.values()))
            return {"index": index}
        return None

    def recover_local(self, certificates):
        for index, encoded in enumerate(certificates):
            leaf = base64.b64decode(encoded, validate=True)
            if self.expected_leaf is not None and hashlib.sha256(leaf).hexdigest() != self.expected_leaf:
                continue
            try:
                der_key = self.store.recover_key(leaf)
            except LegacyCredentialInaccessible:
                if not self.exact_vault_upgrade:
                    raise
                continue
            if der_key is None:
                continue
            key = command([self.openssl, "rsa", "-inform", "DER"], der_key, "Read recovered RSA key")
            public = command([self.openssl, "pkey", "-pubout"], key, "Read recovered public key")
            if not self.matches_public(leaf, public):
                continue
            self.key_item = self.imported_item(leaf)
            if self.exact_vault_upgrade:
                previous = self.read_reusable_key(self.key_item)
                require(previous is None or previous == key, "Existing signing identity was not locked")
            self.store.write(self.key_item, key)
            if self.exact_vault_upgrade:
                require(self.store.read(self.key_item) == key, "Could not verify recovered signing identity")
            self.key, self.public = key, public
            return {"index": index}
        return None

    def recover_protected_key(self, certificates):
        require(self.exact_vault_upgrade and self.legacy_key_reader is not None and not self.legacy_import_attempted,
                "Invalid original signing key recovery")
        exact = [(i, base64.b64decode(encoded, validate=True)) for i, encoded in enumerate(certificates)
                 if hashlib.sha256(base64.b64decode(encoded, validate=True)).hexdigest() == self.expected_leaf]
        require(len(exact) == 1, "The original signing certificate is not available; application data has been left untouched")
        index, leaf = exact[0]
        imported = self.imported_item(leaf)
        # Prefer the certificate-specific scope; otherwise the old account/team
        # key. Never iterate through unrelated Keychain items or retry reads.
        item = imported if imported in self.protected_signing_items else self.primary_key_item
        require(item in self.protected_signing_items, "Invalid original signing key recovery")
        self.legacy_import_attempted = True
        key = self.legacy_key_reader(item)
        require(isinstance(key, bytes) and 0 < len(key) <= 32768,
                "Could not recover the local signing identity")
        return self._save_exact_key(index, leaf, key)

    def _save_exact_key(self, index, leaf, key):
        require(self.exact_vault_upgrade and hashlib.sha256(leaf).hexdigest() == self.expected_leaf,
                "Invalid original signing key recovery")
        public = command([self.openssl, "pkey", "-pubout"], key, "Read recovered public key")
        require(self.matches_public(leaf, public), "Apple certificate does not match the account-scoped desktop key")
        imported = self.imported_item(leaf)
        previous = self.read_reusable_key(imported)
        require(previous is None or previous == key, "Existing signing identity was not locked")
        self.store.write(imported, key)
        require(self.store.read(imported) == key, "Could not verify recovered signing identity")
        self.key_item, self.key, self.public = imported, key, public
        return {"index": index}

    def save_fresh_legacy_key(self, certificates, item, key):
        """Accept only a scoped key matching one active certificate in this team's inventory."""
        require(self.fresh_vault_reuse and item in self.protected_signing_items
                and isinstance(key, bytes) and 0 < len(key) <= 32768,
                "Invalid original signing key recovery")
        public = command([self.openssl, "pkey", "-pubout"], key, "Read recovered public key")
        matches = []
        for index, encoded in enumerate(certificates):
            leaf = base64.b64decode(encoded, validate=True)
            if item not in (self.primary_key_item, self.imported_item(leaf)):
                continue
            if self.matches_public(leaf, public):
                matches.append((index, leaf))
        require(len(matches) == 1, "Saved signing key does not match one active Apple certificate for this Personal Team")
        index, leaf = matches[0]
        imported = self.imported_item(leaf)
        previous = self.read_reusable_key(imported)
        require(previous is None or previous == key, "Existing signing identity was not locked")
        self.store.write(imported, key)
        require(self.store.read(imported) == key, "Could not verify recovered signing identity")
        self.key_item, self.key, self.public = imported, key, public
        return {"index": index}

    def recover_fresh_protected_key(self, certificates):
        # No installed leaf exists to lock to. Never infer that a protected
        # key is missing, nor issue/revoke a certificate to work around it.
        require(self.fresh_vault_reuse and certificates and not self.legacy_import_attempted,
                "Saved signing key is protected; no active certificate can be safely reused")
        items = list(dict.fromkeys(self.imported_item(base64.b64decode(c, validate=True))
                                   for c in certificates))
        items = [item for item in items if item in self.protected_signing_items]
        if self.primary_key_item in self.protected_signing_items:
            items.insert(0, self.primary_key_item)
        require(items, "Invalid original signing key recovery")
        # Quiet reads use only the current packaged signer, never historical
        # binaries. Interactive access is limited to one explicitly chosen record.
        if self.quiet_legacy_key_reader is not None:
            for item in items:
                key = self.quiet_legacy_key_reader(item)
                if key is not None:
                    return self.save_fresh_legacy_key(certificates, item, key)
        item = (self.primary_key_item if self.primary_key_item in items else
                items[0] if len(items) == 1 else None)
        can_migrate = self.legacy_key_reader is not None and item is not None
        choice = self.approve("Apple development certificate recovery: protected legacy key" if can_migrate else
                              "Apple development certificate recovery: No matching exportable key on this Mac.")
        if choice == "legacy" and can_migrate:
            self.legacy_import_attempted = True
            return self.save_fresh_legacy_key(certificates, item, self.legacy_key_reader(item))
        if choice == "import":
            return self.import_existing(certificates)
        raise ValueError("Saved signing identity recovery cancelled; no certificate was replaced")

    def certificate_choice(self, message, certificates):
        from ui_protocol import Channel
        channel = getattr(self.approve, "__self__", None)
        if certificates and isinstance(channel, Channel):
            choice = self.approve(message)
            if choice == "mac":
                recovered = self.recover_local(certificates)
                if recovered is not None:
                    return recovered, None
                # Offer the same allowed actions once more, with a clear explanation.
                choice = self.approve(message + "No matching exportable key on this Mac.")
                require(choice != "mac", "No matching exportable signing identity on this Mac")
            return None, choice
        return None, self.approve(message)

    def import_existing(self, certificates):
        # The file is explicitly selected by the user. Never export Keychain
        # identities, send the P12 to Apple, or replace the account's primary key.
        from ui_protocol import Channel
        channel = getattr(self.approve, "__self__", None)
        filename = self.approve("Existing development certificate (.p12): ")
        path = Path(filename).expanduser()
        require(path.suffix.lower() in (".p12", ".pfx"), "Select a PKCS#12 certificate file")
        try:
            if os.name == "nt":
                from windows_files import open_regular_input
                source = open_regular_input(path)
            else:
                source = os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb")
            with source:
                info = os.fstat(source.fileno())
                require(stat.S_ISREG(info.st_mode) and 0 < info.st_size <= 4 * 1024 * 1024,
                        "Invalid PKCS#12 certificate file")
                payload = source.read(4 * 1024 * 1024 + 1)
                require(0 < len(payload) <= 4 * 1024 * 1024, "Invalid PKCS#12 certificate file")
        except OSError:
            raise ValueError("Could not open the selected PKCS#12 certificate") from None
        password = channel.ask("PKCS#12 password: ", secret=True) if isinstance(channel, Channel) else secret("PKCS#12 password: ")
        require(0 < len(password.encode("utf-8")) <= 1024 and not any(c in password for c in "\r\n\0"),
                "Use a password-protected PKCS#12 certificate")
        # Keep the password off argv and out of environment variables and logs.
        if os.name == "nt":
            # OpenSSL accepts the password on stdin. Only the already encrypted
            # PKCS#12 snapshot needs a file.
            with tempfile.TemporaryDirectory(prefix="zag-certificate-") as folder:
                snapshot = Path(folder) / "certificate.p12"
                snapshot.write_bytes(payload)
                result = subprocess.run([self.openssl, "pkcs12", "-nodes", "-in", str(snapshot), "-passin", "stdin"],
                                        input=password.encode("utf-8") + b"\n", capture_output=True, timeout=120)
        else:
            reader, writer = os.pipe()
            try:
                os.write(writer, password.encode("utf-8") + b"\n")
            finally:
                os.close(writer)
            try:
                result = subprocess.run([self.openssl, "pkcs12", "-nodes", "-passin", f"fd:{reader}"],
                                        input=payload, pass_fds=(reader,), capture_output=True, timeout=120)
            finally:
                os.close(reader)
        require(result.returncode == 0, "Could not unlock the PKCS#12 certificate")
        keys = re.findall(rb"-----BEGIN (?:RSA |EC |DSA )?PRIVATE KEY-----[\s\S]*?-----END (?:RSA |EC |DSA )?PRIVATE KEY-----", result.stdout)
        leaves = re.findall(rb"-----BEGIN CERTIFICATE-----[\s\S]*?-----END CERTIFICATE-----", result.stdout)
        require(len(keys) == 1 and 0 < len(leaves) <= 16, "PKCS#12 must contain exactly one signing identity")
        key = command([self.openssl, "rsa"], keys[0], "Read imported RSA private key")
        public = command([self.openssl, "pkey", "-pubout"], key, "Read imported signing key")
        included = {command([self.openssl, "x509", "-outform", "DER"], leaf, "Read imported certificate")
                    for leaf in leaves}
        for index, encoded in enumerate(certificates):
            leaf = base64.b64decode(encoded, validate=True)
            if (leaf in included and
                    (self.expected_leaf is None or hashlib.sha256(leaf).hexdigest() == self.expected_leaf)
                    and self.matches_public(leaf, public)):
                self.key_item = self.imported_item(leaf)
                if self.exact_vault_upgrade or self.fresh_vault_reuse:
                    previous = self.read_reusable_key(self.key_item)
                    require(previous is None or previous == key, "Existing signing identity was not locked")
                self.store.write(self.key_item, key)
                if self.exact_vault_upgrade or self.fresh_vault_reuse:
                    require(self.store.read(self.key_item) == key, "Could not verify recovered signing identity")
                self.key, self.public = key, public
                return {"index": index}
        raise ValueError("PKCS#12 identity does not match an active certificate for this Apple ID and Personal Team")

    def select(self, certificates, recovery=False, allow_replacement=False):
        if self.exact_vault_upgrade:
            matching = [encoded for encoded in certificates
                        if hashlib.sha256(base64.b64decode(encoded, validate=True)).hexdigest() == self.expected_leaf]
            require(len(matching) == 1, "The original signing certificate is not available; application data has been left untouched")
        existing = self.existing(certificates)
        if existing is not None:
            return existing
        if self.exact_vault_upgrade:
            # No CSR, replacement or pending-request reconciliation is permitted.
            require(not recovery, "Upgrade requires an active Apple certificate for the existing local signing key")
            recovered = self.recover_local(certificates)
            if recovered is not None:
                return recovered
            # A previous packaged signer may have its own ordinary Keychain
            # authorisation even though the new broker does not. No UI is allowed.
            if self.quiet_legacy_key_reader is not None:
                index = certificates.index(matching[0])
                leaf = base64.b64decode(matching[0], validate=True)
                for item in (self.imported_item(leaf), self.primary_key_item):
                    if item in self.protected_signing_items:
                        key = self.quiet_legacy_key_reader(item)
                        if key is not None:
                            return self._save_exact_key(index, leaf, key)
            can_migrate = self.legacy_key_reader is not None and bool(self.protected_signing_items)
            message = ("Apple development certificate recovery: protected legacy key" if can_migrate else
                       "Apple development certificate recovery: No matching exportable key on this Mac.")
            choice = self.approve(message)
            if choice == "legacy" and can_migrate:
                return self.recover_protected_key(certificates)
            if choice == "import":
                return self.import_existing(certificates)
            require(choice == "stop", "Invalid certificate recovery option")
            raise ValueError("Upgrade requires an active Apple certificate for the existing local signing key")
        if self.fresh_vault_reuse and self.protected_signing_items:
            require(not recovery, "Saved signing key is protected; certificate issuance is unresolved")
            return self.recover_fresh_protected_key(certificates)
        pending = self.store.read(self.pending_item) not in (None, b"")
        if os.name == "nt" and certificates and allow_replacement and not recovery and not self.upgrade:
            from ui_protocol import Channel
            if isinstance(getattr(self.approve, "__self__", None), Channel):
                choice = self.approve("Apple existing certificate options: ")
                if choice == "import":
                    return self.import_existing(certificates)
                require(choice == "continue", "Installation cancelled")
        if allow_replacement and not recovery and not self.upgrade and pending and certificates:
            # An unresolved request with a nonmatching certificate inventory
            # must not force a blind retry. Offer a separately authorized replacement.
            return {"replacement": True}
        if pending and not recovery and not self.upgrade:
            # The inventory was already refreshed by the authenticated child.
            # An absent match is not proof that the earlier request failed.
            # Never retry automatically; preserve the original key and machine ID.
            machine = self.store.read(self.machine_item)
            can_retry = self.key is not None and machine is not None
            if can_retry:
                try:
                    uuid.UUID(machine.decode("ascii"))
                except (ValueError, UnicodeError, AttributeError):
                    can_retry = False
            if can_retry:
                from ui_protocol import Channel
                channel = getattr(self.approve, "__self__", None)
                message = ("Apple pending certificate recovery: " if certificates
                           else "Apple pending certificate retry: ")
                if not isinstance(channel, Channel):
                    message += ("Enter import to reuse an existing .p12, " if certificates else "")
                    message += "retry to explicitly retry using the same key, or stop to cancel: "
                recovered, choice = self.certificate_choice(message, certificates)
                if recovered is not None:
                    return recovered
                if choice == "import" and certificates:
                    return self.import_existing(certificates)
                if choice == "retry":
                    require(confirm_action(self.approve,
                        "Apple has not confirmed the earlier request. Retry using the same private key and machine ID? "
                        "Apple may still issue another certificate if the first request succeeded. No existing certificate will be revoked.",
                        "RETRY-CERTIFICATE", "Create Certificate") == "RETRY-CERTIFICATE",
                        "Certificate creation cancelled")
                    self.retrying_pending = True
                else:
                    raise ValueError("Previous certificate issuance is unresolved. Check Apple certificate inventory before retrying.")
            elif not certificates:
                raise ValueError("Previous certificate issuance is unresolved. Check Apple certificate inventory before retrying.")
        if certificates and (recovery or not self.retrying_pending) and not (allow_replacement and not recovery and not self.upgrade and not pending):
            from ui_protocol import Channel
            channel = getattr(self.approve, "__self__", None)
            message = "Apple development certificate recovery: " if recovery or self.upgrade or pending else "Apple development certificate choice: "
            if not isinstance(channel, Channel):
                message += "Enter import to use a .p12, or " + ("stop to cancel: " if recovery or self.upgrade or pending else "create to request a new certificate: ")
            recovered, choice = self.certificate_choice(message, certificates)
            if recovered is not None:
                return recovered
            if choice == "import":
                return self.import_existing(certificates)
            if recovery or self.upgrade or pending:
                require(choice == "stop", "Invalid certificate recovery option")
                if recovery:
                    return None
                if pending:
                    raise ValueError("Previous certificate issuance is unresolved. Check Apple certificate inventory before retrying.")
                raise ValueError("Upgrade requires an active Apple certificate for the existing local signing key")
            require(choice == "create", "Certificate creation cancelled")
        if recovery:
            return None
        require(not self.upgrade, "Upgrade requires an active Apple certificate for the existing local signing key")
        require(not pending or self.retrying_pending, "Previous certificate issuance is unresolved. Check Apple certificate inventory before retrying.")
        if not self.retrying_pending:
            # A fresh empty inventory plus explicit native GUI installation intent
            # is sufficient for the first certificate. All existing-certificate,
            # pending-request, recovery and upgrade safeguards above remain intact.
            ordinary_creation = not certificates and not pending and automatic_provisioning_consent(self.approve)
            if not ordinary_creation:
                require(confirm_action(self.approve, "Create an Apple Development certificate if Apple has capacity?", "CREATE", "Create Certificate") == "CREATE",
                        "Certificate creation cancelled")
        return self.prepare_csr()

    def prepare_csr(self):
        require(not self.upgrade and self.key_item == self.primary_key_item,
                "Certificate creation requires a fresh installation")
        require(not self.protected_signing_items, "Saved signing key is protected; certificate creation is blocked")
        if self.key is None:
            self.key = command([self.openssl, "genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048"],
                               stage="Generate signing key")
            self.public = command([self.openssl, "pkey", "-pubout"], self.key, "Read generated public key")
            self.store.write(self.key_item, self.key)
        # All CSR fields are explicit. Do not depend on a build-machine
        # openssl.cnf or load a user-supplied request configuration.
        csr_args = ([Path(self.openssl).with_name("zag-desktop-signer.exe"), "csr"] if os.name == "nt" else
                    [self.openssl, "req", "-config", "/dev/null", "-new", "-key", "/dev/stdin",
                     "-subj", "/CN=Zag Loader"])
        csr = command(csr_args, self.key, "Create certificate request")
        # Save before returning the CSR. A failed response can hide successful issuance.
        machine_id = self.store.read(self.machine_item)
        if machine_id is None:
            machine_id = str(uuid.uuid4()).upper().encode("ascii")
            self.store.write(self.machine_item, machine_id)
        self.store.write(self.pending_item, b"pending")
        return {"csr": csr.decode("ascii"), "machine_id": machine_id.decode("ascii")}

    def authorize_replacement(self, rows):
        require(not self.upgrade and self.expected_leaf is None and not self.replacement_authorized
                and not self.protected_signing_items,
                "Certificate replacement is unavailable for this installation")
        require(isinstance(rows, list) and 0 < len(rows) <= 16, "Invalid replacement certificate inventory")
        # The server serial must match the actual DER leaf. Display only bounded,
        # single-line metadata, never raw server text in diagnostics.
        options = []
        seen = set()
        for index, row in enumerate(rows):
            require(isinstance(row, dict) and set(row) == {"serial", "der", "name"},
                    "Invalid replacement certificate inventory")
            serial = row["serial"]
            require(isinstance(serial, str) and re.fullmatch(r"[0-9a-fA-F]{1,128}", serial),
                    "Invalid replacement certificate serial")
            serial = serial.upper().lstrip("0") or "0"
            require(serial not in seen, "Duplicate replacement certificate serial")
            seen.add(serial)
            leaf = base64.b64decode(row["der"], validate=True)
            require(0 < len(leaf) <= 32768, "Invalid replacement certificate inventory")
            # Never offer to revoke a usable account-scoped key.
            require(self.existing([row["der"]]) is None,
                    "A usable signing identity is already available")
            actual = command([self.openssl, "x509", "-inform", "DER", "-noout", "-serial"],
                             leaf, "Read replacement certificate serial").decode("ascii").strip()
            require(actual.startswith("serial=") and (actual[7:].upper().lstrip("0") or "0") == serial,
                    "Replacement certificate serial does not match the certificate")
            expires = command([self.openssl, "x509", "-inform", "DER", "-noout", "-enddate"],
                              leaf, "Read replacement certificate expiration").decode("ascii").strip()
            require(expires.startswith("notAfter=") and 0 < len(expires[9:]) <= 40,
                    "Invalid replacement certificate expiration")
            name = row["name"]
            require(isinstance(name, str), "Invalid replacement certificate inventory")
            name = "".join(c if c.isprintable() and c not in "\t\r\n" else " " for c in name)[:32].strip()
            options.append(f"{index}\t{name or 'Apple Development'}\t{expires[9:]}\t{serial[-12:]}")
        from ui_protocol import Channel
        channel = getattr(self.approve, "__self__", None)
        message = "Apple certificate replacement:\n" + "\n".join(options)
        if not isinstance(channel, Channel):
            message += "\nRevoking a certificate may stop all apps signed by it. Type revoke:<number> to revoke exactly one, or stop: "
        choice = self.approve(message)
        if choice == "stop":
            return None
        require(isinstance(choice, str) and re.fullmatch(r"revoke:(0|[1-9][0-9]?)", choice),
                "Invalid certificate replacement choice")
        index = int(choice.split(":")[1])
        require(index < len(rows), "Invalid certificate replacement choice")
        # Prepare locally before authorizing any remote mutation. Preserve the
        # old key and uncertainty marker; never destroy a local signing key.
        self.retrying_pending = self.store.read(self.pending_item) not in (None, b"")
        request = self.prepare_csr()
        self.replacement_authorized = True
        return {"revoke": index, **request}

    def bind(self, encoded):
        certificate = base64.b64decode(encoded, validate=True)
        require(self.matches(certificate), "Apple certificate does not match the account-scoped desktop key")
        require(self.expected_leaf is None or hashlib.sha256(certificate).hexdigest() == self.expected_leaf,
                "Apple certificate differs from the verified installation's signing identity")
        if self.key_item == self.primary_key_item and not self.exact_vault_upgrade:
            try:
                self.clear_request()
            except LegacyCredentialInaccessible:
                # An already verified active key can be reused without
                # modifying an unreadable historical pending-request record.
                if not self.fresh_vault_reuse:
                    raise
        self.certificate = certificate
        return True

    def clear_request(self):
        if self.store.read(self.pending_item):
            self.store.write(self.pending_item, b"")


def secret(prompt):
    with warnings.catch_warnings():
        warnings.simplefilter("error", GetPassWarning)
        try:
            return getpass(prompt)
        except GetPassWarning as error:
            raise ValueError("Secure Terminal input is unavailable") from error


def continuation_event(message, approve):
    """The engine's post-verification continuation: validate, record, show.

    Answering True lets the engine send its single retry; this process is gone
    if the user cancelled, so the engine then stops without a request."""
    phase = message.get("phase")
    require(phase in ("scheduled", "declined", "resuming", "outcome"), "Invalid sign-in continuation")
    facts = {}
    if phase in ("scheduled", "declined"):
        require(type(message.get("status")) is int and message["status"] in (502, 503, 504)
                and message.get("retry_after") in CONTINUATION_RETRY_AFTER, "Invalid sign-in continuation")
        facts = {"status": message["status"], "retry_after": message["retry_after"]}
        if phase == "scheduled":
            require(type(message.get("delay")) is int and 1 <= message["delay"] <= 120, "Invalid sign-in continuation")
            facts["delay"] = message["delay"]
    elif phase == "outcome":
        status = message.get("status")
        require(message.get("outcome") in CONTINUATION_OUTCOMES
                and (status is None or (type(status) is int and 500 <= status <= 599)), "Invalid sign-in continuation")
        facts = {"outcome": message["outcome"]}
        if status is not None:
            facts["status"] = status
    auth_timeline(approve, "reauth_continuation_" + phase, **facts)
    from ui_protocol import Channel
    channel = getattr(approve, "__self__", None)
    if isinstance(channel, Channel):
        channel.auth_continuation(phase, **facts)
    else:
        print("Sign-in continuation: " + " ".join([phase] + [f"{k}={v}" for k, v in facts.items()]),
              file=__import__("sys").stderr, flush=True)
    return True


def service_retry_event(message, approve):
    """The engine's bounded developer-access retry: validate, record, show.

    `waiting` is the engine's once-a-second check during the wait: answering
    True lets it continue. If this process is gone (cancelled), the engine stops
    at once without repeating the request."""
    phase = message.get("phase")
    require(phase in ("scheduled", "declined", "waiting", "resuming", "outcome")
            and message.get("operation") in SERVICE_RETRY_OPERATIONS, "Invalid developer-access retry")
    facts = {"operation": message["operation"]}
    if phase == "waiting":
        require(type(message.get("remaining")) is int and 0 <= message["remaining"] < 120, "Invalid developer-access retry")
        return True
    if phase in ("scheduled", "declined"):
        require(type(message.get("status")) is int and message["status"] in (502, 503, 504)
                and message.get("retry_after") in CONTINUATION_RETRY_AFTER, "Invalid developer-access retry")
        facts.update(status=message["status"], retry_after=message["retry_after"])
        if phase == "scheduled":
            require(type(message.get("delay")) is int and 1 <= message["delay"] <= 120, "Invalid developer-access retry")
            facts["delay"] = message["delay"]
    elif phase == "outcome":
        status = message.get("status")
        require(message.get("outcome") in SERVICE_RETRY_OUTCOMES
                and (status is None or (type(status) is int and status in (502, 503, 504))), "Invalid developer-access retry")
        facts["outcome"] = message["outcome"]
        if status is not None:
            facts["status"] = status
    auth_timeline(approve, "developer_retry_" + phase, **facts)
    from ui_protocol import Channel
    channel = getattr(approve, "__self__", None)
    if isinstance(channel, Channel):
        channel.service_retry(phase, **facts)
    else:
        print("Developer access retry: " + " ".join([phase] + [f"{k}={v}" for k, v in facts.items()]),
              file=__import__("sys").stderr, flush=True)
    return True


def two_factor(event, approve):
    numbers = [number for number in event["numbers"]
               if re.fullmatch(r"[0-9]{2}", number["last_two"])][:20]
    from ui_protocol import t, join
    choices = [t("d — Send to trusted Apple devices"), t("q — Cancel")]
    if not event["unknown"]:
        choices[:0] = ([t("c — Enter the current SMS code"), t("r — Resend SMS code")] if event["sms"] else
                       [t("c — Enter the current trusted device code"), t("r — Resend trusted device code")])
    choices += [t("{0} — SMS to number ending in {1}", index, number["last_two"])
                for index, number in enumerate(numbers, 1)]
    heading = "Apple verification options:"
    delivery = event.get("delivery")
    # l10n: shown
    guidance = {
        "sms_not_resent": "Apple did not send another SMS code. Do not keep resending. Use an earlier code only if still valid, or choose a different verification method.",
        "sms_already_active": "Apple reports an existing SMS challenge; a new text message is not confirmed.",
        "method_required": "The previous verification method is unavailable. Choose another supported method.",
        "challenge_active": "A verification challenge is active. Apple has not confirmed that a new code reached your device.",
        "retry": "Apple requested another verification attempt. Use the latest code for the selected method.",
    }
    lines = [heading]
    if isinstance(delivery, str) and delivery in guidance:
        lines.append(guidance[delivery])
    elif event["retry"]:
        lines.append("Apple requested another verification attempt. Use the latest code for the selected method.")
    if not event["unknown"]:
        lines.append("Paste your six-digit code directly, or choose an option below.")
    else:
        lines.append("Choose a delivery method before entering a code.")
    prompt = join(*lines, *choices, "Enter your choice: ", sep="\n")
    from ui_protocol import Channel
    channel = getattr(approve, "__self__", None)
    # The GUI may receive a verification code in this dialog, so use a secure
    # input field and never include the reply in logs or error messages.
    choice = (channel.ask(prompt, secret=True) if isinstance(channel, Channel)
              else approve(prompt)).strip().lower()
    direct_code = re.sub(r"[\s-]", "", choice)
    if not event["unknown"] and re.fullmatch(r"[0-9]{6}", direct_code):
        return {"action": "code", "code": direct_code}
    if choice == "c" and not event["unknown"]:
        code = secret("Apple verification code: ").strip()
        require(re.fullmatch(r"[0-9]{6}", code), "Expected a six-digit Apple verification code")
        return {"action": "code", "code": code}
    if choice == "d":
        return {"action": "devices"}
    if choice == "r" and not event["unknown"]:
        return {"action": "resend"}
    if re.fullmatch(r"[0-9]{1,5}", choice) and 1 <= int(choice) <= len(numbers):
        return {"action": "sms", "id": numbers[int(choice) - 1]["id"]}
    if choice == "q" or (event["unknown"] and choice == "c"):
        return {"action": "abort"}
    raise ValueError("Choose a valid Apple verification option or enter the current six-digit code")


def portable_authentication_identity(state):
    """Validate the exact native snapshot already used for this account.
    Never read unrelated Keychain items, provision a new profile or log bytes.
    """
    if not isinstance(state, bytes) or not 0 < len(state) <= 32 * 1024:
        return None
    try:
        def unique(pairs):
            result = dict(pairs)
            if len(result) != len(pairs):
                raise ValueError("Duplicate snapshot field")
            return result
        snapshot = json.loads(state, object_pairs_hook=unique)
        files = snapshot["files"]
        if (snapshot["kind"] != "apple-auth-state" or type(snapshot["version"]) is not int
                or snapshot["version"] != 1 or not isinstance(files, dict)
                or set(files) != {"identity.json", "adi.pb"}
                or not all(isinstance(value, str) and base64.b64decode(value, validate=True)
                           for value in files.values())):
            return None
        identity = json.loads(
            base64.b64decode(files["identity.json"], validate=True),
            object_pairs_hook=unique
        )

        if not isinstance(identity, dict):
            return None

        if identity.get("serial_number") not in (None, ""):
            return None

        return base64.b64encode(state).decode("ascii")
    except (ValueError, TypeError, KeyError, AttributeError, RecursionError):
        return None


# Sanitised authentication timeline (Zag Loader 1.2.3 diagnostics), on Windows
# and macOS alike. Each event is also kept in the bounded local history
# (auth_history.py) when the desktop app names its file.
# Sign in through apple-auth 0.1.5's complete implementation (macOS helper
# `login` mode, Windows DLL) and restore its developer session into the
# engine's read-only validated path. The engine's own password sign-in (the
# isideload SRP implementation that fails with -20970) is never used.
APPLE_AUTH_SIGN_IN = True   # apple-auth 0.1.5 sign-in on macOS and Windows; never the isideload path
TIMELINE_ENABLED = True
# Windows ADI extras: provenance record and saved-profile readback. These touch
# the credential store beside the ADI identity, so macOS keeps its behaviour.
ADI_DIAGNOSTICS = os.name == "nt"
_TIMELINE_START = time.monotonic()
TIMELINE_PHASES = frozenset({
    "adi_identity_loaded", "adi_preflight", "adi_state", "adi_consent_requested",
    "adi_consent_automatic", "adi_consent_accepted", "adi_consent_declined",
    "adi_provision_started", "adi_provision_succeeded", "adi_provision_failed",
    "adi_headers_failed", "adi_state_saved", "anisette_requested", "anisette_returned",
    "apple_password_requested", "apple_two_factor_requested", "apple_signed_in", "apple_rejected",
    "session_restore_requested", "session_rejected", "session_validated",
    "apple_status", "apple_account_shape", "recovery_eligibility", "adi_provenance_saved", "apple_protocol",
    "reauth_continuation_scheduled", "reauth_continuation_declined", "reauth_continuation_resuming",
    "reauth_continuation_outcome",
    "developer_retry_scheduled", "developer_retry_declined", "developer_retry_resuming",
    "developer_retry_outcome", "keychain_access",
})
# The bounded developer-access retry (engine auth::service_retry); fixed words only.
SERVICE_RETRY_OPERATIONS = frozenset({"apptokens", "list-teams"})
SERVICE_RETRY_OUTCOMES = frozenset({"succeeded", "service_unavailable", "failed"})
# The post-verification continuation (engine auth::continuation); fixed words only.
CONTINUATION_RETRY_AFTER = frozenset({"absent", "invalid", "seconds", "date"})
CONTINUATION_OUTCOMES = frozenset({"signed_in", "verification_requested", "service_unavailable", "failed"})
_FIELD_TYPES = frozenset({"dict", "array", "data", "string", "integer", "boolean", "real", "date", "other"})
# Fields Apple returns from a successful SRP init challenge.
_SRP_INIT_FIELDS = frozenset({"s", "i", "B", "c", "sp"})


def sanitized_apple_message(text):
    """Apple's own `em` for diagnostics: printable text only, with addresses,
    links and long numbers (phone numbers, identifiers) redacted, at most 300
    characters. None when nothing usable remains."""
    import unicodedata
    if type(text) is not str or len(text) > 4000:
        return None
    text = unicodedata.normalize("NFC", text)
    text = "".join(c if unicodedata.category(c)[0] in "LMNPSZ" else " " for c in text)
    text = re.sub(r"\S*@\S*", "[redacted]", text)
    text = re.sub(r"(?i)(?:https?://|www\.)\S+", "[link]", text)
    text = re.sub(r"\d[\d\s().+-]{4,}\d", "[number]", text)
    text = " ".join(text.split())[:300].strip()
    return text or None


def field_shape(fields):
    """`ec:integer em:string` from the engine's [[name, type], ...]; None if invalid."""
    if type(fields) is not list or len(fields) > 32:
        return None
    parts = []
    for item in fields:
        if (type(item) is not list or len(item) != 2 or type(item[0]) is not str or type(item[1]) is not str
                or not re.fullmatch(r"[A-Za-z0-9_-]{1,40}|\?", item[0]) or item[1] not in _FIELD_TYPES):
            return None
        parts.append(f"{item[0]}:{item[1]}")
    return " ".join(parts) or "none"


def anisette_header_shape(headers):
    """True when the local anisette has the structure apple-auth's Mac
    identity always produces. Only this boolean leaves the process."""
    if not isinstance(headers, dict):
        return False
    lower = {str(k).lower(): v for k, v in headers.items()}

    def b64(name):
        value = lower.get(name)
        try:
            return isinstance(value, str) and len(base64.b64decode(value, validate=True)) > 0
        except ValueError:
            return False

    device = lower.get("x-mme-device-id")
    return (b64("x-apple-i-md") and b64("x-apple-i-md-m")
            and isinstance(device, str)
            and re.fullmatch(r"[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}", device) is not None
            and lower.get("x-apple-i-md-lu") == base64.b64encode(device.encode()).decode()
            and isinstance(lower.get("x-apple-i-md-rinfo"), str) and lower["x-apple-i-md-rinfo"].isdigit()
            and isinstance(lower.get("x-apple-i-client-time"), str)
            and re.fullmatch(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z", lower["x-apple-i-client-time"]) is not None)


def auth_timeline(approve, phase, **facts):
    """One timestamped, allowlisted Windows timeline event; never a secret.

    Facts: integers (status, requests, code), state found/missing, booleans
    (complete, saved) and sanitised request traces. Anything else is refused."""
    if not TIMELINE_ENABLED:
        return
    from ui_protocol import Channel, sanitized_trace
    channel = getattr(approve, "__self__", None)
    if not isinstance(channel, Channel):
        return
    require(phase in TIMELINE_PHASES, "Invalid authentication timeline phase")
    event = {"type": "auth_timeline", "phase": phase,
             "t": int((time.monotonic() - _TIMELINE_START) * 1000)}
    for key, value in facts.items():
        if key in ("status", "requests", "code", "srp_fields"):
            require(type(value) is int and -10**9 < value < 10**9, "Invalid timeline value")
        elif key == "state":
            require(value in ("found", "missing"), "Invalid timeline value")
        elif key in ("complete", "saved"):
            require(type(value) is bool, "Invalid timeline value")
        elif key == "trace":
            value = sanitized_trace(value)
            if value is None:
                continue
        elif key == "operation":
            require(type(value) is str and re.fullmatch(r"[a-z][a-z0-9-]{0,39}", value), "Invalid timeline value")
        elif key == "message":
            value = sanitized_apple_message(value)
            if value is None:
                continue
        elif key in ("status_fields", "response_fields"):
            require(type(value) is str and re.fullmatch(r"(?:[A-Za-z0-9_?-]{1,40}:[a-z]{3,8})(?: [A-Za-z0-9_?-]{1,40}:[a-z]{3,8}){0,31}|none", value),
                    "Invalid timeline value")
        elif key in ("trimmed", "uppercase", "inner_space", "ascii", "eligible"):
            require(type(value) is bool, "Invalid timeline value")
        elif key == "reason":
            require(value in RECOVERY_REASONS, "Invalid timeline value")
        elif key == "trigger":
            require(value in RECOVERY_TRIGGERS, "Invalid timeline value")
        elif key == "condition":
            require(value in PROTOCOL_CONDITIONS, "Invalid timeline value")
        elif key == "hsc":
            require(value == 434, "Invalid timeline value")
        elif key == "provenance":
            require(value in ("known", "unknown"), "Invalid timeline value")
        elif key == "legacy":
            # adi_state only: an earlier version's profile macOS keeps from this build.
            require(phase == "adi_state" and value == "inaccessible", "Invalid timeline value")
        elif key == "age_days":
            require(type(value) is int and 0 <= value <= 100000, "Invalid timeline value")
        elif key == "provisioned_by":
            require(type(value) is str and (value == "unknown" or re.fullmatch(r"[0-9a-f]{7,12}", value)), "Invalid timeline value")
        elif key == "schema":
            require(value in (PROVISIONING_SCHEMA, "unknown"), "Invalid timeline value")
        elif key == "delay":
            require(type(value) is int and 1 <= value <= 120, "Invalid timeline value")
        elif key == "retry_after":
            require(value in CONTINUATION_RETRY_AFTER, "Invalid timeline value")
        elif key == "outcome":
            require(value in CONTINUATION_OUTCOMES | SERVICE_RETRY_OUTCOMES, "Invalid timeline value")
        elif key == "keychain":
            require(value in KEYCHAIN_OUTCOMES, "Invalid timeline value")
        elif key == "stage":
            from ui_protocol import APPLE_GUIDANCE
            require(value in APPLE_GUIDANCE, "Invalid timeline value")
        else:
            raise ValueError("Invalid timeline field")
        event[key] = value
    channel.send(event)
    import auth_history
    auth_history.record(event)


# Signing uses free Personal Teams only (1.2.3). The engine reports an Apple ID whose only
# active team is a paid Program or organisation team, so the interface can say that
# sign-in succeeded and why nothing was installed.
PAID_TEAM_ONLY = "Apple ID has only a paid Apple Developer Program team"

# Why a -29004 sign-in is or is not offered a new authentication device.
RECOVERY_REASONS = frozenset({"saved_device", "new_device", "no_native"})
# What made a sign-in eligible: Apple code -29004, or Apple's anisette
# resynchronisation demand (hsc 434), which the local ADI bridge cannot
# complete. Both concern this PC's saved authentication device.
RECOVERY_TRIGGERS = frozenset({"apple_code", "resync_required"})
PROTOCOL_CONDITIONS = frozenset({"resync_required"})
# The engine's fixed guidance for AuthProtocolError::ResynchronisationRequired.
RESYNC_GUIDANCE = "Apple requested authentication resynchronisation that this Loader cannot complete."
# Windows ADI provisioning as done since 1.2.3 (macOS URLSession request
# headers and response decoding, 2a934703). Devices provisioned before
# provenance was recorded report "unknown"; nothing is inferred for them.
PROVISIONING_SCHEMA = "windows-transport-2"


def build_revision():
    value = os.environ.get("ZAG_LOADER_REVISION", "")
    return value if re.fullmatch(r"[0-9a-f]{7,12}", value) else "unknown"


def provenance_item(item):
    return scope("anisette-provenance-v1", item)


def provenance_record(state, now, revision):
    """Non-secret facts about a newly provisioned device, bound to its digest."""
    return json.dumps({"v": 1, "created": int(now), "revision": revision, "schema": PROVISIONING_SCHEMA,
                       "sha256": hashlib.sha256(state).hexdigest()}, separators=(",", ":")).encode()


def provenance_facts(raw, state, now):
    """Timeline facts for a saved device: known only when the record matches
    this exact device; otherwise (legacy, restored or replaced) unknown."""
    try:
        record = json.loads(raw) if raw is not None and len(raw) <= 4096 else None
        if (type(record) is dict and record.get("v") == 1 and record.get("sha256") == hashlib.sha256(state).hexdigest()
                and type(record.get("created")) is int and 0 <= now - record["created"] <= 100000 * 86400
                and record.get("schema") == PROVISIONING_SCHEMA
                and (record.get("revision") == "unknown" or re.fullmatch(r"[0-9a-f]{7,12}", str(record.get("revision"))))):
            return {"provenance": "known", "age_days": int((now - record["created"]) // 86400),
                    "provisioned_by": record["revision"], "schema": record["schema"]}
    except (ValueError, TypeError, UnicodeError, RecursionError):
        pass
    return {"provenance": "unknown", "provisioned_by": "unknown", "schema": "unknown"}


class AppleAuthConversation:
    """apple-auth's verification callbacks (macOS helper and Windows DLL alike),
    answered through Zag Loader's existing two-factor prompt: the code, resend,
    trusted devices or an SMS to one of Apple's listed numbers."""

    def __init__(self, approve):
        self.approve = approve

    @staticmethod
    def numbers(phones):
        rows = []
        for phone in phones if isinstance(phones, list) else []:
            if not isinstance(phone, dict) or type(phone.get("id")) is not int or phone["id"] <= 0:
                continue
            digits = re.sub(r"[^0-9]", "", str(phone.get("display_number", "")))
            if len(digits) >= 2:
                rows.append({"id": phone["id"], "last_two": digits[-2:]})
        return rows[:20]

    def _choose(self, event):
        for _ in range(3):
            try:
                return two_factor(event, self.approve)
            except ValueError as error:
                if "valid Apple verification option" not in str(error):
                    raise
        return {"action": "abort"}

    def reply(self, message):
        require(type(message) is dict, "Invalid Apple verification request")
        numbers = self.numbers(message.get("phones"))
        if message.get("event") == "phones":
            event = {"numbers": numbers, "unknown": True, "sms": False, "retry": False}
            if message.get("recovery") is True:
                event["delivery"] = "method_required"
            choice = self._choose(event)
            if choice["action"] == "sms":
                return {"phone": choice["id"]}
            if choice["action"] == "devices":
                return {"phone": 0}
            return {"cancel": True}
        require(message.get("event") == "code", "Unexpected Apple verification request")
        auth_timeline(self.approve, "apple_two_factor_requested")
        choice = self._choose({"numbers": numbers, "unknown": False, "sms": message.get("method") == "sms",
                               "retry": message.get("retry") is True})
        if choice["action"] == "code":
            return {"code": choice["code"]}
        if choice["action"] == "resend":
            return {"resend": True}
        if choice["action"] == "devices":
            return {"method": "trusted_device"}
        if choice["action"] == "sms":
            return {"method": "sms", "phone": choice["id"]}
        return {"cancel": True}


# The apple-auth helper (macOS) and DLL bridge (Windows) label each request by
# its GrandSlam operation; the shared diagnostic vocabulary (ui_protocol
# TRACE_OPERATIONS) names the same requests as the engine does. Unknown labels
# ("restart", "gs") are dropped by sanitized_trace, never forwarded.
APPLE_AUTH_TRACE_LABELS = {"lookup": "lookup", "init": "srp-init", "complete": "srp-complete",
                           "verify": "verification-request", "verify-code": "code-submission"}


def apple_auth_trace(raw):
    """(sanitised trace in the shared vocabulary, whether a request got no response)."""
    from ui_protocol import sanitized_trace
    if not isinstance(raw, str) or len(raw) > 4096:
        return None, False
    steps, unreachable = [], False
    for part in raw.split(" > ")[:64]:
        label, _, status = part.strip().partition(" ")
        if status == "no-response":
            unreachable = True
            continue
        if label in APPLE_AUTH_TRACE_LABELS and re.fullmatch(r"[1-5][0-9]{2}", status):
            steps.append(f"{APPLE_AUTH_TRACE_LABELS[label]} {status}")
    return sanitized_trace(" > ".join(steps)), unreachable


class ReauthenticationRequired(Exception):
    """Apple rejected the saved session during its read-only validation."""


class NativeAnisette:
    def __init__(self, helper, store, approve):
        self.helper = helper
        self.store = store
        self.approve = approve
        self.item = None
        self.restored = False
        self.state = None
        self._profile_for_preflight = None
        self.profile_format = None
        self.repair_requested = False
        self.automatic_repair_allowed = False
        self.automatic_repair_selected = False
        self.repair_original = None
        self.repair_promoted = False

    def _execute(self, mode, state, stage):
        if os.name == "nt":
            from windows_anisette import WindowsAnisetteLibrary
            return WindowsAnisetteLibrary(self.helper).run(mode, state)
        return json.loads(command([self.helper, mode], state, stage))

    def apple_auth_session(self, email, password, approve):
        """apple-auth 0.1.5 complete sign-in with this profile's saved ADI state
        (the flow physically validated on 25 Dec 2026), on macOS through
        `zag-desktop-anisette login` and on Windows through the same library's
        DLL. Returns a saved-session-shaped value for the engine's existing
        restore path. The ADI state is only read (never provisioned, reset or
        written here); neither the password, the code nor the token is logged."""
        require(self.state is not None, "Apple sign-in requires the saved local ADI profile")
        require(isinstance(password, str) and password, "No password")
        conversation = AppleAuthConversation(approve)
        if os.name == "nt":
            from windows_anisette import WindowsAnisetteLibrary
            result = WindowsAnisetteLibrary(self.helper).login(email, password, self.state, conversation.reply)
        else:
            result = self._helper_login(email, password, conversation)
        password = None
        kind = result.get("result") if isinstance(result, dict) else None
        trace, unreachable = apple_auth_trace(result.get("trace") if isinstance(result, dict) else None)
        from ui_protocol import AppleFailure, PromptCancelled, Channel
        stage = "Apple sign-in or verification"
        if kind == "session":
            auth_timeline(approve, "apple_signed_in", trace=trace)
        else:
            code = result.get("apple_code") if kind == "rejected" and type(result.get("apple_code")) is int else None
            facts = {"stage": stage} if code is None else {"stage": stage, "code": code}
            auth_timeline(approve, "apple_rejected", trace=trace, **facts)
            if trace:
                print(f"Apple sign-in failed. requests: {trace}", file=__import__("sys").stderr, flush=True)
            if kind == "cancelled":
                # The helper stopped verification (bounded restarts or answers); a
                # cancelled prompt already raised PromptCancelled in conversation.reply.
                channel = getattr(approve, "__self__", None)
                raise PromptCancelled(channel.cancelled if isinstance(channel, Channel) else "Operation cancelled")
            repair_scheduled = False
            if (code == -29004 and isinstance(self.store, BrokerStore)
                    and self.automatic_repair_allowed and not self.repair_requested
                    and self.profile_format == "legacy" and self.restored and self.state
                    and trace == "lookup 200 > srp-init 200"
                    and result.get("trace") == "lookup 200 > init 200"):
                # Record the precise rejected profile, not a blanket account flag.
                # This does not retry the request or provision anything. A later
                # user-initiated sign-in can repair this exact profile once.
                marker = self.rejection_marker(self.state)
                try:
                    self.store.write(marker, b"srp-init:-29004")
                    repair_scheduled = self.store.read(marker) == b"srp-init:-29004"
                except (OSError, ValueError):
                    pass  # preserve Apple's actual rejection if the marker cannot be saved
            if (code == -29004 and self.windows_staged_repair()
                    and self.automatic_repair_allowed and not self.repair_requested
                    and self.restored and self.state
                    and trace == "lookup 200 > srp-init 200"
                    and result.get("trace") == "lookup 200 > init 200"):
                # Only record the exact rejected saved profile. No retries or
                # device registration in the failed operation.
                marker = self.windows_rejection_marker(self.state)
                try:
                    self.store.write(marker, b"srp-init:-29004")
                    repair_scheduled = self.store.read(marker) == b"srp-init:-29004"
                except (OSError, ValueError):
                    pass
            if code is not None:
                raise AppleFailure(stage, code, None, trace, repair_scheduled=repair_scheduled)
            hint = "The server could not be reached. Check DNS, connectivity, and firewall settings." if unreachable else None
            raise AppleFailure(stage, None, hint, trace)
        require(isinstance(result.get("session"), dict), "Apple sign-in could not be completed.")
        session = result["session"]
        require(type(session.get("expires_at_ms")) is int, "Invalid Apple developer session expiry")
        return {"account": email.casefold(), "accountID": session.get("account_id"),
                "token": session.get("token"), "expires": session["expires_at_ms"] // 1000}

    def _helper_login(self, email, password, conversation):
        process = subprocess.Popen([self.helper, "login"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   stderr=subprocess.DEVNULL)
        result = None
        try:
            request = json.dumps({"email": email, "password": password,
                                  "state": base64.b64encode(self.state).decode()}).encode()
            process.stdin.write(request + b"\n")
            process.stdin.flush()
            del request
            while result is None:
                line = process.stdout.readline(4 * 1024 * 1024)
                if not line:
                    break
                message = json.loads(line)
                require(type(message) is dict, "Invalid Apple sign-in helper reply")
                if message.get("event") not in ("code", "phones"):
                    result = message
                    continue
                reply = {"cancel": True}
                try:
                    reply = conversation.reply(message)
                finally:
                    process.stdin.write(json.dumps(reply).encode() + b"\n")
                    process.stdin.flush()
                    reply = None
        finally:
            try:
                process.stdin.close()
            except OSError:
                pass
            try:
                try:
                    process.wait(timeout=30)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
            finally:
                process.stdout.close()
        return result if isinstance(result, dict) else {"result": "failed"}

    def _read_selected_profile(self):
        try:
            return self.store.read(self.item), False
        except LegacyCredentialInaccessible:
            return None, True

    def rejection_marker(self, profile):
        return scope("mac-adi-rejected-profile-v1", self.item, hashlib.sha256(profile).hexdigest())

    def windows_staged_repair(self):
        if os.name != "nt":
            return False
        from windows_credentials import WindowsCredentials
        return isinstance(self.store, WindowsCredentials)

    def windows_rejection_marker(self, profile):
        return scope("windows-adi-rejected-profile-v1", self.item, hashlib.sha256(profile).hexdigest())

    def prepare_windows_repair(self):
        """At most one staged replacement of the exact rejected DPAPI profile.
        The supported Windows provider remains unchanged; Apple decides whether
        to accept the new enrollment. Do not use another device's identity."""
        if not self.automatic_repair_allowed or self.item is None:
            return
        old = self.store.read(self.item)
        self._profile_for_preflight = (old, False)
        if old is None or self.store.read(self.windows_rejection_marker(old)) != b"srp-init:-29004":
            return
        require(self.repair_original is None and not self.repair_requested,
                "Authentication repair cannot be repeated in this operation")
        once = scope("windows-adi-automatic-repair-attempt-v1", self.item, hashlib.sha256(old).hexdigest())
        attempt = scope("windows-adi-repair-attempt-v1", self.item)
        count_item = scope("windows-adi-repair-count-v1", self.item)
        now = int(time.time())
        require(self.store.read(once) is None,
                "Automatic authentication repair was already attempted for this profile. The original profile is preserved.")
        last, count = self.store.read(attempt), self.store.read(count_item)
        require(last is None or (re.fullmatch(rb"[0-9]{1,12}", last) is not None
                                 and now - int(last) >= 86400),
                "Authentication repair was attempted recently. Wait before trying again.")
        require(count is None or (re.fullmatch(rb"[0-4]", count) is not None),
                "The authentication recovery limit was reached. The original profile is preserved.")
        # Reserve the attempt before any Apple request. An interruption cannot
        # lead to another registration for this profile.
        stamp = str(now).encode("ascii")
        for item, value in ((once, stamp), (attempt, stamp),
                            (count_item, str(int(count or b"0") + 1).encode("ascii"))):
            self.store.write(item, value)
            require(self.store.read(item) == value, "Could not record authentication repair")
        self.repair_requested = True
        self.automatic_repair_selected = True
        self.repair_original = old
        self._profile_for_preflight = (None, False)

    def identity(self):
        if self.windows_staged_repair():
            self.prepare_windows_repair()
            return self._execute("identity", b"", "Load local Windows ADI provider")["identity"]
        if os.name != "nt" and self.item is not None:
            self._profile_for_preflight = self._read_selected_profile()
            state, _ = self._profile_for_preflight
        else:
            state = None

        result = self._execute(
            "identity", state or b"",
            "Load clean-room Apple ADI provider"
        )
        profile_format = result.get("profile_format")
        if (
            type(profile_format) is str
            and profile_format in ("new", "legacy", "genuine")
        ):
            self.profile_format = profile_format
        if (not self.repair_requested and self.automatic_repair_allowed
                and isinstance(self.store, BrokerStore)
                and state is not None and self.profile_format == "legacy"
                and self.store.read(self.rejection_marker(state)) == b"srp-init:-29004"):
            require(self.store.read(scope("mac-adi-automatic-repair-attempt-v1", self.item,
                                          hashlib.sha256(state).hexdigest())) is None,
                    "Automatic authentication repair was already attempted for this profile. The original profile is preserved.")
            self.repair_requested = True
            self.automatic_repair_selected = True
        if self.repair_requested:
            require(self.repair_original is None and not self.repair_promoted,
                    "Authentication repair cannot be repeated in this operation")
            require(state is not None and self.profile_format == "legacy",
                    "Authentication repair is only available for a saved legacy profile")
            require(isinstance(self.store, BrokerStore), "Authentication repair requires the secure credential vault")
            attempt = scope("mac-adi-repair-attempt-v1", self.item)
            now = int(time.time())
            last = self.store.read(attempt)
            if last is not None:
                require(re.fullmatch(rb"[0-9]{1,12}", last) is not None
                        and now - int(last) >= 86400,
                        "Authentication repair was attempted recently. Wait before trying again.")
            if not self.automatic_repair_selected:
                require(confirm_action(self.approve,
                            "Repair the legacy authentication profile for the Apple ID you entered? "
                            "This registers one new local authentication profile with Apple. "
                            "The existing profile stays active unless the replacement signs in successfully.",
                            "REPAIR-ADI", "Continue") == "REPAIR-ADI", "Authentication repair cancelled")
            # Record the attempt before any provisioning. Cancellation,
            # failure and relaunch cannot turn this into an automatic retry loop.
            stamp = str(now).encode("ascii")
            self.store.write(attempt, stamp)
            require(self.store.read(attempt) == stamp, "Could not record authentication repair")
            if self.automatic_repair_selected:
                once = scope("mac-adi-automatic-repair-attempt-v1", self.item, hashlib.sha256(state).hexdigest())
                self.store.write(once, stamp)
                require(self.store.read(once) == stamp, "Could not record authentication repair")
            result = self._execute("identity", b"", "Prepare genuine Mac authentication profile")
            require(result.get("profile_format") == "new", "Could not prepare genuine Mac authentication profile")
            self.repair_original = state
            self._profile_for_preflight = (None, False)
            self.profile_format = "new"
        return result["identity"]

    def promote_repaired_profile(self):
        """Called only after the replacement's developer session is validated."""
        if self.repair_original is None:
            return
        require(self.repair_requested and not self.repair_promoted and self.state,
                "Invalid authentication repair state")
        original = self.repair_original
        require(self.store.read(self.item) == original, "Authentication profile changed during repair")
        archive_namespace = "windows-adi-staged-archive-v1" if self.windows_staged_repair() else "mac-adi-legacy-archive-v1"
        archive = scope(archive_namespace, self.item, hashlib.sha256(original).hexdigest())
        self.store.write(archive, original)
        require(self.store.read(archive) == original, "Could not verify the original authentication profile archive")
        # Broker put is atomic; the archive is already durable if readback fails.
        self.store.write(self.item, self.state)
        require(self.store.read(self.item) == self.state, "Could not verify repaired authentication profile")
        self.repair_promoted = True
        self.repair_original = None
        auth_timeline(self.approve, "adi_state_saved", saved=True)
        if self.windows_staged_repair() and ADI_DIAGNOSTICS:
            try:
                self.store.write(provenance_item(self.item), provenance_record(self.state, time.time(), build_revision()))
                saved = True
            except (OSError, ValueError):
                saved = False
            auth_timeline(self.approve, "adi_provenance_saved", saved=saved)

    def headers(self, prepare):
        require(self.item is not None, "Missing local anisette account scope")
        auth_timeline(self.approve, "adi_preflight" if prepare else "anisette_requested")
        if prepare:
            if self._profile_for_preflight is not None:
                self.state, legacy_inaccessible = self._profile_for_preflight
                self._profile_for_preflight = None
            else:
                self.state, legacy_inaccessible = self._read_selected_profile()
            # Whether this sign-in uses a saved profile (recovery may be offered).
            self.restored = self.state is not None
            facts = {"legacy": "inaccessible"} if legacy_inaccessible else {}
            if self.state is not None and ADI_DIAGNOSTICS:
                try:
                    raw = self.store.read(provenance_item(self.item))
                except (OSError, ValueError):
                    raw = None
                facts = provenance_facts(raw, self.state, time.time())
            if self.profile_format is not None:
                facts["operation"] = "profile-" + self.profile_format
            auth_timeline(self.approve, "adi_state", state="found" if self.state is not None else "missing", **facts)
        if self.state is None:
            require(prepare, "Apple ADI provisioning cancelled")
            if self.repair_requested:
                require(self.repair_original is not None, "Authentication repair was not confirmed")
                auth_timeline(self.approve, "adi_consent_automatic" if self.automatic_repair_selected else "adi_consent_accepted")
            elif automatic_provisioning_consent(self.approve):
                auth_timeline(self.approve, "adi_consent_automatic")
            else:
                auth_timeline(self.approve, "adi_consent_requested")
                approved = False
                try:
                    approved = confirm_action(self.approve, "Allow a new local ADI profile to provision with Apple?",
                                              "ANISETTE", "Continue") == "ANISETTE"
                finally:
                    # A cancelled dialog raises; record it before the error propagates.
                    auth_timeline(self.approve, "adi_consent_accepted" if approved else "adi_consent_declined")
                require(approved, "Apple ADI provisioning cancelled")
            mode = "provision"
            auth_timeline(self.approve, "adi_provision_started")
        else:
            mode = "headers"
        result = self._execute(mode, self.state or b"", "Derive local anisette")
        if "status" in result:
            status, count = result["status"], result["requests"]
            require(type(status) is int and type(count) is int, "Invalid local ADI status")
            auth_timeline(self.approve, "adi_provision_failed" if mode == "provision" else "adi_headers_failed",
                          status=status, requests=count, trace=result.get("trace"))
            hint = result.get("network_hint")
            detail = f" {hint}" if isinstance(hint, str) else ""
            from ui_protocol import sanitized_trace
            trace = sanitized_trace(result.get("trace"))
            if trace:
                print(f"Apple ADI provisioning failed. requests: {trace}", file=__import__("sys").stderr, flush=True)
            # The stored identity, if any, is untouched: nothing is written on failure.
            raise ValueError(f"Apple ADI failed with status {status} after {count} Apple requests.{detail}")
        if mode == "provision":
            from ui_protocol import sanitized_trace
            trace = sanitized_trace(result.get("trace"))
            if trace:
                print(f"Apple ADI provisioning succeeded. requests: {trace}", file=__import__("sys").stderr, flush=True)
            auth_timeline(self.approve, "adi_provision_succeeded", trace=result.get("trace"))
            state = base64.b64decode(result["state"], validate=True)
            require(state and len(state) <= 1024 * 1024, "Invalid local ADI state")
            if self.repair_requested:
                require(self.repair_original is not None, "Authentication repair was not confirmed")
                if self.windows_staged_repair():
                    # Windows headers mode is offline and refuses all transport.
                    checked = self._execute("headers", state, "Verify replacement profile offline")
                    require("status" not in checked and anisette_header_shape(checked.get("headers")),
                            "Invalid replacement authentication profile")
                else:
                    checked = self._execute("identity", state, "Verify replacement profile offline")
                    require(checked.get("profile_format") == "genuine", "Replacement authentication profile is not genuine")
            else:
                self.store.write(self.item, state)
            self.state = state
            if ADI_DIAGNOSTICS and not self.repair_requested:
                # Persistence check: the next launch must find this same profile.
                auth_timeline(self.approve, "adi_state_saved", saved=self.store.read(self.item) == state)
                # Provenance never blocks sign-in; a failure only leaves it unknown.
                try:
                    self.store.write(provenance_item(self.item), provenance_record(state, time.time(), build_revision()))
                    saved = True
                except (OSError, ValueError):
                    saved = False
                auth_timeline(self.approve, "adi_provenance_saved", saved=saved)
        auth_timeline(self.approve, "anisette_returned", complete=anisette_header_shape(result["headers"]))
        return result["headers"]


def runtime_components(components):
    """Only the audited integrated Store layout receives the runtime group."""
    if ".LiveProcess" not in components.values():
        return False
    require(components == {"": "", "PlugIns/LiveProcess.appex": ".LiveProcess"},
            "Unexpected integrated Store component layout")
    return True


def runtime_group_identifier(team):
    require(isinstance(team, str) and re.fullmatch(r"[A-Z0-9]{10}", team),
            "Invalid runtime group team")
    return "group.app.zagstore.runtime." + team


class Provisioning:
    def __init__(self, endpoint, udid, store, openssl, choose_team, approve, native_helper=None,
                 upgrade=False, components=None, *, imported_bundle=None, imported_name=None, platform="ios", runtime_group=False,
                 runtime_group_authorized=False):
        require(platform in ("ios", "tvos"), "Unsupported provisioning platform")
        if platform == "tvos":
            # tvOS reuses the account's development certificate and never
            # replaces or revokes one; imported apps stay iOS-only.
            require(native_helper is not None and endpoint is None and imported_bundle is None,
                    "tvOS provisioning requires native anisette and a tvOS test app")
        self.platform = platform
        self.endpoint = endpoint
        self.native = NativeAnisette(native_helper, store, approve) if native_helper else None
        self.udid = udid
        self.store = store
        self.openssl = openssl
        self.choose_team = choose_team
        self.approve = approve
        self.anisette_scope = None
        self.identity = None
        self.team = None
        self.upgrade = upgrade
        self.components = components if components is not None else {"": ""}
        self.runtime_group = runtime_group
        # An explicit official Containers GUI install includes this required capability.
        from ui_protocol import Channel
        self.runtime_group_authorized = (runtime_group_authorized is True and runtime_group
                                         and isinstance(getattr(approve, "__self__", None), Channel))
        self.memory_capability = {}
        require(not runtime_group or (imported_bundle is None and platform == "ios"
                and self.native is not None and endpoint is None and runtime_components(self.components)),
                "Runtime group requires authenticated native integrated Store provisioning")
        self.imported_bundle = imported_bundle
        self.imported_name = imported_name
        if imported_bundle is not None:
            from ipa_preview import mapped_import_bundle, validate_imported_components
            mapped_import_bundle(imported_bundle, "AAAAAAAAAA")
            validate_imported_components(self.components)
            require(not upgrade, "Imported provisioning currently supports fresh installs only")
            require(self.native is not None and endpoint is None,
                    "Imported provisioning requires native anisette")
        self.profiles = {}
        self.account_bootstrap = False
        self.account_credential = None
        self.account_id = None
        self.email = None
        self._pending_password = None
        self.session_enabled = False
        self.keep_session = False
        self.saved_session = None
        self.saved_session_fresh = False
        self.session_checked = False
        self.session_finalized = False
        self.session_team_name = ""
        self.session_display = None

    def capture_session_team_name(self, teams):
        for row in teams:
            if row.get("id") == self.team:
                name = row.get("name")
                if isinstance(name, str):
                    self.session_team_name = "".join(c for c in name if ord(c) >= 32 and ord(c) != 127)[:120].strip()
                break

    def handle(self, message):
        event = message["event"]
        if event == "configuration":
            self._pending_password = None
            from ui_protocol import Channel
            channel = getattr(self.approve, "__self__", None)
            self.session_enabled = bool(self.native and isinstance(channel, Channel)
                                        and getattr(channel, "persistent_sessions", False))
            self.keep_session = False
            self.saved_session = None
            self.saved_session_fresh = False
            self.session_checked = False
            self.session_finalized = False
            self.session_team_name = ""
            self.session_display = None
            if self.session_enabled:
                email, self._pending_password, self.keep_session = channel.session_credentials()
                channel.send({"type": "session_diagnostic", "phase": "credentials_keep" if self.keep_session else "credentials_no_keep"})
            elif self.native and isinstance(channel, Channel):
                email, self._pending_password = channel.credentials()
            else:
                email = self.approve("Apple ID: ").strip()
            require(email, "Apple ID is required")
            # Windows diagnostics: how the received Apple ID looks, never the address.
            # The engine sends it to Apple exactly as received (already trimmed).
            auth_timeline(self.approve, "apple_account_shape", trimmed=email != email.strip(),
                          uppercase=email != email.lower(), inner_space=any(c.isspace() for c in email.strip()),
                          ascii=email.isascii())
            self.email = email
            if self.native:
                profile = "clean-room-windows-parity-v1" if os.name == "nt" else "clean-room-mac-legacy-v1"
                self.native.item = scope("anisette", profile, email.casefold())
                config = {"provider": "native", "email": email, "udid": self.udid, "suffixes": list(self.components.values()),
                          "allow_certificate_replacement": not self.upgrade and not self.runtime_group and self.platform == "ios"}
                if self.runtime_group:
                    config["runtime_group"] = True
                if self.platform == "tvos":
                    require(not self.account_bootstrap, "tvOS provisioning cannot transfer accounts")
                    config["platform"] = "tvos"
                if self.imported_bundle is not None:
                    from ipa_preview import mapped_import_bundle
                    require(not self.account_bootstrap, "Imported apps cannot receive account bootstrap")
                    config["imported_prefix"] = mapped_import_bundle(self.imported_bundle, "AAAAAAAAAA").rsplit(".", 1)[0]
                    if self.imported_name is not None:
                        require(isinstance(self.imported_name, str), "Invalid imported App ID name")
                        label = " ".join(re.sub(r"[^A-Za-z0-9 ]", " ", self.imported_name).split())[:36].strip()
                        if label:
                            config["imported_name"] = label
                if self.account_bootstrap:
                    config["account_bootstrap"] = True
                if self.session_enabled:
                    config["persistent_session"] = True
                    item = session_scope(email)
                    if getattr(self.native, "repair_requested", False) is True:
                        require(self.store.read_session(item) is None,
                                "A saved Apple ID session exists. Use the existing session or explicitly sign out first.")
                    elif self.keep_session:
                        raw = self.store.read_session(item)
                        channel.send({"type": "session_diagnostic", "phase": "keychain_found" if raw is not None else "keychain_missing"})
                        if raw is not None:
                            try:
                                require(len(raw) <= 8192, "Invalid saved Apple ID session")
                                stored = validate_saved_session(json.loads(raw), email)
                                self.saved_session = {key: stored[key] for key in ("account", "accountID", "token", "expires")}
                                self.session_team_name = stored.get("teamName", "")
                            except (ValueError, TypeError, UnicodeError):
                                channel.send({"type": "session_diagnostic", "phase": "keychain_invalid"})
                                self.store.delete_session(item)
                                channel.send({"type": "session_cleared", "account": email})
                    else:
                        # Explicit opt-out also removes any previous cached token.
                        self.store.delete_session(item)
                        channel.send({"type": "session_cleared", "account": email})
                self.native.automatic_repair_allowed = (
                    (self.native.windows_staged_repair()
                     or (os.name != "nt" and isinstance(self.store, BrokerStore)))
                    and self.session_enabled and getattr(self, "authentication_only", False) is True
                    and bool(self._pending_password) and self.saved_session is None
                    and not self.native.repair_requested
                )
                return config
            require(self.endpoint and confirm_action(self.approve, __import__("ui_protocol").t("Use approved anisette service {0}?", self.endpoint), "ANISETTE", "Continue")
                    == "ANISETTE", "Remote anisette cancelled")
            self.anisette_scope = scope("anisette", self.endpoint, email.casefold())
            return {"provider": "remote", "endpoint": self.endpoint, "email": email, "udid": self.udid,
                    "suffixes": list(self.components.values())}
        if event == "saved_session":
            require(self.session_enabled and not self.session_checked, "Unexpected saved session request")
            self.session_checked = True
            auth_timeline(self.approve, "session_restore_requested",
                          state="found" if self.saved_session is not None else "missing")
            if (APPLE_AUTH_SIGN_IN and self.saved_session is not None
                    and self.saved_session["expires"] <= time.time() + 120):
                # Expired (or about to): sign in again with apple-auth rather than
                # letting the engine fall back to its own password sign-in.
                self.saved_session = None
            if APPLE_AUTH_SIGN_IN and self.saved_session is None and self.native is not None:
                # Intel macOS candidate: sign in with apple-auth 0.1.5's complete
                # implementation and hand the engine its existing restore path
                # (read-only ListTeams validation, then the unchanged flow).
                password, self._pending_password = self._pending_password, None
                if password is None:
                    from ui_protocol import Channel
                    channel = getattr(self.approve, "__self__", None)
                    password = (channel.ask("Apple ID password: ", secret=True) if isinstance(channel, Channel)
                                else secret("Apple ID password: "))
                try:
                    fresh = self.native.apple_auth_session(self.email, password, self.approve)
                finally:
                    password = None
                self.saved_session = validate_saved_session(fresh, self.email)
                self.saved_session_fresh = True
            return self.saved_session
        if event == "session_rejected":
            require(self.session_enabled and self.session_checked and self.saved_session is not None,
                    "Unexpected saved session rejection")
            if self.native is not None and getattr(self.native, "repair_requested", False) is True:
                from ui_protocol import AppleFailure
                raise AppleFailure("Apple developer session", None, None)
            self.store.delete_session(session_scope(self.email))
            auth_timeline(self.approve, "session_rejected")
            channel = getattr(self.approve, "__self__", None)
            from ui_protocol import Channel
            if isinstance(channel, Channel):
                channel.send({"type": "session_cleared", "account": self.email})
            self.saved_session = None
            self.saved_session_fresh = False
            self.session_team_name = ""
            # The engine only listed teams (read-only) with the rejected session:
            # the run restarts once and signs in again with apple-auth.
            self.reauthenticate = APPLE_AUTH_SIGN_IN
            return True
        if event == "session_validated":
            require(self.session_enabled and self.session_checked and not self.session_finalized,
                    "Unexpected validated session")
            from ui_protocol import Channel
            channel = getattr(self.approve, "__self__", None)
            if isinstance(channel, Channel):
                channel.send({"type": "session_diagnostic", "phase": "developer_authenticated"})
            value = validate_saved_session(message["session"], self.email)
            require(self.team is not None and value["accountID"] == self.account_id,
                    "Validated session does not match authenticated account")
            self.session_finalized = True
            auth_timeline(self.approve, "session_validated", saved=self.keep_session)
            if self.saved_session is not None:
                require(value == self.saved_session, "Saved Apple ID session identity changed")
            if self.native is not None and getattr(self.native, "repair_requested", False) is True:
                require(self.saved_session_fresh, "Repair requires a newly authenticated developer session")
                self.native.promote_repaired_profile()
            if self.keep_session:
                if self.session_team_name:
                    value = dict(value, teamName=self.session_team_name)
                def notify(phase):
                    if isinstance(channel, Channel):
                        channel.send({"type": "session_diagnostic", "phase": phase})

                restored = persist_validated_session(
                    self.store, self.email, value, None if self.saved_session_fresh else self.saved_session, notify)
                # The private event carries only non-secret display metadata.
                channel = getattr(self.approve, "__self__", None)
                from ui_protocol import Channel
                self.session_display = {"account": self.email, "expires": restored["expires"],
                                        "name": restored.get("teamName", "")}
                if isinstance(channel, Channel):
                    channel.send({"type": "session_saved", "session": self.session_display})
                    channel.send({"type": "session_diagnostic", "phase": "session_saved"})
            else:
                if isinstance(channel, Channel):
                    channel.send({"type": "session_diagnostic", "phase": "session_not_saved"})
                self.session_display = {"account": self.email, "expires": None, "name": ""}
            self.saved_session = None
            self._pending_password = None
            return True
        if event in ("native_identity", "native_headers"):
            require(self.native is not None, "Local anisette is not configured")
            if event == "native_identity":
                identity = self.native.identity()
                auth_timeline(self.approve, "adi_identity_loaded")
                return identity
            return self.native.headers(message["prepare"])
        if event == "password":
            if APPLE_AUTH_SIGN_IN:
                # The engine's own (isideload) sign-in is never used.
                if getattr(self, "reauthenticate", False):
                    raise ReauthenticationRequired()
                raise ValueError("Apple sign-in is available only through Zag Loader's verified sign-in.")
            auth_timeline(self.approve, "apple_password_requested")
            if self._pending_password is not None:
                password, self._pending_password = self._pending_password, None
                return password
            from ui_protocol import Channel
            channel = getattr(self.approve, "__self__", None)
            if isinstance(channel, Channel):
                return channel.ask("Apple ID password: ", secret=True)
            return secret("Apple ID password: ")
        if event in ("state_read", "state_write"):
            require(self.anisette_scope is not None, "Missing anisette account scope")
            item = scope(self.anisette_scope, message["key"])
            if event == "state_read":
                data = self.store.read(item)
                return None if data is None else data.decode("utf-8")
            self.store.write(item, message["value"].encode())
            return True
        if event == "two_factor":
            auth_timeline(self.approve, "apple_two_factor_requested")
            return two_factor(message, self.approve)
        if event == "team":
            account = message["account"]
            require(isinstance(account, str) and account, "Missing authenticated Apple account ID")
            self.account_id = account
            require(not (message.get("paid_only") is True and not message["teams"]), PAID_TEAM_ONLY)
            self.team = self.choose_team(message["teams"])
            self.capture_session_team_name(message["teams"])
            if self.imported_bundle is None:
                self.receipt_item = scope("installed-leaf", self.udid.casefold(), self.team)
            else:
                from ipa_preview import mapped_import_bundle
                self.receipt_item = scope("imported-installed-leaf", self.udid.casefold(),
                                          mapped_import_bundle(self.imported_bundle, self.team))
            transfer_leaf = getattr(self, "verified_transfer_leaf", None)
            local_leaf = getattr(self, "verified_local_leaf", None)
            require(local_leaf is None or (transfer_leaf is None and isinstance(self.store, BrokerStore)),
                    "Invalid signing recovery request")
            expected = local_leaf if local_leaf is not None else transfer_leaf
            require(expected is None or (isinstance(expected, str) and re.fullmatch(r"[0-9a-f]{64}", expected)
                                         and self.upgrade and self.imported_bundle is None),
                    "Invalid signing recovery request")
            try:
                stored_leaf = self.store.read(self.receipt_item) if self.upgrade else None
            except LegacyCredentialInaccessible:
                require(expected is not None and isinstance(self.store, BrokerStore),
                        "Original signing receipt unavailable. In-place recovery is blocked.")
                stored_leaf = None
            require(not (self.runtime_group and self.upgrade) or stored_leaf is not None or
                    (expected is not None and isinstance(self.store, BrokerStore)),
                    "Runtime upgrade requires the original installed signing receipt")
            if stored_leaf is not None:
                require(expected is None or stored_leaf == expected.encode("ascii"), "Signing receipt changed during recovery")
                expected = stored_leaf.decode("ascii")
                require(re.fullmatch(r"[0-9a-f]{64}", expected), "Installed signing receipt is unreadable")
            self.identity = Identity(self.store, account, self.team, self.openssl, self.approve, self.upgrade, expected,
                                     legacy_key_reader=getattr(self, "legacy_signing_key_reader", None),
                                     quiet_legacy_key_reader=getattr(self, "quiet_legacy_signing_key_reader", None))
            return self.team
        if event == "runtime_group_consent":
            require(self.runtime_group and self.identity is not None and self.team is not None,
                    "Unexpected runtime App Group request")
            group = runtime_group_identifier(self.team)
            require(message.get("group") == group, "Unexpected runtime App Group")
            if self.runtime_group_authorized:
                return True
            require(confirm_action(self.approve, __import__("ui_protocol").t(
                "Zag Containers needs one App Group shared by Zag Store and its LiveProcess extension. "
                "Allow Apple to register or reuse {0} and assign it to those two App IDs? "
                "Existing signing identities are not replaced by this capability operation.", group),
                "RUNTIME-GROUP", "Continue") == "RUNTIME-GROUP",
                "Runtime App Group provisioning cancelled")
            return True
        if event == "memory_capability_consent":
            require(self.runtime_group and self.identity is not None and self.team is not None
                    and message.get("capability") in MEMORY_CAPABILITY_IDS, "Unexpected memory capability request")
            # A validated official Containers install also authorizes both
            # optional capability requests. Apple retains the final decision.
            if self.runtime_group_authorized:
                return True
            if message["capability"] == "EXTENDED_VIRTUAL_ADDRESSING":
                return confirm_action(self.approve,
                    "Optionally, Zag Loader can also ask Apple to enable Extended Virtual Addressing on the Zag Store "
                    "and LiveProcess App IDs, which gives apps a larger address space. Apple decides whether your "
                    "team can use it; if Apple refuses, installation continues without it.",
                    "ADDRESSING", "Request") == "ADDRESSING"
            return confirm_action(self.approve,
                "Optionally, Zag Loader can ask Apple to enable Increased Memory Limit on the Zag Store and "
                "LiveProcess App IDs, so guest apps in Zag Containers may use more memory. Apple decides whether "
                "your team can use it; if Apple refuses, installation continues without it. It does not "
                "guarantee a fixed amount of memory.",
                "MEMORY", "Request") == "MEMORY"
        if event == "memory_capability":
            capability = message.get("capability", "INCREASED_MEMORY_LIMIT")
            require(self.runtime_group and message.get("suffix") in ("", ".LiveProcess")
                    and capability in MEMORY_CAPABILITY_IDS
                    and message.get("status") in ("requested", "refused"), "Unexpected memory capability result")
            if capability == "INCREASED_MEMORY_LIMIT":
                self.memory_capability[message["suffix"]] = message["status"]
            else:
                self.memory_capability[message["suffix"] + "|" + capability] = message["status"]
            return True
        if event == "app_id_inventory":
            require(self.imported_bundle is not None and self.identity is not None,
                    "Unexpected imported App ID inventory")
            registered, reused, needed = (message.get(key) for key in ("registered", "reused", "needed"))
            require(all(type(value) is int and 0 <= value <= 1000
                        for value in (registered, reused, needed))
                    and reused <= registered and reused + needed == len(self.components),
                    "Invalid App ID inventory counts")
            maximum, available = (message.get(key) for key in ("maximum", "available"))
            require(maximum is None or (type(maximum) is int and 0 <= maximum <= 1000),
                    "Invalid App ID quota maximum")
            require(available is None or (type(available) is int and -1000 <= available <= 1000),
                    "Invalid App ID quota balance")
            # Negative or inconsistent quota fields are not a reliable balance.
            known = (available is not None and available >= 0
                     and (maximum is None or available <= maximum))
            from ui_protocol import t, join
            summary = [t("Apple reports {0} registered App IDs.", registered),
                       t("This app uses {0} IDs: {1} reusable, {2} new.", len(self.components), reused, needed)]
            if maximum is not None and maximum > 0:
                summary.append(t("Apple reports a maximum of {0} App IDs.", maximum))
            else:
                summary.append("Personal Teams allow up to 10 IDs per 7 days.")
            if known:
                summary.append(t("Apple reports {0} available App ID slots.", available))
                if needed > available:
                    from ui_protocol import AppIDCapacityFailure
                    raise AppIDCapacityFailure(registered, reused, needed, available)
            else:
                summary.append("Apple did not report a usable quota balance; inventory count is not a guaranteed quota balance.")
                if needed and registered + needed > 10:
                    summary.append("The reported inventory suggests insufficient capacity. "
                                   "Cancel and select another eligible Apple ID or wait for IDs to expire "
                                   "unless you know capacity is available.")
            summary.append("Continue with provisioning? No existing certificates or IDs will be revoked.")
            summary = join(*summary)
            require(confirm_action(self.approve, summary, "IMPORT-APP-IDS", "Continue")
                    == "IMPORT-APP-IDS", "Installation cancelled")
            return True
        if event == "account_bootstrap":
            # This event arrives over the private child pipe, never the GUI
            # event stream, and is retained in memory only for this install.
            require(self.account_bootstrap and self.native is not None and self.identity is not None
                    and self.account_credential is None, "Unexpected account bootstrap event")
            token = message.get("credential")
            require(isinstance(token, dict) and set(token) == {"accountID", "token", "expiresAtMs"}
                    and token["accountID"] == self.account_id
                    and isinstance(token["accountID"], str) and 0 < len(token["accountID"]) <= 128
                    and isinstance(token["token"], str) and 0 < len(token["token"]) <= 3500
                    and all(ord(c) >= 32 for c in token["token"])
                    and type(token["expiresAtMs"]) is int
                    and token["expiresAtMs"] > int(dt.datetime.now(dt.timezone.utc).timestamp() * 1000),
                    "Invalid portable developer credential")
            require(isinstance(self.email, str) and 0 < len(self.email) <= 320, "Invalid account label")
            credential = {"token": token, "email": self.email}
            payload = json.dumps(credential, separators=(",", ":")).encode()
            require(len(payload) <= 4096, "Portable developer credential exceeds handoff limit")
            # Only the profile used by this native provisioning session.
            if os.name != "nt" and self.native.item == scope("anisette", "clean-room-mac-legacy-v1", self.email.casefold()):
                identity = portable_authentication_identity(self.native.state)
                if identity is not None:
                    candidate = json.dumps({**credential, "identity": identity}, separators=(",", ":")).encode()
                    if len(candidate) <= 48 * 1024:
                        payload = candidate
            self.account_credential = payload
            return True
        if event == "failure":
            code = message.get("code")
            from ui_protocol import AppleFailure
            failure = AppleFailure(message.get("stage"), code, message.get("network_hint"),
                                   message.get("trace"), message.get("retry_after"))
            from ui_protocol import APPLE_GUIDANCE
            stage = {"stage": failure.stage} if failure.stage in APPLE_GUIDANCE else {}
            if type(code) is int:
                auth_timeline(self.approve, "apple_rejected", code=code, trace=failure.trace, **stage)
            else:
                auth_timeline(self.approve, "apple_rejected", trace=failure.trace, **stage)
            sign_in = message.get("stage") == "Apple sign-in or verification"
            # The engine reports Apple's anisette resynchronisation demand
            # (GrandSlam Status.hsc 434 at srp-init) by its fixed guidance and
            # no Apple code; the local ADI bridge cannot synchronise.
            resync = sign_in and code is None and message.get("network_hint") == RESYNC_GUIDANCE
            if resync:
                auth_timeline(self.approve, "apple_protocol", condition="resync_required", hsc=434, operation="srp-init")
            trigger = "apple_code" if code == -29004 and sign_in else "resync_required" if resync else None
            if os.name == "nt" and trigger is not None:
                # Recorded for every such rejection: offered only for a saved device.
                restored = self.native is not None and getattr(self.native, "restored", False)
                auth_timeline(self.approve, "recovery_eligibility", eligible=restored, trigger=trigger,
                              reason="saved_device" if restored else "new_device" if self.native is not None else "no_native")
            if (os.name == "nt" and trigger is not None
                    and self.native is not None and getattr(self.native, "restored", False)):
                # Windows: the UI may offer, never start, a new local ADI device.
                from ui_protocol import Channel
                channel = getattr(self.approve, "__self__", None)
                if isinstance(channel, Channel):
                    channel.send({"type": "adi_recovery_available"})
            status = message.get("apple_status")
            if TIMELINE_ENABLED and type(status) is dict and type(code) is int:
                # Apple's own message and the response shape (names and types only).
                facts = {"code": code}
                if type(status.get("operation")) is str and re.fullmatch(r"[a-z][a-z0-9-]{0,39}", status["operation"]):
                    facts["operation"] = status["operation"]
                if status.get("message") is not None:
                    facts["message"] = status["message"]
                for name in ("status_fields", "response_fields"):
                    shape = field_shape(status.get(name))
                    if shape is not None:
                        facts[name] = shape
                response = field_shape(status.get("response_fields"))
                if facts.get("operation") == "srp-init" and response is not None:
                    names = {part.split(":")[0] for part in response.split()}
                    facts["srp_fields"] = len(names & _SRP_INIT_FIELDS)  # of the 5 SRP challenge fields
                auth_timeline(self.approve, "apple_status", **facts)
            if failure.trace:
                print(f"Apple sign-in failed. requests: {failure.trace}", file=__import__("sys").stderr, flush=True)
            raise failure
        if event == "auth_continuation":
            return continuation_event(message, self.approve)
        if event == "service_retry":
            return service_retry_event(message, self.approve)
        if event == "sign_in_trace":
            from ui_protocol import sanitized_trace
            trace = sanitized_trace(message.get("trace"))
            require(trace is not None, "Invalid sign-in trace")
            auth_timeline(self.approve, "apple_signed_in", trace=trace)
            print(f"Apple sign-in succeeded. requests: {trace}", file=__import__("sys").stderr, flush=True)
            return True
        require(self.identity is not None, "Missing authenticated signing identity")
        if event in ("certificate", "certificate_recovery", "certificate_reconcile"):
            certificates = message["certificates"]
            require(isinstance(certificates, list) and len(certificates) <= 64,
                    "Invalid development certificate inventory")
            phase = {"certificate": "initial inventory", "certificate_recovery": "after Apple refusal",
                     "certificate_reconcile": "after accepted request"}[event]
            if (getattr(self.identity, "exact_vault_upgrade", False) is True
                    or getattr(self.identity, "fresh_vault_reuse", False) is True):
                # Diagnostics must not retry a protected signing-key read or
                # prevent reuse of an active certificate. The actual issuance
                # path still fails closed on unknown pending-request state.
                if self.identity.exact_vault_upgrade:
                    require(event != "certificate_reconcile", "Invalid original signing key recovery")
                primary = self.identity.key_item == self.identity.primary_key_item and self.identity.key is not None
                try:
                    pending = self.store.read(self.identity.pending_item) not in (None, b"")
                except LegacyCredentialInaccessible:
                    pending = False  # inaccessible, separately recorded by broker timeline; never cleared
            else:
                primary = self.store.read(self.identity.primary_key_item) is not None
                pending = self.store.read(self.identity.pending_item) not in (None, b"")
            from ui_protocol import Channel
            channel = getattr(self.approve, "__self__", None)
            if isinstance(channel, Channel):
                channel.certificate_diagnostic(phase, len(certificates), primary, pending)
            else:
                print(f"Certificate check ({phase}): {len(certificates)} listed; "
                      f"original local key {'present' if primary else 'absent'}; "
                      f"pending request {'present' if pending else 'absent'}.",
                      file=__import__("sys").stderr, flush=True)
            if event == "certificate_reconcile":
                return self.identity.reconcile_issued(certificates)
            return self.identity.select(certificates, recovery=event == "certificate_recovery",
                                        allow_replacement=self.native is not None and not self.upgrade and not self.runtime_group)
        if event == "certificate_reuse":
            require(self.native is not None and not self.upgrade and not self.runtime_group, "Certificate replacement is unavailable for this installation")
            certificates = message["certificates"]
            require(isinstance(certificates, list) and len(certificates) <= 64,
                    "Invalid development certificate inventory")
            return self.identity.existing(certificates)
        if event == "certificate_replacement":
            require(self.native is not None and not self.upgrade and not self.runtime_group, "Certificate replacement is unavailable for this installation")
            return self.identity.authorize_replacement(message["candidates"])
        if event == "certificate_revoked":
            require(self.identity.replacement_authorized and not self.upgrade and not self.runtime_group,
                    "Unexpected certificate revocation acknowledgement")
            from ui_protocol import Channel
            channel = getattr(self.approve, "__self__", None)
            if isinstance(channel, Channel):
                channel.certificate_revoked()
            return True
        if event == "certificate_refused":
            # A refusal of a retry does not prove the earlier submission failed.
            if not self.identity.retrying_pending and getattr(self.identity, "exact_vault_upgrade", False) is not True:
                self.identity.clear_request()
            return True
        if event == "certificate_selected":
            return self.identity.bind(message["der"])
        if event == "profile":
            require(self.identity.certificate is not None, "Missing verified certificate binding")
            suffix = message["suffix"]
            require(suffix in self.components.values() and suffix not in self.profiles, "Unexpected provisioned component")
            self.profiles[suffix] = base64.b64decode(message["data"], validate=True)
            return True
        raise ValueError("Unknown desktop provisioning event")

    def run(self, binary):
        """One engine run; when Apple rejects a saved session during the engine's
        read-only validation, exactly one new run signs in with apple-auth."""
        self.reauthenticate = False
        try:
            return self._run_once(binary)
        except ReauthenticationRequired:
            self.reauthenticate = False
            try:
                return self._run_once(binary)
            except ReauthenticationRequired:
                from ui_protocol import AppleFailure
                raise AppleFailure("Apple developer session", None, None) from None

    def _run_once(self, binary):
        self._pending_password = None
        try:
            with subprocess.Popen([binary], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.DEVNULL, text=True, encoding="utf-8") as child:
                try:
                    for line in child.stdout:
                        response = self.handle(json.loads(line))
                        child.stdin.write(json.dumps(response) + "\n")
                        child.stdin.flush()
                    require(child.wait(timeout=10) == 0 and self.profiles.keys() == set(self.components.values()),
                            "Desktop Apple provisioning did not complete")
                finally:
                    if child.poll() is None:
                        child.kill()
                        child.wait()
            return self.team, self.identity, self.profiles
        finally:
            self._pending_password = None
            self.saved_session = None


def read_only_certificate_rows(store, openssl, account, team, rows):
    """Return bounded display metadata; keys remain in the private process."""
    require(isinstance(rows, list) and len(rows) <= 16, "Invalid certificate inventory size")
    primary = store.read(scope("signing-key", account, team))
    primary_public = command([openssl, "pkey", "-pubout"], primary, "Read local signing public key") if primary else None
    seen = set()
    output = []
    for row in rows:
        require(isinstance(row, dict) and set(row) == {"serial", "name", "der"}, "Invalid certificate inventory row")
        serial, name, encoded = (row[key] for key in ("serial", "name", "der"))
        require(isinstance(serial, str) and re.fullmatch(r"[0-9a-fA-F]{1,128}", serial)
                and isinstance(name, str) and len(name) <= 48 and all(ord(c) >= 32 and ord(c) != 127 for c in name)
                and isinstance(encoded, str) and len(encoded) <= 44000, "Invalid certificate metadata")
        der = base64.b64decode(encoded, validate=True)
        require(0 < len(der) <= 32768, "Invalid certificate length")
        fingerprint = hashlib.sha256(der).hexdigest()
        require(fingerprint not in seen, "Duplicate certificate")
        seen.add(fingerprint)
        metadata = command([openssl, "x509", "-inform", "DER", "-noout", "-serial", "-enddate"],
                           der, "Read certificate metadata").decode("ascii").splitlines()
        require(len(metadata) == 2 and metadata[0].startswith("serial=") and metadata[1].startswith("notAfter=")
                and metadata[0][7:].lstrip("0").upper() == serial.lstrip("0").upper(), "Certificate serial mismatch")
        expires = int(ssl.cert_time_to_seconds(metadata[1][9:]))
        require(0 <= expires <= 253402300799, "Invalid certificate expiry")
        leaf_public = command([openssl, "x509", "-inform", "DER", "-pubkey", "-noout"], der, "Read certificate public key")
        matched = primary_public is not None and leaf_public == primary_public
        if not matched:
            imported = store.read(scope("imported-signing-key", account, team, fingerprint))
            if imported:
                matched = leaf_public == command([openssl, "pkey", "-pubout"], imported, "Read imported signing public key")
        output.append({"fingerprint": fingerprint, "serial": serial.upper(), "name": name or "Apple Development",
                       "expires": expires, "key_available": matched})
    return output


def export_development_identity(identity, encoded, destination):
    """Export one matching identity as encrypted PKCS#12, without a plaintext key file."""
    path = Path(destination)
    require(path.is_absolute() and path.suffix.lower() in (".p12", ".pfx") and not path.exists(),
            "Choose a new PKCS#12 export destination")
    require(identity.existing([encoded]) is not None, "No matching active local signing identity")
    from ui_protocol import Channel
    channel = getattr(identity.approve, "__self__", None)
    require(isinstance(channel, Channel), "Certificate export requires private graphical transport")
    password = channel.ask("New PKCS#12 export password: ", secret=True)
    confirm = channel.ask("Confirm PKCS#12 export password: ", secret=True)
    require(password == confirm and 8 <= len(password.encode("utf-8")) <= 1024
            and not any(c in password for c in "\r\n\0"), "Export passwords must match and contain at least eight bytes")
    der = base64.b64decode(encoded, validate=True)
    pem = command([identity.openssl, "x509", "-inform", "DER"], der, "Read public certificate")
    with tempfile.TemporaryDirectory(prefix="zag-cert-export-") as folder:
        cert = Path(folder) / "certificate.pem"
        cert.write_bytes(pem)
        if os.name == "nt":
            cert = Path(folder) / "certificate.der"
            cert.write_bytes(der)
            helper = Path(identity.openssl).with_name("zag-desktop-signer.exe")
            result = subprocess.run([helper, "export-pkcs12", cert],
                                    input=password.encode("utf-8") + b"\x00" + identity.key,
                                    capture_output=True, timeout=120)
        else:
            reader, writer = os.pipe()
            try:
                try:
                    os.write(writer, password.encode("utf-8") + b"\n")
                finally:
                    os.close(writer)
                result = subprocess.run([identity.openssl, "pkcs12", "-export", "-inkey", "/dev/stdin",
                                         "-in", str(cert), "-passout", f"fd:{reader}"],
                                        input=identity.key, pass_fds=(reader,), capture_output=True, timeout=120)
            finally:
                os.close(reader)
    require(result.returncode == 0 and 0 < len(result.stdout) <= 4 * 1024 * 1024,
            "Could not create encrypted PKCS#12 export")
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_BINARY", 0), 0o600)
    try:
        with os.fdopen(fd, "wb") as output:
            output.write(result.stdout)
            output.flush()
            os.fsync(output.fileno())
    except BaseException:
        path.unlink(missing_ok=True)
        raise


class AppIDInventory(Provisioning):
    """Authenticate and list App IDs, without constructing a signing identity."""

    def __init__(self, store, openssl, choose_team, approve, native_helper, *, authentication_only=False, certificates_only=False,
                 certificate_import_scope=None, certificate_export=None, certificate_revoke=None, repair_profile=False):
        super().__init__(None, "inventory-only", store, openssl, choose_team, approve,
                         native_helper=native_helper, upgrade=True)
        require(self.native is not None, "App ID inventory requires native authentication")
        require(not (authentication_only and certificates_only), "Conflicting read-only inventory modes")
        require(not repair_profile or (authentication_only and os.name != "nt" and isinstance(store, BrokerStore)),
                "Authentication repair requires macOS account sign-in and the secure credential vault")
        self.native.repair_requested = repair_profile
        self.authentication_only = authentication_only
        self.certificates_only = certificates_only
        require(certificate_import_scope is None or certificates_only, "Certificate import requires certificate inventory")
        self.certificate_import_scope = certificate_import_scope
        require(certificate_export is None or certificate_import_scope is not None, "Certificate export requires authenticated scope")
        self.certificate_export = certificate_export
        require(certificate_revoke is None or (certificate_import_scope is not None and certificate_export is None),
                "Revocation requires an exclusive authenticated certificate operation")
        self.certificate_revoke = certificate_revoke
        self.revocation_requested = False
        self.inventory = None

    def handle(self, message):
        event = message["event"]
        if event == "configuration":
            config = super().handle(message)
            config["inventory_only"] = True
            if self.authentication_only:
                require(self.session_enabled, "Account sign-in requires persistent-session UI support")
                config["authentication_only"] = True
            config["allow_certificate_replacement"] = False
            if self.certificates_only:
                config["certificates_only"] = True
                if self.certificate_revoke is not None:
                    config["certificate_revoke"] = True
            return config
        if event == "team":
            require(self.team is None, "Duplicate App ID inventory team")
            self.account_id = message["account"]
            require(not (message.get("paid_only") is True and not message["teams"]), PAID_TEAM_ONLY)
            self.team = self.choose_team(message["teams"])
            self.capture_session_team_name(message["teams"])
            return self.team
        if event == "read_only_certificates":
            require(self.certificates_only and not self.authentication_only and self.team is not None
                    and self.inventory is None and not self.revocation_requested, "Unexpected certificate inventory")
            rows = message["rows"]
            self.inventory = read_only_certificate_rows(self.store, self.openssl, self.account_id, self.team, rows)
            if self.certificate_import_scope is not None:
                email, team = self.certificate_import_scope
                require(self.email.casefold() == email.casefold() and self.team == team,
                        "Authenticated account or team does not match the selected certificate inventory")
                require(bool(rows), "No eligible development certificates to import")
                if self.certificate_revoke is not None:
                    selected = [i for i, row in enumerate(self.inventory) if row["fingerprint"] == self.certificate_revoke]
                    require(len(selected) == 1, "Selected certificate is no longer available")
                    index = selected[0]
                    serial = self.inventory[index]["serial"]
                    require(confirm_action(self.approve, __import__("ui_protocol").t(
                        "Revoke development certificate SN {0} for Personal Team {1}? "
                        "Every app signed with this certificate may stop working on all devices. "
                        "No replacement will be issued and local keys will be retained.", serial, self.team),
                        "REVOKE-CERTIFICATE", "Revoke Certificate") == "REVOKE-CERTIFICATE",
                        "Certificate revocation cancelled")
                    self.revocation_requested = True
                    self.inventory = None
                    return {"revoke": index}
                identity = Identity(self.store, self.account_id, self.team, self.openssl, self.approve, upgrade=True)
                if self.certificate_export is None:
                    identity.import_existing([row["der"] for row in rows])
                else:
                    fingerprint, destination = self.certificate_export
                    selected = [row for row in rows if hashlib.sha256(base64.b64decode(row["der"], validate=True)).hexdigest() == fingerprint]
                    require(len(selected) == 1, "Selected certificate is no longer available")
                    export_development_identity(identity, selected[0]["der"], destination)
                self.inventory = read_only_certificate_rows(self.store, self.openssl, self.account_id, self.team, rows)
            return True
        if event == "certificate_revocation_result":
            require(self.certificates_only and self.revocation_requested and self.inventory is None
                    and self.certificate_revoke is not None, "Unexpected certificate revocation result")
            rows = read_only_certificate_rows(self.store, self.openssl, self.account_id, self.team, message["rows"])
            require(not any(row["fingerprint"] == self.certificate_revoke for row in rows),
                    "Certificate revocation has not been confirmed")
            self.inventory = rows
            return True
        if event == "read_only_app_ids":
            require(not self.certificates_only and not self.authentication_only and self.team is not None and self.inventory is None,
                    "Unexpected App ID inventory")
            inventory = message["inventory"]
            require(isinstance(inventory, dict) and set(inventory) == {"maximum", "available", "rows"},
                    "Invalid App ID inventory")
            maximum, available, rows = (inventory[key] for key in ("maximum", "available", "rows"))
            require(maximum is None or (type(maximum) is int and 0 <= maximum <= 1000), "Invalid App ID maximum")
            require(available is None or (type(available) is int and -1000 <= available <= 1000), "Invalid App ID balance")
            require(isinstance(rows, list) and len(rows) <= 1000, "Invalid App ID inventory size")
            seen = set()
            for row in rows:
                require(isinstance(row, dict) and set(row) == {"identifier", "name", "expires"}, "Invalid App ID row")
                identifier, name, expires = (row[key] for key in ("identifier", "name", "expires"))
                require(isinstance(identifier, str) and re.fullmatch(r"[A-Za-z0-9.*-]{1,255}", identifier)
                        and identifier not in seen, "Invalid or duplicate App ID")
                require(isinstance(name, str) and len(name) <= 120 and all(ord(c) >= 32 and ord(c) != 127 for c in name),
                        "Invalid App ID label")
                require(expires is None or (type(expires) is int and 0 <= expires <= 253402300799), "Invalid App ID expiry")
                seen.add(identifier)
            if available is not None and (available < 0 or (maximum is not None and available > maximum)):
                available = None
            self.inventory = {"maximum": maximum, "available": available, "rows": rows}
            return True
        require(event in ("native_identity", "native_headers", "password", "two_factor", "failure", "sign_in_trace", "auth_continuation",
                          "service_retry", "saved_session", "session_rejected", "session_validated"),
                "Read-only App ID inventory refused a provisioning event")
        return super().handle(message)

    def _run_once(self, binary):
        self._pending_password = None
        try:
            with subprocess.Popen([binary], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.DEVNULL, text=True, encoding="utf-8") as child:
                try:
                    for line in child.stdout:
                        require(len(line) <= 2_000_000, "Oversized inventory response")
                        response = self.handle(json.loads(line))
                        child.stdin.write(json.dumps(response) + "\n")
                        child.stdin.flush()
                    require(child.wait(timeout=10) == 0, "Apple authentication or inventory did not complete")
                    if self.authentication_only:
                        require(self.session_finalized and self.session_display is not None,
                                "Apple sign-in did not return a verified session result")
                    else:
                        require(self.inventory is not None, "Apple certificate inventory did not complete" if self.certificates_only else "Apple App ID inventory did not complete")
                finally:
                    if child.poll() is None:
                        child.kill()
                        child.wait()
            return self.session_display if self.authentication_only else self.inventory
        finally:
            self._pending_password = None
            self.saved_session = None

INCREASED_MEMORY_LIMIT = "com.apple.developer.kernel.increased-memory-limit"
EXTENDED_VIRTUAL_ADDRESSING = "com.apple.developer.kernel.extended-virtual-addressing"
# Apple's developer-services capability types for the two entitlements.
MEMORY_CAPABILITY_IDS = ("INCREASED_MEMORY_LIMIT", "EXTENDED_VIRTUAL_ADDRESSING")


def development_entitlements(profile, team, identifier):
    require(profile.get("LocalProvision") is True, "Apple did not issue a Personal Team profile")
    qualified = f"{team}.{identifier}"
    return {
        "application-identifier": qualified,
        "com.apple.developer.team-identifier": team,
        "get-task-allow": True,
        "keychain-access-groups": [qualified],
    }


def personal_entitlements(artifact, profile, certificate, team, udid, suffix="", *, imported_bundle=None, runtime_group=False):
    if imported_bundle is not None:
        from ipa_preview import mapped_import_bundle
        require(not suffix or (isinstance(suffix, str) and len(suffix) <= 180
                               and re.fullmatch(r"(?:\.[A-Za-z0-9-]+)+", suffix)),
                "Invalid imported extension identifier")
        identifier = mapped_import_bundle(imported_bundle, team) + suffix
    else:
        identifier = artifact.mapped_bundle(team) + suffix
    entitlements = development_entitlements(profile, team, identifier)
    qualified = f"{team}.{identifier}"
    if runtime_group:
        require(imported_bundle is None and suffix in ("", ".LiveProcess"),
                "Unexpected runtime group component")
        group = runtime_group_identifier(team)
        scope = profile.get("Entitlements")
        require(isinstance(scope, dict), "Missing Apple profile entitlements")
        allowed = scope.get("com.apple.security.application-groups")
        require(isinstance(allowed, list) and group in allowed,
                "Apple profile does not explicitly grant the required runtime App Group")
        require(profile["Entitlements"].get("application-identifier") == qualified,
                "Runtime component requires an exact Apple App ID")
        entitlements["com.apple.security.application-groups"] = [group]
        # Build 84: signed only when Apple's profile grants it as boolean true.
        for key in (INCREASED_MEMORY_LIMIT, EXTENDED_VIRTUAL_ADDRESSING):
            if scope.get(key) is True:
                entitlements[key] = True
    artifact.validate_profile(profile, entitlements, certificate, team, identifier, udid,
                              dt.datetime.now(dt.timezone.utc))
    return entitlements


def prepare_profile_root(artifact, repo, root, supplied=None):
    if supplied is None:
        pinned = (repo / "AppleAuthCore/zag-isideload/src/assets/apple_root.cer").read_bytes()
    else:
        require(supplied.is_file() and 0 < supplied.stat().st_size < 65536, "Invalid Apple root PEM")
        pinned = artifact.command("openssl", "x509", "-in", str(supplied), "-outform", "DER")
    require(hashlib.sha256(pinned).hexdigest() == artifact.APPLE_ROOT, "Unexpected profile trust anchor")
    root.write_text("-----BEGIN CERTIFICATE-----\n" + base64.encodebytes(pinned).decode("ascii")
                    + "-----END CERTIFICATE-----\n", encoding="ascii")


def signing_components(app, original):
    components = {"": ""}
    for path in sorted(app.rglob("*")):
        if not path.is_dir() or path.suffix not in (".app", ".appex", ".xpc"):
            continue
        relative = path.relative_to(app)
        require(path.suffix == ".appex" and len(relative.parts) == 2 and relative.parts[0] == "PlugIns",
                "Unsupported nested application or extension layout")
        info = plistlib.loads((path / "Info.plist").read_bytes())
        identifier = info.get("CFBundleIdentifier", "")
        require(identifier.startswith(original + "."), "Extension identifier does not belong to Zag Store")
        suffix = identifier[len(original):]
        require(re.fullmatch(r"(?:\.[A-Za-z0-9-]+)+", suffix) and suffix not in components.values(),
                "Invalid or repeated extension identifier")
        components[relative.as_posix()] = suffix
    return components


def sign(artifact, app, relative, team, udid, identity, profiles, components, root, helper, scratch, *, imported_bundle=None, runtime_group=False):
    if imported_bundle is not None:
        from ipa_preview import mapped_import_bundle, imported_components
        require(components == imported_components(app, imported_bundle)
                and set(profiles) == set(components.values()), "Unexpected imported components")
        require(plistlib.loads((app / "Info.plist").read_bytes()).get("CFBundleIdentifier") == imported_bundle,
                "Imported source identity mismatch")
        destination = mapped_import_bundle(imported_bundle, team)
    else:
        destination = artifact.mapped_bundle(team)
    require(not runtime_group or (imported_bundle is None and runtime_components(components)),
            "Unexpected runtime signing layout")
    manifest = {}
    for index, (path, suffix) in enumerate(components.items()):
        profile = scratch / f"component-{index}.mobileprovision"
        raw = profiles[suffix]
        profile.write_bytes(raw)
        trusted = plistlib.loads(artifact.command("openssl", "smime", "-verify", "-inform", "DER",
                                                 "-purpose", "any", "-CAfile", str(root), "-no-CApath", "-no-CAstore",
                                                 "-in", str(profile)))
        entitlements = personal_entitlements(artifact, trusted, identity.certificate, team, udid, suffix, imported_bundle=imported_bundle, runtime_group=runtime_group)
        manifest[path] = {"provision": raw, "entitlements": plistlib.dumps(entitlements)}
    leaf = scratch / "leaf.der"
    leaf.write_bytes(identity.certificate)
    component_file = scratch / "components.plist"
    component_file.write_bytes(plistlib.dumps(manifest))
    command([helper, "sign", app, destination, leaf, component_file],
            identity.key, "Strict desktop Zsign signing")
    signed = scratch / "signed.ipa"
    with zipfile.ZipFile(signed, "x", compression=zipfile.ZIP_DEFLATED, compresslevel=3) as archive:
        for path in sorted(app.rglob("*")):
            require(not path.is_symlink(), "Unexpected symbolic link after signing")
            archive.write(path, relative.joinpath(*path.relative_to(app).parts).as_posix())
    return signed


@contextmanager
def locked_cache(precompiled=None):
    import fcntl  # macOS adapter
    cache = Path.home() / "Library/Caches/app.zagstore.desktop-installer"
    cache.mkdir(mode=0o700, parents=True, exist_ok=True)
    info = cache.lstat()
    require(stat.S_ISDIR(info.st_mode) and info.st_uid == os.getuid() and info.st_mode & 0o077 == 0,
            "Installer cache must be a user-owned private directory")
    descriptor = os.open(cache / "install.lock", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise ValueError("Another desktop installer session is active") from error
        yield PrecompiledCache(precompiled) if precompiled is not None else BuildCache(cache)
    finally:
        os.close(descriptor)


class PrecompiledCache:
    """Explicit prebuilt helper adapter; never falls back to compilation."""

    def __init__(self, directory):
        original = Path(directory)
        require(original.is_dir() and not original.is_symlink(), "Precompiled helper directory is missing")
        self.directory = original.resolve(strict=True)
        info = self.directory.lstat()
        require(stat.S_ISDIR(info.st_mode) and info.st_uid == os.getuid()
                and info.st_mode & 0o022 == 0,
                "Precompiled helper directory must be user-owned and not writable by others")
        self._validate_inventory()

    def _validate_inventory(self):
        # Reject incomplete packages before starting release discovery or Apple sign-in.
        for name in ("release", "handoff", "zag_desktop", "zag-desktop-signer",
                     "zag-desktop-anisette", "openssl"):
            self.executable(name)
        lib = self.directory / "lib"
        require(lib.is_dir() and not lib.is_symlink(),
                "Packaged OpenSSL dependency directory is missing")
        for name in ("libssl.3.dylib", "libcrypto.3.dylib"):
            path = lib / name
            require(path.is_file() and not path.is_symlink(),
                    f"Missing packaged OpenSSL dependency: {name}")
            info = path.stat()
            require(stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid()
                    and info.st_mode & 0o022 == 0,
                    f"Packaged OpenSSL dependency has insecure permissions: {name}")

    def executable(self, name):
        path = self.directory / name
        require(path.is_file() and not path.is_symlink() and os.access(path, os.X_OK),
                f"Required precompiled helper is unavailable: {name}")
        info = path.stat()
        require(stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid()
                and info.st_mode & 0o022 == 0,
                f"Packaged helper has insecure ownership or permissions: {name}")
        return path

    def build_swift(self, name, sources):
        require(name in ("release", "handoff"), "Unknown precompiled Swift helper")
        return self.executable(name)

    def signer_tools(self, repo):
        return self.executable("zag-desktop-signer"), self.executable("openssl")

    def installer_tools(self, repo, native):
        signer, openssl = self.signer_tools(repo)
        return (self.executable("zag_desktop"), signer, openssl,
                self.executable("zag-desktop-anisette") if native else None)


class BuildCache:
    def __init__(self, path):
        self.path = path

    def build_swift(self, name, sources, *, parse_as_library=False):
        deployment = os.environ.get("MACOSX_DEPLOYMENT_TARGET", "default").encode()
        flags = ["-parse-as-library"] if parse_as_library else []
        # Keep the existing helper cache keys, but distinguish the explicitly
        # requested compilation mode for a standalone @main test executable.
        mode = b"\0-parse-as-library" if parse_as_library else b""
        tag = hashlib.sha256(b"".join(path.read_bytes() for path in sources) + b"\0" + deployment + mode).hexdigest()
        folder = self.path / tag
        binary = folder / name
        if not binary.is_file():
            folder.mkdir(mode=0o700, exist_ok=True)
            pending = folder / (name + ".pending")
            target = [] if deployment == b"default" else ["-target", os.uname().machine + "-apple-macosx" + deployment.decode()]
            subprocess.run(["swiftc", *target, *flags, "-module-cache-path", folder / "module-cache", *sources, "-o", pending],
                           check=True, timeout=120)
            pending.replace(binary)
        return binary

    def signer_tools(self, repo):
        cache = self.path
        configured = os.environ.get("ZAG_OPENSSL_PREFIX")
        executable = str(Path(configured) / "bin/openssl") if configured else shutil.which("openssl")
        require(executable and Path(executable).is_file() and command([executable, "version"]).startswith(b"OpenSSL 3"),
                "Set ZAG_OPENSSL_PREFIX or put OpenSSL 3 on PATH before starting")
        prefix = Path(configured).resolve(strict=True) if configured else Path(executable).resolve(strict=True).parent.parent
        crypto = prefix / "lib/libcrypto.a"
        require(crypto.is_file(), "The selected OpenSSL 3 prefix lacks static libcrypto")
        openssl = str(prefix / "bin/openssl")
        crypto_digest = hashlib.sha256(crypto.read_bytes()).digest()
        signer_sources = [repo / "tools/zag-loader" / name for name in ("DesktopSigner.swift", "build-signer.sh")]
        signer_sources.append(repo / "scripts/zag-build-zsign-macos.sh")
        revision = command(["git", "-C", repo / "Zsign", "rev-parse", "HEAD"]).strip()
        deployment = os.environ.get("MACOSX_DEPLOYMENT_TARGET", "default").encode()
        helper_tag = hashlib.sha256(b"".join(path.read_bytes() for path in signer_sources)
                                    + revision + b"\0" + deployment + b"\0"
                                    + os.uname().machine.encode() + b"\0"
                                    + crypto_digest + command([openssl, "version"])).hexdigest()
        signer_dir = cache / helper_tag
        signer = signer_dir / "zag-desktop-signer"
        if not signer.is_file():
            signer_dir.mkdir(mode=0o700, exist_ok=True)
            subprocess.run(["bash", repo / "tools/zag-loader/build-signer.sh", signer_dir],
                           env={**os.environ, "ZAG_OPENSSL_PREFIX": str(prefix)},
                           check=True, timeout=300)
        return signer, openssl

    def installer_tools(self, repo, native):
        cache = self.path
        print("Building the desktop helpers if needed.", flush=True)
        auth = repo / "AppleAuthCore/zag-isideload/Cargo.toml"
        deployment = os.environ.get("MACOSX_DEPLOYMENT_TARGET", "default")
        require(deployment == "default" or re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", deployment), "Invalid deployment target")
        cargo_target = cache / ("cargo-" + deployment)
        subprocess.run(["cargo", "build", "--locked", "--manifest-path", auth, "--features",
                        "live-network", "--example", "zag_desktop", "--target-dir", cargo_target],
                       check=True, timeout=600)
        signer, openssl = self.signer_tools(repo)
        anisette = None
        if native:
            anisette_sources = [repo / "tools/zag-loader" / name
                                for name in ("DesktopAnisette.swift", "DesktopNetwork.swift", "build-anisette.sh")]
            anisette_dir = repo / "AppleAuthCore/apple-auth"
            anisette_sources += [anisette_dir / "build-apple-auth.sh", *sorted((anisette_dir / "patches").glob("*.patch"))]
            tag = hashlib.sha256(b"".join(path.read_bytes() for path in anisette_sources) + b"\0" + deployment.encode()).hexdigest()
            build_dir = cache / tag
            anisette = build_dir / "zag-desktop-anisette"
            if not anisette.is_file():
                build_dir.mkdir(mode=0o700, exist_ok=True)
                subprocess.run(["bash", repo / "tools/zag-loader/build-anisette.sh", build_dir],
                               check=True, timeout=600)
        return cargo_target / "debug/examples/zag_desktop", signer, openssl, anisette


def automatic_provisioning_consent(approve):
    """Only the validated native GUI USB install intent can authorize routine provisioning.

    The entry point sets this flag after the bundled helper and target checks.
    Terminal, generic IPA, tvOS, account management and legacy GUI paths do not.
    """
    from ui_protocol import Channel
    channel = getattr(approve, "__self__", None)
    return isinstance(channel, Channel) and getattr(channel, "automatic_setup_consent", False) is True


# Keep Terminal confirmation phrases while using explicit GUI button contracts.
def confirm_action(approve, message, expected, action):
    from ui_protocol import Channel
    channel = getattr(approve, "__self__", None)
    if isinstance(channel, Channel):
        return channel.confirm(message, expected, action)
    return approve(f"{message} Type {expected}: ")
