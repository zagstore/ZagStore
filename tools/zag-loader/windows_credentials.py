"""Current-user DPAPI storage for the shared desktop provisioning engine."""

import ctypes
from ctypes import wintypes
import os
from pathlib import Path
import re
import tempfile


_MAX_VALUE = 1024 * 1024
_MAX_BLOB = _MAX_VALUE + 64 * 1024
_UI_FORBIDDEN = 1


class _Blob(ctypes.Structure):
    _fields_ = [("size", wintypes.DWORD), ("data", ctypes.c_void_p)]


class _DPAPI:
    def __init__(self):
        crypt32 = ctypes.WinDLL("crypt32", use_last_error=True, winmode=0x800)
        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True, winmode=0x800)
        blob = ctypes.POINTER(_Blob)
        self.protect = crypt32.CryptProtectData
        self.protect.argtypes = [blob, wintypes.LPCWSTR, blob, ctypes.c_void_p,
                                 ctypes.c_void_p, wintypes.DWORD, blob]
        self.protect.restype = wintypes.BOOL
        self.unprotect = crypt32.CryptUnprotectData
        self.unprotect.argtypes = [blob, ctypes.c_void_p, blob, ctypes.c_void_p,
                                   ctypes.c_void_p, wintypes.DWORD, blob]
        self.unprotect.restype = wintypes.BOOL
        self.free = kernel32.LocalFree
        self.free.argtypes = [ctypes.c_void_p]
        self.free.restype = ctypes.c_void_p

    def transform(self, data, binding, *, encrypt):
        source_buffer = ctypes.create_string_buffer(data)
        binding_buffer = ctypes.create_string_buffer(binding)
        source = _Blob(len(data), ctypes.addressof(source_buffer))
        entropy = _Blob(len(binding), ctypes.addressof(binding_buffer))
        result = _Blob()
        operation = self.protect if encrypt else self.unprotect
        try:
            if not operation(ctypes.byref(source), None, ctypes.byref(entropy), None,
                             None, _UI_FORBIDDEN, ctypes.byref(result)):
                raise ctypes.WinError(ctypes.get_last_error())
            limit = _MAX_BLOB if encrypt else _MAX_VALUE
            if result.size > limit:
                raise ValueError("Invalid Windows credential size")
            return ctypes.string_at(result.data, result.size) if result.size else b""
        finally:
            ctypes.memset(source.data, 0, len(source_buffer))
            if result.data:
                ctypes.memset(result.data, 0, result.size)
                self.free(result.data)


class WindowsCredentials:
    """Store separately bound records, with ciphertext-only atomic replacement."""

    def __init__(self, directory=None):
        if directory is None:
            directory = Path(os.environ["LOCALAPPDATA"]) / "Zag Loader" / "Credentials"
        self.directory = Path(directory)
        self.dpapi = _DPAPI()

    def _record(self, namespace, item):
        if not isinstance(item, str) or not re.fullmatch(r"[a-f0-9]{64}", item):
            raise ValueError("Invalid Windows credential scope")
        name = f"{namespace}-{item}"
        return self.directory / f"{name}.dpapi", f"app.zagstore.loader/v1/{name}".encode("ascii")

    def _read(self, namespace, item):
        path, binding = self._record(namespace, item)
        try:
            with path.open("rb") as stream:
                ciphertext = stream.read(_MAX_BLOB + 1)
        except FileNotFoundError:
            return None
        if not 0 < len(ciphertext) <= _MAX_BLOB:
            raise ValueError("Invalid Windows credential record")
        return self.dpapi.transform(ciphertext, binding, encrypt=False)

    def _write(self, namespace, item, value):
        if not isinstance(value, bytes) or len(value) > _MAX_VALUE:
            raise ValueError("Invalid Windows credential payload")
        path, binding = self._record(namespace, item)
        ciphertext = self.dpapi.transform(value, binding, encrypt=True)
        self.directory.mkdir(parents=True, exist_ok=True)
        descriptor, temporary = tempfile.mkstemp(dir=self.directory, suffix=".tmp")
        try:
            with os.fdopen(descriptor, "wb") as stream:
                stream.write(ciphertext)
                stream.flush()
                os.fsync(stream.fileno())
            os.replace(temporary, path)
        finally:
            Path(temporary).unlink(missing_ok=True)

    def read(self, item):
        return self._read("item", item)

    def write(self, item, value):
        self._write("item", item, value)

    def delete(self, item):
        path, _ = self._record("item", item)
        path.unlink(missing_ok=True)

    def read_session(self, item):
        return self._read("session", item)

    def write_session(self, item, value):
        self._write("session", item, value)

    def delete_session(self, item):
        path, _ = self._record("session", item)
        path.unlink(missing_ok=True)

    def recover_key(self, certificate):
        # Shared Identity first checks locally stored account/team keys.
        # There is no system-store import path on Windows yet.
        return None
