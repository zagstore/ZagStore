#!/usr/bin/env python3
"""Activate an approved Zag Store release in production (stable or beta).

Successor of the one-off Beta 9 promotion script, with the same safeguards
(read-only preflight, drained signing worker, protected-file guard, typed
confirmation, verified backups and automatic restore) and no release-specific
constants. Runs on zagstore-prod-01 as root:

    activate.py check  --ipa FILE --version 1.0.1 --build 10 --classification stable --released 2026-12-..Z
    activate.py apply  (same arguments)
    activate.py verify --version 1.0.1 --build 10 --classification stable --released ...

Classification (what the release is) is separate from the registry channels
that point to it. A stable release is approved for the stable and beta
channels; a beta release only for the beta channel, so stable subscribers
never receive a beta. The website, BYOC signing and the official source serve
the stable entry when one exists, otherwise the beta entry; the two worker
release pins always follow that served release.

The previous release is read from the live worker pin and must agree with the
served registry entry and the legacy current.json (see
zag-production-reconcile.py). Nothing is assumed. Signed update manifests are
never touched here.
"""
import argparse, datetime as dt, fcntl, hashlib, json, os, plistlib, pwd, re, shutil, socket, stat, subprocess, sys, tempfile, time, urllib.request, zipfile
from pathlib import Path

BASE = Path('/opt/zagstore/signing-engine'); S = BASE/'services'; SITE = Path('/var/www/zagstore.app')
PLUGIN = SITE/'public/wp-content/plugins/zagstore-byoc-installer'; M = SITE/'zag-approved-releases.json'
PRE = Path('/opt/zagstore/safari-test-byoc-70801'); RECORDS = Path('/var/backups/zagstore-production-releases')
LOCK = '/run/lock/zag-production-byoc-migration.lock'
JOB = S/'byoc_signing_job.py'; MAIN = S/'byoc_signing_worker_main.py'; LEGACY = BASE/'releases/current.json'
PREVIEW = Path('/var/www/zagstore-preview/zag-approved-releases.json')
SIGNER = BASE/'bin/zsign-beta8'; TOOL = S/'bin/zag-pkcs12-tool'
# Pinned as observed by the Beta 9 promotion; any drift stops the preflight.
ZSHA = '615edba2606da2805b5d63a4018eb41cc73726be185be463f5e5ed30d50e6e34'
TSHA = '9751f34e64236a1c8f53a6eb88162db7697134f6790e68f37301e79d68cea723'
SHARED = '7fa0279a13b6d482168004356f4128d6b08d907d93139443caa702a5d9cc7f10'
APPROVER_SHA = 'aca9747f9783d23f159984d7b5d72ea97de9991d859293f71c13e9cbf9f4c6f5'
SIGN = 'zag-byoc-signing.service'; GATE = 'zag-byoc-private-gateway.service'; SOCK = 'zag-byoc-signing.socket'; DEL = 'zag-byoc-delivery.service'
WORKER = 'zag-byoc-worker'; HTTP = 'zag-byoc-http'; WP = 'zagwp-prod'
PY_NAMES = set('byoc_async_signing byoc_cert_handoff byoc_credential_frames byoc_credential_validation byoc_frame_signing_bridge byoc_gateway_transport byoc_http_gateway byoc_job_intake byoc_milestone_protocol byoc_pkcs12_policy byoc_signing_job byoc_signing_progress byoc_signing_socket_handler byoc_signing_worker_main byoc_zsign_processor'.split())
PIN = re.compile(r"^TRUSTED_SOURCE_SHA256 = '([a-f0-9]{64})'$", re.M)
APP_ID = 'app.zagstore.ios'
LIB = Path('/usr/local/lib/zag-release')


def require(ok, msg):
    if not ok: raise RuntimeError(msg)


def identity_module():
    if 'zag_release_identity' not in sys.modules:
        for path in (LIB, LIB/'zag_release_identity.py'):
            st = path.lstat(); require(st.st_uid == 0 and not st.st_mode & 0o022 and not stat.S_ISLNK(st.st_mode), 'Unsafe release identity library')
        sys.path.insert(0, str(LIB))
    import zag_release_identity
    return zag_release_identity


def sha(p):
    with open(p, 'rb') as f: return hashlib.file_digest(f, 'sha256').hexdigest()


def run(*args, **kw): return subprocess.run([str(a) for a in args], check=True, **kw)


def asuser(user, *args, **kw): return run('runuser', '-u', user, '--', *args, **kw)


def regular(p):
    st = p.lstat(); require(stat.S_ISREG(st.st_mode) and not p.is_symlink() and st.st_nlink == 1, f'Unsafe file: {p}'); return st


def live_file(p):
    st = regular(p)
    if p in (PLUGIN/'assets/digital-seal-install.js', PLUGIN/'assets/handoff.js'):
        wp = pwd.getpwnam(WP); mode = stat.S_IMODE(st.st_mode)
        site_owned = st.st_uid in (0, wp.pw_uid) and not mode & 0o7002 and (not mode & 0o020 or st.st_gid == wp.pw_gid)
        require(site_owned or (st.st_uid, st.st_gid, mode) == (0, 33, 0o664), f'Unexpected website asset permissions: {p}')
        require(p.resolve() == p, f'Unexpected symlink in asset path: {p}')
    else:
        require(st.st_uid == 0 and not st.st_mode & 0o022, f'Unsafe live permissions: {p}')
    return st


def check_units():
    for unit in (SIGN, GATE, SOCK, DEL): run('systemctl', 'is-active', '--quiet', unit)


def atomic(src, dst, template=None, mode=0o640, group=0):
    fd, tmp = tempfile.mkstemp(prefix='.zag-release-', dir=dst.parent); tmp = Path(tmp)
    try:
        with os.fdopen(fd, 'wb') as f, open(src, 'rb') as inp: shutil.copyfileobj(inp, f); f.flush(); os.fsync(f.fileno())
        if template:
            expected = template.stat()
            run('cp', '--attributes-only', '--preserve=mode,ownership', template, tmp)
            actual = tmp.stat()
            require((actual.st_uid, actual.st_gid, stat.S_IMODE(actual.st_mode)) == (expected.st_uid, expected.st_gid, stat.S_IMODE(expected.st_mode)), 'Permission preservation failed: ' + str(dst))
        else: os.chown(tmp, 0, group); os.chmod(tmp, mode)
        require(sha(tmp) == sha(src), 'Atomic copy digest mismatch')
        os.replace(tmp, dst); d = os.open(dst.parent, os.O_DIRECTORY)
        try: os.fsync(d)
        finally: os.close(d)
    finally: tmp.unlink(missing_ok=True)


def health():
    for _ in range(30):
        try:
            check_units()
            with urllib.request.urlopen('http://127.0.0.1:18743/health', timeout=3) as r:
                if b'GATEWAY_READY' in r.read(4096): return
        except (OSError, subprocess.CalledProcessError): pass
        time.sleep(1)
    raise RuntimeError('Production health check failed')


def invariants():
    require(sha(Path('/opt/zagstore/zsign/bin/zsign')) == SHARED, 'Shared signer drift')
    require(sha(PRE/'bin/zsign') == ZSHA and sha(PRE/'bin/zag-pkcs12-tool') == TSHA, 'Preview executable drift')
    require(sha(S/'approve_byoc_release.py') == APPROVER_SHA, 'Approval helper drift')
    require((PLUGIN/'handoff-live').is_file(), 'Production handoff marker missing')
    for unit in ('zagstore-byoc-retention.timer', 'zagstore-quarantine-retention.timer'): run('systemctl', 'is-active', '--quiet', unit)


def inspect_ipa(ipa, release, minimum):
    with zipfile.ZipFile(ipa) as z:
        names = z.namelist(); pl = [n for n in names if re.fullmatch(r'Payload/[^/]+\.app/Info\.plist', n)]
        require(len(pl) == 1 and z.testzip() is None, 'Invalid IPA'); info = plistlib.loads(z.read(pl[0]))
        require(len(names) == len(set(names)) and not any(n.endswith(('/embedded.mobileprovision', '/ZagInstallAttribution.json')) for n in names), 'IPA contains a profile or attribution')
    require((info['CFBundleIdentifier'], info['CFBundleShortVersionString'], str(info['CFBundleVersion']), info['MinimumOSVersion'])
            == (APP_ID, release.version, release.build, minimum), 'Wrong release identity')
    require(info.get('ZagReleaseChannel') == release.classification, 'IPA classification differs from the release classification')
    schemes = [v for t in info.get('CFBundleURLTypes', []) for v in t.get('CFBundleURLSchemes', [])]
    require('zagstore' in schemes and 'zagstore-test' not in schemes, 'Wrong URL schemes')
    return info


def import_check(folder):
    for user, mods in ((WORKER, 'byoc_pkcs12_policy, byoc_credential_validation, byoc_zsign_processor, byoc_signing_job, byoc_frame_signing_bridge, byoc_signing_socket_handler'),
                       (HTTP, 'byoc_cert_handoff, byoc_http_gateway, byoc_async_signing, byoc_signing_progress')):
        asuser(user, '/usr/bin/python3', '-I', '-B', '-c', f'import sys; sys.path[:0] = [{str(folder)!r}, {str(S)!r}]; import {mods}')


def signer_help(signer):
    p = subprocess.run(['runuser', '-u', WORKER, '--', str(signer), '-h'], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=15)
    text = p.stdout.decode(errors='replace')
    missing = [f for f in ('-k', '-p', '-m', '-e', '-b', '-t', '-o', '-q') if not re.search(r'(?<![\w-])' + re.escape(f) + r'(?![\w-])', text)]
    require(p.returncode in (0, 1, 255) and 'Usage: zsign' in text and not missing, f'Signer usage check failed: exit={p.returncode}; missing={missing}')


def write_record(r, state):
    p = r/'.record.tmp'; p.write_text(json.dumps(state, indent=2) + '\n'); os.chmod(p, 0o600); os.replace(p, r/'record.json')


def drain():
    for _ in range(180):
        if subprocess.run(['pgrep', '-u', WORKER, '-f', 'zsign|zag-pkcs12-tool|openssl'], stdout=subprocess.DEVNULL).returncode == 1: break
        time.sleep(1)
    else: raise RuntimeError('Worker still signing')
    run('systemctl', 'stop', GATE)
    for _ in range(180):
        x = run('ss', '-xHn', 'state', 'established', stdout=subprocess.PIPE, text=True).stdout
        busy = '/run/zag-byoc-signing.sock' in x or subprocess.run(['pgrep', '-u', WORKER, '-f', 'zsign|zag-pkcs12-tool|openssl'], stdout=subprocess.DEVNULL).returncode == 0
        if not busy: break
        time.sleep(1)
    else: raise RuntimeError('Signing worker did not drain')
    run('systemctl', 'stop', SOCK, SIGN)


def start():
    run('systemctl', 'start', SOCK, SIGN, GATE); health()


PHP = r'''function add_action(...$a) {} function add_filter(...$a) {} function add_shortcode(...$a) {} function esc_html($s) {return htmlspecialchars($s, ENT_QUOTES, 'UTF-8');} define('ABSPATH',$argv[1]); require $argv[2]; echo zag_byoc_version_block();'''


def rendered_version_block():
    return asuser(WP, 'php', '-r', PHP, str(SITE/'public') + '/', PLUGIN/'zagstore-byoc-installer.php', stdout=subprocess.PIPE, text=True).stdout


def renderer(release, released):
    date = dt.datetime.strptime(released, '%Y-%m-%dT%H:%M:%SZ').strftime('%-d %B %Y')
    r = rendered_version_block()
    label = f'<strong>{release.label}</strong>'
    require(label in r and f'Build {release.build} ' in r and date in r, f'Unexpected dynamic renderer metadata: {r[:300]}')
    print(f'PASS: Dynamic renderer shows {release.label}, Build {release.build}', flush=True)


def protected():
    paths = [PREVIEW, SIGNER, TOOL, PLUGIN/'zagstore-byoc-installer.php', PLUGIN/'assets/digital-seal-install.js', PLUGIN/'assets/handoff.js']
    paths += [S/(n + '.py') for n in sorted(PY_NAMES) if S/(n + '.py') not in (JOB, MAIN)]
    return {str(p): sha(p) for p in paths}


def registry():
    live_file(M)
    def unique(pairs):
        out = {}
        for k, v in pairs:
            require(k not in out, 'Duplicate registry key: ' + k); out[k] = v
        return out
    data = json.loads(M.read_bytes(), object_pairs_hook=unique)
    require(isinstance(data.get('channels'), dict), 'Invalid production registry')
    return data


def served_channel(data):
    return 'stable' if 'stable' in data['channels'] else 'beta'


def entry_release(ids, entry):
    """The identity a registry entry records. Entries written before
    classification existed are betas with their beta number (Beta 9)."""
    classification = entry.get('classification', 'beta')
    return ids.ReleaseIdentity(entry['version'], str(entry['build']), classification, entry.get('beta') if classification == 'beta' else None)


def live_state(ids):
    """The release production serves now, cross-checked in every place."""
    data = registry(); channel = served_channel(data); entry = data['channels'][channel]
    pins = PIN.findall(JOB.read_text()); require(len(pins) == 1, 'Expected exactly one worker digest pin')
    old = pins[0]
    old_ipa = BASE/'releases'/f'zagstore-{old}.ipa'
    require(MAIN.read_text().count(str(old_ipa)) == 1, 'Worker IPA path pin does not match the digest pin')
    require(entry['sha256'] == old, f'The served {channel} registry entry does not match the worker pin')
    for p in (old_ipa, Path(entry['ipa_path'])):
        live_file(p); require(sha(p) == old, 'Production IPA bytes differ from the pin: ' + str(p))
    legacy = json.loads(LEGACY.read_text())
    require(legacy == {'build': str(entry['build']), 'bundle_id': APP_ID, 'filename': old_ipa.name, 'sha256': old, 'version': entry['version']},
            'Legacy current.json does not describe the served release; run zag-production-reconcile.py first')
    release = entry_release(ids, entry)
    renderer(release, entry['released'])
    return data, channel, entry, old, old_ipa, release


def verify_live(ids, release, sha256, released, minimum):
    data = registry(); channel = served_channel(data); entry = data['channels'][channel]
    require(entry_release(ids, entry) == release and entry['sha256'] == sha256 and entry['minimum_ios'] == minimum and entry['released'] == released,
            'Unexpected production registry')
    ipa = BASE/'releases'/f'zagstore-{sha256}.ipa'
    for p in (ipa, Path(entry['ipa_path'])):
        live_file(p); require(sha(p) == sha256, 'Production IPA mismatch: ' + str(p))
    asuser(WORKER, 'test', '-r', ipa)
    require(PIN.findall(JOB.read_text()) == [sha256], 'Job digest pin mismatch')
    require(MAIN.read_text().count(str(ipa)) == 1, 'Worker IPA path pin mismatch')
    require(json.loads(LEGACY.read_text())['sha256'] == sha256, 'Legacy current.json mismatch')
    require(str(SIGNER) in (S/'byoc_zsign_processor.py').read_text(), 'Production signer path drift')
    require(sha(SIGNER) == ZSHA and sha(TOOL) == TSHA, 'Production certificate signer drift')
    renderer(release, released); invariants(); health()
    return data


def plan(ids, args):
    release = ids.ReleaseIdentity(args.version, str(args.build), args.classification, args.beta)
    channels = ('stable', 'beta') if release.is_stable else ('beta',)
    dt.datetime.strptime(args.released, '%Y-%m-%dT%H:%M:%SZ')
    return release, channels


def preflight(ids, args):
    release, channels = plan(ids, args)
    require(shutil.disk_usage(BASE).free > 3 * 1024**3, 'Insufficient disk reserve')
    data, served, entry, old, old_ipa, old_release = live_state(ids)
    new = sha(args.ipa)
    info = inspect_ipa(args.ipa, release, args.minimum_ios)
    # The order installed apps use; never re-activate an older release.
    require(release.order() > old_release.order(), f'{release.label} ({release.build}) is not newer than the served {old_release.label} ({old_release.build})')
    for channel in channels:
        current = data['channels'].get(channel)
        if current: require(release.order() > entry_release(ids, current).order(), f'Not newer than the {channel} registry entry')
    served_after = 'stable' if (release.is_stable or 'stable' in data['channels']) else 'beta'
    moves_pin = served_after in channels
    new_ipa = BASE/'releases'/f'zagstore-{new}.ipa'
    job = JOB.read_text(); main = MAIN.read_text()
    if moves_pin:
        require(job.count(f"TRUSTED_SOURCE_SHA256 = '{old}'") == 1 and main.count(str(old_ipa)) == 1, 'Unexpected release pin layout')
        job = job.replace(f"TRUSTED_SOURCE_SHA256 = '{old}'", f"TRUSTED_SOURCE_SHA256 = '{new}'", 1)
        main = main.replace(str(old_ipa), str(new_ipa), 1)
        compile(job, str(JOB), 'exec'); compile(main, str(MAIN), 'exec')
    for p in (JOB, MAIN, LEGACY): live_file(p)
    if new_ipa.exists() or new_ipa.is_symlink(): live_file(new_ipa); require(sha(new_ipa) == new, 'Existing staged IPA mismatch')
    signer_help(SIGNER); import_check(S); invariants(); health()
    print(f'PASS: Read-only preflight. {old_release.label} ({old_release.build}) -> {release.label} ({release.build}); '
          f'registry channels {", ".join(channels)}; worker pins {"move" if moves_pin else "unchanged"}', flush=True)
    return dict(release=release, channels=channels, data=data, old=old, old_ipa=old_ipa, old_approved=Path(entry['ipa_path']),
                new=new, new_ipa=new_ipa, job=job, main=main, moves_pin=moves_pin, served_after=served_after, info=info)


def apply(ids, args):
    p = preflight(ids, args); release = p['release']; new = p['new']
    guard = protected(); baseline = {f: sha(f) for f in (JOB, MAIN, M, LEGACY)}
    RECORDS.mkdir(mode=0o700, exist_ok=True)
    r = Path(tempfile.mkdtemp(prefix=f'{release.tag}-', dir=RECORDS)); r.chmod(0o700)
    print('Rollback record:', r, flush=True)
    appdir = r/'approval'; appdir.mkdir(mode=0o700)
    prefix = release.classification
    run('/usr/bin/python3', '-I', '-B', S/'approve_byoc_release.py', '--ipa', args.ipa, '--channel', prefix, '--version', release.version,
        '--build', release.build, '--expected-sha256', new, '--private-root', appdir)
    approved_entry = json.loads((appdir/'zag-approved-releases.json').read_text())['channels'][prefix]
    approved_copy = Path(approved_entry['ipa_path'])
    require(approved_copy.resolve().is_relative_to(appdir) and sha(approved_copy) == new, 'Approval output mismatch')
    site_ipa = SITE/'zag-approved-ipas'/f'{prefix}-{new}.ipa'
    entry = {'version': release.version, 'build': int(release.build), 'sha256': new, 'ipa_path': str(site_ipa),
             'classification': release.classification, 'beta': release.beta, 'minimum_ios': args.minimum_ios, 'released': args.released}
    data = p['data']
    for channel in p['channels']: data['channels'][channel] = dict(entry)
    candidates = {M: r/'registry.next'}
    candidates[M].write_text(json.dumps(data, indent=2) + '\n')
    if p['moves_pin']:
        # The served release changes: both worker pins and the legacy record follow it.
        candidates.update({JOB: r/'job.next', MAIN: r/'worker.next', LEGACY: r/'current.next'})
        candidates[JOB].write_text(p['job']); candidates[MAIN].write_text(p['main'])
        legacy = {'build': release.build, 'bundle_id': APP_ID, 'filename': p['new_ipa'].name, 'sha256': new, 'version': release.version}
        candidates[LEGACY].write_text(json.dumps(legacy, sort_keys=True) + '\n')
    state = {'files': [], 'protected': guard, 'release': release.tag, 'ipa_sha256': new, 'previous_sha256': p['old']}
    for f in candidates:
        backup = r/'files'/f.relative_to('/'); backup.parent.mkdir(parents=True, exist_ok=True); run('cp', '--preserve=all', f, backup)
        require(sha(backup) == baseline[f], 'Backup mismatch')
        state['files'].append({'path': str(f), 'old': baseline[f], 'new': sha(candidates[f])})
    write_record(r, state)
    phrase = f'ACTIVATE {release.label.upper()}'
    require(input(f'Type {phrase} to promote the approved IPA (brief production signing restart): ').strip() == phrase, 'Cancelled')
    require(protected() == guard and all(sha(f) == v for f, v in baseline.items()), 'Baseline changed; refusing activation')
    # Immutable assets are staged before any service stops and kept on rollback,
    # with the ownership and mode of the release files they sit beside.
    for src, dst, template in ((args.ipa, p['new_ipa'], p['old_ipa']), (approved_copy, site_ipa, p['old_approved'])):
        if not dst.exists(): atomic(src, dst, template)
        live_file(dst); require(sha(dst) == new, 'Candidate staging mismatch')
    asuser(WORKER, 'test', '-r', p['new_ipa'])
    changed = False; restarting = False
    try:
        if p['moves_pin']: drain()
        changed = True
        require(protected() == guard and all(sha(f) == v for f, v in baseline.items()), 'Baseline changed while draining')
        for f, src in candidates.items(): atomic(src, f, f)
        if p['moves_pin']:
            import_check(S); restarting = True; start()
            verify_live(ids, release, new, args.released, args.minimum_ios)
        else:
            # A beta while a stable release is served: only the beta registry
            # entry changes; the website keeps showing the stable release.
            served = registry()['channels'][p['served_after']]
            renderer(entry_release(ids, served), served['released']); health()
        require(protected() == guard, 'Protected files changed')
        (r/'verified').write_text(dt.datetime.now(dt.timezone.utc).isoformat())
        print(f'PASS: Production {release.label} activated; preview, signer and website code unchanged. Record:', r, flush=True)
    except BaseException:
        print('Activation interrupted; restoring. Record:', r, flush=True)
        if changed:
            if restarting: drain()
            for f in reversed(list(candidates)):
                backup = r/'files'/f.relative_to('/')
                require(sha(f) in (baseline[f], sha(candidates[f])), 'Unexpected rollback target drift: ' + str(f))
                if sha(f) != baseline[f]: atomic(backup, f, backup)
            if p['moves_pin']: start()
        live_state(ids); require(protected() == guard, 'Protected file drift after rollback')
        (r/'rolled-back').write_text(dt.datetime.now(dt.timezone.utc).isoformat())
        print('PASS: Restored the previous production release', flush=True)
        raise


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('mode', choices=['check', 'apply', 'verify'])
    ap.add_argument('--ipa', type=Path)
    ap.add_argument('--version', required=True); ap.add_argument('--build', required=True)
    ap.add_argument('--classification', required=True, choices=['stable', 'beta'])
    ap.add_argument('--beta', type=int, help='beta number (beta releases only)')
    ap.add_argument('--minimum-ios', default='16.4')
    ap.add_argument('--released', required=True, help='GitHub publication time, YYYY-MM-DDTHH:MM:SSZ')
    a = ap.parse_args()
    require(os.geteuid() == 0 and socket.gethostname().split('.')[0] == 'zagstore-prod-01', 'Wrong host/user')
    ids = identity_module()
    with open(LOCK, 'a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        release, _ = plan(ids, a)
        if a.mode == 'verify':
            data = registry(); entry = data['channels'][served_channel(data)]
            verify_live(ids, release, entry['sha256'], a.released, a.minimum_ios); print(f'PASS: Active production {release.label} verified'); return
        require(a.ipa is not None and a.ipa.is_file() and not a.ipa.is_symlink(), 'Missing candidate IPA')
        data = registry(); entry = data['channels'][served_channel(data)]
        if entry['sha256'] == sha(a.ipa):
            inspect_ipa(a.ipa, release, a.minimum_ios); verify_live(ids, release, entry['sha256'], a.released, a.minimum_ios)
            print(f'PASS: {release.label} already active; no restart'); return
        if a.mode == 'check': preflight(ids, a)
        else: apply(ids, a)


if __name__ == '__main__':
    main()
