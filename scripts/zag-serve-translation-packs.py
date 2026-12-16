#!/usr/bin/env python3
"""Production static translation delivery. Run as root on zagstore-prod-01.
No private keys are used on this host. No PHP/WordPress changes.
"""
import argparse, base64, datetime as dt, fcntl, hashlib, json, os, re, shutil, socket, stat, subprocess, tempfile, time
from pathlib import Path

ROOT=Path('/var/www/zagstore-translation-delivery')
DEST=ROOT/'translations/v1'
CONF=Path('/etc/nginx/sites-enabled/zagstore.app')
SNIPPET=Path('/etc/nginx/snippets/zagstore-translation-delivery.conf')
BACKUPS=Path('/var/backups/zagstore-translation-delivery')
KEY=bytes.fromhex('97d3cdfae45c59280ad546bcd48f43bdb20b503cadc1d7c018b4a45893b3109b')
KEY_ID='zag-v2-2026-b'; DOMAIN=b'ZagStore.translation-manifest.v1\n'
CATALOGUE_DOMAIN=b'ZagStore.language-catalogue.v1\n'; CATALOGUE_LIMIT=393216
TAG=re.compile(r'[a-z]{2,3}(?:-[A-Z][a-z]{3})?(?:-(?:[A-Z]{2}|[0-9]{3}))?(?:-(?:[a-z0-9]{5,8}|[0-9][a-z0-9]{3})){0,2}\Z')
LANGS={'en-GB','en-US','bg','ko','ar','cs','de','es','fr','id','it','pl','ru','tr','vi','zh-Hans'}
HEX=re.compile(r'[0-9a-f]{64}\Z'); MAX=4*1024*1024
ROUTE='''# Zag Store: independent, signed translation distribution.
location ^~ /translations/v1/ {
    root /var/www/zagstore-translation-delivery;
    default_type application/json;
    types { application/json json; }
    autoindex off;
    disable_symlinks on;
    limit_except GET { deny all; }
    etag on;
    if_modified_since exact;
    expires off;
    add_header Cache-Control "no-cache, must-revalidate" always;
    add_header X-Content-Type-Options nosniff always;
    try_files $uri =404;
}
'''
def require(ok,message):
    if not ok: raise ValueError(message)
def pairs(items):
    d={}
    for k,v in items:
        require(k not in d,'Duplicate JSON key');d[k]=v
    return d
def decode(b):return json.loads(b,object_pairs_hook=pairs)
def sha(b):return hashlib.sha256(b).hexdigest()
def read(p,limit=MAX):
    require(p.is_file() and not p.is_symlink() and p.stat().st_size<=limit,'Invalid file: '+str(p))
    return p.read_bytes()
def safe_directory(p):
    require(not p.is_symlink(),'Symlink refused: '+str(p))
    if not p.exists():p.mkdir(mode=0o755,parents=True)
    require(p.is_dir() and p.stat().st_uid==0 and not p.stat().st_mode & 0o022,'Directory must be root-controlled: '+str(p))
def atomic(path,data,mode=0o644):
    require(not path.is_symlink(),'Symlink refused: '+str(path))
    old=path.stat() if path.exists() else None
    fd,name=tempfile.mkstemp(prefix='.zag-',dir=path.parent)
    try:
        with os.fdopen(fd,'wb') as f:
            f.write(data);f.flush();os.fsync(f.fileno());os.fchmod(f.fileno(),mode)
            if old:os.fchown(f.fileno(),old.st_uid,old.st_gid)
        if old and int(os.stat(name).st_mtime)<=int(old.st_mtime):
            # Nginx's static ETag uses mtime and length. Avoid same-second collisions.
            os.utime(name,(time.time(),int(old.st_mtime)+1))
        os.replace(name,path)
    finally:
        if os.path.exists(name):os.unlink(name)
def verified(envelope,domain,limit,key=KEY):
    e=decode(envelope); require(set(e)=={'keyID','payload','signature'} and e['keyID']==KEY_ID,'Unexpected envelope')
    data=base64.b64decode(e['payload'],validate=True);sig=base64.b64decode(e['signature'],validate=True)
    require(len(sig)==64 and len(data)<=limit,'Invalid signature or payload length')
    with tempfile.TemporaryDirectory() as t:
        p=Path(t);(p/'public.der').write_bytes(bytes.fromhex('302a300506032b6570032100')+key)
        (p/'body').write_bytes(domain+data);(p/'signature').write_bytes(sig)
        subprocess.run(['openssl','pkeyutl','-verify','-pubin','-keyform','DER','-inkey',str(p/'public.der'),'-rawin','-in',str(p/'body'),'-sigfile',str(p/'signature')],check=True,stdout=subprocess.DEVNULL)
    return decode(data)
def catalogue(envelope,schema):
    # Full metadata rules ran at signing time and run again in the app; the host
    # checks authenticity, shape, schema, dates and identifiers.
    c=verified(envelope,CATALOGUE_DOMAIN,262144)
    require(set(c)=={'schemaVersion','kind','schema','revision','issuedAt','expiresAt','languages'},'Unexpected catalogue fields')
    require(c['schemaVersion']==1 and c['kind']=='zagstore-language-catalogue' and c['schema']==schema,'Wrong catalogue version or schema')
    require(type(c['revision']) is int and 0<c['revision']<2**53 and isinstance(c['languages'],list) and len(c['languages'])<=256,'Invalid catalogue')
    fresh({'updatedAt':c['issuedAt'],'expiresAt':c['expiresAt']})
    ids=[e.get('id') if isinstance(e,dict) else None for e in c['languages']]
    require(all(isinstance(i,str) and TAG.fullmatch(i) and i not in LANGS for i in ids) and len(set(ids))==len(ids),'Invalid catalogue language identifiers')
    return c,set(ids)
def signature(envelope,key=KEY,extra=frozenset()):
    m=verified(envelope,DOMAIN,16384,key);require(set(m)=={'schemaVersion','language','schema','revision','sha256','byteCount','updatedAt','expiresAt'},'Unexpected manifest fields')
    require(m['schemaVersion']==1 and type(m['revision']) is int and 0<m['revision']<2**63 and type(m['byteCount']) is int and 0<m['byteCount']<=MAX,'Invalid metadata')
    require((m['language'] in LANGS or m['language'] in extra) and HEX.fullmatch(m['schema']) and HEX.fullmatch(m['sha256']),'Invalid path metadata')
    return m
def fresh(m):
    now=dt.datetime.now(dt.timezone.utc);u=dt.datetime.fromisoformat(m['updatedAt'].replace('Z','+00:00'));e=dt.datetime.fromisoformat(m['expiresAt'].replace('Z','+00:00'))
    require(u<=now+dt.timedelta(minutes=5) and now<e and u<e<=u+dt.timedelta(days=31),'Manifest dates invalid')
def setup():
    for p in (ROOT,ROOT/'translations',DEST,BACKUPS):safe_directory(p)
    require(CONF.is_file(),'Expected production Nginx configuration not found; no configuration change')
    conf=CONF.resolve();original=read(conf,1024*1024);s=original.decode()
    include='include '+str(SNIPPET)+';'
    if include in s:
        require(s.count(include)==1 and read(SNIPPET,65536)==ROUTE.encode(),'Existing route differs; manual inspection needed')
        subprocess.run(['nginx','-t'],check=True);print('PASS: Translation route already configured');return
    require('/translations/v1/' not in s and not SNIPPET.exists(),'Existing translation route; refusing overwrite')
    # Guarded exact match in the known production vhost. Never guess if it changed.
    matches=list(re.finditer(r'(?m)^([ \t]*)server_name[ \t]+zagstore\.app[ \t]*;[ \t]*(?:#[^\n]*)?$',s))
    require(len(matches)==1,'Expected one exact server_name zagstore.app; inspect Nginx configuration manually')
    m=matches[0];starts=list(re.finditer(r'(?m)^\s*server\s*\{',s[:m.start()]));require(starts,'Cannot locate server block')
    following=re.search(r'(?m)^\s*server\s*\{',s[m.end():]);end=m.end()+following.start() if following else len(s)
    block=s[starts[-1].start():end]
    require(re.search(r'(?m)^\s*listen\s+[^;]*443[^;]*ssl\b[^;]*;',block),'Expected the HTTPS production server block')
    modified=s[:m.end()]+'\n'+m.group(1)+include+s[m.end():]
    backup=BACKUPS/('nginx-'+str(time.time_ns())+'.conf');atomic(backup,original,0o600)
    try:
        atomic(SNIPPET,ROUTE.encode());atomic(conf,modified.encode(),stat.S_IMODE(conf.stat().st_mode))
        subprocess.run(['nginx','-t'],check=True);subprocess.run(['systemctl','reload','nginx'],check=True)
    except BaseException:
        atomic(conf,original,stat.S_IMODE(conf.stat().st_mode))
        if SNIPPET.exists():SNIPPET.unlink()
        subprocess.run(['nginx','-t'],check=True);subprocess.run(['systemctl','reload','nginx'],check=True)
        raise
    print('PASS: Dedicated HTTPS route installed; backup:',backup)
def publish(source):
    require(read(SNIPPET,65536)==ROUTE.encode(),'Run setup first')
    for p in (ROOT,ROOT/'translations',DEST):safe_directory(p)
    require(source.is_dir() and not source.is_symlink(),'Expected signed release directory')
    manifests=sorted(source.glob('*/*/manifest.json'));catalogues=sorted(source.glob('*/catalogue.json'))
    require(len(manifests)<=16+256 and len(catalogues)<=1 and (manifests or catalogues),'No release, or too many manifests')
    # Languages the staged or the published catalogue lists may carry packs.
    extra=set();staged=None
    for path in catalogues:
        schema=path.parent.name;require(HEX.fullmatch(schema) and not path.parent.is_symlink(),'Invalid catalogue directory')
        envelope=read(path,CATALOGUE_LIMIT);c,ids=catalogue(envelope,schema);extra|=ids
        target=DEST/schema/'catalogue.json'
        if target.exists():
            oldData=read(target,CATALOGUE_LIMIT);old,oldIds=catalogue_any(oldData,schema);extra|=oldIds
            require(c['revision']>old['revision'] or envelope==oldData,'Catalogue revision reuse or downgrade refused')
        staged=(path,target,envelope,c,ids,schema)
    for path in manifests:
        target=DEST/path.parent.parent.name/'catalogue.json'
        if target.exists():extra|=catalogue_any(read(target,CATALOGUE_LIMIT),path.parent.parent.name)[1]
    releases=[]; expected=set(p for p in catalogues)
    for path in manifests:
        envelope=read(path,65536);m=signature(envelope,extra=frozenset(extra));fresh(m)
        rel=Path(m['schema'])/m['language'];require(path.relative_to(source)==rel/'manifest.json','Manifest directory mismatch')
        packPath=source/rel/(m['sha256']+'.json');pack=read(packPath)
        require(len(pack)==m['byteCount'] and sha(pack)==m['sha256'],'Pack hash or length mismatch')
        d=decode(pack);require(isinstance(d,dict) and all(isinstance(k,str) and isinstance(v,str) for k,v in d.items()),'Invalid pack shape')
        for p in (source/rel,source/rel.parent):require(not p.is_symlink(),'Symlink in release')
        dest=DEST/rel;safe_directory(dest.parent);safe_directory(dest)
        target=dest/'manifest.json'
        if target.exists():
            oldData=read(target,65536);old=signature(oldData)
            require(m['revision']>old['revision'] or envelope==oldData,'Revision reuse or downgrade refused')
        packTarget=dest/packPath.name
        if packTarget.exists():require(read(packTarget)==pack,'Immutable pack collision')
        releases.append((dest,packTarget,pack,envelope,m));expected.update({path,packPath})
    require({p for p in source.rglob('*') if p.is_file() or p.is_symlink()}==expected,'Unexpected release contents')
    if staged:
        # Every offered language must already be downloadable when the catalogue goes live.
        _,_,_,c,ids,schema=staged
        shipping={m['language'] for *_,m in releases if m['schema']==schema}
        for tag in ids:require(tag in shipping or (DEST/schema/tag/'manifest.json').is_file(),tag+': catalogue language has no published pack')
    # All manifests verified and all files staged before making anything visible.
    for _,target,pack,_,_ in releases:
        if not target.exists():atomic(target,pack)
    for dest,_,_,envelope,m in releases:
        target=dest/'manifest.json'
        if not target.exists() or read(target,65536)!=envelope:atomic(target,envelope)
        print('PUBLISHED:',m['language'],'revision',m['revision'])
        print('https://zagstore.app/translations/v1/'+m['schema']+'/'+m['language']+'/manifest.json')
    if staged:
        # Last, so a language never appears before its pack can be fetched.
        _,target,envelope,c,_,schema=staged;safe_directory(target.parent)
        if not target.exists() or read(target,CATALOGUE_LIMIT)!=envelope:atomic(target,envelope)
        print('PUBLISHED: language catalogue revision',c['revision'],'with',len(c['languages']),'languages')
        print('https://zagstore.app/translations/v1/'+schema+'/catalogue.json')
def catalogue_any(envelope,schema):
    # A published catalogue may have expired; its identifiers still authorise updates.
    c=verified(envelope,CATALOGUE_DOMAIN,262144)
    require(c.get('schema')==schema and isinstance(c.get('languages'),list),'Invalid published catalogue')
    ids={e['id'] for e in c['languages'] if isinstance(e,dict) and isinstance(e.get('id'),str) and TAG.fullmatch(e['id'])}
    return c,ids

def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('mode',choices=['setup','publish']);p.add_argument('source',type=Path,nargs='?');a=p.parse_args()
    require(os.geteuid()==0 and socket.gethostname().split('.')[0]=='zagstore-prod-01','Expected root on zagstore-prod-01')
    with open('/run/lock/zagstore-translation-delivery.lock','a') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX)
        if a.mode=='setup':setup()
        else:require(a.source is not None,'Signed release required');publish(a.source.resolve())
if __name__=='__main__':main()
