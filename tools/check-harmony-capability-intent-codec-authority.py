#!/usr/bin/env python3
"""Freeze Harmony codec and authenticated-record owners onto the canonical Rust ABI."""
import argparse, hashlib, json, re
from pathlib import Path
from gates.harmony_source_authority import (
    SECURE_ABI_OWNERS,
    SOURCE_CAPABILITY,
    current_seals,
    record_errors as source_record_errors,
    source_auth_errors,
    source_capability_errors,
    source_hello_errors,
    secure_napi_errors,
)
RAW = {
    "cpp": "8f914abb348ab71fbc61322a00df77e868850c91d810bf9f238efc05445fc8b0",
    "intent": "9a1020b19fd0a3a0104a5baa917da547a286240ce6582590028a528cc032bde9",
    "profile": "275a6c525b425d453d3f3cd246148598310d81b3b24e9a19c02fe97e5aa02d47",
    # Recompute with --print-current-seals after reviewing each new owner. Return
    # input now requires a committed RemoteControl policy and a live Record layer.
    "session": "9d5f1683c1e980f6390fc42bd279a820b66bb329cf13b20c9297f46a564d3b51",
    "driver": "133ac9d4fc9de68796cebf632f1a78369e358b610498c498f0f96cc3dc1ebbc8",
    "capability": "bdfbee8f3047188b202a105660231df9397eb926b5c011a002e1bfd9af683959",
    # Wired and LAN TCP now both require an authenticated peer identity.
    "handshake": "ce354294322ae986598df44dc40e4e7e9ddad2dac08e656704c806924a735226",
}
CPP = (
    ("WireEncode", "sc_capability_intent_wire_encode_v2", "EncodeWireBytes", "53cacf8aaf77f2f1feab97330fd0cd8c3103dc625999448746c1ff514efda43d"),
    ("WireDecode", "sc_capability_intent_wire_decode_v2", "DecodeWireBytes", "dc4813512842c3066923f16942df666b10289ae1f69d417255f8aeb527bc5a75"),
    ("ProfileWireEncode", "sc_capability_intent_profile_wire_encode_v2", "EncodeWireBytes", "946071ae2850ce0cc6622564e452b315168a17c6633d3fde0c12fd8f3c5dab48"),
    ("ProfileWireDecode", "sc_capability_intent_profile_wire_decode_v2", "DecodeWireBytes", "4576811415b9ecb0b12f6e91476b59de71f18e8b6ff8ea9bfb29dd27374a1690"),
)
ETS = {
    "intent": (("encodeCapabilityIntentV2", "coreCapabilityIntentV2WireEncode", "e12bd6e81ffdf8b37323245b3ea59a16c8f1be59c94a64b75e8da34ec0e7b5c4"),
               ("decodeCapabilityIntentV2", "coreCapabilityIntentV2WireDecode", "8c3bdc15856d8b083fce99634e369ce866296b314ff14567d3001c0126415efc")),
    "profile": (("encodeCapabilityIntentProfileV2", "coreCapabilityIntentV2ProfileWireEncode", "fb58714b985fd6cb59a71865246443674a91573ceac1d9ef7c5284b996ae7aab"),
                ("decodeCapabilityIntentProfileV2", "coreCapabilityIntentV2ProfileWireDecode", "3148f6525287fe9bfa7d0cf3a4e6aaf26c1cd536130530703fd2c69c1af083c1")),
}
NAPI_CALLS = tuple(item[1] for owners in ETS.values() for item in owners)
FLOW = {
    "session": (("canReturnInput", "f34dd3cabe1e459f9862d7a133feddc79a6e8332f949c16535069480b43416dd"),
                ("sendPreparedFrame", "fe11e17eeecb28cb5ccebbbcb5a2049ea5dccb49a93446ea1a0462751d65c327"),
                ("sendControlBytes", "106ea12c0a0932d16342799c3a606ffe8b58f6d6e9408142bbd627bc64378a95"),
                ("handleControl", "5c67eb3b88fade26eee6f18ca3d5f1e744cdf2dae17499b092b03a0fff75b262")),
    "driver": (("canReturnInput", "4552cd032d0ea2df3c4ae82660e7195671f3798763a39fcab555594b4ec33c36"),
               ("execute", "aad481d7b1ef903043019fb4527c2163619284906f73eca088d603614f730a1e"),
               ("receiveProfile", "f11bf66924001f218974f40d56ddeeacc414026d32e50066f883c86ba121187e"),
               ("receiveTransaction", "286018c15eaf6e14724a7dd55524988b7fc3005ffd5532f9e4e16cddce07364d"),
               ("sendEncoded", "1b8e09b626effcb7dae47de41cf51ec664d63f63007686ee7f9b5db9003d31dc")),
}
RECORD = {
    # Reviewed staged-ingress owners: NAPI exposes exactly one frame, rejects non-empty reentry and
    # probes for an ABI-violating extra view; ArkTS advances only through an explicit empty push.
    # The shared native owner is a separate authority used by both receiver/control and source/video
    # NAPI entry points; keep its lifecycle calls out of either adapter-local body.
    "secure_owner": ("harmony/entry/src/main/cpp/CoreSecureConnectionOwner.h", "875554350ad41a956c3146f8b59f2ccaa5e0052ad1831ba433a1242e6f2e5c1f"),
    "secure_cpp": ("harmony/entry/src/main/cpp/CoreSecureConnectionNapi.cpp", "46356258b9d529b6b136a6937d068a1c1fe34e69f3b6d517327ec0453fc69d5f"),
    "secure_source_cpp": ("harmony/entry/src/main/cpp/SourceVideoSealNapi.cpp", "3164400a940dc0ce98fb6d43b0735e0823956232538ac84c5cbba42199b08e2e"),
    "secure_runtime": ("harmony/entry/src/main/ets/session/CoreSecureConnectionRuntime.ets", "ef42ef518367019e0f7ae3a87ec7beebaca18febd21b6bf5baf110997c56bdaf"),
    # The free app no longer registers a second verification library.
    "napi_init": ("harmony/entry/src/main/cpp/napi_init.cpp", "9ad3f38a74f9f8a333d929f2357e12e22850c56e9a49eec9e8f271a388c67fab"),
    "secure_material": ("harmony/entry/src/main/ets/session/SecureRecordMaterialOwner.ets", "ce926354e4b52254eab6fddc4474d4f3f70a40df36bed903ebc57056d26ee0cb"),
    "final_ack": ("harmony/entry/src/main/ets/session/FinalAckWriteCompletion.ets", "a22c2ccf3927ffc2397efbcdd39111dbafac4ba16a6d1d78a28ff89aaf1ae4d4"),
    "transport_owner": ("harmony/entry/src/main/ets/transport/TcpClientSocketOwner.ets", "a6d3194363be2acc0033c63199a30414e058bc8482960bf4abef1e654f43c0d4"),
    "transport_server": ("harmony/entry/src/main/ets/transport/TcpServerTransport.ets", "c1827495293208496cc9cad0c53ebaba2bb26cdd0dd9096e30d3a565bcda2a64"),
    "receiver": ("harmony/entry/src/main/ets/services/connection/role/ReceiverConnection.ets", "90c595ad3ca34f2576e1dd2faf771e13a6041bdc4419c429ae0aefc7bbd1beac"),
    # Recovery changed the source transport contract to await real OrderedSocketWriter completion.
    "source_transport": ("harmony/entry/src/main/ets/transport/SourceTcpSocketOwner.ets", "254b59d802e04e6edc788c478567e1bab480757c412aacd793c504ba5ce206f2"),
    # The current Source owner checks Ready before capture and owns completion.
    "source_owner": ("harmony/entry/src/main/ets/services/connection/role/SourceConnectionOwner.ets", "7c310af3549d3a6a8cde302f82bcac447c40b57e36b9442f7b3643552e5e555e"),
}
RECORD_SEALS = {**RECORD, "session": (None, RAW["session"]), "handshake": (None, RAW["handshake"])}
SECURE_NAPI = ("coreSecureConnectionAbiVersion", "coreSecureConnectionNew",
               "coreSecureConnectionApplySession", "coreSecureConnectionObserveRecordVersion",
               "coreSecureConnectionRecordMaterialPrepared", "coreSecureConnectionRecordsActivated",
               "coreSecureConnectionSnapshot", "coreSecureConnectionSealFrame",
               "coreSecureConnectionPush", "coreSecureConnectionDrainEffects",
               "coreSecureConnectionFree")
LEGACY_CAPABILITY = {
    "cpp": ("harmony/entry/src/main/cpp/CoreCapabilityNapi.cpp", "49a367adb443f0afde0a2e1e108dc0fa143eb73834091c070acf2683da8ac268"),
    "wire": ("harmony/entry/src/main/ets/session/CapabilityWireRuntime.ets", "88a1c5a0624564d028276b21c5c96a4f687b4a7f6f9a6f12391987d1ed304762"),
}
AUTH = {
    "cpp": ("harmony/entry/src/main/cpp/CoreAuthNapi.cpp", "2108707bd519e16b53a4f12b154195bbe1c7797c22f74409817a84b255c40c1e"),
    "runtime": ("harmony/entry/src/main/ets/session/AuthWireRuntime.ets", "e362afe0a4720a4d06e4432abf20dc84171a8fa3441de1f87cb331c58eff7ed2"),
    "effects": ("harmony/entry/src/main/ets/session/SessionAuthenticationEffects.ets", "5c412d3a0dd830c9bfd9c65f76db3519ec2d357fa709944cac2ce102b2ee5247"),
    "source_effects": ("harmony/entry/src/main/ets/session/SourceSessionHandshakeEffects.ets", "f8e8e362b3517efaf855e0fd2dfa89e47d1c1bdf6671418b804aa67ed0adc330"),
}
AUTH_EFFECTS = (
    ("sendEnrollment", "this.authWirePayload", "18c655fb6d9a6ec1cf2067ea3b7d3490feea40b42d94498826ff2edb7fc34fc7"),
    ("finalAuthAckPayload", "this.authWirePayload", "59f868c2d3410de79a996f481c1516537b4165effe6c104c6a7af0ae1aac7b74"),
    ("authWirePayload", "encodeAuthWire(message)", "279c5b54006443c45674a19c8c37309f44856bf5820233ac8559649ab908881c"),
)
VIDEO_CONFIG = {
    "cpp": ("harmony/entry/src/main/cpp/CoreReceiverProgressNapi.cpp", "b9de0b54e5fbdc5b6e1428a9b71cabc58f1b0bb82c8072297a085045f5ed046f"),
    "runtime": ("harmony/entry/src/main/ets/session/VideoConfigWireRuntime.ets", "67ad926029f82bd1581b74461ef6e180bdcbcf04a28e08d49f83a8709ca5095f"),
}
HELLO = {
    "cpp": ("harmony/entry/src/main/cpp/CoreSessionNapi.cpp", "d5cf6c1bf526a6657a35bbfb6ceb7498a732ea19bff57524522f4cd1aa1e76b8"),
    "runtime": ("harmony/entry/src/main/ets/session/SessionHelloWireRuntime.ets", "127953a5b6c86c2a30e49d39ac4d6843c8f11a597d2fcdbc72595912ff10fd53"),
    "adapter": ("harmony/entry/src/main/ets/session/SessionHelloControlAdapter.ets", "c1de73ed42517348f38cb8389bf6c6f2dcbc397453ee39622b4966ba36f7786b"),
    "ack": ("harmony/entry/src/main/ets/session/ReceiverHelloAckWire.ets", "4772e4e70c29fca7456c0ce4af7238739742d55fc8ccadabd0f4af3d6567d522"),
}
HELLO_CPP = (("CoreSessionHelloWireEncode", "sc_session_hello_wire_encode_v1", 2, "a9ede4eb317aeaac5ebd53a86bbf2f48cdc721a74b0e024955cf223684e32ae1"),
             ("CoreSessionHelloWireDecode", "sc_session_hello_wire_decode_v1", 1, "834db1933f8ab58c49fa5f88053c88b93b0bb8d71644b8759f0df6a334022da1"))
HELLO_RUNTIME = (("encodeSessionHello", "coreSessionHelloWireEncode", "d68d11399973efc3033e148a4443a4ba8392416a0d8abe36b8311aa84afb84df"),
                 ("decodeSessionHello", "coreSessionHelloWireDecode", "f4404a025c25d3aab41a97e9a0d5fb4b602a7f61fc82c2108c2deb47a9ed1bb9"))
HELLO_ADAPTERS = (
    ("adapter", "sessionHelloControl", "d424c42ca38bf201ca25cb44f472b2d36b75ab7130c0e9ad444b26d698aca16e"),
    ("ack", "encodeReceiverHelloAck", "e7382a0704d83ba7a1cae8ee401af327b238efc7603bd312d4bb291d3967dcdf"),
)
NON_CODE = re.compile(r"//[^\n]*|/\*.*?\*/|\"(?:\\.|[^\"\\])*\"|'(?:\\.|[^'\\])*'|`(?:\\.|[^`\\])*`", re.S)
def clean(source):
    return NON_CODE.sub(lambda match: "".join("\n" if char == "\n" else " " for char in match.group()), source)
def matching_span(source, pattern, name):
    matches = list(re.finditer(pattern, clean(source), re.S))
    if len(matches) != 1: raise ValueError(f"owner_count:{name}:{len(matches)}")
    opening, depth, stripped = matches[0].end() - 1, 0, clean(source)
    for index in range(opening, len(stripped)):
        depth += stripped[index] == "{"; depth -= stripped[index] == "}"
        if depth == 0: return matches[0].start(), opening, index + 1
    raise ValueError(f"owner_unclosed:{name}")
def owner_span(source, name, cpp=False):
    prefix = r"\bnapi_value\s+" if cpp else r"\bexport\s+function\s+"
    return matching_span(source, prefix + re.escape(name) + r"\s*\([^{};]*\)\s*(?:\:[^{=]+)?\{", name)
def method_span(source, name):
    # A class can expose a method through an interface before implementing it. Bound the return
    # annotation at the declaration semicolon so the regex cannot consume an interface signature
    # and jump to a later class body's opening brace.
    return matching_span(source, r"(?<![.\w])(?:private\s+)?" + re.escape(name) + r"\s*\([^{};]*\)\s*(?:\:[^{=;]+)?\s*\{", name)
def digest_body(source, bounds):
    return hashlib.sha256(re.sub(r"\s+", "", clean(source)[bounds[1]:bounds[2]]).encode()).hexdigest()
def cpp_errors(source, raw=True):
    failures, stripped = [], clean(source)
    if raw and hashlib.sha256(source.encode()).hexdigest() != RAW["cpp"]: failures.append("cpp_raw_source_hash")
    if re.search(r'(?:u8|u|U|L)?R"', source): failures.append("cpp_raw_string")
    if any(line.lstrip().startswith("#") and
           not re.match(r"#[ \t]*include\b", line.lstrip()) for line in stripped.splitlines()):
        failures.append("cpp_preprocessor_alias")
    for helper, expected in (("EncodeWireBytes", 3), ("DecodeWireBytes", 3)):
        if len(re.findall(r"\b" + helper + r"\b", stripped)) != expected:
            failures.append(f"cpp_helper_count:{helper}")
    for owner, symbol, helper, frozen in CPP:
        try: bounds = owner_span(source, owner, True)
        except ValueError as error: failures.append(str(error)); continue
        body = stripped[bounds[1]:bounds[2]]
        if len(re.findall(r"\breturn\s+" + helper + r"<[^>]+>\s*\([^{};]*\[\]", body, re.S)) != 1: failures.append(f"cpp_direct_helper:{owner}")
        for _, candidate, _, _ in CPP:
            if body.count("::" + candidate + "(") != int(candidate == symbol):
                failures.append(f"cpp_binding:{owner}:{candidate}")
        if digest_body(source, bounds) != frozen: failures.append(f"cpp_body_hash:{owner}")
    for name in NAPI_CALLS:
        if source.count('"' + name + '"') != 1: failures.append(f"cpp_descriptor:{name}")
    return failures
def ets_errors(source, label, raw=True):
    failures, stripped = [], clean(source)
    if raw and hashlib.sha256(source.encode()).hexdigest() != RAW[label]: failures.append(f"{label}_raw_source_hash")
    for token in ("JSON.parse", "JSON.stringify", "TextEncoder", "TextDecoder",
                  "FlatIntentObjectParser", "FlatProfileObjectParser"):
        if token in stripped: failures.append(f"{label}_duplicate_codec:{token}")
    if re.search(r"\bgeneration\s*:\s*number\b", stripped): failures.append(f"{label}_number_generation")
    for owner, expected, frozen in ETS[label]:
        try: bounds = owner_span(source, owner)
        except ValueError as error: failures.append(str(error)); continue
        body = stripped[bounds[1]:bounds[2]]
        for call in NAPI_CALLS:
            if len(re.findall(r"\bsc\." + re.escape(call) + r"\s*\(", body)) != int(call == expected):
                failures.append(f"{label}_binding:{owner}:{call}")
        if digest_body(source, bounds) != frozen: failures.append(f"{label}_body_hash:{owner}")
    return failures
def closure_errors(sources, session_dir, raw=True):
    failures = []
    for label, source in sources.items():
        if raw and hashlib.sha256(source.encode()).hexdigest() != RAW[label]: failures.append(f"{label}_raw_source_hash")
    for label, owners in FLOW.items():
        for owner, frozen in owners:
            try: bounds = method_span(sources[label], owner)
            except ValueError as error: failures.append(str(error)); continue
            if digest_body(sources[label], bounds) != frozen:
                failures.append(f"{label}_body_hash:{owner}")
    production = "\n".join(path.read_text() for path in session_dir.glob("*.ets"))
    for call in NAPI_CALLS:
        if production.count("sc." + call + "(") != 1: failures.append(f"production_napi_owner:{call}")
    for token in ("FlatIntentObjectParser", "FlatProfileObjectParser", "ProfileScalar"):
        if token in production: failures.append(f"production_legacy_parser:{token}")
    return failures
def legacy_capability_errors(sources, session_dir, raw=True):
    failures = []
    for label in ("cpp", "wire"):
        if raw and hashlib.sha256(sources[label].encode()).hexdigest() != LEGACY_CAPABILITY[label][1]:
            failures.append(f"legacy_{label}_raw_source_hash")
    cpp, wire, driver = clean(sources["cpp"]), clean(sources["wire"]), clean(sources["driver"])
    bindings = (("sc_capability_wire_encode_v1", "CoreCapabilityWireEncode", 2),
                ("sc_capability_wire_decode_v1", "CoreCapabilityWireDecode", 1))
    for symbol, owner, count in bindings:
        try: body = cpp[owner_span(sources["cpp"], owner, True)[1]:owner_span(sources["cpp"], owner, True)[2]]
        except ValueError as error: failures.append(str(error)); continue
        if len(re.findall(r"\b" + symbol + r"\s*\(", cpp)) != count or body.count(symbol + "(") != count:
            failures.append(f"legacy_cpp_binding:{symbol}")
    for call, owner in (("coreCapabilityWireEncode", "encodeCapabilityWire"),
                        ("coreCapabilityWireDecode", "decodeCapabilityWire")):
        try: body = wire[owner_span(sources["wire"], owner)[1]:owner_span(sources["wire"], owner)[2]]
        except ValueError as error: failures.append(str(error)); continue
        if wire.count("sc." + call + "(") != 1 or body.count("sc." + call + "(") != 1:
            failures.append(f"legacy_wire_binding:{call}")
    if any(token in wire for token in ("JSON.parse", "JSON.stringify", "TextEncoder", "TextDecoder")):
        failures.append("legacy_wire_platform_json_shadow")
    for call, owner in (("decodeCapabilityWire", "receive"), ("encodeCapabilityWire", "applyLegacy")):
        try: body = driver[method_span(sources["driver"], owner)[1]:method_span(sources["driver"], owner)[2]]
        except ValueError as error: failures.append(str(error)); continue
        if driver.count(call + "(") != 1 or body.count(call + "(") != 1:
            failures.append(f"legacy_driver_binding:{call}")
    if "CapabilityEnvelope" in "\n".join(sources.values()) or \
            (session_dir / "CapabilityEnvelope.ets").exists() or \
            sources["session"].count("handleCapability(payload)") != 1 or \
            sources["handshake"].count("handleCapability(raw: Uint8Array)") != 1:
        failures.append("legacy_capability_raw_route_or_retired_envelope")
    return failures
def auth_errors(sources, raw=True):
    failures, cpp, runtime = [], clean(sources["cpp"]), clean(sources["runtime"])
    for label in AUTH:
        if raw and hashlib.sha256(sources[label].encode()).hexdigest() != AUTH[label][1]:
            failures.append(f"auth_{label}_raw_source_hash")
    for symbol, owner, count in (("sc_auth_wire_encode_v1", "CoreAuthWireEncode", 2),
                                 ("sc_auth_wire_decode_v1", "CoreAuthWireDecode", 1)):
        try: body = cpp[owner_span(sources["cpp"], owner, True)[1]:owner_span(sources["cpp"], owner, True)[2]]
        except ValueError as error: failures.append(str(error)); continue
        if cpp.count(symbol + "(") != count or body.count(symbol + "(") != count:
            failures.append(f"auth_cpp_binding:{symbol}")
    for call, owner in (("coreAuthWireEncode", "encodeAuthWire"),
                        ("coreAuthWireDecode", "decodeAuthWire")):
        try: body = runtime[owner_span(sources["runtime"], owner)[1]:owner_span(sources["runtime"], owner)[2]]
        except ValueError as error: failures.append(str(error)); continue
        if runtime.count("sc." + call + "(") != 1 or body.count("sc." + call + "(") != 1:
            failures.append(f"auth_runtime_binding:{call}")
    for owner, token, frozen in AUTH_EFFECTS:
        try: bounds = method_span(sources["effects"], owner)
        except ValueError as error: failures.append(str(error)); continue
        body = clean(sources["effects"])[bounds[1]:bounds[2]]
        if body.count(token) != 1: failures.append(f"auth_route:effects:{owner}")
        if digest_body(sources["effects"], bounds) != frozen:
            failures.append(f"auth_body_hash:effects:{owner}")
    routes = (("session", "handleControl", "decodeAuthWire(payload)"),
              ("handshake", "handleAuth", "receiveAuth(message)"),
              ("handshake", "receiveAuth", "AuthWireKind.Auth"))
    for label, owner, token in routes:
        try: bounds = method_span(sources[label], owner)
        except ValueError as error: failures.append(str(error)); continue
        body = clean(sources[label])[bounds[1]:bounds[2]]
        if body.count(token) != 1: failures.append(f"auth_route:{label}:{owner}")
    return failures
def video_config_errors(sources, raw=True):
    failures, cpp, runtime = [], clean(sources["cpp"]), clean(sources["runtime"])
    for label in ("cpp", "runtime"):
        if raw and hashlib.sha256(sources[label].encode()).hexdigest() != VIDEO_CONFIG[label][1]:
            failures.append(f"video_config_{label}_raw_source_hash")
    for symbol, owner, count in (("sc_video_config_wire_encode_v1", "CoreVideoConfigWireEncode", 2),
                                 ("sc_video_config_wire_decode_v1", "CoreVideoConfigWireDecode", 1)):
        try: body = cpp[owner_span(sources["cpp"], owner, True)[1]:owner_span(sources["cpp"], owner, True)[2]]
        except ValueError as error: failures.append(str(error)); continue
        if cpp.count(symbol + "(") != count or body.count(symbol + "(") != count:
            failures.append(f"video_config_cpp_binding:{symbol}")
    for call, owner in (("coreVideoConfigWireEncode", "encodeVideoConfig"),
                        ("coreVideoConfigWireDecode", "decodeVideoConfig")):
        try: body = runtime[owner_span(sources["runtime"], owner)[1]:owner_span(sources["runtime"], owner)[2]]
        except ValueError as error: failures.append(str(error)); continue
        if sources["cpp"].count('"' + call + '"') != 1 or runtime.count("sc." + call + "(") != 1 or body.count("sc." + call + "(") != 1:
            failures.append(f"video_config_runtime_binding:{call}")
    try: session_body = clean(sources["session"])[method_span(sources["session"], "handleControl")[1]:method_span(sources["session"], "handleControl")[2]]
    except ValueError as error: failures.append(str(error)); session_body = ""
    if session_body.count("decodeVideoConfig(payload)") != 1 or runtime.count("JSON.") != 0:
        failures.append("video_config_session_route")
    return failures
def hello_errors(sources, raw=True):
    failures, cpp, runtime = [], clean(sources["cpp"]), clean(sources["runtime"])
    for label in HELLO:
        if raw and hashlib.sha256(sources[label].encode()).hexdigest() != HELLO[label][1]:
            failures.append(f"hello_{label}_raw_source_hash")
    for owner, symbol, count, frozen in HELLO_CPP:
        try: bounds = owner_span(sources["cpp"], owner, True)
        except ValueError as error: failures.append(str(error)); continue
        body = cpp[bounds[1]:bounds[2]]
        if cpp.count(symbol + "(") != count or body.count(symbol + "(") != count or digest_body(sources["cpp"], bounds) != frozen:
            failures.append(f"hello_cpp_binding:{symbol}")
    for owner, call, frozen in HELLO_RUNTIME:
        try: bounds = owner_span(sources["runtime"], owner)
        except ValueError as error: failures.append(str(error)); continue
        body = runtime[bounds[1]:bounds[2]]
        if runtime.count("sc." + call + "(") != 1 or body.count("sc." + call + "(") != 1 or digest_body(sources["runtime"], bounds) != frozen:
            failures.append(f"hello_runtime_binding:{call}")
    for label, owner, frozen in HELLO_ADAPTERS:
        try: bounds = owner_span(sources[label], owner)
        except ValueError as error: failures.append(str(error)); continue
        if digest_body(sources[label], bounds) != frozen:
            failures.append(f"hello_{label}_body_hash:{owner}")
    try:
        ack_body = clean(sources["ack"])[owner_span(sources["ack"], "encodeReceiverHelloAck")[1]:
                                            owner_span(sources["ack"], "encodeReceiverHelloAck")[2]]
        adapter_body = clean(sources["adapter"])[owner_span(sources["adapter"], "sessionHelloControl")[1]:
                                                    owner_span(sources["adapter"], "sessionHelloControl")[2]]
        if ack_body.count("encodeSessionHello(message)") != 1:
            failures.append("hello_ack_runtime_route")
        if adapter_body.count("pairingToken: message.pairingToken") != 1:
            failures.append("hello_adapter_projection_route")
    except ValueError as error:
        failures.append(str(error))
    for call in ("coreSessionHelloWireEncode", "coreSessionHelloWireDecode"):
        if sources["cpp"].count('"' + call + '"') != 1: failures.append(f"hello_cpp_descriptor:{call}")
    if any(token in runtime for token in ("JSON.parse", "JSON.stringify")):
        failures.append("hello_runtime_platform_json_shadow")
    routes = (("handleControl", "decodeSessionHello(payload)", 1),
              ("helloAckPayload", "encodeReceiverHelloAck(", 1),
              ("sendHelloAck", "this.helloAckPayload(", 1),
              ("submitFinalHelloAck", "this.helloAckPayload(", 1))
    for owner, token, expected in routes:
        try: body = clean(sources["session"])[method_span(sources["session"], owner)[1]:method_span(sources["session"], owner)[2]]
        except ValueError as error: failures.append(str(error)); continue
        if body.count(token) != expected: failures.append(f"hello_session_route:{owner}")
    return failures
def inject(source, bounds, text):
    return source[:bounds[1] + 1] + text + source[bounds[1] + 1:]
def self_test(cpp, intent, profile, closure, record, legacy, auth, video_config, hello, session_dir):
    failures = []
    for owner, symbol, _, _ in CPP:
        bounds = owner_span(cpp, owner, True)
        start, _, end = bounds
        broken = cpp[start:end].replace("::" + symbol + "(", "::" + symbol + "_spoof(", 1)
        for kind, fake in (("comment", f"/* ::{symbol}( */"),
                           ("string", f'const char* x="::{symbol}(";'),
                           ("renamed_fallback", "if (false) return Null(env);")):
            mutant = cpp[:start] + broken[:-1] + fake + broken[-1:] + cpp[end:]
            if not cpp_errors(mutant, False): failures.append(f"cpp_mutant:{owner}:{kind}")
    first, second = CPP[0][1], CPP[1][1]
    swapped = cpp.replace("::" + first + "(", "::__swap__(", 1).replace(
        "::" + second + "(", "::" + first + "(", 1).replace("::__swap__(", "::" + second + "(", 1)
    if not cpp_errors(swapped, False): failures.append("cpp_mutant:wrong_owner")
    if not cpp_errors("#define " + first + " Shadow\n" + cpp, False):
        failures.append("cpp_mutant:macro")
    overload = "template<class V,class E> napi_value EncodeWireBytes(napi_env,const V&,E){return nullptr;}\n"
    if not cpp_errors(overload + cpp, False): failures.append("cpp_mutant:overload")
    sources = {"intent": intent, "profile": profile}
    for label, owners in ETS.items():
        for owner, call, _ in owners:
            source, bounds = sources[label], owner_span(sources[label], owner)
            broken = source[:bounds[0]] + source[bounds[0]:bounds[2]].replace(
                "sc." + call + "(", "sc." + call + "Spoof(", 1) + source[bounds[2]:]
            for kind, fake in (("comment", f"/* sc.{call}( */"),
                               ("string", f'const x: string = "sc.{call}(";'),
                               ("renamed_fallback", "if (false) { return null; }")):
                if not ets_errors(inject(broken, owner_span(broken, owner), fake), label, False):
                    failures.append(f"{label}_mutant:{owner}:{kind}")
        first_owner, first_call, _ = owners[0]
        second_owner, second_call, _ = owners[1]
        swapped = sources[label].replace("sc." + first_call + "(", "sc.__swap__(", 1).replace(
            "sc." + second_call + "(", "sc." + first_call + "(", 1).replace(
            "sc.__swap__(", "sc." + second_call + "(", 1)
        if not ets_errors(swapped, label, False): failures.append(f"{label}_mutant:wrong_owner")
        duplicate = sources[label] + f"\nexport function {first_owner}(): null {{ return null; }}\n"
        if not ets_errors(duplicate, label, False): failures.append(f"{label}_mutant:overload")
    for label, owners in FLOW.items():
        for owner, _ in owners:
            mutant = inject(closure[label], method_span(closure[label], owner),
                            "if (false) { return; }")
            changed = dict(closure); changed[label] = mutant
            if not closure_errors(changed, session_dir, False):
                failures.append(f"flow_mutant:{label}:{owner}:renamed_fallback")
    if not cpp_errors(cpp + "\n") or not ets_errors(intent + "\n", "intent") or not ets_errors(profile + "\n", "profile"):
        failures.append("raw_hash_mutant")
    for label in record:
        changed = dict(record); changed[label] += "\n"
        if not source_record_errors(changed, RECORD_SEALS, SECURE_ABI_OWNERS, SECURE_NAPI,
                                    method_span, clean): failures.append(f"record_raw_hash_mutant:{label}")
    for label, token in (("secure_runtime", "sc.coreSecureConnectionSealVideoAsync"),
                         ("napi_init", "superconnect::RegisterSourceVideoSealNapi(env, exports);"),
                         ("secure_source_cpp", '"coreSecureConnectionSealVideoAsync"')):
        changed = dict(record); changed[label] = changed[label].replace(token, "renamedSourceSecureNapi", 1)
        if not source_record_errors(changed, RECORD_SEALS, SECURE_ABI_OWNERS, SECURE_NAPI,
                                    method_span, clean, False):
            failures.append(f"source_secure_napi_mutant:{label}")
    record_routes = {
        "session": "this.handshake.pushBytes(data)",
        "handshake": "recordMaterial.prepare(",
        "secure_material": "runtime.recordMaterialPrepared(",
        "final_ack": "finalAckSubmittedEvent(",
        "transport_owner": "sendPreparedFrame(bytes)",
        "transport_server": "openActiveVideoRecord(record)",
        "receiver": "openActiveVideoRecord(frame)",
        "source_transport": "writer.submitMedia(bytes, keyframe)",
        # Mutate a live f849 normal-media call so the negative self-test cannot pass via a stale
        # pre-recovery literal that no longer exists in SourceConnectionOwner.
        "source_owner": "await session.sendVideoAccessUnit(item.bytes, item.keyframe, item.ptsUs",
    }
    for label, token in [*record_routes.items(), ("session", "this.handshake.canReturnInput()"),
                         ("handshake", "this.capability.canReturnInput()"),
                         ("receiver", "enabled && this.canReturnInput()")]:
        changed = dict(record); changed[label] = changed[label].replace(token, "renamedRecordRoute", 1)
        if not source_record_errors(changed, RECORD_SEALS, SECURE_ABI_OWNERS, SECURE_NAPI,
                                    method_span, clean, False): failures.append(f"record_route_mutant:{label}")
    for label, token in (("cpp", "sc_capability_wire_encode_v1"),
                         ("wire", "coreCapabilityWireDecode"),
                         ("driver", "decodeCapabilityWire(raw)"),
                         ("source_driver", "decodeCapabilityIntentV2(raw)")):
        changed = dict(legacy); changed[label] = changed[label].replace(token, "renamed_wire", 1)
        if not legacy_capability_errors(changed, session_dir, False) and not source_capability_errors(
                changed, SOURCE_CAPABILITY, method_span, clean, False):
            failures.append(f"legacy_capability_mutant:{label}")
    for label, token in (("cpp", "sc_auth_wire_encode_v1"),
                         ("runtime", "coreAuthWireDecode"),
                         ("session", "decodeAuthWire(payload)"),
                         ("handshake", "receiveAuth(message)"),
                         ("effects", "encodeAuthWire(message)")):
        changed = dict(auth); changed[label] = changed[label].replace(token, "renamedAuthWire", 1)
        if not auth_errors(changed, False) and not source_auth_errors(changed, method_span, clean):
            failures.append(f"auth_mutant:{label}")
    for label in AUTH:
        changed = dict(auth); changed[label] += "\n"
        if not auth_errors(changed): failures.append(f"auth_raw_hash_mutant:{label}")
    for label, token in (("session", "this.side === CoreSessionSide.Initiator && auth.kind === AuthWireKind.AuthAck"),
                         ("handshake", "receiveAuth(message)"),
                         ("source_effects", "openSourcePairSecret(")):
        changed = dict(auth); changed[label] = changed[label].replace(token, "renamedAuthRoute", 1)
        if not source_auth_errors(changed, method_span, clean): failures.append(f"source_auth_mutant:{label}")
    for label, token in (("cpp", "sc_video_config_wire_encode_v1"),
                         ("runtime", "coreVideoConfigWireDecode"),
                         ("session", "decodeVideoConfig(payload)")):
        changed = dict(video_config); changed[label] = changed[label].replace(token, "renamedVideoConfig", 1)
        if not video_config_errors(changed, False): failures.append(f"video_config_mutant:{label}")
    changed = dict(video_config); changed["runtime"] += "\n"
    if not video_config_errors(changed): failures.append("video_config_raw_hash_mutant")
    for label, token in (("cpp", "sc_session_hello_wire_encode_v1"),
                         ("runtime", "coreSessionHelloWireDecode"),
                         ("adapter", "pairingToken: message.pairingToken"),
                         ("ack", "encodeSessionHello(message)"),
                         ("session", "decodeSessionHello(payload)")):
        changed = dict(hello); changed[label] = changed[label].replace(token, "renamedHelloWire", 1)
        if not hello_errors(changed, False) and not source_hello_errors(
                changed["session"], method_span, clean): failures.append(f"hello_mutant:{label}")
    changed = dict(hello)
    changed["session"] = changed["session"].replace("sessionHelloControl(hello)", "renamedHelloRoute", 1)
    if not source_hello_errors(changed["session"], method_span, clean):
        failures.append("hello_mutant:source_receiver_route")
    for label in HELLO:
        changed = dict(hello); changed[label] += "\n"
        if not hello_errors(changed): failures.append(f"hello_raw_hash_mutant:{label}")
    return failures
def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("napi", type=Path); parser.add_argument("intent", type=Path)
    parser.add_argument("profile", type=Path); parser.add_argument("--self-test", action="store_true")
    parser.add_argument("--print-current-seals", action="store_true")
    args = parser.parse_args()
    cpp, intent, profile = (path.read_bytes().decode() for path in (args.napi, args.intent, args.profile))
    session_dir = args.intent.parent
    closure = {"session": (session_dir / "Session.ets").read_text(),
               "driver": (session_dir / "SessionCapabilityIntentV2Driver.ets").read_text(),
               "capability": (session_dir / "SessionCapabilityDriver.ets").read_text(),
               "handshake": (session_dir / "SessionHandshakeDriver.ets").read_text()}
    root = Path(__file__).resolve().parent.parent
    record = {label: (root / path).read_text() for label, (path, _) in RECORD.items()}
    record.update({"session": closure["session"], "handshake": closure["handshake"]})
    legacy = {label: (root / path).read_text() for label, (path, _) in LEGACY_CAPABILITY.items()}
    legacy.update({"driver": closure["capability"], "session": closure["session"],
                   "handshake": closure["handshake"],
                   "source_driver": (root / SOURCE_CAPABILITY[0]).read_text()})
    auth = {label: (root / path).read_text() for label, (path, _) in AUTH.items()}
    auth.update({"session": closure["session"], "handshake": closure["handshake"]})
    video_config = {label: (root / path).read_text() for label, (path, _) in VIDEO_CONFIG.items()}
    video_config["session"] = closure["session"]
    hello = {label: (root / path).read_text() for label, (path, _) in HELLO.items()}
    hello["session"] = closure["session"]
    if args.print_current_seals:
        print(json.dumps(current_seals(
            cpp, intent, profile, closure, record, legacy, auth, video_config, hello, FLOW,
            AUTH_EFFECTS, HELLO_CPP, HELLO_RUNTIME, HELLO_ADAPTERS, ETS, CPP,
            method_span, owner_span, digest_body), sort_keys=True))
        return 0
    failures = cpp_errors(cpp) + ets_errors(intent, "intent") + ets_errors(profile, "profile") + \
        closure_errors(closure, session_dir) + source_record_errors(
            record, RECORD_SEALS, SECURE_ABI_OWNERS, SECURE_NAPI, method_span, clean) + \
        legacy_capability_errors(legacy, session_dir) + source_capability_errors(
            legacy, SOURCE_CAPABILITY, method_span, clean) + auth_errors(auth) + \
        source_auth_errors(auth, method_span, clean) + video_config_errors(video_config) + \
        hello_errors(hello) + source_hello_errors(hello["session"], method_span, clean)
    if args.self_test and not failures:
        failures += self_test(cpp, intent, profile, closure, record, legacy, auth, video_config, hello, session_dir)
    if failures:
        print("\n".join("harmony_capability_intent_codec_authority:" + item for item in failures)); return 1
    print("ok: Harmony codec NAPI and ArkTS owners retain sole canonical authority"); return 0
if __name__ == "__main__":
    raise SystemExit(main())
