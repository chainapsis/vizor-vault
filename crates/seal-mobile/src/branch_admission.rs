//! Native-only selection of one supported branch before exact policy validation.

use seal_core::{NetworkId, SupportedConsensusBranch, spend_v2::SpendPolicyV2};

use crate::SealNativeStatus;

pub(crate) fn branch_for_pczts<'a>(
    pczts: impl IntoIterator<Item = &'a [u8]>,
) -> Result<SupportedConsensusBranch, seal_core::Error> {
    let mut selected = None;
    for bytes in pczts {
        let branch = SupportedConsensusBranch::from_pczt(
            bytes,
            seal_core::spend_v2::PROVISIONAL_MAX_SIGNER_PCZT_BYTES,
        )?;
        if selected.is_some_and(|expected| expected != branch) {
            return Err(seal_core::Error::UnsupportedConsensusBranch);
        }
        selected = Some(branch);
    }
    selected.ok_or(seal_core::Error::UnsupportedConsensusBranch)
}

pub(crate) fn failure(error: seal_core::Error) -> SealNativeStatus {
    match error {
        seal_core::Error::PcztTooLarge | seal_core::Error::CollectionTooLarge => {
            SealNativeStatus::ResourceLimit
        }
        seal_core::Error::ConsensusBranchExpiry => SealNativeStatus::ConsensusBranchExpiry,
        _ => SealNativeStatus::InvalidInput,
    }
}

#[derive(Clone, Copy)]
pub(crate) enum RoundAdmission {
    Exact(SpendPolicyV2),
    Supported(NetworkId),
}

impl RoundAdmission {
    pub(crate) fn network(self) -> NetworkId {
        match self {
            Self::Exact(policy) => policy.network,
            Self::Supported(network) => network,
        }
    }

    pub(crate) fn resolve(
        self,
        request: &seal_protocol::signing_round::SigningRoundRequest,
    ) -> Result<SpendPolicyV2, SealNativeStatus> {
        if request.network() != self.network() {
            return Err(SealNativeStatus::NetworkMismatch);
        }
        match self {
            Self::Exact(policy) => Ok(policy),
            Self::Supported(network) => {
                let branch = branch_for_pczts(
                    request
                        .children()
                        .iter()
                        .map(|child| child.request().pczt()),
                )
                .map_err(failure)?;
                Ok(SpendPolicyV2::provisional_exact(network, branch))
            }
        }
    }
}
