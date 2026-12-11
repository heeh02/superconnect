use std::mem::{align_of, offset_of, size_of};
use std::ptr;

use superconnect_core::{
    sc_capability_negotiation_apply_v1, sc_capability_negotiation_free_v1,
    sc_capability_negotiation_new_v1, sc_capability_negotiation_snapshot_v1, ScCapabilityConfigV1,
    ScCapabilityEffectV1, ScCapabilityEventV1, ScCapabilityNegotiationV1, ScCapabilitySnapshotV1,
    SC_API_VERSION_V1, SC_BUFFER_TOO_SMALL, SC_CAPABILITY_BIT_MEDIA_HOST,
    SC_CAPABILITY_BIT_MEDIA_RECEIVER, SC_CAPABILITY_BIT_PROJECTION_EXTEND,
    SC_CAPABILITY_BIT_PROJECTION_MIRROR, SC_CAPABILITY_BIT_PROJECTION_PRIMARY,
    SC_CAPABILITY_BIT_TRANSPORT_TCP, SC_CAPABILITY_EFFECT_COMMITTED,
    SC_CAPABILITY_EFFECT_CONNECTED, SC_CAPABILITY_EFFECT_FATAL, SC_CAPABILITY_EFFECT_REJECTED,
    SC_CAPABILITY_EFFECT_SEND_COMMIT, SC_CAPABILITY_EFFECT_SEND_OFFER,
    SC_CAPABILITY_EFFECT_SEND_SELECTION, SC_CAPABILITY_EVENT_COMMIT, SC_CAPABILITY_EVENT_OFFER,
    SC_CAPABILITY_EVENT_PEER_HELLO, SC_CAPABILITY_EVENT_SELECTION, SC_CAPABILITY_ID_MEDIA_HOST,
    SC_CAPABILITY_ID_MEDIA_RECEIVER, SC_CAPABILITY_ID_PROJECTION_EXTEND,
    SC_CAPABILITY_ID_PROJECTION_MIRROR, SC_CAPABILITY_ID_PROJECTION_PRIMARY,
    SC_CAPABILITY_ID_TRANSPORT_TCP, SC_CAPABILITY_MAX_EFFECTS_V1, SC_CAPABILITY_PROJECTION_EXTEND,
    SC_CAPABILITY_PROJECTION_MIRROR, SC_CAPABILITY_PROJECTION_PRIMARY,
    SC_CAPABILITY_REASON_COMMIT_MISMATCH, SC_CAPABILITY_REASON_NONE,
    SC_CAPABILITY_REASON_OUT_OF_ORDER, SC_CAPABILITY_REASON_PROJECTION_MISMATCH,
    SC_CAPABILITY_REASON_ROLE_MISMATCH, SC_CAPABILITY_REASON_STALE_GENERATION,
    SC_CAPABILITY_REASON_UNSUPPORTED_CAPABILITY, SC_CAPABILITY_REASON_UNSUPPORTED_VERSION,
    SC_CAPABILITY_ROLE_HOST, SC_CAPABILITY_ROLE_RECEIVER, SC_CAPABILITY_SIDE_OFFERER,
    SC_CAPABILITY_SIDE_SELECTOR, SC_CAPABILITY_TRANSPORT_TCP, SC_INTERNAL_ERROR,
    SC_INVALID_ARGUMENT, SC_OK, SC_UNSUPPORTED_VERSION,
};

const GENERATION: u64 = 41;

struct Handle(*mut ScCapabilityNegotiationV1);

impl Handle {
    fn raw(&self) -> *mut ScCapabilityNegotiationV1 {
        self.0
    }
}

impl Drop for Handle {
    fn drop(&mut self) {
        assert_eq!(unsafe { sc_capability_negotiation_free_v1(self.0) }, SC_OK);
        self.0 = ptr::null_mut();
    }
}

fn role_bit(role: u8) -> u64 {
    match role {
        SC_CAPABILITY_ROLE_HOST => SC_CAPABILITY_BIT_MEDIA_HOST,
        SC_CAPABILITY_ROLE_RECEIVER => SC_CAPABILITY_BIT_MEDIA_RECEIVER,
        other => panic!("invalid test role {other}"),
    }
}

fn projection_bit(projection: u8) -> u64 {
    match projection {
        SC_CAPABILITY_PROJECTION_EXTEND => SC_CAPABILITY_BIT_PROJECTION_EXTEND,
        SC_CAPABILITY_PROJECTION_MIRROR => SC_CAPABILITY_BIT_PROJECTION_MIRROR,
        SC_CAPABILITY_PROJECTION_PRIMARY => SC_CAPABILITY_BIT_PROJECTION_PRIMARY,
        other => panic!("invalid test projection {other}"),
    }
}

fn config(side: u8, local_role: u8, desired_peer_role: u8, projection: u8) -> ScCapabilityConfigV1 {
    ScCapabilityConfigV1 {
        struct_size: size_of::<ScCapabilityConfigV1>() as u32,
        api_version: SC_API_VERSION_V1,
        generation: GENERATION,
        authorized_capabilities: role_bit(local_role)
            | projection_bit(projection)
            | SC_CAPABILITY_BIT_TRANSPORT_TCP,
        side,
        local_role,
        desired_peer_role,
        projection,
        transport: SC_CAPABILITY_TRANSPORT_TCP,
        reserved0: [0; 3],
        reserved1: 0,
    }
}

fn new_handle(config: &ScCapabilityConfigV1) -> Handle {
    let mut output = ptr::null_mut();
    assert_eq!(
        unsafe { sc_capability_negotiation_new_v1(config, &mut output) },
        SC_OK
    );
    assert!(!output.is_null());
    Handle(output)
}

fn hello(generation: u64, negotiation_version: Option<u16>) -> ScCapabilityEventV1 {
    ScCapabilityEventV1 {
        struct_size: size_of::<ScCapabilityEventV1>() as u32,
        api_version: SC_API_VERSION_V1,
        generation,
        capabilities: 0,
        negotiation_version: negotiation_version.unwrap_or(0),
        event_type: SC_CAPABILITY_EVENT_PEER_HELLO,
        has_negotiation_version: u8::from(negotiation_version.is_some()),
        offerer_role: 0,
        selector_role: 0,
        projection: 0,
        transport: 0,
        reserved: [0; 8],
    }
}

fn event_from_effect(effect: ScCapabilityEffectV1) -> ScCapabilityEventV1 {
    let event_type = match effect.effect_type {
        SC_CAPABILITY_EFFECT_SEND_OFFER => SC_CAPABILITY_EVENT_OFFER,
        SC_CAPABILITY_EFFECT_SEND_SELECTION => SC_CAPABILITY_EVENT_SELECTION,
        SC_CAPABILITY_EFFECT_SEND_COMMIT => SC_CAPABILITY_EVENT_COMMIT,
        other => panic!("effect {other} is not a wire event"),
    };
    ScCapabilityEventV1 {
        struct_size: size_of::<ScCapabilityEventV1>() as u32,
        api_version: SC_API_VERSION_V1,
        generation: effect.generation,
        capabilities: effect.capabilities,
        negotiation_version: effect.negotiation_version,
        event_type,
        has_negotiation_version: 1,
        offerer_role: effect.offerer_role,
        selector_role: effect.selector_role,
        projection: effect.projection,
        transport: effect.transport,
        reserved: [0; 8],
    }
}

fn empty_effects() -> [ScCapabilityEffectV1; SC_CAPABILITY_MAX_EFFECTS_V1] {
    [ScCapabilityEffectV1::default(); SC_CAPABILITY_MAX_EFFECTS_V1]
}

fn apply(
    handle: &Handle,
    event: &ScCapabilityEventV1,
) -> (
    i32,
    usize,
    [ScCapabilityEffectV1; SC_CAPABILITY_MAX_EFFECTS_V1],
) {
    let mut effects = empty_effects();
    let mut count = usize::MAX;
    let status = unsafe {
        sc_capability_negotiation_apply_v1(
            handle.raw(),
            event,
            effects.as_mut_ptr(),
            effects.len(),
            &mut count,
        )
    };
    (status, count, effects)
}

fn snapshot(handle: &Handle) -> ScCapabilitySnapshotV1 {
    let mut output = ScCapabilitySnapshotV1 {
        struct_size: size_of::<ScCapabilitySnapshotV1>() as u32,
        api_version: SC_API_VERSION_V1,
        ..ScCapabilitySnapshotV1::default()
    };
    assert_eq!(
        unsafe { sc_capability_negotiation_snapshot_v1(handle.raw(), &mut output) },
        SC_OK
    );
    output
}

#[test]
fn capability_ffi_layout_and_discriminants_are_fixed_width() {
    assert_eq!(SC_CAPABILITY_MAX_EFFECTS_V1, 3);
    assert_eq!(size_of::<ScCapabilityConfigV1>(), 40);
    assert_eq!(align_of::<ScCapabilityConfigV1>(), 8);
    assert_eq!(offset_of!(ScCapabilityConfigV1, struct_size), 0);
    assert_eq!(offset_of!(ScCapabilityConfigV1, api_version), 4);
    assert_eq!(offset_of!(ScCapabilityConfigV1, generation), 8);
    assert_eq!(
        offset_of!(ScCapabilityConfigV1, authorized_capabilities),
        16
    );
    assert_eq!(offset_of!(ScCapabilityConfigV1, side), 24);
    assert_eq!(offset_of!(ScCapabilityConfigV1, reserved1), 32);

    assert_eq!(size_of::<ScCapabilityEventV1>(), 40);
    assert_eq!(align_of::<ScCapabilityEventV1>(), 8);
    assert_eq!(offset_of!(ScCapabilityEventV1, struct_size), 0);
    assert_eq!(offset_of!(ScCapabilityEventV1, api_version), 4);
    assert_eq!(offset_of!(ScCapabilityEventV1, generation), 8);
    assert_eq!(offset_of!(ScCapabilityEventV1, capabilities), 16);
    assert_eq!(offset_of!(ScCapabilityEventV1, negotiation_version), 24);
    assert_eq!(offset_of!(ScCapabilityEventV1, event_type), 26);

    assert_eq!(size_of::<ScCapabilityEffectV1>(), 64);
    assert_eq!(align_of::<ScCapabilityEffectV1>(), 8);
    assert_eq!(offset_of!(ScCapabilityEffectV1, struct_size), 0);
    assert_eq!(offset_of!(ScCapabilityEffectV1, generation), 8);
    assert_eq!(offset_of!(ScCapabilityEffectV1, expected_generation), 24);
    assert_eq!(offset_of!(ScCapabilityEffectV1, effect_type), 46);
    assert_eq!(offset_of!(ScCapabilityEffectV1, reserved), 60);

    assert_eq!(size_of::<ScCapabilitySnapshotV1>(), 48);
    assert_eq!(align_of::<ScCapabilitySnapshotV1>(), 8);
    assert_eq!(offset_of!(ScCapabilitySnapshotV1, struct_size), 0);
    assert_eq!(offset_of!(ScCapabilitySnapshotV1, generation), 8);
    assert_eq!(
        offset_of!(ScCapabilitySnapshotV1, authorized_capabilities),
        16
    );
    assert_eq!(offset_of!(ScCapabilitySnapshotV1, side), 24);
    assert_eq!(offset_of!(ScCapabilitySnapshotV1, reserved1), 40);

    assert_eq!(SC_CAPABILITY_SIDE_OFFERER, 1);
    assert_eq!(SC_CAPABILITY_SIDE_SELECTOR, 2);
    assert_eq!(SC_CAPABILITY_ROLE_HOST, 1);
    assert_eq!(SC_CAPABILITY_ROLE_RECEIVER, 2);
    assert_eq!(SC_CAPABILITY_PROJECTION_EXTEND, 1);
    assert_eq!(SC_CAPABILITY_PROJECTION_MIRROR, 2);
    assert_eq!(SC_CAPABILITY_PROJECTION_PRIMARY, 3);
    assert_eq!(SC_CAPABILITY_TRANSPORT_TCP, 1);
    assert_eq!(SC_CAPABILITY_ID_MEDIA_HOST, 0);
    assert_eq!(SC_CAPABILITY_ID_MEDIA_RECEIVER, 1);
    assert_eq!(SC_CAPABILITY_ID_PROJECTION_EXTEND, 8);
    assert_eq!(SC_CAPABILITY_ID_PROJECTION_MIRROR, 9);
    assert_eq!(SC_CAPABILITY_ID_PROJECTION_PRIMARY, 10);
    assert_eq!(SC_CAPABILITY_ID_TRANSPORT_TCP, 16);
    assert_eq!(SC_CAPABILITY_EVENT_PEER_HELLO, 1);
    assert_eq!(SC_CAPABILITY_EVENT_OFFER, 2);
    assert_eq!(SC_CAPABILITY_EVENT_SELECTION, 3);
    assert_eq!(SC_CAPABILITY_EVENT_COMMIT, 4);
    assert_eq!(SC_CAPABILITY_EFFECT_SEND_OFFER, 1);
    assert_eq!(SC_CAPABILITY_EFFECT_SEND_SELECTION, 2);
    assert_eq!(SC_CAPABILITY_EFFECT_SEND_COMMIT, 3);
    assert_eq!(SC_CAPABILITY_EFFECT_COMMITTED, 4);
    assert_eq!(SC_CAPABILITY_EFFECT_CONNECTED, 5);
    assert_eq!(SC_CAPABILITY_EFFECT_REJECTED, 6);
    assert_eq!(SC_CAPABILITY_EFFECT_FATAL, 7);
    assert_eq!(SC_CAPABILITY_REASON_NONE, 0);
    assert_eq!(SC_CAPABILITY_REASON_OUT_OF_ORDER, 1);
    assert_eq!(SC_CAPABILITY_REASON_STALE_GENERATION, 2);
    assert_eq!(SC_CAPABILITY_REASON_UNSUPPORTED_VERSION, 3);
    assert_eq!(SC_CAPABILITY_REASON_UNSUPPORTED_CAPABILITY, 4);
    assert_eq!(SC_CAPABILITY_REASON_ROLE_MISMATCH, 5);
    assert_eq!(SC_CAPABILITY_REASON_PROJECTION_MISMATCH, 6);
    assert_eq!(SC_CAPABILITY_REASON_COMMIT_MISMATCH, 7);
}

#[test]
fn new_rejects_invalid_config_without_publishing_a_handle() {
    let valid = config(
        SC_CAPABILITY_SIDE_OFFERER,
        SC_CAPABILITY_ROLE_HOST,
        SC_CAPABILITY_ROLE_RECEIVER,
        SC_CAPABILITY_PROJECTION_EXTEND,
    );
    let mut invalid = Vec::new();

    let mut value = valid;
    value.generation = 0;
    invalid.push((value, SC_INVALID_ARGUMENT));
    for side in [0, 3] {
        let mut value = valid;
        value.side = side;
        invalid.push((value, SC_INVALID_ARGUMENT));
    }
    for role in [0, 3] {
        let mut value = valid;
        value.local_role = role;
        invalid.push((value, SC_INVALID_ARGUMENT));
        let mut value = valid;
        value.desired_peer_role = role;
        invalid.push((value, SC_INVALID_ARGUMENT));
    }
    let mut value = valid;
    value.desired_peer_role = value.local_role;
    invalid.push((value, SC_INVALID_ARGUMENT));
    for projection in [0, 4] {
        let mut value = valid;
        value.projection = projection;
        invalid.push((value, SC_INVALID_ARGUMENT));
    }
    for transport in [0, 2] {
        let mut value = valid;
        value.transport = transport;
        invalid.push((value, SC_INVALID_ARGUMENT));
    }
    let mut value = valid;
    value.authorized_capabilities |= 1_u64 << 63;
    invalid.push((value, SC_INVALID_ARGUMENT));
    for missing in [
        SC_CAPABILITY_BIT_MEDIA_HOST,
        SC_CAPABILITY_BIT_PROJECTION_EXTEND,
        SC_CAPABILITY_BIT_TRANSPORT_TCP,
    ] {
        let mut value = valid;
        value.authorized_capabilities &= !missing;
        invalid.push((value, SC_INVALID_ARGUMENT));
    }
    let mut value = valid;
    value.reserved0[1] = 1;
    invalid.push((value, SC_INVALID_ARGUMENT));
    let mut value = valid;
    value.reserved1 = 1;
    invalid.push((value, SC_INVALID_ARGUMENT));
    let mut value = valid;
    value.struct_size -= 1;
    invalid.push((value, SC_INVALID_ARGUMENT));
    let mut value = valid;
    value.api_version = 99;
    invalid.push((value, SC_UNSUPPORTED_VERSION));

    for (config, expected) in invalid {
        let sentinel = ptr::dangling_mut::<ScCapabilityNegotiationV1>();
        let mut output = sentinel;
        assert_eq!(
            unsafe { sc_capability_negotiation_new_v1(&config, &mut output) },
            expected
        );
        assert!(output.is_null());
    }

    let mut extended = valid;
    extended.struct_size += 16;
    let handle = new_handle(&extended);
    assert_eq!(snapshot(&handle).generation, GENERATION);
}

#[test]
fn insufficient_effect_capacity_never_advances_the_reducer() {
    let handle = new_handle(&config(
        SC_CAPABILITY_SIDE_OFFERER,
        SC_CAPABILITY_ROLE_HOST,
        SC_CAPABILITY_ROLE_RECEIVER,
        SC_CAPABILITY_PROJECTION_MIRROR,
    ));
    let hello = hello(GENERATION, Some(1));

    let mut needed = usize::MAX;
    assert_eq!(
        unsafe {
            sc_capability_negotiation_apply_v1(
                handle.raw(),
                &hello,
                ptr::null_mut(),
                0,
                &mut needed,
            )
        },
        SC_BUFFER_TOO_SMALL
    );
    assert_eq!(needed, SC_CAPABILITY_MAX_EFFECTS_V1);

    let sentinel = ScCapabilityEffectV1 {
        effect_type: 0xff,
        ..ScCapabilityEffectV1::default()
    };
    let mut short = [sentinel; SC_CAPABILITY_MAX_EFFECTS_V1];
    needed = usize::MAX;
    assert_eq!(
        unsafe {
            sc_capability_negotiation_apply_v1(
                handle.raw(),
                &hello,
                short.as_mut_ptr(),
                SC_CAPABILITY_MAX_EFFECTS_V1 - 1,
                &mut needed,
            )
        },
        SC_BUFFER_TOO_SMALL
    );
    assert_eq!(needed, SC_CAPABILITY_MAX_EFFECTS_V1);
    assert_eq!(short, [sentinel; SC_CAPABILITY_MAX_EFFECTS_V1]);

    needed = usize::MAX;
    assert_eq!(
        unsafe {
            sc_capability_negotiation_apply_v1(
                handle.raw(),
                &hello,
                short.as_mut_ptr(),
                SC_CAPABILITY_MAX_EFFECTS_V1 + 1,
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(needed, 0);

    let (status, count, effects) = apply(&handle, &hello);
    assert_eq!(status, SC_OK);
    assert_eq!(count, 1);
    assert_eq!(effects[0].effect_type, SC_CAPABILITY_EFFECT_SEND_OFFER);
}

#[test]
fn pull_effects_drive_a_complete_symmetric_handshake_and_snapshot() {
    let offerer = new_handle(&config(
        SC_CAPABILITY_SIDE_OFFERER,
        SC_CAPABILITY_ROLE_HOST,
        SC_CAPABILITY_ROLE_RECEIVER,
        SC_CAPABILITY_PROJECTION_MIRROR,
    ));
    let selector = new_handle(&config(
        SC_CAPABILITY_SIDE_SELECTOR,
        SC_CAPABILITY_ROLE_RECEIVER,
        SC_CAPABILITY_ROLE_HOST,
        SC_CAPABILITY_PROJECTION_MIRROR,
    ));
    let hello = hello(GENERATION, Some(1));

    let (status, count, offer_effects) = apply(&offerer, &hello);
    assert_eq!((status, count), (SC_OK, 1));
    let offer = offer_effects[0];
    assert_eq!(offer.effect_type, SC_CAPABILITY_EFFECT_SEND_OFFER);
    assert_eq!(offer.reason, SC_CAPABILITY_REASON_NONE);
    assert_eq!(offer.generation, GENERATION);
    assert_eq!(offer.offerer_role, SC_CAPABILITY_ROLE_HOST);
    assert_eq!(offer.selector_role, SC_CAPABILITY_ROLE_RECEIVER);
    assert_eq!(offer.projection, SC_CAPABILITY_PROJECTION_MIRROR);
    assert_eq!(offer.transport, SC_CAPABILITY_TRANSPORT_TCP);
    assert_eq!(offer.reserved, 0);
    assert_eq!(offer.struct_size, size_of::<ScCapabilityEffectV1>() as u32);
    assert_eq!(offer.api_version, SC_API_VERSION_V1);

    let (status, count, _) = apply(&selector, &hello);
    assert_eq!((status, count), (SC_OK, 0));
    let (status, count, selection_effects) = apply(&selector, &event_from_effect(offer));
    assert_eq!((status, count), (SC_OK, 1));
    let selection = selection_effects[0];
    assert_eq!(selection.effect_type, SC_CAPABILITY_EFFECT_SEND_SELECTION);

    let (status, count, commit_effects) = apply(&offerer, &event_from_effect(selection));
    assert_eq!((status, count), (SC_OK, 3));
    assert_eq!(
        commit_effects.map(|effect| effect.effect_type),
        [
            SC_CAPABILITY_EFFECT_SEND_COMMIT,
            SC_CAPABILITY_EFFECT_COMMITTED,
            SC_CAPABILITY_EFFECT_CONNECTED,
        ]
    );
    for effect in &commit_effects {
        assert_eq!(effect.struct_size, size_of::<ScCapabilityEffectV1>() as u32);
        assert_eq!(effect.api_version, SC_API_VERSION_V1);
        assert_eq!(effect.generation, GENERATION);
        assert_eq!(effect.reserved, 0);
    }
    for effect in &commit_effects[1..] {
        assert_eq!(effect.local_role, SC_CAPABILITY_ROLE_HOST);
        assert_eq!(effect.peer_role, SC_CAPABILITY_ROLE_RECEIVER);
        assert_eq!(effect.projection, SC_CAPABILITY_PROJECTION_MIRROR);
        assert_eq!(effect.transport, SC_CAPABILITY_TRANSPORT_TCP);
        assert_eq!(effect.negotiated, 1);
    }

    let offerer_snapshot = snapshot(&offerer);
    assert_eq!(offerer_snapshot.has_binding, 1);
    assert_eq!(offerer_snapshot.binding_local_role, SC_CAPABILITY_ROLE_HOST);
    assert_eq!(
        offerer_snapshot.binding_peer_role,
        SC_CAPABILITY_ROLE_RECEIVER
    );
    assert_eq!(
        offerer_snapshot.binding_projection,
        SC_CAPABILITY_PROJECTION_MIRROR
    );
    assert_eq!(
        offerer_snapshot.binding_transport,
        SC_CAPABILITY_TRANSPORT_TCP
    );
    assert_eq!(offerer_snapshot.binding_negotiated, 1);
    assert_eq!(offerer_snapshot.reserved0, [0; 5]);
    assert_eq!(offerer_snapshot.reserved1, 0);

    let (status, count, selector_terminal) =
        apply(&selector, &event_from_effect(commit_effects[0]));
    assert_eq!((status, count), (SC_OK, 2));
    assert_eq!(
        selector_terminal[..count]
            .iter()
            .map(|effect| effect.effect_type)
            .collect::<Vec<_>>(),
        vec![
            SC_CAPABILITY_EFFECT_COMMITTED,
            SC_CAPABILITY_EFFECT_CONNECTED
        ]
    );
    assert_eq!(snapshot(&selector).has_binding, 1);
}

#[test]
fn invalid_event_fields_are_rejected_before_state_changes() {
    let base_config = config(
        SC_CAPABILITY_SIDE_OFFERER,
        SC_CAPABILITY_ROLE_HOST,
        SC_CAPABILITY_ROLE_RECEIVER,
        SC_CAPABILITY_PROJECTION_EXTEND,
    );
    let mut invalid = Vec::new();

    invalid.push(hello(0, Some(1)));
    let mut event = hello(GENERATION, Some(1));
    event.event_type = 0;
    invalid.push(event);
    let mut event = hello(GENERATION, Some(1));
    event.event_type = 5;
    invalid.push(event);
    let mut event = hello(GENERATION, Some(1));
    event.has_negotiation_version = 2;
    invalid.push(event);
    let mut event = hello(GENERATION, None);
    event.negotiation_version = 1;
    invalid.push(event);
    let mut event = hello(GENERATION, Some(1));
    event.offerer_role = SC_CAPABILITY_ROLE_HOST;
    invalid.push(event);
    let mut event = hello(GENERATION, Some(1));
    event.capabilities = SC_CAPABILITY_BIT_MEDIA_HOST;
    invalid.push(event);
    let mut event = hello(GENERATION, Some(1));
    event.reserved[7] = 1;
    invalid.push(event);
    let mut event = hello(GENERATION, Some(1));
    event.struct_size -= 1;
    invalid.push(event);

    let offer_handle = new_handle(&base_config);
    let (status, count, offer_effects) = apply(&offer_handle, &hello(GENERATION, Some(1)));
    assert_eq!((status, count), (SC_OK, 1));
    let valid_offer = event_from_effect(offer_effects[0]);

    for mutate in [
        |event: &mut ScCapabilityEventV1| event.offerer_role = 0,
        |event: &mut ScCapabilityEventV1| event.selector_role = 3,
        |event: &mut ScCapabilityEventV1| event.projection = 4,
        |event: &mut ScCapabilityEventV1| event.transport = 2,
        |event: &mut ScCapabilityEventV1| event.capabilities |= 1_u64 << 63,
        |event: &mut ScCapabilityEventV1| event.has_negotiation_version = 0,
    ] {
        let mut event = valid_offer;
        mutate(&mut event);
        invalid.push(event);
    }

    for event in invalid {
        let handle = new_handle(&base_config);
        let (status, count, _) = apply(&handle, &event);
        assert_eq!(status, SC_INVALID_ARGUMENT, "event: {event:?}");
        assert_eq!(count, 0);
        let (status, count, effects) = apply(&handle, &hello(GENERATION, Some(1)));
        assert_eq!((status, count), (SC_OK, 1));
        assert_eq!(effects[0].effect_type, SC_CAPABILITY_EFFECT_SEND_OFFER);
    }

    let handle = new_handle(&base_config);
    let mut wrong_version = hello(GENERATION, Some(1));
    wrong_version.api_version = 99;
    let (status, count, _) = apply(&handle, &wrong_version);
    assert_eq!(status, SC_UNSUPPORTED_VERSION);
    assert_eq!(count, 0);
}

#[test]
fn stale_and_fatal_reasons_preserve_their_typed_facts() {
    let handle = new_handle(&config(
        SC_CAPABILITY_SIDE_OFFERER,
        SC_CAPABILITY_ROLE_HOST,
        SC_CAPABILITY_ROLE_RECEIVER,
        SC_CAPABILITY_PROJECTION_EXTEND,
    ));
    let (status, count, effects) = apply(&handle, &hello(GENERATION - 1, Some(1)));
    assert_eq!((status, count), (SC_OK, 1));
    assert_eq!(effects[0].effect_type, SC_CAPABILITY_EFFECT_REJECTED);
    assert_eq!(effects[0].reason, SC_CAPABILITY_REASON_STALE_GENERATION);
    assert_eq!(effects[0].expected_generation, GENERATION);
    assert_eq!(effects[0].received_generation, GENERATION - 1);

    let (status, count, effects) = apply(&handle, &hello(GENERATION, Some(99)));
    assert_eq!((status, count), (SC_OK, 1));
    assert_eq!(effects[0].effect_type, SC_CAPABILITY_EFFECT_FATAL);
    assert_eq!(effects[0].reason, SC_CAPABILITY_REASON_UNSUPPORTED_VERSION);
    assert_eq!(effects[0].expected_version, 1);
    assert_eq!(effects[0].received_version, 99);

    let selector = new_handle(&config(
        SC_CAPABILITY_SIDE_SELECTOR,
        SC_CAPABILITY_ROLE_RECEIVER,
        SC_CAPABILITY_ROLE_HOST,
        SC_CAPABILITY_PROJECTION_EXTEND,
    ));
    let (status, count, _) = apply(&selector, &hello(GENERATION, Some(1)));
    assert_eq!((status, count), (SC_OK, 0));
    let unauthorized_offer = ScCapabilityEventV1 {
        struct_size: size_of::<ScCapabilityEventV1>() as u32,
        api_version: SC_API_VERSION_V1,
        generation: GENERATION,
        capabilities: SC_CAPABILITY_BIT_MEDIA_HOST
            | SC_CAPABILITY_BIT_PROJECTION_MIRROR
            | SC_CAPABILITY_BIT_TRANSPORT_TCP,
        negotiation_version: 1,
        event_type: SC_CAPABILITY_EVENT_OFFER,
        has_negotiation_version: 1,
        offerer_role: SC_CAPABILITY_ROLE_HOST,
        selector_role: SC_CAPABILITY_ROLE_RECEIVER,
        projection: SC_CAPABILITY_PROJECTION_MIRROR,
        transport: SC_CAPABILITY_TRANSPORT_TCP,
        reserved: [0; 8],
    };
    let (status, count, effects) = apply(&selector, &unauthorized_offer);
    assert_eq!((status, count), (SC_OK, 1));
    assert_eq!(effects[0].effect_type, SC_CAPABILITY_EFFECT_FATAL);
    assert_eq!(
        effects[0].reason,
        SC_CAPABILITY_REASON_UNSUPPORTED_CAPABILITY
    );
    assert_eq!(effects[0].capability, SC_CAPABILITY_ID_PROJECTION_MIRROR);
}

#[test]
fn null_alignment_alias_and_version_boundaries_fail_closed() {
    let valid = config(
        SC_CAPABILITY_SIDE_OFFERER,
        SC_CAPABILITY_ROLE_HOST,
        SC_CAPABILITY_ROLE_RECEIVER,
        SC_CAPABILITY_PROJECTION_EXTEND,
    );
    let mut output = ptr::null_mut();
    assert_eq!(
        unsafe { sc_capability_negotiation_new_v1(ptr::null(), &mut output) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_capability_negotiation_new_v1(&valid, ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );

    let mut bytes = [0_u8; size_of::<ScCapabilityConfigV1>() + 1];
    let misaligned_config = unsafe { bytes.as_mut_ptr().add(1).cast::<ScCapabilityConfigV1>() };
    assert_eq!(
        unsafe { sc_capability_negotiation_new_v1(misaligned_config, &mut output) },
        SC_INVALID_ARGUMENT
    );
    let mut output_bytes = [0_u8; size_of::<*mut ScCapabilityNegotiationV1>() + 1];
    let misaligned_output = unsafe {
        output_bytes
            .as_mut_ptr()
            .add(1)
            .cast::<*mut ScCapabilityNegotiationV1>()
    };
    assert_eq!(
        unsafe { sc_capability_negotiation_new_v1(&valid, misaligned_output) },
        SC_INVALID_ARGUMENT
    );

    let mut aliased_config = valid;
    let config_pointer = &mut aliased_config as *mut ScCapabilityConfigV1;
    assert_eq!(
        unsafe {
            sc_capability_negotiation_new_v1(config_pointer, config_pointer.cast::<*mut _>())
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_capability_negotiation_free_v1(ptr::without_provenance_mut::<
                ScCapabilityNegotiationV1,
            >(1))
        },
        SC_INVALID_ARGUMENT
    );

    let handle = new_handle(&valid);
    let event = hello(GENERATION, Some(1));
    let mut effects = empty_effects();
    let mut count = 0;
    assert_eq!(
        unsafe {
            sc_capability_negotiation_apply_v1(
                ptr::null_mut(),
                &event,
                effects.as_mut_ptr(),
                effects.len(),
                &mut count,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_capability_negotiation_apply_v1(
                handle.raw(),
                ptr::null(),
                effects.as_mut_ptr(),
                effects.len(),
                &mut count,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_capability_negotiation_apply_v1(
                handle.raw(),
                &event,
                ptr::null_mut(),
                SC_CAPABILITY_MAX_EFFECTS_V1,
                &mut count,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_capability_negotiation_apply_v1(
                handle.raw(),
                &event,
                effects.as_mut_ptr(),
                effects.len(),
                ptr::null_mut(),
            )
        },
        SC_INVALID_ARGUMENT
    );

    let event_pointer = &event as *const ScCapabilityEventV1;
    assert_eq!(
        unsafe {
            sc_capability_negotiation_apply_v1(
                handle.raw(),
                event_pointer,
                event_pointer.cast_mut().cast::<ScCapabilityEffectV1>(),
                SC_CAPABILITY_MAX_EFFECTS_V1,
                &mut count,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe {
            sc_capability_negotiation_apply_v1(
                handle.raw(),
                event_pointer,
                effects.as_mut_ptr(),
                effects.len(),
                event_pointer.cast_mut().cast::<usize>(),
            )
        },
        SC_INVALID_ARGUMENT
    );

    let mut invalid_snapshot = ScCapabilitySnapshotV1 {
        struct_size: size_of::<ScCapabilitySnapshotV1>() as u32,
        api_version: 99,
        ..ScCapabilitySnapshotV1::default()
    };
    assert_eq!(
        unsafe { sc_capability_negotiation_snapshot_v1(handle.raw(), &mut invalid_snapshot) },
        SC_UNSUPPORTED_VERSION
    );
    assert_eq!(
        unsafe { sc_capability_negotiation_snapshot_v1(ptr::null(), &mut invalid_snapshot) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_capability_negotiation_snapshot_v1(handle.raw(), ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );

    assert_ne!(SC_INTERNAL_ERROR, SC_INVALID_ARGUMENT);
}

#[test]
fn capability_header_exposes_only_policy_neutral_fields() {
    let header = include_str!("../include/superconnect_capability.h").to_ascii_lowercase();
    for forbidden in [
        "product_tier",
        "paid_tier",
        "free_tier",
        "subscription",
        "entitlement",
    ] {
        assert!(
            !header.contains(forbidden),
            "forbidden ABI term: {forbidden}"
        );
    }
}
