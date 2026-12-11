//! In-memory encrypted state backup with exact-revision restore metadata.

use super::{StoredLicenseState, MAX_STATE_BYTES};
use aes_gcm::{
    aead::{array::Array, AeadInOut, KeyInit},
    Aes256Gcm,
};
use sha2::{Digest, Sha256};
use std::collections::BTreeSet;
use zeroize::{Zeroize, Zeroizing};

const CONTRACT: &[u8] = b"SC-LICENSE-BACKUP-v1";
const FORMAT_VERSION: u8 = 1;
const NONCE_BYTES: usize = 12;
const TAG_BYTES: usize = 16;
const HASH_BYTES: usize = 32;
const MAX_KEY_ID_BYTES: usize = 64;
const MAX_HISTORICAL_KEYS: usize = 8;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum LicenseBackupError {
    Input,
    Unavailable,
    Corrupt,
    KeyUnavailable,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum LicenseBackupEntropyError {
    Unavailable,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum LicenseBackupSecretError {
    Unavailable,
    Rejected,
}

pub trait LicenseBackupSecretProvider: Send + Sync {
    fn load_backup_key(&self, key_id: &str)
        -> Result<Zeroizing<Vec<u8>>, LicenseBackupSecretError>;
}

pub trait LicenseBackupNonceGenerator {
    fn fill_nonce(
        &mut self,
        destination: &mut [u8; NONCE_BYTES],
    ) -> Result<(), LicenseBackupEntropyError>;
}

#[derive(Default)]
pub struct SystemLicenseBackupNonce;

impl LicenseBackupNonceGenerator for SystemLicenseBackupNonce {
    fn fill_nonce(
        &mut self,
        destination: &mut [u8; NONCE_BYTES],
    ) -> Result<(), LicenseBackupEntropyError> {
        getrandom::fill(destination).map_err(|_| LicenseBackupEntropyError::Unavailable)
    }
}

#[derive(Clone)]
pub struct LicenseBackupKey {
    id: String,
    bytes: [u8; 32],
}

impl LicenseBackupKey {
    pub fn new(id: String, bytes: [u8; 32]) -> Result<Self, LicenseBackupError> {
        if !valid_key_id(&id) || bytes.iter().all(|value| *value == 0) {
            return Err(LicenseBackupError::Input);
        }
        Ok(Self { id, bytes })
    }

    pub fn id(&self) -> &str {
        &self.id
    }
}

impl Drop for LicenseBackupKey {
    fn drop(&mut self) {
        self.bytes.zeroize();
    }
}

pub struct LicenseBackupKeyring {
    active: LicenseBackupKey,
    historical: Vec<LicenseBackupKey>,
}

impl LicenseBackupKeyring {
    pub fn new(
        active: LicenseBackupKey,
        historical: Vec<LicenseBackupKey>,
    ) -> Result<Self, LicenseBackupError> {
        if historical.len() > MAX_HISTORICAL_KEYS {
            return Err(LicenseBackupError::Input);
        }
        let mut ids = BTreeSet::new();
        if !ids.insert(active.id.as_str())
            || historical.iter().any(|key| !ids.insert(key.id.as_str()))
        {
            return Err(LicenseBackupError::Input);
        }
        Ok(Self { active, historical })
    }

    pub fn active_key_id(&self) -> &str {
        &self.active.id
    }

    fn active(&self) -> &LicenseBackupKey {
        &self.active
    }

    fn find(&self, id: &str) -> Option<&LicenseBackupKey> {
        std::iter::once(&self.active)
            .chain(self.historical.iter())
            .find(|key| key.id == id)
    }
}

pub fn load_license_backup_keyring(
    provider: &impl LicenseBackupSecretProvider,
    active_key_id: &str,
    historical_key_ids: &[String],
) -> Result<LicenseBackupKeyring, LicenseBackupError> {
    if historical_key_ids.len() > MAX_HISTORICAL_KEYS {
        return Err(LicenseBackupError::Input);
    }
    let active = load_key(provider, active_key_id)?;
    let historical = historical_key_ids
        .iter()
        .map(|id| load_key(provider, id))
        .collect::<Result<Vec<_>, _>>()?;
    LicenseBackupKeyring::new(active, historical)
}

fn load_key(
    provider: &impl LicenseBackupSecretProvider,
    id: &str,
) -> Result<LicenseBackupKey, LicenseBackupError> {
    let bytes = provider.load_backup_key(id).map_err(|error| match error {
        LicenseBackupSecretError::Unavailable => LicenseBackupError::Unavailable,
        LicenseBackupSecretError::Rejected => LicenseBackupError::Input,
    })?;
    let bytes: [u8; 32] = bytes
        .as_slice()
        .try_into()
        .map_err(|_| LicenseBackupError::Input)?;
    LicenseBackupKey::new(id.to_owned(), bytes)
}

#[derive(Debug)]
pub struct OpenedLicenseStateBackup {
    created_at_unix_seconds: u64,
    key_id: String,
    state: StoredLicenseState,
}

impl OpenedLicenseStateBackup {
    pub fn created_at_unix_seconds(&self) -> u64 {
        self.created_at_unix_seconds
    }

    pub fn key_id(&self) -> &str {
        &self.key_id
    }

    pub fn state(&self) -> &StoredLicenseState {
        &self.state
    }

    pub fn into_state(self) -> StoredLicenseState {
        self.state
    }
}

pub fn seal_license_state_backup(
    state: &StoredLicenseState,
    created_at_unix_seconds: u64,
    keyring: &LicenseBackupKeyring,
    nonce_generator: &mut impl LicenseBackupNonceGenerator,
) -> Result<Vec<u8>, LicenseBackupError> {
    if created_at_unix_seconds == 0
        || state.state().is_empty()
        || state.state().len() > MAX_STATE_BYTES
    {
        return Err(LicenseBackupError::Input);
    }
    let mut nonce = [0_u8; NONCE_BYTES];
    nonce_generator
        .fill_nonce(&mut nonce)
        .map_err(|_| LicenseBackupError::Unavailable)?;
    if nonce.iter().all(|value| *value == 0) {
        return Err(LicenseBackupError::Unavailable);
    }
    let state_length = u32::try_from(state.state().len()).map_err(|_| LicenseBackupError::Input)?;
    let key_id_length =
        u16::try_from(keyring.active().id.len()).map_err(|_| LicenseBackupError::Input)?;
    let state_hash: [u8; HASH_BYTES] = Sha256::digest(state.state()).into();
    let mut output = Vec::with_capacity(
        fixed_header_bytes() + keyring.active().id.len() + state.state().len() + TAG_BYTES,
    );
    output.extend_from_slice(CONTRACT);
    output.push(FORMAT_VERSION);
    output.extend_from_slice(&key_id_length.to_be_bytes());
    output.extend_from_slice(&created_at_unix_seconds.to_be_bytes());
    output.extend_from_slice(&state.revision().to_be_bytes());
    output.extend_from_slice(&state_length.to_be_bytes());
    output.extend_from_slice(&state_hash);
    output.extend_from_slice(&nonce);
    output.extend_from_slice(keyring.active().id.as_bytes());
    let aad_length = output.len();
    let mut plaintext = Zeroizing::new(state.state().to_vec());
    let tag = encrypt(
        &keyring.active().bytes,
        &nonce,
        &output[..aad_length],
        &mut plaintext,
    )?;
    output.extend_from_slice(&plaintext);
    output.extend_from_slice(&tag);
    Ok(output)
}

pub fn open_license_state_backup(
    backup: &[u8],
    keyring: &LicenseBackupKeyring,
) -> Result<OpenedLicenseStateBackup, LicenseBackupError> {
    let header = parse_header(backup)?;
    let key = keyring
        .find(header.key_id)
        .ok_or(LicenseBackupError::KeyUnavailable)?;
    let mut plaintext = Zeroizing::new(backup[header.ciphertext_range.clone()].to_vec());
    let tag: [u8; TAG_BYTES] = backup[header.tag_range]
        .try_into()
        .map_err(|_| LicenseBackupError::Corrupt)?;
    decrypt(
        &key.bytes,
        &header.nonce,
        &backup[..header.aad_length],
        &mut plaintext,
        &tag,
    )?;
    let actual_hash: [u8; HASH_BYTES] = Sha256::digest(&plaintext).into();
    if actual_hash != header.state_hash {
        return Err(LicenseBackupError::Corrupt);
    }
    let state = StoredLicenseState::new(header.revision, std::mem::take(&mut *plaintext))
        .map_err(|_| LicenseBackupError::Corrupt)?;
    Ok(OpenedLicenseStateBackup {
        created_at_unix_seconds: header.created_at_unix_seconds,
        key_id: header.key_id.to_owned(),
        state,
    })
}

struct ParsedHeader<'a> {
    created_at_unix_seconds: u64,
    revision: u64,
    state_hash: [u8; HASH_BYTES],
    nonce: [u8; NONCE_BYTES],
    key_id: &'a str,
    aad_length: usize,
    ciphertext_range: std::ops::Range<usize>,
    tag_range: std::ops::Range<usize>,
}

fn parse_header(backup: &[u8]) -> Result<ParsedHeader<'_>, LicenseBackupError> {
    if backup.len() < fixed_header_bytes() + 1 + TAG_BYTES || !backup.starts_with(CONTRACT) {
        return Err(LicenseBackupError::Corrupt);
    }
    let mut cursor = CONTRACT.len();
    if take::<1>(backup, &mut cursor)?[0] != FORMAT_VERSION {
        return Err(LicenseBackupError::Corrupt);
    }
    let key_id_length = usize::from(u16::from_be_bytes(take::<2>(backup, &mut cursor)?));
    let created_at_unix_seconds = u64::from_be_bytes(take::<8>(backup, &mut cursor)?);
    let revision = u64::from_be_bytes(take::<8>(backup, &mut cursor)?);
    let state_length = usize::try_from(u32::from_be_bytes(take::<4>(backup, &mut cursor)?))
        .map_err(|_| LicenseBackupError::Corrupt)?;
    let state_hash = take::<HASH_BYTES>(backup, &mut cursor)?;
    let nonce = take::<NONCE_BYTES>(backup, &mut cursor)?;
    if key_id_length == 0
        || key_id_length > MAX_KEY_ID_BYTES
        || created_at_unix_seconds == 0
        || revision == 0
        || state_length == 0
        || state_length > MAX_STATE_BYTES
        || nonce.iter().all(|value| *value == 0)
    {
        return Err(LicenseBackupError::Corrupt);
    }
    let key_id_end = cursor
        .checked_add(key_id_length)
        .ok_or(LicenseBackupError::Corrupt)?;
    let key_id = std::str::from_utf8(
        backup
            .get(cursor..key_id_end)
            .ok_or(LicenseBackupError::Corrupt)?,
    )
    .map_err(|_| LicenseBackupError::Corrupt)?;
    if !valid_key_id(key_id) {
        return Err(LicenseBackupError::Corrupt);
    }
    let ciphertext_end = key_id_end
        .checked_add(state_length)
        .ok_or(LicenseBackupError::Corrupt)?;
    let expected_end = ciphertext_end
        .checked_add(TAG_BYTES)
        .ok_or(LicenseBackupError::Corrupt)?;
    if expected_end != backup.len() {
        return Err(LicenseBackupError::Corrupt);
    }
    Ok(ParsedHeader {
        created_at_unix_seconds,
        revision,
        state_hash,
        nonce,
        key_id,
        aad_length: key_id_end,
        ciphertext_range: key_id_end..ciphertext_end,
        tag_range: ciphertext_end..expected_end,
    })
}

fn take<const N: usize>(bytes: &[u8], cursor: &mut usize) -> Result<[u8; N], LicenseBackupError> {
    let end = cursor.checked_add(N).ok_or(LicenseBackupError::Corrupt)?;
    let value = bytes
        .get(*cursor..end)
        .ok_or(LicenseBackupError::Corrupt)?
        .try_into()
        .map_err(|_| LicenseBackupError::Corrupt)?;
    *cursor = end;
    Ok(value)
}

fn encrypt(
    key: &[u8; 32],
    nonce: &[u8; NONCE_BYTES],
    aad: &[u8],
    plaintext: &mut [u8],
) -> Result<[u8; TAG_BYTES], LicenseBackupError> {
    let mut key_copy = Array(*key);
    let cipher = Aes256Gcm::new(&key_copy);
    key_copy.as_mut_slice().zeroize();
    cipher
        .encrypt_inout_detached(&Array(*nonce), aad, plaintext.into())
        .map(Into::into)
        .map_err(|_| LicenseBackupError::Unavailable)
}

fn decrypt(
    key: &[u8; 32],
    nonce: &[u8; NONCE_BYTES],
    aad: &[u8],
    ciphertext: &mut [u8],
    tag: &[u8; TAG_BYTES],
) -> Result<(), LicenseBackupError> {
    let mut key_copy = Array(*key);
    let cipher = Aes256Gcm::new(&key_copy);
    key_copy.as_mut_slice().zeroize();
    cipher
        .decrypt_inout_detached(&Array(*nonce), aad, ciphertext.into(), &Array(*tag))
        .map_err(|_| LicenseBackupError::Corrupt)
}

fn fixed_header_bytes() -> usize {
    CONTRACT.len() + 1 + 2 + 8 + 8 + 4 + HASH_BYTES + NONCE_BYTES
}

fn valid_key_id(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= MAX_KEY_ID_BYTES
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-'))
}
