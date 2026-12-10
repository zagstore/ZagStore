# Zag Loader bundled language packs

Catalog version 1; schema version 1. Supported identifiers: en (English UK), en-US (English US), de, fr, es, bg, it. The old system-language preference maps to English UK; en.json retains its filename for compatibility.

Generate a community submission from the current Bulgarian translations (or use de, fr, es, it):

```sh
python3 tools/zag-loader/validate-language-catalogs.py --template bg > bg-pack.json
python3 tools/zag-loader/validate-language-catalogs.py --submission bg-pack.json
```

Translate only values; keep the complete key set and version fields. Add contributor display names with their consent. Submit the JSON for review. Maintainers must review meaning and layout before copying the translations into the bundled `.strings` catalogue and contributor names into `manifest.json`. Settings displays the bundled contributor metadata. Neither the validator nor the application executes translation content. The submission validator never installs a file or changes a preference. Since 1.2.0, Settings can import and export translation files (see below); signed remote updates exist in the app but stay disabled until a production key is provisioned (see `PUBLISHING.md`).

Run `python3 tools/zag-loader/validate-language-catalogs.py` before packaging. Unknown interface strings fall back to English; dynamic operational messages and plural-aware translations require a separate reviewed format schema. Bundled catalogue coverage is not a claim that the entire interface is translated.

## Personal wording overrides

Open Settings → General → Language → Open translation folder. The application copies missing default JSON files into `~/Library/Application Support/Zag Loader/Translations/` without replacing existing edits. Edit the **values** in the JSON file for your chosen language, then use Reload Translations (⌘⇧L) or select a language again. Keep keys and numbered placeholders (such as `{0}` and `{1}`) unchanged. A missing or invalid value falls back to the bundled wording. Invalid JSON falls back to the bundled catalogue. No modification of the signed application bundle is needed.

To export templates manually, run `python3 tools/zag-loader/validate-language-catalogs.py --export-overrides ~/Downloads/ZagLoader-Translations`. Existing files are preserved.

This expanded catalogue includes candidate strings for review, not a guarantee that each entry is wired into a rendering path. New untranslated entries use English defaults. Raw diagnostics, device and account data, operating-system text and some engine-generated messages remain outside the editable display layer.


To add newly introduced keys to your existing personal files without replacing any edited values, quit Zag Loader, then run:

```sh
python3 tools/zag-loader/validate-language-catalogs.py --merge-overrides "$HOME/Library/Application Support/Zag Loader/Translations"
```

The merge checks existing JSON files and numbered placeholders before writing. Existing values (including unknown legacy keys) are preserved; only missing keys are added. Make a separate backup if you want to retain the original JSON formatting. Reopen Zag Loader to load the merged files. Fixed installer messages and selected numeric templates are translated only in the UI, not in the installer protocol; unknown messages and technical diagnostics fall back to their original wording.

## Bulk translation generation (development only)

`complete-language-catalogs.py` can fill unchanged English entries using direct Argos Translate language models installed locally in a separate Python environment. It translates only static source strings, not runtime data or personal override files. `--install-models` explicitly downloads models. Review generated translations and the JSON report before release; unchanged names and protocol terms are intentional, while entries under `needs_review` require manual review. No model or dependency is bundled into Zag Loader.

After backing up your personal translation folder, use `--refresh-untranslated-overrides PATH` to add new keys and replace exact English defaults with newly bundled values; values that differ from their source key remain unchanged. An intentionally English value identical to the source key cannot be distinguished from an old untranslated default.

## Translation layers and management (1.2.0)

Wording is resolved per phrase from four layers, highest first:

1. **Personal wording** – your edits, from Import or the translation folder. Stored in `~/Library/Application Support/Zag Loader/TranslationStore/languages/<slot>/custom.json` with the official wording each edit was based on.
2. **Official update** – a verified catalogue from the signed feed (when enabled).
3. **Community language** – a language that is not bundled, added with Import. Untranslated phrases fall back to English and Settings shows how many phrases are translated; community languages are never shown as complete official packs.
4. **Bundled catalogue** – the reviewed `.strings` files in this folder, shipped in the signed app.

Slots are derived from a hash of the validated language identifier; metadata never names a file. All store writes go through a journal (staged files, fsync, atomic rename), so an interrupted write is replayed or discarded on the next launch.

**Import / export.** Settings → Language → Import Translation… accepts schema 2 packages (`format: "zag-loader-translation"`), schema 1 packs and plain key/value files for the selected language. A schema 2 package for a language that is not installed adds it as a community language; it is never selected automatically. Export writes a schema 2 package containing the effective wording and attribution. Files over 2 MiB, duplicate keys, unknown keys, changed placeholders, unsafe Unicode, invalid identifiers, ambiguous or duplicate languages and downgrades are rejected without changing anything.

**Merging.** When an official catalogue changes, each phrase you edited is compared against the wording your edit was based on: if the official wording did not change your edit stays; if it did, your edit stays and a conflict is recorded (Review Conflicts… offers Keep Mine / Use Official, individually or for all); if your edit now equals the official wording the override is dropped. Edits for phrases removed from the interface are kept aside and restored if the phrase returns. Every destructive action writes a backup to `TranslationStore/backups/` first (Show Backups in Finder).

**Unicode policy.** Translations may not contain control, format, private-use, unassigned or bidirectional control characters. Zero-width non-joiner (U+200C) is allowed only between letters in Arabic-script languages that use it (Persian, Urdu, Pashto, Kurdish and others) and, with the zero-width joiner, in Indic scripts. The same policy is enforced by `validate-language-catalogs.py` and the app.

**Right-to-left languages.** Arabic, Hebrew, Persian and Urdu switch the interface layout direction immediately. E-mail addresses, team and bundle identifiers, versions, serial numbers, UDIDs and checksums are isolated so they keep left-to-right order.
