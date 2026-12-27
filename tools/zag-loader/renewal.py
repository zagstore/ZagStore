"""Developer-only profile renewal. No passwords, IPA reinstall or certificate mutation.

An existing receipt and live exact code identity are mandatory. Missing device
metadata, extensions not visible in inventory, or expired sessions fail closed.
"""
import argparse
import base64
from concurrent.futures import ThreadPoolExecutor
import datetime as dt
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import threading

import desktop
from zag_loader import ROOT, artifact

require = desktop.require
UUID = re.compile(r"[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}")
HASH = re.compile(r"[a-f0-9]{64}")
CDHASH = re.compile(r"[a-f0-9]{40}")
BUNDLE = re.compile(r"[A-Za-z0-9.-]{1,255}")
UDID = re.compile(r"(?:[a-fA-F0-9]{40}|[a-fA-F0-9]{8}-[a-fA-F0-9]{16})")


def digest(data):
    return hashlib.sha256(data).hexdigest()


def date(value):
    result = dt.datetime.fromisoformat(value)
    require(result.tzinfo is not None, "Invalid receipt date")
    return result


def now():
    return dt.datetime.now(dt.timezone.utc)


def device_command(helper, udid, transport, *args, payload=None):
    result = subprocess.run([str(helper), "--target", udid, transport, *args],
                            input=payload, capture_output=True, timeout=135)
    require(result.returncode == 0 and len(result.stdout) <= 2_000_000,
            "Device operation not confirmed")
    value = json.loads(result.stdout)
    require(isinstance(value, dict) and str(value.get("udid", "")).casefold() == udid.casefold(),
            "Device identity changed")
    return value


def inventory(helper, udid, transport):
    response = device_command(helper, udid, transport, "user-apps")
    rows = response.get("apps")
    require(isinstance(rows, list) and len(rows) <= 2000, "Invalid app inventory")
    apps = {}
    for row in rows:
        bundle = row.get("bundle")
        require(isinstance(bundle, str) and bundle not in apps, "Duplicate app identity")
        apps[bundle] = row
    return apps


def profiles(helper, udid, transport):
    rows = device_command(helper, udid, transport, "device-profiles").get("profiles")
    require(isinstance(rows, list) and len(rows) <= 256, "Invalid profile inventory")
    result = {}
    for item in rows:
        raw = base64.b64decode(item, validate=True)
        require(0 < len(raw) <= 512 * 1024, "Invalid profile size")
        result[digest(raw)] = raw
    return result


def read_receipt(store, udid, bundle, *, allow_expired_certificate=False):
    raw = store.read(desktop.renewal_receipt_scope(udid, bundle))
    require(raw is not None and len(raw) <= 64 * 1024, "No verified desktop installation receipt")
    receipt = json.loads(raw)
    require(isinstance(receipt, dict), "Invalid renewal receipt")
    require(receipt.get("schema") == 1 and receipt.get("device") == udid.casefold()
            and receipt.get("bundle") == bundle and BUNDLE.fullmatch(bundle)
            and artifact.TEAM.fullmatch(receipt.get("team", ""))
            and HASH.fullmatch(receipt.get("signer_sha256", "")), "Invalid signing receipt")
    require(isinstance(receipt.get("account_id"), str) and receipt["account_id"], "Missing original owner")
    desktop.session_scope(receipt["account"])
    rows = receipt.get("components")
    require(isinstance(rows, list) and 1 <= len(rows) <= 32, "Missing signing components")
    seen = set()
    for row in rows:
        require(isinstance(row, dict), "Invalid renewal component")
        identifier = row.get("identifier", "")
        require(BUNDLE.fullmatch(identifier) and (identifier == bundle or identifier.startswith(bundle + "."))
                and identifier not in seen, "Invalid component receipt")
        seen.add(identifier)
        require(CDHASH.fullmatch(row.get("cdhash") or ""), "Original code identity unavailable; reinstall using zLoader")
        require(HASH.fullmatch(row.get("profile_sha256", "")) and UUID.fullmatch(row.get("profile_uuid", "")),
                "Invalid original profile evidence")
        date(row["profile_expires"])
        certificate_expiry = date(row["certificate_expires"])
        require(allow_expired_certificate or certificate_expiry > now(), "Original certificate expired")
    require(bundle in seen, "Missing main app receipt")
    return receipt


def check_live(receipt, apps, installed_profiles):
    bundle = receipt["bundle"]
    app = apps.get(bundle, {})
    require(app.get("version") == receipt["version"] and app.get("build") == receipt["build"],
            "Installed app version or build changed")
    for row in receipt["components"]:
        observed = apps.get(row["identifier"], {})
        require(observed.get("reported_signing_team") == receipt["team"]
                and observed.get("reported_cdhash") == row["cdhash"],
                "Exact installed component identity unavailable or changed")
        require(row["profile_sha256"] in installed_profiles, "Original verified profile no longer present")


def cms(artifact_root, openssl, data):
    require(0 < len(data) <= 512 * 1024, "Invalid CMS size")
    result = subprocess.run([str(openssl), "smime", "-verify", "-inform", "DER", "-purpose", "any",
                             "-CAfile", str(artifact_root), "-no-CApath", "-no-CAstore"],
                            input=data, capture_output=True, timeout=30)
    require(result.returncode == 0 and len(result.stdout) <= 512 * 1024, "Apple profile signature could not be verified")
    value = plistlib.loads(result.stdout)
    require(isinstance(value, dict), "Invalid signed profile payload")
    return value


class Portal:
    """Read-only authentication plus profile download. Never fall back to a password or another account."""
    def __init__(self, store, anisette, receipt):
        self.receipt = receipt
        self.store = store
        self.native = desktop.NativeAnisette(anisette, store, lambda _: "")
        self.native.item = desktop.scope("anisette", "clean-room-mac-legacy-v1", receipt["account"].casefold())
        require(store.read(self.native.item) is not None, "Sign in to the original Apple ID first")
        raw = store.read_session(desktop.session_scope(receipt["account"]))
        require(raw is not None and len(raw) <= 8192, "Sign in to the original Apple ID first")
        try:
            session = desktop.validate_saved_session(json.loads(raw), receipt["account"])
        except (ValueError, TypeError, KeyError):
            raise ValueError("Original Apple ID session expired; sign in again") from None
        require(session["accountID"] == receipt["account_id"], "Original Apple ID ownership mismatch")
        self.session = {key: session[key] for key in ("account", "accountID", "token", "expires")}
        self.authenticated = False
        self.team_checked = False
        self.certificate = None
        self.downloaded = {}

    def handle(self, message):
        event = message["event"]
        receipt = self.receipt
        if event == "configuration":
            return {"provider": "native", "email": receipt["account"], "udid": receipt["device"],
                    "suffixes": [""], "inventory_only": True, "profile_refresh": True,
                    "persistent_session": True, "allow_certificate_replacement": False,
                    "refresh_identifiers": [row["identifier"] for row in receipt["components"]]}
        if event == "native_identity":
            return self.native.identity()
        if event == "native_headers":
            return self.native.headers(message["prepare"])
        if event == "saved_session":
            return self.session
        if event in ("session_rejected", "password", "two_factor"):
            raise ValueError("Original Apple ID session rejected; sign in again")
        if event == "team":
            require(not self.team_checked and message["account"] == receipt["account_id"]
                    and sum(row.get("id") == receipt["team"] for row in message["teams"]) == 1,
                    "Original Apple ID or team is unavailable")
            self.team_checked = True
            return receipt["team"]
        if event == "session_validated":
            require(self.team_checked and message["session"] == self.session, "Authenticated session changed")
            self.authenticated = True
            return True
        if event == "refresh_certificates":
            require(self.authenticated and self.certificate is None, "Unexpected certificate inventory")
            rows = message["certificates"]
            require(isinstance(rows, list) and len(rows) <= 64, "Invalid certificate inventory")
            certificates = [base64.b64decode(row, validate=True) for row in rows]
            matches = [der for der in certificates if digest(der) == receipt["signer_sha256"]]
            require(len(matches) == 1 and 0 < len(matches[0]) <= 32768, "Original development certificate unavailable")
            self.certificate = matches[0]
            return True
        if event == "refresh_profile":
            identifier = message["identifier"]
            require(self.certificate is not None and identifier not in self.downloaded
                    and any(row["identifier"] == identifier for row in receipt["components"]),
                    "Unexpected profile download")
            raw = base64.b64decode(message["data"], validate=True)
            require(0 < len(raw) <= 512 * 1024, "Invalid downloaded profile")
            self.downloaded[identifier] = raw
            return True
        if event == "service_retry":
            return desktop.service_retry_event(message, None)
        if event == "failure":
            raise ValueError("Apple could not provide the requested profiles")
        raise ValueError("Unexpected renewal protocol event")

    def run(self, binary):
        with subprocess.Popen([binary], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, text=True, encoding="utf-8") as child:
            def terminate():
                if child.poll() is None:
                    child.kill()
            deadline = threading.Timer(180, terminate)
            deadline.daemon = True
            deadline.start()
            try:
                for line in iter(lambda: child.stdout.readline(2_000_001), ""):
                    require(len(line) <= 2_000_000 and line.endswith("\n"), "Oversized renewal response")
                    response = self.handle(json.loads(line))
                    child.stdin.write(json.dumps(response) + "\n")
                    child.stdin.flush()
                require(child.wait(timeout=10) == 0 and self.authenticated and self.certificate is not None
                        and set(self.downloaded) == {row["identifier"] for row in self.receipt["components"]},
                        "Apple renewal download incomplete")
            finally:
                deadline.cancel()
                deadline.join()
                if child.poll() is None:
                    child.kill()
                    child.wait()
        return self.certificate, self.downloaded


def prepare(receipt, old_profiles, root, openssl, auth, store, anisette):
    certificate, downloaded = Portal(store, anisette, receipt).run(auth)
    result = []
    for component in receipt["components"]:
        identifier = component["identifier"]
        old = cms(root, openssl, old_profiles[component["profile_sha256"]])
        entitlements = plistlib.loads(base64.b64decode(component["signed_entitlements"], validate=True))
        require(isinstance(entitlements, dict), "Invalid signed entitlement evidence")
        require(old.get("UUID") == component["profile_uuid"]
                and old.get("TeamIdentifier") == [receipt["team"]]
                and certificate in old.get("DeveloperCertificates", [])
                and artifact.grants(entitlements, old.get("Entitlements"))
                and old.get("LocalProvision") is True
                and old.get("ProvisionsAllDevices") is not True
                and isinstance(old.get("ProvisionedDevices"), list)
                and any(isinstance(value, str) and value.casefold() == receipt["device"]
                        for value in old["ProvisionedDevices"]), "Original profile evidence does not match signing receipt")
        old_expiry = old.get("ExpirationDate")
        require(isinstance(old_expiry, dt.datetime), "Original profile expiry unavailable")
        if old_expiry.tzinfo is None:
            old_expiry = old_expiry.replace(tzinfo=dt.timezone.utc)
        require(old_expiry == date(component["profile_expires"]), "Original profile expiration changed")
        raw = downloaded[identifier]
        profile = cms(root, openssl, raw)
        require(profile.get("LocalProvision") is True and UUID.fullmatch(profile.get("UUID", "")),
                "Invalid renewed Personal Team profile")
        expiry = artifact.validate_profile(profile, entitlements, certificate, receipt["team"],
                                           identifier, receipt["device"], now())
        certificate_expiry = date(component["certificate_expires"])
        require(min(expiry, certificate_expiry) > min(old_expiry, certificate_expiry),
                "Apple did not issue a profile with a later effective expiry")
        result.append((component, raw, expiry, profile["UUID"]))
    return result


def apply(helper, receipt, prepared, store, transport):
    udid = receipt["device"]
    # Repeat the device snapshot immediately before handoff.
    check_live(receipt, inventory(helper, udid, transport), profiles(helper, udid, transport))
    plan = {"udid": udid, "team": receipt["team"], "components": [
        {"identifier": row["identifier"], "cdhash": row["cdhash"], "old_sha256": row["profile_sha256"],
         "profile": base64.b64encode(raw).decode("ascii")} for row, raw, _, _ in prepared]}
    answer = device_command(helper, udid, transport, "install-renewal-profiles", "INSTALL-VERIFIED-PROFILES",
                            payload=json.dumps(plan, separators=(",", ":")).encode())
    require(answer.get("verified") is True, "Renewal readback was not confirmed")
    for row, raw, expiry, uuid in prepared:
        row.update(profile_sha256=digest(raw), profile_expires=expiry.isoformat(), profile_uuid=uuid)
    # Independently confirm exact new bytes and unchanged identities before persisting.
    check_live(receipt, inventory(helper, udid, transport), profiles(helper, udid, transport))
    payload = json.dumps(receipt, separators=(",", ":")).encode()
    key = desktop.renewal_receipt_scope(udid, receipt["bundle"])
    store.write(key, payload)
    require(store.read(key) == payload, "Renewal saved on device but receipt readback failed")


def effective_expiry(receipt):
    return min(min(date(row["profile_expires"]), date(row["certificate_expires"]))
               for row in receipt["components"])


def due_for_refresh(receipt, hours, at=None):
    at = now() if at is None else at
    # A certificate-limited component cannot satisfy the existing strict
    # extension check. Avoid pointless automatic requests for such apps.
    return (all(date(row["profile_expires"]) < date(row["certificate_expires"])
                and date(row["certificate_expires"]) > at for row in receipt["components"])
            and effective_expiry(receipt) <= at + dt.timedelta(hours=hours))


def managed_bundle(bundle):
    return re.fullmatch(r"(?:app\.zagstore\.ios|app\.zloader\.imported\.[a-f0-9]{32})\.[A-Z0-9]{10}", bundle) is not None


def inspect_expirations(cache, udid, transport, *, include_owner=False):
    """Read-only exact receipt/profile/code matching. No portal calls or credentials."""
    helper = cache.executable("zag-usb")
    signer, _ = cache.signer_tools(ROOT)
    store = desktop.credential_store(signer)
    apps = inventory(helper, udid, transport)
    installed = profiles(helper, udid, transport)
    results = []
    for bundle in sorted(apps):
        if not managed_bundle(bundle):
            continue
        try:
            receipt = read_receipt(store, udid, bundle, allow_expired_certificate=True)
            check_live(receipt, apps, installed)
            expiry = effective_expiry(receipt)
            certificate_expiry = min(date(row["certificate_expires"]) for row in receipt["components"])
            session_ready = False
            if certificate_expiry > now():
                try:
                    raw = store.read_session(desktop.session_scope(receipt["account"]))
                    require(raw is not None and len(raw) <= 8192, "Original session unavailable")
                    session = desktop.validate_saved_session(json.loads(raw), receipt["account"])
                    session_ready = (session["accountID"] == receipt["account_id"]
                                     and all(date(row["profile_expires"]) < date(row["certificate_expires"])
                                             for row in receipt["components"]))
                except (ValueError, TypeError, KeyError, OSError, subprocess.SubprocessError):
                    pass
            row = {"bundle": bundle, "expires": int(expiry.timestamp()),
                   "can_refresh": session_ready, "verified": True}
            # Only the explicitly opened foreground app inventory requests the
            # original account label. Background maintenance stays identity-free.
            if include_owner:
                row["owner"] = receipt["account"]
            results.append(row)
        except (ValueError, TypeError, KeyError, OSError, subprocess.SubprocessError):
            results.append({"bundle": bundle, "expires": None, "can_refresh": False, "verified": False})
    require(len(results) <= 256, "Oversized managed app inventory")
    return {"udid": udid, "apps": results}


def run(cache, udid, transport, selected, due_hours=None):
    helper = cache.executable("zag-usb")
    capabilities = subprocess.run([helper, "capabilities"], capture_output=True, timeout=10)
    require(capabilities.returncode == 0 and json.loads(capabilities.stdout) == {"native_install_dev": True},
            "Profile renewal requires the native development build")
    auth, signer, openssl, anisette = cache.installer_tools(ROOT, native=True)
    store = desktop.credential_store(signer)
    apps = inventory(helper, udid, transport)
    installed = profiles(helper, udid, transport)
    targets = selected or sorted(apps)
    require(0 < len(targets) <= 256 and len(set(targets)) == len(targets), "Invalid refresh selection")
    rows, groups = {}, {}
    for bundle in targets:
        try:
            receipt = read_receipt(store, udid, bundle)
            check_live(receipt, apps, installed)
            if due_hours is not None and not due_for_refresh(receipt, due_hours):
                rows[bundle] = {"bundle": bundle, "status": "skipped", "reason": "Not due for automatic refresh"}
                continue
            groups.setdefault(receipt["account"], []).append(receipt)
        except (ValueError, TypeError, KeyError, OSError, subprocess.SubprocessError) as error:
            rows[bundle] = {"bundle": bundle, "status": "skipped", "reason": str(error) if type(error) is ValueError else "Signing evidence unavailable"}
    with tempfile.TemporaryDirectory(prefix="zloader-renew-") as scratch:
        root = Path(scratch) / "apple-root.pem"
        desktop.prepare_profile_root(artifact, ROOT, root)
        def group_job(receipts):
            output = []
            for receipt in receipts:
                try:
                    output.append((receipt, prepare(receipt, installed, root, openssl, auth, store, anisette), None))
                except (ValueError, TypeError, KeyError, OSError, subprocess.SubprocessError) as error:
                    output.append((receipt, None, str(error) if type(error) is ValueError else "Profile preparation failed"))
            return output
        # Independent accounts prepare concurrently; device handoffs are serialized.
        with ThreadPoolExecutor(max_workers=3) as executor:
            for batch in executor.map(group_job, groups.values()):
                for receipt, prepared, error in batch:
                    bundle = receipt["bundle"]
                    if error is not None:
                        rows[bundle] = {"bundle": bundle, "status": "skipped", "reason": error}
                        continue
                    try:
                        apply(helper, receipt, prepared, store, transport)
                        rows[bundle] = {"bundle": bundle, "status": "renewed", "reason": "Profiles installed and verified"}
                    except (ValueError, TypeError, KeyError, OSError, subprocess.SubprocessError):
                        rows[bundle] = {"bundle": bundle, "status": "unconfirmed",
                                        "reason": "Device or receipt readback failed; inspect current profiles before retrying"}
    return {"udid": udid, "results": [rows[bundle] for bundle in targets]}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--helpers", required=True, type=Path)
    parser.add_argument("--udid", required=True)
    parser.add_argument("--transport", choices=("usb", "network"), required=True)
    parser.add_argument("--bundle", action="append", default=[])
    parser.add_argument("--confirm")
    parser.add_argument("--inspect", action="store_true")
    parser.add_argument("--include-owner", action="store_true")
    parser.add_argument("--due-within-hours", type=int, choices=(12, 24, 48))
    args = parser.parse_args()
    try:
        require(sys.platform == "darwin" and UDID.fullmatch(args.udid), "Explicit device required")
        require(not args.include_owner or args.inspect, "Owner labels require read-only inspection")
        if args.inspect:
            require(args.confirm is None and not args.bundle and args.due_within_hours is None,
                    "Inspection must remain read-only")
        else:
            require(args.confirm == "RENEW-PROFILES" and 0 < len(args.bundle) <= 256
                    and all(managed_bundle(bundle) for bundle in args.bundle),
                    "Explicit device and renewal confirmation required")
        with desktop.locked_cache(precompiled=args.helpers) as cache:
            result = (inspect_expirations(cache, args.udid, args.transport, include_owner=args.include_owner) if args.inspect else
                      run(cache, args.udid, args.transport, args.bundle, args.due_within_hours))
        print(json.dumps(result, separators=(",", ":")))
        return 0
    except (ValueError, TypeError, KeyError, OSError, subprocess.SubprocessError):
        print(json.dumps({"error": "Renewal could not start or complete; inspect device connection and original account."}))
        return 1


if __name__ == "__main__":
    sys.exit(main())
