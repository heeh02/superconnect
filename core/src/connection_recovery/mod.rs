//! Platform-neutral connection recovery policy.
//!
//! This reducer owns only bounded value state. Drivers observe paths, discover
//! endpoints, dial, schedule timers, and execute the returned effects.

mod effects;
mod reducer;
mod transitions;
mod types;

pub use effects::*;
pub use reducer::ScConnectionRecovery;
pub use types::*;
