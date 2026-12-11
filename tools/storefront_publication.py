"""Bind Store listing URLs to a deterministic, observed public legal/support pack."""

from __future__ import annotations

import hashlib
import json
import re
import subprocess
import tempfile
import urllib.request
from datetime import datetime
from pathlib import Path
from typing import Any, Callable
from urllib.parse import urlsplit

from privacy_support_pack import generate_pack, manifest_sha256


SHA = re.compile(r"^[0-9a-f]{64}$")
GIT_SHA = re.compile(r"^[0-9a-f]{40}$")
UUID = re.compile(r"^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$")
WORKER_NAME = re.compile(r"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$")
EVIDENCE_PATH = "release/publication/superconnect-geminihe-org-v1.json"
WORKER_HEADERS = (
    "release/submission/mac-harmony/privacy-support/hosting/cloudflare-workers/_headers"
)
PUBLIC_PATHS = (
    "index.html", "terms/index.html", "refunds/index.html", "privacy/index.html",
    "support/index.html", "account/delete/index.html", "assets/favicon.svg",
    "assets/site-v4.css", "robots.txt", "sitemap.xml", "site-manifest.json",
)
ROOT = Path(__file__).resolve().parents[1]


def _load(path: Path, reject: Callable[[str], None]) -> dict[str, Any]:
    def pairs(items: list[tuple[str, Any]]) -> dict[str, Any]:
        result: dict[str, Any] = {}
        for key, item in items:
            if key in result:
                reject("public-publication:evidence-duplicate")
            result[key] = item
        return result

    try:
        value = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=pairs)
    except (OSError, UnicodeError, json.JSONDecodeError):
        reject("public-publication:evidence-json")
    if not isinstance(value, dict):
        reject("public-publication:evidence-root")
    return value


def _public_url(base: str, relative: str) -> str:
    if relative == "index.html":
        return base
    if relative.endswith("/index.html"):
        return base + relative[:-len("index.html")]
    return base + relative


def _expected_files(pack: Path, evidence: dict[str, Any]) -> list[dict[str, Any]]:
    return [
        {"path": relative, "url": _public_url(evidence["baseUrl"], relative), "status": 200,
         "sha256": hashlib.sha256((pack / relative).read_bytes()).hexdigest()}
        for relative in PUBLIC_PATHS
    ]


def _content_source_exists(source_sha: str, reject: Callable[[str], None]) -> None:
    commands = (
        ["/usr/bin/git", "cat-file", "-e", source_sha + "^{commit}"],
        ["/usr/bin/git", "merge-base", "--is-ancestor", source_sha, "HEAD"],
    )
    for command in commands:
        completed = subprocess.run(command, cwd=ROOT,
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                   check=False)
        if completed.returncode != 0:
            reject("public-publication:content-source")


def _content_source_bytes(source_sha: str, relative: str,
                          reject: Callable[[str], None]) -> bytes:
    completed = subprocess.run(
        ["/usr/bin/git", "show", source_sha + ":" + relative], cwd=ROOT,
        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=False,
    )
    if completed.returncode != 0 or not completed.stdout:
        reject("public-publication:hosting-source")
    return completed.stdout


def _worker_hosting(evidence: dict[str, Any], exact_keys: Callable,
                    reject: Callable[[str], None]) -> None:
    hosting = evidence["hosting"]
    exact_keys(hosting, {"deploymentUrl", "headersSha256", "provider", "serviceName"},
               "public-publication:hosting")
    service = hosting["serviceName"]
    deployment_url = hosting["deploymentUrl"]
    if (hosting["provider"] != "cloudflare-workers-static-assets"
            or not isinstance(service, str) or not WORKER_NAME.fullmatch(service)
            or not isinstance(deployment_url, str)):
        reject("public-publication:hosting-identity")
    parsed = urlsplit(deployment_url)
    host = parsed.hostname or ""
    try:
        port = parsed.port
    except ValueError:
        reject("public-publication:hosting-url")
    if (deployment_url != "https://" + host + "/" or parsed.username or parsed.password
            or port is not None or not host.startswith(service + ".")
            or not host.endswith(".workers.dev")):
        reject("public-publication:hosting-url")
    source = _content_source_bytes(evidence["contentSourceSha"], WORKER_HEADERS, reject)
    if (not isinstance(hosting["headersSha256"], str)
            or hosting["headersSha256"] != hashlib.sha256(source).hexdigest()):
        reject("public-publication:hosting-headers")


def _verify_response(item: dict[str, Any], url: str, headers: dict[str, str],
                     opener: Callable, preview: bool = False) -> None:
    request = urllib.request.Request(url, headers={
        "Accept-Encoding": "identity",
        "User-Agent": "Superconnect-publication-verifier/1",
    })
    try:
        with opener(request, timeout=20) as response:
            body = response.read()
            status = response.status
            cache_tokens = {
                token.strip() for token in response.headers.get("cache-control", "").split(",")
            }
            actual_headers = {
                "cache-control-token": headers["cache-control-token"]
                if headers["cache-control-token"] in cache_tokens else None,
                "referrer-policy": response.headers.get("referrer-policy"),
                "x-content-type-options": response.headers.get("x-content-type-options"),
            }
            robots = {
                token.strip() for token in response.headers.get("x-robots-tag", "").split(",")
            }
    except Exception as error:
        raise ValueError("public-reachability:" + item["path"]) from error
    if (status != item["status"] or hashlib.sha256(body).hexdigest() != item["sha256"]
            or actual_headers != headers):
        raise ValueError("public-response-mismatch:" + item["path"])
    if preview and "noindex" not in robots:
        raise ValueError("public-preview-indexing:" + item["path"])


def verify_remote(evidence: dict[str, Any], opener: Callable = urllib.request.urlopen) -> None:
    headers = evidence["requiredResponseHeaders"]
    for item in evidence["files"]:
        _verify_response(item, item["url"], headers, opener)
    if evidence["contract"] == "superconnect.public-publication-evidence.v2":
        preview = evidence["hosting"]["deploymentUrl"]
        for item in evidence["files"]:
            _verify_response(item, _public_url(preview, item["path"]), headers, opener, True)


def validate(
    value: Any, root: Path, exact_keys: Callable, reject: Callable[[str], None]
) -> None:
    exact_keys(
        value,
        {"status", "manifestSha256", "privacyUrl", "supportUrl", "accountDeletionUrl",
         "licenseServiceOrigin", "supportEmail", "evidence", "publicReachability",
         "emailResponse"},
        "public-publication",
    )
    if value["status"] != "PUBLIC_REACHABLE" or value["publicReachability"] != "LOCAL_EXECUTED" \
            or value["emailResponse"] != "NOT_EXECUTED":
        reject("public-publication:readiness")
    if value["evidence"] != EVIDENCE_PATH:
        reject("public-publication:evidence-path")
    evidence_path = root / EVIDENCE_PATH
    if evidence_path.is_symlink() or not evidence_path.is_file():
        reject("public-publication:evidence-path")
    evidence = _load(evidence_path, reject)
    common_evidence_keys = {
        "contract", "contentSourceSha", "observedAtUtc", "executionTrust",
        "verificationCommand", "baseUrl", "supportEmail",
        "licenseServiceOrigin", "manifestSha256", "files",
        "edgeNoTransform", "requiredResponseHeaders", "emailResponse",
        "licenseServiceReachability",
    }
    contract = evidence.get("contract")
    if contract == "superconnect.public-publication-evidence.v1":
        exact_keys(evidence, common_evidence_keys | {"tunnelId"}, "public-publication:evidence")
        if not isinstance(evidence["tunnelId"], str) or not UUID.fullmatch(evidence["tunnelId"]):
            reject("public-publication:evidence-identity")
    elif contract == "superconnect.public-publication-evidence.v2":
        exact_keys(evidence, common_evidence_keys | {"hosting"}, "public-publication:evidence")
    else:
        reject("public-publication:evidence-identity")
    if (evidence["executionTrust"] != "LOCAL_EXECUTED"
            or evidence["verificationCommand"] != "python3 tools/check-public-publication.py"
            or evidence["edgeNoTransform"] is not True
            or evidence["emailResponse"] != "NOT_EXECUTED"
            or evidence["licenseServiceReachability"] != "NOT_EXECUTED"
            or not isinstance(evidence["contentSourceSha"], str)
            or not GIT_SHA.fullmatch(evidence["contentSourceSha"])
            or not isinstance(evidence["manifestSha256"], str)
            or not SHA.fullmatch(evidence["manifestSha256"])):
        reject("public-publication:evidence-identity")
    try:
        datetime.strptime(evidence["observedAtUtc"], "%Y-%m-%dT%H:%M:%SZ")
    except (TypeError, ValueError):
        reject("public-publication:evidence-time")
    if evidence["requiredResponseHeaders"] != {
        "cache-control-token": "no-transform",
        "referrer-policy": "no-referrer",
        "x-content-type-options": "nosniff",
    }:
        reject("public-publication:response-headers")
    _content_source_exists(evidence["contentSourceSha"], reject)
    if contract == "superconnect.public-publication-evidence.v2":
        _worker_hosting(evidence, exact_keys, reject)
    for field in ("manifestSha256", "licenseServiceOrigin", "supportEmail", "emailResponse"):
        if value[field] != evidence[field]:
            reject("public-publication:evidence-binding:" + field)
    expected_urls = {
        "privacyUrl": evidence["baseUrl"] + "privacy/",
        "supportUrl": evidence["baseUrl"] + "support/",
        "accountDeletionUrl": evidence["baseUrl"] + "account/delete/",
    }
    if any(value[field] != expected for field, expected in expected_urls.items()):
        reject("public-publication:url-binding")
    with tempfile.TemporaryDirectory(prefix="sc-publication-check-") as temporary:
        pack = Path(temporary) / "pack"
        generate_pack(pack, evidence["baseUrl"], evidence["supportEmail"],
                      evidence["licenseServiceOrigin"])
        if manifest_sha256(pack) != evidence["manifestSha256"]:
            reject("public-publication:manifest")
        if evidence["files"] != _expected_files(pack, evidence):
            reject("public-publication:file-evidence")
