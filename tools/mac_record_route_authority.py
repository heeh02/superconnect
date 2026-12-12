"""Mac component Record ABI and combined secure-connection route authority checks."""

from __future__ import annotations

import re
from pathlib import Path
from typing import Callable


def record_authority(root: Path, swift_code: Callable[[str], str]) -> None:
    source_root = root / "mac/Sources"
    sources = {
        path: swift_code(path.read_text(encoding="utf-8"))
        for path in source_root.rglob("*.swift")
    }
    owner = root / "mac/Sources/SuperconnectCore/PortableRecordRuntime.swift"
    expected = {
        "sc_record_context_derive_v1": 1,
        "sc_record_sealer_new_v1": 1,
        "sc_record_sealer_free_v1": 2,
        "sc_record_opener_new_v1": 1,
        "sc_record_opener_free_v1": 1,
        "sc_record_seal_v1": 2,
        "sc_record_open_v1": 2,
    }
    all_code = "\n".join(sources.values())
    for symbol, count in expected.items():
        owners = [path for path, code in sources.items() if symbol in code]
        if owners != [owner] or len(
            re.findall(r"\b" + symbol + r"\s*\(", sources[owner])
        ) != count:
            raise SystemExit(f"mac_record_core_abi_authority_mismatch: {symbol}")
        if re.search(r"\b(?:func|let|var)\s+" + symbol + r"\b", all_code):
            raise SystemExit(f"mac_record_core_abi_shadow_present: {symbol}")

    state_owner = root / "mac/Sources/SuperconnectCore/PortableSecureConnectionRuntime.swift"
    data_owner = root / "mac/Sources/SuperconnectCore/PortableSecureConnectionDataPlane.swift"
    secure_expected = {
        "sc_secure_connection_new_v1": (state_owner, 1),
        "sc_secure_connection_free_v1": (state_owner, 2),
        "sc_secure_connection_observe_record_version_v1": (state_owner, 1),
        "sc_secure_connection_apply_session_v1": (state_owner, 1),
        "sc_secure_connection_record_material_prepared_v1": (state_owner, 1),
        "sc_secure_connection_records_activated_v1": (state_owner, 1),
        "sc_secure_connection_pop_effect_v1": (state_owner, 1),
        "sc_secure_connection_snapshot_v1": (state_owner, 1),
        "sc_secure_connection_seal_frame_v1": (data_owner, 2),
        "sc_secure_connection_push_v1": (data_owner, 2),
        "sc_secure_connection_next_inbound_v1": (data_owner, 1),
        "sc_secure_connection_consume_inbound_v1": (data_owner, 2),
    }
    for symbol, (secure_owner, count) in secure_expected.items():
        owners = [path for path, code in sources.items() if symbol in code]
        if owners != [secure_owner] or len(
            re.findall(r"\b" + symbol + r"\s*\(", sources[secure_owner])
        ) != count:
            raise SystemExit(f"mac_secure_connection_abi_authority_mismatch: {symbol}")
        if re.search(r"\b(?:func|let|var)\s+" + symbol + r"\b", all_code):
            raise SystemExit(f"mac_secure_connection_abi_shadow_present: {symbol}")

    required = {
        root / "mac/Sources/SuperconnectCore/RustInitiatorSessionDriver.swift": (
            ("PortableSecureConnectionRuntime", 2),
            ("runtime.observeRecordVersion", 1),
            ("runtime.recordMaterialPrepared", 2),
            ("runtime.recordsActivated", 1),
        ),
        root / "mac/Sources/SuperconnectCore/Session.swift": (
            ("rustSession?.frameOutbound(", 1),
            ("rustSession?.authenticatedPayload(", 1),
            ("rustSession?.receiveBytes(", 1),
            ("rustSession?.receiveBufferedBytes(", 1),
            ("!(transport is TcpTransport) && transport is InMemorySessionFixtureTransport", 1),
            ("guard allowsRemoteInput else", 1),
            ("committedInputPolicy == .remoteControl && hasAuthenticatedRecords", 1),
        ),
        root / "mac/Sources/SuperconnectCore/Session+ControlEnvelope.swift": (
            ("guard allowsRemoteInput else", 1),
        ),
        root / "mac/Sources/SuperconnectCore/Session+RustActive.swift": (
            ("trustedLocal: isInMemoryFixture,", 1),
            ("self.isInMemoryFixture || self.hasAuthenticatedRecords", 1),
            ("self.committedInputPolicy = binding.inputPolicy", 1),
        ),
        root / "mac/Sources/superconnect-mac/main.swift": (
            ("session.framedPayload(", 1),
            ("transport.send(frame)", 1),
            ("FrameCodec.encodeHeader", 0),
            ("transport.send(parts:", 0),
        ),
        root
        / "mac/Sources/superconnect-app/Services/Connection/Role/HostMediaRouter+Routing.swift": (
            ("authenticatedPayload(", 1),
            ("sendOptional(frame: record", 1),
        ),
    }
    for path, tokens in required.items():
        code = sources[path]
        if any(code.count(token) != count for token, count in tokens):
            raise SystemExit(f"mac_record_route_authority_mismatch: {path.relative_to(root)}")
    for path in (
        root / "mac/Sources/SuperconnectCore/RustInitiatorSessionDriver.swift",
        root / "mac/Sources/SuperconnectCore/Session.swift",
    ):
        if any(
            token in sources[path]
            for token in ("PortableRecordRuntime", "var recordsActive", "records.seal(", "records.open(")
        ):
            raise SystemExit(f"mac_platform_record_composition_remains: {path.relative_to(root)}")

    mutated = dict(sources)
    mutated[owner] = mutated[owner].replace("sc_record_seal_v1(", "renamed_record_seal(", 1)
    if all(
        len(re.findall(r"\b" + symbol + r"\s*\(", mutated[owner])) == count
        for symbol, count in expected.items()
    ):
        raise SystemExit("mac_record_authority_mutation_fixture_failed")
    secure_mutated = dict(sources)
    secure_mutated[data_owner] = secure_mutated[data_owner].replace(
        "sc_secure_connection_seal_frame_v1(", "renamed_secure_connection_seal(", 1
    )
    if all(
        len(re.findall(r"\b" + symbol + r"\s*\(", secure_mutated[secure_owner])) == count
        for symbol, (secure_owner, count) in secure_expected.items()
    ):
        raise SystemExit("mac_secure_connection_authority_mutation_fixture_failed")
