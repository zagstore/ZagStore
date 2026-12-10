#!/usr/bin/env python3
"""Reconcile the legacy signing-engine release record (current.json).

current.json was last written for Beta 6 (2 December). Betas 7 to 9 were
promoted by one-off scripts that deliberately left it unchanged, so it names
an older IPA than the worker serves. It is read only by private test
resolvers, but the release tooling compared releases against it.

    reconcile.py report
        Read-only. Hashes the bytes behind every production record: worker
        pins, approval registry, legacy record, staged IPAs. No secrets.
    reconcile.py apply --expect-sha256 SHA --expect-version V --expect-build B
        Rewrites current.json only when the worker pins, the served registry
        entry and the IPA bytes all equal the expected release, which the
        operator has independently matched to the signed manifest and the
        GitHub asset. Backed up first; nothing else changes.
"""
import argparse, datetime as dt, fcntl, hashlib, json, os, re, shutil, socket, stat, subprocess, sys, tempfile
from pathlib import Path

BASE = Path('/opt/zagstore/signing-engine'); S = BASE/'services'; SITE = Path('/var/www/zagstore.app')
M = SITE/'zag-approved-releases.json'; LEGACY = BASE/'releases/current.json'
JOB = S/'byoc_signing_job.py'; MAIN = S/'byoc_signing_worker_main.py'
RECORDS = Path('/var/backups/zagstore-production-releases'); LOCK = '/run/lock/zag-production-byoc-migration.lock'
PIN = re.compile(r"^TRUSTED_SOURCE_SHA256 = '([a-f0-9]{64})'$", re.M)
PATH_PIN = re.compile(r'/opt/zagstore/signing-engine/releases/zagstore-([a-f0-9]{64})\.ipa')
APP_ID = 'app.zagstore.ios'


def require(ok, msg):
    if not ok: raise RuntimeError(msg)


def sha(p):
    with open(p, 'rb') as f: return hashlib.file_digest(f, 'sha256').hexdigest()


def file_digest(p):
    p = Path(p)
    if p.is_symlink() or not p.is_file(): return None
    return sha(p)


def evidence():
    reg = json.loads(M.read_text())
    legacy = json.loads(LEGACY.read_text())
    out = {
        'worker_digest_pins': PIN.findall(JOB.read_text()),
        'worker_path_pins': PATH_PIN.findall(MAIN.read_text()),
        'registry': {c: {k: e.get(k) for k in ('version', 'build', 'beta', 'classification', 'sha256', 'minimum_ios', 'released', 'ipa_path')}
                     | {'ipa_bytes_sha256': file_digest(e.get('ipa_path', ''))} for c, e in reg['channels'].items()},
        'legacy_current_json': legacy | {'ipa_bytes_sha256': file_digest(BASE/'releases'/legacy.get('filename', '-'))},
        'staged_release_ipas': {p.name: sha(p) for p in sorted((BASE/'releases').glob('zagstore-*.ipa')) if not p.is_symlink()},
    }
    return out


def apply(args):
    e = evidence(); want = args.expect_sha256
    require(re.fullmatch(r'[a-f0-9]{64}', want), 'Invalid SHA-256')
    require(e['worker_digest_pins'] == [want] and e['worker_path_pins'] == [want], 'Worker pins do not name the expected release')
    served = 'stable' if 'stable' in e['registry'] else 'beta'; entry = e['registry'][served]
    require((entry['sha256'], entry['version'], str(entry['build']), entry['ipa_bytes_sha256']) == (want, args.expect_version, args.expect_build, want),
            f'The served {served} registry entry does not match the expected release')
    ipa = BASE/'releases'/f'zagstore-{want}.ipa'
    require(file_digest(ipa) == want, 'Staged release IPA bytes do not match')
    record = {'build': args.expect_build, 'bundle_id': APP_ID, 'filename': ipa.name, 'sha256': want, 'version': args.expect_version}
    current = json.loads(LEGACY.read_text())
    if current == record:
        print('PASS: current.json already describes the served release; no change'); return
    require(set(current) == set(record) and current.get('bundle_id') == APP_ID, 'Unexpected current.json layout; refusing')
    st = LEGACY.lstat(); require(stat.S_ISREG(st.st_mode) and st.st_uid == 0 and not st.st_mode & 0o022, 'Unsafe current.json')
    RECORDS.mkdir(mode=0o700, exist_ok=True)
    r = Path(tempfile.mkdtemp(prefix='legacy-reconcile-', dir=RECORDS)); r.chmod(0o700)
    subprocess.run(['cp', '--preserve=all', str(LEGACY), str(r/'current.json')], check=True)
    require(sha(r/'current.json') == sha(LEGACY), 'Backup mismatch')
    (r/'evidence.json').write_text(json.dumps(e, indent=2) + '\n')
    print(f'Current: {current}\nNew:     {record}\nBackup:  {r}', flush=True)
    require(input('Type RECONCILE LEGACY RECORD to rewrite current.json: ').strip() == 'RECONCILE LEGACY RECORD', 'Cancelled')
    fd, tmp = tempfile.mkstemp(prefix='.current-', dir=LEGACY.parent); tmp = Path(tmp)
    try:
        with os.fdopen(fd, 'w') as f: f.write(json.dumps(record, sort_keys=True) + '\n'); f.flush(); os.fsync(f.fileno())
        subprocess.run(['cp', '--attributes-only', '--preserve=mode,ownership', str(LEGACY), str(tmp)], check=True)
        os.replace(tmp, LEGACY)
    finally: tmp.unlink(missing_ok=True)
    require(json.loads(LEGACY.read_text()) == record, 'Verification failed')
    # The private resolver must accept the reconciled record.
    out = subprocess.run(['/usr/bin/python3', '-I', '-B', str(S/'linux_managed_ipa_release.py')], stdout=subprocess.PIPE, text=True)
    require(out.returncode == 0 and json.loads(out.stdout).get('sha256') == want, 'Private resolver rejects the reconciled record')
    print('PASS: current.json reconciled to', args.expect_version, args.expect_build, want[:12], flush=True)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('mode', choices=['report', 'apply'])
    ap.add_argument('--expect-sha256'); ap.add_argument('--expect-version'); ap.add_argument('--expect-build')
    a = ap.parse_args()
    require(os.geteuid() == 0 and socket.gethostname().split('.')[0] == 'zagstore-prod-01', 'Wrong host/user')
    if a.mode == 'report':
        print(json.dumps(evidence(), indent=2)); return
    require(a.expect_sha256 and a.expect_version and a.expect_build, 'apply needs the expected release')
    with open(LOCK, 'a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        apply(a)


if __name__ == '__main__':
    main()
