//! Effect-free receiver workspace projection.
//!
//! Native drivers publish typed listener, admission, session, media, and input facts. This reducer
//! owns generation fencing and the shared phase/control/recovery snapshot. It never owns UI copy,
//! a platform object, a clock, or an executable recovery action.

mod reducer;
mod types;

pub use reducer::ScReceiverPresentation;
pub use types::*;
