//! Review shielded actions and transparent outputs in transaction order.

use super::*;
use crate::transparent_inputs::classify_transparent_outputs;
use orchard::value::Sign;
use pczt::orchard::EncCiphertext;

/// Whether a version 5 or 6 transaction spends an Orchard or Ironwood note of another
/// account. This only explains a refusal: the pool analysis verifies every spend.
pub(super) fn spends_foreign_note(bytes: &[u8], account: &AccountContext) -> bool {
    let Ok(mut pczt) = Pczt::parse(bytes) else {
        return false;
    };
    let mut hints = [None; PROVISIONAL_MAX_ACTIONS_PER_POOL];
    let one_time_inputs = crate::one_time_spend::input_hints(&pczt, &mut hints).unwrap_or_default();
    if pczt.resolve_fields().is_err() {
        return false;
    }
    let fvk = &account.orchard_fvk;
    let foreign = |spend: &orchard::pczt::Spend, hint: Option<crate::one_time_spend::InputHint>| {
        let (Some(value), Some(recipient)) = (spend.value(), spend.recipient()) else {
            return false;
        };
        value.inner() != 0
            && match hint.map(|hint| hint.derive(fvk)) {
                None => account.orchard_spend_scope(recipient).is_none(),
                Some(Ok(derived)) => *recipient != derived.address_at(0u64, Scope::External),
                Some(Err(_)) => false,
            }
    };
    let mut found = false;
    Verifier::new(pczt)
        .with_orchard::<String, _>(|bundle| {
            found = bundle
                .actions()
                .iter()
                .any(|action| foreign(action.spend(), None));
            Ok(())
        })
        .and_then(|verifier| {
            verifier.with_ironwood::<String, _>(|bundle| {
                found |= bundle.actions().iter().enumerate().any(|(index, action)| {
                    foreign(
                        action.spend(),
                        one_time_inputs.get(index).copied().flatten(),
                    )
                });
                Ok(())
            })
        })
        .is_ok()
        && found
}

pub(super) fn capture_memos(bundle: &pczt::orchard::Bundle) -> Vec<Option<Zeroizing<[u8; 512]>>> {
    bundle
        .actions()
        .iter()
        .map(|action| match action.output().enc_ciphertext() {
            EncCiphertext::MemoPlaintext(memo) => Some(Zeroizing::new(memo.to_memo())),
            EncCiphertext::Encrypted(_) => None,
        })
        .collect()
}

/// Reads the already commitment-checked note without changing the PCZT. Mirrors
/// the pinned PCZT memo-recovery construction, using its public read-only API.
/// Structural failures are errors, never evidence of unrecoverable ciphertext.
pub(crate) fn recover_output_memo(
    action: &orchard::pczt::Action,
) -> Result<Option<Zeroizing<[u8; 512]>>, &'static str> {
    use orchard::{
        NoteVersion,
        note::Rho,
        note_encryption::{IronwoodDomain, OrchardDomain},
    };
    use zcash_note_encryption::{Domain, try_output_recovery_with_pkd_esk};

    let output = action.output();
    let rho = Rho::from_bytes(&action.spend().nullifier().to_bytes())
        .into_option()
        .ok_or("invalid counterpart nullifier")?;
    let note = Note::from_parts(
        output.recipient().ok_or("missing counterpart recipient")?,
        output.value().ok_or("missing counterpart value")?,
        rho,
        output.rseed().ok_or("missing counterpart randomness")?,
        *output.note_version(),
    )
    .into_option()
    .ok_or("invalid counterpart note")?;
    // Both pinned domains derive these from the same explicit note. The
    // version-specific domain below still checks the recovered note plaintext.
    let pk_d = OrchardDomain::get_pk_d(&note);
    let esk = OrchardDomain::derive_esk(&note).ok_or("missing counterpart ephemeral secret")?;
    let recovered = match output.note_version() {
        NoteVersion::V2 => try_output_recovery_with_pkd_esk(
            &OrchardDomain::for_pczt_action(action),
            pk_d,
            esk,
            action,
        ),
        NoteVersion::V3 => try_output_recovery_with_pkd_esk(
            &IronwoodDomain::for_pczt_action(action),
            pk_d,
            esk,
            action,
        ),
    };
    Ok(recovered.map(|(_, _, memo)| Zeroizing::new(memo)))
}

pub(super) fn analyze_pool(
    policy: SpendPolicy,
    pczt: Pczt,
    pool: ReviewPool,
    account: &AccountContext,
    memos: &[Option<Zeroizing<[u8; 512]>>],
    one_time_inputs: &[Option<crate::one_time_spend::InputHint>],
    context: &mut PoolReviewContext<'_>,
) -> Result<PoolSummary, SpendError> {
    let has_sapling_input = context.has_sapling_input;
    let raw_bundle = match pool {
        ReviewPool::Orchard => pczt.orchard(),
        ReviewPool::Ironwood => pczt.ironwood(),
        _ => return Err(SpendError::UnsupportedInputPool),
    };
    if pool == ReviewPool::Ironwood && one_time_inputs.len() != raw_bundle.actions().len() {
        return Err(SpendError::UnsupportedShape("one-time input count"));
    }
    let has_one_time = one_time_inputs.iter().any(Option::is_some);
    let mut has_base_internal_marker = false;
    let mut has_delegation_action = false;
    let PoolRows {
        inputs,
        outputs,
        required,
        required_input_dependencies,
        verified_output_dependencies,
    } = &mut context.rows;
    let mut input_zat = 0u64;
    let mut output_zat = 0u64;
    let mut opaque_zero_output_count = 0u32;
    let mut unqualified_sapling_padding = false;
    let mut action_count = 0usize;
    let mut declared = None;

    // The verifier's own error carries only text, so a typed refusal is kept here.
    let mut refusal = None;
    let mut refuse = |error: SpendError| {
        let text = custom(error.to_string());
        refusal = Some(error);
        text
    };
    let verify =
        |bundle: &orchard::pczt::Bundle| -> Result<_, pczt::roles::verifier::OrchardError<String>> {
            action_count = bundle.actions().len();
            if action_count > policy.max_actions_per_pool {
                return Err(custom("per-pool action limit exceeded"));
            }
            context.digests.collect(pool, bundle).map_err(&mut refuse)?;
            let expected_flags = match pool {
                ReviewPool::Orchard => 0b0000_0011,
                ReviewPool::Ironwood => 0b0000_0111,
                _ => unreachable!(),
            };
            if bundle.flag_byte() != expected_flags {
                return Err(custom("non-canonical pool flags"));
            }
            bundle.verify_cross_address_restriction()?;
            let mut checked =
                [const { Err(SpendError::ReviewBinding) }; PROVISIONAL_MAX_ACTIONS_PER_POOL];
            let slots = checked
                .get_mut(..action_count)
                .ok_or_else(|| custom("per-pool action limit exceeded"))?;
            action_checks::check(bundle.actions(), pool, account, one_time_inputs, slots);
            for (index, (action, result)) in bundle.actions().iter().zip(checked).enumerate() {
                let action_checks::CheckedAction {
                    spend_value,
                    output_value,
                    dependency,
                    input_scope,
                    output_scope: owned_scope,
                } = result.map_err(&mut refuse)?;
                let output_commitment = action.output().cmx().to_bytes();
                let hint = one_time_inputs.get(index).copied().flatten();
                input_zat = input_zat
                    .checked_add(spend_value)
                    .ok_or_else(|| custom("input overflow"))?;
                output_zat = output_zat
                    .checked_add(output_value)
                    .ok_or_else(|| custom("output overflow"))?;

                let is_preauthorized_dummy = dependency.is_none();
                let authorization = if let Some(fact) = dependency {
                    required_input_dependencies.push(fact);
                    required.push(SignatureLocation {
                        pool,
                        action_index: index as u32,
                    });
                    InputAuthorization::Required
                } else {
                    context
                        .digests
                        .verify_dummy(index, action.spend())
                        .map_err(&mut refuse)?;
                    InputAuthorization::PreauthorizedDummy
                };
                inputs.push(SpendInput {
                    pool,
                    action_index: index as u32,
                    value_zat: spend_value,
                    nullifier: action.spend().nullifier().to_bytes(),
                    randomized_key: action.spend().rk().into(),
                    authorization,
                    address_source: hint.map_or(AddressSource::Standard, |hint| hint.source()),
                });

                // Governance metadata is outside the sighash. Reserve the
                // delegation shape regardless of who controls the hotkey.
                if pool == ReviewPool::Ironwood
                    && crate::governance::tx1_balance(spend_value, output_value).is_some()
                {
                    has_delegation_action = true;
                }

                if has_one_time
                    && pool == ReviewPool::Ironwood
                    && action
                        .output()
                        .recipient()
                        .is_some_and(|to| account.orchard_spend_scope(&to) == Some(Scope::Internal))
                {
                    has_base_internal_marker = true;
                }
                if output_value == 0 {
                    let supplied_memo = memos.get(index).and_then(|memo| memo.as_deref().copied());
                    let mut recovered_memo = None;
                    let mut verified_opaque_counterpart = false;
                    if supplied_memo.is_none() {
                        // All note, input, cv_net, cmx and same-expanded-receiver
                        // checks above precede this bounded read-only attempt.
                        recovered_memo = recover_output_memo(action).map_err(custom)?;
                    }
                    if has_sapling_input && pool == ReviewPool::Orchard && supplied_memo.is_none() {
                        if let Some(memo) = recovered_memo.as_ref() {
                            if !matches!(classify_memo(**memo), Ok(MemoKind::Empty)) {
                                return Err(custom(format!(
                                    "action {index}: nonempty recovered Sapling counterpart memo"
                                )));
                            }
                        } else {
                            // Classify this Action, never a different input or
                            // an aggregate count. Ciphertext remains opaque.
                            verified_opaque_counterpart = spend_value > 0
                                && !is_preauthorized_dummy
                                && hint.is_none()
                                && action.spend().spend_auth_sig().is_none()
                                && input_scope == Some(Scope::External)
                                && owned_scope.is_some()
                                && action.output().user_address().is_none();
                        }
                    }
                    let memo = supplied_memo.or_else(|| recovered_memo.as_ref().map(|memo| **memo));
                    let nonempty = memo.is_some_and(|memo| {
                        memo.iter().any(|byte| *byte != 0)
                            && !matches!(classify_memo(memo), Ok(MemoKind::Empty))
                    });
                    if let Some(address) = action.output().user_address() {
                        let matches = action.output().recipient().is_some_and(|recipient| {
                            crate::verify_user_address(policy.network, address, &recipient).is_ok()
                        });
                        if !matches {
                            return Err(refuse(if nonempty {
                                SpendError::UnreviewableMemo
                            } else {
                                SpendError::InvalidAddress(format!(
                                    "action {index}: zero-output receiver mismatch"
                                ))
                            }));
                        }
                    }
                    let complete_review = (|| {
                        let memo = memo?;
                        let recipient = action.output().recipient().as_ref()?;
                        let (role, address) = match owned_scope {
                            Some(Scope::External) => (
                                OutputRole::OwnedExternalPayment,
                                account.owned_address(recipient),
                            ),
                            Some(Scope::Internal) => {
                                (OutputRole::OwnedInternal, account.owned_address(recipient))
                            }
                            None => {
                                let address = action.output().user_address().as_ref()?;
                                (OutputRole::ExternalPayment, address.clone())
                            }
                        };
                        let memo_kind = match classify_memo(memo).ok()? {
                            MemoKind::Empty => SpendMemoKind::Empty,
                            MemoKind::Text => SpendMemoKind::Text,
                            MemoKind::Arbitrary => SpendMemoKind::Arbitrary,
                        };
                        // Both the local encoder and verify_user_address require a UA.
                        let address_kind = AddressKind::Unified;
                        Some((role, address, memo, memo_kind, address_kind))
                    })();
                    let Some((role, address, memo, memo_kind, address_kind)) = complete_review
                    else {
                        // Known non-empty plaintext must never disappear into
                        // the padding count when display metadata is missing.
                        if nonempty {
                            return Err(refuse(SpendError::UnreviewableMemo));
                        }
                        if has_sapling_input
                            && pool == ReviewPool::Orchard
                            && !verified_opaque_counterpart
                        {
                            unqualified_sapling_padding = true;
                        }
                        opaque_zero_output_count = opaque_zero_output_count
                            .checked_add(1)
                            .ok_or_else(|| custom("opaque zero-output count overflow"))?;
                        verified_output_dependencies.push(VerifiedShieldedOutputFact {
                            pool,
                            action_index: index as u32,
                            value_zat: 0,
                            receiver: None,
                            role: None,
                            note_commitment: output_commitment,
                        });
                        continue;
                    };
                    let recipient = action
                        .output()
                        .recipient()
                        .as_ref()
                        .expect("complete zero-output review checked the recipient");
                    let receiver = recipient.to_raw_address_bytes();
                    verified_output_dependencies.push(VerifiedShieldedOutputFact {
                        pool,
                        action_index: index as u32,
                        value_zat: 0,
                        // Preserve the graph fact: zero-value outputs are not
                        // promoted into dependency edges by display metadata.
                        receiver: None,
                        role: None,
                        note_commitment: output_commitment,
                    });
                    outputs.push(SpendOutput {
                        pool,
                        action_index: index as u32,
                        role,
                        address_kind,
                        receiver_kind: ReceiverKind::Orchard,
                        address,
                        receiver: receiver.to_vec(),
                        amount_zat: 0,
                        memo: Some(memo.to_vec()),
                        memo_kind,
                    });
                    continue;
                }
                let recipient = action
                    .output()
                    .recipient()
                    .as_ref()
                    .ok_or_else(|| custom(format!("action {index}: missing recipient")))?;
                if let Some(address) = action.output().user_address() {
                    crate::verify_user_address(policy.network, address, recipient)
                        .map_err(|e| custom(format!("action {index}: {e}")))?;
                }
                let (role, address) = match owned_scope {
                    Some(Scope::External) => (
                        OutputRole::OwnedExternalPayment,
                        account.owned_address(recipient),
                    ),
                    Some(Scope::Internal) => {
                        (OutputRole::OwnedInternal, account.owned_address(recipient))
                    }
                    None => {
                        let address = action.output().user_address().as_ref().ok_or_else(|| {
                            refuse(SpendError::MissingData(MissingData::RecipientAddress))
                        })?;
                        (OutputRole::ExternalPayment, address.clone())
                    }
                };
                let memo = memos
                    .get(index)
                    .and_then(|memo| memo.as_deref().copied())
                    .ok_or_else(|| refuse(SpendError::MissingData(MissingData::Memo)))?;
                let memo_kind = match classify_memo(memo)
                    .map_err(|e| custom(format!("action {index}: {e}")))?
                {
                    MemoKind::Empty => SpendMemoKind::Empty,
                    MemoKind::Text => SpendMemoKind::Text,
                    MemoKind::Arbitrary => SpendMemoKind::Arbitrary,
                };
                let receiver = recipient.to_raw_address_bytes();
                verified_output_dependencies.push(VerifiedShieldedOutputFact {
                    pool,
                    action_index: index as u32,
                    value_zat: output_value,
                    receiver: Some(receiver),
                    role: Some(role),
                    note_commitment: output_commitment,
                });
                outputs.push(SpendOutput {
                    pool,
                    action_index: index as u32,
                    role,
                    // Local Orchard-only UA or a verified canonical UA.
                    address_kind: AddressKind::Unified,
                    // Ironwood currently uses the Orchard receiver encoding; the selected
                    // action pool remains independently visible in `pool`.
                    receiver_kind: ReceiverKind::Orchard,
                    address,
                    receiver: receiver.to_vec(),
                    amount_zat: output_value,
                    memo: Some(memo.to_vec()),
                    memo_kind,
                });
            }
            if has_one_time && !has_base_internal_marker {
                return Err(custom("one-time spend lacks base internal Ironwood marker"));
            }
            let (magnitude, sign) = bundle.value_sum().magnitude_sign();
            declared = Some((magnitude, matches!(sign, Sign::Negative)));
            Ok(())
        };

    let verifier = Verifier::new(pczt);
    let pczt = match pool {
        ReviewPool::Orchard => verifier.with_orchard::<String, _>(verify),
        ReviewPool::Ironwood => verifier.with_ironwood::<String, _>(verify),
        _ => unreachable!(),
    }
    .map_err(|e| refusal.unwrap_or_else(|| SpendError::InvalidCommitment(format!("{e:?}"))))?
    .finish();

    if has_delegation_action {
        return Err(SpendError::UnsupportedShape("delegation-shaped payment"));
    }

    validate_pool_balance(pool, input_zat, output_zat, declared)?;
    Ok(PoolSummary {
        pczt,
        input_zat,
        output_zat,
        opaque_zero_output_count,
        unqualified_sapling_padding,
        action_count,
    })
}

pub(super) fn analyze_transparent_outputs(
    network: NetworkId,
    pczt: Pczt,
    context: Option<&TransparentAccountContext>,
) -> Result<(Pczt, TransparentOutputAnalysis), SpendError> {
    if pczt.transparent().outputs().is_empty() {
        // into_effects already parsed and checked the entire bundle.
        return Ok((
            pczt,
            TransparentOutputAnalysis {
                review: Vec::new(),
                facts: Vec::new(),
            },
        ));
    }
    let mut result = Vec::with_capacity(pczt.transparent().outputs().len());
    let classifications = context
        .map(|context| {
            classify_transparent_outputs(network, &pczt, context, PROVISIONAL_MAX_REVIEW_ITEMS)
        })
        .transpose()?;
    let mut missing_address = false;
    let mut external = Vec::new();
    let pczt = Verifier::new(pczt)
        .with_transparent::<String, _>(|bundle| {
            if context.is_none() && !bundle.inputs().is_empty() {
                return Err(pczt::roles::verifier::TransparentError::Custom(
                    "transparent inputs are unsupported".to_owned(),
                ));
            }
            for (index, output) in bundle.outputs().iter().enumerate() {
                let classification = classifications
                    .as_ref()
                    .map(|items| &items[index].classification);
                let role = match classification {
                    Some(TransparentOutputClassification::VerifiedChange { .. }) => {
                        OutputRole::OwnedInternal
                    }
                    Some(TransparentOutputClassification::OwnedExternal { .. }) => {
                        OutputRole::OwnedExternalPayment
                    }
                    _ => OutputRole::ExternalPayment,
                };
                let derived_address = match classification {
                    Some(TransparentOutputClassification::VerifiedChange { pubkey, .. })
                    | Some(TransparentOutputClassification::OwnedExternal { pubkey, .. }) => {
                        let pubkey = secp256k1::PublicKey::from_slice(pubkey)
                            .expect("ownership validator checked compressed public key");
                        Some(
                            ZcashAddress::Transparent(
                                transparent::address::TransparentAddress::from_pubkey(&pubkey),
                            )
                            .encode(&network_params(network)),
                        )
                    }
                    // P2PKH scripts alone cannot distinguish a TEX declaration.
                    _ => None,
                };
                let address = output
                    .user_address()
                    .as_ref()
                    .or(derived_address.as_ref())
                    .ok_or_else(|| {
                        missing_address = true;
                        pczt::roles::verifier::TransparentError::Custom(format!(
                            "output {index}: missing user address"
                        ))
                    })?;
                let decoded =
                    ZcashAddress::decode(&network_params(network), address).ok_or_else(|| {
                        pczt::roles::verifier::TransparentError::Custom(format!(
                            "output {index}: invalid address"
                        ))
                    })?;
                if decoded.encode(&network_params(network)) != *address {
                    return Err(pczt::roles::verifier::TransparentError::Custom(format!(
                        "output {index}: non-canonical address"
                    )));
                }
                let (taddr, address_kind) = match decoded {
                    ZcashAddress::Transparent(address) => (address, AddressKind::Transparent),
                    ZcashAddress::Tex(hash) if context.is_some() => (
                        transparent::address::TransparentAddress::PublicKeyHash(hash),
                        AddressKind::Tex,
                    ),
                    _ => {
                        return Err(pczt::roles::verifier::TransparentError::Custom(format!(
                            "output {index}: address is not transparent"
                        )));
                    }
                };
                if taddr.script() != *output.script_pubkey() {
                    return Err(pczt::roles::verifier::TransparentError::Custom(format!(
                        "output {index}: address/script mismatch"
                    )));
                }
                let value_zat = u64::from(*output.value());
                ensure_money(value_zat).map_err(|_| {
                    pczt::roles::verifier::TransparentError::Custom(format!(
                        "output {index}: value exceeds MAX_MONEY"
                    ))
                })?;
                if classifications.is_none() {
                    external.push(ReviewedTransparentOutput {
                        action_index: index as u32,
                        value_zat,
                        script_pubkey: output.script_pubkey().to_bytes(),
                        classification: TransparentOutputClassification::External,
                    });
                }
                result.push(SpendOutput {
                    pool: ReviewPool::Transparent,
                    action_index: index as u32,
                    role,
                    address_kind,
                    receiver_kind: ReceiverKind::Transparent,
                    address: address.clone(),
                    receiver: output.script_pubkey().to_bytes(),
                    amount_zat: value_zat,
                    memo: None,
                    memo_kind: SpendMemoKind::None,
                });
            }
            Ok(())
        })
        .map_err(|e| {
            if missing_address {
                SpendError::MissingData(MissingData::RecipientAddress)
            } else {
                SpendError::InvalidAddress(format!("{e:?}"))
            }
        })?
        .finish();
    Ok((
        pczt,
        TransparentOutputAnalysis {
            review: result,
            facts: classifications.unwrap_or(external),
        },
    ))
}
