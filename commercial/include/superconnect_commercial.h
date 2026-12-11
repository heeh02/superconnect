#ifndef SUPERCONNECT_COMMERCIAL_H
#define SUPERCONNECT_COMMERCIAL_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    SC_COMMERCIAL_STATUS_OK = 0,
    SC_COMMERCIAL_STATUS_TOKEN_LENGTH = 1,
    SC_COMMERCIAL_STATUS_TOKEN_FORMAT = 2,
    SC_COMMERCIAL_STATUS_BASE64 = 3,
    SC_COMMERCIAL_STATUS_JSON = 4,
    SC_COMMERCIAL_STATUS_HEADER = 5,
    SC_COMMERCIAL_STATUS_PUBLIC_KEY = 6,
    SC_COMMERCIAL_STATUS_SIGNATURE = 7,
    SC_COMMERCIAL_STATUS_ISSUER = 8,
    SC_COMMERCIAL_STATUS_AUDIENCE = 9,
    SC_COMMERCIAL_STATUS_DEVICE_BINDING = 10,
    SC_COMMERCIAL_STATUS_TEMPORAL = 11,
    SC_COMMERCIAL_STATUS_EXPIRED = 12,
    SC_COMMERCIAL_STATUS_GRANT = 13,
    SC_COMMERCIAL_STATUS_CLAIM = 14,
    SC_COMMERCIAL_STATUS_NULL_POINTER = 100,
    SC_COMMERCIAL_STATUS_INPUT_LENGTH = 101,
    SC_COMMERCIAL_STATUS_UTF8 = 102,
    SC_COMMERCIAL_STATUS_PANIC = 255,
    SC_COMMERCIAL_GRANT_SUPPORTER = 1,
    SC_COMMERCIAL_GRANT_ALL_DEVICE = 2,
    SC_COMMERCIAL_VALIDITY_ONLINE = 1,
    SC_COMMERCIAL_VALIDITY_OFFLINE_GRACE = 2
};

typedef struct ScCommercialVerifiedGrantV1 {
    uint32_t grant;
    uint32_t validity;
    uint64_t issued_at_unix_seconds;
    uint64_t expires_at_unix_seconds;
    uint64_t offline_grace_until_unix_seconds;
    uint64_t grant_version;
} ScCommercialVerifiedGrantV1;

uint32_t sc_commercial_grant_verify_v1(
    const uint8_t *token_ptr,
    size_t token_len,
    const uint8_t *public_key_ptr,
    size_t public_key_len,
    const uint8_t *issuer_ptr,
    size_t issuer_len,
    const uint8_t *audience_ptr,
    size_t audience_len,
    const uint8_t *device_thumbprint_ptr,
    size_t device_thumbprint_len,
    uint64_t wall_clock_unix_seconds,
    uint64_t last_trusted_server_unix_seconds,
    ScCommercialVerifiedGrantV1 *out_grant
);

#ifdef __cplusplus
}
#endif

#endif
