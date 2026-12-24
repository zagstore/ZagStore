#!/usr/bin/env python3
"""Private paired-TV install adapter using the existing graphical prompt protocol."""
import argparse
import hashlib
import json
import re
import signal
import subprocess
import sys
import tempfile
from pathlib import Path

import desktop
import tvos_signing as tv
import tvos_extensions as ext
from ui_protocol import Channel, AppleFailure

require = desktop.require


def terminated(signum, frame):
    raise InterruptedError("Cancellation requested; check the Apple TV before retrying.")


def verify_target(helper, record, udid, os_version):
    result = subprocess.run([str(helper), "inspect", "--device", record, "--seconds", "1"],
                            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                            stderr=subprocess.DEVNULL, timeout=25, check=False)
    require(result.returncode == 0 and len(result.stdout) <= 524288, "Apple TV connection could not be verified")
    report = json.loads(result.stdout)
    require(report.get("ok") is True and report.get("record", {}).get("id") == record,
            "Apple TV pairing did not match")
    device = report.get("device", {})
    require(device.get("device_class") == "AppleTV" and device.get("udid", "").casefold() == udid.casefold()
            and device.get("tvos_version") == os_version, "Selected Apple TV identity or version changed")


# Never surface arbitrary native messages: they can contain private device data.
# l10n: shown
NATIVE_FAILURE_MESSAGES = {
    "already_installed": "The existing app is not eligible for in-place replacement.",
    "destination_mismatch": "Existing application identity or version could not be verified. No replacement was performed.",
    "destination_changed": "The installed application changed during preparation. No replacement was performed.",
    "downgrade_blocked": "The imported app is older than the installed version. Downgrades are not enabled.",
    "target_mismatch": "The selected Apple TV does not match the authenticated device.",
    "peer_identity_mismatch": "The authenticated Apple TV identity has changed. Check the selected device.",
    "not_paired": "No matching Apple TV pairing is available. Refresh devices.",
    "unreachable": "The Apple TV is unreachable. Check its connection and refresh devices.",
    "timeout": "The native Apple TV operation timed out. Check the device before retrying.",
    "invalid_ipa": "The native helper rejected the signed IPA. No installation can proceed without validation.",
    "checksum_mismatch": "The signed IPA failed its checksum verification.",
    "not_tvos_app": "The native helper rejected the application as incompatible with tvOS.",
    "os_too_old": "The selected Apple TV requires a newer tvOS version for this application.",
    "profile_mismatch": "A signed application component has an incompatible provisioning profile.",
    "profile_expired": "A signed application component has an expired provisioning profile.",
    "feature_disabled": "Native Apple TV installation is disabled in this build.",
    "install_failed": "The Apple TV refused the installation. Check the device before retrying.",
    "install_unverified": "The installation could not be verified. Check the device before retrying.",
    "upload_incomplete": "The uploaded IPA could not be verified. Check the device before retrying.",
    "not_confirmed": "Installation was not confirmed.",
}


def native_failure(report):
    if (isinstance(report, dict) and report.get("schema") == "zag-tvos-diagnostics/1"
            and report.get("operation") == "install" and report.get("ok") is False
            and isinstance(report.get("error"), dict)):
        code = report["error"].get("code")
        if isinstance(code, str):
            return NATIVE_FAILURE_MESSAGES.get(code, "Native Apple TV installation failed. Check the device before retrying.")
    return None


def read_native_confirmation(stream):
    first = stream.readline(4097)
    require(len(first) <= 4096, "Unexpected native installation confirmation")
    # The native helper emits a one-line confirmation or a pretty-printed
    # final report when it fails before confirmation. Read the latter in full.
    payload = first
    if first.strip() == b"{":
        payload += stream.read(524289 - len(first))
    require(len(payload) <= 524288, "Unexpected native installation confirmation")
    try:
        event = json.loads(payload)
    except (ValueError, UnicodeError):
        raise ValueError("Native installer stopped before requesting confirmation") from None
    failure = native_failure(event)
    if failure is not None:
        raise ValueError(failure)
    return event


def install(helper, record, udid, signed, digest, bundle, version, build, expected_extensions, channel):
    phrases = {f"{verb} {bundle} ON {record}": verb for verb in ("INSTALL", "REINSTALL", "UPDATE")}
    command = [str(helper), "install", "--device", record, "--udid", udid,
               "--ipa", str(signed), "--sha256", digest, "--ui-pipe", "--allow-existing-import"]
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL) as child:
        try:
            event = read_native_confirmation(child.stdout)
            expected = event.get("phrase") if isinstance(event, dict) else None
            require(isinstance(expected, str) and expected in phrases
                    and event == {"event": "install_confirmation", "phrase": expected},
                    "Native installer confirmation did not match the selected application and device")
            verb = phrases[expected]
            label = {"INSTALL": "Install", "REINSTALL": "Reinstall", "UPDATE": "Update"}[verb]
            from ui_protocol import t, join, verbatim
            question = (t("Install this signed tvOS application on the selected Apple TV?") if verb == "INSTALL" else
                        t("Reinstall this signed tvOS application as an in-place replacement without uninstalling on the selected Apple TV?"
                          if verb == "REINSTALL" else
                          "Update this signed tvOS application as an in-place replacement without uninstalling on the selected Apple TV?"))
            channel.ask(join(question, verbatim(f"{bundle} · {version} ({build})"), sep="\n"),
                        confirmation=expected, action=label)
            child.stdin.write((expected + "\n").encode("ascii")); child.stdin.flush()
            channel.progress("installation")
            child.stdin.close(); child.stdin = None
            out, _ = child.communicate(timeout=960)
            require(len(out) <= 524288,
                    "Native Apple TV installation was not confirmed. Check the device before retrying.")
            result = json.loads(out)
            if child.returncode != 0:
                raise ValueError(native_failure(result) or
                                 "Native Apple TV installation was not confirmed. Check the device before retrying.")
            installed = result.get("installed", {})
            require(result.get("ok") is True and result.get("operation") == "install"
                    and result.get("device", {}).get("udid", "").casefold() == udid.casefold()
                    and result.get("record", {}).get("id") == record
                    and result.get("ipa", {}).get("sha256") == digest
                    and result.get("install_action") == verb
                    and installed.get("verified") is True and installed.get("bundle") == bundle
                    and installed.get("version") == version
                    and str(installed.get("build")) == build
                    and str(result.get("app", {}).get("version")) == version
                    and sorted(result.get("app", {}).get("extensions", [])) == sorted(expected_extensions),
                    "Apple TV installation readback did not match. Check the device before retrying.")
        finally:
            if child.poll() is None:
                child.kill(); child.wait()


class Provisioning(tv.ReuseOnlyProvisioning):
    def handle(self, message):
        result = super().handle(message)
        if message.get("event") == "configuration":
            require(isinstance(result, dict), "Invalid tvOS authentication configuration")
            result["allow_certificate_replacement"] = False
        if message.get("event") == "certificate_selected":
            self.approve.__self__.progress("provisioning")
        return result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--helpers", type=Path, required=True)
    parser.add_argument("--record", required=True)
    parser.add_argument("--udid", required=True)
    parser.add_argument("--os", required=True)
    parser.add_argument("--ipa", type=Path, required=True)
    parser.add_argument("--source-sha256")
    for field in ("bundle", "version", "build"):
        parser.add_argument("--" + field, required=True)
    parser.add_argument("--remove-extensions", action="store_true")
    args = parser.parse_args()
    channel = Channel()
    channel.persistent_sessions = True
    desktop.secret = lambda prompt: channel.ask(prompt, secret=True)
    signal.signal(signal.SIGTERM, terminated)
    try:
        windows = sys.platform == "win32"
        require((windows or sys.platform == "darwin") and re.fullmatch(r"[a-f0-9]{16}", args.record)
                and tv.UDID.fullmatch(args.udid), "Invalid Apple TV target")
        require((not windows and args.source_sha256 is None) or
                (isinstance(args.source_sha256, str) and re.fullmatch(r"[a-f0-9]{64}", args.source_sha256)),
                "The selected IPA changed after import")
        tv.version(args.os)
        if windows:
            from windows_account import locked_accounts
            cache_scope = locked_accounts(args.helpers)
        else:
            cache_scope = desktop.locked_cache(args.helpers)
        with cache_scope as cache:
            helper = cache.executable("zag-tvos.exe" if windows else "zag-tvos")
            auth, signer, openssl, anisette = cache.installer_tools(tv.ROOT, native=True)
            if windows:
                signer, openssl = cache.signer_tools(tv.ROOT)
                tv.artifact().windows_signer = signer
                tv.artifact().windows_openssl = openssl
            channel.progress("preflight")
            verify_target(helper, args.record, args.udid, args.os)
            with tempfile.TemporaryDirectory(prefix="zag-tvos-gui-") as tmp:
                scratch = Path(tmp)
                app, relative = tv.extract_ipa(args.ipa, scratch / "source",
                                               expected_sha256=args.source_sha256)
                source = tv.check_tvos_bundle(app, device_os=args.os, allow_extensions=True)
                require((source["bundle"], str(source["version"]), str(source["build"])) ==
                        (args.bundle, args.version, args.build), "The selected IPA changed after import")
                suffix = ext.imported_suffix(args.bundle)
                source, components = ext.component_plan(app, suffix, device_os=args.os)
                if args.remove_extensions and len(components) > 1:
                    channel.ask(__import__("ui_protocol").t("Remove all {0} extension(s) from the private signing copy? Top Shelf and other features may stop working. The original IPA will not change.", len(components)-1),
                                confirmation="REMOVE EXTENSIONS", action="Remove extensions")
                    source, components = ext.remove_extensions(app, suffix, device_os=args.os)
                if len(components) > 1:
                    capabilities = json.loads(subprocess.check_output([str(helper), "capabilities"], timeout=10))
                    require(capabilities.get("ok") is True and capabilities.get("native_install_dev") is True
                            and capabilities.get("tvos_app_extensions") is True,
                            "This native tvOS helper does not yet support application extensions")
                channel.ask(__import__("ui_protocol").t("Provision this tvOS app and its {0} extension(s) ({1} App IDs total) for the selected Apple TV? "
                            "Existing certificates will be reused, never revoked.", len(components)-1, len(components)),
                            confirmation="PROVISION", action="Continue")
                def choose_team(teams):
                    rows = [r for r in teams if isinstance(r, dict) and isinstance(r.get("id"), str) and tv.artifact().TEAM.fullmatch(r["id"])]
                    require(rows, "Apple returned no eligible Personal Team")
                    if len(rows) == 1:
                        return rows[0]["id"]
                    choices = "\n".join(f"{i}. {r['id']}" for i, r in enumerate(rows, 1))
                    choice = channel.ask(__import__("ui_protocol").join("Choose a Personal Team by number:",
                                                                        __import__("ui_protocol").verbatim(choices), sep="\n"))
                    require(choice.isascii() and choice.isdecimal() and len(choice) <= 3 and 1 <= int(choice) <= len(rows), "Invalid Personal Team selection")
                    return rows[int(choice)-1]["id"]
                channel.progress("authentication")
                portal = Provisioning(None, args.udid, desktop.credential_store(signer), openssl, choose_team,
                                      channel.ask, anisette, False, components, platform="tvos")
                team, identity, profiles = portal.run(auth)
                channel.progress("signing")
                root = scratch / "apple-root.pem"
                desktop.prepare_profile_root(tv.artifact(), tv.ROOT, root)
                if len(components) == 1:
                    signed, bundle = tv.sign(app, relative, team, args.udid, identity, profiles[suffix], suffix, root, signer, scratch)
                    tv.validate_signed(signed, team, args.udid, identity.certificate, args.os, root, bundle)
                else:
                    signed, bundle = ext.sign_components(app, relative, team, args.udid, identity, profiles, components,
                                                         suffix, root, signer, scratch, device_os=args.os)
                    ext.validate_signed_components(signed, team, args.udid, identity.certificate, args.os, root,
                                                   bundle, components, suffix, profiles)
                digest = hashlib.sha256(signed.read_bytes()).hexdigest()
                expected_extensions = [f"{tv.PREFIX}.{team}{child}" for path, child in components.items() if path]
                install(helper, args.record, args.udid, signed, digest, bundle, args.version, args.build,
                        expected_extensions, channel)
                channel.send({"type":"finished", "result":{"installed_bundle":bundle, "imported_application":True,
                               "installation_verified":True, "version":args.version, "build":args.build}})
        return 0
    except AppleFailure as error:
        channel.apple_failure(error)
        return 1
    except (ValueError, OSError, KeyError, TypeError, subprocess.SubprocessError) as error:
        # Do not expose arbitrary child errors, credentials or filesystem paths.
        # l10n: shown
        safe = str(error) if isinstance(error, ValueError) and str(error) in {
            "Apple TV connection could not be verified", "Apple TV pairing did not match",
            "Selected Apple TV identity or version changed", "The selected IPA changed after import",
            "This native tvOS helper does not yet support application extensions",
            "Unsupported tvOS extension layout",
            "Extension bundle ID must belong to the main tvOS application",
            "Invalid or duplicate tvOS extension App ID suffix",
            "Mapped tvOS extension bundle ID is too long",
            "Too many tvOS application components",
            "tvOS component or provisioning profile set mismatch",
            "Signed tvOS component mapping mismatch",
            "Signed tvOS component inventory mismatch",
            "Signed tvOS component entitlements do not match the approved profile",
            "No matching existing signing identity. Certificate creation and replacement are disabled.",
            "Installation cancelled", "Native installer stopped before requesting confirmation",
            "Native installer confirmation did not match the selected application and device",
            "Native Apple TV installation was not confirmed. Check the device before retrying.",
            "Apple TV installation readback did not match. Check the device before retrying.",
            "Unexpected native installation confirmation",
            "Native Apple TV installation failed. Check the device before retrying.",
        }.union(NATIVE_FAILURE_MESSAGES.values()) else "tvOS operation did not complete. Check the selected IPA, Apple TV connection and signing identity before retrying."
        if isinstance(error, ValueError) and str(error) == desktop.PAID_TEAM_ONLY:
            safe = __import__("ui_protocol").PAID_TEAM_GUIDANCE
        channel.error(__import__("ui_protocol").t(safe))
        return 1


if __name__ == "__main__":
    sys.exit(main())
