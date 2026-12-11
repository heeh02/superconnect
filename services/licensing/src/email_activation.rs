//! Passwordless email-account activation without entitlement authority.

mod key;
mod owner;
mod resend;
mod session;
mod store;
mod wire;

pub use key::{EmailActivationKey, EmailActivationKeyError};
pub use owner::{
    EmailActivationError, EmailActivationOwner, EmailCodeDelivery, EmailCodeDeliveryError,
    EmailCodeDeliveryStatus, EmailCodeDispatch,
};
pub use resend::{
    ResendApiCredential, ResendConfigurationError, ResendEmailDelivery, ResendEmailHttpTransport,
    ResendEmailTransport, ResendTransportError,
};
pub use session::{EmailSessionAuthenticator, EmailSessionResponse};
pub(crate) use wire::normalize_email;
pub use wire::{
    EmailActivationWireError, EmailCodeRequest, EmailCodeResponse, EmailSessionRequest,
};
