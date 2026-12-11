#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

python3 - "$ROOT" <<'PY'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
android_policy = root / "android/app/src/standard/kotlin/com/superconnect/receiver/ProductPolicy.kt"
android_state = root / "android/app/src/standard/kotlin/com/superconnect/receiver/StandardSourceWorkspaceState.kt"
android_view = root / "android/app/src/standard/kotlin/com/superconnect/receiver/StandardSourceDashboardView.kt"
mac_authorization = root / "mac/Sources/superconnect-app/ViewModels/MacPrivateReceiverViewModel.swift"
mac_composition = root / "mac/Sources/superconnect-app/Services/Connection/Role/MacPrivateReceiverComposition.swift"
mac_loopback = root / "mac/Tests/SuperconnectConsumerTests/MacSourcePrivateReceiverLoopbackHarness.swift"

expected_marker = "sc_view_only_contract_v1:mirror:windowed:view_only:reliable:direct"


def fail(code: str) -> None:
    raise SystemExit(code)


def between(source: str, start: str, end: str, code: str) -> str:
    try:
        return source.split(start, 1)[1].split(end, 1)[0]
    except IndexError:
        fail(code)


def require(block: str, needle: str, code: str) -> None:
    if needle not in block:
        fail(f"{code}: {needle}")


def conditional_branches(source: str, declaration: str, code: str) -> tuple[str, str]:
    pattern = re.compile(
        r"^[ \t]*#if SC_INTERNAL_ROOT_TEST_ACCESS[ \t]*$"
        r"(?P<root>.*?)"
        r"^[ \t]*#else[ \t]*$"
        r"(?P<standard>.*?)"
        r"^[ \t]*#endif[ \t]*$",
        re.MULTILINE | re.DOTALL,
    )
    matches = [
        match for match in pattern.finditer(source)
        if declaration in match.group("root") and declaration in match.group("standard")
    ]
    if len(matches) != 1:
        fail(code)
    return matches[0].group("root"), matches[0].group("standard")


android = android_policy.read_text(encoding="utf-8")
source_profile = between(
    android,
    "val sourceWorkspaceProfileV2",
    "fun acceptsPeerLowLatency",
    "android_standard_source_profile_block_missing",
)
for field, value in (
    ("localRoleBits", "IntentV2Bits.ROLE_SOURCE"),
    ("sourceTopologyBits", "IntentV2Bits.SOURCE_MIRROR"),
    ("sinkPresentationBits", "IntentV2Bits.SINK_WINDOWED"),
    ("inputPolicyBits", "IntentV2Bits.INPUT_VIEW_ONLY"),
    ("transportPreferenceBits", "IntentV2Bits.TRANSPORT_RELIABLE"),
    ("topologyBits", "IntentV2Bits.TOPOLOGY_DIRECT"),
):
    require(source_profile, f"{field} = {value}", "android_standard_source_contract_axis_mismatch")
if " or " in source_profile:
    fail("android_standard_source_contract_axis_is_not_exact")

android_marker = re.search(
    r'sourceViewOnlyContractMarker\s*=\s*"([^"]+)"', android, re.MULTILINE
)
if android_marker is None or android_marker.group(1) != expected_marker:
    fail("android_standard_source_contract_marker_mismatch")

mac = mac_composition.read_text(encoding="utf-8")
mac_marker = re.search(r'viewOnlyContractMarker\s*=\s*"([^"]+)"', mac, re.MULTILINE)
if mac_marker is None or mac_marker.group(1) != expected_marker:
    fail("mac_standard_receiver_contract_marker_mismatch")

root_intent_source, standard_intent_source = conditional_branches(
    mac,
    "private static let viewOnlyIntent = CollaborationIntentDraft(",
    "mac_receiver_intent_variants_missing",
)
for label, source, input_policy in (
    ("root", root_intent_source, ".remoteControl"),
    ("standard", standard_intent_source, ".viewOnly"),
):
    receiver_intent = between(
        source,
        "private static let viewOnlyIntent = CollaborationIntentDraft(",
        ")",
        f"mac_{label}_receiver_intent_block_missing",
    )
    for field, value in (
        ("localRole", ".sink"),
        ("sourceTopology", ".mirror"),
        ("sinkPresentation", ".windowed"),
        ("inputPolicy", input_policy),
        ("transportPreference", ".reliable"),
        ("topology", ".direct"),
    ):
        require(
            receiver_intent,
            f"{field}: {value}",
            f"mac_{label}_receiver_contract_axis_mismatch",
        )

root_profile, standard_profile = conditional_branches(
    mac,
    "private static let viewOnlyIntentProductProfile =",
    "mac_receiver_product_profile_variants_missing",
)
for needle in (
    "localRoles: [.sink]",
    "sourceTopologies: [.mirror]",
    "sinkPresentations: [.windowed]",
    "inputPolicies: [.viewOnly, .remoteControl]",
    "transportPreferences: [.reliable]",
    "topologies: [.direct]",
):
    require(root_profile, needle, "mac_root_receiver_product_profile_mismatch")
require(
    standard_profile,
    "PortableCapabilityIntentProductProfile(exact: .init(viewOnlyIntent))",
    "mac_standard_receiver_product_profile_not_exact",
)

configuration = between(
    mac,
    "static func makeConfiguration(",
    "static func makeService(",
    "mac_standard_receiver_configuration_block_missing",
)
for needle in (
    "projection: .mirror",
    "collaborationIntent: viewOnlyIntent",
    "intentProductProfile: viewOnlyIntentProductProfile",
):
    require(configuration, needle, "mac_standard_receiver_contract_not_in_active_composition")
authorization = mac_authorization.read_text(encoding="utf-8")
standard_authorization = between(
    authorization,
    "static let standardAllDevice = Self(capabilities: [",
    "])",
    "mac_standard_receiver_authorization_block_missing",
)
for capability in (".projectionExtend", ".projectionMirror"):
    require(standard_authorization, capability, "mac_standard_receiver_projection_authorization_missing")

loopback = mac_loopback.read_text(encoding="utf-8")
for needle in (
    "projectionMode: .mirror",
    "projection: .mirror",
    "inputPolicy: .viewOnly",
    "capabilityIntentProductProfile: .init(exact: .init(",
    "intentProductProfile: .init(exact: .init(",
    "collaborationIntent: MacSourcePrivateReceiverViewOnlyContract.sourceIntent",
    "collaborationIntent: MacSourcePrivateReceiverViewOnlyContract.receiverIntent",
):
    require(loopback, needle, "mac_source_private_receiver_loopback_contract_mismatch")

state = android_state.read_text(encoding="utf-8")
view = android_view.read_text(encoding="utf-8")
for needle in ("StandardInteractionPolicy", "StandardInteractionPolicy.ViewOnly"):
    require(state, needle, "android_standard_view_only_state_missing")
for needle in (
    "固定镜像、窗口观看与可靠直连合同",
    "当前仅支持查看，不会请求或启用远程控制。",
):
    require(view, needle, "android_standard_view_only_copy_missing")
for forbidden in ("StandardControlAction", "仅表达请求控制意图"):
    if forbidden in state or forbidden in view:
        fail(f"android_standard_source_stale_control_copy_or_state: {forbidden}")

for production in (android_policy, android_state, android_view, mac_composition):
    text = production.read_text(encoding="utf-8")
    for forbidden in (
        "MediaProjectionManager",
        "getMediaProjection",
        "startForegroundService",
        "NWConnection",
        "TcpClient",
    ):
        if forbidden in text:
            fail(f"view_only_contract_slice_crossed_runtime_seam: {production.relative_to(root)}: {forbidden}")

print("ok: Android Standard stays view-only; Mac Standard is exact and root selects the peer policy")
PY
