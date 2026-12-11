import datetime
import importlib.util
import pathlib
import unittest
spec = importlib.util.spec_from_file_location("preflight", pathlib.Path(__file__).resolve().parents[1] / "tunnel" / "preflight.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

class ProfileTests(unittest.TestCase):
    def setUp(self):
        self.now = datetime.datetime(2026, 12, 11)
        def profile(bundle):
            return {"TeamIdentifier": ["TEAM"], "ApplicationIdentifierPrefix": ["TEAM"],
                    "Entitlements": {"application-identifier": "TEAM." + bundle,
                                     "com.apple.developer.team-identifier": "TEAM",
                                     m.NE: ["packet-tunnel-provider"]},
                    "ProvisionedDevices": ["device"], "DeveloperCertificates": [b"cert"],
                    "ExpirationDate": self.now + datetime.timedelta(days=1)}
        self.app = profile(m.BASE)
        self.ext = profile(m.BASE + ".Tunnel")

    def check(self):
        m.validate_pair(self.app, self.ext, self.now)

    def test_authorised(self): self.check()
    def test_same_profile_rejected(self):
        self.ext = self.app
        with self.assertRaises(ValueError): self.check()
    def test_missing_capability(self):
        self.ext["Entitlements"][m.NE] = []
        with self.assertRaises(ValueError): self.check()
    def test_wildcard_rejected(self):
        self.ext["Entitlements"]["application-identifier"] = "TEAM.*"
        with self.assertRaises(ValueError): self.check()
    def test_wrong_device(self):
        self.ext["ProvisionedDevices"] = ["other"]
        with self.assertRaises(ValueError): self.check()
    def test_wrong_cert(self):
        self.ext["DeveloperCertificates"] = [b"other"]
        with self.assertRaises(ValueError): self.check()
    def test_expired(self):
        self.ext["ExpirationDate"] = self.now
        with self.assertRaises(ValueError): self.check()

if __name__ == "__main__": unittest.main()
