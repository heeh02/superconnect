use superconnect_license_service_domain::{
    AppGalleryApplication, StoreReferenceRequest, StoreReferenceView,
};

#[test]
fn strict_minimal_references_decode_for_all_channels() {
    let cases = [
        br#"{"storefront":"app-store","transactionId":"2000000123456789"}"#.as_slice(),
        br#"{"storefront":"appgallery","application":"harmonyos","purchaseOrderId":"opaque-order","purchaseToken":"opaque-token","productId":"com.superconnect.commercial.supporter6.v1"}"#.as_slice(),
        br#"{"storefront":"microsoft-store","offerToken":"superconnect-supporter-6-v1"}"#.as_slice(),
        br#"{"storefront":"approved-direct-checkout","checkoutSessionId":"checkout-session-1"}"#.as_slice(),
    ];
    for bytes in cases {
        StoreReferenceRequest::decode(bytes).unwrap();
    }

    let app_gallery = StoreReferenceRequest::decode(
        br#"{"storefront":"appgallery","application":"android","purchaseOrderId":"order","purchaseToken":"token","productId":"product"}"#,
    )
    .unwrap();
    match app_gallery.view() {
        StoreReferenceView::AppGallery {
            application,
            purchase_order_id,
            purchase_token,
            product_id,
        } => {
            assert_eq!(application, AppGalleryApplication::Android);
            assert_eq!(purchase_order_id, "order");
            assert_eq!(purchase_token, "token");
            assert_eq!(product_id, "product");
        }
        _ => panic!("wrong Store reference variant"),
    }
}

#[test]
fn account_price_grant_receipt_unknown_duplicate_and_oversize_fail_closed() {
    for bytes in [
        br#"{"storefront":"app-store","transactionId":"tx","account":"attacker"}"#.as_slice(),
        br#"{"storefront":"app-store","transactionId":"tx","priceMinor":600}"#.as_slice(),
        br#"{"storefront":"app-store","transactionId":"tx","runtimeGrant":"supporter"}"#.as_slice(),
        br#"{"storefront":"app-store","transactionId":"tx","receipt":"raw"}"#.as_slice(),
        br#"{"storefront":"app-store","transactionId":"a","transactionId":"b"}"#.as_slice(),
        br#"{"storefront":"appgallery","application":"ios","purchaseOrderId":"o","purchaseToken":"t","productId":"p"}"#
            .as_slice(),
        br#"{"storefront":"appgallery","application":"harmonyos","purchaseToken":"t","productId":"p"}"#
            .as_slice(),
        br#"{"storefront":"appgallery","application":"harmonyos","purchaseOrderId":"a","purchaseOrderId":"b","purchaseToken":"t","productId":"p"}"#
            .as_slice(),
        br#"{"storefront":"appgallery","application":"harmonyos","applicationId":"attacker-app-id","purchaseOrderId":"o","purchaseToken":"t","productId":"p"}"#
            .as_slice(),
        br#"{"storefront":"microsoft-store","storeIdKey":"","offerToken":"p"}"#.as_slice(),
        br#"{"storefront":"approved-direct-checkout","checkoutSessionId":"bad\nvalue"}"#.as_slice(),
    ] {
        assert!(StoreReferenceRequest::decode(bytes).is_err());
    }
    assert!(StoreReferenceRequest::decode(&vec![b'a'; 24 * 1024 + 1]).is_err());

    let oversized = format!(
        "{{\"storefront\":\"appgallery\",\"application\":\"harmonyos\",\"purchaseOrderId\":\"order\",\"purchaseToken\":\"{}\",\"productId\":\"product\"}}",
        "x".repeat(257)
    );
    assert!(StoreReferenceRequest::decode(oversized.as_bytes()).is_err());
}

#[test]
fn microsoft_store_id_key_is_forbidden_from_client_reference() {
    assert!(StoreReferenceRequest::decode(
        br#"{"storefront":"microsoft-store","storeIdKey":"attacker-key","offerToken":"superconnect-supporter-6-v1"}"#,
    )
    .is_err());
    let request = StoreReferenceRequest::decode(
        br#"{"storefront":"microsoft-store","offerToken":"superconnect-supporter-6-v1"}"#,
    )
    .unwrap();
    match request.view() {
        StoreReferenceView::MicrosoftStore { offer_token } => {
            assert_eq!(offer_token, "superconnect-supporter-6-v1")
        }
        _ => panic!("wrong Store reference variant"),
    }
}
