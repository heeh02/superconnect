use std::mem::{align_of, offset_of, size_of};
use std::ptr;

use serde_json::Value;
use superconnect_core::{
    sc_auth_p256_public_from_private_v1, sc_auth_pair_key_derive_v1, sc_auth_pair_secret_open_v1,
    sc_auth_pair_secret_seal_v1, sc_auth_peer_id_validate_v1, sc_auth_proof_create_v1,
    sc_auth_proof_verify_v1, ScAuthOpenRequestV1, ScAuthP256PrivateRequestV1,
    ScAuthP256PublicKeyV1, ScAuthPairKeyDeriveRequestV1, ScAuthPairKeyV1, ScAuthPairSecretV1,
    ScAuthPeerIdV1, ScAuthProofCreateRequestV1, ScAuthProofV1, ScAuthProofVerifyRequestV1,
    ScAuthSealRequestV1, ScAuthSealedPairSecretV1, SC_API_VERSION_V1, SC_AUTHENTICATION_FAILED,
    SC_INVALID_ARGUMENT, SC_OK, SC_UNSUPPORTED_VERSION,
};

fn vectors() -> Value {
    serde_json::from_str(include_str!("../../proto/auth-vectors.json"))
        .expect("auth vectors must remain valid JSON")
}

fn hex(value: &str) -> Vec<u8> {
    assert_eq!(value.len() % 2, 0);
    value
        .as_bytes()
        .chunks_exact(2)
        .map(|pair| u8::from_str_radix(std::str::from_utf8(pair).unwrap(), 16).unwrap())
        .collect()
}

fn b64_value(value: u8) -> u8 {
    match value {
        b'A'..=b'Z' => value - b'A',
        b'a'..=b'z' => value - b'a' + 26,
        b'0'..=b'9' => value - b'0' + 52,
        b'+' => 62,
        b'/' => 63,
        _ => panic!("invalid base64 fixture"),
    }
}

fn b64(value: &str) -> Vec<u8> {
    let bytes = value.as_bytes();
    assert_eq!(bytes.len() % 4, 0);
    let mut output = Vec::with_capacity(bytes.len() / 4 * 3);
    for chunk in bytes.chunks_exact(4) {
        let a = b64_value(chunk[0]);
        let b = b64_value(chunk[1]);
        output.push((a << 2) | (b >> 4));
        if chunk[2] != b'=' {
            let c = b64_value(chunk[2]);
            output.push((b << 4) | (c >> 2));
            if chunk[3] != b'=' {
                output.push((c << 6) | b64_value(chunk[3]));
            }
        }
    }
    output
}

fn bytes<const N: usize>(value: Vec<u8>) -> [u8; N] {
    value
        .try_into()
        .unwrap_or_else(|value: Vec<u8>| panic!("fixture length {}, expected {N}", value.len()))
}

fn peer(value: &str) -> ScAuthPeerIdV1 {
    let value = value.as_bytes();
    let mut peer_id = ScAuthPeerIdV1 {
        struct_size: size_of::<ScAuthPeerIdV1>() as u32,
        api_version: SC_API_VERSION_V1,
        length: value.len() as u32,
        reserved: 0,
        bytes: [0; 128],
    };
    peer_id.bytes[..value.len()].copy_from_slice(value);
    peer_id
}

fn proof_slot() -> ScAuthProofV1 {
    ScAuthProofV1 {
        struct_size: size_of::<ScAuthProofV1>() as u32,
        api_version: SC_API_VERSION_V1,
        proof: [0xa5; 32],
    }
}

fn public_slot() -> ScAuthP256PublicKeyV1 {
    ScAuthP256PublicKeyV1 {
        struct_size: size_of::<ScAuthP256PublicKeyV1>() as u32,
        api_version: SC_API_VERSION_V1,
        public_key: [0xa5; 65],
        reserved: [0xa5; 7],
    }
}

fn key_slot() -> ScAuthPairKeyV1 {
    ScAuthPairKeyV1 {
        struct_size: size_of::<ScAuthPairKeyV1>() as u32,
        api_version: SC_API_VERSION_V1,
        pair_key: [0xa5; 32],
    }
}

fn sealed_slot() -> ScAuthSealedPairSecretV1 {
    ScAuthSealedPairSecretV1 {
        struct_size: size_of::<ScAuthSealedPairSecretV1>() as u32,
        api_version: SC_API_VERSION_V1,
        sealed_secret: [0xa5; 48],
    }
}

fn secret_slot() -> ScAuthPairSecretV1 {
    ScAuthPairSecretV1 {
        struct_size: size_of::<ScAuthPairSecretV1>() as u32,
        api_version: SC_API_VERSION_V1,
        pair_secret: [0xa5; 32],
    }
}

#[test]
fn auth_ffi_structs_have_one_fixed_layout_on_every_c_abi() {
    assert_eq!(size_of::<ScAuthPeerIdV1>(), 144);
    assert_eq!(size_of::<ScAuthProofCreateRequestV1>(), 344);
    assert_eq!(size_of::<ScAuthProofVerifyRequestV1>(), 376);
    assert_eq!(size_of::<ScAuthP256PrivateRequestV1>(), 40);
    assert_eq!(size_of::<ScAuthPairKeyDeriveRequestV1>(), 128);
    assert_eq!(size_of::<ScAuthSealRequestV1>(), 88);
    assert_eq!(size_of::<ScAuthOpenRequestV1>(), 104);
    assert_eq!(size_of::<ScAuthProofV1>(), 40);
    assert_eq!(size_of::<ScAuthP256PublicKeyV1>(), 80);
    assert_eq!(size_of::<ScAuthPairKeyV1>(), 40);
    assert_eq!(size_of::<ScAuthSealedPairSecretV1>(), 56);
    assert_eq!(size_of::<ScAuthPairSecretV1>(), 40);
    assert_eq!(align_of::<ScAuthPeerIdV1>(), 4);
    assert_eq!(align_of::<ScAuthProofCreateRequestV1>(), 4);
    assert_eq!(align_of::<ScAuthProofVerifyRequestV1>(), 4);
    assert_eq!(align_of::<ScAuthPairKeyDeriveRequestV1>(), 4);
    assert_eq!(align_of::<ScAuthOpenRequestV1>(), 4);
    assert_eq!(offset_of!(ScAuthPeerIdV1, bytes), 16);
    assert_eq!(offset_of!(ScAuthProofCreateRequestV1, pair_secret), 24);
    assert_eq!(offset_of!(ScAuthProofVerifyRequestV1, proof), 344);
    assert_eq!(
        offset_of!(ScAuthPairKeyDeriveRequestV1, peer_public_key),
        40
    );
    assert_eq!(offset_of!(ScAuthOpenRequestV1, pair_key), 56);
}

#[test]
fn proof_ffi_replays_directional_auth_vectors_byte_for_byte() {
    let document = vectors();
    let hmac = &document["hmac"];
    let prover = peer(hmac["macPeerId"].as_str().unwrap());
    let verifier = peer(hmac["tabletPeerId"].as_str().unwrap());
    let request = ScAuthProofCreateRequestV1 {
        struct_size: size_of::<ScAuthProofCreateRequestV1>() as u32,
        api_version: SC_API_VERSION_V1,
        prover_id_length: prover.length,
        verifier_id_length: verifier.length,
        reserved: [0; 2],
        pair_secret: bytes(hex(hmac["secretHex"].as_str().unwrap())),
        nonce: bytes(b64(hmac["nonceB64"].as_str().unwrap())),
        prover_id: prover.bytes,
        verifier_id: verifier.bytes,
    };
    let expected: [u8; 32] = bytes(b64(hmac["proofMacB64"].as_str().unwrap()));
    let mut output = proof_slot();
    assert_eq!(
        unsafe { sc_auth_proof_create_v1(&request, &mut output) },
        SC_OK
    );
    assert_eq!(output.proof, expected);

    let mut verify = ScAuthProofVerifyRequestV1 {
        struct_size: size_of::<ScAuthProofVerifyRequestV1>() as u32,
        api_version: SC_API_VERSION_V1,
        prover_id_length: request.prover_id_length,
        verifier_id_length: request.verifier_id_length,
        reserved: [0; 2],
        pair_secret: request.pair_secret,
        nonce: request.nonce,
        prover_id: request.prover_id,
        verifier_id: request.verifier_id,
        proof: expected,
    };
    assert_eq!(unsafe { sc_auth_proof_verify_v1(&verify) }, SC_OK);

    verify.prover_id_length = verifier.length;
    verify.verifier_id_length = prover.length;
    verify.prover_id = verifier.bytes;
    verify.verifier_id = prover.bytes;
    assert_eq!(
        unsafe { sc_auth_proof_verify_v1(&verify) },
        SC_AUTHENTICATION_FAILED
    );
    verify.prover_id_length = prover.length;
    verify.verifier_id_length = verifier.length;
    verify.prover_id = prover.bytes;
    verify.verifier_id = verifier.bytes;
    verify.proof[7] ^= 0x80;
    assert_eq!(
        unsafe { sc_auth_proof_verify_v1(&verify) },
        SC_AUTHENTICATION_FAILED
    );
}

#[test]
fn p256_hkdf_and_aes_ffi_replay_pairing_vectors_byte_for_byte() {
    let document = vectors();
    let ecdh = &document["ecdh"];
    let scalar: [u8; 32] = bytes(hex(ecdh["macEphScalarHex"].as_str().unwrap()));
    let expected_public: [u8; 65] = bytes(b64(ecdh["macEphPubB64"].as_str().unwrap()));
    let public_request = ScAuthP256PrivateRequestV1 {
        struct_size: size_of::<ScAuthP256PrivateRequestV1>() as u32,
        api_version: SC_API_VERSION_V1,
        private_scalar: scalar,
    };
    let mut public = public_slot();
    assert_eq!(
        unsafe { sc_auth_p256_public_from_private_v1(&public_request, &mut public) },
        SC_OK
    );
    assert_eq!(public.public_key, expected_public);
    assert_eq!(public.reserved, [0; 7]);

    let derive = ScAuthPairKeyDeriveRequestV1 {
        struct_size: size_of::<ScAuthPairKeyDeriveRequestV1>() as u32,
        api_version: SC_API_VERSION_V1,
        private_scalar: scalar,
        peer_public_key: bytes(b64(ecdh["tabletEphPubB64"].as_str().unwrap())),
        pairing_salt: bytes(b64(ecdh["saltB64"].as_str().unwrap())),
        reserved: [0; 7],
    };
    let expected_key: [u8; 32] = bytes(hex(ecdh["ecdhKeyHex"].as_str().unwrap()));
    let mut key = key_slot();
    assert_eq!(
        unsafe { sc_auth_pair_key_derive_v1(&derive, &mut key) },
        SC_OK
    );
    assert_eq!(key.pair_key, expected_key);

    let secret: [u8; 32] = bytes(hex(ecdh["plaintextSecretHex"].as_str().unwrap()));
    let nonce: [u8; 12] = bytes(b64(ecdh["aeadNonceB64"].as_str().unwrap()));
    let seal = ScAuthSealRequestV1 {
        struct_size: size_of::<ScAuthSealRequestV1>() as u32,
        api_version: SC_API_VERSION_V1,
        pair_secret: secret,
        pair_key: expected_key,
        nonce,
        reserved: [0; 4],
    };
    let expected_sealed: [u8; 48] = bytes(b64(ecdh["encSecretB64"].as_str().unwrap()));
    let mut sealed = sealed_slot();
    assert_eq!(
        unsafe { sc_auth_pair_secret_seal_v1(&seal, &mut sealed) },
        SC_OK
    );
    assert_eq!(sealed.sealed_secret, expected_sealed);

    let mut open = ScAuthOpenRequestV1 {
        struct_size: size_of::<ScAuthOpenRequestV1>() as u32,
        api_version: SC_API_VERSION_V1,
        sealed_secret: expected_sealed,
        pair_key: expected_key,
        nonce,
        reserved: [0; 4],
    };
    let mut opened = secret_slot();
    assert_eq!(
        unsafe { sc_auth_pair_secret_open_v1(&open, &mut opened) },
        SC_OK
    );
    assert_eq!(opened.pair_secret, secret);

    opened = secret_slot();
    let sentinel_size = opened.struct_size;
    let sentinel_version = opened.api_version;
    let sentinel_secret = opened.pair_secret;
    open.sealed_secret[47] ^= 1;
    assert_eq!(
        unsafe { sc_auth_pair_secret_open_v1(&open, &mut opened) },
        SC_AUTHENTICATION_FAILED
    );
    assert_eq!(opened.struct_size, sentinel_size);
    assert_eq!(opened.api_version, sentinel_version);
    assert_eq!(opened.pair_secret, sentinel_secret);
}

#[test]
fn peer_validation_is_strict_utf8_canonical_and_bounded() {
    assert_eq!(
        unsafe { sc_auth_peer_id_validate_v1(&peer("设备-a")) },
        SC_OK
    );

    let mut empty = peer("a");
    empty.length = 0;
    assert_eq!(
        unsafe { sc_auth_peer_id_validate_v1(&empty) },
        SC_INVALID_ARGUMENT
    );
    let mut oversized = peer("a");
    oversized.length = 129;
    assert_eq!(
        unsafe { sc_auth_peer_id_validate_v1(&oversized) },
        SC_INVALID_ARGUMENT
    );
    let mut delimiter = peer("left|right");
    assert_eq!(
        unsafe { sc_auth_peer_id_validate_v1(&delimiter) },
        SC_INVALID_ARGUMENT
    );
    delimiter = peer("peer\u{7f}");
    assert_eq!(
        unsafe { sc_auth_peer_id_validate_v1(&delimiter) },
        SC_INVALID_ARGUMENT
    );
    let mut invalid_utf8 = peer("ab");
    invalid_utf8.bytes[..2].copy_from_slice(&[0xf0, 0x28]);
    assert_eq!(
        unsafe { sc_auth_peer_id_validate_v1(&invalid_utf8) },
        SC_INVALID_ARGUMENT
    );
    let mut noncanonical_tail = peer("a");
    noncanonical_tail.bytes[1] = 1;
    assert_eq!(
        unsafe { sc_auth_peer_id_validate_v1(&noncanonical_tail) },
        SC_INVALID_ARGUMENT
    );
    let mut reserved = peer("a");
    reserved.reserved = 1;
    assert_eq!(
        unsafe { sc_auth_peer_id_validate_v1(&reserved) },
        SC_INVALID_ARGUMENT
    );
}

#[repr(C, align(4))]
struct VersionPrefix {
    struct_size: u32,
    api_version: u32,
}

#[repr(C)]
struct ExtendedProof {
    known: ScAuthProofV1,
    future: [u32; 2],
}

#[test]
fn malformed_versions_reserved_aliases_and_keys_fail_without_output_writes() {
    assert_eq!(
        unsafe { sc_auth_peer_id_validate_v1(ptr::null()) },
        SC_INVALID_ARGUMENT
    );
    let mut wrong_version = peer("peer");
    wrong_version.api_version = 99;
    assert_eq!(
        unsafe { sc_auth_peer_id_validate_v1(&wrong_version) },
        SC_UNSUPPORTED_VERSION
    );
    let mut short = VersionPrefix {
        struct_size: size_of::<VersionPrefix>() as u32,
        api_version: SC_API_VERSION_V1,
    };
    assert_eq!(
        unsafe {
            sc_auth_peer_id_validate_v1((&mut short as *mut VersionPrefix).cast::<ScAuthPeerIdV1>())
        },
        SC_INVALID_ARGUMENT
    );
    let misaligned_bytes = [0_u8; size_of::<ScAuthPeerIdV1>() + 1];
    assert_eq!(
        unsafe {
            sc_auth_peer_id_validate_v1(misaligned_bytes.as_ptr().add(1).cast::<ScAuthPeerIdV1>())
        },
        SC_INVALID_ARGUMENT
    );

    let document = vectors();
    let hmac = &document["hmac"];
    let prover = peer(hmac["macPeerId"].as_str().unwrap());
    let verifier = peer(hmac["tabletPeerId"].as_str().unwrap());
    let mut proof_request = ScAuthProofCreateRequestV1 {
        struct_size: size_of::<ScAuthProofCreateRequestV1>() as u32,
        api_version: SC_API_VERSION_V1,
        prover_id_length: prover.length,
        verifier_id_length: verifier.length,
        reserved: [0; 2],
        pair_secret: bytes(hex(hmac["secretHex"].as_str().unwrap())),
        nonce: bytes(b64(hmac["nonceB64"].as_str().unwrap())),
        prover_id: prover.bytes,
        verifier_id: verifier.bytes,
    };
    let sentinel = proof_slot();
    let mut proof = sentinel;
    proof_request.reserved[0] = 1;
    assert_eq!(
        unsafe { sc_auth_proof_create_v1(&proof_request, &mut proof) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(proof, sentinel);
    proof_request.reserved = [0; 2];
    assert_eq!(
        unsafe {
            sc_auth_proof_create_v1(
                &proof_request,
                (&proof_request as *const ScAuthProofCreateRequestV1)
                    .cast_mut()
                    .cast::<ScAuthProofV1>(),
            )
        },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_auth_proof_create_v1(ptr::null(), &mut proof) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(
        unsafe { sc_auth_proof_create_v1(&proof_request, ptr::null_mut()) },
        SC_INVALID_ARGUMENT
    );
    proof.api_version = 99;
    assert_eq!(
        unsafe { sc_auth_proof_create_v1(&proof_request, &mut proof) },
        SC_UNSUPPORTED_VERSION
    );

    let mut extended = ExtendedProof {
        known: ScAuthProofV1 {
            struct_size: size_of::<ExtendedProof>() as u32,
            ..proof_slot()
        },
        future: [0x1122_3344, 0x5566_7788],
    };
    assert_eq!(
        unsafe { sc_auth_proof_create_v1(&proof_request, &mut extended.known) },
        SC_OK
    );
    assert_eq!(extended.future, [0x1122_3344, 0x5566_7788]);

    let invalid_private = ScAuthP256PrivateRequestV1 {
        struct_size: size_of::<ScAuthP256PrivateRequestV1>() as u32,
        api_version: SC_API_VERSION_V1,
        private_scalar: [0; 32],
    };
    let public_sentinel = public_slot();
    let mut public = public_sentinel;
    assert_eq!(
        unsafe { sc_auth_p256_public_from_private_v1(&invalid_private, &mut public) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(public, public_sentinel);

    let mut invalid_public = ScAuthPairKeyDeriveRequestV1 {
        struct_size: size_of::<ScAuthPairKeyDeriveRequestV1>() as u32,
        api_version: SC_API_VERSION_V1,
        private_scalar: [1; 32],
        peer_public_key: [0; 65],
        pairing_salt: [0; 16],
        reserved: [0; 7],
    };
    invalid_public.peer_public_key[0] = 4;
    let mut key = key_slot();
    let key_sentinel_size = key.struct_size;
    let key_sentinel_version = key.api_version;
    let key_sentinel = key.pair_key;
    assert_eq!(
        unsafe { sc_auth_pair_key_derive_v1(&invalid_public, &mut key) },
        SC_INVALID_ARGUMENT
    );
    assert_eq!(key.struct_size, key_sentinel_size);
    assert_eq!(key.api_version, key_sentinel_version);
    assert_eq!(key.pair_key, key_sentinel);
}
