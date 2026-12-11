#include "superconnect_record_v1.h"

#include <stddef.h>

#if defined(__cplusplus)
#define SC_RECORD_STATIC_ASSERT(condition, message) static_assert(condition, message)
#else
#define SC_RECORD_STATIC_ASSERT(condition, message) _Static_assert(condition, message)
#endif

SC_RECORD_STATIC_ASSERT(sizeof(ScRecordConfigV1) == 96, "record config size");
SC_RECORD_STATIC_ASSERT(sizeof(ScRecordContextRequestV1) == 344, "record context request size");
SC_RECORD_STATIC_ASSERT(sizeof(ScRecordContextV1) == 48, "record context size");
SC_RECORD_STATIC_ASSERT(offsetof(ScRecordConfigV1, pair_secret) == 8, "record secret offset");
SC_RECORD_STATIC_ASSERT(offsetof(ScRecordConfigV1, session_context) == 40, "record context offset");
SC_RECORD_STATIC_ASSERT(offsetof(ScRecordConfigV1, session_generation) == 72, "record generation offset");
SC_RECORD_STATIC_ASSERT(offsetof(ScRecordConfigV1, max_plaintext_bytes) == 80, "record maximum offset");
SC_RECORD_STATIC_ASSERT(offsetof(ScRecordConfigV1, direction) == 88, "record direction offset");
SC_RECORD_STATIC_ASSERT(SC_RECORD_OVERHEAD_BYTES == 48, "record overhead");
SC_RECORD_STATIC_ASSERT(SC_AUTHENTICATION_FAILED == 100, "shared authentication status");

static ScStatus (*const context_derive)(
    const ScRecordContextRequestV1*, ScRecordContextV1*) = sc_record_context_derive_v1;

static ScStatus (*const sealer_new)(const ScRecordConfigV1*, ScRecordSealerV1**) =
    sc_record_sealer_new_v1;
static ScStatus (*const sealer_free)(ScRecordSealerV1*) = sc_record_sealer_free_v1;
static ScStatus (*const opener_new)(const ScRecordConfigV1*, ScRecordOpenerV1**) =
    sc_record_opener_new_v1;
static ScStatus (*const opener_free)(ScRecordOpenerV1*) = sc_record_opener_free_v1;
static ScStatus (*const seal_record)(
    ScRecordSealerV1*, uint8_t, uint8_t, const uint8_t*, size_t, uint8_t*, size_t, size_t*) =
    sc_record_seal_v1;
static ScStatus (*const open_record)(
    ScRecordOpenerV1*, uint8_t, const uint8_t*, size_t, uint8_t*, uint8_t*, size_t, size_t*) =
    sc_record_open_v1;

int main(void) {
    return context_derive == NULL || sealer_new == NULL || sealer_free == NULL || opener_new == NULL
        || opener_free == NULL || seal_record == NULL || open_record == NULL;
}
