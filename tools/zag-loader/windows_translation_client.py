#!/usr/bin/env python3
"""Read-only network client for the existing signed Zag Loader translation feed.
Only translation cache and its replay floor are written. Never runs feed content.
Uses the release verifier and the bundled English catalogue, without dependencies.
"""
import base64, datetime as dt, hashlib, importlib.util, json, os, sys, tempfile, time
from pathlib import Path
from urllib.request import build_opener, HTTPRedirectHandler, Request
from urllib.parse import urlsplit

HERE = Path(__file__).resolve().parent
KEY_ID = 'zag-loader-translations-v1'
PUBLIC = base64.b64decode('YggNRk5tO+SGFDH/cDhfBEzSN9JA/9lL3dxlG/W+zJM=')
BASE = 'https://zagstore.app/translations/loader/'
VERSION = '1.2.1'
LIMIT = 64 * 1024 * 1024
META = ('id', 'nativeName', 'englishName', 'region', 'direction')

def module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result

F = module('zag_translation_feed', HERE/'translation-feed.py')
C = F._catalogs()
KEYS = F.english_keys(C)
SOURCE = F.source_catalog(KEYS)
BUNDLED = set(C.LANGUAGES)
BUNDLED_VERSION = C.read_json(C.ROOT/'manifest.json', 32768)['catalogVersion']

def b64(data): return base64.b64encode(data).decode('ascii')
def un64(data): return base64.b64decode(data, validate=True)
def sha(data): return hashlib.sha256(data).hexdigest()
def need(ok, message): F.require(ok, message)

def parse_envelope(raw, public=PUBLIC, key_id=KEY_ID, fresh=False):
    _, data, manifest = F.open_envelope(raw, public, key_id)
    now = dt.datetime.now(dt.timezone.utc)
    need(F.utc(manifest['published']) <= now + dt.timedelta(minutes=5), 'Future manifest')
    if fresh: need(F.utc(manifest['expires']) > now, 'Expired manifest')
    app = manifest['application']; current = F.version_components(VERSION)
    need(current >= F.version_components(app['minimumVersion']) and
         ('maximumVersionExclusive' not in app or current < F.version_components(app['maximumVersionExclusive'])), 'Incompatible application')
    return sha(data), manifest

def eligible(entry):
    tag = entry['id']; bundled_case = {x.lower() for x in BUNDLED}
    if entry['sourceCatalog'] != SOURCE or entry['keyCount'] > len(KEYS): return False
    if entry['kind'] == 'update': return tag in BUNDLED and entry['catalogVersion'] > BUNDLED_VERSION
    return tag.lower() not in bundled_case and F.parse_tag(tag)['language'] not in F.DEPRECATED

def package(raw, entry):
    need(len(raw) == entry['size'] and sha(raw) == entry['sha256'], 'Artifact integrity mismatch')
    p = F.validate_package(raw, KEYS, C)
    need(p['language'] == {k:entry[k] for k in META if k in entry} and
         p['catalogVersion'] == entry['catalogVersion'] and p['sourceCatalog'] == SOURCE and
         len(p['translations']) == entry['keyCount'] and p.get('contributors',[]) == entry.get('contributors',[]), 'Artifact metadata mismatch')
    if entry['kind'] == 'update': need(set(p['translations']) == KEYS, 'Incomplete official catalogue')
    return p

def empty(): return {'latest':None, 'envelopes':{}, 'packs':{}}

def inspect(state, public=PUBLIC, key_id=KEY_ID):
    need(isinstance(state,dict) and set(state)=={'latest','envelopes','packs'}, 'Invalid cache')
    need(len(state['envelopes']) <= 257 and len(state['packs']) <= 256, 'Cache limit')
    manifests={}
    for digest, raw in state['envelopes'].items():
        actual,m=parse_envelope(un64(raw),public,key_id)
        need(actual==digest,'Cached manifest digest mismatch'); manifests[digest]=m
    latest=state['latest']; highest=manifests.get(latest)
    need((latest is None and not manifests and not state['packs']) or highest is not None,'Missing latest manifest')
    if highest is not None: need(all(m['sequence']<=highest['sequence'] for m in manifests.values()),'Invalid cache sequence')
    packs={}; entries={}; seen=set(); total=0
    for tag,item in state['packs'].items():
        need(tag.lower() not in seen,'Duplicate cached language'); seen.add(tag.lower())
        m=manifests[item['manifest']]; entry=next((x for x in m['languages'] if x['id']==tag),None)
        need(entry is not None,'Unlisted cached language')
        raw=un64(item['data']); total+=len(raw)
        need(total <= F.TOTAL_LIMIT,'Cache catalogue size exceeded')
        if not eligible(entry): continue
        p=package(raw,entry); packs[tag]=p; entries[tag]=entry
    return highest,packs,entries

def advance(state, envelope, fetch, floor=(0,''), public=PUBLIC, key_id=KEY_ID):
    previous,old_packs,old_entries=inspect(state,public,key_id)
    digest,m=parse_envelope(envelope,public,key_id,fresh=True)
    need(SOURCE in m['sourceCatalogs'],'No compatible source catalogue')
    seq=m['sequence']; prior=previous['sequence'] if previous else 0
    need(seq>=max(floor[0],prior),'Manifest replay')
    if seq==floor[0]: need(digest==floor[1],'Sequence equivocation')
    if seq==prior: need(digest==state['latest'],'Sequence equivocation')
    if previous and seq>prior: F.audit_sequence(previous,m)
    # Also compare to previously accepted packs omitted from subsequent manifests.
    result=json.loads(json.dumps(state)); result['latest']=digest; result['envelopes'][digest]=b64(envelope)
    for entry in m['languages']:
        if not eligible(entry): continue
        tag=entry['id']; old=old_entries.get(tag)
        need(not any(t.lower()==tag.lower() and t!=tag for t in old_entries),'Language collision')
        if old:
            need(entry['catalogVersion']>=old['catalogVersion'],'Catalogue downgrade')
            if entry['catalogVersion']==old['catalogVersion']:
                need(entry['sha256']==old['sha256'],'Catalogue equivocation')
                continue
        raw=fetch(BASE+'v1/'+entry['path'],entry['size'])
        package(raw,entry)
        result['packs'][tag]={'manifest':digest,'data':b64(raw)}
    # Retain installed languages removed from the feed, with their signed provenance.
    # Remove cached packs superseded by a newer bundled source/catalogue.
    for tag in list(result['packs']):
        item=result['packs'][tag]
        origin = m if item['manifest']==digest else parse_envelope(un64(result['envelopes'][item['manifest']]),public,key_id)[1]
        entry=next(e for e in origin['languages'] if e['id']==tag)
        if not eligible(entry): del result['packs'][tag]
    used={digest}|{v['manifest'] for v in result['packs'].values()}
    result['envelopes']={k:v for k,v in result['envelopes'].items() if k in used}
    inspect(result,public,key_id)
    return result

class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self,*args,**kwargs): return None

def download(url, limit):
    u=urlsplit(url)
    need(u.scheme=='https' and u.netloc=='zagstore.app' and not u.query and not u.fragment and
         (u.path=='/translations/loader/v1.json' or u.path.startswith('/translations/loader/v1/')), 'Unsafe URL')
    opener=build_opener(NoRedirect())
    with opener.open(Request(url,headers={'Accept':'application/json','Cache-Control':'no-cache','User-Agent':'ZagLoader/1.2.1'}),timeout=10) as response:
        need(response.status==200 and response.geturl()==url,'Unexpected response')
        raw=response.read(limit+1); need(len(raw)<=limit,'Oversized response'); return raw

def floor_read():
    import winreg
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER,r'Software\Zag Loader\Translations') as key:
            seq,digest=json.loads(winreg.QueryValueEx(key,'AcceptedManifest')[0]); return int(seq),digest
    except FileNotFoundError: return (0,'')

def floor_write(floor):
    import winreg
    with winreg.CreateKey(winreg.HKEY_CURRENT_USER,r'Software\Zag Loader\Translations') as key:
        winreg.SetValueEx(key,'AcceptedManifest',0,winreg.REG_SZ,json.dumps(floor,separators=(',',':')))

def snapshot(state, error=''):
    highest,packs,entries=inspect(state)
    # Identity of the effective remote layer; unchanged feed sequence needn't rebuild UI.
    identity=sha(F.canonical_json({k:[v['sha256'],v['catalogVersion']] for k,v in entries.items()}))
    return {'ok':True,'sequence':highest['sequence'] if highest else 0,'fingerprint':identity,'catalogues':packs,'error':error}

def run(command):
    import msvcrt
    root=Path(os.environ['LOCALAPPDATA'])/'Zag Loader'/'OfficialTranslations'; root.mkdir(parents=True,exist_ok=True)
    cache=root/'verified.json'
    with (root/'lock').open('a+b') as lock:
        if lock.tell()==0: lock.write(b'0'); lock.flush()
        lock.seek(0); msvcrt.locking(lock.fileno(),msvcrt.LK_LOCK,1)
        try:
            floor=floor_read(); state=empty(); error=''
            if cache.exists():
                try:
                    candidate=F.strict_json(cache.open('rb').read(LIMIT+1),LIMIT)
                    highest,_,_=inspect(candidate)
                    seq=highest['sequence'] if highest else 0
                    need(seq>=floor[0] and (seq!=floor[0] or seq==0 or candidate['latest']==floor[1]),'Cached replay')
                    state=candidate
                    if seq>floor[0]: floor=(seq,candidate['latest']); floor_write(floor)
                except Exception: error='Cached translation verification failed'
            if command=='check':
                try:
                    raw=download(BASE+'v1.json',F.MANIFEST_LIMIT*2)
                    candidate=advance(state,raw,download,floor)
                    data=F.canonical_json(candidate); need(len(data)<=LIMIT,'Cache limit exceeded')
                    if candidate!=state:
                        fd,tmp=tempfile.mkstemp(prefix='.catalogue-',dir=root)
                        try:
                            with os.fdopen(fd,'wb') as stream: stream.write(data); stream.flush(); os.fsync(stream.fileno())
                            os.replace(tmp,cache)
                        finally: Path(tmp).unlink(missing_ok=True)
                    state=candidate; highest,_,_=inspect(state)
                    floor_write((highest['sequence'],state['latest'])); error=''
                except Exception: error='Translation feed unavailable or verification failed; existing translations kept'
            return snapshot(state,error)
        finally:
            lock.seek(0); msvcrt.locking(lock.fileno(),msvcrt.LK_UNLCK,1)

# Test the actual pinned-format verification with an isolated deterministic test key.
# No network, registry, production key access, or user data writes.
def self_test():
    seed=bytes(range(32)); public=F.public_key(seed); kid='zl-dev-client-test'
    now=dt.datetime.now(dt.timezone.utc).replace(microsecond=0)
    stamp=lambda t:t.strftime('%Y-%m-%dT%H:%M:%SZ')
    tag=next(t for t in ('ca','is','af','eu') if t not in BUNDLED)
    key=next(k for k in sorted(KEYS) if C.valid_translation(k,k,tag))
    def make(seq, version, tag=tag, kind='additional'):
        language={'id':tag,'nativeName':'Test','englishName':'Test','direction':'ltr'}
        p={'format':F.PACKAGE_FORMAT,'schemaVersion':2,'language':language,'catalogVersion':version,'sourceCatalog':SOURCE,'contributors':[],'translations':{key:key}}
        raw=F.canonical_json(p); e=F._manifest_entry(p,kind,'catalogs/'+tag+'-'+str(version)+'.json',raw)
        m={'feed':F.MANIFEST_FEED,'schemaVersion':2,'sequence':seq,'published':stamp(now-dt.timedelta(minutes=1)),'expires':stamp(now+dt.timedelta(days=1)),'application':{'minimumVersion':'1.2.0','maximumVersionExclusive':'1.3.0'},'sourceCatalogs':[SOURCE],'languages':[e]}
        data=F.canonical_json(m); envelope=F.canonical_json({'format':F.ENVELOPE_FORMAT,'keyId':kid,'manifest':b64(data),'signature':b64(F.sign(seed,F.SIGNATURE_DOMAIN+data))})
        return envelope,raw
    env,raw=make(1,1); calls=[]
    def fetch(url,n): calls.append(url); return raw
    state=advance(empty(),env,fetch,public=public,key_id=kid)
    assert tag in inspect(state,public,kid)[1] and len(calls)==1
    assert advance(state,env,fetch,public=public,key_id=kid)==state and len(calls)==1
    env2,raw2=make(2,2); upgraded=advance(state,env2,lambda u,n:raw2,public=public,key_id=kid)
    assert inspect(upgraded,public,kid)[1][tag]['catalogVersion']==2
    for action in (lambda:advance(upgraded,env,fetch,public=public,key_id=kid),lambda:advance(state,env2,lambda u,n:b'bad',public=public,key_id=kid),lambda:advance(empty(),env,fetch,public=PUBLIC,key_id=KEY_ID),lambda:advance(state,make(1,2)[0],lambda u,n:raw2,public=public,key_id=kid)):
        try: action()
        except Exception: continue
        raise AssertionError('Unsafe translation accepted')
    print('PASS: signed new language, changed catalogue, unchanged no-download, replay/equivocation, corrupt artifact, wrong key; source '+SOURCE)

if __name__=='__main__':
    if sys.argv[1:]==['--self-test']: self_test()
    elif len(sys.argv)==2 and sys.argv[1] in ('load','check'):
        # ASCII escaping avoids console/codepage differences; WPF decodes JSON.
        print(json.dumps(run(sys.argv[1]),ensure_ascii=True,separators=(',',':')))
    else: raise SystemExit('Expected load, check, or --self-test')
