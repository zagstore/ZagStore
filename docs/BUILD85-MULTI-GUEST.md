# Build 85: same app in several profiles, and more than two guests

Outcome: **both configurations stay disabled in Build 85.** The admission rule is
unchanged (`ZagGuestSwitch.canAdmitAnother`). With experimental concurrent
guests turned off, one guest runs at a time. With it turned on, at most two run,
and they must be **different apps** with **different profiles**. A further app is
also refused while memory pressure is held after a critical event.

This document records what was checked and what still blocks each configuration.

## Same app, two profiles at once

| Requirement | Status | Detail |
|---|---|---|
| Independent process identity | Met | Each session is its own LiveProcess extension process with its own pid. `AppSceneViewController` tracks each one separately. |
| Data selection | Met | Each profile is a separate data folder, reached through its own scoped bookmark. The `lc.container.inUse` lock already refuses a profile that is already open. |
| Launch preparation | **Blocker** | There is one launch copy per bundle, at `<runtime group>/LiveContainer/Applications/<bundle>.app`. `ZagGuestLaunchCopy.prepare` may republish that copy (an atomic `RENAME_SWAP`) when it differs from the authoritative copy. With a session of the same app already running, that swap would replace the bundle under a live process, and the running process's mapped code and resources would no longer match its seal. Doing this safely needs either per-session launch copies (an extra 1.6 GB for an app like Airbrush, plus a second full copy and seal) or a "publish only if no session of this bundle is running" rule. That rule must be proven on a device against guests that write into their own bundle. |
| Bundle verification | **Blocker** (follows from the above) | LiveProcess checks the seal when the guest starts. A second start of the same bundle while the first runs has not been validated on a device. |
| Termination | Partly met | `zagClose` and `closeRunningGuests` act per session. Per-bundle state is not yet safe with two sessions of one bundle: the prepared-digest hand-off (`zagSetPreparedGuestDigest`, keyed by bundle) and the running-guest registry entries (keyed by pid, mapped to the bundle) would both need changes. |
| Shared runtime storage | Note | Profiles share the Containers runtime and are **not** separate iOS security sandboxes. Two copies of one app also share any bundle-scoped runtime state that LiveContainer keeps per bundle, not per profile. |

**Remaining work before enabling:**
1. Key the prepared-digest hand-off by session, not by bundle.
2. Refuse to republish a launch copy while any session of that bundle runs, and test that rule on a device.
3. Validate two sessions of one bundle on a device, including iOS ending one of them.

## More than two guests

| Requirement | Status | Detail |
|---|---|---|
| Process identity, data selection, verification | Met | The same per-session mechanisms as with two guests. |
| Memory | **Blocker** | Each LiveProcess is a separate extension process under its own jetsam limit, but they all compete for the device's memory with Zag Store. Build 85 records pressure events and real start memory (`ZagMemoryStartLog`), but there are no device samples yet with three or more guests. Without those samples, a third session cannot be admitted safely. |
| Termination and recovery | Not validated | Close All, iOS ending a guest, and the recovery view work per session. They have only been exercised in the simulator, and with at most two sessions. |
| Window and dock | Met in UI | The dock rail and overview size to any count. The session meter shows the build's limit. |

**Remaining work before enabling:** gather device measurements with three guests
on a memory-constrained device and on an iPad. Then decide a limit derived from
the measured available memory (`os_proc_available_memory` in each process),
not from device RAM.

## Unchanged safety gates

- A guest never runs in the credential-bearing Zag Store process.
- Unsafe data actions are disabled while any guest is running or starting.
- Profile maintenance refuses to start while any guest runs or is starting.
