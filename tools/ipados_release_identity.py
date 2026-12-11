#!/usr/bin/env python3
"""Verify one exported iPadOS App Store app against its pinned distribution identity."""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import plistlib
import re
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any, NoReturn, Sequence


SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
TEAM_RE = re.compile(r"^[A-Z0-9]{10}$")
REQUIRED_CORE_SYMBOLS = frozenset({
    "sc_core_abi_version_v1", "sc_core_abi_identity_v1", "sc_auth_proof_verify_v1",
    "sc_auth_pair_secret_seal_v1", "sc_session_new_v1", "sc_record_sealer_new_v1",
    "sc_record_opener_new_v1", "sc_frame_decoder_new_v1", "sc_frame_encode_v1",
    "sc_listener_lifecycle_new_v1", "sc_listener_lifecycle_apply_v1",
    "sc_receiver_progress_new_v1", "sc_receiver_progress_apply_v1",
    "sc_receiver_progress_snapshot_v1", "sc_receiver_progress_free_v1",
    "sc_receiver_progress_wire_encode_v1",
    "sc_ipados_standard_composition_v1",
    "sc_capability_negotiation_new_v1", "sc_capability_wire_decode_v1",
    "sc_session_hello_wire_decode_v1", "sc_video_meta_decode_v1",
})
FORBIDDEN_PRODUCT_TOKENS = (
    b"IPadScreenCaptureSource", b"IPadBonjourDiscovery", b"PaywallCard", b"TierBadge",
    b"SC_FREE_GUI_COMPOSITION", b"SC_VIP_GUI_COMPOSITION", b"free_composition",
    b"vip_composition",
)


class IPadReleaseIdentityError(Exception):
    def __init__(self, code: str) -> None:
        super().__init__(code)
        self.code = code


def reject(code: str) -> NoReturn:
    raise IPadReleaseIdentityError(code)


def _plist(data: bytes, code: str) -> dict[str, Any]:
    try:
        value = plistlib.loads(data)
    except plistlib.InvalidFileException:
        reject(code)
    if not isinstance(value, dict):
        reject(code)
    return value


def validate_entitlements(value: dict[str, Any], team: str, bundle: str) -> None:
    if value.get("application-identifier") != f"{team}.{bundle}":
        reject("application-identifier")
    if value.get("com.apple.developer.team-identifier") != team:
        reject("team-entitlement")
    if value.get("get-task-allow") is not False:
        reject("get-task-allow")


def validate_app_info(value: dict[str, Any], bundle: str, version: str, build: str) -> None:
    if value.get("CFBundleIdentifier") != bundle:
        reject("bundle-identifier")
    if value.get("CFBundleShortVersionString") != version or value.get("CFBundleVersion") != build:
        reject("version-build")


def validate_architectures(value: str) -> None:
    if value.split() != ["arm64"]:
        reject("executable-architecture")


def validate_core_symbols(value: str) -> None:
    symbols = {
        token[1:] if token.startswith("_") else token
        for line in value.splitlines() if line.split()
        for token in [line.split()[-1]]
    }
    if not REQUIRED_CORE_SYMBOLS.issubset(symbols):
        reject("core-symbols")


def validate_product_bytes(value: bytes) -> None:
    if any(token in value for token in FORBIDDEN_PRODUCT_TOKENS):
        reject("forbidden-product-token")


def validate_profile(
    value: dict[str, Any], team: str, bundle: str, certificate_sha256: str,
    *, now: dt.datetime | None = None,
) -> None:
    if value.get("TeamIdentifier") != [team]:
        reject("profile-team")
    entitlements = value.get("Entitlements")
    if not isinstance(entitlements, dict):
        reject("profile-entitlements")
    validate_entitlements(entitlements, team, bundle)
    if value.get("ProvisionsAllDevices") is True or "ProvisionedDevices" in value:
        reject("profile-not-app-store")
    expiration = value.get("ExpirationDate")
    if not isinstance(expiration, dt.datetime):
        reject("profile-expiration")
    if expiration.tzinfo is None:
        expiration = expiration.replace(tzinfo=dt.timezone.utc)
    current = now or dt.datetime.now(dt.timezone.utc)
    if current.tzinfo is None:
        current = current.replace(tzinfo=dt.timezone.utc)
    if expiration <= current:
        reject("profile-expired")
    certificates = value.get("DeveloperCertificates")
    if not isinstance(certificates, list) or not any(
        isinstance(certificate, bytes)
        and hashlib.sha256(certificate).hexdigest() == certificate_sha256
        for certificate in certificates
    ):
        reject("profile-certificate")


def _run(command: Sequence[str], code: str) -> subprocess.CompletedProcess[bytes]:
    try:
        result = subprocess.run(command, check=False, capture_output=True)
    except OSError:
        reject(code)
    if result.returncode != 0:
        reject(code)
    return result


def inspect(
    app: Path, team: str, bundle: str, version: str, build: str, certificate_sha256: str
) -> dict[str, str]:
    app = app.absolute()
    if app.is_symlink() or not app.is_dir() or app.name != "SuperconnectIPad.app":
        reject("app-bundle")
    if not TEAM_RE.fullmatch(team) or not SHA256_RE.fullmatch(certificate_sha256):
        reject("expected-identity")
    info_path = app / "Info.plist"
    if info_path.is_symlink() or not info_path.is_file():
        reject("info-plist")
    try:
        info = _plist(info_path.read_bytes(), "info-plist")
    except OSError:
        reject("info-plist")
    validate_app_info(info, bundle, version, build)
    executable_name = info.get("CFBundleExecutable")
    if executable_name != "SuperconnectIPad":
        reject("executable-name")
    executable = app / executable_name
    if executable.is_symlink() or not executable.is_file():
        reject("executable")
    validate_architectures(
        _run(("/usr/bin/lipo", "-archs", str(executable)), "executable-architecture")
        .stdout.decode("utf-8", errors="replace")
    )
    validate_core_symbols(
        _run(("/usr/bin/nm", "-gU", str(executable)), "core-symbols")
        .stdout.decode("utf-8", errors="replace")
    )
    try:
        validate_product_bytes(executable.read_bytes())
    except OSError:
        reject("executable")
    _run(("/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)), "codesign")
    details_result = _run(
        ("/usr/bin/codesign", "-d", "--verbose=4", str(app)), "codesign-details"
    )
    details = (details_result.stdout + details_result.stderr).decode("utf-8", errors="replace")
    if "Signature=adhoc" in details or not re.search(
        r"^Authority=Apple Distribution:.+$", details, re.MULTILINE
    ):
        reject("distribution-authority")
    if not re.search(rf"^TeamIdentifier={re.escape(team)}$", details, re.MULTILINE):
        reject("team-identifier")

    with tempfile.TemporaryDirectory(prefix="sc-ipados-cert-") as temporary:
        prefix = Path(temporary) / "leaf"
        _run(
            ("/usr/bin/codesign", "-d", "--extract-certificates", str(prefix), str(app)),
            "certificate-extract",
        )
        leaf = Path(str(prefix) + "0")
        if leaf.is_symlink() or not leaf.is_file():
            reject("certificate-extract")
        try:
            actual_certificate = leaf.read_bytes()
        except OSError:
            reject("certificate-extract")
    if hashlib.sha256(actual_certificate).hexdigest() != certificate_sha256:
        reject("certificate-pin")

    entitlements = _plist(
        _run(
            ("/usr/bin/codesign", "-d", "--entitlements", ":-", str(app)),
            "entitlements",
        ).stdout,
        "entitlements",
    )
    validate_entitlements(entitlements, team, bundle)
    profile_path = app / "embedded.mobileprovision"
    if profile_path.is_symlink() or not profile_path.is_file():
        reject("embedded-profile")
    profile = _plist(
        _run(("/usr/bin/security", "cms", "-D", "-i", str(profile_path)), "profile-cms").stdout,
        "profile-plist",
    )
    validate_profile(profile, team, bundle, certificate_sha256)
    return {
        "bundleId": bundle,
        "version": version,
        "build": build,
        "certificateSha256": certificate_sha256,
        "teamId": team,
    }


def parse_args(argv: Sequence[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument("--app", required=True, type=Path)
    parser.add_argument("--expected-team-id", required=True)
    parser.add_argument("--expected-bundle-id", required=True)
    parser.add_argument("--expected-version", required=True)
    parser.add_argument("--expected-build", required=True)
    parser.add_argument("--expected-certificate-sha256", required=True)
    return parser.parse_args(argv)


def main(argv: Sequence[str]) -> int:
    args = parse_args(argv)
    try:
        inspect(
            args.app, args.expected_team_id, args.expected_bundle_id,
            args.expected_version, args.expected_build,
            args.expected_certificate_sha256,
        )
    except IPadReleaseIdentityError as error:
        print("ipados_release_identity_invalid:" + error.code, file=sys.stderr)
        return 1
    print("ipados_release_identity_valid")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
