//! Closed rule eras and the exact consensus branch each transaction commits to.

use zcash_protocol::consensus::{BranchId, NetworkUpgrade, Parameters as _};

use crate::{Error, NetworkId, bounded, network_params};

/// The node's maximum transaction expiry height.
const MAX_EXPIRY_HEIGHT: u32 = 499_999_999;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SupportedConsensusBranch {
    Nu6_3,
    Nu7,
    Nu8,
}

impl SupportedConsensusBranch {
    /// The latest supported upgrade for public metadata. Admission uses the PCZT.
    pub const fn latest() -> Self {
        Self::Nu8
    }

    pub const fn display_name(self) -> &'static str {
        match self {
            Self::Nu6_3 => "NU6.3",
            Self::Nu7 => "NU7",
            Self::Nu8 => "NU8",
        }
    }

    pub fn validate_expiry(self, network: NetworkId, expiry: u32) -> Result<(), Error> {
        if self == Self::Nu7 && expiry != 0 {
            let activation = network_params(network)
                .activation_height(NetworkUpgrade::Nu7)
                .ok_or(Error::UnsupportedConsensusBranch)?;
            if expiry < u32::from(activation) {
                return Err(Error::ConsensusBranchExpiry);
            }
        }
        if self == Self::Nu8 {
            // Zero (no expiry) and anything above the node's maximum are refused as
            // out of range. An expiry below NU8 activation expires before NU8 starts.
            if expiry == 0 || expiry > MAX_EXPIRY_HEIGHT {
                return Err(Error::ExpiryOutOfRange);
            }
            let params = network_params(network);
            let floor = params
                .activation_height(NetworkUpgrade::Nu8)
                .ok_or(Error::UnsupportedConsensusBranch)?;
            if expiry < u32::from(floor) {
                return Err(Error::ConsensusBranchExpiry);
            }
        }
        Ok(())
    }
}

impl TryFrom<u32> for SupportedConsensusBranch {
    type Error = Error;

    fn try_from(raw: u32) -> Result<Self, Self::Error> {
        match BranchId::try_from(raw) {
            Ok(BranchId::Nu6_3) => Ok(Self::Nu6_3),
            Ok(BranchId::Nu7) => Ok(Self::Nu7),
            Ok(BranchId::Nu8) => Ok(Self::Nu8),
            _ => Err(Error::UnsupportedConsensusBranch),
        }
    }
}

impl From<SupportedConsensusBranch> for BranchId {
    fn from(value: SupportedConsensusBranch) -> Self {
        match value {
            SupportedConsensusBranch::Nu6_3 => Self::Nu6_3,
            SupportedConsensusBranch::Nu7 => Self::Nu7,
            SupportedConsensusBranch::Nu8 => Self::Nu8,
        }
    }
}

impl From<SupportedConsensusBranch> for u32 {
    fn from(value: SupportedConsensusBranch) -> Self {
        u32::from(BranchId::from(value))
    }
}

/// An admitted transaction's validation rules and exact signing domain.
/// Keep both fields private so callers cannot pair rules with an unapproved ID.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct TransactionBranch {
    rules: SupportedConsensusBranch,
    raw: u32,
}

impl TransactionBranch {
    pub const fn rules(self) -> SupportedConsensusBranch {
        self.rules
    }

    /// The original PCZT branch ID for exact comparisons, signing and review.
    pub const fn raw(self) -> u32 {
        self.raw
    }

    /// The pinned transaction library requires a typed branch ID for effects.
    pub(crate) fn signing_id(self) -> Result<BranchId, Error> {
        BranchId::try_from(self.raw).map_err(|_| Error::UnsupportedConsensusBranch)
    }

    pub fn from_pczt(bytes: &[u8], max_bytes: usize) -> Result<Self, Error> {
        // Each encoding must pass its allocation-bounded parser before admission.
        let raw = if crate::spend::v7::is_v3(bytes) {
            crate::spend::v7::preflight_any_network(bytes, max_bytes)?
        } else {
            let pczt = bounded::inspect(bytes, max_bytes)?.into_legacy()?;
            *pczt.global().consensus_branch_id()
        };
        Self::try_from(raw)
    }
}

impl TryFrom<u32> for TransactionBranch {
    type Error = Error;

    fn try_from(raw: u32) -> Result<Self, Self::Error> {
        Ok(Self {
            rules: SupportedConsensusBranch::try_from(raw)?,
            raw,
        })
    }
}

impl From<SupportedConsensusBranch> for TransactionBranch {
    fn from(rules: SupportedConsensusBranch) -> Self {
        Self {
            rules,
            raw: rules.into(),
        }
    }
}
