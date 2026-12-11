"""Validate a signed Windows-host artifact reinspection attestation."""

from __future__ import annotations

import hashlib
import json
import re
import subprocess
import tempfile
from pathlib import Path
from typing import Any

from gate_contract import GateContractError, require_exact_keys, require_sha256, require_string


CONTRACT = {"name": "superconnect.windows-host-reinspection", "version": 1}
TRUST_CONTRACT = {"name": "superconnect.windows-host-trust", "version": 1}
NAMESPACE = "superconnect-windows-host-reinspection-v1"
PUBLIC_KEY = re.compile(r"^ssh-ed25519 [A-Za-z0-9+/]+={0,2}$")
WINDOWS_ROLES = ["receiver"]
WINDOWS_CAPABILITIES = [
    "authenticated-records", "connection-recovery", "input-return",
    "projection-extend", "projection-mirror", "projection-primary", "tcp-receiver",
]
WINDOWS_MARKERS = ["sc_windows_standard_composition_v1"]
WINDOWS_TOOL_IDS = {"python.exe", "ssh-keygen.exe", "signtool.exe", "makeappx.exe", "dumpbin.exe"}


class WindowsHostUnavailable(Exception):
    pass


def canonical(value: Any) -> bytes:
    return (json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")) + "\n").encode()


def _load(path: Path, owner: str) -> tuple[dict[str, Any], bytes]:
    if path.is_symlink() or not path.is_file():
        raise GateContractError(owner + ":file")
    raw = path.read_bytes()
    try:
        value = json.loads(raw)
    except (UnicodeError, json.JSONDecodeError) as error:
        raise GateContractError(owner + ":json") from error
    if not isinstance(value, dict) or raw != canonical(value):
        raise GateContractError(owner + ":canonical")
    return value, raw


def _trusted_host(trust_path: Path, host_id: str, key_digest: str) -> str:
    trust, _ = _load(trust_path, "windows-host.trust")
    require_exact_keys(trust, {"contract", "hosts"}, "windows-host.trust")
    if trust["contract"] != TRUST_CONTRACT or not isinstance(trust["hosts"], list):
        raise GateContractError("windows-host.trust:contract")
    matches = []
    for raw in trust["hosts"]:
        host = require_exact_keys(
            raw, {"id", "algorithm", "publicKey", "publicKeySha256", "status"},
            "windows-host.trust.host",
        )
        key = require_string(host["publicKey"], "windows-host.trust.publicKey")
        if (
            host["algorithm"] != "ssh-ed25519" or not PUBLIC_KEY.fullmatch(key)
            or host["publicKeySha256"] != hashlib.sha256(key.encode()).hexdigest()
        ):
            raise GateContractError("windows-host.trust:key")
        if host["id"] == host_id:
            matches.append(host)
    if not matches:
        raise WindowsHostUnavailable("windows-host-not-enrolled")
    if len(matches) != 1 or matches[0]["status"] != "active" \
            or matches[0]["publicKeySha256"] != key_digest:
        raise GateContractError("windows-host.trust:host")
    return str(matches[0]["publicKey"])


def _verify(host_id: str, key: str, attestation: bytes, signature: Path) -> None:
    tool = Path("/usr/bin/ssh-keygen")
    if not tool.is_file():
        raise WindowsHostUnavailable("windows-host-verifier-unavailable")
    with tempfile.TemporaryDirectory(prefix="sc-windows-host-") as directory:
        allowed = Path(directory) / "allowed_signers"
        allowed.write_text(f"{host_id} {key}\n", encoding="utf-8")
        completed = subprocess.run(
            [str(tool), "-Y", "verify", "-f", str(allowed), "-I", host_id,
             "-n", NAMESPACE, "-s", str(signature)],
            input=attestation, capture_output=True, check=False,
        )
    if completed.returncode:
        raise GateContractError("windows-host.signature")


def validate(
    attestation_path: Path, signature_path: Path, trust_path: Path, *,
    source_sha: str, release_manifest_sha256: str, artifact_sha256: str,
    signer_sha256: str, inspection_receipt_sha256: str, inspector_digest: str,
    expected_sources: list[dict[str, Any]] | None = None,
) -> dict[str, str]:
    value, raw = _load(attestation_path, "windows-host.attestation")
    require_exact_keys(
        value,
        {"contract", "hostId", "publicKeySha256", "sourceSha", "releaseManifestSha256",
         "artifactSha256", "signerSha256", "inspectionReceiptSha256", "inspectorDigest",
         "status", "inspector"},
        "windows-host.attestation",
    )
    expected = {
        "contract": CONTRACT, "sourceSha": source_sha,
        "releaseManifestSha256": release_manifest_sha256,
        "artifactSha256": artifact_sha256, "signerSha256": signer_sha256,
        "inspectionReceiptSha256": inspection_receipt_sha256,
        "inspectorDigest": inspector_digest, "status": "PASS",
    }
    if any(value.get(key) != expected[key] for key in expected):
        raise GateContractError("windows-host.attestation:binding")
    inspector = require_exact_keys(
        value["inspector"], {"contract", "inspectorId", "platform", "sources", "tools"},
        "windows-host.attestation.inspector",
    )
    if (
        inspector["contract"] != {"name": "superconnect.inspector-source-bundle", "version": 1}
        or inspector["inspectorId"] != "official-windows-release-reinspection-v1"
        or inspector["platform"] != "windows"
        or not isinstance(inspector["sources"], list) or not isinstance(inspector["tools"], list)
        or not isinstance(inspector["tools"], list)
        or {item.get("id") for item in inspector["tools"] if isinstance(item, dict)} != WINDOWS_TOOL_IDS
        or len(inspector["tools"]) != len(WINDOWS_TOOL_IDS)
        or any(
            not isinstance(item, dict) or set(item) != {"id", "path", "sha256", "size"}
            or not isinstance(item["path"], str) or not item["path"]
            or not isinstance(item["size"], int) or isinstance(item["size"], bool) or item["size"] < 1
            or not isinstance(item["sha256"], str) or not re.fullmatch(r"[0-9a-f]{64}", item["sha256"])
            for item in inspector["tools"]
        )
        or hashlib.sha256(json.dumps(inspector, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
        != inspector_digest
        or (expected_sources is not None and inspector["sources"] != expected_sources)
    ):
        raise GateContractError("windows-host.attestation:inspector")
    host_id = require_string(value["hostId"], "windows-host.attestation.hostId")
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]*", host_id):
        raise GateContractError("windows-host.attestation:hostId")
    key_digest = require_sha256(
        value["publicKeySha256"], "windows-host.attestation.publicKeySha256"
    )
    key = _trusted_host(trust_path, host_id, key_digest)
    if signature_path.is_symlink() or not signature_path.is_file():
        raise GateContractError("windows-host.signature:file")
    _verify(host_id, key, raw, signature_path)
    return {"hostId": host_id, "attestationSha256": hashlib.sha256(raw).hexdigest()}


def require_native_manifest_binding(native: dict[str, Any], artifact: dict[str, Any]) -> None:
    package, core = native.get("artifact"), native.get("core")
    manifest_core = artifact.get("coreAbis")
    if (
        not isinstance(package, dict) or not isinstance(core, dict)
        or artifact.get("bundleId") != package.get("packageName")
        or artifact.get("version") != package.get("version")
        or artifact.get("build") != package.get("build")
        or artifact.get("roles") != WINDOWS_ROLES
        or artifact.get("capabilities") != WINDOWS_CAPABILITIES
        or artifact.get("productMarkers") != WINDOWS_MARKERS
        or not isinstance(manifest_core, list) or len(manifest_core) != 1
        or manifest_core[0] != {
            "target": core.get("target"), "variant": core.get("variant"),
            "identity": core.get("abiIdentity"),
        }
    ):
        raise GateContractError("windows-host.native-manifest-binding")
