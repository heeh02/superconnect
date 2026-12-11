#include "superconnect_core.h"

/*
 * This deliberately restates the conflicting A-line declarations. The
 * canonical header must reject both declarations as incompatible rather than
 * allowing a same-name/different-calling-convention archive to be paired.
 */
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

uint8_t sc_input_encode_v1(
    const ScInputEvent* event,
    uint64_t sequence,
    uint8_t* output,
    size_t output_length
);
uint8_t sc_input_decode_v1(
    const uint8_t* bytes,
    size_t length,
    ScInputEvent* output,
    uint64_t* sequence
);

int main(void) {
    return 0;
}
