//! Ordinary transparent coins of the account, moved to its own post-quantum keys.
//!
//! Every input and every transparent output is proven ours from the account's public
//! key. Every post-quantum output must claim to be ours, and signing proves the
//! claim. So a signature made here can pay nobody else.
//!
//! The coins come without the transactions that created them. A v7 signature commits
//! to the value and script of every ordinary coin spent and to the fee, so a request
//! that misstates one gets signatures that the network refuses.

use core::mem::{MaybeUninit, needs_drop};

use pczt::v3::Pczt;
use secp256k1::{Message, ecdsa};
use transparent::{address::Script, bundle::EffectsOnly, keys::AccountPrivKey};
use vault_protocol::{
    ActionSignature, PoolId,
    pq_transparent::{PqTransparentRequest, PqTransparentResponse},
};
use zakura_pq_keys::PqKeyIndex;
use zcash_primitives::transaction::{
    Authorization, Authorized, TransactionData,
    sighash::{SignableInput, V7SignatureHashes},
    v7::V7Fields,
};
use zcash_protocol::{consensus::BranchId, value::ZatBalance};
use zeroize::Zeroize as _;
use zip32::AccountId;

use crate::{
    Nu8Testnet, PqAccount, PqError, PqOutputKind, PqReviewOutput, Signing, Spent, outputs,
    transparent_key::{self, Key},
};

/// The only key a move-in pays. A restored wallet always watches it, and might not
/// look as far as any later one.
const RECEIVING_KEY: PqKeyIndex = PqKeyIndex::ZERO;

/// One ordinary coin, proven ours, and what signs it.
pub(crate) struct Input {
    key: Key,
    digest: [u8; 32],
}

impl Input {
    pub(crate) fn digest(&self) -> [u8; 32] {
        self.digest
    }
}

pub(crate) fn check(
    account: &PqAccount,
    request: &PqTransparentRequest,
    pczt: &Pczt,
) -> Result<Spent, PqError> {
    if request.funding().next().is_some() {
        return Err(PqError::Funding);
    }
    let keys = keys(account, pczt)?;
    let input_value = pczt
        .transparent()
        .inputs()
        .iter()
        .try_fold(0u64, |sum, input| sum.checked_add(input.value().into_u64()))
        .ok_or(PqError::Amounts)?;
    // Refuses a claim to any later key.
    let (mut outputs, claims) = outputs(pczt, account, RECEIVING_KEY)?;
    keep(pczt, &mut outputs)?;
    let inputs = keys
        .into_iter()
        .zip(digests(pczt)?)
        .map(|(key, digest)| Input { key, digest })
        .collect();
    Ok(Spent {
        input_value,
        outputs,
        claims,
        signing: Signing::MoveIn(inputs),
    })
}

/// Proves every input ours.
fn keys(account: &PqAccount, pczt: &Pczt) -> Result<Vec<Key>, PqError> {
    let mut keys = Vec::new();
    for input in pczt.transparent().inputs() {
        if input.prevout_txid().is_null() {
            return Err(PqError::Outpoint);
        }
        if input.value().into_u64() == 0 {
            return Err(PqError::Amounts);
        }
        let script = Script::from(input.script_pubkey());
        keys.push(transparent_key::prove(
            account,
            input.bip32_derivation(),
            &script,
        )?);
    }
    Ok(keys)
}

/// Requires every output to stay in the account.
/// Transparent change must return to the address of an input, all of which are
/// proven ours. The transparent outputs come first in both lists.
fn keep(pczt: &Pczt, outputs: &mut [PqReviewOutput]) -> Result<(), PqError> {
    for (reviewed, output) in outputs.iter_mut().zip(pczt.transparent().outputs()) {
        let script = Script::from(output.script_pubkey());
        let mut inputs = pczt.transparent().inputs().iter();
        if !inputs.any(|input| Script::from(input.script_pubkey()) == script) {
            return Err(PqError::Unsupported);
        }
        reviewed.kind = PqOutputKind::TransparentChange;
    }
    if outputs.iter().any(|output| !output.stays_in_account()) {
        return Err(PqError::KeyOrigin);
    }
    Ok(())
}

/// The transaction without proofs or signatures. It has no shielded bundle, so the
/// shielded types only fill their places.
struct Effects;

impl Authorization for Effects {
    type TransparentAuth = EffectsOnly;
    type SaplingAuth = <Authorized as Authorization>::SaplingAuth;
    type OrchardAuth = <Authorized as Authorization>::OrchardAuth;
}

/// What each input signs. Upstream keeps its own assembly of the same parts private;
/// tests hold the two equal.
fn digests(pczt: &Pczt) -> Result<Vec<[u8; 32]>, PqError> {
    // Nothing is shielded, so the fee is all that the coins hold beyond the outputs.
    let fee = ZatBalance::from(pczt.fee().map_err(|_| PqError::Amounts)?);
    // Preflight refuses a lock time and a ZIP 233 amount, so both are zero here.
    let mut fields = V7Fields::default();
    fields.value_deltas.transparent = fee;
    fields.value_deltas.fee = -fee;
    let effects = TransactionData::<Effects>::from_parts_v7_with_pq(
        BranchId::Nu8,
        0, // lock time
        pczt.expiry_height(),
        pczt.transparent()
            .extract_effects()
            .map_err(|_| PqError::Unsupported)?,
        None,
        None,
        None,
        fields,
        pczt.pq_transparent().extract_effects(),
    )
    .map_err(|_| PqError::Unsupported)?;
    effects
        .check_v7_transaction_rules()
        .map_err(|_| PqError::Unsupported)?;
    let hashes = V7SignatureHashes::new(&effects, &[]).map_err(|_| PqError::Unsupported)?;
    pczt.transparent()
        .inputs()
        .iter()
        .enumerate()
        .map(|(index, input)| {
            input
                .with_signable_input(index, |signable| {
                    hashes.signature_hash(&SignableInput::Transparent(signable))
                })
                .map(|digest| *digest.as_ref())
                .map_err(|_| PqError::Unsupported)
        })
        .collect()
}

// zakura-transparent 7.0.0-alpha.8 AccountPrivKey wraps bip32 0.6.0
// ExtendedPrivateKey<secp256k1 0.33.1 SecretKey>, the same inline layout that
// vault-store's InlineKeySlot audits for 5.4.0: no allocation, reference or
// nested destructor. A dependency that adds one must fail compilation here,
// because the slot below never runs the key's destructor. Re-audit both slots
// together.
const _: () = assert!(!needs_drop::<AccountPrivKey>());

/// Holds the account's private key in place and erases its storage on every exit.
/// Only the borrow that `hold` returns reaches the key, so no unsafe read is needed.
struct AccountKeySlot(MaybeUninit<AccountPrivKey>);

impl AccountKeySlot {
    fn hold(&mut self, key: AccountPrivKey) -> &AccountPrivKey {
        self.0.write(key)
    }
}

impl Drop for AccountKeySlot {
    fn drop(&mut self) {
        self.0.zeroize();
    }
}

/// Signs every input. The caller has proven every claim.
pub(crate) fn sign(
    seed: &[u8],
    request: &PqTransparentRequest,
    inputs: &[Input],
) -> Result<PqTransparentResponse, PqError> {
    let mut slot = AccountKeySlot(MaybeUninit::uninit());
    let account = slot.hold(
        AccountPrivKey::from_seed(&Nu8Testnet, seed, AccountId::ZERO)
            .map_err(|_| PqError::Signing)?,
    );
    // Growing the vector would leave copies of its signatures behind.
    let mut signatures = Vec::with_capacity(inputs.len());
    for (action_index, Input { key, digest }) in (0..).zip(inputs) {
        let message = Message::from_digest(*digest);
        let mut secret = account
            .derive_secret_key(key.scope, key.child)
            .map_err(|_| PqError::Signing)?;
        let signature =
            (secret.public_key() == key.public_key).then(|| ecdsa::sign(message, &secret));
        // SecretKey is Copy without Drop, so erase this copy explicitly.
        secret.non_secure_erase();
        let signature = signature.ok_or(PqError::NotOwned)?;
        ecdsa::verify(&signature, message, &key.public_key).map_err(|_| PqError::Signing)?;
        signatures.push(ActionSignature {
            pool: PoolId::Transparent,
            action_index,
            signature: signature.serialize_compact(),
        });
    }
    PqTransparentResponse::for_transparent_inputs(request, signatures).map_err(|_| PqError::Signing)
}
