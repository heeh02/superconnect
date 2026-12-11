//! Native effects adapter over Core's canonical HELLO -> Auth -> Record -> Capability flow.
//!
//! The driver owns one ScSecureConnection and never retains a transport callback. Every writer
//! supplied to a method must synchronously write the entire frame before returning Ok(()).

mod admission;
mod artifacts;
mod auth_effects;
mod capabilities_flow;
mod control_ingress;
mod driver;
mod effects;
mod handshake_ingress;
mod ingress;
mod media;
mod progress;
mod types;
mod wire_effects;

#[cfg(test)]
mod tests;

pub use driver::{AdmissionPool, SessionDriver};
pub use types::{DriverConfig, DriverError, DriverOutput, PeerInfo, Role, UiEvent};
