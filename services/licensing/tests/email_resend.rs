use std::sync::{Arc, Mutex};

use serde_json::Value;
use superconnect_license_service_domain::{
    EmailCodeDelivery, EmailCodeDeliveryError, ResendEmailDelivery, ResendEmailTransport,
    ResendTransportError,
};

#[derive(Clone)]
struct FixtureTransport {
    payloads: Arc<Mutex<Vec<Vec<u8>>>>,
    result: Result<(), ResendTransportError>,
}

impl ResendEmailTransport for FixtureTransport {
    fn send_json(&self, body: &[u8]) -> Result<(), ResendTransportError> {
        self.payloads.lock().unwrap().push(body.to_vec());
        self.result
    }
}

#[test]
fn resend_delivery_builds_provider_payload_and_maps_provider_rejection() {
    let payloads = Arc::new(Mutex::new(Vec::new()));
    let mut delivery = ResendEmailDelivery::with_transport(
        FixtureTransport {
            payloads: payloads.clone(),
            result: Ok(()),
        },
        "no-reply@example.com".to_owned(),
        "Superconnect".to_owned(),
    )
    .unwrap();

    delivery
        .deliver_code("person@domain.example", "123456", 2_000_000_600)
        .unwrap();

    let payload = payloads.lock().unwrap().first().cloned().unwrap();
    let payload: Value = serde_json::from_slice(&payload).unwrap();
    assert_eq!(payload["from"], "Superconnect <no-reply@example.com>");
    assert_eq!(payload["to"], serde_json::json!(["person@domain.example"]));
    assert_eq!(
        payload["subject"],
        "Superconnect 验证码 / Verification code"
    );
    let text = payload["text"].as_str().unwrap();
    assert!(text.contains("验证码 / Code: 123456"));
    assert!(text.contains("该验证码将在 10 分钟内过期。 / This code expires in 10 minutes."));
    assert!(!text.contains("price"));
    assert!(!text.contains("order"));

    let mut rejected = ResendEmailDelivery::with_transport(
        FixtureTransport {
            payloads: Arc::new(Mutex::new(Vec::new())),
            result: Err(ResendTransportError::Rejected),
        },
        "no-reply@example.com".to_owned(),
        "Superconnect".to_owned(),
    )
    .unwrap();
    assert_eq!(
        rejected.deliver_code("person@domain.example", "123456", 2_000_000_600),
        Err(EmailCodeDeliveryError::Rejected)
    );
}
