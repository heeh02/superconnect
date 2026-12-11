//! Per-process development identity and insert-once pairing credentials.
//! Pairings survive connection restarts; app exit discards the temporary identity.
use std::collections::HashMap;
use std::fs::File;
use std::io::Read;
use std::sync::Mutex;
use superconnect_core::auth_v1::{self, *};
use zeroize::Zeroizing;

pub type Result<T> = std::result::Result<T, &'static str>;

pub fn random_bytes<const N: usize>() -> Result<Zeroizing<[u8; N]>> {
    let mut bytes = Zeroizing::new([0; N]);
    File::open("/dev/urandom")
        .and_then(|mut file| file.read_exact(&mut bytes[..]))
        .map_err(|_| "OS random source unavailable")?;
    Ok(bytes)
}

pub struct Identity {
    peer_id: String,
    scalar: Zeroizing<[u8; 32]>,
    public: [u8; 65],
}
impl Identity {
    pub fn generate() -> Result<Self> {
        for _ in 0..16 {
            let scalar = random_bytes::<32>()?;
            if let Ok(private) = P256PrivateScalar::try_from(&scalar[..]) {
                let public = *p256_public_key(&private).as_bytes();
                let id = random_bytes::<16>()?;
                let suffix: String = id.iter().map(|byte| format!("{byte:02x}")).collect();
                return Ok(Self {
                    peer_id: format!("linux-dev-{suffix}"),
                    scalar,
                    public,
                });
            }
        }
        Err("OS random source did not produce a valid identity")
    }
    pub fn peer_id(&self) -> &str {
        &self.peer_id
    }
    pub fn public_key(&self) -> [u8; 65] {
        self.public
    }
    fn private(&self) -> Result<P256PrivateScalar> {
        P256PrivateScalar::try_from(&self.scalar[..]).map_err(|_| "identity scalar invalid")
    }
    pub fn seal_enrollment(
        &self,
        peer_public: &[u8; 65],
        secret: &[u8; 32],
    ) -> Result<superconnect_core::AuthWireMessageV1> {
        let salt = random_bytes::<16>()?;
        let nonce = random_bytes::<12>()?;
        let peer = P256PublicKey::try_from(&peer_public[..]).map_err(|_| "peer key invalid")?;
        let salt_value = PairingSalt::try_from(&salt[..]).map_err(|_| "pairing salt invalid")?;
        let key = derive_pair_key(&self.private()?, &peer, &salt_value)
            .map_err(|_| "pair key derivation failed")?;
        let secret = PairSecret::try_from(&secret[..]).map_err(|_| "pair secret invalid")?;
        let nonce_value = AeadNonce::try_from(&nonce[..]).map_err(|_| "pairing nonce invalid")?;
        let sealed = seal_pair_secret(&secret, &key, &nonce_value)
            .map_err(|_| "enrollment sealing failed")?;
        Ok(superconnect_core::AuthWireMessageV1::PairSecret {
            sealed_secret: *sealed.as_bytes(),
            pairing_salt: *salt,
            aead_nonce: *nonce,
        })
    }
    pub fn open_enrollment(
        &self,
        peer_public: &[u8; 65],
        envelope: &superconnect_core::AuthWireMessageV1,
    ) -> Result<Zeroizing<[u8; 32]>> {
        let superconnect_core::AuthWireMessageV1::PairSecret {
            sealed_secret,
            pairing_salt,
            aead_nonce,
        } = envelope
        else {
            return Err("expected enrollment envelope");
        };
        let peer = P256PublicKey::try_from(&peer_public[..]).map_err(|_| "peer key invalid")?;
        let salt = PairingSalt::try_from(&pairing_salt[..]).map_err(|_| "pairing salt invalid")?;
        let key = derive_pair_key(&self.private()?, &peer, &salt)
            .map_err(|_| "pair key derivation failed")?;
        let sealed =
            SealedPairSecret::try_from(&sealed_secret[..]).map_err(|_| "sealed secret invalid")?;
        let nonce = AeadNonce::try_from(&aead_nonce[..]).map_err(|_| "pairing nonce invalid")?;
        let secret = open_pair_secret(&sealed, &key, &nonce)
            .map_err(|_| "enrollment authentication failed")?;
        Ok(Zeroizing::new(*secret.as_bytes()))
    }
}

#[derive(Default)]
pub struct Credentials {
    peers: Mutex<HashMap<String, Zeroizing<[u8; 32]>>>,
}
impl Credentials {
    pub fn load(&self, peer: &str) -> Result<Option<Zeroizing<[u8; 32]>>> {
        PeerId::try_from(peer.as_bytes()).map_err(|_| "peer identity invalid")?;
        let peers = self.peers.lock().map_err(|_| "credential owner poisoned")?;
        Ok(peers.get(peer).map(|secret| Zeroizing::new(**secret)))
    }
    /// Only call after Core requests persistence following mutual authentication.
    pub fn store_verified(&self, peer: &str, secret: &[u8; 32]) -> Result<()> {
        PeerId::try_from(peer.as_bytes()).map_err(|_| "peer identity invalid")?;
        if secret.iter().all(|byte| *byte == 0) {
            return Err("zero credential rejected");
        }
        let mut peers = self.peers.lock().map_err(|_| "credential owner poisoned")?;
        if let Some(existing) = peers.get(peer) {
            return if **existing == *secret {
                Ok(())
            } else {
                Err("credential conflict")
            };
        }
        if peers.len() == 64 {
            return Err("credential capacity reached");
        }
        peers.insert(peer.to_owned(), Zeroizing::new(*secret));
        Ok(())
    }
}

pub fn make_proof(
    secret: &[u8; 32],
    prover: &str,
    verifier: &str,
    nonce: &[u8; 32],
) -> Result<[u8; 32]> {
    let secret = PairSecret::try_from(&secret[..]).map_err(|_| "pair secret invalid")?;
    let prover = PeerId::try_from(prover.as_bytes()).map_err(|_| "prover identity invalid")?;
    let verifier =
        PeerId::try_from(verifier.as_bytes()).map_err(|_| "verifier identity invalid")?;
    let nonce = AuthNonce::try_from(&nonce[..]).map_err(|_| "challenge invalid")?;
    auth_v1::auth_proof(&secret, &prover, &verifier, &nonce)
        .map(|proof| *proof.as_bytes())
        .map_err(|_| "proof creation failed")
}

pub fn verify_proof(
    proof: &[u8; 32],
    secret: &[u8; 32],
    prover: &str,
    verifier: &str,
    nonce: &[u8; 32],
) -> Result<bool> {
    let proof = AuthProof::try_from(&proof[..]).map_err(|_| "proof invalid")?;
    let secret = PairSecret::try_from(&secret[..]).map_err(|_| "pair secret invalid")?;
    let prover = PeerId::try_from(prover.as_bytes()).map_err(|_| "prover identity invalid")?;
    let verifier =
        PeerId::try_from(verifier.as_bytes()).map_err(|_| "verifier identity invalid")?;
    let nonce = AuthNonce::try_from(&nonce[..]).map_err(|_| "challenge invalid")?;
    Ok(auth_v1::verify_auth_proof(
        &proof, &secret, &prover, &verifier, &nonce,
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn real_entropy_and_core_enrollment_bind_ephemeral_keys() {
        let a = Identity::generate().unwrap();
        let b = Identity::generate().unwrap();
        let attacker = Identity::generate().unwrap();
        let secret = random_bytes::<32>().unwrap();
        let envelope = a.seal_enrollment(&b.public_key(), &secret).unwrap();
        assert_eq!(
            *b.open_enrollment(&a.public_key(), &envelope).unwrap(),
            *secret
        );
        assert!(attacker
            .open_enrollment(&a.public_key(), &envelope)
            .is_err());
        let challenge = random_bytes::<32>().unwrap();
        let proof = make_proof(&secret, a.peer_id(), b.peer_id(), &challenge).unwrap();
        assert!(verify_proof(&proof, &secret, a.peer_id(), b.peer_id(), &challenge).unwrap());
        assert!(!verify_proof(&proof, &secret, b.peer_id(), a.peer_id(), &challenge).unwrap());
    }
    #[test]
    fn credential_commit_is_insert_once() {
        let store = Credentials::default();
        assert!(store.load("peer").unwrap().is_none());
        store.store_verified("peer", &[7; 32]).unwrap();
        store.store_verified("peer", &[7; 32]).unwrap();
        assert_eq!(**store.load("peer").unwrap().as_ref().unwrap(), [7; 32]);
        assert!(store.store_verified("peer", &[8; 32]).is_err());
        assert_eq!(**store.load("peer").unwrap().as_ref().unwrap(), [7; 32]);
        assert!(store.store_verified("bad|id", &[7; 32]).is_err());
    }
}
