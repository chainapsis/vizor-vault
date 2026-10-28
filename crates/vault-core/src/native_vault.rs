//! Native-only recovery material for the account-zero custody profile.
//!
//! Payloads are plaintext until a platform adapter protects them. They must
//! never be serialized through Dart, logged, or stored without authentication.

use std::collections::{BTreeMap, BTreeSet};

use bip39::{Language, Mnemonic};
use sha2::{Digest as _, Sha256};
use vault_protocol::{
    AccountCapabilities, AccountExport, AccountPairingEnvelopeV1, IndependentBatchResponse,
    LinkedTexResponse, SeedFingerprint, SigningResponse, TexAccountExtension, TexCapabilities,
    TransparentOperationResponse, independent_spend_bundle::IndependentSpendBundleResponse,
};
use zcash_address::unified::{Encoding, Fvk, Ufvk};
use zcash_protocol::consensus::Parameters as _;
use zeroize::{Zeroize, Zeroizing};

use crate::{
    FullViewingKey, NetworkId,
    native_operation::{
        CompletedSigningRound, ComputedSigningPrefix, NativeIndependentBatchOperation,
        NativeIndependentSpendBundleOperation, NativeLinkedTexOperation, NativeOperation,
        NativeSigningRoundLimits, NativeSigningRoundOperation, NativeSpendOperation,
        NativeTransparentOperation, PreparedSigningRound, SigningRoundFinishError,
        SigningRoundPrepareError,
    },
    transparent_inputs::{TransparentAccountContext, TransparentChildId},
    transparent_operation::TransparentOperationContext,
};

pub const WORD_COUNT: usize = 24;
pub const CONFIRMATION_COUNT: usize = 3;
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
    InvalidDiceRoll,
    DiceRollLimit,
    InsufficientDiceRolls,
    BiasedDiceRolls,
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
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum VaultDraftOrigin {
    Created,
    Restored,
}

/// No Debug, Clone, serialization, or seed accessor is provided.
pub struct VaultMaterial {
    entropy: Zeroizing<[u8; 32]>,
    network: NetworkId,
}

/// Authenticated custody in the single canonical record domain. The record's
/// Mainnet commitment validates storage; transaction network selection is a
/// separate explicit derivation step and never changes protected bytes.
pub struct VerifiedVaultCustody {
    entropy: Zeroizing<[u8; 32]>,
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
    legacy_account: crate::AccountContext,
    paired_account: crate::AccountContext,
    tex_extension: TexAccountExtension,
    transparent_operation: TransparentOperationContext,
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
    seed: Option<Zeroizing<[u8; 64]>>,
    orchard_sk: Option<Zeroizing<[u8; 32]>>,
}

/// Operation-local prepared keys. Only byte encodings owned by this crate are
/// retained; dependency key objects are reconstructed at the signing boundary.
pub(crate) struct PreparedOperationSigningKeys {
    orchard_sk: Zeroizing<[u8; 32]>,
    transparent_children: BTreeMap<TransparentChildId, Box<Zeroizing<[u8; 32]>>>,
}

#[cfg(all(test, feature = "native-vault"))]
thread_local! {
    static FRESH_SIGNING_CONTEXT_DERIVATIONS: std::cell::Cell<usize> = const {
        std::cell::Cell::new(0)
    };
}

#[cfg(all(test, feature = "native-vault"))]
pub(crate) fn reset_fresh_signing_context_derivations() {
    FRESH_SIGNING_CONTEXT_DERIVATIONS.with(|count| count.set(0));
}

#[cfg(all(test, feature = "native-vault"))]
pub(crate) fn fresh_signing_context_derivations() -> usize {
    FRESH_SIGNING_CONTEXT_DERIVATIONS.with(std::cell::Cell::get)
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

    fn into_pairing(mut self) -> Result<TemporaryAccountPairingEnvelope, VaultError> {
        let export = self.0.take().expect("temporary account export is present");
        AccountPairingEnvelopeV1::new(export)
            .map(TemporaryAccountPairingEnvelope::new)
            .map_err(|_| VaultError::DerivationFailed)
    }

    fn into_export(mut self) -> AccountExport {
        self.0.take().expect("temporary account export is present")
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

/// Keeps a locally derived pairing envelope private and clears its UFVK on
/// every exit path.
struct TemporaryAccountPairingEnvelope(AccountPairingEnvelopeV1);

impl TemporaryAccountPairingEnvelope {
    fn new(envelope: AccountPairingEnvelopeV1) -> Self {
        Self(envelope)
    }

    fn envelope(&self) -> &AccountPairingEnvelopeV1 {
        &self.0
    }
}

impl Drop for TemporaryAccountPairingEnvelope {
    fn drop(&mut self) {
        self.0.base_account.canonical_ufvk.zeroize();
        #[cfg(all(test, feature = "native-vault"))]
        record_temporary_ufvk_cleanup(self.0.base_account.canonical_ufvk.is_empty());
    }
}

impl FreshVaultSigningContext {
    pub(crate) fn from_material(
        material: VaultMaterial,
        passphrase: Option<&crate::passphrase::NativePassphrase>,
    ) -> Result<Self, VaultError> {
        #[cfg(all(test, feature = "native-vault"))]
        FRESH_SIGNING_CONTEXT_DERIVATIONS.with(|count| count.set(count.get() + 1));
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
        let orchard_sk = Zeroizing::new(*orchard.to_bytes());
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
            && match account.transparent_account_pubkey() {
                None => account.account_commitment() == binding.legacy_account_commitment,
                Some(pubkey) => {
                    account.account_commitment() == binding.paired_account_commitment
                        && pubkey == binding.transparent_account_pubkey
                }
            }
    }

    pub(crate) fn verify_transparent_context(&self, context: &TransparentAccountContext) -> bool {
        let binding = &self.identity.binding;
        context.network() == binding.network
            && context.account_commitment() == binding.paired_account_commitment
            && context.seed_fingerprint() == binding.seed_fingerprint
            && context.serialized_account_pubkey() == binding.transparent_account_pubkey
    }

    pub(crate) fn verify_operation_context(&self, context: &TransparentOperationContext) -> bool {
        let base = &context.paired_account().base_account;
        self.verify_account(context.account_context())
            && base.network == self.identity.binding.network
            && base.account_index == self.identity.binding.account_index
            && base.account_commitment == self.identity.binding.paired_account_commitment
            && *base.seed_fingerprint.as_bytes() == self.identity.binding.seed_fingerprint
    }

    pub(crate) fn prepare_signing_keys(
        &mut self,
        children: BTreeSet<TransparentChildId>,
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
                let key = account
                    .derive_secret_key(child.scope.key_scope(), index)
                    .map_err(|_| VaultError::DerivationFailed)?;
                if secp256k1::PublicKey::from_secret_key(&key).serialize() != child.pubkey {
                    return Err(VaultError::DerivationFailed);
                }
                transparent_children.insert(child, Box::new(Zeroizing::new(key.to_secret_bytes())));
            }
            transparent_children
        };
        let orchard_sk = self.orchard_sk.take().ok_or(VaultError::SigningFailed)?;
        self.seed.take();
        Ok(PreparedOperationSigningKeys {
            orchard_sk,
            transparent_children,
        })
    }
}

impl PreparedOperationSigningKeys {
    pub(crate) fn orchard_spending_key(&self) -> Result<orchard::keys::SpendingKey, VaultError> {
        Option::from(orchard::keys::SpendingKey::from_bytes(*self.orchard_sk))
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
    legacy_account_commitment: vault_protocol::AccountCommitment,
    paired_account_commitment: vault_protocol::AccountCommitment,
    orchard_fvk: [u8; 96],
    base_account_capabilities: u32,
    seed_fingerprint: [u8; 32],
    transparent_account_pubkey: [u8; 65],
    tex_context_commitment: vault_protocol::TexContextCommitment,
    tex_capabilities: u32,
}

impl VaultProcessViewingIdentity {
    pub fn legacy_account(&self) -> &crate::AccountContext {
        &self.legacy_account
    }

    pub fn paired_account(&self) -> &crate::AccountContext {
        &self.paired_account
    }

    pub fn tex_extension(&self) -> &TexAccountExtension {
        &self.tex_extension
    }

    pub fn transparent_operation(&self) -> &TransparentOperationContext {
        &self.transparent_operation
    }

    /// Reconstructs an explicitly requested disclosure from viewing data only.
    /// No seed or passphrase is retained or re-derived for account connection.
    fn viewing_export(&self, paired: bool) -> Result<AccountExport, VaultError> {
        let binding = &self.binding;
        let mut receivers = vec![Fvk::Orchard(binding.orchard_fvk)];
        if paired {
            receivers.push(Fvk::P2pkh(binding.transparent_account_pubkey));
        }
        let canonical = Ufvk::try_from_items(receivers)
            .map_err(|_| VaultError::DerivationFailed)?
            .encode(&crate::network_params(binding.network).network_type());
        let capabilities = AccountCapabilities::new(if paired {
            binding.base_account_capabilities
        } else {
            AccountCapabilities::LEGACY_ORDINARY_MASK
        })
        .map_err(|_| VaultError::DerivationFailed)?;
        let mut export = AccountExport::new(
            binding.network,
            binding.account_index,
            SeedFingerprint::new(binding.seed_fingerprint),
            canonical,
            capabilities,
        )
        .map_err(|_| VaultError::DerivationFailed)?;
        let (bound, context) = if paired {
            (binding.paired_account_commitment, &self.paired_account)
        } else {
            (binding.legacy_account_commitment, &self.legacy_account)
        };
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
        self.viewing_export(false)
    }

    /// The canonical Orchard + transparent kind-9 envelope. Disclosure policy
    /// and lifetime belong to the caller's selected native viewing lease.
    pub fn account_pairing_envelope(&self) -> Result<AccountPairingEnvelopeV1, VaultError> {
        AccountPairingEnvelopeV1::new(self.viewing_export(true)?)
            .map_err(|_| VaultError::DerivationFailed)
    }

    /// Derives either exact context retained by installed paired wallets.
    /// The process identity and its immutable signing binding stay canonical.
    pub fn transparent_operation_projection(
        &self,
        one_time_enabled: bool,
    ) -> Result<TransparentOperationContext, VaultError> {
        let mut pairing = TemporaryAccountPairingEnvelope::new(self.account_pairing_envelope()?);
        if !one_time_enabled {
            pairing.0.base_account.capabilities.0 &= !AccountCapabilities::SIGN_ONE_TIME_IVK_V1;
        }
        TransparentOperationContext::from_pairing(pairing.envelope())
            .map_err(|_| VaultError::DerivationFailed)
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
        entropy: Zeroizing::new([0; 32]),
        network,
    }
    .process_viewing_identity_from_seed(seed)
}

impl VaultDraft {
    pub fn generate() -> Result<Self, VaultError> {
        Self::generate_for_network(NetworkId::Testnet)
    }

    pub fn generate_for_network(network: NetworkId) -> Result<Self, VaultError> {
        let mut entropy = Zeroizing::new([0; 32]);
        getrandom::fill(entropy.as_mut()).map_err(|_| VaultError::EntropyUnavailable)?;
        Self::from_entropy_for_network(entropy, network)
    }

    /// Word indices avoid building an immutable full-phrase string in an IME.
    pub fn restore(words: &[u16]) -> Result<Self, VaultError> {
        Self::restore_for_network(words, NetworkId::Testnet)
    }

    pub fn restore_for_network(words: &[u16], network: NetworkId) -> Result<Self, VaultError> {
        if words.len() != WORD_COUNT || words.iter().any(|word| *word >= 2048) {
            return Err(VaultError::InvalidWords);
        }
        // Decode the first 256 bits; the final 8 bits are the BIP39 checksum.
        let mut entropy = Zeroizing::new([0; 32]);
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

    pub(crate) fn from_entropy_for_network(
        entropy: Zeroizing<[u8; 32]>,
        network: NetworkId,
    ) -> Result<Self, VaultError> {
        Self::new(
            VaultMaterial { entropy, network },
            VaultDraftOrigin::Created,
        )
    }

    fn new(material: VaultMaterial, origin: VaultDraftOrigin) -> Result<Self, VaultError> {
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
            if !positions[..filled].contains(&candidate) {
                positions[filled] = candidate;
                filled += 1;
                if filled == CONFIRMATION_COUNT {
                    return Ok(Self {
                        material,
                        positions,
                        origin,
                    });
                }
            }
        }
        Err(VaultError::EntropyUnavailable)
    }

    pub fn word_indices(&self) -> Result<Zeroizing<[u16; WORD_COUNT]>, VaultError> {
        self.material.word_indices()
    }

    pub fn confirmation_positions(&self) -> &[u8; CONFIRMATION_COUNT] {
        &self.positions
    }

    /// A wrong confirmation consumes the draft, as does a successful one.
    pub fn confirm(self, answers: &[u16]) -> Result<VaultMaterial, VaultError> {
        let words = self.material.word_indices()?;
        if answers.len() != CONFIRMATION_COUNT
            || self
                .positions
                .iter()
                .zip(answers)
                .any(|(position, answer)| words[*position as usize] != *answer)
        {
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
    pub const fn network(&self) -> NetworkId {
        self.network
    }

    fn mnemonic(&self) -> Result<Mnemonic, VaultError> {
        // The pinned dependency clears its owned word indices on Drop.
        Mnemonic::from_entropy(self.entropy.as_slice()).map_err(|_| VaultError::DerivationFailed)
    }

    fn seed(&self) -> Result<Zeroizing<[u8; 64]>, VaultError> {
        self.seed_with_normalized_passphrase("")
    }

    fn seed_with_normalized_passphrase(
        &self,
        normalized_passphrase: &str,
    ) -> Result<Zeroizing<[u8; 64]>, VaultError> {
        Ok(Zeroizing::new(
            self.mnemonic()?.to_seed_normalized(normalized_passphrase),
        ))
    }

    fn seed_with_passphrase(
        &self,
        passphrase: &crate::passphrase::NativePassphrase,
    ) -> Result<Zeroizing<[u8; 64]>, VaultError> {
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
        self.account_export_from_key(seed, &key)
    }

    fn account_export_from_key(
        &self,
        seed: &[u8],
        key: &orchard::keys::SpendingKey,
    ) -> Result<AccountExport, VaultError> {
        let params = crate::network_params(self.network);
        // Receiver set must not depend on Cargo feature unification with a host.
        let ufvk = Ufvk::try_from_items(vec![Fvk::Orchard(FullViewingKey::from(key).to_bytes())])
            .map_err(|_| VaultError::DerivationFailed)?
            .encode(&params.network_type());
        let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(seed)
            .ok_or(VaultError::DerivationFailed)?;
        let capabilities = AccountCapabilities::new(
            AccountCapabilities::VERIFY_ORCHARD_RECEIVE | AccountCapabilities::SIGN_IRONWOOD,
        )
        .map_err(|_| VaultError::DerivationFailed)?;
        AccountExport::new(
            self.network,
            0,
            SeedFingerprint::new(fingerprint.to_bytes()),
            ufvk,
            capabilities,
        )
        .map_err(|_| VaultError::DerivationFailed)
    }

    fn paired_account_export_from_seed(&self, seed: &[u8]) -> Result<AccountExport, VaultError> {
        let key = crate::derive_spending_key(self.network, seed)
            .map_err(|_| VaultError::DerivationFailed)?;
        let transparent = transparent::keys::AccountPrivKey::from_seed(
            &crate::network_params(self.network),
            seed,
            zip32::AccountId::ZERO,
        )
        .map_err(|_| VaultError::DerivationFailed)?;
        self.paired_account_export_from_keys(seed, &key, &transparent)
    }

    fn paired_account_export_from_keys(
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
        let ufvk = Ufvk::try_from_items(vec![
            Fvk::Orchard(FullViewingKey::from(key).to_bytes()),
            Fvk::P2pkh(transparent_account_pubkey),
        ])
        .map_err(|_| VaultError::DerivationFailed)?
        .encode(&params.network_type());
        let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(seed)
            .ok_or(VaultError::DerivationFailed)?;
        let capabilities = AccountCapabilities::new(
            AccountCapabilities::LEGACY_ORDINARY_MASK
                | AccountCapabilities::SIGN_SHARED_SPEND_V2
                | AccountCapabilities::SIGN_ONE_TIME_IVK_V1,
        )
        .map_err(|_| VaultError::DerivationFailed)?;
        AccountExport::new(
            self.network,
            0,
            SeedFingerprint::new(fingerprint.to_bytes()),
            ufvk,
            capabilities,
        )
        .map_err(|_| VaultError::DerivationFailed)
    }

    fn tex_account_extension_from_seed(
        &self,
        seed: &[u8],
        ordinary_account_commitment: vault_protocol::AccountCommitment,
    ) -> Result<TexAccountExtension, VaultError> {
        let transparent = transparent::keys::AccountPrivKey::from_seed(
            &crate::network_params(self.network),
            seed,
            zip32::AccountId::ZERO,
        )
        .map_err(|_| VaultError::DerivationFailed)?;
        self.tex_account_extension_from_transparent(&transparent, ordinary_account_commitment)
    }

    fn tex_account_extension_from_transparent(
        &self,
        transparent: &transparent::keys::AccountPrivKey,
        ordinary_account_commitment: vault_protocol::AccountCommitment,
    ) -> Result<TexAccountExtension, VaultError> {
        let transparent_account_pubkey = transparent
            .to_account_pubkey()
            .serialize()
            .as_slice()
            .try_into()
            .map_err(|_| VaultError::DerivationFailed)?;
        let capabilities = TexCapabilities::new(TexCapabilities::SIGN_LINKED_TEX)
            .map_err(|_| VaultError::DerivationFailed)?;
        TexAccountExtension::new(
            self.network,
            0,
            ordinary_account_commitment,
            transparent_account_pubkey,
            capabilities,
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

    /// Canonical kind-9 base account. Unlike the historical kind-1 export,
    /// this binds both the Orchard FVK and ZIP 316 P2PKH account key.
    pub fn paired_account_export(&self) -> Result<AccountExport, VaultError> {
        let seed = self.seed()?;
        self.paired_account_export_from_seed(seed.as_slice())
    }

    pub fn paired_account_export_with_passphrase(
        &self,
        passphrase: &crate::passphrase::NativePassphrase,
    ) -> Result<AccountExport, VaultError> {
        let seed = self.seed_with_passphrase(passphrase)?;
        self.paired_account_export_from_seed(seed.as_slice())
    }

    /// Derives the linked-TEX viewing and routing extension for this exact
    /// ordinary account on the protected record's network. The extension grants
    /// no signing authority.
    pub fn tex_account_extension(&self) -> Result<TexAccountExtension, VaultError> {
        let seed = self.seed()?;
        self.tex_account_extension_from_selected_seed(seed.as_slice())
    }

    pub fn tex_account_extension_with_passphrase(
        &self,
        passphrase: &crate::passphrase::NativePassphrase,
    ) -> Result<TexAccountExtension, VaultError> {
        let seed = self.seed_with_passphrase(passphrase)?;
        self.tex_account_extension_from_selected_seed(seed.as_slice())
    }

    fn tex_account_extension_from_selected_seed(
        &self,
        seed: &[u8],
    ) -> Result<TexAccountExtension, VaultError> {
        let export = self.account_export_from_seed(seed)?;
        let ordinary_account_commitment = export.account_commitment;
        // The extension needs only the commitment. Erase the transient UFVK on
        // success and on every later error path.
        let _canonical = Zeroizing::new(export.canonical_ufvk);
        self.tex_account_extension_from_seed(seed, ordinary_account_commitment)
    }

    /// Builds one authenticated pairing payload around the exact canonical
    /// Orchard-plus-P2PKH kind-9 account derived from this custody material.
    pub fn account_pairing_envelope(
        &self,
        base_account: AccountExport,
    ) -> Result<AccountPairingEnvelopeV1, VaultError> {
        let base_account = TemporaryAccountExport::new(base_account);
        let seed = self.seed()?;
        self.account_pairing_envelope_from_seed(base_account, seed.as_slice())
    }

    pub fn account_pairing_envelope_with_passphrase(
        &self,
        base_account: AccountExport,
        passphrase: &crate::passphrase::NativePassphrase,
    ) -> Result<AccountPairingEnvelopeV1, VaultError> {
        let base_account = TemporaryAccountExport::new(base_account);
        let seed = self.seed_with_passphrase(passphrase)?;
        self.account_pairing_envelope_from_seed(base_account, seed.as_slice())
    }

    fn account_pairing_envelope_from_seed(
        &self,
        base_account: TemporaryAccountExport,
        seed: &[u8],
    ) -> Result<AccountPairingEnvelopeV1, VaultError> {
        let expected = TemporaryAccountExport::new(self.paired_account_export_from_seed(seed)?);
        if base_account.export() != expected.export() {
            return Err(VaultError::DerivationFailed);
        }

        AccountPairingEnvelopeV1::new(base_account.into_export())
            .map_err(|_| VaultError::DerivationFailed)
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
        let historical = TemporaryAccountExport::new(self.account_export_from_key(seed, orchard)?);
        let historical_network = historical.export().network;
        let historical_commitment = historical.export().account_commitment;
        let legacy_account = crate::AccountContext::from_ufvk(
            historical_network,
            historical.export().canonical_ufvk.as_str(),
            historical_commitment,
        )
        .map_err(|_| VaultError::DerivationFailed)?;

        let paired = TemporaryAccountExport::new(self.paired_account_export_from_keys(
            seed,
            orchard,
            transparent,
        )?)
        .into_pairing()?;
        let paired_account = crate::AccountContext::from_pairing_envelope(paired.envelope())
            .map_err(|_| VaultError::DerivationFailed)?;
        let transparent_operation = TransparentOperationContext::from_pairing(paired.envelope())
            .map_err(|_| VaultError::DerivationFailed)?;
        let tex_extension =
            self.tex_account_extension_from_transparent(transparent, historical_commitment)?;
        let transparent_account_pubkey = paired_account
            .transparent_account_pubkey()
            .ok_or(VaultError::DerivationFailed)?;
        if tex_extension.transparent_account_pubkey != transparent_account_pubkey {
            return Err(VaultError::DerivationFailed);
        }
        let paired_base = &paired.envelope().base_account;
        let binding = VaultViewingIdentityBinding {
            network: paired_base.network,
            account_index: paired_base.account_index,
            legacy_account_commitment: historical_commitment,
            paired_account_commitment: paired_base.account_commitment,
            orchard_fvk: legacy_account.orchard_fvk.to_bytes(),
            base_account_capabilities: paired_base.capabilities.0,
            seed_fingerprint: *paired_base.seed_fingerprint.as_bytes(),
            transparent_account_pubkey,
            tex_context_commitment: tex_extension.tex_context_commitment,
            tex_capabilities: tex_extension.capabilities.0,
        };
        Ok(VaultProcessViewingIdentity {
            legacy_account,
            paired_account,
            tex_extension,
            transparent_operation,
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
        let canonical = Zeroizing::new(export.canonical_ufvk);
        crate::AccountContext::from_ufvk(
            export.network,
            canonical.as_str(),
            export.account_commitment,
        )
        .map_err(|_| VaultError::DerivationFailed)
    }

    /// Consumes authenticated material into the ordinary review context and
    /// its linked-TEX extension on the protected record's network. Both
    /// identities are derived from the same short-lived seed.
    pub fn into_linked_tex_review_context(
        self,
    ) -> Result<(crate::AccountContext, TexAccountExtension), VaultError> {
        let seed = self.seed()?;
        let export = self.account_export_from_seed(seed.as_slice())?;
        let network = export.network;
        let ordinary_account_commitment = export.account_commitment;
        // Own and erase the transient UFVK regardless of which later
        // derivation or validation step fails.
        let canonical = Zeroizing::new(export.canonical_ufvk);
        let extension =
            self.tex_account_extension_from_seed(seed.as_slice(), ordinary_account_commitment)?;
        let context = crate::AccountContext::from_ufvk(
            network,
            canonical.as_str(),
            ordinary_account_commitment,
        )
        .map_err(|_| VaultError::DerivationFailed)?;
        Ok((context, extension))
    }

    /// Consumes authenticated material into the paired public context used by
    /// general transparent operations. All public components are derived from
    /// one freshly materialized seed on either supported network.
    pub fn into_transparent_operation_context(
        self,
    ) -> Result<TransparentOperationContext, VaultError> {
        let seed = self.seed()?;
        let base =
            TemporaryAccountExport::new(self.paired_account_export_from_seed(seed.as_slice())?);
        let paired = TemporaryAccountPairingEnvelope::new(
            self.account_pairing_envelope_from_seed(base, seed.as_slice())?,
        );
        TransparentOperationContext::from_pairing(paired.envelope())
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
        let account = TemporaryAccountExport::new(self.account_export()?);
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
        let mut entropy = Zeroizing::new([0; 32]);
        entropy.copy_from_slice(&payload[16..48]);
        let material = Self { entropy, network };
        let account = TemporaryAccountExport::new(material.account_export()?);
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
        let operation_commitment = operation.account_commitment();
        let legacy = TemporaryAccountExport::new(self.account_export_from_seed(seed)?);
        let paired = TemporaryAccountExport::new(self.paired_account_export_from_seed(seed)?);
        let legacy_commitment = legacy.export().account_commitment;
        let paired_commitment = paired.export().account_commitment;
        if operation_commitment != legacy_commitment && operation_commitment != paired_commitment {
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

    /// Consumes one bounded independent schema-2 bundle after one protected
    /// record read. One ephemeral seed revalidates every member before any
    /// member signs, and no partial response can escape.
    pub fn finish_independent_spend_bundle(
        self,
        operation: NativeIndependentSpendBundleOperation,
        lease: &[u8; 32],
    ) -> Result<IndependentSpendBundleResponse, VaultError> {
        if !operation.matches_lease(lease) {
            return Err(VaultError::SigningFailed);
        }
        let context = FreshVaultSigningContext::from_material(self, None)?;
        operation
            .finish_with_context(lease, context)
            .map_err(|_| VaultError::SigningFailed)
    }

    pub fn finish_independent_spend_bundle_with_passphrase(
        self,
        operation: NativeIndependentSpendBundleOperation,
        lease: &[u8; 32],
        passphrase: &crate::passphrase::NativePassphrase,
    ) -> Result<IndependentSpendBundleResponse, VaultError> {
        if !operation.matches_lease(lease) {
            return Err(VaultError::SigningFailed);
        }
        let context = FreshVaultSigningContext::from_material(self, Some(passphrase))?;
        operation
            .finish_with_context(lease, context)
            .map_err(|_| VaultError::SigningFailed)
    }

    /// Consumes one exact linked TEX pair after one protected retrieval. No
    /// step response is returned unless both signatures are produced.
    pub fn finish_linked_tex(
        &self,
        operation: NativeLinkedTexOperation,
        lease: &[u8; 32],
    ) -> Result<LinkedTexResponse, VaultError> {
        let seed = self.seed()?;
        self.finish_linked_tex_from_seed(operation, lease, seed.as_slice())
    }

    pub fn finish_linked_tex_with_passphrase(
        &self,
        operation: NativeLinkedTexOperation,
        lease: &[u8; 32],
        passphrase: &crate::passphrase::NativePassphrase,
    ) -> Result<LinkedTexResponse, VaultError> {
        let seed = self.seed_with_passphrase(passphrase)?;
        self.finish_linked_tex_from_seed(operation, lease, seed.as_slice())
    }

    fn finish_linked_tex_from_seed(
        &self,
        operation: NativeLinkedTexOperation,
        lease: &[u8; 32],
        seed: &[u8],
    ) -> Result<LinkedTexResponse, VaultError> {
        let account = TemporaryAccountExport::new(self.account_export_from_seed(seed)?);
        if operation.account_commitment() != account.export().account_commitment {
            return Err(VaultError::SigningFailed);
        }
        operation
            .finish(lease, seed)
            .map_err(|_| VaultError::SigningFailed)
    }

    /// Consumes one general transparent operation after one protected read.
    /// No member response escapes unless the complete operation signs.
    pub fn finish_transparent_operation(
        &self,
        operation: NativeTransparentOperation,
        lease: &[u8; 32],
    ) -> Result<TransparentOperationResponse, VaultError> {
        let seed = self.seed()?;
        self.finish_transparent_operation_from_seed(operation, lease, seed.as_slice())
    }

    pub fn finish_transparent_operation_with_passphrase(
        &self,
        operation: NativeTransparentOperation,
        lease: &[u8; 32],
        passphrase: &crate::passphrase::NativePassphrase,
    ) -> Result<TransparentOperationResponse, VaultError> {
        let seed = self.seed_with_passphrase(passphrase)?;
        self.finish_transparent_operation_from_seed(operation, lease, seed.as_slice())
    }

    fn finish_transparent_operation_from_seed(
        &self,
        operation: NativeTransparentOperation,
        lease: &[u8; 32],
        seed: &[u8],
    ) -> Result<TransparentOperationResponse, VaultError> {
        let account = TemporaryAccountExport::new(self.paired_account_export_from_seed(seed)?);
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
            *seed,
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
        let expected_legacy = material.account_export().unwrap();
        let expected_paired = material.paired_account_export().unwrap();

        reset_temporary_ufvk_cleanup();
        let payload = material.protected_payload().unwrap();
        assert_eq!(
            &payload[48..],
            expected_legacy.account_commitment.as_bytes()
        );

        let restored = VaultMaterial::from_protected_payload(payload.as_slice()).unwrap();
        let identity = restored.process_viewing_identity().unwrap();
        assert_eq!(
            identity.legacy_account().account_commitment(),
            expected_legacy.account_commitment
        );
        assert_eq!(
            identity.paired_account().account_commitment(),
            expected_paired.account_commitment
        );
        assert_eq!(identity.legacy_account().network(), expected_legacy.network);
        assert_eq!(identity.paired_account().network(), expected_paired.network);

        let (drops, bad) = temporary_ufvk_cleanup();
        assert_eq!(drops, 4, "payload, reload, and both identity exports clear");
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
    fn pairing_comparison_clears_expected_and_rejected_base_ufvks() {
        let material = confirmed(&synthetic_words());
        let rejected_base = material.account_export().unwrap();

        reset_temporary_ufvk_cleanup();
        assert!(matches!(
            material.account_pairing_envelope(rejected_base),
            Err(VaultError::DerivationFailed)
        ));
        assert_eq!(temporary_ufvk_cleanup(), (2, 0));

        let accepted_base = material.paired_account_export().unwrap();
        reset_temporary_ufvk_cleanup();
        let envelope = material.account_pairing_envelope(accepted_base).unwrap();
        assert_eq!(temporary_ufvk_cleanup(), (1, 0));
        assert_eq!(
            envelope.base_account.account_commitment,
            material.paired_account_export().unwrap().account_commitment
        );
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
            assert_eq!(composed_view.paired_account().network(), network);
            assert_eq!(*before, *vault.protected_payload().unwrap());
        }
    }

    #[test]
    fn passphrase_pairing_is_bound_to_the_derived_account() {
        let passphrase = native_passphrase("context only");
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let vault = confirmed_for_network(&synthetic_words(), network);
            let extended = vault
                .paired_account_export_with_passphrase(&passphrase)
                .unwrap();
            let envelope = vault
                .account_pairing_envelope_with_passphrase(extended, &passphrase)
                .unwrap();
            let view = vault
                .process_viewing_identity_with_passphrase(&passphrase)
                .unwrap();
            assert_eq!(envelope.base_account.network, network);
            assert_eq!(
                envelope.base_account.account_commitment,
                view.paired_account().account_commitment()
            );
        }
    }

    #[test]
    fn viewing_only_exports_match_seed_exports_after_custody_is_dropped() {
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            for text in [None, Some(""), Some("hidden"), Some("é")] {
                let vault = confirmed_for_network(&synthetic_words(), network);
                let passphrase = text.map(native_passphrase);
                let (ordinary, paired, tex, view) = match passphrase.as_ref() {
                    Some(secret) => (
                        vault.account_export_with_passphrase(secret).unwrap(),
                        vault.paired_account_export_with_passphrase(secret).unwrap(),
                        vault.tex_account_extension_with_passphrase(secret).unwrap(),
                        vault
                            .into_process_viewing_identity_with_passphrase(secret)
                            .unwrap(),
                    ),
                    None => (
                        vault.account_export().unwrap(),
                        vault.paired_account_export().unwrap(),
                        vault.tex_account_extension().unwrap(),
                        vault.into_process_viewing_identity().unwrap(),
                    ),
                };
                drop(passphrase);
                assert_eq!(view.account_export().unwrap(), ordinary);
                let envelope = view.account_pairing_envelope().unwrap();
                assert_eq!(envelope.base_account, paired);
                assert_eq!(view.tex_extension(), &tex);
                let expected = vault_protocol::Message::AccountPairingEnvelopeV1(Box::new(
                    AccountPairingEnvelopeV1::new(paired).unwrap(),
                ))
                .encode()
                .unwrap();
                assert_eq!(
                    vault_protocol::Message::AccountPairingEnvelopeV1(Box::new(envelope))
                        .encode()
                        .unwrap(),
                    expected
                );
            }
        }
    }

    #[test]
    fn viewing_export_rechecks_the_bound_commitment_before_disclosure() {
        let mut view = confirmed(&synthetic_words())
            .into_process_viewing_identity()
            .unwrap();
        view.binding.paired_account_commitment = view.binding.legacy_account_commitment;
        assert!(view.account_pairing_envelope().is_err());
        view.binding.legacy_account_commitment = view.paired_account.account_commitment();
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
            assert_ne!(
                first.legacy_account().account_commitment(),
                first.paired_account().account_commitment()
            );
            assert_eq!(
                first.paired_account().account_commitment(),
                substituted.paired_account().account_commitment()
            );
            substituted.binding.transparent_account_pubkey[1] ^= 1;
            assert!(!first.matches(&substituted));
            assert_eq!(
                first.paired_account().account_commitment(),
                substituted.paired_account().account_commitment()
            );
            substituted.binding.transparent_account_pubkey[1] ^= 1;
            substituted.binding.base_account_capabilities ^=
                AccountCapabilities::SIGN_SHARED_SPEND_V2;
            assert!(!first.matches(&substituted));
            assert_eq!(
                first.paired_account().account_commitment(),
                substituted.paired_account().account_commitment()
            );
        }
    }

    #[test]
    fn current_pairing_advertises_one_time_only_for_the_canonical_selected_profile() {
        let required = AccountCapabilities::LEGACY_ORDINARY_MASK
            | AccountCapabilities::SIGN_SHARED_SPEND_V2
            | AccountCapabilities::SIGN_ONE_TIME_IVK_V1;
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let vault = confirmed_for_network(&synthetic_words(), network);
            let view = vault.process_viewing_identity().unwrap();
            let pairing = view.account_pairing_envelope().unwrap();
            assert_eq!(pairing.base_account.capabilities.0, required);
            assert!(
                !pairing
                    .base_account
                    .capabilities
                    .supports(AccountCapabilities::SIGN_INDEPENDENT_SPEND_BUNDLE_V1)
            );
            assert_eq!(
                view.account_export().unwrap().capabilities.0,
                AccountCapabilities::LEGACY_ORDINARY_MASK
            );
            assert_eq!(
                view.tex_extension().capabilities.0,
                TexCapabilities::SIGN_LINKED_TEX
            );
            let original = pairing.operation_context_commitment().unwrap();
            let mut prior_advertisement = pairing;
            prior_advertisement.base_account.capabilities.0 &=
                !AccountCapabilities::SIGN_ONE_TIME_IVK_V1;
            assert_eq!(
                prior_advertisement.base_account.account_commitment,
                view.paired_account().account_commitment()
            );
            assert_ne!(
                prior_advertisement.operation_context_commitment().unwrap(),
                original
            );
            let mut altered = vault.process_viewing_identity().unwrap();
            altered.binding.base_account_capabilities &= !AccountCapabilities::SIGN_ONE_TIME_IVK_V1;
            assert!(!view.matches(&altered));
        }
    }

    #[test]
    fn transparent_operation_context_is_complete_on_both_networks() {
        use zcash_keys::{address::Address, keys::UnifiedAddressRequest};

        let words = synthetic_words();
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let vault = confirmed_for_network(&words, network);
            let extended = vault.paired_account_export().unwrap();
            let account = vault.account_pairing_envelope(extended).unwrap();
            assert_eq!(account.base_account.network, network);
            assert_eq!(account.base_account.account_index, 0);
            let parsed = crate::AccountContext::from_pairing_envelope(&account).unwrap();
            assert_ne!(parsed.transparent_account_pubkey().unwrap(), [0; 65]);
            let params = crate::network_params(network);
            let decoded = zcash_keys::keys::UnifiedFullViewingKey::decode(
                &params,
                &account.base_account.canonical_ufvk,
            )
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
            assert_ne!(account.operation_context_commitment().unwrap().0, [0; 32]);
            assert_ne!(
                account.base_account.capabilities.0 & AccountCapabilities::SIGN_SHARED_SPEND_V2,
                0
            );

            let restored = confirmed_for_network(&words, network)
                .into_transparent_operation_context()
                .unwrap();
            assert_eq!(restored.paired_account(), &account);
        }
    }

    #[test]
    fn pairing_requires_exact_canonical_orchard_and_p2pkh_profile() {
        let vault = confirmed(&synthetic_words());
        let legacy = vault.account_export().unwrap();
        let legacy_envelope = AccountPairingEnvelopeV1::new(legacy).unwrap();
        assert!(crate::AccountContext::from_pairing_envelope(&legacy_envelope).is_err());

        let paired = vault.paired_account_export().unwrap();
        let params = crate::network_params(NetworkId::Testnet);
        let decoded =
            zcash_keys::keys::UnifiedFullViewingKey::decode(&params, &paired.canonical_ufvk)
                .unwrap();
        let transparent: [u8; 65] = decoded
            .transparent()
            .unwrap()
            .serialize()
            .try_into()
            .unwrap();
        let seed = vault.seed().unwrap();
        let full = zcash_keys::keys::UnifiedSpendingKey::from_seed(
            &params,
            seed.as_slice(),
            zip32::AccountId::ZERO,
        )
        .unwrap()
        .to_unified_full_viewing_key();
        let with_sapling = Ufvk::try_from_items(vec![
            Fvk::Orchard(decoded.orchard().unwrap().to_bytes()),
            Fvk::Sapling(full.sapling().unwrap().to_bytes()),
            Fvk::P2pkh(transparent),
        ])
        .unwrap()
        .encode(&params.network_type());
        let with_sapling = AccountExport::new(
            paired.network,
            paired.account_index,
            paired.seed_fingerprint,
            with_sapling,
            paired.capabilities,
        )
        .unwrap();
        assert!(
            crate::AccountContext::from_pairing_envelope(
                &AccountPairingEnvelopeV1::new(with_sapling).unwrap()
            )
            .is_err()
        );

        let invalid_transparent = Ufvk::try_from_items(vec![
            Fvk::Orchard(decoded.orchard().unwrap().to_bytes()),
            Fvk::P2pkh([0; 65]),
        ])
        .unwrap()
        .encode(&params.network_type());
        let invalid_transparent = AccountExport::new(
            paired.network,
            paired.account_index,
            paired.seed_fingerprint,
            invalid_transparent,
            paired.capabilities,
        )
        .unwrap();
        assert!(
            crate::AccountContext::from_pairing_envelope(
                &AccountPairingEnvelopeV1::new(invalid_transparent).unwrap()
            )
            .is_err()
        );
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
        let answers = Zeroizing::new(draft.positions.map(|position| words[position as usize]));
        draft.confirm(answers.as_slice()).unwrap()
    }

    #[test]
    fn known_entropy_vector_round_trips_without_a_phrase_string() {
        let words = synthetic_words();
        let vault = confirmed(&words);
        assert_eq!(*vault.entropy, [0; 32]);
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
        assert_eq!(*seed, expected);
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
    fn confirmation_has_distinct_positions_and_checks_each_answer() {
        for wrong in 0..CONFIRMATION_COUNT {
            let words = synthetic_words();
            let draft = VaultDraft::restore(&words).unwrap();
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
            assert!(matches!(
                draft.confirm(answers.as_slice()),
                Err(VaultError::InvalidConfirmation)
            ));
        }
    }

    #[test]
    fn one_verified_custody_record_derives_both_networks_without_changing_mainnet() {
        let words = synthetic_words();
        let mainnet = confirmed_for_network(&words, NetworkId::Mainnet);
        let original = mainnet.protected_payload().unwrap();
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let expected = confirmed_for_network(&words, network)
                .paired_account_export()
                .unwrap();
            let custody =
                VerifiedVaultCustody::from_protected_payload(original.as_slice()).unwrap();
            let derived = custody.derive_network_material(network);
            assert_eq!(derived.paired_account_export().unwrap(), expected);
            assert_eq!(
                mainnet.protected_payload().unwrap().as_slice(),
                original.as_slice()
            );
        }
        assert_ne!(
            mainnet.paired_account_export().unwrap().canonical_ufvk,
            VerifiedVaultCustody::from_protected_payload(original.as_slice())
                .unwrap()
                .derive_network_material(NetworkId::Testnet)
                .paired_account_export()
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
        let draft = VaultDraft::generate().unwrap();
        let words = draft.word_indices().unwrap();
        let answers = Zeroizing::new(draft.positions.map(|position| words[position as usize]));
        let created = draft.confirm(answers.as_slice()).unwrap();
        let recovered = confirmed(words.as_slice());
        assert_eq!(
            created.account_export().unwrap(),
            recovered.account_export().unwrap()
        );
        assert_ne!(*created.entropy, [0; 32]);
        let export = created.account_export().unwrap();
        assert_eq!(export.network, NetworkId::Testnet);
        assert_eq!(export.account_index, 0);
    }

    #[test]
    fn export_is_the_fixed_orchard_only_account_in_any_feature_graph() {
        let vault = confirmed(&synthetic_words());
        let export = vault.account_export().unwrap();
        let actual = vault_protocol::Message::AccountExport(export)
            .encode()
            .unwrap();
        assert_eq!(
            actual,
            include_bytes!("../../../fixtures/native-vault/account-export.cbor")
        );
    }

    #[test]
    fn linked_tex_extension_and_review_context_share_the_exact_ordinary_identity() {
        let words = synthetic_words();
        let vault = confirmed(&words);
        let ordinary = vault.account_export().unwrap();
        let extension = vault.tex_account_extension().unwrap();

        assert_eq!(extension.network, NetworkId::Testnet);
        assert_eq!(extension.account_index, 0);
        assert_eq!(
            extension.ordinary_account_commitment,
            ordinary.account_commitment
        );
        assert_eq!(extension.capabilities.0, TexCapabilities::SIGN_LINKED_TEX);
        let seed = vault.seed().unwrap();
        let expected_pubkey = transparent::keys::AccountPrivKey::from_seed(
            &crate::network_params(NetworkId::Testnet),
            seed.as_slice(),
            zip32::AccountId::ZERO,
        )
        .unwrap()
        .to_account_pubkey()
        .serialize();
        assert_eq!(
            extension.transparent_account_pubkey.as_slice(),
            expected_pubkey.as_slice()
        );

        let (context, context_extension) =
            confirmed(&words).into_linked_tex_review_context().unwrap();
        assert_eq!(context.account_commitment(), ordinary.account_commitment);
        assert_eq!(context_extension, extension);

        let encoded = vault_protocol::Message::TexAccountExtension(extension.clone())
            .encode()
            .unwrap();
        let vault_protocol::Message::TexAccountExtension(decoded) =
            vault_protocol::Message::decode(&encoded).unwrap()
        else {
            panic!("expected TEX account extension")
        };
        assert_eq!(decoded, extension);
    }

    #[test]
    fn linked_tex_derivation_does_not_change_the_ordinary_account_export() {
        let vault = confirmed(&synthetic_words());
        let before = vault_protocol::Message::AccountExport(vault.account_export().unwrap())
            .encode()
            .unwrap();

        let _ = vault.tex_account_extension().unwrap();

        let after = vault_protocol::Message::AccountExport(vault.account_export().unwrap())
            .encode()
            .unwrap();
        assert_eq!(after, before);
        assert_eq!(
            after,
            include_bytes!("../../../fixtures/native-vault/account-export.cbor")
        );
    }

    #[test]
    fn linked_tex_native_context_uses_the_protected_records_exact_network() {
        let words = synthetic_words();
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let vault = confirmed_for_network(&words, network);
            let ordinary = vault.account_export().unwrap();
            let extension = vault.tex_account_extension().unwrap();
            assert_eq!(extension.network, network);
            assert_eq!(
                extension.ordinary_account_commitment,
                ordinary.account_commitment
            );

            let (context, context_extension) = confirmed_for_network(&words, network)
                .into_linked_tex_review_context()
                .unwrap();
            assert_eq!(context.network(), network);
            assert_eq!(context.account_commitment(), ordinary.account_commitment);
            assert_eq!(context_extension, extension);
        }
    }

    #[test]
    fn one_pairing_envelope_preserves_the_historical_record_and_uses_a_distinct_paired_identity() {
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let vault = confirmed_for_network(&synthetic_words(), network);
            let payload_before = vault.protected_payload().unwrap();
            let historical = vault.account_export().unwrap();
            let extended = vault.paired_account_export().unwrap();
            assert_ne!(extended.account_commitment, historical.account_commitment);

            let envelope = vault.account_pairing_envelope(extended.clone()).unwrap();
            assert_eq!(envelope.base_account, extended);
            assert_eq!(*vault.protected_payload().unwrap(), *payload_before);
            assert_eq!(payload_before.len(), PAYLOAD_BYTES);

            let encoded =
                vault_protocol::Message::AccountPairingEnvelopeV1(Box::new(envelope.clone()))
                    .encode()
                    .unwrap();
            let vault_protocol::Message::AccountPairingEnvelopeV1(decoded) =
                vault_protocol::Message::decode(&encoded).unwrap()
            else {
                panic!("wrong pairing envelope kind")
            };
            assert_eq!(*decoded, envelope);
            let host_context = crate::AccountContext::from_pairing_envelope(&decoded).unwrap();
            assert_eq!(host_context.network(), network);
            assert_eq!(
                host_context.account_commitment(),
                extended.account_commitment
            );

            assert_eq!(
                vault.account_pairing_envelope(historical.clone()).err(),
                Some(VaultError::DerivationFailed)
            );
        }
    }

    #[test]
    fn protected_completion_rejects_same_orchard_with_a_foreign_transparent_key() {
        use crate::native_operation::{NativeSpendOperation, SpendReviewBinding};
        use crate::spend_v2::{SpendPolicyV2, SpendScopeV2, validate_spend_v2};
        use vault_protocol::{Message, RequestId, SigningRequest};
        use zcash_keys::keys::UnifiedFullViewingKey;

        let vault = confirmed(&synthetic_words());
        let correct = vault.paired_account_export().unwrap();
        let params = crate::network_params(correct.network);
        let correct_ufvk = UnifiedFullViewingKey::decode(&params, &correct.canonical_ufvk).unwrap();
        let Message::SigningRequest(frozen) = Message::decode(include_bytes!(
            "../../../fixtures/native-vault/request.cbor"
        ))
        .unwrap() else {
            panic!("native vault fixture must be a signing request")
        };

        let begin = |account: AccountExport, request_id: u8| {
            let envelope = AccountPairingEnvelopeV1::new(account.clone()).unwrap();
            let context = crate::AccountContext::from_pairing_envelope(&envelope).unwrap();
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

        let legacy = vault.account_export().unwrap();
        let legacy_context = crate::AccountContext::from_ufvk(
            legacy.network,
            &legacy.canonical_ufvk,
            legacy.account_commitment,
        )
        .unwrap();
        let legacy_request = SigningRequest::new(
            RequestId::new([0x99; 32]),
            NetworkId::Testnet,
            legacy.account_commitment,
            frozen.pczt().to_vec(),
        )
        .unwrap();
        let legacy_validated = validate_spend_v2(
            SpendPolicyV2::provisional(NetworkId::Testnet),
            &legacy_request,
            &legacy_context,
            SpendScopeV2::Single,
        )
        .unwrap();
        let legacy_observed = SpendReviewBinding::from_bytes(
            *legacy_validated.request_id().as_bytes(),
            *legacy_validated.request_digest().as_bytes(),
            *legacy_validated.review_hash().as_bytes(),
            *legacy_validated.effect_hash(),
            *legacy_validated.shielded_sighash(),
        );
        let legacy_operation =
            NativeSpendOperation::begin(legacy_validated, legacy_observed).unwrap();
        let legacy_lease = *legacy_operation.lease_bytes();
        assert!(vault.finish_spend(legacy_operation, &legacy_lease).is_ok());

        let foreign_draft =
            VaultDraft::from_entropy_for_network(Zeroizing::new([1; 32]), NetworkId::Testnet)
                .unwrap();
        let foreign_words = foreign_draft.word_indices().unwrap();
        let foreign_answers = Zeroizing::new(
            foreign_draft
                .confirmation_positions()
                .map(|position| foreign_words[position as usize]),
        );
        let foreign = foreign_draft.confirm(foreign_answers.as_slice()).unwrap();
        let foreign = foreign.paired_account_export().unwrap();
        let foreign_ufvk = UnifiedFullViewingKey::decode(&params, &foreign.canonical_ufvk).unwrap();
        let foreign_transparent: [u8; 65] = foreign_ufvk
            .transparent()
            .unwrap()
            .serialize()
            .try_into()
            .unwrap();
        let substituted_ufvk = Ufvk::try_from_items(vec![
            Fvk::Orchard(correct_ufvk.orchard().unwrap().to_bytes()),
            Fvk::P2pkh(foreign_transparent),
        ])
        .unwrap()
        .encode(&params.network_type());
        let substituted = AccountExport::new(
            correct.network,
            correct.account_index,
            correct.seed_fingerprint,
            substituted_ufvk,
            correct.capabilities,
        )
        .unwrap();
        assert_ne!(substituted.account_commitment, correct.account_commitment);

        let operation = begin(substituted, 0x9a);
        let lease = *operation.lease_bytes();
        assert_eq!(
            vault.finish_spend(operation, &lease),
            Err(VaultError::SigningFailed)
        );
    }
}
