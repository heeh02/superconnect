#!/usr/bin/env python3
"""Media parsing and truthfulness rules for the HarmonyOS listing pack."""

from __future__ import annotations

import binascii
import hashlib
import ipaddress
import os
import re
import subprocess
import tempfile
from pathlib import Path, PurePosixPath
from typing import Any, NoReturn, Optional


SCENARIOS = {"idle", "pairing", "connected", "permission", "local-exit"}
PLACEHOLDERS = {
    "<BLOCKED_PUBLIC_COMPANION_HTTPS_URL>", "<BLOCKED_COMPANION_VERSION>",
    "<BLOCKED_COMPANION_SHA256>", "<BLOCKED_PUBLIC_PRIVACY_HTTPS_URL>",
    "<BLOCKED_PUBLIC_SUPPORT_HTTPS_URL>", "<BLOCKED_SOURCE_SHA>",
    "<BLOCKED_ARTIFACT_SHA256>",
}
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
IPV4_RE = re.compile(r"(?<![0-9])(?:[0-9]{1,3}\.){3}[0-9]{1,3}(?![0-9])")
MAC_RE = re.compile(r"(?i)(?<![0-9a-f])(?:[0-9a-f]{2}[:-]){5}[0-9a-f]{2}(?![0-9a-f])")
UUID_RE = re.compile(
    r"(?i)(?<![0-9a-f])[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}(?![0-9a-f])"
)
FORBIDDEN_CLAIMS = re.compile(
    r"(?i)(超低延迟|零延迟|无延迟|ultra[- ]?low latency|zero latency|"
    r"\b[0-9]+(?:\.[0-9]+)?\s*ms\b|[0-9]+(?:\.[0-9]+)?\s*毫秒|\b120\s*hz\b)"
)
FORBIDDEN_DIRECTION = re.compile(
    r"(?i)(harmony(?:os)?[- ]?to[- ]?mac|tablet[- ]?to[- ]?mac|"
    r"harmony(?:os)?[- ]?(?:sender|source)|双向投屏|反向投屏|HarmonyOS\s*(?:发送|采集))"
)
FORBIDDEN_FAKE = re.compile(
    r"(?i)(fake[- _]?screenshot|mock[- _]?screenshot|synthetic[- _]?screenshot|假截图|模拟截图)"
)
FORBIDDEN_ID_LABEL = re.compile(
    r"(?i)(\bimei\b|\budid\b|serial\s*number|device\s*id|设备序列号|设备标识符)"
)


class MediaValidationError(Exception):
    def __init__(self, code: str, path: str, detail: str) -> None:
        super().__init__(detail)
        self.code = code
        self.path = path
        self.detail = detail


class MediaBlocked(MediaValidationError):
    pass


def reject(code: str, path: str, detail: str) -> NoReturn:
    raise MediaValidationError(code, path, detail)


def blocked(code: str, path: str, detail: str) -> NoReturn:
    raise MediaBlocked(code, path, detail)


def exact_object(value: Any, path: str, keys: set[str]) -> dict[str, Any]:
    if not isinstance(value, dict):
        reject("type", path, "expected object")
    if set(value) != keys:
        reject("fields", path, "expected exactly: " + ",".join(sorted(keys)))
    return value


def text_value(value: Any, path: str) -> str:
    if not isinstance(value, str) or not value or value != value.strip():
        reject("type", path, "expected trimmed non-empty string")
    return value


def safe_filename(value: Any, path: str) -> str:
    name = text_value(value, path)
    candidate = PurePosixPath(name)
    if candidate.is_absolute() or len(candidate.parts) != 1 or candidate.name != name:
        reject("filename", path, "expected one normalized relative filename")
    return name


def sha256_file(path: Path) -> tuple[str, int]:
    if path.is_symlink() or not path.is_file():
        reject("media-file", str(path), "expected non-symlink regular file")
    digest = hashlib.sha256()
    size = 0
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
            size += len(chunk)
    return digest.hexdigest(), size


def _validate_png_container(data: bytes, path: Path) -> tuple[int, int]:
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        reject("image-format", str(path), "project listing media must be canonical PNG")
    offset = 8
    chunks: list[tuple[bytes, bytes]] = []
    while offset < len(data):
        if len(chunks) >= 10_000 or offset + 12 > len(data):
            reject("image-structure", str(path), "PNG chunk stream is truncated or excessive")
        length = int.from_bytes(data[offset:offset + 4], "big")
        kind = data[offset + 4:offset + 8]
        end = offset + 12 + length
        if end > len(data) or re.fullmatch(br"[A-Za-z]{4}", kind) is None:
            reject("image-structure", str(path), "PNG chunk header or length is invalid")
        payload = data[offset + 8:offset + 8 + length]
        expected_crc = int.from_bytes(data[offset + 8 + length:end], "big")
        if binascii.crc32(kind + payload) & 0xFFFFFFFF != expected_crc:
            reject("image-structure", str(path), "PNG chunk CRC is invalid")
        if kind not in {b"IHDR", b"IDAT", b"IEND"}:
            reject("image-metadata", str(path), "PNG metadata or ancillary chunks are forbidden")
        if kind == b"IEND" and payload:
            reject("image-structure", str(path), "PNG IEND must be empty")
        chunks.append((kind, payload))
        offset = end
        if kind == b"IEND":
            break
    kinds = [kind for kind, _payload in chunks]
    if (offset != len(data) or not chunks or kinds[0] != b"IHDR" or kinds[-1] != b"IEND" or
            kinds.count(b"IHDR") != 1 or kinds.count(b"IEND") != 1 or b"IDAT" not in kinds):
        reject("image-structure", str(path), "PNG closure, ordering or trailing bytes are invalid")
    header = chunks[0][1]
    if (len(header) != 13 or header[8] != 8 or header[9] not in (2, 6) or
            header[10:] != b"\x00\x00\x00"):
        reject("image-format", str(path), "PNG must be non-interlaced 8-bit RGB or RGBA")
    width = int.from_bytes(header[:4], "big")
    height = int.from_bytes(header[4:8], "big")
    if width < 1 or height < 1:
        reject("image-dimensions", str(path), "invalid PNG dimensions")
    return width, height


def inspect_image(path: Path) -> tuple[str, str, int, int, int]:
    before = sha256_file(path)
    digest, size = before
    if size > 100 * 1024 * 1024:
        reject("image-size", str(path), "image exceeds the fixed decoder admission limit")
    data = path.read_bytes()
    source_width, source_height = _validate_png_container(data, path)
    detected_format = "PNG"
    decoder = Path("/usr/bin/sips")
    if decoder.is_symlink() or not decoder.is_file() or not os.access(decoder, os.X_OK):
        blocked("image-decoder-unavailable", str(decoder), "fixed macOS image decoder unavailable")
    with tempfile.TemporaryDirectory(prefix="sc-harmony-media-decode-") as directory:
        decoded = Path(directory) / "decoded.png"
        try:
            result = subprocess.run(
                [str(decoder), "-s", "format", "png", str(path), "--out", str(decoded)],
                check=False, capture_output=True, text=True, stdin=subprocess.DEVNULL,
                close_fds=True, timeout=30,
                env={"HOME": "/var/empty", "TMPDIR": directory, "LANG": "C", "LC_ALL": "C",
                     "PATH": "/usr/bin:/bin"},
            )
        except (OSError, subprocess.TimeoutExpired) as error:
            reject("image-decode", str(path), str(error))
        if result.returncode != 0 or decoded.is_symlink() or not decoded.is_file():
            reject("image-decode", str(path), "fixed decoder rejected the complete image")
        decoded_header = decoded.read_bytes()[:24]
        if (len(decoded_header) != 24 or decoded_header[:8] != b"\x89PNG\r\n\x1a\n" or
                decoded_header[12:16] != b"IHDR"):
            reject("image-decode", str(path), "decoder emitted no canonical PNG")
        width = int.from_bytes(decoded_header[16:20], "big")
        height = int.from_bytes(decoded_header[20:24], "big")
    if ((width, height) != (source_width, source_height) or sha256_file(path) != before):
        reject("image-decode", str(path), "invalid dimensions or input changed during decode")
    return detected_format, digest, size, width, height


def scan_truthfulness(value: str, path: str, *, allow_placeholders: bool) -> None:
    text = value
    if allow_placeholders:
        for placeholder in PLACEHOLDERS:
            text = text.replace(placeholder, "")
    elif any(placeholder in text for placeholder in PLACEHOLDERS) or re.search(
        r"<[^>]+>|\b(?:TODO|TBD|PLACEHOLDER)\b", text, re.I
    ):
        reject("placeholder-offline-ready", path, "OFFLINE_READY text contains a placeholder")
    for candidate in IPV4_RE.findall(text):
        try:
            ipaddress.ip_address(candidate)
        except ValueError:
            continue
        reject("personal-network", path, "literal IP address is forbidden")
    if MAC_RE.search(text) or UUID_RE.search(text) or FORBIDDEN_ID_LABEL.search(text):
        reject("personal-identifier", path, "raw device or personal identifier is forbidden")
    if FORBIDDEN_CLAIMS.search(text):
        reject("unverified-claim", path, "unverified latency or refresh claim")
    if FORBIDDEN_DIRECTION.search(text):
        reject("unverified-direction", path, "unverified casting direction")
    if FORBIDDEN_FAKE.search(text):
        reject("fake-media", path, "fabricated screenshot language")


def validate_media_manifest(document: Any, pack_dir: Path, pack_status: str,
                            source_sha: Optional[str], artifact_sha: Optional[str],
                            authority_rules: Optional[dict[str, Any]]) -> set[str]:
    top = exact_object(document, "$.mediaManifest", {
        "contract", "schemaVersion", "status", "listingId", "bundleId", "language",
        "castingDirection", "authorityFile", "sourceSha", "artifactSha256", "slots",
    })
    if top["contract"] != "superconnect.harmony-listing-media-manifest.v1" \
            or top["schemaVersion"] != 1 or top["listingId"] != "appgallery-harmony" \
            or top["bundleId"] != "com.superconnect.pad" or top["language"] != "zh-Hans" \
            or top["castingDirection"] != "mac-to-harmony" \
            or top["authorityFile"] != "media-spec-authority-v1.json" or top["status"] != pack_status:
        reject("media-contract", "$.mediaManifest", "media identity mismatch")
    slots = top["slots"]
    if not isinstance(slots, list) or len(slots) != 5:
        reject("media-slots", "$.mediaManifest.slots", "exactly five required scenario slots")
    slot_ids: set[str] = set()
    scenarios: set[str] = set()
    raw_hashes: set[str] = set()
    asset_files: set[str] = set()
    if pack_status == "TEMPLATE":
        if top["sourceSha"] is not None or top["artifactSha256"] is not None:
            reject("template-claims", "$.mediaManifest", "template hashes must be null")
    else:
        if top["sourceSha"] != source_sha or top["artifactSha256"] != artifact_sha:
            reject("media-binding", "$.mediaManifest", "top-level source or artifact drift")
        if authority_rules is None:
            blocked("media-authority-blocked", "$.mediaManifest.authorityFile", "exact rules remain BLOCKED")
    for index, slot in enumerate(slots):
        path = "$.mediaManifest.slots[%d]" % index
        slot = exact_object(slot, path, {
            "slotId", "assetType", "scenario", "language", "castingDirection", "orientation", "device",
            "captureIntent", "captureMethod", "captureProvenance", "file", "format", "widthPixels", "heightPixels",
            "sourceSha", "artifactSha256", "rawSha256", "status",
        })
        slot_id = text_value(slot["slotId"], path + ".slotId")
        scenario = text_value(slot["scenario"], path + ".scenario")
        if not re.fullmatch(r"[A-Za-z0-9-]+", slot_id) or scenario not in SCENARIOS:
            reject("media-slot", path, "invalid slot identity or scenario")
        slot_ids.add(slot_id)
        scenarios.add(scenario)
        if slot["assetType"] != "screenshot" or slot["language"] != "zh-Hans" \
                or slot["castingDirection"] != "mac-to-harmony":
            reject("media-slot", path, "slot language/direction/type drift")
        device = exact_object(slot["device"], path + ".device", {"class", "model", "os", "osVersion"})
        if device["os"] != "HarmonyOS":
            reject("media-device", path + ".device.os", "expected HarmonyOS")
        scan_truthfulness(text_value(slot["captureIntent"], path + ".captureIntent"),
                          path + ".captureIntent", allow_placeholders=pack_status == "TEMPLATE")
        if pack_status == "TEMPLATE":
            nullable = [slot["orientation"], device["class"], device["model"], device["osVersion"],
                        slot["captureMethod"], slot["captureProvenance"], slot["file"], slot["format"], slot["widthPixels"],
                        slot["heightPixels"], slot["sourceSha"], slot["artifactSha256"], slot["rawSha256"]]
            if slot["status"] != "TEMPLATE" or any(value is not None for value in nullable):
                reject("template-claims", path, "template slot contains screenshot evidence")
            continue
        if slot["status"] != "LOCAL_FILE" or slot["captureMethod"] != "physical-device-screenshot" \
                or slot["captureProvenance"] != "NOT_EXECUTED" \
                or slot["orientation"] not in ("PORTRAIT", "LANDSCAPE") \
                or device["class"] not in ("phone", "tablet"):
            reject("media-ready", path, "physical capture metadata incomplete")
        text_value(device["model"], path + ".device.model")
        text_value(device["osVersion"], path + ".device.osVersion")
        if slot["sourceSha"] != source_sha or slot["artifactSha256"] != artifact_sha:
            reject("media-binding", path, "slot source or artifact drift")
        raw_hash = text_value(slot["rawSha256"], path + ".rawSha256")
        if SHA256_RE.fullmatch(raw_hash) is None:
            reject("media-hash", path + ".rawSha256", "invalid SHA-256")
        fmt = slot["format"]
        if fmt != "PNG" or fmt not in authority_rules["allowedFormats"]:
            reject("media-format", path + ".format", "format not allowed by authority")
        filename = safe_filename(slot["file"], path + ".file")
        asset_files.add(filename)
        extension = "png"
        if filename != "%s-%s.%s" % (slot_id, raw_hash, extension):
            reject("media-content-address", path + ".file", "filename must bind slot and raw hash")
        detected_format, actual_hash, size, width, height = inspect_image(pack_dir / filename)
        if detected_format != fmt:
            reject("media-format", path + ".format", "declared and decoded formats differ")
        if actual_hash != raw_hash:
            reject("media-hash", path, "raw screenshot hash drift")
        if size > authority_rules["maximumBytes"]:
            reject("media-size", path, "screenshot exceeds official maximum")
        if [width, height] not in authority_rules["allowedDimensionsPixels"] \
                or slot["widthPixels"] != width or slot["heightPixels"] != height:
            reject("media-dimensions", path, "screenshot dimensions drift")
        raw_hashes.add(raw_hash)
    if len(slot_ids) != 5 or scenarios != SCENARIOS:
        reject("media-scenarios", "$.mediaManifest.slots", "slot or scenario duplication/drift")
    if pack_status == "OFFLINE_READY":
        if len(raw_hashes) != 5:
            reject("media-duplicate", "$.mediaManifest.slots", "each scenario needs a distinct capture")
        if not authority_rules["minimumCount"] <= 5 <= authority_rules["maximumCount"]:
            reject("media-count", "$.mediaManifest.slots", "count violates official authority")
    return asset_files
