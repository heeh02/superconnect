use axum::body::{to_bytes, Body};
use axum::http::{header, Method, Request, StatusCode};
use hmac::{Hmac, Mac};
use serde_json::Value;
use sha2::Sha256;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, SystemTime, UNIX_EPOCH};
use superconnect_license_service_domain::{
    build_direct_service_with_transports, DirectServiceConfiguration, EmailActivationKey,
    PaddleApiEnvironment, PaddleNotificationQueueState, PaddleNotificationSecret,
    PaddleTransactionTransport, PaddleTransactionTransportError, ResendEmailTransport,
    ResendTransportError, SqlitePaddleNotificationQueue,
};
use tower::ServiceExt as _;
use zeroize::Zeroizing;

const TRANSACTION_ID: &str = "txn_01h04vsbhqc62t8hmd4z3b578c";
const NOTIFICATION_EVENT_ID: &str = "evt_01h04vsbhqc62t8hmd4z3b578c";
const NOTIFICATION_SECRET: &str = "pdl_ntfset_test_secret";
const SUPPORTER_PRICE_ID: &str = "pri_01h04vsbhqc62t8hmd4z3b578c";
const ALL_DEVICE_PRICE_ID: &str = "pri_01h04vsbhqc62t8hmd4z3b578d";
static DATABASE_COUNTER: AtomicU64 = AtomicU64::new(1);

struct PaddleFixture {
    response: Vec<u8>,
}

impl PaddleTransactionTransport for PaddleFixture {
    fn environment(&self) -> PaddleApiEnvironment {
        PaddleApiEnvironment::Live
    }

    fn get_transaction(
        &self,
        transaction_id: &str,
    ) -> Result<Zeroizing<Vec<u8>>, PaddleTransactionTransportError> {
        assert_eq!(transaction_id, TRANSACTION_ID);
        Ok(Zeroizing::new(self.response.clone()))
    }
}

#[derive(Clone)]
struct ResendFixture {
    payloads: Arc<Mutex<Vec<Vec<u8>>>>,
}

impl ResendEmailTransport for ResendFixture {
    fn send_json(&self, body: &[u8]) -> Result<(), ResendTransportError> {
        self.payloads.lock().unwrap().push(body.to_vec());
        Ok(())
    }
}

#[tokio::test]
async fn direct_service_composes_email_session_and_paid_checkout_verification() {
    let path = temporary_database();
    let payloads = Arc::new(Mutex::new(Vec::new()));
    let (router, verification_key, worker) = build_direct_service_with_transports(
        configuration(&path),
        PaddleFixture {
            response: transaction_json("Buyer@Example.com"),
        },
        PaddleNotificationSecret::new(NOTIFICATION_SECRET.to_owned()).unwrap(),
        ResendFixture {
            payloads: payloads.clone(),
        },
        Arc::new(EmailActivationKey::new([0x61; 32]).unwrap()),
        superconnect_license_service_domain::LicenseIssuer::from_private_scalar(
            "https://license.superconnect.test",
            "test-key-1",
            [8; 32],
        )
        .unwrap(),
    )
    .unwrap();
    assert_eq!(verification_key.len(), 65);
    let notification = router
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/v1/provider/paddle/notifications")
                .header(header::CONTENT_TYPE, "application/json")
                .header("Paddle-Signature", "ts=1;h1=00")
                .body(Body::from("{}"))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(notification.status(), StatusCode::BAD_REQUEST);

    let code_response = router
        .clone()
        .oneshot(json_request(
            "/v1/account/email/code",
            br#"{"email":"Buyer@Example.com"}"#,
        ))
        .await
        .unwrap();
    assert_eq!(code_response.status(), StatusCode::ACCEPTED);
    let code_response = json_body(code_response).await;
    let payload = payloads.lock().unwrap().first().cloned().unwrap();
    let payload: Value = serde_json::from_slice(&payload).unwrap();
    let code = payload["text"]
        .as_str()
        .unwrap()
        .lines()
        .find_map(|line| line.strip_prefix("验证码 / Code: "))
        .unwrap();
    assert_eq!(code.len(), 6);
    assert!(code.bytes().all(|byte| byte.is_ascii_digit()));

    let session = router
        .clone()
        .oneshot(json_request(
            "/v1/account/email/session",
            format!(
                "{{\"requestId\":\"{}\",\"code\":\"{}\"}}",
                code_response["requestId"].as_str().unwrap(),
                code
            )
            .as_bytes(),
        ))
        .await
        .unwrap();
    assert_eq!(session.status(), StatusCode::OK);
    let session = json_body(session).await;
    let authorization = format!("Bearer {}", session["sessionToken"].as_str().unwrap());

    let notification_body = transaction_notification();
    let notification_timestamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_secs();
    let notification = router
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/v1/provider/paddle/notifications")
                .header(header::CONTENT_TYPE, "application/json")
                .header(
                    "Paddle-Signature",
                    notification_signature(notification_timestamp, &notification_body),
                )
                .body(Body::from(notification_body))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(notification.status(), StatusCode::OK);
    let queue = SqlitePaddleNotificationQueue::open(&path, 60).unwrap();
    assert_eq!(
        queue.state(NOTIFICATION_EVENT_ID).unwrap(),
        Some(PaddleNotificationQueueState::Pending)
    );
    let worker = worker.start().unwrap();
    for _ in 0..80 {
        if queue.state(NOTIFICATION_EVENT_ID).unwrap()
            == Some(PaddleNotificationQueueState::Completed)
        {
            break;
        }
        std::thread::sleep(Duration::from_millis(25));
    }
    assert_eq!(
        queue.state(NOTIFICATION_EVENT_ID).unwrap(),
        Some(PaddleNotificationQueueState::Completed)
    );
    worker.shutdown_and_join().unwrap();

    let store_response = router
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/v1/store/verify")
                .header(header::CONTENT_TYPE, "application/json")
                .header(header::AUTHORIZATION, &authorization)
                .body(Body::from(
                    br#"{"storefront":"approved-direct-checkout","checkoutSessionId":"txn_01h04vsbhqc62t8hmd4z3b578c"}"#
                        .as_slice(),
                ))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(store_response.status(), StatusCode::OK);
    let store_response = json_body(store_response).await;
    assert_eq!(store_response["verified"], true);
    assert_eq!(store_response["changed"], false);
    assert!(store_response.get("grant").is_none());

    let deletion = router
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/v1/account/delete")
                .header(header::CONTENT_TYPE, "application/json")
                .header(header::AUTHORIZATION, &authorization)
                .body(Body::from(r#"{"confirm":true}"#))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(deletion.status(), StatusCode::NO_CONTENT);

    let stale_restore = router
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/v1/store/verify")
                .header(header::CONTENT_TYPE, "application/json")
                .header(header::AUTHORIZATION, authorization)
                .body(Body::from(
                    br#"{"storefront":"approved-direct-checkout","checkoutSessionId":"txn_01h04vsbhqc62t8hmd4z3b578c"}"#
                        .as_slice(),
                ))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(stale_restore.status(), StatusCode::FORBIDDEN);
    cleanup(&path);
}

#[tokio::test]
async fn delivered_email_code_survives_direct_service_restart_and_remains_single_use() {
    let path = temporary_database();
    let payloads = Arc::new(Mutex::new(Vec::new()));
    let email_key = Arc::new(EmailActivationKey::new([0x62; 32]).unwrap());
    let (first, _, _worker) = build_direct_service_with_transports(
        configuration(&path),
        PaddleFixture {
            response: transaction_json("Buyer@Example.com"),
        },
        PaddleNotificationSecret::new("pdl_ntfset_test_secret".to_owned()).unwrap(),
        ResendFixture {
            payloads: payloads.clone(),
        },
        email_key.clone(),
        superconnect_license_service_domain::LicenseIssuer::from_private_scalar(
            "https://license.superconnect.test",
            "test-key-1",
            [8; 32],
        )
        .unwrap(),
    )
    .unwrap();
    let issued = first
        .oneshot(json_request(
            "/v1/account/email/code",
            br#"{"email":"Buyer@Example.com"}"#,
        ))
        .await
        .unwrap();
    assert_eq!(issued.status(), StatusCode::ACCEPTED);
    let issued = json_body(issued).await;
    let delivery: Value = serde_json::from_slice(&payloads.lock().unwrap()[0]).unwrap();
    let code = delivery["text"]
        .as_str()
        .unwrap()
        .lines()
        .find_map(|line| line.strip_prefix("验证码 / Code: "))
        .unwrap()
        .to_owned();

    let (second, _, _worker) = build_direct_service_with_transports(
        configuration(&path),
        PaddleFixture {
            response: transaction_json("Buyer@Example.com"),
        },
        PaddleNotificationSecret::new("pdl_ntfset_test_secret".to_owned()).unwrap(),
        ResendFixture {
            payloads: payloads.clone(),
        },
        email_key,
        superconnect_license_service_domain::LicenseIssuer::from_private_scalar(
            "https://license.superconnect.test",
            "test-key-1",
            [8; 32],
        )
        .unwrap(),
    )
    .unwrap();
    let verification = format!(
        "{{\"requestId\":\"{}\",\"code\":\"{}\"}}",
        issued["requestId"].as_str().unwrap(),
        code
    );
    let accepted = second
        .clone()
        .oneshot(json_request(
            "/v1/account/email/session",
            verification.as_bytes(),
        ))
        .await
        .unwrap();
    assert_eq!(accepted.status(), StatusCode::OK);
    let accepted = json_body(accepted).await;
    assert!(accepted.get("grant").is_none());

    let replay = second
        .oneshot(json_request(
            "/v1/account/email/session",
            verification.as_bytes(),
        ))
        .await
        .unwrap();
    assert_eq!(replay.status(), StatusCode::UNAUTHORIZED);
    cleanup(&path);
}

#[tokio::test]
async fn checkout_page_exposes_only_public_paddle_checkout_facts() {
    let path = temporary_database();
    let (router, _, _worker) = build_direct_service_with_transports(
        configuration(&path),
        PaddleFixture {
            response: transaction_json("Buyer@Example.com"),
        },
        PaddleNotificationSecret::new("pdl_ntfset_test_secret".to_owned()).unwrap(),
        ResendFixture {
            payloads: Arc::new(Mutex::new(Vec::new())),
        },
        Arc::new(EmailActivationKey::new([0x61; 32]).unwrap()),
        superconnect_license_service_domain::LicenseIssuer::from_private_scalar(
            "https://license.superconnect.test",
            "test-key-1",
            [8; 32],
        )
        .unwrap(),
    )
    .unwrap();
    let response = router
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::GET)
                .uri("/checkout")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    let html = String::from_utf8(
        to_bytes(response.into_body(), 32 * 1024)
            .await
            .unwrap()
            .to_vec(),
    )
    .unwrap();
    for expected in [
        "https://cdn.paddle.com/paddle/v2/paddle.js",
        "live_checkout_token_fixture",
        "CNY 6",
        "CNY 66",
        SUPPORTER_PRICE_ID,
        ALL_DEVICE_PRICE_ID,
        "Paddle.Initialize",
        "checkout.completed",
        "transaction_id",
        "startsWith('txn_')",
        "encodeURIComponent",
        "superconnect://checkout?transactionId=",
        "https://superconnect.geminihe.org/",
        "https://superconnect.geminihe.org/privacy/",
        "https://superconnect.geminihe.org/terms/",
        "https://superconnect.geminihe.org/refunds/",
        "mailto:support@superconnect.geminihe.org",
    ] {
        assert!(html.contains(expected), "missing {expected}");
    }
    for forbidden in ["SC-LICENSE", "grant", "email", "receipt", "api_key"] {
        assert!(!html.to_ascii_lowercase().contains(forbidden));
    }
    assert!(!html.contains("event.data.id"));
    let root = router
        .oneshot(
            Request::builder()
                .method(Method::GET)
                .uri("/")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(root.status(), StatusCode::OK);
    assert_eq!(
        String::from_utf8(
            to_bytes(root.into_body(), 32 * 1024)
                .await
                .unwrap()
                .to_vec(),
        )
        .unwrap(),
        html,
    );
    cleanup(&path);
}

#[tokio::test]
async fn account_deletion_page_uses_email_session_and_canonical_delete_route() {
    let path = temporary_database();
    let (router, _, _worker) = build_direct_service_with_transports(
        configuration(&path),
        PaddleFixture {
            response: transaction_json("Buyer@Example.com"),
        },
        PaddleNotificationSecret::new("pdl_ntfset_test_secret".to_owned()).unwrap(),
        ResendFixture {
            payloads: Arc::new(Mutex::new(Vec::new())),
        },
        Arc::new(EmailActivationKey::new([0x61; 32]).unwrap()),
        superconnect_license_service_domain::LicenseIssuer::from_private_scalar(
            "https://license.superconnect.test",
            "test-key-1",
            [8; 32],
        )
        .unwrap(),
    )
    .unwrap();
    let response = router
        .oneshot(
            Request::builder()
                .method(Method::GET)
                .uri("/account/delete")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    let html = String::from_utf8(
        to_bytes(response.into_body(), 32 * 1024)
            .await
            .unwrap()
            .to_vec(),
    )
    .unwrap();
    for expected in [
        "/v1/account/email/code",
        "/v1/account/email/session",
        "/v1/account/delete",
        "Authorization",
        "Bearer ",
        "{ confirm: true }",
        "deletion.status !== 204",
    ] {
        assert!(html.contains(expected), "missing {expected}");
    }
    for forbidden in [
        SUPPORTER_PRICE_ID,
        ALL_DEVICE_PRICE_ID,
        "live_checkout_token_fixture",
        "localStorage",
        "sessionStorage",
        "transactionId",
    ] {
        assert!(!html.contains(forbidden), "found {forbidden}");
    }
    cleanup(&path);
}

fn configuration(path: &Path) -> DirectServiceConfiguration {
    DirectServiceConfiguration {
        database_path: path.to_owned(),
        allowed_audiences: vec!["com.superconnect.test".to_owned()],
        challenge_lifetime_seconds: 120,
        rate_limit_maximum_requests: 100,
        rate_limit_window_seconds: 60,
        license_maximum_blocking_operations: 4,
        email_maximum_blocking_operations: 4,
        supporter_price_id: SUPPORTER_PRICE_ID.to_owned(),
        all_device_price_id: ALL_DEVICE_PRICE_ID.to_owned(),
        supporter_price_observation_sha256: [0x71; 32],
        all_device_price_observation_sha256: [0x72; 32],
        paddle_client_token: "live_checkout_token_fixture".to_owned(),
        sender_address: "no-reply@example.com".to_owned(),
        sender_name: "Superconnect".to_owned(),
    }
}

fn transaction_json(email: &str) -> Vec<u8> {
    format!(
        r#"{{
          "data": {{
            "id": "{TRANSACTION_ID}",
            "status": "completed",
            "currency_code": "CNY",
            "collection_mode": "automatic",
            "subscription_id": null,
            "updated_at": "2026-08-29T12:34:56Z",
            "customer": {{"email": "{email}"}},
            "items": [{{
              "quantity": 1,
              "price": {{
                "id": "{SUPPORTER_PRICE_ID}",
                "billing_cycle": null
              }}
            }}],
            "details": {{
              "totals": {{"grand_total": "600", "currency_code": "CNY"}}
            }}
          }}
        }}"#
    )
    .into_bytes()
}

fn transaction_notification() -> Vec<u8> {
    format!(
        r#"{{"event_id":"{NOTIFICATION_EVENT_ID}","event_type":"transaction.completed","occurred_at":"2026-08-29T12:35:00Z","notification_id":"ntf_01h04vsbhqc62t8hmd4z3b578c","data":{{"id":"{TRANSACTION_ID}","status":"completed","updated_at":"2026-08-29T12:34:56Z"}}}}"#
    )
    .into_bytes()
}

fn notification_signature(timestamp: u64, body: &[u8]) -> String {
    let mut mac = Hmac::<Sha256>::new_from_slice(NOTIFICATION_SECRET.as_bytes()).unwrap();
    mac.update(timestamp.to_string().as_bytes());
    mac.update(b":");
    mac.update(body);
    let digest = mac.finalize().into_bytes();
    let digest = digest
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect::<String>();
    format!("ts={timestamp};h1={digest}")
}

fn json_request(uri: &str, bytes: &[u8]) -> Request<Body> {
    Request::builder()
        .method(Method::POST)
        .uri(uri)
        .header(header::CONTENT_TYPE, "application/json")
        .body(Body::from(bytes.to_vec()))
        .unwrap()
}

async fn json_body(response: axum::response::Response) -> Value {
    let bytes = to_bytes(response.into_body(), 16 * 1024).await.unwrap();
    serde_json::from_slice(&bytes).unwrap()
}

fn temporary_database() -> PathBuf {
    std::env::temp_dir().join(format!(
        "superconnect-direct-service-{}-{}.sqlite3",
        std::process::id(),
        DATABASE_COUNTER.fetch_add(1, Ordering::Relaxed),
    ))
}

fn cleanup(path: &Path) {
    for suffix in ["", "-wal", "-shm"] {
        let _ = std::fs::remove_file(format!("{}{suffix}", path.display()));
    }
}
