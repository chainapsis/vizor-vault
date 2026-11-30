//! Strict ownership validation and signing for BIP-44 P2PKH inputs.
//!
//! The PCZT signer intentionally leaves semantic checks to its caller. This
//! module performs those checks against an explicitly paired transparent
//! account context before any private key is derived.

use std::collections::{BTreeMap, BTreeSet};

use pczt::{Pczt, roles::signer::Signer};
use serde::Deserialize;
use serde_with::{As, Same};
use thiserror::Error;
use transparent::{
    address::TransparentAddress,
    keys::{AccountPrivKey, AccountPubKey, NonHardenedChildIndex, TransparentKeyScope},
};
use vault_protocol::{AccountCommitment, NetworkId};
use zcash_protocol::{
    consensus::{NetworkConstants, Parameters},
    value::MAX_MONEY,
};
use zcash_script::script::Evaluable;
use zeroize::Zeroize;

use crate::{AccountContext, derive_matching_spending_key, network_params};

const SIGHASH_ALL: u8 = 1;
const ACCOUNT_INDEX: u32 = 0;
const HARDENED: u32 = 1 << 31;

fn fixed_account_pubkey_encoding(encoded: Vec<u8>) -> [u8; 65] {
    encoded.try_into().unwrap_or_else(|_| {
        // Value-free production output principle: KeystoneHQ/keystone3-firmware 3.2.0,
        // commit 3690bf1f, src/main.c:130-138; no external code reused.
        // A serializer contract failure must not format its public viewing-key bytes.
        panic!("transparent account public keys have a fixed encoding")
    })
}

/// Public transparent account material authenticated with the ordinary account.
#[derive(Clone)]
pub struct TransparentAccountContext {
    network: NetworkId,
    account_commitment: AccountCommitment,
    seed_fingerprint: zip32::fingerprint::SeedFingerprint,
    account_pubkey: AccountPubKey,
}

impl TransparentAccountContext {
    /// Binds one canonical BIP-44 account public key and seed fingerprint to
    /// the already-authenticated ordinary account-zero context.
    pub fn new(
        ordinary: &AccountContext,
        account_index: u32,
        seed_fingerprint: [u8; 32],
        serialized_account_pubkey: [u8; 65],
    ) -> Result<Self, TransparentInputError> {
        if account_index != ACCOUNT_INDEX {
            return Err(TransparentInputError::UnsupportedAccount(account_index));
        }
        let account_pubkey = AccountPubKey::deserialize(&serialized_account_pubkey)
            .map_err(|_| TransparentInputError::InvalidAccountPubkey)?;
        if account_pubkey.serialize().as_slice() != serialized_account_pubkey {
            return Err(TransparentInputError::InvalidAccountPubkey);
        }
        Ok(Self {
            network: ordinary.network(),
            account_commitment: ordinary.account_commitment(),
            seed_fingerprint: zip32::fingerprint::SeedFingerprint::from_bytes(seed_fingerprint),
            account_pubkey,
        })
    }

    pub fn network(&self) -> NetworkId {
        self.network
    }

    pub fn account_commitment(&self) -> AccountCommitment {
        self.account_commitment
    }

    pub fn seed_fingerprint(&self) -> [u8; 32] {
        self.seed_fingerprint.to_bytes()
    }

    pub fn serialized_account_pubkey(&self) -> [u8; 65] {
        fixed_account_pubkey_encoding(self.account_pubkey.serialize())
    }

    /// Verifies that this retained public context belongs to the freshly
    /// selected O+T account before any member in a group is signed.
    pub(crate) fn verify_selected_seed(
        &self,
        ordinary: &AccountContext,
        seed: &[u8],
    ) -> Result<(), TransparentInputError> {
        if ordinary.network() != self.network
            || ordinary.account_commitment() != self.account_commitment
        {
            return Err(TransparentInputError::AccountMismatch);
        }
        derive_matching_spending_key(ordinary, seed)
            .map_err(|_| TransparentInputError::SeedMismatch)?;
        let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(seed)
            .ok_or(TransparentInputError::SeedMismatch)?;
        if fingerprint != self.seed_fingerprint {
            return Err(TransparentInputError::SeedMismatch);
        }
        let account_privkey =
            AccountPrivKey::from_seed(&network_params(self.network), seed, zip32::AccountId::ZERO)
                .map_err(|_| TransparentInputError::SeedMismatch)?;
        if account_privkey.to_account_pubkey() != self.account_pubkey {
            return Err(TransparentInputError::SeedMismatch);
        }
        Ok(())
    }
}

/// Supported BIP-44 transparent address scopes.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum TransparentInputScope {
    External,
    Internal,
    Ephemeral,
}

#[cfg(feature = "native-vault")]
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) struct TransparentChildId {
    pub(crate) scope: TransparentInputScope,
    pub(crate) child_index: u32,
    pub(crate) pubkey: [u8; 33],
}

impl TransparentInputScope {
    fn from_index(scope: u32) -> Result<Self, TransparentInputError> {
        match scope {
            0 => Ok(Self::External),
            1 => Ok(Self::Internal),
            2 => Ok(Self::Ephemeral),
            _ => Err(TransparentInputError::UnsupportedScope),
        }
    }

    pub(crate) fn key_scope(self) -> TransparentKeyScope {
        match self {
            Self::External => TransparentKeyScope::EXTERNAL,
            Self::Internal => TransparentKeyScope::INTERNAL,
            Self::Ephemeral => TransparentKeyScope::EPHEMERAL,
        }
    }
}

/// Immutable facts derived from one owned transparent input.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ReviewedTransparentInput {
    pub action_index: u32,
    pub prevout_txid: [u8; 32],
    pub prevout_index: u32,
    pub value_zat: u64,
    pub pubkey: [u8; 33],
    pub scope: TransparentInputScope,
    pub child_index: u32,
    pub sighash_type: u8,
    pub sighash: [u8; 32],
}

/// A canonical compact ECDSA signature for an exact reviewed input.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TransparentInputSignature {
    pub action_index: u32,
    pub signature: [u8; 64],
}

impl Drop for TransparentInputSignature {
    fn drop(&mut self) {
        self.signature.zeroize();
        #[cfg(test)]
        tests::record_signature_drop(self.signature.iter().all(|byte| *byte == 0));
    }
}

/// Ownership classification for one transparent output.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum TransparentOutputClassification {
    /// The output carries no ownership derivation and must remain recipient data.
    External,
    /// A verified account-zero external address. This can be a self-send, but is
    /// never classified as change solely because it is owned.
    OwnedExternal { pubkey: [u8; 33], child_index: u32 },
    /// A verified account-zero internal or ZIP 320 ephemeral change address.
    VerifiedChange {
        pubkey: [u8; 33],
        scope: TransparentInputScope,
        child_index: u32,
    },
}

/// Immutable facts and signer-owned classification for one transparent output.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ReviewedTransparentOutput {
    pub action_index: u32,
    pub value_zat: u64,
    pub script_pubkey: Vec<u8>,
    pub classification: TransparentOutputClassification,
}

/// Validates every transparent input as an owned, unsigned BIP-44 P2PKH coin.
///
/// Empty transparent bundles are valid and return an empty vector. A non-empty
/// bundle is rejected unless every input is supported; there is no partial or
/// foreign-input signing mode.
pub fn validate_transparent_inputs(
    network: NetworkId,
    pczt: &Pczt,
    context: &TransparentAccountContext,
    max_inputs: usize,
) -> Result<Vec<ReviewedTransparentInput>, TransparentInputError> {
    if context.network() != network {
        return Err(TransparentInputError::NetworkMismatch);
    }
    let wire = transparent_wire(pczt)?;
    let inputs = &wire.inputs;
    if inputs.len() > max_inputs {
        return Err(TransparentInputError::InputLimit {
            actual: inputs.len(),
            maximum: max_inputs,
        });
    }
    if inputs.is_empty() {
        return Ok(Vec::new());
    }

    let mut resolved = pczt.clone();
    resolved
        .resolve_fields()
        .map_err(|error| TransparentInputError::Pczt(format!("field resolution: {error}")))?;
    let signer = Signer::new(resolved)
        .map_err(|error| TransparentInputError::Pczt(format!("signer: {error:?}")))?;
    let params = network_params(network);
    let expected_coin_type = params.network_type().coin_type();
    let mut outpoints = BTreeSet::new();
    let mut reviewed = Vec::with_capacity(inputs.len());

    for (index, input) in inputs.iter().enumerate() {
        if input.script_sig.is_some()
            || input.sequence.is_some_and(|sequence| sequence != u32::MAX)
            || input.required_time_lock_time.is_some()
            || input.required_height_lock_time.is_some()
            || input.redeem_script.is_some()
            || !input.partial_signatures.is_empty()
            || !input.ripemd160_preimages.is_empty()
            || !input.sha256_preimages.is_empty()
            || !input.hash160_preimages.is_empty()
            || !input.hash256_preimages.is_empty()
        {
            return Err(TransparentInputError::UnexpectedInputMetadata(index));
        }
        let sighash_type = input.sighash_type;
        if sighash_type != SIGHASH_ALL {
            return Err(TransparentInputError::UnsupportedSighash {
                index,
                sighash_type,
            });
        }
        if input.bip32_derivation.len() != 1 {
            return Err(TransparentInputError::DerivationCount(index));
        }
        let (pubkey, derivation) = input
            .bip32_derivation
            .iter()
            .next()
            .expect("length checked above");
        let (scope, child_index, derived_bytes) = validate_owned_path(
            index,
            pubkey,
            derivation,
            &input.script_pubkey,
            context,
            expected_coin_type,
            false,
        )?;
        let value_zat = input.value;
        if value_zat == 0 || value_zat > MAX_MONEY {
            return Err(TransparentInputError::InvalidValue(index));
        }
        let prevout_txid = input.prevout_txid;
        let prevout_index = input.prevout_index;
        if !outpoints.insert((prevout_txid, prevout_index)) {
            return Err(TransparentInputError::DuplicateOutpoint);
        }
        reviewed.push(ReviewedTransparentInput {
            action_index: index
                .try_into()
                .map_err(|_| TransparentInputError::InputLimit {
                    actual: inputs.len(),
                    maximum: u32::MAX as usize,
                })?,
            prevout_txid,
            prevout_index,
            value_zat,
            pubkey: derived_bytes,
            scope,
            child_index,
            sighash_type,
            sighash: signer
                .transparent_sighash(index)
                .map_err(|error| TransparentInputError::Pczt(format!("sighash: {error:?}")))?,
        });
    }
    Ok(reviewed)
}

/// Classifies transparent outputs without trusting host-provided change labels.
///
/// An output without a derivation remains external. If ownership metadata is
/// present, it must be the one exact canonical account-zero BIP-44 derivation
/// and its derived key must reproduce the P2PKH script. Only internal and
/// ephemeral scopes are classified as change.
pub fn classify_transparent_outputs(
    network: NetworkId,
    pczt: &Pczt,
    context: &TransparentAccountContext,
    max_outputs: usize,
) -> Result<Vec<ReviewedTransparentOutput>, TransparentInputError> {
    if context.network() != network {
        return Err(TransparentInputError::NetworkMismatch);
    }
    let wire = transparent_wire(pczt)?;
    if wire.outputs.len() > max_outputs {
        return Err(TransparentInputError::OutputLimit {
            actual: wire.outputs.len(),
            maximum: max_outputs,
        });
    }
    let expected_coin_type = network_params(network).network_type().coin_type();
    wire.outputs
        .iter()
        .enumerate()
        .map(|(index, output)| {
            if output.value > MAX_MONEY {
                return Err(TransparentInputError::InvalidOutputValue(index));
            }
            let classification = if output.bip32_derivation.is_empty() {
                TransparentOutputClassification::External
            } else {
                if output.bip32_derivation.len() != 1 {
                    return Err(TransparentInputError::OutputDerivationCount(index));
                }
                let (pubkey, derivation) = output
                    .bip32_derivation
                    .iter()
                    .next()
                    .expect("length checked above");
                let (scope, child_index, derived) = validate_owned_path(
                    index,
                    pubkey,
                    derivation,
                    &output.script_pubkey,
                    context,
                    expected_coin_type,
                    true,
                )?;
                if output.redeem_script.is_some() {
                    return Err(TransparentInputError::OutputScriptMismatch(index));
                }
                match scope {
                    TransparentInputScope::External => {
                        TransparentOutputClassification::OwnedExternal {
                            pubkey: derived,
                            child_index,
                        }
                    }
                    TransparentInputScope::Internal | TransparentInputScope::Ephemeral => {
                        TransparentOutputClassification::VerifiedChange {
                            pubkey: derived,
                            scope,
                            child_index,
                        }
                    }
                }
            };
            Ok(ReviewedTransparentOutput {
                action_index: index
                    .try_into()
                    .map_err(|_| TransparentInputError::OutputLimit {
                        actual: wire.outputs.len(),
                        maximum: u32::MAX as usize,
                    })?,
                value_zat: output.value,
                script_pubkey: output.script_pubkey.clone(),
                classification,
            })
        })
        .collect()
}

fn validate_owned_path(
    index: usize,
    pubkey: &[u8; 33],
    derivation: &Zip32Wire,
    script_pubkey: &[u8],
    context: &TransparentAccountContext,
    expected_coin_type: u32,
    output: bool,
) -> Result<(TransparentInputScope, u32, [u8; 33]), TransparentInputError> {
    let invalid_derivation = || {
        if output {
            TransparentInputError::InvalidOutputDerivation(index)
        } else {
            TransparentInputError::InvalidDerivation(index)
        }
    };
    if derivation.seed_fingerprint != context.seed_fingerprint.to_bytes() {
        return Err(invalid_derivation());
    }
    let [purpose, coin_type, account, scope, child_index] = derivation.derivation_path[..] else {
        return Err(invalid_derivation());
    };
    if purpose != (44 | HARDENED)
        || coin_type != (expected_coin_type | HARDENED)
        || account != (ACCOUNT_INDEX | HARDENED)
        || scope & HARDENED != 0
        || child_index & HARDENED != 0
    {
        return Err(invalid_derivation());
    }
    let scope = TransparentInputScope::from_index(scope)?;
    let child = NonHardenedChildIndex::from_index(child_index).ok_or_else(invalid_derivation)?;
    let derived = context
        .account_pubkey
        .derive_address_pubkey(scope.key_scope(), child)
        .map_err(|_| invalid_derivation())?;
    let derived_bytes = derived.serialize();
    if &derived_bytes != pubkey {
        return Err(if output {
            TransparentInputError::OutputPubkeyMismatch(index)
        } else {
            TransparentInputError::PubkeyMismatch(index)
        });
    }
    let expected_script = TransparentAddress::from_pubkey(&derived)
        .script()
        .to_bytes();
    if script_pubkey != expected_script {
        return Err(if output {
            TransparentInputError::OutputScriptMismatch(index)
        } else {
            TransparentInputError::ScriptMismatch(index)
        });
    }
    Ok((scope, child_index, derived_bytes))
}

/// Revalidates and signs the exact reviewed transparent input set.
pub fn sign_transparent_inputs(
    network: NetworkId,
    pczt: &Pczt,
    context: &TransparentAccountContext,
    ordinary: &AccountContext,
    reviewed: &[ReviewedTransparentInput],
    seed: &[u8],
) -> Result<Vec<TransparentInputSignature>, TransparentInputError> {
    if ordinary.network() != context.network()
        || ordinary.account_commitment() != context.account_commitment()
    {
        return Err(TransparentInputError::AccountMismatch);
    }
    let fresh = validate_transparent_inputs(network, pczt, context, reviewed.len())?;
    if fresh != reviewed {
        return Err(TransparentInputError::ReviewBinding);
    }
    context.verify_selected_seed(ordinary, seed)?;
    if reviewed.is_empty() {
        return Ok(Vec::new());
    }
    let account_privkey =
        AccountPrivKey::from_seed(&network_params(network), seed, zip32::AccountId::ZERO)
            .map_err(|_| TransparentInputError::SeedMismatch)?;

    let mut resolved = pczt.clone();
    resolved
        .resolve_fields()
        .map_err(|error| TransparentInputError::Pczt(format!("field resolution: {error}")))?;
    let mut signer = Signer::new(resolved)
        .map_err(|error| TransparentInputError::Pczt(format!("signer: {error:?}")))?;
    for input in reviewed {
        let child_index = NonHardenedChildIndex::from_index(input.child_index).ok_or(
            TransparentInputError::InvalidDerivation(input.action_index as usize),
        )?;
        let mut key = account_privkey
            .derive_secret_key(input.scope.key_scope(), child_index)
            .map_err(|_| TransparentInputError::SeedMismatch)?;
        let signed = signer.sign_transparent(input.action_index as usize, &key);
        // SecretKey is Copy without Drop, so erase this copy explicitly.
        key.non_secure_erase();
        signed.map_err(|error| TransparentInputError::Signing(format!("{error:?}")))?;
    }
    let signed = transparent_wire(&signer.finish())?;
    let mut signatures = Vec::with_capacity(reviewed.len());
    for input in reviewed {
        let encoded = signed
            .inputs
            .get(input.action_index as usize)
            .and_then(|value| value.partial_signatures.get(&input.pubkey))
            .ok_or(TransparentInputError::MissingSignature(input.action_index))?;
        let (&sighash_type, der) = encoded
            .split_last()
            .ok_or(TransparentInputError::MissingSignature(input.action_index))?;
        if sighash_type != input.sighash_type {
            return Err(TransparentInputError::SignatureSighash(input.action_index));
        }
        let signature = secp256k1::ecdsa::Signature::from_der(der)
            .map_err(|_| TransparentInputError::InvalidSignature(input.action_index))?
            .serialize_compact();
        signatures.push(TransparentInputSignature {
            action_index: input.action_index,
            signature,
        });
    }
    Ok(signatures)
}

#[cfg(feature = "native-vault")]
pub(crate) fn sign_transparent_inputs_prepared(
    network: NetworkId,
    pczt: &Pczt,
    context: &TransparentAccountContext,
    ordinary: &AccountContext,
    reviewed: &[ReviewedTransparentInput],
    keys: &crate::native_vault::PreparedOperationSigningKeys,
) -> Result<Vec<TransparentInputSignature>, TransparentInputError> {
    if ordinary.network() != context.network()
        || ordinary.account_commitment() != context.account_commitment()
    {
        return Err(TransparentInputError::AccountMismatch);
    }
    let fresh = validate_transparent_inputs(network, pczt, context, reviewed.len())?;
    if fresh != reviewed {
        return Err(TransparentInputError::ReviewBinding);
    }
    let mut resolved = pczt.clone();
    resolved
        .resolve_fields()
        .map_err(|error| TransparentInputError::Pczt(format!("field resolution: {error}")))?;
    let mut signer = Signer::new(resolved)
        .map_err(|error| TransparentInputError::Pczt(format!("signer: {error:?}")))?;
    for input in reviewed {
        let mut key = keys
            .transparent_secret_key(&TransparentChildId {
                scope: input.scope,
                child_index: input.child_index,
                pubkey: input.pubkey,
            })
            .map_err(|_| TransparentInputError::SeedMismatch)?;
        let signed = signer.sign_transparent(input.action_index as usize, &key);
        // SecretKey is Copy without Drop, so erase this copy explicitly.
        key.non_secure_erase();
        signed.map_err(|error| TransparentInputError::Signing(format!("{error:?}")))?;
    }
    let signed = transparent_wire(&signer.finish())?;
    let mut signatures = Vec::with_capacity(reviewed.len());
    for input in reviewed {
        let encoded = signed
            .inputs
            .get(input.action_index as usize)
            .and_then(|value| value.partial_signatures.get(&input.pubkey))
            .ok_or(TransparentInputError::MissingSignature(input.action_index))?;
        let (&sighash_type, der) = encoded
            .split_last()
            .ok_or(TransparentInputError::MissingSignature(input.action_index))?;
        if sighash_type != input.sighash_type {
            return Err(TransparentInputError::SignatureSighash(input.action_index));
        }
        let signature = secp256k1::ecdsa::Signature::from_der(der)
            .map_err(|_| TransparentInputError::InvalidSignature(input.action_index))?
            .serialize_compact();
        signatures.push(TransparentInputSignature {
            action_index: input.action_index,
            signature,
        });
    }
    Ok(signatures)
}

/// Verifies one compact response signature against validator-retained input
/// facts. The facts remain descriptive outside the owning validated member;
/// callers cannot use this helper to authorize a different request.
pub(crate) fn verify_transparent_input_signature(
    reviewed: &ReviewedTransparentInput,
    signature: &[u8; 64],
) -> Result<(), TransparentInputError> {
    if reviewed.sighash_type != SIGHASH_ALL {
        return Err(TransparentInputError::SignatureSighash(
            reviewed.action_index,
        ));
    }
    let signature = secp256k1::ecdsa::Signature::from_compact(signature)
        .map_err(|_| TransparentInputError::InvalidSignature(reviewed.action_index))?;
    let mut normalized = signature;
    normalized.normalize_s();
    if normalized != signature {
        return Err(TransparentInputError::InvalidSignature(
            reviewed.action_index,
        ));
    }
    let pubkey = secp256k1::PublicKey::from_slice(&reviewed.pubkey)
        .map_err(|_| TransparentInputError::InvalidSignature(reviewed.action_index))?;
    let message = secp256k1::Message::from_digest(reviewed.sighash);
    secp256k1::ecdsa::verify(&signature, message, &pubkey)
        .map_err(|_| TransparentInputError::InvalidSignature(reviewed.action_index))
}

#[derive(Deserialize)]
#[cfg_attr(test, derive(serde::Serialize))]
struct TransparentBundleWire {
    inputs: Vec<TransparentInputWire>,
    #[allow(dead_code)]
    outputs: Vec<TransparentOutputWire>,
}

#[derive(Deserialize)]
#[cfg_attr(test, derive(serde::Serialize))]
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
    #[serde(with = "As::<BTreeMap<[Same; 33], Same>>")]
    partial_signatures: BTreeMap<[u8; 33], Vec<u8>>,
    sighash_type: u8,
    #[serde(with = "As::<BTreeMap<[Same; 33], Same>>")]
    bip32_derivation: BTreeMap<[u8; 33], Zip32Wire>,
    ripemd160_preimages: BTreeMap<[u8; 20], Vec<u8>>,
    sha256_preimages: BTreeMap<[u8; 32], Vec<u8>>,
    hash160_preimages: BTreeMap<[u8; 20], Vec<u8>>,
    hash256_preimages: BTreeMap<[u8; 32], Vec<u8>>,
    #[serde(rename = "proprietary")]
    _proprietary: BTreeMap<String, Vec<u8>>,
}

#[derive(Deserialize)]
#[cfg_attr(test, derive(serde::Serialize))]
struct TransparentOutputWire {
    value: u64,
    script_pubkey: Vec<u8>,
    redeem_script: Option<Vec<u8>>,
    #[serde(with = "As::<BTreeMap<[Same; 33], Same>>")]
    bip32_derivation: BTreeMap<[u8; 33], Zip32Wire>,
    #[allow(dead_code)]
    user_address: Option<String>,
    #[allow(dead_code)]
    proprietary: BTreeMap<String, Vec<u8>>,
}

#[derive(Deserialize)]
#[cfg_attr(test, derive(serde::Serialize))]
struct Zip32Wire {
    seed_fingerprint: [u8; 32],
    derivation_path: Vec<u32>,
}

fn transparent_wire(pczt: &Pczt) -> Result<TransparentBundleWire, TransparentInputError> {
    let bytes = postcard::to_allocvec(pczt.transparent())
        .map_err(|error| TransparentInputError::Pczt(format!("transparent encoding: {error}")))?;
    postcard::from_bytes(&bytes)
        .map_err(|error| TransparentInputError::Pczt(format!("transparent decoding: {error}")))
}

#[derive(Debug, Error, PartialEq, Eq)]
pub enum TransparentInputError {
    #[error("transparent account index {0} is unsupported")]
    UnsupportedAccount(u32),
    #[error("transparent account public key is invalid")]
    InvalidAccountPubkey,
    #[error("transparent account network does not match the request")]
    NetworkMismatch,
    #[error("ordinary and transparent account contexts do not match")]
    AccountMismatch,
    #[error("transparent input count {actual} exceeds {maximum}")]
    InputLimit { actual: usize, maximum: usize },
    #[error("transparent input {0} has an unsupported script")]
    UnsupportedScript(usize),
    #[error("transparent input {0} contains signing or unsupported metadata")]
    UnexpectedInputMetadata(usize),
    #[error("transparent input {index} uses unsupported sighash type {sighash_type:#04x}")]
    UnsupportedSighash { index: usize, sighash_type: u8 },
    #[error("transparent input {0} must contain exactly one BIP-44 derivation")]
    DerivationCount(usize),
    #[error("transparent input {0} has an invalid BIP-44 derivation")]
    InvalidDerivation(usize),
    #[error("transparent input uses an unsupported BIP-44 scope")]
    UnsupportedScope,
    #[error("transparent input {0} public key does not match its derivation")]
    PubkeyMismatch(usize),
    #[error("transparent input {0} script does not match its derived public key")]
    ScriptMismatch(usize),
    #[error("transparent input {0} value is invalid")]
    InvalidValue(usize),
    #[error("transparent inputs contain a duplicate outpoint")]
    DuplicateOutpoint,
    #[error("transparent output count {actual} exceeds {maximum}")]
    OutputLimit { actual: usize, maximum: usize },
    #[error("transparent output {0} must contain at most one BIP-44 derivation")]
    OutputDerivationCount(usize),
    #[error("transparent output {0} has an invalid BIP-44 derivation")]
    InvalidOutputDerivation(usize),
    #[error("transparent output {0} public key does not match its derivation")]
    OutputPubkeyMismatch(usize),
    #[error("transparent output {0} script does not match its derived public key")]
    OutputScriptMismatch(usize),
    #[error("transparent output {0} value is invalid")]
    InvalidOutputValue(usize),
    #[error("transparent PCZT validation failed: {0}")]
    Pczt(String),
    #[error("transparent review binding changed")]
    ReviewBinding,
    #[error("protected seed does not match the transparent account")]
    SeedMismatch,
    #[error("transparent signing failed: {0}")]
    Signing(String),
    #[error("transparent signature is missing at input {0}")]
    MissingSignature(u32),
    #[error("transparent signature sighash changed at input {0}")]
    SignatureSighash(u32),
    #[error("transparent signature is invalid at input {0}")]
    InvalidSignature(u32),
}

#[cfg(all(test, feature = "native-vault"))]
pub(crate) fn with_public_fixture_transparent_input(
    pczt: &Pczt,
    template: &Pczt,
    value_zat: u64,
) -> Vec<u8> {
    let mut bundle = transparent_wire(template).unwrap();
    bundle.inputs.truncate(1);
    bundle.outputs.clear();
    bundle.inputs[0].value = value_zat;
    let bundle = postcard::to_allocvec(&bundle).unwrap();
    let mut bytes = pczt.clone().serialize().unwrap();
    let start = 8 + postcard::to_allocvec(pczt.global()).unwrap().len();
    // The v2 bundle is absent in the original Ironwood-only public fixture.
    assert_eq!(bytes[start], 0);
    bytes.splice(start..start + 1, std::iter::once(1).chain(bundle));
    bytes
}

#[cfg(all(test, feature = "native-vault"))]
pub(crate) fn with_public_fixture_internal_change_output(
    pczt: &Pczt,
    context: &TransparentAccountContext,
    child_index: u32,
) -> Vec<u8> {
    let mut bundle = transparent_wire(pczt).unwrap();
    assert_eq!(bundle.outputs.len(), 1);
    let child = NonHardenedChildIndex::from_index(child_index).unwrap();
    let pubkey = context
        .account_pubkey
        .derive_address_pubkey(TransparentKeyScope::INTERNAL, child)
        .unwrap()
        .serialize();
    let script =
        TransparentAddress::from_pubkey(&secp256k1::PublicKey::from_slice(&pubkey).unwrap())
            .script()
            .to_bytes();
    let output = &mut bundle.outputs[0];
    output.script_pubkey = script;
    output.bip32_derivation.clear();
    output.bip32_derivation.insert(
        pubkey,
        Zip32Wire {
            seed_fingerprint: context.seed_fingerprint(),
            derivation_path: vec![
                44 | HARDENED,
                network_params(context.network()).network_type().coin_type() | HARDENED,
                ACCOUNT_INDEX | HARDENED,
                1,
                child_index,
            ],
        },
    );
    let replacement = postcard::to_allocvec(&bundle).unwrap();
    let mut bytes = pczt.clone().serialize().unwrap();
    let start = 9 + postcard::to_allocvec(pczt.global()).unwrap().len();
    let original = postcard::to_allocvec(pczt.transparent()).unwrap();
    assert_eq!(bytes[start - 1], 1);
    bytes.splice(start..start + original.len(), replacement);
    bytes
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn invalid_public_key_encoding_never_enters_a_panic_payload() {
        let result = std::panic::catch_unwind(|| fixed_account_pubkey_encoding(vec![0x5a; 64]));
        let payload = result.expect_err("the serializer length contract must remain strict");
        let message = payload
            .downcast_ref::<String>()
            .map(String::as_str)
            .or_else(|| payload.downcast_ref::<&str>().copied());
        assert_eq!(
            message,
            Some("transparent account public keys have a fixed encoding")
        );
        assert_eq!(fixed_account_pubkey_encoding(vec![0x5a; 65]), [0x5a; 65]);
    }

    #[cfg(feature = "native-vault")]
    use pczt::roles::redactor::Redactor;

    thread_local! {
        static SIGNATURE_DROPS: std::cell::Cell<(usize, usize)> = const {
            std::cell::Cell::new((0, 0))
        };
    }

    pub(super) fn record_signature_drop(cleared: bool) {
        SIGNATURE_DROPS.with(|counts| {
            let (drops, uncleared) = counts.get();
            counts.set((drops + 1, uncleared + usize::from(!cleared)));
        });
    }

    #[cfg(feature = "native-vault")]
    const PAYMENT: &[u8] = include_bytes!(
        "../../vault-mobile/test-fixtures/linked-tex-native-vault/payment-signer.pczt"
    );
    #[cfg(feature = "native-vault")]
    const FUNDING: &[u8] = include_bytes!(
        "../../vault-mobile/test-fixtures/linked-tex-native-vault/funding-signer.pczt"
    );

    #[cfg(feature = "native-vault")]
    fn fixture() -> (NetworkId, Pczt, AccountContext, TransparentAccountContext) {
        use crate::native_vault::VaultDraft;
        use zeroize::Zeroizing;

        let mut draft =
            VaultDraft::from_entropy_for_network(Zeroizing::new([0; 32]), NetworkId::Testnet)
                .unwrap();
        let words = draft.word_indices().unwrap();
        let answers = Zeroizing::new(
            draft
                .confirmation_positions()
                .map(|position| words[position as usize]),
        );
        draft.check_confirmation(answers.as_slice()).unwrap();
        let export = draft
            .confirm(answers.as_slice())
            .unwrap()
            .account_export()
            .unwrap();
        let signing =
            crate::signing_account::SigningAccountContext::from_account_export(&export).unwrap();
        let ordinary = signing.account_context().clone();
        let context = signing.transparent_context().clone();
        (
            export.network,
            Pczt::parse(PAYMENT).unwrap(),
            ordinary,
            context,
        )
    }

    #[test]
    fn transparent_signature_clones_are_erased_on_drop() {
        let signature = TransparentInputSignature {
            action_index: 3,
            signature: [0x53; 64],
        };
        let cloned = signature.clone();
        assert_eq!(signature, cloned);
        SIGNATURE_DROPS.with(|counts| counts.set((0, 0)));
        drop((signature, cloned));
        SIGNATURE_DROPS.with(|counts| assert_eq!(counts.get(), (2, 0)));
    }

    #[cfg(feature = "native-vault")]
    #[test]
    fn validates_owned_ephemeral_payment_input() {
        let (network, pczt, _, context) = fixture();
        let reviewed = validate_transparent_inputs(network, &pczt, &context, 1).unwrap();

        assert_eq!(reviewed.len(), 1);
        assert_eq!(reviewed[0].action_index, 0);
        assert_eq!(reviewed[0].scope, TransparentInputScope::Ephemeral);
        assert_eq!(reviewed[0].sighash_type, SIGHASH_ALL);
        assert!(reviewed[0].value_zat > 0);
        assert_ne!(reviewed[0].sighash, [0; 32]);
    }

    #[cfg(feature = "native-vault")]
    #[test]
    fn rejects_unpaired_seed_fingerprint_and_missing_derivation() {
        let (network, pczt, ordinary, context) = fixture();
        let wrong = TransparentAccountContext::new(
            &ordinary,
            ACCOUNT_INDEX,
            [0x55; 32],
            context.serialized_account_pubkey(),
        )
        .unwrap();
        assert!(matches!(
            validate_transparent_inputs(network, &pczt, &wrong, 1),
            Err(TransparentInputError::InvalidDerivation(0))
        ));

        let redacted = Redactor::new(pczt)
            .redact_transparent_with(|mut bundle| {
                bundle.redact_input(0, |mut input| input.clear_bip32_derivation());
            })
            .finish();
        assert!(matches!(
            validate_transparent_inputs(network, &redacted, &context, 1),
            Err(TransparentInputError::DerivationCount(0))
        ));
    }

    #[cfg(feature = "native-vault")]
    #[test]
    fn enforces_input_resource_limit() {
        let (network, pczt, _, context) = fixture();
        assert!(matches!(
            validate_transparent_inputs(network, &pczt, &context, 0),
            Err(TransparentInputError::InputLimit {
                actual: 1,
                maximum: 0
            })
        ));
    }

    #[cfg(feature = "native-vault")]
    #[test]
    fn rejects_input_lock_requirements_absent_from_the_product_review() {
        let (network, pczt, _, context) = fixture();
        for field in 0..3 {
            let mut wire = transparent_wire(&pczt).unwrap();
            match field {
                0 => wire.inputs[0].sequence = Some(0),
                1 => wire.inputs[0].required_time_lock_time = Some(500_000_001),
                _ => wire.inputs[0].required_height_lock_time = Some(100_000),
            }
            let original = pczt.clone().serialize().unwrap();
            // V2 stores this nonempty bundle as Some(bundle) after the global.
            let start = 9 + postcard::to_allocvec(pczt.global()).unwrap().len();
            assert_eq!(original[start - 1], 1);
            let before = postcard::to_allocvec(pczt.transparent()).unwrap();
            assert_eq!(&original[start..start + before.len()], before);
            let after = postcard::to_allocvec(&wire).unwrap();
            let mut modified = original[..start].to_vec();
            modified.extend(after);
            modified.extend_from_slice(&original[start + before.len()..]);
            let modified = Pczt::parse(&modified).unwrap();
            assert!(matches!(
                validate_transparent_inputs(network, &modified, &context, 1),
                Err(TransparentInputError::UnexpectedInputMetadata(0))
            ));
        }
    }

    #[cfg(feature = "native-vault")]
    #[test]
    fn marks_only_verified_internal_or_ephemeral_outputs_as_change() {
        let (network, payment, _, context) = fixture();
        let payment_outputs = classify_transparent_outputs(network, &payment, &context, 1).unwrap();
        assert_eq!(payment_outputs.len(), 1);
        assert_eq!(
            payment_outputs[0].classification,
            TransparentOutputClassification::External
        );

        let funding = Pczt::parse(FUNDING).unwrap();
        let funding_outputs = classify_transparent_outputs(network, &funding, &context, 1).unwrap();
        assert_eq!(
            funding_outputs[0].classification,
            TransparentOutputClassification::External
        );

        let child_index = 7;
        let child = NonHardenedChildIndex::from_index(child_index).unwrap();
        let pubkey = context
            .account_pubkey
            .derive_address_pubkey(TransparentKeyScope::EPHEMERAL, child)
            .unwrap()
            .serialize();
        let script =
            TransparentAddress::from_pubkey(&secp256k1::PublicKey::from_slice(&pubkey).unwrap())
                .script()
                .to_bytes();
        let derivation = Zip32Wire {
            seed_fingerprint: context.seed_fingerprint(),
            derivation_path: vec![
                44 | HARDENED,
                network_params(network).network_type().coin_type() | HARDENED,
                ACCOUNT_INDEX | HARDENED,
                2,
                child_index,
            ],
        };
        let (scope, derived_index, derived_pubkey) = validate_owned_path(
            0,
            &pubkey,
            &derivation,
            &script,
            &context,
            network_params(network).network_type().coin_type(),
            true,
        )
        .unwrap();
        assert_eq!(scope, TransparentInputScope::Ephemeral);
        assert_eq!(derived_index, child_index);
        assert_eq!(derived_pubkey, pubkey);
    }

    #[cfg(feature = "native-vault")]
    #[test]
    fn high_internal_change_index_warns_and_still_signs_once() {
        let (network, payment, ordinary, context) = fixture();
        let pczt = Pczt::parse(&with_public_fixture_internal_change_output(
            &payment, &context, 1_001,
        ))
        .unwrap();
        let outputs = classify_transparent_outputs(network, &pczt, &context, 1).unwrap();
        assert_eq!(outputs.len(), 1);
        assert!(crate::spend_v2::transparent_change_index_unusual(
            &outputs[0]
        ));

        let reviewed = validate_transparent_inputs(network, &pczt, &context, 1).unwrap();
        let seed = bip39::Mnemonic::from_entropy(&[0_u8; 32])
            .unwrap()
            .to_seed_normalized("");
        let signatures =
            sign_transparent_inputs(network, &pczt, &context, &ordinary, &reviewed, &seed).unwrap();
        assert_eq!(signatures.len(), 1);
    }

    #[cfg(feature = "native-vault")]
    #[test]
    fn selected_seed_verification_covers_both_networks_and_rejects_a_foreign_t_context() {
        use crate::native_vault::VaultDraft;
        use zeroize::Zeroizing;

        let seed = bip39::Mnemonic::from_entropy(&[0u8; 32])
            .unwrap()
            .to_seed_normalized("");
        let foreign_seed = bip39::Mnemonic::from_entropy(&[1u8; 32])
            .unwrap()
            .to_seed_normalized("");
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let mut vault =
                VaultDraft::from_entropy_for_network(Zeroizing::new([0u8; 32]), network).unwrap();
            let words = vault.word_indices().unwrap();
            let answers = Zeroizing::new(
                vault
                    .confirmation_positions()
                    .map(|position| words[position as usize]),
            );
            vault.check_confirmation(answers.as_slice()).unwrap();
            let vault = vault.confirm(answers.as_slice()).unwrap();
            let account = vault.account_export().unwrap();
            let ordinary = AccountContext::from_account_export(&account).unwrap();
            let context = TransparentAccountContext::new(
                &ordinary,
                account.account_index,
                *account.seed_fingerprint.as_bytes(),
                ordinary.transparent_account_pubkey(),
            )
            .unwrap();
            context.verify_selected_seed(&ordinary, &seed).unwrap();

            let mut foreign_vault =
                VaultDraft::from_entropy_for_network(Zeroizing::new([1u8; 32]), network).unwrap();
            let foreign_words = foreign_vault.word_indices().unwrap();
            let foreign_answers = Zeroizing::new(
                foreign_vault
                    .confirmation_positions()
                    .map(|position| foreign_words[position as usize]),
            );
            foreign_vault
                .check_confirmation(foreign_answers.as_slice())
                .unwrap();
            let foreign_vault = foreign_vault.confirm(foreign_answers.as_slice()).unwrap();
            let foreign_account = foreign_vault.account_export().unwrap();
            let foreign_ordinary = AccountContext::from_account_export(&foreign_account).unwrap();
            let substituted = TransparentAccountContext::new(
                &ordinary,
                account.account_index,
                *foreign_account.seed_fingerprint.as_bytes(),
                foreign_ordinary.transparent_account_pubkey(),
            )
            .unwrap();
            assert_eq!(
                substituted.account_commitment(),
                ordinary.account_commitment()
            );
            assert_eq!(
                substituted.verify_selected_seed(&ordinary, &seed),
                Err(TransparentInputError::SeedMismatch)
            );
            assert_eq!(
                context.verify_selected_seed(&ordinary, &foreign_seed),
                Err(TransparentInputError::SeedMismatch)
            );
        }
    }

    #[cfg(feature = "native-vault")]
    #[test]
    fn signs_reviewed_input_as_verified_compact_ecdsa() {
        let (network, pczt, ordinary, context) = fixture();
        let reviewed = validate_transparent_inputs(network, &pczt, &context, 1).unwrap();
        let seed = bip39::Mnemonic::from_entropy(&[0; 32])
            .unwrap()
            .to_seed_normalized("");
        let signatures =
            sign_transparent_inputs(network, &pczt, &context, &ordinary, &reviewed, &seed).unwrap();

        assert_eq!(signatures.len(), 1);
        assert_eq!(signatures.capacity(), reviewed.len());
        assert_eq!(signatures[0].action_index, 0);
        let signature =
            secp256k1::ecdsa::Signature::from_compact(&signatures[0].signature).unwrap();
        let message = secp256k1::Message::from_digest(reviewed[0].sighash);
        let pubkey = secp256k1::PublicKey::from_slice(&reviewed[0].pubkey).unwrap();
        secp256k1::ecdsa::verify(&signature, message, &pubkey).unwrap();
    }
}
