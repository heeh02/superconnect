#!/usr/bin/env python3
"""Deterministic offline public legal/support pack generation and validation."""

from __future__ import annotations

import hashlib
import html.parser
import json
import os
import posixpath
import re
import shutil
import tempfile
import unicodedata
from pathlib import Path, PurePosixPath
from typing import Any, NoReturn
from urllib.parse import urlsplit

from privacy_support_content import (
    CANONICAL_FIELDS,
    COMMERCIAL_SENTENCE,
    CONTENT_FILES,
    CONTRACT,
    CONTRADICTORY_COPY,
    EXPECTED_DIRS,
    FOSS_PREVIEW_LINKS,
    GENERATOR,
    REQUIRED_TEXT,
    RETIRED_COPY,
    SOURCE_FILES,
)
from privacy_support_publication import (
    BASE_PLACEHOLDER,
    EMAIL_PLACEHOLDER,
    LICENSE_PLACEHOLDER,
    PLACEHOLDERS,
    PublicationInputError,
    normalize_base_url as _normalize_base_url,
    normalize_support_email as _normalize_support_email,
    normalize_license_origin as _normalize_license_origin,
    publication_fields,
    publication_manifest,
)


ROOT = Path(__file__).resolve().parents[1]
TEMPLATE_ROOT = ROOT / "release/submission/mac-harmony/privacy-support/template"
MANIFEST_NAME = "site-manifest.json"
SHA256 = re.compile(r"^[0-9a-f]{64}$")
SECRET_MARKERS = (
    b"-----begin private key", b"-----begin rsa private key",
    b"-----begin ec private key", b"aws_secret_access_key", b"client_secret",
    b"authorization: bearer", b"password=", b"xoxb-", b"ghp_",
)


class PackError(Exception):
    def __init__(self, code: str) -> None:
        super().__init__(code)
        self.code = code


def fail(code: str) -> NoReturn:
    raise PackError(code)


def normalize_base_url(value: str) -> str:
    try:
        return _normalize_base_url(value)
    except PublicationInputError as error:
        fail(error.code)


def normalize_support_email(value: str) -> str:
    try:
        return _normalize_support_email(value)
    except PublicationInputError as error:
        fail(error.code)


def normalize_license_origin(value: str) -> str:
    try:
        return _normalize_license_origin(value)
    except PublicationInputError as error:
        fail(error.code)


def _sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _read_text(path: Path, code: str) -> tuple[bytes, str]:
    try:
        raw = path.read_bytes()
        text = raw.decode("utf-8")
    except (OSError, UnicodeError):
        fail(code + ":utf8")
    if raw.startswith(b"\xef\xbb\xbf") or b"\r" in raw or not raw.endswith(b"\n"):
        fail(code + ":canonical-text")
    return raw, text


def _load_json(path: Path) -> dict[str, Any]:
    def pairs(values: list[tuple[str, Any]]) -> dict[str, Any]:
        result: dict[str, Any] = {}
        for key, value in values:
            if key in result:
                fail("manifest:duplicate-key:" + key)
            result[key] = value
        return result

    try:
        value = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=pairs)
    except PackError:
        raise
    except (OSError, UnicodeError, json.JSONDecodeError):
        fail("manifest:json")
    if not isinstance(value, dict):
        fail("manifest:root")
    return value


def _keys(value: Any, expected: set[str], code: str) -> dict[str, Any]:
    if not isinstance(value, dict) or set(value) != expected:
        fail(code + ":fields")
    return value


def _text(value: Any, code: str) -> str:
    if not isinstance(value, str) or not value or value.strip() != value:
        fail(code)
    return value


def content_set_sha256(entries: list[dict[str, Any]]) -> str:
    digest = hashlib.sha256(b"superconnect-privacy-support-content-v3\0")
    for entry in sorted(entries, key=lambda item: item["path"]):
        digest.update(entry["path"].encode("utf-8") + b"\0")
        digest.update(entry["sha256"].encode("ascii") + b"\n")
    return digest.hexdigest()


def build_manifest(status: str, pack: Path, base_url: str | None,
                   support_email: str | None, license_origin: str | None = None,
                   source_root: Path = ROOT) -> dict[str, Any]:
    if status not in {"TEMPLATE", "OFFLINE_READY"}:
        fail("status")
    if status == "OFFLINE_READY":
        if base_url is None or support_email is None or license_origin is None:
            fail("ready-inputs")
        base = normalize_base_url(base_url)
        email = normalize_support_email(support_email)
        license_service = normalize_license_origin(license_origin)
    else:
        if base_url is not None or support_email is not None or license_origin is not None:
            fail("template-inputs")
        base, email, license_service = BASE_PLACEHOLDER, EMAIL_PLACEHOLDER, LICENSE_PLACEHOLDER
    files: list[dict[str, Any]] = []
    for relative, media_type in sorted(CONTENT_FILES.items()):
        raw = (pack / relative).read_bytes()
        files.append({"bytes": len(raw), "mediaType": media_type,
                      "path": relative, "sha256": _sha256(raw)})
    sources = []
    for relative in SOURCE_FILES:
        raw = (source_root / relative).read_bytes()
        sources.append({"bytes": len(raw), "path": relative, "sha256": _sha256(raw)})
    return {
        "contentSetSha256": content_set_sha256(files),
        "contract": CONTRACT,
        "files": files,
        "generator": GENERATOR,
        "publication": publication_manifest(base, email, license_service),
        "readiness": {
            "emailResponse": "NOT_EXECUTED",
            "publicReachability": "NOT_EXECUTED",
            "scope": "offline-static-content",
        },
        "scope": {
            "acquisitionModel": "zero-capability-acquisition-shell",
            "companionPlatform": "macos", "companionSalesModel": "licensed-companion",
            "currency": "CNY", "storefrontPlatform": "harmonyos",
            "offerPrices": [
                {"id": "supporter-6", "priceMinor": 2800},
                {"id": "all-device-66", "priceMinor": 6800},
            ],
            "externalService": {"id": "custom-request-666", "priceMinor": 66600},
            "productEdition": "standard",
            "releasePath": "macos-source-to-harmonyos-sink",
            "runtimeGrants": ["supporter", "all-device"],
        },
        "sources": sources,
        "status": status,
    }


class _PageParser(html.parser.HTMLParser):
    forbidden = {"base", "button", "canvas", "embed", "form", "iframe", "img", "input",
                 "object", "script", "source", "style", "video", "audio"}

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.error: str | None = None
        self.langs: list[str] = []
        self.charsets: list[str] = []
        self.canonicals: list[str] = []
        self.references: list[str] = []
        self.mailto: list[str] = []
        self.text_parts: list[str] = []
        self.starts: dict[str, int] = {}
        self.ends: dict[str, int] = {}
        self.ids: set[str] = set()

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        lowered = tag.lower()
        self.starts[lowered] = self.starts.get(lowered, 0) + 1
        if lowered in self.forbidden:
            self.error = "html:forbidden-tag:" + lowered
        names = [name.lower() for name, _value in attrs]
        unsafe = {"action", "background", "formaction", "ping", "poster", "srcset", "style"}
        if (len(names) != len(set(names)) or any(name.startswith("on") for name in names) or
                any(name in unsafe for name in names)):
            self.error = "html:unsafe-attribute"
        values = {name.lower(): value or "" for name, value in attrs}
        if values.get("id"):
            if values["id"] in self.ids:
                self.error = "html:duplicate-id"
            self.ids.add(values["id"])
        if lowered == "html":
            self.langs.append(values.get("lang", ""))
        if lowered == "meta":
            if "http-equiv" in values:
                self.error = "html:http-equiv"
            if "charset" in values:
                self.charsets.append(values["charset"].lower())
        if lowered == "link":
            rel = values.get("rel", "").lower()
            href = values.get("href", "")
            if rel == "canonical":
                self.canonicals.append(href)
            elif rel in {"stylesheet", "icon"}:
                self.references.append(href)
            else:
                self.error = "html:link-rel"
        elif "href" in values:
            href = values["href"]
            if href.startswith("mailto:"):
                self.mailto.append(href[7:])
            else:
                self.references.append(href)
        if "src" in values:
            self.references.append(values["src"])

    def handle_data(self, data: str) -> None:
        self.text_parts.append(data)

    def handle_endtag(self, tag: str) -> None:
        lowered = tag.lower()
        self.ends[lowered] = self.ends.get(lowered, 0) + 1


def _validate_page(relative: str, body: str, publication: dict[str, Any],
                   status: str, allowed: set[str]) -> None:
    if not body.startswith("<!doctype html>\n"):
        fail(relative + ":doctype")
    parser = _PageParser()
    try:
        parser.feed(body)
        parser.close()
    except Exception:
        fail(relative + ":html")
    if parser.error is not None:
        fail(relative + ":" + parser.error)
    if parser.langs != ["zh-Hans"] or parser.charsets != ["utf-8"]:
        fail(relative + ":language-charset")
    if any(parser.starts.get(tag) != 1 or parser.ends.get(tag) != 1
           for tag in ("html", "head", "body")):
        fail(relative + ":document-structure")
    expected_canonical = publication[CANONICAL_FIELDS[relative]]
    if parser.canonicals != [expected_canonical]:
        fail(relative + ":canonical")
    expected_email = publication["supportEmail"]
    if parser.mailto != [expected_email]:
        fail(relative + ":mailto")
    for reference in parser.references:
        parsed = urlsplit(reference)
        if reference.startswith("#"):
            if reference[1:] not in parser.ids:
                fail(relative + ":fragment-target")
            continue
        expected_delete = publication["licenseServiceOrigin"] + "/account/delete"
        if reference == expected_delete and relative == "account/delete/index.html":
            continue
        if reference in FOSS_PREVIEW_LINKS.get(relative, ()):
            continue
        if parsed.scheme or parsed.netloc or reference.startswith(("/", "#")):
            fail(relative + ":external-reference")
        target = posixpath.normpath(posixpath.join(posixpath.dirname(relative), parsed.path))
        if parsed.query or parsed.fragment or target.startswith("../"):
            fail(relative + ":reference")
        if reference.endswith("/"):
            target = posixpath.join(target, "index.html")
        if target not in allowed:
            fail(relative + ":reference-closure")
    page_text = " ".join(" ".join(parser.text_parts).split())
    for token in REQUIRED_TEXT[relative]:
        if token not in page_text:
            fail(relative + ":semantic:" + token)
    for pattern in RETIRED_COPY:
        if re.search(pattern, page_text, re.IGNORECASE):
            fail(relative + ":retired-tier")
    commercial_additions = unicodedata.normalize(
        "NFKC", page_text.replace(COMMERCIAL_SENTENCE, "")
    )
    if CONTRADICTORY_COPY.search(commercial_additions):
        fail(relative + ":commercial-contradiction")
    if "无需登录" not in page_text or "跟踪脚本" not in page_text:
        fail(relative + ":public-no-tracking")
    if status == "OFFLINE_READY" and any(marker in body for marker in PLACEHOLDERS):
        fail(relative + ":placeholder")


def validate_pack(pack: Path, require_offline_ready: bool = False,
                  source_root: Path = ROOT) -> dict[str, Any]:
    if pack.is_symlink() or not pack.is_dir():
        fail("pack-root")
    pack = pack.resolve()
    expected_files = set(CONTENT_FILES) | {MANIFEST_NAME}
    expected_dirs = EXPECTED_DIRS
    actual_files: set[str] = set()
    actual_dirs: set[str] = set()
    for entry in pack.rglob("*"):
        if entry.is_symlink():
            fail("pack-symlink")
        relative = entry.relative_to(pack).as_posix()
        if entry.is_dir():
            actual_dirs.add(relative)
        elif entry.is_file():
            actual_files.add(relative)
        else:
            fail("pack-special-file")
    if actual_files != expected_files or actual_dirs != expected_dirs:
        fail("pack-exact-set")
    manifest = _load_json(pack / MANIFEST_NAME)
    _keys(manifest, {"contentSetSha256", "contract", "files", "generator", "publication",
                     "readiness", "scope", "sources", "status"}, "manifest")
    if manifest["contract"] != CONTRACT or manifest["status"] not in {"TEMPLATE", "OFFLINE_READY"}:
        fail("manifest:contract-status")
    status = manifest["status"]
    if manifest["generator"] != GENERATOR:
        fail("manifest:generator")
    if require_offline_ready and status != "OFFLINE_READY":
        fail("manifest:not-offline-ready")
    publication = _keys(manifest["publication"], publication_fields(), "publication")
    readiness = _keys(manifest["readiness"],
                      {"emailResponse", "publicReachability", "scope"}, "readiness")
    if readiness != {"emailResponse": "NOT_EXECUTED", "publicReachability": "NOT_EXECUTED",
                     "scope": "offline-static-content"}:
        fail("readiness")
    if status == "TEMPLATE":
        if publication != publication_manifest(
            BASE_PLACEHOLDER, EMAIL_PLACEHOLDER, LICENSE_PLACEHOLDER
        ):
            fail("publication:template")
    else:
        base = normalize_base_url(publication["baseUrl"])
        email = normalize_support_email(publication["supportEmail"])
        license_service = normalize_license_origin(publication["licenseServiceOrigin"])
        if publication != publication_manifest(base, email, license_service):
            fail("publication:ready")
    scope = _keys(manifest["scope"], {"acquisitionModel", "companionPlatform",
                  "companionSalesModel", "currency", "storefrontPlatform", "offerPrices",
                  "externalService", "productEdition", "releasePath", "runtimeGrants"}, "scope")
    expected_scope = {
        "acquisitionModel": "zero-capability-acquisition-shell",
        "companionPlatform": "macos", "companionSalesModel": "licensed-companion",
        "currency": "CNY", "storefrontPlatform": "harmonyos",
        "offerPrices": [
            {"id": "supporter-6", "priceMinor": 2800},
            {"id": "all-device-66", "priceMinor": 6800},
        ],
        "externalService": {"id": "custom-request-666", "priceMinor": 66600},
        "productEdition": "standard", "releasePath": "macos-source-to-harmonyos-sink",
        "runtimeGrants": ["supporter", "all-device"],
    }
    if scope != expected_scope:
        fail("scope")
    actual_entries: list[dict[str, Any]] = []
    files = manifest["files"]
    if not isinstance(files, list) or len(files) != len(CONTENT_FILES):
        fail("files")
    for relative, media_type in sorted(CONTENT_FILES.items()):
        raw, body = _read_text(pack / relative, relative)
        if any(marker in raw.lower() for marker in SECRET_MARKERS):
            fail(relative + ":secret-marker")
        if status == "OFFLINE_READY" and any(marker in body for marker in PLACEHOLDERS):
            fail(relative + ":placeholder")
        entry = {"bytes": len(raw), "mediaType": media_type,
                 "path": relative, "sha256": _sha256(raw)}
        actual_entries.append(entry)
        if relative.endswith(".html"):
            _validate_page(relative, body, publication, status, set(CONTENT_FILES))
        elif re.search(r"(?i)(?:@import|url\s*\(|expression\s*\(|javascript:)", body):
            fail(relative + ":remote-or-script")
        _template_raw, template_body = _read_text(TEMPLATE_ROOT / relative, "template:" + relative)
        expected_body = template_body
        if status == "OFFLINE_READY":
            expected_body = expected_body.replace(BASE_PLACEHOLDER, publication["baseUrl"])
            expected_body = expected_body.replace(EMAIL_PLACEHOLDER, publication["supportEmail"])
            expected_body = expected_body.replace(
                LICENSE_PLACEHOLDER, publication["licenseServiceOrigin"]
            )
        if body != expected_body:
            fail(relative + ":template-drift")
    if files != actual_entries:
        fail("files:hash-or-order")
    if manifest["contentSetSha256"] != content_set_sha256(actual_entries):
        fail("content-set")
    expected_sources = []
    for relative in SOURCE_FILES:
        path = source_root / relative
        if path.is_symlink() or not path.is_file():
            fail("source:" + relative)
        raw = path.read_bytes()
        expected_sources.append({"bytes": len(raw), "path": relative, "sha256": _sha256(raw)})
    if manifest["sources"] != expected_sources:
        fail("sources:drift")
    manifest_raw, _ = _read_text(pack / MANIFEST_NAME, "manifest")
    canonical_manifest = json.dumps(manifest, ensure_ascii=False, indent=2, sort_keys=True) + "\n"
    if manifest_raw.decode("utf-8") != canonical_manifest:
        fail("manifest:canonical-json")
    if any(marker in manifest_raw.decode("utf-8") for marker in PLACEHOLDERS) != (status == "TEMPLATE"):
        fail("manifest:placeholder-state")
    return manifest


def _write_manifest(path: Path, document: dict[str, Any]) -> None:
    path.write_text(json.dumps(document, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
                    encoding="utf-8")


def generate_pack(output: Path, base_url: str | None = None,
                  support_email: str | None = None,
                  license_origin: str | None = None) -> dict[str, Any]:
    validate_pack(TEMPLATE_ROOT)
    supplied = (base_url is not None, support_email is not None, license_origin is not None)
    partial = any(supplied) and not all(supplied)
    if partial:
        fail("publication-inputs-must-be-paired")
    status = "OFFLINE_READY" if base_url is not None else "TEMPLATE"
    if output.is_symlink():
        fail("output-exists")
    parent = output.parent.resolve()
    target = parent / output.name
    if target.exists() or target.is_symlink():
        fail("output-exists")
    parent.mkdir(parents=True, exist_ok=True)
    stage = Path(tempfile.mkdtemp(prefix=".privacy-support-pack.", dir=parent))
    try:
        for relative in CONTENT_FILES:
            destination = stage / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            _raw, body = _read_text(TEMPLATE_ROOT / relative, "template:" + relative)
            if status == "OFFLINE_READY":
                assert base_url is not None and support_email is not None and license_origin is not None
                body = body.replace(BASE_PLACEHOLDER, normalize_base_url(base_url))
                body = body.replace(EMAIL_PLACEHOLDER, normalize_support_email(support_email))
                body = body.replace(LICENSE_PLACEHOLDER, normalize_license_origin(license_origin))
            destination.write_text(body, encoding="utf-8")
        manifest = build_manifest(status, stage, base_url, support_email, license_origin)
        _write_manifest(stage / MANIFEST_NAME, manifest)
        validate_pack(stage, require_offline_ready=(status == "OFFLINE_READY"))
        os.replace(stage, target)
        return manifest
    except Exception:
        shutil.rmtree(stage, ignore_errors=True)
        raise


def manifest_sha256(pack: Path) -> str:
    return _sha256((pack / MANIFEST_NAME).read_bytes())
