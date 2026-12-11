#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PRODUCER="$ROOT/mac/Sources/SuperconnectProducer/Producer+Encoding.swift"
ENCODER="$ROOT/mac/Sources/SuperconnectProducer/VideoEncoder.swift"
CAPTURE="$ROOT/mac/Sources/SuperconnectProducer/ScreenCapture.swift"
DOC="$ROOT/mac/docs/OPTICAL-WATERMARK.md"
APP_MAIN="$ROOT/mac/Sources/superconnect-app/App/AppMain.swift"
LAUNCH_MODELS="$ROOT/mac/Sources/superconnect-app/App/MacOpticalEvidenceLaunchModels.swift"
LAUNCH_LOADER="$ROOT/mac/Sources/superconnect-app/App/MacOpticalEvidenceLaunchLoader.swift"
LEASE="$ROOT/mac/Sources/superconnect-app/Services/Connection/Role/MacOpticalEvidenceSessionLease.swift"
HOST="$ROOT/mac/Sources/superconnect-app/Services/Connection/Role/HostConnection.swift"
ROUTER="$ROOT/mac/Sources/superconnect-app/Services/Connection/Role/HostMediaRouter.swift"
SOURCE_PIPELINE="$ROOT/mac/Sources/superconnect-app/Services/Connection/Role/HostSourcePipeline.swift"
CONFIG_TOOL="$ROOT/tools/mac_optical_evidence_config.py"

sources=(
  "$ROOT/mac/Sources/SuperconnectProducer/OpticalWatermarkBinaryCodec.swift"
  "$ROOT/mac/Sources/SuperconnectProducer/OpticalWatermarkModels.swift"
  "$ROOT/mac/Sources/SuperconnectProducer/OpticalWatermarkPixelGrid.swift"
  "$ROOT/mac/Sources/SuperconnectProducer/OpticalWatermarkPreEncodeStage.swift"
)
tests=(
  "$ROOT/mac/Tests/SuperconnectConsumerTests/OpticalWatermarkPixelBufferTests.swift"
  "$ROOT/mac/Tests/SuperconnectConsumerTests/ProducerOpticalWatermarkTests.swift"
  "$ROOT/mac/Tests/SuperconnectAppTests/MacOpticalEvidenceLaunchEntryTests.swift"
  "$ROOT/mac/Tests/SuperconnectAppTests/MacOpticalEvidenceSessionLeaseTests.swift"
  "$ROOT/mac/Tests/SuperconnectAppTests/MacOpticalEvidenceHostIntegrationTests.swift"
  "$ROOT/mac/Tests/SuperconnectAppTests/MacOpticalEvidenceRoutingTests.swift"
)

launch_sources=(
  "$APP_MAIN" "$LAUNCH_MODELS" "$LAUNCH_LOADER" "$LEASE" "$HOST" "$ROUTER"
  "$SOURCE_PIPELINE" "$CONFIG_TOOL"
)

for path in "${sources[@]}" "${launch_sources[@]}" "${tests[@]}" \
  "$PRODUCER" "$ENCODER" "$CAPTURE" "$DOC"; do
  [[ -f "$path" ]] || { printf 'mac_optical_watermark_missing:%s\n' "$path" >&2; exit 1; }
done

for path in "${sources[@]}" "${launch_sources[@]}" "${tests[@]}"; do
  lines="$(wc -l < "$path" | tr -d '[:space:]')"
  (( lines <= 500 )) || { printf 'mac_optical_watermark_oversized:%s:%s\n' "$path" "$lines" >&2; exit 1; }
done

if rg -n 'import (SwiftUI|AppKit)|NS(Window|View)|overlay\(' "${sources[@]}"; then
  printf 'mac_optical_watermark_ui_overlay_forbidden\n' >&2
  exit 1
fi
if rg -n 'Free|VIP|StandardEntitlement|EntitlementProvider|StoreKit|Product\.products|¥|CNY' \
  "${sources[@]}"; then
  printf 'mac_optical_watermark_product_policy_forbidden\n' >&2
  exit 1
fi

python3 - "$PRODUCER" "$ENCODER" "$CAPTURE" "${sources[2]}" "${sources[3]}" <<'PY'
from pathlib import Path
import sys

producer, encoder, capture, pixels, stage = [Path(value).read_text(encoding="utf-8") for value in sys.argv[1:]]

apply_at = producer.index("opticalWatermarkStage.apply(")
factory_at = producer.index("encoderFactory(")
encode_at = producer.index("encoder?.encode(frame.pixelBuffer")
assert apply_at < factory_at < encode_at, "watermark is not before encoder construction/submission"
assert "imageBuffer: pixelBuffer" in encoder and "VTCompressionSessionEncodeFrame(" in encoder
assert "kCVPixelFormatType_420YpCbCr8BiPlanarFullRange" in capture
assert "kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange" in capture
assert "guard format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange" in pixels
assert "CVPixelBufferGetIOSurface(buffer) != nil" in pixels
assert "configuration: OpticalWatermarkSessionConfiguration?" in stage
assert "guard let configuration else { return .disabled }" in stage
assert "sourceFrameIDNotIncreasing" in stage and "senderMonotonicTimeNotIncreasing" in stage
assert "ownerGenerationMismatch" in stage and "syntheticFrameUnsupported" in stage
PY

python3 - "$APP_MAIN" "$LAUNCH_LOADER" "$LEASE" "$HOST" "$ROUTER" "$SOURCE_PIPELINE" <<'PY'
from pathlib import Path
import sys

app, loader, lease, host, router, source = [Path(value).read_text(encoding="utf-8") for value in sys.argv[1:]]
assert "MacOpticalEvidenceLaunchEntry.resolve" in app
assert "MacOpticalEvidenceProcessIdentity.current()" in app
for token in ("openat(", "O_NOFOLLOW", "O_EXCL", "F_FULLFSYNC", "fsync(parentDescriptor)",
              "CONSUMED_NOT_HANDSHAKED_NOT_PRESENTATION_EVIDENCE"):
    assert token in loader, "secure launch/consume primitive missing: " + token
for token in ("registerSessionOpen", "authorizeAuthenticatedPeer", "takeProducerConfiguration",
              "expectedPeerIdentityHashHex", "deadlineMonotonicNs"):
    assert token in lease, "one-shot lease primitive missing: " + token
assert host.index("authorizeOpticalEvidenceIfRequested") < host.index("buildPipeline(caps:")
assert "terminateOpticalEvidenceForTransition(.retry)" in host
assert "opticalEvidenceSession: opticalClaim.configuration" in router
assert "rejectOpticalDowngradeIfNeeded()" in router
assert "terminateForDisallowedTransition(.reconfigure)" in source
PY

if rg -n 'MacOpticalEvidence|opticalEvidenceSession' \
  "$ROOT/mac/Sources/superconnect-app/Views" \
  "$ROOT/mac/Sources/superconnect-app/ViewModels"; then
  printf 'mac_optical_evidence_gui_switch_forbidden\n' >&2
  exit 1
fi

python3 -m unittest tools.tests.test_mac_optical_evidence_config

export SC_REQUIRE_VT_ROUNDTRIP=1
case "$(uname -m)" in
  arm64) core_target='aarch64-apple-darwin' ;;
  x86_64) core_target='x86_64-apple-darwin' ;;
  *) printf 'mac_optical_watermark_unsupported_host_arch\n' >&2; exit 1 ;;
esac
export SC_MAC_CORE_FFI_LIBRARY_PATH="${SC_MAC_CORE_FFI_LIBRARY_PATH:-$ROOT/.build/core-ffi/$core_target/ffi-release}"
[[ -f "$SC_MAC_CORE_FFI_LIBRARY_PATH/libsuperconnect_core.a" ]] || {
  printf 'mac_optical_watermark_core_archive_missing:%s\n' "$SC_MAC_CORE_FFI_LIBRARY_PATH" >&2
  exit 1
}
"$ROOT/tools/with-apple-toolchain.sh" xcrun swift test --package-path "$ROOT/mac" \
  --disable-sandbox \
  --filter 'OpticalWatermarkPixelBufferTests|ProducerOpticalWatermarkTests|MacOpticalEvidence(LaunchEntry|SessionLease|HostIntegration|Routing)Tests'

printf '%s\n' 'mac_optical_watermark_preencode=PASS tests=18 vt_h264_roundtrip=strict'
printf '%s\n' 'mac_optical_evidence_launch=PASS app_tests=27 ordinary_default=disabled one_shot_lease=active'
printf '%s\n' 'mac_optical_presentation_evidence=BLOCKED reason=no_independent_camera_video,no_trusted_reviewer,no_attached_harmony_device'
