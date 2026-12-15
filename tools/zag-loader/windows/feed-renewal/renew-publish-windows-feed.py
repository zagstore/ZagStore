#!/usr/bin/python3 -I
"""Renew and publish the Zag Loader for Windows update feed. Runs on the release Mac.

The signing key never leaves this Mac's Keychain. The server only receives
signed feeds, through an SSH key that can do nothing but run the feed receiver
(publish, status). Each run:

1. reads the live feed from the server receiver and checks its signature with the pinned key;
2. stops if more than --renew-below-hours remain (default 96, so a daily run renews every 3 days);
3. otherwise signs the same release again with the next sequence number and a 7-day validity
   (renew-windows-update-feed.py, Keychain account zag-loader-windows-release-v1);
4. publishes it; the receiver repeats the client's own checks, refuses any sequence that is not
   higher than every earlier one, and installs it by atomic rename;
5. downloads the public feed and confirms it is the signed bytes;
6. records the result in the state file and log; on any failure, or when under --alert-below-hours
   remain, it shows a macOS alert and exits non-zero.

    renew-publish-windows-feed.py [--force] [--dry-run]
    renew-publish-windows-feed.py --initial STAGE/updates/windows-x64/release.json   (first publication only)
"""
import argparse, base64, datetime as dt, json, os, subprocess, sys, tempfile, time, urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
WINDOWS = HERE.parent
sys.path.insert(0, str(WINDOWS.parent))
import windows_update  # noqa: E402

FEED_URL = 'https://zagloader.zagstore.app/updates/stable/windows-x64/release.json'
SUPPORT = Path.home() / 'Library/Application Support/Zag Loader Release'
p = argparse.ArgumentParser()
p.add_argument('--keychain', default='zag-loader-windows-release-v1')
p.add_argument('--ssh-key', type=Path, default=Path.home() / '.ssh/zag-loader-feed-renewal')
p.add_argument('--host', default='zagfeed@zag-loader-feed', help='SSH destination; zag-loader-feed is a Host entry in ~/.ssh/config')
p.add_argument('--remote', default='', help='test only: command prefix on the host (production uses the forced command)')
p.add_argument('--url', default=FEED_URL)
p.add_argument('--state', type=Path, default=SUPPORT / 'windows-feed-state.json')
p.add_argument('--log', type=Path, default=Path.home() / 'Library/Logs/zag-loader-windows-feed.log')
p.add_argument('--renew-below-hours', type=float, default=96)
p.add_argument('--alert-below-hours', type=float, default=72)
p.add_argument('--force', action='store_true')
p.add_argument('--dry-run', action='store_true', help='sign and verify, but do not publish')
p.add_argument('--no-alert', action='store_true')
p.add_argument('--initial', type=Path, help='first publication: renew this staged feed when the server has none')
o = p.parse_args()
TOOL = WINDOWS / 'zag-windows-update-key.swift'


def log(event, **fields):
    o.log.parent.mkdir(parents=True, exist_ok=True)
    line = json.dumps({'time': dt.datetime.now(dt.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'), 'event': event, **fields})
    with open(o.log, 'a') as f: f.write(line + '\n')
    print(line, flush=True)


def alert(message):
    log('alert', message=message)
    if not o.no_alert:
        script = f'display notification {json.dumps(message)} with title "Zag Loader Windows update feed" sound name "Basso"'
        subprocess.run(['/usr/bin/osascript', '-e', script], capture_output=True)


def remote(command, data=None):
    cmd = ['/usr/bin/ssh', '-i', str(o.ssh_key), '-o', 'IdentitiesOnly=yes', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=20',
           '-o', 'ServerAliveInterval=10', o.host, (o.remote + ' ' + command).strip()]
    for attempt in range(3):
        r = subprocess.run(cmd, input=data, capture_output=True, timeout=120)
        if r.returncode != 255: return r          # 255: SSH itself failed; retry
        time.sleep(15 * (attempt + 1))
    return r


def payload(raw):
    """The signed payload, after checking the signature with the pinned key (also for expired feeds)."""
    env = json.loads(raw)
    key = windows_update._TRUSTED.get(env['keyId'])
    if env.get('schema') != 2 or key is None: raise ValueError('not signed by the pinned production key')
    contents = base64.b64decode(env['payload'], validate=True)
    with tempfile.NamedTemporaryFile() as f:
        f.write(contents); f.flush()
        subprocess.run(['swift', str(TOOL), 'verify', '--public', key.hex(), f.name, env['signature']], check=True, capture_output=True)
    return json.loads(contents)


def hours_left(p):
    return (dt.datetime.fromisoformat(p['expiresAt'].replace('Z', '+00:00')) - dt.datetime.now(dt.timezone.utc)).total_seconds() / 3600


def main():
    state = json.loads(o.state.read_text()) if o.state.exists() else {'sequence': 0}
    r = remote('status')
    if o.initial:
        if r.returncode == 0: raise RuntimeError('a Windows feed is already live; --initial is only for the first publication')
        if b'no live Windows update feed' not in r.stdout: raise RuntimeError('cannot read the server feed state: ' + (r.stdout + r.stderr).decode(errors='replace')[-300:])
        live_raw = o.initial.read_bytes(); o.force = True
    elif r.returncode != 0:
        raise RuntimeError('cannot read the live feed from the server: ' + (r.stdout + r.stderr).decode(errors='replace')[-300:])
    else:
        live_raw = r.stdout
    live = payload(live_raw); left = hours_left(live)
    if live['sequence'] < state['sequence']:
        raise RuntimeError(f'the server feed (sequence {live["sequence"]}) is older than the last one published from this Mac ({state["sequence"]})')
    log('checked', sequence=live['sequence'], version=live['version'], build=live['build'], expiresAt=live['expiresAt'], hoursLeft=round(left, 1))
    if left > o.renew_below_hours and not o.force:
        return left
    with tempfile.TemporaryDirectory(prefix='zag-windows-feed-') as d:
        current = Path(d) / 'current.json'; current.write_bytes(live_raw)
        subprocess.run([sys.executable, '-I', str(WINDOWS / 'renew-windows-update-feed.py'), '--keychain', o.keychain,
                        '--current', str(current), '--output', str(Path(d) / 'new')], check=True, capture_output=True, cwd=WINDOWS)
        new_raw = (Path(d) / 'new/release.json').read_bytes(); new = payload(new_raw)
        if new['sequence'] <= max(live['sequence'], state['sequence']): raise RuntimeError('renewed sequence is not higher')
        if {k: v for k, v in new.items() if k not in ('sequence', 'publishedAt', 'expiresAt')} != \
           {k: v for k, v in live.items() if k not in ('sequence', 'publishedAt', 'expiresAt')}:
            raise RuntimeError('renewal changed the release, not only its validity')
        if o.dry_run:
            log('dry-run', sequence=new['sequence'], expiresAt=new['expiresAt']); return hours_left(new)
        r = remote('publish', new_raw)
        try: result = json.loads(r.stdout)
        except ValueError: result = {'ok': False, 'error': (r.stdout + r.stderr).decode(errors='replace')[-300:]}
        if r.returncode != 0 or not result.get('ok') or result.get('sequence') != new['sequence']:
            raise RuntimeError('the server refused the renewed feed: ' + str(result.get('error')))
        o.state.parent.mkdir(parents=True, exist_ok=True)
        tmp = o.state.with_suffix('.tmp'); tmp.write_text(json.dumps({'sequence': new['sequence'], 'expiresAt': new['expiresAt'],
                                                                      'publishedAt': new['publishedAt'], 'version': new['version'], 'build': new['build']}))
        os.replace(tmp, o.state)
        log('published', sequence=new['sequence'], expiresAt=new['expiresAt'])
        if o.url:
            req = urllib.request.Request(o.url + f'?renewal={new["sequence"]}', headers={'Cache-Control': 'no-cache', 'User-Agent': 'ZagLoaderFeedRenewal/1'})
            for attempt in range(5):
                with urllib.request.urlopen(req, timeout=30) as resp: served = resp.read()
                if served == new_raw: break
                time.sleep(10)
            else:
                raise RuntimeError('the public URL does not serve the renewed feed')
            log('verified-public', sequence=new['sequence'], url=o.url)
        return hours_left(new)


try:
    left = main()
    if left < o.alert_below_hours:
        alert(f'The Windows update feed expires in {left:.0f} hours and was not renewed.'); sys.exit(1)
except Exception as e:  # noqa: BLE001 — every failure must alert
    alert(f'Renewal failed: {e}'); sys.exit(1)
