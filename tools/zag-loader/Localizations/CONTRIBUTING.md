# Translating Zag Loader

Thank you for helping! This guide fits in a Discord post. Everything happens on your own Mac;
nothing is uploaded automatically.

**1. Choose your language.** Click the flag button in the Zag Loader window header (or open
Settings → General → Language) and pick your language. The change is instant.

**2. Export the translation.** Settings → General → Language → **Export Translation…** saves a
file such as `ZagLoader-fr.json`. It contains the language details and every phrase as
`"English text": "your translation"`.

**3. Edit the phrases.** Open the file in any text editor (TextEdit: Format → Make Plain Text).
Change only the text on the **right** of each colon. Keep:
- the English text on the left exactly as it is;
- placeholders such as `{0}` and `{1}` — each must appear in your translation the same number
  of times (their order may change to suit your grammar);
- the quotes, commas and the rest of the file structure.
Do not add web addresses or e-mail addresses that are not in the English text, and do not use
invisible formatting characters. (Persian, Urdu and other Arabic-script languages may use the
zero-width non-joiner between letters, as usual.)

**4. Try it.** Settings → General → Language → **Import Translation…** and choose your file.
Invalid entries are rejected with an explanation and nothing changes. You can also edit the
files in **Open translation folder…** directly, then press **⌘⇧L** (Reload Translations).
Check the screens you changed, including long text and, for right-to-left languages, the
layout.

**5. Share it.** Post the exported file in the translations channel on Discord with a short note
about what you changed. If you would like to be credited, say how your name should appear.
Maintainers review every contribution before it is signed and included in an official update;
there is no automatic approval.

**A new language.** Ask in Discord for a file prepared for your language, or export English
and change the `language` section: `id` (for example `ca` or `pt-AO`), `nativeName` (the name in
your language), `englishName`, `region` and `direction` (`ltr`, or `rtl` for right-to-left
scripts). Import it: the language appears at the end of the language menu as a community
language and shows how many phrases are translated. Untranslated phrases appear in English.

**Your corrections are kept.** When an official translation update arrives, phrases you changed
stay as you wrote them. If the official wording of one of those phrases also changed,
Zag Loader asks which version to keep (Settings → General → Language → Review Conflicts…). Settings →
**Restore Translation** can return to the official or bundled wording; a backup is always made
first.

---
Status: the 47 phrases added for translation management in 1.2.0 are prepared but not yet
reviewed by native speakers in any language — reviews of these are especially welcome
(`tools/zag-loader/docs/localisation-infrastructure-strings.json`).
