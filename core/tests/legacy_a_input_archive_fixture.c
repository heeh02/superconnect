#include <stddef.h>
#include <stdint.h>

#if defined(_WIN32)
#define LEGACY_EXPORT __declspec(dllexport)
#else
#define LEGACY_EXPORT
#endif

/* Deliberately independent of the canonical header: this models an A archive. */
typedef struct ScInputEvent {
    uint8_t type;
    uint8_t tool;
    uint8_t buttons;
    uint8_t flags;
    uint64_t timestamp_ms;
    float x;
    float y;
    float pressure;
    float tilt_x;
    float tilt_y;
    float scroll_x;
    float scroll_y;
    uint16_t key_code;
    uint16_t pointer_id;
} ScInputEvent;

LEGACY_EXPORT uint32_t sc_core_abi_version_v1(void) {
    return 1;
}

#ifndef LEGACY_GRAFTED_ABI_ID_V1
#define LEGACY_GRAFTED_ABI_ID_V1 UINT64_C(0)
#endif

/* A grafted identity must not make the incompatible calling convention pass. */
LEGACY_EXPORT uint64_t sc_core_abi_identity_v1(void) {
    return LEGACY_GRAFTED_ABI_ID_V1;
}

LEGACY_EXPORT uint8_t sc_input_encode_v1(
    const ScInputEvent* event,
    uint64_t sequence,
    uint8_t* output,
    size_t output_length
) {
    (void)event;
    (void)sequence;
    (void)output;
    (void)output_length;
    return 0;
}

LEGACY_EXPORT uint8_t sc_input_decode_v1(
    const uint8_t* bytes,
    size_t length,
    ScInputEvent* output,
    uint64_t* sequence
) {
    (void)bytes;
    (void)length;
    (void)output;
    (void)sequence;
    return 0;
}

LEGACY_EXPORT int32_t sc_input_sequenced_encode_v1(
    const void* event,
    uint64_t sequence,
    uint8_t* output,
    size_t output_capacity,
    size_t* needed
) {
    (void)event;
    (void)sequence;
    (void)output;
    (void)output_capacity;
    (void)needed;
    return 1;
}

LEGACY_EXPORT int32_t sc_input_sequenced_decode_v1(
    const uint8_t* bytes,
    size_t length,
    void* output,
    uint64_t* sequence
) {
    (void)bytes;
    (void)length;
    (void)output;
    (void)sequence;
    return 1;
}

LEGACY_EXPORT int32_t sc_input_is_replaceable_v1(
    const void* event,
    uint8_t* replaceable
) {
    (void)event;
    (void)replaceable;
    return 1;
}

/*
 * Complete the release symbol surface so symbol/name checks and a grafted
 * canonical identity both false-green.  These deliberately inert functions
 * keep the fixture independent of the canonical header and behavior.
 */
#define LEGACY_STUB(name) \
    LEGACY_EXPORT int32_t name(void) { return 1; }

LEGACY_STUB(sc_admission_apply_v1)
LEGACY_STUB(sc_admission_free_v1)
LEGACY_STUB(sc_admission_new_v1)
LEGACY_STUB(sc_admission_snapshot_v1)
LEGACY_STUB(sc_auth_p256_public_from_private_v1)
LEGACY_STUB(sc_auth_pair_key_derive_v1)
LEGACY_STUB(sc_auth_pair_secret_open_v1)
LEGACY_STUB(sc_auth_pair_secret_seal_v1)
LEGACY_STUB(sc_auth_peer_id_validate_v1)
LEGACY_STUB(sc_auth_proof_create_v1)
LEGACY_STUB(sc_auth_proof_verify_v1)
LEGACY_STUB(sc_capability_intent_negotiation_apply_v2)
LEGACY_STUB(sc_capability_intent_negotiation_free_v2)
LEGACY_STUB(sc_capability_intent_negotiation_new_v2)
LEGACY_STUB(sc_capability_intent_negotiation_snapshot_v2)
LEGACY_STUB(sc_capability_intent_profile_wire_decode_v2)
LEGACY_STUB(sc_capability_intent_profile_wire_encode_v2)
LEGACY_STUB(sc_capability_intent_wire_decode_v2)
LEGACY_STUB(sc_capability_intent_wire_encode_v2)
LEGACY_STUB(sc_capability_negotiation_apply_v1)
LEGACY_STUB(sc_capability_negotiation_free_v1)
LEGACY_STUB(sc_capability_negotiation_new_v1)
LEGACY_STUB(sc_capability_negotiation_snapshot_v1)
LEGACY_STUB(sc_frame_decoder_consume_v1)
LEGACY_STUB(sc_frame_decoder_free_v1)
LEGACY_STUB(sc_frame_decoder_new_v1)
LEGACY_STUB(sc_frame_decoder_next_v1)
LEGACY_STUB(sc_frame_decoder_push_v1)
LEGACY_STUB(sc_frame_decoder_reset_v1)
LEGACY_STUB(sc_frame_encode_header_v1)
LEGACY_STUB(sc_frame_encode_v1)
LEGACY_STUB(sc_receiver_presentation_apply_v1)
LEGACY_STUB(sc_receiver_presentation_free_v1)
LEGACY_STUB(sc_receiver_presentation_new_v1)
LEGACY_STUB(sc_receiver_presentation_snapshot_v1)
LEGACY_STUB(sc_session_apply_v1)
LEGACY_STUB(sc_session_free_v1)
LEGACY_STUB(sc_session_new_v1)
LEGACY_STUB(sc_session_snapshot_v1)
LEGACY_STUB(sc_video_meta_decode_v1)
LEGACY_STUB(sc_video_meta_encode_v1)

#undef LEGACY_STUB
#undef LEGACY_EXPORT
