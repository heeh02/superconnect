"""Verify, install, launch, forward, and publish a private Harmony debug receipt."""

from __future__ import annotations

import hashlib
import shutil
import tempfile
from datetime import datetime, timezone
from pathlib import Path

from harmony_device_install.artifact import (
    OfficialInstallArtifactVerifier,
    fixed_install_tools,
)
from harmony_device_install.contracts import (
    BUNDLE_ID,
    BUILD_VERSION,
    CLASSIFICATION,
    MAX_HAP_BYTES,
    PORT,
    VERSION_CODE,
    VERSION_NAME,
    BuildEvidence,
    InstallDependencies,
    InstallRequest,
    canonical,
    hash_file,
    load_build_evidence,
    regular_tool,
    reject,
    target_digest,
)
from harmony_device_install.hdc import HdcClient, SanitizedDeviceLog
from harmony_device_install.workspace import LOG_NAME, RECEIPT_NAME, publish, require_new_output


EXPECTED_MODULE = {
    "name": "entry", "type": "entry", "deviceTypes": ["phone", "tablet"],
    "deliveryWithInstall": True,
}
EXPECTED_CAPABILITIES = ["authenticated-records", "tcp-receiver", "udp-receiver"]


def _installer_hashes(repo: Path) -> dict[str, str]:
    paths = {
        "entrySha256": "tools/install-harmony-device-debug.py",
        "apiSha256": "tools/harmony_device_install/__init__.py",
        "contractsSha256": "tools/harmony_device_install/contracts.py",
        "artifactVerifierSha256": "tools/harmony_device_install/artifact.py",
        "hdcClientSha256": "tools/harmony_device_install/hdc.py",
        "orchestratorSha256": "tools/harmony_device_install/orchestrator.py",
        "workspaceSha256": "tools/harmony_device_install/workspace.py",
        "compatibilityEntrypointSha256": "tools/install-hap.sh",
    }
    return {
        field: hash_file(repo / relative, maximum=MAX_HAP_BYTES, code="installer-tool")
        for field, relative in paths.items()
    }


def _verify_artifact_result(
    result: object, evidence: BuildEvidence
) -> tuple[dict[str, object], dict[str, object]]:
    if not isinstance(result, dict) or set(result) != {"identity", "profile"}:
        reject("artifact-reinspection")
    identity, profile = result["identity"], result["profile"]
    if not isinstance(identity, dict) or not isinstance(profile, dict):
        reject("artifact-reinspection")
    product, signing, artifact = (
        evidence.document["product"], evidence.document["signing"],
        evidence.document["artifact"],
    )
    assert isinstance(product, dict) and isinstance(signing, dict) and isinstance(artifact, dict)
    expected_identity = {
        "bundleId": BUNDLE_ID, "version": VERSION_NAME, "build": BUILD_VERSION,
        "versionCode": str(VERSION_CODE), "debug": True, "module": EXPECTED_MODULE,
        "capabilities": EXPECTED_CAPABILITIES,
        "productMarkers": ["sc_harmony_standard_composition_v1"],
        "coreAbiComposition": "VERIFIED", "sha256": artifact["sha256"],
        "signerSha256": signing["certificateSha256"],
    }
    if identity != expected_identity:
        reject("artifact-reinspection")
    expected_profile = {
        "bundleId": BUNDLE_ID,
        "certificateSha256": signing["certificateSha256"],
        "profileType": "debug", "status": "OFFICIAL_VERIFY_PROFILE_PASS",
    }
    if profile != expected_profile:
        reject("profile-reinspection")
    return identity, profile


def install_harmony_device_debug(
    repo: Path,
    request: InstallRequest,
    dependencies: InstallDependencies | None = None,
) -> dict[str, object]:
    repo = repo.absolute()
    request = InstallRequest(
        build_receipt=request.build_receipt.absolute(), target=request.target,
        output_dir=request.output_dir.absolute(), deveco=request.deveco.absolute(),
        allow_downgrade=request.allow_downgrade,
    )
    require_new_output(request.output_dir)
    dependencies = dependencies or InstallDependencies()
    selected_digest = target_digest(request.target)
    evidence = load_build_evidence(repo, request.build_receipt)
    installer_hashes = _installer_hashes(repo)
    before_artifact_sha = hash_file(
        evidence.artifact, maximum=MAX_HAP_BYTES, code="build-artifact-file"
    )

    if dependencies.artifact_verifier is None or dependencies.hdc_path is None:
        tools = fixed_install_tools(request.deveco, evidence)
        artifact_verifier = dependencies.artifact_verifier or OfficialInstallArtifactVerifier(tools)
        hdc = dependencies.hdc_path or tools.hdc
    else:
        artifact_verifier = dependencies.artifact_verifier
        hdc = dependencies.hdc_path
    regular_tool(hdc, "hdc-tool")
    result = artifact_verifier.verify(evidence.artifact, evidence.document)
    identity, _profile = _verify_artifact_result(result, evidence)
    if hash_file(
        evidence.artifact, maximum=MAX_HAP_BYTES, code="build-artifact-file"
    ) != before_artifact_sha:
        reject("artifact-changed")

    temporary_root = Path(tempfile.mkdtemp(prefix="sc-harmony-install-device-"))
    temporary_root.chmod(0o700)
    log = SanitizedDeviceLog()
    try:
        log.marker("build-receipt", "CANONICAL_SOURCE_ARTIFACT_LOG_BOUND")
        log.marker("official-debug-profile", "REINSPECTION_PASS")
        log.marker("official-debug-hap", "REINSPECTION_PASS")
        log.marker("standard-core-composition", "REINSPECTION_PASS")
        client = HdcClient(hdc, request.target, temporary_root, log)
        client.require_selected_online()
        previous = client.dump_before()
        if previous is not None and previous.bundle_id != BUNDLE_ID:
            reject("installed-bundle")
        if (
            previous is not None and previous.version_code > VERSION_CODE
            and not request.allow_downgrade
        ):
            reject("downgrade-not-authorized")
        client.install(evidence.artifact, request.allow_downgrade)
        current, signer_status = client.dump_after(str(identity["signerSha256"]))
        client.launch()
        fport_status = client.ensure_fport()
        listener_status = client.require_listener()
        if hash_file(
            evidence.artifact, maximum=MAX_HAP_BYTES, code="build-artifact-file"
        ) != before_artifact_sha:
            reject("artifact-changed")
        if _installer_hashes(repo) != installer_hashes:
            reject("installer-changed")
        log_raw = log.bytes()
        build_receipt_sha = hashlib.sha256(evidence.raw).hexdigest()
        receipt: dict[str, object] = {
            "contract": {
                "name": "superconnect.harmony-device-debug-install-receipt", "version": 1,
            },
            "classification": list(CLASSIFICATION),
            "status": "DEVICE_INSTALL_AND_LAUNCH_PASS",
            "source": {
                "gitSha": evidence.document["source"]["gitSha"],
                "gitTree": evidence.document["source"]["gitTree"],
                "buildReceiptSha256": build_receipt_sha,
            },
            "candidate": {
                "bundleId": BUNDLE_ID, "versionName": VERSION_NAME,
                "versionCode": VERSION_CODE, "buildVersion": BUILD_VERSION,
                "artifactSha256": before_artifact_sha,
                "signerSha256": identity["signerSha256"],
                "buildMode": "debug", "composition": "STANDARD_CORE_ABI_PASS",
                "profileStatus": "OFFICIAL_VERIFY_PROFILE_PASS",
                "artifactStatus": "OFFICIAL_VERIFY_APP_PASS",
            },
            "target": {
                "identitySha256": selected_digest, "algorithm": "SHA256",
                "domain": "superconnect-harmony-target-v1",
                "privacy": "DOMAIN_SEPARATED_ONE_WAY_IDENTIFIER",
                "selection": "EXACT_TARGET_ONLINE_OTHER_TARGETS_ALLOWED",
            },
            "device": {
                "previous": {"status": "ABSENT"} if previous is None else previous.receipt(),
                "current": current.receipt(), "signerStatus": signer_status,
                "identifierPrivacy": "RAW_IDENTIFIERS_NOT_PERSISTED",
            },
            "operation": {
                "install": "HDC_REPLACE_PASS",
                "downgradeAuthorized": request.allow_downgrade,
                "launch": "ENTRY_ABILITY_START_PASS", "fport": fport_status,
                "listener": listener_status, "forward": "tcp:%d->tcp:%d" % (PORT, PORT),
            },
            "tools": {
                "hdcSha256": hash_file(hdc, maximum=MAX_HAP_BYTES, code="hdc-tool"),
                "source": "EXPLICIT_DEVECO_TREE_NO_AMBIENT_OVERRIDE",
                **installer_hashes,
            },
            "log": {
                "file": LOG_NAME, "sha256": hashlib.sha256(log_raw).hexdigest(),
                "privacy": "RAW_HDC_OUTPUT_AND_IDENTIFIERS_NOT_PERSISTED",
            },
            "limitations": [
                "INSTALL_LAUNCH_FORWARD_LISTENER_ONLY", "NO_CASTING_OR_PRESENTATION_PROOF",
                "NO_STORE_OR_RELEASE_SIGNING_PROOF",
            ],
            "createdAtUtc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        }
        publish(request.output_dir, log_raw, receipt)
        try:
            published_receipt = (request.output_dir / RECEIPT_NAME).read_bytes()
            published_log = (request.output_dir / LOG_NAME).read_bytes()
        except OSError:
            reject("output-verification")
        if published_receipt != canonical(receipt) or published_log != log_raw:
            reject("output-verification")
        return receipt
    finally:
        shutil.rmtree(temporary_root, ignore_errors=True)


__all__ = ["install_harmony_device_debug"]
