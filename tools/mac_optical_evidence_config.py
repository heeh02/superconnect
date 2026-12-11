#!/usr/bin/env python3
"""Create one strict, short-lived Mac optical-evidence QA launch contract."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import plistlib
import re
import stat
import sys
import time
from pathlib import Path

SHA40 = re.compile(r"^[0-9a-f]{40}$")
SHA256 = re.compile(r"^[0-9a-f]{64}$")
CONTRACT = "superconnect.mac-optical-evidence-launch.v1"
CONSUMED_SUFFIX = ".superconnect-consumed-v1"


def reject(message: str) -> "NoReturn":
    raise ValueError(message)


def domain_hash(domain: str, parts: list[bytes]) -> str:
    digest = hashlib.sha256()
    digest.update(domain.encode("utf-8") + b"\0")
    for part in parts:
        digest.update(len(part).to_bytes(8, "big"))
        digest.update(part)
    return digest.hexdigest()


def peer_identity_hash(identity: str) -> str:
    return domain_hash("superconnect.mac-optical-peer-identity.v1", [identity.encode("utf-8")])


def secure_peer_identity(path: Path) -> str:
    parent, name = open_private_parent(path)
    try:
        descriptor = os.open(
            name, os.O_RDONLY | os.O_CLOEXEC | getattr(os, "O_NOFOLLOW", 0), dir_fd=parent
        )
        try:
            status = os.fstat(descriptor)
            if not stat.S_ISREG(status.st_mode) or status.st_uid != os.geteuid():
                reject("peer identity file must be a same-owner regular file")
            if stat.S_IMODE(status.st_mode) != 0o600 or status.st_nlink != 1:
                reject("peer identity file must have mode 0600 and one link")
            if status.st_size <= 0 or status.st_size > 4096:
                reject("peer identity file has invalid size")
            raw = os.read(descriptor, 4097)
            after = os.fstat(descriptor)
        finally:
            os.close(descriptor)
    finally:
        os.close(parent)
    if after.st_dev != status.st_dev or after.st_ino != status.st_ino or len(raw) != status.st_size:
        reject("peer identity file changed while reading")
    try:
        value = raw.decode("utf-8")
    except UnicodeDecodeError as error:
        raise ValueError("peer identity must be UTF-8") from error
    if not value or any(ord(character) < 0x21 for character in value):
        reject("peer identity must be one nonempty line without whitespace/control bytes")
    return value


def app_identity(app: Path) -> tuple[str, str, str]:
    if not app.is_absolute() or Path(os.path.realpath(app)) != app:
        reject("app must be an absolute no-symlink path")
    info_path = app / "Contents" / "Info.plist"
    info_status = os.lstat(info_path)
    if not stat.S_ISREG(info_status.st_mode) or info_status.st_nlink != 1:
        reject("app Info.plist must be a one-link regular file")
    info_descriptor = os.open(
        info_path, os.O_RDONLY | os.O_CLOEXEC | getattr(os, "O_NOFOLLOW", 0)
    )
    try:
        with os.fdopen(os.dup(info_descriptor), "rb") as stream:
            info = plistlib.load(stream)
        info_after = os.fstat(info_descriptor)
    finally:
        os.close(info_descriptor)
    if (info_status.st_dev, info_status.st_ino, info_status.st_size, info_status.st_mtime_ns) != (
        info_after.st_dev, info_after.st_ino, info_after.st_size, info_after.st_mtime_ns
    ):
        reject("app Info.plist changed while reading")
    source_sha = info.get("SuperconnectBuildGitCommit")
    bundle_id = info.get("CFBundleIdentifier")
    executable_name = info.get("CFBundleExecutable")
    if info.get("SuperconnectBuildGitDirty") is not False or not SHA40.fullmatch(source_sha or ""):
        reject("app must identify one clean source SHA")
    if not isinstance(bundle_id, str) or not bundle_id or not isinstance(executable_name, str):
        reject("app bundle identity is incomplete")
    executable = app / "Contents" / "MacOS" / executable_name
    status = os.lstat(executable)
    if not stat.S_ISREG(status.st_mode):
        reject("app executable is not a regular file")
    descriptor = os.open(
        executable, os.O_RDONLY | os.O_CLOEXEC | getattr(os, "O_NOFOLLOW", 0)
    )
    digest = hashlib.sha256()
    try:
        before = os.fstat(descriptor)
        while True:
            chunk = os.read(descriptor, 1 << 20)
            if not chunk:
                break
            digest.update(chunk)
        after = os.fstat(descriptor)
    finally:
        os.close(descriptor)
    if (before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns) != (
        after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns
    ):
        reject("app executable changed while hashing")
    return source_sha, bundle_id, digest.hexdigest()


def open_private_parent(output: Path) -> tuple[int, str]:
    if not output.is_absolute() or str(output) != "/" + "/".join(output.parts[1:]):
        reject("output must be a canonical absolute path")
    components = output.parts[1:]
    if len(components) < 2 or any(component in ("", ".", "..") for component in components):
        reject("output path is invalid")
    descriptor = os.open("/", os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
    try:
        for component in components[:-1]:
            next_descriptor = os.open(
                component,
                os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC | getattr(os, "O_NOFOLLOW", 0),
                dir_fd=descriptor,
            )
            os.close(descriptor)
            descriptor = next_descriptor
        status = os.fstat(descriptor)
        if status.st_uid != os.geteuid() or stat.S_IMODE(status.st_mode) != 0o700:
            reject("output parent must be same-owner mode 0700")
        return descriptor, components[-1]
    except Exception:
        os.close(descriptor)
        raise


def create_contract(arguments: argparse.Namespace) -> dict[str, object]:
    if not SHA256.fullmatch(arguments.session_id_sha256):
        reject("session-id-sha256 must be lowercase SHA-256")
    if arguments.receiver_generation <= 0 or arguments.host_generation <= 0:
        reject("generations must be positive")
    if not 1 <= arguments.valid_for_seconds <= 600:
        reject("valid-for-seconds must be within 1..600")
    source_sha, bundle_id, executable_sha = app_identity(arguments.app)
    peer_hash = peer_identity_hash(secure_peer_identity(arguments.peer_identity_file))
    return {
        "contract": CONTRACT,
        "sourceSha": source_sha,
        "bundleIdentifier": bundle_id,
        "executableSha256": executable_sha,
        "sessionIdSha256": arguments.session_id_sha256,
        "receiverGeneration": arguments.receiver_generation,
        "expectedPeerIdentityHashSha256": peer_hash,
        "expectedHostConnectionGeneration": arguments.host_generation,
        "expiresAtUnixSeconds": int(time.time()) + arguments.valid_for_seconds,
    }


def write_contract(output: Path, document: dict[str, object]) -> None:
    parent, name = open_private_parent(output)
    try:
        try:
            os.stat(name + CONSUMED_SUFFIX, dir_fd=parent, follow_symlinks=False)
        except FileNotFoundError:
            pass
        else:
            reject("adjacent consume receipt already exists")
        descriptor = os.open(
            name,
            os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_CLOEXEC | getattr(os, "O_NOFOLLOW", 0),
            0o600,
            dir_fd=parent,
        )
        try:
            payload = (json.dumps(document, sort_keys=True, separators=(",", ":")) + "\n").encode()
            offset = 0
            while offset < len(payload):
                try:
                    written = os.write(descriptor, payload[offset:])
                except InterruptedError:
                    continue
                if written <= 0:
                    raise OSError("config write made no progress")
                offset += written
            os.fchmod(descriptor, 0o600)
            os.fsync(descriptor)
        finally:
            os.close(descriptor)
        os.fsync(parent)
    finally:
        os.close(parent)


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--session-id-sha256", required=True)
    parser.add_argument("--receiver-generation", type=int, required=True)
    parser.add_argument("--peer-identity-file", type=Path, required=True)
    parser.add_argument("--host-generation", type=int, default=2)
    parser.add_argument("--valid-for-seconds", type=int, default=300)
    return parser.parse_args(argv)


def main(argv: list[str]) -> int:
    try:
        arguments = parse_args(argv)
        write_contract(arguments.output, create_contract(arguments))
    except (OSError, ValueError) as error:
        print(f"mac_optical_evidence_config_rejected:{error}", file=sys.stderr)
        return 1
    print("mac_optical_evidence_config_created")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
