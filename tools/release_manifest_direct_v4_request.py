"""Build the exact private native-inspector request and response for Direct v4."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
from typing import Any, Mapping


REQUEST_CONTRACT = {
    "name": "superconnect.direct-native-inspection-request",
    "version": 4,
}
VERIFICATION_CONTRACT = {
    "name": "superconnect.direct-native-inspection-verification",
    "version": 4,
}
ROOT_IDENTITY_CONTRACT = {
    "name": "superconnect.direct-release-root-identity",
    "version": 3,
}


def canonical_bytes(value: Any) -> bytes:
    return (
        json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
        + "\n"
    ).encode()


def release_root_identity(
    release_root: Path,
    receipt: Mapping[str, Any],
    manifest: Mapping[str, Any],
) -> dict[str, Any]:
    root_stat = release_root.stat(follow_symlinks=False)
    return {
        "contract": ROOT_IDENTITY_CONTRACT,
        "sourceDevice": root_stat.st_dev,
        "sourceInode": root_stat.st_ino,
        "source": manifest["source"],
        "platform": {
            key: manifest["platform"][key]
            for key in ("name", "architectures", "installedIdentity")
        },
        "artifactRelativePath": manifest["artifact"]["file"],
        "receiptRelativePath": manifest["artifact"]["signing"][
            "inspectionReceipt"
        ],
        "receiptContract": receipt["contract"],
    }


def inspection_request(
    private_release: Path,
    artifact_copy: Path,
    receipt_copy: Path,
    artifact_identity: tuple[str, int],
    receipt_identity: tuple[str, int],
    root_identity: Mapping[str, Any],
    manifest: Mapping[str, Any],
) -> dict[str, Any]:
    return {
        "contract": REQUEST_CONTRACT,
        "releaseRoot": {
            "path": str(private_release),
            "identity": root_identity,
            "identitySha256": hashlib.sha256(
                canonical_bytes(root_identity)
            ).hexdigest(),
        },
        "platform": manifest["platform"],
        "artifact": {
            "path": str(artifact_copy),
            "sha256": artifact_identity[0],
            "sizeBytes": artifact_identity[1],
            "packageBinding": manifest["artifact"]["packageBinding"],
            "signing": {
                key: manifest["artifact"]["signing"][key]
                for key in ("scheme", "signerSha256", "updateSignature")
            },
        },
        "inspectionReceipt": {
            "path": str(receipt_copy),
            "sha256": receipt_identity[0],
            "sizeBytes": receipt_identity[1],
        },
    }


def expected_response(
    request: Mapping[str, Any],
    request_sha256: str,
    implementation_sha256: str,
) -> dict[str, Any]:
    return {
        "contract": VERIFICATION_CONTRACT,
        "requestSha256": request_sha256,
        "releaseRootIdentitySha256": request["releaseRoot"]["identitySha256"],
        "platform": request["platform"]["name"],
        "artifactSha256": request["artifact"]["sha256"],
        "receiptSha256": request["inspectionReceipt"]["sha256"],
        "inspectorImplementationSha256": implementation_sha256,
    }
