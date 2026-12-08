//! Product-neutral names for the current wire families.

use std::sync::LazyLock;

pub const PROTOCOL_NAMESPACE: &str = "vv";
/// Maximum bytes inspected for the type header, including `ur:` and `/`.
pub const MAX_UR_TYPE_HEADER_BYTES: usize = 32;

/// Type-only classification is not message validation or a signing grant.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
#[repr(u32)]
pub enum UrMessageType {
    Unknown = 0,
    Account = 1,
    RoundRequest = 4,
    RoundResponse = 5,
    // 2, 3, 6, 7 and 8 are native classification codes for refused headers.
    PqRequest = 9,
    PqResponse = 10,
    PqKeysRequest = 11,
    PqKeysResponse = 12,
}

static PCZT_PREFIX: LazyLock<String> = LazyLock::new(|| format!("{PROTOCOL_NAMESPACE}:"));
static ONE_TIME_IVK_KEY: LazyLock<String> =
    LazyLock::new(|| format!("{PROTOCOL_NAMESPACE}:one_time_ivk"));
static GOVERNANCE_KEY: LazyLock<String> =
    LazyLock::new(|| format!("{PROTOCOL_NAMESPACE}:governance"));

impl UrMessageType {
    /// The families carried by [`crate::Message`].
    pub const ALL: [Self; 3] = [Self::Account, Self::RoundRequest, Self::RoundResponse];
    /// The families carried only by [`crate::pq_transparent`] and [`crate::pq_keys`].
    pub const PQ_TRANSPARENT: [Self; 4] = [
        Self::PqRequest,
        Self::PqResponse,
        Self::PqKeysRequest,
        Self::PqKeysResponse,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Unknown => "",
            Self::Account => "vv-account",
            Self::RoundRequest => "vv-round-request",
            Self::RoundResponse => "vv-round-response",
            Self::PqRequest => "vv-pq-request",
            Self::PqResponse => "vv-pq-response",
            Self::PqKeysRequest => "vv-pq-keys-request",
            Self::PqKeysResponse => "vv-pq-keys-response",
        }
    }

    pub fn from_ur_type(name: &str) -> Self {
        Self::ALL
            .into_iter()
            .chain(Self::PQ_TRANSPARENT)
            .find(|kind| kind.as_str() == name)
            .unwrap_or(Self::Unknown)
    }

    pub const fn is_request(self) -> bool {
        matches!(
            self,
            Self::RoundRequest | Self::PqRequest | Self::PqKeysRequest
        )
    }

    /// Families whose QR codes hold uppercase text, which needs fewer modules.
    pub const fn is_uppercase(self) -> bool {
        matches!(self, Self::PqResponse | Self::PqKeysResponse)
    }

    pub const fn is_pq_transparent(self) -> bool {
        matches!(
            self,
            Self::PqRequest | Self::PqResponse | Self::PqKeysRequest | Self::PqKeysResponse
        )
    }
}

/// Classifies the bounded ASCII header only; payload validation and resource
/// accounting belong to the receiving session.
pub fn ur_message_type(fragment: &str) -> UrMessageType {
    ur_message_type_bytes(fragment.as_bytes())
}

pub fn ur_message_type_bytes(fragment: &[u8]) -> UrMessageType {
    let header = &fragment[..fragment.len().min(MAX_UR_TYPE_HEADER_BYTES)];
    let (rest, uppercase) = match header.strip_prefix(b"UR:") {
        Some(rest) => (rest, true),
        None => match header.strip_prefix(b"ur:") {
            Some(rest) => (rest, false),
            None => return UrMessageType::Unknown,
        },
    };
    let Some(end) = rest.iter().position(|byte| *byte == b'/') else {
        return UrMessageType::Unknown;
    };
    let Ok(name) = std::str::from_utf8(&rest[..end]) else {
        return UrMessageType::Unknown;
    };
    if !uppercase {
        return UrMessageType::from_ur_type(name);
    }
    match UrMessageType::from_ur_type(&name.to_ascii_lowercase()) {
        kind if kind.is_uppercase() => kind,
        _ => UrMessageType::Unknown,
    }
}

/// Recognizes only the bounded vendor type header, including unknown families.
/// This does not validate a payload or authorize an operation.
pub fn is_protocol_ur_type_bytes(fragment: &[u8]) -> bool {
    let header = &fragment[..fragment.len().min(MAX_UR_TYPE_HEADER_BYTES)];
    let Some(rest) = header.strip_prefix(b"ur:") else {
        return false;
    };
    let Some(end) = rest.iter().position(|byte| *byte == b'/') else {
        return false;
    };
    let name = &rest[..end];
    let Some(suffix) = name
        .strip_prefix(PROTOCOL_NAMESPACE.as_bytes())
        .and_then(|value| value.strip_prefix(b"-"))
    else {
        return false;
    };
    !suffix.is_empty()
        && suffix
            .iter()
            .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || *byte == b'-')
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

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn vendor_header_recognizes_unknown_families_without_granting_a_kind() {
        for kind in UrMessageType::ALL {
            assert!(is_protocol_ur_type(&format!("ur:{}/a", kind.as_str())));
        }
        assert!(is_protocol_ur_type("ur:vv-future/a"));
        assert_eq!(ur_message_type("ur:vv-future/a"), UrMessageType::Unknown);
        for value in [
            "ur:zos-sign-request/a",
            "ur:other-account/a",
            "ur:vv-/a",
            "ur:vv-FUTURE/a",
            "ur:vv-future",
            "ur:vv-future!a/a",
        ] {
            assert!(!is_protocol_ur_type(value), "{value}");
        }
        assert!(!is_protocol_ur_type(&format!(
            "ur:vv-{}/a",
            "a".repeat(MAX_UR_TYPE_HEADER_BYTES)
        )));
    }

    #[test]
    fn oversized_known_headers_preserve_receiver_resource_errors() {
        for kind in UrMessageType::ALL {
            let frame = format!(
                "ur:{}/{}",
                kind.as_str(),
                "a".repeat(crate::MAX_UR_FRAGMENT_BYTES)
            );
            assert_eq!(ur_message_type(&frame), kind);
            let mut receiver = crate::UrReassembler::new_for(kind);
            assert_eq!(
                receiver.receive(&frame, std::time::Duration::ZERO),
                Err(crate::Error::UrFragmentTooLarge(frame.len()))
            );
            let opaque_body = [format!("ur:{}/", kind.as_str()).as_bytes(), &[0xff; 4096]].concat();
            assert_eq!(ur_message_type_bytes(&opaque_body), kind);
        }
        assert_eq!(
            ur_message_type(&format!(
                "ur:{}{}/a",
                "a".repeat(MAX_UR_TYPE_HEADER_BYTES),
                PROTOCOL_NAMESPACE
            )),
            UrMessageType::Unknown
        );
        let non_ascii = format!("ur:{}/💀", UrMessageType::RoundRequest.as_str());
        assert_eq!(ur_message_type(&non_ascii), UrMessageType::RoundRequest);
        assert_eq!(
            crate::UrReassembler::new_requests().receive(&non_ascii, std::time::Duration::ZERO),
            Err(crate::Error::InvalidUrFraming)
        );
    }
}
