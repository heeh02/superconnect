//! Platform-neutral receiver-listener lifecycle and retry policy.
//!
//! The reducer owns only bounded scalar state. Drivers retain endpoint data,
//! listener objects, timers, executors, and platform callbacks.

mod effects;
mod reducer;
mod transitions;
mod types;

pub use effects::*;
pub use reducer::ScListenerLifecycle;
pub use types::*;
