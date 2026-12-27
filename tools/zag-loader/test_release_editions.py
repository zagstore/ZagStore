"""Loader 1.2.2: Standard or Containers from the signed release; Zag VPN refused for Personal Teams."""
import datetime as dt
import io
import tempfile
from unittest.mock import Mock
import sys
import unittest
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import releases  # noqa: E402


def ipa(*plugins):
    data = io.BytesIO()
    with zipfile.ZipFile(data, "w") as z:
        z.writestr("Payload/Feather.app/Info.plist", b"")
        for p in plugins:
            z.writestr(f"Payload/Feather.app/PlugIns/{p}/Info.plist", b"")
    return zipfile.ZipFile(io.BytesIO(data.getvalue()))


class Editions(unittest.TestCase):
    def test_choices(self):
        self.assertEqual(releases.edition_suffix("standard"), "")
        self.assertEqual(releases.edition_suffix("containers"), "-containers")
        for vpn in ("vpn", "containers-vpn"):
            with self.assertRaisesRegex(ValueError, "Packet Tunnel"):
                releases.edition_suffix(vpn)

    def test_layout(self):
        rel = Path("Payload/Feather.app")
        releases.check_layout(ipa(), rel, "")
        releases.check_layout(ipa("LiveProcess.appex"), rel, "-containers")
        for archive, edition in ((ipa("LiveProcess.appex"), ""), (ipa(), "-containers"),
                                 (ipa("LiveProcess.appex", "ZagTunnel.appex"), "-containers"),
                                 (ipa("ZagTunnel.appex"), "")):
            with self.assertRaises(ValueError):
                releases.check_layout(archive, rel, edition)


class OfficialLocalVerification(unittest.TestCase):
    def test_signed_metadata_and_layout(self):
        with tempfile.TemporaryDirectory() as folder:
            candidate = Path(folder) / "candidate.ipa"
            with zipfile.ZipFile(candidate, "w") as archive:
                archive.writestr("Payload/Feather.app/Info.plist", b"")
            artifact = Mock()
            artifact.sha.return_value = "a" * 64
            artifact.main_bundle.return_value = (Path("Payload/Feather.app"), {"MinimumOSVersion": "16.4"})
            release = {"version": "1.1.0", "build": "17", "edition": "", "sha256": "a" * 64,
                       "minimum_os": "16.4", "expires": (dt.datetime.now(dt.timezone.utc) + dt.timedelta(hours=1)).isoformat()}
            self.assertIs(releases.verify_local_release(release, candidate, artifact, "1.1.0", "17", ""), release)
            for changes in ({"sha256": "b" * 64}, {"version": "1.0.0"}, {"build": "16"},
                            {"edition": "-containers"}, {"minimum_os": "17.0"}, {"expires": "2000-01-01T00:00:00Z"}):
                with self.subTest(changes=changes), self.assertRaises(ValueError):
                    releases.verify_local_release(dict(release, **changes), candidate, artifact, "1.1.0", "17", "")
            with zipfile.ZipFile(candidate, "a") as archive:
                archive.writestr("Payload/Feather.app/PlugIns/ZagTunnel.appex/Info.plist", b"")
            with self.assertRaises(ValueError):
                releases.verify_local_release(release, candidate, artifact, "1.1.0", "17", "")


if __name__ == "__main__":
    unittest.main()


class CrossPlatformArchiveLayout(unittest.TestCase):
    def test_windows_and_posix_archive_paths(self):
        from pathlib import PureWindowsPath, PurePosixPath
        from unittest.mock import Mock

        for path_type in (PureWindowsPath, PurePosixPath):
            relative = path_type("Payload/Zag Store.app")
            archive = Mock()
            archive.namelist.return_value = [
                "Payload/Zag Store.app/Info.plist",
                "Payload/Zag Store.app/PlugIns/LiveProcess.appex/Info.plist",
            ]

            with self.subTest(platform=path_type.__name__):
                releases.check_layout(archive, relative, "-containers")

                with self.assertRaises(ValueError):
                    releases.check_layout(archive, relative, "")

                archive.namelist.return_value = [
                    "Payload/Zag Store.app/Info.plist",
                ]

                releases.check_layout(archive, relative, "")

                with self.assertRaises(ValueError):
                    releases.check_layout(archive, relative, "-containers")
