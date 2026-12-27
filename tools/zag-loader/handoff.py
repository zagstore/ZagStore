"""Explicit USB handoff of the existing desktop signing identity."""

import base64
import hashlib
import hmac
import json
import os
import math
import plistlib
from pathlib import Path
import re
import secrets
import sys
import time
import uuid
import subprocess

import desktop

MAX_SIZE = 16 * 1024
REQUEST = "Documents/ZagIdentityHandoffRequest.json"
RESPONSE = "Documents/ZagIdentityHandoffResponse.json"
BOOTSTRAP = "Library/Caches/ZagSetupBootstrap.json"
SETUP_REQUEST = "Library/Caches/ZagSetupRequest.json"
SETUP_RESPONSE = "Library/Caches/ZagSetupResponse.json"
ACKNOWLEDGEMENT = "Library/Caches/ZagSetupAcknowledgement.json"
MAX_WIRE_SIZE = 24 * 1024
ACCOUNT_V2_PAYLOAD = 48 * 1024
ACCOUNT_V2_RESPONSE = 72 * 1024
ACCOUNT_V2_WIRE = 112 * 1024
PAIRING_REQUEST = "Library/Caches/ZagPairingRequest.json"
PAIRING_RESPONSE = "Library/Caches/ZagPairingResponse.json"
PAIRING_ACK = "Library/Caches/ZagPairingAcknowledgement.json"
PAIRING_WIRE = 98_304
PAIRING_PAYLOAD = 65_536
PAIRING_FAILURE_CAPABILITY = "pairing-failure-v1"
PAIRING_RETAINED_CAPABILITY = "pairing-retained-v1"
MODERN_PAIRING_FORMAT = "remote-pair-record-v1"
PAIRING_WITHOUT_IDENTITY = "pairing-without-identity-v1"
LEGACY_PAIRING_FORMAT = "lockdown-pair-record-v1"
PAIRING_DISPOSITION_CAPABILITY = "pairing-disposition-v1"
# The desktop understands an authenticated, reasoned refusal of the identity.
# Older Zag Store builds ignore the bootstrap field and never send "rejected".
IDENTITY_REJECTION_CAPABILITY = "identity-rejection-v1"
# The receiver may keep its own valid identity for the same Apple ID and team
# (still listed by Apple, private key present on the device) and say so with an
# authenticated "kept" answer instead of refusing the transferred identity.
IDENTITY_KEPT_CAPABILITY = "identity-kept-v1"
IDENTITY_REPLACEMENT_CAPABILITY = "identity-replacement-retry-v1"
# l10n: shown
KEPT_GUIDANCE = ("Zag Store on this device already has its own working signing identity for this Apple ID and team, "
                 "so it kept it and signs apps with it. No certificate was created, replaced or revoked. This copy of "
                 "Zag Store was signed by this computer, so renew it from here, or reinstall it from Zag Store on the device.")
# Receiver refusal reasons. Each maps to a distinct, non-destructive recovery.
# l10n: shown
IDENTITY_REJECTIONS = {
    "existing-identity-active": (
        "Zag Store on this device already uses a different signing certificate that Apple still lists as active. "
        "If you still have the computer that created it, export that certificate there as PKCS#12 and import it "
        "here with Import Certificate. Otherwise, open Manage Certificates, revoke the older certificate "
        "(apps signed with it stop working until reinstalled), then retry Signing Setup and confirm the "
        "replacement on the device. A private key cannot be recovered from Apple. No certificate was changed."),
    "existing-identity-inactive": (
        "Zag Store on this device still holds an older signing identity whose certificate Apple no longer lists. "
        "Confirm the replacement on the device, then retry Signing Setup. Nothing was removed."),
    "existing-identity-unverified": (
        "Zag Store on this device holds a different signing certificate, and it could not confirm with Apple whether "
        "that certificate is still active (the certificate list was unavailable, incomplete or for another team). "
        "Nothing was changed. Check the connection on the device and retry Signing Setup."),
    "existing-identity-unmigrated": (
        "Zag Store on this device holds this certificate in an older storage format. "
        "Open Zag Store Settings to complete its signing identity migration, then retry Signing Setup."),
    "pending-request": (
        "Zag Store on this device has an unresolved certificate request for this Apple ID. "
        "Let Zag Store finish or cancel that request, then retry Signing Setup."),
    "pending-install": (
        "Zag Store on this device has an unfinished installation record for this copy. "
        "Open Zag Store until the installation is confirmed, then retry Signing Setup."),
    "different-owner": (
        "This copy of Zag Store is recorded as belonging to a different Apple ID or Personal Team on the device. "
        "Sign in with the Apple ID that installed it."),
}


# l10n: shown
UNCONFIRMED_GUIDANCE = ("Signing identity delivered over USB, but Zag Store has not confirmed that it adopted it. "
                        "Check the Signing Setup screen on the device. Retrying is safe and sends the same certificate.")


class SetupTimeout(ValueError):
    """The device did not answer within the phase deadline."""


def host_platform():
    """The sending computer's platform for Zag Store's wording."""
    if os.name == "nt":
        return "windows"
    return "macos" if sys.platform == "darwin" else "other"


def parse_kept(payload, request_bytes):
    """The receiver kept its own identity. Bound to the exact request."""
    try:
        data = strict_pairing_json(payload)
        desktop.require(isinstance(data, dict) and set(data) == {"stored", "request"}, "Invalid identity answer")
        bound, stored = data["request"], data["stored"]
        desktop.require(isinstance(bound, str) and re.fullmatch(r"[0-9a-f]{64}", bound)
                        and hmac.compare_digest(bound, hashlib.sha256(request_bytes).hexdigest()), "Invalid identity answer")
        desktop.require(isinstance(stored, str) and re.fullmatch(r"[0-9a-f]{64}", stored), "Invalid identity answer")
        return stored
    except (ValueError, TypeError, KeyError, RecursionError):
        raise ValueError("Invalid identity answer") from None


def parse_rejection(payload, request_bytes):
    """Strictly decode the receiver's refusal. Contains no secret material.

    The refusal names the SHA-256 of the exact request it answers, so an
    authenticated refusal cannot be replayed against a later request of the
    same transaction."""
    try:
        data = strict_pairing_json(payload)
        desktop.require(isinstance(data, dict) and set(data) <= {"code", "stored", "storedActive", "request"}
                        and data.get("code") in IDENTITY_REJECTIONS, "Invalid identity rejection")
        bound = data.get("request")
        desktop.require(isinstance(bound, str) and re.fullmatch(r"[0-9a-f]{64}", bound) and
                        hmac.compare_digest(bound, hashlib.sha256(request_bytes).hexdigest()),
                        "Invalid identity rejection")
        stored = data.get("stored")
        desktop.require(stored is None or (isinstance(stored, str) and re.fullmatch(r"[0-9a-f]{64}", stored)),
                        "Invalid identity rejection")
        active = data.get("storedActive")
        desktop.require(active is None or type(active) is bool, "Invalid identity rejection")
        return data["code"], stored, active
    except (ValueError, TypeError, KeyError, RecursionError):
        raise ValueError("Invalid identity rejection") from None


def validate_replacement_request(raw, previous, udid, bundle, team, item, certificate, expires):
    """One fresh challenge for the same installed signer; never a replay."""
    try:
        current = strict_pairing_json(raw)
        old = strict_pairing_json(previous)
        scope, leaf = validate_request(raw, udid, bundle, team)
        new_nonce = uuid.UUID(current["nonce"])
        old_nonce = uuid.UUID(old["nonce"])
        new_recipient = base64.b64decode(current["recipient"], validate=True)
        old_recipient = base64.b64decode(old["recipient"], validate=True)
        desktop.require(type(current["protocolVersion"]) is int and new_nonce.version == 4
                        and new_nonce != old_nonce and len(new_recipient) == 32
                        and len(old_recipient) == 32 and new_recipient != old_recipient
                        and scope == item and leaf == certificate
                        and type(current["expires"]) in (int, float)
                        and current["expires"] <= expires + 1,
                        "Invalid replacement challenge")
    except (ValueError, TypeError, KeyError, AttributeError, OverflowError, RecursionError):
        raise ValueError("Invalid replacement challenge") from None


def strict_pairing_json(raw):
    def unique_object(pairs):
        result = dict(pairs)
        if len(result) != len(pairs):
            raise ValueError("Duplicate pairing field")
        return result

    return json.loads(raw, object_pairs_hook=unique_object)


def is_pairing_digest(value):
    return isinstance(value, str) and re.fullmatch(r"[0-9a-f]{64}", value) is not None


def pairing_setup_outcome(raw):
    """Read the extension after the request-less v1 acknowledgement authenticates."""
    try:
        ack = strict_pairing_json(raw)
        keys = {"protocolVersion", "status", "installationVerified", "setupOutcome"}
        if "transaction" in ack:
            keys.add("transaction")
        outcome = ack["setupOutcome"]
        if outcome == "retained":
            keys.add("retained")
            retained = ack["retained"]
            if (not isinstance(retained, dict) or retained.keys() != {"hostIDDigest", "verified"}
                    or not is_pairing_digest(retained["hostIDDigest"]) or retained["verified"] is not True):
                return "declined"
        if (ack.keys() == keys and type(ack["protocolVersion"]) is int and ack["protocolVersion"] == 1
                and ack.get("transaction") is None and ack["status"] == "declined"
                and ack["installationVerified"] is False and outcome in ("retained", "declined", "failed")):
            return outcome
    except (ValueError, TypeError, KeyError, AttributeError, RecursionError):
        pass
    return "declined"


def pairing_disposition_valid(raw, request_raw, delivered_digest, *, expires, deadline):
    """Validate evidence from an authenticated acknowledgement and the original request bytes.

    The exchange must have authenticated both payloads and confirmed delivery on
    the original USB target. Valid evidence alone cannot authorize native cleanup.
    """
    if not is_pairing_digest(delivered_digest) or request_raw is None:
        return False
    try:
        request = strict_pairing_json(request_raw)
        ack = strict_pairing_json(raw)
        accepts = request["accepts"]
        transaction = request["transaction"]
        if (not isinstance(accepts, list) or not all(isinstance(item, str) for item in accepts)
                or PAIRING_DISPOSITION_CAPABILITY not in accepts or not isinstance(transaction, str)
                or type(request["expires"]) not in (int, float) or not math.isfinite(request["expires"])
                or not time.time() < request["expires"] <= expires + 1
                or not time.time() < expires or not time.monotonic() < deadline):
            return False

        if (ack.keys() - {"protocolVersion", "transaction", "status", "reason", "hostIDDigest",
                          "installationVerified", "disposition"}
                or type(ack["protocolVersion"]) is not int or ack["protocolVersion"] != 1
                or ack["transaction"] != transaction or type(ack["installationVerified"]) is not bool
                or ack.get("hostIDDigest") not in (None, delivered_digest)):
            return False
        status, reason = ack["status"], ack.get("reason")
        if not (status == "kept" and reason is None
                or status == "rejected" and reason in ("library-rejected", "storage", "busy")):
            return False

        evidence = ack["disposition"]
        if (evidence.keys() != {"version", "requestSHA256", "candidate", "active", "staged", "rollbackPending"}
                or type(evidence["version"]) is not int or evidence["version"] != 1
                or evidence["requestSHA256"] != hashlib.sha256(request_raw).hexdigest()
                or evidence["staged"] is not False or evidence["rollbackPending"] is not False):
            return False
        if evidence["candidate"] != {"hostIDDigest": delivered_digest, "state": "discarded"}:
            return False
        active = evidence["active"]
        if active.keys() != {"hostIDDigest", "verifiedSession"} or type(active["verifiedSession"]) is not bool:
            return False

        active_digest, verified = active["hostIDDigest"], active["verifiedSession"]
        if "current" not in request:
            return active_digest is None and not verified
        current = request["current"]
        return (current.keys() == {"hostIDDigest", "verified"} and is_pairing_digest(current["hostIDDigest"])
                and delivered_digest != active_digest and current["hostIDDigest"] == active_digest
                and type(current["verified"]) is bool and (not current["verified"] or verified))
    except (ValueError, TypeError, KeyError, AttributeError, RecursionError, OverflowError):
        return False



def pairing_failure_wire(secret, bootstrap, request, raw):
    """Negotiated terminal error, authenticated and bound to the exact request.

    No raw native exception, pairing record, key, device identifier or path
    crosses the boundary. Older receivers never see this envelope.
    """
    desktop.require(PAIRING_FAILURE_CAPABILITY in request["accepts"],
                    "Receiver does not support pairing failures")
    payload = json.dumps({"protocolVersion": 1, "transaction": request["transaction"],
                          "requestSHA256": hashlib.sha256(raw).hexdigest(),
                          "reason": "preparation-failed"}, separators=(",", ":")).encode()
    return wrap(secret, bootstrap, "pairing-failure", payload)


def private_write(path, content, *, limit=MAX_WIRE_SIZE):
    """Create an exclusive mode-0600 message file before invoking native AFC.

    The automatic bootstrap contains a 32-byte transaction secret. It must
    never be staged with default 0644 file permissions.
    """
    if not isinstance(content, bytes) or not 0 < len(content) <= limit:
        raise ValueError("Invalid private setup message size")
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600)
    try:
        with os.fdopen(fd, "wb") as destination:
            destination.write(content)
            destination.flush()
            os.fsync(destination.fileno())
    except BaseException:
        path.unlink(missing_ok=True)
        raise



def read_request(path, code, udid, bundle, team):
    with path.open("rb") as stream:
        raw = stream.read(MAX_SIZE + 1)
    desktop.require(0 < len(raw) <= MAX_SIZE, "Invalid iPhone handoff request size")
    expected_code = hashlib.sha256(raw).hexdigest()[:24]
    desktop.require(hmac.compare_digest(code, expected_code), "The iPhone verification code does not match this request")
    return validate_request(raw, udid, bundle, team)


def validate_request(raw, udid, bundle, team):
    request = json.loads(raw)
    desktop.require(request["protocolVersion"] == 1 and request["udid"].casefold() == udid.casefold()
                    and request["bundle"] == bundle and request["team"] == team,
                    "The handoff request is for a different device, bundle or team")
    desktop.require(re.fullmatch(r"[0-9a-f]{64}", request["keyScope"]), "Invalid desktop signing scope")
    desktop.require(0 < request["expires"] - time.time() <= 600, "The iPhone handoff request expired or the clocks differ")
    certificate = base64.b64decode(request["certificate"], validate=True)
    desktop.require(0 < len(certificate) <= 8192, "Invalid signing certificate in the request")
    return request["keyScope"], certificate


def verified_transfer_leaf(device, target, udid, team, account, code, scratch):
    """Read the running app's signer through the existing manual USB transfer.
    No key is transmitted and no installation receipt is written here.
    """
    bundle = "app.zagstore.ios." + team
    desktop.require(device.target_transport == "usb" and device.usb_device() == (target, udid)
                    and account and re.fullmatch(r"[0-9a-f]{24}", code),
                    "Invalid signing recovery request")
    path = scratch / ("recovery-" + secrets.token_hex(12))
    try:
        device.copy_from_app(target, bundle, REQUEST, path)
        scope, leaf = read_request(path, code, udid, bundle, team)
        data = strict_pairing_json(path.read_bytes())
        desktop.require(type(data["protocolVersion"]) is int and len(base64.b64decode(data["recipient"], validate=True)) == 32
                        and uuid.UUID(data["nonce"]).version == 4
                        and scope == desktop.scope("signing-key", account, team),
                        "Invalid signing recovery request")
        return hashlib.sha256(leaf).hexdigest()
    except (ValueError, KeyError, TypeError, AttributeError, OSError, OverflowError, RecursionError):
        raise ValueError("Invalid signing recovery request") from None
    finally:
        path.unlink(missing_ok=True)


def installed_signer_receipt(store, device, target, udid, team, account, scratch, ask_code=None):
    """Use the saved receipt, or obtain a fresh, exact wired-device proof.

    A legacy access refusal is not a missing credential. Only this narrowly
    scoped original signer check accepts it as a reason to offer recovery.
    The verified proof is in memory; the caller persists a receipt only after
    the signed installation is independently verified.
    """
    item = desktop.scope("installed-leaf", udid.casefold(), team)
    try:
        receipt = store.read(item)
    except desktop.LegacyCredentialInaccessible:
        if ask_code is None:
            raise
        receipt = None
    if receipt is not None:
        desktop.require(re.fullmatch(rb"[0-9a-f]{64}", receipt),
                        "Installed signing receipt is unreadable")
        return receipt.decode("ascii"), None
    desktop.require(ask_code is not None, "Original signing receipt unavailable. In-place recovery is blocked.")
    desktop.require(device.target_transport == "usb" and device.usb_device() == (target, udid),
                    "Invalid signing recovery request")
    code = ask_code().strip().lower()
    return verified_transfer_leaf(device, target, udid, team, account, code, scratch), code


def local_installed_signer_receipt(store, udid, team, account, installed, *, quiet_read=None, confirm_read=None):
    """Recover the existing Mac's historical installation evidence, not a
    new transfer. Only exact device/team/owner/version/build receipts qualify.
    This evidence locks certificate selection; it is not current code
    identity or authorization to install a profile. The actual key and
    active Apple certificate must still match, and normal install checks run.
    No receipt is written here; final install readback persists it."""
    bundle = "app.zagstore.ios." + team
    desktop.require(isinstance(installed, dict) and installed.get("bundleIdentifier") == bundle
                    and isinstance(account, str) and bool(account)
                    and all(isinstance(installed.get(k), str) and installed[k]
                            for k in ("version", "bundleVersion")),
                    "Invalid signing recovery request")
    primary = desktop.scope("installed-leaf", udid.casefold(), team)
    renewal = desktop.renewal_receipt_scope(udid, bundle)
    setup = receipt_scope(udid, team)
    protected = []

    def read(item):
        try:
            return store.read(item)
        except desktop.LegacyCredentialInaccessible:
            protected.append(item)
            return quiet_read(item) if quiet_read is not None else None

    def validate(item, raw):
        if raw is None:
            return None
        if item == primary:
            desktop.require(isinstance(raw, bytes) and re.fullmatch(rb"[0-9a-f]{64}", raw),
                            "Installed signing receipt is unreadable")
            return raw.decode("ascii")
        try:
            desktop.require(isinstance(raw, bytes) and 0 < len(raw) <= 65536,
                            "Installed signing receipt is unreadable")
            row = strict_pairing_json(raw)
            desktop.require(type(row) is dict, "Installed signing receipt is unreadable")
            # A historical record of a different build is not evidence for this copy.
            if row.get("version") != installed["version"] or row.get("build") != installed["bundleVersion"]:
                return None
            if item == renewal:
                desktop.require(type(row.get("schema")) is int and row["schema"] == 1
                                and row.get("device") == udid.casefold() and row.get("bundle") == bundle
                                and row.get("team") == team and row.get("account_id") == account
                                and is_pairing_digest(row.get("signer_sha256")),
                                "Existing application signing receipt does not match the installed application or active account")
                return row["signer_sha256"]
            cert = base64.b64decode(row["certificate"], validate=True)
            desktop.require(0 < len(cert) <= 8192, "Installed signing receipt is unreadable")
            digest = hashlib.sha256(cert).hexdigest()
            desktop.require(row.get("scope") in (desktop.scope("signing-key", account, team),
                            desktop.scope("imported-signing-key", account, team, digest)),
                            "Existing application signing receipt does not match the installed application or active account")
            return digest
        except (ValueError, TypeError, KeyError, UnicodeError, RecursionError) as error:
            if str(error) == "Existing application signing receipt does not match the installed application or active account":
                raise
            raise ValueError("Installed signing receipt is unreadable") from None

    known = validate(primary, read(primary))
    if known is not None:
        return known
    candidates = {leaf for item in (renewal, setup) if (leaf := validate(item, read(item))) is not None}
    desktop.require(len(candidates) <= 1, "Signing receipt changed during recovery")
    if candidates:
        return candidates.pop()
    if protected and confirm_read is not None:
        # Prefer the original exact receipt; at most one interactive read.
        item = protected[0]
        known = validate(item, confirm_read(item))
        if known is not None:
            return known
    raise ValueError("Original signing receipt unavailable. In-place recovery is blocked.")


def exact_destination(device, target, bundle):
    # Native Installation Proxy can omit development apps in broad inventory.
    # Use the exact targeted lookup when the adapter supports it; never infer
    # installation from a receipt or from the presence of the legacy copy.
    lookup = getattr(type(device), "destination_app", None)
    if callable(lookup):
        app = lookup(device, target, bundle)
        return [app] if app is not None else []
    return [app for app in device.apps(target) if app.get("bundleIdentifier") == bundle]


def send(repo, cache, scratch, device, team, approve=input):
    bundle = "app.zagstore.ios." + team
    target, udid = device.usb_device()

    def check_destination():
        desktop.require(device.usb_device() == (target, udid), "The trusted USB device changed")
        apps = exact_destination(device, target, bundle)
        desktop.require(len(apps) == 1, "The selected Personal Team copy is not installed on the USB device")
        return apps[0]

    installed = check_destination()
    code = approve("Prepare the transfer in Zag Store and enter its 24-character verification code: ").strip().lower()
    desktop.require(re.fullmatch(r"[a-f0-9]{24}", code), "Handoff cancelled or verification code is invalid")
    request = scratch / "handoff-request.json"
    device.copy_from_app(target, bundle, REQUEST, request)
    item, certificate = read_request(request, code, udid, bundle, team)
    signer, openssl = cache.signer_tools(repo)
    keychain = desktop.credential_store(signer)
    leaf = hashlib.sha256(certificate).hexdigest().encode("ascii")
    receipt = keychain.read(desktop.scope("installed-leaf", udid.casefold(), team))
    desktop.require(receipt is None or receipt == leaf, "The iPhone certificate differs from the last verified desktop installation")
    desktop.require(approve(f"Transfer the existing signing key privately to {bundle}? Type HANDOFF: ") == "HANDOFF",
                    "Signing identity handoff cancelled")
    desktop.require(check_destination() == installed, "Destination inventory changed")
    read_request(request, code, udid, bundle, team)
    key = keychain.read(item)
    desktop.require(key, "The existing desktop signing key is unavailable or cannot be exported")
    verify_key(openssl, key, certificate)
    ciphertext = encrypt(repo, cache, openssl, request, key)
    del key
    response = scratch / "handoff-response.json"
    private_write(response, ciphertext)
    desktop.require(check_destination() == installed, "Destination inventory changed")
    read_request(request, code, udid, bundle, team)
    device.copy_to_app(target, bundle, response, RESPONSE)
    return {"handoff_delivered": bundle, "next": "Tap Import Desktop Signing Identity in Zag Store"}


def verify_key(openssl, key, certificate):
    public = desktop.command([openssl, "pkey", "-pubout"], key, "Check desktop signing key")
    certificate_public = desktop.command([openssl, "x509", "-inform", "DER", "-pubkey", "-noout"],
                                         certificate, "Check the iPhone signing certificate")
    desktop.require(public == certificate_public, "The desktop private key does not match the iPhone certificate")

def windows_seal(repo, cache, request, payload, *, pairing=False):
    with request.open("rb") as stream:
        raw = stream.read(PAIRING_PAYLOAD + 1)
    desktop.require(0 < len(raw) <= (PAIRING_PAYLOAD if pairing else MAX_SIZE),
                    "Invalid signing handoff request size")
    info = strict_pairing_json(raw)
    recipient = base64.b64decode(info["recipient"], validate=True)
    desktop.require(len(recipient) == 32, "Invalid signing handoff recipient")
    signer, _ = cache.signer_tools(repo)
    sealed = desktop.command(
        [signer, "seal-pairing" if pairing else "seal-handoff", request],
        recipient + payload, "Encrypt private setup payload for the iPhone")
    desktop.require(len(sealed) == 32 + 12 + len(payload) + 16,
                    "Invalid encrypted setup payload")
    return json.dumps({"sender": base64.b64encode(sealed[:32]).decode("ascii"),
                       "box": base64.b64encode(sealed[32:]).decode("ascii")},
                      separators=(",", ":")).encode("ascii")


def encrypt_payload(repo, cache, request, payload, *, account_v2=False):
    desktop.require(isinstance(payload, bytes) and 0 < len(payload) <= (ACCOUNT_V2_PAYLOAD if account_v2 else 4096), "Invalid encrypted setup payload")
    if os.name == "nt":
        return windows_seal(repo, cache, request, payload)
    helper = cache.build_swift("handoff", [
        Path(__file__).with_name("DesktopHandoff.swift"),
        repo / "Feather/Utilities/ZagIdentityHandoffEnvelope.swift",
    ])
    args = [helper, "--account-v2", request] if account_v2 else [helper, request]
    return desktop.command(args, payload, "Encrypt private setup payload for the iPhone")


def encrypt(repo, cache, openssl, request, key):
    # The RSA key travels through local pipes only. Only ciphertext is staged.
    der = desktop.command([openssl, "rsa", "-traditional", "-outform", "DER"], key, "Encode desktop RSA key")
    ciphertext = encrypt_payload(repo, cache, request, der)
    del der
    return ciphertext


def mac(secret, transaction, label, payload):
    domain = f"Zag Store USB setup v1\n{transaction}\n{label}\n".encode()
    return hmac.digest(secret, domain + payload, "sha256")


def wrap(secret, transaction, label, payload):
    return json.dumps({"payload": base64.b64encode(payload).decode(),
                       "tag": base64.b64encode(mac(secret, transaction, label, payload)).decode()}).encode()


def unwrap(secret, transaction, label, wire, *, wire_limit=MAX_WIRE_SIZE, payload_limit=MAX_SIZE):
    desktop.require(0 < len(wire) <= wire_limit, "Setup message exceeds size limit")
    message = json.loads(wire)
    payload = base64.b64decode(message["payload"], validate=True)
    tag = base64.b64decode(message["tag"], validate=True)
    desktop.require(len(payload) <= payload_limit and hmac.compare_digest(tag, mac(secret, transaction, label, payload)),
                    "Setup message authentication failed")
    return payload


def receipt_scope(udid, team):
    return desktop.scope("automatic-setup-v1", udid.casefold(), team)


def account_wire_scope(item, account_id, team, certificate):
    """Distinguish the local vault key slot from the recipient's account scope."""
    desktop.require(isinstance(account_id, str) and 0 < len(account_id) <= 128
                    and all(ord(c) >= 32 and ord(c) != 127 and not 0xD800 <= ord(c) <= 0xDFFF
                            for c in account_id), "Invalid signing account")
    primary = desktop.scope("signing-key", account_id, team)
    imported = desktop.scope("imported-signing-key", account_id, team, hashlib.sha256(certificate).hexdigest())
    desktop.require(item in (primary, imported), "Portable credential does not match this signing account")
    return primary


def save_receipt(store, udid, team, item, certificate, result, *, account_id=None):
    # Local lookup must continue to use the actual vault slot. The encrypted
    # receipt also retains the authenticated account binding for a later resume.
    if account_id is not None:
        account_wire_scope(item, account_id, team, certificate)
    store.write(receipt_scope(udid, team), json.dumps({
        "scope": item, "certificate": base64.b64encode(certificate).decode(),
        "version": result["version"], "build": result["build"],
        **({"accountID": account_id} if account_id is not None else {}),
    }).encode())


def retry(repo, cache, scratch, device, team, *, phase_changed=lambda _: None, automatic_setup=False):
    target, udid = device.usb_device()
    bundle = "app.zagstore.ios." + team
    installed = exact_destination(device, target, bundle)
    desktop.require(len(installed) == 1, "The selected Personal Team copy is not installed on the USB device")
    signer, openssl = cache.signer_tools(repo)
    store = desktop.credential_store(signer)
    saved = store.read(receipt_scope(udid, team))
    desktop.require(saved is not None, "No automatic setup receipt. Use the manual handoff recovery command.")
    receipt = json.loads(saved)
    desktop.require(re.fullmatch(r"[a-f0-9]{64}", receipt["scope"]) and installed[0].get("version") == receipt["version"]
                    and installed[0].get("bundleVersion") == receipt["build"], "The installed app does not match the setup receipt")
    certificate = base64.b64decode(receipt["certificate"], validate=True)
    leaf = store.read(desktop.scope("installed-leaf", udid.casefold(), team))
    desktop.require(leaf == hashlib.sha256(certificate).hexdigest().encode(), "The original signing receipt does not match")
    key = store.read(receipt["scope"])
    desktop.require(key, "The existing desktop signing key is unavailable")
    verify_key(openssl, key, certificate)
    return automatic(repo, cache, scratch, device, target, udid, team, receipt["scope"], certificate, key, openssl, installed[0],
                     account_id=receipt.get("accountID"), phase_changed=phase_changed, automatic_setup=automatic_setup)


def pairing_request(raw, bootstrap, udid, bundle, expires, *, modern=False):
    try:
        request = strict_pairing_json(raw)
        recipient = base64.b64decode(request["recipient"], validate=True)
        expiry = request["expires"]
        transaction = request["transaction"]
        valid_transaction = isinstance(transaction, str) and str(uuid.UUID(transaction)).lower() == transaction.lower()
        accepts = request["accepts"]
        desktop.require(type(request["protocolVersion"]) is int and request["protocolVersion"] == 1
                        and request["bootstrap"] == bootstrap and request["udid"].casefold() == udid.casefold()
                        and request["bundle"] == bundle and request["transport"] == ("rppairing" if modern else "lockdown")
                        and isinstance(accepts, list) and (MODERN_PAIRING_FORMAT if modern else LEGACY_PAIRING_FORMAT) in accepts
                        and (not modern or request.get("current") is None)
                        and type(expiry) in (int, float) and math.isfinite(expiry)
                        and 0 < expiry - time.time() <= 600 and expiry <= expires + 1
                        and len(recipient) == 32 and valid_transaction,
                        "Invalid pairing request")
        return request
    except (ValueError, TypeError, KeyError, AttributeError, OverflowError, RecursionError):
        raise ValueError("Invalid authenticated pairing request") from None


def pairing_ack(raw, transaction, expected_digest):
    try:
        ack = json.loads(raw)
        status = ack["status"]
        reason = ack.get("reason")
        digest = ack.get("hostIDDigest")
        desktop.require(type(ack["protocolVersion"]) is int and ack["protocolVersion"] == 1
                        and type(ack["installationVerified"]) is bool
                        and status in ("activated", "staged", "unchanged", "kept", "declined", "rejected", "unsupported")
                        and (ack["transaction"] == transaction if transaction is not None
                             else ack.get("transaction") is None and status in ("declined", "unsupported"))
                        and (digest is None or isinstance(digest, str) and re.fullmatch(r"[a-fA-F0-9]{64}", digest))
                        and (reason is None or status == "rejected" and reason in (
                            "device-mismatch", "invalid-record", "format", "library-rejected",
                            "device-rejected-pairing", "storage", "busy", "expired")),
                        "Invalid pairing acknowledgement")
        if status in ("activated", "staged", "unchanged"):
            desktop.require(expected_digest is not None and isinstance(digest, str)
                            and hmac.compare_digest(digest.lower(), expected_digest),
                            "Pairing acknowledgement host mismatch")
        return {"pairing_transfer": status,
                "installation_verified": status in ("activated", "unchanged") and ack["installationVerified"]}
    except (ValueError, TypeError, KeyError, AttributeError, RecursionError):
        raise ValueError("Invalid authenticated pairing acknowledgement") from None


def dedicated_record_host_digest(record, udid):
    """Validate the complete native record shape before any encrypted delivery."""
    try:
        desktop.require(isinstance(record, bytes) and 0 < len(record) <= 32768,
                        "Invalid dedicated pairing record size")
        parsed = plistlib.loads(record)
        desktop.require(isinstance(parsed, dict)
                        and all(isinstance(parsed.get(k), bytes) and parsed[k]
                                for k in ("HostCertificate", "HostPrivateKey",
                                          "RootCertificate", "RootPrivateKey", "DeviceCertificate"))
                        and all(isinstance(parsed.get(k), str) and parsed[k].strip()
                                for k in ("HostID", "SystemBUID", "WiFiMACAddress", "UDID"))
                        and parsed["UDID"].casefold() == udid.casefold()
                        and ("EscrowBag" not in parsed or isinstance(parsed["EscrowBag"], bytes)),
                        "Invalid or mismatched dedicated pairing record")
        return hashlib.sha256(parsed["HostID"].encode()).hexdigest()
    except (ValueError, TypeError, KeyError, AttributeError, plistlib.InvalidFileException, OverflowError):
        raise ValueError("Invalid or mismatched dedicated pairing record") from None


def modern_record_host_digest(record):
    """Structural check only. The native helper proves device binding and live USB verification."""
    try:
        desktop.require(isinstance(record, bytes) and 0 < len(record) <= 32768,
                        "Invalid modern pairing size")
        parsed = plistlib.loads(record)
        desktop.require(isinstance(parsed, dict)
                        and set(parsed) == {"identifier", "public_key", "private_key", "alt_irk"}
                        and isinstance(parsed["identifier"], str)
                        and str(uuid.UUID(parsed["identifier"])).lower() == parsed["identifier"].lower()
                        and all(isinstance(parsed[k], bytes) and len(parsed[k]) == n
                                for k, n in (("public_key", 32), ("private_key", 32), ("alt_irk", 16))),
                        "Invalid modern pairing record")
        return hashlib.sha256(parsed["identifier"].encode()).hexdigest()
    except (ValueError, TypeError, KeyError, AttributeError, plistlib.InvalidFileException, OverflowError):
        raise ValueError("Invalid modern pairing record") from None


def pairing_exchange(repo, cache, scratch, device, target, udid, bundle, secret,
                     bootstrap, expires, deadline, check_target, notify, phase_changed=lambda _: None,
                     *, modern=False):
    """One dedicated host per authenticated request; never export Mac trust."""
    inbound = scratch / "pairing-inbound"
    request_file = scratch / "pairing-request.json"
    response_file = scratch / "pairing-response.json"
    record_file = scratch / ("dedicated-rp.plist" if modern else "dedicated.mobiledevicepairing")
    request_raw = None
    request = None
    expected_digest = None
    delivered = False
    staged = None

    def read(remote, label):
        inbound.unlink(missing_ok=True)
        try:
            device.copy_from_app(target, bundle, remote, inbound)
            with inbound.open("rb") as stream:
                wire = stream.read(PAIRING_WIRE + 1)
            return unwrap(secret, bootstrap, label, wire,
                          wire_limit=PAIRING_WIRE, payload_limit=PAIRING_PAYLOAD)
        except (OSError, ValueError, TypeError, KeyError, RecursionError, subprocess.SubprocessError):
            return None
        finally:
            inbound.unlink(missing_ok=True)

    try:
        phase_changed("awaiting_pairing")
        # Zag Store's button says "This Mac" on every computer; name it plainly on Windows.
        button = "Use Pairing from This Mac" + (" (this PC)" if os.name == "nt" else "")
        notify(f"Connect LocalDevVPN and choose {button} in Signing Setup." if modern
               else f"On iOS 16, choose {button} in Signing Setup or Not Now.")
        while time.monotonic() < deadline:
            ack_raw = read(PAIRING_ACK, "pairing-ack")
            if ack_raw is not None:
                try:
                    outcome = pairing_ack(ack_raw, request["transaction"] if request else None, expected_digest)
                    if request is not None and not delivered:
                        outcome = None
                    check_target()
                except (ValueError, OSError, subprocess.SubprocessError):
                    outcome = None
                if outcome is not None and time.monotonic() < deadline and time.time() < expires:
                    if request is None and outcome["pairing_transfer"] == "declined":
                        outcome = {"pairing_transfer": pairing_setup_outcome(ack_raw), "installation_verified": False}
                    status = outcome["pairing_transfer"]
                    if status == "staged":
                        if staged is None:
                            phase_changed("pairing_staged")
                            notify("Pairing staged. Turn on LocalDevVPN to complete live validation.")
                        staged = outcome
                        delivered = True
                    else:
                        if status in ("kept", "rejected") and delivered:
                            valid_disposition = staged is None and pairing_disposition_valid(
                                ack_raw, request_raw, expected_digest, expires=expires, deadline=deadline)
                            if valid_disposition:
                                notify("Candidate discard confirmed. Dedicated host trust remains on the device.")
                            else:
                                notify("Dedicated host trust may remain on the device.")
                        notify({"activated": "Dedicated pairing activated.",
                                "unchanged": "Existing matching pairing retained.",
                                "kept": "Existing pairing retained.",
                                "declined": "Pairing setup skipped.",
                                "retained": "Existing pairing retained.",
                                "failed": "Pairing setup unsuccessful.",
                                "unsupported": "Pairing is managed on the device.",
                                "rejected": "Pairing rejected. Manual import remains available."}[status])
                        return outcome
            if request is None:
                raw = read(PAIRING_REQUEST, "pairing-request")
                if raw is not None:
                    request = pairing_request(raw, bootstrap, udid, bundle, expires, modern=modern)
                    request_raw = raw
                    check_target()
                    desktop.require(time.monotonic() < deadline and time.time() < request["expires"],
                                    "Pairing request expired before dedicated trust")
                    phase_changed("preparing_pairing")
                    notify("Preparing a separate Zag Store pairing. Approve Trust on the device if requested.")
                    try:
                        if modern:
                            device.prepare_modern_zag_pairing(target, record_file)
                        else:
                            device.prepare_zag_pairing(target, record_file)
                    except (ValueError, OSError, subprocess.SubprocessError):
                        if PAIRING_FAILURE_CAPABILITY not in request["accepts"]:
                            raise
                        # No pairing response has been sent. Deliver a small,
                        # authenticated failure using the existing whitelisted
                        # response path. Retry identical bytes only.
                        private_write(response_file,
                                      pairing_failure_wire(secret, bootstrap, request, request_raw),
                                      limit=PAIRING_WIRE)
                        while time.monotonic() < deadline and time.time() < request["expires"]:
                            try:
                                check_target()
                                device.copy_to_app(target, bundle, response_file, PAIRING_RESPONSE)
                                notify("Dedicated pairing could not be prepared. The device can continue with manual pairing.")
                                break
                            except (ValueError, OSError, subprocess.SubprocessError):
                                time.sleep(2)
                        return {"pairing_transfer": "unconfirmed", "installation_verified": False}
                    check_target()
                    desktop.require(time.monotonic() < deadline and time.time() < request["expires"],
                                    "Pairing request expired during trust confirmation")
                    record = record_file.read_bytes()
                    try:
                        expected_digest = modern_record_host_digest(record) if modern else dedicated_record_host_digest(record, udid)
                        clear = json.dumps({"protocolVersion": 1, "format": MODERN_PAIRING_FORMAT if modern else LEGACY_PAIRING_FORMAT,
                            "udid": udid, "record": base64.b64encode(record).decode()}, separators=(",", ":")).encode()
                        private_write(request_file, request_raw, limit=PAIRING_PAYLOAD)
                        if os.name == "nt":
                            sealed = windows_seal(repo, cache, request_file, clear, pairing=True)
                        else:
                            helper = cache.build_swift("handoff", [
                                Path(__file__).with_name("DesktopHandoff.swift"),
                                repo / "Feather/Utilities/ZagIdentityHandoffEnvelope.swift"])
                            sealed = desktop.command([helper, "--pairing-v1", request_file], clear, "Encrypt dedicated pairing")
                        desktop.require(0 < len(sealed) <= PAIRING_PAYLOAD, "Invalid encrypted pairing response")
                        private_write(response_file, wrap(secret, bootstrap, "pairing-response", sealed),
                                      limit=PAIRING_WIRE)
                    finally:
                        record_file.unlink(missing_ok=True)
                        record = clear = None
            if request is not None and not delivered:
                if time.time() >= request["expires"] or time.monotonic() >= deadline:
                    break
                try:
                    check_target()
                    device.copy_to_app(target, bundle, response_file, PAIRING_RESPONSE)
                    delivered = True
                    phase_changed("awaiting_pairing_validation")
                    notify("Encrypted dedicated pairing delivered. Awaiting live validation.")
                except (ValueError, OSError, subprocess.SubprocessError):
                    pass  # retry the same wire, never create a second host
            if time.monotonic() < deadline:
                time.sleep(2)
        return staged or {"pairing_transfer": "unconfirmed", "installation_verified": False}
    finally:
        for path in (inbound, request_file, response_file, record_file):
            path.unlink(missing_ok=True)


def automatic(repo, cache, scratch, device, target, udid, team, item, certificate, key, openssl,
              installed, notify=print, *, account_credential=None, account_id=None,
              phase_changed=lambda _: None, automatic_setup=False):
    """Shared desktop rendezvous. The device adapter supplies paired USB I/O."""
    bundle = "app.zagstore.ios." + team

    def check_target():
        desktop.require(device.usb_device() == (target, udid), "Reconnect the original trusted device")
        matches = exact_destination(device, target, bundle)
        desktop.require(matches == [installed], "The installed Personal Team copy changed")

    # Deliberately opt-in until the full native engine and real iOS 16 device
    # acceptance tests pass. Legacy clients and non-USB targets are unaffected.
    info = getattr(device, "device_info", None)
    # Platform is a separate dimension from transport. tvOS and future
    # platform adapters must not inherit the iOS 16 LocalDevVPN protocol.
    legacy_mobile = (isinstance(info, dict)
                     and isinstance(info.get("ProductType"), str)
                     and info["ProductType"].startswith(("iPhone", "iPad"))
                     and isinstance(info.get("ProductVersion"), str)
                     and re.fullmatch(r"16\.(?:[4-9]|[1-9][0-9]+)(?:\.[0-9]+)?", info["ProductVersion"]))
    modern_mobile = (isinstance(info, dict)
                     and isinstance(info.get("ProductType"), str)
                     and info["ProductType"].startswith(("iPhone", "iPad"))
                     and isinstance(info.get("ProductVersion"), str)
                     and re.fullmatch(r"(?:17\.(?:[4-9]|[1-9][0-9]+)|(?:1[89]|2[0-6])\.[0-9]+)(?:\.[0-9]+)?", info["ProductVersion"])
                     and callable(getattr(device, "modern_pairing_available", None))
                     and device.modern_pairing_available())
    pairing_enabled = ((os.name == "nt" or os.environ.get("ZAG_PAIRING_HANDOFF_DEV") == "1")
                       and bool(legacy_mobile or modern_mobile)
                       and getattr(device, "target_transport", None) == "usb"
                       and getattr(device, "native_install_dev", False) is True
                       and callable(getattr(device, "prepare_modern_zag_pairing" if modern_mobile else "prepare_zag_pairing", None)))

    def finish(result):
        if pairing_enabled:
            try:
                result.update(pairing_exchange(repo, cache, scratch, device, target, udid, bundle,
                                               secret, transaction, expires, deadline, check_target, notify, phase_changed, **({"modern": True} if modern_mobile else {})))
            except (ValueError, OSError, subprocess.SubprocessError):
                notify("Dedicated pairing not confirmed. Retry Signing Setup or use manual pairing.")
                result.update(pairing_transfer="unconfirmed", installation_verified=False)
        return result

    def continue_pairing(payload):
        desktop.require(pairing_enabled and payload == b"",
                        "Pairing-only continuation was not negotiated or was malformed")
        check_target()
        notify("Signing identity not changed. Continuing with the separately authorised pairing step.")
        return finish({"signing_setup": "incomplete"})

    continuation_labels = ("pairing-only",) if pairing_enabled else ()
    replacement_enabled = automatic_setup and getattr(device, "target_transport", None) == "usb"

    def poll(paths):
        local = scratch / "setup-inbound"
        # Bound each interactive phase rather than leaving an unusable app
        # silently polling for the entire bootstrap lifetime.
        phase_deadline = min(deadline, time.monotonic() + 90)
        next_progress = time.monotonic() + 30
        while time.monotonic() < phase_deadline:
            for remote, labels in paths:
                if time.monotonic() >= phase_deadline:
                    break
                local.unlink(missing_ok=True)
                try:
                    device.copy_from_app(target, bundle, remote, local)
                    with local.open("rb") as stream:
                        wire = stream.read(MAX_WIRE_SIZE + 1)
                except (OSError, ValueError, subprocess.SubprocessError):
                    continue
                for label in labels:
                    try:
                        payload = unwrap(secret, transaction, label, wire)
                    except (ValueError, KeyError, TypeError):
                        continue
                    if label == "cancelled":
                        raise ValueError("Signing Setup was cancelled on the iPhone.")
                    return label, payload
            # Stale and incomplete messages permit no key transfer.
            if time.monotonic() >= next_progress:
                notify("Still awaiting iPhone Signing Setup. Open the Personal Team copy and follow its instructions.")
                next_progress = time.monotonic() + 30
            if time.monotonic() < phase_deadline:
                time.sleep(2)
        raise SetupTimeout("Zag Store did not respond to Signing Setup. Open the installed app on the original device and retry when it is usable. No reinstall is required.")

    # The recipient compares the account/team scope derived from the token.
    # Never expose a certificate-specific storage slot as that protocol field.
    wire_item = account_wire_scope(item, account_id, team, certificate) if account_id is not None else item
    account_v2 = False
    legacy_account_credential = None
    if account_credential is not None:
        desktop.require(isinstance(account_credential, bytes) and 0 < len(account_credential) <= ACCOUNT_V2_PAYLOAD,
                        "Invalid portable developer credential")
        try:
            account_payload = strict_pairing_json(account_credential)
            desktop.require(isinstance(account_payload, dict) and set(account_payload) in
                            ({"token", "email"}, {"token", "email", "identity"}),
                            "Invalid portable developer credential fields")
            credential = account_payload["token"]
            legacy_account_credential = (json.dumps(
                {"token": credential, "email": account_payload["email"]}, separators=(",", ":")).encode()
                if "identity" in account_payload else account_credential)
            desktop.require(len(legacy_account_credential) <= 4096, "Invalid portable developer credential size")
            if "identity" in account_payload:
                raw_identity = base64.b64decode(account_payload["identity"], validate=True)
                desktop.require(desktop.portable_authentication_identity(raw_identity) == account_payload["identity"],
                                "Invalid portable authentication identity")
                account_v2 = True
            desktop.require((account_id is None or credential["accountID"] == account_id)
                            and type(credential["expiresAtMs"]) is int
                            and credential["expiresAtMs"] > int(time.time() * 1000),
                            "Portable credential does not match this signing account")
            wire_item = account_wire_scope(item, credential["accountID"], team, certificate)
        except (KeyError, TypeError, ValueError):
            raise ValueError("Invalid or expired portable developer credential") from None
        finally:
            credential = account_payload = raw_identity = None
    try:
        secret = secrets.token_bytes(32)
        transaction = str(uuid.uuid4())
        deadline = time.monotonic() + 600
        expires = time.time() + 600
        bootstrap = scratch / "setup-bootstrap.json"
        phase_changed("delivering")
        try:
            check_target()
            private_write(bootstrap, json.dumps({
                "id": transaction, "expires": expires, "secret": base64.b64encode(secret).decode(),
                "udid": udid, "bundle": bundle, "team": team, "keyScope": wire_item,
                "certificate": base64.b64encode(certificate).decode(),
                "accountTransfer": account_credential is not None,
                "identityCapabilities": [IDENTITY_REJECTION_CAPABILITY, IDENTITY_KEPT_CAPABILITY]
                + (["automatic-setup-consent-v1", IDENTITY_REPLACEMENT_CAPABILITY] if replacement_enabled else []),
                # Presentation only (Mac, PC or neutral wording); never used to
                # authenticate the device or choose a security-sensitive path.
                "hostPlatform": host_platform(),
                **({"accountTransferVersion": 2} if account_v2 else {}),
                "pairingCapabilities": [PAIRING_RETAINED_CAPABILITY] + ([PAIRING_WITHOUT_IDENTITY] if pairing_enabled else []) + ([MODERN_PAIRING_FORMAT] if pairing_enabled and modern_mobile else []),
                **({"pairingTransfer": 1} if pairing_enabled else {}),
            }).encode())
            device.copy_to_app(target, bundle, bootstrap, BOOTSTRAP)
            notify("Verified USB bootstrap delivery to the installed Personal Team app.")
        finally:
            bootstrap.unlink(missing_ok=True)
        try:
            device.launch_app(target, bundle)
        except (ValueError, subprocess.SubprocessError):
            notify("Unlock the device and open the newly installed Zag Store.")
        if automatic_setup:
            notify("Open Zag Store on the device and complete any system prompts or recovery choices.")
        else:
            notify("Complete any prerequisites on the device and authorize Signing Setup there.")
        notify("Local installation pairing may still be required for renewal. Do not change pairing in the AppTesters copy.")
        phase_changed("awaiting_app")
        labels = ("request", "account-request") if account_credential is not None else ("request",)
        if account_v2:
            labels += ("account-request-v2",)
        phase, request_bytes = poll([(SETUP_REQUEST, labels), (ACKNOWLEDGEMENT, ("existing", "cancelled") + continuation_labels)])
        if phase in ("account-request", "account-request-v2"):
            use_v2 = phase == "account-request-v2"
            desktop.require(not use_v2 or account_v2, "Account transfer version not negotiated")
            phase_changed("transferring_account")
            scope, leaf = validate_request(request_bytes, udid, bundle, team)
            desktop.require(scope == wire_item and leaf == certificate, "Account request does not match the installed signing identity")
            check_target()
            account_request = scratch / "account-setup-request.json"
            account_response = scratch / "account-setup-response.json"
            try:
                private_write(account_request, request_bytes)
                if use_v2:
                    ciphertext = encrypt_payload(repo, cache, account_request, account_credential, account_v2=True)
                    desktop.require(0 < len(ciphertext) <= ACCOUNT_V2_RESPONSE, "Invalid encrypted account response size")
                else:
                    ciphertext = encrypt_payload(repo, cache, account_request, legacy_account_credential)
                private_write(account_response, wrap(secret, transaction, "account-response", ciphertext),
                              limit=ACCOUNT_V2_WIRE if use_v2 else MAX_WIRE_SIZE)
                while time.monotonic() < deadline:
                    try:
                        check_target()
                        device.copy_to_app(target, bundle, account_response, SETUP_RESPONSE)
                        break
                    except (OSError, ValueError, subprocess.SubprocessError):
                        time.sleep(2)
                else:
                    raise ValueError("Could not deliver the encrypted Apple ID session")
                notify("Encrypted Apple ID session and matching authentication profile delivered. Zag Store will validate them with Apple."
                       if use_v2 else "Encrypted Apple ID session delivered. Zag Store will validate it with Apple.")
            finally:
                account_request.unlink(missing_ok=True)
                account_response.unlink(missing_ok=True)
                account_credential = legacy_account_credential = None
            phase_changed("awaiting_app")
            phase, request_bytes = poll([(SETUP_REQUEST, ("request",)), (ACKNOWLEDGEMENT, ("existing", "cancelled") + continuation_labels)])
        if phase == "pairing-only":
            return continue_pairing(request_bytes)
        if phase == "existing":
            desktop.require(hmac.compare_digest(request_bytes, hashlib.sha256(certificate).digest()),
                            "Existing setup acknowledgement does not match the installed certificate")
            check_target()
            return finish({"signing_setup": "verified"})
        # A compatible receiver can ask once for a new encrypted identity
        # response after explicitly approving replacement of an inactive identity.
        # The old response is never reused and the bootstrap stays unchanged.
        evidence = {"identity_fingerprint": hashlib.sha256(certificate).hexdigest(), "handoff_transaction": transaction}
        for identity_attempt in range(2):
            phase_changed("replacing_identity" if identity_attempt else "transferring_identity")
            scope, leaf = validate_request(request_bytes, udid, bundle, team)
            desktop.require(scope == wire_item and leaf == certificate, "Setup request does not match the installed signing identity")
            check_target()
            request = scratch / "setup-request.json"
            response = scratch / "setup-response.json"
            try:
                private_write(request, request_bytes)
                private_write(response, wrap(secret, transaction, "response", encrypt(repo, cache, openssl, request, key)))
                while time.monotonic() < deadline and time.time() < expires:
                    try:
                        check_target()
                        device.copy_to_app(target, bundle, response, SETUP_RESPONSE)
                        break
                    except (OSError, ValueError, subprocess.SubprocessError):
                        time.sleep(2)
                else:
                    raise ValueError("Could not deliver the signing identity. Reconnect and use setup to retry.")
            finally:
                request.unlink(missing_ok=True)
                response.unlink(missing_ok=True)

            phase_changed("awaiting_confirmation")
            labels = ("verified", "imported", "kept", "rejected", "cancelled") + continuation_labels
            if replacement_enabled and identity_attempt == 0:
                labels += ("replacement-needed",)
            try:
                completion, acknowledgement = poll([(ACKNOWLEDGEMENT, labels)])
            except SetupTimeout:
                notify(UNCONFIRMED_GUIDANCE)
                return {"signing_setup": "incomplete", "signing_identity": "unconfirmed",
                        "identity_guidance": UNCONFIRMED_GUIDANCE, **evidence}
            if completion == "kept":
                stored = parse_kept(acknowledgement, request_bytes)
                notify(KEPT_GUIDANCE)
                check_target()
                return finish({"signing_setup": "incomplete", "signing_identity": "kept_existing",
                               "identity_guidance": KEPT_GUIDANCE, "device_identity_fingerprint": stored, **evidence})
            if completion in ("rejected", "replacement-needed"):
                code, stored, active = parse_rejection(acknowledgement, request_bytes)
                rejected = {"signing_setup": "incomplete", "signing_identity": "rejected", "identity_rejection": code,
                            "identity_guidance": IDENTITY_REJECTIONS[code],
                            **({"device_identity_fingerprint": stored} if stored else {}),
                            **({"device_identity_active": active} if active is not None else {}), **evidence}
                if completion == "replacement-needed":
                    desktop.require(replacement_enabled and identity_attempt == 0
                                    and code == "existing-identity-inactive" and active is False and stored is not None,
                                    "Replacement is not available for this identity")
                    phase_changed("awaiting_replacement_approval")
                    notify("Approve replacement of the inactive signing identity on the device to continue automatically.")
                    try:
                        completion, acknowledgement = poll([
                            (ACKNOWLEDGEMENT, ("cancelled",) + continuation_labels),
                            (SETUP_REQUEST, ("replacement-request",)),
                        ])
                    except SetupTimeout:
                        notify(IDENTITY_REJECTIONS[code])
                        return rejected
                    if completion == "replacement-request":
                        validate_replacement_request(acknowledgement, request_bytes, udid, bundle, team,
                                                     wire_item, certificate, expires)
                        check_target()
                        request_bytes = acknowledgement
                        notify("Fresh replacement challenge verified. Retrying the signing identity transfer.")
                        continue
                    return {**continue_pairing(acknowledgement), **rejected}
                notify(IDENTITY_REJECTIONS[code])
                if not continuation_labels:
                    return rejected
                try:
                    completion, acknowledgement = poll([(ACKNOWLEDGEMENT, ("cancelled",) + continuation_labels)])
                except SetupTimeout:
                    return rejected
                return {**continue_pairing(acknowledgement), **rejected}
            if completion == "pairing-only":
                return {**continue_pairing(acknowledgement), "signing_identity": "not_adopted", **evidence}
            desktop.require(hmac.compare_digest(acknowledgement, hashlib.sha256(request_bytes).digest()),
                            "The completion acknowledgement is for a different request")
            check_target()
            if completion == "imported":
                notify("Signing identity imported. Local installation ownership verification is still pending.")
                return finish({"signing_setup": "incomplete", "signing_identity": "imported", **evidence})
            return finish({"signing_setup": "verified", "signing_identity": "verified", **evidence})
        raise ValueError("Signing identity replacement retry limit reached")
    finally:
        account_credential = legacy_account_credential = None
        for name in ("setup-bootstrap.json", "setup-inbound", "account-setup-request.json",
                     "account-setup-response.json", "setup-request.json", "setup-response.json"):
            (scratch / name).unlink(missing_ok=True)
