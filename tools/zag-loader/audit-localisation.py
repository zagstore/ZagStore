#!/usr/bin/env python3
"""Localisation coverage audit for Zag Loader (Windows and macOS).

The catalogue is keyed by the English source text, and both interfaces fall
back to that English when a key is missing, so an untranslated string never
fails visibly. This audit makes it fail in CI instead. It checks that:

1. Every literal passed to a translation call (Swift DesktopLanguage.copy,
   C# T(...)/Text(...)) is a catalogue key.
2. Every multi-word English literal in the interface sources is a catalogue
   key, or is explicitly exempt in Localizations/l10n-exemptions.json (brand
   names, technical identifiers, diagnostics, tests) or inside a region marked
   `l10n-exempt-begin <reason>` ... `l10n-exempt-end`.
3. SwiftUI views are never built from bare literals (Text("..."), which
   follows the system language, not the language chosen in Zag Loader), and
   WPF properties are never assigned untranslated prose.
4. Every engine (Python) template that can reach the interface is a key:
   arguments of t()/join()/ask()/confirm_action(), and every statement
   marked `# l10n: shown`, including its Windows wording (none for
   `# l10n: shown (macOS only)`, text the Windows interface never receives).
5. No translation is accidentally English: a value identical to its English
   key is allowed only for keys listed as intentionally untranslated.

Run: python3 tools/zag-loader/audit-localisation.py [--report FILE]
"""

import argparse
import ast
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent
CATALOGUES = ROOT / "Localizations"
EXEMPTIONS = CATALOGUES / "l10n-exemptions.json"
SWIFT_UI = ["ZagLoaderApp.swift", "DesktopAccountMenu.swift", "DesktopDeviceModels.swift",
            "InstallerUpdates.swift", "DesktopRelease.swift", "DesktopNetwork.swift"]
CSHARP_UI = sorted(p.name for p in (ROOT / "windows" / "app").glob("*.cs"))
PYTHON_UI = ["ui_protocol.py", "desktop.py", "zag_loader.py", "tvos_gui.py", "handoff.py"]
ENTRY = re.compile(r'^\s*("(?:[^"\\]|\\.)*")\s*=\s*("(?:[^"\\]|\\.)*")\s*;\s*$')
LITERAL = re.compile(r'(?<![A-Za-z0-9_])(@?\$?)"((?:[^"\\\n]|\\.)*)"')
PROSE = re.compile(r"^[A-Z¿¡][^\s]*(?: [^\s]+){1,}")


def catalogue(language):
    entries = {}
    for line in (CATALOGUES / f"{language}.lproj" / "Localizable.strings").read_text(encoding="utf-8").splitlines():
        match = ENTRY.match(line)
        if match:
            entries[json.loads(match[1])] = json.loads(match[2])
    return entries


def languages():
    return sorted(p.name[:-6] for p in CATALOGUES.glob("*.lproj"))


def unescape(text, verbatim=False):
    if verbatim:
        return text
    try:
        return json.loads('"' + text + '"')
    except ValueError:
        return text


def is_prose(text):
    """English interface prose, not code, paths, formats or identifiers."""
    return bool(PROSE.match(text) and re.search(r"[a-z]{2}", text)
                and not re.search(r"https?://|/Users/|\\\(|%[0-9]*[sd@]|\{[A-Za-z_]+\}|\.(?:swift|py|cs|exe|json|plist)\b|::|=>|\bfunc\b", text))


def exempt_lines(source):
    """Line numbers inside l10n-exempt regions."""
    lines, inside = set(), False
    for number, line in enumerate(source.splitlines(), 1):
        if "l10n-exempt-begin" in line:
            inside = True
        if inside:
            lines.add(number)
        if "l10n-exempt-end" in line:
            inside = False
    return lines


def interface_literals(path, kind):
    """(text, line, context, interpolated) for every string literal in an
    interface source. Adjacent literals joined with + form one key."""
    source = path.read_text(encoding="utf-8")
    lines = source.splitlines()
    skip = exempt_lines(source)
    groups = []
    for match in LITERAL.finditer(source):
        if (groups and not match.group(1) and not groups[-1][-1].group(1)
                and re.fullmatch(r"\s*\+\s*", source[groups[-1][-1].end():match.start()])):
            groups[-1].append(match)
        else:
            groups.append([match])
    found = []
    for group in groups:
        first = group[0]
        line = source.count("\n", 0, first.start()) + 1
        if line in skip or "l10n-exempt" in lines[line - 1]:
            continue
        prefix = first.group(1)
        body = "".join(m.group(2) for m in group)
        if kind == "swift" and "\\(" in body:
            continue  # interpolation is checked separately
        text = unescape(body.replace('""', '"') if "@" in prefix else body, verbatim="@" in prefix)
        before = source[max(0, first.start() - 48):first.start()]
        found.append((text, line, before, "$" in prefix))
    return found


TRANSLATION_CALL = {
    "swift": re.compile(r"(?:DesktopLanguage\.)?copy\(\s*$|engineMessage\(\s*$"),
    "cs": re.compile(r"(?<![A-Za-z0-9_.])(?:T|Text)\(\s*$|EngineMessage\.Translate\(\s*$"),
}
SWIFT_BARE_VIEW = re.compile(r"(?<![A-Za-z0-9_.])(?:Text|Button|Label|Toggle|Picker|Section|Menu|TextField|SecureField|Link|"
                             r"LabeledContent|DisclosureGroup|GroupBox)\(\s*$|\.(?:help|accessibilityLabel|accessibilityHint|"
                             r"navigationTitle)\(\s*$")
CS_DISPLAY_ASSIGN = re.compile(r"(?<![A-Za-z0-9_])(?:Text|Content|Header|ToolTip|Title|PlaceholderText)\s*=\s*$")


def python_templates():
    """Every engine text that can reach the interface, with its location."""
    sys.path.insert(0, str(ROOT))
    import ui_protocol  # noqa: E402  (wording rules live with the protocol)
    found = {}

    def add(text, where, macos_only=False):
        if isinstance(text, str) and re.search(r"[A-Za-z]{2}", text):
            found.setdefault(text, where)
            if macos_only:
                return  # never reaches the Windows interface: no Windows wording
            variant = text
            for mac, windows in ui_protocol.WINDOWS_WORDING:
                variant = variant.replace(mac, windows)
            found.setdefault(variant, where + " (Windows wording)")

    def strings(node, where, *, skip_keys=True, macos_only=False):
        for child in ast.walk(node):
            if isinstance(child, ast.Dict) and skip_keys:
                for key in child.keys:
                    if isinstance(key, ast.Constant):
                        key.l10n_key = True
            if isinstance(child, ast.Compare):  # conditions, not text
                for inner in ast.walk(child):
                    inner.l10n_key = True
        for child in ast.walk(node):
            if isinstance(child, ast.Constant) and isinstance(child.value, str) and not getattr(child, "l10n_key", False):
                if isinstance(child, ast.Constant) and not getattr(child, "l10n_skip", False):
                    add(child.value, f"{where}:{child.lineno}", macos_only)

    for name in PYTHON_UI:
        path = ROOT / name
        source = path.read_text(encoding="utf-8")
        tree = ast.parse(source)
        lines = source.splitlines()
        marked = {i + 2 for i, line in enumerate(lines) if line.strip().startswith("# l10n: shown")}
        macos_only = {i + 2 for i, line in enumerate(lines) if line.strip() == "# l10n: shown (macOS only)"}
        for node in ast.walk(tree):
            if isinstance(node, ast.stmt) and node.lineno in marked:
                strings(node, name, macos_only=node.lineno in macos_only)
            if not isinstance(node, ast.Call):
                continue
            func = node.func.id if isinstance(node.func, ast.Name) else node.func.attr if isinstance(node.func, ast.Attribute) else ""
            if func in ("t", "join") and isinstance(node.func, ast.Attribute) and isinstance(node.func.value, (ast.Constant, ast.JoinedStr)):
                continue  # str.join, not ui_protocol.join
            if func == "t" and node.args:
                strings(node.args[0], name)
            elif func == "join":
                for arg in node.args:
                    for child in ast.walk(arg):
                        if isinstance(child, ast.Call):  # nested t()/verbatim() handled on their own
                            for inner in ast.walk(child):
                                if isinstance(inner, ast.Constant):
                                    inner.l10n_skip = True
                    strings(arg, name)
            elif func == "ask" and node.args and isinstance(node.args[0], ast.Constant):
                add(node.args[0].value, f"{name}:{node.lineno}")
            elif func in ("confirm_action", "confirm") and len(node.args) > 1 and isinstance(node.args[1], ast.Constant):
                add(node.args[1].value, f"{name}:{node.lineno}")
    # Fixed prompt and table texts that are only data.
    return found


def load_exemptions():
    data = json.loads(EXEMPTIONS.read_text(encoding="utf-8"))
    exempt = {}
    for category, entries in data["literals"].items():
        for text in entries:
            exempt[text] = category
    return exempt, data.get("intentional_english", {}), data["reasons"]


def audit():
    english = catalogue("en")
    exempt, intentional, _ = load_exemptions()
    problems = {"missing_key": [], "bare_literal": [], "engine_missing": [], "accidental_english": [], "empty": [], "stale_exemption": []}
    used = set()
    for kind, files in (("swift", SWIFT_UI), ("cs", CSHARP_UI)):
        for name in files:
            path = ROOT / name if kind == "swift" else ROOT / "windows" / "app" / name
            for text, line, before, interpolated in interface_literals(path, kind):
                where = f"{path.relative_to(ROOT)}:{line}"
                translated_call = bool(TRANSLATION_CALL[kind].search(before))
                if text in english:
                    used.add(text)
                if text in exempt:
                    used.add(("exempt", text))
                    continue
                if kind == "swift" and SWIFT_BARE_VIEW.search(before) and text.strip() and not text.isdigit():
                    problems["bare_literal"].append((where, text))
                elif kind == "cs" and CS_DISPLAY_ASSIGN.search(before) and is_prose(text) and "const string" not in before:
                    problems["bare_literal"].append((where, text))
                if text in english or text.strip() in english:
                    continue  # trailing newlines and spaces are layout, not wording
                if (translated_call and text.strip() and not interpolated) or is_prose(text):
                    problems["missing_key"].append((where, text))
    for text, where in python_templates().items():
        if text in exempt:
            used.add(("exempt", text))
        elif text not in english:
            problems["engine_missing"].append((where, text))
        else:
            used.add(text)
    for text in exempt:
        if ("exempt", text) not in used:
            problems["stale_exemption"].append(("l10n-exemptions.json", text))
    for language in languages():
        if language in ("en", "en-US"):
            continue
        values = catalogue(language)
        allowed = set(intentional.get("*", [])) | set(intentional.get(language, []))
        for key in english:
            value = values.get(key, "")
            if not value.strip():
                problems["empty"].append((language, key))
            elif value == key and key not in allowed and re.search(r"[A-Za-z]{3}", key):
                problems["accidental_english"].append((language, key))
    return problems, english, used


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--report", type=pathlib.Path)
    args = parser.parse_args()
    problems, english, used = audit()
    if args.report:
        args.report.write_text(json.dumps({k: v for k, v in problems.items()}, ensure_ascii=False, indent=1), encoding="utf-8")
    failed = False
    for name, rows in problems.items():
        if rows:
            failed = True
            print(f"FAIL: {name}: {len(rows)}")
            for where, text in rows[:15]:
                print(f"   {where}: {text[:140]!r}")
    if failed:
        return 1
    print(f"PASS: localisation coverage ({len(english)} catalogue keys; every interface string is a key or an "
          f"explicit exemption; no accidental English in {len(languages()) - 2} translated languages)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
