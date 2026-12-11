#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SOURCE="$ROOT/tools/package-release-app.sh"
TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/sc-release-script.XXXXXX")"
trap 'rm -rf "$TMP_ROOT"' EXIT
mkdir -p "$TMP_ROOT/private-tmp"
export TMPDIR="$TMP_ROOT/private-tmp"

fail() {
  printf 'package_release_fixture_failed: %s\n' "$1" >&2
  if [[ -n "${LOG_DIR:-}" && -f "$LOG_DIR/java.log" ]]; then
    sed -n '1,12p' "$LOG_DIR/java.log" >&2
  fi
  if [[ -n "${TMPDIR:-}" && -d "$TMPDIR" ]]; then
    find "$TMPDIR" -maxdepth 2 -print >&2
  fi
  exit 1
}

REPO="$TMP_ROOT/repo"
DEVECO="$TMP_ROOT/deveco"
SIGN_DIR="$TMP_ROOT/signing"
LOG_DIR="$TMP_ROOT/logs"
mkdir -p "$REPO/tools/lib" "$REPO/harmony" "$REPO/release" \
  "$DEVECO/tools/hvigor/bin" \
  "$DEVECO/tools/node/bin" \
  "$DEVECO/jbr/Contents/Home/bin" \
  "$DEVECO/sdk/default/openharmony/toolchains/lib" "$SIGN_DIR" "$LOG_DIR"
SIGN_DIR="$(cd "$SIGN_DIR" && pwd -P)"
cp "$SOURCE" "$REPO/tools/package-release-app.sh"
cp "$ROOT/rust-toolchain.toml" "$REPO/rust-toolchain.toml"
cp "$ROOT/release/TOOLCHAINS.lock.json" "$REPO/release/TOOLCHAINS.lock.json"
cp "$ROOT/tools/lib/rust-toolchain.sh" "$REPO/tools/lib/rust-toolchain.sh"
cp "$ROOT/tools/harmony_product_profile.py" \
  "$REPO/tools/harmony_product_profile.real.py"
cp "$ROOT/tools/harmony_release_publish.py" \
  "$REPO/tools/harmony_release_publish.real.py"
cat > "$REPO/tools/harmony_product_profile.py" <<'PY'
#!/usr/bin/env python3
import os
import runpy
from pathlib import Path

forbidden = {
    "SC_KEYSTORE_PW", "NODE_HOME", "NODE_OPTIONS", "NODE_PATH", "NODE_OPTS",
    "JAVA_TOOL_OPTIONS", "JDK_JAVA_OPTIONS", "_JAVA_OPTIONS", "CLASSPATH",
    "LIBPATH", "SHLIB_PATH", "PYTHONHOME", "PYTHONPATH",
    "SC_CORE_CARGO_BIN", "SC_CORE_RUSTC_BIN", "SC_CORE_RUSTDOC_BIN",
}
if forbidden.intersection(os.environ) or any(
    name.startswith(("DYLD_", "LD_")) for name in os.environ
):
    raise SystemExit(88)
path = Path(__file__).resolve()
with path.parents[2].joinpath("logs", "helper.log").open("a", encoding="utf-8") as log:
    log.write("helper-env-clean %s\n" % path.name)
runpy.run_path(str(path.with_name(path.stem + ".real.py")), run_name="__main__")
PY
cp "$REPO/tools/harmony_product_profile.py" \
  "$REPO/tools/harmony_release_publish.py"
chmod +x "$REPO/tools/package-release-app.sh"

cat > "$REPO/harmony/build-profile.json5" <<'EOF'
{
  "app": {
    "products": [
      {
        "name": "default",
        "bundleName": "com.superconnect.pad",
        "compatibleSdkVersion": "6.1.0(23)"
      }
    ]
  },
  "fixtureNoise": { "compatibleSdkVersion": "9.9.9(99)" }
}
EOF

cat > "$DEVECO/tools/hvigor/bin/hvigorw" <<'EOF'
#!/bin/sh
set -eu
fixture_root=$(cd "$(dirname "$0")/../../../.." && pwd -P)
fixture_log_dir="$fixture_root/logs"
if leaked=$(/usr/bin/env | /usr/bin/grep -Ev \
  '^(HOME|TMPDIR|LANG|LC_ALL|PATH|PWD|SHLVL|_|XPC_SERVICE_NAME|NODE_HOME|NODE_OPTS|JAVA_HOME|DEVECO_SDK_HOME)=' \
  || true); [ -n "$leaked" ]; then
  printf 'fixture_hvigor_env_leak: %s\n' "$leaked" >&2
  exit 88
fi
[ "$NODE_HOME" = "$fixture_root/deveco/tools/node" ] || exit 88
[ "$NODE_OPTS" = '--' ] || exit 88
case "$PATH" in "$NODE_HOME/bin:"*":/usr/bin:/bin:/usr/sbin:/sbin") ;; *) exit 88 ;; esac
"$NODE_HOME/bin/node" --fixture-resolution-check
for variable in SC_CORE_CARGO_BIN SC_CORE_RUSTC_BIN SC_CORE_RUSTDOC_BIN; do
  eval "present=\${$variable+x}"
  [ -z "$present" ] || exit 88
done
"$fixture_root/repo/tools/fake-core-build"
printf 'hvigor-env-clean trusted-node-home\n' >> "$fixture_log_dir/hvigor.log"
product=''
previous=''
for argument in "$@"; do
  if [ "$previous" = '-p' ]; then
    case "$argument" in product=*) product=${argument#product=} ;; esac
  fi
  previous=$argument
done
printf '%s\n' "$*" >> "$fixture_log_dir/hvigor.log"
[ "$product" = default ] || exit 71
out='entry/build/default/outputs/default'
artifact='superconnect-standard'
mkdir -p "$out"
printf 'unsigned-%s\n' "$product" > "$out/$artifact-unsigned.hap"
printf 'pack-%s\n' "$product" > "$out/pack.info"
EOF

cat > "$DEVECO/tools/node/bin/node" <<'EOF'
#!/bin/sh
set -eu
fixture_root=$(cd "$(dirname "$0")/../../../.." && pwd -P)
[ "${1-}" = '--fixture-resolution-check' ] || exit 89
for variable in SC_KEYSTORE_PW NODE_OPTIONS NODE_PATH; do
  eval "present=\${$variable+x}"
  [ -z "$present" ] || exit 88
done
printf 'node-resolution-trusted\n' >> "$fixture_root/logs/node.log"
EOF

cat > "$REPO/tools/fake-core-build" <<'EOF'
#!/bin/sh
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd -P)
rustup=$(command -v rustup)
cargo=$($rustup which --toolchain 1.97.1 cargo)
rustc=$($rustup which --toolchain 1.97.1 rustc)
rustdoc=$($rustup which --toolchain 1.97.1 rustdoc)
[ "${cargo%/*}" = "${rustc%/*}" ] && [ "${cargo%/*}" = "${rustdoc%/*}" ] || exit 88
[ "${cargo##*/}" = cargo ] && [ "${rustc##*/}" = rustc ] \
  && [ "${rustdoc##*/}" = rustdoc ] || exit 88
printf 'core-toolchain-trusted\n' >> "$root/logs/core.log"
EOF

cat > "$DEVECO/jbr/Contents/Home/bin/java" <<'EOF'
#!/bin/sh
set -eu
fixture_root=$(cd "$(dirname "$0")/../../../../.." && pwd -P)
fixture_log_dir="$fixture_root/logs"
mode_setting=$(cat "$fixture_root/java-mode")
race_final=$(cat "$fixture_root/race-final")
if leaked=$(env | grep -Ev \
  '^(HOME|TMPDIR|LANG|LC_ALL|PATH|PWD|SHLVL|_|XPC_SERVICE_NAME|JAVA_HOME|DEVECO_SDK_HOME)=' \
  || true); [ -n "$leaked" ]; then
  printf 'fixture_java_env_leak: %s\n' "$leaked" >&2
  exit 88
fi
for variable in JAVA_TOOL_OPTIONS JDK_JAVA_OPTIONS _JAVA_OPTIONS CLASSPATH \
  LIBPATH SHLIB_PATH; do
  eval "present=\${$variable+x}"
  [ -z "$present" ] || exit 88
done
if env | grep -E '^(DYLD_|LD_)' >/dev/null; then exit 88; fi
printf 'java-env-clean\n' >> "$fixture_log_dir/java.log"
jar=''
mode=''
in_file=''
out_file=''
profile=''
compatible=''
cert_out=''
profile_out=''
secret=''
redacted=''
previous=''
for argument in "$@"; do
  if [ "$previous" = '-jar' ]; then jar=$argument; fi
  if [ -z "$mode" ] && { [ "$argument" = 'sign-app' ] || [ "$argument" = 'verify-app' ]; }; then
    mode=$argument
  fi
  case "$previous" in
    -inFile|--hap-path) in_file=$argument ;;
    -outFile|--out-path) out_file=$argument ;;
    -profileFile) profile=$argument ;;
    -compatibleVersion) compatible=$argument ;;
    -outCertChain) cert_out=$argument ;;
    -outProfile) profile_out=$argument ;;
    -keyPwd) secret=$argument ;;
  esac
  if [ "$previous" = '-keyPwd' ] || [ "$previous" = '-keystorePwd' ]; then
    redacted="$redacted <redacted>"
  else
    redacted="$redacted $argument"
  fi
  previous=$argument
done
case "${jar##*/}:$mode" in
  hap-sign-tool.jar:sign-app)
    [ "$secret" = 'fixture-secret-must-not-appear' ] || exit 89
    printf 'sign-password-argv-only\n' >> "$fixture_log_dir/java.log"
    printf 'sign profile=%s compatible=%s in=%s out=%s%s\n' \
      "$profile" "$compatible" "$in_file" "$out_file" "$redacted" \
      >> "$fixture_log_dir/java.log"
    printf 'untrusted tool echo: %s\n' "$secret"
    printf 'untrusted tool stderr echo: %s\n' "$secret" >&2
    /bin/cp "$in_file" "$out_file"
    ;;
  hap-sign-tool.jar:verify-app)
    printf 'verify in=%s\n' "$in_file" >> "$fixture_log_dir/java.log"
    if [ "$mode_setting" = 'verify_fail' ]; then
      exit 73
    fi
    printf 'fixture subject\n-----BEGIN CERTIFICATE-----\nMAMCAQE=\n-----END CERTIFICATE-----\n' > "$cert_out"
    printf 'fixture profile\n' > "$profile_out"
    printf 'untrusted certificate/profile content\nVerify Success\n'
    ;;
  app_packing_tool.jar:)
    printf 'pack out=%s\n' "$out_file" >> "$fixture_log_dir/java.log"
    if [ "$mode_setting" = 'pack_partial_fail' ]; then
      printf 'partial app\n' > "$out_file"
      exit 74
    fi
    printf 'fixture app\n' > "$out_file"
    if [ "$mode_setting" = 'pack_race_success' ] && [ -n "$race_final" ]; then
      printf 'race sentinel\n' > "$race_final"
    fi
    ;;
  *) exit 72 ;;
esac
EOF

chmod +x "$DEVECO/tools/hvigor/bin/hvigorw" "$DEVECO/tools/node/bin/node" \
  "$DEVECO/jbr/Contents/Home/bin/java" "$REPO/tools/fake-core-build"
touch "$DEVECO/tools/hvigor/bin/hvigorw.js"
touch "$DEVECO/sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar"
touch "$DEVECO/sdk/default/openharmony/toolchains/lib/app_packing_tool.jar"
touch "$SIGN_DIR/superconnect.p12" "$SIGN_DIR/superconnect.cer"
touch "$SIGN_DIR/superconnectStandardRelease.p7b"
: > "$TMP_ROOT/java-mode"
: > "$TMP_ROOT/race-final"

# Loader injection variables cannot be safely passed to an interpreted script: the dynamic loader
# acts before package-release-app.sh can clear its environment, and GitHub runner images do not
# consistently apply macOS SIP stripping. Child-tool sanitization is exercised by Java/Node and
# toolchain poison variables after the interpreter is already trusted.
invoke_package() {
  SC_DEVECO_HOME="$DEVECO" SC_SIGN_DIR="$SIGN_DIR" \
    SC_KEYSTORE_PW='fixture-secret-must-not-appear' SC_FIXTURE_LOG_DIR="$LOG_DIR" \
    JAVA_TOOL_OPTIONS='-javaagent:/tmp/sc-fixture-agent.jar' \
    JDK_JAVA_OPTIONS='-Dsc.fixture.jdk=poison' \
    _JAVA_OPTIONS='-Dsc.fixture.legacy=poison' \
    CLASSPATH='/tmp/sc-fixture-classpath' \
    NODE_HOME='/tmp/sc-fixture-malicious-node' \
    NODE_OPTIONS='--require=/tmp/sc-fixture-node-hook.js' \
    NODE_PATH='/tmp/sc-fixture-node-path' NODE_OPTS='--inspect=0.0.0.0:9229' \
    SC_CORE_CARGO_BIN='/tmp/sc-fixture-malicious-cargo' \
    SC_CORE_RUSTC_BIN='/tmp/sc-fixture-malicious-rustc' \
    SC_CORE_RUSTDOC_BIN='/tmp/sc-fixture-malicious-rustdoc' \
    "$REPO/tools/package-release-app.sh" "$@"
}

run_package() {
  : > "$LOG_DIR/hvigor.log"
  : > "$LOG_DIR/java.log"
  : > "$LOG_DIR/helper.log"
  : > "$LOG_DIR/node.log"
  : > "$LOG_DIR/core.log"
  : > "$TMP_ROOT/java-mode"
  : > "$TMP_ROOT/race-final"
  set +e
  invoke_package "$@" > "$LOG_DIR/output.log" 2>&1
  exit_code=$?
  set -e
  if [[ $exit_code -ne 0 ]]; then
    sed -n '1,80p' "$LOG_DIR/output.log" >&2
    fail "successful package fixture exited $exit_code"
  fi
}

# The no-argument command builds, signs, verifies, and atomically publishes exactly one product.
run_package
[[ $(grep -c '^--no-daemon ' "$LOG_DIR/hvigor.log") -eq 1 ]] \
  || fail 'standard packaging did not build exactly once'
grep -Fq -- '-p product=default -p buildMode=release' "$LOG_DIR/hvigor.log" \
  || fail 'standard packaging did not select the sole internal default product'
grep -Fq -- 'product=vip' "$LOG_DIR/hvigor.log" && fail 'retired VIP product was built'
[[ $(grep -c '^java-env-clean$' "$LOG_DIR/java.log") -eq 3 ]] \
  || fail 'official Java calls inherited a JVM or native-loader injection variable'
[[ $(grep -c '^sign-password-argv-only$' "$LOG_DIR/java.log") -eq 1 ]] \
  || fail 'signing password was not limited to one hap-sign-tool argv'
[[ $(grep -c '^hvigor-env-clean trusted-node-home$' "$LOG_DIR/hvigor.log") -eq 1 ]] \
  || fail 'Hvigor inherited password or caller-controlled Node resolution variables'
[[ $(grep -c '^node-resolution-trusted$' "$LOG_DIR/node.log") -eq 1 ]] \
  || fail 'Hvigor did not resolve the fixed DevEco Node executable'
[[ $(grep -c '^core-toolchain-trusted$' "$LOG_DIR/core.log") -eq 1 ]] \
  || fail 'downstream core build did not receive one trusted rustup toolchain'
[[ $(grep -c '^helper-env-clean ' "$LOG_DIR/helper.log") -eq 2 ]] \
  || fail 'Python release helpers did not receive the exact clean environment'
if grep -Fq 'fixture-secret-must-not-appear' \
    "$LOG_DIR/hvigor.log" "$LOG_DIR/helper.log" "$LOG_DIR/java.log"; then
  fail 'keystore password reached a non-hap-sign-tool child log'
fi
OUTPUT="$SIGN_DIR/superconnect-standard.app"
[[ -s "$OUTPUT" && -f "$OUTPUT" && ! -L "$OUTPUT" ]] \
  || fail 'standard App Pack was not published as one regular file'
grep -Fq 'fixture-secret-must-not-appear' "$LOG_DIR/output.log" \
  && fail 'signing tool password echo reached packaging output'
grep -Fq 'untrusted certificate/profile content' "$LOG_DIR/output.log" \
  && fail 'verifier material echo reached packaging output'
verify_line=$(grep -n 'verify in=entry/build/default/outputs/default/' "$LOG_DIR/java.log" | cut -d: -f1)
pack_line=$(grep -n 'pack out=.*superconnect-standard.app' "$LOG_DIR/java.log" | cut -d: -f1)
[[ $verify_line -lt $pack_line ]] \
  || fail 'App Pack was assembled before its signed HAP was verified'
pack_path=$(sed -n 's/^pack out=\(.*superconnect-standard\.app\)$/\1/p' "$LOG_DIR/java.log")
[[ "$pack_path" == "$SIGN_DIR"/.superconnect-standard.publish.*/superconnect-standard.app ]] \
  || fail 'packer did not receive the private standard stage path'
grep -Fq 'profile='"$SIGN_DIR"'/superconnectStandardRelease.p7b compatible=23 in=entry/build/default/outputs/default/superconnect-standard-unsigned.hap out=entry/build/default/outputs/default/superconnect-standard-signed.hap' "$LOG_DIR/java.log" \
  || fail 'standard signing inputs are not exact and product-scoped'
[[ -z "$(/usr/bin/find "$SIGN_DIR" -name '.superconnect-standard.publish.*' -print)" ]] \
  || fail 'successful publication leaked its owned private stage'
/bin/rm -f "$OUTPUT"

# Every argument, including retired edition options, is fatal before build.
for arguments in '--edition free' '--edition vip' '--edition=vip' 'unexpected'; do
  : > "$LOG_DIR/hvigor.log"
  set +e
  # shellcheck disable=SC2086 -- intentional splitting for fixed negative cases.
  invoke_package $arguments > "$LOG_DIR/rejected.log" 2>&1
  exit_code=$?
  set -e
  [[ $exit_code -eq 64 ]] || fail "invalid CLI was not rejected with 64: $arguments"
  [[ ! -s "$LOG_DIR/hvigor.log" ]] || fail "invalid CLI started a build: $arguments"
done

# Exact product parsing rejects duplicate products/keys, near names, and the retired VIP name.
cat > "$TMP_ROOT/duplicate-product.json5" <<'EOF'
{"app":{"products":[
  {"name":"default","compatibleSdkVersion":"6.1.0(23)"},
  {"name":"default","compatibleSdkVersion":"6.2.0(24)"}
]}}
EOF
cat > "$TMP_ROOT/duplicate-field.json5" <<'EOF'
{"app":{"products":[{
  "name":"default",
  "compatibleSdkVersion":"6.1.0(23)",
  "compatibleSdkVersion":"6.2.0(24)"
}]}}
EOF
cat > "$TMP_ROOT/near-product.json5" <<'EOF'
{"app":{"products":[
  {"name":"defaultish","compatibleSdkVersion":"6.1.0(23)"}
]}}
EOF
for profile in duplicate-product duplicate-field near-product; do
  set +e
  /usr/bin/python3 "$REPO/tools/harmony_product_profile.py" \
    "$TMP_ROOT/$profile.json5" default > "$LOG_DIR/profile.log" 2>&1
  exit_code=$?
  set -e
  [[ $exit_code -eq 1 ]] || fail "invalid exact product profile passed: $profile"
done
set +e
/usr/bin/python3 "$REPO/tools/harmony_product_profile.py" \
  "$REPO/harmony/build-profile.json5" vip > "$LOG_DIR/profile.log" 2>&1
exit_code=$?
set -e
[[ $exit_code -eq 1 ]] || fail 'retired VIP profile name was accepted'

# Verification and partial packing failures never publish a final artifact.
: > "$TMP_ROOT/race-final"
printf 'verify_fail\n' > "$TMP_ROOT/java-mode"
set +e
invoke_package > "$LOG_DIR/verify-failure.log" 2>&1
exit_code=$?
set -e
[[ $exit_code -eq 1 ]] || fail "verifier failure status changed: $exit_code"
[[ ! -e "$OUTPUT" ]] || fail 'verifier failure published a final'
[[ -z "$(/usr/bin/find "$SIGN_DIR" -name '.superconnect-standard.publish.*' -print)" ]] \
  || fail 'verifier failure leaked an owned publish temp'

# A packer that writes partial bytes and fails cannot expose those bytes.
printf 'pack_partial_fail\n' > "$TMP_ROOT/java-mode"
set +e
invoke_package > "$LOG_DIR/pack-failure.log" 2>&1
exit_code=$?
set -e
[[ $exit_code -eq 1 ]] || fail "partial pack failure status changed: $exit_code"
[[ ! -e "$OUTPUT" ]] || fail 'partial pack failure exposed a final artifact'
[[ -z "$(/usr/bin/find "$SIGN_DIR" -name '.superconnect-standard.publish.*' -print)" ]] \
  || fail 'partial pack failure leaked an owned private stage'

# A final appearing after preflight belongs to somebody else and is never removed.
printf 'pack_race_success\n' > "$TMP_ROOT/java-mode"
printf '%s\n' "$OUTPUT" > "$TMP_ROOT/race-final"
set +e
invoke_package > "$LOG_DIR/race-failure.log" 2>&1
exit_code=$?
set -e
[[ $exit_code -eq 1 ]] || fail "raced final failure status changed: $exit_code"
[[ "$(cat "$OUTPUT")" == 'race sentinel' ]] \
  || fail 'raced final was overwritten or removed'
/bin/rm -f "$OUTPUT"

# An existing final is rejected before build and remains byte-for-byte intact.
printf 'existing sentinel\n' > "$OUTPUT"
: > "$LOG_DIR/hvigor.log"
: > "$TMP_ROOT/java-mode"
: > "$TMP_ROOT/race-final"
set +e
invoke_package > "$LOG_DIR/existing-final.log" 2>&1
exit_code=$?
set -e
[[ $exit_code -eq 1 && ! -s "$LOG_DIR/hvigor.log" ]] \
  || fail 'existing final was not rejected before build'
[[ "$(cat "$OUTPUT")" == 'existing sentinel' ]] \
  || fail 'existing final was modified or removed'
/bin/rm -f "$OUTPUT"

# A failed hvigor invocation remains fatal and cannot reuse a stale artifact.
cat > "$DEVECO/tools/hvigor/bin/hvigorw" <<'EOF'
#!/bin/sh
exit 42
EOF
chmod +x "$DEVECO/tools/hvigor/bin/hvigorw"
set +e
invoke_package > "$LOG_DIR/failure.log" 2>&1
exit_code=$?
set -e
[[ $exit_code -eq 42 ]] || fail "hvigor failure was not propagated: status=$exit_code"
[[ -z "$(/usr/bin/find "$TMPDIR" -name 'sc-hap-verify.*' -print)" ]] \
  || fail 'release script leaked private signature verification material'

printf 'ok: Harmony standard release packaging is exact and fail closed\n'
