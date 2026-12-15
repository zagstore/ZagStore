"""Checks for windows-feed-receiver.py. Run as an ordinary user; uses temporary folders.

python3 -I test-windows-feed-receiver.py <receiver.py> <lib dir with the shipped windows_update.py> <signed production release.json> <dir with its two packages>

The production feed is checked as published. Negative cases are signed with a
throwaway test key that a copy of the client library trusts instead of the
production key; the receiver code itself is unchanged.
"""
import base64, datetime as dt, hashlib, json, os, shutil, subprocess, sys, tempfile, threading
from pathlib import Path

receiver, lib, prod_feed, packages = map(Path, sys.argv[1:5])
sys.path.insert(0, str(lib))
import windows_update as wu
from windows_release import _encode
n = 0
def check(ok, label, detail=''):
    global n
    if not ok: sys.exit(f'FAIL: {label} {detail}')
    n += 1; print('PASS:', label, flush=True)

work = Path(tempfile.mkdtemp(prefix='zag-feed-test-', dir=packages.parent.parent.parent))
def run(cmd, feed, data=b'', libdir=lib, pk=packages):
    r = subprocess.run(['python3', '-I', str(receiver), cmd, '--lib', str(libdir), '--feed-dir', str(feed), '--packages', str(pk)],
                       input=data, capture_output=True)
    return r.returncode, r.stdout
def fresh(name):
    d = work / name; (d / 'current').mkdir(parents=True); return d

# --- production feed, production key -------------------------------------------------------
raw = prod_feed.read_bytes(); prod = wu.verify_feed(raw, '/usr/bin/openssl', wu._TRUSTED)[0]
f = fresh('prod')
code, out = run('status', f)
check(code == 2, 'status with no live feed reports none')
code, out = run('monitor', f)
check(code == 2, 'monitor with no live feed fails')
published = dt.datetime.fromisoformat(prod['publishedAt'][:-1] + '+00:00')
if dt.datetime.now(dt.timezone.utc) - published < dt.timedelta(hours=6):
    code, out = run('publish', f, raw)
    check(code == 0 and json.loads(out)['sequence'] == prod['sequence'], 'the signed production feed is accepted', out)
    check((f / 'current/release.json').read_bytes() == raw and oct((f / 'current/release.json').stat().st_mode & 0o777) == '0o644', 'installed byte for byte, world-readable')
    code, out = run('status', f)
    check(code == 0 and out == raw, 'status returns the live feed')
    code, out = run('monitor', f)
    check(code == 0 and json.loads(out)['ok'], 'monitor: live feed valid', out)
    code, out = run('publish', f, raw)
    check(code == 1 and b'not higher' in out, 'the same feed is not accepted twice', out)
else:
    print('NOTE: production feed signed more than 6 hours ago; freshness rule rejects it (checked below)')
    code, out = run('publish', f, raw)
    check(code == 1 and b'freshly signed' in out, 'a production feed signed over 6 hours ago is not accepted', out)

# --- throwaway key for every other case ------------------------------------------------------
tlib = work / 'lib'; shutil.copytree(lib, tlib)
key = work / 'k.pem'
subprocess.run(['/usr/bin/openssl', 'genpkey', '-algorithm', 'ed25519', '-out', key], check=True, capture_output=True)
pub = subprocess.run(['/usr/bin/openssl', 'pkey', '-in', key, '-pubout', '-outform', 'DER'], check=True, capture_output=True).stdout[-32:]
src = (tlib / 'windows_update.py').read_text()
old = [l for l in src.splitlines() if l.startswith('_TRUSTED = ')][0]
(tlib / 'windows_update.py').write_text(src.replace(old, f'_TRUSTED = {{"zlw-test": bytes.fromhex("{pub.hex()}")}}'))
def signed(**change):
    t = dt.datetime.now(dt.timezone.utc).replace(microsecond=0)
    p = dict(prod); p.update({'publishedAt': t.strftime('%Y-%m-%dT%H:%M:%SZ'), 'expiresAt': (t + dt.timedelta(days=7)).strftime('%Y-%m-%dT%H:%M:%SZ')}); p.update(change)
    body = _encode(p); m = work / 'm'; m.write_bytes(wu._DOMAIN + body)
    s = subprocess.run(['/usr/bin/openssl', 'pkeyutl', '-sign', '-inkey', key, '-rawin', '-in', m], check=True, capture_output=True).stdout
    return _encode({'schema': 2, 'keyId': 'zlw-test', 'payload': base64.b64encode(body).decode(), 'signature': base64.b64encode(s).decode()})
T = lambda **d: (dt.datetime.now(dt.timezone.utc).replace(microsecond=0) + dt.timedelta(**d)).strftime('%Y-%m-%dT%H:%M:%SZ')
pk = work / 'packages'; pk.mkdir()
for q in packages.iterdir():
    if q.suffix in ('.exe', '.zip'):
        os.link(q, pk / q.name); os.link(q, pk / q.name.replace('1.2.1-build.6', '1.2.0-build.5'))
def older():
    out = {}
    for kind, v in prod['packages'].items():
        out[kind] = {**v, 'name': v['name'].replace('1.2.1-build.6', '1.2.0-build.5'), 'url': v['url'].replace('1.2.1-build.6', '1.2.0-build.5')}
    return out
f = fresh('test')
pub_ = lambda data: run('publish', f, data, tlib, pk)
code, out = pub_(signed(sequence=1)); check(code == 0, 'test key: sequence 1 accepted', out)
code, out = pub_(signed(sequence=2)); check(code == 0, 'renewal: sequence 2 accepted', out)
check(sorted(p.name for p in (f / 'history').iterdir()) == ['release-0000000001.json', 'release-0000000002.json'], 'every accepted feed kept in history')
for label, data, why in [
    ('a replayed lower sequence', signed(sequence=1), b'not higher'),
    ('an equal sequence', signed(sequence=2), b'not higher'),
    ('an older version', signed(sequence=3, version='1.2.0', build=5, packages=older()), b'older version'),
    ('a feed signed by the production key into a test-key store', raw, b'client verifier'),
    ('a modified payload', (lambda e: _encode({**e, 'payload': base64.b64encode(base64.b64decode(e['payload']).replace(b'"sequence":3', b'"sequence":9')).decode()}))(json.loads(signed(sequence=3))), b'client verifier'),
    ('a future publication time', signed(sequence=3, publishedAt=T(hours=1), expiresAt=T(days=7)), b'client verifier'),
    ('a feed signed 7 hours ago', signed(sequence=3, publishedAt=T(hours=-7), expiresAt=T(days=6)), b'freshly signed'),
    ('validity over 7 days', signed(sequence=3, expiresAt=T(days=8)), b'client verifier'),
    ('expiring within 24 hours', signed(sequence=3, expiresAt=T(hours=20)), b'within 24 hours'),
    ('the rehearsal channel', signed(sequence=3, channel='rehearsal'), b'client verifier'),
    ('another architecture', signed(sequence=3, architecture='arm64'), b'client verifier'),
    ('a package digest that does not match the server copy', signed(sequence=3, packages={**prod['packages'], 'portable': {**prod['packages']['portable'], 'sha256': '0' * 64}}), b'differs'),
    ('a package that is not on the server', signed(sequence=3, packages={**prod['packages'], 'installer': {**prod['packages']['installer'], 'name': 'ZagLoader-9.9.9-build.9-windows-x64-unsigned.exe', 'url': prod['packages']['installer']['url'].replace('1.2.1-build.6', '9.9.9-build.9')}}), b''),
    ('more than 64 KiB', b' ' * 70000, b'too large'),
    ('not JSON', b'hello', b'client verifier')]:
    before = (f / 'current/release.json').read_bytes()
    code, out = pub_(data)
    check(code != 0 and why in out and (f / 'current/release.json').read_bytes() == before, f'rejected, live feed unchanged: {label}', out[:200])
code, out = pub_(signed(sequence=10)); check(code == 0, 'a sequence gap is allowed (higher is enough)')
code, out = run('unknown', f, b'', tlib); check(code == 64, 'unsupported commands refused')
env = dict(os.environ, SSH_ORIGINAL_COMMAND='status; rm -rf /')
r = subprocess.run(['python3', '-I', str(receiver), '--lib', str(tlib), '--feed-dir', str(f), '--packages', str(packages)], env=env, capture_output=True)
check(r.returncode == 64, 'a forced-command session cannot run anything but publish, status or monitor')
env['SSH_ORIGINAL_COMMAND'] = 'status'
r = subprocess.run(['python3', '-I', str(receiver), 'publish', '--lib', str(tlib), '--feed-dir', str(f), '--packages', str(packages)], env=env, capture_output=True)
check(r.returncode == 0 and r.stdout == (f / 'current/release.json').read_bytes(), 'the SSH command selects the action, not the arguments')

# Concurrent publications of the same next sequence: exactly one wins.
a, b = signed(sequence=11), signed(sequence=11)
results = []
ts = [threading.Thread(target=lambda d=d: results.append(pub_(d)[0])) for d in (a, b)]
[t.start() for t in ts]; [t.join() for t in ts]
check(sorted(results) == [0, 1], 'two simultaneous publications of one sequence: one accepted, one refused', results)
check(not [p for p in (f / 'current').iterdir() if p.name != 'release.json'], 'no temporary files left behind')
# Expiry monitoring with a short-lived feed.
g = fresh('expiry'); run('publish', g, signed(sequence=1, expiresAt=T(hours=30)), tlib, pk)
code, out = run('monitor', g, b'', tlib, pk)
check(code == 2 and json.loads(out)['ok'] is False and 25 < json.loads(out)['hoursLeft'] < 31, 'monitor alerts when under 48 hours remain', out)
code, out = run('publish', g, signed(sequence=2), tlib, pk)
code, out = run('monitor', g, b'', tlib, pk)
check(code == 0 and json.loads(out)['ok'], 'monitor clears after renewal', out)
shutil.rmtree(work)
print(f'SUCCESS: {n} receiver checks passed')
