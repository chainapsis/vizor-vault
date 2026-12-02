impl ValidatedSigningMember {
    #[cfg(feature = "native-vault")]
    pub(crate) fn revalidate(
        self,
        context: &SigningAccountContext,
        signing: &crate::native_vault::FreshVaultSigningContext,
    ) -> Result<RevalidatedSigningMember, MemberError> {
        match self {
            Self::Payment(value) => {
                crate::spend::revalidate_bundle_member_with_context(*value, signing)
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
    Payment(Box<crate::spend::RevalidatedBundleMember>),
    VotingDelegation(Box<ValidatedVotingDelegation>),
}

#[cfg(feature = "native-vault")]
impl RevalidatedSigningMember {
    pub(crate) fn collect_sapling_scopes(
        &self,
        scopes: &mut std::collections::BTreeSet<crate::spend::SaplingKeyScope>,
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
    ) -> Result<crate::spend::SignedSpend, MemberError> {
        match self {
            Self::Payment(value) => {
                crate::spend::sign_revalidated_bundle_member_with_keys(*value, keys)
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

