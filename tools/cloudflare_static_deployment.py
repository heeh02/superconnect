#!/usr/bin/env python3
"""Build and verify the Cloudflare-specific upload directory for the public site."""

from __future__ import annotations

import argparse
import hashlib
import os
import shutil
import tempfile
from pathlib import Path

from privacy_support_pack import PackError, validate_pack


ROOT = Path(__file__).resolve().parents[1]
HEADERS = ROOT / (
    "release/submission/mac-harmony/privacy-support/hosting/"
    "cloudflare-workers/_headers"
)
REQUIRED_HEADER_LINES = (
    "Cache-Control: no-transform, public, max-age=300",
    "Content-Security-Policy: default-src 'self';",
    "Permissions-Policy: camera=(), geolocation=(), microphone=(), payment=(), usb=()",
    "Referrer-Policy: no-referrer",
    "X-Content-Type-Options: nosniff",
    "X-Frame-Options: DENY",
    "https://superconnect-site.905125650.workers.dev/*",
    "X-Robots-Tag: noindex, nofollow, noarchive",
)


class DeploymentError(ValueError):
    pass


def fail(code: str) -> None:
    raise DeploymentError(code)


def digest(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def regular_bytes(path: Path, code: str) -> bytes:
    try:
        metadata = path.lstat()
        raw = path.read_bytes()
    except OSError:
        fail(code + ":read")
    if path.is_symlink() or not path.is_file() or metadata.st_size <= 0:
        fail(code + ":file")
    return raw


def public_files(pack: Path) -> set[str]:
    return {
        path.relative_to(pack).as_posix()
        for path in pack.rglob("*")
        if path.is_file()
    }


def validate_headers(path: Path = HEADERS) -> bytes:
    raw = regular_bytes(path, "headers")
    try:
        body = raw.decode("utf-8")
    except UnicodeError:
        fail("headers:utf8")
    if b"\r" in raw or not raw.endswith(b"\n"):
        fail("headers:canonical-text")
    if any(line not in body for line in REQUIRED_HEADER_LINES):
        fail("headers:contract")
    return raw


def content_set(files: list[tuple[str, bytes]]) -> str:
    value = hashlib.sha256(b"superconnect-cloudflare-static-deployment-v1\0")
    for relative, raw in sorted(files):
        value.update(relative.encode("utf-8") + b"\0")
        value.update(digest(raw).encode("ascii") + b"\n")
    return value.hexdigest()


def validate_deployment(deployment: Path, pack: Path) -> str:
    try:
        validate_pack(pack, require_offline_ready=True)
    except PackError as error:
        fail("pack:" + error.code)
    if deployment.is_symlink() or not deployment.is_dir():
        fail("deployment:root")
    expected = public_files(pack) | {"_headers"}
    actual = public_files(deployment)
    paths = tuple(deployment.rglob("*"))
    expected_dirs = {p.relative_to(pack) for p in pack.rglob("*") if p.is_dir()}
    actual_dirs = {p.relative_to(deployment) for p in paths if p.is_dir()}
    if (actual != expected or actual_dirs != expected_dirs or
            any(p.is_symlink() or not (p.is_dir() or p.is_file()) for p in paths)):
        fail("deployment:exact-set")
    files: list[tuple[str, bytes]] = []
    for relative in sorted(public_files(pack)):
        source = regular_bytes(pack / relative, "pack-file")
        served = regular_bytes(deployment / relative, "deployment-file")
        if source != served:
            fail("deployment:pack-drift:" + relative)
        files.append((relative, served))
    headers = validate_headers()
    if regular_bytes(deployment / "_headers", "deployment-headers") != headers:
        fail("deployment:headers-drift")
    files.append(("_headers", headers))
    return content_set(files)


def generate(pack: Path, output: Path) -> str:
    try:
        validate_pack(pack, require_offline_ready=True)
    except PackError as error:
        fail("pack:" + error.code)
    validate_headers()
    output_parent = output.parent.resolve()
    target = output_parent / output.name
    if output.is_symlink() or target.exists():
        fail("output:exists")
    output_parent.mkdir(parents=True, exist_ok=True)
    stage = Path(tempfile.mkdtemp(prefix=".cloudflare-static.", dir=output_parent))
    try:
        for relative in sorted(public_files(pack)):
            destination = stage / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_bytes(regular_bytes(pack / relative, "pack-file"))
        (stage / "_headers").write_bytes(validate_headers())
        value = validate_deployment(stage, pack)
        os.replace(stage, target)
        return value
    except Exception:
        shutil.rmtree(stage, ignore_errors=True)
        raise


def main() -> int:
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="command", required=True)
    build = commands.add_parser("generate")
    build.add_argument("--pack", type=Path, required=True)
    build.add_argument("--output", type=Path, required=True)
    check = commands.add_parser("check")
    check.add_argument("--pack", type=Path, required=True)
    check.add_argument("--deployment", type=Path, required=True)
    args = parser.parse_args()
    try:
        if args.command == "generate":
            value = generate(args.pack, args.output)
            print("cloudflare_static_deployment_generated contentSetSha256=%s output=%s" % (
                value, args.output.resolve()))
        else:
            value = validate_deployment(args.deployment, args.pack)
            print("cloudflare_static_deployment_ok contentSetSha256=" + value)
    except DeploymentError as error:
        print("cloudflare_static_deployment_invalid:" + str(error))
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
