use axum::http::{header, HeaderMap, HeaderValue};
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine as _;
use rand_chacha::rand_core::SeedableRng;
use rand_chacha::ChaCha20Rng;
use rsa::pkcs1v15::SigningKey;
use rsa::signature::{SignatureEncoding, Signer};
use rsa::traits::PublicKeyParts;
use rsa::RsaPrivateKey;
use serde_json::json;
use sha2::Sha256;
use superconnect_license_service_domain::{
    AccountAuthenticationError, AccountSessionAuthenticator, ClockError,
    HuaweiAccountIdTokenAuthenticator, HuaweiAccountJwks, UnixClock,
};

const NOW: u64 = 2_000_000_000;
const CLIENT_ID: &str = "123456789";
const KID: &str = "fixture-rs256-key";

#[derive(Clone, Copy)]
struct Clock(u64);

impl UnixClock for Clock {
    fn now_unix_seconds(&self) -> Result<u64, ClockError> {
        Ok(self.0)
    }
}

#[test]
fn valid_huawei_id_token_authenticates_only_exact_bearer_header() {
    let private = private_key(0x31);
    let jwks = HuaweiAccountJwks::from_json(&jwks_json(&private), NOW - 10).unwrap();
    let authenticator =
        HuaweiAccountIdTokenAuthenticator::new(CLIENT_ID.to_owned(), jwks, Clock(NOW)).unwrap();
    let token = token(
        &private,
        KID,
        json!({
            "iss": "https://accounts.huawei.com",
            "aud": CLIENT_ID,
            "azp": CLIENT_ID,
            "sub": "huawei-subject-1",
            "iat": NOW - 30,
            "exp": NOW + 3600,
            "profile": {"ignored": true}
        }),
    );
    let principal = authenticator.authenticate(&headers(&token)).unwrap();
    assert_eq!("huawei-subject-1", principal.subject().as_str());
    assert_eq!(NOW - 30, principal.session_issued_at_unix_seconds());

    assert_eq!(
        AccountAuthenticationError::Missing,
        authenticator.authenticate(&HeaderMap::new()).unwrap_err()
    );
    for invalid in [token.as_str(), &format!("bearer {token}"), "Bearer "] {
        let mut headers = HeaderMap::new();
        headers.insert(
            header::AUTHORIZATION,
            HeaderValue::from_str(invalid).unwrap(),
        );
        assert_eq!(
            AccountAuthenticationError::Rejected,
            authenticator.authenticate(&headers).unwrap_err()
        );
    }
}

#[test]
fn signature_claim_key_and_jwks_failures_are_closed() {
    let private = private_key(0x42);
    let jwks_bytes = jwks_json(&private);
    let jwks = HuaweiAccountJwks::from_json(&jwks_bytes, NOW - 10).unwrap();
    let authenticator =
        HuaweiAccountIdTokenAuthenticator::new(CLIENT_ID.to_owned(), jwks.clone(), Clock(NOW))
            .unwrap();
    for claims in [
        json!({"iss":"https://attacker.invalid","aud":CLIENT_ID,"sub":"subject","iat":NOW-1,"exp":NOW+60}),
        json!({"iss":"https://accounts.huawei.com","aud":"wrong","sub":"subject","iat":NOW-1,"exp":NOW+60}),
        json!({"iss":"https://accounts.huawei.com","aud":CLIENT_ID,"sub":"subject","iat":NOW-1,"exp":NOW-1}),
        json!({"iss":"https://accounts.huawei.com","aud":CLIENT_ID,"sub":"subject","iat":NOW+301,"exp":NOW+3600}),
    ] {
        let value = token(&private, KID, claims);
        assert_eq!(
            AccountAuthenticationError::Rejected,
            authenticator.authenticate(&headers(&value)).unwrap_err()
        );
    }

    let unknown_kid = token(
        &private,
        "unknown",
        json!({"iss":"https://accounts.huawei.com","aud":CLIENT_ID,"sub":"subject","iat":NOW-1,"exp":NOW+60}),
    );
    assert_eq!(
        AccountAuthenticationError::Rejected,
        authenticator
            .authenticate(&headers(&unknown_kid))
            .unwrap_err()
    );
    let mut tampered = valid_token(&private);
    let last = tampered.pop().unwrap();
    tampered.push(if last == 'A' { 'B' } else { 'A' });
    assert_eq!(
        AccountAuthenticationError::Rejected,
        authenticator.authenticate(&headers(&tampered)).unwrap_err()
    );
    let duplicate_audience = token_bytes(
        &private,
        KID,
        format!(
            "{{\"iss\":\"https://accounts.huawei.com\",\"aud\":\"{CLIENT_ID}\",\"aud\":\"{CLIENT_ID}\",\"sub\":\"subject\",\"iat\":{},\"exp\":{}}}",
            NOW - 1,
            NOW + 60
        )
        .as_bytes(),
    );
    assert_eq!(
        AccountAuthenticationError::Rejected,
        authenticator
            .authenticate(&headers(&duplicate_audience))
            .unwrap_err()
    );
    assert!(HuaweiAccountJwks::from_json(br#"{"keys":[]}"#, NOW).is_err());
    assert!(jwks.replace_json(&jwks_bytes, NOW - 11).is_err());

    let stale = HuaweiAccountJwks::from_json(&jwks_bytes, NOW - 172_801).unwrap();
    let stale_authenticator =
        HuaweiAccountIdTokenAuthenticator::new(CLIENT_ID.to_owned(), stale, Clock(NOW)).unwrap();
    let valid = token(
        &private,
        KID,
        json!({"iss":"https://accounts.huawei.com","aud":CLIENT_ID,"sub":"subject","iat":NOW-1,"exp":NOW+60}),
    );
    assert_eq!(
        AccountAuthenticationError::Unavailable,
        stale_authenticator
            .authenticate(&headers(&valid))
            .unwrap_err()
    );
}

fn private_key(seed: u8) -> RsaPrivateKey {
    let mut rng = ChaCha20Rng::from_seed([seed; 32]);
    RsaPrivateKey::new(&mut rng, 2048).unwrap()
}

fn jwks_json(private: &RsaPrivateKey) -> Vec<u8> {
    let public = private.to_public_key();
    serde_json::to_vec(&json!({
        "keys": [{
            "kty": "RSA",
            "use": "sig",
            "alg": "RS256",
            "kid": KID,
            "n": URL_SAFE_NO_PAD.encode(public.n().to_bytes_be()),
            "e": URL_SAFE_NO_PAD.encode(public.e().to_bytes_be())
        }]
    }))
    .unwrap()
}

fn token(private: &RsaPrivateKey, kid: &str, claims: serde_json::Value) -> String {
    token_bytes(private, kid, &serde_json::to_vec(&claims).unwrap())
}

fn token_bytes(private: &RsaPrivateKey, kid: &str, claims: &[u8]) -> String {
    let header = URL_SAFE_NO_PAD
        .encode(serde_json::to_vec(&json!({"alg":"RS256","typ":"JWT","kid":kid})).unwrap());
    let payload = URL_SAFE_NO_PAD.encode(claims);
    let signing_input = format!("{header}.{payload}");
    let signature = SigningKey::<Sha256>::new(private.clone()).sign(signing_input.as_bytes());
    format!(
        "{signing_input}.{}",
        URL_SAFE_NO_PAD.encode(signature.to_bytes())
    )
}

fn valid_token(private: &RsaPrivateKey) -> String {
    token(
        private,
        KID,
        json!({"iss":"https://accounts.huawei.com","aud":CLIENT_ID,"sub":"subject","iat":NOW-1,"exp":NOW+60}),
    )
}

fn headers(token: &str) -> HeaderMap {
    let mut headers = HeaderMap::new();
    headers.insert(
        header::AUTHORIZATION,
        HeaderValue::from_str(&format!("Bearer {token}")).unwrap(),
    );
    headers
}
