#!/usr/bin/env python3
"""Execute and verify Superconnect gate receipts.

Pinned toolchain and release-entrypoint authority is declared in
``release/TOOLCHAINS.lock.json``. Receipts are self-reported structure/content bindings, not
external execution attestations.

This file is the stable CLI/API facade. Implementation modules are split by responsibility so each
security-sensitive boundary remains independently reviewable.
"""

from __future__ import annotations

import sys
from pathlib import Path
from typing import Sequence

# Formal source verification runs after this facade is loaded. Prevent helper imports from mutating
# the candidate tree before the first cleanliness check, even when the shell wrapper is bypassed.
sys.dont_write_bytecode = True


GATE_DIR = Path(__file__).resolve().parent
if str(GATE_DIR) not in sys.path:
    sys.path.insert(0, str(GATE_DIR))

from gate_cli import build_parser, main as _cli_main  # noqa: E402
from gate_contract import (  # noqa: E402
    CANONICAL_MANIFEST,
    EVIDENCE_CONTRACT,
    EXECUTION_ISOLATION,
    EXECUTION_TRUST,
    ID_RE,
    RESULT_CONTRACT,
    RFC3339_RE,
    RUN_ID_RE,
    SELF_REPORTED_BLOCKING_VALIDATORS,
    SHA1_RE,
    SHA256_RE,
    VALID_ACCEPTANCE_STATUSES,
    VALID_EVIDENCE_CLASSES,
    VALID_GATE_STATUSES,
    VALID_MODES,
    VALID_RUN_STATUSES,
    GateContractError,
    canonical_json,
    load_json_bytes,
    load_manifest,
    load_manifest_bytes,
    require_bool,
    require_exact_keys,
    require_rfc3339,
    require_sha256,
    require_string,
    require_string_list,
    safe_relative,
    sha256_bytes,
    utc_now,
)
from gate_execution import (  # noqa: E402
    _load_evidence_descriptor,
    acceptance_status,
    command_result,
    diagnostic_gate_ids,
    evidence_result,
    execute_argv,
    gate_ids_for_target,
    validator_digest,
)
from gate_orchestrator import run_gates  # noqa: E402
from gate_receipt import verify_receipt  # noqa: E402
from gate_source import (  # noqa: E402
    ensure_no_symlink,
    git_blob,
    git_output,
    is_within,
    requirement_reason,
    resolve_external_file,
    validate_external_root,
    verify_formal_tree,
)


def main(argv: Sequence[str] | None = None, *, root: Path | None = None) -> int:
    """Run the compatible gate CLI using this facade as the receipt-bound runner."""

    return _cli_main(argv, root=root, runner_path=Path(__file__))


if __name__ == "__main__":
    raise SystemExit(main())
