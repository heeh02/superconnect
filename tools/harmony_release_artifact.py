#!/usr/bin/env python3
"""Verify and inspect the final signed Harmony standard release artifact."""

from __future__ import annotations

import base64
import binascii
import hashlib
import os
import re
import subprocess
import tempfile
from pathlib import Path
from typing import Any, Dict, Protocol

from harmony_release_archive import (
    HarmonyReleaseArtifactError,
    NativeSymbolInspector,
    extracted_app_hap,
    inspect_verified_hap,
    reject,
    verify_app_pack_metadata,
)


class HapSignatureVerifier(Protocol):
    def verify(self, hap_path: Path) -> str:
        ...


SIGNER_SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
PEM_CERTIFICATE_RE = re.compile(
    br"-----BEGIN CERTIFICATE-----[\r\n]+"
    br"([A-Za-z0-9+/=\r\n]+?)"
    br"[\r\n]+-----END CERTIFICATE-----"
)
MAX_CERTIFICATE_CHAIN_BYTES = 1024 * 1024


class OfficialHapSignVerifier:
    """Run SDK ``hap-sign-tool verify-app`` without exposing cert/profile data."""

    def __init__(
        self,
        java: Path,
        hap_sign_tool: Path,
        expected_signer_sha256: str,
    ) -> None:
        if not SIGNER_SHA256_RE.fullmatch(expected_signer_sha256):
            reject(
                "signer-digest",
                "expected signer must be one canonical lowercase SHA-256 digest",
            )
        self.java = java
        self.hap_sign_tool = hap_sign_tool
        self.expected_signer_sha256 = expected_signer_sha256

    @staticmethod
    def _regular_file(path: Path, executable: bool, label: str) -> None:
        if path.is_symlink() or not path.is_file():
            reject("signature-tool", "%s must be a regular non-symlink file" % label)
        if executable and not os.access(path, os.X_OK):
            reject("signature-tool", "%s must be executable" % label)

    @staticmethod
    def _java_environment() -> Dict[str, str]:
        """Return an allowlisted environment without JVM/native-loader hooks."""

        return {
            "HOME": os.environ.get("HOME") or "/tmp",
            "TMPDIR": os.environ.get("TMPDIR") or "/tmp",
            "LANG": "C",
            "LC_ALL": "C",
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        }

    @staticmethod
    def _der_tlv(data: bytes, offset: int) -> tuple[int, int, int]:
        if offset < 0 or offset + 2 > len(data):
            reject("signature-invalid", "certificate DER item is truncated")
        tag = data[offset]
        length_offset = offset + 1
        first_length = data[length_offset]
        if first_length < 0x80:
            content_length = first_length
            content_offset = length_offset + 1
        else:
            octets = first_length & 0x7F
            if octets == 0 or octets > 4 or length_offset + 1 + octets > len(data):
                reject("signature-invalid", "certificate DER length is invalid")
            encoded_length = data[length_offset + 1:length_offset + 1 + octets]
            if encoded_length[0] == 0:
                reject("signature-invalid", "certificate DER length is not canonical")
            content_length = int.from_bytes(encoded_length, "big")
            content_offset = length_offset + 1 + octets
            if content_length < 0x80:
                reject("signature-invalid", "certificate DER length is not canonical")
        end = content_offset + content_length
        if end > len(data):
            reject("signature-invalid", "certificate DER item is truncated")
        return tag, content_offset, end

    @classmethod
    def _canonical_der(cls, payload: bytes) -> bytes:
        compact = b"".join(payload.split())
        try:
            der = base64.b64decode(compact, validate=True)
        except (ValueError, binascii.Error):
            reject("signature-invalid", "leaf certificate PEM is not canonical base64")
        if base64.b64encode(der) != compact:
            reject("signature-invalid", "leaf certificate PEM is not canonical base64")
        tag, _content, end = cls._der_tlv(der, 0)
        if tag != 0x30:
            reject("signature-invalid", "leaf certificate is not a DER sequence")
        if end != len(der):
            reject("signature-invalid", "leaf certificate DER has trailing or missing bytes")
        return der

    @classmethod
    def _certificate_names(cls, der: bytes) -> tuple[bytes, bytes]:
        outer_tag, outer_content, outer_end = cls._der_tlv(der, 0)
        if outer_tag != 0x30 or outer_end != len(der):
            reject("signature-invalid", "certificate DER outer sequence is invalid")
        tbs_tag, tbs_content, tbs_end = cls._der_tlv(der, outer_content)
        if tbs_tag != 0x30:
            reject("signature-invalid", "certificate TBSCertificate is invalid")
        cursor = tbs_content
        tag, _content, end = cls._der_tlv(der, cursor)
        if tag == 0xA0:
            cursor = end
            tag, _content, end = cls._der_tlv(der, cursor)
        if tag != 0x02:
            reject("signature-invalid", "certificate serial number is invalid")
        cursor = end
        tag, _content, end = cls._der_tlv(der, cursor)
        if tag != 0x30:
            reject("signature-invalid", "certificate signature algorithm is invalid")
        cursor = end
        issuer_start = cursor
        tag, _content, end = cls._der_tlv(der, cursor)
        if tag != 0x30:
            reject("signature-invalid", "certificate issuer is invalid")
        issuer = der[issuer_start:end]
        cursor = end
        tag, _content, end = cls._der_tlv(der, cursor)
        if tag != 0x30:
            reject("signature-invalid", "certificate validity is invalid")
        cursor = end
        subject_start = cursor
        tag, _content, end = cls._der_tlv(der, cursor)
        if tag != 0x30 or end > tbs_end:
            reject("signature-invalid", "certificate subject is invalid")
        return issuer, der[subject_start:end]

    @classmethod
    def _leaf_der(cls, certificates: list[bytes]) -> bytes:
        names = [cls._certificate_names(certificate) for certificate in certificates]
        candidates = [
            index
            for index, (_issuer, subject) in enumerate(names)
            if not any(
                index != other and subject == other_issuer
                for other, (other_issuer, _other_subject) in enumerate(names)
            )
        ]
        if len(candidates) != 1:
            reject("signature-invalid", "certificate chain has no unique leaf signer")
        return certificates[candidates[0]]

    @classmethod
    def _leaf_signer_sha256(cls, cert_chain: Path) -> str:
        if cert_chain.is_symlink() or not cert_chain.is_file():
            reject("signature-invalid", "official verifier emitted no certificate chain")
        size = cert_chain.stat().st_size
        if size < 1 or size > MAX_CERTIFICATE_CHAIN_BYTES:
            reject("signature-invalid", "official certificate chain size is invalid")
        try:
            raw = cert_chain.read_bytes()
        except OSError as error:
            reject("signature-invalid", str(error))
        matches = list(PEM_CERTIFICATE_RE.finditer(raw))
        if (
            not matches
            or len(matches) > 16
            or raw.count(b"-----BEGIN CERTIFICATE-----") != len(matches)
            or raw.count(b"-----END CERTIFICATE-----") != len(matches)
        ):
            reject("signature-invalid", "official certificate chain PEM is invalid")
        certificates = [cls._canonical_der(match.group(1)) for match in matches]
        return hashlib.sha256(cls._leaf_der(certificates)).hexdigest()

    def verify_with_profile(self, hap_path: Path) -> tuple[str, bytes]:
        self._regular_file(self.java, True, "java")
        self._regular_file(self.hap_sign_tool, False, "hap-sign-tool")
        with tempfile.TemporaryDirectory(prefix="sc-harmony-signature-verify-") as directory:
            root = Path(directory)
            cert_chain, profile = root / "cert-chain.cer", root / "profile.p7b"
            try:
                result = subprocess.run(
                    [
                        str(self.java), "-jar", str(self.hap_sign_tool), "verify-app",
                        "-inFile", str(hap_path), "-outCertChain", str(cert_chain),
                        "-outProfile", str(profile),
                    ],
                    check=False,
                    capture_output=True,
                    text=True,
                    stdin=subprocess.DEVNULL,
                    close_fds=True,
                    env=self._java_environment(),
                )
            except OSError as error:
                reject("signature-tool", str(error))
            combined = "%s\n%s" % (result.stdout, result.stderr)
            if result.returncode != 0 or "verify success" not in combined.lower():
                reject(
                    "signature-invalid",
                    "official hap-sign-tool verify-app rejected HAP (exit %d)"
                    % result.returncode,
                )
            if not cert_chain.is_file() or cert_chain.stat().st_size < 1:
                reject("signature-invalid", "official verifier emitted no certificate chain")
            if not profile.is_file() or profile.stat().st_size < 1:
                reject("signature-invalid", "official verifier emitted no signing profile")
            if profile.is_symlink() or profile.stat().st_size > MAX_CERTIFICATE_CHAIN_BYTES:
                reject("signature-invalid", "official signing profile size is invalid")
            signer_sha256 = self._leaf_signer_sha256(cert_chain)
            if signer_sha256 != self.expected_signer_sha256:
                reject(
                    "signer-digest",
                    "HAP signer differs from the pinned release signer",
                )
            try:
                profile_raw = profile.read_bytes()
            except OSError as error:
                reject("signature-invalid", str(error))
            return signer_sha256, profile_raw

    def verify(self, hap_path: Path) -> str:
        return self.verify_with_profile(hap_path)[0]


def _hash_file(path: Path) -> str:
    if path.is_symlink() or not path.is_file():
        reject("artifact-file", "expected a regular non-symlink artifact")
    if path.stat().st_size < 1:
        reject("artifact-file", "artifact is empty")
    digest = hashlib.sha256()
    try:
        with path.open("rb") as source:
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(chunk)
    except OSError as error:
        reject("artifact-file", str(error))
    return digest.hexdigest()


def inspect_harmony_release_artifact(
    artifact_path: Path,
    verifier: HapSignatureVerifier,
    symbol_inspector: NativeSymbolInspector,
) -> Dict[str, Any]:
    """Verify signature first, then bind pack/module/composition/native evidence."""

    artifact_path = artifact_path.absolute()
    original_hash = _hash_file(artifact_path)
    suffix = artifact_path.suffix.lower()
    if suffix == ".hap":
        signer_sha256 = verifier.verify(artifact_path)
        identity = inspect_verified_hap(artifact_path, symbol_inspector)
    elif suffix == ".app":
        with extracted_app_hap(artifact_path) as extracted:
            signer_sha256 = verifier.verify(extracted.path)
            identity = inspect_verified_hap(extracted.path, symbol_inspector)
            verify_app_pack_metadata(extracted.pack_info, extracted.archive_name, identity)
    else:
        reject("artifact-format", "Harmony release artifact must be .hap or .app")
    if _hash_file(artifact_path) != original_hash:
        reject("artifact-changed", "artifact changed during platform inspection")
    if not isinstance(signer_sha256, str) or not SIGNER_SHA256_RE.fullmatch(signer_sha256):
        reject("signature-invalid", "signature verifier returned no canonical signer digest")
    identity["sha256"] = original_hash
    identity["signerSha256"] = signer_sha256
    return identity


__all__ = [
    "HarmonyReleaseArtifactError",
    "OfficialHapSignVerifier",
    "inspect_harmony_release_artifact",
]
