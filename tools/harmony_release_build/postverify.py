"""Bind a signed App Pack back to the snapshotted AppGallery release profile."""

from __future__ import annotations

import hashlib
import json
import tempfile
from pathlib import Path
from typing import Any

from harmony_release_archive import OfficialLlvmNmSymbolInspector
from harmony_release_artifact import OfficialHapSignVerifier, inspect_harmony_release_artifact
from harmony_release_build.contracts import ToolPaths, hash_file, reject
from harmony_release_signing_profile import OfficialProfileVerifier, _validate_verified_profile


def profile_semantic(
    evidence: dict[str, Any], certificate: Path, expected_leaf: str, now: int
) -> dict[str, Any]:
    leaf = _validate_verified_profile(evidence, certificate, expected_leaf, now)
    content = evidence["content"]
    validity, bundle = content["validity"], content["bundle-info"]
    semantic = {
        "type": content["type"],
        "distribution": content["app-distribution-type"],
        "issuer": content["issuer"],
        "bundleId": bundle["bundle-name"],
        "notBefore": validity["not-before"],
        "notAfter": validity["not-after"],
        "leafSha256": leaf,
    }
    raw = json.dumps(semantic, sort_keys=True, separators=(",", ":")).encode()
    return {"fields": semantic, "sha256": hashlib.sha256(raw).hexdigest()}


class _CapturingVerifier:
    def __init__(self, official: OfficialHapSignVerifier) -> None:
        self.official = official
        self.profile_raw: bytes | None = None

    def verify(self, hap: Path) -> str:
        signer, self.profile_raw = self.official.verify_with_profile(hap)
        return signer


def verify_release_artifact(
    artifact: Path,
    tools: ToolPaths,
    *,
    expected_leaf: str,
    expected_profile_sha256: str,
    expected_profile_semantic_sha256: str,
    certificate: Path,
    now: int,
) -> dict[str, Any]:
    capture = _CapturingVerifier(
        OfficialHapSignVerifier(tools.java, tools.hap_sign_tool, expected_leaf)
    )
    identity = inspect_harmony_release_artifact(
        artifact, capture, OfficialLlvmNmSymbolInspector(tools.llvm_nm)
    )
    raw = capture.profile_raw
    if raw is None or hashlib.sha256(raw).hexdigest() != expected_profile_sha256:
        reject("embedded-profile-hash")
    with tempfile.TemporaryDirectory(prefix="sc-harmony-post-profile-") as directory:
        root = Path(directory)
        root.chmod(0o700)
        profile = root / "embedded-profile.p7b"
        profile.write_bytes(raw)
        profile.chmod(0o600)
        evidence = OfficialProfileVerifier(tools.java, tools.provision_sign_tool).verify(profile)
        semantic = profile_semantic(evidence, certificate, expected_leaf, now)
    if semantic["sha256"] != expected_profile_semantic_sha256:
        reject("embedded-profile-semantic")
    if identity.get("sha256") != hash_file(artifact) or identity.get("signerSha256") != expected_leaf:
        reject("artifact-post-binding")
    identity["embeddedProfileSha256"] = expected_profile_sha256
    identity["embeddedProfileSemanticSha256"] = semantic["sha256"]
    return identity
