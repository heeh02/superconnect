use crate::api::ChallengeMaterial;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine as _;
use zeroize::Zeroize;

const IDENTIFIER_RANDOM_BYTES: usize = 16;
const CHALLENGE_RANDOM_BYTES: usize = IDENTIFIER_RANDOM_BYTES + 32;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum EntropyError {
    Source,
    Invalid,
}

pub trait SecureEntropy {
    fn fill(&mut self, destination: &mut [u8]) -> Result<(), EntropyError>;
}

#[derive(Clone, Copy, Debug, Default)]
pub struct SystemSecureEntropy;

impl SecureEntropy for SystemSecureEntropy {
    fn fill(&mut self, destination: &mut [u8]) -> Result<(), EntropyError> {
        getrandom::fill(destination).map_err(|_| EntropyError::Source)
    }
}

pub struct ChallengeMaterialGenerator<E> {
    entropy: E,
}

impl<E: SecureEntropy> ChallengeMaterialGenerator<E> {
    pub fn new(entropy: E) -> Self {
        Self { entropy }
    }

    pub fn challenge(&mut self) -> Result<ChallengeMaterial, EntropyError> {
        let mut random = [0_u8; CHALLENGE_RANDOM_BYTES];
        if let Err(error) = self.entropy.fill(&mut random) {
            random.zeroize();
            return Err(error);
        }
        if all_zero(&random[..IDENTIFIER_RANDOM_BYTES])
            || all_zero(&random[IDENTIFIER_RANDOM_BYTES..])
        {
            random.zeroize();
            return Err(EntropyError::Invalid);
        }
        let id = format!(
            "ch_{}",
            URL_SAFE_NO_PAD.encode(&random[..IDENTIFIER_RANDOM_BYTES])
        );
        let mut nonce = [0_u8; 32];
        nonce.copy_from_slice(&random[IDENTIFIER_RANDOM_BYTES..]);
        random.zeroize();
        let result = ChallengeMaterial::new(id, nonce).map_err(|_| EntropyError::Invalid);
        nonce.zeroize();
        result
    }

    pub fn token_id(&mut self) -> Result<String, EntropyError> {
        let mut random = [0_u8; IDENTIFIER_RANDOM_BYTES];
        if let Err(error) = self.entropy.fill(&mut random) {
            random.zeroize();
            return Err(error);
        }
        if all_zero(&random) {
            random.zeroize();
            return Err(EntropyError::Invalid);
        }
        let value = format!("gr_{}", URL_SAFE_NO_PAD.encode(random.as_slice()));
        random.zeroize();
        Ok(value)
    }
}

fn all_zero(value: &[u8]) -> bool {
    value.iter().all(|byte| *byte == 0)
}
