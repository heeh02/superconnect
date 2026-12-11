use crate::claims::{
    valid_identifier, Claims, Grant, Header, Validity, MAX_FUTURE_SKEW_SECONDS,
    MAX_OFFLINE_GRACE_SECONDS,
};
use crate::strict_json;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine as _;
use p256::ecdsa::signature::Verifier as _;
use p256::ecdsa::{Signature, VerifyingKey};

const MAX_TOKEN_BYTES: usize = 4096;
const MAX_HEADER_BYTES: usize = 512;
const MAX_CLAIMS_BYTES: usize = 2048;

#[derive(Clone, Copy)]
pub struct VerifyInput<'a> {
    pub token: &'a [u8],
    pub public_key_sec1: &'a [u8],
    pub expected_issuer: &'a str,
    pub expected_audience: &'a str,
    pub device_key_thumbprint: &'a [u8; 32],
    pub wall_clock_unix_seconds: u64,
    pub last_trusted_server_unix_seconds: u64,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct VerifiedGrant {
    pub grant: Grant,
    pub validity: Validity,
    pub issued_at: u64,
    pub expires_at: u64,
    pub offline_grace_until: u64,
    pub grant_version: u64,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
#[repr(u32)]
pub enum VerifyError {
    TokenLength = 1,
    TokenFormat = 2,
    Base64 = 3,
    Json = 4,
    Header = 5,
    PublicKey = 6,
    Signature = 7,
    Issuer = 8,
    Audience = 9,
    DeviceBinding = 10,
    Temporal = 11,
    Expired = 12,
    Grant = 13,
    Claim = 14,
}

fn decode_segment(segment: &[u8], maximum: usize) -> Result<Vec<u8>, VerifyError> {
    if segment.is_empty() || segment.contains(&b'=') {
        return Err(VerifyError::Base64);
    }
    let decoded = URL_SAFE_NO_PAD
        .decode(segment)
        .map_err(|_| VerifyError::Base64)?;
    if decoded.len() > maximum {
        return Err(VerifyError::TokenLength);
    }
    Ok(decoded)
}

pub fn verify(input: VerifyInput<'_>) -> Result<VerifiedGrant, VerifyError> {
    if input.token.is_empty() || input.token.len() > MAX_TOKEN_BYTES {
        return Err(VerifyError::TokenLength);
    }
    if !valid_identifier(input.expected_issuer, 256)
        || !valid_identifier(input.expected_audience, 128)
    {
        return Err(VerifyError::Claim);
    }

    let mut segments = input.token.split(|byte| *byte == b'.');
    let protected = segments.next().ok_or(VerifyError::TokenFormat)?;
    let payload = segments.next().ok_or(VerifyError::TokenFormat)?;
    let signature = segments.next().ok_or(VerifyError::TokenFormat)?;
    if segments.next().is_some()
        || protected.is_empty()
        || payload.is_empty()
        || signature.is_empty()
    {
        return Err(VerifyError::TokenFormat);
    }

    let protected_json = decode_segment(protected, MAX_HEADER_BYTES)?;
    let payload_json = decode_segment(payload, MAX_CLAIMS_BYTES)?;
    let signature_bytes = decode_segment(signature, 64)?;
    if signature_bytes.len() != 64 {
        return Err(VerifyError::Signature);
    }
    let header: Header = strict_json::parse(&protected_json).map_err(|_| VerifyError::Json)?;
    if header.alg != "ES256" || header.typ != "SC-LICENSE-v1" || !valid_identifier(&header.kid, 128)
    {
        return Err(VerifyError::Header);
    }

    let key =
        VerifyingKey::from_sec1_bytes(input.public_key_sec1).map_err(|_| VerifyError::PublicKey)?;
    let signature = Signature::from_slice(&signature_bytes).map_err(|_| VerifyError::Signature)?;
    let signing_input_length = protected
        .len()
        .checked_add(1)
        .and_then(|value| value.checked_add(payload.len()))
        .ok_or(VerifyError::TokenLength)?;
    let mut signing_input = Vec::with_capacity(signing_input_length);
    signing_input.extend_from_slice(protected);
    signing_input.push(b'.');
    signing_input.extend_from_slice(payload);
    key.verify(&signing_input, &signature)
        .map_err(|_| VerifyError::Signature)?;

    let claims: Claims = strict_json::parse(&payload_json).map_err(|_| VerifyError::Json)?;
    if claims.iss != input.expected_issuer {
        return Err(VerifyError::Issuer);
    }
    if claims.aud != input.expected_audience {
        return Err(VerifyError::Audience);
    }
    if !valid_identifier(&claims.sub, 256) || !valid_identifier(&claims.jti, 128) || claims.ver == 0
    {
        return Err(VerifyError::Claim);
    }

    let claim_thumbprint = URL_SAFE_NO_PAD
        .decode(claims.cnf.as_bytes())
        .map_err(|_| VerifyError::DeviceBinding)?;
    if claim_thumbprint.as_slice() != input.device_key_thumbprint {
        return Err(VerifyError::DeviceBinding);
    }

    if claims.iat > claims.exp
        || claims.exp > claims.grace_until
        || claims.grace_until.saturating_sub(claims.exp) > MAX_OFFLINE_GRACE_SECONDS
    {
        return Err(VerifyError::Temporal);
    }
    let effective_now = input
        .wall_clock_unix_seconds
        .max(input.last_trusted_server_unix_seconds);
    if claims.iat > effective_now.saturating_add(MAX_FUTURE_SKEW_SECONDS) {
        return Err(VerifyError::Temporal);
    }
    if effective_now > claims.grace_until {
        return Err(VerifyError::Expired);
    }
    let validity = if effective_now <= claims.exp {
        Validity::Online
    } else {
        Validity::OfflineGrace
    };
    let grant = match claims.grant.as_str() {
        "supporter" => Grant::Supporter,
        "all-device" => Grant::AllDevice,
        _ => return Err(VerifyError::Grant),
    };

    Ok(VerifiedGrant {
        grant,
        validity,
        issued_at: claims.iat,
        expires_at: claims.exp,
        offline_grace_until: claims.grace_until,
        grant_version: claims.ver,
    })
}
