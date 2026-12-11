#!/usr/bin/env python3
"""Collect Android evidence v2 without installing, starting, stopping, or deleting software."""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import re
import secrets
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Any, Dict, List, NamedTuple, NoReturn, Optional, Sequence, Tuple

from android_device_evidence_v2 import (
    AndroidEvidenceV2Error,
    COLLECTION_METHOD,
    CONTRACT_NAME,
    CONTRACT_VERSION,
    DEVICE_CLASS,
    PROVENANCE_TIER,
    REQUIRED_CAPABILITIES,
    LIMITATION,
    canonical_json,
    sha256_bytes,
    validate_document,
)
from release_manifest import ReleaseManifestError, manifest_sha256
from release_manifest_v2 import load_and_validate_manifest


SERVICE_CLASS = "com.superconnect.receiver.StandardMediaProjectionService"
PREFIX = "SC_ANDROID_DEVICE_EVIDENCE_V2 "
ENUMERATION_TIMEOUT_SECONDS = 5
COMMAND_TIMEOUT_SECONDS = 5
EMULATOR_PRODUCT_TOKENS = (
    "cuttlefish", "emulator", "goldfish", "ranchu", "sdk_gphone",
)


class InstalledSnapshot(NamedTuple):
    version_name: str
    version_code: int
    base_path: str
    apk_sha256: str
    signer_sha256: Tuple[str, ...]


class CollectError(Exception):
    def __init__(self, code: str, detail: str, awaiting: bool = False) -> None:
        super().__init__(detail)
        self.code = code
        self.detail = detail
        self.awaiting = awaiting


def fail(code: str, detail: str) -> NoReturn:
    raise CollectError(code, detail)


def awaiting(code: str, detail: str = "") -> NoReturn:
    raise CollectError(code, detail, awaiting=True)


def command(argv: Sequence[str], *, binary: bool = False) -> Any:
    try:
        result = subprocess.run(
            argv, capture_output=True, check=False, timeout=COMMAND_TIMEOUT_SECONDS,
        )
    except subprocess.TimeoutExpired:
        fail("command-timeout", "command exceeded fixed collection deadline")
    except OSError as error:
        fail("tool", str(error))
    if result.returncode != 0:
        fail("command", "command failed without exposing device output")
    if binary:
        return result.stdout
    try:
        return result.stdout.decode("utf-8", "strict")
    except UnicodeError:
        fail("command-output", "command returned non-UTF-8 metadata")


def adb(adb_path: Path, serial: str, args: Sequence[str], *, binary: bool = False) -> Any:
    return command([str(adb_path), "-s", serial, *args], binary=binary)


def select_device(adb_path: Path) -> str:
    if not adb_path.is_file() or not os.access(adb_path, os.X_OK):
        awaiting("adb-unavailable")
    try:
        result = subprocess.run(
            [str(adb_path), "devices", "-l"], capture_output=True, check=False,
            timeout=ENUMERATION_TIMEOUT_SECONDS,
        )
    except subprocess.TimeoutExpired:
        awaiting("adb-list")
    except OSError:
        awaiting("adb-unavailable")
    if result.returncode != 0:
        awaiting("adb-list")
    try:
        output = result.stdout.decode("utf-8", "strict")
    except UnicodeError:
        awaiting("adb-list")
    ready: List[str] = []
    other = 0
    header = False
    for raw in output.splitlines():
        line = raw.strip()
        if not line or line.startswith("* daemon"):
            continue
        if line == "List of devices attached":
            if header:
                awaiting("adb-list")
            header = True
            continue
        if not header:
            awaiting("adb-list")
        fields = line.split()
        if len(fields) < 2:
            awaiting("adb-list")
        if fields[1] == "device":
            ready.append(fields[0])
        else:
            other += 1
    if not header:
        awaiting("adb-list")
    if not ready:
        awaiting("adb-empty" if other == 0 else "adb-not-ready")
    if len(ready) != 1 or other:
        awaiting("adb-multiple", "count=%d" % (len(ready) + other))
    return ready[0]


def classify_physical_device(adb_path: Path, serial: str) -> str:
    if serial.lower().startswith("emulator-"):
        awaiting("emulator-not-physical")

    def getprop(name: str, *, required: bool) -> str:
        output = adb(adb_path, serial, ["shell", "getprop", name])
        lines = output.splitlines()
        if len(lines) != 1 or lines[0] != lines[0].strip() or len(lines[0]) > 256 or any(
            not character.isprintable() for character in lines[0]
        ):
            awaiting("device-classification")
        value = lines[0].lower()
        if value in ("unknown", "null", "undefined") or (required and not value):
            awaiting("device-classification")
        return value

    properties = {}
    for name in ("ro.kernel.qemu", "ro.boot.qemu"):
        properties[name] = getprop(name, required=False)
        if properties[name] in ("1", "true", "yes"):
            awaiting("emulator-not-physical")
        if properties[name] not in ("", "0", "false", "no"):
            awaiting("device-classification")
    properties["ro.boot.hardware"] = getprop("ro.boot.hardware", required=False)
    for name in (
        "ro.hardware", "ro.product.device", "ro.product.name", "ro.product.model",
        "ro.build.characteristics",
    ):
        properties[name] = getprop(name, required=True)
    product = "\n".join(properties[name] for name in (
        "ro.hardware", "ro.boot.hardware", "ro.product.device", "ro.product.name",
        "ro.product.model", "ro.build.characteristics",
    ))
    if any(token in product for token in EMULATOR_PRODUCT_TOKENS):
        awaiting("emulator-not-physical")
    return DEVICE_CLASS


def selected_artifact(manifest: Dict[str, Any], name: str) -> Dict[str, Any]:
    matches = [item for item in manifest["artifacts"] if item["name"] == name]
    if len(matches) != 1:
        fail("artifact", "selected Android artifact missing")
    value = matches[0]
    if value["platform"] != "android" or value["edition"] != "standard":
        fail("artifact-product", "collector requires Android Standard")
    if not {"receiver", "sender"}.issubset(value["roles"]) or not REQUIRED_CAPABILITIES.issubset(
        value["capabilities"]
    ):
        fail("artifact-capabilities", "selected Android Standard source/receiver closure is incomplete")
    return value


def parse_package(adb_path: Path, serial: str, package: str) -> Tuple[str, int, str]:
    output = adb(adb_path, serial, ["shell", "dumpsys", "package", package])
    if not re.search(r"(?:^|\n)\s*Package \[" + re.escape(package) + r"\]", output):
        awaiting("package-not-installed")
    version_name = re.findall(r"^\s*versionName=(\S+)\s*$", output, re.MULTILINE)
    version_code = re.findall(r"^\s*versionCode=(\d+)(?:\s|$)", output, re.MULTILINE)
    if len(set(version_name)) != 1 or len(set(version_code)) != 1:
        fail("package-metadata", "package version unavailable")
    lines = [line.strip() for line in adb(
        adb_path, serial, ["shell", "pm", "path", package]
    ).splitlines() if line.strip()]
    if len(lines) != 1 or not lines[0].startswith("package:") or not lines[0].endswith("/base.apk"):
        fail("package-path", "monolithic install must contain exactly one base.apk and no splits")
    return version_name[0], int(version_code[0]), lines[0][len("package:"):]


def apk_signers(apksigner: Path, apk: Path) -> List[str]:
    output = command([str(apksigner), "verify", "--print-certs", str(apk)])
    values = sorted(set(match.lower() for match in re.findall(
        r"certificate SHA-256 digest:\s*([0-9A-Fa-f]{64})", output
    )))
    if not values:
        fail("apk-signer", "APK signer SHA-256 unavailable")
    return values


def installed_snapshot(
    adb_path: Path, apksigner: Path, serial: str, package: str
) -> InstalledSnapshot:
    version_name, version_code, base_path = parse_package(adb_path, serial, package)
    with tempfile.TemporaryDirectory(prefix="sc-android-installed-apk-") as directory:
        pulled = Path(directory) / "base.apk"
        pulled.write_bytes(adb(adb_path, serial, ["exec-out", "cat", base_path], binary=True))
        return InstalledSnapshot(
            version_name,
            version_code,
            base_path,
            sha256_bytes(pulled.read_bytes()),
            tuple(apk_signers(apksigner, pulled)),
        )


def pid_start(adb_path: Path, serial: str, package: str) -> Tuple[int, int]:
    try:
        result = subprocess.run(
            [str(adb_path), "-s", serial, "shell", "pidof", "-s", package],
            capture_output=True,
            check=False,
            timeout=COMMAND_TIMEOUT_SECONDS,
        )
    except subprocess.TimeoutExpired:
        fail("command-timeout", "pid lookup exceeded fixed collection deadline")
    except OSError:
        awaiting("adb-unavailable")
    if result.returncode != 0:
        awaiting("package-not-running")
    try:
        pid_text = result.stdout.decode("utf-8", "strict").strip()
    except UnicodeError:
        awaiting("package-not-running")
    if not re.fullmatch(r"[1-9][0-9]*", pid_text):
        awaiting("package-not-running")
    pid = int(pid_text)
    stat = adb(adb_path, serial, ["shell", "cat", "/proc/%d/stat" % pid]).strip()
    close = stat.rfind(")")
    fields = stat[close + 2:].split() if close >= 0 else []
    if len(fields) < 20 or not fields[19].isdigit():
        fail("process", "process start ticks unavailable")
    return pid, int(fields[19])


def dump(adb_path: Path, serial: str, package: str, action: str, nonce: str) -> str:
    output = adb(
        adb_path,
        serial,
        ["shell", "dumpsys", "activity", "service", package + "/" + SERVICE_CLASS,
         "sc-device-evidence-v2", action, nonce],
    )
    lines = [line.strip()[len(PREFIX):] for line in output.splitlines() if line.strip().startswith(PREFIX)]
    if len(lines) != 1:
        fail("app-dump", "exactly one app evidence response required")
    return lines[0]


def collect(args: argparse.Namespace) -> Dict[str, Any]:
    if args.expected_device_sha256 is not None and not re.fullmatch(
        r"[0-9a-f]{64}", args.expected_device_sha256
    ):
        fail("expected-device-sha256", "expected device identity must be lowercase SHA-256")
    try:
        manifest = load_and_validate_manifest(args.manifest)
        manifest_digest = manifest_sha256(args.manifest)
    except ReleaseManifestError as error:
        fail("release-" + error.code, error.detail)
    artifact = selected_artifact(manifest, args.artifact)
    artifact_path = (args.manifest.parent / artifact["file"]).resolve()
    if artifact_path.suffix.lower() != ".apk" or not artifact_path.is_file():
        fail("artifact-file", "selected final APK missing")
    serial = select_device(args.adb)
    device_class = classify_physical_device(args.adb, serial)
    device_hash = hashlib.sha256(serial.encode("utf-8")).hexdigest()
    if args.expected_device_sha256 is not None and device_hash != args.expected_device_sha256:
        awaiting("expected-device-not-attached")
    candidate_signers = apk_signers(args.apksigner, artifact_path)
    installed_before = installed_snapshot(
        args.adb, args.apksigner, serial, artifact["bundleId"]
    )
    if installed_before.version_name != artifact["version"] or str(
        installed_before.version_code
    ) != artifact["build"]:
        fail("installed-version", "installed version/build differs from manifest")
    if installed_before.apk_sha256 != artifact["sha256"]:
        fail("installed-apk", "installed base APK differs from manifest artifact")
    if list(installed_before.signer_sha256) != candidate_signers:
        fail("installed-signer", "installed signer differs from selected APK")
    pid_before, start_before = pid_start(args.adb, serial, artifact["bundleId"])
    nonce = secrets.token_hex(32)
    if dump(args.adb, serial, artifact["bundleId"], "begin", nonce) != "ACK begin":
        awaiting("app-not-ready")
    try:
        sample_interval = float(os.environ.get("SC_ANDROID_EVIDENCE_SAMPLE_INTERVAL_SECONDS", "0.5"))
    except ValueError:
        fail("sample-interval", "invalid fixture interval")
    if sample_interval < 0 or sample_interval >= 1:
        fail("sample-interval", "interval must be in [0,1)")
    for expected in range(2, 12):
        time.sleep(sample_interval)
        response = dump(args.adb, serial, artifact["bundleId"], "sample", nonce)
        if response != "ACK sample %d" % expected:
            fail("app-sample", "app rejected periodic sample")
    response = dump(args.adb, serial, artifact["bundleId"], "finish", nonce)
    if not response.startswith("TRANSCRIPT "):
        fail("app-transcript", "app did not produce a complete transcript")
    try:
        encoded = response[len("TRANSCRIPT "):]
        transcript = json.loads(base64.b64decode(
            encoded + "=" * (-len(encoded) % 4), altchars=b"-_", validate=True,
        ))
    except (ValueError, json.JSONDecodeError, UnicodeError) as error:
        fail("app-transcript", str(error))
    pid_window_end, start_window_end = pid_start(args.adb, serial, artifact["bundleId"])
    installed_after = installed_snapshot(
        args.adb, args.apksigner, serial, artifact["bundleId"]
    )
    if installed_after != installed_before:
        fail("installed-changed", "installed package changed during evidence collection")
    pid_after, start_after = pid_start(args.adb, serial, artifact["bundleId"])
    if (pid_window_end, start_window_end) != (pid_after, start_after):
        fail("process-changed", "package process changed during post-run artifact verification")
    document = {
        "contract": {"name": CONTRACT_NAME, "version": CONTRACT_VERSION},
        "releaseSet": {
            "id": manifest["release"]["id"],
            "manifestSha256": manifest_digest,
            "companionCompatibilityId": manifest["compatibility"]["companionCompatibilityId"],
            "artifact": {
                "name": artifact["name"], "platform": artifact["platform"],
                "edition": artifact["edition"], "bundleId": artifact["bundleId"],
                "version": artifact["version"], "build": artifact["build"],
                "sha256": artifact["sha256"], "roles": sorted(artifact["roles"]),
                "capabilities": sorted(artifact["capabilities"]),
                "signerSha256": candidate_signers,
            },
        },
        "device": {"idSha256": device_hash, "deviceClass": device_class},
        "installed": {
            "packageName": artifact["bundleId"], "versionName": installed_after.version_name,
            "versionCode": installed_after.version_code, "apkSha256": installed_after.apk_sha256,
            "baseApkPathSha256": hashlib.sha256(
                installed_after.base_path.encode("utf-8")
            ).hexdigest(),
            "signerSha256": list(installed_after.signer_sha256),
        },
        "collection": {
            "method": COLLECTION_METHOD, "provenanceTier": PROVENANCE_TIER,
            "hardwareAttested": False,
            "limitation": LIMITATION,
            "pidBefore": pid_before, "pidAfter": pid_after,
            "processStartTicksBefore": start_before, "processStartTicksAfter": start_after,
            "runNonceSha256": sha256_bytes(bytes.fromhex(nonce)),
            "transcriptSha256": sha256_bytes(canonical_json(transcript)),
        },
        "transcript": transcript,
    }
    validate_document(document, args.manifest)
    return document


def main(argv: Sequence[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", required=True, type=Path)
    parser.add_argument("--artifact", default="android-standard")
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--adb", type=Path, default=Path(shutil.which("adb") or "adb"))
    parser.add_argument("--apksigner", required=True, type=Path)
    parser.add_argument("--expected-device-sha256")
    args = parser.parse_args(argv)
    try:
        document = collect(args)
        args.output.parent.mkdir(parents=True, exist_ok=True)
        fd, temporary = tempfile.mkstemp(prefix=".%s." % args.output.name, dir=str(args.output.parent))
        try:
            with os.fdopen(fd, "wb") as destination:
                destination.write(json.dumps(document, ensure_ascii=False, indent=2, sort_keys=True).encode("utf-8") + b"\n")
                destination.flush()
                os.fsync(destination.fileno())
            validate_document(json.loads(Path(temporary).read_text(encoding="utf-8")), args.manifest)
            os.replace(temporary, args.output)
        finally:
            if os.path.exists(temporary):
                os.unlink(temporary)
    except CollectError as error:
        prefix = "awaiting-device" if error.awaiting else "android-device-evidence-v2-collect-failed"
        print("%s reason=%s%s" % (prefix, error.code, (" detail=" + error.detail) if error.detail else ""), file=sys.stderr)
        return 75 if error.awaiting else 1
    except AndroidEvidenceV2Error as error:
        print("android-device-evidence-v2-collect-failed reason=validation code=%s" % error.code, file=sys.stderr)
        return 1
    print("android-device-evidence-v2-collected output=%s" % args.output)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
