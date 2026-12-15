#!/usr/bin/python3 -I
"""Zag Loader for Windows: server side of the signed update feed. Holds no key.

Runs as the unprivileged account zagfeed, as the forced SSH command of the
renewal key and from the monitoring timer:

    publish   read a signed release.json on stdin and make it the live feed
    status    print the live release.json
    monitor   check the live feed; exit 2 if it is invalid or expires within 48 hours

A feed is accepted only if the Zag Loader client itself would accept it (the
verifier shipped in the 1.2.1 package, with its pinned key), it is freshly
signed, valid for at least a day, its sequence is higher than every feed
accepted before, it is not an older version, and both packages it names are
already on the server with the signed size and SHA-256. Accepted feeds are
kept in history/ and installed by an atomic rename.
"""
import argparse, base64, datetime as dt, fcntl, hashlib, json, os, sys
from pathlib import Path

LIB = Path('/usr/local/lib/zag-loader/windows-feed')
FEED = Path('/var/lib/zag-loader-feed')
PACKAGES = Path('/var/www/zagloader.app/public/updates/stable/windows-x64')
OPENSSL = '/usr/bin/openssl'
MAX = 65536
WARN_HOURS = 48

a = argparse.ArgumentParser()
a.add_argument('command', nargs='?')
a.add_argument('--lib', type=Path, default=LIB)
a.add_argument('--feed-dir', type=Path, default=FEED)
a.add_argument('--packages', type=Path, default=PACKAGES)
o = a.parse_args()
command = os.environ.get('SSH_ORIGINAL_COMMAND', o.command or '').strip()
sys.path.insert(0, str(o.lib))
import windows_update as wu  # noqa: E402  (the client's own verifier and pinned key)

CURRENT, HISTORY, STATE = o.feed_dir / 'current' / 'release.json', o.feed_dir / 'history', o.feed_dir / 'state.json'


def now():
    return dt.datetime.now(dt.timezone.utc).replace(microsecond=0)


def stamp(value):
    return dt.datetime.fromisoformat(value.replace('Z', '+00:00'))


def payload_of(raw):
    """Signature-checked payload of an accepted feed, even after it has expired."""
    published = stamp(json.loads(base64.b64decode(json.loads(raw)['payload']))['publishedAt'])
    return wu.verify_feed(raw, OPENSSL, wu._TRUSTED, now=published + dt.timedelta(seconds=1))[0]


def version(p):
    return tuple(int(x) for x in p['version'].split('.')), int(p['build'])


def write_atomic(path, data, mode):
    tmp = path.with_name('.' + path.name + '.tmp')
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)
    try:
        with os.fdopen(fd, 'wb') as f:
            f.write(data); f.flush(); os.fsync(f.fileno())
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    finally:
        if tmp.exists(): tmp.unlink()
    d = os.open(path.parent, os.O_RDONLY)
    try: os.fsync(d)
    finally: os.close(d)


def fail(message, code=1):
    print(json.dumps({'ok': False, 'error': message})); sys.exit(code)


def publish():
    raw = sys.stdin.buffer.read(MAX + 1)
    if len(raw) > MAX: fail('feed too large')
    try:
        payload, _ = wu.verify_feed(raw, OPENSSL, wu._TRUSTED)
    except ValueError as e:
        fail(f'rejected by the client verifier: {e}')
    t = now(); published, expires = stamp(payload['publishedAt']), stamp(payload['expiresAt'])
    if not t - dt.timedelta(hours=6) <= published <= t + dt.timedelta(minutes=5): fail('feed is not freshly signed')
    if expires - t < dt.timedelta(hours=24): fail('feed expires within 24 hours')
    for kind, p in payload['packages'].items():
        f = o.packages / p['name']
        if f.is_symlink() or not f.is_file() or f.stat().st_size != p['size']: fail(f'{kind} package {p["name"]} missing or wrong size')
        with open(f, 'rb') as h:
            if hashlib.file_digest(h, 'sha256').hexdigest() != p['sha256']: fail(f'{kind} package {p["name"]} differs from the signed digest')
    with open(o.feed_dir / '.lock', 'a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        state = json.loads(STATE.read_text()) if STATE.exists() else {'sequence': 0}
        highest = state['sequence']
        if CURRENT.exists():
            current = payload_of(CURRENT.read_bytes())
            highest = max(highest, current['sequence'])
            if version(payload) < version(current): fail('older version than the live feed')
        if payload['sequence'] <= highest: fail(f'sequence {payload["sequence"]} is not higher than {highest}')
        HISTORY.mkdir(mode=0o700, exist_ok=True)
        kept = HISTORY / f'release-{payload["sequence"]:010d}.json'
        fd = os.open(kept, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, 'wb') as f:
            f.write(raw); f.flush(); os.fsync(f.fileno())
        write_atomic(CURRENT, raw, 0o644)
        write_atomic(STATE, json.dumps({'sequence': payload['sequence'], 'version': payload['version'], 'build': payload['build'],
                                        'publishedAt': payload['publishedAt'], 'expiresAt': payload['expiresAt'],
                                        'sha256': hashlib.sha256(raw).hexdigest()}).encode(), 0o600)
    print(json.dumps({'ok': True, 'sequence': payload['sequence'], 'version': payload['version'], 'build': payload['build'],
                      'expiresAt': payload['expiresAt'], 'sha256': hashlib.sha256(raw).hexdigest()}))


def monitor():
    if not CURRENT.exists(): fail('no live Windows update feed', 2)
    raw = CURRENT.read_bytes()
    try:
        payload, _ = wu.verify_feed(raw, OPENSSL, wu._TRUSTED)
    except ValueError as e:
        fail(f'live feed is not accepted by clients: {e}', 2)
    hours = (stamp(payload['expiresAt']) - now()).total_seconds() / 3600
    print(json.dumps({'ok': hours >= WARN_HOURS, 'sequence': payload['sequence'], 'version': payload['version'],
                      'build': payload['build'], 'expiresAt': payload['expiresAt'], 'hoursLeft': round(hours, 1)}))
    sys.exit(0 if hours >= WARN_HOURS else 2)


if command == 'publish': publish()
elif command == 'status':
    if not CURRENT.exists(): fail('no live Windows update feed', 2)
    sys.stdout.buffer.write(CURRENT.read_bytes())
elif command == 'monitor': monitor()
else: fail('unsupported command', 64)
