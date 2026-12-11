use crate::app_gallery_fixture::{sign_raw, CertificateFixture};
use serde_json::json;
use std::path::{Path, PathBuf};
use superconnect_license_service_domain::{
    AppGalleryApplication, AppGalleryJwsTrustAnchor, AppGalleryNotificationApplication,
    AppGalleryNotificationQueueKey, AppGalleryNotificationQueueKeyring,
    AppGalleryNotificationRequest, AppGalleryNotificationVerifier, AppGalleryOrderRefreshTrigger,
    AppGalleryVerifiedNotification, StoreEnvironment,
};

pub struct TestDatabase {
    directory: PathBuf,
    path: PathBuf,
}

impl TestDatabase {
    pub fn new() -> Self {
        let mut id = [0_u8; 12];
        getrandom::fill(&mut id).unwrap();
        let suffix: String = id.iter().map(|value| format!("{value:02x}")).collect();
        let directory = std::env::temp_dir().join(format!("sc-appgallery-queue-{suffix}"));
        std::fs::create_dir(&directory).unwrap();
        let path = directory.join("notifications.sqlite3");
        Self { directory, path }
    }

    pub fn path(&self) -> &Path {
        &self.path
    }
}

impl Default for TestDatabase {
    fn default() -> Self {
        Self::new()
    }
}

impl Drop for TestDatabase {
    fn drop(&mut self) {
        for suffix in ["", "-wal", "-shm"] {
            let _ = std::fs::remove_file(format!("{}{}", self.path.display(), suffix));
        }
        let _ = std::fs::remove_dir(&self.directory);
    }
}

pub fn verified_trigger(
    fixture: &CertificateFixture,
    request_id: &str,
    notification_type: &str,
    subtype: &str,
) -> AppGalleryOrderRefreshTrigger {
    let body = signed_notification_body(fixture, request_id, notification_type, Some(subtype));
    let request = AppGalleryNotificationRequest::decode(&body).unwrap();
    let verifier = AppGalleryNotificationVerifier::new(
        AppGalleryJwsTrustAnchor::from_root_der(fixture.root_der.clone()).unwrap(),
        AppGalleryNotificationApplication::new(
            AppGalleryApplication::HarmonyOs,
            StoreEnvironment::Production,
            "harmony-app-id".to_owned(),
            "com.superconnect.pad".to_owned(),
        )
        .unwrap(),
    );
    match verifier.verify(&request, 2_000_000_008).unwrap() {
        AppGalleryVerifiedNotification::Refresh(trigger) => trigger,
        AppGalleryVerifiedNotification::Test(_) => panic!("order became test probe"),
    }
}

pub fn signed_notification_body(
    fixture: &CertificateFixture,
    request_id: &str,
    notification_type: &str,
    subtype: Option<&str>,
) -> Vec<u8> {
    let mut payload = json!({
        "notificationType": notification_type,
        "notificationRequestId": request_id,
        "notificationMetaData": {
            "environment": "NORMAL",
            "applicationId": "harmony-app-id",
            "packageName": "com.superconnect.pad",
            "type": 1,
            "purchaseToken": "harmony-secret-token-1",
            "purchaseOrderId": "harmony-secret-order-1"
        },
        "notificationVersion": "v3",
        "signedTime": 2_000_000_005_000_u64
    });
    if let Some(subtype) = subtype {
        payload["notificationSubtype"] = json!(subtype);
    }
    let compact = sign_raw(
        fixture,
        &serde_json::to_vec(&payload).unwrap(),
        "ES256",
        "JWT",
    );
    serde_json::to_vec(&json!({"jwsNotification":compact})).unwrap()
}

pub fn queue_key(byte: u8) -> AppGalleryNotificationQueueKeyring {
    queue_keyring(&format!("fixture-{byte:02x}"), byte, &[])
}

pub fn queue_keyring(
    active_id: &str,
    active_byte: u8,
    historical: &[(&str, u8)],
) -> AppGalleryNotificationQueueKeyring {
    AppGalleryNotificationQueueKeyring::new(
        AppGalleryNotificationQueueKey::new(active_id.to_owned(), [active_byte; 32]).unwrap(),
        historical
            .iter()
            .map(|(key_id, byte)| {
                AppGalleryNotificationQueueKey::new((*key_id).to_owned(), [*byte; 32]).unwrap()
            })
            .collect(),
    )
    .unwrap()
}
