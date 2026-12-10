# Zag Loader bundled language packs

Catalog version 1; schema version 1. Supported identifiers: en (English UK), en-US (English US), de, fr, es, bg, it. The old system-language preference maps to English UK; en.json retains its filename for compatibility.

Generate a community submission from the current Bulgarian translations (or use de, fr, es, it):

```sh
python3 tools/zag-loader/validate-language-catalogs.py --template bg > bg-pack.json
python3 tools/zag-loader/validate-language-catalogs.py --submission bg-pack.json
```

Translate only values; keep the complete key set and version fields. Add contributor display names with their consent. Submit the JSON for review. Maintainers must review meaning and layout before copying the translations into the bundled `.strings` catalogue and contributor names into `manifest.json`. Settings displays the bundled contributor metadata. Neither the validator nor the application executes translation content. The submission validator never installs a file or changes a preference. No remote distribution or in-app external pack import is enabled.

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
