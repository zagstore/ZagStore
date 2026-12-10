#!/usr/bin/env python3
"""Generate independent draft catalogues with local Argos models; never read personal files.
Explicitly admit only reviewed drafts with --admit. English-filled packs never enter manifest.
"""
import argparse, importlib.util, json, os, pathlib, re, subprocess, tempfile
HERE=pathlib.Path(__file__).resolve().parent
spec=importlib.util.spec_from_file_location('completion',HERE/'complete-language-catalogs.py'); c=importlib.util.module_from_spec(spec); spec.loader.exec_module(c)
v=c.v
p=argparse.ArgumentParser(description=__doc__); p.add_argument('--languages',nargs='+',default=['all']); p.add_argument('--draft-dir',type=pathlib.Path,required=True); p.add_argument('--admit',action='store_true',help='Admit existing reviewed drafts instead of generating'); p.add_argument('--reviewed-identical',type=pathlib.Path,help='JSON mapping locale to individually reviewed identical English strings'); a=p.parse_args()
rows=json.loads((HERE/'launch-language-targets.json').read_text()); selected=[r for r in rows if a.languages==['all'] or r['locale'] in a.languages]
if not selected or (a.languages!=['all'] and set(a.languages)!={r['locale'] for r in selected}): p.error('Unknown language target')
source=v.read_catalog('en'); us=v.read_catalog('en-US'); a.draft_dir.mkdir(parents=True,exist_ok=True)
reviewed=json.loads(a.reviewed_identical.read_text()) if a.reviewed_identical else {}
if not isinstance(reviewed,dict) or any(not isinstance(x,list) or any(not isinstance(k,str) or k not in source for k in x) for x in reviewed.values()): raise ValueError('Invalid individually reviewed identical strings')
keys=list(source); manifest_path=v.ROOT/'manifest.json'; report={}
def audit(data):
    if set(data)!=set(source): raise ValueError('Catalogue keys differ')
    for k,x in data.items():
        if not v.safe_text(x,2048) or '%' in x or c.placeholder_counts(k)!=c.placeholder_counts(x): raise ValueError('Invalid translation: '+k)
    return [k for k,x in data.items() if c.english_default(k,x,source,us) and not c.invariant(k)]
def atomic(path,data): c.atomic_text(path,data)
if not a.admit:
    from argostranslate import package
    package.update_package_index(); available=package.get_available_packages()
    for row in selected:
        code=row['locale']; modelcode=row['model']; path=a.draft_dir/(code+'.json')
        try:
            data=json.loads(path.read_text()) if path.exists() else dict(source)
            if set(data)!=set(source): raise ValueError('Existing draft keys differ; preserve and review manually')
            pending=audit(data)
            if pending:
                installed=[m for m in package.get_installed_packages() if m.from_code=='en' and m.to_code==modelcode]
                if not installed:
                    matches=[m for m in available if m.from_code=='en' and m.to_code==modelcode]
                    if not matches: raise ValueError('No direct model')
                    package.install_from_path(matches[-1].download()); installed=[m for m in package.get_installed_packages() if m.from_code=='en' and m.to_code==modelcode]
                model=c.DirectModel(installed[-1]); sample=model.translate('Please connect your device and try again.')
                if not sample or sample.lower().strip()== 'please connect your device and try again.': raise ValueError('Model smoke test failed')
                print(code, 'model:',sample,flush=True)
                for i,k in enumerate(pending,1):
                    try:
                        x=c.candidate(source[k],model.translate)
                    except ValueError as exc:
                        if str(exc) != 'Empty or truncated model output':
                            raise
                        print(code, 'Needs manual translation:', repr(k), flush=True)
                        x=None
                    if x is not None and c.placeholder_counts(k)==c.placeholder_counts(x) and not c.english_default(k,x,source,us): data[k]=x
                    if i%50==0:
                        atomic(path,json.dumps(data,ensure_ascii=False,indent=2)+'\n'); print(code,f'{i}/{len(pending)}',flush=True)
                del model
            atomic(path,json.dumps(data,ensure_ascii=False,indent=2)+'\n'); remaining=audit(data); report[code]={'remaining':remaining,'total':len(keys)}
            print(code,len(remaining),'English defaults remain; draft only',flush=True)
        except Exception as e: report[code]={'error':str(e)}; print(code,'FAILED:',e,flush=True)
        atomic(a.draft_dir/'report.json',json.dumps(report,ensure_ascii=False,indent=2)+'\n')
    print('Draft generation finished. Review every pack and report.json before admission.')
else:
    manifest=json.loads(manifest_path.read_text()); existing={r['id'] for r in manifest['languages']}; prepared=[]
    for row in selected:
        code=row['locale']; data=json.loads((a.draft_dir/(code+'.json')).read_text()); remaining=audit(data)
        approved=set(reviewed.get(code,[]))
        if not approved <= set(remaining): raise ValueError(f'{code}: reviewed-identical list includes a string that is not an unresolved default')
        unresolved=set(remaining)-approved
        if unresolved: raise SystemExit(f'{code}: {len(unresolved)} unresolved English defaults; edit draft before admission')
        # Do not allow an English-filled catalogue even if all entries were approved by mistake.
        if sum(not c.english_default(k,x,source,us) for k,x in data.items()) < len(keys)*0.70: raise ValueError(f'{code}: insufficient non-English coverage')
        if code in existing: raise SystemExit(f'{code}: already admitted; no overwrites allowed')
        content='/* Zag Loader bundled language pack, schema 1. */\n'+''.join(json.dumps(k,ensure_ascii=False)+' = '+json.dumps(x,ensure_ascii=False)+';\n' for k,x in data.items())
        if len(content.encode())>512*1024: raise ValueError('Catalogue too large')
        dest=v.ROOT/(code+'.lproj')/'Localizable.strings'
        if dest.exists(): raise ValueError('Existing unregistered catalogue; refusing overwrite')
        prepared.append((code,dest,content))
    previous=manifest_path.read_text(); created=[]
    try:
        for code,dest,content in prepared:
            dest.parent.mkdir(exist_ok=True); atomic(dest,content); created.append(dest); manifest['languages'].append({'id':code,'contributors':[]})
        atomic(manifest_path,json.dumps(manifest,ensure_ascii=False,indent=2)+'\n')
        subprocess.run(['python3',str(HERE/'validate-language-catalogs.py')],check=True)
    except BaseException:
        atomic(manifest_path,previous)
        for dest in created: dest.unlink(missing_ok=True)
        raise
    print('PASS: admitted',len(prepared),'reviewed language packs; total',len(manifest['languages']))
