use super::{
    AppGalleryNotificationQueueError, AppGalleryNotificationQueueKey,
    AppGalleryNotificationQueueKeyring, CONTRACT,
};
use crate::provider_gateway::app_gallery_notification::{
    AppGalleryOrderRefreshTrigger, PersistedAppGalleryOrderRefreshTrigger,
};
use crate::store_validation::AppGalleryApplication;
use aes_gcm::{
    aead::{array::Array, AeadInOut, KeyInit},
    Aes256Gcm,
};
use serde::{Deserialize, Serialize};
use zeroize::{Zeroize, Zeroizing};

const NONCE_BYTES: usize = 12;
const TAG_BYTES: usize = 16;
const MAX_PLAINTEXT_BYTES: usize = 4096;

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct TriggerWire {
    application: String,
    notification_request_id: String,
    notification_type: String,
    notification_subtype: Option<String>,
    purchase_order_id: String,
    purchase_token: String,
    signed_time_millis: u64,
}

impl TriggerWire {
    fn from_trigger(trigger: &AppGalleryOrderRefreshTrigger) -> Self {
        Self {
            application: match trigger.application() {
                AppGalleryApplication::Android => "android",
                AppGalleryApplication::HarmonyOs => "harmonyos",
            }
            .to_owned(),
            notification_request_id: trigger.notification_request_id().to_owned(),
            notification_type: trigger.notification_type().to_owned(),
            notification_subtype: trigger.notification_subtype().map(str::to_owned),
            purchase_order_id: trigger.purchase_order_id().to_owned(),
            purchase_token: trigger.purchase_token().to_owned(),
            signed_time_millis: trigger.signed_time_millis(),
        }
    }
}

impl Drop for TriggerWire {
    fn drop(&mut self) {
        self.application.zeroize();
        self.notification_request_id.zeroize();
        self.notification_type.zeroize();
        if let Some(value) = self.notification_subtype.as_mut() {
            value.zeroize();
        }
        self.purchase_order_id.zeroize();
        self.purchase_token.zeroize();
    }
}

pub(super) fn encode_trigger(
    trigger: &AppGalleryOrderRefreshTrigger,
) -> Result<Zeroizing<Vec<u8>>, AppGalleryNotificationQueueError> {
    let plaintext = Zeroizing::new(
        serde_json::to_vec(&TriggerWire::from_trigger(trigger))
            .map_err(|_| AppGalleryNotificationQueueError::Input)?,
    );
    if plaintext.is_empty() || plaintext.len() > MAX_PLAINTEXT_BYTES {
        return Err(AppGalleryNotificationQueueError::Input);
    }
    Ok(plaintext)
}

pub(super) struct EncryptedQueueRow<'a> {
    pub key_id: &'a str,
    pub request_id: &'a str,
    pub digest: &'a [u8],
    pub signed_time_millis: i64,
    pub nonce: &'a [u8],
    pub ciphertext: &'a mut [u8],
    pub tag: &'a [u8],
}

pub(super) fn decode_row(
    keyring: &AppGalleryNotificationQueueKeyring,
    row: EncryptedQueueRow<'_>,
) -> Result<AppGalleryOrderRefreshTrigger, AppGalleryNotificationQueueError> {
    let EncryptedQueueRow {
        key_id,
        request_id,
        digest,
        signed_time_millis,
        nonce,
        ciphertext,
        tag,
    } = row;
    let digest: [u8; 32] = digest
        .try_into()
        .map_err(|_| AppGalleryNotificationQueueError::Corrupt)?;
    let nonce: [u8; NONCE_BYTES] = nonce
        .try_into()
        .map_err(|_| AppGalleryNotificationQueueError::Corrupt)?;
    let tag: [u8; TAG_BYTES] = tag
        .try_into()
        .map_err(|_| AppGalleryNotificationQueueError::Corrupt)?;
    let signed_time =
        u64::try_from(signed_time_millis).map_err(|_| AppGalleryNotificationQueueError::Corrupt)?;
    let key = keyring
        .find(key_id)
        .ok_or(AppGalleryNotificationQueueError::Unavailable)?;
    let aad = aad(key_id, request_id, &digest, signed_time)?;
    decrypt(key, &nonce, &aad, &mut *ciphertext, &tag)?;
    let mut wire: TriggerWire = serde_json::from_slice(ciphertext)
        .map_err(|_| AppGalleryNotificationQueueError::Corrupt)?;
    if wire.notification_request_id != request_id || wire.signed_time_millis != signed_time {
        return Err(AppGalleryNotificationQueueError::Corrupt);
    }
    let application = match wire.application.as_str() {
        "android" => AppGalleryApplication::Android,
        "harmonyos" => AppGalleryApplication::HarmonyOs,
        _ => return Err(AppGalleryNotificationQueueError::Corrupt),
    };
    AppGalleryOrderRefreshTrigger::from_persisted(PersistedAppGalleryOrderRefreshTrigger {
        application,
        notification_request_id: std::mem::take(&mut wire.notification_request_id),
        notification_type: std::mem::take(&mut wire.notification_type),
        notification_subtype: wire.notification_subtype.take(),
        purchase_order_id: std::mem::take(&mut wire.purchase_order_id),
        purchase_token: std::mem::take(&mut wire.purchase_token),
        signed_time_millis: wire.signed_time_millis,
        authority_jws_sha256: digest,
    })
    .map_err(|_| AppGalleryNotificationQueueError::Corrupt)
}

pub(super) fn encrypt(
    key: &AppGalleryNotificationQueueKey,
    nonce: &[u8; NONCE_BYTES],
    aad: &[u8],
    plaintext: &mut [u8],
) -> Result<[u8; TAG_BYTES], AppGalleryNotificationQueueError> {
    let mut key_copy = Array(key.bytes);
    let cipher = Aes256Gcm::new(&key_copy);
    key_copy.as_mut_slice().zeroize();
    let tag = cipher
        .encrypt_inout_detached(&Array(*nonce), aad, plaintext.into())
        .map_err(|_| AppGalleryNotificationQueueError::Unavailable)?;
    Ok(tag.into())
}

fn decrypt(
    key: &AppGalleryNotificationQueueKey,
    nonce: &[u8; NONCE_BYTES],
    aad: &[u8],
    ciphertext: &mut [u8],
    tag: &[u8; TAG_BYTES],
) -> Result<(), AppGalleryNotificationQueueError> {
    let mut key_copy = Array(key.bytes);
    let cipher = Aes256Gcm::new(&key_copy);
    key_copy.as_mut_slice().zeroize();
    cipher
        .decrypt_inout_detached(&Array(*nonce), aad, ciphertext.into(), &Array(*tag))
        .map_err(|_| AppGalleryNotificationQueueError::Corrupt)
}

pub(super) fn aad(
    key_id: &str,
    request_id: &str,
    digest: &[u8; 32],
    signed_time_millis: u64,
) -> Result<Zeroizing<Vec<u8>>, AppGalleryNotificationQueueError> {
    let key_id_length =
        u16::try_from(key_id.len()).map_err(|_| AppGalleryNotificationQueueError::Input)?;
    let id_length =
        u16::try_from(request_id.len()).map_err(|_| AppGalleryNotificationQueueError::Input)?;
    let mut output = Zeroizing::new(Vec::with_capacity(
        CONTRACT.len() + 4 + key_id.len() + request_id.len() + digest.len() + 8,
    ));
    output.extend_from_slice(CONTRACT.as_bytes());
    output.extend_from_slice(&key_id_length.to_be_bytes());
    output.extend_from_slice(key_id.as_bytes());
    output.extend_from_slice(&id_length.to_be_bytes());
    output.extend_from_slice(request_id.as_bytes());
    output.extend_from_slice(digest);
    output.extend_from_slice(&signed_time_millis.to_be_bytes());
    Ok(output)
}

pub(super) fn random_array<const N: usize>() -> Result<[u8; N], AppGalleryNotificationQueueError> {
    let mut output = [0_u8; N];
    getrandom::fill(&mut output).map_err(|_| AppGalleryNotificationQueueError::Unavailable)?;
    if output.iter().all(|value| *value == 0) {
        return Err(AppGalleryNotificationQueueError::Unavailable);
    }
    Ok(output)
}

pub(super) fn positive_i64(value: u64) -> Result<i64, AppGalleryNotificationQueueError> {
    if value == 0 {
        return Err(AppGalleryNotificationQueueError::Input);
    }
    i64::try_from(value).map_err(|_| AppGalleryNotificationQueueError::Input)
}
