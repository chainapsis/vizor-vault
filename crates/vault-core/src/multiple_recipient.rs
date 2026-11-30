//! Explicit bounded authority for one transaction with multiple recipients.
//!
//! This profile is intentionally separate from the frozen ordinary-send model.
//! It is admitted only by the explicit native multiple-recipient owner. The
//! companion application keeps separate admission policy.

use super::*;
use zeroize::Zeroizing;

pub const MIN_RECIPIENTS: usize = 2;
/// Software-only bound exercised by the public maximum-size host vector.
/// Physical QR and device measurements remain required before product admission.
pub const MAX_RECIPIENTS: usize = 4;
const MAX_PROFILE_ACTIONS: usize = MAX_RECIPIENTS + 1;

/// Fixed authority for the bounded multiple-recipient profile on one network.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct MultipleRecipientPolicy {
    ordinary: Policy,
}

impl MultipleRecipientPolicy {
    pub fn bounded_testnet() -> Self {
        Self::bounded(NetworkId::Testnet)
    }

    pub fn bounded(network: NetworkId) -> Self {
        Self::exact(network, crate::SupportedConsensusBranch::Nu6_3)
    }

    pub fn exact(network: NetworkId, consensus_branch: crate::SupportedConsensusBranch) -> Self {
        Self {
            ordinary: Policy {
                network,
                consensus_branch,
                max_pczt_bytes: MAX_PCZT_BYTES,
                max_actions: MAX_PROFILE_ACTIONS,
            },
        }
    }

    fn validate(self) -> Result<Policy, Error> {
        self.ordinary.validate_limits()?;
        if self.ordinary.max_actions != MAX_PROFILE_ACTIONS {
            return Err(Error::InvalidPolicy("multiple_recipient_profile"));
        }
        Ok(self.ordinary)
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct MultipleRecipientReview {
    pub network: ReviewNetwork,
    pub account_commitment: [u8; 32],
    pub transaction_version: u32,
    pub consensus_branch_id: u32,
    pub pool: ReviewPool,
    pub inputs: Vec<ReviewedInput>,
    /// PCZT action order is review and authorization order.
    pub recipients: Vec<ReviewedOutput>,
    pub change: ReviewedOutput,
    pub recipient_total_zat: u64,
    pub fee_zat: u64,
    pub total_debit_zat: u64,
    pub expiry_height: u32,
    pub action_count: u32,
}

impl MultipleRecipientReview {
    pub fn fee_above_standard(&self) -> bool {
        crate::spend_v2::fee_above_zip317_rev0(self.fee_zat, self.action_count)
    }
}

pub struct ValidatedMultipleRecipientRequest {
    exact_pczt: Zeroizing<Vec<u8>>,
    policy: MultipleRecipientPolicy,
    request_id: RequestId,
    account_commitment: AccountCommitment,
    request_digest: RequestDigest,
    effect_hash: [u8; 32],
    review_hash: ReviewHash,
    account: AccountContext,
    required_signatures: Vec<SignatureLocation>,
    review: MultipleRecipientReview,
}

impl ValidatedMultipleRecipientRequest {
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

    pub fn review(&self) -> &MultipleRecipientReview {
        &self.review
    }

    #[cfg(feature = "native-vault")]
    pub(crate) fn account_commitment(&self) -> AccountCommitment {
        self.account_commitment
    }

    #[cfg(feature = "native-vault")]
    pub(crate) fn authorize_native(self) -> AuthorizedMultipleRecipientRequest {
        AuthorizedMultipleRecipientRequest { validated: self }
    }

    #[cfg(feature = "test-authorization")]
    pub fn authorize_for_test(self) -> AuthorizedMultipleRecipientRequest {
        AuthorizedMultipleRecipientRequest { validated: self }
    }
}

/// A distinct one-use authorization that cannot enter the ordinary signer API.
pub struct AuthorizedMultipleRecipientRequest {
    validated: ValidatedMultipleRecipientRequest,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct MultipleRecipientBinding {
    request_digest: RequestDigest,
    effect_hash: [u8; 32],
    review_hash: ReviewHash,
    required_signatures: Vec<SignatureLocation>,
}

impl From<&ValidatedMultipleRecipientRequest> for MultipleRecipientBinding {
    fn from(value: &ValidatedMultipleRecipientRequest) -> Self {
        Self {
            request_digest: value.request_digest,
            effect_hash: value.effect_hash,
            review_hash: value.review_hash,
            required_signatures: value.required_signatures.clone(),
        }
    }
}

pub fn validate_multiple_recipient_signing_request(
    policy: MultipleRecipientPolicy,
    request: &SigningRequest,
    account: &AccountContext,
) -> Result<ValidatedMultipleRecipientRequest, Error> {
    let ordinary = policy.validate()?;
    if request.network != ordinary.network || account.network != ordinary.network {
        return Err(Error::NetworkMismatch);
    }
    if request.account_commitment != account.account_commitment {
        return Err(Error::AccountCommitmentMismatch);
    }
    let expected_digest = vault_protocol::compute_request_digest(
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
    bounded::preflight(exact_pczt, ordinary.max_pczt_bytes)?;
    let mut pczt = Pczt::parse(exact_pczt).map_err(|error| Error::Parse(format!("{error:?}")))?;
    if !pczt.sapling().spends().is_empty() || !pczt.sapling().outputs().is_empty() {
        return Err(Error::UnsupportedSapling);
    }
    validate_global(ordinary, &pczt)?;
    validate_external_review_addresses(&pczt, &account.orchard_fvk)?;
    let memos = capture_ironwood_memos(&pczt)?;
    pczt.resolve_fields()
        .map_err(|error| Error::InvalidPczt(format!("field resolution: {error}")))?;
    let signer = Signer::new(pczt.clone())
        .map_err(|error| Error::InvalidPczt(format!("signer parse: {error:?}")))?;
    let analysis = analyze_multiple_recipient(
        ordinary,
        pczt,
        &account.orchard_fvk,
        account.account_commitment,
        &memos,
        signer.shielded_sighash(),
    )?;
    let effect_hash = transaction_effect_hash(analysis.pczt.clone())?;
    let review_hash = ReviewHash::new(hash_multiple_recipient_review(&analysis.review)?);

    Ok(ValidatedMultipleRecipientRequest {
        exact_pczt: Zeroizing::new(exact_pczt.to_vec()),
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

pub fn sign_multiple_recipient_authorized(
    authorized: AuthorizedMultipleRecipientRequest,
    seed: &[u8],
) -> Result<SigningResponse, Error> {
    let validated = authorized.validated;
    validate_seed(seed)?;
    let expected_binding = MultipleRecipientBinding::from(&validated);
    let request = SigningRequest::new(
        validated.request_id,
        validated.policy.ordinary.network,
        validated.account_commitment,
        validated.exact_pczt.to_vec(),
    )
    .map_err(|error| Error::Protocol(error.to_string()))?;
    let fresh = validate_multiple_recipient_signing_request(
        validated.policy,
        &request,
        &validated.account,
    )?;
    if MultipleRecipientBinding::from(&fresh) != expected_binding {
        return Err(Error::AuthorizationBindingMismatch);
    }

    let sk = derive_matching_spending_key(&validated.account, seed)?;
    let ask = SpendAuthorizingKey::from(&sk);
    let mut pczt =
        Pczt::parse(&validated.exact_pczt).map_err(|error| Error::Parse(format!("{error:?}")))?;
    pczt.resolve_fields()
        .map_err(|error| Error::InvalidPczt(format!("field resolution: {error}")))?;
    let mut signer = Signer::new(pczt)
        .map_err(|error| Error::InvalidPczt(format!("signer parse: {error:?}")))?;
    for location in &validated.required_signatures {
        signer
            .sign_ironwood(location.action_index as usize, &ask)
            .map_err(|error| Error::Signing(format!("{error:?}")))?;
    }
    let signed = signer.finish();
    let mut signatures = Vec::with_capacity(validated.required_signatures.len());
    for location in &validated.required_signatures {
        let signature = signed
            .ironwood()
            .actions()
            .get(location.action_index as usize)
            .and_then(|action| *action.spend().spend_auth_sig())
            .ok_or(Error::MissingProducedSignature(location.action_index))?;
        signatures.push(ActionSignature {
            pool: PoolId::Ironwood,
            action_index: location.action_index,
            signature,
        });
    }
    SigningResponse::new(
        validated.request_id,
        validated.account_commitment,
        validated.request_digest,
        validated.review_hash,
        signatures,
    )
    .map_err(|error| Error::Protocol(error.to_string()))
}

struct MultipleRecipientAnalysis {
    pczt: Pczt,
    required_signatures: Vec<SignatureLocation>,
    review: MultipleRecipientReview,
}

fn analyze_multiple_recipient(
    policy: Policy,
    pczt: Pczt,
    fvk: &FullViewingKey,
    account_commitment: AccountCommitment,
    memos: &[Option<[u8; 512]>],
    sighash: [u8; 32],
) -> Result<MultipleRecipientAnalysis, Error> {
    let mut required = Vec::new();
    let mut recipients = Vec::new();
    let mut change = Vec::new();
    let mut input_sum = 0u64;
    let mut output_sum = 0u64;
    let mut recipient_total = 0u64;
    let mut inputs = Vec::new();
    let mut declared_value_sum = None;

    let verifier = Verifier::new(pczt).with_ironwood::<String, _>(|bundle| {
        verify_bundle_shape(policy, bundle, None)?;
        for (index, action) in bundle.actions().iter().enumerate() {
            if action.spend().dummy_sk().is_some() {
                return Err(custom(format!(
                    "action {index}: signer view contains dummy spending key"
                )));
            }
            action
                .verify_cv_net()
                .map_err(pczt_verify("cv_net", index))?;
            action
                .output()
                .verify_note_commitment(action.spend())
                .map_err(pczt_verify("note commitment", index))?;
            let spend_value = action
                .spend()
                .value()
                .ok_or_else(|| custom(format!("action {index}: missing spend value")))?
                .inner();
            let output_value = action
                .output()
                .value()
                .ok_or_else(|| custom(format!("action {index}: missing output value")))?
                .inner();
            input_sum = input_sum
                .checked_add(spend_value)
                .ok_or_else(|| custom("input sum overflow"))?;
            output_sum = output_sum
                .checked_add(output_value)
                .ok_or_else(|| custom("output sum overflow"))?;

            if spend_value == 0 {
                action
                    .spend()
                    .verify_nullifier(None)
                    .map_err(pczt_verify("dummy nullifier", index))?;
                action
                    .spend()
                    .verify_rk(None)
                    .map_err(pczt_verify("dummy rk", index))?;
                let signature = action.spend().spend_auth_sig().as_ref().ok_or_else(|| {
                    custom(format!("action {index}: dummy spend is not preauthorized"))
                })?;
                action
                    .spend()
                    .rk()
                    .verify(&sighash, signature)
                    .map_err(|_| custom(format!("action {index}: invalid dummy signature")))?;
            } else {
                action
                    .spend()
                    .verify_nullifier(Some(fvk))
                    .map_err(pczt_verify("nullifier/ownership", index))?;
                action
                    .spend()
                    .verify_rk(Some(fvk))
                    .map_err(pczt_verify("rk", index))?;
                if action.spend().spend_auth_sig().is_some() {
                    return Err(custom(format!(
                        "action {index}: real spend is already signed"
                    )));
                }
                required.push(SignatureLocation {
                    pool: PoolId::Ironwood,
                    action_index: index as u32,
                });
                inputs.push(ReviewedInput {
                    action_index: index as u32,
                    value_zat: spend_value,
                    nullifier: action.spend().nullifier().to_bytes(),
                    randomized_key: action.spend().rk().into(),
                });
            }

            if output_value == 0 {
                return Err(custom(format!(
                    "action {index}: zero-value padded output is outside the profile"
                )));
            }
            let recipient = action
                .output()
                .recipient()
                .as_ref()
                .ok_or_else(|| custom(format!("action {index}: missing output recipient")))?;
            let owned_scope = fvk.scope_for_address(recipient);
            let address = match owned_scope {
                None => {
                    let user_address =
                        action.output().user_address().as_ref().ok_or_else(|| {
                            custom(format!("action {index}: missing user address"))
                        })?;
                    verify_user_address(policy.network, user_address, recipient)
                        .map_err(|error| custom(format!("action {index}: {error}")))?;
                    user_address.clone()
                }
                Some(Scope::Internal) => orchard_only_address(policy.network, recipient),
                Some(Scope::External) => {
                    return Err(custom(format!(
                        "action {index}: account-owned output is not internal change"
                    )));
                }
            };
            let memo = memos.get(index).and_then(|memo| *memo).ok_or_else(|| {
                custom(format!(
                    "action {index}: real output requires compact memo plaintext"
                ))
            })?;
            let item = ReviewedOutput {
                action_index: index as u32,
                address,
                receiver: recipient.to_raw_address_bytes().to_vec(),
                amount_zat: output_value,
                memo: memo.to_vec(),
                memo_kind: classify_memo(memo)
                    .map_err(|error| custom(format!("action {index}: {error}")))?,
            };
            match owned_scope {
                None => {
                    recipient_total = recipient_total
                        .checked_add(output_value)
                        .ok_or_else(|| custom("recipient sum overflow"))?;
                    recipients.push(item);
                }
                Some(Scope::Internal) => change.push(item),
                Some(Scope::External) => unreachable!("handled above"),
            }
        }
        let (magnitude, sign) = bundle.value_sum().magnitude_sign();
        declared_value_sum = Some((magnitude, matches!(sign, Sign::Negative)));
        Ok(())
    });
    let pczt = verifier
        .map_err(|error| Error::InvalidPczt(format!("{error:?}")))?
        .finish();
    if required.len() != 1 {
        return Err(Error::UnsupportedShape(
            "exactly one real spend is required",
        ));
    }
    if !(MIN_RECIPIENTS..=MAX_RECIPIENTS).contains(&recipients.len()) {
        return Err(Error::UnsupportedShape(
            "two to four external recipients are required",
        ));
    }
    if pczt.ironwood().actions().len() != recipients.len() + 1 {
        return Err(Error::UnsupportedShape(
            "action count must equal recipients plus change",
        ));
    }
    let change = take_exactly_one(change, "internal change output")?;
    if change.memo_kind != MemoKind::Empty {
        return Err(Error::UnsupportedShape("change memo must be empty"));
    }
    let fee_zat = input_sum
        .checked_sub(output_sum)
        .ok_or(Error::InvalidBalance)?;
    let (declared_magnitude, declared_negative) =
        declared_value_sum.ok_or(Error::InvalidBalance)?;
    if declared_negative || declared_magnitude != fee_zat {
        return Err(Error::InvalidBalance);
    }
    let total_debit_zat = recipient_total
        .checked_add(fee_zat)
        .ok_or(Error::InvalidBalance)?;
    if input_sum.checked_sub(change.amount_zat) != Some(total_debit_zat) {
        return Err(Error::InvalidBalance);
    }
    let action_count = u32::try_from(pczt.ironwood().actions().len())
        .map_err(|_| Error::InvalidPolicy("multiple_recipient_action_count"))?;
    Ok(MultipleRecipientAnalysis {
        review: MultipleRecipientReview {
            network: policy.network.into(),
            account_commitment: *account_commitment.as_bytes(),
            transaction_version: V6_TX_VERSION,
            consensus_branch_id: policy.consensus_branch.into(),
            pool: ReviewPool::Ironwood,
            inputs,
            recipients,
            change,
            recipient_total_zat: recipient_total,
            fee_zat,
            total_debit_zat,
            expiry_height: *pczt.global().expiry_height(),
            action_count,
        },
        pczt,
        required_signatures: required,
    })
}

/// Recomputes only a historical account binding for a validated public fixture.
/// It creates no validated request, approval, or signing capability.
#[cfg(any(test, feature = "test-authorization"))]
pub fn review_hash_for_account_projection_for_test(
    review: &MultipleRecipientReview,
    account_commitment: vault_protocol::AccountCommitment,
) -> Result<ReviewHash, Error> {
    let mut historical = review.clone();
    historical.account_commitment = *account_commitment.as_bytes();
    Ok(ReviewHash::new(hash_multiple_recipient_review(
        &historical,
    )?))
}

fn hash_multiple_recipient_review(review: &MultipleRecipientReview) -> Result<[u8; 32], Error> {
    let mut encoder = minicbor::Encoder::new(Vec::new());
    encoder
        .array(14)
        .and_then(|e| {
            e.u8(match review.network {
                ReviewNetwork::Mainnet => 1,
                ReviewNetwork::Testnet => 2,
            })
        })
        .and_then(|e| e.bytes(&review.account_commitment))
        .and_then(|e| e.u32(review.transaction_version))
        .and_then(|e| e.u32(review.consensus_branch_id))
        .and_then(|e| e.u8(4))
        .and_then(|e| e.u32(review.expiry_height))
        .and_then(|e| e.u64(review.recipient_total_zat))
        .and_then(|e| e.u64(review.fee_zat))
        .and_then(|e| e.u64(review.total_debit_zat))
        .and_then(|e| e.u32(review.action_count))
        .map_err(|_| Error::Internal("multiple-recipient review CBOR".to_owned()))?;
    encoder
        .array(review.inputs.len() as u64)
        .map_err(|_| Error::Internal("multiple-recipient inputs CBOR".to_owned()))?;
    for input in &review.inputs {
        encoder
            .array(4)
            .and_then(|e| e.u32(input.action_index))
            .and_then(|e| e.u64(input.value_zat))
            .and_then(|e| e.bytes(&input.nullifier))
            .and_then(|e| e.bytes(&input.randomized_key))
            .map_err(|_| Error::Internal("multiple-recipient input CBOR".to_owned()))?;
    }
    encoder
        .array(review.recipients.len() as u64)
        .map_err(|_| Error::Internal("multiple-recipient outputs CBOR".to_owned()))?;
    for recipient in &review.recipients {
        encode_reviewed_output(&mut encoder, recipient)?;
    }
    encode_reviewed_output(&mut encoder, &review.change)?;
    encoder
        .array(review.inputs.len() as u64)
        .map_err(|_| Error::Internal("multiple-recipient signatures CBOR".to_owned()))?;
    for input in &review.inputs {
        encoder
            .array(2)
            .and_then(|e| e.u8(4))
            .and_then(|e| e.u32(input.action_index))
            .map_err(|_| Error::Internal("multiple-recipient signature CBOR".to_owned()))?;
    }
    let mut hasher = Sha256::new();
    hasher.update(b"zcash-offline-signer/multiple-recipient-review/v1");
    hasher.update([0]);
    hasher.update(encoder.into_writer());
    Ok(hasher.finalize().into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use vault_protocol::{Message, UrMessageType};

    #[cfg(feature = "native-vault")]
    fn fixture_seed() -> [u8; 64] {
        bip39::Mnemonic::from_entropy(&[0; 32])
            .unwrap()
            .to_seed_normalized("")
    }

    fn fixture() -> (AccountContext, SigningRequest) {
        let Message::AccountExport(account) = Message::decode_for_ur_type(
            UrMessageType::Account.as_str(),
            include_bytes!(
                "../../vault-mobile/test-fixtures/multiple-recipient-native-vault/account-export.cbor"
            ),
        )
        .unwrap() else {
            panic!("account fixture")
        };
        let Message::SigningRequest(request) = Message::decode_for_ur_type(
            UrMessageType::SignRequest.as_str(),
            include_bytes!(
                "../../vault-mobile/test-fixtures/multiple-recipient-native-vault/request.cbor"
            ),
        )
        .unwrap() else {
            panic!("request fixture")
        };
        assert_eq!(request.account_commitment, account.account_commitment);
        let current = crate::account_export_for_public_seed(
            account.network,
            &[
                0x40, 0x8b, 0x28, 0x5c, 0x12, 0x38, 0x36, 0x00, 0x4f, 0x4b, 0x88, 0x42, 0xc8, 0x93,
                0x24, 0xc1, 0xf0, 0x13, 0x82, 0x45, 0x0c, 0x0d, 0x43, 0x9a, 0xf3, 0x45, 0xba, 0x7f,
                0xc4, 0x9a, 0xcf, 0x70, 0x54, 0x89, 0xc6, 0xfc, 0x77, 0xdb, 0xd4, 0xe3, 0xdc, 0x1d,
                0xd8, 0xcc, 0x6b, 0xc9, 0xf0, 0x43, 0xdb, 0x8a, 0xda, 0x1e, 0x24, 0x3c, 0x4a, 0x0e,
                0xaf, 0xb2, 0x90, 0xd3, 0x99, 0x48, 0x08, 0x40,
            ],
        );
        let context = AccountContext::from_account_export(&current).unwrap();
        let request = SigningRequest::new(
            request.request_id,
            request.network,
            current.account_commitment,
            request.pczt().to_vec(),
        )
        .unwrap();
        (context, request)
    }

    fn validated() -> ValidatedMultipleRecipientRequest {
        let (account, request) = fixture();
        validate_multiple_recipient_signing_request(
            MultipleRecipientPolicy::bounded(request.network),
            &request,
            &account,
        )
        .unwrap()
    }

    #[test]
    fn multiple_recipient_pczt_uses_movable_zeroizing_ownership() {
        let validated = validated();
        let cloned: Zeroizing<Vec<u8>> = validated.exact_pczt.clone();
        assert_eq!(&cloned[..], &validated.exact_pczt[..]);
        let moved: Zeroizing<Vec<u8>> = validated.exact_pczt;
        assert!(!moved.is_empty());
    }

    #[test]
    fn multiple_recipient_signing_still_rejects_an_invalid_seed() {
        let validated = validated();
        assert!(matches!(
            sign_multiple_recipient_authorized(
                AuthorizedMultipleRecipientRequest { validated },
                &[0],
            ),
            Err(Error::InvalidSeedLength)
        ));
    }

    #[cfg(feature = "native-vault")]
    #[test]
    fn signing_revalidates_and_preallocates_exact_signature_count() {
        let validated = validated();
        let required = validated.required_signatures.len();
        let response = sign_multiple_recipient_authorized(
            AuthorizedMultipleRecipientRequest { validated },
            &fixture_seed(),
        )
        .unwrap();
        assert_eq!(response.signatures.len(), required);
        assert_eq!(response.signatures.capacity(), required);
    }
}
