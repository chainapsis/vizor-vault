//! Closed verification and signing authority for the first mixed-pool profile.
//!
//! This profile deliberately reuses the account-zero Orchard key for one real
//! Orchard spend and one real Ironwood spend. It does not widen ordinary
//! admission or advertise a new account-export capability.

use super::*;

const ACTIONS_PER_POOL: usize = 2;
const ORCHARD_FLAGS: u8 = 0b0000_0011;
const IRONWOOD_FLAGS: u8 = 0b0000_0111;
const REVIEW_DOMAIN: &[u8] = b"zcash-offline-signer/mixed-pool-review/v1";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct MixedPoolPolicy {
    transaction: Policy,
}

impl MixedPoolPolicy {
    pub fn bounded_testnet() -> Self {
        Self {
            transaction: Policy {
                network: NetworkId::Testnet,
                consensus_branch_id: BranchId::Nu6_3.into(),
                max_pczt_bytes: MAX_PCZT_BYTES,
                max_actions: ACTIONS_PER_POOL,
            },
        }
    }

    fn validate(self) -> Result<Policy, Error> {
        self.transaction.validate_limits()?;
        if self.transaction.network != NetworkId::Testnet
            || self.transaction.max_actions != ACTIONS_PER_POOL
        {
            return Err(Error::InvalidPolicy("mixed_pool_profile"));
        }
        Ok(self.transaction)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MixedPool {
    Orchard,
    Ironwood,
}

impl MixedPool {
    fn protocol_id(self) -> PoolId {
        match self {
            Self::Orchard => PoolId::Orchard,
            Self::Ironwood => PoolId::Ironwood,
        }
    }

    fn encoded(self) -> u8 {
        self.protocol_id() as u8
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct MixedPoolReviewedInput {
    pub pool: MixedPool,
    pub action_index: u32,
    pub value_zat: u64,
    pub nullifier: [u8; 32],
    pub randomized_key: [u8; 32],
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct MixedPoolRequiredSignature {
    pub pool: MixedPool,
    pub action_index: u32,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct MixedPoolReview {
    pub network: ReviewNetwork,
    pub account_commitment: [u8; 32],
    pub transaction_version: u32,
    pub consensus_branch_id: u32,
    pub effect_hash: [u8; 32],
    pub inputs: Vec<MixedPoolReviewedInput>,
    pub external: ReviewedOutput,
    pub change: ReviewedOutput,
    /// Signed pool value balances use input-minus-output convention.
    pub orchard_value_balance_zat: i64,
    pub ironwood_value_balance_zat: i64,
    pub recipient_zat: u64,
    pub fee_zat: u64,
    pub total_debit_zat: u64,
    pub expiry_height: u32,
    pub orchard_action_count: u32,
    pub ironwood_action_count: u32,
    pub required_signatures: Vec<MixedPoolRequiredSignature>,
}

pub struct ValidatedMixedPoolRequest {
    exact_pczt: Vec<u8>,
    policy: MixedPoolPolicy,
    request_id: RequestId,
    account_commitment: AccountCommitment,
    request_digest: RequestDigest,
    effect_hash: [u8; 32],
    review_hash: ReviewHash,
    account: AccountContext,
    required_signatures: Vec<SignatureLocation>,
    review: MixedPoolReview,
}

impl ValidatedMixedPoolRequest {
    pub fn request_digest(&self) -> &RequestDigest {
        &self.request_digest
    }

    pub fn effect_hash(&self) -> &[u8; 32] {
        &self.effect_hash
    }

    pub fn review_hash(&self) -> &ReviewHash {
        &self.review_hash
    }

    pub fn required_signatures(&self) -> &[SignatureLocation] {
        &self.required_signatures
    }

    pub fn review(&self) -> &MixedPoolReview {
        &self.review
    }

    #[cfg(feature = "native-vault")]
    pub(crate) fn account_commitment(&self) -> AccountCommitment {
        self.account_commitment
    }

    #[cfg(feature = "native-vault")]
    pub(crate) fn authorize_native(self) -> AuthorizedMixedPoolRequest {
        AuthorizedMixedPoolRequest { validated: self }
    }

    #[cfg(feature = "test-authorization")]
    pub fn authorize_for_test(self) -> AuthorizedMixedPoolRequest {
        AuthorizedMixedPoolRequest { validated: self }
    }
}

/// A profile-specific one-use authorization with no production constructor.
pub struct AuthorizedMixedPoolRequest {
    validated: ValidatedMixedPoolRequest,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct MixedPoolBinding {
    request_digest: RequestDigest,
    effect_hash: [u8; 32],
    review_hash: ReviewHash,
    required_signatures: Vec<SignatureLocation>,
}

impl From<&ValidatedMixedPoolRequest> for MixedPoolBinding {
    fn from(value: &ValidatedMixedPoolRequest) -> Self {
        Self {
            request_digest: value.request_digest,
            effect_hash: value.effect_hash,
            review_hash: value.review_hash,
            required_signatures: value.required_signatures.clone(),
        }
    }
}

pub fn validate_mixed_pool_signing_request(
    policy: MixedPoolPolicy,
    request: &SigningRequest,
    account: &AccountContext,
) -> Result<ValidatedMixedPoolRequest, Error> {
    let transaction = policy.validate()?;
    if request.network != transaction.network || account.network != transaction.network {
        return Err(Error::NetworkMismatch);
    }
    if request.account_commitment != account.account_commitment {
        return Err(Error::AccountCommitmentMismatch);
    }
    let expected_digest = haze_protocol::compute_request_digest(
        request.request_id,
        request.network,
        request.account_commitment,
        request.pczt(),
    )
    .map_err(|error| Error::Protocol(error.to_string()))?;
    if request.request_digest != expected_digest {
        return Err(Error::RequestDigestMismatch);
    }

    let exact_pczt = request.pczt();
    bounded::preflight(exact_pczt, transaction.max_pczt_bytes)?;
    let mut pczt = Pczt::parse(exact_pczt).map_err(|error| Error::Parse(format!("{error:?}")))?;
    validate_global_fields(transaction, &pczt)?;
    if pczt.has_data_in_pool(PoolType::TRANSPARENT)
        || pczt.has_data_in_pool(PoolType::SAPLING)
        || !pczt.has_data_in_pool(PoolType::ORCHARD)
        || !pczt.has_data_in_pool(PoolType::IRONWOOD)
    {
        return Err(Error::UnsupportedPools);
    }

    // The compact signer view carries Ironwood memo plaintext. Capture it
    // before field resolution reconstructs the output ciphertext.
    let ironwood_memos = capture_ironwood_memos(&pczt)?;
    pczt.resolve_fields()
        .map_err(|error| Error::InvalidPczt(format!("field resolution: {error}")))?;
    let signer = Signer::new(pczt.clone())
        .map_err(|error| Error::InvalidPczt(format!("signer parse: {error:?}")))?;
    let sighash = signer.shielded_sighash();
    let effect_hash = transaction_effect_hash(pczt.clone())?;
    let analysis = analyze_mixed_pool(
        transaction,
        pczt,
        &account.orchard_fvk,
        account.account_commitment,
        effect_hash,
        &ironwood_memos,
        sighash,
    )?;
    let review_hash = ReviewHash::new(hash_mixed_pool_review(&analysis.review)?);

    Ok(ValidatedMixedPoolRequest {
        exact_pczt: exact_pczt.to_vec(),
        policy,
        request_id: request.request_id,
        account_commitment: request.account_commitment,
        request_digest: request.request_digest,
        effect_hash,
        review_hash,
        account: account.clone(),
        required_signatures: analysis.required_signatures,
        review: analysis.review,
    })
}

pub fn sign_mixed_pool_authorized(
    authorized: AuthorizedMixedPoolRequest,
    seed: &[u8],
) -> Result<SigningResponse, Error> {
    let validated = authorized.validated;
    validate_seed(seed)?;
    let expected_binding = MixedPoolBinding::from(&validated);
    let request = SigningRequest::new(
        validated.request_id,
        validated.policy.transaction.network,
        validated.account_commitment,
        validated.exact_pczt.clone(),
    )
    .map_err(|error| Error::Protocol(error.to_string()))?;
    let fresh =
        validate_mixed_pool_signing_request(validated.policy, &request, &validated.account)?;
    if MixedPoolBinding::from(&fresh) != expected_binding {
        return Err(Error::AuthorizationBindingMismatch);
    }

    let spending_key = derive_matching_spending_key(&validated.account, seed)?;
    let ask = SpendAuthorizingKey::from(&spending_key);
    let mut pczt =
        Pczt::parse(&validated.exact_pczt).map_err(|error| Error::Parse(format!("{error:?}")))?;
    pczt.resolve_fields()
        .map_err(|error| Error::InvalidPczt(format!("field resolution: {error}")))?;
    let mut signer = Signer::new(pczt)
        .map_err(|error| Error::InvalidPczt(format!("signer parse: {error:?}")))?;
    for location in &validated.required_signatures {
        match location.pool {
            PoolId::Orchard => signer
                .sign_orchard(location.action_index as usize, &ask)
                .map_err(|error| Error::Signing(format!("{error:?}")))?,
            PoolId::Ironwood => signer
                .sign_ironwood(location.action_index as usize, &ask)
                .map_err(|error| Error::Signing(format!("{error:?}")))?,
            PoolId::Transparent | PoolId::Sapling => return Err(Error::UnsupportedPools),
        }
    }
    let signed = signer.finish();
    let signatures = validated
        .required_signatures
        .iter()
        .map(|location| {
            let signature = match location.pool {
                PoolId::Orchard => signed
                    .orchard()
                    .actions()
                    .get(location.action_index as usize)
                    .and_then(|action| *action.spend().spend_auth_sig()),
                PoolId::Ironwood => signed
                    .ironwood()
                    .actions()
                    .get(location.action_index as usize)
                    .and_then(|action| *action.spend().spend_auth_sig()),
                PoolId::Transparent | PoolId::Sapling => return Err(Error::UnsupportedPools),
            }
            .ok_or_else(|| {
                Error::Signing(format!(
                    "signature missing at {:?} action {}",
                    location.pool, location.action_index
                ))
            })?;
            Ok(ActionSignature {
                pool: location.pool,
                action_index: location.action_index,
                signature,
            })
        })
        .collect::<Result<Vec<_>, Error>>()?;

    SigningResponse::new(
        validated.request_id,
        validated.account_commitment,
        validated.request_digest,
        validated.review_hash,
        signatures,
    )
    .map_err(|error| Error::Protocol(error.to_string()))
}

struct MixedPoolAnalysis {
    required_signatures: Vec<SignatureLocation>,
    review: MixedPoolReview,
}

#[derive(Default)]
struct PoolAnalysis {
    inputs: Vec<MixedPoolReviewedInput>,
    required: Vec<SignatureLocation>,
    input_zat: u64,
    output_zat: u64,
    declared_value_balance_zat: Option<i64>,
}

fn analyze_mixed_pool(
    policy: Policy,
    pczt: Pczt,
    fvk: &FullViewingKey,
    account_commitment: AccountCommitment,
    effect_hash: [u8; 32],
    ironwood_memos: &[Option<[u8; 512]>],
    sighash: [u8; 32],
) -> Result<MixedPoolAnalysis, Error> {
    let mut orchard = PoolAnalysis::default();
    let verifier = Verifier::new(pczt).with_orchard::<String, _>(|bundle| {
        validate_bundle_header(bundle, ACTIONS_PER_POOL, ORCHARD_FLAGS, "Orchard")?;
        for (index, action) in bundle.actions().iter().enumerate() {
            validate_action_common(action, index, "Orchard")?;
            let spend_value = action
                .spend()
                .value()
                .ok_or_else(|| custom(format!("Orchard action {index}: missing spend value")))?
                .inner();
            let output_value = action
                .output()
                .value()
                .ok_or_else(|| custom(format!("Orchard action {index}: missing output value")))?
                .inner();
            orchard.input_zat = orchard
                .input_zat
                .checked_add(spend_value)
                .ok_or_else(|| custom("Orchard input sum overflow"))?;
            orchard.output_zat = orchard
                .output_zat
                .checked_add(output_value)
                .ok_or_else(|| custom("Orchard output sum overflow"))?;
            if output_value != 0 {
                return Err(custom(format!(
                    "Orchard action {index}: only zero-value padding outputs are admitted"
                )));
            }
            classify_spend(
                action,
                index,
                spend_value,
                MixedPool::Orchard,
                fvk,
                sighash,
                &mut orchard,
            )?;
        }
        orchard.declared_value_balance_zat = Some(bundle_value_balance(bundle)?);
        Ok(())
    });
    let pczt = verifier
        .map_err(|error| Error::InvalidPczt(format!("{error:?}")))?
        .finish();

    let mut ironwood = PoolAnalysis::default();
    let mut external = Vec::new();
    let mut change = Vec::new();
    let verifier = Verifier::new(pczt).with_ironwood::<String, _>(|bundle| {
        validate_bundle_header(bundle, ACTIONS_PER_POOL, IRONWOOD_FLAGS, "Ironwood")?;
        for (index, action) in bundle.actions().iter().enumerate() {
            validate_action_common(action, index, "Ironwood")?;
            let spend_value = action
                .spend()
                .value()
                .ok_or_else(|| custom(format!("Ironwood action {index}: missing spend value")))?
                .inner();
            let output_value = action
                .output()
                .value()
                .ok_or_else(|| custom(format!("Ironwood action {index}: missing output value")))?
                .inner();
            ironwood.input_zat = ironwood
                .input_zat
                .checked_add(spend_value)
                .ok_or_else(|| custom("Ironwood input sum overflow"))?;
            ironwood.output_zat = ironwood
                .output_zat
                .checked_add(output_value)
                .ok_or_else(|| custom("Ironwood output sum overflow"))?;
            classify_spend(
                action,
                index,
                spend_value,
                MixedPool::Ironwood,
                fvk,
                sighash,
                &mut ironwood,
            )?;
            if output_value == 0 {
                return Err(custom(format!(
                    "Ironwood action {index}: zero-value output is outside the profile"
                )));
            }
            let recipient = action
                .output()
                .recipient()
                .as_ref()
                .ok_or_else(|| custom(format!("Ironwood action {index}: missing recipient")))?;
            let owned_scope = fvk.scope_for_address(recipient);
            let address = match owned_scope {
                None => {
                    let user_address =
                        action.output().user_address().as_ref().ok_or_else(|| {
                            custom(format!("Ironwood action {index}: missing user address"))
                        })?;
                    verify_user_address(policy.network, user_address, recipient)
                        .map_err(|error| custom(format!("Ironwood action {index}: {error}")))?;
                    user_address.clone()
                }
                Some(Scope::Internal) => orchard_only_address(policy.network, recipient),
                Some(Scope::External) => {
                    return Err(custom(format!(
                        "Ironwood action {index}: account-owned output is not internal change"
                    )));
                }
            };
            let memo = ironwood_memos
                .get(index)
                .and_then(|memo| *memo)
                .ok_or_else(|| {
                    custom(format!(
                        "Ironwood action {index}: real output requires compact memo plaintext"
                    ))
                })?;
            let output = ReviewedOutput {
                action_index: index as u32,
                address,
                receiver: recipient.to_raw_address_bytes().to_vec(),
                amount_zat: output_value,
                memo: memo.to_vec(),
                memo_kind: classify_memo(memo)
                    .map_err(|error| custom(format!("Ironwood action {index}: {error}")))?,
            };
            match owned_scope {
                None => external.push(output),
                Some(Scope::Internal) => change.push(output),
                Some(Scope::External) => unreachable!("handled above"),
            }
        }
        ironwood.declared_value_balance_zat = Some(bundle_value_balance(bundle)?);
        Ok(())
    });
    let pczt = verifier
        .map_err(|error| Error::InvalidPczt(format!("{error:?}")))?
        .finish();

    if orchard.required.len() != 1 || ironwood.required.len() != 1 {
        return Err(Error::UnsupportedShape(
            "exactly one real spend is required in each pool",
        ));
    }
    validate_actual_pool_balance(&orchard)?;
    validate_actual_pool_balance(&ironwood)?;
    let external = take_exactly_one(external, "external Ironwood output")?;
    let change = take_exactly_one(change, "internal Ironwood change output")?;
    if change.memo_kind != MemoKind::Empty {
        return Err(Error::UnsupportedShape("change memo must be empty"));
    }

    let orchard_balance = orchard
        .declared_value_balance_zat
        .ok_or(Error::InvalidBalance)?;
    let ironwood_balance = ironwood
        .declared_value_balance_zat
        .ok_or(Error::InvalidBalance)?;
    let total_balance = orchard_balance
        .checked_add(ironwood_balance)
        .ok_or(Error::InvalidBalance)?;
    // Admission binds the positive fee derived from the actual pool balances.
    // The host's 20_000-zatoshi conventional fixture is not a signer-side cap.
    if total_balance <= 0 {
        return Err(Error::InvalidBalance);
    }
    let fee_zat = u64::try_from(total_balance).map_err(|_| Error::InvalidBalance)?;
    let total_debit_zat = external
        .amount_zat
        .checked_add(fee_zat)
        .ok_or(Error::InvalidBalance)?;
    let total_input_zat = orchard
        .input_zat
        .checked_add(ironwood.input_zat)
        .ok_or(Error::InvalidBalance)?;
    if total_input_zat.checked_sub(change.amount_zat) != Some(total_debit_zat) {
        return Err(Error::InvalidBalance);
    }

    let mut inputs = orchard.inputs;
    inputs.extend(ironwood.inputs);
    let mut required_signatures = orchard.required;
    required_signatures.extend(ironwood.required);
    let review_signatures = required_signatures
        .iter()
        .map(|location| MixedPoolRequiredSignature {
            pool: match location.pool {
                PoolId::Orchard => MixedPool::Orchard,
                PoolId::Ironwood => MixedPool::Ironwood,
                PoolId::Transparent | PoolId::Sapling => unreachable!("profile checked"),
            },
            action_index: location.action_index,
        })
        .collect();
    let orchard_action_count = u32::try_from(pczt.orchard().actions().len())
        .map_err(|_| Error::InvalidPolicy("mixed_pool_orchard_action_count"))?;
    let ironwood_action_count = u32::try_from(pczt.ironwood().actions().len())
        .map_err(|_| Error::InvalidPolicy("mixed_pool_ironwood_action_count"))?;
    Ok(MixedPoolAnalysis {
        required_signatures,
        review: MixedPoolReview {
            network: policy.network.into(),
            account_commitment: *account_commitment.as_bytes(),
            transaction_version: V6_TX_VERSION,
            consensus_branch_id: policy.consensus_branch_id,
            effect_hash,
            inputs,
            recipient_zat: external.amount_zat,
            external,
            change,
            orchard_value_balance_zat: orchard_balance,
            ironwood_value_balance_zat: ironwood_balance,
            fee_zat,
            total_debit_zat,
            expiry_height: *pczt.global().expiry_height(),
            orchard_action_count,
            ironwood_action_count,
            required_signatures: review_signatures,
        },
    })
}

fn validate_bundle_header(
    bundle: &OrchardBundle,
    expected_actions: usize,
    expected_flags: u8,
    pool: &'static str,
) -> Result<(), pczt::roles::verifier::OrchardError<String>> {
    if bundle.actions().len() != expected_actions {
        return Err(custom(format!(
            "{pool} requires exactly {expected_actions} actions"
        )));
    }
    if bundle.flag_byte() != expected_flags {
        return Err(custom(format!("{pool} flags are outside the profile")));
    }
    bundle.verify_cross_address_restriction()?;
    Ok(())
}

fn validate_action_common(
    action: &orchard::pczt::Action,
    index: usize,
    pool: &'static str,
) -> Result<(), pczt::roles::verifier::OrchardError<String>> {
    if action.spend().dummy_sk().is_some() {
        return Err(custom(format!(
            "{pool} action {index}: signer view contains dummy spending key"
        )));
    }
    action
        .verify_cv_net()
        .map_err(|error| custom(format!("{pool} action {index}: invalid cv_net: {error}")))?;
    action
        .output()
        .verify_note_commitment(action.spend())
        .map_err(|error| {
            custom(format!(
                "{pool} action {index}: invalid note commitment: {error}"
            ))
        })?;
    Ok(())
}

fn classify_spend(
    action: &orchard::pczt::Action,
    index: usize,
    spend_value: u64,
    pool: MixedPool,
    fvk: &FullViewingKey,
    sighash: [u8; 32],
    analysis: &mut PoolAnalysis,
) -> Result<(), pczt::roles::verifier::OrchardError<String>> {
    if spend_value == 0 {
        action.spend().verify_nullifier(None).map_err(|error| {
            custom(format!(
                "{pool:?} action {index}: invalid dummy nullifier: {error}"
            ))
        })?;
        action.spend().verify_rk(None).map_err(|error| {
            custom(format!(
                "{pool:?} action {index}: invalid dummy rk: {error}"
            ))
        })?;
        let signature = action.spend().spend_auth_sig().as_ref().ok_or_else(|| {
            custom(format!(
                "{pool:?} action {index}: dummy spend is not preauthorized"
            ))
        })?;
        action
            .spend()
            .rk()
            .verify(&sighash, signature)
            .map_err(|_| custom(format!("{pool:?} action {index}: invalid dummy signature")))?;
    } else {
        action
            .spend()
            .verify_nullifier(Some(fvk))
            .map_err(|error| {
                custom(format!(
                    "{pool:?} action {index}: invalid nullifier/ownership: {error}"
                ))
            })?;
        action
            .spend()
            .verify_rk(Some(fvk))
            .map_err(|error| custom(format!("{pool:?} action {index}: invalid rk: {error}")))?;
        if action.spend().spend_auth_sig().is_some() {
            return Err(custom(format!(
                "{pool:?} action {index}: real spend is already signed"
            )));
        }
        analysis.required.push(SignatureLocation {
            pool: pool.protocol_id(),
            action_index: index as u32,
        });
        analysis.inputs.push(MixedPoolReviewedInput {
            pool,
            action_index: index as u32,
            value_zat: spend_value,
            nullifier: action.spend().nullifier().to_bytes(),
            randomized_key: action.spend().rk().into(),
        });
    }
    Ok(())
}

fn bundle_value_balance(
    bundle: &OrchardBundle,
) -> Result<i64, pczt::roles::verifier::OrchardError<String>> {
    let (magnitude, sign) = bundle.value_sum().magnitude_sign();
    let magnitude =
        i64::try_from(magnitude).map_err(|_| custom("pool value balance exceeds i64"))?;
    Ok(if matches!(sign, Sign::Negative) {
        -magnitude
    } else {
        magnitude
    })
}

fn validate_actual_pool_balance(analysis: &PoolAnalysis) -> Result<(), Error> {
    let actual = i128::from(analysis.input_zat) - i128::from(analysis.output_zat);
    let actual = i64::try_from(actual).map_err(|_| Error::InvalidBalance)?;
    if analysis.declared_value_balance_zat != Some(actual) {
        return Err(Error::InvalidBalance);
    }
    Ok(())
}

fn hash_mixed_pool_review(review: &MixedPoolReview) -> Result<[u8; 32], Error> {
    let mut encoder = minicbor::Encoder::new(Vec::new());
    encoder
        .array(18)
        .and_then(|e| e.u8(1))
        .and_then(|e| {
            e.u8(match review.network {
                ReviewNetwork::Mainnet => 1,
                ReviewNetwork::Testnet => 2,
            })
        })
        .and_then(|e| e.bytes(&review.account_commitment))
        .and_then(|e| e.u32(review.transaction_version))
        .and_then(|e| e.u32(review.consensus_branch_id))
        .and_then(|e| e.bytes(&review.effect_hash))
        .and_then(|e| e.u32(review.expiry_height))
        .and_then(|e| e.i64(review.orchard_value_balance_zat))
        .and_then(|e| e.i64(review.ironwood_value_balance_zat))
        .and_then(|e| e.u64(review.recipient_zat))
        .and_then(|e| e.u64(review.fee_zat))
        .and_then(|e| e.u64(review.total_debit_zat))
        .and_then(|e| e.u32(review.orchard_action_count))
        .and_then(|e| e.u32(review.ironwood_action_count))
        .map_err(|_| Error::Internal("mixed-pool review CBOR".to_owned()))?;
    encoder
        .array(review.inputs.len() as u64)
        .map_err(|_| Error::Internal("mixed-pool inputs CBOR".to_owned()))?;
    for input in &review.inputs {
        encoder
            .array(5)
            .and_then(|e| e.u8(input.pool.encoded()))
            .and_then(|e| e.u32(input.action_index))
            .and_then(|e| e.u64(input.value_zat))
            .and_then(|e| e.bytes(&input.nullifier))
            .and_then(|e| e.bytes(&input.randomized_key))
            .map_err(|_| Error::Internal("mixed-pool input CBOR".to_owned()))?;
    }
    encode_reviewed_output(&mut encoder, &review.external)?;
    encode_reviewed_output(&mut encoder, &review.change)?;
    encoder
        .array(review.required_signatures.len() as u64)
        .map_err(|_| Error::Internal("mixed-pool signatures CBOR".to_owned()))?;
    for signature in &review.required_signatures {
        encoder
            .array(2)
            .and_then(|e| e.u8(signature.pool.encoded()))
            .and_then(|e| e.u32(signature.action_index))
            .map_err(|_| Error::Internal("mixed-pool signature CBOR".to_owned()))?;
    }
    let mut hasher = Sha256::new();
    hasher.update(REVIEW_DOMAIN);
    hasher.update([0]);
    hasher.update(encoder.into_writer());
    Ok(hasher.finalize().into())
}
