//! Native consumer adapter over the canonical capability-intent v2 reducer.
use crate::credentials::Result;
use superconnect_core::capability::*;
use superconnect_core::collaboration_intent::*;
use superconnect_core::SessionGeneration;

#[derive(Default)]
pub struct Actions {
    pub outbound: Vec<String>,
    /// Caller reports session capability completion only after every outbound write completes.
    pub connected: bool,
}

pub fn development_profile(role: LocalRole) -> ProductCapabilityProfile {
    let bits = IntentCapabilitySet::EMPTY
        .with(IntentCapability::LocalRole(role))
        .with(IntentCapability::SourceTopology(SourceTopology::Mirror))
        .with(IntentCapability::SinkPresentation(
            SinkPresentation::Windowed,
        ))
        .with(IntentCapability::InputPolicy(InputPolicy::ViewOnly))
        .with(IntentCapability::TransportPreference(
            TransportPreference::Reliable,
        ))
        .with(IntentCapability::Topology(Topology::Direct));
    ProductCapabilityProfile::new(bits).expect("fixed development profile has all axes")
}

pub struct Capabilities {
    role: LocalRole,
    generation: SessionGeneration,
    wire_generation: Option<SessionGeneration>,
    started: bool,
    negotiation: Option<ScCapabilityNegotiationV2>,
}
impl Capabilities {
    pub fn new(role: LocalRole, generation: SessionGeneration) -> Result<Self> {
        if !matches!(role, LocalRole::Source | LocalRole::Sink) || generation.get() == 0 {
            return Err("invalid development capability role/generation");
        }
        Ok(Self {
            role,
            generation,
            wire_generation: None,
            started: false,
            negotiation: None,
        })
    }
    fn profile_wire(&self, generation: SessionGeneration) -> Result<String> {
        let profile = CapabilityIntentProfileWireMessageV2::try_from_product_profile(
            generation,
            self.role,
            development_profile(self.role),
        )
        .map_err(|_| "local profile invalid")?;
        encode_capability_intent_profile_wire_v2(profile).map_err(|_| "profile encoding failed")
    }
    pub fn start(&mut self) -> Result<Actions> {
        if self.started {
            return Err("capability commit already started");
        }
        self.started = true;
        Ok(Actions {
            outbound: if self.role == LocalRole::Source {
                vec![self.profile_wire(self.generation)?]
            } else {
                vec![]
            },
            connected: false,
        })
    }
    pub fn peer_profile(&mut self, bytes: &[u8]) -> Result<Actions> {
        if !self.started || self.negotiation.is_some() {
            return Err("unexpected peer profile");
        }
        let peer =
            decode_capability_intent_profile_wire_v2(bytes).map_err(|_| "peer profile invalid")?;
        let expected_peer = if self.role == LocalRole::Source {
            LocalRole::Sink
        } else {
            LocalRole::Source
        };
        if peer.sender_role() != expected_peer {
            return Err("peer role mismatch");
        }
        if self.role == LocalRole::Source && peer.generation() != self.generation {
            return Err("stale peer profile");
        }
        let generation = peer.generation();
        let draft = SessionIntentDraft::new(
            self.role,
            SourceTopology::Mirror,
            SinkPresentation::Windowed,
            InputPolicy::ViewOnly,
            TransportPreference::Reliable,
            Topology::Direct,
        );
        let side = if self.role == LocalRole::Source {
            NegotiationSide::Offerer
        } else {
            NegotiationSide::Selector
        };
        let config = IntentNegotiationConfig::new(
            generation,
            side,
            expected_peer,
            development_profile(self.role),
            peer.peer_profile(),
            draft,
        )
        .map_err(|_| "peer lacks required view-only capability")?;
        self.negotiation = Some(ScCapabilityNegotiationV2::new(config));
        self.wire_generation = Some(generation);
        let mut result = Actions::default();
        if self.role == LocalRole::Sink {
            result.outbound.push(self.profile_wire(generation)?);
        }
        let actions = self.apply(IntentNegotiationEvent::PeerHello {
            generation,
            negotiation_version: Some(2),
        })?;
        result.outbound.extend(actions.outbound);
        result.connected = actions.connected;
        Ok(result)
    }
    pub fn peer_message(&mut self, bytes: &[u8]) -> Result<Actions> {
        let message =
            decode_capability_intent_wire_v2(bytes).map_err(|_| "capability message invalid")?;
        if Some(message.generation) != self.wire_generation {
            return Err("stale capability generation");
        }
        let event = message
            .try_into_event()
            .map_err(|_| "invalid capability event")?;
        self.apply(event)
    }
    fn apply(&mut self, event: IntentNegotiationEvent) -> Result<Actions> {
        let owner = self
            .negotiation
            .as_mut()
            .ok_or("capability message preceded profile")?;
        let effects = owner.apply(event);
        let mut output = Actions::default();
        for effect in effects.iter() {
            let event = match *effect {
                IntentNegotiationEffect::SendOffer(value) => {
                    Some(IntentNegotiationEvent::Offer(value))
                }
                IntentNegotiationEffect::SendSelection(value) => {
                    Some(IntentNegotiationEvent::Selection(value))
                }
                IntentNegotiationEffect::SendCommit(value) => {
                    Some(IntentNegotiationEvent::Commit(value))
                }
                IntentNegotiationEffect::Connected(binding) => {
                    if binding.local_intent.input_policy() != InputPolicy::ViewOnly {
                        return Err("development connection is not view-only");
                    }
                    output.connected = true;
                    None
                }
                IntentNegotiationEffect::Committed(_) => None,
                IntentNegotiationEffect::Rejected(_) | IntentNegotiationEffect::Fatal(_) => {
                    return Err("capability negotiation rejected")
                }
            };
            if let Some(event) = event {
                let value = CapabilityIntentWireMessageV2::try_from_event(event)
                    .map_err(|_| "capability effect encoding failed")?;
                output.outbound.push(
                    encode_capability_intent_wire_v2(value)
                        .map_err(|_| "capability wire encoding failed")?,
                );
            }
        }
        Ok(output)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn two_real_rust_consumers_negotiate_view_only_using_source_wire_generation() {
        let mut source = Capabilities::new(LocalRole::Source, SessionGeneration::new(7)).unwrap();
        let mut sink = Capabilities::new(LocalRole::Sink, SessionGeneration::new(31)).unwrap();
        assert!(sink.start().unwrap().outbound.is_empty());
        let profile = source.start().unwrap().outbound.remove(0);
        let reply = sink
            .peer_profile(profile.as_bytes())
            .unwrap()
            .outbound
            .remove(0);
        let offer = source
            .peer_profile(reply.as_bytes())
            .unwrap()
            .outbound
            .remove(0);
        let selected = sink.peer_message(offer.as_bytes()).unwrap();
        assert!(!selected.connected);
        let committed = source
            .peer_message(selected.outbound[0].as_bytes())
            .unwrap();
        assert!(committed.connected);
        assert!(
            sink.peer_message(committed.outbound[0].as_bytes())
                .unwrap()
                .connected
        );
        let duplicate = sink.peer_message(committed.outbound[0].as_bytes()).unwrap();
        assert!(!duplicate.connected && duplicate.outbound.is_empty());
    }
    #[test]
    fn wrong_role_and_stale_generation_do_not_commit() {
        let mut source = Capabilities::new(LocalRole::Source, SessionGeneration::new(7)).unwrap();
        let own = source.start().unwrap().outbound.remove(0);
        assert!(source.peer_profile(own.as_bytes()).is_err());
        let wrong = CapabilityIntentProfileWireMessageV2::try_from_product_profile(
            SessionGeneration::new(8),
            LocalRole::Sink,
            development_profile(LocalRole::Sink),
        )
        .unwrap();
        let text = encode_capability_intent_profile_wire_v2(wrong).unwrap();
        assert!(source.peer_profile(text.as_bytes()).is_err());
    }
}
