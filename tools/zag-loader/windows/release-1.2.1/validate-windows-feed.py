"""Validate the signed Windows feed with the client code shipped in the package.

python3 -I validate-windows-feed.py <payload tools/zag-loader dir> <feed dir> <openssl 3>
"""
import base64, datetime as dt, hashlib, json, subprocess, sys, tempfile
from pathlib import Path
tools, feed, openssl = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
sys.path.insert(0, str(tools))
import windows_update as wu
from windows_release import _encode
n = 0
def check(ok, label):
    global n
    if not ok: sys.exit('FAIL: ' + label)
    n += 1; print('PASS:', label)
def fails(fn, text):
    try: fn()
    except ValueError as e: return text in str(e)
    return False

raw = (feed / 'release.json').read_bytes()
payload, contents = wu.verify_feed(raw, openssl, wu._TRUSTED)
env = json.loads(raw)
check(env['keyId'] == 'zlw-2571e55c8e90' and payload['channel'] == 'release' and payload['sequence'] == 1,
      'signed by the pinned production key zlw-2571e55c8e90, release channel, sequence 1')
check((payload['version'], payload['build'], payload['platform'], payload['architecture']) == ('1.2.1', 6, 'windows', 'x64'), 'release 1.2.1 (6), windows x64')
for kind, name in (('installer', 'ZagLoader-1.2.1-build.6-windows-x64-unsigned.exe'), ('portable', 'ZagLoader-1.2.1-build.6-windows-x64.zip')):
    p = payload['packages'][kind]; data = (feed / name).read_bytes()
    check(p['name'] == name and p['url'] == 'https://zagloader.zagstore.app/updates/stable/windows-x64/' + name
          and p['sha256'] == hashlib.sha256(data).hexdigest() and p['size'] == len(data), f'{kind}: URL, SHA-256 and size match the package')

# Version comparison: 1.2.1 (6) is current in both modes; older builds are offered the right package.
for mode in ('installed', 'portable'):
    check(wu.evaluate(payload, '1.2.1', 6, mode, 26100)['status'] == 'current', f'1.2.1 (6) {mode} reports up to date')
    check(wu.evaluate(payload, '1.2.2', 1, mode, 26100)['status'] == 'current', f'a newer local version ({mode}) is never downgraded')
a = wu.evaluate(payload, '1.2.1', 5, 'installed', 26100)
check(a['status'] == 'available' and a['kind'] == 'installer' and a['name'].endswith('-unsigned.exe'), 'an older installed copy is offered the installer')
a = wu.evaluate(payload, '1.2.0', 5, 'portable', 19041)
check(a['status'] == 'available' and a['kind'] == 'portable' and a['name'].endswith('.zip'), 'an older portable copy is offered the portable ZIP')
check(wu.evaluate(payload, '1.2.0', 5, 'installed', 18363)['status'] == 'unsupported', 'Windows builds below 19041 are told the update is unsupported')
check(fails(lambda: wu.evaluate(payload, '1.2.0', 5, 'arm64', 26100), 'installation mode'), 'an unknown installation mode is refused')

# Signature, key, expiry.
bad = json.loads(raw); sig = bytearray(base64.b64decode(bad['signature'])); sig[0] ^= 1
bad['signature'] = base64.b64encode(bytes(sig)).decode()
check(fails(lambda: wu.verify_feed(_encode(bad), openssl, wu._TRUSTED), 'signature is invalid'), 'a modified signature is rejected')
bad = json.loads(raw); body = bytearray(base64.b64decode(bad['payload'])); body[body.index(b'"sequence":1') + 11] = ord('2')
bad['payload'] = base64.b64encode(bytes(body)).decode()
check(fails(lambda: wu.verify_feed(_encode(bad), openssl, wu._TRUSTED), 'signature is invalid'), 'a modified payload is rejected')
bad = json.loads(raw); bad['keyId'] = 'zlw-000000000000'
check(fails(lambda: wu.verify_feed(_encode(bad), openssl, wu._TRUSTED), 'not trusted'), 'an unknown key is rejected')
published = dt.datetime.fromisoformat(payload['publishedAt'][:-1] + '+00:00'); expires = dt.datetime.fromisoformat(payload['expiresAt'][:-1] + '+00:00')
check(expires - published == dt.timedelta(days=7), 'valid for exactly 7 days, until ' + payload['expiresAt'])
check(fails(lambda: wu.verify_feed(raw, openssl, wu._TRUSTED, now=expires), 'expired'), 'refused once expired')
check(fails(lambda: wu.verify_feed(raw, openssl, wu._TRUSTED, now=published - dt.timedelta(seconds=1)), 'not valid yet'), 'refused before its publication time')

# Architecture and metadata checks, with a throwaway test key (production key untouched).
with tempfile.TemporaryDirectory() as d:
    key = Path(d) / 'k.pem'
    subprocess.run([openssl, 'genpkey', '-algorithm', 'ed25519', '-out', key], check=True, capture_output=True)
    pub = subprocess.run([openssl, 'pkey', '-in', key, '-pubout', '-outform', 'DER'], check=True, capture_output=True).stdout[-32:]
    def signed(change):
        p = dict(payload); p.update(change); body = _encode(p); m = Path(d) / 'm'; m.write_bytes(wu._DOMAIN + body)
        s = subprocess.run([openssl, 'pkeyutl', '-sign', '-inkey', key, '-rawin', '-in', m], check=True, capture_output=True).stdout
        return _encode({'schema': 2, 'keyId': 'test', 'payload': base64.b64encode(body).decode(), 'signature': base64.b64encode(s).decode()})
    keys = {'test': pub}
    check(wu.verify_feed(signed({}), openssl, keys)[0]['version'] == '1.2.1', 'control: the same payload under a test key verifies')
    check(fails(lambda: wu.verify_feed(signed({'architecture': 'arm64'}), openssl, keys), 'metadata is invalid'), 'a feed for another architecture is rejected')
    check(fails(lambda: wu.verify_feed(signed({'channel': 'rehearsal'}), openssl, keys), 'metadata is invalid'), 'a rehearsal-channel feed is rejected by production clients')
    pk = json.loads(json.dumps(payload['packages'])); pk['installer']['url'] = 'https://example.invalid/' + pk['installer']['name']
    check(fails(lambda: wu.verify_feed(signed({'packages': pk}), openssl, keys), 'package metadata is invalid'), 'a package URL off the update host is rejected')

# Download checksums and failure handling, with the network replaced by local files.
def fake_fetch(source):
    def fetch(url, limit, output, timeout, rehearsal):
        if url.endswith('release.json'): output.write(raw); return
        output.write(source(url.rsplit('/', 1)[1]))
    return fetch
wu._record_accepted = lambda *a, **k: None
class Store: directory = Path(tempfile.mkdtemp())
import contextlib
wu._history_lock = lambda directory: contextlib.nullcontext()
for mode, name in (('installed', 'ZagLoader-1.2.1-build.6-windows-x64-unsigned.exe'), ('portable', 'ZagLoader-1.2.1-build.6-windows-x64.zip')):
    with tempfile.TemporaryDirectory() as d:
        wu._fetch = fake_fetch(lambda n: (feed / n).read_bytes())
        r = wu.download(openssl, '1.2.0', 5, mode, directory=Path(d), windows_build=26100, store=Store())
        check(r['status'] == 'ready' and Path(r['path']).read_bytes() == (feed / name).read_bytes(), f'{mode}: an older copy downloads and verifies {name}')
        r = wu.download(openssl, '1.2.1', 6, mode, directory=Path(d), windows_build=26100, store=Store())
        check(r['status'] == 'current', f'{mode}: 1.2.1 (6) downloads nothing')
    with tempfile.TemporaryDirectory() as d:
        wu._fetch = fake_fetch(lambda n: (feed / n).read_bytes()[:-1] + b'X')
        check(fails(lambda: wu.download(openssl, '1.2.0', 5, mode, directory=Path(d), windows_build=26100, store=Store()), 'differs from the signed release')
              and not any(Path(d).iterdir()), f'{mode}: a corrupted package is rejected and deleted')
def offline(url, limit, output, timeout, rehearsal): raise OSError('offline')
wu._fetch = offline
import io, contextlib as cl
buf = io.StringIO()
with cl.redirect_stdout(buf): wu._feed_main(['check', '--openssl', openssl, '--version', '1.2.1', '--build', '6', '--mode', 'installed'])
out = json.loads(buf.getvalue())
check(out['status'] == 'error' and 'current' not in json.dumps(out), 'an unreachable feed reports an error, never "up to date"')
print(f'SUCCESS: {n} Windows update checks passed')
