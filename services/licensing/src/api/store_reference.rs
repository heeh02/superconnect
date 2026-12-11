use super::{AuthenticatedAccount, LicenseApiError};
use crate::domain::{ApplyOutcome, VerifiedStoreEvent};
use crate::store_validation::AppGalleryApplication;
use serde::{Deserialize, Serialize};
use zeroize::Zeroize;

const MAX_REQUEST_BYTES: usize = 8 * 1024;
const MAX_IDENTIFIER_BYTES: usize = 256;
const MAX_PURCHASE_TOKEN_BYTES: usize = 256;

#[derive(Deserialize)]
#[serde(tag = "storefront", deny_unknown_fields)]
enum WireStoreReference {
    #[serde(rename = "app-store")]
    AppStore {
        #[serde(rename = "transactionId")]
        transaction_id: String,
    },
    #[serde(rename = "appgallery")]
    AppGallery {
        application: WireAppGalleryApplication,
        #[serde(rename = "purchaseOrderId")]
        purchase_order_id: String,
        #[serde(rename = "purchaseToken")]
        purchase_token: String,
        #[serde(rename = "productId")]
        product_id: String,
    },
    #[serde(rename = "microsoft-store")]
    MicrosoftStore {
        #[serde(rename = "offerToken")]
        offer_token: String,
    },
    #[serde(rename = "approved-direct-checkout")]
    ApprovedDirectCheckout {
        #[serde(rename = "checkoutSessionId")]
        checkout_session_id: String,
    },
}

impl Drop for WireStoreReference {
    fn drop(&mut self) {
        match self {
            Self::AppStore { transaction_id } => transaction_id.zeroize(),
            Self::AppGallery {
                purchase_order_id,
                purchase_token,
                product_id,
                ..
            } => {
                purchase_order_id.zeroize();
                purchase_token.zeroize();
                product_id.zeroize();
            }
            Self::MicrosoftStore { offer_token } => offer_token.zeroize(),
            Self::ApprovedDirectCheckout {
                checkout_session_id,
            } => checkout_session_id.zeroize(),
        }
    }
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "lowercase")]
enum WireAppGalleryApplication {
    Android,
    Harmonyos,
}

enum StoreReference {
    AppStore {
        transaction_id: String,
    },
    AppGallery {
        application: AppGalleryApplication,
        purchase_order_id: String,
        purchase_token: String,
        product_id: String,
    },
    MicrosoftStore {
        offer_token: String,
    },
    ApprovedDirectCheckout {
        checkout_session_id: String,
    },
}

impl Drop for StoreReference {
    fn drop(&mut self) {
        match self {
            Self::AppStore { transaction_id } => transaction_id.zeroize(),
            Self::AppGallery {
                purchase_order_id,
                purchase_token,
                product_id,
                ..
            } => {
                purchase_order_id.zeroize();
                purchase_token.zeroize();
                product_id.zeroize();
            }
            Self::MicrosoftStore { offer_token } => offer_token.zeroize(),
            Self::ApprovedDirectCheckout {
                checkout_session_id,
            } => checkout_session_id.zeroize(),
        }
    }
}

pub struct StoreReferenceRequest(StoreReference);

impl StoreReferenceRequest {
    pub fn decode(bytes: &[u8]) -> Result<Self, LicenseApiError> {
        if bytes.is_empty() || bytes.len() > MAX_REQUEST_BYTES {
            return Err(LicenseApiError::Input);
        }
        let mut wire: WireStoreReference =
            serde_json::from_slice(bytes).map_err(|_| LicenseApiError::Input)?;
        let reference = match &mut wire {
            WireStoreReference::AppStore { transaction_id } => {
                require_identifier(transaction_id, MAX_IDENTIFIER_BYTES)?;
                StoreReference::AppStore {
                    transaction_id: std::mem::take(transaction_id),
                }
            }
            WireStoreReference::AppGallery {
                application,
                purchase_order_id,
                purchase_token,
                product_id,
            } => {
                require_identifier(purchase_order_id, MAX_IDENTIFIER_BYTES)?;
                require_identifier(purchase_token, MAX_PURCHASE_TOKEN_BYTES)?;
                require_identifier(product_id, MAX_IDENTIFIER_BYTES)?;
                StoreReference::AppGallery {
                    application: match application {
                        WireAppGalleryApplication::Android => AppGalleryApplication::Android,
                        WireAppGalleryApplication::Harmonyos => AppGalleryApplication::HarmonyOs,
                    },
                    purchase_order_id: std::mem::take(purchase_order_id),
                    purchase_token: std::mem::take(purchase_token),
                    product_id: std::mem::take(product_id),
                }
            }
            WireStoreReference::MicrosoftStore { offer_token } => {
                require_identifier(offer_token, MAX_IDENTIFIER_BYTES)?;
                StoreReference::MicrosoftStore {
                    offer_token: std::mem::take(offer_token),
                }
            }
            WireStoreReference::ApprovedDirectCheckout {
                checkout_session_id,
            } => {
                require_identifier(checkout_session_id, MAX_IDENTIFIER_BYTES)?;
                StoreReference::ApprovedDirectCheckout {
                    checkout_session_id: std::mem::take(checkout_session_id),
                }
            }
        };
        Ok(Self(reference))
    }

    pub fn view(&self) -> StoreReferenceView<'_> {
        match &self.0 {
            StoreReference::AppStore { transaction_id } => {
                StoreReferenceView::AppStore { transaction_id }
            }
            StoreReference::AppGallery {
                application,
                purchase_order_id,
                purchase_token,
                product_id,
            } => StoreReferenceView::AppGallery {
                application: *application,
                purchase_order_id,
                purchase_token,
                product_id,
            },
            StoreReference::MicrosoftStore { offer_token } => {
                StoreReferenceView::MicrosoftStore { offer_token }
            }
            StoreReference::ApprovedDirectCheckout {
                checkout_session_id,
            } => StoreReferenceView::ApprovedDirectCheckout {
                checkout_session_id,
            },
        }
    }
}

#[derive(Clone, Copy)]
pub enum StoreReferenceView<'a> {
    AppStore {
        transaction_id: &'a str,
    },
    AppGallery {
        application: AppGalleryApplication,
        purchase_order_id: &'a str,
        purchase_token: &'a str,
        product_id: &'a str,
    },
    MicrosoftStore {
        offer_token: &'a str,
    },
    ApprovedDirectCheckout {
        checkout_session_id: &'a str,
    },
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum StoreGatewayError {
    Input,
    Rejected,
    Unavailable,
}

pub trait StoreEventGateway: Send + Sync + 'static {
    fn verify(
        &self,
        principal: &AuthenticatedAccount,
        request: &StoreReferenceRequest,
    ) -> Result<VerifiedStoreEvent, StoreGatewayError>;
}

pub(crate) struct StoreReferenceResponse {
    outcome: ApplyOutcome,
    authenticated_server_time_unix_seconds: u64,
}

impl StoreReferenceResponse {
    pub(crate) fn new(outcome: ApplyOutcome, server_time: u64) -> Self {
        Self {
            outcome,
            authenticated_server_time_unix_seconds: server_time,
        }
    }

    pub(crate) fn encode_json(&self) -> Result<Vec<u8>, LicenseApiError> {
        #[derive(Serialize)]
        #[serde(rename_all = "camelCase")]
        struct Response {
            contract: &'static str,
            verified: bool,
            changed: bool,
            authenticated_server_time_unix_seconds: u64,
        }
        serde_json::to_vec(&Response {
            contract: "SC-LICENSE-HTTP-v1",
            verified: true,
            changed: self.outcome.changed,
            authenticated_server_time_unix_seconds: self.authenticated_server_time_unix_seconds,
        })
        .map_err(|_| LicenseApiError::Serialization)
    }
}

fn require_identifier(value: &str, maximum: usize) -> Result<(), LicenseApiError> {
    if value.is_empty()
        || value.len() > maximum
        || value.chars().any(|character| character.is_control())
    {
        return Err(LicenseApiError::Input);
    }
    Ok(())
}
