//! Native-only selection of one supported branch before exact policy validation.

use vault_core::{NetworkId, SupportedConsensusBranch, spend::SpendPolicy};

use crate::VaultNativeStatus;

pub(crate) fn branch_for_pczts<'a>(
    pczts: impl IntoIterator<Item = &'a [u8]>,
) -> Result<SupportedConsensusBranch, vault_core::Error> {
    let mut selected = None;
    for bytes in pczts {
        let branch = SupportedConsensusBranch::from_pczt(
            bytes,
            vault_core::spend::PROVISIONAL_MAX_SIGNER_PCZT_BYTES,
        )?;
        if selected.is_some_and(|expected| expected != branch) {
            // Both branches are supported; a Vault update cannot fix the mix.
            return Err(vault_core::Error::InvalidPczt(
                "mixed consensus branches".to_owned(),
            ));
        }
        selected = Some(branch);
    }
    selected.ok_or_else(|| vault_core::Error::InvalidPczt("empty request".to_owned()))
}

pub(crate) fn failure(error: vault_core::Error) -> VaultNativeStatus {
    match error {
        vault_core::Error::PcztTooLarge | vault_core::Error::CollectionTooLarge => {
            VaultNativeStatus::ResourceLimit
        }
        vault_core::Error::ConsensusBranchExpiry => VaultNativeStatus::ConsensusBranchExpiry,
        vault_core::Error::ExpiryOutOfRange => VaultNativeStatus::ExpiryOutOfRange,
        vault_core::Error::UnsupportedPcztEncoding
        | vault_core::Error::UnsupportedConsensusBranch => VaultNativeStatus::UnsupportedVersion,
        _ => VaultNativeStatus::InvalidInput,
    }
}

#[derive(Clone, Copy)]
pub(crate) enum RoundAdmission {
    Exact(SpendPolicy),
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
        request: &vault_protocol::signing_round::SigningRoundRequest,
    ) -> Result<SpendPolicy, VaultNativeStatus> {
        if request.network() != self.network() {
            return Err(VaultNativeStatus::NetworkMismatch);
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
                Ok(SpendPolicy::provisional_exact(network, branch))
            }
        }
    }
}

#[cfg(test)]
#[path = "branch_admission/tx1_profile_tests.rs"]
mod tx1_profile_tests;
