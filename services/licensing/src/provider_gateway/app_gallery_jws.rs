//! Current HarmonyOS IAP JWS verification: ES256 plus a pinned three-certificate x5c chain.

use crate::store_validation::StoreValidationError;
use base64::engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD};
use base64::Engine as _;
use p256::ecdsa::signature::Verifier as _;
use p256::ecdsa::{Signature, VerifyingKey};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use x509_parser::oid_registry::Oid;
use x509_parser::prelude::{FromDer, X509Certificate};
use x509_parser::time::ASN1Time;
use zeroize::Zeroizing;

pub(super) const MAX_COMPACT_JWS_BYTES: usize = 48 * 1024;
const MAX_PROTECTED_HEADER_BYTES: usize = 32 * 1024;
const MAX_PAYLOAD_BYTES: usize = 16 * 1024;
const MAX_CERTIFICATE_BYTES: usize = 8 * 1024;
const IAP_LEAF_EXTENSION_OID: &[u64] = &[1, 3, 6, 1, 4, 1, 2011, 2, 415, 1, 1];

#[derive(Clone)]
pub struct AppGalleryJwsTrustAnchor {
    root_certificate_der: Vec<u8>,
}

impl AppGalleryJwsTrustAnchor {
    /// Load the reviewed Huawei CBG Root CA G2 DER (the current public PEM is checked in under
    /// `commercial/trust`). The exact DER bytes are pinned; a root supplied only by an untrusted
    /// JWS header is never trusted.
    pub fn from_root_der(root_certificate_der: Vec<u8>) -> Result<Self, StoreValidationError> {
        if root_certificate_der.is_empty() || root_certificate_der.len() > MAX_CERTIFICATE_BYTES {
            return Err(StoreValidationError::Authority);
        }
        let root = parse_certificate(&root_certificate_der)?;
        reject_duplicate_extensions(&root)?;
        if root.subject() != root.issuer() || !is_ca(&root)? || !can_sign_certificates(&root)? {
            return Err(StoreValidationError::Authority);
        }
        root.verify_signature(None)
            .map_err(|_| StoreValidationError::Authority)?;
        Ok(Self {
            root_certificate_der,
        })
    }

    pub fn from_root_pem(root_certificate_pem: &[u8]) -> Result<Self, StoreValidationError> {
        let (remaining, pem) = x509_parser::pem::parse_x509_pem(root_certificate_pem)
            .map_err(|_| StoreValidationError::Authority)?;
        if !remaining.iter().all(u8::is_ascii_whitespace) || pem.label != "CERTIFICATE" {
            return Err(StoreValidationError::Authority);
        }
        Self::from_root_der(pem.contents)
    }

    pub fn root_der_sha256(&self) -> [u8; 32] {
        Sha256::digest(&self.root_certificate_der).into()
    }
}

pub(super) struct VerifiedAppGalleryJws {
    pub payload: Zeroizing<Vec<u8>>,
    pub digest: [u8; 32],
}

pub(super) fn verify_app_gallery_jws(
    compact: &str,
    trust_anchor: &AppGalleryJwsTrustAnchor,
    authenticated_time_unix_seconds: u64,
) -> Result<VerifiedAppGalleryJws, StoreValidationError> {
    if authenticated_time_unix_seconds == 0 || compact.len() > MAX_COMPACT_JWS_BYTES {
        return Err(StoreValidationError::Authority);
    }
    let mut segments = compact.split('.');
    let protected = segments.next().ok_or(StoreValidationError::Authority)?;
    let payload = segments.next().ok_or(StoreValidationError::Authority)?;
    let signature = segments.next().ok_or(StoreValidationError::Authority)?;
    if segments.next().is_some()
        || protected.is_empty()
        || payload.is_empty()
        || signature.is_empty()
    {
        return Err(StoreValidationError::Authority);
    }
    let protected_bytes = canonical_base64url(protected, MAX_PROTECTED_HEADER_BYTES)?;
    let header: JwsHeader =
        serde_json::from_slice(&protected_bytes).map_err(|_| StoreValidationError::Authority)?;
    if header.algorithm != "ES256" || header.token_type != "JWT" || header.x5c.len() != 3 {
        return Err(StoreValidationError::Authority);
    }
    let certificates = header
        .x5c
        .iter()
        .map(|value| canonical_certificate_base64(value))
        .collect::<Result<Vec<_>, _>>()?;
    let leaf_key =
        verify_certificate_chain(&certificates, trust_anchor, authenticated_time_unix_seconds)?;
    let signature_bytes = canonical_base64url(signature, 64)?;
    let signature =
        Signature::from_slice(&signature_bytes).map_err(|_| StoreValidationError::Authority)?;
    leaf_key
        .verify(format!("{protected}.{payload}").as_bytes(), &signature)
        .map_err(|_| StoreValidationError::Authority)?;
    let payload = Zeroizing::new(canonical_base64url(payload, MAX_PAYLOAD_BYTES)?);
    let digest = Sha256::digest(compact.as_bytes()).into();
    Ok(VerifiedAppGalleryJws { payload, digest })
}

#[derive(Deserialize)]
struct JwsHeader {
    #[serde(rename = "alg")]
    algorithm: String,
    #[serde(rename = "typ")]
    token_type: String,
    x5c: Vec<String>,
}

fn verify_certificate_chain(
    certificates: &[Vec<u8>],
    trust_anchor: &AppGalleryJwsTrustAnchor,
    authenticated_time_unix_seconds: u64,
) -> Result<VerifyingKey, StoreValidationError> {
    let [leaf_der, intermediate_der, root_der] = certificates else {
        return Err(StoreValidationError::Authority);
    };
    if root_der != &trust_anchor.root_certificate_der {
        return Err(StoreValidationError::Authority);
    }
    let leaf = parse_certificate(leaf_der)?;
    let intermediate = parse_certificate(intermediate_der)?;
    let root = parse_certificate(root_der)?;
    for certificate in [&leaf, &intermediate, &root] {
        reject_duplicate_extensions(certificate)?;
        verify_validity(certificate, authenticated_time_unix_seconds)?;
    }
    if root.subject() != root.issuer()
        || intermediate.issuer() != root.subject()
        || leaf.issuer() != intermediate.subject()
        || !is_ca(&root)?
        || !is_ca(&intermediate)?
        || !ca_path_allows(&root, 1)?
        || !ca_path_allows(&intermediate, 0)?
        || !can_sign_certificates(&root)?
        || !can_sign_certificates(&intermediate)?
        || !is_leaf(&leaf)?
    {
        return Err(StoreValidationError::Authority);
    }
    root.verify_signature(None)
        .map_err(|_| StoreValidationError::Authority)?;
    intermediate
        .verify_signature(Some(root.public_key()))
        .map_err(|_| StoreValidationError::Authority)?;
    leaf.verify_signature(Some(intermediate.public_key()))
        .map_err(|_| StoreValidationError::Authority)?;
    let required_oid =
        Oid::from(IAP_LEAF_EXTENSION_OID).map_err(|_| StoreValidationError::Authority)?;
    let required_extension = leaf
        .get_extension_unique(&required_oid)
        .map_err(|_| StoreValidationError::Authority)?
        .ok_or(StoreValidationError::Authority)?;
    if required_extension.critical {
        return Err(StoreValidationError::Authority);
    }
    VerifyingKey::from_sec1_bytes(leaf.public_key().subject_public_key.data.as_ref())
        .map_err(|_| StoreValidationError::Authority)
}

fn parse_certificate(bytes: &[u8]) -> Result<X509Certificate<'_>, StoreValidationError> {
    let (remaining, certificate) =
        X509Certificate::from_der(bytes).map_err(|_| StoreValidationError::Authority)?;
    if !remaining.is_empty() || certificate.as_raw() != bytes {
        return Err(StoreValidationError::Authority);
    }
    Ok(certificate)
}

fn reject_duplicate_extensions(
    certificate: &X509Certificate<'_>,
) -> Result<(), StoreValidationError> {
    certificate
        .extensions_map()
        .map(|_| ())
        .map_err(|_| StoreValidationError::Authority)
}

fn verify_validity(
    certificate: &X509Certificate<'_>,
    authenticated_time_unix_seconds: u64,
) -> Result<(), StoreValidationError> {
    let timestamp =
        i64::try_from(authenticated_time_unix_seconds).map_err(|_| StoreValidationError::Time)?;
    let time = ASN1Time::from_timestamp(timestamp).map_err(|_| StoreValidationError::Time)?;
    if certificate.validity().is_valid_at(time) {
        Ok(())
    } else {
        Err(StoreValidationError::Time)
    }
}

fn is_ca(certificate: &X509Certificate<'_>) -> Result<bool, StoreValidationError> {
    certificate
        .basic_constraints()
        .map_err(|_| StoreValidationError::Authority)
        .map(|value| value.is_some_and(|constraint| constraint.value.ca))
}

fn can_sign_certificates(certificate: &X509Certificate<'_>) -> Result<bool, StoreValidationError> {
    certificate
        .key_usage()
        .map_err(|_| StoreValidationError::Authority)
        .map(|value| value.is_some_and(|usage| usage.value.key_cert_sign()))
}

fn ca_path_allows(
    certificate: &X509Certificate<'_>,
    subordinate_ca_count: u32,
) -> Result<bool, StoreValidationError> {
    certificate
        .basic_constraints()
        .map_err(|_| StoreValidationError::Authority)
        .map(|value| {
            value.is_some_and(|constraint| {
                constraint.value.ca
                    && constraint
                        .value
                        .path_len_constraint
                        .is_none_or(|limit| limit >= subordinate_ca_count)
            })
        })
}

fn is_leaf(certificate: &X509Certificate<'_>) -> Result<bool, StoreValidationError> {
    let not_ca = certificate
        .basic_constraints()
        .map_err(|_| StoreValidationError::Authority)?
        .is_none_or(|constraint| !constraint.value.ca);
    let digital_signature = certificate
        .key_usage()
        .map_err(|_| StoreValidationError::Authority)?
        .is_some_and(|usage| usage.value.digital_signature() && !usage.value.key_cert_sign());
    Ok(not_ca && digital_signature)
}

fn canonical_certificate_base64(value: &str) -> Result<Vec<u8>, StoreValidationError> {
    if value.is_empty() || value.chars().any(char::is_whitespace) {
        return Err(StoreValidationError::Authority);
    }
    let decoded = STANDARD
        .decode(value)
        .map_err(|_| StoreValidationError::Authority)?;
    if decoded.is_empty()
        || decoded.len() > MAX_CERTIFICATE_BYTES
        || STANDARD.encode(&decoded) != value
    {
        return Err(StoreValidationError::Authority);
    }
    Ok(decoded)
}

fn canonical_base64url(value: &str, maximum: usize) -> Result<Vec<u8>, StoreValidationError> {
    if value.is_empty()
        || value.contains('=')
        || !value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-' || byte == b'_')
    {
        return Err(StoreValidationError::Authority);
    }
    let decoded = URL_SAFE_NO_PAD
        .decode(value)
        .map_err(|_| StoreValidationError::Authority)?;
    if decoded.len() > maximum || URL_SAFE_NO_PAD.encode(&decoded) != value {
        return Err(StoreValidationError::Authority);
    }
    Ok(decoded)
}
