use super::*;
use p256::ecdsa::signature::Verifier as _;
use p256::ecdsa::VerifyingKey;
use p256::pkcs8::EncodePrivateKey;
use serde_json::Value;

fn credential() -> AppGalleryJwtCredential {
    let secret = p256::SecretKey::from_slice(&[7_u8; 32]).unwrap();
    let der = secret.to_pkcs8_der().unwrap();
    AppGalleryJwtCredential::from_pkcs8_der(
        AppGalleryApplication::HarmonyOs,
        "issuer-1".to_owned(),
        "123456789".to_owned(),
        "key-1".to_owned(),
        der.as_bytes().to_vec(),
    )
    .unwrap()
}

#[test]
fn jwt_binds_exact_body_identity_and_fixed_appgallery_claims() {
    let credential = credential();
    let body = br#"{"purchaseOrderId":"order-1","purchaseToken":"token-1"}"#;
    assert_eq!(
        serde_json::to_vec(&OrderStatusRequest {
            purchase_order_id: "order-1",
            purchase_token: "token-1",
        })
        .unwrap(),
        body
    );
    let token = credential.authorization_token(body, 2_000_000_000).unwrap();
    let segments: Vec<&str> = token.split('.').collect();
    assert_eq!(segments.len(), 3);
    let header: Value =
        serde_json::from_slice(&URL_SAFE_NO_PAD.decode(segments[0]).unwrap()).unwrap();
    let payload: Value =
        serde_json::from_slice(&URL_SAFE_NO_PAD.decode(segments[1]).unwrap()).unwrap();
    assert_eq!(
        header,
        serde_json::json!({"alg":"ES256","typ":"JWT","kid":"key-1"})
    );
    assert_eq!(payload["iss"], "issuer-1");
    assert_eq!(payload["aud"], "iap-v1");
    assert_eq!(payload["iat"], 2_000_000_000_u64);
    assert_eq!(payload["exp"], 2_000_000_300_u64);
    assert_eq!(payload["aid"], "123456789");
    assert_eq!(payload["digest"], sha256_hex(body));

    let signature = Signature::from_slice(&URL_SAFE_NO_PAD.decode(segments[2]).unwrap()).unwrap();
    let verifying_key: &VerifyingKey = credential.signing_key.verifying_key();
    verifying_key
        .verify(
            format!("{}.{}", segments[0], segments[1]).as_bytes(),
            &signature,
        )
        .unwrap();
}

#[test]
fn response_requires_unique_success_fields_but_allows_future_fields() {
    assert_eq!(
        decode_order_status_response(
            br#"{"responseCode":"0","responseMessage":"success","jwsPurchaseOrder":"a.b.c","future":{"value":1}}"#
        )
        .unwrap(),
        "a.b.c"
    );
    for bytes in [
        br#"{"responseCode":"1","jwsPurchaseOrder":"a.b.c"}"#.as_slice(),
        br#"{"responseCode":"0"}"#.as_slice(),
        br#"{"responseCode":"0","responseCode":"0","jwsPurchaseOrder":"a.b.c"}"#.as_slice(),
        br#"{"responseCode":"0","jwsPurchaseOrder":"a.b.c","jwsPurchaseOrder":"x.y.z"}"#.as_slice(),
    ] {
        assert_eq!(
            decode_order_status_response(bytes).unwrap_err(),
            AppGalleryProviderError::Rejected
        );
    }
}

#[test]
fn credential_and_content_type_configuration_fail_closed() {
    assert!(AppGalleryJwtCredential::from_pkcs8_der(
        AppGalleryApplication::HarmonyOs,
        "issuer\nattacker".to_owned(),
        "app".to_owned(),
        "kid".to_owned(),
        vec![1, 2, 3],
    )
    .is_err());
    assert!(is_json_content_type("application/json;charset=UTF-8"));
    assert!(!is_json_content_type("text/plain"));

    let transport = AppGallerySiteTransport::china(credential()).unwrap();
    let wrong_application = AppGalleryOrderQuery {
        application: AppGalleryApplication::Android,
        purchase_order_id: "order-1",
        purchase_token: "token-1",
    };
    assert!(matches!(
        transport.query_latest_order(&wrong_application),
        Err(AppGalleryProviderError::Rejected)
    ));
}
