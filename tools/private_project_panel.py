#!/usr/bin/env python3
"""Generate and validate the local/private Superconnect project evidence panel."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import tempfile
from pathlib import Path, PurePosixPath
from typing import Any, NoReturn


ROOT = Path(__file__).resolve().parents[1]
OWNER_ROOT = ROOT / "release/submission/mac-harmony/privacy-support/project-private"
TEMPLATE_ROOT = OWNER_ROOT / "template"
PUBLIC_SITE_ROOT = ROOT / "release/submission/mac-harmony/privacy-support/template"
SNAPSHOT_CONTRACT_V1 = "superconnect.private-project-snapshot.v1"
SNAPSHOT_CONTRACT_V2 = "superconnect.private-project-snapshot.v2"
SNAPSHOT_CONTRACTS = {SNAPSHOT_CONTRACT_V1, SNAPSHOT_CONTRACT_V2}
PANEL_CONTRACT = "superconnect.private-project-panel.v1"
PANEL_FILES = (
    "assets/actual-gui.png",
    "assets/design-gui.png",
    "assets/project.css",
    "assets/project.js",
    "data/snapshot.json",
    "index.html",
)
TEMPLATE_FILES = ("assets/project.css", "assets/project.js", "index.html")
PLATFORMS = ("macos", "android", "windows", "harmonyos")
EXPECTED_DIRECTIONS = {
    (source, receiver)
    for source in PLATFORMS
    for receiver in PLATFORMS
    if source != receiver
}
SHA256 = re.compile(r"^[0-9a-f]{64}$")
GIT_SHA = re.compile(r"^[0-9a-f]{40}$")
SAFE_PATH = re.compile(r"^[A-Za-z0-9._/-]+$")
ALLOWED_STATUSES = {
    "ACTIVE", "ACTIVE_WITH_EXTERNAL_INPUTS", "AWAITING_RERUN", "CANDIDATE_PENDING",
    "BLOCKED_ON_AUTHORIZATION_COMPOSITION",
    "HISTORICAL_LIMITED_PASS", "IDENTITY_AND_MEDIA_OPEN", "LANE_PENDING",
    "LIMITED_IMPLEMENTATION", "LOCAL_VERIFIED", "MISSING_RUNTIME_INPUT", "NOT_AVAILABLE",
    "NOT_EXECUTED_CURRENT", "NOT_RELEASED", "OPEN_FAILURE", "PARTIAL_ADOPTION",
    "PUBLISHED_PREVIEW", "RUNTIME_TARGET_MISSING", "SOURCE_BUILD_ONLY", "SOURCE_REPORTED",
    "STOPPED_BEFORE_FIRST_FRAME",
}
PRIVATE_MARKERS = ("/Users/", "/private/tmp/", "\\Users\\", "-----BEGIN", "@outlook")
PNG_MAGIC = b"\x89PNG\r\n\x1a\n"


class PanelError(ValueError):
    def __init__(self, code: str) -> None:
        super().__init__(code)
        self.code = code


def fail(code: str) -> NoReturn:
    raise PanelError(code)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def canonical(value: Any) -> bytes:
    return (json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode()


def regular_bytes(path: Path, maximum: int, code: str) -> bytes:
    try:
        metadata = path.lstat()
    except OSError:
        fail(code + ":missing")
    if path.is_symlink() or not path.is_file() or metadata.st_size <= 0 or metadata.st_size > maximum:
        fail(code + ":file")
    try:
        return path.read_bytes()
    except OSError:
        fail(code + ":read")


def object_keys(value: Any, expected: set[str], code: str) -> dict[str, Any]:
    if not isinstance(value, dict) or set(value) != expected:
        fail(code + ":keys")
    return value


def text(value: Any, code: str) -> str:
    if not isinstance(value, str) or not value or value.strip() != value:
        fail(code)
    return value


def status(value: Any, code: str) -> str:
    value = text(value, code)
    if value not in ALLOWED_STATUSES:
        fail(code)
    return value


def safe_relative(value: Any, code: str) -> str:
    value = text(value, code)
    path = PurePosixPath(value)
    if (not SAFE_PATH.fullmatch(value) or path.is_absolute() or ".." in path.parts
            or value.startswith("./") or "//" in value):
        fail(code)
    return value


def list_value(value: Any, code: str) -> list[Any]:
    if not isinstance(value, list):
        fail(code)
    return value


def reject_private_markers(value: Any) -> None:
    rendered = json.dumps(value, ensure_ascii=False)
    if any(marker.lower() in rendered.lower() for marker in PRIVATE_MARKERS):
        fail("snapshot:private-marker")


def git_file_bytes(root: Path, commit: str, relative: str) -> bytes:
    completed = subprocess.run(
        ["git", "-C", str(root), "show", commit + ":" + relative],
        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=False,
    )
    if completed.returncode != 0 or not completed.stdout or len(completed.stdout) > 4 * 1024 * 1024:
        fail("snapshot:source:git")
    return completed.stdout


def validate_snapshot(
    path: Path,
    source_root: Path = ROOT,
    external_sources: dict[str, Path] | None = None,
) -> dict[str, Any]:
    raw = regular_bytes(path, 512 * 1024, "snapshot")
    try:
        value = json.loads(raw.decode("utf-8"))
    except (UnicodeError, json.JSONDecodeError):
        fail("snapshot:json")
    document = object_keys(value, {
        "apiConsumers", "asOfDate", "contract", "dependencies", "directions",
        "guiComparisons", "headline", "platforms", "scope", "sourceCommit", "sources", "stages", "timeline",
    }, "snapshot")
    snapshot_contract = document["contract"]
    if raw != canonical(document) or snapshot_contract not in SNAPSHOT_CONTRACTS \
            or document["scope"] not in {
                "CURRENT_PROJECT_SNAPSHOT", "HISTORICAL_AUDIT_SNAPSHOT", "RECOVERY_HANDOFF_SNAPSHOT"
            } \
            or not re.fullmatch(r"20[0-9]{2}-[0-9]{2}-[0-9]{2}", text(document["asOfDate"], "snapshot:date")):
        fail("snapshot:identity")
    source_commit = text(document["sourceCommit"], "snapshot:source-commit")
    if not GIT_SHA.fullmatch(source_commit):
        fail("snapshot:source-commit")
    reject_private_markers(document)

    headline = object_keys(document["headline"], {
        "candidate", "currentStage", "dataFreshness", "historicalSuccessReference", "release",
    }, "snapshot:headline")
    for key, item in headline.items():
        text(item, "snapshot:headline:" + key)

    external_sources = external_sources or {}
    source_ids: set[str] = set()
    external_ids: set[str] = set()
    sources = list_value(document["sources"], "snapshot:sources")
    if not sources:
        fail("snapshot:sources")
    for index, item in enumerate(sources):
        if not isinstance(item, dict) or set(item) not in (
            {"id", "kind", "path", "sha256"},
            {"id", "kind", "label", "sha256"},
        ):
            fail("snapshot:source:keys")
        row = item
        source_id = text(row["id"], "snapshot:source:id")
        if source_id in source_ids:
            fail("snapshot:source:duplicate")
        source_ids.add(source_id)
        digest = text(row["sha256"], "snapshot:source:sha256")
        if not SHA256.fullmatch(digest):
            fail("snapshot:source:sha256")
        kind = text(row["kind"], "snapshot:source:kind")
        if kind == "git":
            if set(row) != {"id", "kind", "path", "sha256"}:
                fail("snapshot:source:keys")
            relative = safe_relative(row["path"], "snapshot:source:path")
            actual = git_file_bytes(source_root, source_commit, relative)
        elif kind == "external":
            if set(row) != {"id", "kind", "label", "sha256"}:
                fail("snapshot:source:keys")
            text(row["label"], "snapshot:source:label")
            external_ids.add(source_id)
            source_path = external_sources.get(source_id)
            if source_path is None:
                fail("snapshot:source:external-missing")
            actual = regular_bytes(source_path, 4 * 1024 * 1024, "snapshot:source:external")
        else:
            fail("snapshot:source:kind")
        if sha256(actual) != digest:
            fail("snapshot:source:drift")
    if set(external_sources) != external_ids:
        fail("snapshot:source:external-unclaimed")

    platform_ids: list[str] = []
    for item in list_value(document["platforms"], "snapshot:platforms"):
        platform_fields = ({"artifact", "earliestFailure", "id", "installed", "source", "status"}
                           if snapshot_contract == SNAPSHOT_CONTRACT_V1 else
                           {"artifact", "build", "device", "earliestFailure", "evidence", "id",
                            "source", "status"})
        row = object_keys(item, platform_fields, "snapshot:platform")
        platform_ids.append(text(row["id"], "snapshot:platform:id"))
        status(row["status"], "snapshot:platform:status")
        for field in platform_fields - {"id", "status", "evidence"}:
            text(row[field], "snapshot:platform:" + field)
        if "evidence" in row and text(row["evidence"], "snapshot:platform:evidence") not in source_ids:
            fail("snapshot:platform:evidence")
    if tuple(platform_ids) != PLATFORMS:
        fail("snapshot:platforms:identity")

    directions: set[tuple[str, str]] = set()
    for item in list_value(document["directions"], "snapshot:directions"):
        if not isinstance(item, dict) or set(item) not in ({"earliestFailure", "evidence", "receiver", "source", "status"},
                                                        {"earliestFailure", "evidence", "historicalResult", "receiver", "source", "status"}):
            fail("snapshot:direction:keys")
        pair = (text(item["source"], "snapshot:direction:source"),
                text(item["receiver"], "snapshot:direction:receiver"))
        if pair in directions:
            fail("snapshot:direction:duplicate")
        directions.add(pair)
        status(item["status"], "snapshot:direction:status")
        text(item["earliestFailure"], "snapshot:direction:failure")
        if (snapshot_contract == SNAPSHOT_CONTRACT_V2
                and text(item["evidence"], "snapshot:direction:evidence") not in source_ids):
            fail("snapshot:direction:evidence")
        if "historicalResult" in item:
            text(item["historicalResult"], "snapshot:direction:history")
    if directions != EXPECTED_DIRECTIONS:
        fail("snapshot:directions:identity")

    dependencies = {"label", "owner", "status", "summary"}
    apis = {"consumer", "contract", "evidence", "status", "summary"}
    if snapshot_contract == SNAPSHOT_CONTRACT_V2:
        dependencies.add("evidence")
        apis.add("api")
    for owner, required in (("stages", {"evidence", "id", "label", "status", "summary"}),
                            ("dependencies", dependencies), ("apiConsumers", apis),
                            ("timeline", {"date", "evidence", "result", "status"})):
        rows = list_value(document[owner], "snapshot:" + owner)
        if not rows:
            fail("snapshot:" + owner)
        for row in rows:
            object_keys(row, required, "snapshot:" + owner)
            status(row["status"], "snapshot:" + owner + ":status")
            for key, item in row.items():
                if key != "status":
                    text(item, "snapshot:" + owner + ":" + key)
            if (snapshot_contract == SNAPSHOT_CONTRACT_V2
                    and "evidence" in row and row["evidence"] not in source_ids):
                fail("snapshot:" + owner + ":evidence")

    gui_assets: list[str] = []
    for row in list_value(document["guiComparisons"], "snapshot:gui"):
        object_keys(row, {"asset", "evidence", "label", "summary"}, "snapshot:gui")
        gui_assets.append(text(row["asset"], "snapshot:gui:asset"))
        for key in ("evidence", "label", "summary"):
            text(row[key], "snapshot:gui:" + key)
        if snapshot_contract == SNAPSHOT_CONTRACT_V2 and row["evidence"] not in source_ids:
            fail("snapshot:gui:evidence")
    if gui_assets != ["actual-gui", "design-gui"]:
        fail("snapshot:gui:identity")
    return document


def copy_png(source: Path, destination: Path, code: str) -> None:
    raw = regular_bytes(source, 8 * 1024 * 1024, code)
    if not raw.startswith(PNG_MAGIC):
        fail(code + ":png")
    destination.write_bytes(raw)


def file_rows(root: Path) -> list[dict[str, Any]]:
    return [
        {"bytes": (root / relative).stat().st_size, "path": relative,
         "sha256": sha256((root / relative).read_bytes())}
        for relative in PANEL_FILES
    ]


def validate_panel(
    panel: Path,
    source_root: Path = ROOT,
    external_sources: dict[str, Path] | None = None,
) -> dict[str, Any]:
    if panel.is_symlink() or not panel.is_dir():
        fail("panel:root")
    actual = {
        path.relative_to(panel).as_posix()
        for path in panel.rglob("*") if path.is_file()
    }
    expected = set(PANEL_FILES) | {"panel-manifest.json"}
    if actual != expected or any(path.is_symlink() for path in panel.rglob("*")):
        fail("panel:exact-set")
    raw = regular_bytes(panel / "panel-manifest.json", 128 * 1024, "panel:manifest")
    try:
        manifest = json.loads(raw.decode())
    except (UnicodeError, json.JSONDecodeError):
        fail("panel:manifest:json")
    object_keys(manifest, {"contract", "files", "snapshot", "status"}, "panel:manifest")
    if raw != canonical(manifest) or manifest["contract"] != PANEL_CONTRACT \
            or manifest["status"] != "PRIVATE_PREVIEW":
        fail("panel:manifest:identity")
    snapshot = object_keys(manifest["snapshot"], {"asOfDate", "sha256", "sourceCommit", "sources"}, "panel:snapshot")
    snapshot_raw = regular_bytes(panel / "data/snapshot.json", 512 * 1024, "panel:snapshot")
    if snapshot["sha256"] != sha256(snapshot_raw) or not SHA256.fullmatch(snapshot["sha256"]):
        fail("panel:snapshot:hash")
    document = validate_snapshot(panel / "data/snapshot.json", source_root, external_sources)
    if (snapshot["asOfDate"] != document["asOfDate"]
            or snapshot["sourceCommit"] != document["sourceCommit"]
            or snapshot["sources"] != document["sources"]):
        fail("panel:snapshot:binding")
    if manifest["files"] != file_rows(panel):
        fail("panel:files")
    index = regular_bytes(panel / "index.html", 256 * 1024, "panel:index").decode()
    for token in ("noindex,nofollow,noarchive", "assets/project.css", "assets/project.js", "私有 · 只读"):
        if token not in index:
            fail("panel:index:contract")
    javascript = regular_bytes(panel / "assets/project.js", 512 * 1024, "panel:javascript").decode()
    if 'fetch("data/snapshot.json"' not in javascript:
        fail("panel:javascript:contract")
    return manifest


def generate(
    snapshot_path: Path,
    actual_gui: Path,
    design_gui: Path,
    output: Path,
    external_sources: dict[str, Path] | None = None,
) -> dict[str, Any]:
    document = validate_snapshot(snapshot_path, external_sources=external_sources)
    output_parent = output.parent.resolve()
    output_path = output_parent / output.name
    if output.is_symlink() or output_path.exists() or output_path.is_relative_to(PUBLIC_SITE_ROOT.resolve()):
        fail("output:unavailable")
    output_parent.mkdir(parents=True, exist_ok=True)
    stage = Path(tempfile.mkdtemp(prefix=".superconnect-project-panel.", dir=output_parent))
    try:
        for relative in TEMPLATE_FILES:
            source = TEMPLATE_ROOT / relative
            destination = stage / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_bytes(regular_bytes(source, 512 * 1024, "template"))
        snapshot_destination = stage / "data/snapshot.json"
        snapshot_destination.parent.mkdir(parents=True, exist_ok=True)
        snapshot_destination.write_bytes(canonical(document))
        copy_png(actual_gui, stage / "assets/actual-gui.png", "actual-gui")
        copy_png(design_gui, stage / "assets/design-gui.png", "design-gui")
        manifest = {
            "contract": PANEL_CONTRACT,
            "files": file_rows(stage),
            "snapshot": {
                "asOfDate": document["asOfDate"],
                "sha256": sha256(snapshot_destination.read_bytes()),
                "sourceCommit": document["sourceCommit"],
                "sources": document["sources"],
            },
            "status": "PRIVATE_PREVIEW",
        }
        (stage / "panel-manifest.json").write_bytes(canonical(manifest))
        validate_panel(stage, external_sources=external_sources)
        os.replace(stage, output_path)
        return manifest
    except Exception:
        shutil.rmtree(stage, ignore_errors=True)
        raise


def parse_external_sources(values: list[str]) -> dict[str, Path]:
    result: dict[str, Path] = {}
    for value in values:
        source_id, separator, raw_path = value.partition("=")
        if not separator or not source_id or source_id in result or not raw_path:
            fail("external-source:argument")
        result[source_id] = Path(raw_path)
    return result


def main() -> int:
    parser = argparse.ArgumentParser()
    subparsers = parser.add_subparsers(dest="command", required=True)
    generate_parser = subparsers.add_parser("generate")
    generate_parser.add_argument("--snapshot", type=Path, required=True)
    generate_parser.add_argument("--actual-gui", type=Path, required=True)
    generate_parser.add_argument("--design-gui", type=Path, required=True)
    generate_parser.add_argument("--output", type=Path, required=True)
    generate_parser.add_argument("--external-source", action="append", default=[])
    check_parser = subparsers.add_parser("check")
    check_parser.add_argument("--panel", type=Path, required=True)
    check_parser.add_argument("--external-source", action="append", default=[])
    args = parser.parse_args()
    try:
        external_sources = parse_external_sources(args.external_source)
        if args.command == "generate":
            manifest = generate(
                args.snapshot, args.actual_gui, args.design_gui, args.output, external_sources
            )
            print("private_project_panel_generated status=%s files=%d output=%s" % (
                manifest["status"], len(manifest["files"]), args.output.resolve()))
        else:
            manifest = validate_panel(args.panel, external_sources=external_sources)
            print("private_project_panel_ok status=%s files=%d" % (
                manifest["status"], len(manifest["files"])))
    except PanelError as error:
        print("private_project_panel_invalid:" + error.code)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
