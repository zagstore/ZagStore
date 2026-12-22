#!/usr/bin/env python3
"""Zag Containers development host tool (Phase 1).

  prepare IPA --identity SHA1 --host BUNDLE_ID --out DIR   import, validate, patch and sign one guest
  push DIR --device D --host BUNDLE_ID    copy a prepared guest into the host's container
  launch NAME --device D --host BUNDLE_ID launch the host straight into a guest

Guests are patched with LiveContainer's own patcher (Tools/patcher, built from the
pinned submodule) and signed here, by the identity whose team signed the host. The
host therefore never holds a certificate or private key, and guest code, which runs in
the host process, has none to read. Guests share the host's iOS sandbox; isolation
between guests is by data folder only, not an iOS-level sandbox.
"""
import argparse, json, os, plistlib, shutil, stat, subprocess, sys, uuid, zipfile
from pathlib import Path, PurePosixPath

HERE = Path(__file__).resolve().parent
PATCH_REVISION = 7                  # LiveContainer LCAppInfo.m currentPatchRev at the pinned commit
MAX_TOTAL = 4 * 1024 ** 3           # uncompressed bytes
MAX_ENTRIES = 200_000
MAX_RATIO = 200                     # per-entry compression ratio (zip bombs)
UNSUPPORTED = ('PlugIns', 'Extensions', 'Watch', 'AppClips', 'SC_Info', '_CodeSignature', 'embedded.mobileprovision')


class Refused(Exception):
    pass


def safe_extract(ipa, dest):
    """Extracts Payload/<One>.app only, refusing traversal, links, devices and bombs."""
    with zipfile.ZipFile(ipa) as z:
        infos = z.infolist()
        if len(infos) > MAX_ENTRIES:
            raise Refused('too many archive entries')
        total, apps = 0, set()
        for i in infos:
            name = i.filename
            p = PurePosixPath(name)
            if '\\' in name or name.startswith('/') or '..' in p.parts or '\x00' in name:
                raise Refused('unsafe path in archive: ' + name)
            mode = (i.external_attr >> 16) & 0o170000
            if mode not in (0, stat.S_IFREG, stat.S_IFDIR):
                raise Refused('links or special files are not accepted: ' + name)
            if i.flag_bits & 0x1:
                raise Refused('encrypted archive entry: ' + name)
            total += i.file_size
            if total > MAX_TOTAL:
                raise Refused('archive too large')
            if i.compress_size and i.file_size / i.compress_size > MAX_RATIO and i.file_size > 1 << 20:
                raise Refused('suspicious compression ratio: ' + name)
            if p.parts and p.parts[0] == 'Payload' and len(p.parts) >= 2:
                if not p.parts[1].endswith('.app'):
                    raise Refused('unexpected item in Payload: ' + p.parts[1])
                apps.add(p.parts[1])
        if len(apps) != 1:
            raise Refused('the IPA must contain exactly one app, found %d' % len(apps))
        app = apps.pop()
        root = dest.resolve()
        for i in infos:
            p = PurePosixPath(i.filename)
            if p.parts[:2] != ('Payload', app):
                continue                       # iTunesMetadata, SwiftSupport, Symbols: not needed
            target = (root / i.filename).resolve()
            if root not in target.parents and target != root:
                raise Refused('path escapes destination: ' + i.filename)
            if i.is_dir():
                target.mkdir(parents=True, exist_ok=True)
                continue
            target.parent.mkdir(parents=True, exist_ok=True)
            with z.open(i) as src, open(target, 'xb') as out:
                shutil.copyfileobj(src, out)
            os.chmod(target, 0o755 if (i.external_attr >> 16) & 0o111 else 0o644)
    return root / 'Payload' / app


def macho_kind(path):
    with open(path, 'rb') as f:
        magic = f.read(4)
    return {b'\xcf\xfa\xed\xfe': 'thin64', b'\xca\xfe\xba\xbe': 'fat', b'\xbe\xba\xfe\xca': 'fat',
            b'\xce\xfa\xed\xfe': 'thin32'}.get(magic)


def validate(app):
    info_path = app / 'Info.plist'
    if not info_path.is_file():
        raise Refused('missing Info.plist')
    with open(info_path, 'rb') as f:
        info = plistlib.load(f)
    bundle_id, exe = info.get('CFBundleIdentifier'), info.get('CFBundleExecutable')
    if not isinstance(bundle_id, str) or not bundle_id or any(c not in '-.abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789' for c in bundle_id):
        raise Refused('invalid CFBundleIdentifier')
    if not isinstance(exe, str) or not exe or '/' in exe or exe.startswith('.'):
        raise Refused('invalid CFBundleExecutable')
    exe_path = app / exe
    if not exe_path.is_file() or exe_path.is_symlink():
        raise Refused('main executable missing')
    if macho_kind(exe_path) not in ('thin64', 'fat'):
        raise Refused('main executable is not a 64-bit Mach-O')
    platforms = info.get('CFBundleSupportedPlatforms', ['iPhoneOS'])
    if 'iPhoneOS' not in platforms:
        raise Refused('not an iOS device app: %s' % platforms)
    minimum = str(info.get('MinimumOSVersion', '0'))
    for p in app.rglob('*'):
        if p.is_symlink():
            raise Refused('symbolic links are not accepted: ' + str(p.relative_to(app)))
    return info, bundle_id, exe, minimum


def strip_unsupported(app):
    removed = []
    for name in UNSUPPORTED:
        p = app / name
        if p.exists():
            shutil.rmtree(p) if p.is_dir() else p.unlink()
            removed.append(name)
    for p in list(app.rglob('_CodeSignature')):
        shutil.rmtree(p)
    return removed


def codesign(path, identity, identifier):
    # Signed as a standalone file under the host's identifier, as LiveContainer's own signer does:
    # iOS validates code loaded into the host against the host's provisioning profile. The signed
    # copy replaces the original as a new inode, so no cached signature survives.
    tmp = path.with_name('.zc-sign-' + path.name)
    shutil.copy2(path, tmp)
    try:
        subprocess.run(['codesign', '--force', '--timestamp=none', '--identifier', identifier, '--sign', identity, str(tmp)],
                       check=True, capture_output=True, text=True)
        subprocess.run(['codesign', '--verify', '--strict', str(tmp)], check=True, capture_output=True, text=True)
        os.replace(tmp, path)
    finally:
        tmp.unlink(missing_ok=True)


def sign_bundle(app, identity, identifier):
    # Every Mach-O is signed individually. Guest entitlements are dropped: the guest runs in the
    # host process with the host's entitlements. There is no bundle seal; LCAppInfo.plist is
    # rewritten by the host at launch.
    machos = [p for p in app.rglob('*') if p.is_file() and not p.is_symlink() and macho_kind(p) in ('thin64', 'fat')]
    for p in sorted(machos, key=lambda p: -len(p.parts)):
        codesign(p, identity, identifier)
    shutil.rmtree(app / '_CodeSignature', ignore_errors=True)
    out = subprocess.run(['codesign', '-dv', str(machos[0])], capture_output=True, text=True).stderr
    return next((l.split('=', 1)[1] for l in out.splitlines() if l.startswith('TeamIdentifier=')), None)


def patcher():
    tool = HERE / 'patcher/build/zcpatch'
    if not tool.exists():
        subprocess.run([str(HERE / 'patcher/build.sh')], check=True, capture_output=True)
    return tool


def prepare(ipa, identity, out, host, container_name='Default', data_uuid=None):
    if out.exists():
        raise Refused('output exists: ' + str(out))
    work = out.with_name(out.name + '.extract')
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True)
    try:
        app = safe_extract(ipa, work)
        info, bundle_id, exe, minimum = validate(app)
        removed = strip_unsupported(app)
        r = subprocess.run([str(patcher()), str(app)], capture_output=True, text=True)
        if r.returncode == 2:
            raise Refused('the app is encrypted (App Store DRM); provide a decrypted IPA')
        if r.returncode != 0:
            raise Refused('LiveContainer patch failed: ' + r.stderr.strip())
        patch = json.loads(r.stdout.strip().splitlines()[-1])
        data_uuid = str(uuid.UUID(data_uuid) if data_uuid else uuid.uuid4()).upper()   # reuse keeps data across updates
        lc_info = {
            'LCPatchRevision': PATCH_REVISION, 'dontSign': True, 'dontInjectTweakLoader': True,
            'ZagPresigned': True, 'isJITNeeded': False, 'segCountMismatch': bool(patch['segCountMismatch']),
            'LCDataUUID': data_uuid, 'LCOrignalBundleIdentifier': bundle_id,
            'LCContainers': [{'folderName': data_uuid, 'name': container_name}],
        }
        with open(app / 'LCAppInfo.plist', 'wb') as f:
            plistlib.dump(lc_info, f)
        team = sign_bundle(app, identity, host)
        bundle_name = bundle_id + '.app'
        (out / 'Applications').mkdir(parents=True)
        shutil.move(str(app), out / 'Applications' / bundle_name)
        data = out / 'Data/Application' / data_uuid
        for d in ('Documents', 'Library/Preferences', 'Library/Caches', 'tmp'):
            (data / d).mkdir(parents=True)
        manifest = {'bundleName': bundle_name, 'bundleIdentifier': bundle_id, 'executable': exe,
                    'minimumOS': minimum, 'dataUUID': data_uuid, 'team': team, 'removed': removed,
                    'version': info.get('CFBundleShortVersionString')}
        (out / 'zag-container.json').write_text(json.dumps(manifest, indent=2) + '\n')
        return manifest
    except Exception:
        shutil.rmtree(out, ignore_errors=True)
        raise
    finally:
        shutil.rmtree(work, ignore_errors=True)


def devicectl(*args):
    return subprocess.run(['xcrun', 'devicectl', *args], check=True, capture_output=True, text=True)


def push(prepared, device, host):
    manifest = json.loads((prepared / 'zag-container.json').read_text())
    common = ['--device', device, '--domain-type', 'appDataContainer', '--domain-identifier', host]
    devicectl('device', 'copy', 'to', *common, '--source', str(prepared / 'Applications' / manifest['bundleName']),
              '--destination', 'Documents/Applications/' + manifest['bundleName'])
    # Data is seeded once; an existing data folder on the device is never overwritten.
    listing = subprocess.run(['xcrun', 'devicectl', 'device', 'info', 'files', *common, '--subdirectory',
                              'Documents/Data/Application/' + manifest['dataUUID']], capture_output=True, text=True)
    if listing.returncode != 0 or 'Documents' not in listing.stdout:
        devicectl('device', 'copy', 'to', *common, '--source', str(prepared / 'Data/Application' / manifest['dataUUID']),
                  '--destination', 'Documents/Data/Application/' + manifest['dataUUID'])
    return manifest


def launch(bundle_name, device, host):
    url = 'livecontainer://livecontainer-launch?bundle-name=' + bundle_name
    return devicectl('device', 'process', 'launch', '--device', device, '--terminate-existing', '--payload-url', url, host)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest='cmd', required=True)
    a = sub.add_parser('prepare'); a.add_argument('ipa', type=Path); a.add_argument('--identity', required=True)
    a.add_argument('--out', type=Path, required=True); a.add_argument('--host', required=True)
    a.add_argument('--container-name', default='Default'); a.add_argument('--data-uuid')
    b = sub.add_parser('push'); b.add_argument('prepared', type=Path); b.add_argument('--device', required=True); b.add_argument('--host', required=True)
    c = sub.add_parser('launch'); c.add_argument('bundle_name'); c.add_argument('--device', required=True); c.add_argument('--host', required=True)
    args = p.parse_args()
    try:
        if args.cmd == 'prepare':
            print(json.dumps(prepare(args.ipa, args.identity, args.out, args.host, args.container_name, args.data_uuid), indent=2))
        elif args.cmd == 'push':
            print(json.dumps(push(args.prepared, args.device, args.host), indent=2))
        else:
            print(launch(args.bundle_name, args.device, args.host).stdout)
    except Refused as e:
        sys.exit('Refused: ' + str(e))
    except subprocess.CalledProcessError as e:
        sys.exit('Command failed: %s\n%s' % (' '.join(e.cmd), (e.stderr or '').strip()))


if __name__ == '__main__':
    main()
