"""Validate the Windows half of one cross-host signed release pair."""

from __future__ import annotations

from pathlib import Path
from typing import Any
import sys

import runner
TOOLS = Path(__file__).resolve().parents[1]
if str(TOOLS) not in sys.path:
    sys.path.insert(0, str(TOOLS))
from signed_reinspection import inspector_sources
from windows_host_attestation import (
    WindowsHostUnavailable, require_native_manifest_binding, validate as validate_windows_host,
)


def validate(
    files: dict[str, Path], release_path: Path, artifact_path: Path,
    artifact: dict[str, Any], source_sha: str, inspector_digest: str, trust_path: Path,
) -> None:
    from windows_release_receipt import verify as verify_receipt

    native_relative = runner.safe_relative(
        artifact["signing"]["inspectionReceipt"], "signed.windows.native-receipt"
    )
    native_receipt = release_path.parent / native_relative
    native_value = runner.load_json_bytes(
        native_receipt.read_bytes(), "signed.windows.native-receipt"
    )
    native_name = native_value.get("artifact", {}).get("file") \
        if isinstance(native_value, dict) else None
    verify_receipt(
        native_receipt, artifact_path, source_sha=source_sha,
        certificate_sha256=artifact["signing"]["certificateSha256"],
        require_timestamp=True, artifact_name=native_name,
    )
    require_native_manifest_binding(native_value, artifact)
    native_digest = runner.sha256_bytes(native_receipt.read_bytes())
    if native_digest != artifact["signing"]["inspectionReceiptSha256"]:
        raise runner.GateContractError("gate-evidence-validator:windows-native-receipt-hash")
    validate_windows_host(
        files["windows-host-attestation"], files["windows-host-signature"], trust_path,
        source_sha=source_sha, release_manifest_sha256=runner.sha256_bytes(release_path.read_bytes()),
        artifact_sha256=artifact["sha256"], signer_sha256=artifact["signing"]["certificateSha256"],
        inspection_receipt_sha256=native_digest, inspector_digest=inspector_digest,
        expected_sources=inspector_sources("windows"),
    )


__all__ = ["WindowsHostUnavailable", "validate"]
