//! Product-neutral names and independent versions for the current wire families.

use std::sync::LazyLock;

pub const PROTOCOL_NAMESPACE: &str = "zos";
pub const ACCOUNT_VERSION: u8 = 1;
pub const SIGN_REQUEST_VERSION: u8 = 1;
pub const SIGN_RESPONSE_VERSION: u8 = 1;
pub const ROUND_REQUEST_VERSION: u8 = 1;
pub const ROUND_RESPONSE_VERSION: u8 = 1;
pub const BATCH_REQUEST_VERSION: u8 = 1;
pub const BATCH_RESPONSE_VERSION: u8 = 1;

/// Type-only classification is not message validation or a signing grant.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
#[repr(u32)]
pub enum UrMessageType {
    Unknown = 0,
    Account = 1,
    SignRequest = 2,
    SignResponse = 3,
    RoundRequest = 4,
    RoundResponse = 5,
    BatchRequest = 6,
    BatchResponse = 7,
}

static UR_TYPES: LazyLock<[String; 7]> = LazyLock::new(|| {
    [
        "account",
        "sign-request",
        "sign-response",
        "round-request",
        "round-response",
        "batch-request",
        "batch-response",
    ]
    .map(|suffix| format!("{PROTOCOL_NAMESPACE}-{suffix}"))
});
static PCZT_PREFIX: LazyLock<String> = LazyLock::new(|| format!("{PROTOCOL_NAMESPACE}:"));
static ONE_TIME_IVK_KEY: LazyLock<String> =
    LazyLock::new(|| format!("{PROTOCOL_NAMESPACE}:one_time_ivk"));
static GOVERNANCE_KEY: LazyLock<String> =
    LazyLock::new(|| format!("{PROTOCOL_NAMESPACE}:governance"));

impl UrMessageType {
    pub const ALL: [Self; 7] = [
        Self::Account,
        Self::SignRequest,
        Self::SignResponse,
        Self::RoundRequest,
        Self::RoundResponse,
        Self::BatchRequest,
        Self::BatchResponse,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Unknown => "",
            _ => &UR_TYPES[self as usize - 1],
        }
    }

    pub fn from_ur_type(name: &str) -> Self {
        Self::ALL
            .into_iter()
            .find(|kind| kind.as_str() == name)
            .unwrap_or(Self::Unknown)
    }

    pub const fn is_request(self) -> bool {
        matches!(
            self,
            Self::SignRequest | Self::RoundRequest | Self::BatchRequest
        )
    }
}

pub fn ur_message_type(fragment: &str) -> UrMessageType {
    if fragment.is_empty() || fragment.len() > crate::MAX_UR_FRAGMENT_BYTES || !fragment.is_ascii()
    {
        return UrMessageType::Unknown;
    }
    let Some(rest) = fragment.strip_prefix("ur:") else {
        return UrMessageType::Unknown;
    };
    let Some((name, _)) = rest.split_once('/') else {
        return UrMessageType::Unknown;
    };
    UrMessageType::from_ur_type(name)
}

pub fn reserved_pczt_prefix() -> &'static str {
    &PCZT_PREFIX
}
pub fn one_time_ivk_key() -> &'static str {
    &ONE_TIME_IVK_KEY
}
pub fn governance_key() -> &'static str {
    &GOVERNANCE_KEY
}
