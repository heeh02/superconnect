#include "superconnect_commercial.h"

int main(void) {
    ScCommercialVerifiedGrantV1 grant = {0};
    uint32_t (*verify)(const uint8_t *, size_t, const uint8_t *, size_t,
                       const uint8_t *, size_t, const uint8_t *, size_t,
                       const uint8_t *, size_t, uint64_t, uint64_t,
                       ScCommercialVerifiedGrantV1 *) = sc_commercial_grant_verify_v1;
    return verify == 0 || grant.grant != 0;
}
