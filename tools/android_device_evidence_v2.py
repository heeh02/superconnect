#!/usr/bin/env python3
"""Strict Android device-evidence v2 contract shared by collector and validator."""

from __future__ import annotations

import hashlib
import json
import re
from pathlib import Path
from typing import Any, Dict, Iterable, List, NoReturn, Optional, Sequence, Tuple

from release_manifest import ReleaseManifestError, manifest_sha256
from release_manifest_v2 import load_and_validate_manifest


CONTRACT_NAME = "superconnect.android-device-evidence"
TRANSCRIPT_NAME = "superconnect.android-app-transcript"
CONTRACT_VERSION = 2
PRESENTED_SOURCE = "android.media.MediaCodec.OnFrameRenderedListener"
COLLECTION_METHOD = "adb-shell-nonexported-service-dump"
PROVENANCE_TIER = "adb-shell-local"
DEVICE_CLASS = "physical-unattested"
TOPOLOGY = "single-device-loopback"
LIMITATION = (
    "Single-device authenticated loopback proves one physical Android capture-decode-present "
    "pipeline only; it does not prove cross-device experience, real-network behavior, or latency."
)
REQUIRED_CAPABILITIES = {
    "connection-recovery",
    "media-projection-source",
    "tcp-receiver",
    "tcp-source",
    "view-only-source",
}
SHA256 = re.compile(r"^[0-9a-f]{64}$")


class AndroidEvidenceV2Error(Exception):
    def __init__(self, code: str, path: str, detail: str) -> None:
        super().__init__(detail)
        self.code = code
        self.path = path
        self.detail = detail


def reject(code: str, path: str, detail: str) -> NoReturn:
    raise AndroidEvidenceV2Error(code, path, detail)


def load_document(path: Path) -> Any:
    def unique(pairs: Sequence[Tuple[str, Any]]) -> Dict[str, Any]:
        value: Dict[str, Any] = {}
        for key, item in pairs:
            if key in value:
                reject("duplicate-key", "$", "duplicate JSON key")
            value[key] = item
        return value

    try:
        with path.open("r", encoding="utf-8") as source:
            return json.load(source, object_pairs_hook=unique)
    except AndroidEvidenceV2Error:
        raise
    except FileNotFoundError:
        reject("evidence-missing", "$", "evidence file does not exist")
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        reject("evidence-unreadable", "$", str(error))


def canonical_json(value: Any) -> bytes:
    return json.dumps(
        value, ensure_ascii=False, allow_nan=False, separators=(",", ":"), sort_keys=True
    ).encode("utf-8")


def sha256_bytes(value: bytes) -> str:
    return hashlib.sha256(value).hexdigest()


def obj(value: Any, path: str) -> Dict[str, Any]:
    if not isinstance(value, dict):
        reject("type", path, "expected object")
    return value


def keys(value: Dict[str, Any], expected: Iterable[str], path: str) -> None:
    wanted = set(expected)
    actual = set(value)
    if wanted != actual:
        missing = sorted(wanted - actual)
        extra = sorted(actual - wanted)
        reject("fields", path, "missing=%s extra=%s" % (",".join(missing), ",".join(extra)))


def string(value: Any, path: str) -> str:
    if not isinstance(value, str) or not value.strip():
        reject("type", path, "expected non-empty string")
    return value


def integer(value: Any, path: str, minimum: int = 0) -> int:
    if isinstance(value, bool) or not isinstance(value, int) or value < minimum:
        reject("range", path, "expected integer >= %d" % minimum)
    return value


def boolean(value: Any, path: str) -> bool:
    if not isinstance(value, bool):
        reject("type", path, "expected boolean")
    return value


def digest(value: Any, path: str) -> str:
    result = string(value, path)
    if not SHA256.fullmatch(result):
        reject("hash", path, "expected lowercase SHA-256")
    return result


def string_list(value: Any, path: str, *, nonempty: bool = False) -> List[str]:
    if not isinstance(value, list) or (nonempty and not value):
        reject("type", path, "expected string list")
    result = [string(item, "%s[%d]" % (path, index)) for index, item in enumerate(value)]
    if len(result) != len(set(result)) or result != sorted(result):
        reject("order", path, "list must be unique and sorted")
    return result


def selected_artifact(
    release_manifest: Dict[str, Any], manifest_path: Path, raw: Any
) -> Dict[str, Any]:
    value = obj(raw, "$.releaseSet.artifact")
    keys(
        value,
        (
            "name", "platform", "edition", "bundleId", "version", "build", "sha256",
            "roles", "capabilities", "signerSha256",
        ),
        "$.releaseSet.artifact",
    )
    name = string(value["name"], "$.releaseSet.artifact.name")
    candidates = [item for item in release_manifest["artifacts"] if item["name"] == name]
    if len(candidates) != 1:
        reject("artifact", "$.releaseSet.artifact.name", "selected artifact is absent")
    manifest_artifact = candidates[0]
    for field in ("platform", "edition", "bundleId", "version", "build", "sha256"):
        if value[field] != manifest_artifact[field]:
            reject("artifact", "$.releaseSet.artifact." + field, "differs from release manifest")
    roles = string_list(value["roles"], "$.releaseSet.artifact.roles", nonempty=True)
    capabilities = string_list(
        value["capabilities"], "$.releaseSet.artifact.capabilities", nonempty=True
    )
    signers = string_list(
        value["signerSha256"], "$.releaseSet.artifact.signerSha256", nonempty=True
    )
    for index, signer in enumerate(signers):
        digest(signer, "$.releaseSet.artifact.signerSha256[%d]" % index)
    if roles != sorted(manifest_artifact["roles"]) or capabilities != sorted(
        manifest_artifact["capabilities"]
    ):
        reject("artifact", "$.releaseSet.artifact", "roles/capabilities differ from manifest")
    if signers != [manifest_artifact["signing"]["certificateSha256"]]:
        reject("artifact", "$.releaseSet.artifact.signerSha256", "signer differs from manifest")
    if value["platform"] != "android" or value["edition"] != "standard":
        reject("artifact-product", "$.releaseSet.artifact", "v2 requires final Android Standard")
    if not {"receiver", "sender"}.issubset(roles):
        reject("artifact-roles", "$.releaseSet.artifact.roles", "sender+receiver required")
    if not REQUIRED_CAPABILITIES.issubset(capabilities):
        reject("artifact-capabilities", "$.releaseSet.artifact.capabilities", "source closure missing")
    artifact_path = (manifest_path.parent / manifest_artifact["file"]).resolve()
    if artifact_path.suffix.lower() != ".apk" or not artifact_path.is_file():
        reject("artifact-file", "$.releaseSet.artifact", "selected final APK is unavailable")
    return value


def validate_sample(raw: Any, index: int) -> Dict[str, Any]:
    path = "$.transcript.samples[%d]" % index
    sample = obj(raw, path)
    keys(sample, ("atMonotonicMs", "generations", "input", "owner", "pipeline", "senderLedger"), path)
    at = integer(sample["atMonotonicMs"], path + ".atMonotonicMs", 1)

    generations = obj(sample["generations"], path + ".generations")
    generation_fields = (
        "decoder", "receiverSession", "sourceLifecycle", "sourceSession", "streamEpoch"
    )
    keys(generations, generation_fields, path + ".generations")
    generation_values = {
        name: integer(generations[name], path + ".generations." + name, 1)
        for name in generation_fields
    }

    pipeline = obj(sample["pipeline"], path + ".pipeline")
    pipeline_fields = (
        "receiverComplete", "decoderSubmit", "decoderOutput", "renderCalled", "presented"
    )
    keys(pipeline, pipeline_fields + ("presentedSource",), path + ".pipeline")
    pipeline_values = {
        name: integer(pipeline[name], path + ".pipeline." + name) for name in pipeline_fields
    }
    ordered = [pipeline_values[name] for name in pipeline_fields]
    if any(left < right for left, right in zip(ordered, ordered[1:])):
        reject("pipeline-order", path + ".pipeline", "receiver-to-presented order violated")
    if pipeline_values["presented"] <= 0 or pipeline["presentedSource"] != PRESENTED_SOURCE:
        reject("presented", path + ".pipeline", "real Android platform feedback required")

    ledger = obj(sample["senderLedger"], path + ".senderLedger")
    ledger_fields = (
        "active", "faulted", "encoded", "reliableSubmitted", "auxiliarySubmitted", "dropped", "pending"
    )
    keys(ledger, ledger_fields, path + ".senderLedger")
    if boolean(ledger["active"], path + ".senderLedger.active") is not True or boolean(
        ledger["faulted"], path + ".senderLedger.faulted"
    ) is not False:
        reject("ledger-state", path + ".senderLedger", "active non-faulted ledger required")
    ledger_values = {
        name: integer(ledger[name], path + ".senderLedger." + name)
        for name in ledger_fields[2:]
    }
    terminal = (
        ledger_values["reliableSubmitted"] + ledger_values["auxiliarySubmitted"]
        + ledger_values["dropped"] + ledger_values["pending"]
    )
    if ledger_values["encoded"] <= 0 or ledger_values["encoded"] != terminal:
        reject("ledger-conservation", path + ".senderLedger", "pending-inclusive conservation failed")
    if pipeline_values["receiverComplete"] > ledger_values["reliableSubmitted"]:
        reject("cross-pipeline", path, "receiverComplete exceeds reliable submission")

    owner = obj(sample["owner"], path + ".owner")
    keys(owner, ("active",), path + ".owner")
    if integer(owner["active"], path + ".owner.active") != 1:
        reject("active-owner", path + ".owner.active", "exactly one active owner required")

    input_facts = obj(sample["input"], path + ".input")
    keys(input_facts, ("captured", "forwarded", "policy", "required", "sessionGeneration"), path + ".input")
    captured = integer(input_facts["captured"], path + ".input.captured")
    forwarded = integer(input_facts["forwarded"], path + ".input.forwarded")
    if input_facts["policy"] != "view_only" or boolean(
        input_facts["required"], path + ".input.required"
    ) is not False or captured != 0 or forwarded != 0:
        reject("input-policy", path + ".input", "negotiated view-only run must carry no input")
    if integer(input_facts["sessionGeneration"], path + ".input.sessionGeneration", 1) != generation_values["receiverSession"]:
        reject("input-generation", path + ".input.sessionGeneration", "input facts are stale")
    return {
        "at": at,
        "generations": generation_values,
        "pipeline": pipeline_values,
        "ledger": ledger_values,
        "input": {"captured": captured, "forwarded": forwarded},
    }


def validate_transcript(raw: Any, package_name: str, pid: int) -> Dict[str, Any]:
    transcript = obj(raw, "$.transcript")
    keys(transcript, ("contract", "binding", "process", "run", "samples"), "$.transcript")
    contract = obj(transcript["contract"], "$.transcript.contract")
    keys(contract, ("name", "version"), "$.transcript.contract")
    if contract != {"name": TRANSCRIPT_NAME, "version": CONTRACT_VERSION}:
        reject("transcript-contract", "$.transcript.contract", "expected app transcript v2")

    binding = obj(transcript["binding"], "$.transcript.binding")
    binding_fields = (
        "topology", "sourceLocalPeerIdSha256", "sourceRemotePeerIdSha256",
        "receiverLocalPeerIdSha256", "receiverRemotePeerIdSha256", "sourceTargetHostSha256",
        "sourceTargetPort", "sourceTransportBindingSha256", "receiverTransportBindingSha256",
        "receiverListener", "sourceSessionGeneration",
        "receiverInputPolicy",
        "receiverSessionGeneration", "sourceLifecycleGeneration", "decoderGeneration",
        "streamEpoch",
    )
    keys(binding, binding_fields, "$.transcript.binding")
    if binding["topology"] != TOPOLOGY:
        reject("topology", "$.transcript.binding.topology", "single-device loopback required")
    peer_fields = (
        "sourceLocalPeerIdSha256", "sourceRemotePeerIdSha256",
        "receiverLocalPeerIdSha256", "receiverRemotePeerIdSha256",
    )
    peer_hashes = [digest(binding[name], "$.transcript.binding." + name) for name in peer_fields]
    if len(set(peer_hashes)) != 1:
        reject("peer-binding", "$.transcript.binding", "authenticated loopback peers differ")
    transport_hashes = [digest(
        binding[name], "$.transcript.binding." + name
    ) for name in ("sourceTransportBindingSha256", "receiverTransportBindingSha256")]
    if len(set(transport_hashes)) != 1:
        reject("transport-binding", "$.transcript.binding", "source and receiver TCP sockets differ")
    digest(binding["sourceTargetHostSha256"], "$.transcript.binding.sourceTargetHostSha256")
    integer(binding["sourceTargetPort"], "$.transcript.binding.sourceTargetPort", 1)
    if binding["sourceTargetPort"] > 65_535 or binding["receiverListener"] not in ("wired", "wireless"):
        reject("endpoint-binding", "$.transcript.binding", "source target/listener invalid")
    if binding["receiverInputPolicy"] != "view_only":
        reject("input-binding", "$.transcript.binding.receiverInputPolicy", "receiver intent must be view-only")
    binding_generations = {
        "sourceSession": integer(binding["sourceSessionGeneration"], "$.transcript.binding.sourceSessionGeneration", 1),
        "receiverSession": integer(binding["receiverSessionGeneration"], "$.transcript.binding.receiverSessionGeneration", 1),
        "sourceLifecycle": integer(binding["sourceLifecycleGeneration"], "$.transcript.binding.sourceLifecycleGeneration", 1),
        "decoder": integer(binding["decoderGeneration"], "$.transcript.binding.decoderGeneration", 1),
        "streamEpoch": integer(binding["streamEpoch"], "$.transcript.binding.streamEpoch", 1),
    }

    process = obj(transcript["process"], "$.transcript.process")
    keys(process, ("packageName", "pid", "processInstanceSha256", "startedAtMonotonicMs"), "$.transcript.process")
    if process["packageName"] != package_name or integer(process["pid"], "$.transcript.process.pid", 1) != pid:
        reject("process", "$.transcript.process", "package/PID differs from collected process")
    digest(process["processInstanceSha256"], "$.transcript.process.processInstanceSha256")
    process_started = integer(process["startedAtMonotonicMs"], "$.transcript.process.startedAtMonotonicMs", 1)

    run = obj(transcript["run"], "$.transcript.run")
    keys(run, ("nonce", "startedAtMonotonicMs", "endedAtMonotonicMs"), "$.transcript.run")
    nonce = string(run["nonce"], "$.transcript.run.nonce")
    if not SHA256.fullmatch(nonce):
        reject("nonce", "$.transcript.run.nonce", "fresh 32-byte nonce required")
    started = integer(run["startedAtMonotonicMs"], "$.transcript.run.startedAtMonotonicMs", 1)
    ended = integer(run["endedAtMonotonicMs"], "$.transcript.run.endedAtMonotonicMs", 1)
    if process_started > started or ended - started < 5_000:
        reject("window", "$.transcript.run", "process/window ordering invalid")

    if not isinstance(transcript["samples"], list) or len(transcript["samples"]) < 6:
        reject("samples", "$.transcript.samples", "at least six app samples required")
    samples = [validate_sample(value, index) for index, value in enumerate(transcript["samples"])]
    if samples[0]["at"] != started or samples[-1]["at"] != ended:
        reject("window", "$.transcript.samples", "run endpoints must equal sample endpoints")
    baseline = samples[0]["generations"]
    if baseline != binding_generations:
        reject("binding-generation", "$.transcript.binding", "binding differs from app samples")
    previous = samples[0]
    monotonic_groups = ("pipeline", "ledger", "input")
    for index, current in enumerate(samples[1:], 1):
        gap = current["at"] - previous["at"]
        if gap < 1 or gap > 1_000:
            reject("heartbeat", "$.transcript.samples[%d].atMonotonicMs" % index, "gap exceeds one second")
        if current["generations"] != baseline:
            reject("generation", "$.transcript.samples[%d].generations" % index, "generation changed")
        for group in monotonic_groups:
            for field, count in current[group].items():
                if group == "ledger" and field == "pending":
                    continue
                if count < previous[group][field]:
                    reject("counter-regression", "$.transcript.samples[%d].%s.%s" % (index, group, field), "counter regressed")
        previous = current
    first, last = samples[0], samples[-1]
    if not (
        last["pipeline"]["presented"] > first["pipeline"]["presented"]
        and last["ledger"]["encoded"] > first["ledger"]["encoded"]
        and last["ledger"]["reliableSubmitted"] > first["ledger"]["reliableSubmitted"]
    ):
        reject("no-progress", "$.transcript.samples", "five-second run did not advance")
    return {"nonce": nonce, "canonical": canonical_json(transcript)}


def validate_document(document: Any, manifest_path: Path) -> Dict[str, Any]:
    root = obj(document, "$")
    keys(root, ("contract", "releaseSet", "device", "installed", "collection", "transcript"), "$")
    contract = obj(root["contract"], "$.contract")
    keys(contract, ("name", "version"), "$.contract")
    if contract != {"name": CONTRACT_NAME, "version": CONTRACT_VERSION}:
        reject("contract", "$.contract", "collector-produced Android evidence v2 required")
    try:
        release_manifest = load_and_validate_manifest(manifest_path)
        manifest_digest = manifest_sha256(manifest_path)
    except ReleaseManifestError as error:
        reject("release-" + error.code, "$.releaseSet", error.detail)

    release = obj(root["releaseSet"], "$.releaseSet")
    keys(release, ("id", "manifestSha256", "companionCompatibilityId", "artifact"), "$.releaseSet")
    if release["id"] != release_manifest["release"]["id"] or digest(
        release["manifestSha256"], "$.releaseSet.manifestSha256"
    ) != manifest_digest or release["companionCompatibilityId"] != release_manifest["compatibility"]["companionCompatibilityId"]:
        reject("release-set", "$.releaseSet", "release binding differs from manifest")
    artifact = selected_artifact(release_manifest, manifest_path, release["artifact"])

    device = obj(root["device"], "$.device")
    keys(device, ("idSha256", "deviceClass"), "$.device")
    digest(device["idSha256"], "$.device.idSha256")
    if device["deviceClass"] != DEVICE_CLASS:
        reject("device-class", "$.device.deviceClass", "physical non-attested target required")

    installed = obj(root["installed"], "$.installed")
    keys(installed, ("packageName", "versionName", "versionCode", "apkSha256", "baseApkPathSha256", "signerSha256"), "$.installed")
    package_name = string(installed["packageName"], "$.installed.packageName")
    if package_name != artifact["bundleId"] or installed["versionName"] != artifact["version"] or str(
        integer(installed["versionCode"], "$.installed.versionCode", 1)
    ) != artifact["build"] or digest(installed["apkSha256"], "$.installed.apkSha256") != artifact["sha256"]:
        reject("installed-artifact", "$.installed", "installed package/version/APK differs")
    digest(installed["baseApkPathSha256"], "$.installed.baseApkPathSha256")
    installed_signers = string_list(installed["signerSha256"], "$.installed.signerSha256", nonempty=True)
    for index, signer in enumerate(installed_signers):
        digest(signer, "$.installed.signerSha256[%d]" % index)
    if installed_signers != artifact["signerSha256"]:
        reject("installed-signer", "$.installed.signerSha256", "signer differs from selected APK")

    collection = obj(root["collection"], "$.collection")
    keys(collection, (
        "method", "provenanceTier", "hardwareAttested", "limitation", "pidBefore", "pidAfter",
        "processStartTicksBefore", "processStartTicksAfter", "runNonceSha256", "transcriptSha256",
    ), "$.collection")
    if collection["method"] != COLLECTION_METHOD or collection["provenanceTier"] != PROVENANCE_TIER or boolean(
        collection["hardwareAttested"], "$.collection.hardwareAttested"
    ) is not False:
        reject("provenance", "$.collection", "local adb-shell provenance must not claim attestation")
    if string(collection["limitation"], "$.collection.limitation") != LIMITATION:
        reject("limitation", "$.collection.limitation", "loopback limitation must be explicit")
    pid_before = integer(collection["pidBefore"], "$.collection.pidBefore", 1)
    pid_after = integer(collection["pidAfter"], "$.collection.pidAfter", 1)
    start_before = integer(collection["processStartTicksBefore"], "$.collection.processStartTicksBefore", 1)
    start_after = integer(collection["processStartTicksAfter"], "$.collection.processStartTicksAfter", 1)
    if pid_before != pid_after or start_before != start_after:
        reject("process-changed", "$.collection", "package process changed during collection")
    transcript = validate_transcript(root["transcript"], package_name, pid_before)
    if digest(collection["runNonceSha256"], "$.collection.runNonceSha256") != sha256_bytes(
        bytes.fromhex(transcript["nonce"])
    ) or digest(collection["transcriptSha256"], "$.collection.transcriptSha256") != sha256_bytes(
        transcript["canonical"]
    ):
        reject("collection-binding", "$.collection", "nonce/transcript digest mismatch")
    return root
