#!/usr/bin/env python3
"""Stage exactly the tested explicit main-profile shape. No provisioning requests."""
import datetime
import hashlib
import plistlib
import re
import sys
from pathlib import Path

def require(condition, reason):
    if not condition:
        raise SystemExit("STOP: " + reason)

def allowed(value, grants):
    return any(isinstance(g, str) and (g == value or
        (g.endswith("*") and g.count("*") == 1 and value.startswith(g[:-1]))) for g in grants)

MEMORY_KEYS=("com.apple.developer.kernel.increased-memory-limit","com.apple.developer.kernel.extended-virtual-addressing")

def policy(profile, fingerprint):
    ent = profile["Entitlements"]
    team = ent.get("com.apple.developer.team-identifier")
    appid = ent["application-identifier"]
    require(isinstance(team,str) and re.fullmatch(r"[A-Z0-9]{10}",team) and team in profile["TeamIdentifier"],"invalid team")
    require(isinstance(appid,str) and appid.startswith(team+".") and re.fullmatch(r"[A-Za-z0-9.-]+",appid), "explicit App ID required (wildcard profile path not yet validated)")
    bundle = appid[len(team)+1:]
    require(bool(bundle) and not bundle.endswith(".") and ".." not in bundle, "invalid bundle")
    expiry = profile["ExpirationDate"]
    require(expiry > datetime.datetime.now(expiry.tzinfo), "expired profile")
    require(fingerprint.upper() in {hashlib.sha1(c).hexdigest().upper() for c in profile["DeveloperCertificates"]}, "existing signing certificate not authorized")
    gs = ent.get("com.apple.security.application-groups",[])
    require(isinstance(gs,list) and len(gs)==1 and isinstance(gs[0],str) and re.fullmatch(r"group\.[A-Za-z0-9.-]+",gs[0]),"one concrete authorized App Group required")
    vault=appid+".ZagCredentialVault"; runner=appid+".ZagRuntimeProbe"
    grants=ent.get("keychain-access-groups",[])
    require(isinstance(grants,list) and all(allowed(g,grants) for g in [vault,runner]),"profile does not authorize distinct private access groups")
    base={"application-identifier":appid,"com.apple.developer.team-identifier":team,
          "com.apple.security.application-groups":gs}
    if "get-task-allow" in ent:
        require(type(ent["get-task-allow"]) is bool,"invalid development entitlement")
        base["get-task-allow"]=ent["get-task-allow"]
    # Build 84: Apple's memory capabilities, only where the profile grants them
    # as boolean true. Never added from anywhere else.
    for key in MEMORY_KEYS:
        if ent.get(key) is True:
            base[key]=True
    return bundle, dict(base, **{"keychain-access-groups":[vault]}), dict(base, **{"keychain-access-groups":[runner]})

def stage(profile, fingerprint, app, work, build):
    bundle,host,runner=policy(profile,fingerprint)
    ext=app/"PlugIns/LiveProcess.appex"
    require(ext.is_dir() and not ext.is_symlink(),"embedded LiveProcess missing")
    require(list((app/"PlugIns").glob("*.appex"))==[ext],"unvalidated additional extension")
    h=plistlib.loads((app/"Info.plist").read_bytes())
    e=plistlib.loads((ext/"Info.plist").read_bytes())
    old=h["CFBundleIdentifier"]
    require(h.get("CFBundleExecutable")=="Feather" and h.get("ZagAutomaticSigningSetup") is True and h.get("ZagRuntimeAppGroup"),"not an integrated production Store")
    require(e.get("CFBundleIdentifier")==old+".LiveProcess" and e.get("CFBundleExecutable")=="LiveProcess","malformed runtime")
    require(str(h["CFBundleVersion"])==build and str(e["CFBundleVersion"])==build,"wrong compiled build")
    h["CFBundleIdentifier"]=bundle
    h["ZagRuntimeAppGroup"]=host["com.apple.security.application-groups"][0]
    h["ZagMainProfileReuse"]=True
    for t in h.get("CFBundleURLTypes",[]):
        t["CFBundleURLSchemes"]=["zagstore-"+bundle if value.startswith("zagstore-") else value for value in t.get("CFBundleURLSchemes",[])]
    if "BGTaskSchedulerPermittedIdentifiers" in h:
        h["BGTaskSchedulerPermittedIdentifiers"]=[bundle+v[len(old):] if v.startswith(old+".") else v for v in h["BGTaskSchedulerPermittedIdentifiers"]]
    e["CFBundleIdentifier"]=bundle+".LiveProcess"
    for target,info,ent,name in [(app,h,host,"host"),(ext,e,runner,"extension")]:
        (target/"Info.plist").write_bytes(plistlib.dumps(info))
        (work/(name+".entitlements")).write_bytes(plistlib.dumps(ent))
    print("PASS: profile-derived identities and separate explicit Keychain groups")
    print("Store:",bundle,"Extension:",bundle+".LiveProcess")

if __name__=="__main__":
    profile,fingerprint,app,work,build=sys.argv[1:]
    stage(plistlib.loads(Path(profile).read_bytes()),fingerprint,Path(app),Path(work),build)
