# Pairing failure negotiation (desktop sender proposal)

Receiver may append "pairing-failure-v1" to Request.accepts in addition to
"lockdown-pair-record-v1". The desktop must never use it if not advertised.
On native preparation failure before any pairing response, write an envelope
to the existing ZagPairingResponse.json path. Existing HMAC wrap, label
"pairing-failure" (not "pairing-response"), exact bootstrap secret/identifier.
Payload JSON: protocolVersion: 1, transaction: exact request transaction string,
requestSHA256: lowercase SHA-256 hex of exact authenticated request bytes,
reason: "preparation-failed". No raw exceptions or sensitive values.
Receiver checks HMAC, transaction, exact digest, expiry and local pending state,
then clears ephemeral keys/request, displays actionable failure and permits
manual pairing. A failure is terminal for this setup; no second host creation.
Do not mark installation verified. Existing success payload and ACK unchanged.
Old receivers do not advertise capability; old senders ignore the extra token.
No failure ACK is needed for this version: delivery is not proof of receipt.
Desktop reports unconfirmed. Test bad label, digest, transaction, expiry,
replay, old peers, USB interruption and successful transfer. The Swift receiver
must explicitly support the new label before advertising this capability.

Native cleanup: ZAG_PAIRING_CLEANUP_DEV=1 (in addition to native-install-dev)
permits best-effort cleanup only within prepare_zag_pairing, after confirmed
Pair and before successful record export, for the newly generated HostID
and verified original system trust. No generic Unpair CLI. Timeout, lost
Pair reply and transfers already exported are not covered. Never mutate
usbmuxd trust. Physical tests mandatory. Reuse and post-delivery cleanup
require separate authenticated receiver evidence; no persistent private-key
cache. Prefer existing verified pairing before a replacement request.
