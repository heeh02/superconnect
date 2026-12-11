#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
MANIFEST="$ROOT/services/licensing/Cargo.toml"
TARGET="$ROOT/.build/license-service-domain"

"$ROOT/tools/with-rust-toolchain.sh" cargo fmt --manifest-path "$MANIFEST" -- --check
CARGO_TARGET_DIR="$TARGET" "$ROOT/tools/with-rust-toolchain.sh" cargo test --locked \
  --manifest-path "$MANIFEST"
CARGO_TARGET_DIR="$TARGET" "$ROOT/tools/with-rust-toolchain.sh" cargo clippy --locked \
  --manifest-path "$MANIFEST" --all-targets -- -D warnings

vector="$(mktemp "${TMPDIR:-/tmp}/sc-license-exchange-vector.XXXXXX")"
trap 'result=$?; rm -f "$vector"; exit "$result"' EXIT
CARGO_TARGET_DIR="$TARGET" "$ROOT/tools/with-rust-toolchain.sh" cargo run --quiet --locked \
  --manifest-path "$MANIFEST" --example generate_exchange_vector > "$vector"
cmp -s "$vector" "$ROOT/commercial/test-vectors/sc-license-service-exchange-v1.json" || {
  print -u2 -- "commercial_license_service:exchange-vector-drift"
  diff -u "$ROOT/commercial/test-vectors/sc-license-service-exchange-v1.json" "$vector" >&2 || true
  exit 1
}

if rg -n '(?:BEGIN (?:EC |RSA )?PRIVATE KEY|AWS_SECRET|client_secret|store_password|api[_-]?key\s*=)' \
  "$ROOT/services/licensing"; then
  print -u2 -- "commercial_license_service:secret-material-present"
  exit 1
fi
if rg -n 'superconnect-core|core/Cargo.toml|proto/' \
  "$ROOT/services/licensing/Cargo.toml" "$ROOT/services/licensing/src"; then
  print -u2 -- "commercial_license_service:portable-core-coupling"
  exit 1
fi

production="$ROOT/services/licensing/src/deployment.rs"
for token in SC-APPGALLERY-PRODUCTION-v1 AppGalleryProductionSecretProvider \
  com.superconnect.commercial.supporter6.v1 \
  com.superconnect.commercial.all-device66.v1 HUAWEI_ROOT_DER_SHA256 \
  build_app_gallery_production; do
  rg -Fq -- "$token" "$production" || {
    print -u2 -- "commercial_license_service:production-bootstrap-missing:$token"
    exit 1
  }
done
if rg -n 'std::env::var|std::process::Command|PRIVATE KEY|privateKey' "$production"; then
  print -u2 -- "commercial_license_service:production-bootstrap-ambient-secret-source"
  exit 1
fi

account_auth="$ROOT/services/licensing/src/http_server/account_auth.rs"
for token in AccountSessionAuthenticator AccountAuthenticationError principal-preinjected \
  'remove(header::AUTHORIZATION)' 'external account session'; do
  rg -Fq -- "$token" "$account_auth" || {
    print -u2 -- "commercial_license_service:account-auth-middleware-missing:$token"
    exit 1
  }
done

account_deletion="$ROOT/services/licensing/src/http_server/account_deletion.rs"
for token in /v1/account/delete AccountDeletionRequest delete_account NO_CONTENT; do
  rg -Fq -- "$token" "$account_deletion" "$ROOT/services/licensing/src/http_server.rs" \
    "$ROOT/services/licensing/src/api.rs" || {
    print -u2 -- "commercial_license_service:account-deletion-missing:$token"
    exit 1
  }
done
for token in delete_account apply_store_event_for_restore AccountDeleted deleted \
  restore_after_session_issued_at session_issued_at_unix_seconds; do
  rg -Fq -- "$token" "$ROOT/services/licensing/src/domain.rs" \
    "$ROOT/services/licensing/src/persistence/application.rs" || {
    print -u2 -- "commercial_license_service:account-deletion-state-missing:$token"
    exit 1
  }
done
rg -Fq -- store_verify_started_before_delete_cannot_restore_with_the_old_session \
  "$ROOT/services/licensing/tests/http_store_route.rs" || {
  print -u2 -- "commercial_license_service:account-deletion-linearization-test-missing"
  exit 1
}
rg -Fq -- SC-ACCOUNT-DELETION-v1 "$ROOT/commercial/ACCOUNT-DELETION-SPEC.md" || {
  print -u2 -- "commercial_license_service:account-deletion-spec-missing"
  exit 1
}

email_owner="$ROOT/services/licensing/src/email_activation/owner.rs"
email_session="$ROOT/services/licensing/src/email_activation/session.rs"
email_wire="$ROOT/services/licensing/src/email_activation/wire.rs"
email_http="$ROOT/services/licensing/src/http_server/email_activation.rs"
for token in SC-EMAIL-CODE-v1 MAX_PENDING_CODES MAX_CODE_ATTEMPTS Zeroizing \
  remove_pending verify_slice; do
  rg -Fq -- "$token" "$email_owner" || {
    print -u2 -- "commercial_license_service:email-owner-missing:$token"
    exit 1
  }
done
for token in SC-EMAIL-SESSION-v1 EmailSessionAuthenticator verify_slice \
  'remove(header::AUTHORIZATION)' Bearer; do
  rg -Fq -- "$token" "$email_session" "$account_auth" || {
    print -u2 -- "commercial_license_service:email-session-missing:$token"
    exit 1
  }
done
for token in SC-EMAIL-ACTIVATION-v1 'value.code.len() != 6'; do
  rg -Fq -- "$token" "$email_wire" "$ROOT/commercial/EMAIL-ACTIVATION-SPEC.md" || {
    print -u2 -- "commercial_license_service:email-wire-missing:$token"
    exit 1
  }
done
for token in /v1/account/email/code /v1/account/email/session spawn_blocking \
  DefaultBodyLimit EmailActivationHttpService; do
  rg -Fq -- "$token" "$email_http" || {
    print -u2 -- "commercial_license_service:email-http-missing:$token"
    exit 1
  }
done

direct_config="$ROOT/services/licensing/src/direct_service_config.rs"
direct_checkout="$ROOT/services/licensing/src/direct_checkout_page.rs"
direct_secrets="$ROOT/services/licensing/src/direct_service_secrets.rs"
direct_runtime="$ROOT/services/licensing/src/direct_service_runtime.rs"
direct_binary="$ROOT/services/licensing/src/bin/superconnect-license-service.rs"
for token in SC-DIRECT-SERVICE-PRODUCTION-v1 bind_address secret_directory \
  supporter_price_observation_sha256 all_device_price_observation_sha256; do
  rg -Fq -- "$token" "$direct_config" || {
    print -u2 -- "commercial_license_service:direct-config-missing:$token"
    exit 1
  }
done
for token in /checkout /account/delete /v1/account/delete \
  https://cdn.paddle.com/paddle/v2/paddle.js 'superconnect://checkout?transactionId=' \
  'checkout.completed' 'encodeURIComponent' 'deletion.status !== 204'; do
  rg -Fq -- "$token" "$direct_checkout" || {
    print -u2 -- "commercial_license_service:direct-checkout-page-missing:$token"
    exit 1
  }
done
for token in paddle-api-key paddle-notification-secret resend-api-key email-activation-hmac-key.bin \
  license-signing-scalar.bin tls-certificate-chain.pem tls-private-key-pkcs8.pem \
  symlink_metadata '0o077'; do
  rg -Fq -- "$token" "$direct_secrets" || {
    print -u2 -- "commercial_license_service:direct-secret-owner-missing:$token"
    exit 1
  }
done
for token in /v1/provider/paddle/notifications paddle-signature event_id transaction.completed \
  adjustment.created adjustment.updated SqlitePaddleNotificationQueue PaddleNotificationWorker \
  verify_transaction apply_verified_store_event; do
  rg -Fq -- "$token" \
    "$ROOT/services/licensing/src/provider_gateway/paddle_notification.rs" \
    "$ROOT/services/licensing/src/provider_gateway/paddle_notification_http.rs" \
    "$ROOT/services/licensing/src/provider_gateway/paddle_notification_queue.rs" \
    "$ROOT/services/licensing/src/provider_gateway/paddle_notification_worker.rs" || {
    print -u2 -- "commercial_license_service:paddle-notification-missing:$token"
    exit 1
  }
done
for token in build_direct_service_from_files validate_license_https_tls; do
  rg -Fq -- "$token" "$direct_runtime" || {
    print -u2 -- "commercial_license_service:direct-runtime-missing:$token"
    exit 1
  }
done
for token in --check start_license_https_server wait_for_shutdown shutdown_and_join; do
  rg -Fq -- "$token" "$direct_binary" || {
    print -u2 -- "commercial_license_service:direct-binary-missing:$token"
    exit 1
  }
done
if rg -n 'std::env::var|PADDLE_API_KEY|RESEND_API_KEY|license-signing-scalar=' \
  "$direct_config" "$direct_runtime" "$direct_binary"; then
  print -u2 -- "commercial_license_service:direct-runtime-ambient-secret-source"
  exit 1
fi

huawei_account="$ROOT/services/licensing/src/http_server/huawei_account.rs"
for token in HuaweiAccountIdTokenAuthenticator HuaweiAccountJwks RS256 \
  https://accounts.huawei.com MAX_KEYSET_AGE_SECONDS ClockRegression; do
  rg -Fq -- "$token" "$huawei_account" || {
    print -u2 -- "commercial_license_service:huawei-account-auth-missing:$token"
    exit 1
  }
done

huawei_jwks="$ROOT/services/licensing/src/deployment/huawei_account_jwks.rs"
for token in https://oauth-login.cloud.huawei.com/oauth2/v3/certs \
  HuaweiAccountJwksTransport no_proxy connect_timeout 'timeout(Duration::from_secs(20))' \
  min_tls_version \
  HuaweiAccountJwksRefreshSupervisor HuaweiAccountJwksRefreshThreadHandle \
  start_huawei_account_authentication is_finished 'impl Drop'; do
  rg -Fq -- "$token" "$huawei_jwks" || {
    print -u2 -- "commercial_license_service:huawei-jwks-runtime-missing:$token"
    exit 1
  }
done

https_server="$ROOT/services/licensing/src/deployment/https_server.rs"
for token in bind_rustls builder_with_provider TLS13 TLS12 header_read_timeout \
  RequestBodyTimeoutLayer RequestBodyDeadlineLayer keep_alive \
  graceful_shutdown LicenseHttpsTlsSecretProvider load_private_key_pkcs8_der 'impl Drop'; do
  rg -Fq -- "$token" "$https_server" || {
    print -u2 -- "commercial_license_service:https-runtime-missing:$token"
    exit 1
  }
done
if rg -n 'axum_server::bind\(|std::env::var|from_pem_file|from_der\(' "$https_server"; then
  print -u2 -- "commercial_license_service:https-runtime-plaintext-or-ambient-secret"
  exit 1
fi

csms="$ROOT/services/licensing/src/deployment/huawei_cloud_csms.rs"
csms_http="$ROOT/services/licensing/src/deployment/huawei_cloud_csms/http.rs"
csms_parse="$ROOT/services/licensing/src/deployment/huawei_cloud_csms/parse.rs"
for token in HuaweiCloudCsmsSecretProvider HuaweiCloudCsmsSecretReference \
  AppGalleryProductionSecretProvider LicenseHttpsTlsSecretProvider load_notification_queue_key; do
  rg -Fq -- "$token" "$csms" || {
    print -u2 -- "commercial_license_service:csms-provider-missing:$token"
    exit 1
  }
done
for token in secret_binary secret_string SC-CSMS-TLS-BUNDLE-v1 \
  certificateChainDERBase64 privateKeyPKCS8DERBase64; do
  rg -Fq -- "$token" "$csms_parse" || {
    print -u2 -- "commercial_license_service:csms-parser-missing:$token"
    exit 1
  }
done
for token in HuaweiCloudCsmsIamTokenProvider x-auth-token MAX_ATTEMPTS no_proxy \
  min_tls_version '/v1/{}/secrets/{}/versions/{}'; do
  rg -Fq -- "$token" "$csms_http" || {
    print -u2 -- "commercial_license_service:csms-http-missing:$token"
    exit 1
  }
done
rg -Fq -- 'labels[0] != "kms"' "$csms" || {
  print -u2 -- "commercial_license_service:csms-official-kms-endpoint-fence-missing"
  exit 1
}
if rg -n 'std::env::var|std::fs|std::process::Command|/latest|ACCESS_KEY|SECRET_ACCESS_KEY' \
  "$csms" "$csms_http" "$csms_parse"; then
  print -u2 -- "commercial_license_service:csms-ambient-or-unpinned-secret-source"
  exit 1
fi

backup="$ROOT/services/licensing/src/persistence/backup.rs"
restore="$ROOT/services/licensing/src/persistence/restore.rs"
for token in SC-LICENSE-BACKUP-v1 Aes256Gcm LicenseBackupKeyring LicenseBackupSecretProvider \
  state_hash fill_nonce encrypt_inout_detached decrypt_inout_detached; do
  rg -Fq -- "$token" "$backup" || {
    print -u2 -- "commercial_license_service:state-backup-missing:$token"
    exit 1
  }
done
for token in restore_empty TransactionBehavior::Immediate state_sha256; do
  rg -Fq -- "$token" "$restore" || {
    print -u2 -- "commercial_license_service:state-restore-missing:$token"
    exit 1
  }
done
if rg -n 'NamedTempFile|temp_dir|std::fs|VACUUM INTO|serialize' "$backup" "$restore"; then
  print -u2 -- "commercial_license_service:state-backup-plaintext-intermediate"
  exit 1
fi

audit="$ROOT/services/licensing/src/persistence/audit.rs"
audit_keys="$ROOT/services/licensing/src/persistence/audit/keys.rs"
for token in SC-LICENSE-AUDIT-v1 Hmac verify_slice license_audit migration-anchor \
  restore-anchor state-commit export_audit_log; do
  rg -Fq -- "$token" "$audit" "$ROOT/services/licensing/src/persistence.rs" || {
    print -u2 -- "commercial_license_service:audit-chain-missing:$token"
    exit 1
  }
done
for token in LicenseAuditKeyring LicenseAuditSecretProvider load_license_audit_keyring \
  MAX_HISTORICAL_KEYS zeroize; do
  rg -Fq -- "$token" "$audit_keys" || {
    print -u2 -- "commercial_license_service:audit-key-owner-missing:$token"
    exit 1
  }
done

supervisor="$ROOT/services/licensing/src/provider_gateway/app_gallery_notification_supervisor.rs"
for token in AppGalleryNotificationSupervisor ClockRegression wait_for_shutdown \
  AppGalleryNotificationProcessor AppGalleryNotificationSupervisorReport \
  AppGalleryNotificationThreadHandle shutdown_and_join 'impl Drop'; do
  rg -Fq -- "$token" "$supervisor" || {
    print -u2 -- "commercial_license_service:notification-supervisor-missing:$token"
    exit 1
  }
done
rg -Fq -- build_app_gallery_notification_processor "$production" || {
  print -u2 -- "commercial_license_service:production-worker-composition-missing"
  exit 1
}
worker_deployment="$ROOT/services/licensing/src/deployment/app_gallery_worker.rs"
for token in start_app_gallery_notification_worker \
  AppGalleryProductionNotificationWorkerConfig AppGalleryNotificationThreadHandle; do
  rg -Fq -- "$token" "$worker_deployment" || {
    print -u2 -- "commercial_license_service:production-worker-thread-missing:$token"
    exit 1
  }
done

python3 "$ROOT/tools/check-commercial-offerings.py"
print -- "commercial_license_service:PASS:transaction-ledger:one-time-only:store-admission:email-activation:email-session-auth:paddle-live-query:paddle-signed-notification:paddle-durable-trigger:paddle-reconciliation-worker:direct-checkout-page:resend-delivery:direct-service-binary:appgallery-es256-http:appgallery-es256-x5c:appgallery-notification-trigger:rotating-encrypted-notification-queue:notification-refresh-worker:notification-worker-supervisor:deployment-owned-worker-thread:notification-http-ingress:appgallery-production-bootstrap:store-reference-http:server-account-binding:account-auth-middleware:huawei-account-id-token:huawei-account-jwks-refresh:rustls-only-https:huaweicloud-csms:encrypted-state-backup:exact-revision-restore:hmac-audit-chain:plaintext-free-audit-export:price-evidence-binding:revocation:device-proof:system-entropy:sqlite-cas:durable-challenge:http-router:rate-limit:strict-api:cross-verified-issuer"
