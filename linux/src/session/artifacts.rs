use std::collections::HashMap;

use superconnect_core::session::ArtifactId;
use superconnect_core::AuthWireMessageV1;
use zeroize::Zeroizing;

const MAX_ARTIFACTS: usize = 64;

enum Artifact {
    Secret(Zeroizing<[u8; 32]>),
    Challenge(Zeroizing<[u8; 32]>),
    Proof(Zeroizing<[u8; 32]>),
    PeerKey([u8; 65]),
    Envelope(AuthWireMessageV1),
}

#[derive(Default)]
pub(super) struct Artifacts {
    values: HashMap<u64, Artifact>,
    next_id: u64,
}

impl Artifacts {
    fn insert(&mut self, value: Artifact) -> Result<ArtifactId, ()> {
        if self.values.len() >= MAX_ARTIFACTS || self.next_id == u64::MAX {
            return Err(());
        }
        let id = if self.next_id == 0 { 1 } else { self.next_id };
        self.next_id = id + 1;
        self.values.insert(id, value);
        ArtifactId::new(id).ok_or(())
    }

    pub fn secret(&mut self, value: &[u8; 32]) -> Result<ArtifactId, ()> {
        self.insert(Artifact::Secret(Zeroizing::new(*value)))
    }
    pub fn challenge(&mut self, value: &[u8; 32]) -> Result<ArtifactId, ()> {
        self.insert(Artifact::Challenge(Zeroizing::new(*value)))
    }
    pub fn proof(&mut self, value: &[u8; 32]) -> Result<ArtifactId, ()> {
        self.insert(Artifact::Proof(Zeroizing::new(*value)))
    }
    pub fn peer_key(&mut self, value: &[u8; 65]) -> Result<ArtifactId, ()> {
        self.insert(Artifact::PeerKey(*value))
    }
    pub fn envelope(&mut self, value: AuthWireMessageV1) -> Result<ArtifactId, ()> {
        self.insert(Artifact::Envelope(value))
    }

    pub fn secret_value(&self, id: ArtifactId) -> Option<&[u8; 32]> {
        match self.values.get(&id.get())? {
            Artifact::Secret(value) => Some(value),
            _ => None,
        }
    }
    pub fn challenge_value(&self, id: ArtifactId) -> Option<&[u8; 32]> {
        match self.values.get(&id.get())? {
            Artifact::Challenge(value) => Some(value),
            _ => None,
        }
    }
    pub fn proof_value(&self, id: ArtifactId) -> Option<&[u8; 32]> {
        match self.values.get(&id.get())? {
            Artifact::Proof(value) => Some(value),
            _ => None,
        }
    }
    pub fn peer_key_value(&self, id: ArtifactId) -> Option<&[u8; 65]> {
        match self.values.get(&id.get())? {
            Artifact::PeerKey(value) => Some(value),
            _ => None,
        }
    }
    pub fn envelope_value(&self, id: ArtifactId) -> Option<&AuthWireMessageV1> {
        match self.values.get(&id.get())? {
            Artifact::Envelope(value) => Some(value),
            _ => None,
        }
    }

    pub fn remove(&mut self, id: ArtifactId) {
        self.values.remove(&id.get());
    }
    pub fn wipe(&mut self) {
        self.values.clear();
        self.next_id = u64::MAX;
    }
}
