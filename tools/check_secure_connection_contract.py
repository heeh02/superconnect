#!/usr/bin/env python3
"""Validate the canonical secure-connection contract against its Rust and C owners."""

from __future__ import annotations

import json
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
CONTRACT = ROOT / "architecture/secure-connection-runtime-v1.json"
PLATFORMS = ["macos", "harmonyos", "android", "windows", "ipados"]
SEQUENCE = [
    "transport",
    "hello-record-version",
    "authentication",
    "record-context-preparation",
    "record-activation-completion",
    "capability-commit",
    "ready",
    "streaming",
]
SYMBOLS = {
    "sc_secure_connection_new_v1",
    "sc_secure_connection_apply_session_v1",
    "sc_secure_connection_record_material_prepared_v1",
    "sc_secure_connection_records_activated_v1",
    "sc_secure_connection_seal_frame_v1",
    "sc_secure_connection_push_v1",
    "sc_secure_connection_next_inbound_v1",
    "sc_secure_connection_consume_inbound_v1",
}


def fail(code: str) -> None:
    raise ValueError(code)


def validate(root: Path = ROOT, contract_path: Path = CONTRACT) -> None:
    document = json.loads(contract_path.read_text(encoding="utf-8"))
    if (
        document.get("schemaVersion") != 1
        or document.get("contractId") != "SC-SECURE-CONNECTION-v1"
        or document.get("product") != "standard"
    ):
        fail("secure_connection_contract_identity_invalid")
    owner = document.get("portableOwner")
    if not isinstance(owner, dict) or owner.get("sequence") != SEQUENCE:
        fail("secure_connection_sequence_invalid")
    invariants = owner.get("invariants")
    if not isinstance(invariants, list) or len(invariants) < 6:
        fail("secure_connection_invariants_incomplete")
    if (
        "coalesced inbound frames cross Rust to platform one at a time with a state-completion barrier"
        not in invariants
    ):
        fail("secure_connection_staged_ingress_invariant_missing")
    for relative in [owner.get("rustModule"), owner.get("cAbi"), *owner.get("wireAuthorities", [])]:
        if not isinstance(relative, str) or not (root / relative).is_file():
            fail(f"secure_connection_owner_missing:{relative}")
    adoption = document.get("platformAdoption")
    if not isinstance(adoption, dict) or list(adoption) != PLATFORMS:
        fail("secure_connection_platform_set_invalid")
    for platform, state in adoption.items():
        if state.get("implementationStatus") in {"PARTIAL", "PENDING"} and not state.get("missing"):
            fail(f"secure_connection_missing_work_absent:{platform}")
        for relative in state.get("implementationPaths", []):
            if not (root / relative).is_file():
                fail(f"secure_connection_platform_path_missing:{platform}:{relative}")

    header = (root / owner["cAbi"]).read_text(encoding="utf-8")
    if "SC_SECURE_CONNECTION_MAX_INBOUND_FRAMES_V1 = 1" not in header:
        fail("secure_connection_staged_ingress_bound_missing")
    baseline = set(
        (root / "qa/baselines/product-symbols/core-abi.txt")
        .read_text(encoding="utf-8")
        .splitlines()
    )
    for symbol in SYMBOLS:
        if symbol not in header or symbol not in baseline:
            fail(f"secure_connection_abi_symbol_missing:{symbol}")
    runtime = (root / owner["rustModule"]).parent
    source = "\n".join(path.read_text(encoding="utf-8") for path in sorted(runtime.glob("*.rs")))
    for token in [
        "PrepareRecordContext",
        "RecordsActivated",
        "DisposeRecords",
        "PlaintextDowngrade",
        "decode_control_envelope_v1",
    ]:
        if token not in source:
            fail(f"secure_connection_runtime_token_missing:{token}")


def main() -> int:
    try:
        validate()
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError) as error:
        print(error)
        return 1
    print("ok: secure connection contract binds canonical Rust owner ABI and five explicit adoptions")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
