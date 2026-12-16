# Dynamic over-the-air languages

Zag Store can add a language after release, without a new IPA, an app update or a restart. The design
follows Zag Loader's `DesktopTranslationLibrary`:

- the bundled languages are compiled;
- additional languages are registered from signed metadata;
- everything downloaded is data;
- flags and plural rules are compiled code, and a catalogue can only choose among them.

## Components

| Component | File | Role |
| --- | --- | --- |
| `ZagAppLanguage` | `Feather/Utilities/ZagAppLanguage.swift` | Selectable language. Now a `RawRepresentable` struct instead of a closed enum. The 16 static members (`.englishUK`, `.bulgarian`, …) and their raw identifiers are unchanged. |
| `ZagLanguageRegistry` | `Feather/Utilities/ZagLanguageRegistry.swift` | Compiled descriptors for the 16 bundled languages, plus the persisted state for additional ones (accepted catalogue, revision, installed languages). |
| `ZagLanguageCatalogue` | same | Verifier for the signed catalogue. |
| `ZagLanguageTag`, `ZagLanguageText` | same | BCP 47 and Unicode policy, ported from Zag Loader's `DesktopLanguageTag` and `DesktopUnicodePolicy`. |
| `ZagPluralFamily` | same | Compiled CLDR integer cardinal rules (17 families). |
| `ZagLanguageFeed` | same | Catalogue refresh and initial pack install. The network layer is injected, so tests use fixtures. |
| `ZagLanguageFlag` | `ZagAppLanguage.swift` | Compiled vector flags for 40 regions (Zag Loader's set). Any other region shows the globe. |
| `ZagPersonalTranslations` | `ZagPersonalTranslations.swift` | Serves any registered language, not only a fixed set. |
| `ZagOfficialTranslations` | `ZagOfficialTranslations.swift` | Existing update checks, plus `refreshCatalogue` and `installLanguage`. |
| Publishing tools | `scripts/zag_language_policy.py`, `zag-publish-language-catalogue.py`, `zag-publish-translation-packs.py --catalogue-source`, `zag-serve-translation-packs.py` | Local preparation only. Nothing here deploys. |

## Data flow

    https://zagstore.app/translations/v1/<schema>/catalogue.json        signed list of additional languages
    https://zagstore.app/translations/v1/<schema>/<lang>/manifest.json  existing signed pack manifest
    https://zagstore.app/translations/v1/<schema>/<lang>/<sha256>.json  existing hash-named pack

`<schema>` is the SHA-256 of the bundled UK English defaults, as today. A catalogue is therefore tied
to the exact key set of one app version.

1. **Discovery.** `scheduleChecks` already runs at launch, when the app becomes active and when the
   language changes. It now also refreshes the catalogue, at most every 5 minutes. Opening Language
   settings refreshes it, and so does pull-to-refresh. A newly published language appears in
   *More Languages* while the app is running.
2. **Initial download.** Tapping a language downloads its manifest and pack through the existing
   verification path: signature, revision, size and SHA-256. Only then is the language registered
   and selected. If anything fails, nothing is installed.
3. **Use.** The selected identifier is stored under the same `ZagStore.appLanguage` key. On a cold
   start the registry loads `registered.json` synchronously, before `initialize()`, so the choice
   survives restarts and works with no network.
4. **Updates.** Installed additional languages join the existing per-language update checks and the
   update dot.

## Catalogue format

The envelope is `{keyID, payload, signature}`, the same shape as translation manifests. The
signature is Ed25519 over `"ZagStore.language-catalogue.v1\n" + payload`, using the existing trust
store (`zag-v2-2026-b`). The separate domain means a manifest signature can never be replayed as a
catalogue, or the other way round.

    {"schemaVersion":1, "kind":"zagstore-language-catalogue", "schema":"<64 hex>", "revision":7,
     "issuedAt":"2026-12-16T10:00:00Z", "expiresAt":"2027-01-15T10:00:00Z",
     "languages":[{"id":"pt-BR", "nativeName":"Português (Brasil)", "englishName":"Portuguese (Brazil)",
                   "region":"BR", "direction":"ltr", "plural":"french", "completeness":80,
                   "contributors":[{"name":"Ana Souza", "role":"translator"}]}]}

### Validation (app and publisher)

**Size and parsing**
- The envelope is at most 384 KB and the payload at most 256 KB.
- The JSON parser is strict: objects, arrays, strings and integers only. Duplicate keys, null,
  booleans, fractions and unknown fields are refused.

**Validity window**
- `schemaVersion` must be 1, and `schema` must equal the app's schema.
- The catalogue is valid for at most 31 days, with 5 minutes of clock skew allowed.

**Revision protection**
- A lower revision is a rollback and is refused.
- The same revision with different bytes is equivocation and is refused.
- The highest accepted revision is persisted, so this also holds across restarts.

**Language entries**
- The identifier must be a canonical BCP 47 tag. Reserved, private-use and deprecated codes (`iw`,
  `in`, …) are refused, and so is a tag that duplicates another language by likely subtags (`no`
  next to `nb`).
- The native name must pass the Unicode policy. Control, format, bidi-override, private-use and
  default-ignorable characters are refused. Joiners are allowed only where the orthography needs
  them, and combining-mark runs are bounded. Placeholders and links are refused.
- The English name must be in Latin script.
- The region must be two letters, not reserved, and agree with the tag. The direction must match the
  script. Completeness must be an integer from 0 to 100. There can be at most 32 contributors, each
  with a known role.

**Bundled languages and unknown rules**
- An entry for a bundled language is ignored, so bundled metadata cannot be redefined remotely.
- An entry naming a plural family this app does not know is skipped until an app update.

### What a catalogue cannot do

- **Code, images, rules:** a catalogue carries no code, no images and no rules. Unknown fields such
  as `flag` or `script` make the whole catalogue invalid.
- **Flags:** a flag is always compiled artwork chosen by the region code.
- **Plural rules:** they come from a compiled family name.
- **Existing languages:** a catalogue cannot change any existing language, pack or preference.

## Offline behaviour and state changes

| Situation | Result |
| --- | --- |
| No network | Installed languages work as normal. Refresh fails silently and nothing changes. |
| Catalogue expired | *More Languages* is empty. Installed languages keep working, and their metadata comes from `registered.json`. |
| Language removed from a newer catalogue | It stays installed and selectable. Its manifests keep being served for updates. |
| Interrupted or corrupted pack download | Nothing is installed or registered. The row shows the existing "Failed to download" message. |
| Registration lost (storage cleared) | The saved preference is not overwritten. The app shows UK English until the language is installed again. |

## Wording for a new language

A new language has no bundled file. The app builds its baseline from the UK English key set with
every value missing:

- **Wording from the signed pack:** shown where the pack supplies it.
- **Wording absent from the pack:** falls back to UK English, as it does today for incomplete
  bundled languages.
- **Format-sensitive entries:** the same rules as bundled languages apply. Only plain wording can
  change; formatted and stringsdict entries cannot.
- **Plurals:** work through the existing `[plural:category]` keys, selected by the language's
  compiled family.
- **Formatting:** dates and numbers use `Locale(identifier: id)`, for example "1.234.567" and "dez."
  for pt-BR.
- **RTL:** layout direction follows the descriptor.
- **Extra wording checks:** dynamic languages also have to pass the Unicode policy for wording.

Personal JSON export and import work for every registered language. The file is still
`<language>.json`.

## Compatibility and preservation

**What stays the same**
- **Bundled languages:** all 16 keep their identifiers, order, native names, flags, RTL handling
  and plural results. Tests assert this.
- **Preferences:** saved preferences and personal corrections are read exactly as before.
- **Translation files:** no bundled translation file changed. Running
  `zag-translation-preservation.py verify --base e6ebbe34` reports "every existing translation is
  unchanged".
- **Schema:** the schema hash is unchanged, so every published official pack, including the
  authoritative Bulgarian pack, stays valid.

**New strings without new keys**
- No translation keys were added, because adding one would change the schema.
- *More Languages* and its footer use `localized(_:fallback:)`. They appear in English until a future
  schema adds them.
- Credits, download and percentage strings reuse existing keys.

## Publishing a language (local preparation, then the existing upload path)

1. Export the UK English key set, translate it, and save it as `translations/<id>.json`.
2. Add the language's metadata to `languages.json`, without completeness. Then run:

       python3 scripts/zag-publish-translation-packs.py --translations translations \
           --catalogue-source languages.json --private-key KEY --output release

3. Sign the catalogue. Completeness is computed from the pack, and `--previous` enforces a higher
   revision and reports withdrawn languages:

       python3 scripts/zag-publish-language-catalogue.py --source languages.json --release release \
           --previous current/catalogue.json --private-key KEY --output catalogue-release

4. On the production host, `zag-serve-translation-packs.py publish` now accepts a catalogue. It
   publishes packs, then manifests, then the catalogue last, and refuses a catalogue language that
   has no published pack. **This change has not been deployed.**
5. Re-sign the catalogue before it expires, as with the manifests.

## Tests

| Script | Covers |
| --- | --- |
| `scripts/test-zag-dynamic-languages.sh` | 97 acceptance checks. **Discovery:** a language that is in no compiled list, appearing without a restart. **Downloads:** download and validation; interrupted, corrupted, wrongly signed and unsafe packs. **Display:** native name and flag; selection and rendering; UK English fallback. **Persistence:** restart and offline use; expiry; removed language. **Revision protection:** rollback and equivocation, including after a restart. **Format:** signature, domain, key, schema version, schema, dates, strict schema and 18 malformed entries. **Locale behaviour:** pt-BR formatting; French-family, Ukrainian and Hebrew plurals; RTL. **Personal files:** import and export. **Preservation:** existing preferences, corrections and bundled files. **Coverage:** all 40 Zag Loader languages. |
| `scripts/test-zag-language-catalogue-tools.sh` | The Python publishers with a throwaway key: refusals, rollback, a language with no pack. An interop check that the app's Swift verifier installs the Python-signed output. |
| Repaired harnesses | `json-only-language`, `translation-manifest`, `personal-translations`, `certificate-entitlement-policy`. They now compile the registry, or the localisation stub. |

Two older harnesses are left unchanged and still fail, as they did before this work:
- `test-zag-app-language.sh` asserts the pre-JSON "System Default" semantics, which were removed in
  b532ef95.
- `test-zag-compiled-localisation.sh` checks native `.lproj` wording that predates Bulgarian JSON.

## Status and outstanding work (2026-12-16)

The implementation is approved. The two English phrases ("More Languages" and its footer) are
accepted, so the translation schema stays unchanged. Development is paused; the following is still
required before release:

1. A full Xcode build of the app with this branch. So far it has only been typechecked against the
   iOS SDK, with stubs.
2. Physical-device tests: discovery, download, selection, restart, offline use, RTL (Hebrew) and
   regional formatting.
3. The two legacy harness failures that predate this work: `test-zag-app-language.sh` (obsolete
   System Default semantics) and `test-zag-compiled-localisation.sh` (native `.lproj` wording).
   Either rewrite or retire them.
4. Production catalogue deployment, which needs approval:
   - deploy the updated `zag-serve-translation-packs.py`;
   - prepare and sign the first packs and catalogue with the production key;
   - publish them, catalogue last;
   - schedule catalogue renewal before its 31-day expiry.
