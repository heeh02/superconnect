use superconnect_core::{decode_auth_wire_v1, encode_auth_wire_v1, AuthWireMessageV1};

#[test]
fn auth_wire_round_trips_exact_messages() {
    let auth = AuthWireMessageV1::Auth {
        proof: [0; 32],
        challenge: [1; 32],
    };
    assert_eq!(
        encode_auth_wire_v1(auth.clone()).unwrap().as_str(),
        "{\"type\":\"auth\",\"proof\":\"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=\",\"macNonce\":\"AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=\"}"
    );
    assert_eq!(
        decode_auth_wire_v1(encode_auth_wire_v1(auth.clone()).unwrap().as_bytes()),
        Ok(auth)
    );

    let ack = AuthWireMessageV1::AuthAck { proof: [1; 32] };
    assert_eq!(
        decode_auth_wire_v1(encode_auth_wire_v1(ack.clone()).unwrap().as_bytes()),
        Ok(ack)
    );

    let pair = AuthWireMessageV1::PairSecret {
        sealed_secret: [2; 48],
        pairing_salt: [3; 16],
        aead_nonce: [4; 12],
    };
    assert_eq!(
        encode_auth_wire_v1(pair.clone()).unwrap().as_str(),
        "{\"type\":\"pair_secret\",\"encSecret\":\"AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgIC\",\"salt\":\"AwMDAwMDAwMDAwMDAwMDAw==\",\"aeadNonce\":\"BAQEBAQEBAQEBAQE\"}"
    );
    assert_eq!(
        decode_auth_wire_v1(encode_auth_wire_v1(pair.clone()).unwrap().as_bytes()),
        Ok(pair)
    );
}

#[test]
fn auth_wire_rejects_noncanonical_or_malformed_input() {
    for invalid in [
        b"{\"type\":\"auth_ack\",\"proof\":\"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\"}".as_slice(),
        b"{\"type\":\"auth_ack\",\"proof\":\"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=\",\"extra\":\"x\"}",
        b"{\"type\":\"auth\",\"proof\":\"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=\"}",
        b"{\"type\":\"pair_secret\",\"encSecret\":\"AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgIC\",\"salt\":\"AwMDAwMDAwMDAwMDAwMDAw==\",\"aeadNonce\":\"BAQEBAQEBAQEBAQEA\"}",
        b"{\"type\":\"auth_ack\",\"proof\":\"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\\u0041=\"}",
    ] {
        assert!(decode_auth_wire_v1(invalid).is_err());
    }
}
