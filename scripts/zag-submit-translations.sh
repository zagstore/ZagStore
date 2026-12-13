#!/bin/bash
# Sign on the Mac; upload only the signed public translation files. Run in Terminal.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PY=""
for candidate in \
    "$HOME/ZagStore-Keys/.signing-venv/bin/python" \
    "$HOME/Documents/Feather-Petar/.venv-release-signing/bin/python3" \
    "$HOME/Documents/ZagStore-claude/.venv-release-signing/bin/python3"
do
    if [[ -x "$candidate" ]] && "$candidate" -c 'import cryptography' 2>/dev/null
    then
        PY="$candidate"
        break
    fi
done
KEY="$HOME/ZagStore-Keys/zag-v2-2026-b/zag-v2-2026-b.private.pem"
HOST=zagstore
REMOTE="$(ssh -o BatchMode=yes "$HOST" 'test "$(hostname -s)" = zagstore-prod-01 && test "$(id -un)" = zagorskey && mktemp -d "$HOME/zag-translations.XXXXXXXX"')"
[[ "$REMOTE" =~ ^/home/zagorskey/zag-translations\.[A-Za-z0-9]+$ ]] || { echo 'Unexpected staging directory'; exit 1; }
scp -q "$ROOT/scripts/zag-serve-translation-packs.py" "$HOST:$REMOTE/serve.py"
if [[ "${1:-}" == --setup ]]; then
    ssh -tt "$HOST" "sudo /usr/bin/python3 -I -B '$REMOTE/serve.py' setup"
    echo 'SUCCESS: Translation delivery configured. No IPA or WordPress change.'
    exit 0
fi
FILE="${1:?Usage: zag-submit-translations.sh --setup | /path/to/bg.json | /path/to/folder}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/edits"
if [[ -f "$FILE" ]]; then
    cp "$FILE" "$WORK/edits/$(basename "$FILE")"
else
    [[ -d "$FILE" ]] || { echo 'Expected a language JSON file or folder'; exit 1; }
    cp "$FILE"/*.json "$WORK/edits/"
fi
[[ -x "$PY" && -f "$KEY" ]] || { echo 'Existing local release signing environment not found'; exit 1; }
"$PY" "$ROOT/scripts/zag-publish-translation-packs.py" --translations "$WORK/edits" --private-key "$KEY" --output "$WORK/release"
scp -q -r "$WORK/release" "$HOST:$REMOTE/release"
ssh -tt "$HOST" "sudo /usr/bin/python3 -I -B '$REMOTE/serve.py' publish '$REMOTE/release'"
echo '=== VERIFY PUBLIC HTTPS DELIVERY ==='
"$PY" - "$WORK/release" <<'PY'
from pathlib import Path
import sys,urllib.request,hashlib,json,base64
root=Path(sys.argv[1]);base='https://zagstore.app/translations/v1/'
class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*a,**kw):return None
opener=urllib.request.build_opener(NoRedirect())
for manifest in sorted(root.glob('*/*/manifest.json')):
    metadata=json.loads(base64.b64decode(json.loads(manifest.read_bytes())['payload']))
    pack=manifest.parent/(metadata['sha256']+'.json')
    for p in (manifest,pack):
        url=base+p.relative_to(root).as_posix()
        req=urllib.request.Request(url,headers={'Cache-Control':'no-cache','Accept':'application/json','User-Agent':'ZagStore-TranslationPublisher/1.0'})
        with opener.open(req,timeout=30) as r:
            actual=r.read(4*1024*1024+1)
            assert r.status==200 and r.url==url and actual==p.read_bytes(),url
            assert r.headers.get('ETag') or r.headers.get('Last-Modified'),'Missing HTTP validators'
            assert 'no-cache' in r.headers.get('Cache-Control','') or 'no-store' in r.headers.get('Cache-Control',''),'Cache configuration needs review'
        print('PASS:',url)
print('SUCCESS: Public HTTPS files exactly match the signed release')
PY
