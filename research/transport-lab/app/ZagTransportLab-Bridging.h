#include <stdbool.h>
#include <stdint.h>

typedef void (*ZagLabCallback)(int32_t code, const char *message);

// Lab (research/transport-lab/rust/src/lib.rs)
void zag_lab_set_bundle_id(const char *bundle_id);
void zag_lab_string_free(char *value);
char *zag_wg_generate_keys(void);
char *zag_wg_start(const char *config_json);
void zag_wg_stop(void);
char *zag_wg_stats(void);
char *zag_lab_legacy_verify(const char *request_json);
char *zag_lab_legacy_profile(const char *request_json);
char *zag_lab_stage_upgrade(const char *request_json, ZagLabCallback callback);
char *zag_lab_package(const char *request_json);
char *zag_lab_bench(const char *request_json, ZagLabCallback callback);
char *zag_lab_cleanup_staging(const char *request_json);

// Zag Store's production device core, compiled in unchanged (zagcore).
bool zag_gate2_probe(const char *device_ip, const char *pairing_path, const char *running_bundle, ZagLabCallback callback);
bool zag_install_profiles(const char *device_ip, const char *pairing_path, const char *output_dir, const char *input_dir, ZagLabCallback callback);
bool zag_gate4_install(const char *device_ip, const char *pairing_path, const char *ipa_path, ZagLabCallback callback);
