use base64::engine::general_purpose::STANDARD;
use base64::Engine as _;
use serde_json::json;
use std::collections::BTreeMap;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;
use std::sync::Mutex;
use superconnect_license_service_domain::{
    new_huawei_cloud_csms_secret_provider, AppGalleryProductionSecretError,
    AppGalleryProductionSecretProvider, HuaweiCloudCsmsConfiguration, HuaweiCloudCsmsIamTokenError,
    HuaweiCloudCsmsIamTokenProvider, HuaweiCloudCsmsSecretProvider, HuaweiCloudCsmsSecretReference,
    HuaweiCloudCsmsSecretTransport, HuaweiCloudCsmsTransportError, LicenseAuditSecretProvider,
    LicenseBackupSecretProvider, LicenseHttpsSecretError, LicenseHttpsTlsSecretProvider,
};
use zeroize::Zeroizing;

const ENDPOINT: &str = "https://kms.cn-north-4.myhuaweicloud.com";
const PROJECT_ID: &str = "0123456789abcdef0123456789abcdef";
const KMS_KEY_ID: &str = "abcdef0123456789abcdef0123456789";

type SecretKey = (String, String);
type SecretResponse = Result<Vec<u8>, HuaweiCloudCsmsTransportError>;

struct Transport {
    responses: Mutex<BTreeMap<SecretKey, SecretResponse>>,
    calls: Mutex<Vec<(String, String, String)>>,
}

struct RejectedToken(Arc<AtomicUsize>);

impl HuaweiCloudCsmsIamTokenProvider for RejectedToken {
    fn x_auth_token(&self) -> Result<Zeroizing<String>, HuaweiCloudCsmsIamTokenError> {
        self.0.fetch_add(1, Ordering::SeqCst);
        Err(HuaweiCloudCsmsIamTokenError::Rejected)
    }
}

struct UnavailableToken(Arc<AtomicUsize>);

impl HuaweiCloudCsmsIamTokenProvider for UnavailableToken {
    fn x_auth_token(&self) -> Result<Zeroizing<String>, HuaweiCloudCsmsIamTokenError> {
        self.0.fetch_add(1, Ordering::SeqCst);
        Err(HuaweiCloudCsmsIamTokenError::Unavailable)
    }
}

impl Transport {
    fn new(
        responses: impl IntoIterator<
            Item = (
                (&'static str, &'static str),
                Result<Vec<u8>, HuaweiCloudCsmsTransportError>,
            ),
        >,
    ) -> Self {
        Self {
            responses: Mutex::new(
                responses
                    .into_iter()
                    .map(|((name, version), value)| ((name.to_owned(), version.to_owned()), value))
                    .collect(),
            ),
            calls: Mutex::new(Vec::new()),
        }
    }
}

impl HuaweiCloudCsmsSecretTransport for Transport {
    fn fetch_secret_version(
        &self,
        project_id: &str,
        reference: &HuaweiCloudCsmsSecretReference,
    ) -> Result<Zeroizing<Vec<u8>>, HuaweiCloudCsmsTransportError> {
        self.calls.lock().unwrap().push((
            project_id.to_owned(),
            reference.secret_name().to_owned(),
            reference.version_id().to_owned(),
        ));
        self.responses
            .lock()
            .unwrap()
            .remove(&(
                reference.secret_name().to_owned(),
                reference.version_id().to_owned(),
            ))
            .unwrap_or(Err(HuaweiCloudCsmsTransportError::Unavailable))
            .map(Zeroizing::new)
    }
}

#[test]
fn exact_version_binary_secrets_map_to_appgallery_and_queue_owners() {
    assert!(HuaweiCloudCsmsSecretReference::new("secret".to_owned(), "latest".to_owned()).is_err());
    assert!(HuaweiCloudCsmsSecretReference::new("secret".to_owned(), "v01".to_owned()).is_err());
    assert!(HuaweiCloudCsmsConfiguration::new(
        "http://kms.cn-north-4.myhuaweicloud.com".to_owned(),
        PROJECT_ID.to_owned(),
        BTreeMap::new(),
        BTreeMap::new(),
        BTreeMap::new(),
        BTreeMap::new(),
        reference("tls-bundle", "v1"),
    )
    .is_err());

    let transport = Transport::new([
        (
            ("appgallery-iap-key", "v7"),
            Ok(binary_response("appgallery-iap-key", "v7", &[0x31; 96])),
        ),
        (
            ("queue-key-current", "v3"),
            Ok(binary_response("queue-key-current", "v3", &[0x42; 32])),
        ),
        (
            ("license-backup-key", "v2"),
            Ok(binary_response("license-backup-key", "v2", &[0x43; 32])),
        ),
        (
            ("license-audit-key", "v5"),
            Ok(binary_response("license-audit-key", "v5", &[0x44; 32])),
        ),
    ]);
    let provider = HuaweiCloudCsmsSecretProvider::from_transport(configuration(), transport);
    assert_eq!(
        &[0x31; 96],
        provider
            .load_app_gallery_pkcs8("iap-key")
            .unwrap()
            .as_slice()
    );
    assert_eq!(
        &[0x42; 32],
        provider
            .load_notification_queue_key("queue-current")
            .unwrap()
            .as_slice()
    );
    assert_eq!(
        &[0x43; 32],
        provider
            .load_backup_key("backup-current")
            .unwrap()
            .as_slice()
    );
    assert_eq!(
        &[0x44; 32],
        provider.load_audit_key("audit-current").unwrap().as_slice()
    );
    assert_eq!(
        vec![
            (
                PROJECT_ID.to_owned(),
                "appgallery-iap-key".to_owned(),
                "v7".to_owned(),
            ),
            (
                PROJECT_ID.to_owned(),
                "queue-key-current".to_owned(),
                "v3".to_owned(),
            ),
            (
                PROJECT_ID.to_owned(),
                "license-backup-key".to_owned(),
                "v2".to_owned(),
            ),
            (
                PROJECT_ID.to_owned(),
                "license-audit-key".to_owned(),
                "v5".to_owned(),
            ),
        ],
        *provider.transport().calls.lock().unwrap()
    );
}

#[test]
fn metadata_type_base64_and_length_mismatches_fail_closed() {
    let wrong_name = Transport::new([(
        ("queue-key-current", "v3"),
        Ok(binary_response("attacker-key", "v3", &[0x42; 32])),
    )]);
    let provider = HuaweiCloudCsmsSecretProvider::from_transport(configuration(), wrong_name);
    assert_eq!(
        AppGalleryProductionSecretError::Rejected,
        provider
            .load_notification_queue_key("queue-current")
            .unwrap_err()
    );

    let both_types = Transport::new([(
        ("queue-key-current", "v3"),
        Ok(serde_json::to_vec(&json!({
            "version": {
                "version_metadata": metadata("queue-key-current", "v3"),
                "secret_binary": STANDARD.encode([0x42; 32]),
                "secret_string": "injected"
            }
        }))
        .unwrap()),
    )]);
    let provider = HuaweiCloudCsmsSecretProvider::from_transport(configuration(), both_types);
    assert_eq!(
        AppGalleryProductionSecretError::Rejected,
        provider
            .load_notification_queue_key("queue-current")
            .unwrap_err()
    );

    let short_key = Transport::new([(
        ("queue-key-current", "v3"),
        Ok(binary_response("queue-key-current", "v3", &[0x42; 31])),
    )]);
    let provider = HuaweiCloudCsmsSecretProvider::from_transport(configuration(), short_key);
    assert_eq!(
        AppGalleryProductionSecretError::Rejected,
        provider
            .load_notification_queue_key("queue-current")
            .unwrap_err()
    );
}

#[test]
fn tls_bundle_is_fetched_once_and_keeps_certificate_key_pair_atomic() {
    let certificate_one = vec![0x30, 0x82, 0x01];
    let certificate_two = vec![0x30, 0x82, 0x02];
    let private_key = vec![0x30, 0x82, 0x03, 0x04];
    let bundle = json!({
        "contract": "SC-CSMS-TLS-BUNDLE-v1",
        "certificateChainDERBase64": [
            STANDARD.encode(&certificate_one),
            STANDARD.encode(&certificate_two)
        ],
        "privateKeyPKCS8DERBase64": STANDARD.encode(&private_key)
    });
    let transport = Transport::new([(
        ("license-tls-bundle", "v4"),
        Ok(string_response(
            "license-tls-bundle",
            "v4",
            serde_json::to_string(&bundle).unwrap(),
        )),
    )]);
    let provider = HuaweiCloudCsmsSecretProvider::from_transport(configuration(), transport);
    assert_eq!(
        private_key,
        provider.load_private_key_pkcs8_der().unwrap().as_slice()
    );
    assert_eq!(
        vec![certificate_one, certificate_two],
        provider.load_certificate_chain_der().unwrap()
    );
    assert_eq!(1, provider.transport().calls.lock().unwrap().len());

    let malformed = Transport::new([(
        ("license-tls-bundle", "v4"),
        Ok(string_response(
            "license-tls-bundle",
            "v4",
            r#"{"contract":"wrong","certificateChainDERBase64":[],"privateKeyPKCS8DERBase64":"AA=="}"#.to_owned(),
        )),
    )]);
    let provider = HuaweiCloudCsmsSecretProvider::from_transport(configuration(), malformed);
    assert_eq!(
        LicenseHttpsSecretError::Rejected,
        provider.load_certificate_chain_der().unwrap_err()
    );
}

#[test]
fn concrete_https_transport_requires_external_iam_token_before_network() {
    let calls = Arc::new(AtomicUsize::new(0));
    let provider =
        new_huawei_cloud_csms_secret_provider(configuration(), RejectedToken(calls.clone()))
            .unwrap();
    assert_eq!(
        AppGalleryProductionSecretError::Rejected,
        provider.load_app_gallery_pkcs8("iap-key").unwrap_err()
    );
    assert_eq!(1, calls.load(Ordering::SeqCst));
}

#[test]
fn concrete_https_transport_bounds_unavailable_iam_token_retries() {
    let calls = Arc::new(AtomicUsize::new(0));
    let provider =
        new_huawei_cloud_csms_secret_provider(configuration(), UnavailableToken(calls.clone()))
            .unwrap();
    assert_eq!(
        AppGalleryProductionSecretError::Unavailable,
        provider.load_app_gallery_pkcs8("iap-key").unwrap_err()
    );
    assert_eq!(3, calls.load(Ordering::SeqCst));
}

fn configuration() -> HuaweiCloudCsmsConfiguration {
    HuaweiCloudCsmsConfiguration::new(
        ENDPOINT.to_owned(),
        PROJECT_ID.to_owned(),
        BTreeMap::from([("iap-key".to_owned(), reference("appgallery-iap-key", "v7"))]),
        BTreeMap::from([(
            "queue-current".to_owned(),
            reference("queue-key-current", "v3"),
        )]),
        BTreeMap::from([(
            "backup-current".to_owned(),
            reference("license-backup-key", "v2"),
        )]),
        BTreeMap::from([(
            "audit-current".to_owned(),
            reference("license-audit-key", "v5"),
        )]),
        reference("license-tls-bundle", "v4"),
    )
    .unwrap()
}

fn reference(secret_name: &str, version_id: &str) -> HuaweiCloudCsmsSecretReference {
    HuaweiCloudCsmsSecretReference::new(secret_name.to_owned(), version_id.to_owned()).unwrap()
}

fn binary_response(secret_name: &str, version_id: &str, value: &[u8]) -> Vec<u8> {
    serde_json::to_vec(&json!({
        "version": {
            "version_metadata": metadata(secret_name, version_id),
            "secret_binary": STANDARD.encode(value)
        }
    }))
    .unwrap()
}

fn string_response(secret_name: &str, version_id: &str, value: String) -> Vec<u8> {
    serde_json::to_vec(&json!({
        "version": {
            "version_metadata": metadata(secret_name, version_id),
            "secret_string": value
        }
    }))
    .unwrap()
}

fn metadata(secret_name: &str, version_id: &str) -> serde_json::Value {
    json!({
        "id": version_id,
        "create_time": 2_000_000_000_u64,
        "kms_key_id": KMS_KEY_ID,
        "secret_name": secret_name,
        "version_stages": ["SYSCURRENT"]
    })
}
