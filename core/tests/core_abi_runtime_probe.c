#include "superconnect_core.h"

#include <stddef.h>
#include <string.h>

static ScInputEventV1 input_event(void) {
    ScInputEventV1 event;
    memset(&event, 0, sizeof(event));
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = 2;
    event.tool = 2;
    event.buttons = 3;
    event.flags = 5;
    event.timestamp_ms = UINT64_C(1234567890123);
    event.x = 0.5f;
    event.y = 0.25f;
    event.pressure = 0.75f;
    event.tilt_x = 10.0f;
    event.tilt_y = -20.0f;
    event.scroll_x = 3.5f;
    event.scroll_y = -7.25f;
    event.key_code = UINT16_C(0x1234);
    event.pointer_id = UINT16_C(0x5678);
    return event;
}

int main(void) {
    static const uint8_t expected[SC_INPUT_SEQUENCED_RECORD_V1_SIZE] = {
        0x02, 0x02, 0x03, 0x05, 0xcb, 0x04, 0xfb, 0x71, 0x1f, 0x01, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x3f, 0x00, 0x00, 0x80, 0x3e, 0x00, 0x00, 0x40, 0x3f,
        0x00, 0x00, 0x20, 0x41, 0x00, 0x00, 0xa0, 0xc1, 0x00, 0x00, 0x60, 0x40,
        0x00, 0x00, 0xe8, 0xc0, 0x34, 0x12, 0x78, 0x56,
        0x07, 0x06, 0x05, 0x04, 0x03, 0x02, 0x01, 0x00,
    };
    const uint64_t expected_sequence = UINT64_C(0x0001020304050607);
    ScInputEventV1 event = input_event();
    ScInputEventV1 replaceable_event = input_event();
    ScInputEventV1 decoded = input_event();
    uint8_t encoded[SC_INPUT_SEQUENCED_RECORD_V1_SIZE] = {0};
    uint8_t replaceable = UINT8_C(0xa5);
    uint64_t sequence = 0;
    size_t needed = 0;

    if (sc_core_abi_version_v1() != SC_API_VERSION_V1
        || sc_core_abi_identity_v1() != SC_CORE_CANONICAL_ABI_ID_V1) {
        return 10;
    }
    if (sc_input_encode_v1(&event, NULL, 0, &needed) != SC_BUFFER_TOO_SMALL
        || needed != SC_INPUT_RECORD_V1_SIZE) {
        return 11;
    }
    replaceable_event.type = 1;
    replaceable_event.buttons = 0;
    if (sc_input_is_replaceable_v1(&replaceable_event, &replaceable) != SC_OK
        || replaceable != 1) {
        return 14;
    }
    if (sc_input_sequenced_encode_v1(
            &event,
            expected_sequence,
            encoded,
            sizeof(encoded),
            &needed
        ) != SC_OK
        || needed != sizeof(encoded)
        || memcmp(encoded, expected, sizeof(encoded)) != 0) {
        return 12;
    }
    if (sc_input_sequenced_decode_v1(
            encoded,
            sizeof(encoded),
            &decoded,
            &sequence
        ) != SC_OK
        || sequence != expected_sequence
        || decoded.type != event.type
        || decoded.tool != event.tool
        || decoded.timestamp_ms != event.timestamp_ms
        || decoded.key_code != event.key_code
        || decoded.pointer_id != event.pointer_id) {
        return 13;
    }
    return 0;
}
