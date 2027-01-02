//! Native-only recovery material for the account-zero custody profile.
//!
//! Payloads are plaintext until a platform adapter protects them. They must
//! never be serialized through Dart, logged, or stored without authentication.

use std::collections::{BTreeMap, BTreeSet};

use bip39::{Language, Mnemonic};
use sha2::{Digest as _, Sha256};
use vizor_vault_protocol::{AccountExport, SeedFingerprint, VaultAccountIndex};
use zcash_address::unified::{Encoding, Fvk, Revision, Ufvk, Uitem};
use zcash_protocol::consensus::Parameters as _;
use zeroize::{Zeroize, Zeroizing};

#[cfg(test)]
use crate::zeroize_probe::QuizRandomBytes;
#[cfg(not(test))]
type QuizRandomBytes = [u8; 2];

use crate::spend::SaplingKeyScope;
use crate::{
    FullViewingKey, native_operation::CompletedSigningRound,
    native_operation::NativeSigningRoundOperation, native_operation::PreparedSigningRound,
    native_operation::SigningRoundFinishError, transparent_inputs::TransparentChildId,
};
use vizor_vault_core::{
    NetworkId,
    shielded_pq::PreparedShieldedKeys,
    signing_account::SigningAccountContext,
    signing_round_verification::{SigningRoundLimits, SigningRoundPrepareError},
    transparent_inputs::TransparentAccountContext,
};

mod backup_quiz;
pub mod pq_transparent;
use backup_quiz::BackupQuiz;
pub use backup_quiz::{BACKUP_QUIZ_OPTIONS, BackupQuizOutcome, BackupQuizSnapshot};

pub const WORD_COUNT: usize = 24;
pub const MAX_CONFIRMATION_ATTEMPTS: u8 = 3;
pub const PAYLOAD_BYTES: usize = 80;
const MAGIC: &[u8; 8] = b"VZOFFV1\0";
const VERSION: u16 = 1;
const CONFIRMED: u8 = 1;

#[derive(Debug, PartialEq, Eq)]
pub enum VaultError {
    EntropyUnavailable,
    InvalidWords,
    InvalidConfirmation,
    InvalidDraftProvenance,
    ArithmeticOverflow,
    InvalidPassphraseEncoding,
    PassphraseLimit,
    InvalidPayload,
    DerivationFailed,
    SigningFailed,
    /// A protected record declares a domain outside the required custody domain.
    /// It is never retagged or adopted into another network.
    NetworkMismatch,
}

#[derive(Debug, PartialEq, Eq)]
pub enum VaultSigningRoundFinishError {
    Material(VaultError),
    Round(SigningRoundFinishError),
}

/// Owns a phrase only while a native backup-confirmation screen is active.
pub struct VaultDraft {
    material: VaultMaterial,
    origin: VaultDraftOrigin,
    quiz: BackupQuiz,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum VaultDraftOrigin {
    Created,
    Restored,
}

/// No Debug, Clone, serialization, or seed accessor is provided.
/// Entropy has a stable zeroizing allocation: moving draft/material owners,
/// including out of a process-lived Option, never copies it into those slots.
pub struct VaultMaterial {
    account_index: VaultAccountIndex,
    entropy: Box<Zeroizing<[u8; 32]>>,
    network: NetworkId,
}

/// Authenticated custody in the single canonical record domain. The record's
/// Mainnet commitment validates storage; transaction network selection is a
/// separate explicit derivation step and never changes protected bytes.
pub struct VerifiedVaultCustody {
    entropy: Box<Zeroizing<[u8; 32]>>,
}

impl VerifiedVaultCustody {
    pub fn from_protected_payload(payload: &[u8]) -> Result<Self, VaultError> {
        if payload.len() != PAYLOAD_BYTES
            || &payload[..8] != MAGIC
            || payload[8..10] != VERSION.to_be_bytes()
            || payload[11..15] != VaultAccountIndex::SELECTED.value().to_be_bytes()
            || payload[15] != CONFIRMED
        {
            return Err(VaultError::InvalidPayload);
        }
        // Reject other domains before the decoder can derive any key from its
        // encoded network field. Only the fixed Mainnet record reaches it.
        if payload[10] != NetworkId::Mainnet as u8 {
            return Err(VaultError::InvalidPayload);
        }
        let material =
            VaultMaterial::from_protected_payload_for_network(payload, NetworkId::Mainnet)?;
        Ok(Self {
            entropy: material.entropy,
        })
    }

    /// Consumes verified entropy into short-lived network derivation material.
    /// The caller selects a native policy network, never an untrusted request.
    pub fn derive_network_material(self, network: NetworkId) -> VaultMaterial {
        VaultMaterial::from_entropy(self.entropy, network)
    }
}

/// Process-lived public identity derived coherently from one authenticated
/// vault record. It contains viewing data only, has no serialization traits,
/// and reconstructs public account data only for an explicit native disclosure.
pub struct VaultProcessViewingIdentity {
    signing_account: SigningAccountContext,
    binding: VaultViewingIdentityBinding,
    prepared_pq_address: Option<Zeroizing<String>>,
}

/// Secret material for exactly one freshly authorized signing finish.
///
/// The owned encodings are zeroized on drop. Reconstructed dependency key
/// values, compiler copies, and register copies do not acquire that guarantee.
/// This type is deliberately crate-private, non-Clone, non-Debug, and has no
/// serialization or raw-seed accessor.
pub(crate) struct FreshVaultSigningContext {
    identity: VaultProcessViewingIdentity,
    seed: Option<Box<Zeroizing<[u8; 64]>>>,
    orchard_sk: Option<Box<Zeroizing<[u8; 32]>>>,
}

/// Operation-local prepared keys. The authorizing key is borrowed by scoped
/// signing workers from one erasing allocation.
pub(crate) struct PreparedOperationSigningKeys {
    ask: Box<crate::inline_key_slot::InlineKeySlot<orchard::keys::SpendAuthorizingKey>>,
    transparent_children: BTreeMap<TransparentChildId, Box<Zeroizing<[u8; 32]>>>,
    sapling: BTreeMap<SaplingKeyScope, Box<Zeroizing<[u8; 96]>>>,
}

#[cfg(test)]
thread_local! {
    static TEMPORARY_UFVK_CLEANUP: std::cell::Cell<(usize, usize)> = const {
        std::cell::Cell::new((0, 0))
    };
}

#[cfg(test)]
fn reset_temporary_ufvk_cleanup() {
    TEMPORARY_UFVK_CLEANUP.with(|cleanup| cleanup.set((0, 0)));
}

#[cfg(test)]
fn record_temporary_ufvk_cleanup(cleared: bool) {
    TEMPORARY_UFVK_CLEANUP.with(|cleanup| {
        let (drops, bad) = cleanup.get();
        cleanup.set((drops + 1, bad + usize::from(!cleared)));
    });
}

#[cfg(test)]
fn temporary_ufvk_cleanup() -> (usize, usize) {
    TEMPORARY_UFVK_CLEANUP.with(std::cell::Cell::get)
}

#[cfg(any(test, feature = "test-authorization"))]
thread_local! {
    static SEED_DERIVATIONS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

/// Synthetic fixtures only: BIP39 seed (PBKDF2) derivations on this thread.
#[cfg(any(test, feature = "test-authorization"))]
pub fn seed_derivations_on_this_thread() -> usize {
    SEED_DERIVATIONS.with(std::cell::Cell::get)
}

/// Owns an account export whose canonical UFVK is needed only during one
/// derivation or commitment check.
struct TemporaryAccountExport(Option<AccountExport>);

impl TemporaryAccountExport {
    fn new(export: AccountExport) -> Self {
        Self(Some(export))
    }

    fn export(&self) -> &AccountExport {
        self.0
            .as_ref()
            .expect("temporary account export is present")
    }
}

impl Drop for TemporaryAccountExport {
    fn drop(&mut self) {
        let Some(export) = self.0.as_mut() else {
            return;
        };
        export.canonical_ufvk.zeroize();
        #[cfg(test)]
        record_temporary_ufvk_cleanup(export.canonical_ufvk.is_empty());
    }
}

impl FreshVaultSigningContext {
    #[cfg(test)]
    pub(crate) fn from_material(
        material: VaultMaterial,
        passphrase: Option<&crate::passphrase::NativePassphrase>,
    ) -> Result<Self, VaultError> {
        Self::derive(material, passphrase, None)
    }

    fn derive(
        material: VaultMaterial,
        passphrase: Option<&crate::passphrase::NativePassphrase>,
        authorized: Option<&VaultProcessViewingIdentity>,
    ) -> Result<Self, VaultError> {
        let seed = match passphrase {
            Some(passphrase) => material.seed_with_passphrase(passphrase)?,
            None => material.seed()?,
        };
        let orchard =
            crate::derive_spending_key(material.network, material.account_index, seed.as_slice())
                .map_err(|_| VaultError::DerivationFailed)?;
        let transparent = transparent::keys::AccountPrivKey::from_seed(
            &crate::network_params(material.network),
            seed.as_slice(),
            vizor_vault_core::zip32_account(material.account_index),
        )
        .map(crate::inline_key_slot::InlineKeySlot::new)
        .map_err(|_| VaultError::DerivationFailed)?;
        let export = TemporaryAccountExport::new(material.account_export_from_keys(
            seed.as_slice(),
            orchard.as_ref(),
            transparent.as_ref(),
        )?);
        // A process account is immutable and was decoded and canonicalized at
        // construction. Reuse its public tables only on exact UFVK, network,
        // index, commitment, Bonsai key and seed fingerprint equality. Rebuild
        // the binding from the fresh export and compare it with both snapshots.
        let identity = match authorized {
            Some(view)
                if export
                    .export()
                    .same_account_and_fingerprint(view.signing_account.account_export())
                    && bonsai_public_key(export.export())
                        == bonsai_public_key(view.signing_account.account_export()) =>
            {
                VaultMaterial::bind_identity(export, view.signing_account.clone())
            }
            _ => VaultMaterial::identity_from_export(export)?,
        };
        if orchard::keys::FullViewingKey::from(orchard.as_ref()).to_bytes()
            != identity.binding.orchard_fvk
        {
            return Err(VaultError::DerivationFailed);
        }
        let orchard_sk = Box::new(Zeroizing::new(*orchard.as_ref().to_bytes()));
        // The dependency key is Copy without a zeroizing Drop; its slot erases
        // the derived copy on return and the owned encoding above is retained.
        drop(material);
        Ok(Self {
            identity,
            seed: Some(seed),
            orchard_sk: Some(orchard_sk),
        })
    }

    pub(crate) fn identity(&self) -> &VaultProcessViewingIdentity {
        &self.identity
    }

    pub(crate) fn verify_account(&self, account: &crate::AccountContext) -> bool {
        self.identity.binding.matches_account(account)
    }

    pub(crate) fn verify_transparent_context(&self, context: &TransparentAccountContext) -> bool {
        let binding = &self.identity.binding;
        context.network() == binding.network
            && context.account_index() == binding.account_index
            && context.account_commitment() == binding.account_commitment
            && context.seed_fingerprint() == binding.seed_fingerprint
            && context.serialized_account_pubkey() == binding.transparent_account_pubkey
    }

    pub(crate) fn verify_signing_account(&self, context: &SigningAccountContext) -> bool {
        let base = context.account_export();
        self.verify_account(context.account_context())
            && self.verify_transparent_context(context.transparent_context())
            && bonsai_public_key(base) == self.identity.binding.bonsai_public_key
            && base.network == self.identity.binding.network
            && base.account_index == self.identity.binding.account_index.value()
            && base.account_commitment == self.identity.binding.account_commitment
            && *base.seed_fingerprint.as_bytes() == self.identity.binding.seed_fingerprint
    }

    /// Derives each claimed own Quantum-Safe key from the seed and refuses any claim
    /// it does not own. Runs before signing keys are prepared, while the seed exists.
    pub(crate) fn prove_pq_own_keys<'a>(
        &'a self,
        claims: &'a [vizor_vault_core::bonsai::PqOwnKeyClaim],
    ) -> Result<vizor_vault_core::bonsai::ProvenPqOwnKeys<'a>, vizor_vault_core::bonsai::PqError>
    {
        let seed = self
            .seed
            .as_ref()
            .ok_or(vizor_vault_core::bonsai::PqError::Signing)?;
        vizor_vault_core::bonsai::ProvenPqOwnKeys::prove(
            seed.as_slice(),
            self.identity.pq_account()?,
            claims,
        )
    }

    pub(crate) fn prepare_signing_keys(
        &mut self,
        children: BTreeSet<TransparentChildId>,
        scopes: BTreeSet<SaplingKeyScope>,
    ) -> Result<PreparedOperationSigningKeys, VaultError> {
        let seed = self.seed.as_ref().ok_or(VaultError::SigningFailed)?;
        let transparent_children = if children.is_empty() {
            BTreeMap::new()
        } else {
            let account = transparent::keys::AccountPrivKey::from_seed(
                &crate::network_params(self.identity.binding.network),
                seed.as_slice(),
                vizor_vault_core::zip32_account(self.identity.binding.account_index),
            )
            .map(crate::inline_key_slot::InlineKeySlot::new)
            .map_err(|_| VaultError::DerivationFailed)?;
            let account_pubkey: [u8; 65] = account
                .as_ref()
                .to_account_pubkey()
                .serialize()
                .try_into()
                .map_err(|_| VaultError::DerivationFailed)?;
            if account_pubkey != self.identity.binding.transparent_account_pubkey {
                return Err(VaultError::DerivationFailed);
            }
            let mut transparent_children = BTreeMap::new();
            for child in children {
                let index = transparent::keys::NonHardenedChildIndex::from_index(child.child_index)
                    .ok_or(VaultError::DerivationFailed)?;
                let mut key = account
                    .as_ref()
                    .derive_secret_key(crate::transparent_inputs::key_scope(child.scope), index)
                    .map_err(|_| VaultError::DerivationFailed)?;
                let matches =
                    secp256k1::PublicKey::from_secret_key(&key).serialize() == child.pubkey;
                let bytes = Box::new(Zeroizing::new(key.to_secret_bytes()));
                // SecretKey is Copy without Drop, so erase this copy explicitly.
                key.non_secure_erase();
                if !matches {
                    return Err(VaultError::DerivationFailed);
                }
                transparent_children.insert(child, bytes);
            }
            transparent_children
        };
        let mut sapling = BTreeMap::new();
        if !scopes.is_empty() {
            let external = crate::inline_key_slot::InlineKeySlot::new(
                zcash_keys::keys::sapling::spending_key(
                    seed.as_slice(),
                    crate::coin_type(self.identity.binding.network),
                    vizor_vault_core::zip32_account(self.identity.binding.account_index),
                ),
            );
            if external
                .as_ref()
                .to_diversifiable_full_viewing_key()
                .to_bytes()
                != self.identity.binding.sapling_dfvk
            {
                return Err(VaultError::DerivationFailed);
            }
            for scope in scopes {
                let encoded = match scope {
                    SaplingKeyScope::External => {
                        Box::new(Zeroizing::new(external.as_ref().expsk.to_bytes()))
                    }
                    SaplingKeyScope::Internal => {
                        let internal = crate::inline_key_slot::InlineKeySlot::new(
                            external.as_ref().derive_internal(),
                        );
                        Box::new(Zeroizing::new(internal.as_ref().expsk.to_bytes()))
                    }
                };
                sapling.insert(scope, encoded);
            }
        }
        let orchard_sk = self.orchard_sk.take().ok_or(VaultError::SigningFailed)?;
        self.seed = None;
        let sk = Option::<orchard::keys::SpendingKey>::from(
            orchard::keys::SpendingKey::from_bytes(**orchard_sk),
        )
        .map(crate::inline_key_slot::InlineKeySlot::new)
        .ok_or(VaultError::DerivationFailed)?;
        let ask = Box::new(crate::inline_key_slot::InlineKeySlot::new(
            orchard::keys::SpendAuthorizingKey::from(sk.as_ref()),
        ));
        Ok(PreparedOperationSigningKeys {
            ask,
            transparent_children,
            sapling,
        })
    }
}

impl PreparedOperationSigningKeys {
    pub(crate) fn into_sapling_proof_keys(
        self,
        account: &crate::AccountContext,
    ) -> Result<Vec<vizor_vault_protocol::ScopedSaplingProofKey>, VaultError> {
        let mut keys = Vec::with_capacity(self.sapling.len());
        for (scope, encoded) in &self.sapling {
            let fvk = match scope {
                SaplingKeyScope::External => account.sapling_dfvk().fvk().clone(),
                SaplingKeyScope::Internal => account.sapling_dfvk().to_internal_fvk(),
            };
            keys.push(
                vizor_vault_protocol::ScopedSaplingProofKey::from_parts(
                    scope.wire_scope(),
                    &fvk.vk.ak.to_bytes(),
                    &encoded[32..64],
                )
                .map_err(|_| VaultError::DerivationFailed)?,
            );
        }
        // All members have already signed with these verified scoped keys.
        // Each response entry receives one deliberate bounded copy in a fixed
        // allocation. No scalar-bearing buffer grows; old 96-byte owners drop here.
        Ok(keys)
    }
    pub(crate) fn sapling_expanded_key(
        &self,
        scope: SaplingKeyScope,
    ) -> Result<crate::inline_key_slot::InlineKeySlot<sapling::keys::ExpandedSpendingKey>, VaultError>
    {
        let bytes = self
            .sapling
            .get(&scope)
            .ok_or(VaultError::DerivationFailed)?;
        sapling::keys::ExpandedSpendingKey::from_bytes(bytes.as_slice())
            .map(crate::inline_key_slot::InlineKeySlot::new)
            .map_err(|_| VaultError::DerivationFailed)
    }
    pub(crate) fn authorizing_key(&self) -> &orchard::keys::SpendAuthorizingKey {
        self.ask.as_ref().as_ref()
    }

    pub(crate) fn transparent_secret_key(
        &self,
        child: &TransparentChildId,
    ) -> Result<secp256k1::SecretKey, VaultError> {
        let bytes = self
            .transparent_children
            .get(child)
            .ok_or(VaultError::DerivationFailed)?;
        secp256k1::SecretKey::from_secret_bytes(**bytes.as_ref())
            .map_err(|_| VaultError::DerivationFailed)
    }
}

/// Viewing data is private even though this binding cannot authorize spending.
/// Prepared rounds own a snapshot independently of the process identity.
#[derive(Clone, PartialEq, Eq)]
pub(crate) struct VaultViewingIdentityBinding {
    network: NetworkId,
    account_index: VaultAccountIndex,
    account_commitment: vizor_vault_protocol::AccountCommitment,
    orchard_fvk: [u8; 96],
    bonsai_public_key: Option<[u8; 36]>,
    sapling_dfvk: [u8; 128],
    seed_fingerprint: [u8; 32],
    transparent_account_pubkey: [u8; 65],
}

impl std::fmt::Debug for VaultViewingIdentityBinding {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("VaultViewingIdentityBinding")
            .finish_non_exhaustive()
    }
}

impl Drop for VaultViewingIdentityBinding {
    fn drop(&mut self) {
        self.account_commitment.0.zeroize();
        self.orchard_fvk.zeroize();
        self.bonsai_public_key.zeroize();
        self.sapling_dfvk.zeroize();
        self.seed_fingerprint.zeroize();
        self.transparent_account_pubkey.zeroize();

        #[cfg(test)]
        tests::observe_binding_drop(self);
    }
}

fn bonsai_public_key(export: &AccountExport) -> Option<[u8; 36]> {
    export.shielded_pq_keys.as_ref().map(|keys| keys.public_key)
}

impl VaultViewingIdentityBinding {
    fn matches_account(&self, account: &crate::AccountContext) -> bool {
        account.network() == self.network
            && account.account_index() == self.account_index
            && account.orchard_fvk_bytes() == self.orchard_fvk
            && account.sapling_dfvk().to_bytes() == self.sapling_dfvk
            && account.account_commitment() == self.account_commitment
            && account.transparent_account_pubkey() == self.transparent_account_pubkey
    }
}

impl VaultProcessViewingIdentity {
    /// The public key-0 address prepared with this viewing identity. No seed or
    /// ZIP 333 public-key array is retained. Shielded viewing data is bound separately.
    pub fn prepared_pq_receive_address(&self) -> Option<&str> {
        self.prepared_pq_address.as_deref().map(String::as_str)
    }

    pub fn signing_account(&self) -> &SigningAccountContext {
        &self.signing_account
    }

    /// Reconstructs an explicitly requested disclosure from viewing data only.
    /// No seed or passphrase is retained or re-derived for account connection.
    fn viewing_export(&self) -> Result<AccountExport, VaultError> {
        let binding = &self.binding;
        let canonical = Ufvk::try_from_items(
            Revision::R0,
            vec![
                Uitem::Data(Fvk::Orchard(binding.orchard_fvk)),
                Uitem::Data(Fvk::Sapling(binding.sapling_dfvk)),
                Uitem::Data(Fvk::P2pkh(binding.transparent_account_pubkey)),
            ],
        )
        .map_err(|_| VaultError::DerivationFailed)?
        .encode(&crate::network_params(binding.network).network_type());
        let mut export = AccountExport::new(
            binding.network,
            binding.account_index.value(),
            SeedFingerprint::new(binding.seed_fingerprint),
            canonical,
        )
        .map_err(|_| VaultError::DerivationFailed)?;
        let bound = binding.account_commitment;
        let context = self.signing_account.account_context();
        if export.account_commitment != bound
            || binding.account_index != context.account_index()
            || bound != context.account_commitment()
            || export.network != context.network()
            || export.seed_fingerprint != self.signing_account.account_export().seed_fingerprint
            || binding.bonsai_public_key != bonsai_public_key(self.signing_account.account_export())
        {
            export.canonical_ufvk.zeroize();
            return Err(VaultError::DerivationFailed);
        }
        export.shielded_pq_keys = self
            .signing_account
            .account_export()
            .shielded_pq_keys
            .clone();
        Ok(export)
    }

    pub fn account_export(&self) -> Result<AccountExport, VaultError> {
        self.viewing_export()
    }

    /// Compares every public identity component needed by supported profiles.
    pub fn matches(&self, other: &Self) -> bool {
        self.binding == other.binding
    }

    pub(crate) fn binding(&self) -> &VaultViewingIdentityBinding {
        &self.binding
    }

    /// HWKS requires expiry strictly above a local floor. Until NU9 has
    /// a published height, use NU8. Never trust a tip from the QR.
    pub fn prepare_hwks_request(
        &self,
        request: vizor_vault_protocol::signing_round::SigningRoundRequest,
    ) -> Result<
        crate::native_operation::PreparedHwksRound,
        vizor_vault_core::shielded_pq::KeySwitchError,
    > {
        use vizor_vault_core::shielded_pq::KeySwitchError;
        use zcash_protocol::consensus::NetworkUpgrade;
        let params = crate::network_params(self.binding.network);
        let floor = params
            .activation_height(NetworkUpgrade::Nu9)
            .or_else(|| params.activation_height(NetworkUpgrade::Nu8))
            .ok_or(KeySwitchError::UnsupportedConsensusBranch)?;
        crate::native_operation::PreparedHwksRound::prepare(self, request, floor.into())
    }

    /// Prepares one independent review from the selected process identity.
    /// This grants no signing or publication authority.
    pub fn prepare_signing_request(
        &self,
        policy: vizor_vault_core::spend::SpendPolicy,
        request: vizor_vault_protocol::signing_round::SigningRoundRequest,
        limits: SigningRoundLimits,
    ) -> Result<PreparedSigningRound, SigningRoundPrepareError> {
        crate::native_operation::prepare_signing_request(self, policy, request, limits)
    }
}

#[cfg(test)]
pub(crate) fn process_viewing_identity_from_raw_seed_for_test(
    network: NetworkId,
    seed: &[u8],
) -> Result<VaultProcessViewingIdentity, VaultError> {
    VaultMaterial::from_entropy(Box::new(Zeroizing::new([0; 32])), network)
        .process_viewing_identity_from_seed(seed)
}

impl VaultDraft {
    /// Creates new custody. Setup always uses the canonical Mainnet record;
    /// Testnet material comes only from `VerifiedVaultCustody::derive_network_material`.
    pub fn generate() -> Result<Self, VaultError> {
        Self::generate_in(NetworkId::Mainnet)
    }

    /// Synthetic fixtures only: product setup cannot choose another network.
    #[cfg(any(test, feature = "test-authorization"))]
    pub fn generate_for_network(network: NetworkId) -> Result<Self, VaultError> {
        Self::generate_in(network)
    }

    fn generate_in(network: NetworkId) -> Result<Self, VaultError> {
        let mut entropy = Box::new(Zeroizing::new([0; 32]));
        getrandom::fill(entropy.as_mut().as_mut()).map_err(|_| VaultError::EntropyUnavailable)?;
        Self::new(
            VaultMaterial::from_entropy(entropy, network),
            VaultDraftOrigin::Created,
        )
    }

    /// Restores custody into the canonical Mainnet record. Word indices avoid
    /// building an immutable full-phrase string in an IME.
    pub fn restore(words: &[u16]) -> Result<Self, VaultError> {
        Self::restore_in(words, NetworkId::Mainnet)
    }

    /// Synthetic fixtures only: product restoration cannot choose another network.
    #[cfg(any(test, feature = "test-authorization"))]
    pub fn restore_for_network(words: &[u16], network: NetworkId) -> Result<Self, VaultError> {
        Self::restore_in(words, network)
    }

    fn restore_in(words: &[u16], network: NetworkId) -> Result<Self, VaultError> {
        if words.len() != WORD_COUNT || words.iter().any(|word| *word >= 2048) {
            return Err(VaultError::InvalidWords);
        }
        // Decode the first 256 bits; the final 8 bits are the BIP39 checksum.
        let mut entropy = Box::new(Zeroizing::new([0; 32]));
        for (index, word) in words.iter().enumerate() {
            for bit in 0..11 {
                let offset = index * 11 + bit;
                if offset < 256 {
                    entropy[offset / 8] |= (((word >> (10 - bit)) & 1) as u8) << (7 - offset % 8);
                }
            }
        }
        let checksum = Zeroizing::new(<[u8; 32]>::from(Sha256::digest(entropy.as_slice())));
        if (words[23] & 0xff) as u8 != checksum[0] {
            return Err(VaultError::InvalidWords);
        }
        Self::new(
            VaultMaterial::from_entropy(entropy, network),
            VaultDraftOrigin::Restored,
        )
    }

    #[cfg(test)]
    pub(crate) fn from_entropy_for_network(
        mut entropy: Zeroizing<[u8; 32]>,
        network: NetworkId,
    ) -> Result<Self, VaultError> {
        let owned = Box::new(Zeroizing::new(*entropy));
        // Erase the consumed argument in place before constructing the owner.
        // All subsequent draft/material transfers move only this allocation.
        entropy.zeroize();
        Self::new(
            VaultMaterial::from_entropy(owned, network),
            VaultDraftOrigin::Created,
        )
    }

    fn new(material: VaultMaterial, origin: VaultDraftOrigin) -> Result<Self, VaultError> {
        Ok(Self {
            material,
            origin,
            quiz: BackupQuiz::default(),
        })
    }

    pub fn word_indices(&self) -> Result<Zeroizing<[u16; WORD_COUNT]>, VaultError> {
        self.material.word_indices()
    }

    pub fn begin_backup_quiz(&mut self) -> Result<BackupQuizSnapshot, VaultError> {
        self.validate_quiz_origin()?;
        let words = self.material.word_indices()?;
        self.quiz.begin(&words, Self::quiz_random_sample)
    }

    pub fn return_to_backup_words(&mut self) -> Result<(), VaultError> {
        self.validate_quiz_origin()?;
        self.quiz.return_to_words()
    }

    pub fn choose_backup_word(
        &mut self,
        generation: u64,
        position: u8,
    ) -> Result<BackupQuizSnapshot, VaultError> {
        self.validate_quiz_origin()?;
        let words = self.material.word_indices()?;
        self.quiz
            .choose(&words, generation, position, Self::quiz_random_sample)
    }

    /// Synthetic memory observers only: address and length of the live boxed
    /// backup distractor bank. The draft must stay alive while the region is read.
    #[cfg(any(test, feature = "test-authorization"))]
    pub fn backup_quiz_bank_region_for_test(&self) -> (*const u8, usize) {
        self.quiz.bank_region_for_test()
    }

    pub fn backup_quiz_verified(&self) -> bool {
        self.origin == VaultDraftOrigin::Created && self.quiz.verified()
    }

    pub fn resume_backup_quiz(
        &mut self,
        generation: u64,
    ) -> Result<BackupQuizSnapshot, VaultError> {
        self.validate_quiz_origin()?;
        let words = self.material.word_indices()?;
        self.quiz
            .resume(&words, generation, Self::quiz_random_sample)
    }

    pub fn complete_backup_quiz(self) -> Result<VaultMaterial, VaultError> {
        if !self.backup_quiz_verified() {
            return Err(VaultError::InvalidConfirmation);
        }
        Ok(self.material)
    }

    pub fn prepare_quiz_confirmed_storage(&self) -> Result<VaultMaterial, VaultError> {
        self.validate_quiz_origin()?;
        if !self.quiz.verified() {
            return Err(VaultError::InvalidConfirmation);
        }
        Ok(self.copy_storage_material())
    }

    fn validate_quiz_origin(&self) -> Result<(), VaultError> {
        if self.origin != VaultDraftOrigin::Created {
            return Err(VaultError::InvalidDraftProvenance);
        }
        Ok(())
    }

    fn quiz_random_sample() -> Result<u16, VaultError> {
        let mut bytes = Zeroizing::new(QuizRandomBytes::default());
        Self::fill_quiz_random(&mut bytes[..])?;
        Ok(u16::from_be_bytes([bytes[0], bytes[1]]))
    }

    fn fill_quiz_random(bytes: &mut [u8]) -> Result<(), VaultError> {
        #[cfg(test)]
        if let Some(result) = crate::zeroize_probe::fill_quiz(bytes) {
            return result;
        }
        getrandom::fill(bytes).map_err(|_| VaultError::EntropyUnavailable)
    }

    pub fn prepare_restored_storage(&self) -> Result<VaultMaterial, VaultError> {
        if self.origin != VaultDraftOrigin::Restored {
            return Err(VaultError::InvalidDraftProvenance);
        }
        Ok(self.copy_storage_material())
    }

    fn copy_storage_material(&self) -> VaultMaterial {
        let mut entropy = Box::new(Zeroizing::new([0; 32]));
        entropy.copy_from_slice(self.material.entropy.as_slice());
        VaultMaterial {
            entropy,
            network: self.material.network,
            account_index: self.material.account_index,
        }
    }

    pub fn complete_restore(self) -> Result<VaultMaterial, VaultError> {
        if self.origin != VaultDraftOrigin::Restored {
            return Err(VaultError::InvalidDraftProvenance);
        }
        Ok(self.material)
    }
}

impl VaultMaterial {
    fn from_entropy(entropy: Box<Zeroizing<[u8; 32]>>, network: NetworkId) -> Self {
        Self {
            entropy,
            network,
            account_index: VaultAccountIndex::SELECTED,
        }
    }

    pub(crate) fn into_multi_wallet_entropy(self) -> Box<Zeroizing<[u8; 32]>> {
        self.entropy
    }

    pub(crate) fn from_multi_wallet_entropy(
        entropy: Box<Zeroizing<[u8; 32]>>,
        network: NetworkId,
    ) -> Self {
        Self::from_entropy(entropy, network)
    }

    pub const fn network(&self) -> NetworkId {
        self.network
    }

    fn mnemonic(&self) -> Result<Mnemonic, VaultError> {
        // The pinned dependency clears its owned word indices on Drop.
        Mnemonic::from_entropy(self.entropy.as_slice()).map_err(|_| VaultError::DerivationFailed)
    }

    fn seed(&self) -> Result<Box<Zeroizing<[u8; 64]>>, VaultError> {
        self.seed_with_normalized_passphrase("")
    }

    fn seed_with_normalized_passphrase(
        &self,
        normalized_passphrase: &str,
    ) -> Result<Box<Zeroizing<[u8; 64]>>, VaultError> {
        #[cfg(any(test, feature = "test-authorization"))]
        SEED_DERIVATIONS.with(|count| count.set(count.get() + 1));
        Ok(Box::new(Zeroizing::new(
            self.mnemonic()?.to_seed_normalized(normalized_passphrase),
        )))
    }

    fn seed_with_passphrase(
        &self,
        passphrase: &crate::passphrase::NativePassphrase,
    ) -> Result<Box<Zeroizing<[u8; 64]>>, VaultError> {
        self.seed_with_normalized_passphrase(passphrase.normalized())
    }

    /// Consume the operation before deriving any key. Only the protected
    /// material and selected native passphrase can supply this seed.
    pub fn finish_hwks_authorized<G>(
        self,
        operation: NativeSigningRoundOperation<crate::native_operation::PreparedHwksRound>,
        lease: &[u8; 32],
        passphrase: Option<&crate::passphrase::NativePassphrase>,
        authorized: &VaultProcessViewingIdentity,
        enter_key_switch: impl FnOnce() -> G,
    ) -> Result<CompletedSigningRound, VaultSigningRoundFinishError> {
        use VaultSigningRoundFinishError::{Material, Round};
        if !operation.matches_lease(lease) {
            return Err(Round(SigningRoundFinishError::LeaseMismatch));
        }
        if authorized.binding.network != self.network {
            return Err(Round(SigningRoundFinishError::IdentityMismatch));
        }
        let seed = match passphrase {
            Some(value) => self.seed_with_passphrase(value),
            None => self.seed(),
        }
        .map_err(Material)?;
        let export = self
            .account_export_from_seed(seed.as_slice())
            .map_err(Material)?;
        let fresh =
            Self::identity_from_export(TemporaryAccountExport::new(export)).map_err(Material)?;
        if !authorized.matches(&fresh) {
            return Err(Round(SigningRoundFinishError::IdentityMismatch));
        }
        let account = vizor_vault_core::shielded_pq::Account::derive(
            self.network.into(),
            self.account_index.value(),
            seed.as_slice(),
        )
        .map_err(|_| Round(SigningRoundFinishError::IdentityMismatch))?;
        drop(seed);
        drop(self);
        operation
            .finish_hwks(&fresh, account, enter_key_switch)
            .map_err(Round)
    }

    pub fn word_indices(&self) -> Result<Zeroizing<[u16; WORD_COUNT]>, VaultError> {
        let mnemonic = self.mnemonic()?;
        let mut words = Zeroizing::new([0; WORD_COUNT]);
        for (target, index) in words.iter_mut().zip(mnemonic.word_indices()) {
            *target = index as u16;
        }
        Ok(words)
    }

    fn account_export_from_seed(&self, seed: &[u8]) -> Result<AccountExport, VaultError> {
        let key = crate::derive_spending_key(self.network, self.account_index, seed)
            .map_err(|_| VaultError::DerivationFailed)?;
        let transparent = transparent::keys::AccountPrivKey::from_seed(
            &crate::network_params(self.network),
            seed,
            vizor_vault_core::zip32_account(self.account_index),
        )
        .map(crate::inline_key_slot::InlineKeySlot::new)
        .map_err(|_| VaultError::DerivationFailed)?;
        self.account_export_from_keys(seed, key.as_ref(), transparent.as_ref())
    }

    fn disclosure_export(
        &self,
        seed: &[u8],
        shielded: PreparedShieldedKeys,
        sapling: [u8; 128],
        transparent: &transparent::keys::AccountPrivKey,
    ) -> Result<AccountExport, VaultError> {
        let mut export =
            self.export_viewing_keys(seed, *shielded.orchard_fvk(), sapling, transparent)?;
        shielded
            .bind(seed, transparent, &mut export)
            .map_err(|_| VaultError::DerivationFailed)?;
        Ok(export)
    }

    /// Preserves the unchanged protected-record integrity commitment. This
    /// record-local value is never the protocol-v1 account identity, which is
    /// the canonical Orchard + Sapling + transparent export.
    fn custody_record_export_from_seed(&self, seed: &[u8]) -> Result<AccountExport, VaultError> {
        let key = crate::derive_spending_key(self.network, self.account_index, seed)
            .map_err(|_| VaultError::DerivationFailed)?;
        let params = crate::network_params(self.network);
        let ufvk = Ufvk::try_from_items(
            Revision::R0,
            vec![Uitem::Data(Fvk::Orchard(
                FullViewingKey::from(key.as_ref()).to_bytes(),
            ))],
        )
        .map_err(|_| VaultError::DerivationFailed)?
        .encode(&params.network_type());
        let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(seed)
            .ok_or(VaultError::DerivationFailed)?;
        AccountExport::new(
            self.network,
            self.account_index.value(),
            SeedFingerprint::new(fingerprint.to_bytes()),
            ufvk,
        )
        .map_err(|_| VaultError::DerivationFailed)
    }

    fn custody_record_export(&self) -> Result<AccountExport, VaultError> {
        let seed = self.seed()?;
        self.custody_record_export_from_seed(seed.as_slice())
    }

    fn account_export_from_keys(
        &self,
        seed: &[u8],
        key: &orchard::keys::SpendingKey,
        transparent: &transparent::keys::AccountPrivKey,
    ) -> Result<AccountExport, VaultError> {
        let sapling = crate::derive_sapling_dfvk(self.network, self.account_index, seed)
            .map_err(|_| VaultError::DerivationFailed)?;
        // Fresh signing and initial review must recognize the same receiving keys.
        self.disclosure_export(
            seed,
            PreparedShieldedKeys::derive(key),
            sapling.to_bytes(),
            transparent,
        )
    }

    fn export_viewing_keys(
        &self,
        seed: &[u8],
        orchard: [u8; 96],
        sapling: [u8; 128],
        transparent: &transparent::keys::AccountPrivKey,
    ) -> Result<AccountExport, VaultError> {
        let params = crate::network_params(self.network);
        let transparent_account_pubkey: [u8; 65] = transparent
            .to_account_pubkey()
            .serialize()
            .try_into()
            .map_err(|_| VaultError::DerivationFailed)?;
        let ufvk = Ufvk::try_from_items(
            Revision::R0,
            vec![
                Uitem::Data(Fvk::Orchard(orchard)),
                Uitem::Data(Fvk::Sapling(sapling)),
                Uitem::Data(Fvk::P2pkh(transparent_account_pubkey)),
            ],
        )
        .map_err(|_| VaultError::DerivationFailed)?
        .encode(&params.network_type());
        let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(seed)
            .ok_or(VaultError::DerivationFailed)?;
        AccountExport::new(
            self.network,
            self.account_index.value(),
            SeedFingerprint::new(fingerprint.to_bytes()),
            ufvk,
        )
        .map_err(|_| VaultError::DerivationFailed)
    }

    /// Export is private wallet data and requires an explicit native reveal.
    pub fn account_export(&self) -> Result<AccountExport, VaultError> {
        let seed = self.seed()?;
        self.account_export_from_seed(seed.as_slice())
    }

    pub fn account_export_with_passphrase(
        &self,
        passphrase: &crate::passphrase::NativePassphrase,
    ) -> Result<AccountExport, VaultError> {
        let seed = self.seed_with_passphrase(passphrase)?;
        self.account_export_from_seed(seed.as_slice())
    }

    /// Derives the complete viewing-only identity used for this process from
    /// authenticated custody material. All views come from the same
    /// short-lived seed before the seed is dropped.
    pub fn process_viewing_identity(&self) -> Result<VaultProcessViewingIdentity, VaultError> {
        let seed = self.seed()?;
        Self::identity_from_export(TemporaryAccountExport::new(
            self.account_export_from_seed(seed.as_slice())?,
        ))
    }

    pub fn process_viewing_identity_with_passphrase(
        &self,
        passphrase: &crate::passphrase::NativePassphrase,
    ) -> Result<VaultProcessViewingIdentity, VaultError> {
        let seed = self.seed_with_passphrase(passphrase)?;
        Self::identity_from_export(TemporaryAccountExport::new(
            self.account_export_from_seed(seed.as_slice())?,
        ))
    }

    /// Consumes authenticated custody material before the derived viewing
    /// identity can be staged or published by a process owner.
    pub fn into_process_viewing_identity_with_passphrase(
        self,
        passphrase: &crate::passphrase::NativePassphrase,
    ) -> Result<VaultProcessViewingIdentity, VaultError> {
        let seed = self.seed_with_passphrase(passphrase)?;
        let identity = self.prepared_viewing_identity_from_seed(seed.as_slice());
        drop(seed);
        drop(self);
        identity
    }

    fn process_viewing_identity_from_seed(
        &self,
        seed: &[u8],
    ) -> Result<VaultProcessViewingIdentity, VaultError> {
        let orchard = crate::derive_spending_key(self.network, self.account_index, seed)
            .map_err(|_| VaultError::DerivationFailed)?;
        let transparent = transparent::keys::AccountPrivKey::from_seed(
            &crate::network_params(self.network),
            seed,
            vizor_vault_core::zip32_account(self.account_index),
        )
        .map(crate::inline_key_slot::InlineKeySlot::new)
        .map_err(|_| VaultError::DerivationFailed)?;
        self.process_viewing_identity_from_seed_and_keys(
            seed,
            orchard.as_ref(),
            transparent.as_ref(),
        )
    }

    fn process_viewing_identity_from_seed_and_keys(
        &self,
        seed: &[u8],
        orchard: &orchard::keys::SpendingKey,
        transparent: &transparent::keys::AccountPrivKey,
    ) -> Result<VaultProcessViewingIdentity, VaultError> {
        let export = TemporaryAccountExport::new(self.account_export_from_keys(
            seed,
            orchard,
            transparent,
        )?);
        Self::identity_from_export(export)
    }

    fn identity_from_export(
        export: TemporaryAccountExport,
    ) -> Result<VaultProcessViewingIdentity, VaultError> {
        let signing_account = SigningAccountContext::from_account_export(export.export())
            .map_err(|_| VaultError::DerivationFailed)?;
        Ok(Self::bind_identity(export, signing_account))
    }

    fn bind_identity(
        export: TemporaryAccountExport,
        signing_account: SigningAccountContext,
    ) -> VaultProcessViewingIdentity {
        let account = signing_account.account_context();
        let transparent_account_pubkey = account.transparent_account_pubkey();
        let exported = export.export();
        let binding = VaultViewingIdentityBinding {
            network: exported.network,
            account_index: account.account_index(),
            account_commitment: exported.account_commitment,
            orchard_fvk: account.orchard_fvk_bytes(),
            bonsai_public_key: bonsai_public_key(exported),
            sapling_dfvk: account.sapling_dfvk().to_bytes(),
            seed_fingerprint: *exported.seed_fingerprint.as_bytes(),
            transparent_account_pubkey,
        };
        VaultProcessViewingIdentity {
            signing_account,
            binding,
            prepared_pq_address: None,
        }
    }

    pub fn into_process_viewing_identity(self) -> Result<VaultProcessViewingIdentity, VaultError> {
        let seed = self.seed()?;
        let identity = self.prepared_viewing_identity_from_seed(seed.as_slice());
        drop(seed);
        drop(self);
        identity
    }

    fn prepared_viewing_identity_from_seed(
        &self,
        seed: &[u8],
    ) -> Result<VaultProcessViewingIdentity, VaultError> {
        let network = self.network;
        let index = self.account_index;
        let derive_orchard = &|| {
            let sk = crate::derive_spending_key(network, index, seed)
                .map_err(|_| VaultError::DerivationFailed)?;
            Ok::<_, VaultError>(PreparedShieldedKeys::derive(sk.as_ref()))
        };
        let derive_pq = &|| vizor_vault_core::bonsai::prepare_receive_address(seed, network, index);
        // Only borrow the seed. Private keys stay in their deriving thread's
        // erasing slots and every worker joins before the caller drops the seed.
        std::thread::scope(|scope| {
            let orchard = vizor_vault_core::worker_budget::try_acquire().and_then(|permit| {
                std::thread::Builder::new()
                    .spawn_scoped(scope, move || {
                        let _permit = permit;
                        derive_orchard()
                    })
                    .ok()
            });
            let pq = vizor_vault_core::worker_budget::try_acquire().and_then(|permit| {
                std::thread::Builder::new()
                    .spawn_scoped(scope, move || {
                        let _permit = permit;
                        derive_pq()
                    })
                    .ok()
            });
            let transparent = transparent::keys::AccountPrivKey::from_seed(
                &crate::network_params(network),
                seed,
                vizor_vault_core::zip32_account(index),
            )
            .map(crate::inline_key_slot::InlineKeySlot::new)
            .map_err(|_| VaultError::DerivationFailed)?;
            let sapling = crate::derive_sapling_dfvk(network, index, seed)
                .map_err(|_| VaultError::DerivationFailed)?;
            let orchard = match orchard {
                Some(handle) => handle.join().map_err(|_| VaultError::DerivationFailed)??,
                None => derive_orchard()?,
            };
            let export = TemporaryAccountExport::new(self.disclosure_export(
                seed,
                orchard,
                sapling.to_bytes(),
                transparent.as_ref(),
            )?);
            drop(transparent);
            let mut identity = Self::identity_from_export(export)?;
            let account = identity
                .pq_account()
                .map_err(|_| VaultError::DerivationFailed)?;
            let pq_address = match pq {
                Some(handle) => handle.join().map_err(|_| VaultError::DerivationFailed)?,
                None => derive_pq(),
            };
            identity.prepared_pq_address = Some(
                pq_address
                    .and_then(|address| address.bind(&account))
                    .map_err(|_| VaultError::DerivationFailed)?,
            );
            Ok(identity)
        })
    }

    /// Consumes authenticated material into a local viewing context. This grants
    /// no signing authority and does not return account bytes to a platform UI.
    pub fn into_review_context(self) -> Result<crate::AccountContext, VaultError> {
        let export = self.account_export()?;
        crate::AccountContext::from_account_export(&export)
            .map_err(|_| VaultError::DerivationFailed)
    }

    /// Consumes authenticated material into the semantic signing account used
    /// by every protocol-v1 review and signing path.
    pub fn into_signing_account_context(self) -> Result<SigningAccountContext, VaultError> {
        let seed = self.seed()?;
        let export = self.account_export_from_seed(seed.as_slice())?;
        SigningAccountContext::from_account_export(&export)
            .map_err(|_| VaultError::DerivationFailed)
    }

    /// Canonical plaintext for one authenticated, atomic platform record.
    pub fn protected_payload(&self) -> Result<Zeroizing<[u8; PAYLOAD_BYTES]>, VaultError> {
        let mut payload = Zeroizing::new([0; PAYLOAD_BYTES]);
        payload[..8].copy_from_slice(MAGIC);
        payload[8..10].copy_from_slice(&VERSION.to_be_bytes());
        payload[10] = self.network as u8;
        payload[11..15].copy_from_slice(&self.account_index.value().to_be_bytes());
        payload[15] = CONFIRMED;
        payload[16..48].copy_from_slice(self.entropy.as_slice());
        let account = TemporaryAccountExport::new(self.custody_record_export()?);
        payload[48..].copy_from_slice(account.export().account_commitment.as_bytes());
        Ok(payload)
    }

    /// Call only after protected retrieval; this is not an authentication API.
    pub fn from_protected_payload(payload: &[u8]) -> Result<Self, VaultError> {
        if payload.len() != PAYLOAD_BYTES
            || &payload[..8] != MAGIC
            || payload[8..10] != VERSION.to_be_bytes()
            || payload[11..15] != VaultAccountIndex::SELECTED.value().to_be_bytes()
            || payload[15] != CONFIRMED
        {
            return Err(VaultError::InvalidPayload);
        }
        let network = NetworkId::try_from(payload[10]).map_err(|_| VaultError::InvalidPayload)?;
        let mut entropy = Box::new(Zeroizing::new([0; 32]));
        entropy.copy_from_slice(&payload[16..48]);
        let material = Self::from_entropy(entropy, network);
        let account = TemporaryAccountExport::new(material.custody_record_export()?);
        if account.export().account_commitment.as_bytes() != &payload[48..] {
            return Err(VaultError::InvalidPayload);
        }
        Ok(material)
    }

    /// Low-level network-bound material decoder for core/fixture consumers. Native
    /// product custody uses `VerifiedVaultCustody` instead. The record is first
    /// validated under its own encoded network and commitment, so a corrupt
    /// record is `InvalidPayload`; a valid record for another network is
    /// `NetworkMismatch` and is never re-derived for `network`.
    /// Call only after protected retrieval; this is not an authentication API.
    pub fn from_protected_payload_for_network(
        payload: &[u8],
        network: NetworkId,
    ) -> Result<Self, VaultError> {
        let material = Self::from_protected_payload(payload)?;
        if material.network != network {
            return Err(VaultError::NetworkMismatch);
        }
        Ok(material)
    }

    /// Synthetic fixtures only: completes an approved round without a current
    /// native authorization claim. Product callers use
    /// [`Self::finish_signing_round_authorized`] after fresh protected retrieval.
    #[cfg(any(test, feature = "test-authorization"))]
    pub fn finish_signing_round(
        self,
        operation: NativeSigningRoundOperation,
        lease: &[u8; 32],
    ) -> Result<CompletedSigningRound, VaultSigningRoundFinishError> {
        self.finish_signing_round_inner(operation, lease, None, None)
    }

    /// Completes a round only when the freshly derived identity still matches
    /// the caller's current native authorization claim.
    pub fn finish_signing_round_authorized(
        self,
        operation: NativeSigningRoundOperation,
        lease: &[u8; 32],
        authorized_identity: &VaultProcessViewingIdentity,
    ) -> Result<CompletedSigningRound, VaultSigningRoundFinishError> {
        self.finish_signing_round_inner(operation, lease, None, Some(authorized_identity))
    }

    fn finish_signing_round_inner(
        self,
        operation: NativeSigningRoundOperation,
        lease: &[u8; 32],
        passphrase: Option<&crate::passphrase::NativePassphrase>,
        authorized_identity: Option<&VaultProcessViewingIdentity>,
    ) -> Result<CompletedSigningRound, VaultSigningRoundFinishError> {
        if !operation.matches_lease(lease) {
            return Err(VaultSigningRoundFinishError::Round(
                SigningRoundFinishError::LeaseMismatch,
            ));
        }
        operation.finish_with_context(authorized_identity, || {
            let context = FreshVaultSigningContext::derive(self, passphrase, authorized_identity)
                .map_err(VaultSigningRoundFinishError::Material)?;
            if authorized_identity.is_some_and(|identity| !identity.matches(context.identity())) {
                return Err(VaultSigningRoundFinishError::Round(
                    SigningRoundFinishError::IdentityMismatch,
                ));
            }
            Ok(context)
        })
    }

    /// Synthetic fixture passphrase variant of [`Self::finish_signing_round`].
    #[cfg(any(test, feature = "test-authorization"))]
    pub fn finish_signing_round_with_passphrase(
        self,
        operation: NativeSigningRoundOperation,
        lease: &[u8; 32],
        passphrase: &crate::passphrase::NativePassphrase,
    ) -> Result<CompletedSigningRound, VaultSigningRoundFinishError> {
        self.finish_signing_round_inner(operation, lease, Some(passphrase), None)
    }

    /// Passphrase variant of [`Self::finish_signing_round_authorized`].
    pub fn finish_signing_round_with_passphrase_authorized(
        self,
        operation: NativeSigningRoundOperation,
        lease: &[u8; 32],
        passphrase: &crate::passphrase::NativePassphrase,
        authorized_identity: &VaultProcessViewingIdentity,
    ) -> Result<CompletedSigningRound, VaultSigningRoundFinishError> {
        self.finish_signing_round_inner(
            operation,
            lease,
            Some(passphrase),
            Some(authorized_identity),
        )
    }
}

/// Static public dictionary, not a phrase supplied by a user or vault.
pub fn english_word(index: u16) -> Option<&'static str> {
    Language::English.word_list().get(index as usize).copied()
}

#[cfg(test)]
mod tests;
