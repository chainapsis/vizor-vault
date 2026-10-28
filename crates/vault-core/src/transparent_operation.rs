//! Bounded transparent spends, verified parent/child pairs and refund shielding.
//!
//! This is a separate authority from the frozen ordinary and TEX profiles. The
//! same single-transaction commitment/fee validator runs for every member.

use std::collections::BTreeSet;

use pczt::Pczt;
use serde::Serialize;
use sha2::{Digest, Sha256};
use thiserror::Error;
use vault_protocol::{
    AccountCommitment, AccountPairingEnvelopeV1, Message, NetworkId, OperationDigest, ReviewHash,
    SigningRequest, TransparentOperationRequest, TransparentOperationResponse,
};
use zcash_keys::address::Address;
use zcash_primitives::transaction::txid::{TxIdDigester, to_txid};
use zcash_script::script::Evaluable;

use crate::spend_v2::{
    AddressKindV2, OutputRoleV2, ReviewPoolV2, SpendError, SpendPolicyV2, SpendScopeV2,
    ValidatedSpendV2, preflight_transparent_spend_bytes, sign_operation_member,
    validate_spend_with_transparent_context,
};
use crate::transparent_inputs::TransparentAccountContext;
use crate::{AccountContext, ReviewNetwork, network_params};

#[derive(Clone)]
pub struct TransparentOperationContext {
    paired: AccountPairingEnvelopeV1,
    account: AccountContext,
    transparent: TransparentAccountContext,
}

impl TransparentOperationContext {
    /// Pairing pins public components. Private completion independently checks
    /// that all components were derived from the freshly retrieved seed.
    pub fn from_pairing(paired: &AccountPairingEnvelopeV1) -> Result<Self, OperationError> {
        Message::AccountPairingEnvelopeV1(Box::new(paired.clone()))
            .encode()
            .map_err(|error| OperationError::Protocol(error.to_string()))?;
        let account = AccountContext::from_pairing_envelope(paired)
            .map_err(|error| OperationError::Context(error.to_string()))?;
        let base = &paired.base_account;
        let transparent_account_pubkey = account
            .transparent_account_pubkey()
            .ok_or(OperationError::Binding("transparent context unavailable"))?;
        let transparent = TransparentAccountContext::new(
            &account,
            base.account_index,
            *base.seed_fingerprint.as_bytes(),
            transparent_account_pubkey,
        )
        .map_err(|error| OperationError::Context(error.to_string()))?;
        Ok(Self {
            paired: paired.clone(),
            account,
            transparent,
        })
    }

    pub fn paired_account(&self) -> &AccountPairingEnvelopeV1 {
        &self.paired
    }

    pub(crate) fn account_context(&self) -> &AccountContext {
        &self.account
    }

    /// Validates one internal signing primitive against this authenticated
    /// O+T pairing. A native owner using this seam must source `self` from its
    /// selected process identity and apply its generation fence separately.
    pub(crate) fn validate_member(
        &self,
        policy: SpendPolicyV2,
        request: &SigningRequest,
        scope: SpendScopeV2,
    ) -> Result<ValidatedSpendV2, SpendError> {
        validate_spend_with_transparent_context(
            policy,
            request,
            &self.account,
            &self.transparent,
            scope,
        )
    }
}

pub struct PreflightedTransparentOperation {
    policy: SpendPolicyV2,
    request: TransparentOperationRequest,
}

pub fn preflight_transparent_operation(
    policy: SpendPolicyV2,
    request: TransparentOperationRequest,
) -> Result<PreflightedTransparentOperation, OperationError> {
    Message::TransparentOperationRequest(Box::new(request.clone()))
        .encode()
        .map_err(|error| OperationError::Protocol(error.to_string()))?;
    if request.network != policy.network {
        return Err(OperationError::Binding("network"));
    }
    for item in &request.transactions {
        preflight_transparent_spend_bytes(policy, item.pczt())
            .map_err(OperationError::Validation)?;
    }
    Ok(PreflightedTransparentOperation { policy, request })
}

impl PreflightedTransparentOperation {
    pub fn network(&self) -> NetworkId {
        self.request.network
    }

    pub fn context_commitment(&self) -> vault_protocol::OperationContextCommitment {
        self.request.context_commitment
    }

    pub fn validate(
        self,
        context: &TransparentOperationContext,
    ) -> Result<ValidatedTransparentOperation, OperationError> {
        validate_transparent_operation(self.policy, &self.request, context)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum PresentationKind {
    Payment,
    LinkedPayment,
    Shielding,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct OperationRecipient {
    pub kind: &'static str,
    pub address: String,
    pub memo_kind: &'static str,
    pub memo: Option<Vec<u8>>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct InternalOutput {
    pub pool: &'static str,
    pub amount_zat: u64,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct OperationTransactionReview {
    pub fee_zat: u64,
    pub expiry_height: u32,
    pub transparent_input_count: u32,
    pub shielded_input_count: u32,
    pub temporary_output_zat: u64,
    pub temporary_input_zat: u64,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct TransparentOperationReview {
    pub schema_version: u8,
    pub network: ReviewNetwork,
    pub account_commitment: [u8; 32],
    pub presentation_kind: PresentationKind,
    pub amount_zat: u64,
    pub total_fee_zat: u64,
    pub total_debit_zat: u64,
    pub recipient: Option<OperationRecipient>,
    pub owned_internal_outputs: Vec<InternalOutput>,
    pub transaction_count: u32,
    pub transactions: Vec<OperationTransactionReview>,
}

pub struct ValidatedTransparentOperation {
    request: TransparentOperationRequest,
    policy: SpendPolicyV2,
    context: TransparentOperationContext,
    members: Vec<ValidatedSpendV2>,
    review: TransparentOperationReview,
    review_hash: ReviewHash,
}

impl ValidatedTransparentOperation {
    pub fn request(&self) -> &TransparentOperationRequest {
        &self.request
    }
    pub fn operation_digest(&self) -> OperationDigest {
        self.request.operation_digest
    }
    pub fn review_hash(&self) -> ReviewHash {
        self.review_hash
    }
    pub fn account_commitment(&self) -> AccountCommitment {
        self.request.account_commitment
    }
    pub fn review(&self) -> &TransparentOperationReview {
        &self.review
    }
    pub fn members(&self) -> &[ValidatedSpendV2] {
        &self.members
    }
    #[cfg(any(test, feature = "test-authorization"))]
    pub fn authorize_for_test(self) -> AuthorizedTransparentOperation {
        AuthorizedTransparentOperation { validated: self }
    }
    #[cfg(feature = "native-vault")]
    pub(crate) fn authorize_native(self) -> AuthorizedTransparentOperation {
        AuthorizedTransparentOperation { validated: self }
    }
}

pub struct AuthorizedTransparentOperation {
    validated: ValidatedTransparentOperation,
}

pub fn validate_transparent_operation(
    policy: SpendPolicyV2,
    request: &TransparentOperationRequest,
    context: &TransparentOperationContext,
) -> Result<ValidatedTransparentOperation, OperationError> {
    let preflight = preflight_transparent_operation(policy, request.clone())?;
    let request = preflight.request;
    if context.paired.base_account.network != request.network
        || context.account.account_commitment() != request.account_commitment
        || context
            .paired
            .operation_context_commitment()
            .map_err(|error| OperationError::Protocol(error.to_string()))?
            != request.context_commitment
    {
        return Err(OperationError::Binding("paired context"));
    }
    let members = request
        .transactions
        .iter()
        .map(|item| {
            let single = SigningRequest::new(
                item.request_id,
                request.network,
                request.account_commitment,
                item.pczt().to_vec(),
            )
            .map_err(|error| OperationError::Protocol(error.to_string()))?;
            context
                .validate_member(policy, &single, SpendScopeV2::Single)
                .map_err(OperationError::Validation)
        })
        .collect::<Result<Vec<_>, _>>()?;
    let signature_count: usize = members
        .iter()
        .map(|member| member.required_signatures().len())
        .sum();
    if signature_count == 0 {
        return Err(OperationError::Topology("signature count"));
    }
    if signature_count > policy.max_required_signatures {
        return Err(OperationError::Validation(
            crate::spend_v2::SpendError::ResourceSignatures,
        ));
    }
    let mut outpoints = BTreeSet::new();
    let mut nullifiers = BTreeSet::new();
    let mut actions = 0u32;
    let mut review_items = 0usize;
    for member in &members {
        let review = member.review();
        actions = actions
            .checked_add(review.resource_usage.total_actions)
            .ok_or(OperationError::Arithmetic)?;
        review_items = review_items
            .checked_add(
                review.inputs.len() + review.transparent_inputs.len() + review.outputs.len(),
            )
            .ok_or(OperationError::Arithmetic)?;
        for input in &review.transparent_inputs {
            if !outpoints.insert((input.prevout_txid, input.prevout_index)) {
                return Err(OperationError::Topology("reused transparent input"));
            }
        }
        for input in &review.inputs {
            if !nullifiers.insert((input.pool as u8, input.nullifier)) {
                return Err(OperationError::Topology("reused shielded input"));
            }
        }
    }
    if actions as usize > policy.max_total_actions {
        return Err(OperationError::Validation(
            crate::spend_v2::SpendError::ResourceActions,
        ));
    }
    if review_items > policy.max_review_items {
        return Err(OperationError::Validation(
            crate::spend_v2::SpendError::ResourceReviewItems,
        ));
    }
    let temporary = match request.edge {
        Some(edge) => {
            let parent = &members[0];
            let child = &members[1];
            if parent.review().expiry_height != child.review().expiry_height
                || parent.review().transaction_version != child.review().transaction_version
                || child.review().transparent_inputs.len() != 1
                || child
                    .review()
                    .inputs
                    .iter()
                    .any(|input| input.value_zat != 0)
            {
                return Err(OperationError::Topology("linked child or expiry"));
            }
            let output = parent
                .review()
                .outputs
                .iter()
                .find(|output| {
                    output.pool == ReviewPoolV2::Transparent
                        && output.action_index == edge.parent_output_index
                })
                .ok_or(OperationError::Topology("parent output"))?;
            if output.amount_zat == 0 {
                return Err(OperationError::Topology("unowned temporary output"));
            }
            let input = child
                .review()
                .transparent_inputs
                .iter()
                .find(|input| input.action_index == edge.child_input_index)
                .ok_or(OperationError::Topology("child input"))?;
            let parent_pczt = Pczt::parse(request.transactions[0].pczt())
                .map_err(|_| OperationError::Topology("parent PCZT"))?;
            let effects = parent_pczt
                .into_effects()
                .map_err(|_| OperationError::Topology("parent effects"))?;
            let txid = to_txid(
                effects.version(),
                effects.consensus_branch_id(),
                &effects.digest(TxIdDigester),
            );
            let child_pczt = Pczt::parse(request.transactions[1].pczt())
                .map_err(|_| OperationError::Topology("child PCZT"))?;
            let raw_input = &child_pczt.transparent().inputs()[edge.child_input_index as usize];
            if input.prevout_txid != *txid.as_ref()
                || input.prevout_index != edge.parent_output_index
                || input.value_zat != output.amount_zat
                || *raw_input.script_pubkey() != output.receiver
            {
                return Err(OperationError::Binding(
                    "parent/child outpoint, value or script",
                ));
            }
            output.amount_zat
        }
        None => 0,
    };

    let mut external = Vec::new();
    let mut internal = Vec::new();
    let mut total_fee = 0u64;
    let mut transactions = Vec::new();
    for (index, member) in members.iter().enumerate() {
        let review = member.review();
        total_fee = total_fee
            .checked_add(review.fee_zat)
            .ok_or(OperationError::Arithmetic)?;
        for output in &review.outputs {
            if index == 0
                && request.edge.is_some_and(|edge| {
                    output.pool == ReviewPoolV2::Transparent
                        && output.action_index == edge.parent_output_index
                })
            {
                continue;
            }
            if output.role == OutputRoleV2::OwnedInternal {
                internal.push(InternalOutput {
                    pool: pool_name(output.pool),
                    amount_zat: output.amount_zat,
                });
            } else {
                if index + 1 != members.len() {
                    return Err(OperationError::Topology("parent payment"));
                }
                external.push(output);
            }
        }
        transactions.push(OperationTransactionReview {
            fee_zat: review.fee_zat,
            expiry_height: review.expiry_height,
            transparent_input_count: review.transparent_inputs.len() as u32,
            shielded_input_count: review
                .required_signatures
                .iter()
                .filter(|location| location.pool != ReviewPoolV2::Transparent)
                .count() as u32,
            temporary_output_zat: if index == 0 { temporary } else { 0 },
            temporary_input_zat: if index == 1 { temporary } else { 0 },
        });
    }
    let (kind, amount, debit, recipient) = if external.is_empty() {
        if members.len() != 1
            || members[0].review().transparent_inputs.is_empty()
            || internal.is_empty()
            || internal.iter().any(|output| output.pool == "transparent")
            || request.tex_recipient.is_some()
        {
            return Err(OperationError::Topology("shielding effects"));
        }
        let amount = internal
            .iter()
            .try_fold(0u64, |sum, output| sum.checked_add(output.amount_zat))
            .ok_or(OperationError::Arithmetic)?;
        (PresentationKind::Shielding, amount, total_fee, None)
    } else {
        if external.len() != 1 || external[0].role != OutputRoleV2::ExternalPayment {
            return Err(OperationError::Topology(
                "one final external recipient required",
            ));
        }
        if members.len() == 1 && members[0].review().transparent_inputs.is_empty() {
            return Err(OperationError::Topology("transparent input required"));
        }
        let output = external[0];
        if output.address_kind == AddressKindV2::Tex
            && members
                .last()
                .expect("nonempty")
                .review()
                .inputs
                .iter()
                .any(|input| input.value_zat != 0)
        {
            return Err(OperationError::Binding("TEX transparent-only source"));
        }
        let mut recipient = OperationRecipient {
            kind: match output.address_kind {
                AddressKindV2::Transparent => "transparent",
                AddressKindV2::Tex => "tex",
                AddressKindV2::Unified => "unified",
                AddressKindV2::Sapling => "sapling",
            },
            address: output.address.clone(),
            memo_kind: match output.memo_kind {
                crate::spend_v2::SpendMemoKindV2::None => "none",
                crate::spend_v2::SpendMemoKindV2::Empty => "empty",
                crate::spend_v2::SpendMemoKindV2::Text => "text",
                crate::spend_v2::SpendMemoKindV2::Arbitrary => "arbitrary",
            },
            memo: output.memo.clone(),
        };
        if let Some(tex) = &request.tex_recipient {
            let Address::Tex(hash) = Address::decode(&network_params(request.network), tex)
                .ok_or(OperationError::Binding("TEX address"))?
            else {
                return Err(OperationError::Binding("TEX address"));
            };
            let expected = transparent::address::TransparentAddress::PublicKeyHash(hash)
                .script()
                .to_bytes();
            if expected != output.receiver
                || output.pool != ReviewPoolV2::Transparent
                || members
                    .last()
                    .expect("nonempty")
                    .review()
                    .inputs
                    .iter()
                    .any(|input| input.value_zat != 0)
            {
                return Err(OperationError::Binding(
                    "TEX transparent-only source or recipient",
                ));
            }
            recipient.kind = "tex";
            recipient.address = tex.clone();
        }
        let amount = output.amount_zat;
        let debit = amount
            .checked_add(total_fee)
            .ok_or(OperationError::Arithmetic)?;
        (
            if members.len() == 2 {
                PresentationKind::LinkedPayment
            } else {
                PresentationKind::Payment
            },
            amount,
            debit,
            Some(recipient),
        )
    };
    if amount == 0 || debit > zcash_protocol::value::MAX_MONEY {
        return Err(OperationError::Arithmetic);
    }
    if members.len() == 2
        && temporary
            != amount
                .checked_add(members[1].review().fee_zat)
                .ok_or(OperationError::Arithmetic)?
    {
        return Err(OperationError::Topology(
            "temporary output must be fully spent",
        ));
    }
    let review = TransparentOperationReview {
        schema_version: 1,
        network: request.network.into(),
        account_commitment: *request.account_commitment.as_bytes(),
        presentation_kind: kind,
        amount_zat: amount,
        total_fee_zat: total_fee,
        total_debit_zat: debit,
        recipient,
        owned_internal_outputs: internal,
        transaction_count: members.len() as u32,
        transactions,
    };
    let mut hash = Sha256::new();
    hash.update(b"zcash-offline-signer/transparent-operation-review/v1\0");
    hash.update(request.operation_digest.0);
    hash.update(request.context_commitment.0);
    hash.update([members.len() as u8]);
    for member in &members {
        hash.update(member.review_hash().as_bytes());
    }
    let review_hash = ReviewHash::new(hash.finalize().into());
    Ok(ValidatedTransparentOperation {
        request,
        policy,
        context: context.clone(),
        members,
        review,
        review_hash,
    })
}

/// Consumes the complete immutable operation and emits no partial response.
pub fn sign_transparent_operation(
    authorized: AuthorizedTransparentOperation,
    seed: &[u8],
) -> Result<TransparentOperationResponse, OperationError> {
    let validated = authorized.validated;
    let fresh =
        validate_transparent_operation(validated.policy, &validated.request, &validated.context)?;
    if fresh.review_hash != validated.review_hash || fresh.review != validated.review {
        return Err(OperationError::Binding("review"));
    }
    let mut responses = Vec::with_capacity(validated.members.len());
    for member in validated.members {
        // The enclosing operation binds the paired account context. Each nested
        // response still binds the member's exact request digest.
        responses.push(sign_operation_member(member, seed).map_err(OperationError::Validation)?);
    }
    TransparentOperationResponse::new(
        validated.request.operation_id,
        validated.request.account_commitment,
        validated.request.context_commitment,
        validated.request.operation_digest,
        validated.review_hash,
        responses,
    )
    .map_err(|error| OperationError::Protocol(error.to_string()))
}

fn pool_name(pool: ReviewPoolV2) -> &'static str {
    match pool {
        ReviewPoolV2::Transparent => "transparent",
        ReviewPoolV2::Sapling => "sapling",
        ReviewPoolV2::Orchard => "orchard",
        ReviewPoolV2::Ironwood => "ironwood",
    }
}

#[derive(Debug, Error, PartialEq, Eq)]
pub enum OperationError {
    #[error("operation protocol: {0}")]
    Protocol(String),
    #[error("operation transaction validation: {0}")]
    Validation(#[source] crate::spend_v2::SpendError),
    #[error("operation account context validation: {0}")]
    Context(String),
    #[error("operation binding mismatch: {0}")]
    Binding(&'static str),
    #[error("unsupported operation topology: {0}")]
    Topology(&'static str),
    #[error("operation amount overflow or invalid amount")]
    Arithmetic,
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::spend_v2::SpendError;
    use crate::transparent_inputs::TransparentOutputClassification;
    use vault_protocol::{
        AccountCapabilities, AccountExport, AccountPairingEnvelopeV1, OperationEdge,
        OperationTransaction, RequestId,
    };
    use zcash_address::unified::{Encoding, Fvk, Ufvk};
    use zcash_keys::keys::UnifiedFullViewingKey;
    use zcash_protocol::consensus::Parameters as _;

    const ACCOUNT: &[u8] = include_bytes!(
        "../../vault-mobile/test-fixtures/linked-tex-native-vault/account-export.cbor"
    );
    const EXTENSION: &[u8] = include_bytes!(
        "../../vault-mobile/test-fixtures/linked-tex-native-vault/tex-account-extension.cbor"
    );
    const FUNDING: &[u8] = include_bytes!(
        "../../vault-mobile/test-fixtures/linked-tex-native-vault/funding-signer.pczt"
    );
    const PAYMENT: &[u8] = include_bytes!(
        "../../vault-mobile/test-fixtures/linked-tex-native-vault/payment-signer.pczt"
    );

    fn fixture(linked: bool) -> (TransparentOperationContext, TransparentOperationRequest) {
        let Message::AccountExport(account) = Message::decode(ACCOUNT).unwrap() else {
            panic!()
        };
        let Message::TexAccountExtension(extension) = Message::decode(EXTENSION).unwrap() else {
            panic!()
        };
        let params = network_params(account.network);
        let decoded = UnifiedFullViewingKey::decode(&params, &account.canonical_ufvk).unwrap();
        let paired_ufvk = Ufvk::try_from_items(vec![
            Fvk::Orchard(decoded.orchard().unwrap().to_bytes()),
            Fvk::P2pkh(extension.transparent_account_pubkey),
        ])
        .unwrap()
        .encode(&params.network_type());
        let paired_account = AccountExport::new(
            account.network,
            account.account_index,
            account.seed_fingerprint,
            paired_ufvk,
            AccountCapabilities::new(AccountCapabilities::KNOWN_MASK).unwrap(),
        )
        .unwrap();
        let paired = AccountPairingEnvelopeV1::new(paired_account).unwrap();
        let context = TransparentOperationContext::from_pairing(&paired).unwrap();
        let mut members = Vec::new();
        if linked {
            members.push(OperationTransaction::new(RequestId([1; 32]), FUNDING.to_vec()).unwrap());
        }
        // Reuse the exact PCZT effects with an ordinary t-address presentation.
        // This test-only metadata edit changes no output script or amount.
        let ordinary_address = Address::Transparent(
            transparent::address::TransparentAddress::PublicKeyHash([4; 20]),
        )
        .encode(&network_params(account.network));
        let payment = pczt::roles::updater::Updater::new(Pczt::parse(PAYMENT).unwrap())
            .update_transparent_with(|mut bundle| {
                bundle.update_output_with(0, |mut output| {
                    output.set_user_address(ordinary_address);
                    Ok(())
                })
            })
            .unwrap()
            .finish()
            .serialize()
            .unwrap();
        members.push(OperationTransaction::new(RequestId([2; 32]), payment).unwrap());
        let request = TransparentOperationRequest::new(
            RequestId([3; 32]),
            account.network,
            paired.base_account.account_commitment,
            paired.operation_context_commitment().unwrap(),
            members,
            linked.then_some(OperationEdge {
                parent_output_index: 0,
                child_input_index: 0,
            }),
            None,
        )
        .unwrap();
        (context, request)
    }

    #[test]
    fn transparent_payment_is_not_tied_to_tex() {
        let (context, request) = fixture(false);
        let validated = validate_transparent_operation(
            SpendPolicyV2::provisional(request.network),
            &request,
            &context,
        )
        .unwrap();
        assert_eq!(
            validated.review.presentation_kind,
            PresentationKind::Payment
        );
        assert_eq!(
            validated.review.recipient.as_ref().unwrap().kind,
            "transparent"
        );
        assert_eq!(validated.review.amount_zat, 75_000);
        assert_eq!(validated.review.total_fee_zat, 10_000);
        assert_eq!(validated.review.total_debit_zat, 85_000);
        assert_eq!(validated.members[0].review().schema_version, 3);
        let facts = validated.members[0].verified_facts();
        assert_eq!(facts.effect_hash, *validated.members[0].effect_hash());
        assert_eq!(facts.transparent_inputs.len(), 1);
        assert_eq!(facts.transparent_outputs.len(), 1);
        let input = &facts.transparent_inputs[0];
        assert_eq!(input.action_index, 0);
        assert_eq!(input.value_zat, 85_000);
        assert_ne!(input.pubkey, [0; 33]);
        assert_ne!(input.sighash, [0; 32]);
        let output = &facts.transparent_outputs[0];
        assert_eq!(output.action_index, 0);
        assert_eq!(output.value_zat, 75_000);
        assert!(!output.script_pubkey.is_empty());
        assert_eq!(
            output.classification,
            TransparentOutputClassification::External
        );
    }

    #[test]
    fn operation_preflight_preserves_the_typed_sapling_rejection() {
        let (context, request) = fixture(false);
        let sapling = std::fs::read(
            std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../../fixtures/producer-contract/v5-orchard-to-sapling/signer.pczt"),
        )
        .unwrap();
        let request = TransparentOperationRequest::new(
            request.operation_id,
            request.network,
            request.account_commitment,
            request.context_commitment,
            vec![OperationTransaction::new(RequestId([0x77; 32]), sapling).unwrap()],
            None,
            None,
        )
        .unwrap();
        assert!(matches!(
            preflight_transparent_operation(
                SpendPolicyV2::provisional(request.network),
                request.clone(),
            ),
            Err(OperationError::Validation(SpendError::UnsupportedSapling))
        ));
        assert!(matches!(
            validate_transparent_operation(
                SpendPolicyV2::provisional(request.network),
                &request,
                &context,
            ),
            Err(OperationError::Validation(SpendError::UnsupportedSapling))
        ));
    }

    #[test]
    fn binds_actual_parent_child_effects_without_parent_ownership_metadata() {
        let (context, request) = fixture(true);
        let parent_pczt = Pczt::parse(request.transactions[0].pczt()).unwrap();
        let parent_effects = parent_pczt.into_effects().unwrap();
        let parent_txid = to_txid(
            parent_effects.version(),
            parent_effects.consensus_branch_id(),
            &parent_effects.digest(TxIdDigester),
        );
        let validated = validate_transparent_operation(
            SpendPolicyV2::provisional(request.network),
            &request,
            &context,
        )
        .unwrap();
        assert_eq!(
            validated.members[0].verified_facts().effect_hash(),
            parent_txid.as_ref()
        );
        assert_eq!(
            validated.review.presentation_kind,
            PresentationKind::LinkedPayment
        );
        assert_eq!(validated.review.total_fee_zat, 25_000);
        assert_eq!(validated.review.total_debit_zat, 100_000);
        assert_eq!(
            validated.review.transactions[0].temporary_output_zat,
            85_000
        );
        assert_eq!(validated.review.transactions[1].temporary_input_zat, 85_000);
        assert!(validated.review.owned_internal_outputs.is_empty());
    }

    #[test]
    fn rejects_substituted_context_and_missing_parent_output() {
        let (context, mut request) = fixture(true);
        request.context_commitment.0[0] ^= 1;
        assert!(
            validate_transparent_operation(
                SpendPolicyV2::provisional(request.network),
                &request,
                &context
            )
            .is_err()
        );
        let (context, request) = fixture(true);
        let request = TransparentOperationRequest::new(
            request.operation_id,
            request.network,
            request.account_commitment,
            request.context_commitment,
            request.transactions,
            Some(OperationEdge {
                parent_output_index: 1,
                child_input_index: 0,
            }),
            None,
        )
        .unwrap();
        assert!(matches!(
            validate_transparent_operation(
                SpendPolicyV2::provisional(request.network),
                &request,
                &context
            ),
            Err(OperationError::Topology("parent output"))
        ));
    }

    #[test]
    fn aggregate_signature_budget_is_a_typed_resource_error() {
        let (context, request) = fixture(true);
        let mut policy = SpendPolicyV2::provisional(request.network);
        policy.max_required_signatures = 1;
        assert!(matches!(
            validate_transparent_operation(policy, &request, &context),
            Err(OperationError::Validation(
                crate::spend_v2::SpendError::ResourceSignatures
            ))
        ));
    }

    #[test]
    fn aggregate_review_budget_is_a_typed_resource_error() {
        let (context, request) = fixture(true);
        let mut policy = SpendPolicyV2::provisional(request.network);
        policy.max_review_items = 3;
        assert!(matches!(
            validate_transparent_operation(policy, &request, &context),
            Err(OperationError::Validation(
                crate::spend_v2::SpendError::ResourceReviewItems
            ))
        ));
    }

    #[cfg(feature = "native-vault")]
    #[test]
    fn complete_member_seam_revalidates_the_actual_transparent_fixture_without_fallback() {
        let (context, request) = fixture(false);
        let item = &request.transactions[0];
        let single = SigningRequest::new(
            item.request_id,
            request.network,
            request.account_commitment,
            item.pczt().to_vec(),
        )
        .unwrap();
        let member = context
            .validate_member(
                SpendPolicyV2::provisional(request.network),
                &single,
                SpendScopeV2::Single,
            )
            .unwrap();
        let seed = bip39::Mnemonic::from_entropy(&[0u8; 32])
            .unwrap()
            .to_seed_normalized("");
        crate::spend_v2::revalidate_bundle_member(member, &seed).unwrap();

        let member = context
            .validate_member(
                SpendPolicyV2::provisional(request.network),
                &single,
                SpendScopeV2::Single,
            )
            .unwrap();
        let foreign_seed = bip39::Mnemonic::from_entropy(&[1u8; 32])
            .unwrap()
            .to_seed_normalized("");
        assert!(matches!(
            crate::spend_v2::revalidate_bundle_member(member, &foreign_seed),
            Err(SpendError::SeedMismatch | SpendError::TransparentInput(_))
        ));
    }

    #[cfg(feature = "native-vault")]
    #[test]
    fn complete_member_revalidation_rejects_same_orchard_with_a_foreign_t_context() {
        use crate::native_vault::VaultDraft;
        use zeroize::Zeroizing;

        let (context, request) = fixture(true);
        let foreign_draft =
            VaultDraft::from_entropy_for_network(Zeroizing::new([1u8; 32]), request.network)
                .unwrap();
        let foreign_words = foreign_draft.word_indices().unwrap();
        let foreign_answers = Zeroizing::new(
            foreign_draft
                .confirmation_positions()
                .map(|position| foreign_words[position as usize]),
        );
        let foreign = foreign_draft.confirm(foreign_answers.as_slice()).unwrap();
        let foreign_account = foreign.paired_account_export().unwrap();
        let foreign_pairing = AccountPairingEnvelopeV1::new(foreign_account).unwrap();
        let foreign_account_context =
            AccountContext::from_pairing_envelope(&foreign_pairing).unwrap();
        let foreign_transparent = TransparentAccountContext::new(
            &context.account,
            context.paired.base_account.account_index,
            *foreign_pairing.base_account.seed_fingerprint.as_bytes(),
            foreign_account_context
                .transparent_account_pubkey()
                .unwrap(),
        )
        .unwrap();
        assert_eq!(
            foreign_transparent.account_commitment(),
            context.account.account_commitment()
        );
        let substituted = TransparentOperationContext {
            paired: context.paired.clone(),
            account: context.account.clone(),
            transparent: foreign_transparent,
        };

        // The funding member has no transparent input, so the foreign public
        // context cannot be rejected merely by an input derivation check. Its
        // retained T-output ownership context must still match the fresh seed
        // before this member becomes signable.
        let item = &request.transactions[0];
        let single = SigningRequest::new(
            item.request_id,
            request.network,
            request.account_commitment,
            item.pczt().to_vec(),
        )
        .unwrap();
        let member = substituted
            .validate_member(
                SpendPolicyV2::provisional(request.network),
                &single,
                SpendScopeV2::Single,
            )
            .unwrap();
        assert!(member.review().transparent_inputs.is_empty());
        let selected_seed = bip39::Mnemonic::from_entropy(&[0u8; 32])
            .unwrap()
            .to_seed_normalized("");
        assert!(matches!(
            crate::spend_v2::revalidate_bundle_member(member, &selected_seed),
            Err(SpendError::TransparentInput(_))
        ));
    }

    #[cfg(feature = "native-vault")]
    #[test]
    fn freshly_derived_seed_signs_the_complete_pair() {
        let (context, request) = fixture(true);
        let validated = validate_transparent_operation(
            SpendPolicyV2::provisional(request.network),
            &request,
            &context,
        )
        .unwrap();
        let mnemonic = bip39::Mnemonic::from_entropy(&[0u8; 32]).unwrap();
        let response = sign_transparent_operation(
            validated.authorize_for_test(),
            &mnemonic.to_seed_normalized(""),
        )
        .unwrap();
        assert_eq!(response.transactions.len(), 2);
        assert_eq!(
            response.transactions[1].signatures[0].pool,
            vault_protocol::PoolId::Transparent
        );
        assert_eq!(
            Message::decode(
                &Message::TransparentOperationResponse(Box::new(response.clone()))
                    .encode()
                    .unwrap()
            )
            .unwrap(),
            Message::TransparentOperationResponse(Box::new(response))
        );
    }
}
