//! Platform-neutral source/capture lifecycle decisions.
//!
//! Drivers own capture objects, encoders, queues, tasks, and callbacks. This
//! reducer owns only generation-scoped lifecycle state and emits bounded pull
//! effects for those drivers to execute.

mod effect;
mod reducer;
mod transitions;
mod types;

pub use effect::*;
pub use reducer::ScSourceLifecycle;
pub use types::*;
