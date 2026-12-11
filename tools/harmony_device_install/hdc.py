"""Target-exact HDC effects whose persisted log never contains device output."""

from __future__ import annotations

import re
import subprocess
from dataclasses import dataclass
from pathlib import Path
from typing import Sequence

from harmony_device_install.contracts import (
    BUNDLE_ID,
    ENTRY_ABILITY,
    PORT,
    VERSION_CODE,
    VERSION_NAME,
    reject,
)


MAX_OUTPUT_BYTES = 2 * 1024 * 1024
READY_MARKER = "SC_SUPERCONNECT_HDC_READY_V1"
ABSENT_MARKERS = (
    "bundle not installed", "bundle name is not exist", "bundle info is empty",
    "bundle does not exist", "failed to dump bundle info", "no bundle info",
)


@dataclass(frozen=True)
class CommandResult:
    returncode: int
    output: str


@dataclass(frozen=True)
class InstalledSnapshot:
    bundle_id: str
    version_name: str
    version_code: int
    provision_type: str | None
    signer_sha256: str | None

    def receipt(self) -> dict[str, object]:
        result: dict[str, object] = {
            "status": "INSTALLED", "bundleId": self.bundle_id,
            "versionName": self.version_name, "versionCode": self.version_code,
        }
        if self.provision_type is not None:
            result["appProvisionType"] = self.provision_type
        return result


class SanitizedDeviceLog:
    """Only normalized phase results enter this log; HDC stdout/stderr never does."""

    def __init__(self) -> None:
        self.parts: list[str] = []

    def marker(self, phase: str, status: str) -> None:
        self.parts.append("phase=%s status=%s" % (phase, status))

    def bytes(self) -> bytes:
        return ("\n".join(self.parts) + "\n").encode("ascii", "strict")


class HdcClient:
    def __init__(self, hdc: Path, target: str, temporary_root: Path, log: SanitizedDeviceLog):
        self.hdc = hdc
        self.target = target
        self.log = log
        self.environment = {
            "HOME": str(temporary_root), "TMPDIR": str(temporary_root),
            "LANG": "C", "LC_ALL": "C", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        }

    def _run(self, arguments: Sequence[str], *, timeout: int = 30) -> CommandResult:
        try:
            result = subprocess.run(
                [str(self.hdc), *arguments], check=False, capture_output=True,
                timeout=timeout, env=self.environment,
            )
        except (OSError, subprocess.TimeoutExpired):
            reject("hdc-command")
        raw = result.stdout + b"\n" + result.stderr
        if len(raw) > MAX_OUTPUT_BYTES:
            reject("hdc-output")
        try:
            output = raw.decode("utf-8", "strict")
        except UnicodeError:
            reject("hdc-output")
        return CommandResult(result.returncode, output)

    def _target(self, arguments: Sequence[str], *, timeout: int = 30) -> CommandResult:
        return self._run(["-t", self.target, *arguments], timeout=timeout)

    def require_selected_online(self) -> None:
        listed = self._run(["list", "targets"])
        if listed.returncode != 0:
            reject("target-enumeration")
        lines = [line.strip() for line in listed.output.splitlines() if line.strip()]
        if lines == ["[Empty]"] or self.target not in lines:
            reject("target-offline")
        if lines.count(self.target) != 1:
            reject("target-not-unique")
        probe = self._target(["shell", "echo", READY_MARKER])
        if probe.returncode != 0 or probe.output.strip() != READY_MARKER:
            reject("target-offline")
        self.log.marker("selected-target", "EXACT_ONLINE")

    def dump_before(self) -> InstalledSnapshot | None:
        result = self._target(["shell", "bm", "dump", "-n", BUNDLE_ID])
        lowered = result.output.lower()
        if any(marker in lowered for marker in ABSENT_MARKERS):
            self.log.marker("bm-dump-before", "ABSENT")
            return None
        if result.returncode != 0:
            reject("bm-dump-before")
        snapshot = parse_installed_snapshot(result.output, require_debug=False)
        self.log.marker("bm-dump-before", "INSTALLED_VERSION_OBSERVED")
        return snapshot

    def install(self, hap: Path, allow_downgrade: bool) -> None:
        arguments = ["install", "-r"]
        if allow_downgrade:
            arguments.append("-d")
        arguments.append(str(hap))
        result = self._target(arguments, timeout=180)
        if (
            result.returncode != 0
            or "install bundle successfully" not in result.output.lower()
        ):
            reject("install-failed")
        self.log.marker(
            "hdc-install", "REPLACE_DOWNGRADE_PASS" if allow_downgrade else "REPLACE_PASS"
        )

    def dump_after(self, expected_signer: str) -> tuple[InstalledSnapshot, str]:
        result = self._target(["shell", "bm", "dump", "-n", BUNDLE_ID])
        if result.returncode != 0:
            reject("bm-dump-after")
        snapshot = parse_installed_snapshot(result.output, require_debug=True)
        if snapshot.bundle_id != BUNDLE_ID:
            reject("installed-bundle")
        if snapshot.version_name != VERSION_NAME or snapshot.version_code != VERSION_CODE:
            reject("installed-version")
        if snapshot.signer_sha256 is None:
            signer_status = "NOT_OBSERVED"
        elif snapshot.signer_sha256 != expected_signer:
            reject("installed-signer")
        else:
            signer_status = "MATCHED"
        self.log.marker("bm-dump-after", "STANDARD_DEBUG_VERSION_PASS")
        self.log.marker("installed-signer", signer_status)
        return snapshot, signer_status

    def launch(self) -> None:
        result = self._target(
            ["shell", "aa", "start", "-a", ENTRY_ABILITY, "-b", BUNDLE_ID]
        )
        if (
            result.returncode != 0
            or "start ability successfully" not in result.output.lower()
        ):
            reject("launch-failed")
        self.log.marker("entry-ability", "START_PASS")

    def ensure_fport(self) -> str:
        before = self._target(["fport", "ls"])
        if before.returncode != 0:
            reject("fport-list")
        state = _forward_state(before.output, self.target)
        if state == "EXACT":
            self.log.marker("fport", "REUSED_EXISTING")
            return "REUSED_EXISTING"
        if state == "CONFLICT":
            reject("fport-conflict")
        added = self._target(["fport", "tcp:%d" % PORT, "tcp:%d" % PORT])
        after = self._target(["fport", "ls"])
        if after.returncode != 0 or _forward_state(after.output, self.target) != "EXACT":
            reject("fport-add-failed" if added.returncode != 0 else "fport-binding")
        status = "CREATED" if added.returncode == 0 else "REUSED_RACE"
        self.log.marker("fport", status)
        return status

    def require_listener(self) -> str:
        for tool, arguments in (
            ("netstat", ["shell", "netstat", "-an"]),
            ("ss", ["shell", "ss", "-ltn"]),
        ):
            result = self._target(arguments)
            if result.returncode == 0 and _has_listener(result.output):
                status = tool.upper() + "_LISTEN_PASS"
                self.log.marker("device-listener-8888", status)
                return status
        reject("listener-not-ready")


def _field_values(output: str, name: str) -> list[str]:
    pattern = re.compile(
        r"(?:\"" + re.escape(name) + r"\"|\b" + re.escape(name)
        + r"\b)\s*[:=]\s*(?:\"([^\"\r\n]+)\"|([^,}\s\r\n]+))",
        re.IGNORECASE,
    )
    return [next(item for item in match.groups() if item is not None).strip()
            for match in pattern.finditer(output)]


def _unique_field(output: str, name: str, code: str) -> str:
    values = set(_field_values(output, name))
    if len(values) != 1:
        reject(code)
    return next(iter(values))


def parse_installed_snapshot(output: str, *, require_debug: bool) -> InstalledSnapshot:
    bundle = _unique_field(output, "bundleName", "installed-bundle")
    version = _unique_field(output, "versionName", "installed-version")
    code_text = _unique_field(output, "versionCode", "installed-version")
    if not re.fullmatch(r"[1-9][0-9]*", code_text):
        reject("installed-version")
    provisions = set(_field_values(output, "appProvisionType"))
    if len(provisions) > 1:
        reject("installed-provision")
    provision = next(iter(provisions)) if provisions else None
    if require_debug and provision != "debug":
        reject("installed-provision")
    signer_values: set[str] = set()
    observed_signer_field = False
    for field in (
        "certificateSha256", "signerSha256", "certificateFingerprint", "fingerprint",
    ):
        values = _field_values(output, field)
        observed_signer_field = observed_signer_field or bool(values)
        for value in values:
            normalized = re.sub(r"^sha-?256\s*[:=]\s*", "", value, flags=re.IGNORECASE)
            normalized = re.sub(r"[:\s]", "", normalized).lower()
            if re.fullmatch(r"[0-9a-f]{64}", normalized):
                signer_values.add(normalized)
            else:
                reject("installed-signer-format")
    if observed_signer_field and len(signer_values) != 1:
        reject("installed-signer-ambiguous")
    signer = next(iter(signer_values)) if signer_values else None
    return InstalledSnapshot(bundle, version, int(code_text), provision, signer)


def _selected_forward_lines(output: str, target: str) -> list[str]:
    lines = [line.strip() for line in output.splitlines() if line.strip()]
    targeted = [line for line in lines if target in line.split()]
    if targeted:
        return targeted
    # A line with a non-endpoint prefix is target-qualified; never borrow another
    # device's correct-looking mapping when the selected target is absent.
    for line in lines:
        fields = line.split()
        if sum(field.startswith("tcp:") for field in fields) >= 2 and any(
            not field.startswith("tcp:") and field != "[Forward]" for field in fields
        ):
            return []
    return lines


def _forward_state(output: str, target: str) -> str:
    local = "tcp:%d" % PORT
    lines = _selected_forward_lines(output, target)
    relevant = [line for line in lines if local in line]
    exact = [line for line in relevant if line.count(local) >= 2]
    if len(exact) == 1 and len(relevant) == 1:
        return "EXACT"
    if relevant:
        return "CONFLICT"
    return "ABSENT"


def _has_listener(output: str) -> bool:
    for line in output.splitlines():
        if re.search(r"(?:^|[.:\]])%d(?:\s|$)" % PORT, line) and re.search(
            r"\bLISTEN(?:ING)?\b", line, re.IGNORECASE
        ):
            return True
    return False


__all__ = [
    "HdcClient", "InstalledSnapshot", "SanitizedDeviceLog", "parse_installed_snapshot",
]
