use crate::verifier::{verify, VerifiedGrant, VerifyError, VerifyInput};
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::ptr;
use std::slice;
use std::str;

const STATUS_OK: u32 = 0;
const STATUS_NULL_POINTER: u32 = 100;
const STATUS_INPUT_LENGTH: u32 = 101;
const STATUS_UTF8: u32 = 102;
const STATUS_PANIC: u32 = 255;

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct ScCommercialVerifiedGrantV1 {
    pub grant: u32,
    pub validity: u32,
    pub issued_at_unix_seconds: u64,
    pub expires_at_unix_seconds: u64,
    pub offline_grace_until_unix_seconds: u64,
    pub grant_version: u64,
}

impl From<VerifiedGrant> for ScCommercialVerifiedGrantV1 {
    fn from(value: VerifiedGrant) -> Self {
        Self {
            grant: value.grant as u32,
            validity: value.validity as u32,
            issued_at_unix_seconds: value.issued_at,
            expires_at_unix_seconds: value.expires_at,
            offline_grace_until_unix_seconds: value.offline_grace_until,
            grant_version: value.grant_version,
        }
    }
}

fn error_status(error: VerifyError) -> u32 {
    error as u32
}

unsafe fn bounded_bytes<'a>(
    pointer: *const u8,
    length: usize,
    maximum: usize,
) -> Result<&'a [u8], u32> {
    if pointer.is_null() {
        return Err(STATUS_NULL_POINTER);
    }
    if length == 0 || length > maximum {
        return Err(STATUS_INPUT_LENGTH);
    }
    // SAFETY: The caller owns the readable range for the duration of this synchronous call. Length
    // is bounded above before construction and no reference escapes the function.
    Ok(unsafe { slice::from_raw_parts(pointer, length) })
}

#[no_mangle]
pub unsafe extern "C" fn sc_commercial_grant_verify_v1(
    token_ptr: *const u8,
    token_len: usize,
    public_key_ptr: *const u8,
    public_key_len: usize,
    issuer_ptr: *const u8,
    issuer_len: usize,
    audience_ptr: *const u8,
    audience_len: usize,
    device_thumbprint_ptr: *const u8,
    device_thumbprint_len: usize,
    wall_clock_unix_seconds: u64,
    last_trusted_server_unix_seconds: u64,
    out_grant: *mut ScCommercialVerifiedGrantV1,
) -> u32 {
    if out_grant.is_null() {
        return STATUS_NULL_POINTER;
    }
    // SAFETY: out_grant was checked non-null and the ABI requires one writable struct.
    unsafe { ptr::write(out_grant, ScCommercialVerifiedGrantV1::default()) };
    catch_unwind(AssertUnwindSafe(|| {
        let token = unsafe { bounded_bytes(token_ptr, token_len, 4096) }?;
        let public_key = unsafe { bounded_bytes(public_key_ptr, public_key_len, 65) }?;
        let issuer_bytes = unsafe { bounded_bytes(issuer_ptr, issuer_len, 256) }?;
        let audience_bytes = unsafe { bounded_bytes(audience_ptr, audience_len, 128) }?;
        let device_bytes =
            unsafe { bounded_bytes(device_thumbprint_ptr, device_thumbprint_len, 32) }?;
        if public_key.len() != 65 || device_bytes.len() != 32 {
            return Err(STATUS_INPUT_LENGTH);
        }
        let issuer = str::from_utf8(issuer_bytes).map_err(|_| STATUS_UTF8)?;
        let audience = str::from_utf8(audience_bytes).map_err(|_| STATUS_UTF8)?;
        let device_thumbprint: &[u8; 32] =
            device_bytes.try_into().map_err(|_| STATUS_INPUT_LENGTH)?;
        let verified = verify(VerifyInput {
            token,
            public_key_sec1: public_key,
            expected_issuer: issuer,
            expected_audience: audience,
            device_key_thumbprint: device_thumbprint,
            wall_clock_unix_seconds,
            last_trusted_server_unix_seconds,
        })
        .map_err(error_status)?;
        // SAFETY: out_grant remains caller-owned and valid for this synchronous call.
        unsafe { ptr::write(out_grant, verified.into()) };
        Ok::<u32, u32>(STATUS_OK)
    }))
    .map_or(STATUS_PANIC, |result| {
        result.unwrap_or_else(|status| status)
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn null_and_malformed_inputs_zero_output() {
        let mut output = ScCommercialVerifiedGrantV1 {
            grant: 99,
            validity: 99,
            issued_at_unix_seconds: 99,
            expires_at_unix_seconds: 99,
            offline_grace_until_unix_seconds: 99,
            grant_version: 99,
        };
        // SAFETY: This deliberately supplies a null token to exercise the ABI validation path; the
        // writable output points to a live local value.
        let status = unsafe {
            sc_commercial_grant_verify_v1(
                ptr::null(),
                1,
                ptr::null(),
                1,
                ptr::null(),
                1,
                ptr::null(),
                1,
                ptr::null(),
                1,
                0,
                0,
                &mut output,
            )
        };
        assert_eq!(status, STATUS_NULL_POINTER);
        assert_eq!(output.grant, 0);
        assert_eq!(output.grant_version, 0);

        // SAFETY: The output is intentionally null to prove the function rejects it before reading
        // any caller-provided input pointer.
        let status = unsafe {
            sc_commercial_grant_verify_v1(
                ptr::null(),
                0,
                ptr::null(),
                0,
                ptr::null(),
                0,
                ptr::null(),
                0,
                ptr::null(),
                0,
                0,
                0,
                ptr::null_mut(),
            )
        };
        assert_eq!(status, STATUS_NULL_POINTER);
    }
}
