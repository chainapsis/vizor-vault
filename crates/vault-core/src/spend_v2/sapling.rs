//! Keyless Sapling input, change and payment facts.

use super::*;
use crate::sapling_key_slot::SaplingKeySlot;
use sapling::{Node, Note, keys::PreparedIncomingViewingKey, zip32::DiversifiableFullViewingKey};
use zcash_note_encryption::{try_note_decryption, try_output_recovery_with_ock};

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

impl ValidatedSpendV2 {
    pub(crate) fn verify_sapling_proof_keys(
        &self,
        keys: &[vault_protocol::ScopedSaplingProofKey],
    ) -> Result<(), SpendError> {
        for key in keys {
            let fvk = match key.scope() {
                vault_protocol::SaplingProofKeyScope::External => {
                    self.account.sapling_dfvk().fvk().clone()
                }
                vault_protocol::SaplingProofKeyScope::Internal => {
                    self.account.sapling_dfvk().to_internal_fvk()
                }
            };
            checked_proof_key(&fvk, key.key_bytes())?;
        }
        Ok(())
    }
    pub(crate) fn sapling_scopes(&self) -> Result<BTreeSet<SaplingKeyScope>, SpendError> {
        self.verified_facts
            .shielded_inputs
            .iter()
            .filter(|fact| fact.pool == ReviewPoolV2::Sapling)
            .map(|fact| fact_scope(self, fact))
            .collect()
    }
}

fn fact_scope(
    validated: &ValidatedSpendV2,
    fact: &VerifiedShieldedInputFactV2,
) -> Result<SaplingKeyScope, SpendError> {
    let address =
        sapling::PaymentAddress::from_bytes(&fact.recipient).ok_or(SpendError::ReviewBinding)?;
    match scope_for_address(validated.account.sapling_dfvk(), &address) {
        Some(zip32::Scope::External) => Ok(SaplingKeyScope::External),
        Some(zip32::Scope::Internal) => Ok(SaplingKeyScope::Internal),
        None => Err(SpendError::ReviewBinding),
    }
}

fn checked_proof_key(
    expected: &sapling::keys::FullViewingKey,
    raw: &[u8; 64],
) -> Result<SaplingKeySlot<sapling::ProofGenerationKey>, SpendError> {
    use pasta_curves::group::ff::PrimeField;
    if raw[..32] != expected.vk.ak.to_bytes() {
        return Err(SpendError::ReviewBinding);
    }
    let nsk_bytes = Zeroizing::new(
        raw[32..]
            .try_into()
            .map_err(|_| SpendError::ReviewBinding)?,
    );
    let key = SaplingKeySlot::new(sapling::ProofGenerationKey {
        ak: expected.vk.ak.clone(),
        nsk: Option::from(<_ as PrimeField>::from_repr(*nsk_bytes))
            .ok_or(SpendError::ReviewBinding)?,
    });
    if key.as_ref().to_viewing_key().nk != expected.vk.nk {
        return Err(SpendError::ReviewBinding);
    }
    Ok(key)
}

impl From<pczt::sapling::ParseError> for SpendError {
    fn from(_: pczt::sapling::ParseError) -> Self {
        SpendError::Parse("invalid Sapling signing bundle".to_owned())
    }
}

#[cfg(feature = "native-vault")]
pub(super) fn sign_prepared(
    pczt: Pczt,
    validated: &ValidatedSpendV2,
    keys: &crate::native_vault::PreparedOperationSigningKeys,
) -> Result<(Pczt, Vec<ActionSignature>), SpendError> {
    let scopes = validated.sapling_scopes()?;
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
    let internal_fvk = validated.account.sapling_dfvk().to_internal_fvk();
    let mut signatures = Vec::with_capacity(validated.required_signatures().len());
    let signed = pczt::roles::low_level_signer::Signer::new(pczt)
        .sign_sapling_with::<SpendError, _>(|_, bundle, _| {
            for fact in validated
                .verified_facts
                .shielded_inputs
                .iter()
                .filter(|fact| fact.pool == ReviewPoolV2::Sapling)
            {
                let (key, expected) = match fact_scope(validated, fact)? {
                    SaplingKeyScope::External => {
                        (external.as_ref(), validated.account.sapling_dfvk().fvk())
                    }
                    SaplingKeyScope::Internal => (internal.as_ref(), &internal_fvk),
                };
                let key = key.ok_or(SpendError::SeedMismatch)?.as_ref();
                if sapling::keys::FullViewingKey::from_expanded_spending_key(key) != *expected {
                    return Err(SpendError::SeedMismatch);
                }
                let spend = bundle
                    .spends_mut()
                    .get_mut(fact.action_index as usize)
                    .ok_or(SpendError::ReviewBinding)?;
                if spend.proof_generation_key().is_some() || spend.spend_auth_sig().is_some() {
                    return Err(SpendError::ReviewBinding);
                }
                // The fresh all-member FVK validation barrier ran before keys
                // were prepared. This existing primitive checks the original
                // randomized key; it does not need PGK insertion or redaction.
                spend
                    .sign(
                        validated.review.shielded_sighash,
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
                    .verify(&validated.review.shielded_sighash, signature)
                    .map_err(|_| {
                        SpendError::Signing("Sapling signature verification failed".to_owned())
                    })?;
                signatures.push(ActionSignature {
                    pool: PoolId::Sapling,
                    action_index: fact.action_index,
                    signature: (*signature).into(),
                });
            }
            Ok(())
        })?
        .finish();
    Ok((signed, signatures))
}

pub(super) fn scope_for_address(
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

fn invalid() -> SpendError {
    SpendError::InvalidCommitment("invalid Sapling note facts".to_owned())
}

pub(super) fn analyze(
    policy: SpendPolicyV2,
    pczt: Pczt,
    dfvk: &DiversifiableFullViewingKey,
    sighash: [u8; 32],
) -> Result<PoolAnalysis, SpendError> {
    let action_count = pczt
        .sapling()
        .spends()
        .len()
        .max(pczt.sapling().outputs().len());
    let mut result = PoolAnalysis {
        pczt,
        inputs: Vec::new(),
        outputs: Vec::new(),
        required: Vec::new(),
        input_zat: 0,
        output_zat: 0,
        opaque_zero_output_count: 0,
        action_count,
        required_input_dependencies: Vec::new(),
        verified_output_dependencies: Vec::new(),
    };
    if result.action_count == 0 {
        return Ok(result);
    }
    let wire_anchor = *result.pczt.sapling().anchor();
    let internal = dfvk.to_internal_fvk();
    let mut failure = None;
    let checked = Verifier::new(result.pczt).with_sapling::<(), _>(|bundle| {
        let validate = (|| -> Result<(), SpendError> {
            let mut trapdoors = ::sapling::value::TrapdoorSum::zero();
            let mut nullifiers = BTreeSet::new();
            for (index, spend) in bundle.spends().iter().enumerate() {
                if !nullifiers.insert(spend.nullifier().0) {
                    return Err(SpendError::DuplicateInput);
                }
                if spend.dummy_ask().is_some() {
                    return Err(invalid());
                }
                spend.verify_cv().map_err(|_| invalid())?;
                trapdoors += spend.rcv().as_ref().ok_or_else(invalid)?;
                let recipient = spend.recipient().ok_or_else(invalid)?;
                let value = spend.value().ok_or_else(invalid)?.inner();
                ensure_money(value)?;
                let dummy = value == 0
                    && spend.spend_auth_sig().is_some()
                    && spend.proof_generation_key().is_some();
                let authorization = if dummy {
                    spend.verify_nullifier(None).map_err(|_| invalid())?;
                    spend.verify_rk(None).map_err(|_| invalid())?;
                    spend
                        .rk()
                        .verify(
                            &sighash,
                            spend.spend_auth_sig().as_ref().ok_or_else(invalid)?,
                        )
                        .map_err(|_| invalid())?;
                    InputAuthorizationV2::PreauthorizedDummy
                } else {
                    // Do not rely on verify_nullifier's dummy exception to
                    // establish selected-account ownership, even at zero value.
                    let scope = scope_for_address(dfvk, &recipient).ok_or_else(invalid)?;
                    if spend.proof_generation_key().is_some() || spend.spend_auth_sig().is_some() {
                        return Err(invalid());
                    }
                    let fvk = match scope {
                        zip32::Scope::External => dfvk.fvk(),
                        zip32::Scope::Internal => &internal,
                    };
                    spend.verify_nullifier(Some(fvk)).map_err(|_| invalid())?;
                    spend.verify_rk(Some(fvk)).map_err(|_| invalid())?;
                    result.required.push(SignatureLocationV2 {
                        pool: ReviewPoolV2::Sapling,
                        action_index: index as u32,
                    });
                    InputAuthorizationV2::Required
                };
                let note = Note::from_parts(
                    recipient,
                    spend.value().ok_or_else(invalid)?,
                    spend.rseed().ok_or_else(invalid)?,
                );
                let witness = spend.witness().as_ref().ok_or_else(invalid)?;
                let anchor: sapling::Anchor = witness.root(Node::from_cmu(&note.cmu())).into();
                // V6 intentionally permits an absent preauthorization anchor.
                // A supplied anchor must match; never certify the parse-time
                // placeholder as the original transaction's anchor.
                if wire_anchor.is_some_and(|expected| anchor.to_bytes() != expected) {
                    return Err(SpendError::InvalidCommitment(
                        "Sapling witness anchor mismatch".to_owned(),
                    ));
                }
                result.input_zat = result
                    .input_zat
                    .checked_add(value)
                    .ok_or(SpendError::Overflow)?;
                if authorization == InputAuthorizationV2::Required {
                    result
                        .required_input_dependencies
                        .push(VerifiedShieldedInputFactV2 {
                            pool: ReviewPoolV2::Sapling,
                            action_index: index as u32,
                            value_zat: value,
                            recipient: recipient.to_bytes(),
                            nullifier: spend.nullifier().0,
                            note_commitment: note.cmu().to_bytes(),
                        });
                }
                result.inputs.push(SpendInputV2 {
                    pool: ReviewPoolV2::Sapling,
                    action_index: index as u32,
                    value_zat: value,
                    nullifier: spend.nullifier().0,
                    randomized_key: (*spend.rk()).into(),
                    authorization,
                    address_source: AddressSourceV2::Standard,
                });
            }
            if result.input_zat == 0 {
                return Err(SpendError::SaplingNewFunds);
            }
            for (index, output) in bundle.outputs().iter().enumerate() {
                output.verify_cv().map_err(|_| invalid())?;
                trapdoors -= output.rcv().as_ref().ok_or_else(invalid)?;
                output.verify_note_commitment().map_err(|_| invalid())?;
                let recipient = output.recipient().ok_or_else(invalid)?;
                let value = output.value().ok_or_else(invalid)?.inner();
                let scope = scope_for_address(dfvk, &recipient).ok_or_else(|| {
                    if value == 0 {
                        invalid()
                    } else {
                        SpendError::SaplingExternalRecipient
                    }
                })?;
                ensure_money(value)?;
                let description = sapling::bundle::OutputDescription::from_parts(
                    output.cv().clone(),
                    *output.cmu(),
                    output.ephemeral_key().clone(),
                    *output.enc_ciphertext(),
                    *output.out_ciphertext(),
                    (),
                );
                let domain = sapling::note_encryption::SaplingDomain::new(
                    sapling::note_encryption::Zip212Enforcement::On,
                );
                let ivk = PreparedIncomingViewingKey::new(&dfvk.to_ivk(scope));
                let (note, address, memo) =
                    try_note_decryption(&domain, &ivk, &description).ok_or_else(invalid)?;
                if address != recipient
                    || note.value().inner() != value
                    || note.cmu() != *output.cmu()
                {
                    return Err(invalid());
                }
                if let Some(ock) = output.ock() {
                    let (recovered, recovered_address, recovered_memo) =
                        try_output_recovery_with_ock(
                            &domain,
                            ock,
                            &description,
                            output.out_ciphertext(),
                        )
                        .ok_or_else(invalid)?;
                    if recovered.cmu() != note.cmu()
                        || recovered.value() != note.value()
                        || recovered_address != address
                        || recovered_memo != memo
                    {
                        return Err(invalid());
                    }
                }
                let display_address =
                    ZcashAddress::Sapling(recipient).encode(&network_params(policy.network));
                if let Some(encoded) = output.user_address() {
                    crate::validate_review_address_input(encoded).map_err(|error| match error {
                        crate::ReviewAddressInputError::ResourceLimit => {
                            SpendError::ResourceAddress
                        }
                        crate::ReviewAddressInputError::InvalidInput => {
                            SpendError::InvalidAddress("invalid Sapling user address".to_owned())
                        }
                    })?;
                    let decoded = ZcashAddress::decode(&network_params(policy.network), encoded)
                        .ok_or_else(invalid)?;
                    let agrees = decoded.encode(&network_params(policy.network)) == *encoded
                        && match decoded {
                            ZcashAddress::Sapling(address) => address == recipient,
                            ZcashAddress::Unified(address) => address.sapling() == Some(&recipient),
                            _ => false,
                        };
                    if !agrees {
                        return Err(SpendError::InvalidAddress(
                            "Sapling user address mismatch".to_owned(),
                        ));
                    }
                }
                let role = match scope {
                    zip32::Scope::External => OutputRoleV2::OwnedExternalPayment,
                    zip32::Scope::Internal => OutputRoleV2::OwnedInternal,
                };
                result.output_zat = result
                    .output_zat
                    .checked_add(value)
                    .ok_or(SpendError::Overflow)?;
                result
                    .verified_output_dependencies
                    .push(VerifiedShieldedOutputFactV2 {
                        pool: ReviewPoolV2::Sapling,
                        action_index: index as u32,
                        value_zat: value,
                        receiver: (value != 0).then_some(recipient.to_bytes()),
                        role: (value != 0).then_some(role),
                        note_commitment: output.cmu().to_bytes(),
                    });
                let memo_kind = match classify_memo(memo).map_err(|_| invalid())? {
                    MemoKind::Empty => SpendMemoKindV2::Empty,
                    MemoKind::Text => SpendMemoKindV2::Text,
                    MemoKind::Arbitrary => SpendMemoKindV2::Arbitrary,
                };
                result.outputs.push(SpendOutputV2 {
                    pool: ReviewPoolV2::Sapling,
                    action_index: index as u32,
                    role,
                    address_kind: AddressKindV2::Sapling,
                    receiver_kind: ReceiverKindV2::Sapling,
                    address: display_address,
                    receiver: recipient.to_bytes().to_vec(),
                    amount_zat: value,
                    memo: Some(memo.to_vec()),
                    memo_kind,
                });
            }
            if let Some(bsk) = bundle.bsk()
                && <[u8; 32]>::from(*bsk) != <[u8; 32]>::from(trapdoors.into_bsk())
            {
                return Err(SpendError::InvalidCommitment(
                    "Sapling binding key mismatch".to_owned(),
                ));
            }
            if result.output_zat > result.input_zat {
                return Err(SpendError::SaplingNewFunds);
            }
            if bundle.value_sum().to_raw()
                != i128::from(result.input_zat) - i128::from(result.output_zat)
            {
                return Err(SpendError::InvalidBalance);
            }
            Ok(())
        })();
        validate.map_err(|error| {
            failure = Some(error);
            pczt::roles::verifier::SaplingError::Custom(())
        })
    });
    result.pczt = checked
        .map_err(|_| failure.unwrap_or_else(invalid))?
        .finish();
    Ok(result)
}

pub(super) fn require_payment_destinations(
    pczt: &Pczt,
    account: &AccountContext,
) -> Result<(), SpendError> {
    if pczt
        .transparent()
        .outputs()
        .iter()
        .any(|output| *output.value() == 0)
    {
        return Err(SpendError::SaplingTransparentOutput);
    }
    // Positive Ironwood payments are reviewed normally below. Sapling change,
    // all Orchard outputs and zero-valued shielded padding remain owned.
    for (pool, bundle) in [
        (ReviewPoolV2::Orchard, pczt.orchard()),
        (ReviewPoolV2::Ironwood, pczt.ironwood()),
    ] {
        for action in bundle.actions() {
            let value = action.output().value().ok_or_else(invalid)?;
            if pool == ReviewPoolV2::Ironwood && value > 0 {
                continue;
            }
            let bytes = action.output().recipient().ok_or_else(invalid)?;
            let recipient = Option::from(orchard::Address::from_raw_address_bytes(&bytes))
                .ok_or_else(invalid)?;
            if account.orchard_fvk.scope_for_address(&recipient).is_none() {
                return Err(invalid());
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod orchard_balance_tests {
    use super::*;

    #[test]
    fn orchard_padding_spends_and_funded_self_change_are_not_inflow() {
        for (input, output) in [
            (0, 0),
            (1_000_000, 0),
            (1_000_000, 990_000),
            (1_000_000, 1_000_000),
            (u64::MAX, u64::MAX),
        ] {
            assert!(require_no_orchard_inflow(input, output).is_ok());
        }
        for (input, output) in [(0, 1), (1_000_000, 1_000_001), (u64::MAX - 1, u64::MAX)] {
            assert!(matches!(
                require_no_orchard_inflow(input, output),
                Err(SpendError::OrchardInflow)
            ));
        }
    }
}

#[cfg(all(test, feature = "native-vault"))]
mod tests {
    use super::*;

    // Public deterministic test input, never a production randomness source.
    struct FixtureRng;

    impl getrandom::rand_core::TryRng for FixtureRng {
        type Error = core::convert::Infallible;

        fn try_next_u32(&mut self) -> Result<u32, Self::Error> {
            Ok(u32::from_le_bytes([0x5a; 4]))
        }

        fn try_next_u64(&mut self) -> Result<u64, Self::Error> {
            Ok(u64::from_le_bytes([0x5a; 8]))
        }

        fn try_fill_bytes(&mut self, bytes: &mut [u8]) -> Result<(), Self::Error> {
            bytes.fill(0x5a);
            Ok(())
        }
    }

    impl getrandom::rand_core::TryCryptoRng for FixtureRng {}

    fn sign_fixture_with_key(
        pczt: Pczt,
        sighash: [u8; 32],
        ask: &sapling::keys::SpendAuthorizingKey,
    ) -> Pczt {
        pczt::roles::low_level_signer::Signer::new(pczt)
            .sign_sapling_with::<SpendError, _>(|_, bundle, _| {
                for spend in bundle.spends_mut() {
                    spend.sign(sighash, ask, FixtureRng).unwrap();
                    spend
                        .rk()
                        .verify(&sighash, spend.spend_auth_sig().as_ref().unwrap())
                        .unwrap();
                }
                Ok(())
            })
            .unwrap()
            .finish()
    }

    #[test]
    fn signing_changes_only_sapling_signatures_and_requires_the_prepared_scope() {
        use crate::native_vault::{FreshVaultSigningContext, VaultDraft};
        let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fixtures/sapling-owned-migration");
        let mut words = [0; 24];
        words[23] = 102;
        for (network, label) in [
            (NetworkId::Mainnet, "mainnet"),
            (NetworkId::Testnet, "testnet"),
        ] {
            for scope in ["external", "internal"] {
                let material = VaultDraft::restore_for_network(&words, network)
                    .unwrap()
                    .complete_restore()
                    .unwrap();
                let export = material.account_export().unwrap();
                let account = AccountContext::from_account_export(&export).unwrap();
                let bytes =
                    std::fs::read(root.join(format!("{label}-{scope}/signer.pczt"))).unwrap();
                let request = SigningRequest::new(
                    RequestId::new([0x7b; 32]),
                    network,
                    export.account_commitment,
                    bytes.clone(),
                )
                .unwrap();
                let validated = validate_fixture_member(
                    SpendPolicyV2::provisional(network),
                    &request,
                    &account,
                    SpendScopeV2::Single,
                )
                .unwrap();
                let mut fresh = FreshVaultSigningContext::from_material(material, None).unwrap();
                let member = revalidate_bundle_member_with_context(validated, &fresh).unwrap();
                let keys = fresh
                    .prepare_signing_keys(
                        BTreeSet::new(),
                        member.validated().sapling_scopes().unwrap(),
                    )
                    .unwrap();
                let mut original = Pczt::parse(&bytes).unwrap();
                original.resolve_fields().unwrap();
                let exact = original.clone().serialize().unwrap();
                let seed =
                    Zeroizing::new(bip39::Mnemonic::from_entropy(&[0; 32]).unwrap().to_seed(""));
                let baseline = zcash_keys::keys::sapling::spending_key(
                    seed.as_slice(),
                    crate::coin_type(network),
                    zip32::AccountId::ZERO,
                );
                let (baseline, key_scope) = match scope {
                    "external" => (baseline.expsk, SaplingKeyScope::External),
                    "internal" => (baseline.derive_internal().expsk, SaplingKeyScope::Internal),
                    _ => unreachable!(),
                };
                let slotted = keys.sapling_expanded_key(key_scope).unwrap();
                assert_eq!(slotted.as_ref().to_bytes(), baseline.to_bytes());
                let baseline_signed = sign_fixture_with_key(
                    original.clone(),
                    member.validated().review.shielded_sighash,
                    &baseline.ask,
                );
                let slotted_signed = sign_fixture_with_key(
                    original.clone(),
                    member.validated().review.shielded_sighash,
                    &slotted.as_ref().ask,
                );
                assert_eq!(
                    baseline_signed.serialize().unwrap(),
                    slotted_signed.serialize().unwrap(),
                    "slot ownership preserves exact signatures with the same test randomness"
                );
                let (signed, signatures) =
                    sign_prepared(original, member.validated(), &keys).unwrap();
                assert_eq!(signatures.len(), 1);
                assert_eq!(
                    Signer::new(signed.clone()).unwrap().shielded_sighash(),
                    member.validated().review.shielded_sighash
                );
                assert_eq!(
                    transaction_effect_hash(signed.clone()).unwrap(),
                    member.validated().review.effect_hash
                );
                let checked = Verifier::new(signed)
                    .with_sapling::<(), _>(|bundle| {
                        assert!(bundle.spends()[0].proof_generation_key().is_none());
                        assert!(bundle.spends()[0].spend_auth_sig().is_some());
                        Ok(())
                    })
                    .unwrap()
                    .finish();
                let stripped = pczt::roles::redactor::Redactor::new(checked)
                    .redact_sapling_with(|mut bundle| {
                        bundle.redact_spends(|mut spend| spend.clear_spend_auth_sig());
                    })
                    .finish();
                assert_eq!(
                    stripped.serialize().unwrap(),
                    exact,
                    "no note field or proof key was inserted/redacted"
                );

                let material = VaultDraft::restore_for_network(&words, network)
                    .unwrap()
                    .complete_restore()
                    .unwrap();
                let mut fresh = FreshVaultSigningContext::from_material(material, None).unwrap();
                let missing = fresh
                    .prepare_signing_keys(BTreeSet::new(), BTreeSet::new())
                    .unwrap();
                assert_eq!(
                    sign_prepared(Pczt::parse(&bytes).unwrap(), member.validated(), &missing)
                        .err()
                        .unwrap(),
                    SpendError::SeedMismatch
                );
            }
        }
    }
}
