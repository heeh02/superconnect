#!/usr/bin/env python3
"""Offline Mac companion submission validation policy and artifact inspection."""

from __future__ import annotations

import hashlib
import importlib.util
import ipaddress
import json
import re
import subprocess
import tempfile
from pathlib import Path, PurePosixPath
from typing import Any, NoReturn, Optional, Protocol
from urllib.parse import urlsplit


ROOT = Path(__file__).resolve().parent.parent
VERIFY_PATH = ROOT / "tools/verify-mac-release-artifact.py"
VERIFY_SPEC = importlib.util.spec_from_file_location("verify_mac_release_artifact", VERIFY_PATH)
if VERIFY_SPEC is None or VERIFY_SPEC.loader is None:
    raise RuntimeError("Mac release verifier is unavailable")
VERIFY_MAC = importlib.util.module_from_spec(VERIFY_SPEC)
VERIFY_SPEC.loader.exec_module(VERIFY_MAC)

KIND = "superconnect.mac-harmony.mac-companion-submission"
BUNDLE_ID = "com.superconnect.mac"
TOP_KEYS = {"$schema", "schemaVersion", "kind", "status", "source", "app", "artifact", "distribution"}
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
SOURCE_RE = re.compile(r"^[0-9a-f]{40}$")
VERSION_RE = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+(?:[-+][A-Za-z0-9.-]+)?$")
BUILD_RE = re.compile(r"^[1-9][0-9]*$")
UUID_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$")
FORBIDDEN_PRODUCT_RE = re.compile(r"(?:^|[^a-z0-9])(free|vip|paywall)(?:$|[^a-z0-9])", re.I)
MUTABLE_SEGMENTS = {"latest", "current", "mutable", "download"}
RESERVED_HOSTS = {"localhost", "example.com", "example.org", "example.net"}
DOMAIN_RE = re.compile(
    r"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?"
    r"(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$"
)
SECRET_TOKEN_RE = re.compile(
    r"(?:gh[pousr]_|github_pat_|xox[baprs]-|sk_(?:live|test)_|sk-(?:live|test)-|"
    r"AKIA[0-9A-Z]{8}|AIza[0-9A-Za-z_-]{12})",
    re.I,
)
EXTERNAL_NOT_EXECUTED = {
    "downloadReachability": "NOT_EXECUTED",
    "privacyReachability": "NOT_EXECUTED",
    "supportReachability": "NOT_EXECUTED",
    "updateReachability": "NOT_EXECUTED",
    "createOnlyProviderReceipt": "NOT_EXECUTED",
    "rollbackDrill": "NOT_EXECUTED",
}


def numeric_host_alias(host: str) -> bool:
    return all(re.fullmatch(r"(?:[0-9]+|0x[0-9a-f]+)", label, re.I)
               for label in host.split("."))


class SubmissionError(Exception):
    def __init__(self, code: str, path: str, detail: str) -> None:
        super().__init__(detail)
        self.code = code
        self.path = path
        self.detail = detail


def reject(code: str, path: str, detail: str) -> NoReturn:
    raise SubmissionError(code, path, detail)


def load_json(path: Path) -> Any:
    def unique(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
        value: dict[str, Any] = {}
        for key, item in pairs:
            if key in value:
                reject("duplicate-key", "$", "duplicate JSON key: " + key)
            value[key] = item
        return value

    try:
        with path.open("r", encoding="utf-8") as source:
            return json.load(source, object_pairs_hook=unique)
    except SubmissionError:
        raise
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        reject("json", "$", str(error))


def object_value(value: Any, path: str, keys: set[str]) -> dict[str, Any]:
    if not isinstance(value, dict):
        reject("type", path, "expected object")
    if set(value) != keys:
        reject("fields", path, "expected exactly: " + ",".join(sorted(keys)))
    return value


def string_value(value: Any, path: str, pattern: Optional[re.Pattern[str]] = None) -> str:
    if not isinstance(value, str) or not value or value != value.strip():
        reject("type", path, "expected trimmed non-empty string")
    if pattern is not None and pattern.fullmatch(value) is None:
        reject("format", path, "invalid string format")
    return value


def positive_int(value: Any, path: str) -> int:
    if isinstance(value, bool) or not isinstance(value, int) or value < 1:
        reject("type", path, "expected positive integer")
    return value


def sha256_file(path: Path) -> tuple[str, int]:
    if path.is_symlink() or not path.is_file():
        reject("file", str(path), "expected non-symlink regular file")
    digest = hashlib.sha256()
    size = 0
    try:
        with path.open("rb") as source:
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                size += len(chunk)
                digest.update(chunk)
    except OSError as error:
        reject("file", str(path), str(error))
    return digest.hexdigest(), size


def relative_filename(value: Any, path: str) -> str:
    name = string_value(value, path)
    candidate = PurePosixPath(name)
    if candidate.is_absolute() or len(candidate.parts) != 1 or candidate.name != name:
        reject("file-name", path, "expected one normalized relative filename")
    return name


def https_url(value: Any, path: str, *, immutable_filename: Optional[str] = None) -> str:
    raw = string_value(value, path)
    try:
        parsed = urlsplit(raw)
        port = parsed.port
    except ValueError as error:
        reject("url", path, str(error))
    original_host = parsed.hostname or ""
    host = original_host.lower().rstrip(".")
    if parsed.scheme != "https" or not host or parsed.username is not None or parsed.password is not None:
        reject("https", path, "expected credential-free HTTPS URL")
    if parsed.query or parsed.fragment or "%" in parsed.path or "\\" in parsed.path \
            or "//" in parsed.path or port not in (None, 443):
        reject("immutable-url", path, "queries, fragments, escapes and non-default ports are forbidden")
    if (host in RESERVED_HOSTS or any(host.endswith("." + reserved) for reserved in RESERVED_HOSTS)
            or host.endswith((".localhost", ".invalid", ".test")) or "." not in host):
        reject("real-url", path, "reserved or local host is forbidden")
    try:
        ipaddress.ip_address(host)
    except ValueError:
        if original_host != host or DOMAIN_RE.fullmatch(host) is None or numeric_host_alias(host):
            reject("real-url", path, "non-canonical or numeric-alias host is forbidden")
    else:
        reject("real-url", path, "IP-literal publication URLs are forbidden")
    segments = [segment for segment in parsed.path.split("/") if segment]
    if any(segment in (".", "..") for segment in segments):
        reject("immutable-url", path, "dot path segments are forbidden")
    if any(segment.lower() in MUTABLE_SEGMENTS for segment in segments):
        reject("mutable-url", path, "mutable path segment is forbidden")
    if SECRET_TOKEN_RE.search(raw):
        reject("secret-url", path, "URL contains a credential-shaped token")
    if immutable_filename is not None and (not segments or segments[-1] != immutable_filename):
        reject("immutable-url", path, "URL must end in the content-addressed filename")
    return raw


def forbid_retired_product_language(value: Any, path: str = "$") -> None:
    if isinstance(value, dict):
        for key, item in value.items():
            if FORBIDDEN_PRODUCT_RE.search(key):
                reject("retired-product", path + "." + key, "retired product or paywall language")
            forbid_retired_product_language(item, path + "." + key)
    elif isinstance(value, list):
        for index, item in enumerate(value):
            forbid_retired_product_language(item, "%s[%d]" % (path, index))
    elif isinstance(value, str) and FORBIDDEN_PRODUCT_RE.search(value):
        reject("retired-product", path, "retired product or paywall language")


def forbid_secret_tokens(value: Any, path: str = "$") -> None:
    if isinstance(value, dict):
        for key, item in value.items():
            forbid_secret_tokens(item, path + "." + key)
    elif isinstance(value, list):
        for index, item in enumerate(value):
            forbid_secret_tokens(item, "%s[%d]" % (path, index))
    elif isinstance(value, str) and SECRET_TOKEN_RE.search(value):
        reject("secret-token", path, "credential-shaped token is forbidden")


class CompanionZipInspector(Protocol):
    def inspect(self, archive: Path, source_sha: str, signer_sha256: str) -> dict[str, object]: ...


class OfficialCompanionZipInspector:
    def inspect(self, archive: Path, source_sha: str, signer_sha256: str) -> dict[str, object]:
        VERIFY_MAC.reject_environment()
        ditto = Path("/usr/bin/ditto")
        if ditto.is_symlink() or not ditto.is_file():
            reject("extractor", "$.artifact.zipFile", "fixed /usr/bin/ditto is unavailable")
        before = sha256_file(archive)
        with tempfile.TemporaryDirectory(prefix="sc-mac-companion-submission-") as temporary:
            destination = Path(temporary)
            result = subprocess.run(
                [str(ditto), "-x", "-k", str(archive), str(destination)],
                check=False,
                capture_output=True,
                text=True,
            )
            if result.returncode != 0:
                reject("zip", "$.artifact.zipFile", "ditto rejected the companion ZIP")
            identities = VERIFY_MAC.load_product_identities(ROOT / "mac/app/product-identities.conf")
            expected = destination / (identities["SC_MAC_STANDARD_APP_NAME"] + ".app")
            entries = list(destination.iterdir())
            if len(entries) != 1 or entries[0] != expected:
                reject("zip-layout", "$.artifact.zipFile", "expected one canonical app at ZIP root")
            with VERIFY_MAC.fixed_stapler_adapter() as adapter:
                verifier = VERIFY_MAC.official_inspector(signer_sha256, adapter)
                identity = verifier.inspect(expected, source_sha, canonical_name=True)
        if sha256_file(archive) != before:
            reject("artifact-changed", "$.artifact.zipFile", "ZIP changed during inspection")
        return identity


def validate_common(document: Any) -> tuple[dict[str, Any], dict[str, Any], dict[str, Any], dict[str, Any]]:
    top = object_value(document, "$", TOP_KEYS)
    if top["$schema"] != "schema-v1.json" or top["schemaVersion"] != 1 or top["kind"] != KIND:
        reject("contract", "$", "schema identity mismatch")
    if top["status"] not in ("TEMPLATE", "OFFLINE_READY"):
        reject("status", "$.status", "expected TEMPLATE or OFFLINE_READY")
    source = object_value(top["source"], "$.source", {"gitSha"})
    app = object_value(top["app"], "$.app", {"bundleId", "version", "build"})
    artifact = object_value(
        top["artifact"], "$.artifact",
        {"zipFile", "sha256", "sizeBytes", "developerIdLeafSha256", "notary", "stapled", "gatekeeperAccepted"},
    )
    if app["bundleId"] != BUNDLE_ID:
        reject("bundle-id", "$.app.bundleId", "expected com.superconnect.mac")
    object_value(artifact["notary"], "$.artifact.notary", {"status", "submissionId"})
    return top, source, app, artifact


def validate_distribution(top: dict[str, Any]) -> dict[str, Any]:
    distribution = object_value(
        top["distribution"], "$.distribution",
        {"downloadUrl", "privacyUrl", "supportUrl", "publicationPolicy", "update", "rollback",
         "externalEvidence"},
    )
    publication = object_value(
        distribution["publicationPolicy"], "$.distribution.publicationPolicy",
        {"mode", "objectKey", "replaceExisting", "onConflict"},
    )
    update = object_value(
        distribution["update"], "$.distribution.update",
        {"channel", "publicationMode", "replaceExisting", "onConflict", "metadataFile",
         "metadataSha256", "metadataSizeBytes", "metadataUrl"},
    )
    rollback = object_value(
        distribution["rollback"], "$.distribution.rollback",
        {"strategy", "trigger", "replaceExisting", "retainFailedArtifact", "previous"},
    )
    external = object_value(
        distribution["externalEvidence"], "$.distribution.externalEvidence",
        set(EXTERNAL_NOT_EXECUTED),
    )
    if external != EXTERNAL_NOT_EXECUTED:
        reject("external-evidence", "$.distribution.externalEvidence",
               "offline checker requires every external fact to remain NOT_EXECUTED")
    if publication["mode"] != "create-only" or publication["replaceExisting"] is not False \
            or publication["onConflict"] != "fail-closed":
        reject("no-replace", "$.distribution.publicationPolicy",
               "publication policy must be create-only and fail closed")
    if update["channel"] != "stable" or update["publicationMode"] != "create-only" \
            or update["replaceExisting"] is not False or update["onConflict"] != "fail-closed":
        reject("no-replace", "$.distribution.update", "update metadata must publish create-only")
    if rollback["replaceExisting"] is not False or rollback["retainFailedArtifact"] is not True:
        reject("rollback", "$.distribution.rollback", "rollback cannot replace or discard evidence")
    return distribution


def validate_template(top: dict[str, Any], source: dict[str, Any], app: dict[str, Any],
                      artifact: dict[str, Any], distribution: dict[str, Any]) -> None:
    evidence = [source["gitSha"], app["version"], app["build"], artifact["zipFile"], artifact["sha256"],
                artifact["sizeBytes"], artifact["developerIdLeafSha256"], artifact["stapled"],
                artifact["gatekeeperAccepted"], artifact["notary"]["status"], artifact["notary"]["submissionId"],
                distribution["downloadUrl"], distribution["privacyUrl"], distribution["supportUrl"],
                distribution["publicationPolicy"]["objectKey"], distribution["update"]["metadataFile"],
                distribution["update"]["metadataSha256"], distribution["update"]["metadataSizeBytes"],
                distribution["update"]["metadataUrl"], distribution["rollback"]["strategy"],
                distribution["rollback"]["trigger"], distribution["rollback"]["previous"]]
    if any(value is not None for value in evidence):
        reject("template-claims", "$", "TEMPLATE must not contain release evidence or real URLs")


def validate_update_metadata(path: Path, expected: dict[str, Any]) -> None:
    metadata = object_value(
        load_json(path), "$.distribution.update.metadataFile",
        {"schemaVersion", "channel", "bundleId", "version", "build", "sourceGitSha", "zipSha256",
         "zipSizeBytes", "developerIdLeafSha256", "downloadUrl"},
    )
    forbid_retired_product_language(metadata, "$.updateMetadata")
    if metadata != expected:
        reject("update-metadata", "$.distribution.update.metadataFile", "metadata does not match the pack")


def validate_rollback(rollback: dict[str, Any], current_sha: str, version: str, build: str) -> None:
    strategy = rollback["strategy"]
    if strategy not in ("restore-previous-content-addressed-release", "withdraw-current-release") \
            or rollback["trigger"] != "integrity-signing-or-compatibility-failure":
        reject("rollback", "$.distribution.rollback", "rollback rule is incomplete")
    previous = rollback["previous"]
    if strategy == "withdraw-current-release":
        if previous is not None:
            reject("rollback", "$.distribution.rollback.previous", "withdraw strategy requires null previous")
        return
    previous = object_value(previous, "$.distribution.rollback.previous", {"version", "build", "zipSha256", "downloadUrl"})
    string_value(previous["version"], "$.distribution.rollback.previous.version", VERSION_RE)
    string_value(previous["build"], "$.distribution.rollback.previous.build", BUILD_RE)
    digest = string_value(previous["zipSha256"], "$.distribution.rollback.previous.zipSha256", SHA256_RE)
    if digest == current_sha or (previous["version"], previous["build"]) == (version, build):
        reject("rollback", "$.distribution.rollback.previous", "previous release must differ from current")
    https_url(
        previous["downloadUrl"], "$.distribution.rollback.previous.downloadUrl",
        immutable_filename="superconnect-standard-%s.zip" % digest,
    )


def validate_offline_ready(
    pack_path: Path,
    top: dict[str, Any],
    source: dict[str, Any],
    app: dict[str, Any],
    artifact: dict[str, Any],
    distribution: dict[str, Any],
    expected_signer_sha256: Optional[str],
    expected_source_sha: Optional[str],
    inspector: Optional[CompanionZipInspector],
) -> None:
    if expected_signer_sha256 is None or SHA256_RE.fullmatch(expected_signer_sha256) is None:
        reject("signer-pin", "$", "OFFLINE_READY requires an external Developer ID leaf SHA-256 pin")
    if expected_source_sha is None or SOURCE_RE.fullmatch(expected_source_sha) is None:
        reject("source-pin", "$", "OFFLINE_READY requires an external source SHA pin")
    source_sha = string_value(source["gitSha"], "$.source.gitSha", SOURCE_RE)
    if source_sha != expected_source_sha:
        reject("source-drift", "$.source.gitSha", "source differs from the external pin")
    version = string_value(app["version"], "$.app.version", VERSION_RE)
    build = string_value(app["build"], "$.app.build", BUILD_RE)
    zip_digest = string_value(artifact["sha256"], "$.artifact.sha256", SHA256_RE)
    zip_size = positive_int(artifact["sizeBytes"], "$.artifact.sizeBytes")
    signer = string_value(artifact["developerIdLeafSha256"], "$.artifact.developerIdLeafSha256", SHA256_RE)
    if signer != expected_signer_sha256:
        reject("signer-drift", "$.artifact.developerIdLeafSha256", "signer differs from the external pin")
    zip_name = relative_filename(artifact["zipFile"], "$.artifact.zipFile")
    expected_zip_name = "superconnect-standard-%s.zip" % zip_digest
    if zip_name != expected_zip_name:
        reject("content-address", "$.artifact.zipFile", "ZIP filename must bind its SHA-256")
    zip_path = pack_path.parent / zip_name
    actual_digest, actual_size = sha256_file(zip_path)
    if (actual_digest, actual_size) != (zip_digest, zip_size):
        reject("artifact-closure", "$.artifact", "ZIP hash or size differs")
    notary = artifact["notary"]
    if notary["status"] != "Accepted" or UUID_RE.fullmatch(str(notary["submissionId"])) is None \
            or artifact["stapled"] is not True or artifact["gatekeeperAccepted"] is not True:
        reject("notarization", "$.artifact", "Accepted, stapled and Gatekeeper evidence is required")
    download_url = https_url(distribution["downloadUrl"], "$.distribution.downloadUrl", immutable_filename=zip_name)
    https_url(distribution["privacyUrl"], "$.distribution.privacyUrl")
    https_url(distribution["supportUrl"], "$.distribution.supportUrl")
    publication = distribution["publicationPolicy"]
    if publication["objectKey"] != urlsplit(download_url).path.lstrip("/"):
        reject("publication-key", "$.distribution.publicationPolicy.objectKey",
               "object key differs from download URL")
    update = distribution["update"]
    metadata_digest = string_value(update["metadataSha256"], "$.distribution.update.metadataSha256", SHA256_RE)
    metadata_size = positive_int(update["metadataSizeBytes"], "$.distribution.update.metadataSizeBytes")
    metadata_name = relative_filename(update["metadataFile"], "$.distribution.update.metadataFile")
    expected_metadata_name = "superconnect-mac-update-%s.json" % metadata_digest
    if metadata_name != expected_metadata_name:
        reject("content-address", "$.distribution.update.metadataFile", "metadata filename must bind its SHA-256")
    https_url(update["metadataUrl"], "$.distribution.update.metadataUrl", immutable_filename=metadata_name)
    metadata_path = pack_path.parent / metadata_name
    if sha256_file(metadata_path) != (metadata_digest, metadata_size):
        reject("update-closure", "$.distribution.update", "metadata hash or size differs")
    expected_files = {pack_path.name, zip_name, metadata_name}
    actual_files: set[str] = set()
    try:
        entries = list(pack_path.parent.iterdir())
    except OSError as error:
        reject("pack-directory", "$", str(error))
    for entry in entries:
        if entry.is_symlink() or not entry.is_file():
            reject("pack-directory", str(entry), "only non-symlink regular files are allowed")
        actual_files.add(entry.name)
    if actual_files != expected_files:
        reject("pack-exact-set", "$", "offline pack directory must contain exactly pack, ZIP and metadata")
    validate_update_metadata(metadata_path, {
        "schemaVersion": 1, "channel": "stable", "bundleId": BUNDLE_ID, "version": version,
        "build": build, "sourceGitSha": source_sha, "zipSha256": zip_digest, "zipSizeBytes": zip_size,
        "developerIdLeafSha256": signer, "downloadUrl": download_url,
    })
    validate_rollback(distribution["rollback"], zip_digest, version, build)
    try:
        identity = (OfficialCompanionZipInspector() if inspector is None else inspector).inspect(
            zip_path, source_sha, expected_signer_sha256
        )
    except SubmissionError:
        raise
    except VERIFY_MAC.MacReleaseManifestError as error:
        reject("mac-artifact", "$.artifact.zipFile", "%s:%s" % (error.code, error.detail))
    expected_identity = {
        "bundleId": BUNDLE_ID, "version": version, "build": build, "signerSha256": signer,
    }
    if any(identity.get(key) != value for key, value in expected_identity.items()):
        reject("artifact-identity", "$.artifact", "inspected app identity differs from the pack")


def verify_submission(
    pack_path: Path,
    *,
    expected_signer_sha256: Optional[str] = None,
    expected_source_sha: Optional[str] = None,
    require_offline_ready: bool = False,
    require_ready: bool = False,
    _inspector: Optional[CompanionZipInspector] = None,
) -> str:
    if pack_path.is_symlink() or not pack_path.is_file():
        reject("pack", "$", "submission pack must be a non-symlink regular file")
    document = load_json(pack_path)
    top, source, app, artifact = validate_common(document)
    distribution = validate_distribution(top)
    forbid_retired_product_language(top)
    forbid_secret_tokens(top)
    if require_ready:
        reject("external-evidence-required", "$.status",
               "this offline checker cannot establish publication or Store readiness")
    if top["status"] == "TEMPLATE":
        if require_offline_ready:
            reject("not-offline-ready", "$.status", "OFFLINE_READY submission required")
        validate_template(top, source, app, artifact, distribution)
        return "TEMPLATE"
    validate_offline_ready(
        pack_path, top, source, app, artifact, distribution,
        expected_signer_sha256, expected_source_sha, _inspector,
    )
    return "OFFLINE_READY"
