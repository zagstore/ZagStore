// Offline: apple-auth refuses a malformed stored state at aauth_client_create,
// before any request. ZagAppleAuthMachine treats only that as local corruption.
#include <stdio.h>
#include <string.h>
#include "apple_auth/client_c_api.h"

static int requests = 0;
static int refuse(void *c, const aauth_http_request *r, aauth_http_response *o) { (void)c; (void)r; (void)o; requests++; return 1; }

static aauth_status create(const char *state) {
    aauth_client_options options; memset(&options, 0, sizeof options); options.transport = refuse;
    aauth_client_config config; memset(&config, 0, sizeof config);
    config.options = &options; config.platform = AAUTH_DEVICE_MAC; config.serial_number = "";
    config.state = (const unsigned char *)state; config.state_size = strlen(state);
    aauth_client *client = NULL;
    aauth_status status = aauth_client_create(&config, &client);
    if (client) aauth_client_free(client);
    return status;
}

int main(void) {
    const char *states[] = {
        "not json",
        "{\"kind\":\"apple-auth-state\",\"version\":1,\"files\":{\"identity.json\":\"e30=\"}}",
        "{\"kind\":\"apple-auth-state\",\"version\":1,\"files\":{\"identity.json\":\"!!!\",\"adi.pb\":\"!!!\"}}",
    };
    int failures = 0;
    for (int i = 0; i < 3; i++) {
        aauth_status status = create(states[i]);
        int ok = status != AAUTH_OK;
        printf("%s: malformed state %d refused at create (status %d)\n", ok ? "PASS" : "FAIL", i, status);
        failures += !ok;
    }
    printf("%s: no request sent (%d)\n", requests == 0 ? "PASS" : "FAIL", requests);
    failures += requests != 0;
    puts(failures ? "FAILED" : "ALL PASS");
    return failures != 0;
}
