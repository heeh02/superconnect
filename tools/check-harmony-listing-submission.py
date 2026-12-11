#!/usr/bin/env python3
"""Validate the offline HarmonyOS listing-material submission pack."""

from __future__ import annotations

import argparse
import ipaddress
import json
import re
import sys
import unicodedata
from pathlib import Path, PurePosixPath
from typing import Any, NoReturn, Optional
from urllib.parse import urlsplit

from harmony_listing_media import (
    MediaBlocked,
    MediaValidationError,
    PLACEHOLDERS,
    scan_truthfulness,
    validate_media_manifest,
)
from harmony_media_authority_receipt import (
    AuthorityReceiptError,
    validate_media_authority,
)


ROOT = Path(__file__).resolve().parent.parent
PACK_KIND = "superconnect.mac-harmony.harmony-listing-submission"
ROW_IDS = {"network", "ble", "screen-capture", "input", "asset", "retention-deletion"}
DECLARED_PERMISSIONS = {
    "ohos.permission.ACCESS_BLUETOOTH",
    "ohos.permission.CUSTOM_SCREEN_CAPTURE",
    "ohos.permission.GET_NETWORK_INFO",
    "ohos.permission.GET_WIFI_INFO",
    "ohos.permission.INTERNET",
    "ohos.permission.KEEP_BACKGROUND_RUNNING",
}
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
SOURCE_RE = re.compile(r"^[0-9a-f]{40}$")
VERSION_RE = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+(?:[-+][A-Za-z0-9.-]+)?$")
PERMISSION_RE = re.compile(r"ohos\.permission\.[A-Z_]+")
DOMAIN_RE = re.compile(
    r"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?"
    r"(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$"
)
RESERVED_HOSTS = {"localhost", "example.com", "example.org", "example.net"}
SECRET_TOKEN_RE = re.compile(r"(?:gh[pousr]_|github_pat_|xox[baprs]-|sk_(?:live|test)_)", re.I)
RETIRED_TIER_RE = re.compile(r"\b(?:Free|VIP)\b|免费版", re.I)
POSITIVE_ENTITLEMENT_RE = re.compile(
    r"自\s*动\s*续\s*费|(?:支持|提供|启用|开启).{0,12}(?:订阅|免费试用)"
)
PREMATURE_PURCHASE_RE = re.compile(
    r"(?:新购买|新购)(?:已经|现已|已|现|现在)?(?:开放|可用|可购买)"
    r"|(?:立即|当前|现在|现已)(?:开放|可以|可)?购买"
    r"|(?:AppGallery|商店)\s*购买(?:已经|现已|已|现|现在)?(?:开放|可用|可购买)"
)
LEGACY_CURRENT_PRICE_RE = re.compile(
    r"(?:CNY\s*(?:6(?:\.00)?|66(?:\.00)?)|¥(?:6|66)|(?:6|66)(?:\.00)?\s*元)"
    r"(?![0-9.])"
)
CURRENT_PLANNED_PRICES = {
    "CNY28.00", "CNY68.00", "¥28", "¥68", "28元", "28.00元", "68元", "68.00元",
}


class ListingError(Exception):
    def __init__(self, code: str, path: str, detail: str) -> None:
        super().__init__(detail)
        self.code = code
        self.path = path
        self.detail = detail


class ListingBlocked(ListingError):
    pass


def reject(code: str, path: str, detail: str) -> NoReturn:
    raise ListingError(code, path, detail)


def blocked(code: str, path: str, detail: str) -> NoReturn:
    raise ListingBlocked(code, path, detail)


def load_json(path: Path) -> Any:
    def unique(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
        value: dict[str, Any] = {}
        for key, item in pairs:
            if key in value:
                reject("duplicate-key", str(path), "duplicate JSON key: " + key)
            value[key] = item
        return value

    try:
        with path.open("r", encoding="utf-8") as source:
            return json.load(source, object_pairs_hook=unique)
    except ListingError:
        raise
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        reject("json", str(path), str(error))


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


def string_list(value: Any, path: str) -> list[str]:
    if not isinstance(value, list) or not value:
        reject("type", path, "expected non-empty string array")
    result = [text_value(item, "%s[%d]" % (path, index)) for index, item in enumerate(value)]
    if len(result) != len(set(result)):
        reject("duplicate", path, "duplicate values")
    return result


def safe_filename(value: Any, path: str) -> str:
    name = text_value(value, path)
    candidate = PurePosixPath(name)
    if candidate.is_absolute() or len(candidate.parts) != 1 or candidate.name != name:
        reject("filename", path, "expected one normalized relative filename")
    return name


def repository_file(root: Path, value: Any, path: str) -> Path:
    raw = text_value(value, path)
    relative = PurePosixPath(raw)
    if relative.is_absolute() or ".." in relative.parts or "." in relative.parts:
        reject("source-path", path, "unsafe repository-relative path")
    candidate = root.joinpath(*relative.parts)
    if candidate.is_symlink() or not candidate.is_file():
        reject("source-file", path, "missing or symlink source")
    try:
        candidate.resolve().relative_to(root.resolve())
    except (OSError, ValueError):
        reject("source-path", path, "source escapes repository")
    return candidate


def pack_file(pack_dir: Path, value: Any, path: str) -> Path:
    name = safe_filename(value, path)
    candidate = pack_dir / name
    if candidate.is_symlink() or not candidate.is_file():
        reject("pack-file", path, "missing or symlink pack file")
    return candidate


def https_url(value: Any, path: str, *, huawei_only: bool = False) -> str:
    raw = text_value(value, path)
    try:
        parsed = urlsplit(raw)
        port = parsed.port
    except ValueError as error:
        reject("url", path, str(error))
    original_host = parsed.hostname or ""
    host = original_host.lower().rstrip(".")
    if parsed.scheme != "https" or not host or parsed.username is not None or parsed.password is not None:
        reject("https", path, "expected credential-free HTTPS URL")
    if (port not in (None, 443) or parsed.query or parsed.fragment or "%" in parsed.path or
            "\\" in parsed.path or SECRET_TOKEN_RE.search(raw) or
            host in RESERVED_HOSTS or any(host.endswith("." + item) for item in RESERVED_HOSTS) or
            host.endswith((".invalid", ".test", ".localhost"))):
        reject("url", path, "non-public or mutable URL")
    try:
        ipaddress.ip_address(host)
    except ValueError:
        labels = host.split(".")
        numeric_alias = all(re.fullmatch(r"(?:[0-9]+|0x[0-9a-f]+)", label, re.I)
                            for label in labels)
        if (original_host != host or DOMAIN_RE.fullmatch(host) is None or numeric_alias or
                not re.search(r"[a-z]", labels[-1])):
            reject("url", path, "non-canonical or numeric-alias host is forbidden")
    else:
        reject("url", path, "IP-literal URL is forbidden")
    if huawei_only and host != "developer.huawei.com":
        reject("authority-domain", path, "media authority must be developer.huawei.com")
    return raw


def validate_authority(
    document: Any,
    *,
    authority_path: Path | None = None,
    receipt_document: Any = None,
    pack_dir: Path | None = None,
) -> Optional[dict[str, Any]]:
    try:
        return validate_media_authority(
            document,
            authority_path=authority_path,
            receipt=receipt_document,
            pack_dir=pack_dir,
        )
    except AuthorityReceiptError as error:
        if error.code == "authority-external-review-required":
            blocked(error.code, "$.mediaAuthority",
                    "numeric media rules require an independently reviewed official snapshot receipt")
        reject(error.code, "$.mediaAuthority", "media authority or receipt is invalid")


def validate_worksheet(document: Any, repository_root: Path, pack_status: str, source_sha: Optional[str]) -> None:
    top = exact_object(document, "$.permissionsPrivacyWorksheet", {
        "contract", "schemaVersion", "status", "evidenceScope", "bundleId", "sourceSha",
        "moduleProfile", "backupProfile", "declaredPermissions", "rows",
    })
    if top["contract"] != "superconnect.harmony-permissions-privacy-worksheet.v1" \
            or top["schemaVersion"] != 1 or top["status"] != pack_status \
            or top["evidenceScope"] != "repository-source-only" or top["bundleId"] != "com.superconnect.pad":
        reject("worksheet-contract", "$.permissionsPrivacyWorksheet", "worksheet identity mismatch")
    if pack_status == "TEMPLATE":
        if top["sourceSha"] is not None:
            reject("template-claims", "$.permissionsPrivacyWorksheet.sourceSha", "template source SHA must be null")
    elif top["sourceSha"] != source_sha:
        reject("worksheet-binding", "$.permissionsPrivacyWorksheet.sourceSha", "source SHA drift")
    declared = set(string_list(top["declaredPermissions"], "$.permissionsPrivacyWorksheet.declaredPermissions"))
    if declared != DECLARED_PERMISSIONS:
        reject("permissions-drift", "$.permissionsPrivacyWorksheet.declaredPermissions", "declared permission set drift")
    module = repository_file(repository_root, top["moduleProfile"], "$.permissionsPrivacyWorksheet.moduleProfile")
    actual_permissions = set(PERMISSION_RE.findall(module.read_text(encoding="utf-8")))
    if actual_permissions != declared:
        reject("permissions-source-drift", "$.permissionsPrivacyWorksheet.moduleProfile", "module permission set differs")
    backup = repository_file(repository_root, top["backupProfile"], "$.permissionsPrivacyWorksheet.backupProfile")
    if load_json(backup) != {"allowToBackupRestore": False}:
        reject("backup-policy", "$.permissionsPrivacyWorksheet.backupProfile", "backup must remain disabled")
    rows = top["rows"]
    if not isinstance(rows, list) or len(rows) != len(ROW_IDS):
        reject("worksheet-rows", "$.permissionsPrivacyWorksheet.rows", "six rows required")
    ids: set[str] = set()
    expected_permissions = {
        "network": {"ohos.permission.GET_NETWORK_INFO", "ohos.permission.GET_WIFI_INFO", "ohos.permission.INTERNET"},
        "ble": {"ohos.permission.ACCESS_BLUETOOTH"},
        "screen-capture": {"ohos.permission.CUSTOM_SCREEN_CAPTURE", "ohos.permission.KEEP_BACKGROUND_RUNNING"},
        "input": set(), "asset": set(), "retention-deletion": set(),
    }
    expected_optional = {
        "network": False, "ble": True, "screen-capture": True,
        "input": True, "asset": False, "retention-deletion": False,
    }
    for index, row in enumerate(rows):
        row_path = "$.permissionsPrivacyWorksheet.rows[%d]" % index
        row = exact_object(row, row_path, {
            "id", "kind", "permissionNames", "purpose", "optional", "userControl", "dataCategories",
            "transmission", "retention", "deletion", "sourceBindings",
        })
        row_id = text_value(row["id"], row_path + ".id")
        ids.add(row_id)
        permission_names = set(string_list(row["permissionNames"], row_path + ".permissionNames")) \
            if row["permissionNames"] else set()
        if row_id not in ROW_IDS or permission_names != expected_permissions[row_id] \
                or row["optional"] is not expected_optional[row_id]:
            reject("worksheet-row", row_path, "row policy drift")
        for key in ("kind", "purpose", "userControl", "transmission", "retention", "deletion"):
            text_value(row[key], row_path + "." + key)
        string_list(row["dataCategories"], row_path + ".dataCategories")
        bindings = row["sourceBindings"]
        if not isinstance(bindings, list) or not bindings:
            reject("source-bindings", row_path + ".sourceBindings", "source bindings required")
        for binding_index, binding in enumerate(bindings):
            binding_path = "%s.sourceBindings[%d]" % (row_path, binding_index)
            binding = exact_object(binding, binding_path, {"path", "anchors"})
            source = repository_file(repository_root, binding["path"], binding_path + ".path")
            body = source.read_text(encoding="utf-8")
            for anchor in string_list(binding["anchors"], binding_path + ".anchors"):
                if anchor not in body:
                    reject("source-anchor", binding_path + ".anchors", "missing anchor: " + anchor)
    if ids != ROW_IDS:
        reject("worksheet-rows", "$.permissionsPrivacyWorksheet.rows", "row ids drift")


def validate_review_notes(binding_document: Any, notes: str, pack_status: str,
                          source_sha: Optional[str], artifact_sha: Optional[str]) -> None:
    top = exact_object(binding_document, "$.reviewNotesBinding", {
        "contract", "schemaVersion", "status", "notesPath", "sourceSha", "artifactSha256",
        "companion", "publicUrls", "requiredProcedures",
    })
    if top["contract"] != "superconnect.harmony-review-notes-binding.v1" or top["schemaVersion"] != 1 \
            or top["status"] != pack_status or top["notesPath"] != "harmony/store/review-notes-zh-Hans.md":
        reject("review-contract", "$.reviewNotesBinding", "review binding mismatch")
    companion = exact_object(top["companion"], "$.reviewNotesBinding.companion", {"downloadUrl", "version", "sha256"})
    urls = exact_object(top["publicUrls"], "$.reviewNotesBinding.publicUrls", {"privacy", "support"})
    procedures = top["requiredProcedures"]
    expected = {
        "permissions": "## 权限说明", "wifi-pairing": "## Wi-Fi 配对步骤",
        "disconnect-local-exit": "## 断开与本地退出",
    }
    if not isinstance(procedures, list) or len(procedures) != len(expected):
        reject("review-procedures", "$.reviewNotesBinding.requiredProcedures", "required procedures missing")
    observed: dict[str, str] = {}
    for index, procedure in enumerate(procedures):
        procedure = exact_object(procedure, "$.reviewNotesBinding.requiredProcedures[%d]" % index, {"id", "heading"})
        observed[procedure["id"]] = procedure["heading"]
    if observed != expected:
        reject("review-procedures", "$.reviewNotesBinding.requiredProcedures", "procedure ids or headings drift")
    for heading in ["## 发布证据绑定", "## 产品与能力边界", *expected.values()]:
        if notes.count(heading) != 1:
            reject("review-heading", top["notesPath"], "missing or duplicate heading: " + heading)
    normalized_notes = unicodedata.normalize("NFKC", notes)
    if LEGACY_CURRENT_PRICE_RE.search(normalized_notes):
        reject("review-commercial-legacy-price", top["notesPath"],
               "historical CNY 6/66 must not be presented as the current Store price")
    if PREMATURE_PURCHASE_RE.search(normalized_notes):
        reject("review-commercial-premature-purchase", top["notesPath"],
               "unverified AppGallery products must not be presented as purchasable")
    required_current_boundary = (
        "CNY 28.00", "CNY 68.00", "一次性", "目标价格", "尚未取得独立核验", "新购买保持关闭",
        "历史购买", "没有免费投屏档", "Mac source → HarmonyOS receiver",
    )
    if any(token not in notes for token in required_current_boundary):
        reject("review-semantics", top["notesPath"],
               "28/68 planned-and-unverified or one-way product boundary missing")
    prices = re.findall(
        r"(?:CNY\s*|¥)\d+(?:\.\d+)?|\d+(?:\.\d+)?\s*元", normalized_notes
    )
    if (RETIRED_TIER_RE.search(normalized_notes) or POSITIVE_ENTITLEMENT_RE.search(normalized_notes)
            or any(re.sub(r"\s+", "", price) not in CURRENT_PLANNED_PRICES
                   for price in prices)):
        reject("review-commercial-contradiction", top["notesPath"], "retired tier or price claim")
    if pack_status == "TEMPLATE":
        if any(value is not None for value in [top["sourceSha"], top["artifactSha256"], *companion.values(), *urls.values()]):
            reject("template-claims", "$.reviewNotesBinding", "template review binding contains evidence")
        for placeholder in PLACEHOLDERS:
            if notes.count(placeholder) != 1:
                reject("review-placeholder", top["notesPath"], "missing or duplicate placeholder: " + placeholder)
        scan_truthfulness(notes, top["notesPath"], allow_placeholders=True)
        return
    if top["sourceSha"] != source_sha or top["artifactSha256"] != artifact_sha:
        reject("review-binding", "$.reviewNotesBinding", "source or artifact drift")
    https_url(companion["downloadUrl"], "$.reviewNotesBinding.companion.downloadUrl")
    https_url(urls["privacy"], "$.reviewNotesBinding.publicUrls.privacy")
    https_url(urls["support"], "$.reviewNotesBinding.publicUrls.support")
    if VERSION_RE.fullmatch(text_value(companion["version"], "$.reviewNotesBinding.companion.version")) is None \
            or SHA256_RE.fullmatch(text_value(companion["sha256"], "$.reviewNotesBinding.companion.sha256")) is None:
        reject("companion-binding", "$.reviewNotesBinding.companion", "version or SHA-256 invalid")
    for value in [source_sha, artifact_sha, *companion.values(), *urls.values()]:
        if str(value) not in notes:
            reject("review-binding", top["notesPath"], "bound value missing from review notes")
    scan_truthfulness(notes, top["notesPath"], allow_placeholders=False)


def verify_submission(
    pack_path: Path,
    *,
    repository_root: Path = ROOT,
    expected_source_sha: Optional[str] = None,
    expected_artifact_sha256: Optional[str] = None,
    require_offline_ready: bool = False,
    require_ready: bool = False,
) -> str:
    if pack_path.is_symlink() or not pack_path.is_file():
        reject("pack", "$", "pack must be a non-symlink regular file")
    top = exact_object(load_json(pack_path), "$", {
        "$schema", "schemaVersion", "kind", "status", "source", "artifact", "files", "readiness",
    })
    if top["$schema"] != "schema-v1.json" or top["schemaVersion"] != 1 or top["kind"] != PACK_KIND \
            or top["status"] not in ("TEMPLATE", "OFFLINE_READY"):
        reject("pack-contract", "$", "pack identity mismatch")
    status = top["status"]
    if require_ready:
        reject("external-evidence-required", "$.status",
               "this offline checker cannot establish signed-device or Store readiness")
    source = exact_object(top["source"], "$.source", {"gitSha", "evidenceStatus"})
    artifact = exact_object(top["artifact"], "$.artifact", {"sha256", "evidenceStatus"})
    files = exact_object(top["files"], "$.files", {
        "mediaAuthority", "mediaAuthorityReceipt", "mediaManifest",
        "permissionsPrivacyWorksheet", "reviewNotesBinding", "reviewNotes",
    })
    expected_files = {
        "mediaAuthority": "media-spec-authority-v1.json",
        "mediaAuthorityReceipt": "media-spec-authority-receipt-v1.json",
        "mediaManifest": "media-manifest-v1.template.json",
        "permissionsPrivacyWorksheet": "permissions-privacy-worksheet-v1.json",
        "reviewNotesBinding": "review-notes-binding-v1.template.json",
        "reviewNotes": "harmony/store/review-notes-zh-Hans.md",
    }
    if files != expected_files:
        reject("pack-files", "$.files", "canonical file set drift")
    readiness = exact_object(top["readiness"], "$.readiness", {
        "scope", "mediaFiles", "captureProvenance", "signedDeviceEvidence", "storeSubmission",
    })
    if readiness["scope"] != "offline-listing-materials" or readiness["signedDeviceEvidence"] != "NOT_EXECUTED" \
            or readiness["storeSubmission"] != "NOT_EXECUTED" \
            or readiness["captureProvenance"] != "NOT_EXECUTED":
        reject("readiness-claim", "$.readiness", "offline pack cannot claim device or store execution")
    source_sha: Optional[str] = source["gitSha"]
    artifact_sha: Optional[str] = artifact["sha256"]
    if status == "TEMPLATE":
        if (source_sha is not None or artifact_sha is not None or
                source["evidenceStatus"] != "NOT_EXECUTED" or
                artifact["evidenceStatus"] != "NOT_EXECUTED" or
                readiness["mediaFiles"] != "NOT_EXECUTED"):
            reject("template-claims", "$", "template contains release evidence")
    else:
        if not isinstance(source_sha, str) or SOURCE_RE.fullmatch(source_sha) is None \
                or not isinstance(artifact_sha, str) or SHA256_RE.fullmatch(artifact_sha) is None:
            reject("offline-ready-evidence", "$", "OFFLINE_READY requires source and artifact hashes")
        if readiness["mediaFiles"] != "LOCAL_COMPLETE":
            reject("offline-ready-evidence", "$.readiness.mediaFiles",
                   "OFFLINE_READY requires locally complete media files")
        if source["evidenceStatus"] != "DECLARED" or artifact["evidenceStatus"] != "DECLARED":
            reject("offline-ready-evidence", "$", "offline hashes remain declared, not verified")
        if expected_source_sha is None or SOURCE_RE.fullmatch(expected_source_sha) is None:
            reject("source-pin", "$.source.gitSha", "external source SHA pin required")
        if expected_artifact_sha256 is None or SHA256_RE.fullmatch(expected_artifact_sha256) is None:
            reject("artifact-pin", "$.artifact.sha256", "external artifact SHA-256 pin required")
        if source_sha != expected_source_sha:
            reject("source-drift", "$.source.gitSha", "source differs from external pin")
        if artifact_sha != expected_artifact_sha256:
            reject("artifact-drift", "$.artifact.sha256", "artifact differs from external pin")
    pack_dir = pack_path.parent
    authority_path = pack_file(pack_dir, files["mediaAuthority"], "$.files.mediaAuthority")
    receipt_path = pack_file(
        pack_dir, files["mediaAuthorityReceipt"], "$.files.mediaAuthorityReceipt"
    )
    authority = validate_authority(
        load_json(authority_path),
        authority_path=authority_path,
        receipt_document=load_json(receipt_path),
        pack_dir=pack_dir,
    )
    authority_evidence_files = set(authority.pop("_evidenceFiles", [])) if authority else set()
    if status == "OFFLINE_READY" and authority is None:
        blocked("media-authority-blocked", "$.files.mediaAuthority", "official exact media rules remain BLOCKED")
    media_files = validate_media_manifest(
        load_json(pack_file(pack_dir, files["mediaManifest"], "$.files.mediaManifest")),
        pack_dir, status, source_sha, artifact_sha, authority,
    )
    validate_worksheet(
        load_json(pack_file(pack_dir, files["permissionsPrivacyWorksheet"], "$.files.permissionsPrivacyWorksheet")),
        repository_root, status, source_sha,
    )
    binding = load_json(pack_file(pack_dir, files["reviewNotesBinding"], "$.files.reviewNotesBinding"))
    notes_path = repository_file(repository_root, files["reviewNotes"], "$.files.reviewNotes")
    notes = notes_path.read_text(encoding="utf-8")
    validate_review_notes(binding, notes, status, source_sha, artifact_sha)
    if status == "OFFLINE_READY":
        expected_pack_files = {
            pack_path.name,
            files["mediaAuthority"],
            files["mediaAuthorityReceipt"],
            files["mediaManifest"],
            files["permissionsPrivacyWorksheet"],
            files["reviewNotesBinding"],
            *media_files,
            *authority_evidence_files,
        }
        actual_pack_files: set[str] = set()
        for entry in pack_dir.iterdir():
            if entry.is_symlink() or not entry.is_file():
                reject("pack-exact-set", str(entry), "only non-symlink regular files are allowed")
            actual_pack_files.add(entry.name)
        if actual_pack_files != expected_pack_files:
            reject("pack-exact-set", "$", "offline pack directory contains missing or extra files")
    if require_offline_ready and status != "OFFLINE_READY":
        blocked("not-offline-ready", "$.status", "OFFLINE_READY Harmony listing pack required")
    return status


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--pack", required=True, type=Path)
    parser.add_argument("--repository-root", type=Path, default=ROOT)
    parser.add_argument("--expected-source-sha")
    parser.add_argument("--expected-artifact-sha256")
    readiness = parser.add_mutually_exclusive_group()
    readiness.add_argument("--require-offline-ready", action="store_true")
    readiness.add_argument("--require-ready", action="store_true")
    args = parser.parse_args()
    try:
        status = verify_submission(
            args.pack,
            repository_root=args.repository_root,
            expected_source_sha=args.expected_source_sha,
            expected_artifact_sha256=args.expected_artifact_sha256,
            require_offline_ready=args.require_offline_ready,
            require_ready=args.require_ready,
        )
    except (ListingBlocked, MediaBlocked) as error:
        print("harmony_listing_submission_blocked:%s:%s" % (error.code, error.path), file=sys.stderr)
        return 75
    except (ListingError, MediaValidationError) as error:
        print("harmony_listing_submission_invalid:%s:%s" % (error.code, error.path), file=sys.stderr)
        return 1
    print("harmony_listing_submission_ok status=%s" % status)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
