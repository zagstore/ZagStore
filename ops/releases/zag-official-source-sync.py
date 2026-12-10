#!/usr/bin/env python3
# Official source synchroniser. No signing secrets, no website or app code changes.
# Stable and beta releases: the source follows the stable channel once production
# approves a stable release, otherwise the beta channel. Public names come from
# zag_release_identity (classification is separate from the delivering channel).
import argparse, base64, datetime as dt, hashlib, json, os, plistlib, re, struct, subprocess, tempfile, zipfile, fcntl, stat, sys
from pathlib import Path

def verify_signature(key, signature, message):
    require(len(key)==32 and len(signature)==64,'Invalid Ed25519 key/signature size')
    with tempfile.TemporaryDirectory(prefix='zag-source-verify-') as d:
        d=Path(d)
        (d/'key.der').write_bytes(bytes.fromhex('302a300506032b6570032100')+key)
        (d/'message').write_bytes(message); (d/'signature').write_bytes(signature)
        r=subprocess.run(['/usr/bin/openssl','pkeyutl','-verify','-pubin','-inkey',str(d/'key.der'),'-keyform','DER','-rawin','-in',str(d/'message'),'-sigfile',str(d/'signature')],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        require(r.returncode==0,'Invalid Ed25519 signature')
ICON = 'https://raw.githubusercontent.com/zagstore/ZagStore/35ad77019138b96034d40c5a5e11e02aab9eacab/Feather/Resources/Assets.xcassets/AppIcon.appiconset/zagstore.png'

PRODUCTION = 'https://zagstore.app'

REPO = 'zagstore/zag-store-releases'

SCREENSHOT_FOLDER = 'screenshots-255098e56f413c80'

SCREENSHOT_RECORDS = [{'name': '01-today.png', 'sha256': 'd23df8c389df7775ad964eb7cb927e3b27a15a8ebad023b507cff033ce24d825', 'width': 944, 'height': 2048}, {'name': '02-sources.png', 'sha256': '8438ad0cb88cf877af2a0477b55e6e9c852b97513ed1c1f55a0de43ff8b78b60', 'width': 944, 'height': 2048}, {'name': '03-apps.png', 'sha256': 'fbec45f8a28fb14984684f264129bb0f9a5ce725150fc4937b921285349a65f5', 'width': 944, 'height': 2048}, {'name': '04-games.png', 'sha256': '5f74700ff13d4b750124e0c0cf363cbba5b407a31cdadb08d439b18ab63bc4c3', 'width': 944, 'height': 2048}, {'name': '05-account.png', 'sha256': '92855133139e2712e0f4d8b5552f1c84d7417919e20af58c23790d480c5dd3d2', 'width': 944, 'height': 2048}, {'name': '06-update.png', 'sha256': 'bd20116a7dd15bb3c3c9b7830bb73cff897abfe8fb8ee7c6e1ef75faef4ff091', 'width': 944, 'height': 2048}]

KEY = bytes.fromhex('97d3cdfae45c59280ad546bcd48f43bdb20b503cadc1d7c018b4a45893b3109b')

KEY_ID = 'zag-v2-2026-b'

LIB = Path('/usr/local/lib/zag-release')

def release_identity():
    # Root-owned library only: this tool runs as root with python3 -I.
    if 'zag_release_identity' not in sys.modules:
        for path in (LIB, LIB/'zag_release_identity.py'):
            st=path.lstat(); require(st.st_uid==0 and not st.st_mode&0o022 and not stat.S_ISLNK(st.st_mode),'Unsafe release identity library')
        sys.path.insert(0,str(LIB))
    import zag_release_identity
    return zag_release_identity

FIELDS = set('schema appId channel sequence version build minimumIOSVersion ipaURL sha256 releaseNotes publishedAt expiresAt'.split())

def require(ok, message):
    if not ok: raise RuntimeError(message)

def digest(path):
    h = hashlib.sha256()
    with path.open('rb') as f:
        for b in iter(lambda:f.read(1024*1024), b''): h.update(b)
    return h.hexdigest()

def thin_entitlements(b):
    magic = b[:4]
    formats = {b'\xcf\xfa\xed\xfe':('<',32), b'\xce\xfa\xed\xfe':('<',28), b'\xfe\xed\xfa\xcf':('>',32), b'\xfe\xed\xfa\xce':('>',28)}
    require(magic in formats, 'Unsupported Mach-O executable')
    endian, off = formats[magic]
    require(len(b)>=off, 'Truncated Mach-O header')
    n, size = struct.unpack_from(endian+'II',b,16)
    end = off+size
    require(n<=65536 and end<=len(b), 'Invalid load command region')
    sig = None
    for _ in range(n):
        require(off+8<=end, 'Truncated load command')
        cmd, length = struct.unpack_from(endian+'II',b,off)
        require(length>=8 and off+length<=end, 'Invalid load command length')
        if cmd == 0x1d:
            require(length>=16 and sig is None,'Invalid signature load command')
            start, length_sig = struct.unpack_from(endian+'II',b,off+8)
            require(start+length_sig<=len(b),'Signature extends beyond executable')
            if length_sig: sig=b[start:start+length_sig]
        off+=length
    require(off==end,'Load command length mismatch')
    if sig is None: return {}, 'unsigned'
    require(len(sig)>=12,'Truncated signature')
    magic, length, count = struct.unpack_from('>III',sig)
    require(magic==0xfade0cc0 and 12+8*count<=length<=len(sig),'Unsupported signature format')
    xml=None; der=False
    for i in range(count):
        slot, start = struct.unpack_from('>II',sig,12+8*i)
        require(start+8<=length,'Invalid signature slot')
        typ, sz = struct.unpack_from('>II',sig,start)
        require(sz>=8 and start+sz<=length,'Invalid signature blob')
        if slot==5:
            require(typ==0xfade7171 and xml is None,'Invalid XML entitlement slot')
            xml=plistlib.loads(sig[start+8:start+sz]); require(isinstance(xml,dict),'Invalid entitlements plist')
        if slot==7: der=True
    require(not der or xml is not None,'DER-only entitlements require manual review; refusing incomplete declaration')
    return xml or {}, 'signed (XML entitlements)' if xml is not None else 'signed (no entitlement slot)'

def entitlements(b):
    magic=b[:4]
    if magic not in (b'\xca\xfe\xba\xbe', b'\xbe\xba\xfe\xca', b'\xca\xfe\xba\xbf', b'\xbf\xba\xfe\xca'):
        return thin_entitlements(b)
    endian='>' if magic[0]==0xca else '<'; wide=magic in (b'\xca\xfe\xba\xbf',b'\xbf\xba\xfe\xca')
    count=struct.unpack_from(endian+'I',b,4)[0]; step=32 if wide else 20
    require(0<count<=32 and 8+step*count<=len(b),'Invalid fat Mach-O')
    records=[]
    for i in range(count):
        start,size=struct.unpack_from(endian+('QQ' if wide else 'II'),b,8+step*i+8)
        require(size>0 and start+size<=len(b),'Invalid Mach-O slice')
        records.append(thin_entitlements(b[start:start+size]))
    require(all(r[0]==records[0][0] for r in records),'Architecture-specific entitlement mismatch')
    return records[0]

def inspect(ipa):
    with zipfile.ZipFile(ipa) as z:
        names=z.namelist(); require(len(names)==len(set(names)),'Duplicate IPA entries')
        roots=[n for n in names if re.fullmatch(r'Payload/[^/]+\.app/Info\.plist',n)]
        require(len(roots)==1,'Expected exactly one root application')
        root=roots[0]; prefix=root.rsplit('/',1)[0]+'/'
        plistpaths=[root]+[n for n in names if n.startswith(prefix) and n!=root and re.search(r'\.(appex|app)/Info\.plist$',n)]
        permissions=set(); privacy={}; main=None
        for path in plistpaths:
            info=plistlib.loads(z.read(path)); main=info if path==root else main
            exe=info.get('CFBundleExecutable'); require(isinstance(exe,str) and re.fullmatch(r'[^/\\]+',exe) and exe not in ('.','..'),'Invalid executable name')
            executable=path.rsplit('/',1)[0]+'/'+exe
            require(z.getinfo(executable).file_size<=256*1024*1024,'Executable too large')
            ent,status=entitlements(z.read(executable)); print(f'{path}: {status}; keys={sorted(ent)}')
            permissions.update(ent)
            for key,value in info.items():
                if re.search(r'UsageDescription(?:~[^/]+)?$',key):
                    require(isinstance(value,str) and bool(value),'Invalid privacy description: '+key)
                    require(key not in privacy or privacy[key]==value,'Conflicting privacy descriptions: '+key)
                    privacy[key]=value
        return main,sorted(permissions),privacy

def make_source(meta, perms, privacy, base, url, size, sha, marketing, date, notes):
    source_url=base+'/repo.json'
    version=str(meta['CFBundleShortVersionString']); build=str(meta['CFBundleVersion'])
    return {'name':'Zag Store','identifier':'app.zagstore.source','sourceURL':source_url,'subtitle':'Official Zag Store releases','description':'The official source for Zag Store on iPhone and iPad.','iconURL':ICON,'website':PRODUCTION,'apps':[{'name':'Zag Store','bundleIdentifier':meta['CFBundleIdentifier'],'developerName':'zagorskey','subtitle':'Your Apple IDs. Your certificates.','localizedDescription':'Discover, sign and manage apps on your iPhone or iPad. Zag Store supports Apple ID and certificate-based signing. Initial setup and pairing may be required. For installation guidance, visit zagstore.app.','iconURL':ICON,'category':'utilities','screenshots':[{'imageURL':base+'/source/'+SCREENSHOT_FOLDER+'/'+r['name'],'width':r['width'],'height':r['height']} for r in SCREENSHOT_RECORDS],'versions':[{'version':version,'buildVersion':build,'marketingVersion':marketing,'date':date,'localizedDescription':notes,'downloadURL':url,'size':size,'minOSVersion':str(meta['MinimumOSVersion']),'sha256':sha}],'appPermissions':{'entitlements':perms,'privacy':privacy}}],'news':[]}

def unique_json(raw):
    def pairs(items):
        d={}
        for k,v in items:
            require(k not in d,'Duplicate JSON field: '+k); d[k]=v
        return d
    return json.loads(raw,object_pairs_hook=pairs,parse_constant=lambda s: (_ for _ in ()).throw(ValueError(s)))

def b64(s):
    b=base64.b64decode(s,validate=True)
    require(base64.b64encode(b).decode()==s,'Noncanonical base64')
    return b

def stamp(s):
    require(isinstance(s,str) and re.fullmatch(r'\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ',s),'Invalid date')
    return dt.datetime.fromisoformat(s.replace('Z','+00:00'))

def identity(p):
    require(isinstance(p.get('version'),str) and re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+',p['version']),'Invalid version')
    require(str(p.get('build','')).isascii() and re.fullmatch(r'[1-9][0-9]*',str(p['build'])),'Invalid build')
    return tuple(map(int,p['version'].split('.'))),int(p['build'])

def verify(raw,channel,key=KEY,now=None):
    e=unique_json(raw)
    require(set(e)=={'schema','keyId','payload','signature'} and type(e['schema']) is int and e['schema']==2 and e['keyId']==KEY_ID,'Untrusted envelope')
    payload=b64(e['payload']); signature=b64(e['signature'])
    verify_signature(key, signature,b'ZAG-STORE-UPDATE-V2\n'+payload)
    p=unique_json(payload)
    require(set(p)==FIELDS and type(p['schema']) is int and p['schema']==2 and p['appId']=='app.zagstore.ios' and p['channel']==channel,'Invalid release identity')
    require(type(p['sequence']) is int and p['sequence']>0,'Invalid sequence')
    require(isinstance(p['build'],str),'Invalid build type'); identity(p)
    require(isinstance(p['minimumIOSVersion'],str) and re.fullmatch(r'[0-9]+(?:\.[0-9]+)+',p['minimumIOSVersion']),'Invalid minimum OS')
    require(isinstance(p['sha256'],str) and re.fullmatch(r'[0-9a-f]{64}',p['sha256']),'Invalid SHA-256')
    require(isinstance(p['releaseNotes'],str) and p['releaseNotes'],'Missing release notes')
    start,end=stamp(p['publishedAt']),stamp(p['expiresAt']); now=now or dt.datetime.now(dt.timezone.utc)
    require(start<end and end-start<=dt.timedelta(days=7) and start<=now+dt.timedelta(minutes=5) and now<end,'Manifest is expired or outside its valid time window')
    ids=release_identity()
    try: release=ids.from_download_url(p['version'],p['build'],p['ipaURL'])
    except ids.IdentityError as error: raise RuntimeError('Unexpected signed asset URL: '+str(error))
    require(p['ipaURL']==release.download_url('zagorskey'),'Unexpected signed asset URL')
    require(release.deliverable_on(channel),'A beta release is never published from the stable channel')
    return p,release

APPROVAL_CHECK = r'''
import hashlib, json, pathlib, re

def check_approved(version, build, sha, minimum, released=None, *, channel='beta', beta=None, site_root=pathlib.Path('/var/www/zagstore.app')):
    def require(ok, message):
        if not ok: raise RuntimeError(message)
    def unique(pairs):
        result={}
        for key,value in pairs:
            require(key not in result, 'Duplicate approval registry key: '+key)
            result[key]=value
        return result
    require(isinstance(version,str) and re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+',version), 'Invalid expected version')
    require(re.fullmatch(r'[1-9][0-9]*',str(build)), 'Invalid expected build')
    require(isinstance(sha,str) and re.fullmatch(r'[0-9a-f]{64}',sha), 'Invalid expected SHA-256')
    registry=site_root/'zag-approved-releases.json'
    require(registry.is_file() and not registry.is_symlink(), 'Missing or unsafe production approval registry')
    current=json.loads(registry.read_bytes(),object_pairs_hook=unique)['channels'][channel]
    # Entries from before classification existed are betas (Beta 9).
    classification=current.get('classification','beta')
    expected=('beta',beta) if beta is not None else ('stable',None)
    require((classification,current.get('beta'))==expected, 'Approved release classification does not match the signed release')
    require(current['version']==version and str(current['build'])==str(build) and current['sha256']==sha and current['minimum_ios']==minimum, 'Signed manifest does not match the approved production release; refusing publication')
    if released is not None:
        require(current['released']==released, 'Approved release date differs from GitHub release')
    allowed=[site_root/'zag-approved-ipas'/(prefix+'-'+sha+'.ipa') for prefix in ('stable','beta')]
    ipa=pathlib.Path(current['ipa_path'])
    require(ipa in allowed and ipa.is_file() and ipa.resolve()==ipa, 'Approved IPA path missing or unexpected')
    with ipa.open('rb') as f:
        h=hashlib.sha256()
        for chunk in iter(lambda:f.read(1024*1024),b''): h.update(chunk)
    require(h.hexdigest()==sha, 'Approved production IPA checksum mismatch')
    print('PASS: approved production',classification,'release and IPA checksum match:',version,'build',build,flush=True)
'''

# Reuse the same approval and IPA checks as R4.
exec(APPROVAL_CHECK)
SITE=Path('/var/www/zagstore.app')
BACKUPS=Path('/var/backups/zagstore')

def fetch(url):
    return unique_json(subprocess.check_output(['/usr/bin/curl','--fail','--silent','--show-error','--proto','=https','--max-time','30','--max-filesize','1048576','--header','Accept: application/vnd.github+json','--header','User-Agent: ZagStore-OfficialSource/1.0',url]))

def trusted_file(path):
    st=path.lstat()
    require(stat.S_ISREG(st.st_mode) and st.st_uid==0 and not st.st_mode&0o022 and path.resolve()==path, 'Unsafe managed file: '+str(path))

def key_version(v):
    return identity({'version':v['version'],'build':v['buildVersion']})

def published(v):
    ids=release_identity()
    try: return ids.from_download_url(v['version'],v['buildVersion'],v['downloadURL'])
    except ids.IdentityError: raise RuntimeError('Unsafe existing version')

def validate_existing(feed):
    require(feed['identifier']=='app.zagstore.source' and feed['sourceURL']==PRODUCTION+'/repo.json' and len(feed['apps'])==1,'Unrelated source')
    app=feed['apps'][0]
    require(app['bundleIdentifier']=='app.zagstore.ios' and app['developerName']=='zagorskey' and 1<=len(app['versions'])<=5,'Unexpected source app')
    require(app['screenshots']==[{'imageURL':PRODUCTION+'/source/'+SCREENSHOT_FOLDER+'/'+r['name'],'width':r['width'],'height':r['height']} for r in SCREENSHOT_RECORDS],'Unexpected screenshot order or URLs')
    seen=set(); prev=None
    for v in app['versions']:
        k=key_version(v); release=published(v)
        require(k not in seen and (prev is None or k<prev),'Invalid existing release order')
        require(v['downloadURL']==release.download_url('zagstore') and v.get('marketingVersion',release.marketing_version)==release.marketing_version and re.fullmatch('[0-9a-f]{64}',v['sha256']) and type(v['size']) is int and 0<v['size']<=512*1024*1024,'Unsafe existing version')
        seen.add(k); prev=k
    return app

def release_news(feed):
    # Deterministic IDs and original publication dates prevent repeated announcements.
    app=validate_existing(feed)
    out=[]
    for v in app['versions']:
        stamp(v['date'])
        release=published(v)
        out.append({'title':release.label,
                    'identifier':f'zagstore-release-{release.version}' if release.is_stable else f'zagstore-release-{release.version}-beta-{release.beta}',
                    'caption':('A new Zag Store release is available.' if release.is_stable else 'A new Zag Store beta is available.')+' Read the release notes for what has changed.',
                    'date':v['date'], 'tintColor':'#4777F8', 'notify':False,
                    'url':f'https://github.com/{REPO}/releases/tag/{release.tag}',
                    'appID':'app.zagstore.ios'})
    return out

def next_feed(old,new,channel='beta'):
    oldapp=validate_existing(old); app=validate_existing(new); v=app['versions'][0]; prev=oldapp['versions'][0]
    require(key_version(v)>=key_version(prev),'Source downgrade rejected')
    if key_version(v)==key_version(prev):
        require(v['sha256']==prev['sha256'],'Same-build binary replacement rejected')
    # Permissions apply to all versions in a source. Do not retain a version if
    # its permissions or privacy text would be described inaccurately.
    if app['appPermissions']==oldapp['appPermissions']:
        app['versions'] += [x for x in oldapp['versions'] if key_version(x)<key_version(v) and published(x).deliverable_on(channel)][:4]
    validate_existing(new)
    new['news']=release_news(new)
    return new

def atomic(path,data):
    fd,tmp=tempfile.mkstemp(prefix='.zag-source-sync-',dir=path.parent)
    try:
        with os.fdopen(fd,'wb') as f:
            f.write(data); f.flush(); os.fchmod(f.fileno(),0o644); os.fsync(f.fileno())
        os.replace(tmp,path)
        fd=os.open(path.parent,os.O_DIRECTORY)
        try: os.fsync(fd)
        finally: os.close(fd)
    finally:
        if os.path.exists(tmp): os.unlink(tmp)

def sync(check=False):
    registry=SITE/'zag-approved-releases.json'; dest=SITE/'public/repo.json'; landing=SITE/'public/source/index.html'
    with open('/var/lock/zag-source-publication.lock','a') as lock, open('/run/lock/zag-production-byoc-migration.lock','a') as migration:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB); fcntl.flock(migration,fcntl.LOCK_EX|fcntl.LOCK_NB)
        for path in (registry,dest,landing): trusted_file(path)
        require(b'<!-- zag-source-managed-v1 -->' in landing.read_bytes(),'Unmanaged landing page')
        reg=registry.read_bytes(); original=dest.read_bytes(); channels=unique_json(reg)['channels']; channel='stable' if 'stable' in channels else 'beta'; current=channels[channel]; old=unique_json(original); oldapp=validate_existing(old); prev=oldapp['versions'][0]
        require(identity(current)>=key_version(prev),'Production approval is older than published source; retaining existing feed')
        if identity(current)==key_version(prev):
            require(current['sha256']==prev['sha256'],'Same-build production hash differs')
            if not check and old.get('news')==release_news(old):
                print('PASS: source already matches the approved',channel,'release and release news; no change'); return
        p,release_id=verify(json.dumps(fetch(f'https://raw.githubusercontent.com/zagstore/zag-store-releases/main/releases/v2/{channel}.json')).encode(),channel)
        tag,name=release_id.tag,release_id.asset
        require(identity(p)==identity(current) and p['sha256']==current['sha256'],'Signed release not yet approved in production; source unchanged')
        release=fetch(f'https://api.github.com/repos/{REPO}/releases/tags/{tag}')
        require(release['draft'] is False and release['prerelease'] is release_id.prerelease and release['tag_name']==tag,'GitHub release does not match the release classification')
        date=release['published_at']; stamp(date)
        check_approved(p['version'],p['build'],p['sha256'],p['minimumIOSVersion'],date,channel=channel,beta=release_id.beta)
        ipa=Path(current['ipa_path']); trusted_file(ipa)
        assets=[a for a in release['assets'] if a['name']==name]; require(len(assets)==1,'Expected one IPA asset'); a=assets[0]
        url=f'https://github.com/{REPO}/releases/download/{tag}/{name}'
        require(a['state']=='uploaded' and a['browser_download_url']==url and a['digest']=='sha256:'+p['sha256'] and a['size']==ipa.stat().st_size and 0<a['size']<=512*1024*1024,'Release asset mismatch')
        with zipfile.ZipFile(ipa) as z:
            require(not any(n.endswith(('/embedded.mobileprovision','/ZagInstallAttribution.json')) for n in z.namelist()),'Personalised IPA rejected')
        meta,perms,privacy=inspect(ipa)
        require(meta['CFBundleIdentifier']==p['appId'] and meta['CFBundleShortVersionString']==p['version'] and str(meta['CFBundleVersion'])==p['build'] and meta['MinimumOSVersion']==p['minimumIOSVersion'] and meta.get('ZagReleaseChannel')==release_id.classification,'IPA metadata mismatch')
        for r in SCREENSHOT_RECORDS:
            path=landing.parent/SCREENSHOT_FOLDER/r['name']; trusted_file(path); require(digest(path)==r['sha256'],'Screenshot digest mismatch')
        new=next_feed(old,make_source(meta,perms,privacy,PRODUCTION,url,a['size'],p['sha256'],release_id.marketing_version,date,p['releaseNotes']),channel)
        data=(json.dumps(new,ensure_ascii=False,indent=2)+'\n').encode()
        require(registry.read_bytes()==reg and dest.read_bytes()==original,'Release or source changed during verification; retry later')
        print('PASS: signed release, approved IPA, metadata, screenshots and compatible version history verified')
        if check: print('PASS: check only; no publication'); return
        if data==original: print('PASS: unchanged'); return
        backup=Path(tempfile.mkdtemp(prefix='official-source-sync-',dir=BACKUPS)); os.chmod(backup,0o700); (backup/'repo.json').write_bytes(original)
        try:
            atomic(dest,data); require(dest.read_bytes()==data,'Local publication verification failed')
        except BaseException:
            atomic(dest,original); raise
        print('PASS: source updated to',tag,'backup:',backup)

def main():
    p=argparse.ArgumentParser(); p.add_argument('--check',action='store_true'); a=p.parse_args(); sync(a.check)
if __name__=='__main__': main()
