"""Discover authoritative protocol cases and platform test sources."""

from __future__ import annotations

from pathlib import Path
from typing import Any

from inventory_common import (
    InventoryError,
    files_under,
    load_json,
    matching,
    relative,
    require_dict,
)


def _named_cases(
    document: dict[str, Any],
    *,
    source: str,
    key: str,
    prefix: str,
    identity: str = "name",
) -> list[str]:
    values = document.get(key)
    if not isinstance(values, list) or not values:
        raise InventoryError(f"test_inventory_vector_cases_required:{source}:{key}")
    result: list[str] = []
    seen: set[str] = set()
    for index, value in enumerate(values):
        if not isinstance(value, dict):
            raise InventoryError(
                f"test_inventory_vector_case_object_required:{source}:{key}:{index}"
            )
        name = value.get(identity)
        if not isinstance(name, str) or not name:
            raise InventoryError(
                f"test_inventory_vector_case_identity_required:{source}:{key}:{index}:{identity}"
            )
        if name in seen:
            raise InventoryError(f"test_inventory_vector_case_duplicate:{source}:{key}:{name}")
        seen.add(name)
        result.append(f"{prefix}/{name}")
    return result


def protocol_cases(root: Path) -> list[str]:
    expected_sources = {
        "proto/auth-vectors.json",
        "proto/capability-intent-profile-v2-vectors.json",
        "proto/capability-intent-v2-vectors.json",
        "proto/media-recovery-v1.json",
        "proto/vectors-private.json",
        "proto/vectors.json",
        "shared/lifecycle/receiver-presentation-vectors.json",
        "shared/lifecycle/session-admission-vectors.json",
        "shared/lifecycle/udp-auxiliary-private-vectors.json",
        "shared/wire/control-envelope-v1-vectors.json",
    }
    discovered_sources = {
        relative(root, path)
        for base in (root / "proto", root / "shared/lifecycle", root / "shared/wire")
        if base.exists()
        for path in base.glob("*.json")
        if "vector" in path.name or path.name == "media-recovery-v1.json"
    }
    if discovered_sources != expected_sources:
        missing = sorted(expected_sources - discovered_sources)
        unowned = sorted(discovered_sources - expected_sources)
        raise InventoryError(
            "test_inventory_vector_source_set_mismatch:"
            f"missing={','.join(missing) or '-'}:unowned={','.join(unowned) or '-'}"
        )

    result: list[str] = []
    vectors_source = "proto/vectors.json"
    vectors = require_dict(load_json(root, vectors_source), vectors_source)
    result.extend(_named_cases(vectors, source=vectors_source, key="vectors", prefix="proto/frame"))
    result.extend(
        _named_cases(vectors, source=vectors_source, key="inputVectors", prefix="proto/input")
    )

    private_source = "proto/vectors-private.json"
    private_vectors = require_dict(load_json(root, private_source), private_source)
    result.extend(
        _named_cases(
            private_vectors,
            source=private_source,
            key="udpVideoVectors",
            prefix="proto/private-udp",
        )
    )

    auth_source = "proto/auth-vectors.json"
    auth = require_dict(load_json(root, auth_source), auth_source)
    hmac = require_dict(auth.get("hmac"), f"{auth_source}:hmac")
    ecdh = require_dict(auth.get("ecdh"), f"{auth_source}:ecdh")
    for owner, field, case_id in (
        (hmac, "proofMacB64", "proto/auth/hmac/mac-proof"),
        (hmac, "proofPadB64", "proto/auth/hmac/tablet-proof"),
        (ecdh, "macEphPubB64", "proto/auth/ecdh/mac-public-key"),
        (ecdh, "tabletEphPubB64", "proto/auth/ecdh/tablet-public-key"),
        (ecdh, "sharedHex", "proto/auth/ecdh/shared-secret"),
        (ecdh, "encSecretB64", "proto/auth/ecdh/pair-secret-seal"),
    ):
        value = owner.get(field)
        if not isinstance(value, str) or not value:
            raise InventoryError(f"test_inventory_auth_case_required:{auth_source}:{field}")
        result.append(case_id)

    for source, prefix in (
        ("proto/capability-intent-v2-vectors.json", "proto/capability-intent-v2"),
        (
            "proto/capability-intent-profile-v2-vectors.json",
            "proto/capability-intent-profile-v2",
        ),
    ):
        document = require_dict(load_json(root, source), source)
        result.extend(
            _named_cases(
                document,
                source=source,
                key="validVectors",
                prefix=f"{prefix}/valid",
            )
        )
        result.extend(
            _named_cases(
                document,
                source=source,
                key="invalidVectors",
                prefix=f"{prefix}/invalid",
            )
        )

    recovery_source = "proto/media-recovery-v1.json"
    recovery = require_dict(load_json(root, recovery_source), recovery_source)
    result.extend(
        _named_cases(
            recovery,
            source=recovery_source,
            key="controls",
            prefix="proto/media-recovery",
            identity="type",
        )
    )

    control_source = "shared/wire/control-envelope-v1-vectors.json"
    control = require_dict(load_json(root, control_source), control_source)
    result.extend(
        _named_cases(
            control,
            source=control_source,
            key="vectors",
            prefix="shared/control-envelope",
        )
    )

    admission_source = "shared/lifecycle/session-admission-vectors.json"
    admission = require_dict(load_json(root, admission_source), admission_source)
    for key, group in (
        ("cases", "session"),
        ("listenerCases", "listener"),
        ("listenerCoreCases", "listener-core"),
    ):
        result.extend(
            _named_cases(
                admission,
                source=admission_source,
                key=key,
                prefix=f"shared/admission/{group}",
            )
        )

    presentation_source = "shared/lifecycle/receiver-presentation-vectors.json"
    presentation = require_dict(load_json(root, presentation_source), presentation_source)
    result.extend(
        _named_cases(
            presentation,
            source=presentation_source,
            key="traces",
            prefix="shared/receiver-presentation",
        )
    )
    udp_source = "shared/lifecycle/udp-auxiliary-private-vectors.json"
    udp = require_dict(load_json(root, udp_source), udp_source)
    result.extend(
        _named_cases(
            udp,
            source=udp_source,
            key="cases",
            prefix="shared/udp-auxiliary",
        )
    )
    if len(result) != len(set(result)):
        raise InventoryError("test_inventory_protocol_case_id_collision")
    return sorted(result)


def rust_test_sources(root: Path, crate: str) -> set[str]:
    """List inline Rust test owners as sources, without claiming test execution."""
    base = root / crate / "src"
    if not base.exists():
        return set()
    return {
        relative(root, path)
        for path in base.rglob("*.rs")
        if "#[test]" in path.read_text(encoding="utf-8")
    }


def source_inventories(root: Path) -> dict[str, list[str]]:
    inventories = {
        "commercial-tests.txt": (
            files_under(root, "commercial/rust/tests")
            | files_under(root, "commercial/rust/examples")
            | files_under(root, "commercial/tests")
            | files_under(root, "commercial/test-vectors")
            | files_under(root, "services/licensing/tests")
            | files_under(root, "services/licensing/examples")
        ),
        "android-tests.txt": (
            files_under(root, "android/app/src/testFixtures")
            | files_under(root, "android/app/src/androidTest")
            | files_under(root, "android/core-wire/tests")
            | files_under(root, "android/protocol/src/testFixtures")
            | files_under(root, "android/tools/tests")
            | matching(root, "tools", ("check-android-*", "tests/*android*"))
        ),
        "harmony-tests.txt": (
            files_under(root, "harmony/entry/src/test")
            | matching(root, "tools", ("check-harmony-*", "tests/*harmony*"))
        ),
        "linux-tests.txt": (
            rust_test_sources(root, "linux")
            | files_under(root, "linux/examples")
            | matching(root, "linux/native", ("*test.cpp",))
        ),
        "transport-tests.txt": (
            rust_test_sources(root, "transport")
            | files_under(root, "transport/tests")
        ),
        "windows-tests.txt": (
            files_under(root, "windows/tests")
            | matching(root, "tools", ("check-windows-*", "tests/*windows*"))
        ),
        "ipados-tests.txt": (
            files_under(root, "ipados/Tests")
            | matching(root, "tools", ("check-ipados-*", "tests/*ipados*"))
        ),
    }
    inventories["general-tests.txt"] = (
        files_under(root, "tools/tests")
        | files_under(root, "tools/gates")
        | matching(root, "tools", ("check-*", "gate-*"))
        | files_under(root, "qa/contracts")
        | files_under(root, "qa/gates")
        | files_under(root, "qa/storefronts")
        | files_under(root, "release")
        | files_under(root, ".github/workflows")
    )
    result: dict[str, list[str]] = {}
    for name, values in inventories.items():
        if not values:
            raise InventoryError(f"test_inventory_empty_static:{name}")
        result[name] = sorted(values)
    return result
