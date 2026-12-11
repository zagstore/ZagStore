import plistlib
import socket
import struct
import unittest
from unittest.mock import patch

import usb_discovery


class DeviceServiceTests(unittest.TestCase):
    def test_windows_connects_only_to_local_device_service(self):
        with patch.object(usb_discovery.os, "name", "nt"), \
                patch.object(usb_discovery.socket, "create_connection") as connect:
            self.assertIs(usb_discovery.connect_service(), connect.return_value)
            connect.assert_called_once_with(("127.0.0.1", 27015), timeout=5)

    def test_wired_inventory_excludes_wifi(self):
        wired = "a" * 40
        payload = plistlib.dumps({"DeviceList": [
            {"Properties": {"ConnectionType": "USB", "SerialNumber": wired}},
            {"Properties": {"ConnectionType": "Network", "SerialNumber": "b" * 40}},
        ]})
        client, server = socket.socketpair()
        with client, server:
            server.sendall(struct.pack("<IIII", 16 + len(payload), 1, 8, 1) + payload)
            with patch.object(usb_discovery, "connect_service", return_value=client):
                self.assertEqual(usb_discovery.wired_devices(), [wired])
