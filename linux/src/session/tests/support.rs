use std::collections::VecDeque;
use std::sync::{Arc, Mutex};

use crate::credentials::{Credentials, Identity};
use crate::session::{AdmissionPool, DriverConfig, DriverError, Role, SessionDriver, UiEvent};
use superconnect_core::admission::ScAdmission;
use superconnect_core::session::SessionGeneration;

pub type Link = VecDeque<Vec<u8>>;

pub struct Pair {
    pub source: SessionDriver,
    pub receiver: SessionDriver,
    pub source_to_receiver: Link,
    pub receiver_to_source: Link,
    pub source_events: Vec<UiEvent>,
    pub receiver_events: Vec<UiEvent>,
    pub source_identity: Arc<Identity>,
    pub receiver_identity: Arc<Identity>,
    pub source_credentials: Arc<Credentials>,
    pub receiver_credentials: Arc<Credentials>,
    pub admission: AdmissionPool,
}

impl Pair {
    pub fn new(source_generation: u64, receiver_generation: u64) -> Self {
        let source_identity = Arc::new(Identity::generate().unwrap());
        let receiver_identity = Arc::new(Identity::generate().unwrap());
        let source_credentials = Arc::new(Credentials::default());
        let receiver_credentials = Arc::new(Credentials::default());
        let admission = Arc::new(Mutex::new(ScAdmission::new(8).unwrap()));
        Self::from_existing(
            source_generation,
            receiver_generation,
            source_identity,
            receiver_identity,
            source_credentials,
            receiver_credentials,
            admission,
        )
    }

    pub fn from_existing(
        source_generation: u64,
        receiver_generation: u64,
        source_identity: Arc<Identity>,
        receiver_identity: Arc<Identity>,
        source_credentials: Arc<Credentials>,
        receiver_credentials: Arc<Credentials>,
        admission: AdmissionPool,
    ) -> Self {
        let source = SessionDriver::new(
            DriverConfig::new(source_generation, Role::Source).unwrap(),
            source_identity.clone(),
            source_credentials.clone(),
            admission.clone(),
        )
        .unwrap();
        let receiver = SessionDriver::new(
            DriverConfig::new(receiver_generation, Role::Receiver).unwrap(),
            receiver_identity.clone(),
            receiver_credentials.clone(),
            admission.clone(),
        )
        .unwrap();
        Self {
            source,
            receiver,
            source_to_receiver: Link::new(),
            receiver_to_source: Link::new(),
            source_events: Vec::new(),
            receiver_events: Vec::new(),
            source_identity,
            receiver_identity,
            source_credentials,
            receiver_credentials,
            admission,
        }
    }

    pub fn start(&mut self) {
        let (receiver, to_source) = (&mut self.receiver, &mut self.receiver_to_source);
        let output = receiver.start(|frame| {
            to_source.push_back(frame.to_vec());
            Ok(())
        });
        self.receiver_events.extend(output.events);
        assert_eq!(output.error, None);

        let (source, to_receiver) = (&mut self.source, &mut self.source_to_receiver);
        let output = source.start(|frame| {
            to_receiver.push_back(frame.to_vec());
            Ok(())
        });
        self.source_events.extend(output.events);
        assert_eq!(output.error, None);
    }

    pub fn pump(&mut self, approve_pairing: bool) {
        for _ in 0..128 {
            let mut progressed = false;
            if let Some(bytes) = drain_batch(&mut self.source_to_receiver) {
                progressed = true;
                self.deliver_to_receiver(&bytes, approve_pairing);
            }
            if let Some(bytes) = drain_batch(&mut self.receiver_to_source) {
                progressed = true;
                self.deliver_to_source(&bytes);
            }
            if !progressed {
                break;
            }
        }
    }

    pub fn deliver_to_receiver(&mut self, bytes: &[u8], approve_pairing: bool) {
        let mut input = bytes;
        loop {
            let output = self.receive_receiver(input);
            let processed = output.inbound_frame_processed;
            let requests: Vec<_> = output
                .events
                .iter()
                .filter_map(|event| match event {
                    UiEvent::PairingRequested {
                        generation,
                        operation,
                        ..
                    } => Some((*generation, operation.get())),
                    _ => None,
                })
                .collect();
            self.receiver_events.extend(output.events);
            if let Some(error) = output.error {
                self.receiver_events.push(UiEvent::Error(error));
            }
            if approve_pairing {
                for (generation, operation) in requests {
                    self.approve(generation, operation, true);
                }
            }
            if !processed {
                break;
            }
            input = &[];
        }
    }

    pub fn deliver_to_source(&mut self, bytes: &[u8]) {
        let mut input = bytes;
        loop {
            let output = self.receive_source(input);
            let processed = output.inbound_frame_processed;
            self.source_events.extend(output.events);
            if let Some(error) = output.error {
                self.source_events.push(UiEvent::Error(error));
            }
            if !processed {
                break;
            }
            input = &[];
        }
    }

    fn receive_receiver(&mut self, bytes: &[u8]) -> crate::session::DriverOutput {
        let (receiver, to_source) = (&mut self.receiver, &mut self.receiver_to_source);
        receiver.receive(bytes, |frame| {
            to_source.push_back(frame.to_vec());
            Ok(())
        })
    }

    fn receive_source(&mut self, bytes: &[u8]) -> crate::session::DriverOutput {
        let (source, to_receiver) = (&mut self.source, &mut self.source_to_receiver);
        source.receive(bytes, |frame| {
            to_receiver.push_back(frame.to_vec());
            Ok(())
        })
    }

    pub fn approve(&mut self, generation: SessionGeneration, operation: u64, approved: bool) {
        let (receiver, to_source) = (&mut self.receiver, &mut self.receiver_to_source);
        let output = receiver.approve_pairing(generation, operation, approved, |frame| {
            to_source.push_back(frame.to_vec());
            Ok(())
        });
        self.receiver_events.extend(output.events);
        if let Some(error) = output.error {
            self.receiver_events.push(UiEvent::Error(error));
        }
    }

    pub fn fail_responder_final_ack(&mut self) -> bool {
        self.start();
        self.pump(false);
        let Some((generation, operation)) = self.pairing_request() else {
            return false;
        };
        self.approve(generation, operation, true);
        let Some(response) = drain_batch(&mut self.receiver_to_source) else {
            return false;
        };
        self.deliver_to_source(&response);
        let Some(auth) = drain_batch(&mut self.source_to_receiver) else {
            return false;
        };

        let mut failed = false;
        let (receiver, to_source) = (&mut self.receiver, &mut self.receiver_to_source);
        let output = receiver.receive(&auth, |frame| {
            if frame
                .get(6..)
                .is_some_and(|payload| payload.starts_with(b"{\"type\":\"auth_ack\""))
            {
                failed = true;
                return Err(std::io::Error::other("fixture final-ack write failure"));
            }
            to_source.push_back(frame.to_vec());
            Ok(())
        });
        self.receiver_events.extend(output.events);
        if let Some(error) = output.error {
            self.receiver_events.push(UiEvent::Error(error));
        }
        failed && output.error == Some(DriverError::TransportWrite)
    }

    pub fn pairing_request(&self) -> Option<(SessionGeneration, u64)> {
        self.receiver_events.iter().find_map(|event| match event {
            UiEvent::PairingRequested {
                generation,
                operation,
                ..
            } => Some((*generation, operation.get())),
            _ => None,
        })
    }

    pub fn ready(&self) -> bool {
        self.source.is_ready() && self.receiver.is_ready()
    }

    pub fn both_ready_events(&self) -> bool {
        has_ready(&self.source_events) && has_ready(&self.receiver_events)
    }

    pub fn load_source_secret(&self) -> Option<zeroize::Zeroizing<[u8; 32]>> {
        let peer = &self.source.peer_info()?.peer_id;
        self.source_credentials.load(peer).ok().flatten()
    }

    pub fn load_receiver_secret(&self) -> Option<zeroize::Zeroizing<[u8; 32]>> {
        let peer = &self.receiver.peer_info()?.peer_id;
        self.receiver_credentials.load(peer).ok().flatten()
    }
}

pub fn drain_batch(queue: &mut Link) -> Option<Vec<u8>> {
    if queue.is_empty() {
        return None;
    }
    let total = queue.iter().map(Vec::len).sum();
    let mut bytes = Vec::with_capacity(total);
    while let Some(frame) = queue.pop_front() {
        bytes.extend_from_slice(&frame);
    }
    Some(bytes)
}

pub fn has_ready(events: &[UiEvent]) -> bool {
    events
        .iter()
        .any(|event| matches!(event, UiEvent::Ready { .. }))
}
