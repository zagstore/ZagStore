import Foundation

// Host tests for Zag VPN connection ownership.
var failures = 0, passes = 0
func check(_ condition: Bool, _ name: String, line: Int = #line) {
	if condition { passes += 1 } else { failures += 1; print("FAIL [\(line)]: \(name)") }
}
typealias S = ZagVPNOwnership.Situation
let idle = S(zagVPNAvailable: true, zagVPNActive: false, otherVPNActive: false)
let active = S(zagVPNAvailable: true, zagVPNActive: true, otherVPNActive: false)

// Automation connects, owns, and restores after the grace period.
var o = ZagVPNOwnership()
let a = UUID(), b = UUID(), c = UUID()
check(o.acquire(a, purpose: "Install", situation: idle) == .connect, "first lease connects")
check(o.automationOwnsConnection, "automation owns its connection")
check(!o.userMayDisconnect, "user may not disconnect during an operation")
check(o.acquire(b, purpose: "Install 2", situation: active) == .useExisting, "second lease reuses")
check(o.release(a) == .none, "no restore while another lease is held")
check(o.release(b) == .scheduleRestore(20), "restore scheduled after last lease")
check(o.userMayDisconnect, "user may disconnect once idle")
check(o.restoreDue() && !o.automationOwnsConnection, "restore due, ownership cleared")
check(!o.restoreDue(), "restore happens once")

// A new lease inside the grace period keeps the connection (batch continuity).
o = ZagVPNOwnership()
_ = o.acquire(a, purpose: "Refresh", situation: idle)
_ = o.release(a)
check(o.acquire(b, purpose: "Refresh next", situation: active) == .useExisting, "grace-period lease reuses connection")
check(!o.restoreDue(), "restore cancelled while leased")
check(o.release(b) == .scheduleRestore(20), "restore rescheduled after the batch")

// A batch hold: no early connection, no restore between items.
o = ZagVPNOwnership()
o.beginBatch()
check(!o.automationOwnsConnection, "a batch alone connects nothing")
_ = o.acquire(a, purpose: "Refresh 1", situation: idle)
check(o.release(a) == .none, "no restore between batch items")
check(!o.restoreDue(), "restore never due inside a batch")
_ = o.acquire(b, purpose: "Refresh 2", situation: active)
check(o.release(b) == .none, "still none inside the batch")
check(o.endBatch() == .scheduleRestore(20), "restore after the batch ends")
check(o.restoreDue(), "restore due after the batch")
o = ZagVPNOwnership(); o.beginBatch()
check(o.endBatch() == .none, "a batch that never connected restores nothing")

// A manual connection is never undone.
o = ZagVPNOwnership()
check(o.acquire(a, purpose: "Install", situation: active) == .useExisting, "manual connection used")
check(!o.automationOwnsConnection && o.release(a) == .none, "manual connection is not restored")
o = ZagVPNOwnership()
_ = o.acquire(a, purpose: "Install", situation: idle)
o.userTookOwnership()
check(o.release(a) == .none && !o.restoreDue(), "user taking ownership cancels restore")

// Another VPN is used, never replaced; unavailability reasons.
o = ZagVPNOwnership()
check(o.acquire(a, purpose: "x", situation: S(zagVPNAvailable: true, zagVPNActive: false, otherVPNActive: true, otherVPNCompatible: true)) == .useOtherVPN, "compatible local tunnel used as is")
check(!o.automationOwnsConnection && o.release(a) == .none, "other VPN never restored by Zag Store")
check(o.acquire(a, purpose: "x", situation: S(zagVPNAvailable: false, zagVPNActive: false, otherVPNActive: false)) == .unavailable(.notInBuild), "not in build")
check(o.acquire(b, purpose: "x", situation: S(zagVPNAvailable: true, permissionDenied: true, zagVPNActive: false, otherVPNActive: false)) == .unavailable(.permissionDenied), "permission denied")
var manualOnly = ZagVPNOwnership(policy: .init(connectForOperations: false))
check(manualOnly.acquire(c, purpose: "x", situation: idle) == .unavailable(.automaticConnectionOff), "automatic connection off")

var foreign = ZagVPNOwnership()
check(foreign.acquire(a, purpose: "x", situation: S(zagVPNAvailable: true, zagVPNActive: false, otherVPNActive: true)) == .unavailable(.otherVPNActive), "a different VPN is never replaced")
check(!foreign.automationOwnsConnection, "no ownership over a different VPN")
var freeBuild = ZagVPNOwnership()
check(freeBuild.acquire(a, purpose: "x", situation: S(zagVPNAvailable: false, zagVPNActive: false, otherVPNActive: true)) == .useOtherVPN, "without Zag VPN an external tunnel is tried, not refused")
check(!freeBuild.automationOwnsConnection, "no ownership over an external tunnel")

// Restore policy off keeps the connection.
var keep = ZagVPNOwnership(policy: .init(restoreAfterOperations: false))
_ = keep.acquire(a, purpose: "x", situation: idle)
check(keep.release(a) == .none, "no restore when policy keeps the connection")

// Unexpected drops: reconnect once per operation, never with no operation.
o = ZagVPNOwnership()
_ = o.acquire(a, purpose: "x", situation: idle)
check(o.unexpectedDisconnect(), "reconnect once during an operation")
check(!o.unexpectedDisconnect(), "not twice for the same operation")
_ = o.acquire(b, purpose: "y", situation: active)
check(o.unexpectedDisconnect(), "a new operation may reconnect once")
_ = o.release(a); _ = o.release(b)
check(!o.unexpectedDisconnect() && !o.automationOwnsConnection, "no reconnect when idle; ownership cleared")

// A crash-recovered ownership flag still restores.
var recovered = ZagVPNOwnership(automationOwnsConnection: true)
check(recovered.restoreDue(), "persisted automation connection restored on launch")

print("ZagVPN ownership tests: \(passes) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
