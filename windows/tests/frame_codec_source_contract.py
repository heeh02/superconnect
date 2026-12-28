#!/usr/bin/env python3
import hashlib, re, sys
from pathlib import Path
NON_CODE = re.compile(
    r'//(?:\\\r?\n|[^\n])*|/\*.*?\*/|(?:u8|u|U|L)?R"(?P<d>[^ ()\\\t\r\n]{0,16})\(.*?\)(?P=d)"|"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'',
    re.M | re.S)
IDENTITY = "sc_core_abi_identity_v1() != SC_CORE_CANONICAL_ABI_ID_V1"
CALLS = {name: 1 for name in (
    "sc_frame_encode_v1", "sc_core_abi_version_v1", "sc_core_abi_identity_v1",
    "sc_frame_decoder_new_v1", "sc_frame_decoder_free_v1", "sc_frame_decoder_push_v1",
    "sc_frame_decoder_next_v1", "sc_frame_decoder_consume_v1")}
CALLS["sc_frame_decoder_reset_v1"] = 2
NAME_REFS = {"ScFrameDecoderConfigV1": 2, "ScFrameViewV1": 1, "SC_CORE_CANONICAL_ABI_ID_V1": 1,
             "ScFrameV1": 2, "ResetDecoderOnFailure": 4, "resetOnFailure": 2, "reset_and_throw": 3, "throw_decoder_failure": 4}
FORBIDDEN = {"superconnect_rust_core", "sc_rust_core_abi_version", "ScFrameCallback", "reset",
             "FrameCollector", "collect_rust_frame", "sc_frame_encode", "sc_frame_decoder_new",
             "sc_frame_decoder_free", "sc_frame_decoder_reset", "sc_frame_decoder_push"}
FALLBACK = ("SUPERCONNECT_USE_RUST_CORE", "CompatibilityFrameDecoder", "append_u32_le",
            "write_le", "valid_type", "legacy Annex-B", "buffer_")
ENCODE_EXPECTED = "if (payload.size() > kMaxFramePayload) throw std::length_error(); const ScFrameV1 frame{ static_cast<std::uint32_t>(sizeof(ScFrameV1)), SC_API_VERSION_V1, channel, flags, 0, payload.data(), payload.size()}; std::vector<std::uint8_t> output(kFrameHeaderSize + payload.size()); std::size_t needed = 0; const ScStatus status = sc_frame_encode_v1(&frame, output.data(), output.size(), &needed); if (status == SC_FRAME_TOO_LARGE) throw std::length_error(); if (status != SC_OK || needed != output.size()) { throw std::runtime_error(); } return output;"
INPUT_ENCODE_EXPECTED = "std::array<std::uint8_t, kInputRecordSize> output{}; const auto converted = rust_event(event); std::size_t needed = 0; if (sc_input_encode_v1(&converted, output.data(), output.size(), &needed) != SC_OK || needed != output.size()) return std::nullopt; return output;"
INPUT_REPLACE_EXPECTED = "const auto converted = rust_event(event); std::uint8_t replaceable = 0; return sc_input_is_replaceable_v1(&converted, &replaceable) == SC_OK && replaceable == 1;"
VIDEO_EXPECTED = "if (payload.empty()) return std::nullopt; ScVideoMetaDecodeV1 decoded{}; decoded.struct_size = sizeof(decoded); decoded.api_version = SC_API_VERSION_V1; if (sc_video_meta_decode_v1(payload.data(), payload.size(), &decoded) != SC_OK || decoded.result == SC_VIDEO_META_MALFORMED) { return std::nullopt; } if (decoded.result == SC_VIDEO_META_VALID) { const auto offset = static_cast<std::size_t>(decoded.payload_offset); if (offset >= payload.size()) return std::nullopt; return ReceivedVideoAccessUnitView{ .payload = payload.subspan(offset), .keyframe = decoded.is_keyframe != 0, .metadataPresent = true, .sourceFrameId = decoded.source_frame_id, .streamEpoch = decoded.stream_epoch, }; } return ReceivedVideoAccessUnitView{ .payload = payload, .keyframe = (frameFlags & 0x01U) != 0, };"
CODEC_CALLS = ("sc_input_encode_v1", "sc_input_is_replaceable_v1", "sc_video_meta_decode_v1")
CORE_SOURCES = ("src/core/receiver_media_recovery.cpp", "src/core/receiver_session.cpp", "src/core/receiver_session_artifacts.cpp", "src/core/receiver_session_effects.cpp", "src/core/receiver_session_error_wire.cpp", "src/core/receiver_session_handshake_timer.cpp", "src/core/receiver_session_ingress.cpp", "src/core/receiver_session_output.cpp", "src/core/receiver_staged_ingress.cpp", "src/core/source_session.cpp", "src/core/source_session_auth.cpp", "src/core/source_session_capability.cpp", "src/core/source_session_ingress.cpp", "src/core/source_session_media.cpp",
                "src/core/capability_intent_v2_ffi_adapter.cpp", "src/core/frame_codec.cpp", "src/core/input_codec.cpp", "src/core/received_video_access_unit.cpp", "src/core/rust_auth_v1.cpp", "src/core/rust_admission.cpp", "src/core/rust_capability.cpp", "src/core/rust_input_ownership.cpp", "src/core/rust_listener_lifecycle.cpp", "src/core/rust_media_ledger.cpp", "src/core/rust_receiver_presentation.cpp", "src/core/rust_receiver_progress.cpp", "src/core/rust_connection_recovery.cpp", "src/core/rust_secure_connection.cpp", "src/core/rust_session.cpp", "src/core/rust_source_lifecycle.cpp", "src/core/receiver_session_capability.cpp", "src/core/receiver_session_capability_intent_v2.cpp", "src/input/input_ownership_driver.cpp", "src/listener/listener_lifecycle_driver.cpp", "src/media/receiver_progress_driver.cpp", "src/media/receiver_progress_feedback.cpp")
AUTH_SEALS = {
    # WAVE-STAGED-INGRESS-v1 moves the sole ingress owner into a single-frame staged loop. Every
    # route and synchronous Session/Record/final-ACK completion precedes the next empty push;
    # failures wipe the current frame and close that exact runtime owner.
    # Recovery closure adds only canonical RECOVERY_ANCHOR envelope dispatch; authentication
    # decoding, proof ownership and fail-closed routing remain unchanged.
    # Reviewed phone control rejects VIEW_ONLY input and exposes the existing typed reset seal
    # for real writer completion. Peer profile retention is native binding data, not auth logic.
    # The output owner serializes seal and FIFO admission, fences final sends and
    # leaves synchronous completion waits outside its lock. The native wrapper
    # serializes each full Core operation without changing ABI call ownership.
    "core/receiver_session_output.cpp": "fe5db817517dcbe422c3a267b64c4c860cf324171051210d92473015fd517286",
    # Reproduce with: frame_codec_source_contract.py --print-auth-seals windows/src
    "core/receiver_session.cpp": "ce7a33634b7edb752a200c92b1b0388dae7f1d94b8a40369643371c1134b6fa5",
    "core/receiver_session_artifacts.cpp": "e2878a361658cf0e5cd77f9920195534b39233442d47de3b29538f7d83a9c720",
    "core/receiver_session_effects.cpp": "dadf8dc91266da550a49740031032b909a0f9908b4cf0a8234a5119b04771f6e",
    "core/receiver_session_error_wire.cpp": "f448aa949cfc11beb016128c4a100d7d1f7502733c280317f9f803d97e9bae71",
    "core/receiver_session.hpp": "bb4057e6b3be140d387153242a16c253e01554634699cf5af58764dae63230d9",
    "core/receiver_session_ingress.cpp": "3569b7ec5ab7cce12b535f9ce5cefb7ed7ec141af8e847b53083bf56142cb62a",
    "core/receiver_staged_ingress.cpp": "3eddcedc3026bad3bd11acb0e6d6b0da1cd46c1f66302f9b5d95a7a2e369f98e",
    "core/receiver_staged_ingress.hpp": "920646f4b83819c480d0d94fcc2f3d2ea6f5e19524fd012d8822570bd08798c9",
    # Windows Source now constructs the same canonical owner as INITIATOR/HOST and submits
    # fully populated typed ScSessionEventV1 values; Receiver defaults and staged ingress stay
    # unchanged.
    "core/rust_secure_connection.cpp": "dd22709e6f83c3d52525c6fd99849e827560a50cc16d4ca19ec6d3297f447698",
    "core/rust_secure_connection.hpp": "7c194e98c9b57dcd4731e555eb6276fdf5ede64032f6f93c507a5a6332a9fb03",
    # Product composition injects a relative credential directory. Standard keeps its
    # existing Peers directory and development identities have isolated roots. An absolute
    # path or dot segment fails closed. DPAPI, Rust proof checks and SDK include order remain.
    # Both directions use a single DPAPI adapter. Check its implementation and
    # interface with the receiver, including the failure-preserving replacement.
    "win/cng_receiver_authenticator.cpp": "76c2ede970594b5cd28fd32a778c8c7966980fa45e54669ce2c711e139e799ba",
    "win/cng_receiver_authenticator.hpp": "8b70f7ed653b1d016a738155a09def324c44b4af3e02496d4348448dd7dbea80",
    # Reviewed trust reset adds a KnownFolder anchor and nonrecursive record removal after
    # native owners drain. Existing DPAPI load/store and proof ownership are unchanged.
    "win/windows_peer_secret_store.cpp": "30e014a965fdceb12b209d69b71fa67385f40288021578c0643c831c1ae503b8",
    "win/windows_peer_secret_store.hpp": "5ea21f8d7b5c7b2364e5ff272619c3dff5aaa27dba93b038f46f92f960d62468",
}
PUSH_ORDER = (
    ("ScStatus status = sc_frame_decoder_push_v1(decoder, bytes.data(), bytes.size());", 0),
    ("if (status != SC_OK) reset_and_throw(decoder, status);", 0),
    ("status = sc_frame_decoder_next_v1(decoder, &view);", 1),
    ("if (status == SC_NO_FRAME) return frames;", 1),
    ("if (status != SC_OK) reset_and_throw(decoder, status);", 1),
    ("ResetDecoderOnFailure resetOnFailure(decoder);", 1),
    ("if (view.payload_length != 0) {", 1),
    ("if (view.payload == nullptr) throw_decoder_failure(SC_INTERNAL_ERROR);", 2),
    ("frame.payload.assign(view.payload, view.payload + view.payload_length);", 2),
    ("frames.push_back(std::move(frame));", 1),
    ("status = sc_frame_decoder_consume_v1(decoder, view.generation);", 1),
    ("if (status != SC_OK) throw_decoder_failure(status);", 1),
    ("resetOnFailure.release();", 1))
def code(source): return NON_CODE.sub("", source)
def ids(source): return set(re.findall(r"[A-Za-z_][A-Za-z0-9_]*", source))
def read(path): return Path(path).read_text(encoding="utf-8")
def sites(source, name): return list(re.finditer(r"(?<![\w.])" + re.escape(name) + r"\s*\(", source))
def refs(source, name): return re.findall(r"(?<![A-Za-z0-9_])" + re.escape(name) + r"(?![A-Za-z0-9_])", source)
def owner(source, marker):
    if source.count(marker) != 1: raise ValueError(f"owner count mismatch: {marker}")
    start = source.index(marker) + len(marker); opening = source.find("{", start)
    if opening < 0 or ";" in source[start:opening]: raise ValueError(f"owner body missing: {marker}")
    depth = 1
    for end in range(opening + 1, len(source)):
        depth += (source[end] == "{") - (source[end] == "}")
        if depth == 0: return source[opening + 1:end]
    raise ValueError(f"owner body unbalanced: {marker}")
def ordered(source, statements):
    offset = 0
    for snippet, depth in statements:
        pattern = re.escape(snippet).replace(r"\ ", r"\s+")
        matches = list(re.finditer(pattern, source))
        if len(matches) != sum(item == snippet for item, _ in statements):
            raise ValueError(f"direct statement count mismatch: {snippet}")
        match = next((item for item in matches if item.start() >= offset), None)
        if match is None: raise ValueError(f"owner order mismatch: {snippet}")
        before = source[:match.start()].rstrip()
        actual = before.count("{") - before.count("}")
        if actual != depth or (before and before[-1] not in ";{}"): raise ValueError(f"direct statement depth mismatch: {snippet}")
        offset = match.end()
def validate_frame(source, header):
    clean, clean_header = code(source), code(header)
    if (not re.search(r'^\s*#\s*include\s*"superconnect_core\.h"\s*$', source, re.M)
            or "superconnect_rust_core.h" in source + header or any(x in source + header for x in FALLBACK)):
        raise ValueError("canonical header missing")
    if any(len(refs(clean, name)) != expected for name, expected in NAME_REFS.items()) or FORBIDDEN & ids(clean + clean_header) or "reset" in ids(clean_header):
        raise ValueError("identifier contract mismatch")
    if re.search(r"^\s*#\s*(?:if|ifdef|ifndef|elif|else|endif|define|undef)\b", clean, re.M):
        raise ValueError("conditional or macro call authority")
    for name, expected in CALLS.items():
        if len(sites(clean, name)) != expected or len(refs(clean, name)) != expected:
            raise ValueError(f"call or identifier count mismatch: {name}")
    guard = owner(clean, "class ResetDecoderOnFailure")
    markers = ("reset_and_throw(ScFrameDecoderV1* decoder, ScStatus status)", "std::vector<std::uint8_t> encode_frame(", "FrameDecoder::FrameDecoder()", "FrameDecoder::~FrameDecoder()", "std::vector<Frame> FrameDecoder::push(")
    reset, encode, ctor, dtor, push = (owner(clean, marker) for marker in markers)
    owned = ((reset, "sc_frame_decoder_reset_v1", 0),
             (encode, "sc_frame_encode_v1", 0), (ctor, "sc_core_abi_version_v1", 0),
             (ctor, "sc_core_abi_identity_v1", 0), (ctor, "sc_frame_decoder_new_v1", 0),
             (dtor, "sc_frame_decoder_free_v1", 0), (push, "sc_frame_decoder_push_v1", 0),
             (push, "sc_frame_decoder_next_v1", 1), (push, "sc_frame_decoder_consume_v1", 1))
    for body, name, depth in owned:
        found = sites(body, name)
        if len(found) != 1 or body[:found[0].start()].count("{") - body[:found[0].start()].count("}") != depth:
            raise ValueError(f"call owner/depth mismatch: {name}")
    condition = "if (sc_core_abi_version_v1() != SC_API_VERSION_V1 || " + IDENTITY + " || sc_frame_decoder_new_v1(&config, &decoder) != SC_OK || decoder == nullptr)"
    guard_expected = "public: explicit ResetDecoderOnFailure(ScFrameDecoderV1* decoder) noexcept : decoder_(decoder) {} ~ResetDecoderOnFailure() noexcept { if (decoder_ != nullptr) (void)sc_frame_decoder_reset_v1(decoder_); } void release() noexcept { decoder_ = nullptr; } private: ScFrameDecoderV1* decoder_;"
    if re.sub(r"\s+", " ", guard).strip() != guard_expected: raise ValueError("RAII guard class mismatch")
    ordered(reset, (("(void)sc_frame_decoder_reset_v1(decoder);", 0), ("throw_decoder_failure(status);", 0)))
    if re.sub(r"\s+", " ", encode).strip() != ENCODE_EXPECTED: raise ValueError("frame encoder body mismatch")
    ordered(ctor, ((condition, 0), ("decoder_ = decoder;", 0)))
    ordered(dtor, (("(void)sc_frame_decoder_free_v1(", 0),)); ordered(push, PUSH_ORDER)
def include_names(source):
    return set(re.findall(r'^\s*#\s*include\s*[<"]([^>"]+)[>"]', source, re.M))
RUST_NATIVE_LINK_BLOCK = re.compile(
    r"target_link_libraries\s*\(\s*superconnect_core(?=\s)(.*?)\)", re.S)
def validate_cmake(source):
    blocks = re.findall(r"(?:add_library|target_sources)\s*\(\s*superconnect_windows_core(?=\s)(.*?)\)", source, re.S)
    paths = tuple(re.findall(r"[A-Za-z0-9_./-]+\.cpp", "".join(blocks)))
    residual = "".join(blocks)
    for path in CORE_SOURCES: residual = residual.replace(path, "", 1)
    links = re.findall(r"target_link_libraries\s*\(\s*superconnect_windows_core(?=\s)(.*?)\)", source, re.S)
    rust_native_links = RUST_NATIVE_LINK_BLOCK.findall(source)
    injected = re.search(r"(?is)\b(?:set_property\s*\(\s*TARGET\s+superconnect_windows_core|(?:set_target_properties|target_link_options|target_precompile_headers)\s*\(\s*superconnect_windows_core)\b", source)
    forbidden = ("-include", "-imacros", "/FI", "superconnect_windows_codec_compatibility_oracle",
                 "tests/compatibility/", "SC_ALLOW_DEPRECATED_API",
                 "SUPERCONNECT_REQUIRE_RUST_CORE") + CODEC_CALLS
    if (len(blocks) != 2 or paths != CORE_SOURCES or re.sub(r"\s+|PRIVATE", "", residual)
            or len(links) != 1 or re.sub(r"\s+", " ", links[0]).strip() != "PUBLIC superconnect_core"
            or len(rust_native_links) != 1
            or re.sub(r"\s+", " ", rust_native_links[0]).strip()
                != "INTERFACE ntdll userenv ws2_32"
            or injected or any(token in source for token in forbidden)):
        raise ValueError("Windows core CMake source closure mismatch")
def validate_authority_root(root):
    expected = {"core/input_codec.cpp": (1, 1, 0), "core/received_video_access_unit.cpp": (0, 0, 1),
                "win/windows_core_abi_observer.cpp": (1, 0, 0)}
    for path in Path(root).rglob("*"):
        if path.is_file():
            actual = tuple(len(refs(code(read(path)), name)) for name in CODEC_CALLS)
            if actual != expected.get(path.relative_to(root).as_posix(), (0, 0, 0)):
                raise ValueError(f"codec authority escaped owner: {path.relative_to(root)}")
def validate_auth(root):
    root, values = Path(root), {}
    for relative, expected_hash in AUTH_SEALS.items():
        raw = (root / relative).read_bytes(); values[relative] = raw.decode()
        if hashlib.sha256(raw).hexdigest() != expected_hash:
            raise ValueError(f"auth source seal mismatch: {relative}")
    auth_source = values["win/cng_receiver_authenticator.cpp"]
    windows_include = auth_source.find("#include <windows.h>")
    bcrypt_include = auth_source.find("#include <bcrypt.h>")
    if windows_include < 0 or bcrypt_include < 0 or windows_include > bcrypt_include:
        raise ValueError("Windows SDK include order does not define BCrypt prerequisites")
    active = {path.relative_to(root).as_posix(): code(read(path))
              for path in root.rglob("*") if path.is_file()}
    expected = {
        "sc_auth_wire_encode_v1": (
            ("core/receiver_session_effects.cpp", 2),
            ("core/source_session_auth.cpp", 1),
        ),
        "sc_auth_wire_decode_v1": (
            ("core/receiver_session.cpp", 1),
            ("core/source_session_ingress.cpp", 2),
        ),
        "sc_video_config_wire_decode_v1": (("core/receiver_session.cpp", 1),),
        "sc_session_hello_wire_encode_v1": (
            ("core/receiver_session_effects.cpp", 2),
            ("core/source_session_auth.cpp", 1),
        ),
        "sc_session_hello_wire_decode_v1": (
            ("core/receiver_session.cpp", 1),
            ("core/source_session_ingress.cpp", 1),
        ),
    }
    for symbol, expected_owners in expected.items():
        # Source encoders pass the canonical C function as a typed template argument, while the
        # Receiver invokes it directly. Count exact code references so both forms remain owned.
        owners = sorted((path, len(refs(source, symbol))) for path, source in active.items()
                        if refs(source, symbol))
        if owners != sorted(expected_owners):
            raise ValueError(f"auth ABI authority escaped owner: {symbol}")
    joined = "\n".join(active.values())
    if any(token in joined for token in ("encryptedSecretB64", "saltB64", "aeadNonceB64",
            '"proof"', '"macNonce"', '"encSecret"', '"aeadNonce"',
            "invalid video_config dimensions", "unsupported video_config", "config.codec =")):
        raise ValueError("manual auth JSON/Base64 authority retained")
    routes = {"core/receiver_session.cpp": (("auth_control(payload)", 1), ("handle_auth(*auth)", 1)),
              "core/receiver_session_effects.cpp": (("auth_control(message)", 2), ("bytes_artifact(", 5)),
              "win/cng_receiver_authenticator.cpp": (("std::span<const std::uint8_t> nonce", 1),
                                                      ("return acknowledgement.bytes;", 1))}
    routes["core/receiver_session.cpp"] += (("video_config_control(payload)", 1),
                                             ("callbacks_.onVideoConfig(*config)", 1),
                                             ("hello_control(payload)", 1),
                                             ("handle_hello(*hello)", 1))
    routes["core/receiver_session_effects.cpp"] += (("hello_control(ack)", 1),)
    if any(values[path].count(token) != count for path, tokens in routes.items()
           for token, count in tokens):
        raise ValueError("auth raw-byte route mismatch")
def validate_secure_ingress(root):
    root = Path(root)
    wrapper = code(read(root / "core/rust_secure_connection.cpp"))
    header = code(read(root / "core/rust_secure_connection.hpp"))
    session_ingress = code(read(root / "core/receiver_session_ingress.cpp"))
    staged = code(read(root / "core/receiver_staged_ingress.cpp"))
    push = owner(wrapper, "ScStatus RustSecureConnection::push_stage(")
    ordered_calls = ("sc_secure_connection_push_v1", "sc_secure_connection_next_inbound_v1",
                     "sc_secure_connection_consume_inbound_v1", "output = std::move(frame)")
    offsets = [push.find(token) for token in ordered_calls]
    if (any(offset < 0 for offset in offsets) or offsets != sorted(offsets)
            or any(token in ids(push) for token in ("while", "for"))
            or "SC_SECURE_CONNECTION_MAX_INBOUND_FRAMES_V1" in push
            or "std::vector<RustSecureInboundFrame>" in header + wrapper + session_ingress):
        raise ValueError("secure ingress wrapper is not single-frame staged")
    if (len(sites(push, "sc_secure_connection_push_v1")) != 1
            or len(sites(push, "sc_secure_connection_next_inbound_v1")) != 1
            or len(sites(push, "sc_secure_connection_consume_inbound_v1")) != 1
            or "RustSecureInboundFrame& output" not in header
            or "SecureConnectionIngressRuntime" not in header):
        raise ValueError("secure ingress ABI call ownership escaped wrapper")
    route = staged.find("route(frame)")
    wipe = staged.find("frame.zeroize()", route)
    if ("run_receiver_staged_ingress" not in session_ingress
            or "route_staged_frame" not in session_ingress
            or "lastInboundGeneration_" not in session_ingress
            or "runtime.push_stage" not in staged
            or "std::span<const std::uint8_t>{}" not in staged
            or route < 0 or wipe < route or "runtime.close()" not in staged):
        raise ValueError("ReceiverSession staged ingress ordering contract missing")
def validate_other(input_source, input_header, video, video_header):
    raw = input_source + input_header + video + video_header
    input_active, input_header_active = code(input_source), code(input_header)
    video_active, video_header_active, active = code(video), code(video_header), code(raw)
    required = {"ScInputEventV1", "sc_input_encode_v1", "sc_input_is_replaceable_v1",
                "sc_video_meta_decode_v1"}
    forbidden = {"superconnect_rust_core", "ScInputEvent", "sc_input_encode", "sc_input_decode",
                 "sc_input_is_replaceable", "decode_input", "SUPERCONNECT_USE_RUST_CORE",
                 "CompatibilityFrameDecoder", "append_u32_le", "write_le", "valid_type", "buffer_", "reset"}
    if (include_names(input_source) != {"core/input_codec.hpp", "superconnect_core.h", "cstddef"}
            or include_names(input_header) != {"array", "cstddef", "cstdint", "optional"}
            or include_names(video) != {"core/received_video_access_unit.hpp", "superconnect_video_meta.h"}
            or include_names(video_header) != {"cstdint", "optional", "span"}
            or required - ids(active) or forbidden & ids(active)
            or re.search(r"^\s*#\s*(?:if|ifdef|ifndef|elif|else|endif|define|undef)\b",
                         input_active + input_header_active + video_active + video_header_active, re.M)
            or "superconnect_rust_core" in ids(active) or any(x in active for x in FALLBACK)):
        raise ValueError("input/video identifier contract mismatch")
    bodies = ((owner(input_active, "encode_input("), INPUT_ENCODE_EXPECTED),
              (owner(input_active, "is_replaceable_input("), INPUT_REPLACE_EXPECTED),
              (owner(video_active, "decode_received_video_access_unit("), VIDEO_EXPECTED))
    if any(re.sub(r"\s+", " ", body).strip() != expected for body, expected in bodies):
        raise ValueError("input/video owner body mismatch")
    for source, name in ((input_active + input_header_active, "sc_input_encode_v1"),
                         (input_active + input_header_active, "sc_input_is_replaceable_v1"),
                         (video_active + video_header_active, "sc_video_meta_decode_v1")):
        if len(sites(source, name)) != 1 or len(refs(source, name)) != 1:
            raise ValueError("input/video call or identifier count mismatch")
def rejected_other(candidate_input, candidate_video, label,
                   candidate_input_header=None, candidate_video_header=None):
    try: validate_other(candidate_input, candidate_input_header or input_header,
                        candidate_video, candidate_video_header or video_header)
    except ValueError: return
    raise SystemExit(f"windows_input_video_{label}_spoof_not_rejected")
def rejected(candidate, header, label):
    try: validate_frame(candidate, header)
    except ValueError: return
    raise SystemExit(f"windows_frame_codec_{label}_spoof_not_rejected")
# Reproduce the frozen manifest's raw-byte hashes after review, without weakening validation.
if sys.argv[1:2] == ["--print-auth-seals"]:
    if len(sys.argv) != 3:
        raise SystemExit("usage: frame_codec_source_contract.py --print-auth-seals SOURCE_ROOT")
    source_root = Path(sys.argv[2])
    for relative in sorted(AUTH_SEALS):
        print(f"{relative}:{hashlib.sha256((source_root / relative).read_bytes()).hexdigest()}")
    raise SystemExit(0)

frame, header, input_source, input_header, video, video_header, cmake_source = map(read, sys.argv[1:8])
source_root = Path(sys.argv[8])
try:
    validate_frame(frame, header); validate_other(input_source, input_header, video, video_header)
    validate_cmake(cmake_source); validate_authority_root(source_root); validate_auth(source_root)
    validate_secure_ingress(source_root)
except ValueError as error:
    raise SystemExit(f"windows_codec_source_contract:{error}") from error
encode_guard = "if (sc_input_encode_v1(&converted, output.data(), output.size(), &needed) != SC_OK\n        || needed != output.size()) return std::nullopt;"
replace_return = "return sc_input_is_replaceable_v1(&converted, &replaceable) == SC_OK && replaceable == 1;"
video_guard = "if (sc_video_meta_decode_v1(payload.data(), payload.size(), &decoded) != SC_OK\n        || decoded.result == SC_VIDEO_META_MALFORMED) {"
if any(source.count(snippet) != 1 for source, snippet in ((input_source, encode_guard), (input_source, replace_return), (video, video_guard))):
    raise SystemExit("windows_input_video_negative_fixture_setup_failed")
rejected_other(input_source.replace(encode_guard, encode_guard.replace("if (", "if (false && (").replace(") return", ")) return"), 1), video, "dead_encode")
rejected_other(input_source.replace(replace_return, replace_return.replace("return ", "return false && "), 1), video, "dead_replaceability")
rejected_other(input_source.replace("return output;", "output.fill(0);\n    return output;", 1), video, "renamed_inline_fallback")
rejected_other(input_source + "\n#define sc_input_encode_v1 renamed_encode\n", video, "macro_alias")
rejected_other(input_source, video.replace(video_guard, video_guard.replace("if (", "if (false && (").replace(") {", ")) {"), 1), "dead_video")
rejected_other(input_source, video, "header_macro_alias",
               input_header + "\n#define sc_input_encode_v1 renamed_encode\n")
rejected_other(input_source, video, "video_header_macro_alias", None,
               video_header + "\n#define sc_video_meta_decode_v1 renamed_decode\n")
def rejected_cmake(candidate, label):
    try: validate_cmake(candidate)
    except ValueError: return
    raise SystemExit(f"windows_core_cmake_{label}_spoof_not_rejected")
rejected_cmake(cmake_source + "\ntarget_compile_options(superconnect_windows_core PRIVATE -include alias.hpp)\n", "forced_include")
rejected_cmake(cmake_source.replace("src/core/receiver_session.cpp", "src/core/receiver_session.cpp\n src/core/renamed_codec.cpp", 1), "extra_source")
rejected_cmake(cmake_source + "\ntarget_sources(superconnect_windows_core PRIVATE src/core/renamed_codec.cpp)\n", "second_source_block")
rust_native_blocks = list(RUST_NATIVE_LINK_BLOCK.finditer(cmake_source))
if len(rust_native_blocks) != 1:
    raise SystemExit("windows_core_cmake_negative_fixture_setup_failed")
rust_native_block = rust_native_blocks[0]
for rust_native_library in ("ntdll", "userenv", "ws2_32"):
    mutated_links, replacements = re.subn(
        r"\b" + re.escape(rust_native_library) + r"\b", "", rust_native_block.group(1), count=1)
    if replacements != 1 or mutated_links == rust_native_block.group(1):
        raise SystemExit(f"windows_core_cmake_missing_{rust_native_library}_mutation_not_applied")
    candidate = (cmake_source[:rust_native_block.start(1)] + mutated_links
                 + cmake_source[rust_native_block.end(1):])
    rejected_cmake(candidate, f"missing_{rust_native_library}")
consume = "status = sc_frame_decoder_consume_v1(decoder, view.generation);"
release = "if (status != SC_OK) throw_decoder_failure(status);\n        resetOnFailure.release();"
if any(frame.count(item) != 1 for item in (IDENTITY, consume, release)):
    raise SystemExit("windows_frame_codec_negative_fixture_setup_failed")
for label, replacement in {"line_comment": f"true // {IDENTITY}\n", "block_comment": f"true /* {IDENTITY} */",
                           "string": f'true || "{IDENTITY}"[0] == 0', "char": f"true || '{IDENTITY}' == 0",
                           "raw_string": f'true || R"tag({IDENTITY})tag"[0] == 0'}.items():
    rejected(frame.replace(IDENTITY, replacement, 1), header, label)
rejected(frame.replace(consume, "status = SC_OK;", 1)
         + "\nvoid wrong_owner() { (void)sc_frame_decoder_consume_v1(nullptr, 0); }", header, "wrong_owner")
rejected(frame.replace(consume, "if (false) { " + consume + " }", 1), header, "dead_consume")
rejected(frame.replace("if (decoder_ != nullptr) (void)sc_frame_decoder_reset_v1(decoder_);", "if (false) if (decoder_ != nullptr) (void)sc_frame_decoder_reset_v1(decoder_);", 1), header, "dead_guard")
trio = consume + "\n        " + release
rejected(frame.replace(trio, "consume_frame_view(decoder, view, resetOnFailure, status);", 1)
         + "\nvoid consume_frame_view() {\n        " + trio + "\n}\n", header, "relocated_trio")
rejected(frame.replace(consume, "auto sc_frame_decoder_consume_v1 = [](auto*, auto) { return SC_OK; };\n        " + consume, 1), header, "local_shadow")
rejected(frame.replace("ResetDecoderOnFailure resetOnFailure(decoder);", "struct ResetDecoderOnFailure { explicit ResetDecoderOnFailure(ScFrameDecoderV1*) noexcept {} void release() noexcept {} };\n        ResetDecoderOnFailure resetOnFailure(decoder);", 1), header, "local_guard_shadow")
rejected(frame.replace("ScStatus status = sc_frame_decoder_push_v1", "auto reset_and_throw = [](ScFrameDecoderV1*, ScStatus) {};\n    ScStatus status = sc_frame_decoder_push_v1", 1), header, "local_reset_shadow")
rejected(frame.replace("decoder_(decoder) {}", "decoder_(nullptr) {}", 1), header, "null_guard_binding")
rejected(frame + "\nvoid append_u32_le();\n", header, "frame_legacy_token")
rejected(frame.replace("payload.data()", "nullptr", 1), header, "encode_payload"); rejected(frame.replace("return output;", "output.clear();\n    return output;", 1), header, "encode_extra_statement")
rejected(frame + "\nvoid old_encode() { sc_frame_encode(0, 0, nullptr, 0, nullptr, 0, nullptr); }\n", header, "old_encode")
rejected(frame.replace("status != SC_OK || needed != output.size()", "status != SC_OK", 1), header, "encode_needed"); rejected(frame.replace("status != SC_OK || needed != output.size()", "needed != output.size()", 1), header, "encode_status")
rejected(frame.replace(release, "resetOnFailure.release();\n        if (status != SC_OK) throw_decoder_failure(status);", 1),
         header, "release_order")
print("ok: Windows frame/input/video codecs use canonical calls in production owners")
