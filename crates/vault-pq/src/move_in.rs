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

use crate::{
    Claim, PqAccount, PqError, PqOutputKind, PqReviewOutput, Signing, Spent, outputs,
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
    keep(pczt, &keys, &mut outputs, &claims)?;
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

/// Requires every output to pay the account's keys, independently of the
/// conservative review classification of an external PQ payment as leaving.
/// Transparent change must return to the address of an input, all of which are
/// proven ours. The transparent outputs come first in both lists. Every post-quantum
/// output must claim this seed's key: `outputs` makes one claim for each that does.
/// How the review shows such an output plays no part here.
fn keep(
    pczt: &Pczt,
    input_keys: &[Key],
    outputs: &mut [PqReviewOutput],
    claims: &[Claim],
) -> Result<(), PqError> {
    for (reviewed, output) in outputs.iter_mut().zip(pczt.transparent().outputs()) {
        let script = Script::from(output.script_pubkey());
        let (_, key) = pczt
            .transparent()
            .inputs()
            .iter()
            .zip(input_keys)
            .find(|(input, _)| Script::from(input.script_pubkey()) == script)
            .ok_or(PqError::Unsupported)?;
        reviewed.kind = PqOutputKind::TransparentChange;
        // The matching input proves the return path even when the output omits it.
        reviewed.unusual_index |= key.unusual_index();
    }
    if claims.len() != pczt.pq_transparent().outputs().len() {
        return Err(PqError::KeyOrigin);
    }
    Ok(())
}

/// The transaction without proofs or signatures. It has no shielded bundle, so the
/// shielded types only fill their places.
pub(super) struct Effects;

impl Authorization for Effects {
    type TransparentAuth = EffectsOnly;
    type SaplingAuth = <Authorized as Authorization>::SaplingAuth;
    type OrchardAuth = <Authorized as Authorization>::OrchardAuth;
}

/// What each input signs. Upstream keeps its own assembly of the same parts private;
/// tests hold the two equal.
fn digests(pczt: &Pczt) -> Result<Vec<[u8; 32]>, PqError> {
    let effects = transparent_effects(pczt)?;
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

pub(super) fn tex_input(key: Key, child: &Pczt) -> Result<Input, PqError> {
    let [digest] = digests(child)?
        .try_into()
        .map_err(|_| PqError::InputCount)?;
    Ok(Input { key, digest })
}

/// Both linked legs and move-ins have only transparent value and the fee.
pub(super) fn transparent_effects(pczt: &Pczt) -> Result<TransactionData<Effects>, PqError> {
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
    Ok(effects)
}

// zakura-transparent 7.0.0 AccountPrivKey wraps bip32 0.6.0
// ExtendedPrivateKey<secp256k1 0.33.1 SecretKey>, the same inline layout that
// vault-store's InlineKeySlot audits for 7.0.0: no allocation, reference or
// nested destructor. A dependency that adds one must fail compilation here,
// because the slot below never runs the key's destructor. Re-audit both slots
// together.
const _: () = assert!(!needs_drop::<AccountPrivKey>());

/// Holds the account's private key in place and erases its storage on every exit.
/// Only the borrow that `derive` returns reaches the key, so no unsafe read is needed.
pub(super) struct AccountKeySlot(MaybeUninit<AccountPrivKey>);

impl AccountKeySlot {
    pub(super) fn new() -> Self {
        Self(MaybeUninit::uninit())
    }

    pub(super) fn derive(
        &mut self,
        seed: &[u8],
        selected: &PqAccount,
    ) -> Result<&AccountPrivKey, PqError> {
        let key = AccountPrivKey::from_seed(
            &selected.params(),
            seed,
            vault_core::zip32_account(selected.account_index),
        )
        .map_err(|_| PqError::Signing)?;
        #[cfg(test)]
        tests::HELD.set(tests::HELD.get() + 1);
        Ok(self.0.write(key))
    }
}

impl Drop for AccountKeySlot {
    fn drop(&mut self) {
        self.0.zeroize();
        #[cfg(test)]
        tests::ERASED.set(tests::ERASED.get() + 1);
    }
}

/// Signs every input. The caller has proven every claim.
pub(crate) fn sign(
    seed: &[u8],
    selected: &PqAccount,
    request: &PqTransparentRequest,
    inputs: &[Input],
) -> Result<PqTransparentResponse, PqError> {
    let mut slot = AccountKeySlot::new();
    let account = slot.derive(seed, selected)?;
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

/// The slot's bytes cannot be read here, where unsafe code is forbidden; vault-store's
/// InlineKeySlot test observes the same erasure of the same layout. These pin that the
/// account key is held in the slot and erased once on every exit from signing.
#[cfg(test)]
mod tests {
    use std::cell::Cell;

    use vault_protocol::{AccountCommitment, NetworkId, RequestId};
    use vault_test_host::pq_wallet::PqWallet;

    use super::*;
    use crate::{Signing, check};

    thread_local! {
        pub(super) static HELD: Cell<usize> = const { Cell::new(0) };
        pub(super) static ERASED: Cell<usize> = const { Cell::new(0) };
    }

    const COMMITMENT: AccountCommitment = AccountCommitment::new([7; 32]);

    fn account(wallet: &PqWallet) -> PqAccount {
        PqAccount {
            account_index: vault_protocol::VaultAccountIndex::SELECTED,
            network: NetworkId::Testnet,
            commitment: COMMITMENT,
            seed_fingerprint: wallet.origin(0).unwrap().seed_fingerprint,
            transparent_account: wallet.account_public_key().unwrap(),
            orchard_viewing_key: wallet.orchard_viewing_key().unwrap(),
        }
    }

    /// A move-in of two coins at different paths, its request and its checked inputs.
    fn move_in() -> (PqWallet, PqTransparentRequest, Vec<Input>) {
        let wallet = PqWallet::public("").unwrap();
        let mut payment = wallet.move_in(0).unwrap();
        payment.coins = vec![wallet.coin(0, 0).unwrap(), wallet.coin(1, 7).unwrap()];
        let pczt = wallet.build(&payment).unwrap().pczt;
        let request = PqTransparentRequest::new(
            RequestId::new([9; 32]),
            NetworkId::Testnet,
            COMMITMENT,
            &pczt,
            &[],
        )
        .unwrap();
        let Signing::MoveIn(inputs) = check(&account(&wallet), &request).unwrap().signing else {
            panic!("not a move-in");
        };
        (wallet, request, inputs)
    }

    /// The account keys this thread's signing held and erased while `run` ran.
    fn slots<R>(run: impl FnOnce() -> R) -> (R, usize, usize) {
        HELD.set(0);
        ERASED.set(0);
        let result = run();
        (result, HELD.get(), ERASED.get())
    }

    #[test]
    fn account_binding_erases_the_slot_even_when_the_viewing_key_disagrees() {
        let wallet = PqWallet::public("").unwrap();
        let mut selected = account(&wallet);
        let export = |selected: &PqAccount| slots(|| crate::account_keys(wallet.seed(), selected));
        let (keys, held, erased) = export(&selected);
        assert!(keys.unwrap().binding_signature().is_some());
        assert_eq!((held, erased), (1, 1));
        selected.transparent_account[0] ^= 1;
        let (keys, held, erased) = export(&selected);
        assert_eq!(keys.unwrap_err(), PqError::WrongAccount);
        assert_eq!((held, erased), (1, 1));
    }

    #[test]
    fn the_account_key_is_held_and_erased_when_signing_succeeds() {
        let (wallet, request, _) = move_in();
        let approved = crate::review(account(&wallet), &request).unwrap().hash();
        let (signed, held, erased) =
            slots(|| crate::sign(wallet.seed(), account(&wallet), &request, approved));
        assert_eq!(signed.unwrap().transparent_signatures().len(), 2);
        assert_eq!((held, erased), (1, 1));
    }

    #[test]
    fn a_move_in_does_not_depend_on_how_own_key_outputs_are_shown() {
        let (wallet, request, _) = move_in();
        let params = account(&wallet).params();
        let target = crate::nu8_target(params).unwrap();
        let pczt = Pczt::parse(request.pczt(), &params, target).unwrap();
        let (mut outputs, claims) =
            crate::outputs(&pczt, &account(&wallet), RECEIVING_KEY).unwrap();
        // Clearing a display claim cannot replace the independently checked origins.
        for output in &mut outputs {
            output.claimed_own_key = false;
        }
        let input_keys = keys(&account(&wallet), &pczt).unwrap();
        keep(&pczt, &input_keys, &mut outputs, &claims).unwrap();
        // An output without a claim leaves the account, however it is shown.
        for output in &mut outputs {
            output.claimed_own_key = true;
        }
        assert_eq!(
            keep(&pczt, &input_keys, &mut outputs, &[]),
            Err(PqError::KeyOrigin)
        );
    }

    #[test]
    fn the_account_key_is_erased_when_signing_stops_midway() {
        let (wallet, request, mut inputs) = move_in();
        // The second coin's path with the first coin's key: the first input signs,
        // then the second is not ours.
        let first = inputs[0].key.public_key;
        inputs[1].key.public_key = first;
        let (signed, held, erased) =
            slots(|| sign(wallet.seed(), &account(&wallet), &request, &inputs));
        assert_eq!(signed.unwrap_err(), PqError::NotOwned);
        assert_eq!((held, erased), (1, 1));
    }
}
