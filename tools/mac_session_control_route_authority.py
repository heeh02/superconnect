#!/usr/bin/env python3
"""Exact Mac session-CONTROL ingress and Rust codec ownership checks."""

import re


_DIRECTIVE = re.compile(r"#(?:if|elseif|else|endif)\b")
_EXTENSION = re.compile(
    r"\bextension\s+Session(?:\s*:\s*[^\{]+|\s+where\s+[^\{]+)?\s*\{")
_ANY_HANDLE_CONTROL = re.compile(r"\bfunc\s+handleControl\s*\(")
_HANDLE_CONTROL = re.compile(
    r"(?m)^[ \t]*(?:(?:private|fileprivate|internal|public|package|nonisolated)\s+)*"
    r"func\s+handleControl\s*\(")


def _balanced_region(source, opening):
    depth = 1
    for offset in range(opening + 1, len(source)):
        depth += (source[offset] == "{") - (source[offset] == "}")
        if depth == 0:
            return source[opening + 1:offset], offset
    return None


def _top_level_method_bodies(extension_body):
    bodies = []
    for match in _HANDLE_CONTROL.finditer(extension_body):
        depth = extension_body[:match.start()].count("{") \
            - extension_body[:match.start()].count("}")
        if depth != 0:
            continue
        opening = extension_body.find("{", match.end())
        region = _balanced_region(extension_body, opening) if opening >= 0 else None
        if region is None:
            return []
        bodies.append(region[0])
    return bodies


def session_handle_control_body(values, control):
    """Return the sole reachable Session.handleControl body, or None for any ambiguity."""
    owner_source = values.get(control)
    if owner_source is None or _DIRECTIVE.search(owner_source):
        return None
    if sum(len(_ANY_HANDLE_CONTROL.findall(code)) for code in values.values()) != 1:
        return None
    bodies = []
    for match in _EXTENSION.finditer(owner_source):
        region = _balanced_region(owner_source, match.end() - 1)
        if region is None:
            return None
        bodies.extend(_top_level_method_bodies(region[0]))
    if len(bodies) != 1 or re.search(r"\bfunc\b", bodies[0]):
        return None
    return bodies[0]


def route_spoof_candidates(sources, control, route):
    """Mutations that must not satisfy reachability merely by retaining a file-level token."""
    marker = "extension Session {"
    if sources[control].count(marker) != 1:
        raise SystemExit("mac_session_control_route_fixture_owner_invalid")
    removed = sources[control].replace(route, "removed_session_control_route", 1)
    dead = dict(sources)
    dead[control] = removed.replace(
        marker,
        marker + "\nfunc deadRouteForAuthority(_ payload: Data) { _ = " + route + " }",
        1,
    )
    conditional = dict(sources)
    conditional[control] = sources[control].replace(
        route, "#if NEVER\n" + route + "\n#endif", 1)
    return (("dead_method", dead), ("conditional", conditional))


def session_control_route_authority(root, swift_code):
    sources = {
        path: swift_code(path.read_text(encoding="utf-8"))
        for path in (root / "mac/Sources").rglob("*.swift")
    }
    owner = root / "mac/Sources/SuperconnectCore/CoreWireFFI.swift"
    control = root / "mac/Sources/SuperconnectCore/Session+ControlEnvelope.swift"
    session = root / "mac/Sources/SuperconnectCore/Session.swift"
    model = root / "mac/Sources/SuperconnectCore/MediaRecoveryControl.swift"
    input_model = root / "mac/Sources/SuperconnectCore/InputResetControl.swift"
    control_model = root / "mac/Sources/SuperconnectCore/SessionControlWire.swift"
    auth_model = root / "mac/Sources/SuperconnectCore/PortableAuthWireCodec.swift"
    video_config = root / "mac/Sources/SuperconnectCore/VideoConfigControl.swift"
    commands = root / "mac/Sources/SuperconnectCore/Session+Commands.swift"
    initiator = root / "mac/Sources/SuperconnectCore/Session+RustActive.swift"
    responder = root / "mac/Sources/SuperconnectPrivateReverseSink/MacPrivateSessionControlWireCodec.swift"
    receiver_media = responder.parent / "MacPrivateReceiverMediaControlCodec.swift"
    responder_transport = responder.parent / "MacPrivateResponderOwnerTransportAdapter.swift"
    receiver_heartbeat = responder.parent / "MacPrivateReceiverHeartbeatControl.swift"
    expected = {
        "sc_keyframe_request_wire_encode_v1": {owner: 2},
        "sc_keyframe_request_wire_decode_v1": {owner: 1},
        "sc_input_reset_wire_encode_v1": {owner: 2},
        "sc_input_reset_wire_decode_v1": {owner: 1},
        # The private receiver cannot import Core-internal SessionControlWire. These two native
        # routing edges therefore project the same canonical Rust ABI directly and stay sealed to
        # their exact files and call counts.
        "sc_session_control_wire_encode_v1": {
            control_model: 2,
            responder_transport: 2,
            receiver_heartbeat: 2,
        },
        "sc_session_control_wire_decode_v1": {
            control_model: 1,
            receiver_heartbeat: 1,
        },
        "sc_auth_wire_encode_v1": {auth_model: 2},
        "sc_auth_wire_decode_v1": {auth_model: 1},
        "sc_video_config_wire_encode_v1": {video_config: 2},
        "sc_video_config_wire_decode_v1": {video_config: 1},
    }
    main_routes = (
        "KeyframeRequestControl(wirePayload: payload)",
        "InputResetControl(wirePayload: payload)",
        "SessionControlWire(wirePayload: payload)",
    )
    auth_route = "PortableAuthWireCodec.decode(payload)"

    def valid(values):
        declarations = "\n".join(values.values())
        handle_body = session_handle_control_body(values, control)
        if handle_body is None:
            return False
        for symbol, symbol_owners in expected.items():
            owners = [path for path, code in values.items() if symbol in code]
            if set(owners) != set(symbol_owners) or any(
                len(re.findall(r"\b" + symbol + r"\s*\(", values[path])) != count
                for path, count in symbol_owners.items()
            ):
                return False
            if re.search(r"\b(?:func|let|var)\s+" + symbol + r"\b", declarations):
                return False
        if any(
            [path for path, code in values.items() if route in code] != [control]
            or values[control].count(route) != 1 or handle_body.count(route) != 1
            for route in main_routes
        ):
            return False
        auth_route_owners = {path for path, code in values.items() if auth_route in code}
        return auth_route_owners == {control, responder} \
            and values[control].count(auth_route) == 1 and handle_body.count(auth_route) == 1 \
            and values[responder].count("KeyframeRequestControl().wirePayload") == 1 \
            and values[model].count("RustWireRuntime.encodeKeyframeRequest(reason)") == 1 \
            and values[model].count("RustWireRuntime.decodeKeyframeRequest(wirePayload)") == 1 \
            and values[commands].count("InputResetControl(reason: reason)?.wirePayload") == 1 \
            and values[input_model].count("RustWireRuntime.encodeInputReset(reason)") == 2 \
            and values[input_model].count("RustWireRuntime.decodeInputReset(wirePayload)") == 1 \
            and values[commands].count("SessionControlWire.bye.wirePayload") == 1 \
            and values[control_model].count("RustWireRuntime.encodeSessionControl(self)") == 1 \
            and values[control_model].count("RustWireRuntime.decodeSessionControl(wirePayload)") == 1 \
            and values[initiator].count("PortableAuthWireCodec.encode(") == 1 \
            and values[responder].count(auth_route) == 1 \
            and values[responder].count("PortableAuthWireCodec.encode(") == 2 \
            and values[commands].count("let message = VideoConfigControl(") == 1 \
            and values[receiver_media].count("VideoConfigControl(wirePayload: payload)") == 1 \
            and '"type":"request_keyframe"' not in declarations \
            and '"type": "input_reset"' not in declarations \
            and not any(token in declarations for token in (
                '"type":"ping"', '"type":"pong"', '"type":"bye"'))

    if not valid(sources):
        raise SystemExit("mac_keyframe_request_wire_authority_mismatch")
    for symbol, symbol_owners in expected.items():
        for symbol_owner in symbol_owners:
            removed = dict(sources)
            removed[symbol_owner] = removed[symbol_owner].replace(
                symbol, "renamed_keyframe_request_wire", 1)
            if valid(removed):
                raise SystemExit(
                    f"mac_keyframe_request_wire_authority_mutation_failed: {symbol}"
                )
    for route in (*main_routes, auth_route):
        relocated = dict(sources)
        relocated[control] = relocated[control].replace(
            route, "removed_session_control_route", 1)
        relocated[session] += "\n" + route
        if valid(relocated):
            raise SystemExit(f"mac_session_control_route_owner_mutation_failed: {route}")
        for kind, candidate in route_spoof_candidates(sources, control, route):
            if valid(candidate):
                raise SystemExit(f"mac_session_control_route_{kind}_mutation_failed: {route}")
