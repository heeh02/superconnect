#!/usr/bin/env bash
set -euo pipefail

test "$#" -eq 3 || {
  echo 'usage: prepare-direct-service.sh TEMPLATE OUTPUT_CONFIG SECRET_DIRECTORY' >&2
  exit 64
}
template="$1"; output="$2"; secrets="$3"
test -f "$template" && test ! -L "$template" || exit 1
test ! -e "$output" && test ! -e "$secrets" || {
  echo 'deployment output already exists' >&2; exit 1
}
install -d -m 700 "$secrets"
install -m 600 "$template" "$output"
for name in paddle-api-key paddle-notification-secret resend-api-key email-activation-hmac-key.bin \
  license-signing-scalar.bin tls-certificate-chain.pem tls-private-key-pkcs8.pem; do
  : > "$secrets/$name"
  chmod 600 "$secrets/$name"
done
printf 'prepared config=%s secrets=%s\n' "$output" "$secrets"
printf 'replace every REPLACE_WITH value and provision all seven empty secret files before --check\n'
