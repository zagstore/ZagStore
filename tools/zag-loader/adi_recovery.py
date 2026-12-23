"""Windows: set up a new local ADI device for one Apple ID, keeping the old one.

Only ever started by an explicit, confirmed user action in Zag Loader for
Windows, after Apple declined a sign-in (-29004) that used a saved ADI profile.
Nothing else calls it, and it never signs in or provisions by itself: the next
sign-in shows the normal ADI consent dialog and provisions a fresh profile.

Order, so that an interruption at any point leaves a usable state:
1. copy the active profile to a new archive record and read it back;
2. add the archive to this Apple ID's archive index and read it back;
3. only then remove the active profile, and confirm it is gone.
Running it again after an interruption finishes the same archive instead of
creating a second one. Archives are never deleted here.

Only this Apple ID's profile, archive and index records are read or written.
Sessions, other Apple IDs, certificates, apps and pairings are not touched.
"""

import hashlib
import json
import re
import time

from desktop import require, scope

PROFILE = "clean-room-windows-parity-v1"
ARCHIVE_LIMIT = 5
# At most one new device per Apple ID per day: no recovery loops.
COOLDOWN_SECONDS = 24 * 60 * 60
ARCHIVE_FAILED = "The current authentication device could not be archived. Nothing was changed."
REMOVE_FAILED = ("The current authentication device was archived, but it could not be set aside. "
                 "Try again; nothing was lost.")


def _account(email):
    require(type(email) is str and 0 < len(email) <= 320 and email == email.strip()
            and email.isascii() and "@" in email, "Invalid Apple ID")
    return email.casefold()


def active_item(email):
    return scope("anisette", PROFILE, _account(email))


def index_item(email):
    return scope("anisette-archive-index-v1", PROFILE, _account(email))


def archive_item(email, archive_id):
    return scope("anisette-archive-v1", PROFILE, _account(email), archive_id)


def _entries(store, email):
    raw = store.read(index_item(email))
    if raw is None:
        return []
    try:
        entries = json.loads(raw)
    except ValueError:
        raise ValueError("Invalid ADI archive index") from None
    require(type(entries) is list and len(entries) <= ARCHIVE_LIMIT and all(
        type(entry) is dict and set(entry) == {"id", "created", "sha256"}
        and type(entry["id"]) is str and re.fullmatch(r"[0-9]{1,12}-[0-9a-f]{16}", entry["id"])
        and type(entry["created"]) is int and entry["created"] >= 0
        and type(entry["sha256"]) is str and re.fullmatch(r"[0-9a-f]{64}", entry["sha256"])
        for entry in entries), "Invalid ADI archive index")
    return entries


def _verified_write(store, item, value):
    try:
        store.write(item, value)
        stored = store.read(item)
    except (OSError, ValueError):
        raise ValueError(ARCHIVE_FAILED) from None
    require(stored == value, ARCHIVE_FAILED)


def recover(store, email, now=None):
    """Archive and set aside this Apple ID's active ADI profile.

    Returns {"recovered": True, "archives": n} or {"recovered": False,
    "reason": "no_profile" | "recent" | "limit"}; raises ValueError with a
    user-facing message if the archive cannot be verified (nothing changed)."""
    now = int(time.time()) if now is None else now
    active = store.read(active_item(email))
    if active is None:
        return {"recovered": False, "reason": "no_profile"}
    entries = _entries(store, email)
    digest = hashlib.sha256(active).hexdigest()
    latest = entries[-1] if entries else None
    if latest is not None and latest["sha256"] == digest:
        # Interrupted after this same profile was archived: verify and finish.
        require(store.read(archive_item(email, latest["id"])) == active, ARCHIVE_FAILED)
    else:
        if latest is not None and 0 <= now - latest["created"] < COOLDOWN_SECONDS:
            return {"recovered": False, "reason": "recent"}
        if len(entries) >= ARCHIVE_LIMIT:
            return {"recovered": False, "reason": "limit"}
        archive_id = f"{now}-{digest[:16]}"
        _verified_write(store, archive_item(email, archive_id), active)
        entries = entries + [{"id": archive_id, "created": now, "sha256": digest}]
        _verified_write(store, index_item(email), json.dumps(entries, separators=(",", ":")).encode())
    try:
        store.delete(active_item(email))
        removed = store.read(active_item(email)) is None
    except (OSError, ValueError):
        removed = False
    require(removed, REMOVE_FAILED)
    return {"recovered": True, "archives": len(entries)}
