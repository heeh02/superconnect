use std::mem::{align_of, offset_of, size_of};
use std::ptr;

use superconnect_core::*;

const GENERATION: u64 = 91;

struct Handle(*mut ScCapabilityIntentNegotiationV2);

impl Handle {
    fn new(config: &ScCapabilityIntentConfigV2) -> Result<Self, ScStatus> {
        let mut raw = ptr::null_mut();
        let status = unsafe { sc_capability_intent_negotiation_new_v2(config, &mut raw) };
        if status == SC_OK {
            Ok(Self(raw))
        } else {
            Err(status)
        }
    }
}

impl Drop for Handle {
    fn drop(&mut self) {
        assert_eq!(
            unsafe { sc_capability_intent_negotiation_free_v2(self.0) },
            SC_OK
        );
    }
}

fn all_capabilities() -> u64 {
    SC_COLLABORATION_INTENT_BIT_ROLE_SOURCE
        | SC_COLLABORATION_INTENT_BIT_ROLE_SINK
        | SC_COLLABORATION_INTENT_BIT_ROLE_RELAY
        | SC_COLLABORATION_INTENT_BIT_SOURCE_EXTEND
        | SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR
        | SC_COLLABORATION_INTENT_BIT_SOURCE_PRIMARY
        | SC_COLLABORATION_INTENT_BIT_SOURCE_APPLICATION
        | SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED
        | SC_COLLABORATION_INTENT_BIT_SINK_FULLSCREEN
        | SC_COLLABORATION_INTENT_BIT_SINK_PICTURE_IN_PICTURE
        | SC_COLLABORATION_INTENT_BIT_INPUT_VIEW_ONLY
        | SC_COLLABORATION_INTENT_BIT_INPUT_REMOTE_CONTROL
        | SC_COLLABORATION_INTENT_BIT_INPUT_REQUEST_CONTROL
        | SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE
        | SC_COLLABORATION_INTENT_BIT_TRANSPORT_LOWEST_LATENCY
        | SC_COLLABORATION_INTENT_BIT_TRANSPORT_AUTOMATIC
        | SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT
        | SC_COLLABORATION_INTENT_BIT_TOPOLOGY_LOCAL_MULTI_PEER
        | SC_COLLABORATION_INTENT_BIT_TOPOLOGY_RELAYED
}

fn config(side: u8, local_role: u8, peer_role: u8) -> ScCapabilityIntentConfigV2 {
    ScCapabilityIntentConfigV2 {
        struct_size: size_of::<ScCapabilityIntentConfigV2>() as u32,
        api_version: SC_CAPABILITY_INTENT_API_VERSION_V2,
        generation: GENERATION,
        product_capabilities: all_capabilities(),
        peer_capabilities: all_capabilities(),
        side,
        desired_peer_role: peer_role,
        local_role,
        source_topology: SC_COLLABORATION_INTENT_SOURCE_APPLICATION,
        sink_presentation: SC_COLLABORATION_INTENT_SINK_FULLSCREEN,
        input_policy: SC_COLLABORATION_INTENT_INPUT_REQUEST_CONTROL,
        transport_preference: SC_COLLABORATION_INTENT_TRANSPORT_AUTOMATIC,
        topology: SC_COLLABORATION_INTENT_TOPOLOGY_LOCAL_MULTI_PEER,
        reserved: 0,
    }
}

fn hello(generation: u64) -> ScCapabilityIntentEventV2 {
    ScCapabilityIntentEventV2 {
        struct_size: size_of::<ScCapabilityIntentEventV2>() as u32,
        api_version: SC_CAPABILITY_INTENT_API_VERSION_V2,
        generation,
        negotiation_version: 2,
        event_type: SC_CAPABILITY_INTENT_EVENT_PEER_HELLO,
        has_negotiation_version: 1,
        ..ScCapabilityIntentEventV2::default()
    }
}

fn event_from_effect(
    effect: ScCapabilityIntentEffectV2,
    event_type: u8,
) -> ScCapabilityIntentEventV2 {
    ScCapabilityIntentEventV2 {
        struct_size: size_of::<ScCapabilityIntentEventV2>() as u32,
        api_version: SC_CAPABILITY_INTENT_API_VERSION_V2,
        generation: effect.generation,
        negotiation_version: effect.negotiation_version,
        event_type,
        has_negotiation_version: 1,
        offerer_role: effect.offerer_role,
        selector_role: effect.selector_role,
        projection: effect.projection,
        transport: effect.transport,
        local_role: effect.resolved_local_role,
        source_topology: effect.resolved_source_topology,
        sink_presentation: effect.resolved_sink_presentation,
        input_policy: effect.resolved_input_policy,
        transport_preference: effect.resolved_transport_preference,
        topology: effect.resolved_topology,
        ..ScCapabilityIntentEventV2::default()
    }
}

fn apply(
    handle: &mut Handle,
    event: &ScCapabilityIntentEventV2,
) -> (ScStatus, Vec<ScCapabilityIntentEffectV2>) {
    let mut output = [ScCapabilityIntentEffectV2::default(); SC_CAPABILITY_INTENT_MAX_EFFECTS_V2];
    let mut count = 0;
    let status = unsafe {
        sc_capability_intent_negotiation_apply_v2(
            handle.0,
            event,
            output.as_mut_ptr(),
            output.len(),
            &mut count,
        )
    };
    (status, output[..count.min(output.len())].to_vec())
}

#[test]
fn capability_intent_v2_ffi_layout_and_numeric_contract_are_fixed_width() {
    assert_eq!(size_of::<ScCapabilityIntentConfigV2>(), 48);
    assert_eq!(size_of::<ScCapabilityIntentEventV2>(), 40);
    assert_eq!(size_of::<ScCapabilityIntentEffectV2>(), 72);
    assert_eq!(size_of::<ScCapabilityIntentSnapshotV2>(), 64);
    assert_eq!(align_of::<ScCapabilityIntentConfigV2>(), 8);
    assert_eq!(offset_of!(ScCapabilityIntentConfigV2, generation), 8);
    assert_eq!(offset_of!(ScCapabilityIntentConfigV2, side), 32);
    assert_eq!(
        offset_of!(ScCapabilityIntentEventV2, negotiation_version),
        16
    );
    assert_eq!(offset_of!(ScCapabilityIntentEffectV2, effect_type), 38);
    assert_eq!(offset_of!(ScCapabilityIntentEffectV2, reserved2), 64);
    assert_eq!(offset_of!(ScCapabilityIntentSnapshotV2, reserved1), 56);
    assert_eq!(SC_CAPABILITY_INTENT_API_VERSION_V2, 2);
    assert_eq!(SC_CAPABILITY_INTENT_MAX_EFFECTS_V2, 3);
}

#[test]
fn pull_effects_complete_symmetric_v2_and_snapshot_every_intent_axis() {
    let mut offerer = Handle::new(&config(
        SC_CAPABILITY_INTENT_SIDE_OFFERER,
        SC_COLLABORATION_INTENT_ROLE_SOURCE,
        SC_COLLABORATION_INTENT_ROLE_SINK,
    ))
    .unwrap();
    let mut selector = Handle::new(&config(
        SC_CAPABILITY_INTENT_SIDE_SELECTOR,
        SC_COLLABORATION_INTENT_ROLE_SINK,
        SC_COLLABORATION_INTENT_ROLE_SOURCE,
    ))
    .unwrap();
    let (status, offered) = apply(&mut offerer, &hello(GENERATION));
    assert_eq!(status, SC_OK);
    assert_eq!(offered.len(), 1);
    assert_eq!(
        offered[0].effect_type,
        SC_CAPABILITY_INTENT_EFFECT_SEND_OFFER
    );
    assert_eq!(
        offered[0].resolved_source_topology,
        SC_COLLABORATION_INTENT_SOURCE_APPLICATION
    );
    assert_eq!(
        offered[0].resolved_sink_presentation,
        SC_COLLABORATION_INTENT_SINK_FULLSCREEN
    );
    assert_eq!(
        offered[0].resolved_input_policy,
        SC_COLLABORATION_INTENT_INPUT_REQUEST_CONTROL
    );
    assert_eq!(
        offered[0].resolved_transport_preference,
        SC_COLLABORATION_INTENT_TRANSPORT_LOWEST_LATENCY
    );
    assert_eq!(
        offered[0].resolved_topology,
        SC_COLLABORATION_INTENT_TOPOLOGY_LOCAL_MULTI_PEER
    );
    assert!(apply(&mut selector, &hello(GENERATION)).1.is_empty());
    let offer = event_from_effect(offered[0], SC_CAPABILITY_INTENT_EVENT_OFFER);
    let selected = apply(&mut selector, &offer).1;
    assert_eq!(
        selected[0].effect_type,
        SC_CAPABILITY_INTENT_EFFECT_SEND_SELECTION
    );
    let selection = event_from_effect(selected[0], SC_CAPABILITY_INTENT_EVENT_SELECTION);
    let terminal = apply(&mut offerer, &selection).1;
    assert_eq!(terminal.len(), 3);
    let commit = event_from_effect(terminal[0], SC_CAPABILITY_INTENT_EVENT_COMMIT);
    assert_eq!(apply(&mut selector, &commit).1.len(), 2);

    let mut snapshot = ScCapabilityIntentSnapshotV2 {
        struct_size: size_of::<ScCapabilityIntentSnapshotV2>() as u32,
        api_version: SC_CAPABILITY_INTENT_API_VERSION_V2,
        ..ScCapabilityIntentSnapshotV2::default()
    };
    assert_eq!(
        unsafe { sc_capability_intent_negotiation_snapshot_v2(offerer.0, &mut snapshot) },
        SC_OK
    );
    assert_eq!(snapshot.product_capabilities, all_capabilities());
    assert_eq!(snapshot.peer_capabilities, all_capabilities());
    assert_eq!(snapshot.has_binding, 1);
    assert_eq!(snapshot.binding_negotiated, 1);
    assert_eq!(
        snapshot.binding_local_role,
        SC_COLLABORATION_INTENT_ROLE_SOURCE
    );
    assert_eq!(
        snapshot.binding_source_topology,
        SC_COLLABORATION_INTENT_SOURCE_APPLICATION
    );
    assert_eq!(
        snapshot.binding_sink_presentation,
        SC_COLLABORATION_INTENT_SINK_FULLSCREEN
    );
    assert_eq!(
        snapshot.binding_input_policy,
        SC_COLLABORATION_INTENT_INPUT_REQUEST_CONTROL
    );
    assert_eq!(
        snapshot.binding_transport_preference,
        SC_COLLABORATION_INTENT_TRANSPORT_LOWEST_LATENCY
    );
    assert_eq!(
        snapshot.binding_topology,
        SC_COLLABORATION_INTENT_TOPOLOGY_LOCAL_MULTI_PEER
    );
    assert_eq!(
        snapshot.binding_peer_role,
        SC_COLLABORATION_INTENT_ROLE_SINK
    );
}

#[test]
fn short_capacity_is_non_mutating_and_reports_the_fixed_bound() {
    let mut handle = Handle::new(&config(
        SC_CAPABILITY_INTENT_SIDE_OFFERER,
        SC_COLLABORATION_INTENT_ROLE_SOURCE,
        SC_COLLABORATION_INTENT_ROLE_SINK,
    ))
    .unwrap();
    let event = hello(GENERATION);
    let mut output = [ScCapabilityIntentEffectV2::default(); 2];
    let mut count = 0;
    assert_eq!(
        unsafe {
            sc_capability_intent_negotiation_apply_v2(
                handle.0,
                &event,
                output.as_mut_ptr(),
                output.len(),
                &mut count,
            )
        },
        SC_BUFFER_TOO_SMALL
    );
    assert_eq!(count, SC_CAPABILITY_INTENT_MAX_EFFECTS_V2);
    let (status, effects) = apply(&mut handle, &event);
    assert_eq!(status, SC_OK);
    assert_eq!(
        effects[0].effect_type,
        SC_CAPABILITY_INTENT_EFFECT_SEND_OFFER
    );
}

#[test]
fn invalid_profiles_drafts_versions_and_reserved_fields_fail_before_allocation() {
    let valid = config(
        SC_CAPABILITY_INTENT_SIDE_OFFERER,
        SC_COLLABORATION_INTENT_ROLE_SOURCE,
        SC_COLLABORATION_INTENT_ROLE_SINK,
    );
    for invalid in [
        ScCapabilityIntentConfigV2 {
            generation: 0,
            ..valid
        },
        ScCapabilityIntentConfigV2 {
            struct_size: size_of::<ScCapabilityIntentConfigV2>() as u32 - 1,
            ..valid
        },
        ScCapabilityIntentConfigV2 {
            api_version: 1,
            ..valid
        },
        ScCapabilityIntentConfigV2 {
            reserved: 1,
            ..valid
        },
        ScCapabilityIntentConfigV2 { side: 0, ..valid },
        ScCapabilityIntentConfigV2 {
            desired_peer_role: 9,
            ..valid
        },
        ScCapabilityIntentConfigV2 {
            local_role: 9,
            ..valid
        },
        ScCapabilityIntentConfigV2 {
            source_topology: 9,
            ..valid
        },
        ScCapabilityIntentConfigV2 {
            topology: 9,
            ..valid
        },
        ScCapabilityIntentConfigV2 {
            product_capabilities: 1 << 63,
            ..valid
        },
        ScCapabilityIntentConfigV2 {
            peer_capabilities: 1 << 63,
            ..valid
        },
    ] {
        let mut output = ptr::dangling_mut::<ScCapabilityIntentNegotiationV2>();
        let status = unsafe { sc_capability_intent_negotiation_new_v2(&invalid, &mut output) };
        assert!(matches!(
            status,
            SC_INVALID_ARGUMENT | SC_UNSUPPORTED_VERSION
        ));
        assert!(output.is_null());
    }
}

#[test]
fn malformed_events_and_aliases_never_advance_the_handle() {
    let mut handle = Handle::new(&config(
        SC_CAPABILITY_INTENT_SIDE_OFFERER,
        SC_COLLABORATION_INTENT_ROLE_SOURCE,
        SC_COLLABORATION_INTENT_ROLE_SINK,
    ))
    .unwrap();
    let valid = hello(GENERATION);
    for invalid in [
        ScCapabilityIntentEventV2 {
            generation: 0,
            ..valid
        },
        ScCapabilityIntentEventV2 {
            struct_size: size_of::<ScCapabilityIntentEventV2>() as u32 - 1,
            ..valid
        },
        ScCapabilityIntentEventV2 {
            api_version: 1,
            ..valid
        },
        ScCapabilityIntentEventV2 {
            has_negotiation_version: 2,
            ..valid
        },
        ScCapabilityIntentEventV2 {
            offerer_role: 1,
            ..valid
        },
        ScCapabilityIntentEventV2 {
            reserved0: [1, 0],
            ..valid
        },
        ScCapabilityIntentEventV2 {
            reserved1: 1,
            ..valid
        },
    ] {
        let (status, effects) = apply(&mut handle, &invalid);
        assert!(matches!(
            status,
            SC_INVALID_ARGUMENT | SC_UNSUPPORTED_VERSION
        ));
        assert!(effects.is_empty());
    }
    let mut count = 0;
    assert_eq!(
        unsafe {
            sc_capability_intent_negotiation_apply_v2(
                handle.0,
                &valid,
                (&valid as *const ScCapabilityIntentEventV2)
                    .cast_mut()
                    .cast(),
                1,
                &mut count,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(apply(&mut handle, &valid).1.len(), 1);
}

#[test]
fn stale_generation_and_strict_redundant_fields_are_typed() {
    let mut offerer = Handle::new(&config(
        SC_CAPABILITY_INTENT_SIDE_OFFERER,
        SC_COLLABORATION_INTENT_ROLE_SOURCE,
        SC_COLLABORATION_INTENT_ROLE_SINK,
    ))
    .unwrap();
    let stale = apply(&mut offerer, &hello(GENERATION - 1)).1;
    assert_eq!(
        stale[0].reason,
        SC_CAPABILITY_INTENT_REASON_STALE_GENERATION
    );
    assert_eq!(stale[0].expected_generation, GENERATION);
    let offered = apply(&mut offerer, &hello(GENERATION)).1;

    let mut selector = Handle::new(&config(
        SC_CAPABILITY_INTENT_SIDE_SELECTOR,
        SC_COLLABORATION_INTENT_ROLE_SINK,
        SC_COLLABORATION_INTENT_ROLE_SOURCE,
    ))
    .unwrap();
    assert!(apply(&mut selector, &hello(GENERATION)).1.is_empty());
    let mut forged = event_from_effect(offered[0], SC_CAPABILITY_INTENT_EVENT_OFFER);
    forged.transport = SC_COLLABORATION_INTENT_TRANSPORT_RELIABLE;
    let fatal = apply(&mut selector, &forged).1;
    assert_eq!(
        fatal[0].reason,
        SC_CAPABILITY_INTENT_REASON_TRANSPORT_MISMATCH
    );
    assert_eq!(
        fatal[0].expected_transport,
        SC_COLLABORATION_INTENT_TRANSPORT_LOWEST_LATENCY
    );
    assert_eq!(
        fatal[0].received_transport,
        SC_COLLABORATION_INTENT_TRANSPORT_RELIABLE
    );
}

#[test]
fn null_misaligned_and_aliased_constructor_pointers_fail_closed() {
    assert_eq!(
        unsafe { sc_capability_intent_negotiation_free_v2(ptr::null_mut()) },
        SC_OK
    );
    let valid = config(
        SC_CAPABILITY_INTENT_SIDE_OFFERER,
        SC_COLLABORATION_INTENT_ROLE_SOURCE,
        SC_COLLABORATION_INTENT_ROLE_SINK,
    );
    let mut output = ptr::null_mut();
    assert_eq!(
        unsafe { sc_capability_intent_negotiation_new_v2(ptr::null(), &mut output) },
        SC_INVALID_ARGUMENT
    );
    let mut bytes = [0_u8; size_of::<ScCapabilityIntentConfigV2>() + 1];
    let misaligned = unsafe {
        bytes
            .as_mut_ptr()
            .add(1)
            .cast::<ScCapabilityIntentConfigV2>()
    };
    assert_eq!(
        unsafe { sc_capability_intent_negotiation_new_v2(misaligned, &mut output) },
        SC_INVALID_ARGUMENT
    );
    let aliased = (&valid as *const ScCapabilityIntentConfigV2)
        .cast_mut()
        .cast();
    assert_eq!(
        unsafe { sc_capability_intent_negotiation_new_v2(&valid, aliased) },
        SC_INVALID_ARGUMENT
    );
}
