//! Version 7 payment members funded by Ironwood notes, ordinary transparent
//! coins or Quantum-Safe coins, encoded as ZIP 374 PCZT version 3.
//!
//! The member keeps the ordinary review schema. Its spends, Ironwood outputs, fee and
//! signature locations are checked as for a version 5 or 6 member. Each Quantum-Safe
//! output is a transparent-pool output with its own address and receiver kinds. One
//! that names this account's receiving key is shown as a claimed own payment that
//! still counts as leaving: review has no seed, so only signing can prove the key.
//!
//! Every version 7 signature signs its own digest. The review binds the transaction
//! effects, every coin digest and any Ironwood binding digest.

use orchard::{Address, Note, keys::Scope, note::ExtractedNoteCommitment, value::NoteValue};
use pczt::v3::Pczt as V3Pczt;
use zcash_primitives::transaction::{
    Authorization, TransactionData,
    sighash::V7SignatureHashes,
    txid::{TxIdDigester, to_txid},
    v7::{ShieldedBundleType, V7Fields},
};
use zcash_protocol::{
    consensus::{BlockHeight, Parameters},
    constants::{V7_TX_VERSION, V7_VERSION_GROUP_ID},
    value::ZatBalance,
};

use super::*;
use crate::bonsai::{self, PqAccount, PqError, PqOwnKeyClaim};

#[path = "v7/coins.rs"]
mod coins;
struct MemberFacts {
    effect_hash: [u8; 32],
    shielded_sighash: [u8; 32],
    inputs: Vec<SpendInput>,
    transparent_inputs: Vec<ReviewedTransparentInput>,
    quantum_safe_inputs: Vec<QuantumSafeInput>,
    outputs: Vec<SpendOutput>,
    input_dependencies: Vec<VerifiedShieldedInputFact>,
    output_dependencies: Vec<VerifiedShieldedOutputFact>,
    transparent_outputs: Vec<ReviewedTransparentOutput>,
    pq_claims: Vec<PqOwnKeyClaim>,
    required: Vec<SignatureLocation>,
    input_zat: u64,
    ironwood_output_zat: u64,
    pq_output_zat: u64,
    opaque_zero_outputs: u32,
    action_count: usize,
    change_index_unusual: bool,
}
const PCZT_VERSION_3: [u8; 4] = 3u32.to_le_bytes();
/// Spends, outputs and cross-address transfers enabled, as upstream builds Ironwood.
const IRONWOOD_FLAGS: u8 = 0b0000_0111;

/// Whether the exact request bytes are a ZIP 374 PCZT version 3.
pub(crate) fn is_v3(bytes: &[u8]) -> bool {
    bytes.len() >= 8 && &bytes[..4] == b"PCZT" && bytes[4..8] == PCZT_VERSION_3
}

/// The allocation-bounded structural pass that must precede the upstream parser,
/// before the network is known: either network's coin type. A shape this pass
/// refuses is invalid input, not a newer encoding.
pub(crate) fn preflight_any_network(bytes: &[u8], max_bytes: usize) -> Result<u32, crate::Error> {
    if bytes.len() > max_bytes {
        return Err(crate::Error::PcztTooLarge);
    }
    let walk = |network| {
        bonsai::round_payment(
            bytes,
            crate::coin_type(network),
            PROVISIONAL_MAX_ACTIONS_PER_POOL,
        )
    };
    match walk(NetworkId::Mainnet) {
        Err(PqError::WrongNetwork) => walk(NetworkId::Testnet),
        result => result,
    }
    .map(|preflight| preflight.consensus_branch_id)
    .map_err(|error| match error {
        PqError::ResourceLimit => crate::Error::CollectionTooLarge,
        _ => crate::Error::Preflight("version 3 PCZT".to_owned()),
    })
}

/// The transaction without proofs or signatures: what every v7 signature commits to.
struct Effects;

impl Authorization for Effects {
    type TransparentAuth = transparent::bundle::EffectsOnly;
    type SaplingAuth = sapling::bundle::EffectsOnly;
    type OrchardAuth = orchard::bundle::EffectsOnly;
}

fn pq_error(error: PqError) -> SpendError {
    match error {
        PqError::UnreviewableMemo => SpendError::UnreviewableMemo,
        PqError::WrongNetwork => SpendError::NetworkMismatch,
        PqError::ReviewChanged => SpendError::ReviewBinding,
        PqError::WrongAccount => SpendError::AccountMismatch,
        PqError::ResourceLimit => SpendError::ResourceCollections,
        PqError::Amounts => SpendError::InvalidBalance,
        PqError::ExpiryOutOfRange => SpendError::ExpiryOutOfRange,
        PqError::ExpiresBeforeActivation => SpendError::ConsensusBranchExpiry,
        PqError::KeyOrigin | PqError::NotOwned => {
            SpendError::InvalidAddress("Quantum-Safe key origin".to_owned())
        }
        PqError::Malformed => SpendError::Parse("version 3 PCZT".to_owned()),
        _ => SpendError::UnsupportedShape("version 7 payment"),
    }
}

fn invalid(what: &str) -> SpendError {
    SpendError::InvalidCommitment(format!("version 7 {what}"))
}

/// Everything a version 7 member adds to the shared review.
pub(super) struct V7Analysis {
    pub(super) pczt: V3Pczt,
    pub(super) review: SpendReview,
    pub(super) facts: VerifiedSpendFacts,
    pub(super) pq_claims: Vec<PqOwnKeyClaim>,
}

fn target_height(
    policy: SpendPolicy,
    params: &impl Parameters,
    expiry: u32,
) -> Result<BlockHeight, SpendError> {
    policy
        .consensus_branch
        .rules()
        .v7_target(params, expiry)
        .map_err(|error| match error {
            crate::Error::ExpiryOutOfRange => SpendError::ExpiryOutOfRange,
            crate::Error::ConsensusBranchExpiry => SpendError::ConsensusBranchExpiry,
            _ => SpendError::UnsupportedConsensusBranch,
        })
}

pub(super) fn analyze<R: SpendRequestView>(
    policy: SpendPolicy,
    request: &R,
    account: &AccountContext,
    transparent: &TransparentAccountContext,
    scope: SpendScope,
) -> Result<V7Analysis, SpendError> {
    analyze_with_params(
        policy,
        request,
        account,
        transparent,
        scope,
        &network_params(policy.network),
    )
}

fn analyze_with_params<R: SpendRequestView>(
    policy: SpendPolicy,
    request: &R,
    account: &AccountContext,
    transparent: &TransparentAccountContext,
    scope: SpendScope,
    params: &impl Parameters,
) -> Result<V7Analysis, SpendError> {
    let bytes = request.pczt();
    let (request_id, request_digest, account_commitment) = (
        request.request_id(),
        request.request_digest(),
        request.account_commitment(),
    );
    if !policy.consensus_branch.rules().supports_v7() {
        // This Vault knows the branch; the version 7 payment does not belong on it.
        return Err(SpendError::UnsupportedShape("version 7 payment before NU8"));
    }
    if bytes.len() > policy.max_signer_pczt_bytes {
        return Err(SpendError::ResourceBytes("version 3 PCZT".to_owned()));
    }
    let preflight = bonsai::round_payment(
        bytes,
        crate::coin_type(policy.network),
        policy.max_actions_per_pool,
    )
    .map_err(|error| match error {
        PqError::ResourceLimit => SpendError::ResourceCollections,
        PqError::ExpiryOutOfRange => SpendError::ExpiryOutOfRange,
        PqError::UnreviewableMemo => SpendError::UnreviewableMemo,
        PqError::WrongNetwork => SpendError::NetworkMismatch,
        _ => SpendError::Parse("version 3 PCZT".to_owned()),
    })?;
    if preflight.consensus_branch_id != policy.consensus_branch.raw() {
        return Err(SpendError::UnsupportedConsensusBranch);
    }
    let target = target_height(policy, params, preflight.expiry_height)?;
    let mut pczt = V3Pczt::parse(bytes, params, target).map_err(|error| match error {
        pczt::v3::Error::WrongNetwork => SpendError::NetworkMismatch,
        pczt::v3::Error::InvalidExpiryHeight => SpendError::ExpiryOutOfRange,
        pczt::v3::Error::Inactive => SpendError::ConsensusBranchExpiry,
        other => SpendError::Parse(format!("{other:?}")),
    })?;
    // One transaction has one encoding, so the parsed fields are all the bytes.
    if *Zeroizing::new(pczt.serialize()) != bytes {
        return Err(SpendError::Parse("non-canonical version 3 PCZT".to_owned()));
    }

    let global = pczt.global();
    if global.consensus_branch_id() != policy.consensus_branch.raw() {
        return Err(SpendError::UnsupportedConsensusBranch);
    }
    if global.tx_version() != V7_TX_VERSION || global.version_group_id() != V7_VERSION_GROUP_ID {
        return Err(SpendError::UnsupportedTransactionVersion);
    }
    if global.coin_type() != crate::coin_type(policy.network) {
        return Err(SpendError::NetworkMismatch);
    }
    if global.expiry_height() != preflight.expiry_height {
        return Err(SpendError::ConsensusBranchExpiry);
    }
    if global.fallback_lock_time() != Some(0) {
        return Err(SpendError::UnsupportedShape("fallback lock time"));
    }
    if global.tx_modifiable() != 0 {
        return Err(SpendError::Modifiable);
    }
    if global.zip233_amount() != 0 || !global.proprietary().is_empty() {
        return Err(SpendError::UnsupportedShape("version 7 global"));
    }
    if pczt.has_sapling_or_orchard() {
        return Err(SpendError::UnsupportedInputPool);
    }
    let pq_account = PqAccount::from_context(account, transparent.seed_fingerprint());
    let fee_zat = pczt
        .fee()
        .map_err(|_| SpendError::InvalidBalance)?
        .into_u64();
    let coin_funded =
        !pczt.transparent().inputs().is_empty() || !pczt.pq_transparent().inputs().is_empty();
    let MemberFacts {
        effect_hash,
        shielded_sighash,
        inputs,
        transparent_inputs,
        quantum_safe_inputs,
        outputs,
        input_dependencies,
        output_dependencies,
        transparent_outputs,
        pq_claims,
        required,
        input_zat,
        ironwood_output_zat,
        pq_output_zat,
        opaque_zero_outputs,
        action_count,
        change_index_unusual,
    } = if coin_funded {
        coins::analyze(bytes, &pq_account, &mut pczt, fee_zat)?
    } else {
        // Upstream reviews a spend only with its viewing key, which the request may
        // omit. Review a private copy that states this account's.
        let filled =
            Zeroizing::new(preflight.with_viewing_key(bytes, &pq_account.orchard_viewing_key));
        let reviewed = V3Pczt::parse(&filled, params, target)
            .map_err(|error| SpendError::Parse(format!("{error:?}")))?;
        ironwood_member(&pczt, &reviewed, account, &pq_account, policy, fee_zat)?
    };
    if required.is_empty() || input_zat == 0 {
        return Err(SpendError::InvalidBalance);
    }
    // The cheap counts first; the shape check below repeats them with the
    // totals.
    if required.len() > policy.max_required_signatures {
        return Err(SpendError::ResourceSignatures);
    }
    if action_count > policy.max_actions_per_pool {
        return Err(SpendError::ResourceActions);
    }
    if action_count > 0 && shielded_sighash == [0; 32] {
        return Err(SpendError::ReviewBinding);
    }
    let total_output = ironwood_output_zat
        .checked_add(pq_output_zat)
        .ok_or(SpendError::Overflow)?;
    ensure_money(input_zat)?;
    ensure_money(total_output)?;
    if input_zat.checked_sub(total_output) != Some(fee_zat) {
        return Err(SpendError::InvalidBalance);
    }

    // The pinned ZIP 317 fee rule over the same verified shapes counts the logical actions
    // that the review shows, at whatever rate the library holds. The comparison uses the
    // rate of the era.
    let rule_fee =
        bonsai::conventional_round_fee(&pczt, params, target, action_count).map_err(pq_error)?;
    let rule_rate = zcash_primitives::transaction::fees::zip317::MARGINAL_FEE.into_u64();
    let total_actions = usize::try_from(rule_fee / rule_rate).map_err(|_| SpendError::Overflow)?;
    if rule_fee % rule_rate != 0 || total_actions < action_count {
        return Err(SpendError::UnsupportedShape("version 7 fee rule"));
    }
    let conventional_fee_zat = conventional_fee(policy.consensus_branch.rules(), total_actions)?;
    // A Bonsai signature pays for its byte weight. That weight is not a
    // collection of actions and cannot drive allocations or the action bound.
    let total_actions = if quantum_safe_inputs.is_empty() {
        total_actions
    } else {
        action_count
            + quantum_safe_inputs
                .len()
                .max(pczt.transparent().outputs().len() + pczt.pq_transparent().outputs().len())
    };
    // Vault's one shape check, with the version 7 review items.
    let listed = |pool: ReviewPool, quantum_safe: bool| {
        outputs
            .iter()
            .filter(|output| {
                output.pool == pool
                    && (output.receiver_kind == ReceiverKind::QuantumSafe) == quantum_safe
            })
            .count()
    };
    policy.check_shape(&SpendShape {
        ironwood_actions: action_count,
        transparent_inputs: transparent_inputs.len(),
        transparent_outputs: listed(ReviewPool::Transparent, false),
        quantum_safe_inputs: quantum_safe_inputs.len(),
        quantum_safe_outputs: listed(ReviewPool::Transparent, true),
        transparent_actions: total_actions - action_count,
        required_signatures: required.len(),
        review_items: ReviewItemRule::Version7 {
            valued_ironwood_outputs: listed(ReviewPool::Ironwood, false),
        },
        ..SpendShape::default()
    })?;
    debug_assert_eq!(
        listed(ReviewPool::Transparent, false)
            + listed(ReviewPool::Transparent, true)
            + listed(ReviewPool::Ironwood, false),
        outputs.len()
    );
    let transparent_actions = total_actions - action_count;
    let external_payment_zat = outputs
        .iter()
        .filter(|output| {
            matches!(
                output.role,
                OutputRole::ExternalPayment
                    | OutputRole::OwnedExternalPayment
                    | OutputRole::ClaimedOwnPayment
            )
        })
        .try_fold(0u64, |sum, output| sum.checked_add(output.amount_zat))
        .ok_or(SpendError::Overflow)?;
    let external_debit_zat = outputs
        .iter()
        .filter(|output| output.role.leaves_account())
        .try_fold(fee_zat, |sum, output| sum.checked_add(output.amount_zat))
        .ok_or(SpendError::Overflow)?;

    let mut review = SpendReview {
        schema_version: SPEND_REVIEW_SCHEMA_VERSION,
        request_id: *request_id.as_bytes(),
        request_digest: *request_digest.as_bytes(),
        network: policy.network.into(),
        account_commitment: *account_commitment.as_bytes(),
        transaction_version: V7_TX_VERSION,
        consensus_branch_id: policy.consensus_branch.raw(),
        expiry_height: pczt.global().expiry_height(),
        scope,
        effect_hash,
        shielded_sighash,
        inputs,
        transparent_inputs,
        quantum_safe_inputs,
        outputs,
        opaque_zero_outputs: (opaque_zero_outputs != 0)
            .then_some(OpaqueZeroOutputCount {
                pool: ReviewPool::Ironwood,
                count: opaque_zero_outputs,
            })
            .into_iter()
            .collect(),
        pool_balances: vec![
            pool_balance(ReviewPool::Orchard, 0, 0),
            pool_balance(
                ReviewPool::Ironwood,
                if coin_funded { 0 } else { input_zat },
                ironwood_output_zat,
            ),
            pool_balance(
                ReviewPool::Transparent,
                if coin_funded { input_zat } else { 0 },
                pq_output_zat,
            ),
        ],
        fee_zat,
        conventional_fee_zat,
        fee_overpay_zat: fee_zat.saturating_sub(conventional_fee_zat),
        change_index_unusual,
        external_payment_zat,
        external_debit_zat,
        required_signatures: required,
        action_counts: vec![
            ActionCount {
                pool: ReviewPool::Transparent,
                actions: transparent_actions as u32,
            },
            ActionCount {
                pool: ReviewPool::Orchard,
                actions: 0,
            },
            ActionCount {
                pool: ReviewPool::Ironwood,
                actions: action_count as u32,
            },
        ],
        resource_usage: ResourceUsage {
            signer_pczt_bytes: bytes
                .len()
                .try_into()
                .map_err(|_| SpendError::ResourceBytes("length does not fit u32".to_owned()))?,
            total_actions: total_actions as u32,
            required_signatures: 0,
            review_protobuf_bytes: 0,
        },
    };
    review.resource_usage.required_signatures = review.required_signatures.len() as u32;
    let facts = VerifiedSpendFacts {
        effect_hash,
        shielded_sighash: review.shielded_sighash,
        shielded_inputs: input_dependencies,
        shielded_outputs: output_dependencies,
        transparent_inputs: review.transparent_inputs.clone(),
        transparent_outputs,
    };
    Ok(V7Analysis {
        pczt,
        review,
        facts,
        pq_claims,
    })
}

fn ironwood_member(
    pczt: &V3Pczt,
    with_key: &V3Pczt,
    account: &AccountContext,
    pq_account: &PqAccount,
    policy: SpendPolicy,
    fee_zat: u64,
) -> Result<MemberFacts, SpendError> {
    if !pczt.transparent().outputs().is_empty() || pczt.pq_transparent().outputs().is_empty() {
        return Err(SpendError::UnsupportedShape("version 7 outputs"));
    }

    let bundle = pczt
        .ironwood_bundle()
        .map_err(|error| invalid(&format!("bundle: {error:?}")))?
        .ok_or(SpendError::UnsupportedShape("version 7 without Ironwood"))?;
    let actions = bundle.actions();
    // A keyless note of another account is a mismatch, not a malformed request.
    if actions.iter().any(|action| {
        action.spend().spend_auth_sig().is_none()
            && action
                .spend()
                .recipient()
                .is_some_and(|to| account.orchard_spend_scope(&to).is_none())
    }) {
        return Err(SpendError::AccountMismatch);
    }

    // Bind the disclosed values and notes to the original actions before reviewing
    // the copy with the account's viewing key.
    for (index, action) in actions.iter().enumerate() {
        action
            .verify_cv_net()
            .map_err(|_| invalid(&format!("action {index}: cv_net")))?;
        action
            .output()
            .verify_note_commitment(action.spend())
            .map_err(|_| invalid(&format!("action {index}: note commitment")))?;
    }
    let shielded = with_key
        .review_shielded()
        .map_err(|error| invalid(&format!("review: {error:?}")))?;
    if !shielded.orchard.is_empty() {
        return Err(SpendError::UnsupportedInputPool);
    }
    if actions.len() != shielded.ironwood.len() || actions.len() > policy.max_actions_per_pool {
        return Err(SpendError::ResourceActions);
    }
    if bundle.flag_byte() != IRONWOOD_FLAGS {
        return Err(invalid("Ironwood flags"));
    }

    let effects = effects(pczt, &bundle, fee_zat)?;
    let effect_hash: [u8; 32] = *to_txid(
        effects.version(),
        effects.consensus_branch_id(),
        &effects.digest(TxIdDigester),
    )
    .as_ref();
    let digests = V7SignatureHashes::new(&effects, &[])
        .and_then(|hashes| hashes.shielded_sighashes(ShieldedBundleType::Ironwood))
        .map_err(|_| invalid("signature digests"))?;
    if digests.spend_auth().len() != actions.len() {
        return Err(invalid("signature digests"));
    }

    let fvk = &account.orchard_fvk;
    let fvk_bytes = fvk.to_bytes();
    // Before any output: to this account, the owner's change looks like an external
    // payment without its address.
    if shielded.ironwood.iter().any(|reviewed| {
        reviewed.alpha.is_some() && reviewed.spend_fvk.is_some_and(|key| key != &fvk_bytes)
    }) {
        return Err(SpendError::AccountMismatch);
    }

    let mut inputs = Vec::new();
    let mut outputs = Vec::new();
    let mut required = Vec::new();
    let mut input_dependencies = Vec::new();
    let mut output_dependencies = Vec::new();
    let mut input_zat = 0u64;
    let mut ironwood_output_zat = 0u64;
    let mut opaque_zero_outputs = 0u32;
    for (index, (action, reviewed)) in actions.iter().zip(&shielded.ironwood).enumerate() {
        let action_index = u32::try_from(index).map_err(|_| SpendError::Overflow)?;
        // Our own recomputation must agree with what upstream verified against.
        if reviewed.sighash != digests.spend_auth()[index] {
            return Err(invalid("signature digest"));
        }
        let spend_value = reviewed.spend_value.into_u64();
        let output_value = reviewed.output_value.into_u64();
        ensure_money(spend_value)?;
        ensure_money(output_value)?;
        input_zat = input_zat
            .checked_add(spend_value)
            .ok_or(SpendError::Overflow)?;
        ironwood_output_zat = ironwood_output_zat
            .checked_add(output_value)
            .ok_or(SpendError::Overflow)?;
        if crate::governance::tx1_balance(spend_value, output_value).is_some() {
            return Err(SpendError::UnsupportedShape("delegation-shaped payment"));
        }

        let spend = action.spend();
        match reviewed.alpha {
            // Upstream verified the signature against this action's digest.
            None => {
                if spend_value != 0 {
                    return Err(invalid(&format!(
                        "action {index}: owned spend already signed"
                    )));
                }
                if spend.verify_nullifier(None).is_err() || spend.verify_rk(None).is_err() {
                    return Err(invalid(&format!("action {index}: dummy identity")));
                }
                inputs.push(SpendInput {
                    pool: ReviewPool::Ironwood,
                    action_index,
                    value_zat: 0,
                    nullifier: spend.nullifier().to_bytes(),
                    randomized_key: spend.rk().into(),
                    authorization: InputAuthorization::PreauthorizedDummy,
                    address_source: AddressSource::Standard,
                });
            }
            Some(alpha) => {
                if alpha == [0; 32] {
                    return Err(invalid(&format!("action {index}: zero spend randomizer")));
                }
                // Upstream already refused a spend that leaves out a field.
                if reviewed.spend_fvk != Some(&fvk_bytes)
                    || spend.verify_nullifier(Some(fvk)).is_err()
                    || spend.verify_rk(Some(fvk)).is_err()
                {
                    return Err(SpendError::AccountMismatch);
                }
                let recipient = spend
                    .recipient()
                    .ok_or(SpendError::MissingData(MissingData::NoteData))?;
                if account.orchard_spend_scope(&recipient).is_none() {
                    return Err(SpendError::AccountMismatch);
                }
                let note = Note::from_parts(
                    recipient,
                    NoteValue::from_raw(spend_value),
                    spend
                        .rho()
                        .ok_or(SpendError::MissingData(MissingData::NoteData))?,
                    spend
                        .rseed()
                        .ok_or(SpendError::MissingData(MissingData::NoteData))?,
                    *spend.note_version(),
                )
                .into_option()
                .ok_or_else(|| invalid(&format!("action {index}: invalid spend note")))?;
                required.push(SignatureLocation {
                    pool: ReviewPool::Ironwood,
                    action_index,
                });
                input_dependencies.push(VerifiedShieldedInputFact {
                    pool: ReviewPool::Ironwood,
                    action_index,
                    value_zat: spend_value,
                    recipient: recipient.to_raw_address_bytes(),
                    nullifier: spend.nullifier().to_bytes(),
                    note_commitment: ExtractedNoteCommitment::from(note.commitment()).to_bytes(),
                });
                inputs.push(SpendInput {
                    pool: ReviewPool::Ironwood,
                    action_index,
                    value_zat: spend_value,
                    nullifier: spend.nullifier().to_bytes(),
                    randomized_key: spend.rk().into(),
                    authorization: InputAuthorization::Required,
                    address_source: AddressSource::Standard,
                });
            }
        }

        let note_commitment = action.output().cmx().to_bytes();
        let recipient = Address::from_raw_address_bytes(&reviewed.recipient)
            .into_option()
            .ok_or_else(|| invalid(&format!("action {index}: output recipient")))?;
        let memo = reviewed
            .memo
            .as_ref()
            .map(pczt::orchard::MemoPlaintext::to_memo);
        if output_value == 0 {
            // Padding stays an opaque count, but never hides a nonempty memo.
            if memo.is_some_and(|memo| {
                memo.iter().any(|byte| *byte != 0)
                    && !matches!(classify_memo(memo), Ok(MemoKind::Empty))
            }) {
                return Err(invalid(&format!(
                    "action {index}: incomplete zero-output review"
                )));
            }
            opaque_zero_outputs = opaque_zero_outputs
                .checked_add(1)
                .ok_or(SpendError::Overflow)?;
            output_dependencies.push(VerifiedShieldedOutputFact {
                pool: ReviewPool::Ironwood,
                action_index,
                value_zat: 0,
                receiver: None,
                role: None,
                note_commitment,
            });
            continue;
        }
        let (role, address) = match account.orchard_scope(&recipient) {
            Some(Scope::External) => (
                OutputRole::OwnedExternalPayment,
                orchard_only_address(policy.network, &recipient),
            ),
            Some(Scope::Internal) => (
                OutputRole::OwnedInternal,
                orchard_only_address(policy.network, &recipient),
            ),
            None => {
                let address = reviewed
                    .user_address
                    .ok_or(SpendError::MissingData(MissingData::RecipientAddress))?;
                crate::verify_user_address(policy.network, address, &recipient)
                    .map_err(|error| invalid(&format!("action {index}: {error}")))?;
                (OutputRole::ExternalPayment, address.to_owned())
            }
        };
        let memo = memo.ok_or(SpendError::MissingData(MissingData::Memo))?;
        let memo_kind = match classify_memo(memo)
            .map_err(|error| invalid(&format!("action {index}: {error}")))?
        {
            MemoKind::Empty => SpendMemoKind::Empty,
            MemoKind::Text => SpendMemoKind::Text,
            MemoKind::Arbitrary => SpendMemoKind::Arbitrary,
        };
        let receiver = recipient.to_raw_address_bytes();
        output_dependencies.push(VerifiedShieldedOutputFact {
            pool: ReviewPool::Ironwood,
            action_index,
            value_zat: output_value,
            receiver: Some(receiver),
            role: Some(role),
            note_commitment,
        });
        outputs.push(SpendOutput {
            pool: ReviewPool::Ironwood,
            action_index,
            role,
            address_kind: classify_address_kind(policy.network, &address)
                .map_err(|error| invalid(&format!("action {index}: {error}")))?,
            receiver_kind: ReceiverKind::Orchard,
            address,
            receiver: receiver.to_vec(),
            amount_zat: output_value,
            memo: Some(memo.to_vec()),
            memo_kind,
        });
    }
    if required.is_empty() || input_zat == 0 {
        return Err(SpendError::UnsupportedShape(
            "version 7 without a funded spend",
        ));
    }
    if required.len() > policy.max_required_signatures {
        return Err(SpendError::ResourceSignatures);
    }

    let (pq_outputs, pq_claims) = bonsai::round_pq_outputs(pczt, pq_account).map_err(pq_error)?;
    let mut pq_output_zat = 0u64;
    for (index, output) in pq_outputs.into_iter().enumerate() {
        ensure_money(output.value)?;
        pq_output_zat = pq_output_zat
            .checked_add(output.value)
            .ok_or(SpendError::Overflow)?;
        outputs.push(SpendOutput {
            pool: ReviewPool::Transparent,
            action_index: u32::try_from(index).map_err(|_| SpendError::Overflow)?,
            role: if output.claimed_own_key {
                OutputRole::ClaimedOwnPayment
            } else {
                OutputRole::ExternalPayment
            },
            address_kind: AddressKind::QuantumSafe,
            receiver_kind: ReceiverKind::QuantumSafe,
            address: output.address,
            receiver: output.commitment.to_vec(),
            amount_zat: output.value,
            memo: None,
            memo_kind: SpendMemoKind::None,
        });
    }

    Ok(MemberFacts {
        effect_hash,
        shielded_sighash: digests.binding(),
        inputs,
        transparent_inputs: vec![],
        quantum_safe_inputs: vec![],
        outputs,
        input_dependencies,
        output_dependencies,
        transparent_outputs: vec![],
        pq_claims,
        required,
        input_zat,
        ironwood_output_zat,
        pq_output_zat,
        opaque_zero_outputs,
        action_count: actions.len(),
        change_index_unusual: false,
    })
}

/// Rebuilds the v7 effects that upstream keeps private: the Ironwood bundle, the
/// post-quantum outputs, and the value deltas that no bundle carries.
fn effects(
    pczt: &V3Pczt,
    bundle: &orchard::pczt::Bundle,
    fee_zat: u64,
) -> Result<TransactionData<Effects>, SpendError> {
    let paid = pczt
        .pq_transparent()
        .outputs()
        .iter()
        .try_fold(0u64, |sum, output| {
            sum.checked_add(output.txout().value().into_u64())
        })
        .ok_or(SpendError::Overflow)?;
    let negative = |value: u64| {
        i64::try_from(value)
            .ok()
            .and_then(|value| ZatBalance::from_i64(-value).ok())
            .ok_or(SpendError::InvalidBalance)
    };
    let mut fields = V7Fields::default();
    fields.value_deltas.transparent = negative(paid)?;
    fields.value_deltas.fee = negative(fee_zat)?;
    let effects = TransactionData::<Effects>::from_parts_v7_with_pq(
        bonsai::v7_signing_id(pczt).map_err(|_| SpendError::UnsupportedConsensusBranch)?,
        0,
        pczt.expiry_height(),
        pczt.transparent()
            .extract_effects()
            .map_err(|_| invalid("transparent effects"))?,
        None,
        None,
        bundle
            .extract_effects()
            .map_err(|_| invalid("Ironwood effects"))?,
        fields,
        pczt.pq_transparent()
            .extract_effects()
            .map_err(|_| invalid("PQ effects"))?,
    )
    .map_err(|_| invalid("effects"))?;
    effects
        .check_v7_transaction_rules()
        .map_err(|_| invalid("transaction rules"))?;
    Ok(effects)
}

/// Verifies one exact response against the retained version 3 request: every
/// signature must authorize its action's own digest in the original PCZT.
pub(super) fn verify_response(
    validated: &ValidatedSpend,
    response: &SigningResponse,
) -> Result<(), SpendError> {
    let params = crate::consensus_parameters::network_parameters(validated.policy.network);
    let target = target_height(validated.policy, &params, validated.review.expiry_height)?;
    let mut pczt = V3Pczt::parse(&validated.exact_pczt, &params, target)
        .map_err(|error| SpendError::Parse(format!("{error:?}")))?;
    if !validated.review.quantum_safe_inputs.is_empty() {
        return bonsai::round::verify(
            &mut pczt,
            &validated.review.quantum_safe_inputs,
            &response.signatures,
        )
        .map_err(pq_error);
    }
    if !validated.review.transparent_inputs.is_empty() {
        for (input, signature) in validated
            .review
            .transparent_inputs
            .iter()
            .zip(&response.signatures)
        {
            verify_transparent_input_signature(
                input,
                &signature.compact().map_err(|_| SpendError::ReviewBinding)?,
            )
            .map_err(|_| SpendError::ReviewBinding)?;
        }
        return Ok(());
    }
    for (signature, required) in response
        .signatures
        .iter()
        .zip(&validated.review.required_signatures)
    {
        if required.pool != ReviewPool::Ironwood || signature.pool != PoolId::Ironwood {
            return Err(SpendError::ReviewBinding);
        }
        let index = usize::try_from(required.action_index).map_err(|_| SpendError::Overflow)?;
        pczt.apply_ironwood_signature(
            index,
            signature.compact().map_err(|_| SpendError::ReviewBinding)?,
        )
        .map_err(|error| SpendError::Signing(format!("{error:?}")))?;
    }
    Ok(())
}

/// The keys of this account that a version 7 member's outputs claim. Signing must
/// prove each from the seed before any signature exists.
pub(super) fn claims(validated: &ValidatedSpend) -> &[PqOwnKeyClaim] {
    &validated.pq_claims
}

#[cfg(test)]
#[path = "v7/tests.rs"]
mod tests;

#[cfg(test)]
#[path = "v7/coin_tests.rs"]
mod coin_tests;
