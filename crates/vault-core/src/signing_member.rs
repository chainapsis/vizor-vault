//! Internal purpose union for the existing ordered signing-round owner.

use crate::{
    bounded::{self, PcztPurpose},
    governance::{
        GovernanceReview, GovernanceValidationError, ValidatedVotingDelegation, validate_delegation,
    },
    signing_account::SigningAccountContext,
    spend_v2::{
        SignatureLocationV2, SpendError, SpendPolicyV2, SpendReviewV2, SpendScopeV2,
        ValidatedSpendV2, verify_spend_v2_response,
    },
};
use vault_protocol::{ReviewHash, SigningRequest, SigningResponse};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SigningPurpose {
    Payment,
    VotingDelegation,
}

/// Public display facts only. Neither variant grants signing authority.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SigningMemberReview<'a> {
    Payment(&'a SpendReviewV2),
    VotingDelegation(&'a GovernanceReview),
}

impl<'a> SigningMemberReview<'a> {
    pub fn payment(self) -> Option<&'a SpendReviewV2> {
        match self {
            Self::Payment(review) => Some(review),
            Self::VotingDelegation(_) => None,
        }
    }
    pub fn voting_delegation(self) -> Option<&'a GovernanceReview> {
        match self {
            Self::VotingDelegation(review) => Some(review),
            Self::Payment(_) => None,
        }
    }
}

pub(crate) enum ValidatedSigningMember {
    Payment(Box<ValidatedSpendV2>),
    VotingDelegation(Box<ValidatedVotingDelegation>),
}

pub(crate) enum MemberError {
    Spend(SpendError),
    Voting(GovernanceValidationError),
}
impl MemberError {
    pub(crate) fn is_resource(&self) -> bool {
        match self {
            Self::Spend(error) => crate::signing_round_verification::spend_error_is_resource(error),
            Self::Voting(error) => *error == GovernanceValidationError::Resource,
        }
    }
}

impl ValidatedSigningMember {
    pub(crate) fn sapling_scopes(
        &self,
    ) -> Result<std::collections::BTreeSet<crate::spend_v2::SaplingKeyScope>, MemberError> {
        match self {
            Self::Payment(value) => value.sapling_scopes().map_err(MemberError::Spend),
            Self::VotingDelegation(_) => Ok(std::collections::BTreeSet::new()),
        }
    }
    pub(crate) fn verify_sapling_proof_keys(
        &self,
        keys: &[vault_protocol::ScopedSaplingProofKey],
    ) -> Result<(), MemberError> {
        match self {
            Self::Payment(value) => value
                .verify_sapling_proof_keys(keys)
                .map_err(MemberError::Spend),
            Self::VotingDelegation(_) if keys.is_empty() => Ok(()),
            Self::VotingDelegation(_) => {
                Err(MemberError::Voting(GovernanceValidationError::Structure))
            }
        }
    }
    pub(crate) fn validate(
        context: &SigningAccountContext,
        policy: SpendPolicyV2,
        request: &SigningRequest,
    ) -> Result<Self, MemberError> {
        let purpose = bounded::inspect_purpose(request.pczt(), policy.max_signer_pczt_bytes)
            .map_err(|error| {
                MemberError::Voting(match error {
                    crate::Error::PcztTooLarge | crate::Error::CollectionTooLarge => {
                        GovernanceValidationError::Resource
                    }
                    _ => GovernanceValidationError::Structure,
                })
            })?;
        match purpose {
            PcztPurpose::Payment => context
                .validate_member(policy, request, SpendScopeV2::Single)
                .map(|value| Self::Payment(Box::new(value)))
                .map_err(MemberError::Spend),
            PcztPurpose::Governance => validate_delegation(context, policy, request)
                .map(|value| Self::VotingDelegation(Box::new(value)))
                .map_err(MemberError::Voting),
        }
    }
    #[cfg(feature = "native-vault")]
    pub(crate) fn purpose(&self) -> SigningPurpose {
        match self {
            Self::Payment(_) => SigningPurpose::Payment,
            Self::VotingDelegation(_) => SigningPurpose::VotingDelegation,
        }
    }
    pub(crate) fn review(&self) -> SigningMemberReview<'_> {
        match self {
            Self::Payment(value) => SigningMemberReview::Payment(value.review()),
            Self::VotingDelegation(value) => SigningMemberReview::VotingDelegation(value.review()),
        }
    }

    pub(crate) fn review_hash(&self) -> &ReviewHash {
        match self {
            Self::Payment(value) => value.review_hash(),
            Self::VotingDelegation(value) => value.review_hash(),
        }
    }

    pub(crate) fn required_signatures(&self) -> &[SignatureLocationV2] {
        match self {
            Self::Payment(value) => value.required_signatures(),
            Self::VotingDelegation(value) => value.required_signatures(),
        }
    }
    #[cfg(feature = "native-vault")]
    pub(crate) fn canonical_review_bytes(&self) -> Result<Vec<u8>, MemberError> {
        match self {
            Self::Payment(value) => value.canonical_review_bytes().map_err(MemberError::Spend),
            Self::VotingDelegation(value) => {
                value.canonical_review_bytes().map_err(MemberError::Voting)
            }
        }
    }
    pub(crate) fn fact_count(&self) -> Option<usize> {
        match self {
            Self::Payment(value) => {
                let facts = value.verified_facts();
                facts
                    .shielded_inputs()
                    .len()
                    .checked_add(facts.shielded_outputs().len())?
                    .checked_add(facts.transparent_inputs().len())?
                    .checked_add(facts.transparent_outputs().len())
            }
            // Five reconstructed note pairs, the nominal spend/output and its context.
            Self::VotingDelegation(_) => Some(crate::governance::NOTE_SLOTS + 3),
        }
    }
    pub(crate) fn resource_bytes(&self) -> Option<usize> {
        let (review, additional) = match self {
            Self::Payment(value) => (
                value.review().resource_usage.review_cbor_bytes as usize,
                value
                    .verified_facts()
                    .transparent_outputs()
                    .iter()
                    .try_fold(0usize, |total, output| {
                        total.checked_add(output.script_pubkey.len())
                    })?,
            ),
            Self::VotingDelegation(value) => (value.review_bytes(), value.context_bytes()),
        };
        review
            .checked_add(additional)?
            .checked_add(164)?
            .checked_add(self.required_signatures().len().checked_mul(5)?)
    }
    pub(crate) fn verify_response(&self, response: &SigningResponse) -> Result<(), MemberError> {
        match self {
            Self::Payment(value) => {
                verify_spend_v2_response(value, response).map_err(MemberError::Spend)
            }
            Self::VotingDelegation(value) => {
                value.verify_response(response).map_err(MemberError::Voting)
            }
        }
    }
    #[cfg(all(test, feature = "native-vault"))]
    pub(crate) fn invalidate_review_hash_for_test(&mut self) {
        match self {
            Self::Payment(value) => value.invalidate_review_hash_for_test(),
            Self::VotingDelegation(value) => value.invalidate_review_hash_for_test(),
        }
    }
    #[cfg(feature = "native-vault")]
    pub(crate) fn revalidate(
        self,
        context: &SigningAccountContext,
        signing: &crate::native_vault::FreshVaultSigningContext,
    ) -> Result<RevalidatedSigningMember, MemberError> {
        match self {
            Self::Payment(value) => {
                crate::spend_v2::revalidate_bundle_member_with_context(*value, signing)
                    .map(|value| RevalidatedSigningMember::Payment(Box::new(value)))
                    .map_err(MemberError::Spend)
            }
            Self::VotingDelegation(value) => value
                .revalidate(context, signing)
                .map(|value| RevalidatedSigningMember::VotingDelegation(Box::new(value)))
                .map_err(MemberError::Voting),
        }
    }
}

#[cfg(feature = "native-vault")]
pub(crate) enum RevalidatedSigningMember {
    Payment(Box<crate::spend_v2::RevalidatedBundleMember>),
    VotingDelegation(Box<ValidatedVotingDelegation>),
}

#[cfg(feature = "native-vault")]
impl RevalidatedSigningMember {
    pub(crate) fn collect_sapling_scopes(
        &self,
        scopes: &mut std::collections::BTreeSet<crate::spend_v2::SaplingKeyScope>,
    ) -> Result<(), MemberError> {
        if let Self::Payment(value) = self {
            value
                .collect_sapling_scopes(scopes)
                .map_err(MemberError::Spend)?;
        }
        Ok(())
    }
    pub(crate) fn sign(
        self,
        keys: &crate::native_vault::PreparedOperationSigningKeys,
    ) -> Result<crate::spend_v2::SignedSpendV2, MemberError> {
        match self {
            Self::Payment(value) => {
                crate::spend_v2::sign_revalidated_bundle_member_with_keys(*value, keys)
                    .map_err(MemberError::Spend)
            }
            Self::VotingDelegation(value) => {
                value.sign_revalidated(keys).map_err(MemberError::Voting)
            }
        }
    }

    pub(crate) fn collect_transparent_children(
        &self,
        children: &mut std::collections::BTreeSet<crate::transparent_inputs::TransparentChildId>,
    ) {
        if let Self::Payment(value) = self {
            value.collect_transparent_children(children);
        }
    }
    pub(crate) fn as_ref(&self) -> SigningMemberRef<'_> {
        match self {
            Self::Payment(value) => SigningMemberRef::Payment(value.validated()),
            Self::VotingDelegation(value) => SigningMemberRef::VotingDelegation(value),
        }
    }
}

#[derive(Clone, Copy)]
pub(crate) enum SigningMemberRef<'a> {
    Payment(&'a ValidatedSpendV2),
    VotingDelegation(&'a ValidatedVotingDelegation),
}
#[cfg(feature = "native-vault")]
impl SigningMemberRef<'_> {
    pub(crate) fn required_signatures(&self) -> &[SignatureLocationV2] {
        match self {
            Self::Payment(value) => value.required_signatures(),
            Self::VotingDelegation(value) => value.required_signatures(),
        }
    }
}
impl<'a> From<&'a ValidatedSigningMember> for SigningMemberRef<'a> {
    fn from(value: &'a ValidatedSigningMember) -> Self {
        match value {
            ValidatedSigningMember::Payment(value) => Self::Payment(value),
            ValidatedSigningMember::VotingDelegation(value) => Self::VotingDelegation(value),
        }
    }
}
