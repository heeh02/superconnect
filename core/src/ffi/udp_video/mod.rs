mod packet;
mod reassembly;
mod types;

pub use packet::*;
pub use reassembly::*;
pub use types::*;

use super::{
    checked_byte_range, pointer_is_aligned, ScStatus, SC_FRAME_TOO_LARGE, SC_INVALID_ARGUMENT,
};
use std::{mem::size_of, slice};

fn valid_output<T>(pointer: *mut T) -> bool {
    !pointer.is_null()
        && pointer_is_aligned(pointer)
        && checked_byte_range(pointer.cast(), size_of::<T>()).is_some()
}

unsafe fn input<'a>(bytes: *const u8, length: usize, limit: usize) -> Result<&'a [u8], ScStatus> {
    if length > limit {
        return Err(SC_FRAME_TOO_LARGE);
    }
    if checked_byte_range(bytes, length).is_none() {
        return Err(SC_INVALID_ARGUMENT);
    }
    Ok(if length == 0 {
        &[]
    } else {
        slice::from_raw_parts(bytes, length)
    })
}
