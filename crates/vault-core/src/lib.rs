//! Vault's database-free transaction validation and signing boundary.
//!
//! Ordinary admission supports exact NU6.3 or NU7 account-zero V6 single-Ironwood transactions.
//! Explicit closed modules add separately authorized profiles without widening that default.
//! The crate has no database, network, proving, finalization, or broadcast dependency.

#[cfg(test)]
#[path = "../../test-support/wire_binding_vectors.rs"]
mod wire_binding_vectors;

#[cfg(test)]
#[path = "../../test-support/current_account_binding_vectors.rs"]
mod current_account_binding_vectors;

#[cfg(all(
    test,
    feature = "native-vault",
    any(target_arch = "aarch64", target_arch = "x86_64")
))]
#[path = "../../test-support/secret_memory.rs"]
mod secret_memory;

#[cfg(test)]
#[path = "../tests/support/public_fixture_publication.rs"]
mod public_fixture_publication;

pub mod address_check;
mod bounded;
mod consensus_branch;
mod one_time_spend;
pub use consensus_branch::SupportedConsensusBranch;
pub mod governance;
pub mod independent_batch;
pub mod multiple_recipient;
pub mod signing_account;
pub mod spend_v2;
pub mod transparent_inputs;
pub mod verified_facts;

#[cfg(feature = "native-vault")]
pub mod multi_wallet;
#[cfg(feature = "native-vault")]
pub mod wallet_start;

#[cfg(test)]
mod operation_candidate;

#[cfg(test)]
mod operation_prototype;

mod verified_graph;

mod signing_member;
#[cfg(feature = "test-authorization")]
pub mod signing_round_capacity_fixture;
pub mod signing_round_verification;

use orchard::{
    keys::{FullViewingKey, Scope, SpendAuthorizingKey, SpendingKey},
    pczt::{Bundle as OrchardBundle, VerifyError},
    value::Sign,
};
use pczt::{
    Pczt,
    orchard::EncCiphertext,
    roles::{signer::Signer, verifier::Verifier},
};
use serde::{Deserialize, Serialize};
use sha2::{Digest as _, Sha256};
use std::collections::BTreeMap;
use thiserror::Error;
use zcash_address::unified::{Address as RawUnifiedAddress, Encoding, Fvk, Receiver, Ufvk};
#[cfg(any(test, feature = "native-vault", feature = "test-authorization"))]
use zcash_keys::keys::UnifiedSpendingKey;
use zcash_keys::{address::Address as ZcashAddress, keys::UnifiedFullViewingKey};
use zcash_primitives::transaction::txid::{TxIdDigester, to_txid};
use zcash_protocol::{
    PoolType,
    consensus::{Network, Parameters as _},
    constants::{V6_TX_VERSION, V6_VERSION_GROUP_ID},
    memo::{Memo, MemoBytes},
};
use zeroize::Zeroizing;
use zip32::AccountId;

pub use vault_protocol::{
    AccountCommitment, ActionSignature, NetworkId, PoolId, RequestDigest, RequestId, ReviewHash,
    SigningRequest, SigningResponse,
};

pub const MAX_PCZT_BYTES: usize = 64 * 1024;
pub const MAX_ACTIONS: usize = 16;
pub const G1_ACTIONS: usize = 2;
pub const ACCOUNT_INDEX: u32 = 0;
/// Maximum encoded printable-ASCII address retained in a transaction review.
pub const MAX_REVIEW_ADDRESS_BYTES: usize = 512;
/// Software bound for the supported canonical single-Orchard address profile.
pub const MAX_RECEIVE_ADDRESS_BYTES: usize = 128;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum ReviewAddressInputError {
    ResourceLimit,
    InvalidInput,
}

impl From<ReviewAddressInputError> for Error {
    fn from(error: ReviewAddressInputError) -> Self {
        match error {
            ReviewAddressInputError::ResourceLimit => Self::ResourceLimit,
            ReviewAddressInputError::InvalidInput => Self::InvalidAddress,
        }
    }
}

pub(crate) fn validate_review_address_input(encoded: &str) -> Result<(), ReviewAddressInputError> {
    if encoded.len() > MAX_REVIEW_ADDRESS_BYTES {
        return Err(ReviewAddressInputError::ResourceLimit);
    }
    if encoded.is_empty() || !encoded.bytes().all(|byte| (0x21..=0x7e).contains(&byte)) {
        return Err(ReviewAddressInputError::InvalidInput);
    }
    Ok(())
}

fn network_params(network: NetworkId) -> Network {
    match network {
        NetworkId::Mainnet => Network::MainNetwork,
        NetworkId::Testnet => Network::TestNetwork,
    }
}

fn coin_type(network: NetworkId) -> u32 {
    match network {
        NetworkId::Mainnet => 133,
        NetworkId::Testnet => 1,
    }
}

/// Exact consensus branch and bounded ordinary transaction policy.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Policy {
    pub network: NetworkId,
    pub consensus_branch: SupportedConsensusBranch,
    pub max_pczt_bytes: usize,
    pub max_actions: usize,
}

impl Policy {
    pub fn nu6_3(network: NetworkId) -> Self {
        Self::exact(network, SupportedConsensusBranch::Nu6_3)
    }

    pub fn exact(network: NetworkId, consensus_branch: SupportedConsensusBranch) -> Self {
        Self {
            network,
            consensus_branch,
            max_pczt_bytes: MAX_PCZT_BYTES,
            max_actions: MAX_ACTIONS,
        }
    }

    fn validate_limits(self) -> Result<(), Error> {
        if self.max_pczt_bytes == 0 || self.max_pczt_bytes > MAX_PCZT_BYTES {
            return Err(Error::InvalidPolicy("max_pczt_bytes"));
        }
        if self.max_actions < G1_ACTIONS || self.max_actions > MAX_ACTIONS {
            return Err(Error::InvalidPolicy("max_actions"));
        }
        Ok(())
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SignatureLocation {
    pub pool: PoolId,
    pub action_index: u32,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct ReviewedOutput {
    pub action_index: u32,
    pub address: String,
    pub receiver: Vec<u8>,
    pub amount_zat: u64,
    /// The exact 512-byte Zcash memo field.
    pub memo: Vec<u8>,
    pub memo_kind: MemoKind,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct ReviewedInput {
    pub action_index: u32,
    pub value_zat: u64,
    pub nullifier: [u8; 32],
    pub randomized_key: [u8; 32],
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MemoKind {
    Empty,
    Text,
    Arbitrary,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Review {
    pub network: ReviewNetwork,
    pub account_commitment: [u8; 32],
    pub transaction_version: u32,
    pub consensus_branch_id: u32,
    pub pool: ReviewPool,
    pub inputs: Vec<ReviewedInput>,
    pub external: ReviewedOutput,
    pub change: ReviewedOutput,
    pub fee_zat: u64,
    pub expiry_height: u32,
    pub action_count: u32,
}

impl Review {
    pub fn fee_above_standard(&self) -> bool {
        spend_v2::fee_above_zip317_rev0(self.fee_zat, self.action_count)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ReviewNetwork {
    Mainnet,
    Testnet,
}

impl From<NetworkId> for ReviewNetwork {
    fn from(value: NetworkId) -> Self {
        match value {
            NetworkId::Mainnet => Self::Mainnet,
            NetworkId::Testnet => Self::Testnet,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ReviewPool {
    Ironwood,
}

#[cfg(feature = "native-vault")]
pub mod native_operation;

#[cfg(feature = "native-vault")]
pub mod passphrase;

#[cfg(feature = "native-vault")]
pub mod native_vault;

/// Validated bytes and their immutable review binding.
///
/// The exact input bytes are retained; signing reparses these bytes and checks
/// every binding before accessing the borrowed seed again.
pub struct ValidatedRequest {
    exact_pczt: Zeroizing<Vec<u8>>,
    policy: Policy,
    request_id: RequestId,
    account_commitment: AccountCommitment,
    request_digest: RequestDigest,
    effect_hash: [u8; 32],
    review_hash: ReviewHash,
    account: AccountContext,
    required_signatures: Vec<SignatureLocation>,
    review: Review,
}

impl ValidatedRequest {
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

    pub fn review(&self) -> &Review {
        &self.review
    }

    /// Test-only software authorization. The move consumes the validated request,
    /// which makes the resulting authorization single-use at the Rust type level.
    #[cfg(feature = "test-authorization")]
    pub fn authorize_for_test(self) -> AuthorizedRequest {
        AuthorizedRequest { validated: self }
    }
}

/// A one-shot authorization token.
///
/// The token is neither `Clone` nor `Copy`, and signing consumes it:
///
/// ```compile_fail
/// fn cannot_reuse(authorization: vault_core::AuthorizedRequest, seed: &[u8]) {
///     let _first = vault_core::sign_authorized(authorization, seed);
///     let _second = vault_core::sign_authorized(authorization, seed);
/// }
/// ```
pub struct AuthorizedRequest {
    validated: ValidatedRequest,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct AuthorizationBinding {
    request_digest: RequestDigest,
    effect_hash: [u8; 32],
    review_hash: ReviewHash,
    required_signatures: Vec<SignatureLocation>,
}

impl From<&ValidatedRequest> for AuthorizationBinding {
    fn from(value: &ValidatedRequest) -> Self {
        Self {
            request_digest: value.request_digest,
            effect_hash: value.effect_hash,
            review_hash: value.review_hash,
            required_signatures: value.required_signatures.clone(),
        }
    }
}

#[derive(Clone)]
pub struct AccountContext {
    network: NetworkId,
    account_commitment: AccountCommitment,
    orchard_fvk: FullViewingKey,
    sapling_dfvk: sapling::zip32::DiversifiableFullViewingKey,
    transparent_account_pubkey: [u8; 65],
}

impl AccountContext {
    /// The immutable network bound to this canonical viewing-key context.
    pub fn network(&self) -> NetworkId {
        self.network
    }

    pub fn account_commitment(&self) -> AccountCommitment {
        self.account_commitment
    }

    /// Builds a non-secret validation context from an account's canonical UFVK.
    pub fn from_ufvk(
        network: NetworkId,
        canonical_ufvk: &str,
        expected_commitment: AccountCommitment,
    ) -> Result<Self, Error> {
        let params = network_params(network);
        // Reuse the protocol boundary's ASCII and 1024-byte UFVK limits before
        // invoking the key decoder on local adapter input.
        let actual =
            vault_protocol::compute_account_commitment(network, ACCOUNT_INDEX, canonical_ufvk)
                .map_err(|e| Error::Protocol(format!("{e}")))?;
        if actual != expected_commitment {
            return Err(Error::AccountCommitmentMismatch);
        }
        let ufvk = UnifiedFullViewingKey::decode(&params, canonical_ufvk)
            .map_err(Error::InvalidAccountContext)?;
        let encoded_ufvk = Zeroizing::new(ufvk.encode(&params));
        if encoded_ufvk.as_str() != canonical_ufvk {
            return Err(Error::InvalidAccountContext(
                "UFVK is not canonically encoded".to_owned(),
            ));
        }
        let orchard_fvk = ufvk.orchard().cloned().ok_or(Error::InvalidAccountContext(
            "UFVK has no Orchard key".to_owned(),
        ))?;
        let sapling_dfvk = ufvk.sapling().cloned().ok_or(Error::InvalidAccountContext(
            "UFVK has no Sapling key".to_owned(),
        ))?;
        let transparent_account_pubkey: [u8; 65] = ufvk
            .transparent()
            .ok_or(Error::InvalidAccountContext(
                "UFVK has no transparent key".to_owned(),
            ))?
            .serialize()
            .try_into()
            .map_err(|_| {
                Error::InvalidAccountContext(
                    "transparent account key has an invalid length".to_owned(),
                )
            })?;
        let canonical_o_s_t = Ufvk::try_from_items(vec![
            Fvk::Orchard(orchard_fvk.to_bytes()),
            Fvk::Sapling(sapling_dfvk.to_bytes()),
            Fvk::P2pkh(transparent_account_pubkey),
        ])
        .is_ok_and(|key| {
            Zeroizing::new(key.encode(&params.network_type())).as_str() == canonical_ufvk
        });
        if !canonical_o_s_t {
            return Err(Error::InvalidAccountContext(
                "UFVK is not the canonical Orchard, Sapling and P2PKH profile".to_owned(),
            ));
        }
        Ok(Self {
            network,
            account_commitment: actual,
            orchard_fvk,
            sapling_dfvk,
            transparent_account_pubkey,
        })
    }

    /// Builds the non-secret validation context directly from one selected
    /// account export. Only semantic account fields grant authority; no QR
    /// wrapper or encoded-byte hash participates in this binding.
    pub fn from_account_export(export: &vault_protocol::AccountExport) -> Result<Self, Error> {
        if export.account_index != ACCOUNT_INDEX {
            return Err(Error::InvalidAccountContext(
                "account export is not for account zero".to_owned(),
            ));
        }
        Self::from_ufvk(
            export.network,
            &export.canonical_ufvk,
            export.account_commitment,
        )
    }

    pub(crate) fn sapling_dfvk(&self) -> &sapling::zip32::DiversifiableFullViewingKey {
        &self.sapling_dfvk
    }

    pub(crate) fn transparent_account_pubkey(&self) -> [u8; 65] {
        self.transparent_account_pubkey
    }

    #[cfg(feature = "native-vault")]
    pub(crate) fn orchard_fvk_bytes(&self) -> [u8; 96] {
        self.orchard_fvk.to_bytes()
    }

    /// Derives a canonical external Orchard-only receiver from viewing data.
    pub fn orchard_receive_address(&self, index: [u8; 11]) -> String {
        let receiver = self
            .orchard_fvk
            .address_at(zip32::DiversifierIndex::from(index), Scope::External);
        orchard_only_address(self.network, &receiver)
    }

    /// Checks a canonical Orchard-only address from viewing data alone.
    pub fn verify_orchard_only_address(&self, encoded: &str) -> Result<AddressOwnership, Error> {
        validate_orchard_only_address_with_fvk(self.network, encoded, &self.orchard_fvk)
    }

    /// Verifies that authenticated custody material derives the exact Orchard,
    /// Sapling and transparent keys carried by this account.
    #[cfg(feature = "native-vault")]
    #[allow(dead_code)] // Root-owned native custody wires this after its current writer lands.
    pub(crate) fn with_authenticated_seed(
        self,
        seed: zeroize::Zeroizing<[u8; 64]>,
    ) -> Result<Self, Error> {
        let usk = UnifiedSpendingKey::from_seed(
            &network_params(self.network),
            seed.as_slice(),
            AccountId::ZERO,
        )
        .map_err(|e| Error::KeyDerivation(format!("{e:?}")))?;
        let full = usk.to_unified_full_viewing_key();
        let derived_orchard = full.orchard().ok_or(Error::InvalidAccountContext(
            "derived UFVK has no Orchard key".to_owned(),
        ))?;
        if derived_orchard.to_bytes() != self.orchard_fvk.to_bytes() {
            return Err(Error::AccountCommitmentMismatch);
        }
        if full.sapling().map(|key| key.to_bytes()) != Some(self.sapling_dfvk.to_bytes()) {
            return Err(Error::AccountCommitmentMismatch);
        }
        let actual: [u8; 65] = full
            .transparent()
            .ok_or(Error::AccountCommitmentMismatch)?
            .serialize()
            .try_into()
            .map_err(|_| Error::AccountCommitmentMismatch)?;
        if actual != self.transparent_account_pubkey {
            return Err(Error::AccountCommitmentMismatch);
        }
        Ok(self)
    }

    #[cfg(any(test, feature = "test-authorization"))]
    pub fn from_synthetic_seed(network: NetworkId, seed: &[u8]) -> Result<Self, Error> {
        validate_seed(seed)?;
        let usk = UnifiedSpendingKey::from_seed(&network_params(network), seed, AccountId::ZERO)
            .map_err(|e| Error::KeyDerivation(format!("{e:?}")))?;
        let full = usk.to_unified_full_viewing_key();
        let orchard = full.orchard().ok_or(Error::InvalidAccountContext(
            "derived UFVK has no Orchard key".to_owned(),
        ))?;
        let transparent: [u8; 65] = full
            .transparent()
            .ok_or(Error::InvalidAccountContext(
                "derived UFVK has no transparent key".to_owned(),
            ))?
            .serialize()
            .try_into()
            .map_err(|_| Error::InvalidAccountContext("invalid transparent key".to_owned()))?;
        let canonical = Ufvk::try_from_items(vec![
            Fvk::Orchard(orchard.to_bytes()),
            Fvk::Sapling(
                full.sapling()
                    .ok_or(Error::InvalidAccountContext(
                        "derived UFVK has no Sapling key".to_owned(),
                    ))?
                    .to_bytes(),
            ),
            Fvk::P2pkh(transparent),
        ])
        .map_err(|error| Error::InvalidAccountContext(error.to_string()))?
        .encode(&network_params(network).network_type());
        let commitment =
            vault_protocol::compute_account_commitment(network, ACCOUNT_INDEX, &canonical)
                .map_err(|e| Error::Protocol(format!("{e}")))?;
        Self::from_ufvk(network, &canonical, commitment)
    }
}

/// Constructs the current account for a documented public fixture seed.
/// Historical fixture envelopes remain unchanged and are checked separately.
#[cfg(test)]
pub(crate) fn account_export_for_public_seed(
    network: NetworkId,
    seed: &[u8],
) -> vault_protocol::AccountExport {
    let account = AccountContext::from_synthetic_seed(network, seed).unwrap();
    let canonical = Ufvk::try_from_items(vec![
        Fvk::Orchard(account.orchard_fvk.to_bytes()),
        Fvk::Sapling(account.sapling_dfvk.to_bytes()),
        Fvk::P2pkh(account.transparent_account_pubkey),
    ])
    .unwrap()
    .encode(&network_params(network).network_type());
    vault_protocol::AccountExport::new(
        network,
        ACCOUNT_INDEX,
        vault_protocol::SeedFingerprint::new(
            zip32::fingerprint::SeedFingerprint::from_seed(seed)
                .unwrap()
                .to_bytes(),
        ),
        canonical,
    )
    .unwrap()
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AddressOwnership {
    pub network: NetworkId,
    pub address: String,
    pub scope: AddressScope,
    pub diversifier_index: [u8; 11],
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AddressScope {
    External,
    Internal,
}

/// Validates an immutable protocol request using only the paired, non-secret UFVK.
pub fn validate_signing_request(
    policy: Policy,
    request: &SigningRequest,
    account: &AccountContext,
) -> Result<ValidatedRequest, Error> {
    policy.validate_limits()?;
    if request.network != policy.network || account.network != policy.network {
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
    .map_err(|e| Error::Protocol(format!("{e}")))?;
    if request.request_digest != expected_digest {
        return Err(Error::RequestDigestMismatch);
    }
    let exact_pczt = request.pczt();
    bounded::preflight(exact_pczt, policy.max_pczt_bytes)?;

    let mut pczt = Pczt::parse(exact_pczt).map_err(|e| Error::Parse(format!("{e:?}")))?;
    if !pczt.sapling().spends().is_empty() || !pczt.sapling().outputs().is_empty() {
        return Err(Error::UnsupportedSapling);
    }
    validate_global(policy, &pczt)?;
    validate_external_review_addresses(&pczt, &account.orchard_fvk)?;
    let memos = capture_ironwood_memos(&pczt)?;
    // The pinned builder does not populate OCK. The compact signer view instead
    // carries MemoPlaintext, and upstream resolve_fields deterministically
    // reconstructs the ciphertext from recipient/value/rseed/rho while checking
    // the retained ephemeral key. Non-zero outputs remain plaintext-memo-only
    // below; encrypted-only output data is never treated as an empty memo.
    pczt.resolve_fields()
        .map_err(|e| Error::InvalidPczt(format!("field resolution: {e}")))?;

    let signer = Signer::new(pczt.clone())
        .map_err(|e| Error::InvalidPczt(format!("signer parse: {e:?}")))?;
    let sighash = signer.shielded_sighash();
    let analysis = analyze_ironwood(
        policy,
        pczt,
        &account.orchard_fvk,
        account.account_commitment,
        &memos,
        sighash,
    )?;
    let effect_hash = transaction_effect_hash(analysis.pczt.clone())?;
    let review_hash = ReviewHash::new(hash_review(&analysis.review)?);

    Ok(ValidatedRequest {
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

/// Signs a consumed, authorized request with borrowed account-0 seed bytes.
pub fn sign_authorized(
    authorized: AuthorizedRequest,
    seed: &[u8],
) -> Result<SigningResponse, Error> {
    let validated = authorized.validated;
    validate_seed(seed)?;
    let expected_binding = AuthorizationBinding::from(&validated);
    let request = SigningRequest::new(
        validated.request_id,
        validated.policy.network,
        validated.account_commitment,
        validated.exact_pczt.to_vec(),
    )
    .map_err(|e| Error::Protocol(format!("{e}")))?;
    let fresh = validate_signing_request(validated.policy, &request, &validated.account)?;
    if AuthorizationBinding::from(&fresh) != expected_binding {
        return Err(Error::AuthorizationBindingMismatch);
    }

    let sk = derive_matching_spending_key(&validated.account, seed)?;
    let ask = SpendAuthorizingKey::from(&sk);
    let mut pczt =
        Pczt::parse(&validated.exact_pczt).map_err(|e| Error::Parse(format!("{e:?}")))?;
    pczt.resolve_fields()
        .map_err(|e| Error::InvalidPczt(format!("field resolution: {e}")))?;
    let mut signer =
        Signer::new(pczt).map_err(|e| Error::InvalidPczt(format!("signer parse: {e:?}")))?;

    for location in &validated.required_signatures {
        signer
            .sign_ironwood(location.action_index as usize, &ask)
            .map_err(|e| Error::Signing(format!("{e:?}")))?;
    }

    let signed = signer.finish();
    let mut signatures = Vec::with_capacity(validated.required_signatures.len());
    for location in &validated.required_signatures {
        let signature = signed
            .ironwood()
            .actions()
            .get(location.action_index as usize)
            .and_then(|a| *a.spend().spend_auth_sig())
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
    .map_err(|e| Error::Protocol(format!("{e}")))
}

fn derive_matching_spending_key(
    account: &AccountContext,
    seed: &[u8],
) -> Result<SpendingKey, Error> {
    let sk = derive_spending_key(account.network, seed)?;
    if FullViewingKey::from(&sk) != account.orchard_fvk {
        return Err(Error::SeedDoesNotMatchAccount);
    }
    verify_matching_transparent_account_key(account, seed)?;
    Ok(sk)
}

fn verify_matching_transparent_account_key(
    account: &AccountContext,
    seed: &[u8],
) -> Result<(), Error> {
    let expected = account.transparent_account_pubkey;
    let actual: [u8; 65] = transparent::keys::AccountPrivKey::from_seed(
        &network_params(account.network),
        seed,
        AccountId::ZERO,
    )
    .map_err(|_| Error::SeedDoesNotMatchAccount)?
    .to_account_pubkey()
    .serialize()
    .try_into()
    .map_err(|_| Error::SeedDoesNotMatchAccount)?;
    if actual != expected {
        return Err(Error::SeedDoesNotMatchAccount);
    }
    Ok(())
}

/// Checks a default or rotating Orchard-only Unified Address without a DB.
pub fn validate_orchard_only_address(
    network: NetworkId,
    encoded: &str,
    seed: &[u8],
) -> Result<AddressOwnership, Error> {
    validate_seed(seed)?;
    let receiver = decode_orchard_only_address(network, encoded)?;
    let sk = derive_spending_key(network, seed)?;
    let fvk = FullViewingKey::from(&sk);
    classify_orchard_only_address(network, encoded, receiver, &fvk)
}

fn validate_orchard_only_address_with_fvk(
    network: NetworkId,
    encoded: &str,
    fvk: &FullViewingKey,
) -> Result<AddressOwnership, Error> {
    let receiver = decode_orchard_only_address(network, encoded)?;
    classify_orchard_only_address(network, encoded, receiver, fvk)
}

fn classify_orchard_only_address(
    network: NetworkId,
    encoded: &str,
    receiver: orchard::Address,
    fvk: &FullViewingKey,
) -> Result<AddressOwnership, Error> {
    let (scope, diversifier_index) =
        if let Some(j) = fvk.to_ivk(Scope::External).diversifier_index(&receiver) {
            (AddressScope::External, *j.as_bytes())
        } else if let Some(j) = fvk.to_ivk(Scope::Internal).diversifier_index(&receiver) {
            (AddressScope::Internal, *j.as_bytes())
        } else {
            return Err(Error::AddressNotOwned);
        };

    Ok(AddressOwnership {
        network,
        address: encoded.to_owned(),
        scope,
        diversifier_index,
    })
}

/// Checks a plain canonical address before any platform protected-key access.
/// Payment URIs, normalization and additional receiver types are unsupported.
pub fn validate_orchard_only_address_format(
    network: NetworkId,
    encoded: &str,
) -> Result<(), Error> {
    if encoded.is_empty() || encoded.len() > MAX_RECEIVE_ADDRESS_BYTES || !encoded.is_ascii() {
        return Err(Error::InvalidAddress);
    }
    decode_orchard_only_address(network, encoded).map(|_| ())
}

fn decode_orchard_only_address(
    network: NetworkId,
    encoded: &str,
) -> Result<orchard::Address, Error> {
    let params = network_params(network);
    let decoded = ZcashAddress::decode(&params, encoded).ok_or(Error::InvalidAddress)?;
    if decoded.encode(&params) != encoded {
        return Err(Error::InvalidAddress);
    }
    let ua = match decoded {
        ZcashAddress::Unified(ua) => ua,
        _ => return Err(Error::UnsupportedReceiverSet),
    };
    if ua.has_transparent() || ua.has_sapling() || !ua.unknown().is_empty() {
        return Err(Error::UnsupportedReceiverSet);
    }
    ua.orchard().copied().ok_or(Error::UnsupportedReceiverSet)
}

struct Analysis {
    pczt: Pczt,
    required_signatures: Vec<SignatureLocation>,
    review: Review,
}

fn analyze_ironwood(
    policy: Policy,
    pczt: Pczt,
    fvk: &FullViewingKey,
    account_commitment: AccountCommitment,
    memos: &[Option<[u8; 512]>],
    sighash: [u8; 32],
) -> Result<Analysis, Error> {
    let mut required = Vec::new();
    let mut external = Vec::new();
    let mut change = Vec::new();
    let mut input_sum = 0u64;
    let mut output_sum = 0u64;
    let mut inputs = Vec::new();
    let mut declared_value_sum = None;

    let verifier = Verifier::new(pczt).with_ironwood::<String, _>(|bundle| {
        verify_bundle_shape(
            policy,
            bundle,
            Some((G1_ACTIONS, "G1 requires exactly two Ironwood actions")),
        )?;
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
                continue;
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
                        .map_err(|e| custom(format!("action {index}: {e}")))?;
                    user_address.clone()
                }
                Some(Scope::Internal) => orchard_only_address(policy.network, recipient),
                Some(Scope::External) => {
                    return Err(custom(format!(
                        "action {index}: account-owned output is not internal change"
                    )));
                }
            };
            let item = ReviewedOutput {
                action_index: index as u32,
                address,
                receiver: recipient.to_raw_address_bytes().to_vec(),
                amount_zat: output_value,
                memo: memos
                    .get(index)
                    .and_then(|memo| *memo)
                    .ok_or_else(|| {
                        custom(format!(
                            "action {index}: real output requires compact memo plaintext"
                        ))
                    })?
                    .to_vec(),
                memo_kind: classify_memo(
                    memos
                        .get(index)
                        .and_then(|memo| *memo)
                        .ok_or_else(|| custom(format!("action {index}: missing memo")))?,
                )
                .map_err(|e| custom(format!("action {index}: {e}")))?,
            };
            match owned_scope {
                None => external.push(item),
                Some(Scope::Internal) => change.push(item),
                Some(Scope::External) => unreachable!("handled while deriving review address"),
            }
        }
        let (magnitude, sign) = bundle.value_sum().magnitude_sign();
        declared_value_sum = Some((magnitude, matches!(sign, Sign::Negative)));
        Ok(())
    });
    let pczt = verifier
        .map_err(|e| Error::InvalidPczt(format!("{e:?}")))?
        .finish();

    if required.len() != 1 {
        return Err(Error::UnsupportedShape(
            "exactly one real spend is required",
        ));
    }
    let external = take_exactly_one(external, "external output")?;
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

    Ok(Analysis {
        review: Review {
            network: policy.network.into(),
            account_commitment: *account_commitment.as_bytes(),
            transaction_version: V6_TX_VERSION,
            consensus_branch_id: policy.consensus_branch.into(),
            pool: ReviewPool::Ironwood,
            inputs,
            external,
            change,
            fee_zat,
            expiry_height: *pczt.global().expiry_height(),
            action_count: G1_ACTIONS as u32,
        },
        pczt,
        required_signatures: required,
    })
}

fn verify_bundle_shape(
    policy: Policy,
    bundle: &OrchardBundle,
    expected_actions: Option<(usize, &'static str)>,
) -> Result<(), pczt::roles::verifier::OrchardError<String>> {
    if bundle.actions().len() > policy.max_actions {
        return Err(custom("action limit exceeded"));
    }
    if let Some((expected, error)) = expected_actions
        && bundle.actions().len() != expected
    {
        return Err(custom(error));
    }
    if bundle.flag_byte() != 0b0000_0111 {
        return Err(custom("non-canonical Ironwood flags"));
    }
    bundle.verify_cross_address_restriction()?;
    Ok(())
}

fn validate_global(policy: Policy, pczt: &Pczt) -> Result<(), Error> {
    validate_global_fields(policy, pczt)?;
    if pczt.has_data_in_pool(PoolType::TRANSPARENT)
        || pczt.has_data_in_pool(PoolType::SAPLING)
        || pczt.has_data_in_pool(PoolType::ORCHARD)
        || !pczt.has_data_in_pool(PoolType::IRONWOOD)
    {
        return Err(Error::UnsupportedPools);
    }
    Ok(())
}

pub(crate) fn validate_global_fields(policy: Policy, pczt: &Pczt) -> Result<(), Error> {
    let global = pczt.global();
    if *global.tx_version() != V6_TX_VERSION || *global.version_group_id() != V6_VERSION_GROUP_ID {
        return Err(Error::UnsupportedTransactionVersion);
    }
    if *global.consensus_branch_id() != u32::from(policy.consensus_branch) {
        return Err(Error::UnsupportedConsensusBranch);
    }
    let global_wire = decode_global(global)?;
    if global_wire.coin_type != coin_type(policy.network) {
        return Err(Error::NetworkMismatch);
    }
    policy
        .consensus_branch
        .validate_expiry(policy.network, *global.expiry_height())?;
    if global_wire.fallback_lock_time != Some(0) {
        return Err(Error::UnsupportedShape(
            "fallback lock time must be exactly zero",
        ));
    }
    if global_wire.tx_modifiable != 0
        || global.inputs_modifiable()
        || global.outputs_modifiable()
        || global.shielded_modifiable()
        || global.has_sighash_single()
    {
        return Err(Error::ModifiableTransaction);
    }
    // Unrelated proprietary metadata is bounded by the structural preflight
    // and ignored. Reserved Vault metadata is checked before map materialization
    // and cannot enter this payment-only admission path.
    Ok(())
}

#[derive(Deserialize)]
struct GlobalWire {
    _tx_version: u32,
    _version_group_id: u32,
    _consensus_branch_id: u32,
    fallback_lock_time: Option<u32>,
    _expiry_height: u32,
    coin_type: u32,
    tx_modifiable: u8,
    _proprietary: BTreeMap<String, Vec<u8>>,
}

fn decode_global(global: &pczt::common::Global) -> Result<GlobalWire, Error> {
    let encoded = postcard::to_allocvec(global)
        .map_err(|e| Error::Internal(format!("global encoding: {e}")))?;
    postcard::from_bytes(&encoded).map_err(|e| Error::Internal(format!("global decoding: {e}")))
}

fn capture_ironwood_memos(pczt: &Pczt) -> Result<Vec<Option<[u8; 512]>>, Error> {
    pczt.ironwood()
        .actions()
        .iter()
        .map(|action| match action.output().enc_ciphertext() {
            EncCiphertext::MemoPlaintext(memo) => Ok(Some(memo.to_memo())),
            // Accepted only if semantic verification later proves this is a
            // zero-valued padding output.
            EncCiphertext::Encrypted(_) => Ok(None),
        })
        .collect::<Result<Vec<_>, Error>>()
        .map_err(|e| Error::InvalidPczt(format!("memo at action: {e}")))
}

fn classify_memo(bytes: [u8; 512]) -> Result<MemoKind, &'static str> {
    let memo = Memo::try_from(MemoBytes::from_bytes(&bytes).map_err(|_| "invalid memo")?)
        .map_err(|_| "invalid memo encoding")?;
    Ok(match memo {
        Memo::Empty => MemoKind::Empty,
        Memo::Text(_) => MemoKind::Text,
        Memo::Future(_) | Memo::Arbitrary(_) => MemoKind::Arbitrary,
    })
}

fn verify_user_address(
    network: NetworkId,
    encoded: &str,
    recipient: &orchard::Address,
) -> Result<(), &'static str> {
    validate_review_address_input(encoded).map_err(|error| match error {
        ReviewAddressInputError::ResourceLimit => "user address exceeds review limit",
        ReviewAddressInputError::InvalidInput => "invalid user address",
    })?;
    let params = network_params(network);
    let decoded = ZcashAddress::decode(&params, encoded).ok_or("invalid user address")?;
    if decoded.encode(&params) != encoded {
        return Err("user address is not canonically encoded");
    }
    match decoded {
        ZcashAddress::Unified(ua) if ua.orchard() == Some(recipient) => Ok(()),
        ZcashAddress::Unified(_) => Err("user address does not contain output receiver"),
        _ => Err("user address is not unified"),
    }
}

fn validate_external_review_addresses(
    pczt: &Pczt,
    fvk: &FullViewingKey,
) -> Result<(), ReviewAddressInputError> {
    for bundle in [pczt.orchard(), pczt.ironwood()] {
        for action in bundle.actions() {
            let Some(value) = action.output().value() else {
                continue;
            };
            if *value == 0 {
                continue;
            }
            let Some(recipient) = action
                .output()
                .recipient()
                .and_then(|bytes| Option::from(orchard::Address::from_raw_address_bytes(&bytes)))
            else {
                continue;
            };
            if fvk.scope_for_address(&recipient).is_some() {
                continue;
            }
            let Some(address) = action.output().user_address().as_deref() else {
                continue;
            };
            validate_review_address_input(address)?;
        }
    }
    Ok(())
}

fn orchard_only_address(network: NetworkId, recipient: &orchard::Address) -> String {
    RawUnifiedAddress::try_from_items(vec![Receiver::Orchard(recipient.to_raw_address_bytes())])
        .expect("an Orchard receiver is a valid Unified Address")
        .encode(&network_params(network).network_type())
}

#[cfg(feature = "native-vault")]
fn derive_sapling_dfvk(
    network: NetworkId,
    seed: &[u8],
) -> Result<sapling::zip32::DiversifiableFullViewingKey, Error> {
    validate_seed(seed)?;
    // The dependency's temporary spending-key value has no zeroizing Drop.
    // Only its viewing component survives this derivation; no Sapling spend
    // authorizing key is retained or exported by the viewing identity.
    Ok(
        zcash_keys::keys::sapling::spending_key(seed, coin_type(network), AccountId::ZERO)
            .to_diversifiable_full_viewing_key(),
    )
}

fn derive_spending_key(network: NetworkId, seed: &[u8]) -> Result<SpendingKey, Error> {
    SpendingKey::from_zip32_seed(seed, coin_type(network), AccountId::ZERO)
        .map_err(|e| Error::KeyDerivation(format!("{e:?}")))
}

/// Produces the canonical Orchard-only account-0 address for test fixtures.
/// This is public to let the host freeze default and rotating address vectors.
pub fn derive_orchard_only_address(
    network: NetworkId,
    seed: &[u8],
    diversifier_index: [u8; 11],
) -> Result<String, Error> {
    validate_seed(seed)?;
    let sk = derive_spending_key(network, seed)?;
    let receiver = FullViewingKey::from(&sk).address_at(
        zip32::DiversifierIndex::from(diversifier_index),
        Scope::External,
    );
    Ok(orchard_only_address(network, &receiver))
}

#[cfg(test)]
mod receive_issuance_tests {
    use super::*;
    use orchard::{
        keys::PreparedIncomingViewingKey,
        note::{ExtractedNoteCommitment, NoteVersion, Nullifier, RandomSeed, Rho},
        note_encryption::{CompactAction, OrchardDomain, OrchardNoteEncryption},
        value::NoteValue,
    };
    use zcash_note_encryption::{Domain, try_compact_note_decryption};

    #[test]
    fn restored_viewing_key_discovers_notes_at_both_previously_issued_receivers() {
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let original = AccountContext::from_synthetic_seed(network, &[11; 64]).unwrap();
            let restored = AccountContext::from_synthetic_seed(network, &[11; 64]).unwrap();
            let foreign = AccountContext::from_synthetic_seed(network, &[12; 64]).unwrap();
            let ivk =
                PreparedIncomingViewingKey::new(&restored.orchard_fvk.to_ivk(Scope::External));
            let foreign_ivk =
                PreparedIncomingViewingKey::new(&foreign.orchard_fvk.to_ivk(Scope::External));
            let indices = [[0x37; 11], [0xa2; 11]];
            let addresses = indices.map(|index| original.orchard_receive_address(index));
            assert_ne!(addresses[0], addresses[1]);
            for (address, index) in addresses.iter().zip(indices) {
                let owner = restored.verify_orchard_only_address(address).unwrap();
                assert_eq!(owner.scope, AddressScope::External);
                assert_eq!(owner.diversifier_index, index);
                let recipient = decode_orchard_only_address(network, address).unwrap();
                let nullifier = Nullifier::from_bytes(&[1; 32]).unwrap();
                let rho = Rho::from_bytes(&nullifier.to_bytes()).unwrap();
                let rseed = (1u8..25)
                    .find_map(|byte| Option::from(RandomSeed::from_bytes([byte; 32], &rho)))
                    .unwrap();
                let note = orchard::Note::from_parts(
                    recipient,
                    NoteValue::from_raw(42),
                    rho,
                    rseed,
                    NoteVersion::V2,
                )
                .unwrap();
                let encryption = OrchardNoteEncryption::new(None, note, [0u8; 512]);
                let action = CompactAction::from_parts(
                    nullifier,
                    ExtractedNoteCommitment::from(note.commitment()),
                    OrchardDomain::epk_bytes(encryption.epk()),
                    encryption.encrypt_note_plaintext()[..52]
                        .try_into()
                        .unwrap(),
                );
                let domain = OrchardDomain::for_compact_action(&action);
                assert_eq!(
                    try_compact_note_decryption(&domain, &ivk, &action),
                    Some((note, recipient)),
                );
                assert!(try_compact_note_decryption(&domain, &foreign_ivk, &action).is_none());
            }
        }
    }
}

fn validate_seed(seed: &[u8]) -> Result<(), Error> {
    if !(32..=252).contains(&seed.len()) {
        return Err(Error::InvalidSeedLength);
    }
    Ok(())
}

fn take_exactly_one<T>(mut values: Vec<T>, name: &'static str) -> Result<T, Error> {
    if values.len() == 1 {
        Ok(values.pop().expect("length checked"))
    } else {
        Err(Error::UnsupportedShape(name))
    }
}

fn transaction_effect_hash(pczt: Pczt) -> Result<[u8; 32], Error> {
    let effects = pczt
        .into_effects()
        .map_err(|e| Error::InvalidPczt(format!("effects: {e:?}")))?;
    let parts = effects.digest(TxIdDigester);
    let txid = to_txid(effects.version(), effects.consensus_branch_id(), &parts);
    Ok(*txid.as_ref())
}

/// Computes a historical account binding for a fully validated public review.
///
/// Fixture-only callers first validate the unchanged PCZT under the current
/// account and independently prove that the captured transaction viewing keys
/// match. This grants no admission, authorization, or signing capability.
#[cfg(any(test, feature = "test-authorization"))]
pub fn review_hash_for_account_projection_for_test(
    review: &Review,
    account_commitment: AccountCommitment,
) -> Result<ReviewHash, Error> {
    let mut historical = review.clone();
    historical.account_commitment = *account_commitment.as_bytes();
    Ok(ReviewHash::new(hash_review(&historical)?))
}

fn hash_review(review: &Review) -> Result<[u8; 32], Error> {
    let mut e = minicbor::Encoder::new(Vec::new());
    e.array(12)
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
        .and_then(|e| e.u64(review.fee_zat))
        .and_then(|e| e.u32(review.action_count))
        .map_err(|_| Error::Internal("review CBOR encoding".to_owned()))?;
    e.array(review.inputs.len() as u64)
        .map_err(|_| Error::Internal("review inputs CBOR".to_owned()))?;
    for input in &review.inputs {
        e.array(4)
            .and_then(|e| e.u32(input.action_index))
            .and_then(|e| e.u64(input.value_zat))
            .and_then(|e| e.bytes(&input.nullifier))
            .and_then(|e| e.bytes(&input.randomized_key))
            .map_err(|_| Error::Internal("review input CBOR".to_owned()))?;
    }
    encode_reviewed_output(&mut e, &review.external)?;
    encode_reviewed_output(&mut e, &review.change)?;
    e.array(review.inputs.len() as u64)
        .map_err(|_| Error::Internal("required signatures CBOR".to_owned()))?;
    for input in &review.inputs {
        e.array(2)
            .and_then(|e| e.u8(4))
            .and_then(|e| e.u32(input.action_index))
            .map_err(|_| Error::Internal("required signature CBOR".to_owned()))?;
    }
    let mut hasher = Sha256::new();
    hasher.update(b"zcash-offline-signer/review/v1");
    hasher.update([0]);
    hasher.update(e.into_writer());
    Ok(hasher.finalize().into())
}

fn encode_reviewed_output(
    e: &mut minicbor::Encoder<Vec<u8>>,
    output: &ReviewedOutput,
) -> Result<(), Error> {
    e.array(6)
        .and_then(|e| e.u32(output.action_index))
        .and_then(|e| e.str(&output.address))
        .and_then(|e| e.bytes(&output.receiver))
        .and_then(|e| e.u64(output.amount_zat))
        .and_then(|e| e.bytes(&output.memo))
        .and_then(|e| {
            e.u8(match output.memo_kind {
                MemoKind::Empty => 0,
                MemoKind::Text => 1,
                MemoKind::Arbitrary => 2,
            })
        })
        .map(|_| ())
        .map_err(|_| Error::Internal("review output CBOR".to_owned()))
}

fn custom(message: impl Into<String>) -> pczt::roles::verifier::OrchardError<String> {
    pczt::roles::verifier::OrchardError::Custom(message.into())
}

fn pczt_verify(
    what: &'static str,
    index: usize,
) -> impl FnOnce(VerifyError) -> pczt::roles::verifier::OrchardError<String> {
    move |e| custom(format!("action {index}: invalid {what}: {e}"))
}

#[derive(Debug, Error)]
pub enum Error {
    #[error("invalid policy field: {0}")]
    InvalidPolicy(&'static str),
    #[error("PCZT exceeds the byte limit")]
    PcztTooLarge,
    #[error("PCZT contains an oversized collection")]
    CollectionTooLarge,
    #[error("review address exceeds the byte limit")]
    ResourceLimit,
    #[error("invalid PCZT header")]
    InvalidHeader,
    #[error("unsupported PCZT encoding version")]
    UnsupportedPcztEncoding,
    #[error("PCZT preflight failed: {0}")]
    Preflight(String),
    #[error("PCZT parse failed: {0}")]
    Parse(String),
    #[error("invalid PCZT: {0}")]
    InvalidPczt(String),
    #[error("unsupported transaction version")]
    UnsupportedTransactionVersion,
    #[error("unsupported consensus branch")]
    UnsupportedConsensusBranch,
    #[error("NU7 transaction expires before this network activates NU7")]
    ConsensusBranchExpiry,
    #[error("network mismatch")]
    NetworkMismatch,
    #[error("request digest mismatch")]
    RequestDigestMismatch,
    #[error("account commitment mismatch")]
    AccountCommitmentMismatch,
    #[error("invalid account context: {0}")]
    InvalidAccountContext(String),
    #[error("seed does not match the paired account")]
    SeedDoesNotMatchAccount,
    #[error("protocol error: {0}")]
    Protocol(String),
    #[error("transaction remains modifiable")]
    ModifiableTransaction,
    #[error("proprietary fields are not supported by the G1 profile")]
    UnsupportedProprietaryFields,
    #[error("unsupported pool combination")]
    UnsupportedPools,
    #[error("Sapling spends and outputs are not supported")]
    UnsupportedSapling,
    #[error("unsupported transaction shape: {0}")]
    UnsupportedShape(&'static str),
    #[error("invalid transaction balance")]
    InvalidBalance,
    #[error("authorization does not bind the revalidated request")]
    AuthorizationBindingMismatch,
    #[error("signature generation failed: {0}")]
    Signing(String),
    #[error("signature missing at Ironwood action {0}")]
    MissingProducedSignature(u32),
    #[error("seed length must be between 32 and 252 bytes")]
    InvalidSeedLength,
    #[error("key derivation failed: {0}")]
    KeyDerivation(String),
    #[error("invalid address")]
    InvalidAddress,
    #[error("the address is not Orchard-only")]
    UnsupportedReceiverSet,
    #[error("the address is not owned by account 0")]
    AddressNotOwned,
    #[error("internal error: {0}")]
    Internal(String),
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validated_request_pczt_uses_movable_zeroizing_ownership() {
        let validated = frozen_validated_request();
        let cloned: Zeroizing<Vec<u8>> = validated.exact_pczt.clone();
        assert_eq!(&cloned[..], &validated.exact_pczt[..]);
        let moved: Zeroizing<Vec<u8>> = validated.exact_pczt;
        assert_eq!(&moved[..], FROZEN_SIGNER_VIEW);
    }

    #[test]
    fn ordinary_signing_still_rejects_an_invalid_seed() {
        let validated = frozen_validated_request();
        let result = sign_authorized(AuthorizedRequest { validated }, &[0]);
        assert!(matches!(result, Err(Error::InvalidSeedLength)));
    }

    #[test]
    fn ordinary_fresh_revalidation_and_signing_still_succeed() {
        let validated = frozen_validated_request();
        let result = sign_authorized(AuthorizedRequest { validated }, &FROZEN_SEED).unwrap();
        assert!(!result.signatures.is_empty());
        assert_eq!(result.signatures.capacity(), result.signatures.len());
    }

    const SEED: [u8; 32] = [7; 32];
    const FROZEN_SEED: [u8; 32] = [0x53; 32];
    const FROZEN_SIGNER_VIEW: &[u8] =
        include_bytes!("../../../fixtures/ordinary-send/signer-view.pczt");

    fn frozen_validated_request() -> ValidatedRequest {
        let account =
            AccountContext::from_synthetic_seed(NetworkId::Testnet, &FROZEN_SEED).unwrap();
        let request = SigningRequest::new(
            RequestId::new([0x51; 32]),
            NetworkId::Testnet,
            account.account_commitment,
            FROZEN_SIGNER_VIEW.to_vec(),
        )
        .unwrap();
        validate_signing_request(Policy::nu6_3(NetworkId::Testnet), &request, &account).unwrap()
    }

    fn canonical_addresses_around_review_limit(receiver: &[u8]) -> (String, String) {
        let orchard: [u8; 43] = receiver.try_into().unwrap();
        let mut within = None;
        for unknown_bytes in 0..MAX_REVIEW_ADDRESS_BYTES {
            let address = RawUnifiedAddress::try_from_items(vec![
                Receiver::Orchard(orchard),
                Receiver::Unknown {
                    typecode: 16,
                    data: vec![0x42; unknown_bytes],
                },
            ])
            .unwrap()
            .encode(&network_params(NetworkId::Testnet).network_type());
            if address.len() <= MAX_REVIEW_ADDRESS_BYTES {
                within = Some(address);
            } else {
                return (within.unwrap(), address);
            }
        }
        panic!("canonical UA family did not cross the review-address limit")
    }

    fn frozen_request_with_external_address(address: String) -> (SigningRequest, AccountContext) {
        let validated = frozen_validated_request();
        let wire: pczt::v2::Pczt = postcard::from_bytes(&validated.exact_pczt[8..]).unwrap();
        let mut json = serde_json::to_value(wire).unwrap();
        json["ironwood"]["actions"][validated.review.external.action_index as usize]["output"]["user_address"] =
            serde_json::json!(address);
        let wire: pczt::v2::Pczt = serde_json::from_value(json).unwrap();
        let account = validated.account;
        let request = SigningRequest::new(
            validated.request_id,
            NetworkId::Testnet,
            validated.account_commitment,
            wire.serialize(),
        )
        .unwrap();
        (request, account)
    }

    #[test]
    fn ordinary_canonical_external_address_limit_is_resource_bounded() {
        let validated = frozen_validated_request();
        let (within, over) =
            canonical_addresses_around_review_limit(&validated.review.external.receiver);
        assert!(within.len() <= MAX_REVIEW_ADDRESS_BYTES);
        assert!(over.len() > MAX_REVIEW_ADDRESS_BYTES);

        let (accepted, account) = frozen_request_with_external_address(within);
        validate_signing_request(Policy::nu6_3(NetworkId::Testnet), &accepted, &account).unwrap();

        let (rejected, account) = frozen_request_with_external_address(over);
        assert!(matches!(
            validate_signing_request(Policy::nu6_3(NetworkId::Testnet), &rejected, &account),
            Err(Error::ResourceLimit)
        ));
    }

    fn sample_review() -> Review {
        Review {
            network: ReviewNetwork::Testnet,
            account_commitment: [1; 32],
            transaction_version: V6_TX_VERSION,
            consensus_branch_id: SupportedConsensusBranch::Nu6_3.into(),
            pool: ReviewPool::Ironwood,
            inputs: vec![ReviewedInput {
                action_index: 0,
                value_zat: 90_000,
                nullifier: [2; 32],
                randomized_key: [3; 32],
            }],
            external: ReviewedOutput {
                action_index: 0,
                address: "utest...".to_owned(),
                receiver: vec![4; 43],
                amount_zat: 50_000,
                memo: b"synthetic".to_vec(),
                memo_kind: MemoKind::Text,
            },
            change: ReviewedOutput {
                action_index: 1,
                address: "utest...".to_owned(),
                receiver: vec![5; 43],
                amount_zat: 30_000,
                memo: vec![0; 512],
                memo_kind: MemoKind::Empty,
            },
            fee_zat: 10_000,
            expiry_height: 1_000,
            action_count: 2,
        }
    }

    #[test]
    fn validates_default_and_rotating_orchard_only_addresses() {
        for j in [[0; 11], [1; 11], [42; 11]] {
            let encoded = derive_orchard_only_address(NetworkId::Testnet, &SEED, j).unwrap();
            let ownership =
                validate_orchard_only_address(NetworkId::Testnet, &encoded, &SEED).unwrap();
            assert_eq!(ownership.scope, AddressScope::External);
        }
    }

    #[test]
    fn rejects_wrong_seed_and_network_for_address() {
        let encoded = derive_orchard_only_address(NetworkId::Testnet, &SEED, [0; 11]).unwrap();
        assert!(matches!(
            validate_orchard_only_address(NetworkId::Testnet, &encoded.to_ascii_uppercase(), &SEED),
            Err(Error::InvalidAddress)
        ));
        assert!(matches!(
            validate_orchard_only_address(NetworkId::Testnet, &encoded, &[8; 32]),
            Err(Error::AddressNotOwned)
        ));
        assert!(matches!(
            validate_orchard_only_address(NetworkId::Mainnet, &encoded, &SEED),
            Err(Error::InvalidAddress)
        ));
    }

    #[test]
    fn review_json_is_stable_and_secret_free() {
        let review = sample_review();
        let json = serde_json::to_value(&review).unwrap();
        assert_eq!(json["external"]["address"], "utest...");
        assert_eq!(json["external"]["memo_kind"], "text");
        let json = json.to_string();
        assert!(!json.contains("seed"));
    }

    #[test]
    fn review_hash_schema_has_a_golden_value() {
        crate::wire_binding_vectors::assert_vector(
            "ordinary-review-hash",
            &hash_review(&sample_review()).unwrap(),
        );
    }

    #[test]
    fn signing_revalidates_every_authorized_session_binding() {
        let mut validated = frozen_validated_request();
        validated.exact_pczt[0] ^= 1;
        assert!(sign_authorized(AuthorizedRequest { validated }, &FROZEN_SEED).is_err());

        let mut validated = frozen_validated_request();
        validated.request_digest = RequestDigest::new([9; 32]);
        assert!(matches!(
            sign_authorized(AuthorizedRequest { validated }, &FROZEN_SEED),
            Err(Error::AuthorizationBindingMismatch)
        ));

        let mut validated = frozen_validated_request();
        validated.effect_hash = [9; 32];
        assert!(matches!(
            sign_authorized(AuthorizedRequest { validated }, &FROZEN_SEED),
            Err(Error::AuthorizationBindingMismatch)
        ));

        let mut validated = frozen_validated_request();
        validated.review_hash = ReviewHash::new([9; 32]);
        assert!(matches!(
            sign_authorized(AuthorizedRequest { validated }, &FROZEN_SEED),
            Err(Error::AuthorizationBindingMismatch)
        ));

        let mut validated = frozen_validated_request();
        validated.required_signatures[0].action_index ^= 1;
        assert!(matches!(
            sign_authorized(AuthorizedRequest { validated }, &FROZEN_SEED),
            Err(Error::AuthorizationBindingMismatch)
        ));
    }

    #[test]
    fn legacy_and_multiple_recipient_profiles_reject_sapling_before_review() {
        let bytes = std::fs::read(
            std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../../fixtures/producer-contract/v5-orchard-to-sapling/signer.pczt"),
        )
        .unwrap();
        let account = AccountContext::from_synthetic_seed(NetworkId::Testnet, &[0; 32]).unwrap();
        let request = SigningRequest::new(
            RequestId::new([0x5a; 32]),
            NetworkId::Testnet,
            account.account_commitment(),
            bytes,
        )
        .unwrap();

        assert!(matches!(
            validate_signing_request(Policy::nu6_3(NetworkId::Testnet), &request, &account),
            Err(Error::UnsupportedSapling)
        ));
        assert!(matches!(
            multiple_recipient::validate_multiple_recipient_signing_request(
                multiple_recipient::MultipleRecipientPolicy::bounded(NetworkId::Testnet),
                &request,
                &account,
            ),
            Err(Error::UnsupportedSapling)
        ));
    }

    #[test]
    fn request_digest_binds_exact_pczt_bytes() {
        let request_id = RequestId::new([1; 32]);
        let account = AccountCommitment::new([2; 32]);
        let first =
            SigningRequest::new(request_id, NetworkId::Testnet, account, vec![0x01]).unwrap();
        let second =
            SigningRequest::new(request_id, NetworkId::Testnet, account, vec![0x02]).unwrap();
        assert_ne!(first.request_digest, second.request_digest);
    }

    #[test]
    fn rejects_seed_that_does_not_match_account_context() {
        assert!(matches!(
            sign_authorized(
                AuthorizedRequest {
                    validated: frozen_validated_request(),
                },
                &[8; 32],
            ),
            Err(Error::SeedDoesNotMatchAccount)
        ));
    }
}
