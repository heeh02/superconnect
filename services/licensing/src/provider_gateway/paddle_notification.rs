//! Paddle notification signature verification and typed reconciliation triggers.

use super::paddle::valid_paddle_id;
use hmac::{Hmac, Mac};
use serde::Deserialize;
use sha2::Sha256;
use time::{format_description::well_known::Rfc3339, OffsetDateTime};
use zeroize::{Zeroize, Zeroizing};

const MAX_SECRET_BYTES: usize = 512;
const MAX_EVENT_ID_BYTES: usize = 64;
const MAX_TRANSACTION_ID_BYTES: usize = 64;
const MAX_SIGNATURES: usize = 4;
const TIMESTAMP_TOLERANCE_SECONDS: u64 = 5 * 60;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum PaddleNotificationError {
    Rejected,
}

pub struct PaddleNotificationSecret(Zeroizing<Vec<u8>>);

impl PaddleNotificationSecret {
    pub fn new(value: String) -> Result<Self, PaddleNotificationError> {
        if value.is_empty()
            || value.len() > MAX_SECRET_BYTES
            || !value.is_ascii()
            || !value.bytes().all(|byte| byte.is_ascii_graphic())
        {
            return Err(PaddleNotificationError::Rejected);
        }
        Ok(Self(Zeroizing::new(value.into_bytes())))
    }
}

pub struct PaddleNotificationVerifier {
    secret: PaddleNotificationSecret,
}

impl PaddleNotificationVerifier {
    pub fn new(secret: PaddleNotificationSecret) -> Self {
        Self { secret }
    }

    pub fn verify(
        &self,
        signature_header: &str,
        body: &[u8],
        now_unix_seconds: u64,
    ) -> Result<PaddleNotificationTrigger, PaddleNotificationError> {
        let (timestamp, signatures) = parse_signature_header(signature_header)?;
        if now_unix_seconds == 0
            || now_unix_seconds.abs_diff(timestamp) > TIMESTAMP_TOLERANCE_SECONDS
        {
            return Err(PaddleNotificationError::Rejected);
        }
        let timestamp_text = timestamp.to_string();
        let signature_valid = signatures.iter().any(|signature| {
            let Ok(mut mac) = Hmac::<Sha256>::new_from_slice(&self.secret.0) else {
                return false;
            };
            mac.update(timestamp_text.as_bytes());
            mac.update(b":");
            mac.update(body);
            mac.verify_slice(signature).is_ok()
        });
        if !signature_valid {
            return Err(PaddleNotificationError::Rejected);
        }
        decode_trigger(body)
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct PaddleNotificationTrigger {
    event_id: String,
    transaction_id: String,
    adjustment_id: Option<String>,
    occurred_at_sequence: u64,
    required_provider_sequence: u64,
}

impl PaddleNotificationTrigger {
    pub fn event_id(&self) -> &str {
        &self.event_id
    }

    pub fn transaction_id(&self) -> &str {
        &self.transaction_id
    }

    pub fn occurred_at_sequence(&self) -> u64 {
        self.occurred_at_sequence
    }

    pub fn adjustment_id(&self) -> Option<&str> {
        self.adjustment_id.as_deref()
    }

    pub fn required_provider_sequence(&self) -> u64 {
        self.required_provider_sequence
    }
}

impl Drop for PaddleNotificationTrigger {
    fn drop(&mut self) {
        self.event_id.zeroize();
        self.transaction_id.zeroize();
        if let Some(value) = self.adjustment_id.as_mut() {
            value.zeroize();
        }
    }
}

#[derive(Deserialize)]
struct NotificationEnvelope {
    event_id: String,
    event_type: String,
    occurred_at: String,
    data: NotificationData,
}

#[derive(Deserialize)]
struct NotificationData {
    id: String,
    transaction_id: Option<String>,
    updated_at: String,
}

impl Drop for NotificationData {
    fn drop(&mut self) {
        self.id.zeroize();
        if let Some(value) = self.transaction_id.as_mut() {
            value.zeroize();
        }
        self.updated_at.zeroize();
    }
}

fn decode_trigger(body: &[u8]) -> Result<PaddleNotificationTrigger, PaddleNotificationError> {
    let mut envelope: NotificationEnvelope =
        serde_json::from_slice(body).map_err(|_| PaddleNotificationError::Rejected)?;
    if !valid_paddle_id(&envelope.event_id, "evt_", MAX_EVENT_ID_BYTES) {
        return Err(PaddleNotificationError::Rejected);
    }
    let (transaction_id, adjustment_id) = match envelope.event_type.as_str() {
        "transaction.completed" => {
            if envelope.data.transaction_id.is_some()
                || !valid_paddle_id(&envelope.data.id, "txn_", MAX_TRANSACTION_ID_BYTES)
            {
                return Err(PaddleNotificationError::Rejected);
            }
            (envelope.data.id.clone(), None)
        }
        "adjustment.created" | "adjustment.updated" => {
            if !valid_paddle_id(&envelope.data.id, "adj_", MAX_TRANSACTION_ID_BYTES) {
                return Err(PaddleNotificationError::Rejected);
            }
            let transaction_id = envelope
                .data
                .transaction_id
                .as_deref()
                .filter(|value| valid_paddle_id(value, "txn_", MAX_TRANSACTION_ID_BYTES))
                .ok_or(PaddleNotificationError::Rejected)?
                .to_owned();
            (transaction_id, Some(envelope.data.id.clone()))
        }
        _ => return Err(PaddleNotificationError::Rejected),
    };
    let occurred_at_sequence = parse_sequence(&envelope.occurred_at)?;
    let required_provider_sequence = parse_sequence(&envelope.data.updated_at)?;
    envelope.event_type.zeroize();
    envelope.occurred_at.zeroize();
    Ok(PaddleNotificationTrigger {
        event_id: std::mem::take(&mut envelope.event_id),
        transaction_id,
        adjustment_id,
        occurred_at_sequence,
        required_provider_sequence,
    })
}

fn parse_sequence(value: &str) -> Result<u64, PaddleNotificationError> {
    let parsed =
        OffsetDateTime::parse(value, &Rfc3339).map_err(|_| PaddleNotificationError::Rejected)?;
    u64::try_from(parsed.unix_timestamp())
        .ok()
        .and_then(|seconds| seconds.checked_mul(1_000_000_000))
        .and_then(|value| value.checked_add(u64::from(parsed.nanosecond())))
        .filter(|value| *value > 0)
        .ok_or(PaddleNotificationError::Rejected)
}

fn parse_signature_header(value: &str) -> Result<(u64, Vec<[u8; 32]>), PaddleNotificationError> {
    let mut timestamp = None;
    let mut signatures = Vec::new();
    for component in value.split(';') {
        let (name, value) = component
            .split_once('=')
            .ok_or(PaddleNotificationError::Rejected)?;
        match name {
            "ts" if timestamp.is_none() => {
                timestamp = Some(
                    value
                        .parse::<u64>()
                        .ok()
                        .filter(|value| *value > 0)
                        .ok_or(PaddleNotificationError::Rejected)?,
                );
            }
            "h1" if signatures.len() < MAX_SIGNATURES => signatures.push(decode_hex(value)?),
            _ => return Err(PaddleNotificationError::Rejected),
        }
    }
    let timestamp = timestamp.ok_or(PaddleNotificationError::Rejected)?;
    if signatures.is_empty() {
        return Err(PaddleNotificationError::Rejected);
    }
    Ok((timestamp, signatures))
}

fn decode_hex(value: &str) -> Result<[u8; 32], PaddleNotificationError> {
    if value.len() != 64 || !value.bytes().all(|byte| byte.is_ascii_hexdigit()) {
        return Err(PaddleNotificationError::Rejected);
    }
    let mut result = [0_u8; 32];
    for (index, output) in result.iter_mut().enumerate() {
        *output = u8::from_str_radix(&value[index * 2..index * 2 + 2], 16)
            .map_err(|_| PaddleNotificationError::Rejected)?;
    }
    Ok(result)
}
