"""Local Windows ADI backed by the pinned clean-room AppleAuthCore client."""

import base64
import ctypes as c
import hashlib
import ssl
import http.client
import json
import time
import zlib
from pathlib import Path


_LIMIT = 1024 * 1024

ROOT_SHA256 = "b0b1730ecbc7ff4505142c49f1295e6eda6bcaed7e2c68c5be91b5a11001f024"
ROOT_FILE = Path(__file__).resolve().parents[2] / "AppleAuthCore/zag-isideload/src/assets/apple_root.cer"


def apple_tls_context():
    try:
        raw = ROOT_FILE.read_bytes()
    except OSError:
        raise ValueError("Apple root certificate missing") from None
    if hashlib.sha256(raw).hexdigest() != ROOT_SHA256:
        raise ValueError("Apple root certificate integrity failure")
    return ssl.create_default_context(cadata=ssl.DER_cert_to_PEM_cert(raw))


# Match DesktopAnisette.swift as a unit, including its empty serial override.
AAUTH_DEVICE_MAC = 2
IDENTITY = {
    "X-MMe-Client-Info": "<MacBookPro13,3> <Mac OS X;26.6;25F84> <com.apple.AuthKit/1 (com.apple.akd/1.0)>",
    "User-Agent": "akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0",
}
_ORIGIN = "https://gsa.apple.com"
_SEQUENCE = (
    ("GET", {"/grandslam/GsService2/lookup"}),
    ("POST", {"/grandslam/MidService/startProvisioning", "/grandslam/MidService/startMachineProvisioning"}),
    ("POST", {"/grandslam/MidService/finishProvisioning", "/grandslam/MidService/finishMachineProvisioning"}),
)


class _Buffer(c.Structure):
    _fields_ = [("data", c.c_void_p), ("size", c.c_size_t)]


class _Request(c.Structure):
    _fields_ = [("url", c.c_char_p), ("method", c.c_char_p), ("headers", c.c_char_p),
                ("body", c.c_void_p), ("size", c.c_size_t)]


class _Response(c.Structure):
    _fields_ = [("status", c.c_long), ("body", _Buffer), ("headers", _Buffer)]


_Transport = c.CFUNCTYPE(c.c_int, c.c_void_p, c.POINTER(_Request), c.POINTER(_Response))


class _Options(c.Structure):
    _fields_ = [("transport", _Transport), ("observer", c.c_void_p), ("clock", c.c_void_p),
                ("context", c.c_void_p)]


class _Config(c.Structure):
    _fields_ = [("directory", c.c_char_p), ("options", c.POINTER(_Options)),
                ("platform", c.c_int), ("mac", c.c_void_p), ("iphone", c.c_void_p),
                ("serial", c.c_char_p), ("headers", c.c_void_p), ("overrides", c.c_char_p),
                ("state", c.c_void_p), ("state_size", c.c_size_t)]


# The headers the working macOS transport (URLSession, DesktopAnisette.swift)
# adds to every ADI provisioning request, measured on macOS. http.client sends
# none of them and asks for an unencoded body instead. Fill them in only where
# apple-auth did not set the header itself, so its own values always win.
URLSESSION_DEFAULTS = (
    ("Accept", "*/*"),
    ("Accept-Language", "en-US,en;q=0.9"),
    ("Accept-Encoding", "gzip, deflate"),
)
OPERATIONS = ("lookup", "start-provisioning", "finish-provisioning")


def request_headers(headers):
    result = dict(headers)
    present = {name.lower() for name in result}
    for name, value in URLSESSION_DEFAULTS:
        if name.lower() not in present:
            result[name] = value
    return result


def decoded_body(data, encoding):
    """Decode as URLSession does before apple-auth sees the body, bounded."""
    encoding = (encoding or "").strip().lower()
    if encoding in ("", "identity"):
        return data
    if encoding not in ("gzip", "deflate"):
        raise ValueError("Unsupported Apple ADI response encoding")
    decoder = zlib.decompressobj(16 + zlib.MAX_WBITS if encoding == "gzip" else zlib.MAX_WBITS)
    try:
        output = decoder.decompress(data, _LIMIT + 1)
    except zlib.error:
        raise ValueError("Invalid Apple ADI response encoding") from None
    if len(output) > _LIMIT or decoder.unconsumed_tail:
        raise ValueError("Apple ADI response exceeded the size limit")
    return output


_PLAIN = frozenset("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 ,:/+.-")


def _plain(value):
    """A short, plain header value for the trace, or None (as DesktopAnisette.swift)."""
    text = (value or "").split(";")[0].strip()
    return text if text and len(text) <= 40 and set(text) <= _PLAIN else None


def trace_entry(operation, status, content_type, retry_after, size, milliseconds):
    """`start-provisioning 200 (text/xml, 412 B, new, http/1.1, tx 1, 88 ms)`.

    The same metadata the macOS transport records; nothing from a body or any
    other header."""
    meta = [_plain(content_type)] if _plain(content_type) else []
    if _plain(retry_after):
        meta.append("retry-after " + _plain(retry_after))
    meta += [f"{size} B", "new", "http/1.1", "tx 1", f"{milliseconds} ms"]
    return f"{operation} {status} ({', '.join(meta)})"


class ProvisioningTransport:
    def __init__(self, allowed):
        self.allowed = allowed
        self.requests = 0
        self.trace = []

    def request(self, url, method, headers, body):
        if not self.allowed or self.requests >= len(_SEQUENCE):
            raise ValueError("Unexpected Apple ADI request")
        wanted, paths = _SEQUENCE[self.requests]
        if wanted != method or url not in {_ORIGIN + path for path in paths}:
            raise ValueError("Unexpected Apple ADI endpoint")
        operation = OPERATIONS[self.requests]
        self.requests += 1
        headers = request_headers(headers)
        # Each attempt uses a new, verified connection. A POST is never replayed.
        for attempt in range(2 if method == "GET" else 1):
            started = time.monotonic()
            connection = http.client.HTTPSConnection("gsa.apple.com", timeout=20, context=apple_tls_context())
            try:
                connection.request(method, url[len(_ORIGIN):], body=body or None, headers=headers)
                with connection.getresponse() as response:
                    data = response.read(_LIMIT + 1)
                    self.trace.append(trace_entry(operation, response.status, response.getheader("Content-Type"),
                                                  response.getheader("Retry-After"), len(data),
                                                  round((time.monotonic() - started) * 1000)))
                    if attempt == 0 and method == "GET" and response.status in (502, 504):
                        continue
                    if len(data) > _LIMIT:
                        raise ValueError("Apple ADI response exceeded the size limit")
                    data = decoded_body(data, response.getheader("Content-Encoding"))
                    return response.status, data, response.getheaders()
            finally:
                connection.close()
        raise ValueError("Apple ADI lookup failed")


class WindowsAnisetteLibrary:
    def __init__(self, path):
        # Resolve the shipped DLL and restrict its import search to its directory
        # and system libraries. Never load a DLL from the ambient PATH.
        self.dll = c.CDLL(str(Path(path).resolve(strict=True)), winmode=0x900)
        buffer = c.POINTER(_Buffer)
        client = c.c_void_p
        api = {
            "client_create": ([c.POINTER(_Config), c.POINTER(client)], c.c_int),
            "client_free": ([client], None),
            "client_provision": ([client], c.c_int),
            "client_headers": ([client, buffer], c.c_int),
            "client_state": ([client, buffer], c.c_int),
            "client_buffer_alloc": ([c.c_size_t, buffer], c.c_int),
            "client_buffer_free": ([buffer], None),
        }
        for name, (arguments, result) in api.items():
            function = getattr(self.dll, "aauth_" + name)
            function.argtypes = arguments
            function.restype = result
            setattr(self, name, function)

    def _copy(self, target, value):
        if self.client_buffer_alloc(len(value), c.byref(target)):
            raise ValueError("Apple ADI response allocation failed")
        if value:
            c.memmove(target.data, value, len(value))

    def _output(self, function, client):
        buffer = _Buffer()
        try:
            if function(client, c.byref(buffer)) or not 0 < buffer.size <= _LIMIT:
                raise ValueError("Invalid Apple ADI output")
            return c.string_at(buffer.data, buffer.size)
        finally:
            self.client_buffer_free(c.byref(buffer))

    def run(self, mode, state=b""):
        if mode not in ("identity", "headers", "provision") or len(state) > _LIMIT:
            raise ValueError("Invalid Apple ADI request")
        if state and mode != "headers" or not state and mode == "headers":
            raise ValueError("Apple ADI mode and state disagree")
        transport = ProvisioningTransport(mode == "provision")

        failures = []

        @_Transport
        def send(_context, request, response):
            try:
                raw = request.contents
                if raw.size > _LIMIT:
                    return 1
                headers = json.loads(raw.headers or b"{}")
                body = c.string_at(raw.body, raw.size) if raw.size else b""
                status, data, fields = transport.request(raw.url.decode("ascii"),
                                                         raw.method.decode("ascii"), headers, body)
                response.contents.status = status
                self._copy(response.contents.body, data)
                self._copy(response.contents.headers, json.dumps(fields).encode())
                return 0
            except ssl.SSLCertVerificationError:
                failures.append("Apple ADI TLS verification failed")
                return 1
            except (OSError, http.client.HTTPException):
                failures.append("Apple ADI connection failed")
                return 1
            except ValueError as error:
                if str(error) in ("Apple root certificate missing", "Apple root certificate integrity failure"):
                    failures.append(str(error))
                return 1
            except Exception:
                # ctypes callbacks must return an error code across the C ABI.
                return 1

        options = _Options(send, None, None, None)
        source = c.create_string_buffer(state)
        config = _Config(None, c.pointer(options), AAUTH_DEVICE_MAC, None, None, b"", None,
                         json.dumps(IDENTITY).encode(), c.addressof(source) if state else None, len(state))
        client = c.c_void_p()
        try:
            if self.client_create(c.byref(config), c.byref(client)):
                raise ValueError("Could not initialise local Windows ADI")
            if mode == "identity":
                return {"identity": dict(IDENTITY)}
            status = self.client_provision(client)
            if failures:
                raise ValueError(failures[0])
            if status:
                failure = {"status": status, "requests": transport.requests}
                if transport.trace:
                    failure["trace"] = " > ".join(transport.trace)
                return failure
            headers = json.loads(self._output(self.client_headers, client))
            result = {"headers": headers}
            if transport.trace:
                result["trace"] = " > ".join(transport.trace)
            if mode == "provision":
                result["state"] = base64.b64encode(self._output(self.client_state, client)).decode("ascii")
            return result
        finally:
            if client:
                self.client_free(client)
            c.memset(c.addressof(source), 0, len(source))
