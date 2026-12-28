#include "apple_auth/client_c_api.h"

/* Ensures SwiftPM builds a valid C target for linking libapple_auth.a. */
const char *capple_auth_version(void) {
    return aauth_client_version();
}
