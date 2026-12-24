"""Read-only discovery via the system Apple device service."""
import json
import os
import plistlib
import re
import socket
import struct

MAX_PACKET = 4 * 1024 * 1024
UDID = re.compile(r"(?:[0-9a-fA-F]{40}|[0-9a-fA-F]{8}-[0-9a-fA-F]{16})")

def read_exact(sock, count):
    data = bytearray()
    while len(data) < count:
        chunk = sock.recv(count - len(data))
        if not chunk:
            raise ValueError("USB service disconnected")
        data.extend(chunk)
    return bytes(data)

def connect_service():
    if os.name == "nt":
        # Match IDeviceKit's Windows transport. Never send requests to a remote mux.
        return socket.create_connection(("127.0.0.1", 27015), timeout=5)
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        sock.settimeout(5)
        sock.connect("/var/run/usbmuxd")
        return sock
    except OSError:
        sock.close()
        raise


def wired_devices():
    payload = plistlib.dumps({"MessageType": "ListDevices",
                              "ClientVersionString": "Zag Loader",
                              "kLibUSBMuxVersion": 3})
    with connect_service() as sock:
        sock.sendall(struct.pack("<IIII", 16 + len(payload), 1, 8, 1) + payload)
        length, version, kind, tag = struct.unpack("<IIII", read_exact(sock, 16))
        if not 16 < length <= MAX_PACKET or (version, kind, tag) != (1, 8, 1):
            raise ValueError("Invalid USB discovery response")
        result = plistlib.loads(read_exact(sock, length - 16))
    devices = result["DeviceList"]
    if not isinstance(devices, list):
        raise ValueError("Invalid USB device inventory")
    wired = []
    for entry in devices:
        props = entry["Properties"]
        if props.get("ConnectionType") != "USB":
            continue
        udid = props.get("SerialNumber")
        if not isinstance(udid, str) or not UDID.fullmatch(udid):
            raise ValueError("Invalid wired device identity")
        wired.append(udid)
    if len(set(wired)) != len(wired):
        raise ValueError("Ambiguous wired device inventory")
    return wired

if __name__ == "__main__":
    try:
        devices = wired_devices()
        print(json.dumps({"wired_count": len(devices),
                          "transport": "system-usbmuxd",
                          "trust_verified": False}))
    except OSError:
        if os.name == "nt":
            raise SystemExit("Apple device service unavailable. Install or repair Apple Devices, "
                             "then reconnect the unlocked device.")
        raise SystemExit("USB discovery failed")
    except (ValueError, KeyError, TypeError, plistlib.InvalidFileException):
        raise SystemExit("USB discovery failed")
