//! Ordinary transparent coins of the account, moved to its own post-quantum keys.
//!
//! Every input and every transparent output is proven ours from the account's public
//! key. Every post-quantum output must claim to be ours, and signing proves the
//! claim. So a signature made here can pay nobody else.
//!
//! The coins come without the transactions that created them. A v7 signature commits
//! to the value and script of every ordinary coin spent and to the fee, so a request
//! that misstates one gets signatures that the network refuses.

use pczt::v3::Pczt;
use secp256k1::{Message, PublicKey, ecdsa};
use transparent::{
    address::{Script, TransparentAddress},
    bundle::EffectsOnly,
    keys::{AccountPrivKey, AccountPubKey, NonHardenedChildIndex, TransparentKeyScope},
};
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
use zip32::AccountId;

use crate::{
    Nu8Testnet, PqAccount, PqError, PqOutputKind, PqReviewOutput, Signing, Spent, outputs,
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

struct Key {
    scope: TransparentKeyScope,
    child: NonHardenedChildIndex,
    public_key: PublicKey,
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

/// Proves every input ours: the account's key at its path owns the coin.
fn keys(account: &PqAccount, pczt: &Pczt) -> Result<Vec<Key>, PqError> {
    let account_key = AccountPubKey::deserialize(&account.transparent_account)
        .map_err(|_| PqError::WrongAccount)?;
    let mut keys = Vec::new();
    for input in pczt.transparent().inputs() {
        if input.prevout_txid().is_null() {
            return Err(PqError::Outpoint);
        }
        if input.value().into_u64() == 0 {
            return Err(PqError::Amounts);
        }
        // Preflight requires exactly one.
        let (listed, derivation) = input
            .bip32_derivation()
            .first_key_value()
            .ok_or(PqError::KeyOrigin)?;
        let path = derivation.derivation_path().as_slice();
        let &[_, _, _, scope, child] = path else {
            return Err(PqError::KeyOrigin);
        };
        if *derivation.seed_fingerprint() != account.seed_fingerprint {
            return Err(PqError::KeyOrigin);
        }
        let scope = match u32::from(scope) {
            0 => TransparentKeyScope::EXTERNAL,
            1 => TransparentKeyScope::INTERNAL,
            2 => TransparentKeyScope::EPHEMERAL,
            _ => return Err(PqError::KeyOrigin),
        };
        let child = NonHardenedChildIndex::from_index(child.into()).ok_or(PqError::KeyOrigin)?;
        // Checks the purpose, coin type and account as well.
        let public_key = account_key
            .derive_pubkey_at_bip32_path(&Nu8Testnet, AccountId::ZERO, path)
            .map_err(|_| PqError::KeyOrigin)?;
        let owned = TransparentAddress::from_pubkey(&public_key).script();
        if *listed != public_key.serialize()
            || Script::from(input.script_pubkey()) != Script::from(&owned)
        {
            return Err(PqError::NotOwned);
        }
        keys.push(Key {
            scope,
            child,
            public_key,
        });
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
    let mut fields = V7Fields::default();
    fields.value_deltas.transparent = fee;
    fields.value_deltas.fee = -fee;
    let effects = TransactionData::<Effects>::from_parts_v7_with_pq(
        BranchId::Nu8,
        0, // lock time; parsing refuses any other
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

/// Signs every input. The caller has proven every claim.
pub(crate) fn sign(
    seed: &[u8],
    request: &PqTransparentRequest,
    inputs: &[Input],
) -> Result<PqTransparentResponse, PqError> {
    let account = AccountPrivKey::from_seed(&Nu8Testnet, seed, AccountId::ZERO)
        .map_err(|_| PqError::Signing)?;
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
