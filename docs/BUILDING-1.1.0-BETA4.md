# Zag Store 1.1.0 Beta 4 (Build 17)

Windows installation hotfix. This release is a resource-only repack of the exact
published Beta 3 (Build 16) unsigned archives compiled with Xcode 27.2.
The compiled source and unchanged runtime submodules are at tag v1.1.0-beta.3
(base Zag Store commit 7607841f2e39b0ba35de1500802db81f8180a260). All executable bytes are unchanged.
The corrected source title, acknowledgement resources and bundle build metadata
are in the Beta 4 source. Runtime and signing logic are unchanged.

Reproduce the repack with `python3 scripts/zag-beta4-release-hotfix.py --input
/path/to/original/beta3/configurations --repo /path/to/ZagStore --out /fresh/path`.
The script checks pinned input SHA-256s, all untouched archive entries, SDK
metadata and Mach-O SDK, Windows path compatibility, and the exact four-edition
pair checks. See BUILDING-1.1.0-BETA3.md for the original compile.

The runtime source notices retain the existing public Beta 3 runtime tags since
those source commits and compiled runtime executables are unchanged.
