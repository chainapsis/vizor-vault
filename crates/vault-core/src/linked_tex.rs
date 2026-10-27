//! Closed validation and authorization for one exact ZIP 320 linked pair.

use std::collections::BTreeMap;

use orchard::{
    keys::{FullViewingKey, Scope, SpendAuthorizingKey},
    pczt::VerifyError,
    value::Sign,
};
use pczt::{
    Pczt,
    roles::{signer::Signer, verifier::Verifier},
};
use serde::{Deserialize, Serialize};
use serde_with::serde_as;
use sha2::{Digest as _, Sha256};
use thiserror::Error;
use transparent::{
    address::TransparentAddress,
    keys::{AccountPubKey, TransparentKeyScope},
};
use vault_protocol::{
    ActionSignature, LinkedTexPaymentResponse, LinkedTexRequest, LinkedTexResponse, PoolId,
    ReviewHash, SigningResponse, TexAccountExtension, TexCapabilities,
};
use zcash_keys::address::Address;
use zcash_primitives::transaction::txid::{TxIdDigester, to_txid};
use zcash_protocol::PoolType;

use crate::{
    AccountContext, Error as OrdinaryError, Policy, ReviewNetwork, SignatureLocation, bounded,
    coin_type, derive_matching_spending_key, network_params, validate_global_fields, validate_seed,
};

const REVIEW_DOMAIN: &[u8] = b"zcash-offline-signer/linked-tex/review/v1";

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct LinkedTexReview {
    pub network: ReviewNetwork,
    pub account_commitment: [u8; 32],
    pub expiry_height: u32,
    pub funding_input_zat: u64,
    pub shielded_change_zat: u64,
    pub ephemeral_value_zat: u64,
    pub funding_fee_zat: u64,
    pub recipient_value_zat: u64,
    pub payment_fee_zat: u64,
    pub total_debit_zat: u64,
    pub ephemeral_index: u32,
    pub ephemeral_output_index: u32,
    pub recipient_p2pkh_hash: [u8; 20],
}

/// Structurally bounded untrusted pair, never an ownership or signing grant.
pub struct PreflightedLinkedTexRequest {
    policy: Policy,
    request: LinkedTexRequest,
}

impl PreflightedLinkedTexRequest {
    pub fn validate(
        self,
        extension: &TexAccountExtension,
        account: &AccountContext,
    ) -> Result<ValidatedLinkedTexRequest, LinkedTexError> {
        validate_linked_tex_request(self.policy, &self.request, extension, account)
    }
}

/// Rejects unsupported public shape and resource use before any key access.
/// Ownership, change and signatures are validated only after protected access.
pub fn preflight_linked_tex_request(
    policy: Policy,
    request: LinkedTexRequest,
) -> Result<PreflightedLinkedTexRequest, LinkedTexError> {
    validate_profile(policy)?;
    if request.network != policy.network {
        return Err(OrdinaryError::NetworkMismatch.into());
    }
    let canonical = LinkedTexRequest::new(
        request.request_id,
        request.network,
        request.account_commitment,
        request.tex_context_commitment,
        request.expiry_height,
        request.original_tex_address.clone(),
        request.recipient_p2pkh_hash,
        request.funding.clone(),
        request.payment.clone(),
    )
    .map_err(|error| LinkedTexError::Protocol(error.to_string()))?;
    if canonical != request {
        return Err(LinkedTexError::Protocol("non-canonical request".into()));
    }
    let address = Address::Tex(request.recipient_p2pkh_hash)
        .to_zcash_address(&network_params(policy.network))
        .encode();
    if address != request.original_tex_address {
        return Err(LinkedTexError::BindingMismatch("TEX recipient address"));
    }
    let funding = parse(policy, request.funding.pczt())?;
    let payment = parse(policy, request.payment.pczt())?;
    if funding.ironwood().actions().is_empty()
        || funding.ironwood().actions().len() > policy.max_actions
        || funding.has_data_in_pool(PoolType::SAPLING)
        || funding.has_data_in_pool(PoolType::ORCHARD)
        || !funding.transparent().inputs().is_empty()
        || funding.transparent().outputs().len() != 1
        || payment.has_data_in_pool(PoolType::SAPLING)
        || payment.has_data_in_pool(PoolType::ORCHARD)
        || payment.has_data_in_pool(PoolType::IRONWOOD)
        || payment.transparent().inputs().len() != 1
        || payment.transparent().outputs().len() != 1
        || *funding.global().expiry_height() != request.expiry_height
        || *payment.global().expiry_height() != request.expiry_height
    {
        return Err(LinkedTexError::Topology("keyless pair shape"));
    }
    Ok(PreflightedLinkedTexRequest { policy, request })
}

pub struct ValidatedLinkedTexRequest {
    policy: Policy,
    request: LinkedTexRequest,
    extension: TexAccountExtension,
    account: AccountContext,
    funding_signatures: Vec<SignatureLocation>,
    review: LinkedTexReview,
    review_hash: [u8; 32],
    seed_fingerprint: [u8; 32],
}

impl ValidatedLinkedTexRequest {
    pub fn request(&self) -> &LinkedTexRequest {
        &self.request
    }
    pub fn review(&self) -> &LinkedTexReview {
        &self.review
    }
    /// Exact verified funding signature locations for native response admission.
    pub fn required_funding_signatures(&self) -> &[SignatureLocation] {
        &self.funding_signatures
    }

    pub fn review_hash(&self) -> &[u8; 32] {
        &self.review_hash
    }
    #[cfg(feature = "native-vault")]
    pub(crate) fn linked_digest(&self) -> &vault_protocol::LinkedTexDigest {
        &self.request.linked_digest
    }
    #[cfg(feature = "native-vault")]
    pub(crate) fn account_commitment(&self) -> vault_protocol::AccountCommitment {
        self.request.account_commitment
    }
    #[cfg(feature = "test-authorization")]
    pub fn authorize_for_test(self) -> AuthorizedLinkedTexRequest {
        AuthorizedLinkedTexRequest { validated: self }
    }
    #[cfg(feature = "native-vault")]
    pub(crate) fn authorize_native(self) -> AuthorizedLinkedTexRequest {
        AuthorizedLinkedTexRequest { validated: self }
    }
}

pub struct AuthorizedLinkedTexRequest {
    validated: ValidatedLinkedTexRequest,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct LinkedTexAuthorizationBinding {
    linked_digest: [u8; 32],
    review_hash: [u8; 32],
    funding_signatures: Vec<SignatureLocation>,
    seed_fingerprint: [u8; 32],
}

impl From<&ValidatedLinkedTexRequest> for LinkedTexAuthorizationBinding {
    fn from(value: &ValidatedLinkedTexRequest) -> Self {
        Self {
            linked_digest: *value.request.linked_digest.as_bytes(),
            review_hash: value.review_hash,
            funding_signatures: value.funding_signatures.clone(),
            seed_fingerprint: value.seed_fingerprint,
        }
    }
}

#[derive(Debug, Error)]
pub enum LinkedTexError {
    #[error("invalid linked TEX software profile")]
    InvalidProfile,
    #[error("linked TEX protocol failed: {0}")]
    Protocol(String),
    #[error("linked TEX PCZT failed: {0}")]
    Pczt(#[from] OrdinaryError),
    #[error("linked TEX account extension does not match the request")]
    ExtensionMismatch,
    #[error("linked TEX transaction topology is unsupported: {0}")]
    Topology(&'static str),
    #[error("linked TEX amount or binding mismatch: {0}")]
    BindingMismatch(&'static str),
    #[error("linked TEX review hash mismatch")]
    ReviewMismatch,
    #[error("linked TEX signing failed: {0}")]
    Signing(String),
    #[error("protected seed does not match linked TEX account")]
    SeedMismatch,
}

#[derive(Deserialize)]
struct TransparentBundleWire {
    inputs: Vec<TransparentInputWire>,
    outputs: Vec<TransparentOutputWire>,
}
#[serde_as]
#[derive(Deserialize)]
struct TransparentInputWire {
    prevout_txid: [u8; 32],
    prevout_index: u32,
    sequence: Option<u32>,
    required_time_lock_time: Option<u32>,
    required_height_lock_time: Option<u32>,
    script_sig: Option<Vec<u8>>,
    value: u64,
    script_pubkey: Vec<u8>,
    redeem_script: Option<Vec<u8>>,
    #[serde_as(as = "BTreeMap<[_; 33], _>")]
    partial_signatures: BTreeMap<[u8; 33], Vec<u8>>,
    sighash_type: u8,
    #[serde_as(as = "BTreeMap<[_; 33], _>")]
    bip32_derivation: BTreeMap<[u8; 33], Zip32Wire>,
    ripemd160_preimages: BTreeMap<[u8; 20], Vec<u8>>,
    sha256_preimages: BTreeMap<[u8; 32], Vec<u8>>,
    hash160_preimages: BTreeMap<[u8; 20], Vec<u8>>,
    hash256_preimages: BTreeMap<[u8; 32], Vec<u8>>,
    proprietary: BTreeMap<String, Vec<u8>>,
}
#[serde_as]
#[derive(Deserialize)]
struct TransparentOutputWire {
    value: u64,
    script_pubkey: Vec<u8>,
    redeem_script: Option<Vec<u8>>,
    #[serde_as(as = "BTreeMap<[_; 33], _>")]
    bip32_derivation: BTreeMap<[u8; 33], Zip32Wire>,
    user_address: Option<String>,
    proprietary: BTreeMap<String, Vec<u8>>,
}
#[derive(Deserialize)]
struct Zip32Wire {
    seed_fingerprint: [u8; 32],
    derivation_path: Vec<u32>,
}

fn transparent_wire(pczt: &Pczt) -> Result<TransparentBundleWire, LinkedTexError> {
    let bytes = postcard::to_allocvec(pczt.transparent())
        .map_err(|e| LinkedTexError::Signing(e.to_string()))?;
    postcard::from_bytes(&bytes).map_err(|e| LinkedTexError::Signing(e.to_string()))
}

fn validate_profile(policy: Policy) -> Result<(), LinkedTexError> {
    if policy != Policy::exact(policy.network, policy.consensus_branch) {
        return Err(LinkedTexError::InvalidProfile);
    }
    Ok(())
}

pub fn validate_linked_tex_request(
    policy: Policy,
    request: &LinkedTexRequest,
    extension: &TexAccountExtension,
    account: &AccountContext,
) -> Result<ValidatedLinkedTexRequest, LinkedTexError> {
    validate_profile(policy)?;
    if request.network != policy.network || account.network != policy.network {
        return Err(OrdinaryError::NetworkMismatch.into());
    }
    let recipient_address = Address::Tex(request.recipient_p2pkh_hash)
        .to_zcash_address(&network_params(policy.network))
        .encode();
    if request.original_tex_address != recipient_address {
        return Err(LinkedTexError::BindingMismatch("TEX recipient address"));
    }
    let canonical = LinkedTexRequest::new(
        request.request_id,
        request.network,
        request.account_commitment,
        request.tex_context_commitment,
        request.expiry_height,
        request.original_tex_address.clone(),
        request.recipient_p2pkh_hash,
        request.funding.clone(),
        request.payment.clone(),
    )
    .map_err(|e| LinkedTexError::Protocol(e.to_string()))?;
    if canonical != *request {
        return Err(LinkedTexError::Protocol("non-canonical request".into()));
    }
    let ext_roundtrip = vault_protocol::Message::decode(
        &vault_protocol::Message::TexAccountExtension(extension.clone())
            .encode()
            .map_err(|e| LinkedTexError::Protocol(e.to_string()))?,
    )
    .map_err(|e| LinkedTexError::Protocol(e.to_string()))?;
    if !matches!(
        ext_roundtrip,
        vault_protocol::Message::TexAccountExtension(_)
    ) || request.network != policy.network
        || account.network != policy.network
        || extension.network != policy.network
        || extension.account_index != 0
        || extension.ordinary_account_commitment != account.account_commitment
        || extension.tex_context_commitment != request.tex_context_commitment
        || !extension
            .capabilities
            .supports(TexCapabilities::SIGN_LINKED_TEX)
        || request.account_commitment != account.account_commitment
    {
        return Err(LinkedTexError::ExtensionMismatch);
    }

    let mut funding = parse(policy, request.funding.pczt())?;
    let payment = parse(policy, request.payment.pczt())?;
    if *funding.global().expiry_height() != request.expiry_height
        || *payment.global().expiry_height() != request.expiry_height
    {
        return Err(LinkedTexError::BindingMismatch("expiry"));
    }
    if funding.has_data_in_pool(PoolType::SAPLING)
        || funding.has_data_in_pool(PoolType::ORCHARD)
        || !funding.has_data_in_pool(PoolType::IRONWOOD)
        || !funding.has_data_in_pool(PoolType::TRANSPARENT)
    {
        return Err(LinkedTexError::Topology("funding pools"));
    }
    if payment.has_data_in_pool(PoolType::SAPLING)
        || payment.has_data_in_pool(PoolType::ORCHARD)
        || payment.has_data_in_pool(PoolType::IRONWOOD)
        || !payment.has_data_in_pool(PoolType::TRANSPARENT)
    {
        return Err(LinkedTexError::Topology("payment pools"));
    }

    funding
        .resolve_fields()
        .map_err(|e| OrdinaryError::InvalidPczt(format!("field resolution: {e}")))?;
    let signer = Signer::new(funding.clone())
        .map_err(|e| OrdinaryError::InvalidPczt(format!("signer: {e:?}")))?;
    let (funding_input, shielded_change, required) = validate_funding_ironwood(
        funding.clone(),
        &account.orchard_fvk,
        signer.shielded_sighash(),
        policy.max_actions,
    )?;
    let funding_effect = effect_hash(funding.clone())?;
    let payment_effect = effect_hash(payment.clone())?;
    if funding_effect != *request.funding.effect_hash.as_bytes()
        || payment_effect != *request.payment.effect_hash.as_bytes()
    {
        return Err(LinkedTexError::BindingMismatch("effect hash"));
    }

    let funding_effects = funding
        .clone()
        .into_effects()
        .map_err(|e| OrdinaryError::InvalidPczt(format!("effects: {e:?}")))?;
    let txid_parts = funding_effects.digest(TxIdDigester);
    let funding_txid = to_txid(
        funding_effects.version(),
        funding_effects.consensus_branch_id(),
        &txid_parts,
    );
    let fouts = &funding_effects
        .transparent_bundle()
        .ok_or(LinkedTexError::Topology("funding output"))?
        .vout;
    if fouts.len() != 1 || request.funding.ephemeral_output_index != 0 {
        return Err(LinkedTexError::Topology("funding output count"));
    }
    let ephemeral = &fouts[0];
    let tpub = AccountPubKey::deserialize(&extension.transparent_account_pubkey)
        .map_err(|_| LinkedTexError::ExtensionMismatch)?;
    let index =
        transparent::keys::NonHardenedChildIndex::from_index(request.funding.ephemeral_index)
            .ok_or(LinkedTexError::BindingMismatch("ephemeral index"))?;
    let derived_pubkey = tpub
        .derive_address_pubkey(TransparentKeyScope::EPHEMERAL, index)
        .map_err(|_| LinkedTexError::BindingMismatch("ephemeral derivation"))?
        .serialize();
    if derived_pubkey != request.funding.ephemeral_pubkey
        || ephemeral.value().into_u64() != request.funding.ephemeral_value_zat
        || ephemeral.recipient_address()
            != Some(TransparentAddress::PublicKeyHash(hash160(&derived_pubkey)))
        || *funding_txid.as_ref() != request.payment.parent_effect_txid
    {
        return Err(LinkedTexError::BindingMismatch("funding dependency"));
    }

    let payment_effects = payment
        .clone()
        .into_effects()
        .map_err(|e| OrdinaryError::InvalidPczt(format!("effects: {e:?}")))?;
    let payment_outputs = &payment_effects
        .transparent_bundle()
        .ok_or(LinkedTexError::Topology("payment output"))?
        .vout;
    let pinputs = payment.transparent().inputs();
    let poutputs = payment.transparent().outputs();
    let p_w = transparent_wire(&payment)?;
    if pinputs.len() != 1
        || poutputs.len() != 1
        || p_w.inputs.len() != 1
        || p_w.outputs.len() != 1
        || pinputs[0].prevout_txid() != funding_txid.as_ref()
        || *pinputs[0].prevout_index() != request.payment.parent_output_index
        || *pinputs[0].value() != request.payment.input_value_zat
        || *poutputs[0].value() != request.payment.recipient_value_zat
        || payment_outputs.len() != 1
        || payment_outputs[0].recipient_address()
            != Some(TransparentAddress::PublicKeyHash(
                request.recipient_p2pkh_hash,
            ))
    {
        return Err(LinkedTexError::BindingMismatch("payment topology"));
    }
    let input_wire = &p_w.inputs[0];
    let derivation = input_wire
        .bip32_derivation
        .get(&derived_pubkey)
        .ok_or(LinkedTexError::BindingMismatch("payment derivation"))?;
    let expected_path = vec![
        44 | 1 << 31,
        coin_type(policy.network) | 1 << 31,
        1 << 31,
        2,
        request.funding.ephemeral_index,
    ];
    if input_wire.sighash_type != 1
        || !input_wire.partial_signatures.is_empty()
        || input_wire.bip32_derivation.len() != 1
        || input_wire.sequence.is_some()
        || input_wire.required_time_lock_time.is_some()
        || input_wire.required_height_lock_time.is_some()
        || input_wire.script_sig.is_some()
        || input_wire.redeem_script.is_some()
        || !input_wire.proprietary.is_empty()
        || !input_wire.ripemd160_preimages.is_empty()
        || !input_wire.sha256_preimages.is_empty()
        || !input_wire.hash160_preimages.is_empty()
        || !input_wire.hash256_preimages.is_empty()
        || derivation.derivation_path != expected_path
        || input_wire.value != request.payment.input_value_zat
        || input_wire.prevout_txid != request.payment.parent_effect_txid
        || input_wire.prevout_index != request.payment.parent_output_index
        || request.funding.ephemeral_value_zat != request.payment.input_value_zat
        || request.funding.shielded_change_zat != shielded_change
        || request.funding.fee_zat
            != funding_input
                .checked_sub(shielded_change)
                .and_then(|value| value.checked_sub(request.funding.ephemeral_value_zat))
                .ok_or(LinkedTexError::BindingMismatch("funding amounts"))?
        || request
            .payment
            .recipient_value_zat
            .checked_add(request.payment.fee_zat)
            != Some(request.payment.input_value_zat)
        || request.total_debit_zat
            != request.payment.recipient_value_zat
                + request.funding.fee_zat
                + request.payment.fee_zat
    {
        return Err(LinkedTexError::BindingMismatch("amounts or derivation"));
    }

    let review = LinkedTexReview {
        network: request.network.into(),
        account_commitment: *request.account_commitment.as_bytes(),
        expiry_height: request.expiry_height,
        funding_input_zat: funding_input,
        shielded_change_zat: shielded_change,
        ephemeral_value_zat: request.funding.ephemeral_value_zat,
        funding_fee_zat: request.funding.fee_zat,
        recipient_value_zat: request.payment.recipient_value_zat,
        payment_fee_zat: request.payment.fee_zat,
        total_debit_zat: request.total_debit_zat,
        ephemeral_index: request.funding.ephemeral_index,
        ephemeral_output_index: request.funding.ephemeral_output_index,
        recipient_p2pkh_hash: request.recipient_p2pkh_hash,
    };
    let review_hash = compute_linked_tex_review_hash(&review)?;
    if request.funding.review_hash != ReviewHash(review_hash)
        || request.payment.review_hash != ReviewHash(review_hash)
    {
        return Err(LinkedTexError::ReviewMismatch);
    }
    let output_wire = &p_w.outputs[0];
    if output_wire.value != request.payment.recipient_value_zat {
        return Err(LinkedTexError::BindingMismatch(
            "payment output value metadata",
        ));
    }
    if output_wire.script_pubkey != *poutputs[0].script_pubkey()
        || input_wire.script_pubkey != *pinputs[0].script_pubkey()
    {
        return Err(LinkedTexError::BindingMismatch("payment script metadata"));
    }
    if output_wire.redeem_script.is_some() {
        return Err(LinkedTexError::BindingMismatch("payment redeem script"));
    }
    if !output_wire.bip32_derivation.is_empty() {
        return Err(LinkedTexError::BindingMismatch("payment output derivation"));
    }
    if output_wire.proprietary.len() != 1
        || output_wire
            .proprietary
            .get("zcash_client_backend:output_info")
            .map(Vec::as_slice)
            != Some([0].as_slice())
    {
        return Err(LinkedTexError::BindingMismatch(
            "payment proprietary metadata",
        ));
    }
    if output_wire.user_address.as_deref() != Some(request.original_tex_address.as_str()) {
        return Err(LinkedTexError::BindingMismatch("payment TEX metadata"));
    }
    Ok(ValidatedLinkedTexRequest {
        policy,
        request: request.clone(),
        extension: extension.clone(),
        account: account.clone(),
        funding_signatures: required,
        review,
        review_hash,
        seed_fingerprint: derivation.seed_fingerprint,
    })
}

/// Signs the complete reviewed pair after revalidating every parent and child
/// binding. The caller must consume the authorization token exactly once.
pub fn sign_linked_tex_authorized(
    authorized: AuthorizedLinkedTexRequest,
    seed: &[u8],
) -> Result<LinkedTexResponse, LinkedTexError> {
    let validated = authorized.validated;
    let expected = LinkedTexAuthorizationBinding::from(&validated);
    let fresh = validate_linked_tex_request(
        validated.policy,
        &validated.request,
        &validated.extension,
        &validated.account,
    )?;
    if LinkedTexAuthorizationBinding::from(&fresh) != expected {
        return Err(LinkedTexError::BindingMismatch(
            "authorization changed after review",
        ));
    }

    // Seed access begins only after the complete pair has been reconstructed
    // and compared with the reviewed authorization binding.
    validate_seed(seed).map_err(|_| LinkedTexError::SeedMismatch)?;
    let spending_key = derive_matching_spending_key(&fresh.account, seed)
        .map_err(|_| LinkedTexError::SeedMismatch)?;
    let tpriv = transparent::keys::AccountPrivKey::from_seed(
        &network_params(fresh.account.network),
        seed,
        zip32::AccountId::ZERO,
    )
    .map_err(|error| LinkedTexError::Signing(error.to_string()))?;
    if tpriv.to_account_pubkey().serialize().as_slice()
        != fresh.extension.transparent_account_pubkey
        || zip32::fingerprint::SeedFingerprint::from_seed(seed)
            .map(|fingerprint| fingerprint.to_bytes())
            != Some(fresh.seed_fingerprint)
    {
        return Err(LinkedTexError::SeedMismatch);
    }
    let index =
        transparent::keys::NonHardenedChildIndex::from_index(fresh.request.funding.ephemeral_index)
            .ok_or(LinkedTexError::BindingMismatch("ephemeral index"))?;
    let transparent_key = tpriv
        .derive_secret_key(TransparentKeyScope::EPHEMERAL, index)
        .map_err(|error| LinkedTexError::Signing(error.to_string()))?;

    let mut funding = parse(fresh.policy, fresh.request.funding.pczt())?;
    funding
        .resolve_fields()
        .map_err(|error| LinkedTexError::Signing(error.to_string()))?;
    let mut funding_signer =
        Signer::new(funding).map_err(|error| LinkedTexError::Signing(format!("{error:?}")))?;
    let ask = SpendAuthorizingKey::from(&spending_key);
    for location in &fresh.funding_signatures {
        funding_signer
            .sign_ironwood(location.action_index as usize, &ask)
            .map_err(|error| LinkedTexError::Signing(format!("{error:?}")))?;
    }
    let signed_funding = funding_signer.finish();
    let mut funding_signatures = Vec::with_capacity(fresh.funding_signatures.len());
    for location in &fresh.funding_signatures {
        let signature = signed_funding
            .ironwood()
            .actions()
            .get(location.action_index as usize)
            .and_then(|action| *action.spend().spend_auth_sig())
            .ok_or_else(|| LinkedTexError::Signing("missing Ironwood signature".into()))?;
        funding_signatures.push(ActionSignature {
            pool: PoolId::Ironwood,
            action_index: location.action_index,
            signature,
        });
    }
    let funding_response = SigningResponse::new(
        fresh.request.funding.request_id,
        fresh.request.account_commitment,
        fresh.request.funding.request_digest,
        fresh.request.funding.review_hash,
        funding_signatures,
    )
    .map_err(|error| LinkedTexError::Protocol(error.to_string()))?;

    let payment = parse(fresh.policy, fresh.request.payment.pczt())?;
    let mut payment_signer =
        Signer::new(payment).map_err(|error| LinkedTexError::Signing(format!("{error:?}")))?;
    payment_signer
        .sign_transparent(0, &transparent_key)
        .map_err(|error| LinkedTexError::Signing(format!("{error:?}")))?;
    let signed_payment = payment_signer.finish();
    let wire = transparent_wire(&signed_payment)?;
    let signature_with_type = wire.inputs[0]
        .partial_signatures
        .get(&fresh.request.funding.ephemeral_pubkey)
        .ok_or_else(|| LinkedTexError::Signing("missing transparent signature".into()))?;
    let (&sighash_type, der) = signature_with_type
        .split_last()
        .ok_or_else(|| LinkedTexError::Signing("empty transparent signature".into()))?;
    if sighash_type != vault_protocol::LINKED_TEX_SIGHASH_ALL {
        return Err(LinkedTexError::Signing(
            "unexpected transparent sighash type".into(),
        ));
    }
    let payment_response = LinkedTexPaymentResponse::new(&fresh.request.payment, der.to_vec())
        .map_err(|error| LinkedTexError::Protocol(error.to_string()))?;
    LinkedTexResponse::new(&fresh.request, funding_response, payment_response)
        .map_err(|error| LinkedTexError::Protocol(error.to_string()))
}

fn parse(policy: Policy, bytes: &[u8]) -> Result<Pczt, LinkedTexError> {
    bounded::preflight(bytes, vault_protocol::MAX_PCZT_BYTES)?;
    let pczt = Pczt::parse(bytes).map_err(|e| OrdinaryError::Parse(format!("{e:?}")))?;
    if !pczt.sapling().spends().is_empty() || !pczt.sapling().outputs().is_empty() {
        return Err(OrdinaryError::UnsupportedSapling.into());
    }
    validate_global_fields(policy, &pczt)?;
    Ok(pczt)
}

fn validate_funding_ironwood(
    pczt: Pczt,
    fvk: &FullViewingKey,
    sighash: [u8; 32],
    max: usize,
) -> Result<(u64, u64, Vec<SignatureLocation>), LinkedTexError> {
    let mut input = 0u64;
    let mut output = 0u64;
    let mut required = vec![];
    let mut declared = None;
    let verifier = Verifier::new(pczt).with_ironwood::<String, _>(|bundle| {
        if bundle.actions().is_empty() || bundle.actions().len() > max {
            return Err(custom("action count"));
        }
        if bundle.flag_byte() != 0b111 || bundle.verify_cross_address_restriction().is_err() {
            return Err(custom("bundle shape"));
        }
        for (i, action) in bundle.actions().iter().enumerate() {
            action.verify_cv_net().map_err(|e| verify("cv", i, e))?;
            action
                .output()
                .verify_note_commitment(action.spend())
                .map_err(|e| verify("note", i, e))?;
            let sv = action
                .spend()
                .value()
                .ok_or_else(|| custom("missing spend value"))?
                .inner();
            let ov = action
                .output()
                .value()
                .ok_or_else(|| custom("missing output value"))?
                .inner();
            input = input
                .checked_add(sv)
                .ok_or_else(|| custom("input overflow"))?;
            output = output
                .checked_add(ov)
                .ok_or_else(|| custom("output overflow"))?;
            if sv == 0 {
                action
                    .spend()
                    .verify_nullifier(None)
                    .map_err(|e| verify("dummy nf", i, e))?;
                action
                    .spend()
                    .verify_rk(None)
                    .map_err(|e| verify("dummy rk", i, e))?;
                let sig = action
                    .spend()
                    .spend_auth_sig()
                    .as_ref()
                    .ok_or_else(|| custom("dummy signature"))?;
                action
                    .spend()
                    .rk()
                    .verify(&sighash, sig)
                    .map_err(|_| custom("dummy signature invalid"))?;
            } else {
                action
                    .spend()
                    .verify_nullifier(Some(fvk))
                    .map_err(|e| verify("ownership", i, e))?;
                action
                    .spend()
                    .verify_rk(Some(fvk))
                    .map_err(|e| verify("rk", i, e))?;
                if action.spend().spend_auth_sig().is_some() {
                    return Err(custom("already signed"));
                }
                required.push(SignatureLocation {
                    pool: PoolId::Ironwood,
                    action_index: i as u32,
                });
            }
            if ov != 0 {
                let recipient = action
                    .output()
                    .recipient()
                    .as_ref()
                    .ok_or_else(|| custom("recipient"))?;
                if fvk.scope_for_address(recipient) != Some(Scope::Internal) {
                    return Err(custom("non-change shielded output"));
                }
            }
        }
        let (magnitude, sign) = bundle.value_sum().magnitude_sign();
        declared = Some((magnitude, matches!(sign, Sign::Negative)));
        Ok(())
    });
    let _verified = verifier
        .map_err(|e| OrdinaryError::InvalidPczt(format!("{e:?}")))?
        .finish();
    let net = input
        .checked_sub(output)
        .ok_or(LinkedTexError::BindingMismatch("funding shielded totals"))?;
    if required.len() != 1 || declared != Some((net, false)) {
        return Err(LinkedTexError::BindingMismatch("funding shielded totals"));
    }
    Ok((input, output, required))
}

fn effect_hash(pczt: Pczt) -> Result<[u8; 32], LinkedTexError> {
    let effects = pczt
        .into_effects()
        .map_err(|e| OrdinaryError::InvalidPczt(format!("effects: {e:?}")))?;
    let parts = effects.digest(TxIdDigester);
    Ok(*to_txid(effects.version(), effects.consensus_branch_id(), &parts).as_ref())
}
fn hash160(key: &[u8; 33]) -> [u8; 20] {
    let h = Sha256::digest(key);
    ripemd::Ripemd160::digest(h).into()
}
pub fn compute_linked_tex_review_hash(
    review: &LinkedTexReview,
) -> Result<[u8; 32], LinkedTexError> {
    let mut h = Sha256::new();
    h.update(REVIEW_DOMAIN);
    h.update(postcard::to_allocvec(review).map_err(|e| LinkedTexError::Signing(e.to_string()))?);
    Ok(h.finalize().into())
}
fn custom(s: impl Into<String>) -> pczt::roles::verifier::OrchardError<String> {
    pczt::roles::verifier::OrchardError::Custom(s.into())
}
fn verify(
    what: &'static str,
    index: usize,
    e: VerifyError,
) -> pczt::roles::verifier::OrchardError<String> {
    custom(format!("action {index} {what}: {e}"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use vault_protocol::{Message, NetworkId};

    // Public BIP39 entropy-zero seed used by the checked-in native-vault fixture.
    const SEED: [u8; 64] = [
        0x40, 0x8b, 0x28, 0x5c, 0x12, 0x38, 0x36, 0x00, 0x4f, 0x4b, 0x88, 0x42, 0xc8, 0x93, 0x24,
        0xc1, 0xf0, 0x13, 0x82, 0x45, 0x0c, 0x0d, 0x43, 0x9a, 0xf3, 0x45, 0xba, 0x7f, 0xc4, 0x9a,
        0xcf, 0x70, 0x54, 0x89, 0xc6, 0xfc, 0x77, 0xdb, 0xd4, 0xe3, 0xdc, 0x1d, 0xd8, 0xcc, 0x6b,
        0xc9, 0xf0, 0x43, 0xdb, 0x8a, 0xda, 0x1e, 0x24, 0x3c, 0x4a, 0x0e, 0xaf, 0xb2, 0x90, 0xd3,
        0x99, 0x48, 0x08, 0x40,
    ];
    const ACCOUNT: &[u8] = include_bytes!(
        "../../vault-mobile/test-fixtures/linked-tex-native-vault/account-export.cbor"
    );
    const EXTENSION: &[u8] = include_bytes!(
        "../../vault-mobile/test-fixtures/linked-tex-native-vault/tex-account-extension.cbor"
    );

    #[test]
    fn linked_tex_parse_preserves_the_typed_sapling_rejection() {
        let bytes = std::fs::read(
            std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../../fixtures/producer-contract/v5-orchard-to-sapling/signer.pczt"),
        )
        .unwrap();
        assert!(matches!(
            parse(Policy::nu6_3(NetworkId::Testnet), &bytes),
            Err(LinkedTexError::Pczt(OrdinaryError::UnsupportedSapling))
        ));
    }

    #[test]
    fn signing_preallocates_the_exact_funding_signature_count() {
        let Message::AccountExport(export) = Message::decode(ACCOUNT).unwrap() else {
            panic!("account fixture")
        };
        let Message::TexAccountExtension(extension) = Message::decode(EXTENSION).unwrap() else {
            panic!("extension fixture")
        };
        let Message::LinkedTexRequest(request) = Message::decode(include_bytes!(
            "../../vault-mobile/test-fixtures/linked-tex-native-vault/request.cbor"
        ))
        .unwrap() else {
            panic!("request fixture")
        };
        let account = AccountContext::from_ufvk(
            export.network,
            &export.canonical_ufvk,
            export.account_commitment,
        )
        .unwrap();
        for bits in [TexCapabilities::SIGN_LINKED_TEX | (1 << 31), 1 << 31] {
            let future = TexAccountExtension::new(
                extension.network,
                extension.account_index,
                extension.ordinary_account_commitment,
                extension.transparent_account_pubkey,
                TexCapabilities::new(bits).unwrap(),
            )
            .unwrap();
            // A feature superset does not authorize changing an accepted context.
            assert!(matches!(
                validate_linked_tex_request(
                    Policy::nu6_3(NetworkId::Testnet),
                    &request,
                    &future,
                    &account
                ),
                Err(LinkedTexError::ExtensionMismatch)
            ));
            let rebound = LinkedTexRequest::new(
                request.request_id,
                request.network,
                request.account_commitment,
                future.tex_context_commitment,
                request.expiry_height,
                request.original_tex_address.clone(),
                request.recipient_p2pkh_hash,
                request.funding.clone(),
                request.payment.clone(),
            )
            .unwrap();
            let result = validate_linked_tex_request(
                Policy::nu6_3(NetworkId::Testnet),
                &rebound,
                &future,
                &account,
            );
            if bits == 1 << 31 {
                assert!(matches!(result, Err(LinkedTexError::ExtensionMismatch)));
            } else {
                assert!(result.is_ok());
            }
        }
        let validated = validate_linked_tex_request(
            Policy::nu6_3(NetworkId::Testnet),
            &request,
            &extension,
            &account,
        )
        .unwrap();
        let required = validated.funding_signatures.len();
        let response =
            sign_linked_tex_authorized(AuthorizedLinkedTexRequest { validated }, &SEED).unwrap();
        assert_eq!(response.funding.signatures.len(), required);
        assert_eq!(response.funding.signatures.capacity(), required);
    }
}
