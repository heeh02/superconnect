#ifndef COMMERCIAL_SDK_H
#define COMMERCIAL_SDK_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ScCommercialClientV1 ScCommercialClientV1;

typedef struct ScCommercialBytesV1 {
  uint8_t *data;
  size_t len;
  size_t capacity;
} ScCommercialBytesV1;

enum {
  SC_COMMERCIAL_OK = 0,
  SC_COMMERCIAL_INVALID_ARGUMENT = 1,
  SC_COMMERCIAL_BUSY = 2,
  SC_COMMERCIAL_TRANSPORT_REJECTED = 3,
  SC_COMMERCIAL_TRANSPORT_UNAVAILABLE = 4,
  SC_COMMERCIAL_PROTOCOL_ERROR = 5,
  SC_COMMERCIAL_INTERNAL_ERROR = 6
};

enum {
  SC_COMMERCIAL_COMMAND_ENSURE_ACCESS = 1,
  SC_COMMERCIAL_COMMAND_MANAGE_ACCOUNT = 2,
  SC_COMMERCIAL_COMMAND_RESTORE_ACCESS = 3,
  SC_COMMERCIAL_COMMAND_SIGN_OUT = 4
};

uint32_t sc_commercial_sdk_abi_version_v1(void);

int32_t sc_commercial_client_create_v1(const uint8_t *config_json,
                                        size_t config_len,
                                        ScCommercialClientV1 **out_client);

int32_t sc_commercial_client_perform_v1(ScCommercialClientV1 *client,
                                         uint32_t command,
                                         ScCommercialBytesV1 *out_outcome_json);

/* Optional for trusted deep-link adapters. Normal foreground recovery calls
 * sc_commercial_client_perform_v1 again and does not need a callback version. */
int32_t sc_commercial_client_accept_runtime_resume_v1(
    ScCommercialClientV1 *client, const char *runtime_session_id,
    size_t runtime_session_id_len, uint64_t session_version);

int32_t sc_commercial_client_accept_device_proof_v1(
    ScCommercialClientV1 *client, const char *challenge_id,
    size_t challenge_id_len, const char *public_key_sec1_base64url,
    size_t public_key_sec1_base64url_len,
    const char *signature_der_base64url,
    size_t signature_der_base64url_len);

/* Native Store adapters pass the strict provider-neutral StoreSubmission JSON.
 * The commercial service, not the client, verifies provider authority. */
int32_t sc_commercial_client_accept_store_submission_v1(
    ScCommercialClientV1 *client, const uint8_t *submission_json,
    size_t submission_len);

/* Reports the result of the exact FinishStore action. A failed finish does not
 * revoke an already durable entitlement and remains retryable through restore. */
int32_t sc_commercial_client_accept_store_finish_report_v1(
    ScCommercialClientV1 *client, const uint8_t *report_json,
    size_t report_len);

/* Checks nextAction.payloadBase64url against the locally trusted expected
 * audience, then combines it with the native raw uncompressed P-256 public key
 * into the exact bytes the native private key must sign. */
int32_t sc_commercial_device_proof_signing_message_v1(
    const char *payload_base64url, size_t payload_base64url_len,
    const char *expected_audience, size_t expected_audience_len,
    const uint8_t *public_key_sec1, size_t public_key_sec1_len,
    ScCommercialBytesV1 *out_signing_message);

/* Additive C ABI v1 function for SDK 1.3 configurations. It verifies a cached
 * SC-LICENSE-v2 against the trust and device thumbprint fixed at client
 * creation. Licence, SDK, C ABI and Store Runtime versions are independent. */
int32_t sc_commercial_client_verify_cached_license_v2(
    ScCommercialClientV1 *client, const uint8_t *token, size_t token_len,
    uint64_t wall_clock_unix_seconds,
    uint64_t last_trusted_server_unix_seconds,
    ScCommercialBytesV1 *out_verified_json);

void sc_commercial_bytes_free_v1(ScCommercialBytesV1 *bytes);
void sc_commercial_client_destroy_v1(ScCommercialClientV1 *client);

#ifdef __cplusplus
}
#endif

#endif
