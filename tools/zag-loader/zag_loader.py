#!/usr/bin/env python3
"""Install official Zag Store releases over trusted macOS USB."""

import argparse
import hashlib
import importlib.util
import json
import plistlib
import os
from pathlib import Path
import re
import secrets
import stat
import subprocess
import sys
import tempfile
import zipfile

import desktop
import handoff
import releases
import native_preflight
import ipa_preview
import ui_protocol

ROOT = Path(__file__).resolve().parents[2]
LOCAL_UPGRADE_TEAM = "FTB8PRW638"
spec = importlib.util.spec_from_file_location("artifact_validation", ROOT / "scripts/zag-personal-ota.py")
artifact = importlib.util.module_from_spec(spec)
spec.loader.exec_module(artifact)


def mobile_device_family(info):
    """Only accept a consistent authenticated iPhone or iPad identity."""
    if not isinstance(info, dict):
        return None
    product = info.get("ProductType")
    if not isinstance(product, str):
        return None
    kind = info.get("DeviceClass")
    if kind == "iPhone" and product.startswith("iPhone"):
        return 1
    if kind == "iPad" and product.startswith("iPad"):
        return 2
    return None


def valid_target_transport(value):
    if value in ("usb", "network"):
        return True
    if sys.platform != "win32" or not isinstance(value, str) or not value.startswith("direct-wifi@"):
        return False
    import ipaddress
    try:
        text = value[12:]
        raw, separator, scope = text.partition("%")
        ip = ipaddress.ip_address(raw)
        if ip.version == 4:
            return not separator and any(ip in ipaddress.IPv4Network(net) for net in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"))
        if ip.is_link_local:
            return bool(separator and scope.isascii() and scope.isdecimal() and len(scope)<=10 and 0<int(scope)<=4294967295)
        return not separator and ip in ipaddress.IPv6Network("fc00::/7")
    except ValueError:
        return False


class StandaloneUSB:
    """Native USB adapter; installation is disabled in ordinary builds.

    Only an explicitly opted-in, developer-feature Rust build may install.
    Apple's signing and release checks always happen in the macOS frontend.
    """
    def __init__(self, scratch, executable, *, native_install_dev=False, target_udid=None, target_transport=None):
        self.scratch = scratch
        self.executable = Path(executable)
        if self.executable.is_symlink() or not self.executable.is_file() or not os.access(self.executable, os.X_OK):
            raise ValueError("Standalone USB helper is missing from Zag Loader")
        mode = self.executable.stat()
        if not stat.S_ISREG(mode.st_mode) or (sys.platform != "win32"
                and (mode.st_uid != os.getuid() or mode.st_mode & 0o022)):
            raise ValueError("Standalone USB helper has insecure ownership or permissions")
        artifact.require((target_udid is None and target_transport is None) or
                         (isinstance(target_udid, str) and
                          re.fullmatch(r"(?:[0-9a-fA-F]{40}|[0-9a-fA-F]{8}-[0-9a-fA-F]{16})", target_udid)
                          and valid_target_transport(target_transport)),
                         "Invalid explicit device binding")
        self.target_udid = target_udid
        self.target_transport = target_transport
        self.identity = target_udid
        self.device_info = None
        self.native_install_dev = native_install_dev
        self.progress_callback = None

    def _command(self, *args):
        prefix = [str(self.executable)]
        if self.target_udid is not None:
            prefix += ["--target", self.target_udid, self.target_transport]
        return prefix + list(args)

    def _run(self, mode, team=None):
        if mode == "inventory-team":
            artifact.require(isinstance(team, str) and re.fullmatch(r"[A-Z0-9]{10}", team),
                             "Invalid Personal Team for targeted native inventory")
            command = self._command(mode, team)
        elif mode == "inventory-imported":
            artifact.require(self.native_install_dev and isinstance(team, str) and re.fullmatch(r"app\.zloader\.imported\.[a-f0-9]{32}\.[A-Z0-9]{10}", team), "Invalid imported inventory scope")
            command = self._command(mode, team)
        else:
            artifact.require(team is None and mode in ("status", "inventory"),
                             "Only approved native USB read operations are available")
            command = self._command(mode)
        try:
            result = subprocess.run(command, capture_output=True, timeout=45, check=False)
        except subprocess.TimeoutExpired as error:
            raise ValueError("Native USB inspection timed out") from error
        artifact.require(result.returncode == 0 and len(result.stdout) <= 65536,
                         "Trusted USB inspection failed. Unlock the device and confirm trust.")
        try:
            record = json.loads(result.stdout)
        except (ValueError, UnicodeError) as error:
            raise ValueError("Native USB helper returned an invalid response") from error
        artifact.require(isinstance(record, dict) and record.get("transport") == ("direct-wifi" if isinstance(self.target_transport, str) and self.target_transport.startswith("direct-wifi@") else "system-usbmuxd")
                         and record.get("trust_verified") is True
                         and record.get("developer_mode") is True,
                         "USB trust or Developer Mode is unavailable")
        if self.target_transport is not None:
            artifact.require(record.get("connection") == self.target_transport,
                             "The selected device transport changed")
        udid = record.get("udid")
        artifact.require(isinstance(udid, str) and
                         re.fullmatch(r"(?:[0-9a-fA-F]{40}|[0-9a-fA-F]{8}-[0-9a-fA-F]{16})", udid),
                         "Native USB identity is invalid")
        info = record.get("device")
        artifact.require(mobile_device_family(info) is not None
                         and isinstance(info.get("ProductVersion"), str),
                         "Native USB device metadata is invalid")
        if self.identity is not None:
            artifact.require(udid.casefold() == self.identity.casefold(),
                             "The trusted USB device changed")
        if self.device_info is not None:
            artifact.require(mobile_device_family(info) == mobile_device_family(self.device_info)
                             and info["ProductType"] == self.device_info["ProductType"],
                             "The trusted USB device family changed")
        return udid, info, record

    def usb_device(self):
        udid, info, _ = self._run("status")
        if self.identity is None:
            self.identity = udid
        self.device_info = info
        return udid, udid

    def check_compatibility(self, info):
        artifact.require(self.device_info is not None, "Discover the trusted USB device first")
        artifact.require(version_number(self.device_info["ProductVersion"]) >=
                         version_number(info["MinimumOSVersion"]),
                         "Device iOS version is below the release minimum")
        family = mobile_device_family(self.device_info)
        artifact.require(family is not None, "Unsupported connected device family")
        platforms = info.get("CFBundleSupportedPlatforms")
        if platforms is not None:
            artifact.require(isinstance(platforms, list) and platforms == ["iPhoneOS"],
                             "IPA is not built for iOS or iPadOS")
        families = info.get("UIDeviceFamily")
        if families is not None or family == 2:
            artifact.require(isinstance(families, list)
                             and all(type(value) is int for value in families)
                             and family in families,
                             "Release does not support the connected device family")

    def apps(self, identifier):
        artifact.require(self.identity is not None and identifier.casefold() == self.identity.casefold(),
                         "The trusted USB device changed")
        _, _, record = self._run("inventory")
        apps = record.get("zag_apps")
        legacy = record.get("legacy_app")
        if legacy is not None:
            artifact.require(isinstance(legacy, dict)
                             and legacy.get("bundleIdentifier") == "com.cwd43.gu29"
                             and isinstance(legacy.get("version"), str)
                             and isinstance(legacy.get("bundleVersion"), str),
                             "Malformed AppTesters legacy inventory")
            version_number(legacy["version"])
            version_number(legacy["bundleVersion"])
        # Absence is ambiguous even after three successful Apple queries.
        # Never treat it as an unoccupied destination in standalone mode.
        artifact.require(isinstance(apps, list) and len(apps) <= 32,
                         "Native app inventory is missing or too large")
        result = []
        known = set()
        for app in apps:
            artifact.require(isinstance(app, dict), "Invalid native application record")
            bundle = app.get("bundleIdentifier")
            artifact.require(isinstance(bundle, str) and
                             (bundle == artifact.ORIGINAL or
                              re.fullmatch(re.escape(artifact.ORIGINAL) + r"\.[A-Z0-9]{10}", bundle))
                             and bundle not in known,
                             "Unexpected or duplicate application identifier")
            known.add(bundle)
            version = app.get("version")
            build = app.get("bundleVersion")
            artifact.require(isinstance(version, str) and isinstance(build, str),
                             "Native installed app has no version and build")
            version_number(version)
            version_number(build)
            result.append({"bundleIdentifier": bundle, "version": version, "bundleVersion": build})
        if not result:
            raise ValueError(
                "Native USB found no mapped Personal Team Zag Store installation"
                + (" (AppTesters copy detected separately)" if legacy else "")
                + "; destination occupancy is unconfirmed"
            )
        return result

    def destination_app(self, identifier, bundle):
        """Read one exact destination without inferring vacancy from broad scans.

        Empty targeted results are an observation, not proof of vacancy.
        A separate verified signing flow and explicit install confirmation
        remain mandatory before the native installer may modify a device.
        """
        artifact.require(self.identity is not None
                         and identifier.casefold() == self.identity.casefold(),
                         "The trusted USB device changed")
        prefix = artifact.ORIGINAL + "."
        if self.native_install_dev and isinstance(bundle, str) and re.fullmatch(r"app\.zloader\.imported\.[a-f0-9]{32}\.[A-Z0-9]{10}", bundle):
            _, _, response = self._run("inventory-imported", bundle)
        else:
            artifact.require(isinstance(bundle, str) and bundle.startswith(prefix)
                             and re.fullmatch(r"[A-Z0-9]{10}", bundle[len(prefix):]),
                             "Only a mapped Personal Team destination can be selected")
            _, _, response = self._run("inventory-team", bundle[len(prefix):])
        artifact.require(response.get("targeted_checked") is True,
                         "Targeted native inventory did not complete")
        apps = response.get("targeted_apps")
        artifact.require(isinstance(apps, list) and len(apps) <= 1,
                         "Targeted destination inventory is missing or ambiguous")
        if not apps:
            return None
        record = apps[0]
        artifact.require(isinstance(record, dict)
                         and record.get("bundleIdentifier") == bundle
                         and isinstance(record.get("version"), str)
                         and isinstance(record.get("bundleVersion"), str),
                         "Unexpected targeted native destination")
        version_number(record["version"])
        version_number(record["bundleVersion"])
        return {"bundleIdentifier":bundle,
                "version":record["version"], "bundleVersion":record["bundleVersion"]}

    def preflight_signed(self, signed, release, team, root, certificate, *,
                         previous=None, check_authorization=releases.check_fresh, imported_bundle=None):
        """Validate Apple signing on macOS, then independently bind IPA/device.

        This method performs ONLY local reads and native USB inventory.
        Its returned report is explicitly not an installation authorization.
        """
        artifact.require(self.identity is not None, "Discover the trusted USB device first")
        self.usb_device()
        intent = native_preflight.create(signed, release, team, self.identity,
                                         certificate, root, artifact,
                                         check_authorization, previous=previous,
                                         check_compatibility=self.check_compatibility,
                                         **({"imported_bundle": imported_bundle} if imported_bundle is not None else {}))
        intent_file = native_preflight.write_private(intent, self.scratch)
        try:
            try:
                result = subprocess.run(self._command("preflight", str(intent_file)),
                                        capture_output=True, timeout=95, check=False)
            except subprocess.TimeoutExpired as error:
                raise ValueError("Native IPA preflight timed out") from error
            artifact.require(result.returncode == 0 and len(result.stdout) <= 4096,
                             "Native signed IPA/device preflight failed without device writes")
            try:
                report = json.loads(result.stdout)
            except (ValueError, UnicodeError) as error:
                raise ValueError("Native preflight returned invalid JSON") from error
            expected_state = ("expected_upgrade_detected" if previous is not None
                              else "not_reported_by_inventory")
            artifact.require(
                isinstance(report, dict)
                and report.get("preflight") == "validated_local_digest_and_device"
                and report.get("writes_performed") is False
                and report.get("installation_authorized") is False
                and report.get("bundleIdentifier") == intent["bundle_identifier"]
                and report.get("version") == intent["version"]
                and report.get("build") == intent["build"]
                and report.get("sha256") == intent["ipa_sha256"]
                and report.get("operation") == ("upgrade" if previous is not None else "fresh_install")
                and report.get("destination_state") == expected_state,
                "Native preflight returned an inconsistent installation state")
            return report
        finally:
            intent_file.unlink(missing_ok=True)

    def install_signed_developer(self, identifier, signed, release, team, root, certificate,
                                 *, previous=None, check_authorization=releases.check_fresh,
                                 earlier=None, imported_bundle=None):
        """Developer-feature-only native installation of the exact verified IPA.

        A preflight record is only a checksum/device binding. The authorization
        is the current validated Apple signing result + user approval + pinned
        release check, NOT the mutable JSON record.
        """
        artifact.require(self.native_install_dev is True,
                         "Native USB installation is disabled in the packaged installer")
        artifact.require(self.identity is not None
                         and identifier.casefold() == self.identity.casefold(),
                         "The trusted USB device changed")
        check_authorization(release)
        self.usb_device()
        plan = native_preflight.create(signed, release, team, self.identity,
                                       certificate, root, artifact,
                                       check_authorization, previous=previous,
                                       check_compatibility=self.check_compatibility,
                                       **({"imported_bundle": imported_bundle} if imported_bundle is not None else {}))
        if earlier is not None:
            artifact.require(
                isinstance(earlier, dict)
                and earlier.get("sha256") == plan["ipa_sha256"]
                and earlier.get("bundleIdentifier") == plan["bundle_identifier"]
                and earlier.get("version") == plan["version"]
                and earlier.get("build") == plan["build"]
                and earlier.get("installation_authorized") is False,
                "Signed IPA changed after the approved native preflight")
        intent_file = native_preflight.write_private(plan, self.scratch)
        try:
            operation = "UPGRADE" if previous is not None else "INSTALL"
            phrase = f"{operation} {plan['bundle_identifier']} ON {self.identity}"
            token = secrets.token_hex(16)
            try:
                command = self._command("install-signed-dev", str(intent_file), token, phrase)
                if self.progress_callback is not None:
                    response = ui_protocol.run_native_install(command, self.progress_callback)
                else:
                    response = subprocess.run(command, capture_output=True, timeout=1800, check=False)
            except subprocess.TimeoutExpired as error:
                raise ValueError("Native developer installation timed out; check device inventory") from error
            artifact.require(response.returncode == 0 and len(response.stdout) <= 4096,
                             "Native developer installation failed; check USB and device inventory")
            try:
                report = json.loads(response.stdout)
            except (ValueError, UnicodeError) as error:
                raise ValueError("Native installation returned invalid JSON") from error
            artifact.require(
                isinstance(report, dict)
                and report.get("mode") == "native-install-dev"
                and report.get("installed") is True
                and report.get("installed_bundle") == plan["bundle_identifier"]
                and report.get("version") == plan["version"]
                and report.get("build") == plan["build"],
                "Native installation completion did not verify expected bundle and build")
            return report
        finally:
            intent_file.unlink(missing_ok=True)

    def install(self, identifier, path):
        raise ValueError("Native USB installation accepts only a verified IPA in an opted-in developer build")

    def launch_app(self, identifier, bundle):
        raise ValueError("Native app launch has not been validated")

    def _handoff(self, operation, identifier, bundle, remote, path):
        artifact.require(operation in ("handoff-read", "handoff-write"),
                         "Unsupported USB handoff operation")
        artifact.require(self.identity is not None
                         and identifier.casefold() == self.identity.casefold(),
                         "The trusted USB device changed")
        artifact.require(re.fullmatch(re.escape(artifact.ORIGINAL) + r"\.[A-Z0-9]{10}", bundle),
                         "Only an exact Personal Team Zag Store bundle can receive signing setup")
        artifact.require(isinstance(path, (str, Path)), "Invalid local handoff path")
        pairing_reads = ("Library/Caches/ZagPairingRequest.json", "Library/Caches/ZagPairingAcknowledgement.json")
        pairing_write = "Library/Caches/ZagPairingResponse.json"
        is_pairing = remote in pairing_reads or remote == pairing_write
        if is_pairing:
            artifact.require((operation == "handoff-read" and remote in pairing_reads)
                             or (operation == "handoff-write" and remote == pairing_write),
                             "Invalid pairing handoff direction")
        max_wire = (96 * 1024 if is_pairing else
                    112 * 1024 if operation == "handoff-write" and remote == "Library/Caches/ZagSetupResponse.json"
                    else 24 * 1024)
        # Check the original trusted iPhone immediately before every I/O operation.
        self._run("status")
        command = self._command(operation, identifier, bundle,
                   remote, str(Path(path).absolute()), f"HANDOFF {bundle}")
        try:
            result = subprocess.run(command, capture_output=True, timeout=50, check=False)
        except subprocess.TimeoutExpired as error:
            raise ValueError("Native signing handoff timed out") from error
        artifact.require(result.returncode == 0 and len(result.stdout) <= 4096,
                         "Native signing handoff failed or the app container is inaccessible")
        try:
            receipt = json.loads(result.stdout)
        except (ValueError, UnicodeError) as error:
            raise ValueError("Malformed native signing handoff receipt") from error
        artifact.require(isinstance(receipt, dict) and receipt.get("operation") == operation
                         and receipt.get("bundleIdentifier") == bundle
                         and isinstance(receipt.get("bytes"), int)
                         and 0 < receipt["bytes"] <= max_wire
                         and isinstance(receipt.get("sha256"), str)
                         and re.fullmatch(r"[a-f0-9]{64}", receipt["sha256"]),
                         "Invalid native handoff receipt")
        if operation == "handoff-read":
            artifact.require(Path(path).is_file() and not Path(path).is_symlink()
                             and Path(path).stat().st_size == receipt["bytes"]
                             and hashlib.sha256(Path(path).read_bytes()).hexdigest() == receipt["sha256"],
                             "Private signing request did not match native readback")
        else:
            artifact.require(hashlib.sha256(Path(path).read_bytes()).hexdigest() == receipt["sha256"],
                             "Encrypted signing response did not match native delivery")
        return receipt

    def modern_pairing_helper(self):
        # Packaged beside zag-usb on both platforms. Windows protects the
        # install directory with its ACL; POSIX checks ownership and mode.
        return self.executable.with_name("zag-modern-pairing-create" + (".exe" if sys.platform == "win32" else ""))

    def modern_pairing_available(self):
        helper = self.modern_pairing_helper()
        try:
            info = helper.lstat()
            return (stat.S_ISREG(info.st_mode) and os.access(helper, os.X_OK)
                    and (sys.platform == "win32"
                         or (info.st_uid == os.getuid() and info.st_mode & 0o022 == 0)))
        except OSError:
            return False

    def settle_mac_trust(self):
        """Resolve pending transactions and verify complete live Mac trust."""

        def pairing_status(command, confirmation, timeout):
            try:
                result = subprocess.run(
                    self._command(command, confirmation),
                    capture_output=True,
                    timeout=timeout,
                    check=False
                )

                if result.returncode != 0 or not 0 < len(result.stdout) <= 4096:
                    return None

                reply = json.loads(result.stdout)

                if not isinstance(reply, dict):
                    return None

                udid = reply.get("udid")

                if (
                    not isinstance(udid, str)
                    or self.target_udid is None
                    or udid.casefold() != self.target_udid.casefold()
                ):
                    return None

                return reply.get("status")

            except (subprocess.TimeoutExpired, ValueError, OSError):
                return None

        status = pairing_status(
            "recover-pairing", "RECOVER-PAIRING", 70
        )

        artifact.require(
            status in (
                "none", "committed",
                "rolled_back", "previous_untrusted", "not_paired",
                "not_confirmed", "externally_replaced",
                "recovered_incomplete"
            ),
            "An interrupted Mac trust change is unresolved. Unlock the device, keep USB "
            "connected and open Manage Pairing File before retrying."
        )

        # A resolved journal does not prove that current trust is usable.
        live = pairing_status(
            "pairing-check", "CHECK-PAIRING", 70
        )

        artifact.require(
            live == "already_trusted",
            "Mac trust requires verification. Open Manage Pairing File "
            "and verify device trust before retrying."
        )

        return status

    def prepare_modern_zag_pairing(self, identifier, destination):
        artifact.require(self.native_install_dev and self.target_transport == "usb"
                         and self.target_udid is not None and self.identity is not None
                         and identifier.casefold() == self.identity.casefold()
                         and self.modern_pairing_available(),
                         "Modern pairing requires the original explicitly trusted USB device")
        self.settle_mac_trust()
        _, info, _ = self._run("status")
        version = version_number(info["ProductVersion"])
        artifact.require(version_number("17.4") <= version < version_number("27"),
                         "Modern pairing is not enabled for this system version")
        destination = Path(destination).absolute()
        artifact.require(destination.suffix == ".plist" and not destination.exists()
                         and not destination.is_symlink(),
                         "Invalid modern pairing destination")
        helper = self.modern_pairing_helper()
        try:
            result = subprocess.run([str(helper), "--create", self.target_udid, str(destination)],
                                    capture_output=True, timeout=95, check=False)
            reply = json.loads(result.stdout) if len(result.stdout) <= 4096 else {}
        except (subprocess.TimeoutExpired, ValueError, OSError):
            raise ValueError("Modern pairing was not confirmed; no automatic retry") from None
        artifact.require(result.returncode == 0 and isinstance(reply, dict)
                         and all(reply.get(k) is True for k in (
                             "ok", "device_identity_verified", "remote_peer_identity_matched",
                             "pairing_created", "private_candidate_saved", "fresh_usb_pair_verify"))
                         and reply.get("existing_pairings_removed") is False
                         and reply.get("connection") == "usb"
                         and reply.get("model") == info["ProductType"]
                         and reply.get("os_version") == info["ProductVersion"],
                         "Modern pairing was not confirmed; no automatic retry")
        mode = destination.lstat()
        artifact.require(stat.S_ISREG(mode.st_mode) and 0 < mode.st_size <= 32768
                         and (sys.platform == "win32"
                              or (mode.st_uid == os.getuid() and mode.st_mode & 0o077 == 0)),
                         "Invalid private modern pairing record")

    def prepare_zag_pairing(self, identifier, destination):
        artifact.require(self.native_install_dev and self.target_transport == "usb"
                         and self.target_udid is not None and self.identity is not None
                         and identifier.casefold() == self.identity.casefold(),
                         "Dedicated pairing requires the original explicit USB device")
        self.settle_mac_trust()
        _, info, _ = self._run("status")
        version = version_number(info["ProductVersion"])
        artifact.require(version >= version_number("16.4") and version < version_number("17"),
                         "Dedicated pairing is only available on iOS 16.4–16.x")
        # The authenticated on-device request is the user's explicit consent.
        import uuid
        command = self._command("prepare-zag-pairing", str(Path(destination).absolute()),
                                str(uuid.uuid4()).upper(), str(uuid.uuid4()).upper(),
                                "CREATE-DEDICATED-ZAG-PAIRING")
        try:
            result = subprocess.run(command, capture_output=True, timeout=95, check=False)
        except subprocess.TimeoutExpired:
            raise ValueError("Dedicated pairing was not confirmed. Use manual pairing or retry.") from None
        artifact.require(result.returncode == 0 and result.stdout.strip() == b'{"prepared":true}',
                         "Dedicated pairing was not confirmed. Unlock the original device and retry.")
        info = Path(destination).lstat()
        artifact.require(stat.S_ISREG(info.st_mode) and 0 < info.st_size <= 32768
                         and (sys.platform == "win32" or
                              (info.st_mode & 0o077 == 0 and info.st_uid == os.getuid())),
                         "Invalid dedicated pairing record")

    def copy_from_app(self, identifier, bundle, remote, destination):
        return self._handoff("handoff-read", identifier, bundle, remote, destination)

    def copy_to_app(self, identifier, bundle, source, remote):
        return self._handoff("handoff-write", identifier, bundle, remote, source)



class CoreDevice:
    def __init__(self, scratch):
        self.scratch = scratch

    def run(self, stage, *args, timeout=180):
        report = self.scratch / "coredevice.json"
        report.unlink(missing_ok=True)
        result = subprocess.run(
            ["xcrun", "devicectl", *args, "--json-output", str(report)],
            capture_output=True, timeout=timeout,
        )
        if result.returncode:
            raise ValueError(f"{stage}: CoreDevice exited {result.returncode}. Check USB trust and Developer Mode.")
        try:
            data = json.loads(report.read_bytes())
            return data["result"]
        except (OSError, ValueError, KeyError) as error:
            raise ValueError(f"{stage}: CoreDevice did not return a usable structured result") from error

    def usb_device(self):
        result = self.run("USB discovery", "list", "devices")
        wired = [device for device in result["devices"]
                 if device.get("connectionProperties", {}).get("transportType") == "wired"]
        artifact.require(len(wired) == 1, "Connect and trust exactly one iPhone or iPad over USB")
        device = wired[0]
        connection = device["connectionProperties"]
        hardware = device.get("hardwareProperties", {})
        udid = hardware.get("udid", "")
        artifact.require(connection.get("pairingState") == "paired" and
                         hardware.get("platform") == "iOS" and
                         re.fullmatch(r"(?:[0-9a-fA-F]{40}|[0-9a-fA-F]{8}-[0-9a-fA-F]{16})", udid)
                         and device.get("identifier"), "USB device trust or hardware identity is unavailable")
        self.device_info = device
        return device["identifier"], udid

    def check_compatibility(self, info):
        os_version = self.device_info.get("deviceProperties", {}).get("osVersionNumber")
        artifact.require(version_number(os_version) >= version_number(info["MinimumOSVersion"]),
                         "Device iOS version is below the release minimum")
        families = info.get("UIDeviceFamily")
        if families is not None:
            product = self.device_info.get("hardwareProperties", {}).get("productType", "")
            family = 1 if product.startswith(("iPhone", "iPod")) else 2 if product.startswith("iPad") else None
            artifact.require(isinstance(families, list) and family is not None and family in families,
                             "Release does not support the connected device family")

    def apps(self, identifier):
        return self.run("Installed app inventory", "device", "info", "apps", "--device", identifier,
                        "--include-all-apps")["apps"]

    def install(self, identifier, path):
        self.run("Installation", "device", "install", "app", "--device", identifier, str(path))


    def launch_app(self, identifier, bundle):
        self.run("Open Signing Setup", "device", "process", "launch", "--device", identifier, bundle, timeout=15)

    def copy_from_app(self, identifier, bundle, remote, destination):
        self.run("Read the iPhone handoff request (prepare it in Zag Store first)", "device", "copy", "from",
                 "--device", identifier, "--domain-type", "appDataContainer", "--domain-identifier", bundle,
                 "--source", remote, "--destination", str(destination), timeout=10)

    def copy_to_app(self, identifier, bundle, source, remote):
        self.run("Deliver private signing setup message", "device", "copy", "to",
                 "--device", identifier, "--domain-type", "appDataContainer", "--domain-identifier", bundle,
                 "--source", str(source), "--destination", remote, timeout=15)


def version_number(value):
    artifact.require(isinstance(value, str) and re.fullmatch(r"[0-9]{1,9}(?:\.[0-9]{1,9}){0,3}", value),
                     "Invalid or unavailable version in device or release metadata")
    parts = tuple(map(int, value.split(".")))
    return parts + (0,) * (4 - len(parts))


def installed_app(device, target, expected):
    if isinstance(device, StandaloneUSB):
        return device.destination_app(target, expected)
    matches = [app for app in device.apps(target) if app.get("bundleIdentifier") == expected]
    artifact.require(len(matches) <= 1, "Destination inventory is ambiguous")
    return matches[0] if matches else None


def check_destination(installed, release, upgrade, *, replace_same_build=False):
    if not upgrade:
        artifact.require(installed is None, "Destination is already installed. Use --upgrade TEAM.")
        return
    artifact.require(installed is not None, "Upgrade destination is not installed")
    current = version_number(installed.get("version")), version_number(installed.get("bundleVersion"))
    candidate = version_number(release["version"]), version_number(release["build"])
    if replace_same_build:
        artifact.require(installed["version"] == release["version"] and installed["bundleVersion"] == release["build"],
                         "Local same-build replacement requires the exact installed version and build")
    else:
        artifact.require(candidate > current, "Signed release is not newer than the installed build")


def confirm_action(approve, message, expected, action):
    channel = getattr(approve, "__self__", None)
    if isinstance(channel, ui_protocol.Channel):
        return channel.confirm(message, expected, action)
    return approve(f"{message} Type {expected}: ")


def automatic_setup_consent(approve):
    channel = getattr(approve, "__self__", None)
    return isinstance(channel, ui_protocol.Channel) and getattr(channel, "automatic_setup_consent", False) is True


def automatic_install_confirmation(consent, *, installed, explicit_upgrade, replace_same_build):
    # Do not silently turn an Install action into an unrequested upgrade,
    # or approve a same-build replacement.
    return consent and not replace_same_build and (installed is None or explicit_upgrade)


def validate_and_install(signed, release, team, apple_root, scratch, device, target, udid, approve, certificate,
                         installed=None, check_authorization=releases.check_fresh, *, replace_same_build=False,
                         renewal_receipt=None, automatic_install=False):
    expected = artifact.mapped_bundle(team)
    evidence = artifact.validate(signed, team, udid, apple_root, expected_signer=certificate,
                                 **({"renewal_evidence": True} if renewal_receipt is not None else {}))
    artifact.require(evidence["bundle_identifier"] == expected and evidence["build"] == release["build"],
                     "Signed artifact differs from the authorized bundle or build")
    staged = scratch / "staged"
    with zipfile.ZipFile(signed) as archive:
        relative, info = artifact.main_bundle(archive)
        artifact.require(info.get("CFBundleShortVersionString") == release["version"]
                         and info.get("MinimumOSVersion") == release["minimum_os"],
                         "Signed artifact differs from the authorized version or minimum OS")
        if not isinstance(device, StandaloneUSB):
            # CoreDevice installs the extracted .app directory; native AFC
            # stages the intact Apple-signed IPA without rewriting its bytes.
            staged.mkdir()
            artifact.extract(archive, staged)
    check_destination(installed, release, installed is not None, replace_same_build=replace_same_build)
    label = f"{expected} {release['version']} ({release['build']})"
    if replace_same_build:
        confirmation = f"REPLACE {expected}"
        operation = "Re-sign and replace the exact installed build in place"
    else:
        confirmation = f"UPGRADE {expected}" if installed is not None else "INSTALL"
        operation = "Upgrade in place" if installed is not None else "Install as a separate app"
    check_authorization(release)
    native_receipt = None
    prior = None
    if isinstance(device, StandaloneUSB):
        # The signing validator has already passed. Independently verify the
        # exact signed IPA checksum, wired device, minimum iOS, and targeted
        # destination before asking the user to approve any device write.
        prior = ({"version": installed["version"], "build": installed["bundleVersion"]}
                 if installed is not None else None)
        native_receipt = device.preflight_signed(
            signed, release, team, apple_root, certificate,
            previous=prior, check_authorization=check_authorization)
    if not automatic_install or replace_same_build:
        artifact.require(confirm_action(approve, ui_protocol.t({
            "Re-sign and replace the exact installed build in place": "Re-sign and replace the exact installed build in place {0}?",
            "Upgrade in place": "Upgrade in place {0}?",
            "Install as a separate app": "Install as a separate app {0}?"}[operation], label), confirmation,
                                         "Replace" if replace_same_build else ("Upgrade" if installed is not None else "Install")) == confirmation,
                         "Installation cancelled")
    artifact.require(device.usb_device() == (target, udid), "The trusted USB device changed")
    device.check_compatibility(info)
    artifact.require(installed_app(device, target, expected) == installed,
                     "Destination inventory changed. Installation cancelled.")
    check_authorization(release)
    if isinstance(device, StandaloneUSB):
        device.install_signed_developer(
            target, signed, release, team, apple_root, certificate,
            previous=prior, check_authorization=check_authorization, earlier=native_receipt)
    else:
        device.install(target, staged / relative)
    observed = installed_app(device, target, expected)
    artifact.require(observed and observed.get("bundleVersion") == release["build"]
                     and observed.get("version") == release["version"],
                     "Installer returned success but inventory did not verify the app and build")
    result = {"installed_bundle": expected, "version": release["version"], "build": release["build"]}
    if replace_same_build:
        result["replaced_same_build"] = True
    if renewal_receipt is not None:
        try:
            renewal_receipt(result, evidence)
        except (OSError, ValueError, TypeError, KeyError, subprocess.SubprocessError):
            result["renewal_receipt_saved"] = False
    return result


def install_imported(source, expected_bundle, expected_version, expected_build, scratch, device, cache, approve, *, name=None, version=None, build=None, file_sharing=None, instance=None, remove_extensions=False):
    """Explicitly selected local IPA; never enters signed-channel or handoff paths."""
    artifact.require(isinstance(device, StandaloneUSB) and device.native_install_dev,
                     "Imported installation requires the native development GUI")
    channel = getattr(approve, "__self__", None)
    artifact.require(isinstance(channel, ui_protocol.Channel), "Imported installation requires interactive GUI")
    channel.progress("preflight")
    device.progress_callback = channel.installation_progress
    snapshot = scratch / "imported.ipa"
    staged = ipa_preview.stage_for_signing(source, snapshot, artifact)
    metadata, info = staged["metadata"], staged["info"]
    components = staged["components"]
    original = metadata["bundle"]
    artifact.require((original, metadata["version"], metadata["build"]) ==
                     (expected_bundle, expected_version, expected_build),
                     "IPA metadata changed after selection")
    source_bundle = original
    original = ipa_preview.configure_instance(staged, instance=instance, remove_extensions=remove_extensions)
    components = staged["components"]
    info = ipa_preview.apply_customization(staged, name=name, version=version, build=build, file_sharing=file_sharing)
    display_name = name if name is not None else metadata["name"]
    release = {"version": info.get("CFBundleShortVersionString"), "build": info.get("CFBundleVersion"),
               "minimum_os": info.get("MinimumOSVersion")}
    for value in release.values():
        version_number(value)
    target, udid = device.usb_device()
    device.check_compatibility(info)
    root = scratch / "apple-root.pem"
    desktop.prepare_profile_root(artifact, ROOT, root)
    t = ui_protocol.t
    artifact.require(confirm_action(approve, ui_protocol.join(
        t("Sign {0} ({1}) version {2} ({3}) with your Apple ID?", display_name, source_bundle, release['version'], release['build']),
        t("Separate instance: {0}.", instance) if instance is not None else None,
        "All application extensions will be removed; related features may stop working." if remove_extensions else None,
        t("Up to {0} app identifiers may be registered (including extensions).", len(components)),
        "The application name will be used for new App ID labels at Apple. "
        "Unsupported original capabilities may not work. "
        "Only install IPAs you trust."), "IMPORT-PROVISION", "Continue") == "IMPORT-PROVISION",
        "Installation cancelled")
    def check_snapshot(_):
        artifact.require(artifact.sha(snapshot) == staged["sha256"], "Selected IPA snapshot changed")
    import hashlib
    prior_app = None
    prior_receipt = None
    install_action = "Install"

    class ImportedProvisioning(desktop.Provisioning):
        def handle(self, message):
            result = super().handle(message)
            if message.get("event") == "team" and prior_receipt is not None:
                artifact.require(self.account_id == prior_receipt["account_id"] and self.team == prior_receipt["team"],
                                 "The installed application belongs to a different Apple ID or Personal Team")
                self.identity.expected_leaf = prior_receipt["signer_sha256"]
                artifact.require(self.identity.upgrade, "Existing app signing identity was not locked")
            return result

    def choose_team(teams):
        nonlocal prior_app, prior_receipt, install_action
        teams = [entry for entry in teams if isinstance(entry.get("id"), str) and artifact.TEAM.fullmatch(entry["id"])]
        artifact.require(teams, "Apple returned no matching Personal Team")
        if len(teams) == 1:
            team = teams[0]["id"]
        else:
            options = "\n".join(f"{index}. {json.dumps(entry['name'])} ({entry['id']})"
                                for index, entry in enumerate(teams, 1))
            choice = approve("Select your Personal Team by number, or Enter to cancel:\n" + options).strip()
            artifact.require(re.fullmatch(r"[0-9]{1,5}", choice) and 1 <= int(choice) <= len(teams), "Team selection cancelled")
            team = teams[int(choice) - 1]["id"]
        destination = ipa_preview.mapped_import_bundle(original, team)
        artifact.require(device.usb_device() == (target, udid), "The trusted USB device changed")
        prior_app = installed_app(device, target, destination)
        if prior_app is not None:
            raw = store.read(desktop.renewal_receipt_scope(udid, destination))
            artifact.require(raw is not None and len(raw) <= 65536,
                             "Existing application has no verified local signing receipt. Its data has been left untouched.")
            receipt = json.loads(raw)
            artifact.require(isinstance(receipt, dict) and receipt.get("schema") == 1
                             and receipt.get("device") == udid.casefold()
                             and receipt.get("bundle") == destination and receipt.get("team") == team
                             and receipt.get("account_id") == portal.account_id
                             and receipt.get("version") == prior_app["version"]
                             and receipt.get("build") == prior_app["bundleVersion"]
                             and isinstance(receipt.get("signer_sha256"), str)
                             and re.fullmatch(r"[a-f0-9]{64}", receipt["signer_sha256"]),
                             "Existing application signing receipt does not match the installed application or active account")
            current = version_number(prior_app["version"]), version_number(prior_app["bundleVersion"])
            candidate = version_number(release["version"]), version_number(release["build"])
            artifact.require(candidate >= current, "Imported application downgrade is not enabled")
            install_action = "Reinstall" if candidate == current else "Update"
            prior_receipt = receipt
            portal.upgrade = True
            artifact.require(confirm_action(approve, ui_protocol.t(
                ("Reinstall {0} in place? Installed: {1} ({2}); selected: {3} ({4}). No app will be uninstalled. "
                 "The original signing certificate must be reused.") if install_action == "Reinstall" else
                ("Update {0} in place? Installed: {1} ({2}); selected: {3} ({4}). No app will be uninstalled. "
                 "The original signing certificate must be reused."), display_name, prior_app['version'], prior_app['bundleVersion'],
                release['version'], release['build']), "IMPORT-REUSE", "Continue") == "IMPORT-REUSE",
                "Installation cancelled")
        check_snapshot(release)
        channel.progress("provisioning")
        return team
    auth, helper, openssl, anisette = cache.installer_tools(ROOT, native=True)
    store = desktop.credential_store(helper)
    portal = ImportedProvisioning(None, udid, store, openssl, choose_team, approve, anisette,
                                  components=components, imported_bundle=original, imported_name=display_name)
    channel.progress("authentication")
    team, identity, profiles = portal.run(auth)
    destination = ipa_preview.mapped_import_bundle(original, team)
    if prior_receipt is not None:
        artifact.require(hashlib.sha256(identity.certificate).hexdigest() == prior_receipt["signer_sha256"],
                         "The original signing certificate is not available; application data has been left untouched")
    channel.progress("signing")
    signed = desktop.sign(artifact, staged["app"], staged["relative"], team, udid, identity,
                          profiles, components, root, helper, scratch, imported_bundle=original)
    evidence = artifact.validate(signed, team, udid, root, expected_signer=identity.certificate,
                                 imported_destination=destination, imported_components=components, renewal_evidence=True)
    artifact.require(evidence["bundle_identifier"] == destination and evidence["build"] == release["build"],
                     "Signed imported identity mismatch")
    channel.progress("installation")
    previous = ({"version": prior_app["version"], "build": prior_app["bundleVersion"]}
                if prior_app is not None else None)
    earlier = device.preflight_signed(signed, release, team, root, identity.certificate,
                                       previous=previous, check_authorization=check_snapshot, imported_bundle=original)
    artifact.require(earlier["sha256"] == evidence["sha256"], "Signed imported IPA changed after component verification")
    prompt = (ui_protocol.t("Install {0} as a separate application?", display_name) if previous is None else
              ui_protocol.t("Reinstall {0} in place without uninstalling the existing application?" if install_action == "Reinstall"
                            else "Update {0} in place without uninstalling the existing application?", display_name))
    confirmation = "IMPORT-INSTALL" if previous is None else "IMPORT-" + install_action.upper()
    artifact.require(confirm_action(approve, prompt, confirmation, install_action) == confirmation,
                     "Installation cancelled")
    artifact.require(device.usb_device() == (target, udid), "The trusted USB device changed")
    device.check_compatibility(info)
    artifact.require(installed_app(device, target, destination) == prior_app,
                     "Destination inventory changed. Installation cancelled.")
    device.install_signed_developer(target, signed, release, team, root, identity.certificate,
                                   previous=previous, check_authorization=check_snapshot, earlier=earlier, imported_bundle=original)
    observed = installed_app(device, target, destination)
    artifact.require(observed and observed["version"] == release["version"]
                     and observed["bundleVersion"] == release["build"], "Imported installation readback failed")
    result = {"installed_bundle": destination, "version": release["version"], "build": release["build"],
              "imported_application": True}
    try:
        desktop.save_renewal_receipt(store, portal, result, evidence)
    except (OSError, ValueError, TypeError, KeyError, subprocess.SubprocessError):
        result["renewal_receipt_saved"] = False
    return result



# BEGIN ZAG LOADER ANALYTICS
def _zag_analytics_event(event, operation, release):
    try:
        import json
        import os
        import re
        import tempfile
        import uuid
        from pathlib import Path

        prefix = "ZAG_LOADER_ANALYTICS_"

        directory = os.environ.get(prefix + "QUEUE", "")
        client = os.environ.get(prefix + "CLIENT", "")

        if not directory or not re.fullmatch(
            r"[a-f0-9]{32}", client
        ):
            return

        if event not in ("ipa_download", "ipa_installed"):
            return

        queue = Path(directory)

        if not queue.is_dir():
            return

        if sum(1 for _ in queue.glob("*.json")) >= 512:
            return

        payload = {
            "event": event,
            "client_id": client,
            "operation_id": operation,
            "signing_method": "free_apple_id",
            "loader_version": os.environ.get(prefix + "VERSION", ""),
            "loader_build": os.environ.get(prefix + "BUILD", ""),
            "store_version": str(release.get("version", "")),
            "macos_version": os.environ.get(prefix + "MACOS", ""),
            "architecture": os.environ.get(prefix + "ARCH", ""),
        }

        temporary = None

        try:
            with tempfile.NamedTemporaryFile(
                mode="w",
                dir=queue,
                prefix=".pending-",
                delete=False
            ) as stream:
                temporary = Path(stream.name)
                json.dump(payload, stream, separators=(",", ":"))

            os.replace(
                temporary,
                queue / (uuid.uuid4().hex + ".json")
            )

        finally:
            if temporary is not None:
                temporary.unlink(missing_ok=True)

    except Exception:
        # Analytics failures cannot fail an installation.
        pass
# END ZAG LOADER ANALYTICS


def install_release(release, release_helper, apple_root, endpoint, upgrade_team, scratch, device, cache, approve=input,
                    *, defer_setup=False, containers_selected=False):
    local_source = scratch / "official.ipa"
    channel = getattr(approve, "__self__", None)
    if isinstance(channel, ui_protocol.Channel):
        channel.progress("preflight")
    releases.acquire(artifact, release, release_helper, local_source)
    analytics_operation = __import__("uuid").uuid4().hex
    _zag_analytics_event("ipa_download", analytics_operation, release)
    result = install_verified(release, local_source, apple_root, endpoint, upgrade_team, scratch, device, cache,
                            approve, releases.check_fresh, defer_setup=defer_setup,
                            containers_selected=containers_selected)
    if isinstance(result, dict) and result.get("installed_bundle"):
        _zag_analytics_event("ipa_installed", analytics_operation, release)
    return result


def install_verified(release, local_source, apple_root, endpoint, upgrade_team, scratch, device, cache,
                     approve, check_authorization, *, replace_same_build=False, defer_setup=False,
                     account_bootstrap_dev=False, fresh_local=False, local_gui=False, containers_selected=False):
    channel = getattr(approve, "__self__", None)
    setup_consent = automatic_setup_consent(approve) and isinstance(device, StandaloneUSB) and device.target_transport == "usb"
    def progress(stage):
        if isinstance(channel, ui_protocol.Channel):
            channel.progress(stage)
    progress("preflight")
    if isinstance(channel, ui_protocol.Channel) and isinstance(device, StandaloneUSB):
        device.progress_callback = channel.installation_progress
    artifact.require(not fresh_local or (account_bootstrap_dev and upgrade_team is not None and not replace_same_build
                     and (upgrade_team == LOCAL_UPGRADE_TEAM or
                          (isinstance(device, StandaloneUSB) and device.native_install_dev
                           and device.target_udid is not None and device.target_transport == "usb"))),
                     "Fresh local installation requires an exact Personal Team and targeted wired device")
    artifact.require(not replace_same_build or upgrade_team == LOCAL_UPGRADE_TEAM,
                     "Same-build replacement is restricted to the experimental Personal Team copy")
    endpoint = desktop.provider_origin(endpoint) if endpoint else None
    if upgrade_team is not None:
        artifact.mapped_bundle(upgrade_team)
    root = scratch / "apple-root.pem"
    desktop.prepare_profile_root(artifact, ROOT, root, apple_root)

    unsigned = scratch / "unsigned"
    unsigned.mkdir()
    with zipfile.ZipFile(local_source) as archive:
        relative, info = artifact.main_bundle(archive)
        artifact.extract(archive, unsigned)
    app = unsigned / relative
    components = desktop.signing_components(app, artifact.ORIGINAL)
    runtime_group = desktop.runtime_components(components)
    artifact.require(not runtime_group or endpoint is None,
                     "Zag Containers requires native Apple authentication for App Group provisioning")
    target, udid = device.usb_device()
    device.check_compatibility(info)
    # A local account-transfer upgrade may resolve its exact team from
    # Apple's authenticated team list, not an incomplete general device scan.
    local_team_discovery = account_bootstrap_dev and upgrade_team is None
    artifact.require(not local_team_discovery or (not fresh_local and not replace_same_build
                     and isinstance(device, StandaloneUSB) and device.native_install_dev
                     and device.target_udid is not None and device.target_transport == "usb"),
                     "Automatic local team discovery requires a targeted wired upgrade")
    upgrade = (upgrade_team is not None or local_team_discovery) and not fresh_local
    installed = None
    if (upgrade and not local_team_discovery) or fresh_local:
        installed = installed_app(device, target, artifact.mapped_bundle(upgrade_team))
        check_destination(installed, release, upgrade, replace_same_build=replace_same_build)

    transfer_code = None
    auto_upgrade = defer_setup and upgrade_team is None and not fresh_local and not local_team_discovery

    def verify_installed_signer(team, current):
        nonlocal transfer_code
        wired_gui = (isinstance(device, StandaloneUSB) and device.target_transport == "usb"
                     and isinstance(channel, ui_protocol.Channel) and endpoint is None)
        if sys.platform == "darwin" and isinstance(store, desktop.BrokerStore):
            # Ordinary upgrades on this Mac never initiate signing-identity
            # transfer. Read only this destination's existing local receipts.
            eligible = wired_gui and isinstance(cache, desktop.PrecompiledCache) and not account_bootstrap_dev
            portal.verified_local_leaf = handoff.local_installed_signer_receipt(
                store, udid, team, portal.account_id, current,
                quiet_read=(lambda item: desktop.read_legacy_local_quiet(helper, item, 65536)) if eligible else None,
                confirm_read=(lambda item: desktop.read_legacy_install_receipt_once(helper, item, approve)) if eligible else None)
            return
        def ask_code():
            return channel.ask(
                "No signing receipt was found on this PC. In the installed Zag Store, select Prepare Signing Identity Transfer. "
                "Keep that screen open and enter its 24-character verification code. You will need the original signing key. "
                "Cancel if the app cannot prepare a transfer.", secret=True)
        expected, transfer_code = handoff.installed_signer_receipt(
            store, device, target, udid, team, portal.account_id, scratch,
            ask_code if wired_gui and sys.platform == "win32" else None)
        if transfer_code is not None:
            portal.verified_transfer_leaf = expected

    def choose_team(teams):
        nonlocal installed, upgrade, replace_same_build, transfer_code
        teams = [team for team in teams if isinstance(team["id"], str) and artifact.TEAM.fullmatch(team["id"])
                 and (upgrade_team is None or team["id"] == upgrade_team)]
        artifact.require(teams, "Apple returned no matching Personal Team")
        if len(teams) == 1:
            team = teams[0]["id"]
            print(f"Selected Personal Team: {json.dumps(teams[0]['name'])} ({team})", flush=True)
        else:
            options = "\n".join(f"{index}. {json.dumps(entry['name'])} ({entry['id']})"
                                for index, entry in enumerate(teams, 1))
            choice = approve("Select your Personal Team by number, or Enter to cancel:\n" + options).strip()
            artifact.require(re.fullmatch(r"[0-9]{1,5}", choice) and 1 <= int(choice) <= len(teams),
                             "Team selection cancelled")
            team = teams[int(choice) - 1]["id"]
        artifact.require(device.usb_device() == (target, udid), "The trusted USB device changed")
        current = installed_app(device, target, artifact.mapped_bundle(team))
        if local_team_discovery:
            # Targeted lookup must affirmatively identify a newer upgrade's
            # existing destination. Missing inventory never permits a fresh install.
            check_destination(current, release, True)
            installed = current
        preparation_message = None
        if auto_upgrade and current is not None:
            # Official GUI recovery is limited to the exact signed release
            # and requires a saved signer receipt for this device and team.
            same_build = (current.get("version") == release["version"]
                          and current.get("bundleVersion") == release["build"])
            check_destination(current, release, True, replace_same_build=same_build)
            verify_installed_signer(team, current)
            if same_build:
                preparation_message = (
                    f"Prepare an in-place replacement of {artifact.mapped_bundle(team)} "
                    "using its original signing identity? "
                    "This authorises Apple provisioning for the existing Personal Team. "
                    "The app will not be uninstalled."
                )
                replace_same_build = True
            else:
                preparation_message = (
                    f"Prepare an in-place upgrade of {artifact.mapped_bundle(team)} "
                    "using its existing signing identity? "
                    "This authorises Apple provisioning for the existing Personal Team."
                )
            installed = current
            upgrade = True
            portal.upgrade = True
        check_destination(current, release, upgrade, replace_same_build=replace_same_build)
        # Explicit official GUI upgrades can encounter the same earlier receipt.
        # Local developer/account-bootstrap paths retain their old requirements.
        if (not auto_upgrade and upgrade and defer_setup and not account_bootstrap_dev
                and sys.platform == "darwin" and isinstance(store, desktop.BrokerStore)):
            verify_installed_signer(team, current)
        if account_bootstrap_dev and (upgrade or (fresh_local and team != LOCAL_UPGRADE_TEAM)):
            receipt = store.read(desktop.scope("installed-leaf", udid.casefold(), team))
            artifact.require(receipt is not None and re.fullmatch(rb"[0-9a-f]{64}", receipt),
                             "Original signing receipt unavailable. In-place recovery is blocked.")
        artifact.require(current == installed, "Destination inventory changed before provisioning")
        check_authorization(release)
        # The selected GUI install already authorises ordinary provisioning.
        # An unexpected existing installation still needs its original prompt.
        if not setup_consent or preparation_message is not None:
            preparation_message = preparation_message or (
                ui_protocol.t("Use {0} as your Personal Team and allow Apple provisioning?", team)
            )
            artifact.require(
                confirm_action(approve, preparation_message, "PROVISION", "Continue") == "PROVISION",
                "Apple provisioning cancelled",
            )
        progress("provisioning")
        return team

    auth, helper, openssl, anisette = cache.installer_tools(ROOT, native=endpoint is None)
    store = desktop.credential_store(helper)
    # The official artifact has been verified, and its actual component layout
    # must match the user's explicit Containers selection. Require a targeted
    # bundled GUI installation; keep CLI and unpublished candidate consent.
    runtime_group_authorized = (
        containers_selected is True and runtime_group and defer_setup
        and not account_bootstrap_dev and not local_gui and endpoint is None
        and isinstance(channel, ui_protocol.Channel)
        and isinstance(device, StandaloneUSB) and device.native_install_dev
        and device.target_udid is not None
        and device.target_transport in ("usb", "network")
    )
    portal = desktop.Provisioning(endpoint, udid, store, openssl, choose_team, approve, anisette, upgrade or fresh_local,
                                  components, runtime_group=runtime_group,
                                  runtime_group_authorized=runtime_group_authorized)
    if (sys.platform == "darwin" and isinstance(store, desktop.BrokerStore)
            and isinstance(cache, desktop.PrecompiledCache) and endpoint is None and defer_setup
            and isinstance(device, StandaloneUSB) and device.target_transport == "usb"
            and isinstance(channel, ui_protocol.Channel) and not account_bootstrap_dev):
        # Explicit, one-record migration only. No direct Keychain fallback in
        # normal operations. Identity verifies the recovered key against the
        # original installed leaf before the broker writes any vault record.
        portal.legacy_signing_key_reader = lambda item: desktop.read_legacy_signing_key_once(helper, item, approve)
        portal.quiet_legacy_signing_key_reader = lambda item: desktop.read_legacy_local_quiet(helper, item)
    # Offer portability for capable official releases, including verified
    # in-place upgrades. The receiving app validates an empty account library,
    # the exact installed signer, Personal Team and portable session.
    # Report capability from the actual verified IPA, not the desktop build.
    if isinstance(channel, ui_protocol.Channel):
        channel.setup_capabilities(info.get("ZagAutomaticSigningSetup") is True,
                                   info.get("ZagDesktopAccountBootstrap") is True)
    wired_setup_required = (sys.platform == "win32" and isinstance(device, StandaloneUSB)
                            and device.target_transport != "usb")
    account_bootstrap = (not wired_setup_required and (defer_setup or account_bootstrap_dev)
                         and endpoint is None and anisette is not None
                         and info.get("ZagAutomaticSigningSetup") is True
                         and info.get("ZagDesktopAccountBootstrap") is True)
    artifact.require(not account_bootstrap_dev or account_bootstrap,
                     "Local candidate does not advertise experimental account bootstrap")
    if account_bootstrap:
        if not setup_consent:
            artifact.require(confirm_action(approve, ui_protocol.join(
                "Use the Apple ID from this Mac in Zag Store if its account library is empty?",
                "Only its developer session and signing identity will be transferred privately over the selected trusted connection."),
                "ACCOUNT", "Continue") == "ACCOUNT", "Apple ID transfer cancelled")
        portal.account_bootstrap = True
    progress("authentication")
    team, identity, profiles = portal.run(auth)
    progress("signing")
    if transfer_code is not None:
        original_authorization = check_authorization

        def check_authorization(candidate):
            original_authorization(candidate)
            expected = handoff.verified_transfer_leaf(device, target, udid, team, portal.account_id, transfer_code, scratch)
            artifact.require(expected == portal.verified_transfer_leaf == hashlib.sha256(identity.certificate).hexdigest(),
                             "Invalid signing recovery request")

        check_authorization(release)
    signed = desktop.sign(artifact, app, relative, team, udid, identity, profiles, components, root, helper, scratch, runtime_group=runtime_group)
    progress("installation")
    result = validate_and_install(signed, release, team, root, scratch, device, target, udid,
                                  approve, identity.certificate, installed, check_authorization,
                                  replace_same_build=replace_same_build,
                                  automatic_install=automatic_install_confirmation(setup_consent, installed=installed,
                                      explicit_upgrade=upgrade_team is not None, replace_same_build=replace_same_build),
                                  renewal_receipt=lambda result, evidence: desktop.save_renewal_receipt(store, portal, result, evidence))
    try:
        store.write(portal.receipt_item, hashlib.sha256(identity.certificate).hexdigest().encode("ascii"))
        if info.get("ZagAutomaticSigningSetup") is True:
            handoff.save_receipt(store, udid, team, identity.key_item, identity.certificate, result,
                                 account_id=portal.account_id)
    except (OSError, ValueError, subprocess.SubprocessError):
        result["signing_receipt_saved"] = False
    if defer_setup and info.get("ZagAutomaticSigningSetup") is not True:
        result["signing_setup"] = "unsupported"
    if info.get("ZagAutomaticSigningSetup") is True:
        if wired_setup_required:
            result["signing_setup"] = "requires_usb"
            return result
        if defer_setup and not setup_consent and not (account_bootstrap and portal.account_credential):
            portal.account_credential = None
            result["signing_setup"] = "incomplete"
            print("Installation verified. Use Resume Signing Setup when ready; no pairing changes have been requested.", flush=True)
            return result
        progress("handoff")
        print(f"Installed {result['installed_bundle']}. Starting Signing Setup.", flush=True)
        try:
            observed = installed_app(device, target, result["installed_bundle"])
            artifact.require(observed and observed.get("version") == result["version"]
                             and observed.get("bundleVersion") == result["build"], "The installed Personal Team copy changed")
            result.update(handoff.automatic(ROOT, cache, scratch, device, target, udid, team, identity.key_item,
                                            identity.certificate, identity.key, openssl, observed,
                                            account_credential=portal.account_credential if account_bootstrap else None,
                                            account_id=portal.account_id,
                                            automatic_setup=setup_consent,
                                            phase_changed=channel.handoff_phase if isinstance(channel, ui_protocol.Channel) else lambda _: None))
        except (OSError, ValueError, subprocess.SubprocessError) as error:
            print(f"Signing Setup is incomplete. {error if type(error) in (ValueError, ui_protocol.PromptCancelled) else 'Check USB and retry.'}", file=sys.stderr)
            result["signing_setup"] = "incomplete"
        finally:
            portal.account_credential = None
    return result


def stage_local_candidate(source, candidate, expected_sha, version, build):
    expected_sha = expected_sha.strip()
    artifact.require(re.fullmatch(r"[0-9a-fA-F]{64}", expected_sha), "Supply a 64-digit SHA-256")
    version_number(version)
    version_number(build)
    digest = hashlib.sha256()
    if sys.platform == "win32":
        from windows_files import open_regular_input
        stream = open_regular_input(source)
    else:
        fd = os.open(source, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        stream = os.fdopen(fd, "rb")
    with stream:
        info = os.fstat(stream.fileno())
        artifact.require(stat.S_ISREG(info.st_mode) and 0 < info.st_size <= releases.MAX_IPA,
                         "Local candidate must be a nonempty regular IPA within the size limit")
        size = 0
        with candidate.open("xb") as output:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                size += len(chunk)
                artifact.require(size <= releases.MAX_IPA, "Local candidate exceeded the size limit")
                digest.update(chunk)
                output.write(chunk)
    artifact.require(digest.hexdigest() == expected_sha.lower(), "Local candidate SHA-256 does not match")
    with zipfile.ZipFile(candidate) as archive:
        relative, info = artifact.main_bundle(archive)
        artifact.require(info.get("CFBundleIdentifier") == artifact.ORIGINAL
                         and info.get("CFBundleShortVersionString") == version
                         and info.get("CFBundleVersion") == build,
                         "Local candidate bundle identifier, version or build does not match")
        artifact.require(not any(name.startswith(str(relative) + "/") and name.endswith("/embedded.mobileprovision")
                                 for name in archive.namelist()),
                         "Local candidate must not contain a provisioning profile")
        minimum_os = info.get("MinimumOSVersion")
        version_number(minimum_os)
    return {"version": version, "build": build, "minimum_os": minimum_os, "sha256": expected_sha.lower()}


def upgrade_local_candidate(source, sha256, version, build, apple_root, scratch, device, cache, approve=input,
                            *, replace_same_build=False, account_bootstrap_dev=False, fresh_local=False,
                            team=LOCAL_UPGRADE_TEAM):
    if team is not None:
        artifact.mapped_bundle(team)
    artifact.require(team == LOCAL_UPGRADE_TEAM or (account_bootstrap_dev and not replace_same_build
                     and (not fresh_local or team is not None)
                     and isinstance(device, StandaloneUSB) and device.target_udid is not None
                     and device.target_transport == "usb"),
                     "Local account transfer on another team requires an explicitly selected wired device and exact team for a fresh install")
    artifact.require(not fresh_local or account_bootstrap_dev, "Fresh local installation requires account bootstrap opt-in")
    artifact.require(not account_bootstrap_dev or
                     (isinstance(device, StandaloneUSB) and device.native_install_dev and not replace_same_build),
                     "Account bootstrap testing requires a newer local candidate and native developer USB")
    candidate = scratch / "local-candidate.ipa"
    release = stage_local_candidate(source, candidate, sha256, version, build)

    def check_digest(authorized):
        artifact.require(artifact.sha(candidate) == authorized["sha256"], "Local candidate changed after verification")

    return install_verified(release, candidate, apple_root, None, team,
                            scratch, device, cache, approve, check_digest, replace_same_build=replace_same_build,
                            account_bootstrap_dev=account_bootstrap_dev, fresh_local=fresh_local)


def install_local_gui(source, sha256, version, build, scratch, device, cache, approve, edition=None):
    """Unpublished Zag Store candidate; retain the official signing/setup flow."""
    artifact.require(isinstance(device, StandaloneUSB)
                     and device.native_install_dev
                     and device.target_udid is not None
                     and device.target_transport == "usb",
                     "Local Zag Store installation requires a selected wired device")

    channel = getattr(approve, "__self__", None)
    artifact.require(isinstance(channel, ui_protocol.Channel),
                     "Local candidate installation requires interactive GUI")
    channel.progress("preflight")

    candidate = scratch / "local-candidate.ipa"
    official = None
    if sha256 == "official":
        official, _ = releases.discover(ROOT, cache, channel="beta", edition=releases.edition_suffix(edition))
        sha256 = official["sha256"]
    release = stage_local_candidate(source, candidate, sha256, version, build)
    if official is not None:
        release = releases.verify_local_release(official, candidate, artifact, version, build,
                                                releases.edition_suffix(edition))

    with zipfile.ZipFile(candidate) as archive:
        _, info = artifact.main_bundle(archive)
        artifact.require(info.get("ZagAutomaticSigningSetup") is True
                         and info.get("ZagDesktopAccountBootstrap") is True,
                         "Local candidate lacks the required Signing Setup capabilities")
        # The chosen configuration must be the file's own: never install
        # Containers when Standard was chosen, or the reverse.
        if edition is not None:
            relative, _ = artifact.main_bundle(archive)
            try:
                releases.check_layout(archive, relative, releases.edition_suffix(edition))
            except ValueError:
                raise ValueError("The selected IPA is not the " + ("Containers" if edition == "containers" else "Standard")
                                 + " configuration. Choose the matching file, or change Include Zag Containers.") from None

    if official is None:
        artifact.require(confirm_action(
        approve,
        ui_protocol.t("Use unpublished Zag Store {0} (Build {1})? "
                      "The selected file matches its supplied SHA-256 and application metadata. "
                      "This is a local testing build, not an authenticated official release. "
                      "This does not change the official release channels.", version, build),
        "LOCAL-BUILD", "Continue") == "LOCAL-BUILD",
        "Local candidate installation cancelled")

    def check_digest(authorized):
        if official is not None:
            releases.check_fresh(authorized)
        artifact.require(artifact.sha(candidate) == authorized["sha256"],
                         "Local candidate changed after verification")

    return install_verified(
        release, candidate, None, None, None,
        scratch, device, cache, approve, check_digest,
        defer_setup=True, local_gui=True)


def native_gui_helper(args):
    """Only the explicitly opted-in, bundled development GUI may use writes."""
    artifact.require(args.ui_pipe and args.usb_transport == "standalone"
                     and args.mode in ("install", "setup", "install-imported", "install-local-candidate")
                     and not args.native_install_dev and args.native_dev_helper is None,
                     "Native GUI developer mode requires bundled standalone install or setup")
    windows = sys.platform == "win32"
    if args.mode == "install-local-candidate":
        if windows:
            # The dedicated GUI action explicitly authorises this private workflow.
            # Retain all packaged helper, device binding, artifact and signer checks.
            artifact.require(getattr(args, "automatic_setup_consent", False) is True
                             and args.target_transport == "usb" and args.target_udid is not None,
                             "Windows Local Zag Store requires an explicitly selected USB device and setup consent")
        else:
            info_path = ROOT.parent.parent / "Info.plist"
            artifact.require(info_path.is_file(),
                             "Local candidate capability unavailable")
            with info_path.open("rb") as stream:
                info = plistlib.load(stream)
            artifact.require(info.get("ZagLocalCandidateDevelopment") is True
                             and info.get("ZagNativeInstallDevelopment") is True
                             and info.get("ZagEngineBundled") is True
                             and args.target_transport == "usb",
                             "Local candidate development mode is disabled")
    if windows:
        artifact.require(args.mode in ("install", "install-imported", "setup", "install-local-candidate")
                         and valid_target_transport(args.target_transport)
                         and (args.mode not in ("setup", "install-local-candidate") or args.target_transport == "usb")
                         and args.target_udid is not None,
                         "Select a trusted device. Signing setup requires USB.")
    expected = ROOT / "helpers"
    artifact.require(args.precompiled_helpers == expected and not expected.is_symlink(),
                     "Native GUI developer mode requires its bundled helpers")
    helper = expected / ("zag-usb.exe" if windows else "zag-usb")
    StandaloneUSB(ROOT, helper)  # Check ownership, permissions and executable type.
    result = subprocess.run([str(helper), "capabilities"], capture_output=True, timeout=10)
    artifact.require(result.returncode == 0 and len(result.stdout) <= 4096,
                     "Bundled native USB capability check failed")
    artifact.require(json.loads(result.stdout) == {"native_install_dev": True},
                     "Bundled native USB installation is not enabled")
    return helper


def list_account_app_ids(cache, approve, *, authentication_only=False, certificates_only=False,
                         certificate_import_scope=None, certificate_export=None, certificate_revoke=None, repair_profile=False):
    """Read-only inventory, independent of any attached device or IPA."""
    def choose_team(teams):
        teams = [row for row in teams if isinstance(row.get("id"), str) and artifact.TEAM.fullmatch(row["id"])]
        artifact.require(teams, "Apple returned no eligible Personal Team")
        if len(teams) == 1:
            return teams[0]["id"]
        choices = "\n".join(f"{i}. {json.dumps(row['name'])} ({row['id']})" for i, row in enumerate(teams, 1))
        choice = approve("Select Personal Team by number:\n" + choices).strip()
        artifact.require(re.fullmatch(r"[0-9]{1,5}", choice) and 1 <= int(choice) <= len(teams), "Team selection cancelled")
        return teams[int(choice) - 1]["id"]
    auth, signer, openssl, anisette = cache.installer_tools(ROOT, native=True)
    portal = desktop.AppIDInventory(desktop.credential_store(signer), openssl, choose_team, approve, anisette,
                                    authentication_only=authentication_only, certificates_only=certificates_only,
                                    certificate_import_scope=certificate_import_scope, certificate_export=certificate_export,
                                    certificate_revoke=certificate_revoke, repair_profile=repair_profile)
    inventory = portal.run(auth)
    return inventory, portal.email, portal.team


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ui-pipe", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--automatic-setup-consent", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--precompiled-helpers", type=Path, metavar="DIRECTORY",
                        help=argparse.SUPPRESS)
    parser.add_argument("--usb-transport", choices=("coredevice", "standalone"),
                        default="coredevice", help=argparse.SUPPRESS)
    parser.add_argument("--native-install-dev", action="store_true",
                        help=argparse.SUPPRESS)
    parser.add_argument("--native-dev-helper", type=Path, help=argparse.SUPPRESS)
    parser.add_argument("--native-gui-dev", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--target-udid", help=argparse.SUPPRESS)
    parser.add_argument("--target-transport", type=lambda value: value if valid_target_transport(value) else parser.error("Invalid device transport"), help=argparse.SUPPRESS)
    modes = parser.add_subparsers(dest="mode", required=True)
    modes.add_parser("app-ids", help="Read-only Apple Personal Team App ID inventory")
    certificates = modes.add_parser("certificates", help="Apple Personal Team development certificate inventory")
    certificates.add_argument("--import-account")
    certificates.add_argument("--import-team")
    certificates.add_argument("--export-fingerprint")
    certificates.add_argument("--export-path")
    certificates.add_argument("--revoke-fingerprint")
    signin = modes.add_parser("sign-in", help="Authenticate an Apple ID without inventory or installation")
    signin.add_argument("--repair-profile", action="store_true", help=argparse.SUPPRESS)
    signout = modes.add_parser("sign-out", help="Remove the locally stored developer session only")
    signout.add_argument("--account", required=True)
    recover = modes.add_parser("adi-recover", help="Windows: archive one Apple ID's local ADI profile so the next sign-in provisions a new one")
    recover.add_argument("--account", required=True)
    status = modes.add_parser("session-status", help="Read local session display metadata only")
    status.add_argument("--account", action="append", required=True)
    prepare = modes.add_parser("prepare", help="Download and verify the latest authorized release")
    prepare.add_argument("destination", type=Path)
    install = modes.add_parser("install", help="Provision, sign, validate and install the latest authorized release")
    install.add_argument("--apple-root", type=Path, help="Optional PEM copy of the pinned Apple Root CA")
    install.add_argument("--upgrade", metavar="TEAM", help="Require an existing copy for this Personal Team")
    imported = modes.add_parser("install-imported", help=argparse.SUPPRESS)
    imported.add_argument("ipa", type=Path)
    imported.add_argument("--bundle", required=True)
    imported.add_argument("--version", required=True)
    imported.add_argument("--build", required=True)
    imported.add_argument("--display-name")
    imported.add_argument("--custom-version")
    imported.add_argument("--custom-build")
    imported.add_argument("--file-sharing", choices=("enabled", "disabled"))
    imported.add_argument("--instance")
    imported.add_argument("--remove-extensions", action="store_true")
    local_gui = modes.add_parser("install-local-candidate", help=argparse.SUPPRESS)
    local_gui.add_argument("ipa", type=Path)
    local_gui.add_argument("--sha256", required=True)
    local_gui.add_argument("--version", required=True)
    local_gui.add_argument("--build", required=True)
    local_gui.add_argument("--edition", choices=("standard", "containers"),
                           help="Configuration the local IPA must be (its extensions are checked)")
    local = modes.add_parser("upgrade-local-candidate", help="Developer-only upgrade of the experimental Personal Team copy")
    local.add_argument("ipa", type=Path)
    local.add_argument("--sha256", required=True, help="Expected SHA-256 obtained independently of the IPA")
    local.add_argument("--version", required=True)
    local.add_argument("--build", required=True)
    local.add_argument("--replace-same-build", action="store_true",
                       help="Explicitly replace the experimental copy at the exact installed version and build")
    local.add_argument("--apple-root", type=Path, help="Optional PEM copy of the pinned Apple Root CA")
    local.add_argument("--fresh-install", action="store_true", help="Require the exact Personal Team copy to be absent; reuse its existing signing identity")
    local.add_argument("--team", default=LOCAL_UPGRADE_TEAM,
                       help="Exact original Personal Team, or auto to resolve the authenticated team for a targeted wired upgrade")
    local.add_argument("--account-bootstrap-dev", action="store_true",
                       help="Test Apple ID bootstrap on the exact experimental copy over native developer USB")
    setup = modes.add_parser("setup", help="Retry automatic signing setup without reinstalling")
    setup.add_argument("--team", required=True)
    recovery = modes.add_parser("handoff", help="Send the existing signing identity to an installed Personal Team copy")
    recovery.add_argument("--team", required=True)
    for mode in (prepare, install):
        mode.add_argument("--channel", choices=("stable", "beta", "nightly"), default="beta")
        mode.add_argument("--expect-tag", help="Require this exact release tag in the signed channel")
        mode.add_argument("--edition", choices=("standard", "containers", "vpn", "containers-vpn"),
                          help="Release configuration (default Standard; required when upgrading)")
    args = parser.parse_args()
    channel = None
    edition = ""
    try:
        windows = sys.platform == "win32"
        artifact.require(sys.platform == "darwin" or windows, "Use macOS or Windows")
        if windows:
            artifact.require(args.mode in ("sign-in", "sign-out", "adi-recover", "session-status", "app-ids",
                                          "certificates", "install", "install-imported", "setup", "install-local-candidate"),
                             "This Windows engine build does not support this operation")
            artifact.require(args.mode not in ("install", "install-imported", "setup", "install-local-candidate") or args.native_gui_dev,
                             "Windows installation requires the bundled development device transport")
            artifact.require(args.precompiled_helpers is not None and
                             (args.ui_pipe or args.mode == "session-status"),
                             "Windows account operations require packaged helpers and the private pipe")
        if args.mode == "session-status":
            artifact.require(not args.ui_pipe and args.precompiled_helpers is not None
                             and 0 < len(args.account) <= 32,
                             "Session status requires packaged helpers and explicit accounts")
            signer = None
            if not windows:
                cache = desktop.PrecompiledCache(args.precompiled_helpers)
                signer, _ = cache.signer_tools(ROOT)
            store = desktop.credential_store(signer)
            print(json.dumps([desktop.local_session_status(store, email.strip()) for email in args.account]))
            return 0
        if args.ui_pipe:
            artifact.require(args.mode in ("install", "app-ids", "certificates", "sign-in", "sign-out")
                             or (args.mode == "adi-recover" and windows) or (args.mode in ("setup", "install-imported", "install-local-candidate") and args.native_gui_dev),
                             "Graphical transport only supports official installation or native setup recovery")
            channel = ui_protocol.Channel()
            channel.cancelled = ui_protocol.cancel_message(args.mode)
            channel.persistent_sessions = True
            desktop.secret = lambda prompt: channel.ask(prompt, secret=True)
            approve = channel.ask
            # macOS Keychain permission is explained in the app before macOS asks.
            desktop.KEYCHAIN_APPROVE = approve
        else:
            artifact.require(args.mode != "sign-in", "Account sign-in requires the private graphical transport")
            artifact.require(args.mode == "prepare" or sys.stdin.isatty(), "Use interactive macOS Terminal")
            approve = input
        # In standalone preview, no Apple sign-in, certificate issuance, profile
        # registration or download may begin while device writes are disabled.
        local_account_dev = args.mode == "upgrade-local-candidate" and args.account_bootstrap_dev
        developer_native = (
            args.usb_transport == "standalone" and args.native_install_dev
            and (args.mode in ("install", "setup") or (local_account_dev and not args.replace_same_build))
            and not args.ui_pipe and sys.stdin.isatty()
        )
        artifact.require(not local_account_dev or developer_native,
                         "Account bootstrap testing requires interactive native developer USB and a newer local build")
        gui_helper = native_gui_helper(args) if args.native_gui_dev else None
        if args.automatic_setup_consent:
            artifact.require(gui_helper is not None and args.ui_pipe and args.target_udid is not None
                             and args.target_transport == "usb" and args.mode in ("install", "install-local-candidate", "setup"),
                             "Automatic setup requires an explicit native GUI USB installation or recovery")
            channel.automatic_setup_consent = True
        artifact.require(args.mode != "install-local-candidate"
                         or (gui_helper is not None and args.target_udid is not None
                             and args.target_transport == "usb"),
                         "Local candidate requires native GUI and an explicit wired target")
        artifact.require(args.mode != "install-imported" or (gui_helper is not None and args.target_udid is not None and args.target_transport is not None),
                         "Imported installation requires an explicitly selected native GUI target")
        artifact.require((args.target_udid is None and args.target_transport is None) or
                         ((gui_helper is not None or (local_account_dev and developer_native and args.target_transport == "usb"))
                          and args.target_udid is not None and args.target_transport is not None),
                         "Explicit device selection requires native GUI or local wired developer upgrade")
        artifact.require(args.usb_transport != "standalone"
                         or args.mode in ("prepare", "app-ids", "certificates", "sign-in", "sign-out", "adi-recover") or developer_native or gui_helper is not None,
                         "Native USB installation and signing handoff are not yet enabled")
        artifact.require(not args.native_install_dev or developer_native,
                         "Native developer mode requires interactive standalone install or setup")
        artifact.require(args.native_dev_helper is None or developer_native,
                         "Native developer helper requires interactive standalone install or setup")
        if developer_native:
            helper = args.native_dev_helper
            artifact.require(helper is not None and helper.is_absolute()
                             and not helper.is_symlink() and helper.is_file()
                             and os.access(helper, os.X_OK),
                             "Native developer mode requires an absolute executable --native-dev-helper")
        if windows:
            from windows_account import locked_accounts
            cache_context = locked_accounts(args.precompiled_helpers)
        else:
            cache_context = desktop.locked_cache(precompiled=args.precompiled_helpers)
        with cache_context as cache:
            if windows:
                if args.mode in ("install", "install-imported", "setup", "install-local-candidate"):
                    artifact.windows_signer, artifact.windows_openssl = cache.signer_tools(ROOT)
                elif args.mode == "certificates":
                    artifact.windows_openssl = cache.openssl_tool()
            if args.mode == "adi-recover":
                # Explicit, confirmed user action only; under the account lock.
                artifact.require(windows, "Authentication device recovery is only available on Windows")
                import adi_recovery
                result = adi_recovery.recover(desktop.credential_store(None), args.account.strip())
            elif args.mode == "sign-out":
                account = args.account.strip()
                signer = None
                if not windows:
                    signer, _ = cache.signer_tools(ROOT)
                desktop.credential_store(signer).delete_session(desktop.session_scope(account))
                result = {"signed_out": account}
            elif args.mode == "sign-in":
                artifact.require(not args.repair_profile or (args.ui_pipe and not windows and args.precompiled_helpers is not None),
                                 "Authentication repair requires the macOS graphical application")
                session, account, team = list_account_app_ids(cache, approve, authentication_only=True,
                                                             repair_profile=args.repair_profile)
                result = {"account_sign_in": True, "session": session}
            elif args.mode == "certificates":
                scope = None
                if args.import_account is not None or args.import_team is not None:
                    artifact.require(args.ui_pipe and isinstance(args.import_account, str)
                                     and 0 < len(args.import_account) <= 320
                                     and args.import_team is not None and artifact.TEAM.fullmatch(args.import_team),
                                     "Certificate import requires an explicit authenticated account and team")
                    scope = (args.import_account, args.import_team)
                export = None
                if args.export_fingerprint is not None or args.export_path is not None:
                    artifact.require(scope is not None and isinstance(args.export_fingerprint, str)
                                     and re.fullmatch(r"[0-9a-f]{64}", args.export_fingerprint)
                                     and isinstance(args.export_path, str) and Path(args.export_path).is_absolute(),
                                     "Certificate export requires a selected certificate and new destination")
                    export = (args.export_fingerprint, args.export_path)
                revoke = args.revoke_fingerprint
                artifact.require(revoke is None or (scope is not None and export is None and
                                 re.fullmatch(r"[0-9a-f]{64}", revoke)), "Revocation requires an explicit certificate")
                rows, account, team = list_account_app_ids(cache, approve, certificates_only=True,
                                                           certificate_import_scope=scope, certificate_export=export,
                                                           certificate_revoke=revoke)
                if channel is not None:
                    for row in rows:
                        channel.send({"type": "certificate_inventory_row", "row": row})
                    result = {"certificate_inventory": True, "registered": len(rows), "account": account, "team": team}
                else:
                    result = {"certificate_inventory": True, "rows": rows, "account": account, "team": team}
            elif args.mode == "app-ids":
                inventory, account, team = list_account_app_ids(cache, approve)
                if channel is not None:
                    for row in inventory["rows"]:
                        channel.send({"type": "app_id_row", "row": row})
                    result = {"app_id_inventory": True, "maximum": inventory["maximum"],
                              "available": inventory["available"], "registered": len(inventory["rows"]),
                              "account": account, "team": team}
                else:
                    result = inventory
            elif args.mode == "prepare":
                edition = releases.edition_suffix(args.edition or "standard")
                release, release_helper = releases.discover(ROOT, cache, args.expect_tag, args.channel, edition)
                with tempfile.TemporaryDirectory(prefix=".zag-release-", dir=args.destination.parent) as directory:
                    candidate = Path(directory) / "release.ipa"
                    result = releases.acquire(artifact, release, release_helper, candidate)
                    candidate.chmod(0o600)
                    os.link(candidate, args.destination)
            else:
                with tempfile.TemporaryDirectory(prefix="zag-loader-") as directory:
                    scratch = Path(directory)
                    helper_root = (args.precompiled_helpers if args.precompiled_helpers is not None
                                   else ROOT / "tools/zag-loader/native-usb/target/release")
                    device = (CoreDevice(scratch) if args.usb_transport == "coredevice"
                              else StandaloneUSB(scratch, args.native_dev_helper if developer_native else
                                                 (gui_helper if gui_helper is not None else helper_root / "zag-usb"),
                                                 native_install_dev=developer_native or gui_helper is not None,
                                                 target_udid=args.target_udid, target_transport=args.target_transport))
                    if args.mode in ("handoff", "setup"):
                        artifact.mapped_bundle(args.team)
                        command = handoff.send if args.mode == "handoff" else handoff.retry
                        if gui_helper is not None:
                            bundle = artifact.mapped_bundle(args.team)
                            if not automatic_setup_consent(approve):
                                artifact.require(confirm_action(approve, ui_protocol.t("Resume Signing Setup for {0}?", bundle), "SETUP", "Resume Setup") == "SETUP",
                                                 "Signing Setup cancelled")
                        if args.mode == "setup" and channel is not None:
                            channel.progress("handoff")
                            result = command(ROOT, cache, scratch, device, args.team,
                                             phase_changed=channel.handoff_phase,
                                             automatic_setup=automatic_setup_consent(approve))
                        else:
                            result = command(ROOT, cache, scratch, device, args.team)
                        if gui_helper is not None:
                            result["installed_bundle"] = bundle
                    elif args.mode == "install-local-candidate":
                        result = install_local_gui(
                            args.ipa, args.sha256, args.version, args.build,
                            scratch, device, cache, approve, edition=args.edition)
                    elif args.mode == "install-imported":
                        result = install_imported(args.ipa, args.bundle, args.version, args.build, scratch, device, cache, approve,
                                          name=args.display_name, version=args.custom_version, build=args.custom_build,
                                          file_sharing=None if args.file_sharing is None else args.file_sharing == "enabled",
                                          instance=args.instance, remove_extensions=args.remove_extensions)
                    else:
                        if args.mode == "upgrade-local-candidate":
                            result = upgrade_local_candidate(args.ipa, args.sha256, args.version, args.build,
                                                             args.apple_root, scratch, device, cache,
                                                             replace_same_build=args.replace_same_build,
                                                             account_bootstrap_dev=local_account_dev, fresh_local=args.fresh_install,
                                                             team=None if args.team == "auto" else args.team)
                        else:
                            # An upgrade states its configuration, so an installed
                            # Containers copy is never silently replaced by Standard.
                            artifact.require(args.upgrade is None or args.edition is not None,
                                             "Choose the configuration to keep: --edition standard or containers")
                            edition = releases.edition_suffix(args.edition or "standard")
                            release, release_helper = releases.discover(ROOT, cache, args.expect_tag, args.channel, edition)
                            # Native Anisette only, on every platform: no remote-service override.
                            result = install_release(release, release_helper, args.apple_root, "",
                                                     args.upgrade, scratch, device, cache, approve=approve,
                                                     defer_setup=gui_helper is not None,
                                                     containers_selected=gui_helper is not None and args.edition == "containers")
        if channel is not None:
            channel.send({"type": "finished", "result": result})
        else:
            print(json.dumps(result))
        if result.get("signing_setup") == "incomplete" and result.get("signing_identity") != "imported":
            return 1
    except KeyboardInterrupt:
        if channel is not None:
            channel.send({"type": "error", "message": "Zag Loader cancelled."})
        print("Zag Loader cancelled.", file=sys.stderr)
        return 130
    except (OSError, ValueError, KeyError, TypeError, EOFError, subprocess.SubprocessError, zipfile.BadZipFile) as error:
        if getattr(error, "component_check", False) is True:
            message = ui_protocol.Channel.component_message(error)
        else:
            message = (str(error) if type(error) is ValueError
                       or isinstance(error, (ui_protocol.AppIDCapacityFailure, ui_protocol.PromptCancelled,
                                          desktop.KeychainUnavailable))
                       else type(error).__name__)
        if channel is not None:
            if isinstance(error, ui_protocol.AppleFailure):
                channel.apple_failure(error)
            elif isinstance(error, ui_protocol.AppIDCapacityFailure):
                channel.app_id_capacity_failure(error)
            elif getattr(error, "component_check", False) is True:
                channel.component_failure(error)
            else:
                channel.failure(message, error=error)
        print(f"Zag Loader stopped. {message}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
