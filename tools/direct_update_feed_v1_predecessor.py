"""Parse and verify the exact predecessor of a Direct native update feed."""

from __future__ import annotations

import hashlib
import json
import xml.etree.ElementTree as ET
from typing import Any, Mapping
from urllib.parse import urlparse

from release_manifest import reject, require_keys, require_object
from release_manifest_direct_v4_contract import PLATFORM_RULES, SHA256_RE, version_key


FEED_CONTRACT = {"name": "superconnect.direct-update-feed", "version": 1}
SC_NS = "https://superconnect.geminihe.org/schemas/direct-update-feed-v1"
SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"


def _child_text(owner: ET.Element, namespace: str, name: str) -> str:
    children = owner.findall("{%s}%s" % (namespace, name))
    if len(children) != 1 or children[0].text is None or children[0].text != children[0].text.strip():
        reject(
            "feed-predecessor",
            "$.previousFeed",
            "appcast is missing one canonical %s field" % name,
        )
    return children[0].text


def _rss_identity(raw: bytes) -> dict[str, Any]:
    try:
        root = ET.fromstring(raw)
    except ET.ParseError as error:
        reject("feed-predecessor", "$.previousFeed", str(error))
    if root.tag != "rss" or root.attrib != {"version": "2.0"}:
        reject("feed-predecessor", "$.previousFeed", "expected one RSS 2.0 appcast")
    channels = root.findall("channel")
    if len(channels) != 1:
        reject("feed-predecessor", "$.previousFeed", "expected one appcast channel")
    channel = channels[0]
    items = channel.findall("item")
    if len(items) != 1:
        reject("feed-predecessor", "$.previousFeed", "expected one appcast item")
    item = items[0]
    enclosures = item.findall("enclosure")
    if len(enclosures) != 1:
        reject("feed-predecessor", "$.previousFeed", "expected one appcast enclosure")
    enclosure = enclosures[0]
    signature = enclosure.get("{%s}edSignature" % SPARKLE_NS)
    result = {
        "profile": _child_text(channel, SC_NS, "profile"),
        "platform": _child_text(channel, SC_NS, "platform"),
        "channel": _child_text(channel, SC_NS, "channel"),
        "evidenceClass": _child_text(channel, SC_NS, "evidenceClass"),
        "manifestSha256": _child_text(channel, SC_NS, "manifestSha256"),
        "releaseId": _child_text(item, SC_NS, "releaseId"),
        "version": _child_text(item, SPARKLE_NS, "shortVersionString"),
        "build": _child_text(item, SPARKLE_NS, "version"),
        "installedId": _child_text(item, SC_NS, "installedId"),
        "architectures": _child_text(item, SC_NS, "architectures").split(","),
        "artifactSha256": _child_text(item, SC_NS, "artifactSha256"),
        "artifactUrl": enclosure.get("url"),
        "artifactSize": enclosure.get("length"),
        "artifactFormat": _child_text(item, SC_NS, "packageFormat"),
        "packageSignerSha256": _child_text(item, SC_NS, "packageSignerSha256"),
        "updatePublicKeySha256": (
            _child_text(item, SC_NS, "updatePublicKeySha256")
            if signature is not None
            else None
        ),
    }
    native_channels = item.findall("{%s}channel" % SPARKLE_NS)
    if (
        result["channel"] == "beta"
        and (len(native_channels) != 1 or native_channels[0].text != "beta")
    ) or (result["channel"] == "stable" and native_channels):
        reject(
            "feed-predecessor",
            "$.previousFeed",
            "Sparkle channel differs from the Direct route",
        )
    return result


def _android_identity(raw: bytes) -> dict[str, Any]:
    try:
        value = json.loads(raw.decode("utf-8"))
    except (UnicodeError, json.JSONDecodeError) as error:
        reject("feed-predecessor", "$.previousFeed", str(error))
    canonical = (
        json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
        + "\n"
    ).encode()
    if raw != canonical:
        reject(
            "feed-predecessor",
            "$.previousFeed",
            "Android predecessor feed must use canonical JSON",
        )
    root = require_object(value, "$.previousFeed")
    require_keys(
        root,
        (
            "contract", "profile", "platform", "architectures", "channel", "evidenceClass",
            "manifestSha256", "release", "package", "predecessorSnapshotSha256",
        ),
        "$.previousFeed",
    )
    release = require_object(root["release"], "$.previousFeed.release")
    require_keys(
        release,
        ("id", "versionName", "versionCode", "installedIdentity"),
        "$.previousFeed.release",
    )
    package = require_object(root["package"], "$.previousFeed.package")
    require_keys(
        package,
        ("url", "format", "sha256", "sizeBytes", "installedIdentity", "signerSha256"),
        "$.previousFeed.package",
    )
    installed = require_object(
        release["installedIdentity"], "$.previousFeed.release.installedIdentity"
    )
    if root["contract"] != FEED_CONTRACT or package["installedIdentity"] != installed:
        reject(
            "feed-predecessor",
            "$.previousFeed",
            "Android feed contract or installed identity differs",
        )
    return {
        "profile": root["profile"],
        "platform": root["platform"],
        "architectures": root["architectures"],
        "channel": root["channel"],
        "evidenceClass": root["evidenceClass"],
        "manifestSha256": root["manifestSha256"],
        "releaseId": release["id"],
        "version": release["versionName"],
        "build": str(release["versionCode"]),
        "installedId": installed.get("id"),
        "artifactSha256": package["sha256"],
        "artifactUrl": package["url"],
        "artifactSize": package["sizeBytes"],
        "artifactFormat": package["format"],
        "packageSignerSha256": package["signerSha256"],
        "updatePublicKeySha256": None,
    }


def check_predecessor(
    raw: bytes,
    expected: Mapping[str, Any],
    document: Mapping[str, Any],
) -> None:
    if hashlib.sha256(raw).hexdigest() != expected["snapshotSha256"]:
        reject(
            "feed-predecessor",
            "$.feed.predecessor.snapshotSha256",
            "predecessor snapshot bytes differ",
        )
    platform = document["platform"]["name"]
    previous = _android_identity(raw) if platform == "android" else _rss_identity(raw)
    signing = document["artifact"]["signing"]
    rules = PLATFORM_RULES[platform]
    expected_update_key = (
        signing["updateSignature"]["publicKeySha256"]
        if signing["updateSignature"] is not None
        else None
    )
    expected_artifact_url = (
        "https://superconnect.geminihe.org/updates/%s/%s/artifacts/%s/"
        "superconnect-standard-%s.%s"
        % (
            platform,
            document["release"]["channel"],
            platform,
            previous["artifactSha256"],
            rules["extension"],
        )
    )
    parsed_url = (
        urlparse(previous["artifactUrl"])
        if isinstance(previous["artifactUrl"], str)
        else None
    )
    if (
        previous["profile"] != "direct"
        or previous["platform"] != platform
        or previous["channel"] != document["release"]["channel"]
        or previous["evidenceClass"] != document["evidenceClass"]
        or previous["releaseId"] != expected["releaseId"]
        or previous["version"] != expected["version"]
        or previous["build"] != expected["build"]
        or previous["installedId"] != document["platform"]["installedIdentity"]["id"]
        or previous["architectures"] != document["platform"]["architectures"]
        or previous["packageSignerSha256"] != signing["signerSha256"]
        or previous["updatePublicKeySha256"] != expected_update_key
        or previous["artifactFormat"] != rules["format"]
        or previous["artifactUrl"] != expected_artifact_url
        or parsed_url is None
        or parsed_url.query
        or parsed_url.fragment
        or not SHA256_RE.fullmatch(str(previous["artifactSha256"]))
        or not SHA256_RE.fullmatch(str(previous["manifestSha256"]))
        or not str(previous["artifactSize"]).isdigit()
        or int(previous["artifactSize"]) < 1
    ):
        reject(
            "feed-predecessor",
            "$.feed.predecessor",
            "predecessor platform, channel, artifact, identity, or signer differs",
        )
    release = document["release"]
    if (
        release["id"] == previous["releaseId"]
        or document["artifact"]["sha256"] == previous["artifactSha256"]
        or version_key(platform, release["build"], "$.release.build")
        <= version_key(platform, previous["build"], "$.feed.predecessor.build")
    ):
        reject(
            "feed-not-advancing",
            "$.release",
            "release ID, artifact, and native build must advance",
        )
