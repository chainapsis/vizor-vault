use super::*;
use sapling::zip32::DiversifiableFullViewingKey;
use vault_core::verified_facts::VerifiedShieldedInputFact;

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) enum SaplingKeyScope {
    External,
    Internal,
}

impl SaplingKeyScope {
    pub(crate) fn wire_scope(self) -> vault_protocol::SaplingProofKeyScope {
        match self {
            Self::External => vault_protocol::SaplingProofKeyScope::External,
            Self::Internal => vault_protocol::SaplingProofKeyScope::Internal,
        }
    }
}

impl From<vault_protocol::SaplingProofKeyScope> for SaplingKeyScope {
    fn from(value: vault_protocol::SaplingProofKeyScope) -> Self {
        match value {
            vault_protocol::SaplingProofKeyScope::External => Self::External,
            vault_protocol::SaplingProofKeyScope::Internal => Self::Internal,
        }
    }
}

fn fact_scope(
    validated: &ValidatedSpend,
    fact: &VerifiedShieldedInputFact,
) -> Result<SaplingKeyScope, SpendError> {
    let address =
        sapling::PaymentAddress::from_bytes(fact.recipient()).ok_or(SpendError::ReviewBinding)?;
    match scope_for_address(validated.account_context().sapling_dfvk(), &address) {
        Some(zip32::Scope::External) => Ok(SaplingKeyScope::External),
        Some(zip32::Scope::Internal) => Ok(SaplingKeyScope::Internal),
        None => Err(SpendError::ReviewBinding),
    }
}

fn scope_for_address(
    key: &DiversifiableFullViewingKey,
    address: &sapling::PaymentAddress,
) -> Option<zip32::Scope> {
    let diversifier = *address.diversifier();
    if key.diversified_address(diversifier).as_ref() == Some(address) {
        Some(zip32::Scope::External)
    } else if key.diversified_change_address(diversifier).as_ref() == Some(address) {
        Some(zip32::Scope::Internal)
    } else {
        None
    }
}

#[cfg(feature = "native-vault")]
pub(super) fn sign_prepared(
    pczt: Pczt,
    validated: &ValidatedSpend,
    keys: &crate::native_vault::PreparedOperationSigningKeys,
) -> Result<(Pczt, Vec<ActionSignature>), SpendError> {
    let scopes: BTreeSet<_> = validated
        .sapling_scopes()?
        .into_iter()
        .map(SaplingKeyScope::from)
        .collect();
    if scopes.is_empty() {
        return Ok((pczt, Vec::new()));
    }
    // Reconstruct at most one dependency object per required scope per member;
    // ZIP 32 derivation happened once in the fresh round's preparation phase.
    let external = scopes
        .contains(&SaplingKeyScope::External)
        .then(|| keys.sapling_expanded_key(SaplingKeyScope::External))
        .transpose()
        .map_err(|_| SpendError::SeedMismatch)?;
    let internal = scopes
        .contains(&SaplingKeyScope::Internal)
        .then(|| keys.sapling_expanded_key(SaplingKeyScope::Internal))
        .transpose()
        .map_err(|_| SpendError::SeedMismatch)?;
    let internal_fvk = validated.account_context().sapling_dfvk().to_internal_fvk();
    let mut signatures = Vec::with_capacity(validated.required_signatures().len());
    let signed = pczt::roles::low_level_signer::Signer::new(pczt)
        .sign_sapling_with::<SpendError, _>(|_, bundle, _| {
            for fact in validated
                .verified_facts()
                .shielded_inputs()
                .iter()
                .filter(|fact| fact.pool() == ReviewPool::Sapling)
            {
                let (key, expected) = match fact_scope(validated, fact)? {
                    SaplingKeyScope::External => (
                        external.as_ref(),
                        validated.account_context().sapling_dfvk().fvk(),
                    ),
                    SaplingKeyScope::Internal => (internal.as_ref(), &internal_fvk),
                };
                let key = key.ok_or(SpendError::SeedMismatch)?.as_ref();
                if sapling::keys::FullViewingKey::from_expanded_spending_key(key) != *expected {
                    return Err(SpendError::SeedMismatch);
                }
                let spend = bundle
                    .spends_mut()
                    .get_mut(fact.action_index() as usize)
                    .ok_or(SpendError::ReviewBinding)?;
                if spend.proof_generation_key().is_some() || spend.spend_auth_sig().is_some() {
                    return Err(SpendError::ReviewBinding);
                }
                // The fresh all-member FVK validation barrier ran before keys
                // were prepared. This existing primitive checks the original
                // randomized key; it does not need PGK insertion or redaction.
                spend
                    .sign(
                        validated.review().shielded_sighash,
                        &key.ask,
                        getrandom::rand_core::UnwrapErr(getrandom::SysRng),
                    )
                    .map_err(|_| SpendError::Signing("Sapling spend signing failed".to_owned()))?;
                let signature = spend
                    .spend_auth_sig()
                    .as_ref()
                    .ok_or(SpendError::ReviewBinding)?;
                spend
                    .rk()
                    .verify(&validated.review().shielded_sighash, signature)
                    .map_err(|_| {
                        SpendError::Signing("Sapling signature verification failed".to_owned())
                    })?;
                signatures.push(ActionSignature {
                    pool: PoolId::Sapling,
                    action_index: fact.action_index(),
                    signature: (*signature).into(),
                });
            }
            Ok(())
        })?
        .finish();
    Ok((signed, signatures))
}
