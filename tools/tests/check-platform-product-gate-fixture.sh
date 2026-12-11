#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
GATE="$ROOT/tools/gate-platform-products.sh"
HAP_GATE="$ROOT/tools/gates/run-harmony-hap.sh"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-platform-product-gate.XXXXXX")"
created_napi_link=0
created_install_lock=0
cleanup() {
  rm -rf "$TMP"
  if (( created_napi_link == 1 )); then
    rm -f "$ROOT/harmony/entry/oh_modules/libsuperconnect.so"
    rmdir "$ROOT/harmony/entry/oh_modules" 2>/dev/null || true
  fi
  if (( created_install_lock == 1 )); then
    rm -f "$ROOT/harmony/oh_modules/.ohpm/lock.json5"
    rmdir "$ROOT/harmony/oh_modules/.ohpm" "$ROOT/harmony/oh_modules" 2>/dev/null || true
  fi
}
trap cleanup EXIT

expected_host=$'core-layout\ncore-abi\nsecure-connection-runtime\ncross-platform-capabilities\ncommercial-offerings\nrelease-manifest-v3-contract\ncommercial-license\ncommercial-license-service\nui-theme\nmodule-size\nmac-core-active\nmac-optical-watermark\nmac-connection-recovery-active\nmac-receiver-progress-portable\nmac-private-receiver-transport\nmac-private-receiver-wire-ingress\nmac-private-session-control-wire\nmac-private-receiver-media-control\nmac-private-responder-owner-transport\nwindows-portable\nharmony-active-host\nandroid-capability-active\nandroid-intent-v2-active\nandroid-listener-active\nandroid-input-ownership-active\nandroid-receiver-presentation-active\nandroid-standard-source-session-active\nandroid-recovery-native-boundary\nandroid-ui-status'
expected_full="$expected_host"$'\nharmony-hap\nipados-adapter'

[[ "$($GATE --list)" == "$expected_host" ]] || {
  printf 'platform_product_gate_host_inventory_mismatch\n' >&2
  exit 1
}
[[ "$($GATE --full --list)" == "$expected_full" ]] || {
  printf 'platform_product_gate_full_inventory_mismatch\n' >&2
  exit 1
}
grep -Fq 'run_gate mac-core-active bash "$ROOT/mac/test-core-active.sh"' "$GATE" || {
  printf 'platform_product_gate_mac_core_active_command_missing\n' >&2
  exit 1
}

# The native test launcher must consume the supplied server archive, not rebuild Rust on Mac.
mac_launcher="$TMP/mac-launcher"
mkdir -p "$mac_launcher/mac" "$mac_launcher/tools"
cp "$ROOT/mac/test-core-active.sh" "$mac_launcher/mac/test-core-active.sh"
cat > "$mac_launcher/tools/build-mac-core-ffi.sh" <<'EOF'
#!/usr/bin/env bash
printf 'unexpected local Rust build\n' > "$SC_LAUNCHER_BUILD_MARKER"
printf 'mac_launcher_unexpected_local_rust_build\n' >&2
exit 91
EOF
cat > "$mac_launcher/tools/with-apple-toolchain.sh" <<'EOF'
#!/usr/bin/env bash
set -eu
[[ "$SC_MAC_CORE_FFI_LIBRARY_PATH" == "$SC_LAUNCHER_EXPECTED_CORE" ]]
printf '%s\n' "$@"
exit "${SC_LAUNCHER_TEST_EXIT:-0}"
EOF
chmod +x "$mac_launcher/tools/"*.sh
export SC_LAUNCHER_EXPECTED_CORE="$TMP/server-built-core"
export SC_LAUNCHER_BUILD_MARKER="$TMP/local-rust-build-called"
SC_MAC_CORE_FFI_LIBRARY_PATH="$SC_LAUNCHER_EXPECTED_CORE" \
  bash "$mac_launcher/mac/test-core-active.sh" --filter RealTCP \
  > "$TMP/mac-launcher.log"
[[ ! -e "$SC_LAUNCHER_BUILD_MARKER" ]]
[[ "$(cat "$TMP/mac-launcher.log")" == \
  "$(printf '%s\n' xcrun swift test --package-path "$mac_launcher/mac" --filter RealTCP)" ]]
if SC_MAC_CORE_FFI_LIBRARY_PATH="$SC_LAUNCHER_EXPECTED_CORE" SC_LAUNCHER_TEST_EXIT=23 \
    bash "$mac_launcher/mac/test-core-active.sh" > /dev/null; then
  printf 'platform_product_gate_mac_launcher_masked_failure\n' >&2
  exit 1
else
  [[ "$?" -eq 23 ]]
fi

grep -Fq 'run_gate mac-optical-watermark bash "$ROOT/tools/check-mac-optical-watermark.sh"' "$GATE" || {
  printf 'platform_product_gate_mac_optical_watermark_command_missing\n' >&2
  exit 1
}
if grep -Fq 'test-core-shadow.sh' "$GATE"; then
  printf 'platform_product_gate_removed_mac_shadow_command_present\n' >&2
  exit 1
fi
grep -Fq 'run_gate windows-portable run_windows_portable' "$GATE" || {
  printf 'platform_product_gate_windows_portable_command_missing\n' >&2
  exit 1
}
if grep -Eq 'windows-shadow|run_windows_shadow|platform-shadow-windows' "$GATE"; then
  printf 'platform_product_gate_removed_windows_shadow_name_present\n' >&2
  exit 1
fi
grep -Fq 'run_gate harmony-active-host bash "$ROOT/tools/check-harmony-core-bridge.sh"' "$GATE" || {
  printf 'platform_product_gate_harmony_active_command_missing\n' >&2
  exit 1
}
grep -Fq 'bash "$ROOT/tools/gates/run-harmony-hap.sh"' "$GATE" || {
  printf 'platform_product_gate_harmony_hap_delegate_missing\n' >&2
  exit 1
}
if grep -Fq 'jbr/Contents/Home' "$GATE"; then
  printf 'platform_product_gate_harmony_hap_retains_mac_jbr_logic\n' >&2
  exit 1
fi
grep -Fq 'run_gate ipados-adapter zsh "$ROOT/tools/check-ipados-adapter.sh"' "$GATE" || {
  printf 'platform_product_gate_ipados_adapter_command_missing\n' >&2
  exit 1
}
if grep -Fq 'harmony-shadow-host' "$GATE"; then
  printf 'platform_product_gate_removed_harmony_shadow_id_present\n' >&2
  exit 1
fi

set +e
unknown_output="$($GATE --unknown 2>&1)"
unknown_status=$?
set -e
[[ $unknown_status -eq 64 ]] || {
  printf 'platform_product_gate_unknown_status: %s\n' "$unknown_status" >&2
  exit 1
}
[[ "$unknown_output" == *"usage:"* ]] || {
  printf 'platform_product_gate_unknown_usage_missing\n' >&2
  exit 1
}

fake_deveco="$TMP/deveco"
mkdir -p "$fake_deveco/tools/hvigor/bin" "$fake_deveco/tools/node/bin" \
  "$fake_deveco/jbr/Contents/Home/bin" "$fake_deveco/sdk"
if [[ ! -e "$ROOT/harmony/entry/oh_modules/libsuperconnect.so" &&
      ! -L "$ROOT/harmony/entry/oh_modules/libsuperconnect.so" ]]; then
  mkdir -p "$ROOT/harmony/entry/oh_modules"
  ln -s '../src/main/cpp/types/libsuperconnect' \
    "$ROOT/harmony/entry/oh_modules/libsuperconnect.so"
  created_napi_link=1
fi
if [[ ! -e "$ROOT/harmony/oh_modules/.ohpm/lock.json5" ]]; then
  mkdir -p "$ROOT/harmony/oh_modules/.ohpm"
  printf '{"fixture":"installed"}\n' > "$ROOT/harmony/oh_modules/.ohpm/lock.json5"
  created_install_lock=1
fi
cat > "$fake_deveco/tools/hvigor/bin/hvigorw" <<'SH'
#!/usr/bin/env bash
printf 'ArkTS:WARN File: fixture.ets:1:1\n'
exit 0
SH
chmod +x "$fake_deveco/tools/hvigor/bin/hvigorw"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fake_deveco/tools/node/bin/node"
chmod +x "$fake_deveco/tools/node/bin/node"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fake_deveco/jbr/Contents/Home/bin/java"
chmod +x "$fake_deveco/jbr/Contents/Home/bin/java"
set +e
warning_output="$(env -u JAVA_HOME SC_DEVECO_HOME="$fake_deveco" bash "$HAP_GATE" 2>&1)"
warning_status=$?
set -e
[[ $warning_status -eq 1 ]] || {
  printf 'harmony_hap_warning_status_mismatch: %s\n' "$warning_status" >&2
  exit 1
}
[[ "$warning_output" == *'harmony_hap_failed: ArkTS warnings are forbidden'* ]] || {
  printf 'harmony_hap_warning_not_rejected\n' >&2
  exit 1
}

run_hap_layout_fixture() {
  local layout="$1" java_mode="$2" mode="${3:-pass}"
  local fixture_root="$TMP/hap-$layout-$java_mode-$mode"
  local tool_root="$TMP/tool-$layout-$java_mode-$mode"
  local external_java_home="$TMP/java-$layout-$java_mode-$mode"
  local bundled_java_home="$tool_root/jbr/Contents/Home"
  local java_home node hvigor
  mkdir -p "$fixture_root/tools/gates" "$fixture_root/tools" \
    "$fixture_root/harmony/entry/src/main/cpp/types/libsuperconnect" \
    "$fixture_root/harmony/entry/oh_modules" "$fixture_root/harmony/oh_modules/.ohpm" \
    "$tool_root/sdk" "$fixture_root/harmony/entry/build/default/outputs/default"
  cp "$HAP_GATE" "$fixture_root/tools/gates/run-harmony-hap.sh"
  cat > "$fixture_root/tools/check-harmony-product-compositions.sh" <<'SH'
#!/usr/bin/env bash
printf 'fixture_product_checker_pass\n'
SH
  chmod +x "$fixture_root/tools/check-harmony-product-compositions.sh"
  printf 'fixture type package\n' > "$fixture_root/harmony/entry/src/main/cpp/types/libsuperconnect/index.d.ts"
  printf '{}\n' > "$fixture_root/harmony/entry/src/main/cpp/types/libsuperconnect/oh-package.json5"
  ln -s '../src/main/cpp/types/libsuperconnect' \
    "$fixture_root/harmony/entry/oh_modules/libsuperconnect.so"
  printf '{}\n' > "$fixture_root/harmony/oh_modules/.ohpm/lock.json5"

  if [[ "$layout" == studio ]]; then
    mkdir -p "$tool_root/tools/hvigor/bin" "$tool_root/tools/node/bin" \
      "$bundled_java_home/bin"
    hvigor="$tool_root/tools/hvigor/bin/hvigorw"
    node="$tool_root/tools/node/bin/node"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$bundled_java_home/bin/java"
    chmod +x "$bundled_java_home/bin/java"
    if [[ "$java_mode" == bundled ]]; then
      java_home="$bundled_java_home"
    else
      java_home="$external_java_home"
      mkdir -p "$java_home/bin"
      printf '#!/usr/bin/env bash\nexit 0\n' > "$java_home/bin/java"
      chmod +x "$java_home/bin/java"
    fi
  else
    mkdir -p "$tool_root/bin" "$tool_root/tool/node/bin" "$external_java_home/bin"
    hvigor="$tool_root/bin/hvigorw"
    node="$tool_root/tool/node/bin/node"
    java_home="$external_java_home"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$java_home/bin/java"
    chmod +x "$java_home/bin/java"
  fi
  cat > "$hvigor" <<'SH'
#!/usr/bin/env bash
[[ "${JAVA_HOME:-}" == "${FIXTURE_EXPECTED_JAVA_HOME:-}" ]] || {
  printf 'fixture_java_home_mismatch: %s\n' "${JAVA_HOME:-}" >&2
  exit 19
}
[[ "${DEVECO_SDK_HOME:-}" == "${FIXTURE_EXPECTED_SDK_HOME:-}" ]] || {
  printf 'fixture_sdk_home_mismatch: %s\n' "${DEVECO_SDK_HOME:-}" >&2
  exit 19
}
case ":${PATH:-}:" in
  *":${FIXTURE_EXPECTED_NODE_BIN}:"*) ;;
  *) printf 'fixture_node_path_missing: %s\n' "${PATH:-}" >&2; exit 19 ;;
esac
if [[ "${FIXTURE_HVIGOR_MODE:-pass}" == fail ]]; then
  printf 'fixture_hvigor_failed\n' >&2
  exit 17
fi
mkdir -p "$PWD/entry/build/default/outputs/default"
touch "$PWD/entry/build/default/outputs/default/superconnect-standard-unsigned.hap"
exit 0
SH
  chmod +x "$hvigor"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$node"
  chmod +x "$node"

  local output status
  set +e
  if [[ "$java_mode" == bundled ]]; then
    output="$(env -u JAVA_HOME SC_DEVECO_HOME="$tool_root" \
      FIXTURE_EXPECTED_JAVA_HOME="$java_home" FIXTURE_EXPECTED_SDK_HOME="$tool_root/sdk" \
      FIXTURE_EXPECTED_NODE_BIN="${node%/*}" FIXTURE_HVIGOR_MODE="$mode" \
      bash "$fixture_root/tools/gates/run-harmony-hap.sh" 2>&1)"
  else
    output="$(JAVA_HOME="$java_home" SC_DEVECO_HOME="$tool_root" \
      FIXTURE_EXPECTED_JAVA_HOME="$java_home" FIXTURE_EXPECTED_SDK_HOME="$tool_root/sdk" \
      FIXTURE_EXPECTED_NODE_BIN="${node%/*}" FIXTURE_HVIGOR_MODE="$mode" \
      bash "$fixture_root/tools/gates/run-harmony-hap.sh" 2>&1)"
  fi
  status=$?
  set -e
  if [[ "$mode" == pass ]]; then
    [[ "$status" -eq 0 ]] || { printf '%s\n' "$output" >&2; printf 'harmony_hap_%s_layout_failed\n' "$layout" >&2; exit 1; }
    [[ "$output" == *'fixture_product_checker_pass'* && "$output" == *'harmony_hap_host_gate_ok'* ]] || {
      printf '%s\n' "$output" >&2; printf 'harmony_hap_%s_layout_marker_missing\n' "$layout" >&2; exit 1;
    }
  else
    [[ "$status" -eq 17 && "$output" == *'fixture_hvigor_failed'* ]] || {
      printf '%s\n' "$output" >&2; printf 'harmony_hap_failure_not_propagated\n' >&2; exit 1;
    }
  fi
}

run_hap_layout_fixture studio bundled pass
run_hap_layout_fixture studio external pass
run_hap_layout_fixture cli external pass
run_hap_layout_fixture cli external fail

printf 'ok: platform product gate fixture\n'
