#!/usr/bin/env python3
"""The Containers runtime wording reaches over-the-air languages.

Checks out the dynamic-language code (default: origin/feature/dynamic-language-
registry) in a temporary worktree and overlays this checkout's translation
defaults and ZagRuntimeText.swift. A downloaded language (pt-BR) then gets a
signed pack carrying every runtime string, translated, and the branch's own
acceptance suite runs with two added checks: every runtime string comes back
translated in the runtime's format, and UK English is unchanged. Local only:
no network, no signing key, nothing committed in the other branch.

Usage: test_runtime_text_dynamic_languages.py [registry-ref]
"""
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def runtime_english():
    src = (ROOT / "ZagContainers/LiveContainer/LiveContainer/LCSharedUtils.m").read_text()
    start = src.index("table = @{")
    return sorted(set(re.findall(r'@"[^"]*": @"((?:[^"\\]|\\.)*)"', src[start:src.index("};", start)])))


def catalogue_key(english):
    n = iter(range(10))
    return re.sub(r"%@", lambda m: "{%d}" % next(n), english)


def main(ref):
    english = runtime_english()
    q = lambda s: json.dumps(s, ensure_ascii=False)
    with tempfile.TemporaryDirectory() as tmp:
        wt = Path(tmp) / "registry"
        subprocess.run(["git", "-C", str(ROOT), "worktree", "add", "--detach", str(wt), ref], check=True, capture_output=True)
        try:
            for f in (ROOT / "Feather/Resources/TranslationDefaults").glob("*.json"):
                (wt / "Feather/Resources/TranslationDefaults" / f.name).write_bytes(f.read_bytes())
            (wt / "Feather/Utilities/ZagRuntimeText.swift").write_bytes((ROOT / "Feather/Utilities/ZagContainers/ZagRuntimeText.swift").read_bytes())
            tests = wt / "scripts/ZagDynamicLanguageTests.swift"
            s = tests.read_text()
            anchor = 'let ptWording = ["Language": "Idioma", "Cancel": "Cancelar",'
            words = ", ".join(f"{q(catalogue_key(e))}: {q('PT ' + catalogue_key(e))}" for e in english if e != "Cancel")
            assert s.count(anchor) == 1, "registry test layout changed"
            s = s.replace(anchor, anchor + " " + words + ",")
            after = '        check(ZagAppLanguage.localized("Today", language: selected) == "Today", "Missing wording falls back to UK English")\n'
            assert s.count(after) == 1, "registry test layout changed"
            expected = ", ".join(f"{q(e)}: {q('Cancelar' if e == 'Cancel' else ('PT ' + catalogue_key(e)).replace('{0}', '%1$@'))}" for e in english)
            s = s.replace(after, after + f"""        let runtimeExpected: [String: String] = [{expected}]
        let runtimeWrong = runtimeExpected.filter {{ ZagRuntimeText.translate($0.key, lookup: {{ ZagAppLanguage.localized($0, language: selected) }}) != $0.value }}
        check(runtimeWrong.isEmpty, "Containers runtime wording delivered by the pack for a downloaded language (\\(runtimeExpected.count) strings) \\(runtimeWrong.keys.sorted())")
        check(ZagRuntimeText.translate("Open in %@", lookup: {{ ZagAppLanguage.localized($0, language: .englishUK) }}) == "Open in %@", "UK English runtime format unchanged")
""")
            tests.write_text(s)
            sh = wt / "scripts/test-zag-dynamic-languages.sh"
            sh.write_text(sh.read_text().replace('"$U/ZagTranslationManifest.swift"', '"$U/ZagTranslationManifest.swift" "$U/ZagRuntimeText.swift"', 1))
            r = subprocess.run(["bash", str(sh)], capture_output=True, text=True)
            out = r.stdout + r.stderr
            failed = [l for l in out.splitlines() if not l.startswith("PASS")]
            runtime = [l for l in out.splitlines() if "Containers runtime wording" in l or "UK English runtime format" in l]
            print("\n".join(runtime))
            if r.returncode or failed or len(runtime) != 2 or not all(l.startswith("PASS") for l in runtime):
                print("\n".join(failed[-20:]), file=sys.stderr)
                return 1
            print(f"PASS: {out.count(chr(10) + 'PASS') + out.startswith('PASS')} dynamic-language checks with this checkout's {len(english)} runtime strings ({ref})")
            return 0
        finally:
            subprocess.run(["git", "-C", str(ROOT), "worktree", "remove", "--force", str(wt)], capture_output=True)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1] if len(sys.argv) > 1 else "origin/feature/dynamic-language-registry"))
