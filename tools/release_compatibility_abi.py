#!/usr/bin/env python3
"""Canonical release evidence surface for the portable core compatibility ABI."""

from __future__ import annotations


CAPABILITY_WIRE_CODEC_ABI_SYMBOLS = frozenset({
    "sc_capability_intent_profile_wire_decode_v2",
    "sc_capability_intent_profile_wire_encode_v2",
    "sc_capability_intent_wire_decode_v2",
    "sc_capability_intent_wire_encode_v2",
})

FORBIDDEN_CORE_ABI_SYMBOLS = frozenset({
    "sc_capture_arm",
    "sc_capture_hooks_ready",
    "sc_capture_on_key",
    "sc_capture_on_pointer",
    "sc_capture_release_complete",
    "sc_capture_request_release",
    "sc_collaboration_intent_legacy_defaults_v1",
    "sc_core_test_panic_v1",
    "sc_frame_decoder_free",
    "sc_frame_decoder_new",
    "sc_frame_decoder_push",
    "sc_frame_decoder_reset",
    "sc_frame_encode",
    "sc_input_decode",
    "sc_input_encode",
    "sc_input_is_replaceable",
    "sc_rust_core_abi_version",
})


CORE_COMPATIBILITY_ABI_SYMBOLS = frozenset({
    "sc_admission_apply_v1",
    "sc_admission_free_v1",
    "sc_admission_new_v1",
    "sc_admission_snapshot_v1",
    "sc_auth_p256_public_from_private_v1",
    "sc_auth_pair_key_derive_v1",
    "sc_auth_pair_secret_open_v1",
    "sc_auth_pair_secret_seal_v1",
    "sc_auth_peer_id_validate_v1",
    "sc_auth_proof_create_v1",
    "sc_auth_proof_verify_v1",
    "sc_capability_intent_negotiation_apply_v2",
    "sc_capability_intent_negotiation_free_v2",
    "sc_capability_intent_negotiation_new_v2",
    "sc_capability_intent_negotiation_snapshot_v2",
    "sc_capability_negotiation_apply_v1",
    "sc_capability_negotiation_free_v1",
    "sc_capability_negotiation_new_v1",
    "sc_capability_negotiation_snapshot_v1",
    "sc_core_abi_identity_v1",
    "sc_core_abi_version_v1",
    "sc_frame_decoder_consume_v1",
    "sc_frame_decoder_free_v1",
    "sc_frame_decoder_new_v1",
    "sc_frame_decoder_next_v1",
    "sc_frame_decoder_push_v1",
    "sc_frame_decoder_reset_v1",
    "sc_frame_encode_header_v1",
    "sc_frame_encode_v1",
    "sc_input_decode_v1",
    "sc_input_encode_v1",
    "sc_input_sequenced_decode_v1",
    "sc_input_sequenced_encode_v1",
    "sc_receiver_presentation_apply_v1",
    "sc_receiver_presentation_free_v1",
    "sc_receiver_presentation_new_v1",
    "sc_receiver_presentation_snapshot_v1",
    "sc_session_apply_v1",
    "sc_session_free_v1",
    "sc_session_new_v1",
    "sc_session_snapshot_v1",
    "sc_video_meta_decode_v1",
    "sc_video_meta_encode_v1",
}) | CAPABILITY_WIRE_CODEC_ABI_SYMBOLS


if len(CORE_COMPATIBILITY_ABI_SYMBOLS) != 47:
    raise RuntimeError("release compatibility ABI must contain exactly 47 symbols")
