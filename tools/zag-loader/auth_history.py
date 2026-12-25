"""Bounded local history of the sanitised authentication timeline.

The desktop apps (macOS and Windows) name the file in ZAG_AUTH_HISTORY:
  macOS:   ~/Library/Application Support/Zag Loader/Diagnostics/auth-history.jsonl
  Windows: %LOCALAPPDATA%\\Zag Loader\\Diagnostics\\auth-history.jsonl
Without it nothing is written (command line, tests).

Only events that desktop.auth_timeline has already validated field by field
reach this module: phase names, integers, booleans, fixed words, sanitised
request traces and Apple's redacted message. Never passwords, verification
codes, tokens, Anisette or ADI data, account names or response bodies. Each
line also gets the UTC time and a random per-run tag that groups one operation.

The file is per user (0600 in a 0700 directory), bounded to MAX_EVENTS lines
and MAX_BYTES, and rewritten atomically. A failure here never affects sign-in.
"""
import json
import os
import secrets
import tempfile
import time

MAX_EVENTS = 500
MAX_BYTES = 256 * 1024
MAX_LINE = 6000
FILE_NAME = "auth-history.jsonl"
RUN = secrets.token_hex(4)


def path():
    """The history file the desktop app named, or None."""
    value = os.environ.get("ZAG_AUTH_HISTORY", "")
    if not value or not os.path.isabs(value) or os.path.basename(value) != FILE_NAME:
        return None
    return value


def _existing(target):
    try:
        if os.path.getsize(target) > 4 * MAX_BYTES:
            return []
        with open(target, "r", encoding="utf-8") as handle:
            lines = handle.read().splitlines()
    except (OSError, UnicodeDecodeError):
        return []
    kept = []
    for line in lines:
        try:
            item = json.loads(line)
        except ValueError:
            continue
        if isinstance(item, dict) and item.get("type") == "auth_timeline" and len(line) <= MAX_LINE:
            kept.append(line)
    return kept


def record(event, *, now=None):
    """Append one validated timeline event; never raises."""
    target = path()
    if target is None or not isinstance(event, dict) or event.get("type") != "auth_timeline":
        return False
    try:
        stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() if now is None else now))
        line = json.dumps(dict(event, at=stamp, run=RUN), ensure_ascii=False, separators=(",", ":"))
        if len(line) > MAX_LINE:
            return False
        directory = os.path.dirname(target)
        os.makedirs(directory, mode=0o700, exist_ok=True)
        lines = _existing(target) + [line]
        lines = lines[-MAX_EVENTS:]
        while len(lines) > 1 and sum(len(item.encode("utf-8")) + 1 for item in lines) > MAX_BYTES:
            lines.pop(0)
        handle, temporary = tempfile.mkstemp(prefix=".auth-history-", dir=directory)
        try:
            with os.fdopen(handle, "w", encoding="utf-8") as output:
                output.write("\n".join(lines) + "\n")
            if os.name != "nt":
                os.chmod(temporary, 0o600)
            os.replace(temporary, target)
        except BaseException:
            try:
                os.unlink(temporary)
            except OSError:
                pass
            raise
        return True
    except (OSError, ValueError, TypeError):
        return False
