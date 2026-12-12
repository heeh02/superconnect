//! Small, bounded TCP effects shared by native Superconnect adapters.
//!
//! This crate owns TCP operations only. It does not parse protocol bytes, authenticate peers,
//! resolve names, or make pairing or input policy decisions.
pub mod ffi;
mod socket;
#[cfg(windows)]
mod socket_windows;
mod writer;

pub use socket::{
    AddressPolicy, CancelToken, ConnectOptions, ListenerOptions, StreamOptions, TcpListener,
    TcpStream, TransportError, TransportResult, WriteFailure, WriteProgress,
};
pub use writer::{
    BoundedWriter, Completion, CompletionStatus, QueueLimits, QueueSnapshot, SubmitError,
};
