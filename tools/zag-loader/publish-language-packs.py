#!/usr/bin/env python3
"""Build a signed Zag Loader translation feed using a separate offline Ed25519 key.
Run from the Zag Store checkout. Requires OpenSSL 3 (set --openssl if needed).
Never place the private key in the repository or on the website.
"""
import argparse, base64, importlib.util, json, os, subprocess, sys, tempfile
from pathlib import Path

# Superseded in 1.2.0: the v1 feed format was never deployed and the app no longer reads it.
if os.environ.get('ZAG_ALLOW_LEGACY_TRANSLATION_FEED') != '1':
    sys.exit('publish-language-packs.py is retired. Use translation-feed.py (see Localizations/PUBLISHING.md).')

parser=argparse.ArgumentParser(description=__doc__)
parser.add_argument('--openssl',default='openssl')
sub=parser.add_subparsers(dest='action',required=True)
p=sub.add_parser('keygen'); p.add_argument('key',type=Path)
p=sub.add_parser('public-key'); p.add_argument('key',type=Path)
p=sub.add_parser('publish'); p.add_argument('--key',type=Path,required=True); p.add_argument('--revision',type=int,required=True); p.add_argument('--output',type=Path,required=True); p.add_argument('--app-version',default='1.2.0')
a=parser.parse_args()
def openssl(*args):
    return subprocess.check_output([a.openssl,*map(str,args)])
def public(key):
    der=openssl('pkey','-in',key,'-pubout','-outform','DER')
    # Ed25519 SubjectPublicKeyInfo, RFC 8410: fixed header and 32 raw bytes.
    prefix=bytes.fromhex('302a300506032b6570032100')
    if len(der)!=44 or not der.startswith(prefix): raise ValueError('Not an Ed25519 key')
    return base64.b64encode(der[len(prefix):]).decode('ascii')
if a.action=='keygen':
    a.key.parent.mkdir(parents=True,exist_ok=True)
    fd=os.open(a.key,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600)
    try:
        with os.fdopen(fd,'wb') as f: f.write(openssl('genpkey','-algorithm','ED25519'))
        print(public(a.key))
    except BaseException:
        a.key.unlink(missing_ok=True); raise
elif a.action=='public-key': print(public(a.key))
else:
    if a.revision<=0: raise ValueError('Revision must be positive and increase for each publication')
    root=Path.cwd()/'tools/zag-loader'
    validator=root/'validate-language-catalogs.py'
    subprocess.run(['python3',str(validator)],check=True)
    spec=importlib.util.spec_from_file_location('validator',validator); v=importlib.util.module_from_spec(spec); spec.loader.exec_module(v)
    packs={code:v.read_catalog(code) for code in v.LANGUAGES}
    import re
    tokens=lambda value: sorted(re.findall(r'\{[0-9]+\}',value))
    for code,entries in packs.items():
        for key,value in entries.items():
            if tokens(key)!=tokens(value): raise ValueError(f'{code}: placeholder multiplicity differs: {key}')
    payload=json.dumps(dict(schemaVersion=1,appVersion=a.app_version,revision=a.revision,packs=packs),ensure_ascii=False,separators=(',',':'),sort_keys=True).encode()
    with tempfile.TemporaryDirectory() as d:
        d=Path(d); (d/'payload').write_bytes(payload)
        signature=openssl('pkeyutl','-sign','-rawin','-inkey',a.key,'-in',d/'payload')
        if len(signature)!=64: raise ValueError('Not an Ed25519 signature')
        (d/'signature').write_bytes(signature)
        (d/'public.pem').write_bytes(openssl('pkey','-in',a.key,'-pubout'))
        openssl('pkeyutl','-verify','-rawin','-pubin','-inkey',d/'public.pem','-in',d/'payload','-sigfile',d/'signature')
    envelope=json.dumps(dict(payload=base64.b64encode(payload).decode(),signature=base64.b64encode(signature).decode()),separators=(',',':')).encode()
    if len(envelope)>32*1024*1024: raise ValueError('Feed exceeds client limit')
    a.output.parent.mkdir(parents=True,exist_ok=True)
    with a.output.open('xb') as f: f.write(envelope)
    print(f'Signed feed: {a.output} ({len(envelope)} bytes), revision {a.revision}')
    print('Public key:',public(a.key))
