use serde::Deserialize;

pub(crate) const MAX_OFFLINE_GRACE_SECONDS: u64 = 14 * 24 * 60 * 60;
pub(crate) const MAX_FUTURE_SKEW_SECONDS: u64 = 5 * 60;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
#[repr(u32)]
pub enum Grant {
    Supporter = 1,
    AllDevice = 2,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
#[repr(u32)]
pub enum Validity {
    Online = 1,
    OfflineGrace = 2,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Header {
    pub alg: String,
    pub typ: String,
    pub kid: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Claims {
    pub iss: String,
    pub sub: String,
    pub aud: String,
    pub cnf: String,
    pub grant: String,
    pub iat: u64,
    pub exp: u64,
    pub grace_until: u64,
    pub ver: u64,
    pub jti: String,
}

pub(crate) fn valid_identifier(value: &str, max: usize) -> bool {
    !value.is_empty()
        && value.len() <= max
        && value.chars().all(|character| !character.is_control())
}
