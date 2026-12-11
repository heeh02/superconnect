"""Execute and verify Superconnect gate receipts.

Pinned toolchain and release-entrypoint authority is declared in
``release/TOOLCHAINS.lock.json``. Receipts are self-reported structure/content bindings, not
external execution attestations.
"""

from __future__ import annotations

import argparse
import subprocess
import sys
from pathlib import Path
from typing import Sequence

from gate_contract import CANONICAL_MANIFEST, SHA1_RE, GateContractError, load_manifest, sha256_bytes
from gate_execution import diagnostic_gate_ids, gate_ids_for_target
from gate_local_environment import hydrate_local_environment
from gate_orchestrator import _formal_preflight, run_gates
from gate_receipt import verify_receipt
from gate_source import git_output, validate_external_root, verify_formal_tree

def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="mode", required=True)

    formal = commands.add_parser("formal")
    formal.add_argument("--source-sha", required=True)
    formal.add_argument("--acceptance-target", required=True)
    formal.add_argument("--evidence-root", required=True, type=Path)
    formal.add_argument("--output", required=True, type=Path)

    diagnostic = commands.add_parser("diagnostic")
    diagnostic.add_argument("--source-sha")
    diagnostic.add_argument("--manifest", type=Path, default=CANONICAL_MANIFEST)
    diagnostic.add_argument("--acceptance-target")
    diagnostic.add_argument("--evidence-root", type=Path)
    diagnostic.add_argument("--output", required=True, type=Path)
    diagnostic.add_argument("--gate", action="append", default=[])
    diagnostic.add_argument("--stage", action="append", default=[])
    diagnostic.add_argument("--allow-dirty", action="store_true")

    listing = commands.add_parser("list")
    listing.add_argument("--manifest", type=Path, default=CANONICAL_MANIFEST)

    verify = commands.add_parser("verify")
    verify.add_argument("--receipt", required=True, type=Path)
    verify.add_argument("--evidence-root", type=Path)
    verify.add_argument("--expected-target", required=True)
    return parser


def main(
    argv: Sequence[str] | None = None,
    *,
    root: Path | None = None,
    runner_path: Path | None = None,
) -> int:
    args = build_parser().parse_args(argv)
    repo_root = (root or Path(__file__).resolve().parents[2]).resolve()
    runner_raw = (runner_path or Path(__file__).with_name("runner.py")).read_bytes()
    try:
        if args.mode == "verify":
            evidence_root = None
            if args.evidence_root is not None:
                evidence_root = validate_external_root(repo_root, args.evidence_root, "evidence-root")
            report = verify_receipt(
                repo_root,
                args.receipt,
                expected_target=args.expected_target,
                evidence_root=evidence_root,
            )
            print(
                "gate-receipt-structure-valid "
                f"executionTrust={report['executionTrust']} "
                f"runId={report['runId']} sha256={sha256_bytes(args.receipt.read_bytes())}"
            )
            return 0

        manifest_path = args.manifest if args.mode in {"diagnostic", "list"} else CANONICAL_MANIFEST
        if not manifest_path.is_absolute():
            manifest_path = repo_root / manifest_path
        manifest, manifest_digest, manifest_raw = load_manifest(manifest_path)
        if args.mode == "list":
            for gate in manifest["gates"]:
                print(
                    f"{gate['id']}\t{gate['stage']}\t{gate['kind']}\t"
                    f"{'required' if gate['required'] else 'optional'}"
                )
            return 0

        actual_sha = git_output(repo_root, "rev-parse", "HEAD")
        source_sha = args.source_sha or actual_sha
        if not SHA1_RE.fullmatch(source_sha):
            raise GateContractError("gate-source-sha-invalid")
        if source_sha != actual_sha:
            raise GateContractError(f"gate-source-sha-mismatch:{actual_sha}")
        dirty = bool(git_output(repo_root, "status", "--porcelain=v1", "--untracked-files=all"))
        hydrate_local_environment(repo_root)

        if args.mode == "formal":
            dirty, evidence_root, output_dir = _formal_preflight(
                repo_root,
                source_sha,
                manifest_path,
                manifest_raw,
                args.evidence_root,
                args.output,
                runner_raw,
            )
            selected = gate_ids_for_target(manifest, args.acceptance_target)
            acceptance_target = args.acceptance_target
            allow_dirty = False
            integrity_check = lambda: verify_formal_tree(repo_root, source_sha)
        else:
            evidence_root = None
            if args.evidence_root is not None:
                evidence_root = validate_external_root(
                    repo_root, args.evidence_root, "evidence-root"
                )
            output_dir = args.output.absolute()
            selected = diagnostic_gate_ids(
                manifest, args.gate, args.stage, args.acceptance_target
            )
            acceptance_target = args.acceptance_target or "diagnostic-selection"
            allow_dirty = args.allow_dirty
            integrity_check = None

        report, _receipt = run_gates(
            root=repo_root,
            manifest=manifest,
            manifest_digest=manifest_digest,
            manifest_raw=manifest_raw,
            source_sha=source_sha,
            output_dir=output_dir,
            evidence_root=evidence_root,
            selected_ids=selected,
            mode=args.mode,
            acceptance_target=acceptance_target,
            dirty=dirty,
            allow_dirty=allow_dirty,
            runner_raw=runner_raw,
            integrity_check=integrity_check,
        )
        if args.mode == "formal":
            return 0 if report["acceptanceStatus"] == "PASS" else 1
        selected_failed = any(
            gate["selected"] and gate["status"] == "FAIL" for gate in report["gates"]
        )
        return 0 if report["runStatus"] == "COMPLETE" and not selected_failed else 1
    except (OSError, subprocess.CalledProcessError, GateContractError) as error:
        print(f"gate-runner-error:{error}", file=sys.stderr)
        return 64
