import plistlib
import struct
import tempfile
import unittest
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
        import re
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


if __name__ == '__main__': unittest.main()
