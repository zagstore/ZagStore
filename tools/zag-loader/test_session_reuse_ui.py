"""Every account operation except an explicit Sign In reuses the selected
account's verified session (ZagLoaderApp.swift source contract)."""
import os
import re
import unittest
from pathlib import Path

SOURCE = Path(os.environ.get("ZAG_UI_SOURCE", Path(__file__).with_name("ZagLoaderApp.swift"))).read_text(encoding="utf-8")


class SessionReuseContract(unittest.TestCase):
    def test_account_operations_pass_the_verified_session(self):
        calls = re.findall(r"installer\.begin\([^\n]*(?:appIDsOnly|certificatesOnly): true[^\n]*\)", SOURCE)
        self.assertGreaterEqual(len(calls), 4)
        for call in calls:
            self.assertIn("reuseSession:", call, call)

    def test_only_explicit_sign_in_sign_out_and_setup_resume_ask_again(self):
        line = next(l for l in SOURCE.splitlines() if "automaticSessionAccount = " in l and "reuseSession" in l)
        self.assertIn("!signInOnly", line)
        self.assertIn("signOut == nil", line)
        self.assertIn("!resumeSetup", line)
        self.assertNotIn("!appIDsOnly", line)

    def test_menu_actions_use_the_explicit_account(self):
        block = SOURCE[SOURCE.index("case .checkAppIDs:"):][:300]
        self.assertIn("reusableSession(for: account)", block)

    def test_reuse_requires_a_remembered_signed_account_match(self):
        body = SOURCE[SOURCE.index("private func reusableSession(for account: String?)"):][:700]
        for required in ("RememberedAccounts.decode", "session.isSigned", "caseInsensitiveCompare(account)"):
            self.assertIn(required, body)


if __name__ == "__main__":
    unittest.main()
