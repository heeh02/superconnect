use std::mem::{align_of, offset_of, size_of};
use std::ptr;

use superconnect_core::{
    sc_collaboration_intent_resolve_v1, sc_collaboration_intent_validate_draft_v1,
    sc_collaboration_intent_validate_profile_v1, ScCollaborationIntentDraftV1,
    ScCollaborationIntentErrorV1, ScCollaborationIntentProfileV1, ScCollaborationIntentResolvedV1,
    SC_API_VERSION_V1, SC_COLLABORATION_INTENT_AXIS_INPUT_POLICY,
    SC_COLLABORATION_INTENT_AXIS_LOCAL_ROLE, SC_COLLABORATION_INTENT_AXIS_SINK_PRESENTATION,
    SC_COLLABORATION_INTENT_AXIS_SOURCE_TOPOLOGY, SC_COLLABORATION_INTENT_AXIS_TOPOLOGY,
    SC_COLLABORATION_INTENT_AXIS_TRANSPORT_PREFERENCE,
    SC_COLLABORATION_INTENT_BIT_INPUT_REMOTE_CONTROL, SC_COLLABORATION_INTENT_BIT_INPUT_VIEW_ONLY,
    SC_COLLABORATION_INTENT_BIT_ROLE_SINK, SC_COLLABORATION_INTENT_BIT_ROLE_SOURCE,
    SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED, SC_COLLABORATION_INTENT_BIT_SOURCE_EXTEND,
    SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT,
    SC_COLLABORATION_INTENT_BIT_TRANSPORT_LOWEST_LATENCY,
    SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE,
    SC_COLLABORATION_INTENT_ERROR_INVALID_COMBINATION,
    SC_COLLABORATION_INTENT_ERROR_MISSING_CAPABILITY, SC_COLLABORATION_INTENT_INPUT_REMOTE_CONTROL,
    SC_COLLABORATION_INTENT_REJECTED, SC_COLLABORATION_INTENT_ROLE_RELAY,
    SC_COLLABORATION_INTENT_ROLE_SINK, SC_COLLABORATION_INTENT_ROLE_SOURCE,
    SC_COLLABORATION_INTENT_SIDE_NONE, SC_COLLABORATION_INTENT_SIDE_PEER,
    SC_COLLABORATION_INTENT_SIDE_PRODUCT, SC_COLLABORATION_INTENT_SINK_WINDOWED,
    SC_COLLABORATION_INTENT_SOURCE_EXTEND, SC_COLLABORATION_INTENT_TOPOLOGY_DIRECT,
    SC_COLLABORATION_INTENT_TOPOLOGY_RELAYED, SC_COLLABORATION_INTENT_TRANSPORT_AUTOMATIC,
    SC_COLLABORATION_INTENT_TRANSPORT_RELIABLE, SC_INVALID_ARGUMENT, SC_OK, SC_UNSUPPORTED_VERSION,
};

const LEGACY_PRODUCT_BITS: u64 = SC_COLLABORATION_INTENT_BIT_ROLE_SOURCE
    | SC_COLLABORATION_INTENT_BIT_SOURCE_EXTEND
    | SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED
    | SC_COLLABORATION_INTENT_BIT_INPUT_REMOTE_CONTROL
    | SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE
    | SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT;

const LEGACY_PEER_BITS: u64 = SC_COLLABORATION_INTENT_BIT_ROLE_SINK
    | SC_COLLABORATION_INTENT_BIT_SOURCE_EXTEND
    | SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED
    | SC_COLLABORATION_INTENT_BIT_INPUT_REMOTE_CONTROL
    | SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE
    | SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT;

fn profile(bits: u64) -> ScCollaborationIntentProfileV1 {
    ScCollaborationIntentProfileV1 {
        struct_size: size_of::<ScCollaborationIntentProfileV1>() as u32,
        api_version: SC_API_VERSION_V1,
        capabilities: bits,
        reserved: 0,
    }
}

fn draft() -> ScCollaborationIntentDraftV1 {
    ScCollaborationIntentDraftV1 {
        struct_size: size_of::<ScCollaborationIntentDraftV1>() as u32,
        api_version: SC_API_VERSION_V1,
        local_role: SC_COLLABORATION_INTENT_ROLE_SOURCE,
        source_topology: SC_COLLABORATION_INTENT_SOURCE_EXTEND,
        sink_presentation: SC_COLLABORATION_INTENT_SINK_WINDOWED,
        input_policy: SC_COLLABORATION_INTENT_INPUT_REMOTE_CONTROL,
        transport_preference: SC_COLLABORATION_INTENT_TRANSPORT_RELIABLE,
        topology: SC_COLLABORATION_INTENT_TOPOLOGY_DIRECT,
        reserved0: [0; 2],
        reserved1: 0,
    }
}

fn resolved_output() -> ScCollaborationIntentResolvedV1 {
    ScCollaborationIntentResolvedV1 {
        struct_size: size_of::<ScCollaborationIntentResolvedV1>() as u32,
        api_version: SC_API_VERSION_V1,
        ..ScCollaborationIntentResolvedV1::default()
    }
}

fn error_output() -> ScCollaborationIntentErrorV1 {
    ScCollaborationIntentErrorV1 {
        struct_size: size_of::<ScCollaborationIntentErrorV1>() as u32,
        api_version: SC_API_VERSION_V1,
        ..ScCollaborationIntentErrorV1::default()
    }
}

fn resolve(
    product: &ScCollaborationIntentProfileV1,
    peer: &ScCollaborationIntentProfileV1,
    intent: &ScCollaborationIntentDraftV1,
    resolved: &mut ScCollaborationIntentResolvedV1,
    error: &mut ScCollaborationIntentErrorV1,
) -> i32 {
    unsafe { sc_collaboration_intent_resolve_v1(product, peer, intent, resolved, error) }
}

#[test]
fn collaboration_intent_ffi_layout_and_numeric_contract_are_fixed_width() {
    assert_eq!(size_of::<ScCollaborationIntentProfileV1>(), 24);
    assert_eq!(size_of::<ScCollaborationIntentDraftV1>(), 24);
    assert_eq!(size_of::<ScCollaborationIntentResolvedV1>(), 24);
    assert_eq!(size_of::<ScCollaborationIntentErrorV1>(), 24);
    assert_eq!(align_of::<ScCollaborationIntentProfileV1>(), 8);
    assert_eq!(offset_of!(ScCollaborationIntentProfileV1, capabilities), 8);
    assert_eq!(offset_of!(ScCollaborationIntentProfileV1, reserved), 16);
    assert_eq!(offset_of!(ScCollaborationIntentDraftV1, local_role), 8);
    assert_eq!(offset_of!(ScCollaborationIntentDraftV1, reserved1), 16);
    assert_eq!(offset_of!(ScCollaborationIntentResolvedV1, local_role), 8);
    assert_eq!(offset_of!(ScCollaborationIntentErrorV1, error_type), 8);
    assert_eq!(offset_of!(ScCollaborationIntentErrorV1, reserved1), 16);

    assert_eq!(SC_COLLABORATION_INTENT_AXIS_LOCAL_ROLE, 1);
    assert_eq!(SC_COLLABORATION_INTENT_AXIS_SOURCE_TOPOLOGY, 2);
    assert_eq!(SC_COLLABORATION_INTENT_AXIS_SINK_PRESENTATION, 3);
    assert_eq!(SC_COLLABORATION_INTENT_AXIS_INPUT_POLICY, 4);
    assert_eq!(SC_COLLABORATION_INTENT_AXIS_TRANSPORT_PREFERENCE, 5);
    assert_eq!(SC_COLLABORATION_INTENT_AXIS_TOPOLOGY, 6);
}

#[test]
fn validation_rejects_unknown_bits_enums_reserved_and_versions() {
    let valid_profile = profile(LEGACY_PRODUCT_BITS);
    let valid_draft = draft();
    assert_eq!(
        unsafe { sc_collaboration_intent_validate_profile_v1(&valid_profile) },
        SC_OK
    );
    assert_eq!(
        unsafe { sc_collaboration_intent_validate_draft_v1(&valid_draft) },
        SC_OK
    );

    let mut invalid_profile = valid_profile;
    invalid_profile.capabilities |= 1_u64 << 63;
    assert_eq!(
        unsafe { sc_collaboration_intent_validate_profile_v1(&invalid_profile) },
        SC_INVALID_ARGUMENT
    );
    invalid_profile = valid_profile;
    invalid_profile.reserved = 1;
    assert_eq!(
        unsafe { sc_collaboration_intent_validate_profile_v1(&invalid_profile) },
        SC_INVALID_ARGUMENT
    );
    invalid_profile = valid_profile;
    invalid_profile.capabilities &= !SC_COLLABORATION_INTENT_BIT_ROLE_SOURCE;
    assert_eq!(
        unsafe { sc_collaboration_intent_validate_profile_v1(&invalid_profile) },
        SC_INVALID_ARGUMENT
    );

    for field in 0..6 {
        let mut invalid = valid_draft;
        match field {
            0 => invalid.local_role = 0xff,
            1 => invalid.source_topology = 0xff,
            2 => invalid.sink_presentation = 0xff,
            3 => invalid.input_policy = 0xff,
            4 => invalid.transport_preference = 0xff,
            _ => invalid.topology = 0xff,
        }
        assert_eq!(
            unsafe { sc_collaboration_intent_validate_draft_v1(&invalid) },
            SC_INVALID_ARGUMENT
        );
    }
    let mut wrong_version = valid_draft;
    wrong_version.api_version += 1;
    assert_eq!(
        unsafe { sc_collaboration_intent_validate_draft_v1(&wrong_version) },
        SC_UNSUPPORTED_VERSION
    );
    let mut short = valid_draft;
    short.struct_size -= 1;
    assert_eq!(
        unsafe { sc_collaboration_intent_validate_draft_v1(&short) },
        SC_INVALID_ARGUMENT
    );
    let mut reserved = valid_draft;
    reserved.reserved0[1] = 1;
    assert_eq!(
        unsafe { sc_collaboration_intent_validate_draft_v1(&reserved) },
        SC_INVALID_ARGUMENT
    );
}

#[test]
fn missing_capability_rejection_projects_side_axis_and_value() {
    let selected = draft();
    let product = profile(
        (LEGACY_PRODUCT_BITS & !SC_COLLABORATION_INTENT_BIT_INPUT_REMOTE_CONTROL)
            | SC_COLLABORATION_INTENT_BIT_INPUT_VIEW_ONLY,
    );
    let peer = profile(LEGACY_PEER_BITS);
    let mut resolved = resolved_output();
    resolved.local_role = 0xaa;
    let mut error = error_output();
    assert_eq!(
        resolve(&product, &peer, &selected, &mut resolved, &mut error),
        SC_COLLABORATION_INTENT_REJECTED
    );
    assert_eq!(
        error.error_type,
        SC_COLLABORATION_INTENT_ERROR_MISSING_CAPABILITY
    );
    assert_eq!(error.side, SC_COLLABORATION_INTENT_SIDE_PRODUCT);
    assert_eq!(error.axis, SC_COLLABORATION_INTENT_AXIS_INPUT_POLICY);
    assert_eq!(error.value, SC_COLLABORATION_INTENT_INPUT_REMOTE_CONTROL);
    assert_eq!(resolved.local_role, 0);

    let product = profile(LEGACY_PRODUCT_BITS);
    let peer = profile(
        (LEGACY_PEER_BITS & !SC_COLLABORATION_INTENT_BIT_ROLE_SINK)
            | SC_COLLABORATION_INTENT_BIT_ROLE_SOURCE,
    );
    assert_eq!(
        resolve(&product, &peer, &selected, &mut resolved, &mut error),
        SC_COLLABORATION_INTENT_REJECTED
    );
    assert_eq!(error.side, SC_COLLABORATION_INTENT_SIDE_PEER);
    assert_eq!(error.axis, SC_COLLABORATION_INTENT_AXIS_LOCAL_ROLE);
    assert_eq!(error.value, SC_COLLABORATION_INTENT_ROLE_SINK);
}

#[test]
fn invalid_combination_is_a_typed_domain_rejection() {
    let mut selected = draft();
    selected.local_role = SC_COLLABORATION_INTENT_ROLE_RELAY;
    selected.topology = SC_COLLABORATION_INTENT_TOPOLOGY_DIRECT;
    let product = profile(LEGACY_PRODUCT_BITS | (1 << 2));
    let peer = profile(LEGACY_PEER_BITS);
    let mut resolved = resolved_output();
    let mut error = error_output();
    assert_eq!(
        unsafe { sc_collaboration_intent_validate_draft_v1(&selected) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        resolve(&product, &peer, &selected, &mut resolved, &mut error),
        SC_COLLABORATION_INTENT_REJECTED
    );
    assert_eq!(
        error.error_type,
        SC_COLLABORATION_INTENT_ERROR_INVALID_COMBINATION
    );
    assert_eq!(error.side, SC_COLLABORATION_INTENT_SIDE_NONE);
    assert_eq!(error.axis, SC_COLLABORATION_INTENT_AXIS_TOPOLOGY);
    assert_eq!(error.value, SC_COLLABORATION_INTENT_TOPOLOGY_DIRECT);

    selected.topology = SC_COLLABORATION_INTENT_TOPOLOGY_RELAYED;
    assert_eq!(
        unsafe { sc_collaboration_intent_validate_draft_v1(&selected) },
        SC_OK
    );
}

#[test]
fn automatic_transport_returns_concrete_choice_or_typed_no_common_rejection() {
    let mut selected = draft();
    selected.transport_preference = SC_COLLABORATION_INTENT_TRANSPORT_AUTOMATIC;
    let product =
        profile(LEGACY_PRODUCT_BITS | SC_COLLABORATION_INTENT_BIT_TRANSPORT_LOWEST_LATENCY);
    let peer = profile(LEGACY_PEER_BITS);
    let mut resolved = resolved_output();
    let mut error = error_output();
    assert_eq!(
        resolve(&product, &peer, &selected, &mut resolved, &mut error),
        SC_OK
    );
    assert_eq!(
        resolved.transport_preference,
        SC_COLLABORATION_INTENT_TRANSPORT_RELIABLE
    );

    let product = profile(
        (LEGACY_PRODUCT_BITS & !SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE)
            | SC_COLLABORATION_INTENT_BIT_TRANSPORT_LOWEST_LATENCY,
    );
    assert_eq!(
        resolve(&product, &peer, &selected, &mut resolved, &mut error),
        SC_COLLABORATION_INTENT_REJECTED
    );
    assert_eq!(
        error.error_type,
        SC_COLLABORATION_INTENT_ERROR_INVALID_COMBINATION
    );
    assert_eq!(error.side, SC_COLLABORATION_INTENT_SIDE_NONE);
    assert_eq!(
        error.axis,
        SC_COLLABORATION_INTENT_AXIS_TRANSPORT_PREFERENCE
    );
    assert_eq!(error.value, SC_COLLABORATION_INTENT_TRANSPORT_AUTOMATIC);
}

#[test]
fn null_misalignment_alias_and_output_header_fail_without_partial_writes() {
    let product = profile(LEGACY_PRODUCT_BITS);
    let peer = profile(LEGACY_PEER_BITS);
    let selected = draft();
    let mut resolved = resolved_output();
    let mut error = error_output();

    assert_eq!(
        unsafe {
            sc_collaboration_intent_resolve_v1(
                ptr::null(),
                &peer,
                &selected,
                &mut resolved,
                &mut error,
            )
        },
        SC_INVALID_ARGUMENT
    );

    let original_resolved = resolved;
    let original_error = error;
    error.api_version += 1;
    let invalid_error = error;
    assert_eq!(
        resolve(&product, &peer, &selected, &mut resolved, &mut error),
        SC_UNSUPPORTED_VERSION
    );
    assert_eq!(resolved, original_resolved);
    assert_eq!(error, invalid_error);
    error = original_error;

    #[repr(C)]
    struct ExtendedResolved {
        prefix: ScCollaborationIntentResolvedV1,
        future: [u8; 8],
    }
    #[repr(C)]
    struct ExtendedError {
        prefix: ScCollaborationIntentErrorV1,
        future: [u8; 8],
    }
    let mut extended_resolved = ExtendedResolved {
        prefix: resolved_output(),
        future: [0xa5; 8],
    };
    extended_resolved.prefix.struct_size = size_of::<ExtendedResolved>() as u32;
    let mut extended_error = ExtendedError {
        prefix: error_output(),
        future: [0x5a; 8],
    };
    extended_error.prefix.struct_size = size_of::<ExtendedError>() as u32;
    assert_eq!(
        resolve(
            &product,
            &peer,
            &selected,
            &mut extended_resolved.prefix,
            &mut extended_error.prefix,
        ),
        SC_OK
    );
    assert_eq!(extended_resolved.future, [0xa5; 8]);
    assert_eq!(extended_error.future, [0x5a; 8]);

    let mut bytes = [0_u8; 64];
    let misaligned = unsafe {
        bytes
            .as_mut_ptr()
            .add(1)
            .cast::<ScCollaborationIntentDraftV1>()
    };
    assert_eq!(
        unsafe { sc_collaboration_intent_validate_draft_v1(misaligned) },
        SC_INVALID_ARGUMENT
    );

    let mut aliased = product;
    let aliased_pointer = ptr::addr_of_mut!(aliased);
    let status = unsafe {
        sc_collaboration_intent_resolve_v1(
            aliased_pointer,
            &peer,
            &selected,
            aliased_pointer.cast::<ScCollaborationIntentResolvedV1>(),
            &mut error,
        )
    };
    assert_eq!(status, SC_INVALID_ARGUMENT);
    assert_eq!(aliased, product);
}
