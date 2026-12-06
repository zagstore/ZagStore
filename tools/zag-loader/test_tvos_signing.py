import datetime as dt
import plistlib
import struct
import tempfile
import unittest
import zipfile
from pathlib import Path

import desktop
import tvos_signing as tv


def macho(platform=tv.PLATFORM_TVOS, minos=(17, 0), signed=False, cpu=tv.CPU_ARM64):
    commands = struct.pack("<IIIIII", tv.LC_BUILD_VERSION, 24, platform, (minos[0] << 16) | (minos[1] << 8), 0, 0)
    if signed:
        commands += struct.pack("<IIII", tv.LC_CODE_SIGNATURE, 16, 0, 0)
    count = 2 if signed else 1
    return struct.pack("<IiiIIIII", 0xFEEDFACF, cpu, 0, 2, count, len(commands), 0, 0) + commands


def info(**overrides):
    base = {"CFBundleIdentifier": "app.zagstore.tvos.fixture", "CFBundleExecutable": "App",
            "CFBundleSupportedPlatforms": ["AppleTVOS"], "UIDeviceFamily": [3], "DTPlatformName": "appletvos",
            "MinimumOSVersion": "17.0", "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1"}
    base.update(overrides)
    return {k: v for k, v in base.items() if v is not None}


class BundleTests(unittest.TestCase):
    def app(self, metadata=None, binary=None, extra=None):
        root = Path(self.enterContext(tempfile.TemporaryDirectory())) / "App.app"
        root.mkdir()
        (root / "Info.plist").write_bytes(plistlib.dumps(metadata or info()))
        (root / "App").write_bytes(binary or macho())
        for name, data in (extra or {}).items():
            (root / name).parent.mkdir(parents=True, exist_ok=True)
            if data is None:
                (root / name).mkdir()
            else:
                (root / name).write_bytes(data)
        return root

    def rejects(self, message, **kwargs):
        device_os = kwargs.pop("device_os", "26.1")
        signed = kwargs.pop("signed", False)
        with self.assertRaisesRegex(ValueError, message):
            tv.check_tvos_bundle(self.app(**kwargs), device_os=device_os, signed=signed)

    def test_tvos_app_is_accepted(self):
        summary = tv.check_tvos_bundle(self.app(), device_os="26.1")
        self.assertEqual(summary["architectures"], ["arm64"])
        self.assertEqual(summary["bundle"], "app.zagstore.tvos.fixture")

    def test_ios_only_apps_are_rejected_before_provisioning(self):
        self.rejects("iOS-only apps cannot", metadata=info(CFBundleSupportedPlatforms=["iPhoneOS"], UIDeviceFamily=[1, 2]))
        self.rejects("other than tvOS", metadata=info(CFBundleSupportedPlatforms=["AppleTVOS", "iPhoneOS"]))
        self.rejects("device family", metadata=info(UIDeviceFamily=[1, 3]))
        self.rejects("device SDK", metadata=info(DTPlatformName="appletvsimulator"))
        self.rejects("supported platforms", metadata=info(CFBundleSupportedPlatforms=None))
        # An iOS binary relabelled as tvOS is still refused.
        self.rejects("not built for tvOS", binary=macho(platform=2))
        self.rejects("not built for tvOS", binary=macho(platform=8))
        self.rejects("no arm64", binary=macho(cpu=0x01000007))
        self.rejects("not built for tvOS", extra={"Frameworks/Lib.framework/Lib": macho(platform=2)})

    def test_minimum_os_must_fit_the_apple_tv(self):
        self.rejects("needs tvOS 27.0", metadata=info(MinimumOSVersion="27.0"))
        self.rejects("newer tvOS", binary=macho(minos=(27, 0)))
        tv.check_tvos_bundle(self.app(), device_os="17.0")

    def test_nested_bundles_and_unsigned_code_are_refused(self):
        self.rejects("Unsupported nested tvOS application or extension layout", extra={"PlugIns/Top.appex": None})
        self.rejects("is not signed", signed=True)
        self.rejects("sealed resources", signed=True, binary=macho(signed=True))
        ok = self.app(binary=macho(signed=True), extra={"_CodeSignature/CodeResources": b"x", "embedded.mobileprovision": b"x"})
        tv.check_tvos_bundle(ok, device_os="26.1", signed=True)

    def test_universal_binary_slices_are_all_checked(self):
        thin_tv, thin_ios = macho(), macho(platform=2, cpu=0x01000007)
        header = struct.pack(">II", 0xCAFEBABE, 2)
        offset = 8 + 2 * 20
        table = struct.pack(">IIIII", tv.CPU_ARM64, 0, offset, len(thin_tv), 0)
        table += struct.pack(">IIIII", 0x01000007, 3, offset + len(thin_tv), len(thin_ios), 0)
        self.rejects("not built for tvOS", binary=header + table + thin_tv + thin_ios)

    def test_ipa_extraction_finds_the_app(self):
        source = self.app()
        ipa = source.parent / "t.ipa"
        with zipfile.ZipFile(ipa, "w") as archive:
            for path in source.rglob("*"):
                archive.write(path, Path("Payload/App.app") / path.relative_to(source))
        app, relative = tv.extract_ipa(ipa, source.parent / "x")
        self.assertEqual(str(relative), "Payload/App.app")
        tv.check_tvos_bundle(app, device_os="26.1")


class ProfileTests(unittest.TestCase):
    def profile(self, **overrides):
        base = {"LocalProvision": True, "Platform": ["tvOS"], "TeamIdentifier": ["ABCDE12345"],
                "ProvisionedDevices": ["00008110-000000000000001E"], "DeveloperCertificates": [b"leaf"],
                "ExpirationDate": dt.datetime.now(dt.timezone.utc) + dt.timedelta(days=6),
                "Entitlements": {"application-identifier": "ABCDE12345.app.zagstore.tvos.ABCDE12345.fixture",
                                 "com.apple.developer.team-identifier": "ABCDE12345", "get-task-allow": True,
                                 "keychain-access-groups": ["ABCDE12345.*"]}}
        base.update(overrides)
        return base

    def check(self, profile, udid="00008110-000000000000001e"):
        return tv.profile_entitlements(profile, b"leaf", "ABCDE12345", "app.zagstore.tvos.ABCDE12345.fixture", udid)

    def test_tvos_profile_for_this_apple_tv(self):
        self.assertTrue(self.check(self.profile())["get-task-allow"])

    def test_wrong_platform_device_or_certificate_is_refused(self):
        for overrides, message in [({"Platform": ["iOS"]}, "not a tvOS profile"),
                                   ({"ProvisionedDevices": ["00008110-0000000000000099"]}, "expected device"),
                                   ({"DeveloperCertificates": [b"other"]}, "signing certificate"),
                                   ({"LocalProvision": False}, "Personal Team"),
                                   ({"ProvisionsAllDevices": True}, "Enterprise")]:
            with self.subTest(message), self.assertRaisesRegex(ValueError, message):
                self.check(self.profile(**overrides))


class ProvisioningConfigTests(unittest.TestCase):
    def test_tvos_configuration_never_allows_certificate_replacement(self):
        portal = desktop.Provisioning(None, "00008110-000000000000001E", None, None, None, lambda _: "user@example.com",
                                      native_helper="/nonexistent", components={"": ".fixture"}, platform="tvos")
        portal.native.item = None
        config = portal.handle({"event": "configuration"})
        self.assertEqual(config["platform"], "tvos")
        self.assertIs(config["allow_certificate_replacement"], False)
        self.assertEqual(config["suffixes"], [".fixture"])
        ios = desktop.Provisioning(None, "x", None, None, None, lambda _: "user@example.com", native_helper="/nonexistent")
        self.assertNotIn("platform", ios.handle({"event": "configuration"}))

    def test_tvos_requires_native_anisette_and_rejects_imports(self):
        with self.assertRaisesRegex(ValueError, "native anisette"):
            desktop.Provisioning("https://anisette.example", "x", None, None, None, input, platform="tvos")
        with self.assertRaisesRegex(ValueError, "Unsupported"):
            desktop.Provisioning(None, "x", None, None, None, input, native_helper="/x", platform="watchos")


if __name__ == "__main__":
    unittest.main()
