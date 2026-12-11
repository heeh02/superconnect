"""Semantic contract for the additive Standard Direct release-manifest v4."""

from __future__ import annotations

import base64
import binascii
import hashlib
import re
from datetime import datetime
from typing import Any, Mapping
from urllib.parse import urlparse

from android_standard_release_inspector import (
    CAPABILITIES as ANDROID_CAPABILITIES,
    PACKAGE_ID as ANDROID_PACKAGE_ID,
    PRODUCT_MARKERS as ANDROID_MARKERS,
    ROLES as ANDROID_ROLES,
)
from mac_release_manifest import (
    CAPABILITIES as MAC_CAPABILITIES,
    PRODUCT_MARKERS as MAC_MARKERS,
    ROLES as MAC_ROLES,
)
from release_core_abi import ReleaseCoreAbiError, expected_core_abis
from release_manifest import (
    GIT_SHA_RE,
    reject,
    require_keys,
    require_object,
    require_positive_int,
    require_relative_file,
    require_sorted_strings,
    require_string,
)
from release_manifest_direct_v4_runtime import INPUT_NAMES, RUNTIME_KINDS
from windows_release_manifest_v3 import (
    CAPABILITIES as WINDOWS_CAPABILITIES,
    PRODUCT_MARKERS as WINDOWS_MARKERS,
    ROLES as WINDOWS_ROLES,
)


CONTRACT = {"name": "superconnect.release-manifest", "version": 4, "profile": "direct"}
RECEIPT_CONTRACT = {"name": "superconnect.direct-artifact-inspection", "version": 1}
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
MAC_BUILD_RE = re.compile(r"^[0-9]+(?:\.[0-9]+){0,2}$")
WINDOWS_BUILD_RE = re.compile(r"^[0-9]+(?:\.[0-9]+){0,3}$")
ANDROID_BUILD_RE = re.compile(r"^[1-9][0-9]*$")


PLATFORM_RULES: dict[str, dict[str, Any]] = {
    "macos": {
        "roles": MAC_ROLES,
        "capabilities": MAC_CAPABILITIES,
        "marker": MAC_MARKERS[0],
        "identityKind": "bundle-id",
        "identityId": "com.superconnect.mac",
        "architectures": ["arm64", "x86_64"],
        "targets": {
            "arm64": "aarch64-apple-darwin",
            "x86_64": "x86_64-apple-darwin",
        },
        "format": "sparkle-archive",
        "extension": "zip",
        "artifactName": "macos-standard-direct",
        "relation": "sparkle-archive-to-app",
        "payloadMember": "Superconnect.app",
        "payloadKind": "app-bundle",
        "scheme": "codesign",
        "updater": {
            "family": "sparkle",
            "version": "2.9.6",
            "feedFormat": "sparkle-appcast-rss-v2",
            "packageFormat": "sparkle-archive",
            "installer": "Sparkle",
        },
        "inspector": "official-macos-direct-reinspection-v1",
        "fixtureInspector": "fixture-macos-direct-reinspection-v1",
    },
    "windows": {
        "roles": WINDOWS_ROLES,
        "capabilities": WINDOWS_CAPABILITIES,
        "marker": WINDOWS_MARKERS[0],
        "identityKind": "executable-name",
        "identityId": "superconnect.exe",
        "architectures": ["x64"],
        "targets": {"x64": "x86_64-pc-windows-msvc"},
        "format": "nsis-installer",
        "extension": "exe",
        "artifactName": "windows-standard-direct",
        "relation": "nsis-installer-to-executable",
        "payloadMember": "superconnect.exe",
        "payloadKind": "pe-executable",
        "scheme": "authenticode",
        "updater": {
            "family": "winsparkle",
            "version": "0.9.4",
            "feedFormat": "winsparkle-appcast-rss-v2",
            "packageFormat": "nsis-installer",
            "installer": "NSIS-3.12",
        },
        "inspector": "official-windows-direct-reinspection-v1",
        "fixtureInspector": "fixture-windows-direct-reinspection-v1",
    },
    "android": {
        "roles": ANDROID_ROLES,
        "capabilities": ANDROID_CAPABILITIES,
        "marker": ANDROID_MARKERS[0],
        "identityKind": "package-name",
        "identityId": ANDROID_PACKAGE_ID,
        "architectures": ["arm64-v8a"],
        "targets": {"arm64-v8a": "aarch64-linux-android"},
        "format": "android-apk",
        "extension": "apk",
        "artifactName": "android-standard-direct",
        "relation": "apk-to-installed-package",
        "payloadMember": ANDROID_PACKAGE_ID,
        "payloadKind": "installed-package",
        "scheme": "android-apk",
        "updater": {
            "family": "android-package-installer",
            "version": "platform",
            "feedFormat": "android-direct-update-json-v1",
            "packageFormat": "android-apk",
            "installer": "AndroidPackageInstaller",
        },
        "inspector": "official-android-direct-reinspection-v1",
        "fixtureInspector": "fixture-android-direct-reinspection-v1",
    },
}


def sha256(value: Any, path: str, *, nonzero: bool = False) -> str:
    result = require_string(value, path)
    if not SHA256_RE.fullmatch(result) or (nonzero and result == "0" * 64):
        reject("sha256", path, "expected nonzero lowercase SHA-256" if nonzero else "expected lowercase SHA-256")
    return result


def source(value: Any) -> dict[str, Any]:
    owner = require_object(value, "$.source")
    require_keys(owner, ("gitSha", "gitTree", "dirty", "checkout"), "$.source")
    git_sha = require_string(owner["gitSha"], "$.source.gitSha")
    git_tree = require_string(owner["gitTree"], "$.source.gitTree")
    if not GIT_SHA_RE.fullmatch(git_sha) or not GIT_SHA_RE.fullmatch(git_tree):
        reject("source-identity", "$.source", "source requires full Git commit and tree identities")
    if owner["dirty"] is not False or owner["checkout"] != "clean":
        reject("source-dirty", "$.source", "Direct release source must be clean")
    return {"gitSha": git_sha, "gitTree": git_tree, "dirty": False, "checkout": "clean"}


def release(value: Any) -> dict[str, str]:
    owner = require_object(value, "$.release")
    require_keys(owner, ("id", "version", "build", "channel", "createdAtUtc"), "$.release")
    created = require_string(owner["createdAtUtc"], "$.release.createdAtUtc")
    try:
        datetime.strptime(created, "%Y-%m-%dT%H:%M:%SZ")
    except ValueError:
        reject("timestamp", "$.release.createdAtUtc", "expected a valid second-precision UTC timestamp")
    channel = require_string(owner["channel"], "$.release.channel", True)
    if channel not in {"stable", "beta"}:
        reject("channel", "$.release.channel", "expected stable or beta")
    return {
        "id": require_string(owner["id"], "$.release.id", True),
        "version": require_string(owner["version"], "$.release.version", True),
        "build": require_string(owner["build"], "$.release.build", True),
        "channel": channel,
        "createdAtUtc": created,
    }


def platform(value: Any) -> dict[str, Any]:
    owner = require_object(value, "$.platform")
    require_keys(
        owner,
        ("name", "architectures", "nativeVersion", "nativeBuild", "installedIdentity", "updater"),
        "$.platform",
    )
    name = require_string(owner["name"], "$.platform.name", True)
    if name not in PLATFORM_RULES:
        reject("platform", "$.platform.name", "Direct profile supports macOS, Windows and Android")
    rules = PLATFORM_RULES[name]
    architectures = require_sorted_strings(owner["architectures"], "$.platform.architectures")
    if architectures != sorted(rules["architectures"]):
        reject("architecture", "$.platform.architectures", "architecture set differs from the Standard artifact")
    native_version = require_string(owner["nativeVersion"], "$.platform.nativeVersion", True)
    native_build = require_string(owner["nativeBuild"], "$.platform.nativeBuild", True)
    pattern = {
        "macos": MAC_BUILD_RE,
        "windows": WINDOWS_BUILD_RE,
        "android": ANDROID_BUILD_RE,
    }[name]
    if not pattern.fullmatch(native_build):
        reject("native-build", "$.platform.nativeBuild", "build is not valid for the selected native updater")
    identity = require_object(owner["installedIdentity"], "$.platform.installedIdentity")
    require_keys(identity, ("kind", "id", "version", "build"), "$.platform.installedIdentity")
    normalized_identity = {
        "kind": require_string(identity["kind"], "$.platform.installedIdentity.kind", True),
        "id": require_string(identity["id"], "$.platform.installedIdentity.id", True),
        "version": require_string(identity["version"], "$.platform.installedIdentity.version", True),
        "build": require_string(identity["build"], "$.platform.installedIdentity.build", True),
    }
    if (
        normalized_identity["kind"] != rules["identityKind"]
        or normalized_identity["id"] != rules["identityId"]
        or normalized_identity["version"] != native_version
        or normalized_identity["build"] != native_build
    ):
        reject("installed-identity", "$.platform.installedIdentity", "installed identity differs from the Standard native product")
    updater = require_object(owner["updater"], "$.platform.updater")
    require_keys(updater, rules["updater"], "$.platform.updater")
    if updater != rules["updater"]:
        reject("updater", "$.platform.updater", "updater family/version differs from the Direct profile")
    return {
        "name": name,
        "architectures": architectures,
        "nativeVersion": native_version,
        "nativeBuild": native_build,
        "installedIdentity": normalized_identity,
        "updater": dict(rules["updater"]),
    }


def product(value: Any, platform_name: str) -> dict[str, Any]:
    owner = require_object(value, "$.product")
    require_keys(owner, ("edition", "roles", "capabilities", "productMarkers"), "$.product")
    rules = PLATFORM_RULES[platform_name]
    if require_string(owner["edition"], "$.product.edition", True) != "standard":
        reject("root-debug", "$.product.edition", "Direct profile admits Standard only")
    roles = require_sorted_strings(owner["roles"], "$.product.roles", {"receiver", "sender"})
    capabilities = require_sorted_strings(owner["capabilities"], "$.product.capabilities")
    markers = require_sorted_strings(owner["productMarkers"], "$.product.productMarkers")
    if roles != sorted(rules["roles"]) or capabilities != sorted(rules["capabilities"]):
        reject("product-identity", "$.product", "roles or capabilities differ from Standard platform facts")
    if markers != [rules["marker"]]:
        reject("root-debug", "$.product.productMarkers", "private root/debug marker is not a Standard identity")
    return {"edition": "standard", "roles": roles, "capabilities": capabilities, "productMarkers": markers}


def compatibility(value: Any, platform_value: Mapping[str, Any]) -> dict[str, Any]:
    owner = require_object(value, "$.compatibility")
    require_keys(owner, ("companionCompatibilityId", "coreAbi", "secureConnection", "protocol", "coreAbis"), "$.compatibility")
    protocol = require_object(owner["protocol"], "$.compatibility.protocol")
    require_keys(protocol, ("frame", "auth", "record", "capability"), "$.compatibility.protocol")
    expected_protocol = {"frame": 1, "auth": "SC-AUTH-v1", "record": "SC-RECORD-v1", "capability": 1}
    if owner["coreAbi"] != 1 or owner["secureConnection"] != "SC-SECURE-CONNECTION-v1" or protocol != expected_protocol:
        reject("core-compatibility", "$.compatibility", "unsupported Core or wire compatibility")
    raw_abis = owner["coreAbis"]
    if not isinstance(raw_abis, list) or not raw_abis:
        reject("core-compatibility", "$.compatibility.coreAbis", "Core ABI identities must be a non-empty array")
    actual: list[dict[str, str]] = []
    for index, raw in enumerate(raw_abis):
        path = "$.compatibility.coreAbis[%d]" % index
        item = require_object(raw, path)
        require_keys(item, ("target", "variant", "identity"), path)
        actual.append({
            "target": require_string(item["target"], path + ".target", True),
            "variant": require_string(item["variant"], path + ".variant", True),
            "identity": require_string(item["identity"], path + ".identity"),
        })
    rules = PLATFORM_RULES[platform_value["name"]]
    targets = sorted(rules["targets"][architecture] for architecture in platform_value["architectures"])
    try:
        authority = expected_core_abis(platform_value["name"])
    except ReleaseCoreAbiError as error:
        reject("core-compatibility", "$.compatibility.coreAbis", str(error))
    expected = [{"target": target, "variant": "full", "identity": authority[target]} for target in targets]
    if actual != expected:
        reject("core-compatibility", "$.compatibility.coreAbis", "Core ABI target or identity differs from authority")
    return {
        "companionCompatibilityId": require_string(owner["companionCompatibilityId"], "$.compatibility.companionCompatibilityId", True),
        "coreAbi": 1,
        "secureConnection": "SC-SECURE-CONNECTION-v1",
        "protocol": expected_protocol,
        "coreAbis": actual,
    }


def runtime(value: Any, platform_name: str) -> dict[str, Any]:
    owner = require_object(value, "$.runtime")
    names = INPUT_NAMES[platform_name]
    require_keys(owner, ("kind", *names), "$.runtime")
    if owner["kind"] != RUNTIME_KINDS[platform_name]:
        reject(
            "runtime-selection",
            "$.runtime.kind",
            "Runtime shape differs from the selected native consumer",
        )
    result: dict[str, Any] = {"kind": RUNTIME_KINDS[platform_name]}
    for name in names:
        path = "$.runtime." + name
        item = require_object(owner[name], path)
        require_keys(
            item,
            ("file", "kind", "sha256", "sizeBytes", "selection"),
            path,
        )
        if item["kind"] != "file" or item["selection"] != "standard-public":
            reject("runtime-selection", path, "only the public Standard runtime selection is allowed")
        result[name] = {
            "file": require_relative_file(item["file"], path + ".file"),
            "kind": "file",
            "sha256": sha256(item["sha256"], path + ".sha256"),
            "sizeBytes": require_positive_int(item["sizeBytes"], path + ".sizeBytes"),
            "selection": "standard-public",
        }
    if len(names) > 1 and len({result[name]["file"] for name in names}) != len(names):
        reject("runtime-selection", "$.runtime", "runtime config and trust must be distinct files")
    return result


def package_binding(value: Any, platform_name: str) -> dict[str, Any]:
    owner = require_object(value, "$.artifact.packageBinding")
    require_keys(owner, ("relation", "payload"), "$.artifact.packageBinding")
    rules = PLATFORM_RULES[platform_name]
    if owner["relation"] != rules["relation"]:
        reject("package-binding", "$.artifact.packageBinding.relation", "package relation differs from updater")
    payload = require_object(owner["payload"], "$.artifact.packageBinding.payload")
    require_keys(payload, ("member", "kind", "sha256", "sizeBytes"), "$.artifact.packageBinding.payload")
    if payload["member"] != rules["payloadMember"] or payload["kind"] != rules["payloadKind"]:
        reject("package-binding", "$.artifact.packageBinding.payload", "payload identity differs from the selected native package")
    return {
        "relation": rules["relation"],
        "payload": {
            "member": require_string(payload["member"], "$.artifact.packageBinding.payload.member"),
            "kind": require_string(payload["kind"], "$.artifact.packageBinding.payload.kind", True),
            "sha256": sha256(payload["sha256"], "$.artifact.packageBinding.payload.sha256"),
            "sizeBytes": require_positive_int(payload["sizeBytes"], "$.artifact.packageBinding.payload.sizeBytes"),
        },
    }


def update_signature(value: Any, platform_name: str, evidence: str, path: str) -> dict[str, str] | None:
    if platform_name == "android" or evidence == "fixture":
        if value is not None:
            reject("fake-update-signature", path, "Android and fixture feeds do not carry a detached updater signature")
        return None
    owner = require_object(value, path)
    require_keys(
        owner,
        ("format", "publicKeyBase64", "publicKeySha256", "value"),
        path,
    )
    if owner["format"] != "ed25519":
        reject("update-signature", path + ".format", "Sparkle and WinSparkle require Ed25519")
    public_key = require_string(owner["publicKeyBase64"], path + ".publicKeyBase64")
    encoded = require_string(owner["value"], path + ".value")
    try:
        decoded_key = base64.b64decode(public_key, validate=True)
        decoded = base64.b64decode(encoded, validate=True)
    except (binascii.Error, ValueError):
        reject("update-signature", path, "expected canonical base64 Ed25519 key and signature")
    if (
        len(decoded_key) != 32
        or base64.b64encode(decoded_key).decode("ascii") != public_key
        or hashlib.sha256(decoded_key).hexdigest() != owner["publicKeySha256"]
    ):
        reject(
            "update-signature",
            path + ".publicKeySha256",
            "public key hash must identify the decoded 32-byte Ed25519 public key",
        )
    if len(decoded) != 64 or base64.b64encode(decoded).decode("ascii") != encoded:
        reject("update-signature", path + ".value", "expected one canonical 64-byte Ed25519 signature")
    return {
        "format": "ed25519",
        "publicKeyBase64": public_key,
        "publicKeySha256": sha256(owner["publicKeySha256"], path + ".publicKeySha256", nonzero=True),
        "value": encoded,
    }


def signing(value: Any, platform_name: str, evidence: str, *, manifest: bool) -> dict[str, Any]:
    path = "$.artifact.signing" if manifest else "$.inspectionReceipt.signing"
    owner = require_object(value, path)
    common = ("scheme", "signerSha256", "updateSignature")
    required = common + (("inspectionReceipt", "inspectionReceiptSha256", "evidenceClass") if manifest else ())
    require_keys(owner, required, path)
    rules = PLATFORM_RULES[platform_name]
    if owner["scheme"] != rules["scheme"]:
        reject("signature", path + ".scheme", "native signing scheme differs from platform")
    result: dict[str, Any] = {
        "scheme": rules["scheme"],
        "signerSha256": sha256(owner["signerSha256"], path + ".signerSha256", nonzero=True),
        "updateSignature": update_signature(owner["updateSignature"], platform_name, evidence, path + ".updateSignature"),
    }
    if manifest:
        if owner["evidenceClass"] != evidence:
            reject("inspection-evidence", path + ".evidenceClass", "manifest and receipt evidence classes differ")
        result.update({
            "inspectionReceipt": require_relative_file(owner["inspectionReceipt"], path + ".inspectionReceipt"),
            "inspectionReceiptSha256": sha256(owner["inspectionReceiptSha256"], path + ".inspectionReceiptSha256"),
            "evidenceClass": evidence,
        })
    return result


def artifact(value: Any, platform_value: Mapping[str, Any], evidence: str) -> dict[str, Any]:
    owner = require_object(value, "$.artifact")
    require_keys(owner, ("name", "file", "kind", "format", "sha256", "sizeBytes", "packageBinding", "signing"), "$.artifact")
    rules = PLATFORM_RULES[platform_value["name"]]
    digest = sha256(owner["sha256"], "$.artifact.sha256")
    expected_file = "artifacts/%s/superconnect-standard-%s.%s" % (platform_value["name"], digest, rules["extension"])
    if owner["name"] != rules["artifactName"] or owner["file"] != expected_file:
        reject("artifact-identity", "$.artifact", "artifact name/path differs from its content-addressed Direct identity")
    if owner["kind"] != "file" or owner["format"] != rules["format"]:
        reject("artifact-format", "$.artifact", "artifact format differs from Direct updater")
    result = {
        "name": rules["artifactName"],
        "file": require_relative_file(owner["file"], "$.artifact.file"),
        "kind": "file",
        "format": rules["format"],
        "sha256": digest,
        "sizeBytes": require_positive_int(owner["sizeBytes"], "$.artifact.sizeBytes"),
        "packageBinding": package_binding(owner["packageBinding"], platform_value["name"]),
        "signing": signing(owner["signing"], platform_value["name"], evidence, manifest=True),
    }
    payload = result["packageBinding"]["payload"]
    if platform_value["name"] == "android" and (payload["sha256"], payload["sizeBytes"]) != (digest, result["sizeBytes"]):
        reject("tampered-payload", "$.artifact.packageBinding.payload", "Android APK bytes must be the installed package bytes")
    return result


def feed(value: Any, platform_value: Mapping[str, Any], release_value: Mapping[str, Any], artifact_value: Mapping[str, Any]) -> dict[str, Any]:
    owner = require_object(value, "$.feed")
    require_keys(owner, ("url", "format", "artifactUrl", "artifactSha256", "predecessor"), "$.feed")
    platform_name = platform_value["name"]
    channel = release_value["channel"]
    rules = PLATFORM_RULES[platform_name]
    feed_url = require_string(owner["url"], "$.feed.url")
    artifact_url = require_string(owner["artifactUrl"], "$.feed.artifactUrl")
    parsed_feed = urlparse(feed_url)
    parsed_artifact = urlparse(artifact_url)
    filename = "appcast.xml" if platform_name in {"macos", "windows"} else "update.json"
    expected_feed_path = "/updates/%s/%s/%s" % (platform_name, channel, filename)
    expected_artifact_path = "/updates/%s/%s/%s" % (platform_name, channel, artifact_value["file"])
    for parsed, expected, path in (
        (parsed_feed, expected_feed_path, "$.feed.url"),
        (parsed_artifact, expected_artifact_path, "$.feed.artifactUrl"),
    ):
        if (
            parsed.scheme != "https"
            or parsed.netloc != "superconnect.geminihe.org"
            or parsed.path != expected
            or parsed.params
            or parsed.query
            or parsed.fragment
        ):
            reject("wrong-channel", path, "URL is outside the exact platform/channel route")
    if owner["format"] != rules["updater"]["feedFormat"] or owner["artifactSha256"] != artifact_value["sha256"]:
        reject("feed-binding", "$.feed", "feed format or artifact hash differs")
    predecessor = owner["predecessor"]
    normalized_predecessor = None
    if predecessor is not None:
        previous = require_object(predecessor, "$.feed.predecessor")
        require_keys(previous, ("releaseId", "version", "build", "snapshotSha256"), "$.feed.predecessor")
        normalized_predecessor = {
            "releaseId": require_string(previous["releaseId"], "$.feed.predecessor.releaseId", True),
            "version": require_string(previous["version"], "$.feed.predecessor.version", True),
            "build": require_string(previous["build"], "$.feed.predecessor.build", True),
            "snapshotSha256": sha256(previous["snapshotSha256"], "$.feed.predecessor.snapshotSha256"),
        }
    return {
        "url": feed_url,
        "format": rules["updater"]["feedFormat"],
        "artifactUrl": artifact_url,
        "artifactSha256": artifact_value["sha256"],
        "predecessor": normalized_predecessor,
    }


def version_key(platform_name: str, build: str, path: str) -> tuple[int, ...]:
    pattern = {
        "macos": MAC_BUILD_RE,
        "windows": WINDOWS_BUILD_RE,
        "android": ANDROID_BUILD_RE,
    }[platform_name]
    if not isinstance(build, str) or not pattern.fullmatch(build):
        reject("native-build", path, "build is not valid for the selected updater")
    values = tuple(int(part) for part in build.split("."))
    width = {"macos": 3, "windows": 4, "android": 1}[platform_name]
    return values + (0,) * (width - len(values))
