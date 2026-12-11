#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STUDIO="${ANDROID_STUDIO:-/Applications/Android Studio.app}"
export JAVA_HOME="${JAVA_HOME:-$STUDIO/Contents/jbr/Contents/Home}"
KOTLINC="${KOTLINC:-$STUDIO/Contents/plugins/Kotlin/kotlinc/bin/kotlinc}"
JAVA="$JAVA_HOME/bin/java"
SDK="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
AJAR="$(find "$SDK/platforms" -name android.jar -type f | sort -V | tail -1)"
JSON_JAR="${SC_ANDROID_HOST_JSON_JAR:-$STUDIO/Contents/plugins/grazie/lib/org.json-json.jar}"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-android-standard-source-session.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

[[ -x "$KOTLINC" && -x "$JAVA" && -f "$AJAR" && -f "$JSON_JAR" ]] || {
  printf 'android_standard_source_session_missing_host_toolchain\n' >&2
  exit 1
}

# Keep the internal test-app policy regression reachable from the normal Source gate.
KOTLINC="$KOTLINC" JAVA="$JAVA" bash "$ROOT/android/tools/tests/check-internal-root-access.sh"

library="$("$ROOT/tools/build-android-wire-host.sh")"
case "$(uname -s):$(uname -m)" in
  Darwin:arm64) core_target=aarch64-apple-darwin; source_lifecycle_link=(-framework Security) ;;
  Darwin:x86_64) core_target=x86_64-apple-darwin; source_lifecycle_link=(-framework Security) ;;
  Linux:x86_64) core_target=x86_64-unknown-linux-gnu; source_lifecycle_link=() ;;
  *) printf 'android_standard_source_lifecycle_host_unsupported\n' >&2; exit 1 ;;
esac
core_archive="$ROOT/.build/core-ffi/$core_target/ffi-release/libsuperconnect_core.a"
[[ -s "$core_archive" ]] || {
  printf 'android_standard_source_lifecycle_core_archive_missing\n' >&2
  exit 1
}
"${CXX:-clang++}" -std=c++17 -Wall -Wextra -Werror \
  -I"$ROOT/core/include" -I"$ROOT/android/core-wire/include" \
  "$ROOT/android/core-wire/src/AndroidSourceLifecycleBridge.cpp" \
  "$ROOT/android/core-wire/tests/core_source_lifecycle_bridge_test.cpp" \
  "$core_archive" "${source_lifecycle_link[@]}" \
  -o "$TMP/core-source-lifecycle-bridge-test"
"$TMP/core-source-lifecycle-bridge-test"

"${CXX:-clang++}" -std=c++17 -Wall -Wextra -Werror \
  -I"$ROOT/core/include" -I"$ROOT/android/core-wire/include" \
  "$ROOT/android/core-wire/src/AndroidStandardSourceMediaRecoveryBridge.cpp" \
  "$ROOT/android/core-wire/tests/core_media_recovery_bridge_test.cpp" \
  "$core_archive" "${source_lifecycle_link[@]}" \
  -o "$TMP/core-media-recovery-bridge-test"
"$TMP/core-media-recovery-bridge-test"

"${CXX:-clang++}" -std=c++17 -Wall -Wextra -Werror \
  -I"$ROOT/core/include" -I"$ROOT/android/core-wire/include" \
  "$ROOT/android/core-wire/src/AndroidMediaReceiverRecoveryBridge.cpp" \
  "$ROOT/android/core-wire/tests/core_media_receiver_recovery_bridge_test.cpp" \
  "$core_archive" "${source_lifecycle_link[@]}" \
  -o "$TMP/core-media-receiver-recovery-bridge-test"
"$TMP/core-media-receiver-recovery-bridge-test"

mapfile_compat() {
  local output="$1"
  shift
  "$@" > "$output"
}
mapfile_compat "$TMP/sources" find \
  "$ROOT/android/protocol/src/main/kotlin" \
  "$ROOT/android/app/src/main/kotlin" \
  "$ROOT/android/app/src/standard/kotlin" -name '*.kt' -type f
sort -o "$TMP/sources" "$TMP/sources"
grep -Fvx -e "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/HuaweiAppGalleryIapBridge.kt" \
  "$TMP/sources" > "$TMP/host-sources"

HOST_CP="$JSON_JAR:$AJAR"
BUILD_CONFIG_HOST_STUB="$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/BuildConfigHostStub.kt"
[[ -f "$BUILD_CONFIG_HOST_STUB" ]] || {
  printf 'android_standard_source_session_build_config_host_stub_missing\n' >&2
  exit 1
}
"$KOTLINC" -cp "$HOST_CP" -jvm-target 17 \
  $(<"$TMP/host-sources") \
  "$BUILD_CONFIG_HOST_STUB" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/StandardSourceSessionLoopbackCheck.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/SecretStoreConcurrencyCheck.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/StandardSourceCapabilityFailClosedCheck.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/StandardTcpDialTransportLifecycleCheck.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/StandardH264AccessUnitParserCheck.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/StandardSourceMediaWriterCheck.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/StandardSourceMediaRecoveryCheck.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/ReceiverRecoveryAnchorCheck.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/StandardProjectionResourceStackCheck.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/StandardProjectionHandoffCheck.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/StandardSourceConnectionRecoveryCheck.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/StandardSourceConnectionRecoveryOwnerCheck.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/StandardSourceLifecycleNativeCheck.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/HuaweiAppGalleryIapBridgeHostStub.kt" \
  -include-runtime -d "$TMP/standard-source-session.jar"
"$JAVA" -Dsuperconnect.wire.library="$library" \
  -cp "$TMP/standard-source-session.jar:$HOST_CP" \
  com.superconnect.receiver.StandardSourceSessionLoopbackCheckKt
"$JAVA" -cp "$TMP/standard-source-session.jar:$HOST_CP" \
  com.superconnect.receiver.SecretStoreConcurrencyCheckKt
"$JAVA" -Dsuperconnect.wire.library="$library" \
  -cp "$TMP/standard-source-session.jar:$HOST_CP" \
  com.superconnect.receiver.StandardSourceCapabilityFailClosedCheckKt
"$JAVA" -cp "$TMP/standard-source-session.jar:$HOST_CP" \
  com.superconnect.receiver.StandardTcpDialTransportLifecycleCheckKt
"$JAVA" -cp "$TMP/standard-source-session.jar:$HOST_CP" \
  com.superconnect.receiver.StandardH264AccessUnitParserCheckKt
"$JAVA" -Dsuperconnect.wire.library="$library" \
  -cp "$TMP/standard-source-session.jar:$HOST_CP" \
  com.superconnect.receiver.StandardSourceMediaWriterCheckKt
"$JAVA" -Dsuperconnect.wire.library="$library" \
  -cp "$TMP/standard-source-session.jar:$HOST_CP" \
  com.superconnect.receiver.StandardSourceMediaRecoveryCheckKt
"$JAVA" -Dsuperconnect.wire.library="$library" \
  -cp "$TMP/standard-source-session.jar:$HOST_CP" \
  com.superconnect.receiver.ReceiverRecoveryAnchorCheckKt
"$JAVA" -cp "$TMP/standard-source-session.jar:$HOST_CP" \
  com.superconnect.receiver.StandardProjectionResourceStackCheckKt
"$JAVA" -Dsuperconnect.wire.library="$library" \
  -cp "$TMP/standard-source-session.jar:$HOST_CP" \
  com.superconnect.receiver.StandardProjectionHandoffCheckKt
"$JAVA" -Dsuperconnect.wire.library="$library" \
  -cp "$TMP/standard-source-session.jar:$HOST_CP" \
  com.superconnect.receiver.StandardSourceConnectionRecoveryCheckKt
"$JAVA" -Dsuperconnect.wire.library="$library" \
  -cp "$TMP/standard-source-session.jar:$HOST_CP" \
  com.superconnect.receiver.StandardSourceConnectionRecoveryOwnerCheckKt
"$JAVA" -Dsuperconnect.wire.library="$library" \
  -cp "$TMP/standard-source-session.jar:$HOST_CP" \
  com.superconnect.receiver.StandardSourceLifecycleNativeCheckKt

MAIN="$ROOT/android/app/src/main/kotlin/com/superconnect/receiver"
STANDARD="$ROOT/android/app/src/standard/kotlin/com/superconnect/receiver"
for source in StandardSourceSessionDriver.kt StandardSourceCapabilityDriver.kt StandardTcpDialTransport.kt \
  StandardSourceSessionNative.kt StandardSourceAuthCrypto.kt StandardSourceSessionArtifacts.kt \
  StandardSourceSessionDispatch.kt StandardSourceSessionDeadlineOwner.kt StandardSourceSecureIngress.kt \
  StandardSourceMediaContract.kt StandardSourceReceiverProgress.kt \
  StandardSourceSessionMediaOwner.kt StandardSourceMediaWriter.kt \
  StandardSourceMediaRecovery.kt \
  StandardSourceMediaLedger.kt StandardH264AccessUnitParser.kt StandardEncoderOutputContract.kt \
  StandardMediaProjectionEncoder.kt StandardProjectionEncoderResources.kt \
  StandardProjectionEncoderGenerationOwner.kt StandardProjectionEncoderTransitionOwner.kt \
  StandardProjectionEncoderCoordinator.kt \
  StandardMediaProjectionService.kt StandardProjectionHandoff.kt StandardProjectionPermissionHandoff.kt \
  StandardProjectionTerminal.kt \
  StandardProjectionPermissionHandoff.kt \
  StandardProjectionResourceStack.kt \
  StandardSourceConnectionRecoveryNative.kt StandardSourceConnectionRecoveryRuntime.kt \
  StandardSourceConnectionRecoveryOwner.kt StandardSourceConnectionRecoverySupport.kt \
  StandardSourceConnectionPlatform.kt StandardSourceCallbackRegistrations.kt StandardSourceRecoverySession.kt \
  StandardSourceRouteAuthority.kt \
  StandardSourceRecoveryMediaRoute.kt StandardSourceRecoveryDrain.kt \
  StandardSourceRecoveryEvidenceState.kt StandardSourceMediaProgressWatchdog.kt \
  StandardSourceAddressResolver.kt \
  StandardSourceStreamEpoch.kt AndroidDeviceEvidenceRuntime.kt SuperconnectApplication.kt \
  StandardSourceEvidenceFacts.kt; do
  [[ -f "$STANDARD/$source" && ! -e "$MAIN/$source" ]] || {
    printf 'android_standard_source_session_wrong_source_set: %s\n' "$source" >&2
    exit 1
  }
  (( $(wc -l < "$STANDARD/$source") <= 500 )) || {
    printf 'android_standard_source_session_file_too_large: %s\n' "$source" >&2
    exit 1
  }
done

if rg -n 'MediaProjection|requestPermissions|startActivityForResult|startForegroundService' \
  "$STANDARD/StandardSourceSessionDriver.kt" "$STANDARD/StandardSourceCapabilityDriver.kt" \
  "$STANDARD/StandardTcpDialTransport.kt"; then
  printf 'android_standard_source_control_owner_starts_permission\n' >&2
  exit 1
fi
PLATFORM="$STANDARD/StandardSourceConnectionPlatform.kt"
check_route_pairing() {
  local platform="$1"
  for token in \
    'StandardSourceDialRouteKind.Loopback' 'resolver = LiteralStandardSourceAddressResolver(addresses)' \
    'StandardSourceDialRouteKind.Default' 'DEFAULT_ROUTE_ID' \
    'socketFactory = ::Socket' 'BlockingStandardSourceAddressResolver' \
    'StandardSourceDialRouteKind.Preferred' \
    'selected.network.socketFactory.createSocket()' \
    'AndroidStandardSourceAddressResolver(selected.network)' \
    'routeAuthorities.issue(snapshot)'; do
    rg -Fq "$token" "$platform" || {
      printf 'android_standard_source_route_pairing_missing: %s\n' "$token" >&2
      return 1
    }
  done
  python3 - "$platform" <<'PY'
import re
import sys
from pathlib import Path

text = re.sub(r"\s+", " ", Path(sys.argv[1]).read_text())
required = (
    "socketFactory = ::Socket, resolver = LiteralStandardSourceAddressResolver(addresses)",
    "socketFactory = ::Socket, resolver = BlockingStandardSourceAddressResolver { endpoint -> InetAddress.getAllByName(endpoint.host).toList() },",
    "socketFactory = { selected.network.socketFactory.createSocket() }, resolver = AndroidStandardSourceAddressResolver(selected.network),",
)
for value in required:
    if text.count(value) != 1:
        raise SystemExit("android_standard_source_route_pairing_not_unique:" + value)
PY
}

check_route_pairing "$PLATFORM" || exit 1
mutated_platform="$TMP/StandardSourceConnectionPlatform.preferred-default-mutation.kt"
python3 - "$PLATFORM" "$mutated_platform" <<'PY'
import sys
from pathlib import Path

source = Path(sys.argv[1]).read_text()
old = """socketFactory = { selected.network.socketFactory.createSocket() },
                resolver = AndroidStandardSourceAddressResolver(selected.network),"""
new = """socketFactory = ::Socket,
                resolver = BlockingStandardSourceAddressResolver { endpoint ->
                    InetAddress.getAllByName(endpoint.host).toList()
                },"""
if source.count(old) != 1:
    raise SystemExit("android_standard_source_route_mutation_fixture_not_unique")
Path(sys.argv[2]).write_text(source.replace(old, new))
PY
if check_route_pairing "$mutated_platform" >/dev/null 2>&1; then
  printf 'android_standard_source_route_mutation_not_rejected\n' >&2
  exit 1
fi
printf 'ok: Android Standard source route branches pair socket, resolver and authority; preferred-unbound mutation rejected\n'
rg -q 'SessionReducerSide\.Initiator' "$STANDARD/StandardSourceSessionDriver.kt"
rg -q 'SessionReducerMediaRole\.Host' "$STANDARD/StandardSourceSessionDriver.kt"
rg -q 'sourceWorkspaceProfileV2' "$STANDARD/StandardWorkspaceChrome.kt"
rg -q 'canRequestProjection: Boolean get\(\) =' "$STANDARD/StandardSourceWorkspaceState.kt"
rg -q 'if \(workspace == StandardWorkspace.Receiver\)' \
  "$STANDARD/StandardWorkspaceChrome.kt"
rg -q 'override fun onActivityStop\(\)' "$STANDARD/StandardWorkspaceChrome.kt"
rg -q 'workspaceChrome.onActivityStop\(\)' "$MAIN/MainActivity.kt"
rg -q 'Channel\.VIDEO' "$STANDARD/StandardSourceMediaWriter.kt"
rg -q 'VideoMetaFields\(' "$STANDARD/StandardSourceMediaWriter.kt"
rg -q 'StandardSourceMediaLedger\(' "$STANDARD/StandardSourceMediaWriter.kt"
rg -Fq 'reducer.push(input)' "$STANDARD/StandardSourceSecureIngress.kt"
rg -Fq 'val envelope = frame.control' "$STANDARD/StandardSourceSecureIngress.kt"
rg -Fq 'transport.sendSourceControl(value, reducer::sealFrame)' \
  "$STANDARD/StandardSourceSessionDriver.kt"
if rg -n 'FrameDecoder|ControlEnvelopeNative\.claimKind|FrameCodec\.encode' \
  "$STANDARD/StandardSourceSessionDriver.kt" "$STANDARD/StandardSourceSessionDispatch.kt" \
  "$STANDARD/StandardSourceSessionArtifacts.kt" "$STANDARD/StandardSourceSecureIngress.kt"; then
  printf 'android_standard_source_bypasses_secure_connection_runtime\n' >&2
  exit 1
fi
rg -Fq 'StandardProjectionPermissionHandoff.current()?.let' "$STANDARD/StandardWorkspaceChrome.kt"
rg -Fq 'StandardProjectionPermissionHandoff.consumeResult(requestId)' "$STANDARD/StandardWorkspaceChrome.kt"
rg -Fq 'StandardProjectionPermissionHandoff.abortBeforeLaunch(claim.id)' "$STANDARD/StandardWorkspaceChrome.kt"
rg -Fq 'standardSourceEndpointFromInput(host, port) ?: run' "$STANDARD/StandardWorkspaceChrome.kt"
rg -Fq 'receiverProgressDiagnostic' "$STANDARD/StandardSourceWorkspaceState.kt"
if rg -n 'JSONObject|CapabilityIntentV2FlatObjectParser' "$STANDARD/StandardSourceReceiverProgress.kt"; then
  printf 'android_standard_source_progress_not_independent_raw_codec\n' >&2
  exit 1
fi
rg -q 'MediaProjectionManager' "$STANDARD/StandardMediaProjectionService.kt"
rg -Fq 'StandardSourceLifecyclePlatformDriver' "$STANDARD/StandardMediaProjectionService.kt"
rg -Fq 'StandardSourceLifecycleRuntime(this)' "$STANDARD/StandardMediaProjectionService.kt"
rg -Fq 'accepts(generation)' "$STANDARD/StandardMediaProjectionService.kt"
rg -Fq 'driversDrained(generation)' "$STANDARD/StandardMediaProjectionService.kt"
rg -Fq 'override fun startDrivers' "$STANDARD/StandardMediaProjectionService.kt"
rg -Fq 'override fun stopDrivers' "$STANDARD/StandardMediaProjectionService.kt"
rg -Fq 'protected override fun dump' "$STANDARD/StandardMediaProjectionService.kt"
rg -Fq 'AndroidDeviceEvidenceRuntime.dump(args)' "$STANDARD/StandardMediaProjectionService.kt"
if rg -n 'Binder\.getCallingUid|getCallingUid\(' "$STANDARD/StandardMediaProjectionService.kt"; then
  printf 'android_standard_evidence_dump_uses_lost_binder_identity\n' >&2
  exit 1
fi
[[ ! -e "$ROOT/android/app/src/free" ]] || {
  printf 'android_standard_source_retired_free_root_restored\n' >&2; exit 1
}
rg -q 'FOREGROUND_SERVICE_MEDIA_PROJECTION' "$ROOT/android/app/src/standard/AndroidManifest.xml"
printf 'ok: Android Standard source is TCP/Rust/v2 plus explicit MediaProjection H264 view-only media\n'
