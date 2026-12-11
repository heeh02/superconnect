//! Transport-independent reliable-anchor recovery transactions.
//!
//! The reducer owns only bounded values and emits effects. Reliable-anchor work
//! and the optional auxiliary route remain external concerns.

mod effects;
mod keyframe_request_wire;
mod reducer;
mod receiver;
mod types;
mod video_config_wire;
mod wire;

pub use crate::media_ledger::{SourceFrameId, StreamGeneration};
pub use effects::*;
pub use keyframe_request_wire::*;
pub use reducer::ScMediaRecovery;
pub use receiver::*;
pub use types::*;
pub use video_config_wire::*;
pub use wire::*;
