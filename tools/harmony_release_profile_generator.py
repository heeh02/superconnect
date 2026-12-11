#!/usr/bin/env python3
"""Create one verified ephemeral Harmony release overlay inside an owned temp root."""

from __future__ import annotations

import copy
import json
import os
import stat
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Any, NoReturn, Protocol, Sequence

from harmony_release_build.postverify import profile_semantic
from harmony_release_build.workspace import wipe_secret_file
from harmony_release_signing_profile import (
    ProfileVerifier,
    SigningProfileError,
    _load,
    validate_release_document,
)


STORE_PLACEHOLDER = "__SC_EPHEMERAL_STORE_PASSWORD__"
KEY_PLACEHOLDER = "__SC_EPHEMERAL_KEY_PASSWORD__"


class ReleaseOverlayError(Exception):
    pass


@dataclass(frozen=True)
class ReleaseOverlayRequest:
    certificate: Path
    profile: Path
    store: Path
    alias: str
    expected_leaf_sha256: str


def reject(detail: str) -> NoReturn:
    raise ReleaseOverlayError(detail)


def _trimmed(value: Any, label: str) -> str:
    if (
        not isinstance(value, str) or not value or value != value.strip()
        or "\n" in value or "\r" in value
    ):
        reject("%s must be one trimmed non-empty line" % label)
    return value


class MutablePkcs12Verifier(Protocol):
    def verify_bytes(
        self, store: Path, alias: str, store_password: bytearray, key_password: bytearray
    ) -> str:
        ...


def _ephemeral_output(root: Path) -> Path:
    if not root.is_absolute():
        reject("ephemeral root must be absolute")
    try:
        status = root.lstat()
    except OSError:
        reject("ephemeral root is unavailable")
    if (
        root.is_symlink() or not stat.S_ISDIR(status.st_mode)
        or stat.S_IMODE(status.st_mode) & 0o077 or status.st_uid != os.geteuid()
    ):
        reject("ephemeral root must be an owned private directory")
    output = root / "build-profile.release.json5"
    if os.path.lexists(output):
        reject("ephemeral overlay path must be new")
    return output


def canonical_overlay_bytes(document: dict[str, Any]) -> bytes:
    return (
        json.dumps(document, ensure_ascii=False, indent=2, sort_keys=True) + "\n"
    ).encode("utf-8")


def _release_document(
    base: dict[str, Any], request: ReleaseOverlayRequest,
) -> dict[str, Any]:
    release = copy.deepcopy(base)
    app = release.get("app")
    if not isinstance(app, dict) or app.get("signingConfigs") != []:
        reject("checked-in Harmony base must keep signingConfigs empty")
    products = app.get("products")
    if not isinstance(products, list) or len(products) != 1:
        reject("checked-in Harmony base must contain one product")
    product = products[0]
    if not isinstance(product, dict) or product.get("name") != "default":
        reject("checked-in Harmony base must contain only the default product")
    app["signingConfigs"] = [{
        "name": "release", "type": "HarmonyOS",
        "material": {
            "certpath": str(request.certificate), "storePassword": STORE_PLACEHOLDER,
            "keyAlias": request.alias, "keyPassword": KEY_PLACEHOLDER,
            "profile": str(request.profile), "signAlg": "SHA256withECDSA",
            "storeFile": str(request.store),
        },
    }]
    product["signingConfig"] = "release"
    return release


class _CapturingProfileVerifier:
    def __init__(self, delegate: ProfileVerifier) -> None:
        self.delegate = delegate
        self.evidence: dict[str, Any] | None = None

    def verify(self, profile: Path) -> dict[str, Any]:
        self.evidence = self.delegate.verify(profile)
        return self.evidence


class _SecretPkcsAdapter:
    def __init__(
        self, delegate: MutablePkcs12Verifier,
        store_password: bytearray, key_password: bytearray,
    ) -> None:
        self.delegate, self.store_password, self.key_password = (
            delegate, store_password, key_password,
        )

    def verify(self, store: Path, alias: str, _store: str, _key: str) -> str:
        return self.delegate.verify_bytes(
            store, alias, self.store_password, self.key_password
        )


def _escaped_ascii(value: bytearray) -> bytearray:
    if (
        not value or value[0] in b" \t" or value[-1] in b" \t"
        or any(byte < 0x21 or byte > 0x7E for byte in value)
    ):
        reject("password must be trimmed printable ASCII")
    result = bytearray()
    for byte in value:
        if byte in (0x22, 0x5C):
            result.append(0x5C)
        result.append(byte)
    return result


def _replace_secret(payload: bytearray, placeholder: str, secret: bytearray) -> bytearray:
    token = ('"' + placeholder + '"').encode()
    index = payload.find(token)
    if index < 0 or payload.find(token, index + 1) >= 0:
        reject("overlay password placeholder binding")
    escaped = _escaped_ascii(secret)
    replacement = bytearray(b'"')
    replacement.extend(escaped)
    replacement.extend(b'"')
    result = bytearray()
    result.extend(memoryview(payload)[:index])
    result.extend(replacement)
    result.extend(memoryview(payload)[index + len(token):])
    for buffer in (payload, escaped, replacement):
        for offset in range(len(buffer)):
            buffer[offset] = 0
    return result


def generate_ephemeral_overlay(
    base_profile: Path,
    ephemeral_root: Path,
    request: ReleaseOverlayRequest,
    *,
    store_password: bytearray,
    key_password: bytearray,
    profile_verifier: ProfileVerifier | None = None,
    pkcs12_verifier: MutablePkcs12Verifier | None = None,
    now: int,
) -> dict[str, Any]:
    output = _ephemeral_output(ephemeral_root)
    alias = _trimmed(request.alias, "key alias")
    if "debug" in alias.lower():
        reject("debug signing alias is forbidden")
    base = _load(base_profile, False)
    release = _release_document(base, request)
    if profile_verifier is None or pkcs12_verifier is None:
        reject("official verifier dependencies must be provided by the release orchestrator")
    selected_profile = _CapturingProfileVerifier(profile_verifier)
    try:
        verified = validate_release_document(
            base, release, expected_leaf_sha256=request.expected_leaf_sha256,
            profile_verifier=selected_profile,
            pkcs12_verifier=_SecretPkcsAdapter(
                pkcs12_verifier, store_password, key_password
            ),
            now=now,
        )
    except SigningProfileError as error:
        reject("release material preflight failed: " + str(error))
    if selected_profile.evidence is None:
        reject("release profile verifier emitted no evidence")
    semantic = profile_semantic(
        selected_profile.evidence, request.certificate, request.expected_leaf_sha256, now
    )
    payload = bytearray(canonical_overlay_bytes(release))
    descriptor = -1
    success = False
    try:
        payload = _replace_secret(payload, STORE_PLACEHOLDER, store_password)
        payload = _replace_secret(payload, KEY_PLACEHOLDER, key_password)
        descriptor = os.open(
            output,
            os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0),
            0o600,
        )
        view = memoryview(payload)
        while view:
            written = os.write(descriptor, view)
            if written < 1:
                reject("ephemeral overlay write made no progress")
            view = view[written:]
        os.fsync(descriptor)
        os.close(descriptor)
        descriptor = -1
        success = True
    except OSError:
        reject("ephemeral overlay write failed")
    finally:
        if descriptor >= 0:
            os.close(descriptor)
        for index in range(len(payload)):
            payload[index] = 0
        if not success and os.path.lexists(output):
            wipe_secret_file(output)
    return {
        "path": output,
        "certificateSha256": verified["certificateSha256"],
        "profileSemantic": semantic,
    }


def main(argv: Sequence[str]) -> int:
    del argv
    print(
        "harmony_release_overlay_invalid: ephemeral API is restricted to build-harmony-release",
        file=sys.stderr,
    )
    return 64


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
