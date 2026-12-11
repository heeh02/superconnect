#!/usr/bin/env python3
"""Generate and safely advance one platform-native Direct update feed.

Artifacts and inspection receipts remain immutable. A stable feed path may be
atomically replaced only when its exact predecessor is present, retained as a
content-addressed snapshot, and older under the selected native build ordering.
"""
from __future__ import annotations

import argparse
import email.utils
import hashlib
import json
import os
import sys
import tempfile
import xml.etree.ElementTree as ET
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Iterator, Mapping, Optional

from direct_update_feed_v1_predecessor import (
    FEED_CONTRACT,
    SC_NS,
    SPARKLE_NS,
    check_predecessor,
)
from release_manifest import ReleaseManifestError, reject
from release_manifest_direct_v4 import (
    CommandNativeInspector,
    NativeInspector,
    load_and_validate_manifest,
)
MAX_FEED_BYTES = 4 * 1024 * 1024
ET.register_namespace("sc", SC_NS)
ET.register_namespace("sparkle", SPARKLE_NS)


def _ancestors_are_safe(path: Path) -> None:
    current = path.absolute()
    while True:
        if current.is_symlink():
            reject("feed-path-symlink", str(path), "feed path cannot traverse a symlink")
        if current.parent == current:
            return
        current = current.parent


def _stable_read(path: Path, code: str) -> bytes:
    _ancestors_are_safe(path)
    if path.is_symlink() or not path.is_file():
        reject(code, str(path), "expected one regular feed file")
    before = path.stat()
    if before.st_size < 1 or before.st_size > MAX_FEED_BYTES:
        reject(code, str(path), "feed size is outside the accepted bound")
    raw = path.read_bytes()
    after = path.stat()
    identity = lambda value: (value.st_dev, value.st_ino, value.st_size, value.st_mtime_ns)
    if identity(before) != identity(after) or len(raw) != before.st_size:
        reject(code, str(path), "feed changed while it was read")
    return raw


def _fsync_directory(path: Path) -> None:
    _ancestors_are_safe(path)
    if os.name != "posix" or not hasattr(os, "O_DIRECTORY"):
        reject(
            "feed-durability",
            str(path),
            "durable feed publication requires a POSIX directory fsync",
        )
    flags = os.O_RDONLY | os.O_DIRECTORY | getattr(os, "O_CLOEXEC", 0)
    try:
        descriptor = os.open(path, flags)
        try:
            os.fsync(descriptor)
        finally:
            os.close(descriptor)
    except OSError as error:
        reject("feed-durability", str(path), str(error))


def _ensure_directory(path: Path) -> None:
    missing: list[Path] = []
    current = path.absolute()
    while not current.exists():
        missing.append(current)
        if current.parent == current:
            reject("feed-durability", str(path), "no existing directory anchor")
        current = current.parent
    _ancestors_are_safe(current)
    if not current.is_dir():
        reject("feed-durability", str(current), "directory anchor is not a directory")
    for directory in reversed(missing):
        try:
            os.mkdir(directory, 0o755)
        except OSError as error:
            reject("feed-durability", str(directory), str(error))
        _fsync_directory(directory.parent)


def _write_atomic(path: Path, raw: bytes, *, replace: bool) -> None:
    _ancestors_are_safe(path)
    if path.is_symlink() or (path.exists() and not replace):
        reject("feed-output", str(path), "feed output must be new or predecessor-checked")
    _ensure_directory(path.parent)
    _ancestors_are_safe(path.parent)
    temporary = ""
    try:
        with tempfile.NamedTemporaryFile(
            mode="wb", dir=path.parent, prefix=".direct-feed-v1.", delete=False
        ) as output:
            temporary = output.name
            output.write(raw)
            output.flush()
            os.fsync(output.fileno())
        if replace:
            os.replace(temporary, path)
            temporary = ""
        else:
            os.link(temporary, path)
            Path(temporary).unlink()
            temporary = ""
        _fsync_directory(path.parent)
    except (FileExistsError, OSError) as error:
        reject("feed-output", str(path), str(error))
    finally:
        if temporary:
            Path(temporary).unlink(missing_ok=True)


@contextmanager
def _locked(output: Path) -> Iterator[None]:
    _ensure_directory(output.parent)
    _fsync_directory(output.parent)
    _ancestors_are_safe(output.parent)
    lock = output.parent / (".%s.direct-v1.lock" % output.name)
    descriptor = -1
    try:
        descriptor = os.open(lock, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    except (FileExistsError, OSError) as error:
        reject("feed-lock", str(lock), str(error))
    try:
        os.write(descriptor, ("%d\n" % os.getpid()).encode("ascii"))
        os.fsync(descriptor)
        os.close(descriptor)
        descriptor = -1
        yield
    finally:
        if descriptor >= 0:
            os.close(descriptor)
        lock.unlink(missing_ok=True)


def _snapshot_path(output: Path, digest: str) -> Path:
    suffix = ".json" if output.suffix == ".json" else ".xml"
    return output.parent / "snapshots" / ("%s-%s%s" % (output.stem, digest, suffix))


def _snapshot(raw: bytes, output: Path) -> Path:
    digest = hashlib.sha256(raw).hexdigest()
    destination = _snapshot_path(output, digest)
    _ensure_directory(destination.parent)
    if destination.exists() or destination.is_symlink():
        if destination.is_symlink() or _stable_read(destination, "feed-snapshot-conflict") != raw:
            reject("feed-snapshot-conflict", str(destination), "snapshot bytes differ at a content-addressed path")
        _fsync_directory(destination.parent)
    else:
        _write_atomic(destination, raw, replace=False)
    return destination


def _rss(document: Mapping[str, Any], digest: str) -> bytes:
    release = document["release"]
    platform = document["platform"]
    artifact = document["artifact"]
    feed = document["feed"]
    root = ET.Element("rss", {"version": "2.0"})
    channel = ET.SubElement(root, "channel")
    ET.SubElement(channel, "title").text = "Superconnect Standard %s" % platform["name"]
    ET.SubElement(channel, "link").text = "https://superconnect.geminihe.org/"
    ET.SubElement(channel, "description").text = "Superconnect Standard Direct updates"
    for name, value in (
        ("profile", "direct"),
        ("platform", platform["name"]),
        ("channel", release["channel"]),
        ("evidenceClass", document["evidenceClass"]),
        ("manifestSha256", digest),
    ):
        ET.SubElement(channel, "{%s}%s" % (SC_NS, name)).text = value
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = "Superconnect %s" % release["version"]
    ET.SubElement(item, "guid", {"isPermaLink": "false"}).text = (
        "superconnect.direct.v4.%s" % release["id"]
    )
    created = datetime.strptime(release["createdAtUtc"], "%Y-%m-%dT%H:%M:%SZ").replace(
        tzinfo=timezone.utc
    )
    ET.SubElement(item, "pubDate").text = email.utils.format_datetime(created, usegmt=True)
    for name, value in (
        ("releaseId", release["id"]),
        ("installedId", platform["installedIdentity"]["id"]),
        ("architectures", ",".join(platform["architectures"])),
        ("artifactSha256", artifact["sha256"]),
        ("packageFormat", artifact["format"]),
        ("packageSignerSha256", artifact["signing"]["signerSha256"]),
    ):
        ET.SubElement(item, "{%s}%s" % (SC_NS, name)).text = value
    ET.SubElement(item, "{%s}version" % SPARKLE_NS).text = release["build"]
    ET.SubElement(item, "{%s}shortVersionString" % SPARKLE_NS).text = release["version"]
    if release["channel"] == "beta":
        ET.SubElement(item, "{%s}channel" % SPARKLE_NS).text = "beta"
    if feed["predecessor"] is not None:
        ET.SubElement(item, "{%s}predecessorSnapshotSha256" % SC_NS).text = (
            feed["predecessor"]["snapshotSha256"]
        )
    attributes = {
        "url": feed["artifactUrl"],
        "length": str(artifact["sizeBytes"]),
        "type": "application/octet-stream",
    }
    update_signature = artifact["signing"]["updateSignature"]
    if update_signature is not None:
        attributes["{%s}edSignature" % SPARKLE_NS] = update_signature["value"]
        ET.SubElement(item, "{%s}updatePublicKeySha256" % SC_NS).text = (
            update_signature["publicKeySha256"]
        )
    ET.SubElement(item, "enclosure", attributes)
    return b'<?xml version="1.0" encoding="UTF-8"?>\n' + ET.tostring(
        root, encoding="utf-8", short_empty_elements=True
    ) + b"\n"


def _android_json(document: Mapping[str, Any], digest: str) -> bytes:
    release = document["release"]
    platform = document["platform"]
    artifact = document["artifact"]
    feed = document["feed"]
    value = {
        "contract": FEED_CONTRACT,
        "profile": "direct",
        "platform": "android",
        "architectures": platform["architectures"],
        "channel": release["channel"],
        "evidenceClass": document["evidenceClass"],
        "manifestSha256": digest,
        "release": {
            "id": release["id"],
            "versionName": release["version"],
            "versionCode": int(release["build"]),
            "installedIdentity": platform["installedIdentity"],
        },
        "package": {
            "url": feed["artifactUrl"],
            "format": artifact["format"],
            "sha256": artifact["sha256"],
            "sizeBytes": artifact["sizeBytes"],
            "installedIdentity": platform["installedIdentity"],
            "signerSha256": artifact["signing"]["signerSha256"],
        },
        "predecessorSnapshotSha256": (
            None if feed["predecessor"] is None else feed["predecessor"]["snapshotSha256"]
        ),
    }
    return (
        json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")) + "\n"
    ).encode()


def _feed_bytes(document: Mapping[str, Any], digest: str) -> bytes:
    return (
        _android_json(document, digest)
        if document["platform"]["name"] == "android"
        else _rss(document, digest)
    )


def generate_feed(
    manifest_path: Path,
    output_path: Path,
    *,
    fixture: bool,
    native_inspector: Optional[NativeInspector] = None,
    previous_feed: Optional[Path] = None,
) -> dict[str, Any]:
    snapshot: Optional[Path] = None
    with _locked(output_path):
        manifest_before = _stable_read(manifest_path, "manifest-unreadable")
        document = load_and_validate_manifest(
            manifest_path,
            require_native=not fixture,
            native_inspector=native_inspector,
        )
        expected_evidence = "fixture" if fixture else "native"
        if document["evidenceClass"] != expected_evidence:
            reject("inspection-evidence", "$.evidenceClass", "feed mode differs from manifest evidence")
        expected_name = (
            "update.json"
            if document["platform"]["name"] == "android"
            else "appcast.xml"
        )
        if output_path.name != expected_name:
            reject("feed-output", str(output_path), "output name differs from the native feed format")
        manifest_after = _stable_read(manifest_path, "manifest-unreadable")
        if manifest_after != manifest_before:
            reject("manifest-mutated", str(manifest_path), "manifest changed during validation")
        digest = hashlib.sha256(manifest_before).hexdigest()
        predecessor = document["feed"]["predecessor"]
        current = _stable_read(output_path, "feed-output") if output_path.exists() else None
        supplied = None
        if previous_feed is not None:
            supplied = _stable_read(previous_feed, "feed-predecessor")
        if predecessor is None:
            if current is not None or supplied is not None:
                reject("feed-predecessor-unexpected", "$.feed.predecessor", "initial feed cannot replace or name a predecessor")
        else:
            prior = current if current is not None else supplied
            if prior is None:
                reject("feed-predecessor-required", "$.feed.predecessor", "advancing feed requires exact predecessor bytes")
            if current is not None and supplied is not None and supplied != current:
                reject("feed-predecessor", str(previous_feed), "supplied predecessor differs from current feed")
            check_predecessor(prior, predecessor, document)
            snapshot = _snapshot(prior, output_path)
        raw = _feed_bytes(document, digest)
        if current is not None and _stable_read(output_path, "feed-concurrent") != current:
            reject("feed-concurrent", str(output_path), "current feed changed before replacement")
        _write_atomic(output_path, raw, replace=current is not None)
    return {
        "path": output_path,
        "sha256": hashlib.sha256(raw).hexdigest(),
        "manifestSha256": digest,
        "evidenceClass": document["evidenceClass"],
        "releaseId": document["release"]["id"],
        "predecessor": predecessor,
        "snapshot": snapshot,
    }


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--manifest", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--previous-feed", type=Path)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--fixture", action="store_true")
    mode.add_argument("--native-inspector", type=Path)
    parser.add_argument("--expected-native-inspector-sha256")
    return parser.parse_args(argv)


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    try:
        if bool(args.native_inspector) != bool(args.expected_native_inspector_sha256):
            reject(
                "native-inspector-identity",
                "--expected-native-inspector-sha256",
                "native inspector executable and independent SHA-256 pin are both required",
            )
        inspector = (
            CommandNativeInspector(
                args.native_inspector, args.expected_native_inspector_sha256
            )
            if args.native_inspector
            else None
        )
        result = generate_feed(
            args.manifest,
            args.output,
            fixture=args.fixture,
            native_inspector=inspector,
            previous_feed=args.previous_feed,
        )
    except (ReleaseManifestError, OSError, ValueError) as error:
        print(
            "direct-update-feed-v1-invalid code=%s detail=%s"
            % (getattr(error, "code", "io"), getattr(error, "detail", str(error))),
            file=sys.stderr,
        )
        return 1
    print(
        "direct-update-feed-v1-generated release=%s evidence=%s feedSha256=%s "
        "manifestSha256=%s output=%s"
        % (
            result["releaseId"],
            result["evidenceClass"],
            result["sha256"],
            result["manifestSha256"],
            result["path"],
        )
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
