#!/usr/bin/python3
"""Host-only inspector for the private Direct v4 request snapshots."""

from __future__ import annotations

import base64
import hashlib
import json
import os
import sys
from pathlib import Path


REQUEST = {
    "name": "superconnect.direct-native-inspection-request",
    "version": 4,
}
RESPONSE = {
    "name": "superconnect.direct-native-inspection-verification",
    "version": 4,
}


def canonical(value: object) -> bytes:
    return (
        json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
        + "\n"
    ).encode()


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def fail() -> int:
    return 2


def main() -> int:
    if len(sys.argv) != 4 or sys.argv[1:3] != ["verify-direct-v1", "--request"]:
        return fail()
    request_path = Path(sys.argv[3])
    executed = Path(sys.argv[0])
    if (
        not request_path.is_absolute()
        or Path.cwd() != request_path.parent
        or executed.name != "native-inspector"
        or executed.parent.parent != request_path.parent
    ):
        return fail()
    try:
        raw = request_path.read_bytes()
        request = json.loads(raw.decode("utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError):
        return fail()
    if request.get("contract") != REQUEST or raw != canonical(request):
        return fail()
    release_root = Path(request["releaseRoot"]["path"])
    if (
        not release_root.is_absolute()
        or release_root.parent != request_path.parent
        or release_root.name != "release"
    ):
        return fail()
    platform = request["platform"]["name"]
    if set(request) != {"contract", "releaseRoot", "platform", "artifact", "inspectionReceipt"}:
        return fail()
    inputs = {
        "artifact": request["artifact"],
        "receipt": request["inspectionReceipt"],
    }
    try:
        for item in inputs.values():
            path = Path(item["path"])
            if not path.is_absolute() or not path.is_relative_to(release_root):
                return fail()
            if sha256(path) != item["sha256"] or path.stat().st_size != item["sizeBytes"]:
                return fail()
        receipt = json.loads(Path(inputs["receipt"]["path"]).read_text(encoding="utf-8"))
        artifact = json.loads(Path(inputs["artifact"]["path"]).read_text(encoding="utf-8"))
    except (KeyError, OSError, UnicodeError, ValueError, json.JSONDecodeError):
        return fail()
    marker = {"platform": platform, "build": request["platform"]["nativeBuild"]}
    if artifact != marker:
        return fail()
    signature = request["artifact"]["signing"]["updateSignature"]
    if signature is not None:
        try:
            key = base64.b64decode(signature["publicKeyBase64"], validate=True)
        except (KeyError, ValueError):
            return fail()
        if len(key) != 32 or hashlib.sha256(key).hexdigest() != signature["publicKeySha256"]:
            return fail()
    root_identity = request["releaseRoot"]["identity"]
    root_identity_sha = hashlib.sha256(canonical(root_identity)).hexdigest()
    if (
        root_identity_sha != request["releaseRoot"]["identitySha256"]
        or "sourcePath" in root_identity
        or root_identity["platform"] != {
            key: request["platform"][key]
            for key in ("name", "architectures", "installedIdentity")
        }
        or root_identity["source"].get("dirty") is not False
        or root_identity["source"].get("checkout") != "clean"
        or root_identity["artifactRelativePath"] != receipt["artifact"]["file"]
        or root_identity["receiptContract"] != receipt["contract"]
        or root_identity["contract"] != {
            "name": "superconnect.direct-release-root-identity", "version": 3,
        }
        or "runtime" in receipt or "runtime" in root_identity
        or root_identity["source"] != receipt["source"]
        or request["platform"] != receipt["platform"]
        or request["artifact"]["sha256"] != receipt["artifact"]["sha256"]
        or request["artifact"]["sizeBytes"] != receipt["artifact"]["sizeBytes"]
        or request["artifact"]["packageBinding"] != receipt["packageBinding"]
        or request["artifact"]["signing"] != receipt["signing"]
    ):
        return fail()
    response = {
        "contract": RESPONSE,
        "requestSha256": hashlib.sha256(raw).hexdigest(),
        "releaseRootIdentitySha256": root_identity_sha,
        "platform": platform,
        "artifactSha256": inputs["artifact"]["sha256"],
        "receiptSha256": inputs["receipt"]["sha256"],
        "inspectorImplementationSha256": sha256(Path(sys.argv[0])),
    }
    os.write(sys.stdout.fileno(), canonical(response))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
