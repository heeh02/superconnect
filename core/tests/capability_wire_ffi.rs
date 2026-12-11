use std::mem::size_of;

use superconnect_core::{
    sc_capability_wire_decode_v1, sc_capability_wire_encode_v1, ScCapabilityEventV1,
    SC_API_VERSION_V1, SC_BUFFER_TOO_SMALL, SC_CAPABILITY_BIT_MEDIA_HOST,
    SC_CAPABILITY_BIT_PROJECTION_MIRROR, SC_CAPABILITY_BIT_TRANSPORT_TCP,
    SC_CAPABILITY_EVENT_OFFER, SC_CAPABILITY_PROJECTION_MIRROR, SC_CAPABILITY_ROLE_HOST,
    SC_CAPABILITY_ROLE_RECEIVER, SC_CAPABILITY_TRANSPORT_TCP, SC_INVALID_ARGUMENT, SC_OK,
};

fn offer() -> ScCapabilityEventV1 {
    ScCapabilityEventV1 {
        struct_size: size_of::<ScCapabilityEventV1>() as u32,
        api_version: SC_API_VERSION_V1,
        generation: u64::MAX,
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
    }
}

#[test]
fn capability_wire_ffi_two_call_and_decode_are_exact() {
    let input = offer();
    let mut needed = 0;
    assert_eq!(
        unsafe { sc_capability_wire_encode_v1(&input, std::ptr::null_mut(), 0, &mut needed) },
        SC_BUFFER_TOO_SMALL
    );
    let mut bytes = vec![0_u8; needed];
    assert_eq!(
        unsafe {
            sc_capability_wire_encode_v1(&input, bytes.as_mut_ptr(), bytes.len(), &mut needed)
        },
        SC_OK
    );
    let mut output = ScCapabilityEventV1 {
        struct_size: size_of::<ScCapabilityEventV1>() as u32,
        api_version: SC_API_VERSION_V1,
        ..ScCapabilityEventV1::default()
    };
    assert_eq!(
        unsafe { sc_capability_wire_decode_v1(bytes.as_ptr(), bytes.len(), &mut output) },
        SC_OK
    );
    assert_eq!(output, input);
}

#[test]
fn capability_wire_ffi_is_atomic_and_rejects_peer_hello() {
    let mut invalid = offer();
    invalid.event_type = 1;
    let mut needed = 77;
    assert_eq!(
        unsafe { sc_capability_wire_encode_v1(&invalid, std::ptr::null_mut(), 0, &mut needed) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(needed, 77);
    let before = offer();
    let mut output = before;
    let bad = br#"{"type":"capability","capabilityEnvelope":{}}"#;
    assert_eq!(
        unsafe { sc_capability_wire_decode_v1(bad.as_ptr(), bad.len(), &mut output) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(output, before);
}
