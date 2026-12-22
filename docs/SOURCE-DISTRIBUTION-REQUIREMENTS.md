# Source distribution requirements: Zag Store with Zag Containers

Status: **requirements to meet before any production publication** of a Zag
Store build that embeds the Zag Containers runtime. Nothing here has been
published, pushed or changed in a public repository. Lab and dev builds
(Runtime Lab, dev Zag Store) are private and not conveyed to anyone.

This is an engineering checklist written from the licence texts in the tree.
It isn't legal advice.

## What a Zag Containers build contains

| Component | Where | Licence | Modified | Shipped as |
| --- | --- | --- | --- | --- |
| Feather (Zag Store) | this repository | GPL-3.0 (`LICENSE`) | yes | `Feather` executable |
| LiveContainer (Zag Containers runtime) | `ZagContainers/LiveContainer` | AGPL-3.0 (`ZagContainers/LiveContainer/LICENSE`) | yes, 12 local commits | `LiveContainerShared.framework`, `LiveContainerSwiftUI.framework`, `TweakLoader.dylib`, `PlugIns/LiveProcess.appex` |
| litehook | `ZagContainers/LiveContainer/litehook` | MIT (Lars Fröder) | yes, 2 local commits | compiled into the runtime |
| CFastFind (PatchfinderUtils, Linus Henze) | `LiveContainer/utils.m` | MIT, Copyright (c) 2021/2022 Pinauten GmbH (`ZagContainers/LICENSE_CFASTFIND`) | no | compiled into the runtime |
| LiveContainer code in Zsign | `Zsign` (revocation check, June 2025) | Apache-2.0 (`Zsign/LICENSE_LC`) | — | `Feather` executable |
| Zsign, OpenSSL, idevice and the rest | see `ACKNOWLEDGEMENTS.md` | MIT / Apache-2.0 / BSD | — | as listed there |

Not shipped, so no notice needed for them: ElleKit/CydiaSubstrate in
`ZagContainers/LiveContainer/Resources/Frameworks` (not embedded; Zag Store's
own ElleKit notice stays), SideStore's `SideStoreSupport/XPCClient.m` (not in
any target), fishhook (submodule not used). The libarchive and Apple
`codesign` headers are headers only; their notices stay in the files.

`LICENSE_LC` is correct for the Zsign code: LiveContainer was Apache-2.0
until October 2025 (`ba84054`, "Update readme, License"). The embedded runtime
comes from after that change, so it is AGPL-3.0. Both notices now appear in
Settings → Zag Store → Acknowledgements (`license_plist.yml`), as "LiveContainer
code in Zsign" and "LiveContainer (Zag Containers runtime)", plus "litehook
(Zag Containers runtime)".

## Combining GPL-3.0 and AGPL-3.0

GPL-3.0 section 13 and AGPL-3.0 section 13 both allow a covered work to be
combined with a work under the other licence and conveyed together. Each
part keeps its own licence. For Zag Store this means:

- Zag Store code stays GPL-3.0; the runtime stays AGPL-3.0.
- The runtime's AGPL-3.0 terms apply to the runtime part of every build that
  embeds it, including its modifications.
- The AGPL network clause (section 13, remote interaction) is not triggered
  by normal use: guests run locally on the user's device and the runtime is
  not offered to users over a network. Source must still be provided for
  every conveyed build under section 6, below.

## Requirements before publishing

### 1. Corresponding source for every published build

GPL-3.0 and AGPL-3.0 section 6: whoever downloads an IPA must be able to get
the complete corresponding source for that exact build, at no charge, for as
long as the IPA is offered. In practice: publish the source at the same
time as the IPA, in public repositories, with a tag per release.

"Corresponding source" for a Zag Store build is:

- the Zag Store commit the IPA was built from;
- every submodule commit it records (Zsign, IDeviceKitten,
  ZagContainers/LiveContainer, and LiveContainer's litehook);
- the scripts that build and package it (`Makefile`, `scripts/`), and the
  native library sources already listed in `docs/SOURCE-PROVENANCE.md`.

Current gaps, all of which block publication:

| Gap | Now | Required |
| --- | --- | --- |
| LiveContainer fork | 12 commits (`ba8f0ec` … `80b204b`, on top of upstream `5c4900e`) exist only locally | push to a public fork, as was done for `zagorskey/Zsign-Zag` |
| litehook fork | 2 commits (`b4b64af`, `3a4a9e0`) exist only locally | push to a public fork |
| `.gitmodules` URLs | `ZagContainers/LiveContainer` → `LiveContainer/LiveContainer`; litehook → `LiveContainer/litehook`. These upstreams don't contain the recorded commits, so a fresh clone can't check them out | point both at the public forks |
| Zag Store commits | the branch's `origin` is a local path; 23 commits are not on any remote | push the release commit and tag it |
| Release record | — | add the release to `docs/SOURCE-PROVENANCE.md`: app commit, every submodule commit, build command, IPA SHA-256, executable UUIDs |

Check before publishing (a fresh clone must build):

```
git clone --recurse-submodules <public Zag Store URL> check && cd check
git checkout <release tag> && git submodule update --init --recursive
git submodule foreach --recursive 'git cat-file -e $sha^{commit}'
```

### 2. Mark the runtime as modified

AGPL-3.0 section 5(a) (GPL-3.0 the same for Zag Store): the modified work
must carry prominent notices that it was modified, with a relevant date.

- Add a `ZAG-CHANGES.md` at the root of the LiveContainer fork: "Modified by
  Zag Store for Zag Containers", the date range, and a summary per commit
  (sealed launch copies, signature and memory-protection enforcement, IPC
  validation, credential isolation, Zag Containers wording). The same for
  litehook, briefly.
- Keep every existing copyright and licence notice. Nothing has been
  removed so far.

### 3. Legal notices in the app

AGPL-3.0 and GPL-3.0 section 5(d): an interactive user interface must show
Appropriate Legal Notices (copyright, no warranty, the licence, how to see
it). Done for the licence texts, through Settings → Zag Store →
Acknowledgements. Before publication also:

- add one line to Zag Store's about/acknowledgements area: "Zag Containers
  is based on LiveContainer, modified, and licensed under the GNU Affero
  General Public License v3.0. It comes with no warranty. Source: <public
  fork URL>";
- link the Zag Store source the same way (GPL-3.0).

### 4. No added restrictions

GPL-3.0 and AGPL-3.0 section 10: no further restrictions on recipients.
Release notes, websites and terms must not forbid modifying, rebuilding or
redistributing the app or the runtime. Trademarks (the Zag Store name and
artwork) may still be protected separately, as section 7(e) allows.

Installation Information (section 6, "User Products") applies only when
the software is conveyed together with a device, which Zag Store doesn't
do. Users can still rebuild and sign with their own account using the
scripts in this repository.

### 5. Items to verify

- **CFastFind: resolved (2026-12-20).** The upstream repository,
  `pinauten/PatchfinderUtils`, is MIT, "Copyright (c) 2021/2022 Pinauten
  GmbH"; the file names Linus Henze as author. LiveContainer's README credits
  it the same way. The licence text is kept in `ZagContainers/LICENSE_CFASTFIND`
  and shown in the app's acknowledgements. MIT is compatible with AGPL-3.0;
  the notice in `utils.m` stays as it is.
- Re-run the inventory (`git submodule status --recursive`, the
  bundle's `Frameworks/` and `PlugIns/` listing) for each release; a new
  embedded binary needs its notice.

## Wording and identifiers

User-facing runtime text now says Zag Containers (or Zag Store) and is
translated through Zag Store's catalogue (`LCSharedUtils
+zagRuntimeStringForKey:`). LiveContainer is still named, as required, in
the acknowledgements and the notices above; that is attribution, not
branding. Internal identifiers (class names, `com.kdt.livecontainer.*` URL
schemes, `LC*` preference keys, file names) are unchanged on purpose: they are
interfaces, not user-facing text, and renaming them would mean refactoring
the verified runtime.

## Translation packs for the new schema

Build 66 adds 16 translatable runtime strings, so its translation schema (the
SHA-256 of the bundled UK English defaults) changes from `2119d2ca…` to
`eec14d90…`. Official packs and language catalogues are tied to one schema:
those signed for `2119d2ca…` do not apply to Build 66. Before Build 66 is
published, every official pack (including the authoritative Bulgarian pack)
and, once dynamic languages ship, the language catalogue must be prepared and
signed for the new schema with the production key on its signing host. The
runtime strings use `{0}` markers, so the existing pack tools accept them
(`scripts/test_runtime_text_dynamic_languages.py`).

## For review: actions that need approval

Nothing below has been done. Each step publishes something or uses the
production key, so each needs explicit approval.

| # | Action | Publishes |
| --- | --- | --- |
| 1 | Create a public LiveContainer fork (for example next to `zagorskey/Zsign-Zag`) and push `ba8f0ec` … release commit, with `ZAG-CHANGES.md` (draft: `docs/source-distribution-drafts/LiveContainer-ZAG-CHANGES.md`) | the runtime source and its modifications |
| 2 | Create a public litehook fork and push `b4b64af`, `3a4a9e0` | litehook modifications |
| 3 | Point LiveContainer's `.gitmodules` (litehook) and Zag Store's `.gitmodules` (`ZagContainers/LiveContainer`) at the forks; commit | submodule addresses |
| 4 | Push the Zag Store release commit and tag to the public repository | the app source for the release |
| 5 | Add the about line linking both sources (section 3) | — (app change, in the release build) |
| 6 | Prepare and sign translation packs for the Build 66 schema; publish manifests, then packs, catalogue last | translation data |
| 7 | Run the fresh-clone check (section 1) against the public URLs, then publish the IPA | the IPA |

Steps 1–4 must be complete before step 7: source is available no later
than the IPA.

## Release checklist

1. All gaps in section 1 closed; the fresh-clone check passes.
2. `ZAG-CHANGES.md` present in the LiveContainer and litehook forks.
3. Settings → Zag Store → Acknowledgements lists LiveContainer (Zag
   Containers runtime, AGPL-3.0), litehook (MIT) and LiveContainer code in
   Zsign (Apache-2.0), CFastFind (MIT); the about line links the sources.
4. CFastFind (MIT) acknowledged: done.
5. `docs/SOURCE-PROVENANCE.md` records the release.
6. Translation packs signed for the release's schema are published.
7. The package passes `scripts/zag-check-bundle-contents.sh`; its dSYMs
   (from `zag-strip-embedded-binaries.py`) are archived with the release
   record, not published inside the IPA.
