use std::mem::{size_of, transmute};
use std::ptr;

use serde_json::Value;
use superconnect_core::*;

fn intent_vectors() -> Value {
    serde_json::from_str(include_str!(
        "../../proto/capability-intent-v2-vectors.json"
    ))
    .unwrap()
}

fn profile_vectors() -> Value {
    serde_json::from_str(include_str!(
        "../../proto/capability-intent-profile-v2-vectors.json"
    ))
    .unwrap()
}

fn first_intent_wire() -> String {
    intent_vectors()["validVectors"][0]["canonicalJson"]
        .as_str()
        .unwrap()
        .to_owned()
}

fn first_profile_wire() -> String {
    profile_vectors()["validVectors"][0]["canonicalJson"]
        .as_str()
        .unwrap()
        .to_owned()
}

fn prepared_event() -> ScCapabilityIntentEventV2 {
    ScCapabilityIntentEventV2 {
        struct_size: size_of::<ScCapabilityIntentEventV2>() as u32,
        api_version: SC_CAPABILITY_INTENT_API_VERSION_V2,
        generation: u64::MAX,
        negotiation_version: u16::MAX,
        event_type: u8::MAX,
        has_negotiation_version: u8::MAX,
        offerer_role: u8::MAX,
        selector_role: u8::MAX,
        projection: u8::MAX,
        transport: u8::MAX,
        local_role: u8::MAX,
        source_topology: u8::MAX,
        sink_presentation: u8::MAX,
        input_policy: u8::MAX,
        transport_preference: u8::MAX,
        topology: u8::MAX,
        reserved0: [u8::MAX; 2],
        reserved1: u64::MAX,
    }
}

fn prepared_profile() -> ScCapabilityIntentProfileV2 {
    ScCapabilityIntentProfileV2 {
        struct_size: size_of::<ScCapabilityIntentProfileV2>() as u32,
        api_version: SC_CAPABILITY_INTENT_API_VERSION_V2,
        generation: u64::MAX,
        capabilities: u64::MAX,
        sender_role: u8::MAX,
        reserved: [u8::MAX; 7],
    }
}

fn decode_event(bytes: &[u8]) -> ScCapabilityIntentEventV2 {
    let mut output = prepared_event();
    assert_eq!(
        unsafe { sc_capability_intent_wire_decode_v2(bytes.as_ptr(), bytes.len(), &mut output) },
        SC_OK
    );
    output
}

fn decode_profile(bytes: &[u8]) -> ScCapabilityIntentProfileV2 {
    let mut output = prepared_profile();
    assert_eq!(
        unsafe {
            sc_capability_intent_profile_wire_decode_v2(bytes.as_ptr(), bytes.len(), &mut output)
        },
        SC_OK
    );
    output
}

fn encode_event(event: &ScCapabilityIntentEventV2) -> Vec<u8> {
    let mut needed = usize::MAX;
    assert_eq!(
        unsafe { sc_capability_intent_wire_encode_v2(event, ptr::null_mut(), 0, &mut needed) },
        SC_BUFFER_TOO_SMALL
    );
    let mut output = vec![0xa5; needed];
    assert_eq!(
        unsafe {
            sc_capability_intent_wire_encode_v2(
                event,
                output.as_mut_ptr(),
                output.len(),
                &mut needed,
            )
        },
        SC_OK
    );
    assert_eq!(needed, output.len());
    output
}

fn encode_profile(profile: &ScCapabilityIntentProfileV2) -> Vec<u8> {
    let mut needed = usize::MAX;
    assert_eq!(
        unsafe {
            sc_capability_intent_profile_wire_encode_v2(profile, ptr::null_mut(), 0, &mut needed)
        },
        SC_BUFFER_TOO_SMALL
    );
    let mut output = vec![0xa5; needed];
    assert_eq!(
        unsafe {
            sc_capability_intent_profile_wire_encode_v2(
                profile,
                output.as_mut_ptr(),
                output.len(),
                &mut needed,
            )
        },
        SC_OK
    );
    assert_eq!(needed, output.len());
    output
}

#[test]
fn wire_ffi_round_trips_every_canonical_vector() {
    for vector in intent_vectors()["validVectors"].as_array().unwrap() {
        let canonical = vector["canonicalJson"].as_str().unwrap();
        let expected = &vector["expected"];
        let decoded = decode_event(canonical.as_bytes());
        assert_eq!(
            decoded.struct_size as usize,
            size_of::<ScCapabilityIntentEventV2>()
        );
        assert_eq!(decoded.api_version, SC_CAPABILITY_INTENT_API_VERSION_V2);
        assert_eq!(
            decoded.generation.to_string(),
            expected["generation"].as_str().unwrap()
        );
        assert_eq!(
            decoded.event_type as u64,
            expected["kind"].as_u64().unwrap() + 1
        );
        assert_eq!(decoded.has_negotiation_version, 1);
        assert_eq!(decoded.negotiation_version, 2);
        assert_eq!(
            decoded.offerer_role as u64,
            expected["offererRole"].as_u64().unwrap()
        );
        assert_eq!(
            decoded.selector_role as u64,
            expected["selectorRole"].as_u64().unwrap()
        );
        assert_eq!(
            decoded.local_role as u64,
            expected["localRole"].as_u64().unwrap()
        );
        assert_eq!(decoded.reserved0, [0; 2]);
        assert_eq!(decoded.reserved1, 0);
        assert_eq!(encode_event(&decoded), canonical.as_bytes());
    }

    for vector in profile_vectors()["validVectors"].as_array().unwrap() {
        let canonical = vector["canonicalJson"].as_str().unwrap();
        let expected = &vector["expected"];
        let decoded = decode_profile(canonical.as_bytes());
        assert_eq!(
            decoded.struct_size as usize,
            size_of::<ScCapabilityIntentProfileV2>()
        );
        assert_eq!(decoded.api_version, SC_CAPABILITY_INTENT_API_VERSION_V2);
        assert_eq!(
            decoded.generation.to_string(),
            expected["generation"].as_str().unwrap()
        );
        assert_eq!(
            decoded.capabilities.to_string(),
            expected["capabilityBits"].as_str().unwrap()
        );
        assert_eq!(
            decoded.sender_role as u64,
            expected["senderRole"].as_u64().unwrap()
        );
        assert_eq!(decoded.reserved, [0; 7]);
        assert_eq!(encode_profile(&decoded), canonical.as_bytes());
    }
}

#[test]
fn strict_invalid_and_oversize_wire_inputs_leave_outputs_unchanged() {
    for vector in intent_vectors()["invalidVectors"].as_array().unwrap() {
        let input = vector["json"].as_str().unwrap().as_bytes();
        let mut output = prepared_event();
        let before = output;
        assert_eq!(
            unsafe {
                sc_capability_intent_wire_decode_v2(input.as_ptr(), input.len(), &mut output)
            },
            SC_INVALID_ARGUMENT,
            "{}",
            vector["name"]
        );
        assert_eq!(output, before);
    }
    for vector in profile_vectors()["invalidVectors"].as_array().unwrap() {
        let input = vector["json"].as_str().unwrap().as_bytes();
        let mut output = prepared_profile();
        let before = output;
        assert_eq!(
            unsafe {
                sc_capability_intent_profile_wire_decode_v2(
                    input.as_ptr(),
                    input.len(),
                    &mut output,
                )
            },
            SC_INVALID_ARGUMENT,
            "{}",
            vector["name"]
        );
        assert_eq!(output, before);
    }

    let mut event = prepared_event();
    let event_before = event;
    let oversized_intent = [b'x'; 1025];
    assert_eq!(
        unsafe {
            sc_capability_intent_wire_decode_v2(
                oversized_intent.as_ptr(),
                oversized_intent.len(),
                &mut event,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(event, event_before);

    let mut profile = prepared_profile();
    let profile_before = profile;
    let oversized_profile = [b'x'; 769];
    assert_eq!(
        unsafe {
            sc_capability_intent_profile_wire_decode_v2(
                oversized_profile.as_ptr(),
                oversized_profile.len(),
                &mut profile,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(profile, profile_before);
}

#[test]
fn encode_short_buffer_reports_needed_without_touching_buffer() {
    let canonical = first_intent_wire();
    let event = decode_event(canonical.as_bytes());
    let mut output = vec![0xa5; canonical.len() - 1];
    let before = output.clone();
    let mut needed = usize::MAX;
    assert_eq!(
        unsafe {
            sc_capability_intent_wire_encode_v2(
                &event,
                output.as_mut_ptr(),
                output.len(),
                &mut needed,
            )
        },
        SC_BUFFER_TOO_SMALL
    );
    assert_eq!(needed, canonical.len());
    assert_eq!(output, before);

    let canonical = first_profile_wire();
    let profile = decode_profile(canonical.as_bytes());
    let mut output = vec![0x5a; canonical.len() - 1];
    let before = output.clone();
    needed = usize::MAX;
    assert_eq!(
        unsafe {
            sc_capability_intent_profile_wire_encode_v2(
                &profile,
                output.as_mut_ptr(),
                output.len(),
                &mut needed,
            )
        },
        SC_BUFFER_TOO_SMALL
    );
    assert_eq!(needed, canonical.len());
    assert_eq!(output, before);
}

#[test]
fn invalid_structs_peer_hello_nulls_and_aliases_fail_without_mutation() {
    let canonical = first_intent_wire();
    let valid = decode_event(canonical.as_bytes());
    let hello = ScCapabilityIntentEventV2 {
        event_type: SC_CAPABILITY_INTENT_EVENT_PEER_HELLO,
        offerer_role: 0,
        selector_role: 0,
        projection: 0,
        transport: 0,
        local_role: 0,
        source_topology: 0,
        sink_presentation: 0,
        input_policy: 0,
        transport_preference: 0,
        topology: 0,
        ..valid
    };
    let mut wire_output = [0xa5; 1024];
    let wire_before = wire_output;
    let mut needed = usize::MAX;
    assert_eq!(
        unsafe {
            sc_capability_intent_wire_encode_v2(
                &hello,
                wire_output.as_mut_ptr(),
                wire_output.len(),
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(wire_output, wire_before);
    assert_eq!(needed, usize::MAX);

    let wrong_version = ScCapabilityIntentEventV2 {
        api_version: 1,
        ..valid
    };
    assert_eq!(
        unsafe {
            sc_capability_intent_wire_encode_v2(
                &wrong_version,
                wire_output.as_mut_ptr(),
                wire_output.len(),
                &mut needed,
            )
        },
        SC_UNSUPPORTED_VERSION
    );
    assert_eq!(wire_output, wire_before);
    assert_eq!(needed, usize::MAX);

    let profile = decode_profile(first_profile_wire().as_bytes());
    for (invalid, expected_status) in [
        (
            ScCapabilityIntentProfileV2 {
                api_version: 1,
                ..profile
            },
            SC_UNSUPPORTED_VERSION,
        ),
        (
            ScCapabilityIntentProfileV2 {
                capabilities: 1 << 63,
                ..profile
            },
            SC_INVALID_ARGUMENT,
        ),
        (
            ScCapabilityIntentProfileV2 {
                reserved: [1, 0, 0, 0, 0, 0, 0],
                ..profile
            },
            SC_INVALID_ARGUMENT,
        ),
    ] {
        needed = usize::MAX;
        assert_eq!(
            unsafe {
                sc_capability_intent_profile_wire_encode_v2(
                    &invalid,
                    wire_output.as_mut_ptr(),
                    wire_output.len(),
                    &mut needed,
                )
            },
            expected_status
        );
        assert_eq!(wire_output, wire_before);
        assert_eq!(needed, usize::MAX);
    }

    assert_eq!(
        unsafe {
            sc_capability_intent_wire_encode_v2(
                &valid,
                ptr::null_mut(),
                canonical.len(),
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(needed, usize::MAX);

    let mut aliased_event = valid;
    let aliased_before = aliased_event;
    assert_eq!(
        unsafe {
            let pointer = &mut aliased_event as *mut ScCapabilityIntentEventV2;
            sc_capability_intent_wire_encode_v2(
                pointer,
                pointer.cast(),
                size_of::<ScCapabilityIntentEventV2>(),
                &mut needed,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(aliased_event, aliased_before);
    assert_eq!(needed, usize::MAX);

    let mut aliased_storage = [usize::MAX; 128];
    let aliased_before = aliased_storage;
    assert_eq!(
        unsafe {
            sc_capability_intent_wire_encode_v2(
                &valid,
                aliased_storage.as_mut_ptr().cast(),
                canonical.len(),
                aliased_storage.as_mut_ptr(),
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(aliased_storage, aliased_before);
}

#[test]
fn decode_requires_versioned_disjoint_outputs_for_both_wire_types() {
    let canonical = first_intent_wire();
    let mut wrong_version = ScCapabilityIntentEventV2 {
        api_version: 1,
        ..prepared_event()
    };
    let before = wrong_version;
    assert_eq!(
        unsafe {
            sc_capability_intent_wire_decode_v2(
                canonical.as_ptr(),
                canonical.len(),
                &mut wrong_version,
            )
        },
        SC_UNSUPPORTED_VERSION
    );
    assert_eq!(wrong_version, before);

    let mut storage = [0_u64; 128];
    let output = storage.as_mut_ptr().cast::<ScCapabilityIntentEventV2>();
    unsafe {
        (*output).struct_size = size_of::<ScCapabilityIntentEventV2>() as u32;
        (*output).api_version = SC_CAPABILITY_INTENT_API_VERSION_V2;
        ptr::copy_nonoverlapping(
            canonical.as_ptr(),
            storage.as_mut_ptr().cast::<u8>().add(32),
            canonical.len(),
        );
    }
    let before = storage;
    assert_eq!(
        unsafe {
            sc_capability_intent_wire_decode_v2(
                storage.as_ptr().cast::<u8>().add(32),
                canonical.len(),
                output,
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(storage, before);

    let canonical = first_profile_wire();
    let mut profile = prepared_profile();
    let before = profile;
    assert_eq!(
        unsafe { sc_capability_intent_profile_wire_decode_v2(ptr::null(), 1, &mut profile) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(profile, before);

    let mut bytes = [0_u8; size_of::<ScCapabilityIntentProfileV2>() + 1];
    let misaligned = unsafe {
        bytes
            .as_mut_ptr()
            .add(1)
            .cast::<ScCapabilityIntentProfileV2>()
    };
    assert_eq!(
        unsafe {
            sc_capability_intent_profile_wire_decode_v2(
                canonical.as_ptr(),
                canonical.len(),
                misaligned,
            )
        },
        SC_INVALID_ARGUMENT
    );

    // Keep this compile-time assertion local so the test cannot silently rely on padding.
    let _: [u8; 32] = unsafe { transmute(ScCapabilityIntentProfileV2::default()) };
}
