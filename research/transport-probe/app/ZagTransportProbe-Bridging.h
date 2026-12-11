#include <ifaddrs.h>
#include <netdb.h>
#include <dns_sd.h>
#include <net/if.h>
#include <stdbool.h>
#include <stdint.h>

// Probe stages (research/transport-probe/rust/src/lib.rs)
char *zag_probe_run(const char *request_json);
void zag_probe_string_free(char *value);

// Native on-device pairing and authenticated RemotePairing probe, reused
// unchanged from RPPairingCore/rust-core (embedded as `zagcore`).
typedef void (*ZagScopedPairingCallback)(uint64_t session, int32_t code, const char *message);
typedef void (*ZagRPPairingCallback)(int32_t code, const char *message);
void zag_rppairing_string_free(char *value);
bool zag_rppairing_start_scoped(const char *host_name, const char *output_path, uint64_t session, ZagScopedPairingCallback callback);
void zag_rppairing_cancel_scoped(uint64_t session);
bool zag_gate2_probe(const char *device_ip, const char *pairing_path, const char *running_bundle, ZagRPPairingCallback callback);
