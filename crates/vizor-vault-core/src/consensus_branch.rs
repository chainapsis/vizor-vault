//! Closed rule eras and the exact consensus branch each transaction commits to.

use zcash_protocol::consensus::{BlockHeight, BranchId, NetworkUpgrade, Parameters};

use crate::{Error, NetworkId, bounded, network_params};

/// The node's maximum transaction expiry height.
pub(crate) const MAX_EXPIRY_HEIGHT: u32 = 499_999_999;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SupportedConsensusBranch {
    Nu6_3,
    Nu7,
    Nu8,
    Nu9,
}

impl SupportedConsensusBranch {
    /// Latest signable upgrade on both public networks. Common 8 recognizes
    /// NU9 but publishes no activation height for either network yet.
    pub const fn latest() -> Self {
        Self::Nu8
    }

    pub const fn display_name(self) -> &'static str {
        match self {
            Self::Nu6_3 => "NU6.3",
            Self::Nu7 => "NU7",
            Self::Nu8 => "NU8",
            Self::Nu9 => "NU9",
        }
    }

    pub fn validate_expiry(self, network: NetworkId, expiry: u32) -> Result<(), Error> {
        match self {
            Self::Nu6_3 => return Ok(()),
            Self::Nu7 if expiry == 0 => return Ok(()),
            Self::Nu7 => {
                let activation = network_params(network)
                    .activation_height(NetworkUpgrade::Nu7)
                    .ok_or(Error::UnsupportedConsensusBranch)?;
                if expiry < u32::from(activation) {
                    return Err(Error::ConsensusBranchExpiry);
                }
            }
            Self::Nu8 | Self::Nu9 => {
                self.v7_target(&network_params(network), expiry)?;
            }
        }
        Ok(())
    }

    pub(crate) fn supports_v7(self) -> bool {
        matches!(self, Self::Nu8 | Self::Nu9)
    }

    /// Use the exact branch's first possible mining height. A missing schedule
    /// cannot be inferred from an untrusted PCZT or the previous upgrade.
    pub(crate) fn v7_target(
        self,
        params: &impl Parameters,
        expiry: u32,
    ) -> Result<BlockHeight, Error> {
        let upgrade = match self {
            Self::Nu8 => NetworkUpgrade::Nu8,
            Self::Nu9 => NetworkUpgrade::Nu9,
            Self::Nu6_3 | Self::Nu7 => return Err(Error::UnsupportedConsensusBranch),
        };
        if expiry == 0 || expiry > MAX_EXPIRY_HEIGHT {
            return Err(Error::ExpiryOutOfRange);
        }
        let floor = params
            .activation_height(upgrade)
            .ok_or(Error::UnsupportedConsensusBranch)?;
        if expiry < u32::from(floor) {
            return Err(Error::ConsensusBranchExpiry);
        }
        Ok(floor)
    }
}

impl TryFrom<u32> for SupportedConsensusBranch {
    type Error = Error;

    fn try_from(raw: u32) -> Result<Self, Self::Error> {
        match BranchId::try_from(raw) {
            Ok(BranchId::Nu6_3) => Ok(Self::Nu6_3),
            Ok(BranchId::Nu7) => Ok(Self::Nu7),
            Ok(BranchId::Nu8) => Ok(Self::Nu8),
            Ok(BranchId::Nu9) => Ok(Self::Nu9),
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
            SupportedConsensusBranch::Nu9 => Self::Nu9,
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
            let raw = *pczt.global().consensus_branch_id();
            // NU9 admission is limited to the v7 payment path.
            if raw == u32::from(BranchId::Nu9) {
                return Err(Error::UnsupportedConsensusBranch);
            }
            raw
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
