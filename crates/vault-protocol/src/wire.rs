//! Product-neutral names for the current wire families.

use std::sync::LazyLock;

pub const PROTOCOL_NAMESPACE: &str = "vv";
/// Maximum bytes inspected for the type header, including the bridge prefix.
pub const MAX_UR_TYPE_HEADER_BYTES: usize = 32;

/// Type-only classification is not message validation or a signing grant.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
#[repr(u32)]
pub enum UrMessageType {
    Unknown = 0,
    Account = 1,
    RoundRequest = 4,
    RoundResponse = 5,
    // 8 and 9 are native classification codes for refused headers.
}

static PCZT_PREFIX: LazyLock<String> = LazyLock::new(|| format!("{PROTOCOL_NAMESPACE}:"));
static ONE_TIME_IVK_KEY: LazyLock<String> =
    LazyLock::new(|| format!("{PROTOCOL_NAMESPACE}:one_time_ivk"));
static GOVERNANCE_KEY: LazyLock<String> =
    LazyLock::new(|| format!("{PROTOCOL_NAMESPACE}:governance"));

impl UrMessageType {
    /// The families carried by [`crate::Message`].
    pub const ALL: [Self; 3] = [Self::Account, Self::RoundRequest, Self::RoundResponse];

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Unknown => "",
            Self::Account => "vv-account",
            Self::RoundRequest => "vv-round-request",
            Self::RoundResponse => "vv-round-response",
        }
    }

    pub fn from_ur_type(name: &str) -> Self {
        Self::ALL
            .into_iter()
            .find(|kind| kind.as_str() == name)
            .unwrap_or(Self::Unknown)
    }

    pub const fn is_request(self) -> bool {
        matches!(self, Self::RoundRequest)
    }
}

/// The ASCII encoding only exists on the native bridge. Classification never
/// substitutes for complete frame, checksum and message validation.
pub fn ur_message_type(fragment: &str) -> UrMessageType {
    ur_message_type_bytes(fragment.as_bytes())
}
pub fn ur_message_type_bytes(fragment: &[u8]) -> UrMessageType {
    if fragment.len() < 11 || !fragment[..9].eq_ignore_ascii_case(b"VQ:080110") {
        return UrMessageType::Unknown;
    }
    match &fragment[9..11] {
        b"01" => UrMessageType::Account,
        b"04" => UrMessageType::RoundRequest,
        b"05" => UrMessageType::RoundResponse,
        _ => UrMessageType::Unknown,
    }
}
pub fn is_protocol_ur_type_bytes(fragment: &[u8]) -> bool {
    fragment
        .get(..5)
        .is_some_and(|prefix| prefix.eq_ignore_ascii_case(b"VQ:08"))
}
pub fn is_protocol_ur_type(fragment: &str) -> bool {
    is_protocol_ur_type_bytes(fragment.as_bytes())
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
