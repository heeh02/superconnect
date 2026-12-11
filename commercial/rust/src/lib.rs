#![deny(unsafe_op_in_unsafe_fn)]

mod claims;
mod ffi;
mod strict_json;
mod verifier;

pub use claims::{Grant, Validity};
pub use verifier::{verify, VerifiedGrant, VerifyError, VerifyInput};
