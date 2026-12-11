#include "SuperconnectCoreFFI.h"
#include <string.h>

uint32_t sc_mac_rust_wire_active_marker(void) {
    return sc_core_abi_version_v1();
}

uint32_t sc_mac_rust_auth_active_marker(void) {
    const ScStatus expected = SC_INVALID_ARGUMENT;
    if (sc_auth_peer_id_validate_v1(NULL) != expected ||
        sc_auth_proof_create_v1(NULL, NULL) != expected ||
        sc_auth_proof_verify_v1(NULL) != expected ||
        sc_auth_p256_public_from_private_v1(NULL, NULL) != expected ||
        sc_auth_pair_key_derive_v1(NULL, NULL) != expected ||
        sc_auth_pair_secret_seal_v1(NULL, NULL) != expected ||
        sc_auth_pair_secret_open_v1(NULL, NULL) != expected) {
        return 0;
    }
    return sc_core_abi_version_v1();
}

uint32_t sc_mac_rust_input_ownership_active_marker(void) {
    ScInputOwnershipConfigV1 config = {
        .struct_size = sizeof(ScInputOwnershipConfigV1),
        .api_version = SC_API_VERSION_V1,
        .first_action_id = 1,
        .reserved = 0,
    };
    ScInputOwnershipV1* ownership = NULL;
    if (sc_input_ownership_new_v1(&config, &ownership) != SC_OK || ownership == NULL) {
        return 0;
    }
    if (sc_input_ownership_free_v1(ownership) != SC_OK) {
        return 0;
    }
    return sc_core_abi_version_v1();
}

uint32_t sc_mac_rust_source_lifecycle_active_marker(void) {
    ScSourceLifecycleConfigV1 config = {
        .struct_size = sizeof(ScSourceLifecycleConfigV1),
        .api_version = SC_API_VERSION_V1,
        .first_generation = 1,
        .reserved = 0,
    };
    ScSourceLifecycleV1* lifecycle = NULL;
    if (sc_source_lifecycle_new_v1(&config, &lifecycle) != SC_OK || lifecycle == NULL) {
        return 0;
    }
    ScSourceLifecycleEventV1 event = {
        .struct_size = sizeof(ScSourceLifecycleEventV1),
        .api_version = SC_API_VERSION_V1,
        .type = SC_SOURCE_LIFECYCLE_EVENT_START_REQUESTED,
    };
    ScSourceLifecycleEffectV1 effect = {0};
    ScSourceLifecycleSnapshotV1 snapshot = {
        .struct_size = sizeof(ScSourceLifecycleSnapshotV1),
        .api_version = SC_API_VERSION_V1,
    };
    uint32_t count = 0;
    uint32_t accepted = 0;
    if (sc_source_lifecycle_apply_v1(
            lifecycle, &event, &effect, SC_SOURCE_LIFECYCLE_MAX_EFFECTS, &count) != SC_OK ||
        count != 1 || effect.type != SC_SOURCE_LIFECYCLE_EFFECT_START_DRIVERS ||
        effect.generation != 1 ||
        sc_source_lifecycle_accepts_callback_v1(lifecycle, 1, &accepted) != SC_OK ||
        accepted != 1 || sc_source_lifecycle_snapshot_v1(lifecycle, &snapshot) != SC_OK ||
        snapshot.phase != SC_SOURCE_LIFECYCLE_PHASE_RUNNING) {
        (void)sc_source_lifecycle_free_v1(lifecycle);
        return 0;
    }
    if (sc_source_lifecycle_free_v1(lifecycle) != SC_OK) {
        return 0;
    }
    return sc_core_abi_version_v1();
}

uint32_t sc_mac_rust_session_active_marker(void) {
    ScSessionConfigV1 config = {
        .struct_size = sizeof(ScSessionConfigV1),
        .api_version = SC_API_VERSION_V1,
        .generation = 1,
        .first_operation_id = 1,
        .local_enrollment_key = 1,
        .side = SC_SESSION_SIDE_INITIATOR,
        .media_role = SC_SESSION_MEDIA_ROLE_HOST,
        .origin = SC_SESSION_ORIGIN_TRUSTED_LOCAL,
        .local_identity = {.length = 1, .bytes = {'m'}},
    };
    ScSessionV1* session = NULL;
    if (sc_session_new_v1(&config, &session) != SC_OK || session == NULL) {
        return 0;
    }
    ScSessionEventV1 event = {
        .struct_size = sizeof(ScSessionEventV1),
        .api_version = SC_API_VERSION_V1,
        .type = SC_SESSION_EVENT_START,
        .presence = SC_SESSION_FIELD_GENERATION,
        .generation = config.generation,
    };
    ScSessionEffectV1 effects[SC_SESSION_MAX_EFFECTS_V1] = {0};
    uint32_t written = 0;
    uint32_t needed = 0;
    ScSessionSnapshotV1 snapshot = {
        .struct_size = sizeof(ScSessionSnapshotV1),
        .api_version = SC_API_VERSION_V1,
    };
    if (sc_session_apply_v1(session, &event, effects, SC_SESSION_MAX_EFFECTS_V1,
                            &written, &needed) != SC_OK ||
        written == 0 || needed != SC_SESSION_MAX_EFFECTS_V1 ||
        sc_session_snapshot_v1(session, &snapshot) != SC_OK ||
        snapshot.phase != SC_SESSION_PHASE_TRANSPORT) {
        (void)sc_session_free_v1(session);
        return 0;
    }
    if (sc_session_free_v1(session) != SC_OK) {
        return 0;
    }
    return sc_core_abi_version_v1();
}

uint32_t sc_mac_rust_secure_connection_active_marker(void) {
    ScSecureConnectionConfigV1 config = {
        .struct_size = sizeof(ScSecureConnectionConfigV1),
        .api_version = SC_API_VERSION_V1,
        .session = {
            .struct_size = sizeof(ScSessionConfigV1),
            .api_version = SC_API_VERSION_V1,
            .generation = 1,
            .first_operation_id = 1,
            .local_enrollment_key = 1,
            .side = SC_SESSION_SIDE_INITIATOR,
            .media_role = SC_SESSION_MEDIA_ROLE_HOST,
            .origin = SC_SESSION_ORIGIN_TRUSTED_LOCAL,
            .local_identity = {.length = 1, .bytes = {'m'}},
        },
    };
    ScSecureConnectionV1* connection = NULL;
    if (sc_secure_connection_new_v1(&config, &connection) != SC_OK || connection == NULL) {
        return 0;
    }
    ScSessionEventV1 event = {
        .struct_size = sizeof(ScSessionEventV1),
        .api_version = SC_API_VERSION_V1,
        .type = SC_SESSION_EVENT_START,
        .presence = SC_SESSION_FIELD_GENERATION,
        .generation = config.session.generation,
    };
    ScSecureConnectionEffectV1 effect = {
        .struct_size = sizeof(ScSecureConnectionEffectV1),
        .api_version = SC_API_VERSION_V1,
    };
    ScSecureConnectionSnapshotV1 snapshot = {
        .struct_size = sizeof(ScSecureConnectionSnapshotV1),
        .api_version = SC_API_VERSION_V1,
    };
    if (sc_secure_connection_apply_session_v1(connection, &event) != SC_OK ||
        sc_secure_connection_pop_effect_v1(connection, &effect) != SC_OK ||
        effect.type != SC_SECURE_CONNECTION_EFFECT_SESSION_V1 ||
        sc_secure_connection_snapshot_v1(connection, &snapshot) != SC_OK ||
        snapshot.session_phase != SC_SESSION_PHASE_TRANSPORT || snapshot.invariants_hold != 1) {
        (void)sc_secure_connection_free_v1(connection);
        return 0;
    }
    if (sc_secure_connection_free_v1(connection) != SC_OK) {
        return 0;
    }
    return sc_core_abi_version_v1();
}

uint32_t sc_mac_rust_capability_active_marker(void) {
    ScCapabilityConfigV1 config = {
        .struct_size = sizeof(ScCapabilityConfigV1),
        .api_version = SC_API_VERSION_V1,
        .generation = 1,
        .authorized_capabilities = SC_CAPABILITY_BIT_MEDIA_HOST |
            SC_CAPABILITY_BIT_PROJECTION_EXTEND | SC_CAPABILITY_BIT_TRANSPORT_TCP,
        .side = SC_CAPABILITY_SIDE_OFFERER,
        .local_role = SC_CAPABILITY_ROLE_HOST,
        .desired_peer_role = SC_CAPABILITY_ROLE_RECEIVER,
        .projection = SC_CAPABILITY_PROJECTION_EXTEND,
        .transport = SC_CAPABILITY_TRANSPORT_TCP,
    };
    ScCapabilityNegotiationV1* negotiation = NULL;
    if (sc_capability_negotiation_new_v1(&config, &negotiation) != SC_OK ||
        negotiation == NULL) {
        return 0;
    }
    ScCapabilityEventV1 event = {
        .struct_size = sizeof(ScCapabilityEventV1),
        .api_version = SC_API_VERSION_V1,
        .generation = config.generation,
        .event_type = SC_CAPABILITY_EVENT_PEER_HELLO,
    };
    ScCapabilityEffectV1 effects[SC_CAPABILITY_MAX_EFFECTS_V1] = {0};
    size_t count = 0;
    ScCapabilitySnapshotV1 snapshot = {
        .struct_size = sizeof(ScCapabilitySnapshotV1),
        .api_version = SC_API_VERSION_V1,
    };
    if (sc_capability_negotiation_apply_v1(
            negotiation, &event, effects, SC_CAPABILITY_MAX_EFFECTS_V1, &count) != SC_OK ||
        count != 2 || sc_capability_negotiation_snapshot_v1(negotiation, &snapshot) != SC_OK ||
        snapshot.has_binding != 1) {
        (void)sc_capability_negotiation_free_v1(negotiation);
        return 0;
    }
    if (sc_capability_negotiation_free_v1(negotiation) != SC_OK) {
        return 0;
    }
    return sc_core_abi_version_v1();
}

uint32_t sc_mac_rust_connection_recovery_active_marker(void) {
    ScConnectionRecoveryConfigV1 config = {
        .struct_size = sizeof(ScConnectionRecoveryConfigV1),
        .api_version = SC_API_VERSION_V1,
        .retry_delay_count = 1,
        .recovery_window_ms = 1000,
        .first_request_id = 1,
        .retry_delays_ms = {250},
    };
    ScConnectionRecoveryV1* recovery = NULL;
    if (sc_connection_recovery_new_v1(&config, &recovery) != SC_OK || recovery == NULL) {
        return 0;
    }
    ScConnectionRecoveryEventV1 event = {
        .struct_size = sizeof(ScConnectionRecoveryEventV1),
        .api_version = SC_API_VERSION_V1,
        .type = SC_CONNECTION_EVENT_START,
    };
    ScConnectionRecoveryEffectV1 effects[SC_CONNECTION_MAX_EFFECTS] = {0};
    uint32_t count = 0;
    if (sc_connection_recovery_apply_v1(
            recovery, &event, effects, SC_CONNECTION_MAX_EFFECTS, &count) != SC_OK ||
        count == 0) {
        (void)sc_connection_recovery_free_v1(recovery);
        return 0;
    }
    if (sc_connection_recovery_free_v1(recovery) != SC_OK) {
        return 0;
    }
    return sc_core_abi_version_v1();
}

uint32_t sc_mac_rust_media_ledger_active_marker(void) {
    ScMediaLedgerConfigV1 config = {
        .struct_size = sizeof(ScMediaLedgerConfigV1),
        .api_version = SC_API_VERSION_V1,
        .max_pending = 2,
        .stream_generation = 1,
        .first_token = 1,
    };
    ScMediaLedgerV1* ledger = NULL;
    if (sc_media_ledger_new_v1(&config, &ledger) != SC_OK || ledger == NULL) {
        return 0;
    }
    ScMediaLedgerEventV1 encoded = {
        .struct_size = sizeof(ScMediaLedgerEventV1),
        .api_version = SC_API_VERSION_V1,
        .type = SC_MEDIA_LEDGER_EVENT_ENCODED,
        .stream_generation = 1,
        .source_frame_id = 1,
        .encoded_bytes = 1,
        .encoded_at = 1,
    };
    ScMediaLedgerOutcomeV1 outcome = {
        .struct_size = sizeof(ScMediaLedgerOutcomeV1),
        .api_version = SC_API_VERSION_V1,
    };
    if (sc_media_ledger_apply_v1(ledger, &encoded, &outcome) != SC_OK ||
        outcome.type != SC_MEDIA_LEDGER_OUTCOME_ENCODED_PENDING || outcome.token == 0) {
        (void)sc_media_ledger_free_v1(ledger);
        return 0;
    }
    ScMediaLedgerPendingFactV1 fact = {
        .struct_size = sizeof(ScMediaLedgerPendingFactV1),
        .api_version = SC_API_VERSION_V1,
    };
    if (sc_media_ledger_pending_fact_v1(ledger, outcome.token, &fact) != SC_OK ||
        fact.source_frame_id != 1) {
        (void)sc_media_ledger_free_v1(ledger);
        return 0;
    }
    ScMediaLedgerEventV1 terminal = {
        .struct_size = sizeof(ScMediaLedgerEventV1),
        .api_version = SC_API_VERSION_V1,
        .type = SC_MEDIA_LEDGER_EVENT_TERMINAL,
        .terminal = SC_MEDIA_LEDGER_TERMINAL_RELIABLE_SUBMITTED,
        .stream_generation = 1,
        .token = outcome.token,
    };
    outcome = (ScMediaLedgerOutcomeV1) {
        .struct_size = sizeof(ScMediaLedgerOutcomeV1),
        .api_version = SC_API_VERSION_V1,
    };
    ScMediaLedgerSnapshotV1 snapshot = {
        .struct_size = sizeof(ScMediaLedgerSnapshotV1),
        .api_version = SC_API_VERSION_V1,
    };
    uint64_t policy_drops = UINT64_MAX;
    if (sc_media_ledger_apply_v1(ledger, &terminal, &outcome) != SC_OK ||
        outcome.type != SC_MEDIA_LEDGER_OUTCOME_TERMINAL_RECORDED ||
        sc_media_ledger_snapshot_v1(ledger, &snapshot) != SC_OK ||
        snapshot.encoded != 1 || snapshot.reliable_submitted != 1 || snapshot.pending != 0 ||
        sc_media_ledger_dropped_for_v1(ledger, SC_MEDIA_LEDGER_DROP_POLICY,
                                       &policy_drops) != SC_OK || policy_drops != 0) {
        (void)sc_media_ledger_free_v1(ledger);
        return 0;
    }
    if (sc_media_ledger_free_v1(ledger) != SC_OK) {
        return 0;
    }
    return sc_core_abi_version_v1();
}

uint32_t sc_mac_rust_media_recovery_active_marker(void) {
    ScMediaRecoveryConfigV1 config = {
        .struct_size = sizeof(ScMediaRecoveryConfigV1),
        .api_version = SC_API_VERSION_V1,
        .barrier = SC_MEDIA_RECOVERY_BARRIER_RECEIVER_OUTPUT,
        .max_attempts = 3,
        .stream_generation = 1,
        .first_recovery_id = 1,
        .first_timer_id = 1,
    };
    ScMediaRecoveryV1* recovery = NULL;
    if (sc_media_recovery_new_v1(&config, &recovery) != SC_OK || recovery == NULL) return 0;
    ScMediaRecoveryEventV1 event = {
        .struct_size = sizeof(ScMediaRecoveryEventV1),
        .api_version = SC_API_VERSION_V1,
        .type = SC_MEDIA_RECOVERY_EVENT_LOSS_DETECTED,
        .generation = 1,
    };
    ScMediaRecoveryEffectV1 effects[SC_MEDIA_RECOVERY_MAX_EFFECTS] = {0};
    uint32_t count = 0;
    const ScStatus applied = sc_media_recovery_apply_v1(
        recovery, &event, effects, SC_MEDIA_RECOVERY_MAX_EFFECTS, &count);
    const ScStatus freed = sc_media_recovery_free_v1(recovery);
    if (applied != SC_OK || count != 3 ||
        effects[0].type != SC_MEDIA_RECOVERY_EFFECT_PAUSE_AUXILIARY || freed != SC_OK) return 0;
    return sc_core_abi_version_v1();
}

uint32_t sc_mac_rust_listener_lifecycle_active_marker(void) {
    ScListenerLifecycleConfigV1 config = {
        .struct_size = sizeof(ScListenerLifecycleConfigV1),
        .api_version = SC_API_VERSION_V1,
        .wired_enabled = 0,
        .retry_delay_count = 1,
        .first_operation_id = 1,
        .retry_delays_ms = {10},
    };
    ScListenerLifecycleV1* lifecycle = NULL;
    if (sc_listener_lifecycle_new_v1(&config, &lifecycle) != SC_OK || lifecycle == NULL) return 0;
    ScListenerLifecycleEventV1 event = {
        .struct_size = sizeof(ScListenerLifecycleEventV1),
        .api_version = SC_API_VERSION_V1,
        .type = SC_LISTENER_EVENT_APP_STARTED,
    };
    ScListenerLifecycleEffectV1 effects[SC_LISTENER_MAX_EFFECTS] = {0};
    uint32_t count = 0;
    ScListenerLifecycleSnapshotV1 snapshot = {
        .struct_size = sizeof(ScListenerLifecycleSnapshotV1),
        .api_version = SC_API_VERSION_V1,
    };
    const ScStatus applied = sc_listener_lifecycle_apply_v1(
        lifecycle, &event, effects, SC_LISTENER_MAX_EFFECTS, &count);
    const ScStatus snapped = sc_listener_lifecycle_snapshot_v1(lifecycle, &snapshot);
    const ScStatus freed = sc_listener_lifecycle_free_v1(lifecycle);
    if (applied != SC_OK || count != 2 || snapped != SC_OK || snapshot.running != 1 ||
        freed != SC_OK) return 0;
    return sc_core_abi_version_v1();
}

uint32_t sc_mac_rust_admission_active_marker(void) {
    ScAdmissionConfigV1 config = {
        .struct_size = sizeof(ScAdmissionConfigV1),
        .api_version = SC_API_VERSION_V1,
        .max_pending = 1,
    };
    ScAdmissionV1* admission = NULL;
    if (sc_admission_new_v1(&config, &admission) != SC_OK || admission == NULL) return 0;
    ScAdmissionEventV1 event = {
        .struct_size = sizeof(ScAdmissionEventV1),
        .api_version = SC_API_VERSION_V1,
        .kind = SC_ADMISSION_EVENT_ACCEPTED,
        .owner = 1,
    };
    ScAdmissionEffectV1 effects[2] = {0};
    size_t written = 0;
    size_t needed = 0;
    ScAdmissionSnapshotV1 snapshot = {
        .struct_size = sizeof(ScAdmissionSnapshotV1),
        .api_version = SC_API_VERSION_V1,
    };
    const ScStatus applied = sc_admission_apply_v1(
        admission, &event, effects, 2, sizeof(ScAdmissionEffectV1), &written, &needed);
    const ScStatus snapped = sc_admission_snapshot_v1(admission, &snapshot);
    const ScStatus freed = sc_admission_free_v1(admission);
    if (applied != SC_OK || written != 1 || needed != 1 ||
        effects[0].kind != SC_ADMISSION_EFFECT_ARM_TIMER || snapped != SC_OK ||
        snapshot.pending_count != 1 || freed != SC_OK) return 0;
    return sc_core_abi_version_v1();
}

uint32_t sc_mac_rust_receiver_progress_active_marker(void) {
    ScReceiverProgressConfigV1 config = {
        .struct_size = sizeof(ScReceiverProgressConfigV1),
        .api_version = SC_API_VERSION_V1,
        .max_tracked_frames = 1,
        .session_generation = 1,
        .started_at_us = 1,
    };
    ScReceiverProgressV1* progress = NULL;
    if (sc_receiver_progress_new_v1(&config, &progress) != SC_OK || progress == NULL) {
        return 0;
    }
    ScReceiverProgressEventV1 event = {
        .struct_size = sizeof(ScReceiverProgressEventV1),
        .api_version = SC_API_VERSION_V1,
        .type = SC_RECEIVER_PROGRESS_EVENT_RECEIVER_COMPLETE,
        .anchor = 1,
        .session_generation = 1,
        .source_frame_id = 1,
        .observed_at_us = 2,
    };
    ScReceiverProgressEffectV1 effect = {
        .struct_size = sizeof(ScReceiverProgressEffectV1),
        .api_version = SC_API_VERSION_V1,
    };
    ScReceiverProgressSnapshotV1 snapshot = {
        .struct_size = sizeof(ScReceiverProgressSnapshotV1),
        .api_version = SC_API_VERSION_V1,
    };
    const ScStatus applied = sc_receiver_progress_apply_v1(progress, &event, &effect);
    const ScStatus snapshotted = sc_receiver_progress_snapshot_v1(progress, 2, &snapshot);
    const ScStatus freed = sc_receiver_progress_free_v1(progress);
    if (applied != SC_OK || snapshotted != SC_OK || freed != SC_OK ||
        effect.type != SC_RECEIVER_PROGRESS_EFFECT_STAGE_RECORDED ||
        snapshot.stage_counts[0] != 1 || snapshot.stage_counts[4] != 0) {
        return 0;
    }
    return sc_core_abi_version_v1();
}

void sc_mac_auth_zeroize(void* bytes, size_t length) {
    volatile unsigned char* cursor = (volatile unsigned char*)bytes;
    while (cursor != NULL && length != 0) {
        *cursor++ = 0;
        --length;
    }
}
