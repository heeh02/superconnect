#include "CoreSecureConnectionActiveBridge.h"

#include "superconnect_core.h"

extern "C" std::uint32_t sc_harmony_secure_connection_active_marker_v1() {
    ScSecureConnectionConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.session.struct_size = sizeof(config.session);
    config.session.api_version = SC_API_VERSION_V1;
    config.session.generation = 1;
    config.session.first_operation_id = 1;
    config.session.local_enrollment_key = 1;
    config.session.side = SC_SESSION_SIDE_RESPONDER;
    config.session.media_role = SC_SESSION_MEDIA_ROLE_RECEIVER;
    config.session.origin = SC_SESSION_ORIGIN_TRUSTED_LOCAL;
    config.session.local_identity.length = 1;
    config.session.local_identity.bytes[0] = 'h';
    ScSecureConnectionV1* connection = nullptr;
    if (sc_secure_connection_new_v1(&config, &connection) != SC_OK || connection == nullptr) {
        return 0;
    }
    ScSessionEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = SC_SESSION_EVENT_START;
    event.presence = SC_SESSION_FIELD_GENERATION;
    event.generation = 1;
    ScSecureConnectionEffectV1 effect{};
    effect.struct_size = sizeof(effect);
    effect.api_version = SC_API_VERSION_V1;
    ScSecureConnectionSnapshotV1 snapshot{};
    snapshot.struct_size = sizeof(snapshot);
    snapshot.api_version = SC_API_VERSION_V1;
    const bool valid = sc_secure_connection_apply_session_v1(connection, &event) == SC_OK &&
        sc_secure_connection_pop_effect_v1(connection, &effect) == SC_OK &&
        effect.type == SC_SECURE_CONNECTION_EFFECT_SESSION_V1 &&
        sc_secure_connection_snapshot_v1(connection, &snapshot) == SC_OK &&
        snapshot.session_phase == SC_SESSION_PHASE_TRANSPORT && snapshot.invariants_hold == 1;
    const ScStatus closed = sc_secure_connection_free_v1(connection);
    return valid && closed == SC_OK ? sc_core_abi_version_v1() : 0;
}
