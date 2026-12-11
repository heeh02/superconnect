#ifndef SUPERCONNECT_IPAD_CORE_FFI_H
#define SUPERCONNECT_IPAD_CORE_FFI_H

#include "../../../../commercial/include/superconnect_commercial.h"

/* Thin Apple module boundary; the canonical declarations stay in core/include. */
#include "../../../../core/include/superconnect_core.h"

/* Keep Swift bound to the generated target/variant-qualified ABI identity. */
static inline uint64_t sc_ipados_expected_core_abi_identity_v1(void) {
#if SC_CORE_ABI_IDENTITY_AVAILABLE_V1
    return SC_CORE_CANONICAL_ABI_ID_V1;
#else
    return UINT64_C(0);
#endif
}

/* Swift cannot import the Core bit macros directly; this keeps their exact values in the
   platform-local bridge without copying the collaboration-intent bit layout into Swift. */
static inline uint64_t sc_ipados_collaboration_intent_bit_v1(uint8_t axis, uint8_t value) {
    switch (axis) {
        case SC_COLLABORATION_INTENT_AXIS_LOCAL_ROLE:
            switch (value) {
                case SC_COLLABORATION_INTENT_ROLE_SOURCE:
                    return SC_COLLABORATION_INTENT_BIT_ROLE_SOURCE;
                case SC_COLLABORATION_INTENT_ROLE_SINK:
                    return SC_COLLABORATION_INTENT_BIT_ROLE_SINK;
                case SC_COLLABORATION_INTENT_ROLE_RELAY:
                    return SC_COLLABORATION_INTENT_BIT_ROLE_RELAY;
                default: return 0;
            }
        case SC_COLLABORATION_INTENT_AXIS_SOURCE_TOPOLOGY:
            switch (value) {
                case SC_COLLABORATION_INTENT_SOURCE_EXTEND:
                    return SC_COLLABORATION_INTENT_BIT_SOURCE_EXTEND;
                case SC_COLLABORATION_INTENT_SOURCE_MIRROR:
                    return SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR;
                case SC_COLLABORATION_INTENT_SOURCE_PRIMARY:
                    return SC_COLLABORATION_INTENT_BIT_SOURCE_PRIMARY;
                case SC_COLLABORATION_INTENT_SOURCE_APPLICATION:
                    return SC_COLLABORATION_INTENT_BIT_SOURCE_APPLICATION;
                default: return 0;
            }
        case SC_COLLABORATION_INTENT_AXIS_SINK_PRESENTATION:
            return value == SC_COLLABORATION_INTENT_SINK_WINDOWED
                ? SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED
                : value == SC_COLLABORATION_INTENT_SINK_FULLSCREEN
                    ? SC_COLLABORATION_INTENT_BIT_SINK_FULLSCREEN
                    : value == SC_COLLABORATION_INTENT_SINK_PICTURE_IN_PICTURE
                        ? SC_COLLABORATION_INTENT_BIT_SINK_PICTURE_IN_PICTURE : 0;
        case SC_COLLABORATION_INTENT_AXIS_INPUT_POLICY:
            return value == SC_COLLABORATION_INTENT_INPUT_VIEW_ONLY
                ? SC_COLLABORATION_INTENT_BIT_INPUT_VIEW_ONLY
                : value == SC_COLLABORATION_INTENT_INPUT_REMOTE_CONTROL
                    ? SC_COLLABORATION_INTENT_BIT_INPUT_REMOTE_CONTROL
                    : value == SC_COLLABORATION_INTENT_INPUT_REQUEST_CONTROL
                        ? SC_COLLABORATION_INTENT_BIT_INPUT_REQUEST_CONTROL : 0;
        case SC_COLLABORATION_INTENT_AXIS_TRANSPORT_PREFERENCE:
            return value == SC_COLLABORATION_INTENT_TRANSPORT_RELIABLE
                ? SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE
                : value == SC_COLLABORATION_INTENT_TRANSPORT_LOWEST_LATENCY
                    ? SC_COLLABORATION_INTENT_BIT_TRANSPORT_LOWEST_LATENCY
                    : value == SC_COLLABORATION_INTENT_TRANSPORT_AUTOMATIC
                        ? SC_COLLABORATION_INTENT_BIT_TRANSPORT_AUTOMATIC : 0;
        case SC_COLLABORATION_INTENT_AXIS_TOPOLOGY:
            return value == SC_COLLABORATION_INTENT_TOPOLOGY_DIRECT
                ? SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT
                : value == SC_COLLABORATION_INTENT_TOPOLOGY_LOCAL_MULTI_PEER
                    ? SC_COLLABORATION_INTENT_BIT_TOPOLOGY_LOCAL_MULTI_PEER
                    : value == SC_COLLABORATION_INTENT_TOPOLOGY_RELAYED
                        ? SC_COLLABORATION_INTENT_BIT_TOPOLOGY_RELAYED : 0;
        default: return 0;
    }
}

#endif /* SUPERCONNECT_IPAD_CORE_FFI_H */
