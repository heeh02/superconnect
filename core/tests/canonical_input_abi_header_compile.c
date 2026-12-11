#include "superconnect_core.h"

#include <stddef.h>

#if defined(__cplusplus)
#define SC_STATIC_ASSERT(condition, message) static_assert(condition, message)
#else
#define SC_STATIC_ASSERT(condition, message) _Static_assert(condition, message)
#endif

SC_STATIC_ASSERT(SC_INPUT_RECORD_V1_SIZE == 44, "canonical input record size");
SC_STATIC_ASSERT(
    SC_INPUT_SEQUENCED_RECORD_V1_SIZE == 52,
    "canonical sequenced input record size"
);
SC_STATIC_ASSERT(sizeof(ScInputEventV1) == 56, "canonical input event ABI layout");
#if SC_CORE_ABI_IDENTITY_AVAILABLE_V1
SC_STATIC_ASSERT(SC_CORE_CANONICAL_ABI_ID_V1 != 0, "canonical core ABI identity");
#endif

static ScStatus (*const canonical_input_encode_v1)(
    const ScInputEventV1*, uint8_t*, size_t, size_t*) = sc_input_encode_v1;
static ScStatus (*const canonical_input_decode_v1)(
    const uint8_t*, size_t, ScInputEventV1*) = sc_input_decode_v1;
static ScStatus (*const canonical_input_is_replaceable_v1)(
    const ScInputEventV1*, uint8_t*) = sc_input_is_replaceable_v1;
static ScStatus (*const sequenced_input_encode_v1)(
    const ScInputEventV1*, uint64_t, uint8_t*, size_t, size_t*) =
    sc_input_sequenced_encode_v1;
static ScStatus (*const sequenced_input_decode_v1)(
    const uint8_t*, size_t, ScInputEventV1*, uint64_t*) =
    sc_input_sequenced_decode_v1;
static uint64_t (*const canonical_abi_identity_v1)(void) = sc_core_abi_identity_v1;

int main(void) {
    return canonical_input_encode_v1 == NULL || canonical_input_decode_v1 == NULL
        || canonical_input_is_replaceable_v1 == NULL
        || sequenced_input_encode_v1 == NULL || sequenced_input_decode_v1 == NULL
        || canonical_abi_identity_v1 == NULL;
}
