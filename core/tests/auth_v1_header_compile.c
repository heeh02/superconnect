#include "superconnect_auth_v1.h"

#include <stddef.h>

#if defined(__cplusplus)
#define SC_AUTH_STATIC_ASSERT(condition, message) static_assert(condition, message)
#define SC_AUTH_ALIGNOF(type) alignof(type)
#else
#define SC_AUTH_STATIC_ASSERT(condition, message) _Static_assert(condition, message)
#define SC_AUTH_ALIGNOF(type) _Alignof(type)
#endif

SC_AUTH_STATIC_ASSERT(sizeof(ScAuthPeerIdV1) == 144, "peer id size");
SC_AUTH_STATIC_ASSERT(sizeof(ScAuthProofCreateRequestV1) == 344, "proof create size");
SC_AUTH_STATIC_ASSERT(sizeof(ScAuthProofVerifyRequestV1) == 376, "proof verify size");
SC_AUTH_STATIC_ASSERT(sizeof(ScAuthP256PrivateRequestV1) == 40, "private request size");
SC_AUTH_STATIC_ASSERT(sizeof(ScAuthPairKeyDeriveRequestV1) == 128, "derive request size");
SC_AUTH_STATIC_ASSERT(sizeof(ScAuthSealRequestV1) == 88, "seal request size");
SC_AUTH_STATIC_ASSERT(sizeof(ScAuthOpenRequestV1) == 104, "open request size");
SC_AUTH_STATIC_ASSERT(sizeof(ScAuthProofV1) == 40, "proof size");
SC_AUTH_STATIC_ASSERT(sizeof(ScAuthP256PublicKeyV1) == 80, "public key size");
SC_AUTH_STATIC_ASSERT(sizeof(ScAuthPairKeyV1) == 40, "pair key size");
SC_AUTH_STATIC_ASSERT(sizeof(ScAuthSealedPairSecretV1) == 56, "sealed secret size");
SC_AUTH_STATIC_ASSERT(sizeof(ScAuthPairSecretV1) == 40, "pair secret size");
SC_AUTH_STATIC_ASSERT(sizeof(ScAuthWireMessageV1) == 160, "auth wire size");
SC_AUTH_STATIC_ASSERT(SC_AUTH_ALIGNOF(ScAuthPeerIdV1) == 4, "peer alignment");
SC_AUTH_STATIC_ASSERT(SC_AUTH_ALIGNOF(ScAuthProofCreateRequestV1) == 4, "proof alignment");
SC_AUTH_STATIC_ASSERT(SC_AUTH_ALIGNOF(ScAuthPairKeyDeriveRequestV1) == 4, "derive alignment");
SC_AUTH_STATIC_ASSERT(SC_AUTH_ALIGNOF(ScAuthOpenRequestV1) == 4, "open alignment");
SC_AUTH_STATIC_ASSERT(offsetof(ScAuthPeerIdV1, bytes) == 16, "peer bytes");
SC_AUTH_STATIC_ASSERT(offsetof(ScAuthProofCreateRequestV1, pair_secret) == 24, "proof secret");
SC_AUTH_STATIC_ASSERT(offsetof(ScAuthProofVerifyRequestV1, proof) == 344, "proof verify bytes");
SC_AUTH_STATIC_ASSERT(offsetof(ScAuthPairKeyDeriveRequestV1, peer_public_key) == 40, "peer public");
SC_AUTH_STATIC_ASSERT(offsetof(ScAuthOpenRequestV1, pair_key) == 56, "open key");

static ScStatus (*const peer_validate)(const ScAuthPeerIdV1*) =
    sc_auth_peer_id_validate_v1;
static ScStatus (*const proof_create)(const ScAuthProofCreateRequestV1*, ScAuthProofV1*) =
    sc_auth_proof_create_v1;
static ScStatus (*const proof_verify)(const ScAuthProofVerifyRequestV1*) =
    sc_auth_proof_verify_v1;
static ScStatus (*const public_from_private)(
    const ScAuthP256PrivateRequestV1*, ScAuthP256PublicKeyV1*) =
    sc_auth_p256_public_from_private_v1;
static ScStatus (*const derive_key)(
    const ScAuthPairKeyDeriveRequestV1*, ScAuthPairKeyV1*) =
    sc_auth_pair_key_derive_v1;
static ScStatus (*const seal_secret)(const ScAuthSealRequestV1*, ScAuthSealedPairSecretV1*) =
    sc_auth_pair_secret_seal_v1;
static ScStatus (*const open_secret)(const ScAuthOpenRequestV1*, ScAuthPairSecretV1*) =
    sc_auth_pair_secret_open_v1;
static ScStatus (*const wire_encode)(
    const ScAuthWireMessageV1*, uint8_t*, size_t, size_t*) = sc_auth_wire_encode_v1;
static ScStatus (*const wire_decode)(
    const uint8_t*, size_t, ScAuthWireMessageV1*) = sc_auth_wire_decode_v1;

int main(void) {
    return peer_validate == NULL || proof_create == NULL || proof_verify == NULL
        || public_from_private == NULL || derive_key == NULL || seal_secret == NULL
        || open_secret == NULL || wire_encode == NULL || wire_decode == NULL;
}
