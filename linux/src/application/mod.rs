//! Native desktop orchestration; protocol decisions remain in the portable Core.
mod media;
mod progress;
mod runtime;
pub mod types;
mod worker;
pub use runtime::ApplicationRuntime;
pub use types::*;
