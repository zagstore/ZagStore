#!/usr/bin/env python3
"""Prepare Zag Store Beta 4 from the exact published Beta 3, preserving native binaries.
No build, installation, signing, push or publication. Run on the release Mac.
"""
import argparse
import copy
import hashlib
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path, PurePosixPath

BASE = '7607841f2e39b0ba35de1500802db81f8180a260'
SOURCE_URL = 'https://github.com/zagstore/ZagStore.git'
OLD = 'Zag Containers and Zag Store: source and modification notices'
NEW = 'Zag Containers and Zag Store - Source and Modification Notices'
OLD_LABEL = '1.1.0 Beta 3 (build 16)'
NEW_LABEL = '1.1.0 Beta 4 (build 17)'
OLD_URL = 'https://github.com/zagstore/ZagStore/tree/v1.1.0-beta.3'
NEW_URL = 'https://github.com/zagstore/ZagStore/tree/v1.1.0-beta.4'
APP = 'Payload/Feather.app/'
SETTINGS = APP + 'Settings.bundle/'
NOTICE = SETTINGS + 'thewonderofyou.Feather/' + OLD + '.plist'
INDEX = SETTINGS + 'thewonderofyou.Feather.plist'
SUFFIXES = ('', '-vpn', '-containers', '-containers-vpn')
HASHES = dict(zip(SUFFIXES, (
    '706710b58ef305fcd67911211295b11f331e931ff729f742bbb3e0f51dc205d4',
    '23145f5e6977cd73a46ffbd4d2aef34c2d022b9e022d8cdeac012abc49b13265',
    '2068679a9626233dcad4cff222e6aad0d2e3e575d72f1233adaaeb8f1dbfa461',
    'd4a1618321ddc2a87aa3f02601825cc9b794d9ad3ee84105886af895e8a67cf4',
)))

# Same filename, kind, bounds and duplicate checks as the released Windows
# Loader, plus checks for implicit-directory conflicts and NTFS component length.
# This code is installed as a permanent release gate in the source worktree.
WINDOWS_GATE = r'''#!/usr/bin/env python3
"""Reject archives that the Windows Zag Loader cannot safely stage."""
import re
import stat
import sys
import zipfile
from pathlib import PurePosixPath


def check_component(name):
    stem = name.split('.', 1)[0].rstrip(' ').upper()
    return (not name.endswith((' ', '.'))
            and not any(c in '<>:"|?*' or ord(c) < 32 for c in name)
            and stem not in {'CON', 'PRN', 'AUX', 'NUL', 'CONIN$', 'CONOUT$'}
            and not re.fullmatch(r'(?:COM|LPT)[0-9¹²³]', stem)
            and len(name.encode('utf-16-le')) // 2 <= 255)


def verify_windows_archive(path):
    with zipfile.ZipFile(path) as archive:
        entries = archive.infolist()
        if len(entries) > 100_000 or sum(e.file_size for e in entries) > 2 * 1024**3:
            raise ValueError(f'{path}: archive exceeds Loader staging bounds')
        seen = set()
        tree = {}
        for item in entries:
            raw = item.filename
            relative = PurePosixPath(raw)
            parts = raw.rstrip('/').split('/')
            kind = stat.S_IFMT(item.external_attr >> 16)
            if not (raw and raw == item.orig_filename and '\\' not in raw
                    and not relative.is_absolute() and all(p not in ('', '.', '..') for p in parts)
                    and kind in (0, stat.S_IFREG, stat.S_IFDIR)
                    and all(check_component(p) for p in parts)):
                raise ValueError(f'{path}: unsafe Windows IPA entry {raw!r}')
            key = str(relative).casefold()
            if key in seen:
                raise ValueError(f'{path}: duplicate IPA entry {raw!r}')
            seen.add(key)
            for i in range(1, len(parts) + 1):
                spelling = '/'.join(parts[:i])
                node = spelling.casefold()
                is_dir = i < len(parts) or item.is_dir()
                value = (spelling, is_dir)
                if node in tree and tree[node] != value:
                    raise ValueError(f'{path}: conflicting Windows path {spelling!r}')
                tree[node] = value
    print(f'PASS: Windows archive compatibility: {path}', flush=True)


if __name__ == '__main__':
    if len(sys.argv) < 2:
        raise SystemExit('Usage: zag-check-windows-ipa.py IPA [IPA ...]')
    for path in sys.argv[1:]:
        verify_windows_archive(path)
'''

GATE_SCOPE = {}
exec(compile(WINDOWS_GATE, 'zag-check-windows-ipa.py', 'exec'), GATE_SCOPE)
verify_windows = GATE_SCOPE['verify_windows_archive']


def require(ok, msg):
    if not ok:
        raise RuntimeError(msg)


def sha(path):
    with open(path, 'rb') as f:
        return hashlib.file_digest(f, 'sha256').hexdigest()


def run(*args, cwd=None, capture=False):
    result = subprocess.run([str(x) for x in args], cwd=cwd, check=True,
                            text=True, stdout=subprocess.PIPE if capture else None)
    return result.stdout.strip() if capture else None


def replace_notice(value):
    if isinstance(value, str):
        return value.replace(OLD, NEW).replace(OLD_LABEL, NEW_LABEL).replace(OLD_URL, NEW_URL)
    if isinstance(value, list):
        return [replace_notice(v) for v in value]
    if isinstance(value, dict):
        return {replace_notice(k): replace_notice(v) for k, v in value.items()}
    return value


def plist_bytes(value, original):
    fmt = plistlib.FMT_BINARY if original.startswith(b'bplist') else plistlib.FMT_XML
    return plistlib.dumps(value, fmt=fmt, sort_keys=False)


def repack(src, dst, suffix, *, real=True):
    metadata = {APP + 'Info.plist'}
    if 'containers' in suffix:
        metadata.add(APP + 'PlugIns/LiveProcess.appex/Info.plist')
    if 'vpn' in suffix:
        metadata.add(APP + 'PlugIns/ZagTunnel.appex/Info.plist')
    modified = set()
    unchanged = {}
    with zipfile.ZipFile(src) as zin:
        require(len(set(zin.namelist())) == len(zin.namelist()), 'Duplicate source entries')
        require({NOTICE, INDEX} | metadata <= set(zin.namelist()), 'Expected release resources missing')
        with zipfile.ZipFile(dst, 'x') as zout:
            for entry in zin.infolist():
                name = entry.filename
                target = name
                original = zin.read(entry)
                data = original
                if name in (NOTICE, INDEX):
                    value = plistlib.loads(original)
                    updated = replace_notice(value)
                    require(updated != value, f'Missing old notice/reference: {name}')
                    if name == NOTICE:
                        text = repr(value)
                        require(OLD_LABEL in text and OLD_URL in text, 'Unexpected notice text')
                        target = name.replace(OLD, NEW)
                    else:
                        require(OLD in repr(value), 'Old child reference missing from index')
                    data = plist_bytes(updated, original)
                elif name in metadata:
                    value = plistlib.loads(original)
                    require(str(value.get('CFBundleVersion')) == '16' and value.get('CFBundleShortVersionString') == '1.1.0', f'Unexpected original build: {name}')
                    value['CFBundleVersion'] = '17'
                    if name == APP + 'Info.plist':
                        require(value.get('DTSDKName', '').startswith('iphoneos27.2'), 'Expected Xcode 27.2 SDK')
                        require(str(value.get('ZagPrereleaseNumber')) == '3', 'Unexpected prerelease number')
                        value['ZagPrereleaseNumber'] = 4 if isinstance(value['ZagPrereleaseNumber'], int) else '4'
                    data = plist_bytes(value, original)
                if target != name or data != original:
                    modified.add(name)
                else:
                    unchanged[name] = hashlib.sha256(original).digest()
                info = copy.copy(entry)
                info.filename = info.orig_filename = target
                zout.writestr(info, data)
    require(modified == {NOTICE, INDEX} | metadata, 'Unexpected set of modified entries')
    with zipfile.ZipFile(dst) as archive, zipfile.ZipFile(src) as original:
        require(archive.testzip() is None, 'Corrupted archive')
        expected_names = set(original.namelist()) - {NOTICE} | {NOTICE.replace(OLD, NEW)}
        require(set(archive.namelist()) == expected_names, 'Unexpected output entries')
        for name, expected in unchanged.items():
            require(hashlib.sha256(archive.read(name)).digest() == expected, f'Unexpected modification: {name}')
            require(archive.getinfo(name).external_attr == original.getinfo(name).external_attr, f'Permissions changed: {name}')
        for name in metadata:
            p = plistlib.loads(archive.read(name))
            require(p['CFBundleVersion'] == '17', f'Build mismatch: {name}')
        host = plistlib.loads(archive.read(APP + 'Info.plist'))
        require(str(host['ZagPrereleaseNumber']) == '4', 'Incorrect Beta number')
        require(host['DTSDKName'].startswith('iphoneos27.2'), 'SDK metadata changed')
        require(NEW in repr(plistlib.loads(archive.read(INDEX))), 'New acknowledgement reference missing')
        if real:
            executable = APP + host['CFBundleExecutable']
            require(executable in unchanged, 'Main executable changed')
            with tempfile.TemporaryDirectory() as tmp:
                binary = Path(tmp) / 'Feather'
                binary.write_bytes(archive.read(executable))
                result = run('xcrun', 'vtool', '-show-build', binary, capture=True)
                versions = re.findall(r'^\s*sdk\s+(\d+)\.(\d+)', result, re.M)
                require(versions and all(tuple(map(int, v)) == (27, 2) for v in versions), 'Mach-O SDK is not 27.2')
    verify_windows(dst)
    print(f'PASS: {len(unchanged)} untouched entries including all executables; approved changes only: {len(modified)}', flush=True)


def patch_source(source):
    files = []
    def patch(rel, pairs):
        path = source / rel
        text = path.read_text()
        for before, after in pairs:
            require(text.count(before) == 1, f'Expected one match: {rel}: {before}')
            text = text.replace(before, after)
        path.write_text(text)
        files.append(rel)
    patch('license_plist.yml', [(OLD, NEW), (OLD_LABEL, NEW_LABEL), (OLD_URL, NEW_URL)])
    patch('Feather.xcconfig', [('ZAG_PRERELEASE_NUMBER=3', 'ZAG_PRERELEASE_NUMBER=4')])
    patch('ops/releases/zag-public-release-policy.py', [
        ('("1.1.0", 3): "16"}', '("1.1.0", 3): "16", ("1.1.0", 4): "17"}'),
    ])
    rel = 'scripts/zag-check-windows-ipa.py'
    (source / rel).write_text(WINDOWS_GATE)
    files.append(rel)
    patch('scripts/zag_release_configurations.py', [
        ('import stat\n', 'import stat\nimport subprocess\n'),
        ('def verify(standard, vpn, containers, both):\n',
         'def verify(standard, vpn, containers, both):\n'
         '    subprocess.run([sys.executable, str(HERE / "zag-check-windows-ipa.py"),\n'
         '                    *map(str, (standard, vpn, containers, both))], check=True)\n'),
    ])
    rel = 'scripts/zag-beta4-release-hotfix.py'
    shutil.copyfile(Path(__file__).resolve(), source / rel)
    files.append(rel)
    rel = 'docs/BUILDING-1.1.0-BETA4.md'
    (source / rel).parent.mkdir(parents=True, exist_ok=True)
    (source / rel).write_text('''# Zag Store 1.1.0 Beta 4 (Build 17)\n\nWindows installation hotfix. This release is a resource-only repack of the exact\npublished Beta 3 (Build 16) unsigned archives compiled with Xcode 27.2.\nThe compiled source and unchanged runtime submodules are at tag v1.1.0-beta.3\n(base Zag Store commit ''' + BASE + '''). All executable bytes are unchanged.\nThe corrected source title, acknowledgement resources and bundle build metadata\nare in the Beta 4 source. Runtime and signing logic are unchanged.\n\nReproduce the repack with `python3 scripts/zag-beta4-release-hotfix.py --input\n/path/to/original/beta3/configurations --repo /path/to/ZagStore --out /fresh/path`.\nThe script checks pinned input SHA-256s, all untouched archive entries, SDK\nmetadata and Mach-O SDK, Windows path compatibility, and the exact four-edition\npair checks. See BUILDING-1.1.0-BETA3.md for the original compile.\n\nThe runtime source notices retain the existing public Beta 3 runtime tags since\nthose source commits and compiled runtime executables are unchanged.\n''')
    files.append(rel)
    rel = 'ops/releases/beta4/RELEASE-NOTES.md'
    (source / rel).parent.mkdir(parents=True)
    (source / rel).write_text('''# Zag Store 1.1.0 Beta 4 (Build 17)\n\n- Fixes Windows Zag Loader installation of all four Beta configurations by correcting a Windows-incompatible acknowledgements filename.\n- Adds Windows archive compatibility validation to release packaging.\n- Preserves all Beta 3 features and the original Xcode 27.2 native Duo binaries.\n- Zag Loader 1.2.2 is unchanged.\n''')
    files.append(rel)
    return files


def self_test():
    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        for i, bad in enumerate(('a:b', 'NUL.txt', 'aux ', 'COM¹', 'x.', '../bad', 'a\\b', 'a?b')):
            path = root / f'bad{i}.zip'
            with zipfile.ZipFile(path, 'w') as z:
                z.writestr(bad, b'bad')
            try:
                verify_windows(path)
            except ValueError:
                pass
            else:
                raise AssertionError(f'Accepted unsafe name {bad}')
        for names in (('A/x', 'a/y'), ('a', 'a/b'), ('A', 'a')):
            path = root / 'collision.zip'
            with zipfile.ZipFile(path, 'w') as z:
                for name in names:
                    z.writestr(name, b'bad')
            try:
                verify_windows(path)
            except ValueError:
                pass
            else:
                raise AssertionError(f'Accepted conflicting paths {names}')
        src, dst = root / 'input.ipa', root / 'output.ipa'
        with zipfile.ZipFile(src, 'w') as z:
            z.writestr(NOTICE, plistlib.dumps({'Title': OLD, 'FooterText': OLD_LABEL + '\n' + OLD_URL}))
            z.writestr(INDEX, plistlib.dumps({'PreferenceSpecifiers': [{'File': 'thewonderofyou.Feather/' + OLD}]}))
            z.writestr(APP + 'Info.plist', plistlib.dumps({'CFBundleVersion': '16', 'CFBundleShortVersionString': '1.1.0', 'ZagPrereleaseNumber': '3', 'DTSDKName': 'iphoneos27.2', 'CFBundleExecutable': 'Feather'}))
            z.writestr(APP + 'Feather', b'unchanged executable fixture')
        repack(src, dst, '', real=False)
    print('PASS: focused unsafe-name, collision and resource-repack fixture tests')


def main():
    home = Path.home() / 'Documents'
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--input', type=Path, default=home / 'ZagStore-1.1.0-Beta3-build16-release/configurations')
    parser.add_argument('--repo', type=Path, default=home / 'ZagContainers-RuntimeSecurity')
    parser.add_argument('--out', type=Path, default=home / 'ZagStore-1.1.0-Beta4-build17-release')
    parser.add_argument('--self-test', action='store_true')
    args = parser.parse_args()
    self_test()
    if args.self_test:
        return
    require(sys.platform == 'darwin', 'Run on the original release Mac')
    for suffix in SUFFIXES:
        p = args.input / f'ZagStore-1.1.0-beta.3{suffix}.ipa'
        require(p.is_file() and sha(p) == HASHES[suffix], f'Input does not match published Beta 3: {p}')
    print('PASS: all four input SHA-256s match the published Beta 3')
    require(not args.out.exists(), f'Choose a fresh output directory: {args.out}')
    require(args.repo.is_dir(), f'Existing release Git checkout not found: {args.repo}')
    if subprocess.run(['git', '-C', str(args.repo), 'cat-file', '-e', BASE + '^{commit}'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode:
        run('git', '-C', args.repo, 'fetch', '--no-tags', SOURCE_URL, 'refs/tags/v1.1.0-beta.3')
    args.out.mkdir()
    source = args.out / 'source'
    run('git', '-C', args.repo, 'worktree', 'add', '--detach', source, BASE)
    require(run('git', 'rev-parse', 'HEAD', cwd=source, capture=True) == BASE, 'Wrong source base')
    files = patch_source(source)
    configs = args.out / 'configurations'
    configs.mkdir()
    ipas = []
    for suffix in SUFFIXES:
        src = args.input / f'ZagStore-1.1.0-beta.3{suffix}.ipa'
        dst = configs / f'ZagStore-1.1.0-beta.4{suffix}.ipa'
        repack(src, dst, suffix)
        ipas.append(dst)
        dst.with_suffix('.ipa.sha256').write_text(f'{sha(dst)}  {dst.name}\n')
    run(sys.executable, source / 'scripts/zag_release_configurations.py', 'verify', *ipas)
    run('git', 'add', '--', *files, cwd=source)
    run('git', 'diff', '--cached', '--check', cwd=source)
    run('git', 'commit', '-m', 'Release Beta 4 build 17: Windows-safe acknowledgements and IPA gate', cwd=source)
    print('SOURCE:', run('git', 'rev-parse', 'HEAD', cwd=source, capture=True))
    print('PACKAGES:', configs)
    print('PASS: HOTFIX PREPARED. Nothing signed, pushed or published.')


if __name__ == '__main__':
    main()
