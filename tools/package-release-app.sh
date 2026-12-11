#!/bin/zsh
# Build, sign, verify, and pack the one HarmonyOS standard release product.
#
# hap-sign-tool only accepts key passwords as command-line values. They are
# never printed here, but remain observable to privileged local process tools.
set -euo pipefail

usage() {
  print -u2 -- 'usage: package-release-app.sh'
}

(( $# == 0 )) || { usage; exit 64; }

SCRIPT_DIR="${0:A:h}"
REPOSITORY_ROOT="${SCRIPT_DIR:h}"
TOOLCHAIN_LOCK="$REPOSITORY_ROOT/release/TOOLCHAINS.lock.json"
[[ -f "$TOOLCHAIN_LOCK" && ! -L "$TOOLCHAIN_LOCK" ]] || {
  print -u2 -- 'harmony_package_toolchain_lock_missing_or_unsafe'; exit 1
}
source "$SCRIPT_DIR/lib/rust-toolchain.sh"
sc_load_rust_toolchain "$REPOSITORY_ROOT"
HARMONY_DIR="${SCRIPT_DIR:h}/harmony"
PROFILE_READER="$SCRIPT_DIR/harmony_product_profile.py"
PUBLISH_HELPER="$SCRIPT_DIR/harmony_release_publish.py"
DEVECO="${SC_DEVECO_HOME:-/Applications/DevEco-Studio.app/Contents}"
DEVECO="${DEVECO:A}"
SDK="$DEVECO/sdk/default/openharmony/toolchains/lib"
JAVA="$DEVECO/jbr/Contents/Home/bin/java"
HV="$DEVECO/tools/hvigor/bin/hvigorw"
HV_WRAPPER="$DEVECO/tools/hvigor/bin/hvigorw.js"
NODE_HOME="$DEVECO/tools/node"
NODE="$NODE_HOME/bin/node"
JAVA_HOME="$DEVECO/jbr/Contents/Home"
DEVECO_SDK_HOME="$DEVECO/sdk"
SAFE_HOME="${HOME:?}"
SAFE_TMPDIR="${TMPDIR:-/tmp}"

SIGN_DIR="${SC_SIGN_DIR:-${HOME:?}/superconnect-release}"
SIGN_DIR="${SIGN_DIR:A}"
OUTPUT="$SIGN_DIR/superconnect-standard.app"
PW="${SC_KEYSTORE_PW:?set SC_KEYSTORE_PW to your keystore password}"
typeset +x PW
unset SC_KEYSTORE_PW
unset SC_CORE_CARGO_BIN SC_CORE_RUSTC_BIN SC_CORE_RUSTDOC_BIN SC_CORE_RUSTUP_BIN
RUSTUP_BIN=''
RUSTUP_STAGE=''
CORE_CARGO_BIN=''
CORE_RUSTC_BIN=''
CORE_RUSTDOC_BIN=''
ALIAS="${SC_KEY_ALIAS:-superconnect}"
[[ -n "$ALIAS" ]] || { print -u2 -- 'missing signing key alias'; exit 1; }

clear_exported_environment() {
  local name kind
  local -a exported_names=()
  for name in ${(k)parameters}; do
    kind="${(tP)name}"
    if [[ "$kind" == *export* ]]; then
      exported_names+=("$name")
    fi
  done
  for name in "${exported_names[@]}"; do
    unset "$name" || return 70
  done
}

run_clean() {
  local profile="$1"
  shift
  (( $# > 0 )) || { print -u2 -- 'internal clean execution error'; return 70; }
  case "$profile" in
    base|hvigor|java) ;;
    *) print -u2 -- 'internal clean environment profile error'; return 70 ;;
  esac
  local base_path='/usr/bin:/bin:/usr/sbin:/sbin'
  local node_path="$NODE_HOME/bin"
  local child_home="$SAFE_HOME"
  local child_tmpdir="$SAFE_TMPDIR"
  local child_node_home="$NODE_HOME"
  local child_java_home="$JAVA_HOME"
  local child_sdk_home="$DEVECO_SDK_HOME"
  local child_rustup_dir="${RUSTUP_BIN:h}"
  (
    clear_exported_environment || exit $?
    export HOME="$child_home" TMPDIR="$child_tmpdir" LANG=C LC_ALL=C
    case "$profile" in
      base)
        export PATH="$base_path"
        ;;
      hvigor)
        export PATH="$node_path:$child_rustup_dir:$base_path"
        export NODE_HOME="$child_node_home" NODE_OPTS=--
        export JAVA_HOME="$child_java_home" DEVECO_SDK_HOME="$child_sdk_home"
        ;;
      java)
        export PATH="$base_path" JAVA_HOME="$child_java_home"
        export DEVECO_SDK_HOME="$child_sdk_home"
        ;;
    esac
    exec "$@"
  )
}

java_clean() {
  run_clean java "$JAVA" "$@"
}

cleanup_rustup_stage() {
  if [[ -n "${RUSTUP_STAGE:-}" && -d "$RUSTUP_STAGE" && ! -L "$RUSTUP_STAGE" ]]; then
    run_clean base /bin/rm -rf -- "$RUSTUP_STAGE" || true
  fi
  RUSTUP_STAGE=''
}
trap 'cleanup_rustup_stage' EXIT

resolve_core_toolchain() {
  local candidate resolved reported tool probe stage proxy
  local -a tools=()
  for candidate in /opt/homebrew/bin/rustup /usr/local/bin/rustup \
    "$SAFE_HOME/.cargo/bin/rustup"; do
    [[ -x "$candidate" ]] || continue
    resolved="${candidate:A}"
    [[ -f "$resolved" && -x "$resolved" && ! -L "$resolved" ]] || continue
    # Rustup is a multicall executable: invoking the resolved rustup-init target changes its mode.
    # Copy the verified regular target to an owned executable named exactly `rustup`, then use only
    # that immutable proxy for tool resolution and the downstream build.
    stage="$(run_clean base /usr/bin/mktemp -d \
      "$SAFE_TMPDIR/sc-rustup-proxy.XXXXXX")" || continue
    proxy="$stage/rustup"
    if ! run_clean base /bin/cp "$resolved" "$proxy" \
        || ! run_clean base /bin/chmod 755 "$proxy"; then
      run_clean base /bin/rm -rf -- "$stage" || true
      continue
    fi
    probe="$(run_clean base "$proxy" which --toolchain \
      "$SC_RUST_TOOLCHAIN_VERSION" cargo 2>/dev/null)" || {
      run_clean base /bin/rm -rf -- "$stage" || true
      continue
    }
    [[ "$probe" == /* && "$probe" != *$'\n'* ]] || {
      run_clean base /bin/rm -rf -- "$stage" || true
      continue
    }
    RUSTUP_STAGE="$stage"
    RUSTUP_BIN="$proxy"
    break
  done
  [[ -n "$RUSTUP_BIN" ]] || {
    print -u2 -- "missing trusted rustup for Rust $SC_RUST_TOOLCHAIN_VERSION resolution"
    return 1
  }
  for tool in cargo rustc rustdoc; do
    if ! reported="$(run_clean base "$RUSTUP_BIN" which --toolchain \
        "$SC_RUST_TOOLCHAIN_VERSION" "$tool")"; then
      print -u2 -- "rustup could not resolve pinned $tool"
      return 1
    fi
    resolved="${reported:A}"
    [[ "$reported" == "$resolved" && "$resolved" == /* \
      && "$reported" != *$'\n'* && -f "$resolved" && -x "$resolved" \
      && ! -L "$resolved" ]] || {
      print -u2 -- "rustup returned an untrusted pinned $tool path"
      return 1
    }
    tools+=("$resolved")
  done
  CORE_CARGO_BIN="${tools[1]}"
  CORE_RUSTC_BIN="${tools[2]}"
  CORE_RUSTDOC_BIN="${tools[3]}"
  [[ "${CORE_CARGO_BIN:h}" == "${CORE_RUSTC_BIN:h}" \
    && "${CORE_CARGO_BIN:h}" == "${CORE_RUSTDOC_BIN:h}" \
    && "${CORE_CARGO_BIN:t}" == cargo && "${CORE_RUSTC_BIN:t}" == rustc \
    && "${CORE_RUSTDOC_BIN:t}" == rustdoc ]] || {
    print -u2 -- 'pinned core tools do not share one rustup toolchain'
    return 1
  }
}

resolve_core_toolchain || exit $?
for executable in "$HV" "$JAVA" "$NODE" "$CORE_CARGO_BIN" \
  "$CORE_RUSTC_BIN" "$CORE_RUSTDOC_BIN"; do
  [[ -x "$executable" && ! -L "$executable" ]] || {
    print -u2 -- "missing regular executable: $executable"
    exit 1
  }
done
for file in "$SDK/hap-sign-tool.jar" "$SDK/app_packing_tool.jar" \
  "$HV_WRAPPER" \
  "$SIGN_DIR/superconnect.p12" "$SIGN_DIR/superconnect.cer" \
  "$PROFILE_READER" "$PUBLISH_HELPER" "$HARMONY_DIR/build-profile.json5"; do
  [[ -f "$file" && ! -L "$file" ]] || {
    print -u2 -- "missing regular release input: $file"
    exit 1
  }
done

VERIFY_ROOT="$(run_clean base /usr/bin/mktemp -d \
  "$SAFE_TMPDIR/sc-hap-verify.XXXXXX")"
STAGE_DIR=''
STAGED_OUTPUT=''
cleanup_owned_temps() {
  if [[ -n "${STAGE_DIR:-}" && -d "$STAGE_DIR" && ! -L "$STAGE_DIR" ]]; then
    run_clean base /bin/rm -rf -- "$STAGE_DIR" || true
  fi
  if [[ -n "${VERIFY_ROOT:-}" && -d "$VERIFY_ROOT" \
        && ! -L "$VERIFY_ROOT" ]]; then
    run_clean base /bin/rm -rf -- "$VERIFY_ROOT" || true
  fi
  cleanup_rustup_stage
  return 0
}
trap 'cleanup_owned_temps' EXIT
cd "$HARMONY_DIR"

preflight() {
  if [[ -e "$OUTPUT" || -L "$OUTPUT" ]]; then
    print -u2 -- 'standard final output already exists; refusing to overwrite it'
    return 1
  fi
}

prepare_stage() {
  if ! STAGE_DIR="$(run_clean base /usr/bin/mktemp -d \
    "$SIGN_DIR/.superconnect-standard.publish.XXXXXX")"; then
    print -u2 -- 'private standard staging could not be created'
    return 1
  fi
  run_clean base /bin/chmod 700 "$STAGE_DIR" || return $?
  [[ -d "$STAGE_DIR" && ! -L "$STAGE_DIR" ]] || {
    print -u2 -- 'private standard staging is invalid'; return 1
  }
}

clean_verify_material() {
  [[ -n "$VERIFY_ROOT" ]] || return 0
  if ! run_clean base /bin/rm -rf -- "$VERIFY_ROOT"; then
    print -u2 -- 'private signature verification material could not be removed'
    return 1
  fi
  VERIFY_ROOT=''
}

build_standard() {
  local product=default
  local outdir='entry/build/default/outputs/default'
  local artifact='superconnect-standard'
  local profile="$SIGN_DIR/superconnectStandardRelease.p7b"
  local compatible
  [[ -f "$profile" && ! -L "$profile" ]] || {
    print -u2 -- 'missing bundle-bound signing profile for standard'
    return 1
  }

  local unsigned="$outdir/$artifact-unsigned.hap"
  local signed="$outdir/$artifact-signed.hap"
  local pack_info="$outdir/pack.info"
  local verify_dir="$VERIFY_ROOT/standard"
  local verify_output
  run_clean base /bin/mkdir -p "$verify_dir" || return $?
  run_clean base /bin/rm -f -- "$unsigned" "$signed" || return $?

  if ! compatible="$(run_clean base /usr/bin/python3 "$PROFILE_READER" \
    "$HARMONY_DIR/build-profile.json5" "$product")"; then
    return 1
  fi
  [[ "$compatible" == <-> ]] || {
    print -u2 -- 'invalid compatible API for standard'
    return 1
  }

  print -- "building unsigned standard HAP (product=$product, release)"
  run_clean hvigor "$HV" --no-daemon assembleHap \
    -p "product=$product" -p buildMode=release \
    || return $?
  [[ -s "$unsigned" ]] || { print -u2 -- 'unsigned standard HAP missing'; return 1; }
  [[ -s "$pack_info" ]] || { print -u2 -- 'standard pack.info missing'; return 1; }

  print -- 'signing standard HAP'
  if ! java_clean -jar "$SDK/hap-sign-tool.jar" sign-app -mode localSign \
    -keyAlias "$ALIAS" -keyPwd "$PW" -appCertFile "$SIGN_DIR/superconnect.cer" \
    -profileFile "$profile" -inFile "$unsigned" -signAlg SHA256withECDSA \
    -keystoreFile "$SIGN_DIR/superconnect.p12" -keystorePwd "$PW" \
    -outFile "$signed" -profileSigned 1 -signCode 1 \
    -compatibleVersion "$compatible" >/dev/null 2>&1; then
    print -u2 -- 'standard HAP signing failed (details withheld from release log)'
    return 1
  fi
  [[ -s "$signed" ]] || { print -u2 -- 'signed standard HAP missing'; return 1; }

  print -- 'verifying standard HAP signature'
  if ! verify_output="$(java_clean -jar "$SDK/hap-sign-tool.jar" verify-app -inFile "$signed" \
    -outCertChain "$verify_dir/cert-chain.cer" \
    -outProfile "$verify_dir/profile.p7b" 2>&1)"; then
    print -u2 -- 'standard signature verification failed'
    return 1
  fi
  [[ "${(L)verify_output}" == *'verify success'* ]] || {
    print -u2 -- 'standard verifier omitted success evidence'
    return 1
  }
  [[ -s "$verify_dir/cert-chain.cer" && -s "$verify_dir/profile.p7b" ]] || {
    print -u2 -- 'standard verifier omitted certificate/profile outputs'
    return 1
  }

  [[ -d "$STAGE_DIR" && ! -L "$STAGE_DIR" ]] || {
    print -u2 -- 'standard private publish staging is invalid'
    return 1
  }
  STAGED_OUTPUT="$STAGE_DIR/superconnect-standard.app"
  print -- 'assembling standard App Pack'
  if ! java_clean -jar "$SDK/app_packing_tool.jar" --mode app \
    --hap-path "$signed" --pack-info-path "$pack_info" --out-path "$STAGED_OUTPUT" \
    --force true >/dev/null 2>&1; then
    print -u2 -- 'standard App Pack assembly failed'
    return 1
  fi
  [[ -s "$STAGED_OUTPUT" && -f "$STAGED_OUTPUT" && ! -L "$STAGED_OUTPUT" ]] || {
    print -u2 -- 'standard staged App Pack missing or invalid'
    return 1
  }
  print -- 'staged standard output for transactional publication'
}

publish_standard() {
  clean_verify_material || return $?
  if ! run_clean base /usr/bin/python3 "$PUBLISH_HELPER" \
      publish "$STAGED_OUTPUT" "$OUTPUT" \
      >/dev/null; then
    print -u2 -- 'standard final output appeared before publication; refusing to overwrite it'
    return 1
  fi
  if ! run_clean base /bin/rm -rf -- "$STAGE_DIR"; then
    print -u2 -- 'standard output is published, but its owned staging remains'
  else
    STAGE_DIR=''
    STAGED_OUTPUT=''
  fi
  print -- "packaged standard output: $OUTPUT"
}

release_status=0
preflight || release_status=$?
if (( release_status == 0 )); then prepare_stage || release_status=$?; fi
if (( release_status == 0 )); then build_standard || release_status=$?; fi
if (( release_status == 0 )); then publish_standard || release_status=$?; fi
if (( release_status != 0 )); then
  cleanup_owned_temps
  trap - EXIT
  exit "$release_status"
fi
print -- 'Harmony standard packaging completed; bind the signed artifact to release-manifest v2.'
cleanup_owned_temps
trap - EXIT
