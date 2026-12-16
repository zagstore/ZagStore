#!/usr/bin/env python3
"""Prepare translation-only signed static files. Never deploy or use the network.

Sign with the existing, independently provisioned production Ed25519 key on
its authorised signing host. Never copy a private key into this repository.
The public key below matches ZagUpdateTrustStore.swift in the source snapshot.
"""
import argparse, base64, datetime, hashlib, importlib.util, json, os, re, tempfile, getpass
from pathlib import Path

DOMAIN=b'ZagStore.translation-manifest.v1\n'
KEY_ID='zag-v2-2026-b'
PUBLIC_KEY=bytes.fromhex('97d3cdfae45c59280ad546bcd48f43bdb20b503cadc1d7c018b4a45893b3109b')
LANGS=('en-GB','en-US','bg','ko','ar','cs','de','es','fr','id','it','pl','ru','tr','vi','zh-Hans')
MAX_BYTES=4*1024*1024
ROOT=Path(__file__).resolve().parent.parent
_spec=importlib.util.spec_from_file_location('policy',Path(__file__).resolve().parent/'zag_language_policy.py')
policy=importlib.util.module_from_spec(_spec);_spec.loader.exec_module(policy)

def pairs(items):
    d={}
    for k,v in items:
        if k in d: raise ValueError('Duplicate JSON key: '+k)
        d[k]=v
    return d

def read(path):
    if not path.is_file() or path.is_symlink() or path.stat().st_size>MAX_BYTES: raise ValueError('Invalid file: '+str(path))
    data=path.read_bytes();return data,json.loads(data,object_pairs_hook=pairs)

def markers(s):return sorted(re.findall(r'\{([0-9]+)\}',s))
def allowed(k,ref,v):
    return (isinstance(ref,str) and isinstance(v,str) and markers(k)==markers(v) and
            not any('%' in x for x in (k,ref,v)) and '\\' not in k and
            not any('http://' in x or 'https://' in x for x in (k,ref,v)) and
            bool(v.strip()) and len(v.encode('utf-8'))<=32768 and
            not any(ord(c)<32 and ord(c) not in (9,10,13) for c in v) and
            ref.startswith(' ')==v.startswith(' ') and ref.endswith(' ')==v.endswith(' '))

def encode(obj):return (json.dumps(obj,ensure_ascii=False,sort_keys=True,separators=(',',':'))+'\n').encode()
def sha(data):return hashlib.sha256(data).hexdigest()
def utc(date):return date.strftime('%Y-%m-%dT%H:%M:%SZ')
def prepare(base,edited,english,language=None):
    if not isinstance(edited,dict) or set(edited)!=set(base):raise ValueError('Expected a complete export with exactly the baseline keys')
    words={}; skipped=[]
    for k,v in edited.items():
        ref=base[k] if isinstance(base[k],str) else english.get(k) if base[k] is None else None
        if v is None:continue
        # Additional (non-bundled) languages also meet the app's Unicode policy.
        if allowed(k,ref,v) and (language is None or policy.is_safe(v,language,16384,line_breaks=True)):words[k]=v
        elif v==base[k]:skipped.append(k)
        else:raise ValueError('Unsupported or unsafe edit: '+k)
    return words,skipped

def make_manifest(language,schema,revision,pack,now):
    return {'schemaVersion':1,'language':language,'schema':schema,'revision':revision,
            'sha256':sha(pack),'byteCount':len(pack),'updatedAt':utc(now),'expiresAt':utc(now+datetime.timedelta(days=30))}
def envelope(payload,key):
    body=encode(payload);sig=key.sign(DOMAIN+body)
    return encode({'keyID':KEY_ID,'payload':base64.b64encode(body).decode(),'signature':base64.b64encode(sig).decode()})

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--defaults',type=Path,default=ROOT/'Feather/Resources/TranslationDefaults')
    p.add_argument('--translations',type=Path,required=True,help='Directory of language JSON edits; absent languages are skipped')
    p.add_argument('--revision',type=int,default=None,help='Monotonically increasing positive revision (default: UTC Unix milliseconds)')
    p.add_argument('--private-key',type=Path,required=True,help='Local Ed25519 PEM or 32-byte raw seed on the authorised signing host')
    p.add_argument('--output',type=Path,required=True,help='New empty output path; never overwrite earlier releases')
    p.add_argument('--catalogue-source',type=Path,help='Language catalogue source; its additional languages are packed too')
    a=p.parse_args()
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
    from cryptography.hazmat.primitives.serialization import load_pem_private_key,Encoding,PublicFormat
    if a.revision is None: a.revision=int(datetime.datetime.now(datetime.timezone.utc).timestamp()*1000)
    if not 0<a.revision<2**63 or a.output.exists():raise SystemExit('Revision must be positive, and output must not exist')
    data=a.private_key.read_bytes()
    if len(data)==32: key=Ed25519PrivateKey.from_private_bytes(data)
    else:
        try: key=load_pem_private_key(data,password=None)
        except TypeError: key=load_pem_private_key(data,password=getpass.getpass('Translation signing key passphrase: ').encode())
    if not isinstance(key,Ed25519PrivateKey) or key.public_key().public_bytes(Encoding.Raw,PublicFormat.Raw)!=PUBLIC_KEY:raise SystemExit('Key does not match the provisioned production trust anchor')
    english_data,english=read(a.defaults/'ZagTranslationDefaults-en-GB.json');schema=sha(english_data)
    now=datetime.datetime.now(datetime.timezone.utc);files={}
    additional=()
    if a.catalogue_source:
        meta=policy.decode(a.catalogue_source.read_bytes())['languages']
        for m in meta:
            error=policy.validate_entry(dict(m,completeness=0))
            if error:raise SystemExit(f"{m.get('id')}: {error}")
        additional=tuple(m['id'] for m in meta)
    for lang in LANGS+additional:
        source=a.translations/(lang+'.json')
        if not source.exists():
            if lang in additional:raise SystemExit(lang+': catalogue language without a translation file')
            continue
        if lang in additional:
            # No bundled file: the UK English key set with every value missing,
            # exactly as the app synthesises it. Bundled packs are never touched.
            base={k:None for k in english};check=lang
        else:
            _,base=read(a.defaults/('ZagTranslationDefaults-'+lang+'.json'));check=None
        _,edits=read(source);words,skipped=prepare(base,edits,english,check)
        pack=encode(words)
        if len(pack)>MAX_BYTES:raise ValueError('Oversized pack')
        manifest=make_manifest(lang,schema,a.revision,pack,now)
        files[schema+'/'+lang+'/'+manifest['sha256']+'.json']=pack
        files[schema+'/'+lang+'/manifest.json']=envelope(manifest,key)
        print(f'{lang}: {len(words)} runtime entries; {len(skipped)} unchanged native-only entries excluded')
    if not files:raise SystemExit('No translation files supplied')
    a.output.mkdir(parents=True,exist_ok=False)
    for rel,content in files.items():
        path=a.output/rel;path.parent.mkdir(parents=True,exist_ok=True);path.write_bytes(content)
    print('Schema:',schema);print('Prepared static directory:',a.output)
    print('Upload hash-named packs first, then replace manifests atomically. No publication performed.')
if __name__=='__main__':main()
