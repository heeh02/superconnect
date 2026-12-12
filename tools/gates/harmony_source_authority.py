"""Role-aware Harmony Source/Receiver authority checks for the protocol gate."""

import hashlib
import re

SOURCE_CAPABILITY = (
    "harmony/entry/src/main/ets/session/SourceCapabilityDriver.ets",
    "f1f1e8ddb500f1c978b95a0ece4c0e1fcae8f7a15d24479bd366f3e7a7db094c",
)


SECURE_ABI_OWNERS = {
    # Constructor/destructor live in the shared owner header. The receiver/control adapter owns
    # the synchronous frame/effect bridge, while SourceVideoSealNapi owns only async video sealing.
    "secure_owner": {"sc_secure_connection_new_v1": 1, "sc_secure_connection_free_v1": 1},
    "secure_cpp": {
        "sc_secure_connection_observe_record_version_v1": 1,
        "sc_secure_connection_apply_session_v1": 1,
        "sc_secure_connection_record_material_prepared_v1": 1,
        "sc_secure_connection_records_activated_v1": 1,
        "sc_secure_connection_pop_effect_v1": 2,
        "sc_secure_connection_snapshot_v1": 1,
        "sc_secure_connection_seal_frame_v1": 2,
        "sc_secure_connection_push_v1": 1,
        "sc_secure_connection_next_inbound_v1": 2,
        "sc_secure_connection_consume_inbound_v1": 4,
    },
    "secure_source_cpp": {"sc_secure_connection_seal_frame_v1": 2},
}


def secure_napi_errors(sources, method_span, clean):
    """Validate the Source async-seal bridge from ArkTS through the native registration."""
    failures = []
    runtime = clean(sources["secure_runtime"])
    try:
        bounds = method_span(sources["secure_runtime"], "sealVideoFrame")
        body = runtime[bounds[1]:bounds[2]]
        if body.count("sc.coreSecureConnectionSealVideoAsync(this.requireHandle(), fields, payload)") != 1:
            failures.append("secure_source_runtime_route")
    except ValueError as error:
        failures.append(str(error))

    init = sources["napi_init"]
    if init.count('#include "SourceVideoSealNapi.h"') != 1 or \
            init.count("superconnect::RegisterSourceVideoSealNapi(env, exports);") != 1:
        failures.append("secure_source_napi_registration")
    source_cpp = sources["secure_source_cpp"]
    if source_cpp.count("void RegisterSourceVideoSealNapi(napi_env env, napi_value exports)") != 1 or \
            source_cpp.count('"coreSecureConnectionSealVideoAsync"') != 1:
        failures.append("secure_source_napi_descriptor")
    return failures


def record_errors(sources, record, secure_abi_owners, secure_napi, method_span, clean, raw=True):
    """Validate the shared secure owner plus the receiver and source adapters."""
    failures = []
    for label, source in sources.items():
        expected_hash = record[label][1]
        if raw and hashlib.sha256(source.encode()).hexdigest() != expected_hash:
            failures.append(f"{label}_raw_source_hash")

    cpp, runtime = sources["secure_cpp"], sources["secure_runtime"]
    for label, bindings in secure_abi_owners.items():
        source = clean(sources[label])
        for symbol, expected in bindings.items():
            if len(re.findall(r"\b" + symbol + r"\s*\(", source)) != expected:
                failures.append(f"{label}_binding:{symbol}")

    owner = clean(sources["secure_owner"])
    for consumer in (sources["secure_cpp"], sources["secure_source_cpp"]):
        if consumer.count('#include "CoreSecureConnectionOwner.h"') != 1 or \
                consumer.count("using superconnect::napi::SecureConnectionOwner;") != 1:
            failures.append("secure_owner_shared_binding")
    if owner.count("class SecureConnectionOwner final") != 1 or \
            owner.count("mutable std::recursive_mutex mutex_") != 1:
        failures.append("secure_owner_definition")

    source_cpp = clean(sources["secure_source_cpp"])
    try:
        source_seal = method_span(sources["secure_source_cpp"], "ExecuteAsyncVideoSeal")
        source_seal_body = source_cpp[source_seal[1]:source_seal[2]]
        for token in ("work->owner->Lock()", "work->owner->IsOpenLocked()",
                      "superconnect::wire::EncodeVideoMeta", "sc_secure_connection_seal_frame_v1"):
            if token not in source_seal_body:
                failures.append(f"secure_source_route:{token}")
    except ValueError as error:
        failures.append(str(error))
    failures.extend(secure_napi_errors(sources, method_span, clean))

    for call in secure_napi:
        if cpp.count('"' + call + '"') != 1 or len(re.findall(
                r"\bsc\." + call + r"\s*\(", clean(runtime))) != 1:
            failures.append(f"secure_napi_binding:{call}")
    joined = "\n".join(sources.values())
    for token in ("createCipher", "AES256", "hkdfSha256", "rawHmac"):
        if token in clean(joined):
            failures.append(f"record_platform_crypto_shadow:{token}")

    routes = {
        "session": ("this.handshake.pushBytes(data)", "this.handshake.sealFrame(channel",
                    "await this.routeInbound(frames[0])", "await this.handshake.waitForIdle()",
                    "this.handshake.advanceBuffered()", "this.handshake.canReturnInput()",
                    "this.handshake.hasAuthenticatedRecords()", "if (!this.canReturnInput())"),
        "handshake": ("runtime.observeRecordVersion", "recordMaterial.prepare(",
                      "recordsActivated(effect.operation", "snapshot().recordsActive",
                      "this.isReady() && this.capability.canReturnInput()",
                      "CoreSessionOrigin.MutualAuthenticationRequired"),
        "secure_material": ("runtime.recordMaterialPrepared(", "secret?.fill(0)",
                            "pairSecret?.fill(0)"),
        "final_ack": ("finalAckSubmittedEvent(",),
        "transport_owner": ("sendPreparedFrame(bytes)", "openAuxiliaryVideoRecord(record)",
                            "this.currentOwnerId !== this.readyOwnerId"),
        "transport_server": ("openActiveVideoRecord(record)",),
        "receiver": ("openActiveVideoRecord(frame)", "drop unauthenticated UDP video record",
                     "enabled && this.canReturnInput()", "encodeInputReset(reason)"),
        "source_transport": ("sendCompleted(bytes: Uint8Array): Promise<void>",
                              "writer.submitMedia(bytes, keyframe)"),
        "source_owner": ("CoreSessionSide.Initiator", "CoreSessionMediaRole.Host",
                          # Recovery split source setup into two explicit owners. Keep the
                          # config→capture ordering and require both normal and recovery media
                          # paths to enter Session's canonical Rust-sealing sender.
                          "await session.sendSourceVideoConfig(this.captureWidth, this.captureHeight, 60)",
                          "sc.startSourceCapture(",
                          "await session.sendVideoAccessUnit(item.bytes, item.keyframe, item.ptsUs",
                          "await session.sendSourceRecoveryAnchorAndVideo(recovery, item.bytes, item.keyframe,"),
    }
    for label, tokens in routes.items():
        if any(token not in sources[label] for token in tokens):
            failures.append(f"record_route:{label}")
    if any(token in sources["session"] + sources["handshake"] for token in
           ("CoreRecordRuntime", "PreparedRecordActivation", "this.records.open", "this.records.seal")):
        failures.append("platform_record_composition_retained")
    return failures


def current_seals(cpp_source, intent_source, profile_source, closure, record, legacy, auth,
                  video_config, hello, flow, auth_effects, hello_cpp, hello_runtime,
                  hello_adapters, ets, cpp_owners, method_span, owner_span, digest_body):
    """Emit every raw/body seal consumed by this gate after semantic review."""
    codec_sources = {"cpp": cpp_source, "intent": intent_source, "profile": profile_source}
    return {
        "codecRawSha256": {
            label: hashlib.sha256(source.encode()).hexdigest()
            for label, source in codec_sources.items()
        },
        "codecBodySha256": {
            "cpp": {
                owner: digest_body(cpp_source, owner_span(cpp_source, owner, True))
                for owner, _, _, _ in cpp_owners
            },
            **{
                label: {
                    owner: digest_body(codec_sources[label], owner_span(codec_sources[label], owner))
                    for owner, _, _ in owners
                }
                for label, owners in ets.items()
            },
        },
        "closureRawSha256": {
            label: hashlib.sha256(source.encode()).hexdigest()
            for label, source in closure.items()
        },
        "capabilityRawSha256": {
            "intentDriver": hashlib.sha256(closure["driver"].encode()).hexdigest(),
            "receiverDriver": hashlib.sha256(legacy["driver"].encode()).hexdigest(),
            "sourceDriver": hashlib.sha256(legacy["source_driver"].encode()).hexdigest(),
        },
        "sourceCapabilityRawSha256": hashlib.sha256(legacy["source_driver"].encode()).hexdigest(),
        "legacyCapabilityRawSha256": {
            label: hashlib.sha256(source.encode()).hexdigest()
            for label, source in legacy.items()
        },
        "authRawSha256": {
            label: hashlib.sha256(source.encode()).hexdigest()
            for label, source in auth.items()
        },
        "videoConfigRawSha256": {
            label: hashlib.sha256(source.encode()).hexdigest()
            for label, source in video_config.items()
        },
        "helloRawSha256": {
            label: hashlib.sha256(source.encode()).hexdigest()
            for label, source in hello.items()
        },
        "secureConnectionRawSha256": {
            label: hashlib.sha256(source.encode()).hexdigest()
            for label, source in record.items()
        },
        "sessionControlBodySha256": {
            owner: digest_body(closure["session"], method_span(closure["session"], owner))
            for owner, _ in flow["session"]
        },
        "intentDriverBodySha256": {
            owner: digest_body(closure["driver"], method_span(closure["driver"], owner))
            for owner, _ in flow["driver"]
        },
        "authBodySha256": {
            owner: digest_body(auth["effects"], method_span(auth["effects"], owner))
            for owner, _, _ in auth_effects
        },
        "secureSourceBodySha256": {
            "executeAsyncVideoSeal": digest_body(
                record["secure_source_cpp"], method_span(record["secure_source_cpp"], "ExecuteAsyncVideoSeal")
            ),
            "sealVideoFrame": digest_body(
                record["secure_runtime"], method_span(record["secure_runtime"], "sealVideoFrame")
            ),
        },
        "helloCppBodySha256": {
            owner: digest_body(hello["cpp"], owner_span(hello["cpp"], owner, True))
            for owner, _, _, _ in hello_cpp
        },
        "helloRuntimeBodySha256": {
            owner: digest_body(hello["runtime"], owner_span(hello["runtime"], owner))
            for owner, _, _ in hello_runtime
        },
        "helloAdapterBodySha256": {
            label: digest_body(hello[label], owner_span(hello[label], owner))
            for label, owner, _ in hello_adapters
        },
        "helloCppRawSha256": hashlib.sha256(hello["cpp"].encode()).hexdigest(),
        "handshakeRawSha256": hashlib.sha256(closure["handshake"].encode()).hexdigest(),
    }


def source_capability_errors(sources, source_capability, method_span, clean, raw=True):
    """Ensure the initiator owner is selected and rejects the legacy capability path."""
    failures = []
    source = sources["source_driver"]
    if raw and hashlib.sha256(source.encode()).hexdigest() != source_capability[1]:
        failures.append("source_driver_raw_source_hash")
    source_code, handshake = clean(source), clean(sources["handshake"])
    if handshake.count("new SourceCapabilityDriver(") != 1 or \
            handshake.count("new SessionCapabilityDriver(") != 1:
        failures.append("capability_role_owner_selection")
    routes = (("receiveProfile", "decodeCapabilityIntentProfileV2(raw)"),
              ("receiveTransaction", "decodeCapabilityIntentV2(raw)"),
              ("receive", "this.fail(this.operation)"),
              ("receiveIntentProfile", "this.receiveProfile(raw)"),
              ("receiveIntent", "this.receiveTransaction(raw)"),
              ("send", "this.sendCompleted(payload)"))
    for owner, token in routes:
        try:
            bounds = method_span(source, owner)
        except ValueError as error:
            failures.append(str(error))
            continue
        if source_code[bounds[1]:bounds[2]].count(token) != 1:
            failures.append(f"source_capability_route:{owner}")
    if any(token in source_code for token in ("decodeCapabilityWire", "JSON.parse", "JSON.stringify")):
        failures.append("source_capability_platform_codec_shadow")
    return failures


def source_auth_errors(sources, method_span, clean):
    """Bind Source and Receiver authentication ingress to the matching Rust-owned effects."""
    failures = []
    routes = (
        ("session", "handleControl", "decodeAuthWire(payload)"),
        ("session", "handleControl", "this.side === CoreSessionSide.Responder && auth.kind === AuthWireKind.Auth"),
        ("session", "handleControl", "this.side === CoreSessionSide.Initiator && auth.kind === AuthWireKind.AuthAck"),
        ("session", "handleControl", "this.side === CoreSessionSide.Initiator && auth.kind === AuthWireKind.PairSecret"),
        ("handshake", "handleAuth", "receiveAuth(message)"),
        ("handshake", "receiveAuth", "AuthWireKind.Auth"),
        ("handshake", "handleAuthAck", "this.sourceEffects !== null"),
        ("handshake", "handlePairSecret", "this.sourceEffects !== null"),
        ("source_effects", "receiveAuthAck", "message.kind !== AuthWireKind.AuthAck"),
        ("source_effects", "receiveAuthAck", "CoreSessionEventKind.PeerAuthAck"),
        ("source_effects", "receivePairSecret", "message.kind !== AuthWireKind.PairSecret"),
        ("source_effects", "receivePairSecret", "openSourcePairSecret("),
        ("source_effects", "sendHello", "await this.callbacks.sendHelloCompleted(publicKey)"),
        ("source_effects", "sendAuth", "encodeAuthWire"),
        ("source_effects", "sendAuth", "await this.callbacks.sendControlBytesCompleted(payload)"),
    )
    for label, owner, token in routes:
        try:
            bounds = method_span(sources[label], owner)
        except ValueError as error:
            failures.append(str(error))
            continue
        if clean(sources[label])[bounds[1]:bounds[2]].count(token) != 1:
            failures.append(f"auth_route:{label}:{owner}")
    return failures


def source_hello_errors(session, method_span, clean):
    """Require the common Session hello ingress to branch by the real session side."""
    failures = []
    try:
        bounds = method_span(session, "handleControl")
    except ValueError as error:
        return [str(error)]
    body = clean(session)[bounds[1]:bounds[2]]
    routes = (
        ("decodeSessionHello(payload)", 1),
        ("this.side === CoreSessionSide.Responder && hello.kind === SessionHelloKind.Hello", 1),
        ("this.side === CoreSessionSide.Initiator && hello.kind === SessionHelloKind.HelloAck", 1),
        ("sessionHelloControl(hello)", 2),
    )
    for token, expected in routes:
        if body.count(token) != expected:
            failures.append("hello_session_route:handleControl")
    return failures
