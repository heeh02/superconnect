#!/usr/bin/env python3
"""Validate a private Harmony release build-profile overlay without exposing secrets."""

from __future__ import annotations

import copy
import json
import os
import re
import stat
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Any, NoReturn, Protocol, Sequence

from harmony_release_artifact import HarmonyReleaseArtifactError, OfficialHapSignVerifier
from harmony_pkcs12_verifier import Pkcs12VerifierError, StdinPkcs12Verifier

from harmony_product_profile import (
    MAX_PROFILE_BYTES,
    ProductProfileError,
    _strip_comments,
    _strip_trailing_commas,
    _unique_object,
)


class SigningProfileError(Exception):
    pass


SIGNER_SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
EXPECTED_BUNDLE = "com.superconnect.pad"


class ProfileVerifier(Protocol):
    def verify(self, profile: Path) -> dict[str, Any]:
        ...


class Pkcs12Verifier(Protocol):
    def verify(
        self,
        store: Path,
        alias: str,
        store_password: str,
        key_password: str,
    ) -> str:
        ...


def reject(detail: str) -> NoReturn:
    raise SigningProfileError(detail)


def _regular_tool(path: Path, executable: bool, label: str) -> None:
    try:
        status = path.lstat()
    except OSError:
        reject("official %s is unavailable" % label)
    if path.is_symlink() or not stat.S_ISREG(status.st_mode):
        reject("official %s must be a regular non-symlink file" % label)
    if executable and not os.access(path, os.X_OK):
        reject("official %s must be executable" % label)


def _java_environment(home: Path, extra: dict[str, str] | None = None) -> dict[str, str]:
    environment = {
        "HOME": str(home),
        "TMPDIR": str(home),
        "LANG": "C",
        "LC_ALL": "C",
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
    }
    if extra:
        environment.update(extra)
    return environment


def _read_verifier_result(path: Path) -> dict[str, Any]:
    try:
        status = path.lstat()
    except OSError:
        reject("official verify-profile emitted no result")
    if (
        path.is_symlink()
        or not stat.S_ISREG(status.st_mode)
        or status.st_size < 2
        or status.st_size > MAX_PROFILE_BYTES
    ):
        reject("official verify-profile result is invalid")
    try:
        value = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=_unique_object)
    except (OSError, UnicodeError, json.JSONDecodeError, ProductProfileError):
        reject("official verify-profile result is invalid JSON")
    if not isinstance(value, dict):
        reject("official verify-profile result must be an object")
    return value


class OfficialProfileVerifier:
    """Verify one AppGallery profile with Huawei's provision signing tool."""

    def __init__(self, java: Path, provision_sign_tool: Path) -> None:
        self.java = java
        self.provision_sign_tool = provision_sign_tool

    def verify(self, profile: Path) -> dict[str, Any]:
        _regular_tool(self.java, True, "Java runtime")
        _regular_tool(self.provision_sign_tool, False, "verify-profile tool")
        with tempfile.TemporaryDirectory(prefix="sc-harmony-profile-verify-") as directory:
            root = Path(directory)
            root.chmod(0o700)
            output = root / "verify-result.json"
            command = [
                str(self.java),
                "-jar",
                str(self.provision_sign_tool),
                "verify",
                "--in",
                str(profile),
                "--out",
                str(output),
            ]
            try:
                completed = subprocess.run(
                    command,
                    check=False,
                    capture_output=True,
                    text=True,
                    stdin=subprocess.DEVNULL,
                    close_fds=True,
                    timeout=30,
                    env=_java_environment(root),
                )
            except (OSError, subprocess.TimeoutExpired):
                reject("official verify-profile could not execute")
            if completed.returncode != 0:
                reject("official verify-profile rejected the profile")
            return _read_verifier_result(output)


class OfficialPkcs12Verifier(StdinPkcs12Verifier):
    """Translate the stdin-only probe's errors into the profile validator contract."""

    def verify_bytes(
        self, store: Path, alias: str, store_password: bytearray, key_password: bytearray
    ) -> str:
        try:
            return super().verify_bytes(store, alias, store_password, key_password)
        except Pkcs12VerifierError as error:
            reject(str(error))


def _load(path: Path, private: bool) -> dict[str, Any]:
    try:
        status = path.lstat()
    except OSError as error:
        reject(str(error))
    if path.is_symlink() or not stat.S_ISREG(status.st_mode):
        reject("profile must be a regular non-symlink file")
    if status.st_size < 1 or status.st_size > MAX_PROFILE_BYTES:
        reject("profile size is invalid")
    if private and stat.S_IMODE(status.st_mode) & 0o077:
        reject("private release profile mode must be 0400 or 0600")
    try:
        value = json.loads(
            _strip_trailing_commas(_strip_comments(path.read_text(encoding="utf-8"))),
            object_pairs_hook=_unique_object,
        )
    except ProductProfileError as error:
        reject(str(error))
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        reject("invalid profile: %s" % error)
    if not isinstance(value, dict):
        reject("profile root must be an object")
    return value


def _trimmed(value: Any, label: str) -> str:
    if not isinstance(value, str) or not value or value != value.strip():
        reject("%s must be one trimmed non-empty string" % label)
    if "\n" in value or "\r" in value:
        reject("%s must be one line" % label)
    return value


def _material_path(value: Any, suffix: str, label: str, private: bool) -> Path:
    raw = _trimmed(value, label)
    path = Path(raw)
    if not path.is_absolute() or path.suffix.lower() != suffix:
        reject("%s must be an absolute %s path" % (label, suffix))
    try:
        status = path.lstat()
    except OSError as error:
        reject("%s: %s" % (label, error))
    if (
        path.is_symlink()
        or not stat.S_ISREG(status.st_mode)
        or status.st_size < 1
        or status.st_size > MAX_PROFILE_BYTES
    ):
        reject("%s must be a bounded non-empty regular non-symlink file" % label)
    if status.st_uid != os.geteuid():
        reject("%s must be owned by the current user" % label)
    if private and stat.S_IMODE(status.st_mode) & 0o077:
        reject("%s mode must be 0400 or 0600" % label)
    if private:
        try:
            parent_status = path.parent.lstat()
        except OSError as error:
            reject("%s parent: %s" % (label, error))
        if (
            path.parent.is_symlink()
            or not stat.S_ISDIR(parent_status.st_mode)
            or parent_status.st_uid != os.geteuid()
            or stat.S_IMODE(parent_status.st_mode) & 0o077
        ):
            reject("%s parent must be a private current-user directory" % label)
    return path


def _leaf_certificate_sha256(path: Path) -> str:
    try:
        return OfficialHapSignVerifier._leaf_signer_sha256(path)
    except HarmonyReleaseArtifactError:
        reject("release certificate chain is invalid")


def _embedded_leaf_sha256(value: Any) -> str:
    if not isinstance(value, str) or not value or len(value) > MAX_PROFILE_BYTES:
        reject("embedded distribution certificate must be non-empty PEM")
    if value.count("-----BEGIN CERTIFICATE-----") != 1 or value.count(
        "-----END CERTIFICATE-----"
    ) != 1:
        reject("embedded distribution certificate must contain one PEM leaf")
    try:
        with tempfile.TemporaryDirectory(prefix="sc-harmony-embedded-cert-") as directory:
            path = Path(directory) / "distribution.cer"
            path.write_text(value, encoding="utf-8")
            path.chmod(0o600)
            return _leaf_certificate_sha256(path)
    except (OSError, UnicodeError):
        reject("embedded distribution certificate could not be inspected")


def _valid_epoch(value: Any, label: str) -> int:
    if isinstance(value, bool) or not isinstance(value, int) or value < 1:
        reject("%s must be one positive integer epoch" % label)
    return value


def _default_java() -> Path:
    java_home = os.environ.get("JAVA_HOME")
    if java_home:
        return Path(java_home) / "bin" / "java"
    deveco = Path(os.environ.get("SC_DEVECO_HOME", "/Applications/DevEco-Studio.app/Contents"))
    mac_java = deveco / "jbr" / "Contents" / "Home" / "bin" / "java"
    return mac_java if mac_java.exists() else deveco / "jbr" / "bin" / "java"


def _default_profile_verifier() -> OfficialProfileVerifier:
    deveco = Path(os.environ.get("SC_DEVECO_HOME", "/Applications/DevEco-Studio.app/Contents"))
    tool = deveco / "sdk" / "default" / "hms" / "toolchains" / "lib" / "Provisionsigntool.jar"
    return OfficialProfileVerifier(_default_java(), tool)


def _validate_verified_profile(
    evidence: dict[str, Any], certificate: Path, expected_leaf_sha256: str, now: int,
) -> str:
    if evidence.get("verifiedPassed") is not True:
        reject("official verify-profile did not verify the profile signature")
    content = evidence.get("content")
    if not isinstance(content, dict):
        reject("official verify-profile returned no profile content")
    if content.get("type") != "release":
        reject("profile type must be release")
    if content.get("app-distribution-type") != "app_gallery":
        reject("profile app-distribution-type must be app_gallery")
    if content.get("issuer") != "app_gallery":
        reject("profile issuer must be app_gallery")
    validity = content.get("validity")
    if not isinstance(validity, dict):
        reject("profile validity must be an object")
    not_before = _valid_epoch(validity.get("not-before"), "profile not-before")
    not_after = _valid_epoch(validity.get("not-after"), "profile not-after")
    if not (not_before <= now < not_after):
        reject("profile is not currently valid")
    bundle = content.get("bundle-info")
    if not isinstance(bundle, dict) or bundle.get("bundle-name") != EXPECTED_BUNDLE:
        reject("profile bundle-name must be %s" % EXPECTED_BUNDLE)
    external_digest = _leaf_certificate_sha256(certificate)
    embedded_digest = _embedded_leaf_sha256(bundle.get("distribution-certificate"))
    if embedded_digest != external_digest:
        reject("embedded distribution certificate differs from certpath leaf")
    if embedded_digest != expected_leaf_sha256:
        reject("profile distribution certificate differs from pinned release leaf")
    return embedded_digest


def validate_release_document(
    base: dict[str, Any],
    release: dict[str, Any],
    *,
    expected_leaf_sha256: str | None = None,
    profile_verifier: ProfileVerifier | None = None,
    pkcs12_verifier: Pkcs12Verifier | None = None,
    now: int | None = None,
) -> dict[str, str]:
    base_normalized, release_normalized = copy.deepcopy(base), copy.deepcopy(release)
    base_app, release_app = base_normalized.get("app"), release_normalized.get("app")
    if not isinstance(base_app, dict) or not isinstance(release_app, dict):
        reject("app must be an object")
    if base_app.get("signingConfigs") != []:
        reject("checked-in profile must keep signingConfigs empty")
    signing_configs = release_app.pop("signingConfigs", None)
    base_app.pop("signingConfigs")
    base_products, release_products = base_app.get("products"), release_app.get("products")
    if not isinstance(base_products, list) or not isinstance(release_products, list):
        reject("app.products must be arrays")
    if len(base_products) != 1 or len(release_products) != 1:
        reject("release profile must retain one product")
    release_product = release_products[0]
    if not isinstance(release_product, dict):
        reject("release product must be an object")
    if release_product.pop("signingConfig", None) != "release":
        reject("default product must bind the release signing config")
    if release_normalized != base_normalized:
        reject("release profile may change only signingConfigs and product.signingConfig")
    if not isinstance(signing_configs, list) or len(signing_configs) != 1:
        reject("release profile must contain exactly one signing config")
    signing = signing_configs[0]
    if not isinstance(signing, dict) or set(signing) != {"name", "type", "material"}:
        reject("release signing config shape is not exact")
    if signing.get("name") != "release" or signing.get("type") != "HarmonyOS":
        reject("release signing config identity is invalid")
    material = signing.get("material")
    material_keys = {
        "certpath", "storePassword", "keyAlias", "keyPassword", "profile", "signAlg",
        "storeFile",
    }
    if not isinstance(material, dict) or set(material) != material_keys:
        reject("release signing material shape is not exact")
    alias = _trimmed(material["keyAlias"], "keyAlias")
    if "debug" in alias.lower():
        reject("debug signing alias is forbidden")
    if material.get("signAlg") != "SHA256withECDSA":
        reject("release signAlg must be SHA256withECDSA")
    store_password = _trimmed(material["storePassword"], "storePassword")
    key_password = _trimmed(material["keyPassword"], "keyPassword")
    certificate = _material_path(material["certpath"], ".cer", "certpath", False)
    profile = _material_path(material["profile"], ".p7b", "profile", True)
    store = _material_path(material["storeFile"], ".p12", "storeFile", True)
    if len({certificate, profile, store}) != 3:
        reject("release signing material paths must be distinct")
    if any("debug" in path.name.lower() for path in (certificate, profile, store)):
        reject("debug signing material is forbidden")
    expected_digest = expected_leaf_sha256 or os.environ.get(
        "SC_HARMONY_RELEASE_EXPECTED_CERT_SHA256", ""
    )
    if not SIGNER_SHA256_RE.fullmatch(expected_digest):
        reject("pinned release leaf must be one canonical lowercase SHA-256 digest")
    validation_time = int(time.time()) if now is None else _valid_epoch(now, "validation time")
    selected_profile_verifier = profile_verifier or _default_profile_verifier()
    evidence = selected_profile_verifier.verify(profile)
    if not isinstance(evidence, dict):
        reject("official verify-profile returned no structured evidence")
    certificate_sha256 = _validate_verified_profile(
        evidence, certificate, expected_digest, validation_time
    )
    if pkcs12_verifier is None:
        reject("PKCS12 passwords require the framed-stdin release orchestrator")
    selected_pkcs12_verifier = pkcs12_verifier
    store_sha256 = selected_pkcs12_verifier.verify(
        store, alias, store_password, key_password
    )
    if store_sha256 != certificate_sha256:
        reject("PKCS12 private-key certificate differs from the pinned profile leaf")
    return {
        "signingConfig": "release",
        "keyAlias": alias,
        "certificateSha256": certificate_sha256,
        "certificate": str(certificate),
        "profile": str(profile),
        "storeFile": str(store),
    }


def validate_release_profile(
    base_path: Path,
    release_path: Path,
    *,
    expected_leaf_sha256: str | None = None,
    profile_verifier: ProfileVerifier | None = None,
    pkcs12_verifier: Pkcs12Verifier | None = None,
    now: int | None = None,
) -> dict[str, str]:
    return validate_release_document(
        _load(base_path, False),
        _load(release_path, True),
        expected_leaf_sha256=expected_leaf_sha256,
        profile_verifier=profile_verifier,
        pkcs12_verifier=pkcs12_verifier,
        now=now,
    )


def main(argv: Sequence[str]) -> int:
    if len(argv) != 2:
        print("usage: harmony_release_signing_profile.py BASE_PROFILE RELEASE_PROFILE", file=sys.stderr)
        return 64
    try:
        result = validate_release_profile(Path(argv[0]), Path(argv[1]))
    except SigningProfileError as error:
        print("harmony_release_signing_profile_invalid: %s" % error, file=sys.stderr)
        return 1
    print("harmony_release_signing_profile_ok config=%s alias=%s" % (
        result["signingConfig"], result["keyAlias"]
    ))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
