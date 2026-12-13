#!/usr/bin/env python3
"""Source-wide localisation candidate audit (conservative, not a completeness proof)."""
import argparse, collections, json, re
from pathlib import Path

IDENT=re.compile(r'[A-Za-z_][A-Za-z_0-9]*|\?\?|\?\.|==|!=|<=|>=|&&|\|\|')
RAW_STRING=re.compile(r'#+"')
RAW_REGEX=re.compile(r'(#+)/')

def tokens(s):
    """Conservative lexical scan; strings (including interpolation) and comments are opaque."""
    n=len(s)
    def comment(i):
        if s.startswith('//',i):
            p=s.find('\n',i);return n if p<0 else p
        depth=1;i+=2
        while i<n and depth:
            if s.startswith('/*',i):depth+=1;i+=2
            elif s.startswith('*/',i):depth-=1;i+=2
            else:i+=1
        return i
    def string(i):
        a=i
        while i<n and s[i]=='#':i+=1
        hashes=s[a:i]; q='"""' if s.startswith('"""',i) else '"';i+=len(q)
        while i<n:
            if s.startswith(q+hashes,i):return i+len(q)+len(hashes)
            esc='\\'+hashes
            if s.startswith(esc+'(',i):
                i+=len(esc)+1;depth=1
                while i<n and depth:
                    if s.startswith(('//','/*'),i):i=comment(i);continue
                    if s[i]=='"' or RAW_STRING.match(s,i):i=string(i);continue
                    if s[i]=='(':depth+=1
                    elif s[i]==')':depth-=1
                    i+=1
                continue
            if s.startswith(esc,i):i+=len(esc)+1
            else:i+=1
        return n
    out=[];i=0
    while i<n:
        if s[i].isspace():i+=1;continue
        if s.startswith(('//','/*'),i):i=comment(i);continue
        if s[i]=='"' or (s[i]=='#' and RAW_STRING.match(s,i)):
            j=string(i);out.append((s[i:j],i,j,'string'));i=j;continue
        if s[i]=='#' and RAW_REGEX.match(s,i):
            # Extended regex literal. Do not inspect its contents.
            m=RAW_REGEX.match(s,i); close='/'+m[1];p=s.find(close,i+len(m[0]));j=n if p<0 else p+len(close);out.append((s[i:j],i,j,'opaque'));i=j;continue
        m=IDENT.match(s,i)
        j=i+len(m[0]) if m else i+1
        out.append((s[i:j],i,j,'code'));i=j
    return out


UI=set("Text Label Button TextField SecureField Toggle Picker Section NavigationLink DisclosureGroup LabeledContent ProgressView Link ContentUnavailableView NBButton NBList NBSection NBNavigationView ZagDeferredNavigationLink navigationTitle accessibilityLabel accessibilityHint alert confirmationDialog help UIAction UIAlertAction UIAlertController ZagActionPill ZagSectionHeading ZagInstallPill".split())

def candidates(root):
    rows=[]
    for directory in ("Feather","NimbleKit/Sources","AltSourceKit/Sources","ZagTunnel"):
        for path in sorted((root/directory).rglob("*.swift")):
            source=path.read_text(); t=tokens(source); v=[x[0] for x in t]
            def append(i,kind,expression):
                rows.append(dict(file=str(path.relative_to(root)),line=source.count("\n",0,t[i][1])+1,kind=kind,expression=expression[:700]))
            for i in range(len(t)-3):
                name=v[i]
                if name in UI and v[i+1]=="(":
                    j=i+2
                    if v[j:j+2] in (["verbatim",":"],["title",":"],["message",":"]):j+=2
                    if t[j][3]=="string" and re.search(r"[A-Za-z]{2}",v[j]):append(j,"literal UI argument",v[j])
                if v[i:i+4]==["String","(","localized",":"] and t[i+4][3]=="string":append(i,"native String(localized:)",v[i+4])
                if v[i:i+3]==[".","localized","("] and (i==0 or v[i-1]!="ZagAppLanguage"):
                    append(i,"legacy localisation",v[i+3])
                if name=="NSLocalizedString" and v[i+1]=="(":append(i,"native NSLocalizedString",v[i+2])
                if name=="return" and t[i+1][3]=="string" and re.search(r"[A-Za-z]{2,}\s+[A-Za-z]{2,}",v[i+1]):append(i,"model-return candidate",v[i+1])
    return rows

def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument("--report",type=Path,required=True);p.add_argument("--baseline",type=Path);a=p.parse_args();root=Path.cwd();assert (root/"Feather").is_dir()
    rows=candidates(root);a.report.write_text(json.dumps({"candidates":rows},ensure_ascii=False,indent=2)+"\n")
    print("Candidate expressions by category:",dict(collections.Counter(r["kind"] for r in rows)))
    print("Candidates require human classification; technical identifiers and external content are not translation keys.")
    if a.baseline:
        old=json.loads(a.baseline.read_text())["candidates"]
        def counts(items):return collections.Counter((r["file"],r["kind"],r["expression"]) for r in items)
        added=counts(rows)-counts(old)
        if added:raise SystemExit(f"Review {sum(added.values())} newly introduced localisation candidates")
if __name__=="__main__":main()
