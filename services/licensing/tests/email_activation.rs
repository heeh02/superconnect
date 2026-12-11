use axum::http::{header, HeaderMap, HeaderValue};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use superconnect_license_service_domain::{
    AccountAuthenticationError, AccountSessionAuthenticator, ClockError, EmailActivationKey,
    EmailActivationOwner, EmailCodeDelivery, EmailCodeDeliveryError, EmailCodeDeliveryStatus,
    EmailCodeRequest, EmailSessionAuthenticator, EmailSessionRequest, EntropyError, SecureEntropy,
    UnixClock,
};

static DATABASE_COUNTER: AtomicU64 = AtomicU64::new(1);

#[derive(Clone)]
struct Delivery(Arc<Mutex<Vec<(String, String, u64)>>>);

impl EmailCodeDelivery for Delivery {
    fn deliver_code(
        &mut self,
        email: &str,
        code: &str,
        expires_at_unix_seconds: u64,
    ) -> Result<(), EmailCodeDeliveryError> {
        self.0
            .lock()
            .unwrap()
            .push((email.to_owned(), code.to_owned(), expires_at_unix_seconds));
        Ok(())
    }
}

struct UnavailableDelivery;

impl EmailCodeDelivery for UnavailableDelivery {
    fn deliver_code(
        &mut self,
        _email: &str,
        _code: &str,
        _expires_at_unix_seconds: u64,
    ) -> Result<(), EmailCodeDeliveryError> {
        Err(EmailCodeDeliveryError::Unavailable)
    }
}

struct Entropy {
    next: u8,
}

impl SecureEntropy for Entropy {
    fn fill(&mut self, destination: &mut [u8]) -> Result<(), EntropyError> {
        for (index, value) in destination.iter_mut().enumerate() {
            *value = self.next.wrapping_add(index as u8);
        }
        self.next = self.next.wrapping_add(0x31);
        Ok(())
    }
}

#[derive(Clone)]
struct Clock(Arc<Mutex<u64>>);

impl UnixClock for Clock {
    fn now_unix_seconds(&self) -> Result<u64, ClockError> {
        Ok(*self.0.lock().unwrap())
    }
}

#[test]
fn email_code_is_single_use_and_session_authenticates_only_an_opaque_subject() {
    let deliveries = Arc::new(Mutex::new(Vec::new()));
    let key = Arc::new(EmailActivationKey::new([0x51; 32]).unwrap());
    let mut owner = EmailActivationOwner::new(
        key.clone(),
        Entropy { next: 1 },
        Delivery(deliveries.clone()),
    );
    let dispatch = owner
        .request_code(
            EmailCodeRequest::decode(br#"{"email":"Person@Domain.Example"}"#).unwrap(),
            2_000_000_000,
        )
        .unwrap();
    assert_eq!(dispatch.delivery_status(), EmailCodeDeliveryStatus::Sent);
    let encoded = String::from_utf8(dispatch.response().encode_json().unwrap()).unwrap();
    assert!(!encoded.contains("Person"));
    assert!(!encoded.contains("Domain"));
    let (email, code, expires) = deliveries.lock().unwrap()[0].clone();
    assert_eq!(email, "person@domain.example");
    assert_eq!(code.len(), 6);
    assert!(code.bytes().all(|value| value.is_ascii_digit()));
    assert_eq!(expires, 2_000_000_600);

    let request = format!(
        "{{\"requestId\":\"{}\",\"code\":\"{}\"}}",
        dispatch.response().request_id(),
        code
    );
    let session = owner
        .verify_code(
            EmailSessionRequest::decode(request.as_bytes()).unwrap(),
            2_000_000_001,
        )
        .unwrap();
    let session_json = String::from_utf8(session.encode_json().unwrap()).unwrap();
    assert!(!session_json.contains("person"));
    assert!(!session_json.contains(&code));
    assert!(owner
        .verify_code(
            EmailSessionRequest::decode(request.as_bytes()).unwrap(),
            2_000_000_002,
        )
        .is_err());

    let now = Arc::new(Mutex::new(2_000_000_002));
    let authenticator = EmailSessionAuthenticator::new(key, Clock(now.clone()));
    let mut headers = HeaderMap::new();
    headers.insert(
        header::AUTHORIZATION,
        HeaderValue::from_str(&format!("Bearer {}", session.session_token())).unwrap(),
    );
    let principal = authenticator.authenticate(&headers).unwrap();
    assert!(principal.subject().as_str().starts_with("email_"));
    assert!(!principal.subject().as_str().contains("person"));
    assert_eq!(principal.session_issued_at_unix_seconds(), 2_000_000_001);
    *now.lock().unwrap() = session.expires_at_unix_seconds() + 1;
    assert_eq!(
        authenticator.authenticate(&headers),
        Err(AccountAuthenticationError::Rejected)
    );
}

#[test]
fn resend_replaces_codes_and_expiry_attempts_and_clock_regression_fail_closed() {
    let deliveries = Arc::new(Mutex::new(Vec::new()));
    let key = Arc::new(EmailActivationKey::new([0x52; 32]).unwrap());
    let mut owner =
        EmailActivationOwner::new(key, Entropy { next: 7 }, Delivery(deliveries.clone()));
    let first = owner
        .request_code(request(), 2_000_000_000)
        .unwrap()
        .response()
        .request_id()
        .to_owned();
    let throttled = owner
        .request_code(request(), 2_000_000_030)
        .unwrap()
        .response()
        .request_id()
        .to_owned();
    assert_eq!(first, throttled);
    assert_eq!(deliveries.lock().unwrap().len(), 1);
    let second = owner
        .request_code(request(), 2_000_000_060)
        .unwrap()
        .response()
        .request_id()
        .to_owned();
    assert_ne!(first, second);
    assert_eq!(deliveries.lock().unwrap().len(), 2);
    let old_code = deliveries.lock().unwrap()[0].1.clone();
    assert!(owner
        .verify_code(session_request(&first, &old_code), 2_000_000_061)
        .is_err());

    let current_code = deliveries.lock().unwrap()[1].1.clone();
    for _ in 0..5 {
        assert!(owner
            .verify_code(session_request(&second, "000000"), 2_000_000_062)
            .is_err());
    }
    assert!(owner
        .verify_code(session_request(&second, &current_code), 2_000_000_063)
        .is_err());

    let third = owner
        .request_code(request(), 2_000_000_123)
        .unwrap()
        .response()
        .request_id()
        .to_owned();
    let third_code = deliveries.lock().unwrap()[2].1.clone();
    assert!(owner
        .verify_code(session_request(&third, &third_code), 2_000_000_724)
        .is_err());
    assert!(owner.request_code(request(), 2_000_000_100).is_err());
}

#[test]
fn durable_attempt_limit_and_expiry_survive_owner_restart() {
    let path = temporary_database();
    let deliveries = Arc::new(Mutex::new(Vec::new()));
    let key = Arc::new(EmailActivationKey::new([0x56; 32]).unwrap());
    let first_id = {
        let mut owner = EmailActivationOwner::new_durable(
            key.clone(),
            Entropy { next: 21 },
            Delivery(deliveries.clone()),
            &path,
        )
        .unwrap();
        let id = owner
            .request_code(request(), 2_000_000_000)
            .unwrap()
            .response()
            .request_id()
            .to_owned();
        for _ in 0..4 {
            assert!(owner
                .verify_code(session_request(&id, "000000"), 2_000_000_001)
                .is_err());
        }
        id
    };
    let first_code = deliveries.lock().unwrap()[0].1.clone();
    let second_id = {
        let mut owner = EmailActivationOwner::new_durable(
            key.clone(),
            Entropy { next: 22 },
            Delivery(deliveries.clone()),
            &path,
        )
        .unwrap();
        assert!(owner
            .verify_code(session_request(&first_id, "000000"), 2_000_000_002)
            .is_err());
        assert!(owner
            .verify_code(session_request(&first_id, &first_code), 2_000_000_003)
            .is_err());
        owner
            .request_code(request(), 2_000_000_004)
            .unwrap()
            .response()
            .request_id()
            .to_owned()
    };
    let second_code = deliveries.lock().unwrap()[1].1.clone();
    let mut owner =
        EmailActivationOwner::new_durable(key, Entropy { next: 23 }, Delivery(deliveries), &path)
            .unwrap();
    assert!(owner
        .verify_code(session_request(&second_id, &second_code), 2_000_000_605,)
        .is_err());
    cleanup(&path);
}

#[test]
fn delivery_failure_is_generic_and_never_leaves_a_verifiable_code() {
    let key = Arc::new(EmailActivationKey::new([0x53; 32]).unwrap());
    let mut owner = EmailActivationOwner::new(key, Entropy { next: 11 }, UnavailableDelivery);
    let dispatch = owner.request_code(request(), 2_000_000_000).unwrap();
    assert_eq!(
        dispatch.delivery_status(),
        EmailCodeDeliveryStatus::Unavailable
    );
    let body = String::from_utf8(dispatch.response().encode_json().unwrap()).unwrap();
    assert_eq!(body.matches("SC-EMAIL-ACTIVATION-v1").count(), 1);
    assert!(owner
        .verify_code(
            session_request(dispatch.response().request_id(), "000000"),
            2_000_000_001,
        )
        .is_err());
}

#[test]
fn strict_wire_and_session_tamper_wrong_key_and_duplicate_headers_are_rejected() {
    assert!(EmailCodeRequest::decode(b"{}").is_err());
    assert!(EmailCodeRequest::decode(br#"{"email":"bad","paid":true}"#).is_err());
    assert!(EmailSessionRequest::decode(br#"{"requestId":"x","code":"12345"}"#).is_err());
    assert!(EmailActivationKey::new([0; 32]).is_err());

    let deliveries = Arc::new(Mutex::new(Vec::new()));
    let key = Arc::new(EmailActivationKey::new([0x54; 32]).unwrap());
    let mut owner = EmailActivationOwner::new(
        key.clone(),
        Entropy { next: 17 },
        Delivery(deliveries.clone()),
    );
    let dispatch = owner.request_code(request(), 2_000_000_000).unwrap();
    let code = deliveries.lock().unwrap()[0].1.clone();
    let session = owner
        .verify_code(
            session_request(dispatch.response().request_id(), &code),
            2_000_000_001,
        )
        .unwrap();
    let now = Arc::new(Mutex::new(2_000_000_002));
    let authenticator = EmailSessionAuthenticator::new(key, Clock(now.clone()));
    let mut token = session.session_token().as_bytes().to_vec();
    let index = token.len() / 2;
    token[index] = if token[index] == b'A' { b'B' } else { b'A' };
    let mut headers = HeaderMap::new();
    headers.insert(
        header::AUTHORIZATION,
        HeaderValue::from_bytes(format!("Bearer {}", String::from_utf8(token).unwrap()).as_bytes())
            .unwrap(),
    );
    assert_eq!(
        authenticator.authenticate(&headers),
        Err(AccountAuthenticationError::Rejected)
    );

    let wrong = EmailSessionAuthenticator::new(
        Arc::new(EmailActivationKey::new([0x55; 32]).unwrap()),
        Clock(now.clone()),
    );
    let mut wrong_headers = HeaderMap::new();
    wrong_headers.insert(
        header::AUTHORIZATION,
        HeaderValue::from_str(&format!("Bearer {}", session.session_token())).unwrap(),
    );
    assert_eq!(
        wrong.authenticate(&wrong_headers),
        Err(AccountAuthenticationError::Rejected)
    );
    let mut duplicate = HeaderMap::new();
    duplicate.append(
        header::AUTHORIZATION,
        HeaderValue::from_str(&format!("Bearer {}", session.session_token())).unwrap(),
    );
    duplicate.append(
        header::AUTHORIZATION,
        HeaderValue::from_str(&format!("Bearer {}", session.session_token())).unwrap(),
    );
    assert_eq!(
        EmailSessionAuthenticator::new(key_for_duplicate(), Clock(now)).authenticate(&duplicate),
        Err(AccountAuthenticationError::Rejected)
    );
}

fn key_for_duplicate() -> Arc<EmailActivationKey> {
    Arc::new(EmailActivationKey::new([0x54; 32]).unwrap())
}

fn request() -> EmailCodeRequest {
    EmailCodeRequest::decode(br#"{"email":"person@domain.example"}"#).unwrap()
}

fn session_request(request_id: &str, code: &str) -> EmailSessionRequest {
    EmailSessionRequest::decode(
        format!("{{\"requestId\":\"{request_id}\",\"code\":\"{code}\"}}").as_bytes(),
    )
    .unwrap()
}

fn temporary_database() -> PathBuf {
    std::env::temp_dir().join(format!(
        "superconnect-email-activation-{}-{}.sqlite3",
        std::process::id(),
        DATABASE_COUNTER.fetch_add(1, Ordering::Relaxed),
    ))
}

fn cleanup(path: &Path) {
    for suffix in ["", "-wal", "-shm"] {
        let _ = std::fs::remove_file(format!("{}{suffix}", path.display()));
    }
}
