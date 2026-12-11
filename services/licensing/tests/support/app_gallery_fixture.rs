use base64::engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD};
use base64::Engine as _;
use p256::ecdsa::signature::Signer as _;
use p256::ecdsa::{Signature, SigningKey};
use p256::pkcs8::DecodePrivateKey;
use rcgen::{
    BasicConstraints, CertificateParams, CustomExtension, DnType, IsCa, Issuer, KeyPair,
    KeyUsagePurpose,
};
use serde_json::json;

const LEAF_OID: &[u64] = &[1, 3, 6, 1, 4, 1, 2011, 2, 415, 1, 1];

pub struct CertificateFixture {
    pub root_der: Vec<u8>,
    x5c: Vec<String>,
    signing_key: SigningKey,
}

pub fn certificate_fixture(include_leaf_oid: bool, critical_leaf_oid: bool) -> CertificateFixture {
    let mut root_params = CertificateParams::new(Vec::<String>::new()).unwrap();
    root_params
        .distinguished_name
        .push(DnType::CommonName, "Fixture Root");
    root_params.is_ca = IsCa::Ca(BasicConstraints::Unconstrained);
    root_params.key_usages = vec![KeyUsagePurpose::KeyCertSign, KeyUsagePurpose::CrlSign];
    let root_key = KeyPair::generate().unwrap();
    let root_certificate = root_params.self_signed(&root_key).unwrap();
    let root_issuer = Issuer::new(root_params, root_key);

    let mut intermediate_params = CertificateParams::new(Vec::<String>::new()).unwrap();
    intermediate_params
        .distinguished_name
        .push(DnType::CommonName, "Fixture Intermediate");
    intermediate_params.is_ca = IsCa::Ca(BasicConstraints::Constrained(0));
    intermediate_params.key_usages = vec![KeyUsagePurpose::KeyCertSign, KeyUsagePurpose::CrlSign];
    let intermediate_key = KeyPair::generate().unwrap();
    let intermediate_certificate = intermediate_params
        .signed_by(&intermediate_key, &root_issuer)
        .unwrap();
    let intermediate_issuer = Issuer::new(intermediate_params, intermediate_key);

    let mut leaf_params = CertificateParams::new(Vec::<String>::new()).unwrap();
    leaf_params
        .distinguished_name
        .push(DnType::CommonName, "Fixture IAP Leaf");
    leaf_params.key_usages = vec![KeyUsagePurpose::DigitalSignature];
    if include_leaf_oid {
        let mut extension = CustomExtension::from_oid_content(LEAF_OID, vec![0x05, 0x00]);
        extension.set_criticality(critical_leaf_oid);
        leaf_params.custom_extensions.push(extension);
    }
    let leaf_key = KeyPair::generate().unwrap();
    let leaf_private_key = leaf_key.serialize_der();
    let leaf_certificate = leaf_params
        .signed_by(&leaf_key, &intermediate_issuer)
        .unwrap();
    let secret = p256::SecretKey::from_pkcs8_der(&leaf_private_key).unwrap();
    let signing_key = SigningKey::from(secret);

    CertificateFixture {
        root_der: root_certificate.der().to_vec(),
        x5c: vec![
            STANDARD.encode(leaf_certificate.der()),
            STANDARD.encode(intermediate_certificate.der()),
            STANDARD.encode(root_certificate.der()),
        ],
        signing_key,
    }
}

pub fn sign_raw(
    fixture: &CertificateFixture,
    payload: &[u8],
    algorithm: &str,
    token_type: &str,
) -> String {
    let header = json!({"alg":algorithm, "typ":token_type, "x5c":fixture.x5c});
    let protected = URL_SAFE_NO_PAD.encode(serde_json::to_vec(&header).unwrap());
    let payload = URL_SAFE_NO_PAD.encode(payload);
    let signing_input = format!("{protected}.{payload}");
    let signature: Signature = fixture.signing_key.sign(signing_input.as_bytes());
    format!(
        "{signing_input}.{}",
        URL_SAFE_NO_PAD.encode(signature.to_bytes())
    )
}
