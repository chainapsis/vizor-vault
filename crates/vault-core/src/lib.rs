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

#[cfg(all(test, any(target_arch = "aarch64", target_arch = "x86_64")))]
#[path = "../../test-support/secret_memory.rs"]
mod secret_memory;

pub mod address_check;
mod bounded;
mod consensus_branch;
mod one_time_spend;
mod sapling_key_slot;
pub use consensus_branch::SupportedConsensusBranch;
pub mod governance;
pub mod signing_account;
pub mod spend_v2;
pub mod transparent_inputs;
pub mod verified_facts;

#[cfg(feature = "native-vault")]
pub mod multi_wallet;
#[cfg(feature = "native-vault")]
pub mod wallet_start;

mod verified_graph;

mod signing_member;
#[cfg(feature = "test-authorization")]
pub mod signing_round_capacity_fixture;
pub mod signing_round_verification;

use orchard::{
    keys::{FullViewingKey, Scope, SpendingKey},
    pczt::VerifyError,
};
use pczt::Pczt;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use thiserror::Error;
use zcash_address::unified::{Address as RawUnifiedAddress, Encoding, Fvk, Receiver, Ufvk};
#[cfg(any(test, feature = "test-authorization"))]
use zcash_keys::keys::UnifiedSpendingKey;
use zcash_keys::{address::Address as ZcashAddress, keys::UnifiedFullViewingKey};
use zcash_primitives::transaction::txid::{TxIdDigester, to_txid};
use zcash_protocol::{
    consensus::{Network, Parameters as _},
    memo::{Memo, MemoBytes},
};
use zeroize::Zeroizing;
use zip32::AccountId;

pub use vault_protocol::{
    AccountCommitment, ActionSignature, NetworkId, PoolId, RequestDigest, RequestId, ReviewHash,
    SigningRequest, SigningResponse,
};

pub const MAX_PCZT_BYTES: usize = 64 * 1024;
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

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MemoKind {
    Empty,
    Text,
    Arbitrary,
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

#[cfg(feature = "native-vault")]
pub mod native_operation;

#[cfg(feature = "native-vault")]
pub mod passphrase;

#[cfg(feature = "native-vault")]
pub mod native_vault;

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
    let key = sapling_key_slot::SaplingKeySlot::new(zcash_keys::keys::sapling::spending_key(
        seed,
        coin_type(network),
        AccountId::ZERO,
    ));
    Ok(key.as_ref().to_diversifiable_full_viewing_key())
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

fn transaction_effect_hash(pczt: Pczt) -> Result<[u8; 32], Error> {
    let effects = pczt
        .into_effects()
        .map_err(|e| Error::InvalidPczt(format!("effects: {e:?}")))?;
    let parts = effects.digest(TxIdDigester);
    let txid = to_txid(effects.version(), effects.consensus_branch_id(), &parts);
    Ok(*txid.as_ref())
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
    fn request_digest_binds_exact_pczt_bytes() {
        let request_id = RequestId::new([1; 32]);
        let account = AccountCommitment::new([2; 32]);
        let first =
            SigningRequest::new(request_id, NetworkId::Testnet, account, vec![0x01]).unwrap();
        let second =
            SigningRequest::new(request_id, NetworkId::Testnet, account, vec![0x02]).unwrap();
        assert_ne!(first.request_digest, second.request_digest);
    }

}
