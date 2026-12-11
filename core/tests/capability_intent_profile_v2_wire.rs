use serde_json::Value;
use superconnect_core::capability::{
    decode_capability_intent_profile_wire_v2, encode_capability_intent_profile_wire_v2,
    CapabilityIntentProfileWireErrorV2, CapabilityIntentProfileWireMessageV2,
};
use superconnect_core::collaboration_intent::{LocalRole, ProductCapabilityProfile};

fn vectors() -> Value {
    serde_json::from_str(include_str!(
        "../../proto/capability-intent-profile-v2-vectors.json"
    ))
    .expect("capability intent profile v2 vectors must be JSON")
}

#[test]
fn shared_profile_vectors_round_trip_as_peer_facts() {
    for vector in vectors()["validVectors"].as_array().unwrap() {
        let name = vector["name"].as_str().unwrap();
        let canonical = vector["canonicalJson"].as_str().unwrap();
        let expected = &vector["expected"];
        let decoded = decode_capability_intent_profile_wire_v2(canonical.as_bytes())
            .unwrap_or_else(|error| panic!("{name} failed: {error:?}"));
        assert_eq!(
            decoded.generation().get().to_string(),
            expected["generation"].as_str().unwrap(),
            "{name}"
        );
        assert_eq!(
            decoded.sender_role() as u8,
            expected["senderRole"].as_u64().unwrap() as u8,
            "{name}"
        );
        assert_eq!(
            decoded.peer_profile().capabilities().bits().to_string(),
            expected["capabilityBits"].as_str().unwrap(),
            "{name}"
        );
        assert_eq!(
            encode_capability_intent_profile_wire_v2(decoded).unwrap(),
            canonical,
            "{name}"
        );
    }
}

#[test]
fn shared_invalid_profile_vectors_fail_closed() {
    for vector in vectors()["invalidVectors"].as_array().unwrap() {
        let name = vector["name"].as_str().unwrap();
        let input = vector["json"].as_str().unwrap();
        assert!(
            decode_capability_intent_profile_wire_v2(input.as_bytes()).is_err(),
            "{name}"
        );
    }
}

#[test]
fn sender_constructor_preserves_only_the_product_authorized_profile() {
    let canonical = vectors()["validVectors"][0]["canonicalJson"]
        .as_str()
        .unwrap()
        .to_owned();
    let decoded = decode_capability_intent_profile_wire_v2(canonical.as_bytes()).unwrap();
    let product = ProductCapabilityProfile::new(decoded.peer_profile().capabilities()).unwrap();
    let advertisement = CapabilityIntentProfileWireMessageV2::try_from_product_profile(
        decoded.generation(),
        LocalRole::Source,
        product,
    )
    .unwrap();
    assert_eq!(
        advertisement.peer_profile().capabilities(),
        product.capabilities()
    );
    assert_eq!(
        encode_capability_intent_profile_wire_v2(advertisement).unwrap(),
        canonical
    );
    assert_eq!(
        CapabilityIntentProfileWireMessageV2::try_from_product_profile(
            decoded.generation(),
            LocalRole::Sink,
            product,
        ),
        Err(CapabilityIntentProfileWireErrorV2::InvariantViolation)
    );
}
