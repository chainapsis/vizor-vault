//! Native-only recovery material for the account-zero custody profile.
//!
//! Payloads are plaintext until a platform adapter protects them. They must
//! never be serialized through Dart, logged, or stored without authentication.

use std::collections::{BTreeMap, BTreeSet};

use bip39::{Language, Mnemonic};
use sha2::{Digest as _, Sha256};
use subtle::ConstantTimeEq;
use vault_protocol::{AccountExport, IndependentBatchResponse, SeedFingerprint, SigningResponse};
use zcash_address::unified::{Encoding, Fvk, Ufvk};
use zcash_protocol::consensus::Parameters as _;
use zeroize::{Zeroize, Zeroizing};

use crate::{
    FullViewingKey, NetworkId,
    native_operation::{
        CompletedSigningRound, ComputedSigningPrefix, NativeIndependentBatchOperation,
        NativeOperation, NativeSigningRoundLimits, NativeSigningRoundOperation,
        NativeSpendOperation, PreparedSigningRound, SigningRoundFinishError,
        SigningRoundPrepareError,
    },
    signing_account::SigningAccountContext,
    spend_v2::SaplingKeyScope,
    transparent_inputs::{TransparentAccountContext, TransparentChildId},
};

mod backup_quiz;
use backup_quiz::BackupQuiz;
pub use backup_quiz::{BACKUP_QUIZ_OPTIONS, BackupQuizOutcome, BackupQuizSnapshot};

pub const WORD_COUNT: usize = 24;
pub const CONFIRMATION_COUNT: usize = 3;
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
pub enum VaultAddressError {
    InvalidAddress,
    UnsupportedReceiverSet,
    NotOwned,
    DerivationFailed,
}

#[derive(Debug, PartialEq, Eq)]
pub enum VaultSigningRoundFinishError {
    Material(VaultError),
    Round(SigningRoundFinishError),
}

/// Owns a phrase only while a native backup-confirmation screen is active.
pub struct VaultDraft {
    material: VaultMaterial,
    positions: [u8; CONFIRMATION_COUNT],
    origin: VaultDraftOrigin,
    confirmation_attempts: u8,
    confirmation_verified: bool,
    quiz: BackupQuiz,
}

/// Bounded facts only; no expected word or failed-position information.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BackupConfirmation {
    Matched { attempts_remaining: u8 },
    Mismatch { attempts_remaining: u8 },
    Exhausted,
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
            || payload[11..15] != [0; 4]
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
        VaultMaterial {
            entropy: self.entropy,
            network,
        }
    }
}

/// Process-lived public identity derived coherently from one authenticated
/// vault record. It contains viewing data only, has no serialization traits,
/// and reconstructs public account data only for an explicit native disclosure.
pub struct VaultProcessViewingIdentity {
    signing_account: SigningAccountContext,
    binding: VaultViewingIdentityBinding,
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

/// Operation-local prepared keys. Only byte encodings owned by this crate are
/// retained; dependency key objects are reconstructed at the signing boundary.
pub(crate) struct PreparedOperationSigningKeys {
    orchard_sk: Box<Zeroizing<[u8; 32]>>,
    transparent_children: BTreeMap<TransparentChildId, Box<Zeroizing<[u8; 32]>>>,
    sapling: BTreeMap<SaplingKeyScope, Box<Zeroizing<[u8; 96]>>>,
}

#[cfg(all(test, feature = "native-vault"))]
thread_local! {
    static TEMPORARY_UFVK_CLEANUP: std::cell::Cell<(usize, usize)> = const {
        std::cell::Cell::new((0, 0))
    };
}

#[cfg(all(test, feature = "native-vault"))]
fn reset_temporary_ufvk_cleanup() {
    TEMPORARY_UFVK_CLEANUP.with(|cleanup| cleanup.set((0, 0)));
}

#[cfg(all(test, feature = "native-vault"))]
fn record_temporary_ufvk_cleanup(cleared: bool) {
    TEMPORARY_UFVK_CLEANUP.with(|cleanup| {
        let (drops, bad) = cleanup.get();
        cleanup.set((drops + 1, bad + usize::from(!cleared)));
    });
}

#[cfg(all(test, feature = "native-vault"))]
fn temporary_ufvk_cleanup() -> (usize, usize) {
    TEMPORARY_UFVK_CLEANUP.with(std::cell::Cell::get)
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
        #[cfg(all(test, feature = "native-vault"))]
        record_temporary_ufvk_cleanup(export.canonical_ufvk.is_empty());
    }
}

impl FreshVaultSigningContext {
    pub(crate) fn from_material(
        material: VaultMaterial,
        passphrase: Option<&crate::passphrase::NativePassphrase>,
    ) -> Result<Self, VaultError> {
        let seed = match passphrase {
            Some(passphrase) => material.seed_with_passphrase(passphrase)?,
            None => material.seed()?,
        };
        let orchard = crate::derive_spending_key(material.network, seed.as_slice())
            .map_err(|_| VaultError::DerivationFailed)?;
        let transparent = transparent::keys::AccountPrivKey::from_seed(
            &crate::network_params(material.network),
            seed.as_slice(),
            zip32::AccountId::ZERO,
        )
        .map_err(|_| VaultError::DerivationFailed)?;
        let identity = material.process_viewing_identity_from_seed_and_keys(
            seed.as_slice(),
            &orchard,
            &transparent,
        )?;
        if orchard::keys::FullViewingKey::from(&orchard).to_bytes() != identity.binding.orchard_fvk
        {
            return Err(VaultError::DerivationFailed);
        }
        let orchard_sk = Box::new(Zeroizing::new(*orchard.to_bytes()));
        // The dependency key is Copy and has no zeroizing Drop. Only the owned
        // byte encoding above is within this crate's enforceable erase boundary.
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
        let binding = &self.identity.binding;
        account.network() == binding.network
            && account.orchard_fvk_bytes() == binding.orchard_fvk
            && account.sapling_dfvk().to_bytes() == binding.sapling_dfvk
            && account.account_commitment() == binding.account_commitment
            && account.transparent_account_pubkey() == binding.transparent_account_pubkey
    }

    pub(crate) fn verify_transparent_context(&self, context: &TransparentAccountContext) -> bool {
        let binding = &self.identity.binding;
        context.network() == binding.network
            && context.account_commitment() == binding.account_commitment
            && context.seed_fingerprint() == binding.seed_fingerprint
            && context.serialized_account_pubkey() == binding.transparent_account_pubkey
    }

    pub(crate) fn verify_signing_account(&self, context: &SigningAccountContext) -> bool {
        let base = context.account_export();
        self.verify_account(context.account_context())
            && self.verify_transparent_context(context.transparent_context())
            && base.network == self.identity.binding.network
            && base.account_index == self.identity.binding.account_index
            && base.account_commitment == self.identity.binding.account_commitment
            && *base.seed_fingerprint.as_bytes() == self.identity.binding.seed_fingerprint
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
                zip32::AccountId::ZERO,
            )
            .map_err(|_| VaultError::DerivationFailed)?;
            let account_pubkey: [u8; 65] = account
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
                    .derive_secret_key(child.scope.key_scope(), index)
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
            let external = zcash_keys::keys::sapling::spending_key(
                seed.as_slice(),
                crate::coin_type(self.identity.binding.network),
                zip32::AccountId::ZERO,
            );
            if external.to_diversifiable_full_viewing_key().to_bytes()
                != self.identity.binding.sapling_dfvk
            {
                return Err(VaultError::DerivationFailed);
            }
            for scope in scopes {
                let encoded = match scope {
                    SaplingKeyScope::External => {
                        Box::new(Zeroizing::new(external.expsk.to_bytes()))
                    }
                    SaplingKeyScope::Internal => {
                        Box::new(Zeroizing::new(external.derive_internal().expsk.to_bytes()))
                    }
                };
                sapling.insert(scope, encoded);
            }
            // Dependency key objects have no zeroizing Drop. The fixed-size
            // encoded owners above are our enforceable cleanup boundary.
        }
        let orchard_sk = self.orchard_sk.take().ok_or(VaultError::SigningFailed)?;
        self.seed = None;
        Ok(PreparedOperationSigningKeys {
            orchard_sk,
            transparent_children,
            sapling,
        })
    }
}

impl PreparedOperationSigningKeys {
    pub(crate) fn into_sapling_proof_keys(
        self,
        account: &crate::AccountContext,
    ) -> Result<Vec<vault_protocol::ScopedSaplingProofKey>, VaultError> {
        let mut keys = Vec::with_capacity(self.sapling.len());
        for (scope, encoded) in &self.sapling {
            let fvk = match scope {
                SaplingKeyScope::External => account.sapling_dfvk().fvk().clone(),
                SaplingKeyScope::Internal => account.sapling_dfvk().to_internal_fvk(),
            };
            keys.push(
                vault_protocol::ScopedSaplingProofKey::from_parts(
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
    ) -> Result<sapling::keys::ExpandedSpendingKey, VaultError> {
        let bytes = self
            .sapling
            .get(&scope)
            .ok_or(VaultError::DerivationFailed)?;
        sapling::keys::ExpandedSpendingKey::from_bytes(bytes.as_slice())
            .map_err(|_| VaultError::DerivationFailed)
    }
    pub(crate) fn orchard_spending_key(&self) -> Result<orchard::keys::SpendingKey, VaultError> {
        Option::from(orchard::keys::SpendingKey::from_bytes(**self.orchard_sk))
            .ok_or(VaultError::DerivationFailed)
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

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct VaultViewingIdentityBinding {
    network: NetworkId,
    account_index: u32,
    account_commitment: vault_protocol::AccountCommitment,
    orchard_fvk: [u8; 96],
    sapling_dfvk: [u8; 128],
    seed_fingerprint: [u8; 32],
    transparent_account_pubkey: [u8; 65],
}

impl VaultProcessViewingIdentity {
    pub fn signing_account(&self) -> &SigningAccountContext {
        &self.signing_account
    }

    /// Reconstructs an explicitly requested disclosure from viewing data only.
    /// No seed or passphrase is retained or re-derived for account connection.
    fn viewing_export(&self) -> Result<AccountExport, VaultError> {
        let binding = &self.binding;
        let canonical = Ufvk::try_from_items(vec![
            Fvk::Orchard(binding.orchard_fvk),
            Fvk::Sapling(binding.sapling_dfvk),
            Fvk::P2pkh(binding.transparent_account_pubkey),
        ])
        .map_err(|_| VaultError::DerivationFailed)?
        .encode(&crate::network_params(binding.network).network_type());
        let mut export = AccountExport::new(
            binding.network,
            binding.account_index,
            SeedFingerprint::new(binding.seed_fingerprint),
            canonical,
        )
        .map_err(|_| VaultError::DerivationFailed)?;
        let bound = binding.account_commitment;
        let context = self.signing_account.account_context();
        if export.account_commitment != bound
            || bound != context.account_commitment()
            || export.network != context.network()
        {
            export.canonical_ufvk.zeroize();
            return Err(VaultError::DerivationFailed);
        }
        Ok(export)
    }

    pub fn account_export(&self) -> Result<AccountExport, VaultError> {
        self.viewing_export()
    }

    /// Compares every public identity component needed by supported profiles.
    pub fn matches(&self, other: &Self) -> bool {
        self.binding == other.binding
    }

    pub(crate) fn binding(&self) -> VaultViewingIdentityBinding {
        self.binding.clone()
    }

    /// Prepares a complete round-zero review from the selected process identity.
    /// This grants no signing or prefix-publication authority.
    pub fn prepare_signing_round_zero(
        &self,
        policy: crate::spend_v2::SpendPolicyV2,
        request: vault_protocol::signing_round::SigningRoundRequest,
        limits: NativeSigningRoundLimits,
    ) -> Result<PreparedSigningRound, SigningRoundPrepareError> {
        crate::native_operation::prepare_signing_round_zero(self, policy, request, limits)
    }

    /// Prepares the exact next round from a native-owned computed candidate.
    /// The caller's separate lifecycle owner is responsible for proving that
    /// this exact candidate was accepted and retained. The digest carried by
    /// the request is only compared with the opaque candidate and cannot
    /// recreate or import continuation authority.
    pub fn prepare_signing_round_continuation(
        &self,
        policy: crate::spend_v2::SpendPolicyV2,
        request: vault_protocol::signing_round::SigningRoundRequest,
        prior: std::sync::Arc<ComputedSigningPrefix>,
        limits: NativeSigningRoundLimits,
    ) -> Result<PreparedSigningRound, SigningRoundPrepareError> {
        crate::native_operation::prepare_signing_round_continuation(
            self, policy, request, prior, limits,
        )
    }
}

#[cfg(all(test, feature = "native-vault"))]
pub(crate) fn process_viewing_identity_from_raw_seed_for_test(
    network: NetworkId,
    seed: &[u8],
) -> Result<VaultProcessViewingIdentity, VaultError> {
    VaultMaterial {
        entropy: Box::new(Zeroizing::new([0; 32])),
        network,
    }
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
            VaultMaterial { entropy, network },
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
            VaultMaterial { entropy, network },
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
            VaultMaterial {
                entropy: owned,
                network,
            },
            VaultDraftOrigin::Created,
        )
    }

    fn new(material: VaultMaterial, origin: VaultDraftOrigin) -> Result<Self, VaultError> {
        Ok(Self {
            material,
            positions: Self::sample_positions(&[])?,
            origin,
            confirmation_attempts: 0,
            confirmation_verified: false,
            quiz: BackupQuiz::default(),
        })
    }

    fn sample_positions(excluded: &[u8]) -> Result<[u8; CONFIRMATION_COUNT], VaultError> {
        let mut positions = [0; CONFIRMATION_COUNT];
        let mut filled = 0;
        // Bounded rejection sampling avoids modulo bias and duplicate positions.
        for _ in 0..128 {
            let mut sample = Zeroizing::new([0; 1]);
            getrandom::fill(sample.as_mut()).map_err(|_| VaultError::EntropyUnavailable)?;
            if sample[0] >= 240 {
                continue;
            }
            let candidate = sample[0] % WORD_COUNT as u8;
            if !excluded.contains(&candidate) && !positions[..filled].contains(&candidate) {
                positions[filled] = candidate;
                filled += 1;
                if filled == CONFIRMATION_COUNT {
                    return Ok(positions);
                }
            }
        }
        Err(VaultError::EntropyUnavailable)
    }

    pub fn word_indices(&self) -> Result<Zeroizing<[u16; WORD_COUNT]>, VaultError> {
        if self.confirmation_attempts == MAX_CONFIRMATION_ATTEMPTS && !self.confirmation_verified {
            return Err(VaultError::InvalidConfirmation);
        }
        self.material.word_indices()
    }

    pub fn confirmation_positions(&self) -> &[u8; CONFIRMATION_COUNT] {
        &self.positions
    }

    /// Checks one complete answer set without releasing the draft or material.
    /// Attempts belong to this entropy owner, not its native presentation.
    pub fn check_confirmation(
        &mut self,
        answers: &[u16],
    ) -> Result<BackupConfirmation, VaultError> {
        if self.origin != VaultDraftOrigin::Created {
            return Err(VaultError::InvalidDraftProvenance);
        }
        if self.confirmation_attempts == MAX_CONFIRMATION_ATTEMPTS && !self.confirmation_verified {
            return Ok(BackupConfirmation::Exhausted);
        }
        if answers.len() != CONFIRMATION_COUNT || answers.iter().any(|word| *word >= 2048) {
            return Err(VaultError::InvalidConfirmation);
        }
        let words = self.material.word_indices()?;
        let matched = self.answers_match(&words, answers);
        if self.confirmation_verified && matched {
            return Ok(BackupConfirmation::Matched {
                attempts_remaining: MAX_CONFIRMATION_ATTEMPTS - self.confirmation_attempts,
            });
        }
        self.confirmation_verified = false;
        if self.confirmation_attempts == MAX_CONFIRMATION_ATTEMPTS {
            self.material.entropy.zeroize();
            return Ok(BackupConfirmation::Exhausted);
        }
        self.confirmation_attempts += 1;
        let attempts_remaining = MAX_CONFIRMATION_ATTEMPTS - self.confirmation_attempts;
        if matched {
            self.confirmation_verified = true;
            return Ok(BackupConfirmation::Matched { attempts_remaining });
        }
        if attempts_remaining == 0 {
            self.material.entropy.zeroize();
            Ok(BackupConfirmation::Exhausted)
        } else {
            self.positions = Self::sample_positions(&self.positions)?;
            Ok(BackupConfirmation::Mismatch { attempts_remaining })
        }
    }

    pub const fn confirmation_verified(&self) -> bool {
        self.confirmation_verified
    }

    fn answers_match(&self, words: &[u16; WORD_COUNT], answers: &[u16]) -> bool {
        // Callers validate the public length before comparing all three words.
        // Keep the gathered expected answers inside a zeroizing native owner.
        let expected = Zeroizing::new(self.positions.map(|position| words[position as usize]));
        bool::from(expected.as_slice().ct_eq(answers))
    }

    /// Makes one operation-local copy for atomic slot storage. The original draft
    /// remains owned until the platform's exact durable document acknowledgement.
    pub fn prepare_confirmed_storage(&self, answers: &[u16]) -> Result<VaultMaterial, VaultError> {
        if self.origin != VaultDraftOrigin::Created
            || !self.confirmation_verified
            || answers.len() != CONFIRMATION_COUNT
            || !self.answers_match(&*self.material.word_indices()?, answers)
        {
            return Err(VaultError::InvalidConfirmation);
        }
        Ok(self.copy_storage_material())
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

    pub fn backup_quiz_verified(&self) -> bool {
        self.origin == VaultDraftOrigin::Created && self.quiz.verified()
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
        let mut bytes = [0; 2];
        getrandom::fill(&mut bytes).map_err(|_| VaultError::EntropyUnavailable)?;
        Ok(u16::from_be_bytes(bytes))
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
        }
    }

    /// The final transfer remains consuming and independently rechecks answers.
    pub fn confirm(self, answers: &[u16]) -> Result<VaultMaterial, VaultError> {
        if (self.origin == VaultDraftOrigin::Created && !self.confirmation_verified)
            || answers.len() != CONFIRMATION_COUNT
        {
            return Err(VaultError::InvalidConfirmation);
        }
        let words = self.material.word_indices()?;
        if !self.answers_match(&words, answers) {
            return Err(VaultError::InvalidConfirmation);
        }
        Ok(self.material)
    }

    /// Completes only a checksum-validated restore draft without asking the
    /// user to prove words the user just entered. Creation drafts must still
    /// pass the ordinary backup-confirmation challenge.
    pub fn complete_restore(self) -> Result<VaultMaterial, VaultError> {
        if self.origin != VaultDraftOrigin::Restored {
            return Err(VaultError::InvalidDraftProvenance);
        }
        Ok(self.material)
    }
}

impl VaultMaterial {
    pub(crate) fn into_multi_wallet_entropy(self) -> Box<Zeroizing<[u8; 32]>> {
        self.entropy
    }

    pub(crate) fn from_multi_wallet_entropy(
        entropy: Box<Zeroizing<[u8; 32]>>,
        network: NetworkId,
    ) -> Self {
        Self { entropy, network }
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

    pub fn word_indices(&self) -> Result<Zeroizing<[u16; WORD_COUNT]>, VaultError> {
        let mnemonic = self.mnemonic()?;
        let mut words = Zeroizing::new([0; WORD_COUNT]);
        for (target, index) in words.iter_mut().zip(mnemonic.word_indices()) {
            *target = index as u16;
        }
        Ok(words)
    }

    fn account_export_from_seed(&self, seed: &[u8]) -> Result<AccountExport, VaultError> {
        let key = crate::derive_spending_key(self.network, seed)
            .map_err(|_| VaultError::DerivationFailed)?;
        let transparent = transparent::keys::AccountPrivKey::from_seed(
            &crate::network_params(self.network),
            seed,
            zip32::AccountId::ZERO,
        )
        .map_err(|_| VaultError::DerivationFailed)?;
        self.account_export_from_keys(seed, &key, &transparent)
    }

    /// Preserves the unchanged protected-record integrity commitment. This
    /// record-local value is never the protocol-v1 account identity, which is
    /// the canonical Orchard + Sapling + transparent export.
    fn custody_record_export_from_seed(&self, seed: &[u8]) -> Result<AccountExport, VaultError> {
        let key = crate::derive_spending_key(self.network, seed)
            .map_err(|_| VaultError::DerivationFailed)?;
        let params = crate::network_params(self.network);
        let ufvk = Ufvk::try_from_items(vec![Fvk::Orchard(FullViewingKey::from(&key).to_bytes())])
            .map_err(|_| VaultError::DerivationFailed)?
            .encode(&params.network_type());
        let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(seed)
            .ok_or(VaultError::DerivationFailed)?;
        AccountExport::new(
            self.network,
            0,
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
        let params = crate::network_params(self.network);
        let transparent_account_pubkey: [u8; 65] = transparent
            .to_account_pubkey()
            .serialize()
            .try_into()
            .map_err(|_| VaultError::DerivationFailed)?;
        let sapling = crate::derive_sapling_dfvk(self.network, seed)
            .map_err(|_| VaultError::DerivationFailed)?;
        let ufvk = Ufvk::try_from_items(vec![
            Fvk::Orchard(FullViewingKey::from(key).to_bytes()),
            Fvk::Sapling(sapling.to_bytes()),
            Fvk::P2pkh(transparent_account_pubkey),
        ])
        .map_err(|_| VaultError::DerivationFailed)?
        .encode(&params.network_type());
        let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(seed)
            .ok_or(VaultError::DerivationFailed)?;
        AccountExport::new(
            self.network,
            0,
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
        self.process_viewing_identity_from_seed(seed.as_slice())
    }

    pub fn process_viewing_identity_with_passphrase(
        &self,
        passphrase: &crate::passphrase::NativePassphrase,
    ) -> Result<VaultProcessViewingIdentity, VaultError> {
        let seed = self.seed_with_passphrase(passphrase)?;
        self.process_viewing_identity_from_seed(seed.as_slice())
    }

    /// Consumes authenticated custody material before the derived viewing
    /// identity can be staged or published by a process owner.
    pub fn into_process_viewing_identity_with_passphrase(
        self,
        passphrase: &crate::passphrase::NativePassphrase,
    ) -> Result<VaultProcessViewingIdentity, VaultError> {
        let identity = self.process_viewing_identity_with_passphrase(passphrase);
        drop(self);
        identity
    }

    fn process_viewing_identity_from_seed(
        &self,
        seed: &[u8],
    ) -> Result<VaultProcessViewingIdentity, VaultError> {
        let orchard = crate::derive_spending_key(self.network, seed)
            .map_err(|_| VaultError::DerivationFailed)?;
        let transparent = transparent::keys::AccountPrivKey::from_seed(
            &crate::network_params(self.network),
            seed,
            zip32::AccountId::ZERO,
        )
        .map_err(|_| VaultError::DerivationFailed)?;
        self.process_viewing_identity_from_seed_and_keys(seed, &orchard, &transparent)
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
        let signing_account = SigningAccountContext::from_account_export(export.export())
            .map_err(|_| VaultError::DerivationFailed)?;
        let account = signing_account.account_context();
        let transparent_account_pubkey = account.transparent_account_pubkey();
        let exported = export.export();
        let binding = VaultViewingIdentityBinding {
            network: exported.network,
            account_index: exported.account_index,
            account_commitment: exported.account_commitment,
            orchard_fvk: account.orchard_fvk.to_bytes(),
            sapling_dfvk: account.sapling_dfvk().to_bytes(),
            seed_fingerprint: *exported.seed_fingerprint.as_bytes(),
            transparent_account_pubkey,
        };
        Ok(VaultProcessViewingIdentity {
            signing_account,
            binding,
        })
    }

    pub fn into_process_viewing_identity(self) -> Result<VaultProcessViewingIdentity, VaultError> {
        self.process_viewing_identity()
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
        payload[11..15].copy_from_slice(&0u32.to_be_bytes());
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
            || payload[11..15] != [0; 4]
            || payload[15] != CONFIRMED
        {
            return Err(VaultError::InvalidPayload);
        }
        let network = NetworkId::try_from(payload[10]).map_err(|_| VaultError::InvalidPayload)?;
        let mut entropy = Box::new(Zeroizing::new([0; 32]));
        entropy.copy_from_slice(&payload[16..48]);
        let material = Self { entropy, network };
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

    pub fn verify_address(
        &self,
        address: &str,
    ) -> Result<crate::AddressOwnership, VaultAddressError> {
        crate::validate_orchard_only_address_format(self.network, address).map_err(|error| {
            match error {
                crate::Error::UnsupportedReceiverSet => VaultAddressError::UnsupportedReceiverSet,
                _ => VaultAddressError::InvalidAddress,
            }
        })?;
        let seed = self
            .seed()
            .map_err(|_| VaultAddressError::DerivationFailed)?;
        crate::validate_orchard_only_address(self.network, address, seed.as_slice()).map_err(
            |error| match error {
                crate::Error::AddressNotOwned => VaultAddressError::NotOwned,
                crate::Error::UnsupportedReceiverSet => VaultAddressError::UnsupportedReceiverSet,
                crate::Error::InvalidAddress => VaultAddressError::InvalidAddress,
                _ => VaultAddressError::DerivationFailed,
            },
        )
    }

    /// Consumes the exact operation; the seed never leaves this module.
    ///
    /// ```compile_fail
    /// fn no_reuse(vault: &vault_core::native_vault::VaultMaterial,
    ///             operation: vault_core::native_operation::NativeOperation,
    ///             lease: &[u8; 32]) {
    ///     let _first = vault.finish(operation, lease);
    ///     let _second = vault.finish(operation, lease);
    /// }
    /// ```
    pub fn finish(
        &self,
        operation: NativeOperation,
        lease: &[u8; 32],
    ) -> Result<SigningResponse, VaultError> {
        let seed = self.seed()?;
        self.finish_from_seed(operation, lease, seed.as_slice())
    }

    pub fn finish_with_passphrase(
        &self,
        operation: NativeOperation,
        lease: &[u8; 32],
        passphrase: &crate::passphrase::NativePassphrase,
    ) -> Result<SigningResponse, VaultError> {
        let seed = self.seed_with_passphrase(passphrase)?;
        self.finish_from_seed(operation, lease, seed.as_slice())
    }

    fn finish_from_seed(
        &self,
        operation: NativeOperation,
        lease: &[u8; 32],
        seed: &[u8],
    ) -> Result<SigningResponse, VaultError> {
        let account = TemporaryAccountExport::new(self.account_export_from_seed(seed)?);
        if operation.account_commitment() != account.export().account_commitment {
            return Err(VaultError::SigningFailed);
        }
        operation
            .finish(lease, seed)
            .map_err(|_| VaultError::SigningFailed)
    }

    /// Consumes one exact schema-2 shared-spend operation after fresh
    /// protected retrieval. The authenticated seed never leaves this module.
    pub fn finish_spend(
        &self,
        operation: NativeSpendOperation,
        lease: &[u8; 32],
    ) -> Result<SigningResponse, VaultError> {
        let seed = self.seed()?;
        self.finish_spend_from_seed(operation, lease, seed.as_slice())
    }

    pub fn finish_spend_with_passphrase(
        &self,
        operation: NativeSpendOperation,
        lease: &[u8; 32],
        passphrase: &crate::passphrase::NativePassphrase,
    ) -> Result<SigningResponse, VaultError> {
        let seed = self.seed_with_passphrase(passphrase)?;
        self.finish_spend_from_seed(operation, lease, seed.as_slice())
    }

    fn finish_spend_from_seed(
        &self,
        operation: NativeSpendOperation,
        lease: &[u8; 32],
        seed: &[u8],
    ) -> Result<SigningResponse, VaultError> {
        let account = TemporaryAccountExport::new(self.account_export_from_seed(seed)?);
        if operation.account_commitment() != account.export().account_commitment {
            return Err(VaultError::SigningFailed);
        }
        operation
            .finish(lease, seed)
            .map_err(|_| VaultError::SigningFailed)
    }

    /// Completes one approved round after the caller's fresh protected
    /// retrieval. This method does not perform or attest OS authentication.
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
        let context = FreshVaultSigningContext::from_material(self, passphrase)
            .map_err(VaultSigningRoundFinishError::Material)?;
        if authorized_identity.is_some_and(|identity| !identity.matches(context.identity())) {
            return Err(VaultSigningRoundFinishError::Round(
                SigningRoundFinishError::IdentityMismatch,
            ));
        }
        operation
            .finish_with_context(lease, context)
            .map_err(VaultSigningRoundFinishError::Round)
    }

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

    /// Consumes one complete independent batch after one protected retrieval.
    /// No item response is returned unless every item signs successfully.
    pub fn finish_independent_batch(
        &self,
        operation: NativeIndependentBatchOperation,
        lease: &[u8; 32],
    ) -> Result<IndependentBatchResponse, VaultError> {
        let seed = self.seed()?;
        self.finish_independent_batch_from_seed(operation, lease, seed.as_slice())
    }

    pub fn finish_independent_batch_with_passphrase(
        &self,
        operation: NativeIndependentBatchOperation,
        lease: &[u8; 32],
        passphrase: &crate::passphrase::NativePassphrase,
    ) -> Result<IndependentBatchResponse, VaultError> {
        let seed = self.seed_with_passphrase(passphrase)?;
        self.finish_independent_batch_from_seed(operation, lease, seed.as_slice())
    }

    fn finish_independent_batch_from_seed(
        &self,
        operation: NativeIndependentBatchOperation,
        lease: &[u8; 32],
        seed: &[u8],
    ) -> Result<IndependentBatchResponse, VaultError> {
        let account = TemporaryAccountExport::new(self.account_export_from_seed(seed)?);
        if operation.account_commitment() != account.export().account_commitment {
            return Err(VaultError::SigningFailed);
        }
        operation
            .finish(lease, seed)
            .map_err(|_| VaultError::SigningFailed)
    }
}

/// Static public dictionary, not a phrase supplied by a user or vault.
pub fn english_word(index: u16) -> Option<&'static str> {
    Language::English.word_list().get(index as usize).copied()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn prepared_operation_signs_owned_sapling_without_inserting_proof_keys() {
        use crate::spend_v2::{self, ReviewPoolV2, SpendPolicyV2, SpendScopeV2};
        let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fixtures/sapling-owned-migration");
        for (network, label) in [
            (NetworkId::Mainnet, "mainnet"),
            (NetworkId::Testnet, "testnet"),
        ] {
            for scope in ["external", "internal"] {
                let material = confirmed_for_network(&synthetic_words(), network);
                let export = material.account_export().unwrap();
                let account = crate::AccountContext::from_account_export(&export).unwrap();
                let bytes =
                    std::fs::read(root.join(format!("{label}-{scope}/signer.pczt"))).unwrap();
                let original = pczt::Pczt::parse(&bytes).unwrap();
                pczt::roles::verifier::Verifier::new(original)
                    .with_sapling::<(), _>(|bundle| {
                        assert!(bundle.spends()[0].proof_generation_key().is_none());
                        Ok(())
                    })
                    .unwrap();
                let request = vault_protocol::SigningRequest::new(
                    vault_protocol::RequestId::new([0x7a; 32]),
                    network,
                    export.account_commitment,
                    bytes,
                )
                .unwrap();
                let validated = spend_v2::validate_spend_v2(
                    SpendPolicyV2::provisional(network),
                    &request,
                    &account,
                    SpendScopeV2::Single,
                )
                .unwrap();
                assert_eq!(validated.required_signatures().len(), 1);
                assert_eq!(
                    validated.required_signatures()[0].pool,
                    ReviewPoolV2::Sapling
                );
                let mut context = FreshVaultSigningContext::from_material(material, None).unwrap();
                let member =
                    spend_v2::revalidate_bundle_member_with_context(validated, &context).unwrap();
                let scopes = member.validated().sapling_scopes().unwrap();
                assert_eq!(
                    scopes,
                    BTreeSet::from([if scope == "external" {
                        SaplingKeyScope::External
                    } else {
                        SaplingKeyScope::Internal
                    }])
                );
                let keys = context
                    .prepare_signing_keys(BTreeSet::new(), scopes.clone())
                    .unwrap();
                assert!(context.seed.is_none());
                assert_eq!(
                    keys.sapling.keys().copied().collect::<BTreeSet<_>>(),
                    scopes
                );
                assert!(
                    context
                        .prepare_signing_keys(BTreeSet::new(), BTreeSet::new())
                        .is_err()
                );
                let signed =
                    spend_v2::sign_revalidated_bundle_member_with_keys(member, &keys).unwrap();
                assert_eq!(signed.signatures.len(), 1);
                assert_eq!(signed.signatures[0].pool, vault_protocol::PoolId::Sapling);
                let validated = spend_v2::validate_spend_v2(
                    SpendPolicyV2::provisional(network),
                    &request,
                    &account,
                    SpendScopeV2::Single,
                )
                .unwrap();
                let response = vault_protocol::SigningResponse::new(
                    signed.request_id,
                    signed.account_commitment,
                    signed.request_digest,
                    signed.review_hash,
                    signed.signatures,
                )
                .unwrap();
                spend_v2::verify_spend_v2_response(&validated, &response).unwrap();
                let mut wrong = response.clone();
                wrong.signatures[0].signature[0] ^= 1;
                assert!(spend_v2::verify_spend_v2_response(&validated, &wrong).is_err());
                // The single/flat signer stays closed even after native round
                // members gain Sapling signatures.
                let test_seed = confirmed_for_network(&synthetic_words(), network)
                    .seed()
                    .unwrap();
                assert_eq!(
                    spend_v2::sign_spend_v2(validated.authorize_for_test(), test_seed.as_slice())
                        .unwrap_err(),
                    spend_v2::SpendError::WrongRequestProfile
                );
            }
        }
    }

    #[cfg(any(target_arch = "aarch64", target_arch = "x86_64"))]
    #[test]
    fn secret_source_slot_is_clear_after_preparing_signing_keys() {
        let mut context = Box::new(
            FreshVaultSigningContext::from_material(confirmed(&synthetic_words()), None).unwrap(),
        );
        let seed = Zeroizing::new(context.seed.as_ref().unwrap().as_slice().to_vec());
        let orchard = Zeroizing::new(context.orchard_sk.as_ref().unwrap().as_slice().to_vec());
        let address = std::ptr::from_ref(&*context).cast::<u8>();
        let length = std::mem::size_of_val(&*context);
        std::hint::black_box(&mut *context);
        let keys = context
            .prepare_signing_keys(BTreeSet::new(), BTreeSet::new())
            .unwrap();
        assert!(keys.orchard_spending_key().unwrap().to_bytes().as_slice() == orchard.as_slice());
        // SAFETY: The boxed context stays allocated and exclusively owned even
        // though its optional payloads were moved. Observe bytes through asm.
        let bytes = unsafe { crate::secret_memory::snapshot(address, length) };
        assert!(
            !bytes
                .windows(seed.len())
                .any(|value| value == seed.as_slice()),
            "the original context still contains the moved seed"
        );
        assert!(
            !bytes
                .windows(orchard.len())
                .any(|value| value == orchard.as_slice()),
            "the original context still contains the moved spending key"
        );
    }

    fn native_passphrase(value: &str) -> crate::passphrase::NativePassphrase {
        crate::passphrase::NativePassphrase::from_utf8(Zeroizing::new(value.as_bytes().to_vec()))
            .unwrap()
    }

    fn decode_hex_64(value: &str) -> [u8; 64] {
        assert_eq!(value.len(), 128);
        let mut decoded = [0; 64];
        for (index, target) in decoded.iter_mut().enumerate() {
            *target = u8::from_str_radix(&value[index * 2..index * 2 + 2], 16).unwrap();
        }
        decoded
    }

    #[test]
    fn passphrase_seed_matches_the_published_bip39_vector() {
        let vault = confirmed(&synthetic_words());
        let passphrase = native_passphrase("TREZOR");
        let seed = vault.seed_with_passphrase(&passphrase).unwrap();
        assert_eq!(
            **seed,
            decode_hex_64(concat!(
                "bda85446c68413707090a52022edd26a1c9462295029f2e60cd7c4f2bbd30971",
                "70af7a4d73245cafa9c3cca8d561a7c3de6f5d4a10be8ed2a5e608d68f92fcc8"
            ))
        );
    }

    #[test]
    fn temporary_ufvks_clear_without_changing_payload_or_viewing_identity() {
        let words = synthetic_words();
        let material = confirmed(&words);
        let expected_public = material.account_export().unwrap();
        let expected_custody = material.custody_record_export().unwrap();

        reset_temporary_ufvk_cleanup();
        let payload = material.protected_payload().unwrap();
        assert_eq!(
            &payload[48..],
            expected_custody.account_commitment.as_bytes()
        );
        assert_ne!(
            expected_public.account_commitment,
            expected_custody.account_commitment
        );

        let restored = VaultMaterial::from_protected_payload(payload.as_slice()).unwrap();
        let identity = restored.process_viewing_identity().unwrap();
        assert_eq!(
            identity
                .signing_account()
                .account_context()
                .account_commitment(),
            expected_public.account_commitment
        );
        assert_eq!(identity.account_export().unwrap(), expected_public);

        let (drops, bad) = temporary_ufvk_cleanup();
        assert!(drops >= 3, "custody and public temporary UFVKs clear");
        assert_eq!(bad, 0);
    }

    #[test]
    fn temporary_ufvk_clears_when_payload_commitment_revalidation_fails() {
        let mut payload = confirmed(&synthetic_words()).protected_payload().unwrap();
        payload[PAYLOAD_BYTES - 1] ^= 1;

        reset_temporary_ufvk_cleanup();
        assert!(matches!(
            VaultMaterial::from_protected_payload(payload.as_slice()),
            Err(VaultError::InvalidPayload)
        ));
        assert_eq!(temporary_ufvk_cleanup(), (1, 0));
    }

    #[test]
    fn account_export_context_rejects_substituted_semantic_identity() {
        let material = confirmed(&synthetic_words());
        let export = material.account_export().unwrap();
        assert!(SigningAccountContext::from_account_export(&export).is_ok());
        let mut wrong = export.clone();
        wrong.account_commitment.0[0] ^= 1;
        assert!(SigningAccountContext::from_account_export(&wrong).is_err());
        wrong = export;
        wrong.account_index = 1;
        assert!(SigningAccountContext::from_account_export(&wrong).is_err());
    }

    #[test]
    fn account_export_information_metadata_never_changes_signing_authority() {
        let material = confirmed(&synthetic_words());
        let export = material.account_export().unwrap();
        let annotated = export
            .clone()
            .with_display_name(Some("Vault test build".to_owned()))
            .unwrap();
        let context = SigningAccountContext::from_account_export(&annotated).unwrap();
        assert_eq!(
            context.account_context().account_commitment(),
            export.account_commitment
        );
        assert_eq!(
            context.transparent_context().seed_fingerprint(),
            *export.seed_fingerprint.as_bytes()
        );
        let fresh = FreshVaultSigningContext::from_material(material, None).unwrap();
        assert!(fresh.verify_signing_account(&context));
    }

    #[test]
    fn empty_passphrase_preserves_the_base_identity_on_both_networks() {
        let empty = native_passphrase("");
        assert!(std::mem::needs_drop::<crate::passphrase::NativePassphrase>());
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let vault = confirmed_for_network(&synthetic_words(), network);
            assert_eq!(
                vault.account_export_with_passphrase(&empty).unwrap(),
                vault.account_export().unwrap()
            );
            let base = vault.process_viewing_identity().unwrap();
            let selected = vault
                .process_viewing_identity_with_passphrase(&empty)
                .unwrap();
            assert!(base.matches(&selected));
        }
    }

    #[test]
    fn nfkd_equivalence_and_exact_text_select_distinct_coherent_identities() {
        let composed = native_passphrase("Café");
        let decomposed = native_passphrase("Cafe\u{301}");
        let spaced = native_passphrase(" Café ");
        let typo = native_passphrase("Cafe");
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let vault = confirmed_for_network(&synthetic_words(), network);
            let before = vault.protected_payload().unwrap();
            let composed_view = vault
                .process_viewing_identity_with_passphrase(&composed)
                .unwrap();
            let decomposed_view = vault
                .process_viewing_identity_with_passphrase(&decomposed)
                .unwrap();
            let spaced_view = vault
                .process_viewing_identity_with_passphrase(&spaced)
                .unwrap();
            let typo_view = vault
                .process_viewing_identity_with_passphrase(&typo)
                .unwrap();
            assert!(composed_view.matches(&decomposed_view));
            assert!(!composed_view.matches(&spaced_view));
            assert!(!composed_view.matches(&typo_view));
            assert_eq!(
                composed_view.signing_account().account_context().network(),
                network
            );
            assert_eq!(*before, *vault.protected_payload().unwrap());
        }
    }

    #[test]
    fn passphrase_account_export_is_bound_to_the_derived_account() {
        let passphrase = native_passphrase("context only");
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let vault = confirmed_for_network(&synthetic_words(), network);
            let export = vault.account_export_with_passphrase(&passphrase).unwrap();
            let view = vault
                .process_viewing_identity_with_passphrase(&passphrase)
                .unwrap();
            assert_eq!(export.network, network);
            assert_eq!(
                export.account_commitment,
                view.signing_account()
                    .account_context()
                    .account_commitment()
            );
        }
    }

    #[test]
    fn viewing_only_exports_match_seed_exports_after_custody_is_dropped() {
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            for text in [None, Some(""), Some("hidden"), Some("é")] {
                let vault = confirmed_for_network(&synthetic_words(), network);
                let passphrase = text.map(native_passphrase);
                let (export, view) = match passphrase.as_ref() {
                    Some(secret) => (
                        vault.account_export_with_passphrase(secret).unwrap(),
                        vault
                            .into_process_viewing_identity_with_passphrase(secret)
                            .unwrap(),
                    ),
                    None => (
                        vault.account_export().unwrap(),
                        vault.into_process_viewing_identity().unwrap(),
                    ),
                };
                drop(passphrase);
                assert_eq!(view.account_export().unwrap(), export);
                assert_eq!(view.signing_account().account_export(), &export);
            }
        }
    }

    #[test]
    fn viewing_export_rechecks_the_bound_commitment_before_disclosure() {
        let mut view = confirmed(&synthetic_words())
            .into_process_viewing_identity()
            .unwrap();
        view.binding.account_commitment.0[0] ^= 1;
        assert!(view.account_export().is_err());
    }

    #[test]
    fn process_viewing_identity_binds_every_view_beyond_account_commitment() {
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let first = confirmed_for_network(&synthetic_words(), network)
                .into_process_viewing_identity()
                .unwrap();
            let mut substituted = confirmed_for_network(&synthetic_words(), network)
                .into_process_viewing_identity()
                .unwrap();
            assert!(first.matches(&substituted));
            assert_eq!(
                first
                    .signing_account()
                    .account_context()
                    .account_commitment(),
                substituted
                    .signing_account()
                    .account_context()
                    .account_commitment()
            );
            substituted.binding.transparent_account_pubkey[1] ^= 1;
            assert!(!first.matches(&substituted));
            substituted.binding.transparent_account_pubkey[1] ^= 1;
            substituted.binding.seed_fingerprint[0] ^= 1;
            assert!(!first.matches(&substituted));
        }
    }

    #[test]
    fn current_export_reproduces_the_exact_selected_identity() {
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let vault = confirmed_for_network(&synthetic_words(), network);
            let view = vault.process_viewing_identity().unwrap();
            let export = view.account_export().unwrap();
            assert_eq!(export, vault.account_export().unwrap());
            assert_eq!(export.network, network);
            assert_eq!(export.account_index, 0);
            let restored = vault.process_viewing_identity().unwrap();
            assert!(view.matches(&restored));
            assert_eq!(
                export.account_commitment,
                restored.account_export().unwrap().account_commitment
            );
        }
    }

    #[test]
    fn signing_account_context_is_complete_on_both_networks() {
        use zcash_keys::{address::Address, keys::UnifiedAddressRequest};

        let words = synthetic_words();
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let vault = confirmed_for_network(&words, network);
            let export = vault.account_export().unwrap();
            assert_eq!(export.network, network);
            assert_eq!(export.account_index, 0);
            let parsed = crate::AccountContext::from_account_export(&export).unwrap();
            assert_ne!(parsed.transparent_account_pubkey(), [0; 65]);
            let params = crate::network_params(network);
            let decoded =
                zcash_keys::keys::UnifiedFullViewingKey::decode(&params, &export.canonical_ufvk)
                    .unwrap();
            let (all_receivers, _) = decoded
                .default_address(UnifiedAddressRequest::AllAvailableKeys)
                .unwrap();
            assert!(matches!(
                parsed
                    .verify_orchard_only_address(&Address::Unified(all_receivers).encode(&params)),
                Err(crate::Error::UnsupportedReceiverSet)
            ));
            let seed = vault.seed().unwrap();
            let orchard_only =
                crate::derive_orchard_only_address(network, seed.as_slice(), [0; 11]).unwrap();
            assert!(parsed.verify_orchard_only_address(&orchard_only).is_ok());
            let restored = confirmed_for_network(&words, network)
                .into_signing_account_context()
                .unwrap();
            assert_eq!(restored.account_export(), &export);
        }
    }

    #[test]
    fn account_context_requires_exact_orchard_sapling_and_p2pkh_profile() {
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let vault = confirmed_for_network(&synthetic_words(), network);
            let export = vault.account_export().unwrap();
            let params = crate::network_params(network);
            let decoded =
                zcash_keys::keys::UnifiedFullViewingKey::decode(&params, &export.canonical_ufvk)
                    .unwrap();
            let orchard = Fvk::Orchard(decoded.orchard().unwrap().to_bytes());
            let sapling = Fvk::Sapling(decoded.sapling().unwrap().to_bytes());
            let transparent = Fvk::P2pkh(
                decoded
                    .transparent()
                    .unwrap()
                    .serialize()
                    .try_into()
                    .unwrap(),
            );
            assert!(crate::AccountContext::from_account_export(&export).is_ok());
            for items in [
                vec![orchard.clone(), transparent.clone()],
                vec![orchard.clone(), sapling.clone()],
                vec![sapling.clone(), transparent.clone()],
                vec![orchard.clone(), sapling.clone(), Fvk::P2pkh([0; 65])],
                vec![
                    orchard,
                    sapling,
                    transparent,
                    Fvk::Unknown {
                        typecode: 0xffff,
                        data: vec![1, 2, 3],
                    },
                ],
            ] {
                let canonical = Ufvk::try_from_items(items)
                    .unwrap()
                    .encode(&params.network_type());
                let invalid =
                    AccountExport::new(network, 0, export.seed_fingerprint, canonical).unwrap();
                assert!(crate::AccountContext::from_account_export(&invalid).is_err());
            }
        }
    }

    #[test]
    fn sapling_viewing_identity_uses_zip32_account_zero_and_binds_all_dfvk_bytes() {
        let mut derived = Vec::new();
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let vault = confirmed_for_network(&synthetic_words(), network);
            let seed = vault.seed().unwrap();
            let expected = zcash_keys::keys::sapling::spending_key(
                seed.as_slice(),
                crate::coin_type(network),
                zip32::AccountId::ZERO,
            )
            .to_diversifiable_full_viewing_key();
            let view = vault.process_viewing_identity().unwrap();
            let label = match network {
                NetworkId::Mainnet => "mainnet",
                NetworkId::Testnet => "testnet",
            };
            crate::current_account_binding_vectors::assert_vector(
                &format!("{label}-sapling-dfvk"),
                &expected.to_bytes(),
            );
            crate::current_account_binding_vectors::assert_vector(
                &format!("{label}-account-ufvk"),
                view.account_export().unwrap().canonical_ufvk.as_bytes(),
            );
            assert_eq!(view.binding.sapling_dfvk, expected.to_bytes());
            assert_eq!(
                view.signing_account().account_context().sapling_dfvk(),
                &expected
            );
            let mut context = view.signing_account().account_context().clone();
            let fresh = FreshVaultSigningContext::from_material(
                confirmed_for_network(&synthetic_words(), network),
                None,
            )
            .unwrap();
            assert!(fresh.verify_account(&context));
            for index in [0, 32, 64, 96, 127] {
                let mut changed = expected.to_bytes();
                changed[index] ^= 1;
                let mut changed_view = vault.process_viewing_identity().unwrap();
                changed_view.binding.sapling_dfvk = changed;
                assert!(!view.matches(&changed_view));
            }
            // A different valid diversifier key leaves ak/nk/ovk unchanged.
            // Fresh identity comparison must still reject that substitution.
            let mut changed = expected.to_bytes();
            changed[96] ^= 1;
            context.sapling_dfvk =
                sapling::zip32::DiversifiableFullViewingKey::from_bytes(&changed).unwrap();
            assert!(!fresh.verify_account(&context));
            assert!(context.with_authenticated_seed(*seed).is_err());
            derived.push(expected.to_bytes());
        }
        assert_ne!(derived[0], derived[1]);
    }

    #[test]
    fn address_errors_preserve_not_owned_and_unsupported_types() {
        let vault = confirmed(&synthetic_words());
        let vectors: serde_json::Value = serde_json::from_slice(include_bytes!(
            "../../../fixtures/native-vault/receive-addresses.json"
        ))
        .unwrap();
        for case in vectors["cases"].as_array().unwrap() {
            let result = vault.verify_address(case["address"].as_str().unwrap());
            match case["ownership"].as_str().unwrap() {
                "external" => assert_eq!(result.unwrap().scope, crate::AddressScope::External),
                "internal" => assert_eq!(result.unwrap().scope, crate::AddressScope::Internal),
                "not_owned" => assert_eq!(result.err(), Some(VaultAddressError::NotOwned)),
                _ => unreachable!(),
            }
        }
        assert_eq!(
            vault
                .verify_address("tmHQF7bVtsvvFHtLjR2SWUAhKQTSbpNozsc")
                .err(),
            Some(VaultAddressError::UnsupportedReceiverSet)
        );
        assert_eq!(
            vault.verify_address("not an address").err(),
            Some(VaultAddressError::InvalidAddress)
        );
    }

    fn synthetic_words() -> [u16; WORD_COUNT] {
        // Published BIP39 entropy-zero vector: 23 times abandon, then art.
        let mut words = [0; WORD_COUNT];
        words[23] = 102;
        words
    }

    fn confirmed(words: &[u16]) -> VaultMaterial {
        confirmed_for_network(words, NetworkId::Testnet)
    }

    fn confirmed_for_network(words: &[u16], network: NetworkId) -> VaultMaterial {
        let draft = VaultDraft::restore_for_network(words, network).unwrap();
        draft.complete_restore().unwrap()
    }

    #[test]
    fn known_entropy_vector_round_trips_without_a_phrase_string() {
        let words = synthetic_words();
        let vault = confirmed(&words);
        assert_eq!(**vault.entropy, [0; 32]);
        assert_eq!(*vault.word_indices().unwrap(), words);
        assert_eq!(english_word(0), Some("abandon"));
        assert_eq!(english_word(102), Some("art"));
        assert_eq!(english_word(2048), None);
        let seed = vault.seed().unwrap();
        // Independently fixed PBKDF2-HMAC-SHA512 vector with an empty passphrase.
        let expected: [u8; 64] = [
            0x40, 0x8b, 0x28, 0x5c, 0x12, 0x38, 0x36, 0x00, 0x4f, 0x4b, 0x88, 0x42, 0xc8, 0x93,
            0x24, 0xc1, 0xf0, 0x13, 0x82, 0x45, 0x0c, 0x0d, 0x43, 0x9a, 0xf3, 0x45, 0xba, 0x7f,
            0xc4, 0x9a, 0xcf, 0x70, 0x54, 0x89, 0xc6, 0xfc, 0x77, 0xdb, 0xd4, 0xe3, 0xdc, 0x1d,
            0xd8, 0xcc, 0x6b, 0xc9, 0xf0, 0x43, 0xdb, 0x8a, 0xda, 0x1e, 0x24, 0x3c, 0x4a, 0x0e,
            0xaf, 0xb2, 0x90, 0xd3, 0x99, 0x48, 0x08, 0x40,
        ];
        assert_eq!(**seed, expected);
    }

    #[test]
    fn restore_rejects_length_range_and_checksum() {
        let mut words = synthetic_words();
        assert!(matches!(
            VaultDraft::restore(&words[..12]),
            Err(VaultError::InvalidWords)
        ));
        words[0] = 2048;
        assert!(matches!(
            VaultDraft::restore(&words),
            Err(VaultError::InvalidWords)
        ));
        words[0] = 0;
        words[23] ^= 1;
        assert!(matches!(
            VaultDraft::restore(&words),
            Err(VaultError::InvalidWords)
        ));
    }

    #[test]
    fn restore_completion_is_bound_to_checksum_validated_restore_provenance() {
        let restored = VaultDraft::restore(&synthetic_words()).unwrap();
        assert!(restored.complete_restore().is_ok());

        let generated = VaultDraft::generate().unwrap();
        assert!(matches!(
            generated.complete_restore(),
            Err(VaultError::InvalidDraftProvenance)
        ));
        let entropy_draft =
            VaultDraft::from_entropy_for_network(Zeroizing::new([7; 32]), NetworkId::Testnet)
                .unwrap();
        assert!(matches!(
            entropy_draft.complete_restore(),
            Err(VaultError::InvalidDraftProvenance)
        ));
    }

    #[test]
    fn prepared_storage_material_requires_approval_and_does_not_consume_draft() {
        let words = synthetic_words();
        let mut created =
            VaultDraft::from_entropy_for_network(Zeroizing::new([0; 32]), NetworkId::Mainnet)
                .unwrap();
        let answers = Zeroizing::new(
            created
                .confirmation_positions()
                .map(|position| words[position as usize]),
        );
        assert!(matches!(
            created.prepare_confirmed_storage(answers.as_slice()),
            Err(VaultError::InvalidConfirmation)
        ));
        assert!(matches!(
            created.prepare_restored_storage(),
            Err(VaultError::InvalidDraftProvenance)
        ));
        created.check_confirmation(answers.as_slice()).unwrap();
        let snapshot = created
            .prepare_confirmed_storage(answers.as_slice())
            .unwrap();
        assert_eq!(*created.word_indices().unwrap(), words);
        let mut wrong = Zeroizing::new(*answers);
        wrong[0] ^= 1;
        assert!(matches!(
            created.prepare_confirmed_storage(wrong.as_slice()),
            Err(VaultError::InvalidConfirmation)
        ));
        let completed = created.confirm(answers.as_slice()).unwrap();
        assert_eq!(
            *snapshot.protected_payload().unwrap(),
            *completed.protected_payload().unwrap()
        );
        let restored = VaultDraft::restore_for_network(&words, NetworkId::Mainnet).unwrap();
        assert!(matches!(
            restored.prepare_confirmed_storage(answers.as_slice()),
            Err(VaultError::InvalidConfirmation)
        ));
        let snapshot = restored.prepare_restored_storage().unwrap();
        assert_eq!(*restored.word_indices().unwrap(), words);
        let completed = restored.complete_restore().unwrap();
        assert_eq!(
            *snapshot.protected_payload().unwrap(),
            *completed.protected_payload().unwrap()
        );
    }

    #[test]
    fn confirmation_has_distinct_positions_and_checks_each_answer() {
        for wrong in 0..CONFIRMATION_COUNT {
            let words = synthetic_words();
            let mut draft =
                VaultDraft::from_entropy_for_network(Zeroizing::new([0; 32]), NetworkId::Mainnet)
                    .unwrap();
            let positions = draft.confirmation_positions();
            assert!(
                positions
                    .iter()
                    .all(|position| *position < WORD_COUNT as u8)
            );
            assert_ne!(positions[0], positions[1]);
            assert_ne!(positions[0], positions[2]);
            assert_ne!(positions[1], positions[2]);
            let mut answers = Zeroizing::new(positions.map(|position| words[position as usize]));
            answers[wrong] ^= 1;
            assert_eq!(
                draft.check_confirmation(answers.as_slice()).unwrap(),
                BackupConfirmation::Mismatch {
                    attempts_remaining: 2
                }
            );
            assert_eq!(*draft.word_indices().unwrap(), words);
        }
    }

    #[test]
    fn backup_checks_retain_budget_and_allow_correct_third_then_idempotent_match() {
        let words = synthetic_words();
        let mut draft =
            VaultDraft::from_entropy_for_network(Zeroizing::new([0; 32]), NetworkId::Mainnet)
                .unwrap();
        for remaining in [2, 1] {
            let previous = draft.positions;
            let mut wrong = Zeroizing::new(previous.map(|p| words[p as usize]));
            wrong[0] ^= 1;
            assert_eq!(
                draft.check_confirmation(wrong.as_slice()).unwrap(),
                BackupConfirmation::Mismatch {
                    attempts_remaining: remaining
                }
            );
            assert!(
                draft
                    .positions
                    .iter()
                    .all(|position| !previous.contains(position))
            );
            assert_eq!(
                draft
                    .positions
                    .iter()
                    .copied()
                    .collect::<BTreeSet<_>>()
                    .len(),
                3
            );
            assert_eq!(*draft.word_indices().unwrap(), words);
        }
        let correct = Zeroizing::new(draft.positions.map(|p| words[p as usize]));
        assert_eq!(
            draft.check_confirmation(correct.as_slice()).unwrap(),
            BackupConfirmation::Matched {
                attempts_remaining: 0
            }
        );
        assert_eq!(
            draft.check_confirmation(correct.as_slice()).unwrap(),
            BackupConfirmation::Matched {
                attempts_remaining: 0
            }
        );
        assert!(draft.confirm(correct.as_slice()).is_ok());
    }

    #[test]
    fn third_wrong_erases_and_changed_answers_cannot_use_a_verified_draft() {
        let words = synthetic_words();
        let make = || {
            VaultDraft::from_entropy_for_network(Zeroizing::new([0; 32]), NetworkId::Mainnet)
                .unwrap()
        };
        let mut draft = make();
        let correct = Zeroizing::new(draft.positions.map(|p| words[p as usize]));
        let mut wrong = Zeroizing::new(*correct);
        wrong.iter_mut().for_each(|word| *word ^= 1);
        for remaining in [2, 1] {
            assert_eq!(
                draft.check_confirmation(wrong.as_slice()).unwrap(),
                BackupConfirmation::Mismatch {
                    attempts_remaining: remaining
                }
            );
        }
        assert_eq!(
            draft.check_confirmation(wrong.as_slice()).unwrap(),
            BackupConfirmation::Exhausted
        );
        assert_eq!(**draft.material.entropy, [0; 32]);
        assert!(draft.word_indices().is_err());
        assert_eq!(
            draft.check_confirmation(correct.as_slice()).unwrap(),
            BackupConfirmation::Exhausted
        );
        assert!(matches!(
            draft.confirm(correct.as_slice()),
            Err(VaultError::InvalidConfirmation)
        ));
        let mut verified = make();
        let correct = Zeroizing::new(verified.positions.map(|p| words[p as usize]));
        assert!(matches!(
            verified.check_confirmation(correct.as_slice()),
            Ok(BackupConfirmation::Matched { .. })
        ));
        let mut changed = Zeroizing::new(*correct);
        changed[1] ^= 1;
        assert!(matches!(
            verified.confirm(changed.as_slice()),
            Err(VaultError::InvalidConfirmation)
        ));
        let unchecked = make();
        let correct = Zeroizing::new(unchecked.positions.map(|p| words[p as usize]));
        assert!(matches!(
            unchecked.confirm(correct.as_slice()),
            Err(VaultError::InvalidConfirmation)
        ));
    }

    #[test]
    fn malformed_checks_preserve_verified_state_and_remaining_budget() {
        let mut draft =
            VaultDraft::from_entropy_for_network(Zeroizing::new([0; 32]), NetworkId::Mainnet)
                .unwrap();
        let words = synthetic_words();
        let correct = Zeroizing::new(draft.positions.map(|p| words[p as usize]));
        assert!(draft.check_confirmation(&[2048; 3]).is_err());
        assert!(draft.check_confirmation(&[]).is_err());
        assert_eq!(
            draft.check_confirmation(correct.as_slice()).unwrap(),
            BackupConfirmation::Matched {
                attempts_remaining: 2
            }
        );
        assert!(draft.check_confirmation(&[2048; 3]).is_err());
        assert_eq!(
            draft.check_confirmation(correct.as_slice()).unwrap(),
            BackupConfirmation::Matched {
                attempts_remaining: 2
            }
        );
        let mut wrong = Zeroizing::new(*correct);
        wrong[2] ^= 1;
        assert_eq!(
            draft.check_confirmation(wrong.as_slice()).unwrap(),
            BackupConfirmation::Mismatch {
                attempts_remaining: 1
            }
        );
        assert!(!draft.confirmation_verified());
    }

    #[test]
    fn one_verified_custody_record_derives_both_networks_without_changing_mainnet() {
        let words = synthetic_words();
        let mainnet = confirmed_for_network(&words, NetworkId::Mainnet);
        let original = mainnet.protected_payload().unwrap();
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let expected = confirmed_for_network(&words, network)
                .account_export()
                .unwrap();
            let custody =
                VerifiedVaultCustody::from_protected_payload(original.as_slice()).unwrap();
            let derived = custody.derive_network_material(network);
            assert_eq!(derived.account_export().unwrap(), expected);
            assert_eq!(
                mainnet.protected_payload().unwrap().as_slice(),
                original.as_slice()
            );
        }
        assert_ne!(
            mainnet.account_export().unwrap().canonical_ufvk,
            VerifiedVaultCustody::from_protected_payload(original.as_slice())
                .unwrap()
                .derive_network_material(NetworkId::Testnet)
                .account_export()
                .unwrap()
                .canonical_ufvk,
        );
    }

    #[test]
    fn custody_record_validation_has_one_fixed_domain_before_network_derivation() {
        let words = synthetic_words();
        let foreign = confirmed_for_network(&words, NetworkId::Testnet)
            .protected_payload()
            .unwrap();
        assert!(matches!(
            VerifiedVaultCustody::from_protected_payload(foreign.as_slice()),
            Err(VaultError::InvalidPayload)
        ));
        let original = confirmed_for_network(&words, NetworkId::Mainnet)
            .protected_payload()
            .unwrap();
        for index in 0..PAYLOAD_BYTES {
            let mut corrupt = Zeroizing::new(*original);
            corrupt[index] ^= 1;
            assert!(
                VerifiedVaultCustody::from_protected_payload(corrupt.as_slice()).is_err(),
                "byte {index}"
            );
        }
    }

    #[test]
    fn payload_binds_every_header_entropy_and_account_byte() {
        let vault = confirmed(&synthetic_words());
        let payload = vault.protected_payload().unwrap();
        let restored = VaultMaterial::from_protected_payload(payload.as_slice()).unwrap();
        assert_eq!(
            restored.account_export().unwrap(),
            vault.account_export().unwrap()
        );
        assert!(VaultMaterial::from_protected_payload(&payload[..79]).is_err());
        let mut extended = Zeroizing::new(payload.to_vec());
        extended.push(0);
        assert!(VaultMaterial::from_protected_payload(&extended).is_err());
        for index in 0..PAYLOAD_BYTES {
            let mut corrupt = Zeroizing::new(*payload);
            corrupt[index] ^= 1;
            assert!(
                VaultMaterial::from_protected_payload(corrupt.as_slice()).is_err(),
                "byte {index}"
            );
        }
    }

    #[test]
    fn payload_round_trips_and_validates_its_encoded_network() {
        let words = synthetic_words();
        let testnet = confirmed_for_network(&words, NetworkId::Testnet);
        let mainnet = confirmed_for_network(&words, NetworkId::Mainnet);
        let testnet_export = testnet.account_export().unwrap();
        let mainnet_export = mainnet.account_export().unwrap();

        assert_eq!(testnet.network(), NetworkId::Testnet);
        assert_eq!(mainnet.network(), NetworkId::Mainnet);
        assert_ne!(
            testnet_export.account_commitment,
            mainnet_export.account_commitment
        );
        assert_ne!(testnet_export.canonical_ufvk, mainnet_export.canonical_ufvk);

        for vault in [testnet, mainnet] {
            let payload = vault.protected_payload().unwrap();
            let restored = VaultMaterial::from_protected_payload(payload.as_slice()).unwrap();
            assert_eq!(restored.network(), vault.network());
            assert_eq!(
                restored.account_export().unwrap(),
                vault.account_export().unwrap()
            );
        }
    }

    #[test]
    fn selected_network_accepts_only_its_own_valid_records() {
        let words = synthetic_words();
        for (encoded, other) in [
            (NetworkId::Testnet, NetworkId::Mainnet),
            (NetworkId::Mainnet, NetworkId::Testnet),
        ] {
            let payload = confirmed_for_network(&words, encoded)
                .protected_payload()
                .unwrap();
            let accepted =
                VaultMaterial::from_protected_payload_for_network(payload.as_slice(), encoded)
                    .unwrap();
            assert_eq!(accepted.network(), encoded);
            assert_eq!(
                VaultMaterial::from_protected_payload_for_network(payload.as_slice(), other).err(),
                Some(VaultError::NetworkMismatch)
            );
            // Integrity failures stay corrupt for either requested network.
            for index in 0..PAYLOAD_BYTES {
                let mut corrupt = Zeroizing::new(*payload);
                corrupt[index] ^= 1;
                for network in [encoded, other] {
                    assert_eq!(
                        VaultMaterial::from_protected_payload_for_network(
                            corrupt.as_slice(),
                            network
                        )
                        .err(),
                        Some(VaultError::InvalidPayload),
                        "byte {index}"
                    );
                }
            }
        }
    }

    #[test]
    fn payload_rejects_cross_network_commitment_relabelling() {
        let words = synthetic_words();
        let testnet = confirmed_for_network(&words, NetworkId::Testnet);
        let mainnet = confirmed_for_network(&words, NetworkId::Mainnet);
        let mut relabelled = testnet.protected_payload().unwrap();
        relabelled[10] = NetworkId::Mainnet as u8;
        assert!(matches!(
            VaultMaterial::from_protected_payload(relabelled.as_slice()),
            Err(VaultError::InvalidPayload)
        ));

        let mainnet_address = crate::derive_orchard_only_address(
            NetworkId::Mainnet,
            mainnet.seed().unwrap().as_slice(),
            [0; 11],
        )
        .unwrap();
        assert!(mainnet.verify_address(&mainnet_address).is_ok());
        assert_eq!(
            testnet.verify_address(&mainnet_address),
            Err(VaultAddressError::InvalidAddress)
        );
    }

    #[test]
    fn generated_entropy_and_recovery_produce_the_same_account() {
        let mut draft = VaultDraft::generate().unwrap();
        let words = draft.word_indices().unwrap();
        let answers = Zeroizing::new(draft.positions.map(|position| words[position as usize]));
        assert!(matches!(
            draft.check_confirmation(answers.as_slice()),
            Ok(BackupConfirmation::Matched { .. })
        ));
        let created = draft.confirm(answers.as_slice()).unwrap();
        let recovered = VaultDraft::restore(words.as_slice())
            .unwrap()
            .complete_restore()
            .unwrap();
        assert_eq!(
            created.account_export().unwrap(),
            recovered.account_export().unwrap()
        );
        assert_ne!(**created.entropy, [0; 32]);
        let export = created.account_export().unwrap();
        // New custody is always created in the canonical Mainnet record.
        assert_eq!(export.network, NetworkId::Mainnet);
        assert_eq!(export.account_index, 0);
    }

    #[test]
    fn export_is_the_fixed_orchard_sapling_and_transparent_account() {
        let vault = confirmed(&synthetic_words());
        let export = vault.account_export().unwrap();
        let context = SigningAccountContext::from_account_export(&export).unwrap();
        assert_eq!(context.account_export(), &export);
        assert_ne!(
            context.transparent_context().serialized_account_pubkey(),
            [0; 65]
        );
    }

    #[test]
    fn tex_context_hash_uses_the_export_derived_transparent_key() {
        let words = synthetic_words();
        let vault = confirmed(&words);
        let export = vault.account_export().unwrap();
        let context = confirmed(&words).into_signing_account_context().unwrap();
        let hash = crate::signing_account::compute_tex_context_commitment(
            export.network,
            export.account_index,
            export.account_commitment,
            &context.transparent_context().serialized_account_pubkey(),
        )
        .unwrap();
        assert_eq!(
            hash,
            [
                0x36, 0x27, 0x5e, 0x6a, 0xaf, 0x63, 0x96, 0xce, 0x51, 0x71, 0x92, 0xd4, 0x0b, 0x37,
                0x94, 0x14, 0x26, 0x7b, 0x79, 0x03, 0xdf, 0xec, 0x6c, 0x9a, 0xcd, 0xea, 0xe2, 0xfb,
                0x45, 0x48, 0xa6, 0x25,
            ]
        );
    }

    #[test]
    fn tex_context_hash_does_not_change_the_account_export() {
        let vault = confirmed(&synthetic_words());
        let before = vault.account_export().unwrap();
        let context = vault.process_viewing_identity().unwrap();
        let _ = crate::signing_account::compute_tex_context_commitment(
            before.network,
            before.account_index,
            before.account_commitment,
            &context
                .signing_account()
                .transparent_context()
                .serialized_account_pubkey(),
        )
        .unwrap();
        let after = vault.account_export().unwrap();
        assert_eq!(after, before);
    }

    #[test]
    fn signing_account_context_uses_the_protected_records_exact_network() {
        let words = synthetic_words();
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let vault = confirmed_for_network(&words, network);
            let export = vault.account_export().unwrap();
            let context = confirmed_for_network(&words, network)
                .into_signing_account_context()
                .unwrap();
            assert_eq!(context.account_context().network(), network);
            assert_eq!(
                context.account_context().account_commitment(),
                export.account_commitment
            );
        }
    }

    #[test]
    fn public_account_export_preserves_the_historical_protected_record() {
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let vault = confirmed_for_network(&synthetic_words(), network);
            let payload_before = vault.protected_payload().unwrap();
            let export = vault.account_export().unwrap();
            let context = SigningAccountContext::from_account_export(&export).unwrap();
            assert_eq!(context.account_context().network(), network);
            assert_eq!(*vault.protected_payload().unwrap(), *payload_before);
            assert_eq!(payload_before.len(), PAYLOAD_BYTES);
        }
    }

    #[test]
    fn protected_completion_rejects_substituted_sapling_or_transparent_viewing_keys() {
        use crate::native_operation::{NativeSpendOperation, SpendReviewBinding};
        use crate::spend_v2::{SpendPolicyV2, SpendScopeV2, validate_spend_v2};
        use vault_protocol::{Message, RequestId, SigningRequest, UrMessageType};
        use zcash_keys::keys::UnifiedFullViewingKey;

        let vault = confirmed(&synthetic_words());
        let correct = vault.account_export().unwrap();
        let params = crate::network_params(correct.network);
        let correct_ufvk = UnifiedFullViewingKey::decode(&params, &correct.canonical_ufvk).unwrap();
        let Message::SigningRequest(frozen) = Message::decode_for_ur_type(
            UrMessageType::SignRequest.as_str(),
            include_bytes!("../../../fixtures/native-vault/request.cbor"),
        )
        .unwrap() else {
            panic!("native vault fixture must be a signing request")
        };

        let begin = |account: AccountExport, request_id: u8| {
            let context = crate::AccountContext::from_account_export(&account).unwrap();
            let request = SigningRequest::new(
                RequestId::new([request_id; 32]),
                NetworkId::Testnet,
                account.account_commitment,
                frozen.pczt().to_vec(),
            )
            .unwrap();
            let validated = validate_spend_v2(
                SpendPolicyV2::provisional(NetworkId::Testnet),
                &request,
                &context,
                SpendScopeV2::Single,
            )
            .unwrap();
            let observed = SpendReviewBinding::from_bytes(
                *validated.request_id().as_bytes(),
                *validated.request_digest().as_bytes(),
                *validated.review_hash().as_bytes(),
                *validated.effect_hash(),
                *validated.shielded_sighash(),
            );
            NativeSpendOperation::begin(validated, observed).unwrap()
        };

        let operation = begin(correct.clone(), 0x98);
        let lease = *operation.lease_bytes();
        assert!(vault.finish_spend(operation, &lease).is_ok());

        let mut foreign_draft =
            VaultDraft::from_entropy_for_network(Zeroizing::new([1; 32]), NetworkId::Testnet)
                .unwrap();
        let foreign_words = foreign_draft.word_indices().unwrap();
        let foreign_answers = Zeroizing::new(
            foreign_draft
                .confirmation_positions()
                .map(|position| foreign_words[position as usize]),
        );
        assert!(matches!(
            foreign_draft.check_confirmation(foreign_answers.as_slice()),
            Ok(BackupConfirmation::Matched { .. })
        ));
        let foreign = foreign_draft.confirm(foreign_answers.as_slice()).unwrap();
        let foreign = foreign.account_export().unwrap();
        let foreign_ufvk = UnifiedFullViewingKey::decode(&params, &foreign.canonical_ufvk).unwrap();
        let foreign_transparent: [u8; 65] = foreign_ufvk
            .transparent()
            .unwrap()
            .serialize()
            .try_into()
            .unwrap();
        let correct_sapling = correct_ufvk.sapling().unwrap().to_bytes();
        let mut changed_diversifier = correct_sapling;
        changed_diversifier[96] ^= 1;
        let correct_transparent = correct_ufvk
            .transparent()
            .unwrap()
            .serialize()
            .try_into()
            .unwrap();
        for (index, sapling, transparent) in [
            (0, correct_sapling, foreign_transparent),
            (
                1,
                foreign_ufvk.sapling().unwrap().to_bytes(),
                correct_transparent,
            ),
            (2, changed_diversifier, correct_transparent),
        ] {
            let substituted_ufvk = Ufvk::try_from_items(vec![
                Fvk::Orchard(correct_ufvk.orchard().unwrap().to_bytes()),
                Fvk::Sapling(sapling),
                Fvk::P2pkh(transparent),
            ])
            .unwrap()
            .encode(&params.network_type());
            let substituted = AccountExport::new(
                correct.network,
                correct.account_index,
                correct.seed_fingerprint,
                substituted_ufvk,
            )
            .unwrap();
            assert_ne!(substituted.account_commitment, correct.account_commitment);
            let operation = begin(substituted, 0x9a + index);
            let lease = *operation.lease_bytes();
            assert_eq!(
                vault.finish_spend(operation, &lease),
                Err(VaultError::SigningFailed)
            );
        }
    }
}
