#!/bin/bash
# Offline checks for signed, extension-free test apps before device validation.
set -euo pipefail
host="${1:?Pass the signed host .app and dev Store .app}"
store="${2:?Pass the signed dev Store .app}"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for app in "$host" "$store"; do
    codesign --verify --deep --strict "$app"
    codesign -d --entitlements - --xml "$app" > "$tmp/$(basename "$app").plist" 2>/dev/null
    codesign -d --extract-certificates="$tmp/$(basename "$app").cert" "$app" 2>/dev/null
done
python3 - "$tmp" "$host" "$store" <<'PY'
from pathlib import Path
import plistlib, sys
tmp, host, store = map(Path, sys.argv[1:])
team = 'FTB8PRW638'
def plist(file):
    return plistlib.loads(file.read_bytes())
def check(app, suffix, target):
    info = plist(app/'Info.plist')
    identifier = 'app.zagstore.containers.' + suffix
    assert info['CFBundleIdentifier'] == identifier and info['MinimumOSVersion'] == target
    assert not (app/'PlugIns').exists() and not (app/'Extensions').exists()
    ent = plist(tmp/(app.name+'.plist'))
    assert ent['application-identifier'] == team+'.'+identifier
    assert ent['keychain-access-groups'] == [team+'.'+identifier]
    return info, {scheme for entry in info['CFBundleURLTypes'] for scheme in entry['CFBundleURLSchemes']}
h, hs = check(host, 'dev', '15.0')
s, ss = check(store, 'storedev', '16.4')
assert (tmp/(host.name+'.cert0')).read_bytes() == (tmp/(store.name+'.cert0')).read_bytes()
assert 'zagcontainers' in hs and 'livecontainer' in hs and 'zagstore-'+s['CFBundleIdentifier'] in ss
assert h['CFBundleExecutable'] == 'LiveContainer'  # native adoption check
assert h['CFBundleName'] == h['CFBundleDisplayName'] == 'Zag Containers'
names = list(host.glob('*.lproj/InfoPlist.strings'))
assert names and all(plist(f)['CFBundleName'] == 'Zag Containers' for f in names)
assert h['CFBundleIcons']['CFBundlePrimaryIcon']['CFBundleIconName'] == 'AppIcon'
assert not (host/'Settings.bundle').exists() and not list(host.glob('AppIconGrey*'))
assert (host/'AppIcon60x60@2x.png').is_file()
assert h['UTExportedTypeDeclarations'][0]['UTTypeTagSpecification']['public.filename-extension'] == ['zagguest']
notices = (host/'ZagLicences.txt').read_text()
assert all(name in notices for name in ['LiveContainer', 'GNU AFFERO GENERAL PUBLIC LICENSE', 'litehook', 'CydiaSubstrate'])
assert not any(f.suffix.lower() in {'.p12','.pfx','.key','.pem'} for f in host.rglob('*'))
print(f"PASS: signed dev pair, entitlements, schemes, host identity ({len(names)} locales), icon and notices")
PY
