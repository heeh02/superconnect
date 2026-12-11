"""Fixed-DevEco official reinspection of a debug HAP and embedded profile."""

from __future__ import annotations

import os
import stat
import subprocess
import tempfile
from dataclasses import dataclass
from pathlib import Path

from harmony_device_debug.contracts import DebugBuildError, tool_paths
from harmony_device_debug.signing import OfficialDebugHapVerifier, OfficialDebugProfileVerifier

from harmony_device_install.contracts import (
    BUNDLE_ID,
    BuildEvidence,
    MAX_HAP_BYTES,
    hash_file,
    regular_tool,
    reject,
)


@dataclass(frozen=True)
class FixedInstallTools:
    hdc: Path
    hvigor: Path
    node: Path
    java: Path
    provision_sign_tool: Path
    hap_sign_tool: Path
    llvm_nm: Path


def _environment(root: Path) -> dict[str, str]:
    return {
        "HOME": str(root), "TMPDIR": str(root), "LANG": "C", "LC_ALL": "C",
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
    }


def _regular_file(path: Path, code: str) -> None:
    try:
        status = path.lstat()
    except OSError:
        reject(code)
    if path.is_symlink() or not stat.S_ISREG(status.st_mode) or status.st_size < 1:
        reject(code)


def fixed_install_tools(deveco: Path, evidence: BuildEvidence) -> FixedInstallTools:
    """Resolve only the explicit DevEco tree; environment tool overrides are ignored."""

    try:
        build_tools = tool_paths(deveco)
    except DebugBuildError:
        reject("deveco-tools")
    hdc = deveco / "sdk/default/openharmony/toolchains/hdc"
    regular_tool(hdc, "hdc-tool")
    tools = FixedInstallTools(
        hdc=hdc, hvigor=build_tools.hvigor, node=build_tools.node,
        java=build_tools.java, provision_sign_tool=build_tools.provision_sign_tool,
        hap_sign_tool=build_tools.hap_sign_tool, llvm_nm=build_tools.llvm_nm,
    )
    expected = evidence.document["tools"]
    assert isinstance(expected, dict)
    paths = {
        "hvigorSha256": tools.hvigor, "nodeSha256": tools.node,
        "javaSha256": tools.java, "provisionVerifierSha256": tools.provision_sign_tool,
        "hapVerifierSha256": tools.hap_sign_tool, "llvmNmSha256": tools.llvm_nm,
    }
    for field, path in paths.items():
        _regular_file(path, "deveco-tools")
        if hash_file(path, maximum=MAX_HAP_BYTES, code="deveco-tools") != expected[field]:
            reject("deveco-tool-binding")
    return tools


class OfficialInstallArtifactVerifier:
    """Repeat official profile/HAP verification and compiled Standard/Core inspection."""

    def __init__(self, tools: FixedInstallTools) -> None:
        self.tools = tools

    def _profile(self, evidence: BuildEvidence) -> dict[str, object]:
        signing = evidence.document["signing"]
        product = evidence.document["product"]
        assert isinstance(signing, dict) and isinstance(product, dict)
        with tempfile.TemporaryDirectory(prefix="sc-harmony-install-profile-") as directory:
            root = Path(directory)
            root.chmod(0o700)
            chain, profile = root / "cert-chain.cer", root / "profile.p7b"
            try:
                result = subprocess.run(
                    [
                        str(self.tools.java), "-jar", str(self.tools.hap_sign_tool),
                        "verify-app", "-inFile", str(evidence.artifact),
                        "-outCertChain", str(chain), "-outProfile", str(profile),
                    ],
                    check=False, capture_output=True, timeout=60, env=_environment(root),
                )
            except (OSError, subprocess.TimeoutExpired):
                reject("official-hap-verifier-failed")
            combined = result.stdout + b"\n" + result.stderr
            if result.returncode != 0 or b"verify success" not in combined.lower():
                reject("official-hap-verifier-failed")
            if hash_file(
                profile, maximum=MAX_HAP_BYTES, code="official-profile-verifier-failed"
            ) != signing["profileSha256"]:
                reject("official-profile-binding")
            verifier = OfficialDebugProfileVerifier(
                self.tools.java, self.tools.provision_sign_tool
            )
            try:
                return verifier.verify(
                    profile, BUNDLE_ID, str(signing["certificateSha256"])
                )
            except DebugBuildError:
                reject("official-profile-verifier-failed")

    def verify(self, hap: Path, build: dict[str, object]) -> dict[str, object]:
        signing = build["signing"]
        assert isinstance(signing, dict)
        verifier = OfficialDebugHapVerifier(
            self.tools.java, self.tools.hap_sign_tool, self.tools.llvm_nm,
            str(signing["profileSha256"]),
        )
        try:
            identity = verifier.verify(hap, str(signing["certificateSha256"]))
        except DebugBuildError:
            reject("official-hap-verifier-failed")
        # The profile is extracted again so both official verifiers execute in this run.
        evidence = BuildEvidence(
            path=Path("build-receipt-v1.json"), raw=b"", document=build,
            artifact=hap, log=Path("build.raw.log"),
        )
        return {"identity": identity, "profile": self._profile(evidence)}


__all__ = ["FixedInstallTools", "OfficialInstallArtifactVerifier", "fixed_install_tools"]
