use p256::pkcs8::EncodePrivateKey;
use p256::SecretKey;
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;
use superconnect_license_service_domain::{
    build_app_gallery_notification_processor, build_app_gallery_production,
    start_app_gallery_notification_worker, AccountSubject, AppGalleryNotificationAccountResolver,
    AppGalleryNotificationAccountResolverError, AppGalleryNotificationEventSink,
    AppGalleryNotificationEventSinkError, AppGalleryNotificationSupervisorConfig,
    AppGalleryProductionConfiguration, AppGalleryProductionError,
    AppGalleryProductionNotificationWorkerConfig, AppGalleryProductionSecretError,
    AppGalleryProductionSecretProvider, ApplyOutcome, AuthenticatedAccount, SystemUnixClock,
    VerifiedStoreEvent,
};
use zeroize::Zeroizing;

static TEMPORARY_SEQUENCE: AtomicU64 = AtomicU64::new(1);

struct TemporaryDirectory(PathBuf);

impl TemporaryDirectory {
    fn new() -> Self {
        let path = std::env::temp_dir().join(format!(
            "sc-appgallery-production-{}-{}",
            std::process::id(),
            TEMPORARY_SEQUENCE.fetch_add(1, Ordering::Relaxed)
        ));
        std::fs::create_dir(&path).unwrap();
        Self(path)
    }

    fn path(&self) -> &Path {
        &self.0
    }
}

impl Drop for TemporaryDirectory {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

struct SecretFixture {
    app_gallery_pkcs8: Vec<u8>,
    queue_keys: BTreeMap<String, Vec<u8>>,
    requested: Mutex<Vec<String>>,
}

impl AppGalleryProductionSecretProvider for SecretFixture {
    fn load_app_gallery_pkcs8(
        &self,
        key_id: &str,
    ) -> Result<Zeroizing<Vec<u8>>, AppGalleryProductionSecretError> {
        self.requested
            .lock()
            .unwrap()
            .push(format!("appgallery:{key_id}"));
        Ok(Zeroizing::new(self.app_gallery_pkcs8.clone()))
    }

    fn load_notification_queue_key(
        &self,
        key_id: &str,
    ) -> Result<Zeroizing<Vec<u8>>, AppGalleryProductionSecretError> {
        self.requested
            .lock()
            .unwrap()
            .push(format!("queue:{key_id}"));
        self.queue_keys
            .get(key_id)
            .cloned()
            .map(Zeroizing::new)
            .ok_or(AppGalleryProductionSecretError::Unavailable)
    }
}

fn private_key_pkcs8() -> Vec<u8> {
    SecretKey::from_slice(&[7_u8; 32])
        .unwrap()
        .to_pkcs8_der()
        .unwrap()
        .as_bytes()
        .to_vec()
}

fn secrets() -> SecretFixture {
    SecretFixture {
        app_gallery_pkcs8: private_key_pkcs8(),
        queue_keys: BTreeMap::from([
            ("queue-2026-08".to_owned(), vec![1_u8; 32]),
            ("queue-2026-07".to_owned(), vec![2_u8; 32]),
        ]),
        requested: Mutex::new(Vec::new()),
    }
}

fn configuration_value(queue_path: &Path) -> serde_json::Value {
    serde_json::json!({
        "contract": "SC-APPGALLERY-PRODUCTION-v1",
        "application": "harmonyos",
        "environment": "production",
        "countryCode": "CN",
        "currency": "CNY",
        "packageName": "com.superconnect.pad",
        "issuerId": "fixture-issuer",
        "applicationId": "123456789",
        "keyId": "fixture-key",
        "supporterProductId": "com.superconnect.commercial.supporter6.v1",
        "supporterPriceMinor": 600,
        "supporterPriceObservationSha256": "11".repeat(32),
        "allDeviceProductId": "com.superconnect.commercial.all-device66.v1",
        "allDevicePriceMinor": 6600,
        "allDevicePriceObservationSha256": "22".repeat(32),
        "callbackUrl": "https://license.example.com/v1/provider/appgallery/notifications",
        "queueDatabasePath": queue_path.to_str().unwrap(),
        "activeQueueKeyId": "queue-2026-08",
        "historicalQueueKeyIds": ["queue-2026-07"],
        "maximumQueueAttempts": 12,
        "maximumBlockingOperations": 8
    })
}

fn configuration(queue_path: &Path) -> AppGalleryProductionConfiguration {
    AppGalleryProductionConfiguration::from_json(
        &serde_json::to_vec(&configuration_value(queue_path)).unwrap(),
    )
    .unwrap()
}

#[test]
fn builds_production_components_from_kms_owned_material() {
    let temporary = TemporaryDirectory::new();
    let queue_path = temporary.path().join("notifications.sqlite3");
    let configuration = configuration(&queue_path);
    let expected_digest = *configuration.configuration_sha256();
    let secrets = secrets();

    let components =
        build_app_gallery_production(configuration, &secrets, SystemUnixClock).unwrap();

    assert_eq!(
        "https://license.example.com/v1/provider/appgallery/notifications",
        components.callback_url()
    );
    assert_eq!(&expected_digest, components.configuration_sha256());
    assert!(queue_path.is_file());
    assert_eq!(
        vec![
            "appgallery:fixture-key",
            "queue:queue-2026-08",
            "queue:queue-2026-07",
        ],
        *secrets.requested.lock().unwrap()
    );
    let _ = components.order_gateway();
    let _ = components.notification_http();
    let _ = components.catalog();
}

#[test]
fn configuration_rejects_noncanonical_commercial_or_network_inputs() {
    let temporary = TemporaryDirectory::new();
    let path = temporary.path().join("queue.sqlite3");
    let cases = [
        ("environment", serde_json::json!("sandbox")),
        ("countryCode", serde_json::json!("US")),
        ("currency", serde_json::json!("USD")),
        ("supporterPriceMinor", serde_json::json!(601)),
        (
            "allDeviceProductId",
            serde_json::json!("com.superconnect.commercial.monthly"),
        ),
        (
            "supporterPriceObservationSha256",
            serde_json::json!("00".repeat(32)),
        ),
        (
            "allDevicePriceObservationSha256",
            serde_json::json!("AA".repeat(32)),
        ),
        (
            "callbackUrl",
            serde_json::json!("http://license.example.com/v1/provider/appgallery/notifications"),
        ),
        (
            "callbackUrl",
            serde_json::json!("https://License.example.com/v1/provider/appgallery/notifications"),
        ),
        (
            "callbackUrl",
            serde_json::json!("https://license.123/v1/provider/appgallery/notifications"),
        ),
        (
            "packageName",
            serde_json::json!("com.example.not-superconnect"),
        ),
        ("queueDatabasePath", serde_json::json!("relative.sqlite3")),
    ];
    for (field, value) in cases {
        let mut candidate = configuration_value(&path);
        candidate[field] = value;
        assert_eq!(
            AppGalleryProductionError::Configuration,
            AppGalleryProductionConfiguration::from_json(&serde_json::to_vec(&candidate).unwrap())
                .unwrap_err(),
            "accepted invalid field {field}"
        );
    }
}

#[test]
fn configuration_rejects_unknown_fields_and_duplicate_queue_key_ids() {
    let temporary = TemporaryDirectory::new();
    let path = temporary.path().join("queue.sqlite3");
    let mut unknown = configuration_value(&path);
    unknown["privateKey"] = serde_json::json!("must-never-enter-config");
    assert!(
        AppGalleryProductionConfiguration::from_json(&serde_json::to_vec(&unknown).unwrap())
            .is_err()
    );

    let mut duplicate = configuration_value(&path);
    duplicate["historicalQueueKeyIds"] = serde_json::json!(["queue-2026-08"]);
    assert!(
        AppGalleryProductionConfiguration::from_json(&serde_json::to_vec(&duplicate).unwrap())
            .is_err()
    );
}

#[test]
fn secret_provider_failure_or_wrong_key_length_fails_closed() {
    let temporary = TemporaryDirectory::new();
    let path = temporary.path().join("queue.sqlite3");
    let mut secrets = secrets();
    secrets
        .queue_keys
        .insert("queue-2026-08".to_owned(), vec![9_u8; 31]);

    let result = build_app_gallery_production(configuration(&path), &secrets, SystemUnixClock);

    assert_eq!(
        Err(AppGalleryProductionError::SecretMaterial),
        result.map(|_| ())
    );
    assert!(!path.exists());
}

#[test]
fn malformed_app_gallery_private_key_fails_before_queue_creation() {
    let temporary = TemporaryDirectory::new();
    let path = temporary.path().join("queue.sqlite3");
    let mut secrets = secrets();
    secrets.app_gallery_pkcs8 = vec![3_u8; 64];

    let result = build_app_gallery_production(configuration(&path), &secrets, SystemUnixClock);

    assert_eq!(
        Err(AppGalleryProductionError::SecretMaterial),
        result.map(|_| ())
    );
    assert!(!path.exists());
    assert_eq!(
        vec!["appgallery:fixture-key"],
        *secrets.requested.lock().unwrap()
    );
}

struct Resolver;

impl AppGalleryNotificationAccountResolver for Resolver {
    fn resolve_signed_binding(
        &self,
        _signed_account_binding: &str,
    ) -> Result<AuthenticatedAccount, AppGalleryNotificationAccountResolverError> {
        Ok(AuthenticatedAccount::from_verified_subject(
            AccountSubject::parse("fixture-account").unwrap(),
            1,
        ))
    }
}

struct Sink;

impl AppGalleryNotificationEventSink for Sink {
    fn apply_notification_event(
        &mut self,
        _event: VerifiedStoreEvent,
    ) -> Result<ApplyOutcome, AppGalleryNotificationEventSinkError> {
        Ok(ApplyOutcome {
            changed: false,
            effective_grant: None,
            grant_version: 0,
        })
    }
}

#[test]
fn production_configuration_builds_supervised_worker_processor_without_ambient_secrets() {
    let temporary = TemporaryDirectory::new();
    let queue_path = temporary.path().join("worker.sqlite3");
    let secrets = secrets();
    let processor = build_app_gallery_notification_processor(
        &configuration(&queue_path),
        &secrets,
        SystemUnixClock,
        Resolver,
        Sink,
        30,
        5,
    )
    .unwrap();
    assert!(queue_path.is_file());
    assert_eq!(
        vec![
            "appgallery:fixture-key",
            "queue:queue-2026-08",
            "queue:queue-2026-07",
        ],
        *secrets.requested.lock().unwrap()
    );
    drop(processor);
}

#[test]
fn production_configuration_starts_and_joins_deployment_owned_worker_thread() {
    let temporary = TemporaryDirectory::new();
    let queue_path = temporary.path().join("worker-thread.sqlite3");
    let secrets = secrets();
    let handle = start_app_gallery_notification_worker(
        &configuration(&queue_path),
        &secrets,
        SystemUnixClock,
        Resolver,
        Sink,
        AppGalleryProductionNotificationWorkerConfig::new(
            30,
            5,
            AppGalleryNotificationSupervisorConfig::new(300).unwrap(),
        )
        .unwrap(),
    )
    .unwrap();
    let report = handle.shutdown_and_join().unwrap();
    assert_eq!(0, report.applied());
    assert!(queue_path.is_file());
    assert_eq!(
        vec![
            "appgallery:fixture-key",
            "queue:queue-2026-08",
            "queue:queue-2026-07",
        ],
        *secrets.requested.lock().unwrap()
    );
}
