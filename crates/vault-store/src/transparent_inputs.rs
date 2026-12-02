#[cfg(feature = "native-vault")]
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) struct TransparentChildId {
    pub(crate) scope: TransparentInputScope,
    pub(crate) child_index: u32,
    pub(crate) pubkey: [u8; 33],
}


impl TransparentAccountContext {
    /// Verifies that this retained public context belongs to the freshly
    /// selected O+T account before any member in a group is signed.
    #[cfg(test)]
    pub(crate) fn verify_selected_seed(
        &self,
        ordinary: &AccountContext,
        seed: &[u8],
    ) -> Result<(), TransparentInputError> {
        if ordinary.network() != self.network
            || ordinary.account_commitment() != self.account_commitment
        {
            return Err(TransparentInputError::AccountMismatch);
        }
        derive_matching_spending_key(ordinary, seed)
            .map_err(|_| TransparentInputError::SeedMismatch)?;
        let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(seed)
            .ok_or(TransparentInputError::SeedMismatch)?;
        if fingerprint != self.seed_fingerprint {
            return Err(TransparentInputError::SeedMismatch);
        }
        let account_privkey =
            AccountPrivKey::from_seed(&network_params(self.network), seed, zip32::AccountId::ZERO)
                .map_err(|_| TransparentInputError::SeedMismatch)?;
        if account_privkey.to_account_pubkey() != self.account_pubkey {
            return Err(TransparentInputError::SeedMismatch);
        }
        Ok(())
    }
}

/// Revalidates and signs the exact reviewed transparent input set.
#[cfg(test)]
pub(crate) fn sign_transparent_inputs(
    network: NetworkId,
    pczt: &Pczt,
    context: &TransparentAccountContext,
    ordinary: &AccountContext,
    reviewed: &[ReviewedTransparentInput],
    seed: &[u8],
) -> Result<Vec<TransparentInputSignature>, TransparentInputError> {
    if ordinary.network() != context.network()
        || ordinary.account_commitment() != context.account_commitment()
    {
        return Err(TransparentInputError::AccountMismatch);
    }
    let fresh = validate_transparent_inputs(network, pczt, context, reviewed.len())?;
    if fresh != reviewed {
        return Err(TransparentInputError::ReviewBinding);
    }
    context.verify_selected_seed(ordinary, seed)?;
    if reviewed.is_empty() {
        return Ok(Vec::new());
    }
    let account_privkey =
        AccountPrivKey::from_seed(&network_params(network), seed, zip32::AccountId::ZERO)
            .map_err(|_| TransparentInputError::SeedMismatch)?;

    let mut resolved = pczt.clone();
    resolved
        .resolve_fields()
        .map_err(|error| TransparentInputError::Pczt(format!("field resolution: {error}")))?;
    let mut signer = Signer::new(resolved)
        .map_err(|error| TransparentInputError::Pczt(format!("signer: {error:?}")))?;
    for input in reviewed {
        let child_index = NonHardenedChildIndex::from_index(input.child_index).ok_or(
            TransparentInputError::InvalidDerivation(input.action_index as usize),
        )?;
        let mut key = account_privkey
            .derive_secret_key(input.scope.key_scope(), child_index)
            .map_err(|_| TransparentInputError::SeedMismatch)?;
        let signed = signer.sign_transparent(input.action_index as usize, &key);
        // SecretKey is Copy without Drop, so erase this copy explicitly.
        key.non_secure_erase();
        signed.map_err(|error| TransparentInputError::Signing(format!("{error:?}")))?;
    }
    let signed = transparent_wire(&signer.finish())?;
    let mut signatures = Vec::with_capacity(reviewed.len());
    for input in reviewed {
        let encoded = signed
            .inputs
            .get(input.action_index as usize)
            .and_then(|value| value.partial_signatures.get(&input.pubkey))
            .ok_or(TransparentInputError::MissingSignature(input.action_index))?;
        let (&sighash_type, der) = encoded
            .split_last()
            .ok_or(TransparentInputError::MissingSignature(input.action_index))?;
        if sighash_type != input.sighash_type {
            return Err(TransparentInputError::SignatureSighash(input.action_index));
        }
        let signature = secp256k1::ecdsa::Signature::from_der(der)
            .map_err(|_| TransparentInputError::InvalidSignature(input.action_index))?
            .serialize_compact();
        signatures.push(TransparentInputSignature {
            action_index: input.action_index,
            signature,
        });
    }
    Ok(signatures)
}

#[cfg(feature = "native-vault")]
pub(crate) fn sign_transparent_inputs_prepared(
    network: NetworkId,
    pczt: &Pczt,
    context: &TransparentAccountContext,
    ordinary: &AccountContext,
    reviewed: &[ReviewedTransparentInput],
    keys: &crate::native_vault::PreparedOperationSigningKeys,
) -> Result<Vec<TransparentInputSignature>, TransparentInputError> {
    if ordinary.network() != context.network()
        || ordinary.account_commitment() != context.account_commitment()
    {
        return Err(TransparentInputError::AccountMismatch);
    }
    let fresh = validate_transparent_inputs(network, pczt, context, reviewed.len())?;
    if fresh != reviewed {
        return Err(TransparentInputError::ReviewBinding);
    }
    let mut resolved = pczt.clone();
    resolved
        .resolve_fields()
        .map_err(|error| TransparentInputError::Pczt(format!("field resolution: {error}")))?;
    let mut signer = Signer::new(resolved)
        .map_err(|error| TransparentInputError::Pczt(format!("signer: {error:?}")))?;
    for input in reviewed {
        let mut key = keys
            .transparent_secret_key(&TransparentChildId {
                scope: input.scope,
                child_index: input.child_index,
                pubkey: input.pubkey,
            })
            .map_err(|_| TransparentInputError::SeedMismatch)?;
        let signed = signer.sign_transparent(input.action_index as usize, &key);
        // SecretKey is Copy without Drop, so erase this copy explicitly.
        key.non_secure_erase();
        signed.map_err(|error| TransparentInputError::Signing(format!("{error:?}")))?;
    }
    let signed = transparent_wire(&signer.finish())?;
    let mut signatures = Vec::with_capacity(reviewed.len());
    for input in reviewed {
        let encoded = signed
            .inputs
            .get(input.action_index as usize)
            .and_then(|value| value.partial_signatures.get(&input.pubkey))
            .ok_or(TransparentInputError::MissingSignature(input.action_index))?;
        let (&sighash_type, der) = encoded
            .split_last()
            .ok_or(TransparentInputError::MissingSignature(input.action_index))?;
        if sighash_type != input.sighash_type {
            return Err(TransparentInputError::SignatureSighash(input.action_index));
        }
        let signature = secp256k1::ecdsa::Signature::from_der(der)
            .map_err(|_| TransparentInputError::InvalidSignature(input.action_index))?
            .serialize_compact();
        signatures.push(TransparentInputSignature {
            action_index: input.action_index,
            signature,
        });
    }
    Ok(signatures)
}

