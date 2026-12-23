"""Offline synthetic saved-session storage checks (no Apple requests)."""
import json
import time
import unittest
from unittest.mock import Mock

import desktop


class SessionStoreTests(unittest.TestCase):
    def setUp(self):
        self.account = "test@example.invalid"
        self.value = {"account": self.account, "accountID": "synthetic-id",
                      "token": "synthetic-token", "expires": int(time.time()) + 7200}
        self.item = desktop.session_scope(self.account)
        self.notify = Mock()
        self.store = Mock()

    def persist(self, value, previous):
        return desktop.persist_validated_session(
            self.store, self.account, value, previous, self.notify)

    def test_unchanged_cached_session_is_not_rewritten(self):
        value = dict(self.value, teamName="Test team")
        self.store.read_session.return_value = json.dumps(value).encode()
        self.assertEqual(self.persist(value, self.value), value)
        self.store.write_session.assert_not_called()
        self.store.read_session.assert_called_once_with(self.item)
        self.notify.assert_called_once_with("keychain_readback")

    def test_new_session_written_and_read_back(self):
        self.store.read_session.return_value = json.dumps(self.value).encode()
        self.assertEqual(self.persist(self.value, None), self.value)
        self.assertEqual(json.loads(self.store.write_session.call_args.args[1]), self.value)
        self.store.read_session.assert_called_once_with(self.item)

    def test_team_name_change_writes_and_verifies(self):
        value = dict(self.value, teamName="Updated team")
        self.store.read_session.side_effect = [json.dumps(self.value).encode(), json.dumps(value).encode()]
        self.assertEqual(self.persist(value, self.value), value)
        self.store.write_session.assert_called_once()
        self.assertEqual(self.store.read_session.call_count, 2)

    def test_deleted_or_replaced_cached_session_not_restored(self):
        for raw in (None, json.dumps(dict(self.value, token="changed")).encode()):
            with self.subTest(raw_exists=raw is not None):
                self.store.reset_mock()
                self.store.read_session.return_value = raw
                with self.assertRaises(ValueError):
                    self.persist(self.value, self.value)
                self.store.write_session.assert_not_called()

    def test_wrong_account_or_token_rejected(self):
        for value in (dict(self.value, account="another@example.invalid"), dict(self.value, token="changed")):
            with self.assertRaises(ValueError):
                self.persist(value, self.value)
        self.store.write_session.assert_not_called()
        self.store.read_session.assert_not_called()

    def test_new_session_requires_matching_readback(self):
        self.store.read_session.return_value = json.dumps(dict(self.value, token="changed")).encode()
        with self.assertRaises(ValueError):
            self.persist(self.value, None)
        self.store.write_session.assert_called_once()


if __name__ == "__main__":
    unittest.main()
