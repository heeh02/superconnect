//! Fixed external-file secret owners for the direct license-service process.

use crate::{
    EmailActivationKey, LicenseHttpsSecretError, LicenseHttpsTlsSecretProvider, LicenseIssuer,
    PaddleApiCredential, PaddleNotificationSecret, ResendApiCredential,
};
use base64::engine::general_purpose::STANDARD;
use base64::Engine as _;
use std::fs::{self, File};
use std::io::Read;
use std::path::{Component, Path, PathBuf};
use std::sync::Arc;
use zeroize::{Zeroize, Zeroizing};

const PADDLE_API_KEY_FILE: &str = "paddle-api-key";
const PADDLE_NOTIFICATION_SECRET_FILE: &str = "paddle-notification-secret";
const RESEND_API_KEY_FILE: &str = "resend-api-key";
const EMAIL_ACTIVATION_KEY_FILE: &str = "email-activation-hmac-key.bin";
const LICENSE_SIGNING_SCALAR_FILE: &str = "license-signing-scalar.bin";
const TLS_CERTIFICATE_CHAIN_FILE: &str = "tls-certificate-chain.pem";
const TLS_PRIVATE_KEY_FILE: &str = "tls-private-key-pkcs8.pem";
const MAX_API_KEY_BYTES: usize = 512;
const MAX_BINARY_KEY_BYTES: usize = 32;
const MAX_CERTIFICATE_CHAIN_BYTES: usize = 128 * 1024;
const MAX_PRIVATE_KEY_BYTES: usize = 32 * 1024;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum DirectServiceSecretError {
    Directory,
    Unavailable,
    Rejected,
}

#[derive(Clone, Debug)]
pub struct DirectServiceSecretFiles {
    directory: PathBuf,
}

impl DirectServiceSecretFiles {
    /// The final directory must be a real owner-only directory. Deployment must provision and
    /// protect its parent path; this loader intentionally does not add openat/O_NOFOLLOW traversal
    /// or defend against an untrusted owner mutating trusted intermediate components.
    pub fn new(directory: PathBuf) -> Result<Self, DirectServiceSecretError> {
        if !valid_absolute_path(&directory) {
            return Err(DirectServiceSecretError::Directory);
        }
        let metadata =
            fs::symlink_metadata(&directory).map_err(|_| DirectServiceSecretError::Unavailable)?;
        if !metadata.file_type().is_dir() {
            return Err(DirectServiceSecretError::Directory);
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            if metadata.permissions().mode() & 0o077 != 0 {
                return Err(DirectServiceSecretError::Directory);
            }
        }
        Ok(Self { directory })
    }

    pub fn load_paddle_credential(&self) -> Result<PaddleApiCredential, DirectServiceSecretError> {
        let mut value = self.read_text(PADDLE_API_KEY_FILE, MAX_API_KEY_BYTES)?;
        PaddleApiCredential::from_api_key(std::mem::take(&mut *value))
            .map_err(|_| DirectServiceSecretError::Rejected)
    }

    pub fn load_resend_credential(&self) -> Result<ResendApiCredential, DirectServiceSecretError> {
        let mut value = self.read_text(RESEND_API_KEY_FILE, MAX_API_KEY_BYTES)?;
        ResendApiCredential::from_api_key(std::mem::take(&mut *value))
            .map_err(|_| DirectServiceSecretError::Rejected)
    }

    pub fn load_paddle_notification_secret(
        &self,
    ) -> Result<PaddleNotificationSecret, DirectServiceSecretError> {
        let mut value = self.read_text(PADDLE_NOTIFICATION_SECRET_FILE, MAX_API_KEY_BYTES)?;
        PaddleNotificationSecret::new(std::mem::take(&mut *value))
            .map_err(|_| DirectServiceSecretError::Rejected)
    }

    pub fn load_email_activation_key(
        &self,
    ) -> Result<Arc<EmailActivationKey>, DirectServiceSecretError> {
        let mut bytes = self.read_secret(EMAIL_ACTIVATION_KEY_FILE, MAX_BINARY_KEY_BYTES)?;
        let mut key = read_fixed_key(&mut bytes)?;
        let result = EmailActivationKey::new(key)
            .map(Arc::new)
            .map_err(|_| DirectServiceSecretError::Rejected);
        key.zeroize();
        result
    }

    pub fn load_license_issuer(
        &self,
        issuer: &str,
        key_id: &str,
    ) -> Result<LicenseIssuer, DirectServiceSecretError> {
        let mut bytes = self.read_secret(LICENSE_SIGNING_SCALAR_FILE, MAX_BINARY_KEY_BYTES)?;
        let mut scalar = read_fixed_key(&mut bytes)?;
        let result =
            LicenseIssuer::from_private_scalar(issuer.to_owned(), key_id.to_owned(), scalar)
                .map_err(|_| DirectServiceSecretError::Rejected);
        scalar.zeroize();
        result
    }

    fn load_certificate_chain(&self) -> Result<Vec<Vec<u8>>, DirectServiceSecretError> {
        let pem = self.read_public(TLS_CERTIFICATE_CHAIN_FILE, MAX_CERTIFICATE_CHAIN_BYTES)?;
        let blocks = decode_pem_blocks(&pem, "CERTIFICATE", 8)
            .map_err(|_| DirectServiceSecretError::Rejected)?;
        let total = blocks
            .iter()
            .try_fold(0_usize, |total, block| total.checked_add(block.len()));
        if total != Some(blocks.iter().map(Vec::len).sum())
            || total.is_none_or(|value| value > MAX_CERTIFICATE_CHAIN_BYTES)
        {
            return Err(DirectServiceSecretError::Rejected);
        }
        Ok(blocks)
    }

    fn load_private_key(&self) -> Result<Zeroizing<Vec<u8>>, DirectServiceSecretError> {
        let pem = self.read_secret(TLS_PRIVATE_KEY_FILE, MAX_PRIVATE_KEY_BYTES)?;
        let mut blocks = decode_pem_blocks(&pem, "PRIVATE KEY", 1)
            .map_err(|_| DirectServiceSecretError::Rejected)?;
        Ok(Zeroizing::new(blocks.remove(0)))
    }

    fn read_text(
        &self,
        name: &str,
        maximum: usize,
    ) -> Result<Zeroizing<String>, DirectServiceSecretError> {
        let mut bytes = self.read_secret(name, maximum)?;
        if bytes.last() == Some(&b'\n') {
            bytes.pop();
            if bytes.last() == Some(&b'\r') {
                bytes.pop();
            }
        }
        if bytes.is_empty() || bytes.iter().any(|byte| !byte.is_ascii_graphic()) {
            return Err(DirectServiceSecretError::Rejected);
        }
        let text = String::from_utf8(std::mem::take(&mut *bytes))
            .map_err(|_| DirectServiceSecretError::Rejected)?;
        Ok(Zeroizing::new(text))
    }

    fn read_public(&self, name: &str, maximum: usize) -> Result<Vec<u8>, DirectServiceSecretError> {
        self.read_file(name, maximum)
    }

    fn read_secret(
        &self,
        name: &str,
        maximum: usize,
    ) -> Result<Zeroizing<Vec<u8>>, DirectServiceSecretError> {
        self.read_file(name, maximum).map(Zeroizing::new)
    }

    fn read_file(&self, name: &str, maximum: usize) -> Result<Vec<u8>, DirectServiceSecretError> {
        let path = self.directory.join(name);
        let metadata =
            fs::symlink_metadata(&path).map_err(|_| DirectServiceSecretError::Unavailable)?;
        if !metadata.file_type().is_file() {
            return Err(DirectServiceSecretError::Rejected);
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            if metadata.permissions().mode() & 0o077 != 0 {
                return Err(DirectServiceSecretError::Rejected);
            }
        }
        if metadata.len() > maximum as u64 {
            return Err(DirectServiceSecretError::Rejected);
        }
        let mut file = File::open(&path).map_err(|_| DirectServiceSecretError::Unavailable)?;
        if !file
            .metadata()
            .map_err(|_| DirectServiceSecretError::Unavailable)?
            .file_type()
            .is_file()
        {
            return Err(DirectServiceSecretError::Rejected);
        }
        let mut bytes = Vec::with_capacity(metadata.len() as usize);
        file.by_ref()
            .take(maximum as u64 + 1)
            .read_to_end(&mut bytes)
            .map_err(|_| DirectServiceSecretError::Unavailable)?;
        if bytes.is_empty() || bytes.len() > maximum {
            return Err(DirectServiceSecretError::Rejected);
        }
        Ok(bytes)
    }
}

impl LicenseHttpsTlsSecretProvider for DirectServiceSecretFiles {
    fn load_certificate_chain_der(&self) -> Result<Vec<Vec<u8>>, LicenseHttpsSecretError> {
        self.load_certificate_chain().map_err(map_tls_error)
    }

    fn load_private_key_pkcs8_der(&self) -> Result<Zeroizing<Vec<u8>>, LicenseHttpsSecretError> {
        self.load_private_key().map_err(map_tls_error)
    }
}

fn read_fixed_key(bytes: &mut Zeroizing<Vec<u8>>) -> Result<[u8; 32], DirectServiceSecretError> {
    if bytes.len() != MAX_BINARY_KEY_BYTES || bytes.iter().all(|value| *value == 0) {
        return Err(DirectServiceSecretError::Rejected);
    }
    let mut key = [0_u8; 32];
    key.copy_from_slice(bytes.as_slice());
    bytes.zeroize();
    Ok(key)
}

fn decode_pem_blocks(bytes: &[u8], label: &str, maximum: usize) -> Result<Vec<Vec<u8>>, ()> {
    let text = std::str::from_utf8(bytes).map_err(|_| ())?;
    let begin = format!("-----BEGIN {label}-----");
    let end = format!("-----END {label}-----");
    let mut rest = text;
    let mut blocks = Vec::new();
    loop {
        let Some(start) = rest.find(&begin) else {
            if rest.chars().all(char::is_whitespace) {
                break;
            }
            return Err(());
        };
        if !rest[..start].chars().all(char::is_whitespace) {
            return Err(());
        }
        rest = &rest[start + begin.len()..];
        let end_offset = rest.find(&end).ok_or(())?;
        let encoded: String = rest[..end_offset]
            .chars()
            .filter(|character| !character.is_ascii_whitespace())
            .collect();
        if encoded.is_empty() {
            return Err(());
        }
        let block = STANDARD.decode(encoded.as_bytes()).map_err(|_| ())?;
        if block.is_empty() || blocks.len() >= maximum {
            return Err(());
        }
        blocks.push(block);
        rest = &rest[end_offset + end.len()..];
    }
    if blocks.is_empty() {
        Err(())
    } else {
        Ok(blocks)
    }
}

fn valid_absolute_path(path: &Path) -> bool {
    path.is_absolute()
        && path
            .components()
            .next_back()
            .is_some_and(|component| matches!(component, Component::Normal(_)))
        && path
            .components()
            .all(|component| !matches!(component, Component::ParentDir))
}

fn map_tls_error(error: DirectServiceSecretError) -> LicenseHttpsSecretError {
    match error {
        DirectServiceSecretError::Unavailable => LicenseHttpsSecretError::Unavailable,
        DirectServiceSecretError::Directory | DirectServiceSecretError::Rejected => {
            LicenseHttpsSecretError::Rejected
        }
    }
}
