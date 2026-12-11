import hashlib
import plistlib
import re
import struct
import tempfile
import unittest
import zipfile
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import tvos_extensions as ext
import tvos_signing as tv


def make_bundle(path, identifier, *, platform='AppleTVOS', family=3, sdk='appletvos', minimum='16.0', macho_platform=3):
    path.mkdir(parents=True)
    info = {'CFBundleIdentifier': identifier, 'CFBundleSupportedPlatforms': [platform],
            'UIDeviceFamily': [family], 'DTPlatformName': sdk, 'MinimumOSVersion': minimum,
            'CFBundleExecutable': 'Binary', 'CFBundleShortVersionString': '1.0', 'CFBundleVersion': '1'}
    (path / 'Info.plist').write_bytes(plistlib.dumps(info))
    (path / 'Binary').write_bytes(struct.pack('<IiiIIIII', 0xfeedfacf, 0x0100000c, 0, 2, 1, 24, 0, 0)
        + struct.pack('<IIIIII', 0x32, 24, macho_platform, 16 << 16, 16 << 16, 0))
    return path


class Components(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.app = make_bundle(self.root / 'Payload' / 'Main.app', 'com.example.test')
        self.child = self.app / 'PlugIns' / 'Shelf.appex'
        self.suffix = '.app-test'

    def tearDown(self): self.tmp.cleanup()

    def plan(self): return ext.component_plan(self.app, self.suffix, device_os='27.2.1')[1]

    def test_app_without_extensions(self):
        self.assertEqual(self.plan(), {'': self.suffix})

    def test_valid_extension(self):
        make_bundle(self.child, 'com.example.test.shelf')
        self.assertEqual(self.plan(), {'': self.suffix, 'PlugIns/Shelf.appex': self.suffix + '.shelf'})
        with self.assertRaises(ValueError): tv.check_tvos_bundle(self.app)

    def test_multiple_extensions(self):
        make_bundle(self.child, 'com.example.test.shelf')
        make_bundle(self.app / 'PlugIns' / 'Second.appex', 'com.example.test.other')
        self.assertEqual(len(self.plan()), 3)

    def test_unrelated_identifier(self):
        make_bundle(self.child, 'com.other.shelf')
        with self.assertRaises(ValueError): self.plan()

    def test_wrong_platform(self):
        make_bundle(self.child, 'com.example.test.shelf', platform='iPhoneOS', family=1, sdk='iphoneos', macho_platform=2)
        with self.assertRaises(ValueError): self.plan()

    def test_extension_minimum_os(self):
        make_bundle(self.child, 'com.example.test.shelf', minimum='28.0')
        with self.assertRaises(ValueError): self.plan()

    def test_duplicate_casefolded_ids(self):
        make_bundle(self.child, 'com.example.test.shelf')
        make_bundle(self.app / 'PlugIns' / 'Duplicate.appex', 'com.example.test.SHELF')
        with self.assertRaises(ValueError): self.plan()

    def test_nested_extension(self):
        make_bundle(self.child, 'com.example.test.shelf')
        make_bundle(self.child / 'PlugIns' / 'Nested.appex', 'com.example.test.shelf.nested')
        with self.assertRaises(ValueError): self.plan()

    def test_nested_app(self):
        make_bundle(self.app / 'Watch' / 'Other.app', 'com.example.test.other')
        with self.assertRaises(ValueError): self.plan()

    def test_explicit_removal(self):
        make_bundle(self.child, 'com.example.test.shelf')
        self.assertEqual(ext.remove_extensions(self.app, self.suffix)[1], {'': self.suffix})
        self.assertFalse(self.child.exists())
        self.assertTrue(self.app.exists())

    def test_missing_macho(self):
        make_bundle(self.child, 'com.example.test.shelf')
        (self.child / 'Binary').write_bytes(b'not a Mach-O')
        with self.assertRaises(ValueError): self.plan()

    def test_exact_profile_set_and_manifest(self):
        make_bundle(self.child, 'com.example.test.shelf')
        plan = self.plan()
        identity = SimpleNamespace(certificate=b'leaf', key=b'key')
        team = 'ABCDEFGHIJ'
        profiles = {suffix: ('profile' + suffix).encode() for suffix in plan.values()}
        with patch.object(tv, 'artifact', return_value=SimpleNamespace(TEAM=re.compile('[A-Z0-9]{10}'))), \
             patch.object(tv, 'verified_profile', return_value={}), \
             patch.object(tv, 'profile_entitlements', side_effect=lambda p,c,t,i,u: {'application-identifier':t+'.'+i}), \
             patch.object(ext.desktop, 'command') as command:
            with self.assertRaises(ValueError):
                ext.sign_components(self.app, Path('Payload/Main.app'), team, 'device', identity, {}, plan,
                                    self.suffix, self.root/'root', 'signer', self.root)
            command.assert_not_called()
            class StopAfterManifest(Exception): pass
            def inspect_command(args, key, label):
                manifest = plistlib.loads(Path(args[-1]).read_bytes())
                self.assertEqual(set(manifest), set(plan))
                for path, suffix in plan.items():
                    self.assertEqual(manifest[path]['provision'], profiles[suffix])
                    self.assertEqual(plistlib.loads(manifest[path]['entitlements'])['application-identifier'],
                                     team+'.'+tv.PREFIX+'.'+team+suffix)
                raise StopAfterManifest
            command.side_effect = inspect_command
            with self.assertRaises(StopAfterManifest):
                ext.sign_components(self.app, Path('Payload/Main.app'), team, 'device', identity, profiles, plan,
                                    self.suffix, self.root/'root', 'signer', self.root)

    def test_windows_revalidates_exact_embedded_profiles_and_entitlements(self):
        team = "ABCDEFGHIJ"
        destination = f"{tv.PREFIX}.{team}{self.suffix}"
        make_bundle(self.child, "com.example.test.shelf")
        plan = self.plan()
        profiles = {suffix: ("approved" + suffix).encode() for suffix in plan.values()}
        for relative, suffix in plan.items():
            (self.app / relative / "embedded.mobileprovision").write_bytes(profiles[suffix])
        validator = SimpleNamespace(TEAM=re.compile("[A-Z0-9]{10}"))
        with patch.object(ext.sys, "platform", "win32"), \
             patch.object(tv, "artifact", return_value=validator), \
             patch.object(tv, "extract_ipa", return_value=(self.app, Path("Payload/Main.app"))), \
             patch.object(ext, "component_plan", return_value=({"bundle": destination}, plan)), \
             patch.object(tv, "verified_profile", return_value={}), \
             patch.object(tv, "profile_entitlements", side_effect=lambda p,c,t,i,u: {"application-identifier":f"{t}.{i}"}), \
             patch.object(tv, "verify_windows_signed_bundle") as verify:
            for relative, suffix in plan.items():
                info_file = self.app / relative / "Info.plist"
                info = plistlib.loads(info_file.read_bytes())
                info["CFBundleIdentifier"] = f"{tv.PREFIX}.{team}{suffix}"
                info_file.write_bytes(plistlib.dumps(info))
            ext.validate_signed_components(Path("unused.ipa"), team, "fixture", b"leaf", "27.2.1",
                                           self.root / "root", destination, plan, self.suffix, profiles)
            _, certificate, manifest, _ = verify.call_args.args
            self.assertEqual(certificate, b"leaf")
            self.assertEqual(set(manifest), set(plan))
            for relative, suffix in plan.items():
                self.assertEqual(manifest[relative]["provision"], profiles[suffix])
                entitlements = plistlib.loads(manifest[relative]["entitlements"])
                self.assertEqual(entitlements["application-identifier"], f"{team}.{tv.PREFIX}.{team}{suffix}")
            verify.reset_mock()
            (self.child / "embedded.mobileprovision").write_bytes(b"substitute")
            with self.assertRaisesRegex(ValueError, "Embedded tvOS profile"):
                ext.validate_signed_components(Path("unused.ipa"), team, "fixture", b"leaf", "27.2.1",
                                               self.root / "root", destination, plan, self.suffix, profiles)
            verify.assert_not_called()

    def test_source_snapshot_is_hash_bound(self):
        archive = self.root / "input.ipa"
        with zipfile.ZipFile(archive, "w") as zip_file:
            for path in self.app.rglob("*"):
                zip_file.write(path, path.relative_to(self.root).as_posix())
        digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        with self.assertRaisesRegex(ValueError, "changed after import"):
            tv.extract_ipa(archive, self.root / "wrong", expected_sha256="0" * 64)
        extracted, relative = tv.extract_ipa(archive, self.root / "verified", expected_sha256=digest)
        self.assertEqual(relative.as_posix(), "Payload/Main.app")
        self.assertEqual((extracted / "Info.plist").read_bytes(), (self.app / "Info.plist").read_bytes())


if __name__ == '__main__': unittest.main()
