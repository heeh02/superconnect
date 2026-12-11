#!/usr/bin/env python3
"""Validate one decoded macOS Runtime provisioning profile against its signed inputs."""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import plistlib
import sys
from pathlib import Path


def reject(message: str) -> None:
    raise SystemExit(f"mac_runtime_signing:{message}")


def load_plist_bytes(data: bytes, label: str) -> dict[str, object]:
    try:
        value = plistlib.loads(data)
    except (ValueError, plistlib.InvalidFileException):
        reject(f"{label}_invalid")
    if not isinstance(value, dict):
        reject(f"{label}_root_invalid")
    return value


def read_regular(path: Path, label: str) -> bytes:
    if not path.is_file() or path.is_symlink():
        reject(f"{label}_missing_or_unsafe")
    try:
        return path.read_bytes()
    except OSError:
        reject(f"{label}_unreadable")


def validate(args: argparse.Namespace) -> None:
    profile = load_plist_bytes(sys.stdin.buffer.read(), "profile")
    signed = load_plist_bytes(read_regular(args.entitlements, "entitlements"), "entitlements")

    teams = profile.get("TeamIdentifier")
    if not isinstance(teams, list) or len(teams) != 1 or not isinstance(teams[0], str):
        reject("profile_team_invalid")
    team = teams[0]
    if args.expected_team is not None and args.expected_team != team:
        reject("profile_team_mismatch")

    platforms = profile.get("Platform")
    if not isinstance(platforms, list) or "OSX" not in platforms:
        reject("profile_platform_mismatch")
    expires = profile.get("ExpirationDate")
    if not isinstance(expires, dt.datetime):
        reject("profile_expiration_missing")
    if expires.tzinfo is None:
        expires = expires.replace(tzinfo=dt.timezone.utc)
    if expires <= dt.datetime.now(dt.timezone.utc):
        reject("profile_expired")

    expected_app_id = f"{team}.{args.bundle_id}"
    profile_entitlements = profile.get("Entitlements")
    if not isinstance(profile_entitlements, dict):
        reject("profile_entitlements_invalid")
    if profile_entitlements.get("com.apple.developer.team-identifier") != team:
        reject("profile_team_entitlement_mismatch")
    prefixes = profile.get("ApplicationIdentifierPrefix")
    if prefixes is not None and prefixes != [team]:
        reject("profile_application_identifier_prefix_mismatch")
    allowed_app_id = profile_entitlements.get("com.apple.application-identifier")
    if allowed_app_id not in (expected_app_id, f"{team}.*"):
        reject("profile_application_identifier_mismatch")
    if signed.get("com.apple.application-identifier") != expected_app_id:
        reject("entitlement_application_identifier_mismatch")
    if signed.get("com.apple.developer.team-identifier") != team:
        reject("entitlement_team_mismatch")
    groups = signed.get("keychain-access-groups", [])
    app_groups = signed.get("com.apple.security.application-groups", [])
    if args.keychain_mode == "product-isolated":
        if groups not in (None, []):
            reject("product_isolated_keychain_group_present")
        if app_groups not in (None, []):
            reject("product_isolated_application_group_present")

    if args.leaf_certificate is not None:
        leaf = read_regular(args.leaf_certificate, "leaf_certificate")
        certificates = profile.get("DeveloperCertificates")
        if not isinstance(certificates, list) or not all(
            isinstance(value, bytes) for value in certificates
        ):
            reject("profile_developer_certificates_invalid")
        digest = hashlib.sha256(leaf).digest()
        if not any(hashlib.sha256(value).digest() == digest for value in certificates):
            reject("profile_does_not_authorize_signer")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--entitlements", type=Path, required=True)
    parser.add_argument("--bundle-id", required=True)
    parser.add_argument("--keychain-mode", choices=("product-isolated", "shared"), required=True)
    parser.add_argument("--expected-team")
    parser.add_argument("--leaf-certificate", type=Path)
    validate(parser.parse_args())
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
