impl ValidatedVotingDelegation {
    #[cfg(feature = "native-vault")]
    pub(crate) fn revalidate(
        self,
        context: &SigningAccountContext,
        signing: &crate::native_vault::FreshVaultSigningContext,
    ) -> Result<Self, GovernanceValidationError> {
        if !signing.verify_signing_account(context) {
            return Err(GovernanceValidationError::Account);
        }
        let fresh = validate_delegation(context, self.policy, &self.request)?;
        if fresh.review != self.review
            || fresh.review_hash != self.review_hash
            || fresh.bindings != self.bindings
            || fresh.synthetic_fact() != self.synthetic_fact()
        {
            return Err(GovernanceValidationError::Review);
        }
        Ok(fresh)
    }

    #[cfg(feature = "native-vault")]
    pub(crate) fn sign_revalidated(
        self,
        keys: &crate::native_vault::PreparedOperationSigningKeys,
    ) -> Result<crate::spend::SignedSpend, GovernanceValidationError> {
        #[cfg(test)]
        crate::spend::observe_bundle_sign();
        let key = keys
            .orchard_spending_key()
            .map_err(|_| GovernanceValidationError::Account)?;
        let pczt =
            Pczt::parse(self.request.pczt()).map_err(|_| GovernanceValidationError::Structure)?;
        let signed = crate::spend::sign_shielded_actions(
            pczt,
            &SIGNATURES,
            &orchard::keys::SpendAuthorizingKey::from(&key),
        )
        .map_err(|_| GovernanceValidationError::Verification)?;
        let signature = crate::spend::shielded_action_signature(&signed, &SIGNATURES[0])
            .map_err(|_| GovernanceValidationError::Verification)?;
        Ok(crate::spend::SignedSpend {
            #[cfg(test)]
            request_id: self.request.request_id,
            #[cfg(test)]
            account_commitment: self.request.account_commitment,
            #[cfg(test)]
            request_digest: self.request.request_digest,
            #[cfg(test)]
            review_hash: self.review_hash,
            signatures: vec![signature],
        })
    }

}
