# Phase 2 §7: stored vs deflated archives on the local install path

## Where compression happens

- Free-account RPPairing install: `ZagFreeAccountRPPairingInstaller.swift:130`
  zips the signed payload with `.DefaultCompression` (deflate, level 6),
  transfers it through the local reflector, and installd inflates it again.
- TrollStore imported install: `ZagTrollStoreImportedInstall.swift:50`
  already uses `.NoCompression`.
- Zsign is not involved and does not change.

## Mac measurement (identical input, 2026-12-10)

Input: the published `ZagStore-1.0.1.ipa` payload (82.4 MB on disk, 93 files).
Tool: Info-ZIP on an Intel i7-1068NG7, best of 3 runs.

| Level | Packaging time | Archive size | Extraction time |
|---|---|---|---|
| 0 (stored) | **0.45 s** | 84.1 MB | 0.57 s |
| 1 (fastest deflate) | 2.51 s | 64.3 MB | n/m |
| 6 (current default) | 3.65 s | 63.3 MB | 0.84 s |

Stored packaging is about 8× faster, but sends 20.9 MB more. Stored wins
whenever transfer through the reflector is faster than
20.9 MB ÷ (3.65 − 0.45 + 0.84 − 0.57) s ≈ **6 MB/s**. That counts both the
saved packaging and the saved installd inflate. On an iPhone, deflate is
slower than on this Mac, which pushes the break-even lower and in favour of
stored.

## What remains to measure on the devices

1. **Reflector throughput.** The probe's optional 32 MiB transfer stage
   measures it on both devices, with a temporary file that is deleted and
   verified gone. It is part of Tests 2 and 4 with your go-ahead.
2. **Packaging time on the device** and **total installation time** for the
   same app at both levels. This needs a research build of Zag Store and two
   installs of one test app per device. It is **not** covered by the current
   approvals.

Decision rule: switch the local direct path to `.NoCompression` only if the
device numbers show total time (package + transfer + install) is lower. Keep
deflate for exported IPAs, which the user may move over slower links.
