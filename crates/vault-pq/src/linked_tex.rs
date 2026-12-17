//! One mandatory transparent graph edge across two independently approved scans.
//! A's consensus signatures cannot commit to B. The same account key used for
//! pairing signs a separate, domain-bound receipt only after signing A.

use super::*;
use secp256k1::{Message, ecdsa};
use transparent::keys::{AccountPubKey, NonHardenedChildIndex, TransparentKeyScope};
use vault_core::transparent_inputs::TransparentDependency;
use zcash_primitives::transaction::{
    TxVersion,
    txid::{TxIdDigester, to_txid},
};

fn message(request: &PqTransparentRequest) -> Result<Message, PqError> {
    request
        .tex_approval_digest()
        .map(Message::from_digest)
        .map_err(|_| PqError::Malformed)
}

fn verify(
    account: &PqAccount,
    request: &PqTransparentRequest,
    proof: &[u8; 64],
) -> Result<(), PqError> {
    let verifier = AccountPubKey::deserialize(&account.transparent_account)
        .map_err(|_| PqError::WrongAccount)?
        .derive_address_pubkey(TransparentKeyScope::EXTERNAL, NonHardenedChildIndex::ZERO)
        .map_err(|_| PqError::WrongAccount)?;
    let signature = ecdsa::Signature::from_compact(proof).map_err(|_| PqError::ReviewChanged)?;
    ecdsa::verify(&signature, message(request)?, &verifier).map_err(|_| PqError::ReviewChanged)
}

pub(super) fn approve(
    seed: &[u8],
    account: &PqAccount,
    request: &PqTransparentRequest,
    response: PqTransparentResponse,
) -> Result<PqTransparentResponse, PqError> {
    let message = message(request)?;
    let mut slot = move_in::AccountKeySlot::new();
    let mut secret = slot
        .derive(seed, account)?
        .derive_external_secret_key(NonHardenedChildIndex::ZERO)
        .map_err(|_| PqError::Signing)?;
    let signature = ecdsa::sign(message, &secret);
    secret.non_secure_erase();
    let proof = Zeroizing::new(signature.serialize_compact());
    verify(account, request, &proof)?;
    response
        .with_tex_approval(*proof)
        .map_err(|_| PqError::Signing)
}

pub(super) fn check(
    account: &PqAccount,
    request: &PqTransparentRequest,
    parent: &Pczt,
    bytes: &[u8],
    review: &mut PqReview,
    signing: &mut Signing,
) -> Result<(), PqError> {
    if !matches!(signing, Signing::PqCoins(_)) || parent.has_shielded_activity() {
        return Err(PqError::Unsupported);
    }
    let [bridge] = parent.transparent().outputs().as_slice() else {
        return Err(PqError::Unsupported);
    };
    if review.outputs.len() >= preflight::MAX_OUTPUTS {
        return Err(PqError::ResourceLimit);
    }
    if review
        .outputs
        .iter()
        .skip(1)
        .any(|o| !o.is_claimed_own_key())
    {
        return Err(PqError::KeyOrigin);
    }
    if let Some(proof) = request.tex_approval() {
        verify(account, request, proof)?;
    }
    let params = account.params();
    let target = nu8_target(params)?;
    let network = params.network_type();
    let preflight = preflight::tex_child(bytes, network.coin_type())?;
    if preflight.expiry_height != u64::from(review.expiry_height) {
        return Err(PqError::ReviewChanged);
    }
    let child = Pczt::parse(bytes, &params, target).map_err(map_parse)?;
    if *Zeroizing::new(child.serialize()) != bytes {
        return Err(PqError::Malformed);
    }
    let [input] = child.transparent().inputs().as_slice() else {
        return Err(PqError::InputCount);
    };
    let [output] = child.transparent().outputs().as_slice() else {
        return Err(PqError::Unsupported);
    };
    let script = Script::from(bridge.script_pubkey());
    let owner = transparent_key::prove(account, bridge.bip32_derivation(), &script)?;
    let key = transparent_key::prove(
        account,
        input.bip32_derivation(),
        &Script::from(input.script_pubkey()),
    )?;
    let effects = move_in::transparent_effects(parent)?;
    let edge = TransparentDependency {
        effect_hash: *to_txid(TxVersion::V7, BranchId::Nu8, &effects.digest(TxIdDigester)).as_ref(),
        index: 0,
        value_zat: bridge.value().into_u64(),
        script_pubkey: &script.0.0,
    };
    if owner.scope != TransparentKeyScope::EPHEMERAL
        || key.scope != owner.scope
        || key.child != owner.child
    {
        return Err(PqError::ReviewChanged);
    }
    let intermediate = SigningRoundVerifiedIntermediate::linked_transparent(
        &edge,
        *input.prevout_txid().as_ref(),
        *input.prevout_index(),
        input.value().into_u64(),
        &key.public_key.serialize(),
    )
    .ok_or(PqError::ReviewChanged)?;

    let Some(TransparentAddress::PublicKeyHash(hash)) =
        TransparentAddress::from_script_pubkey(output.script_pubkey())
    else {
        return Err(PqError::Unsupported);
    };
    let address = ZcashAddress::from_tex(network, hash).encode();
    if output.user_address().as_ref() != Some(&address)
        || TransparentAddress::PublicKeyHash(hash).script() != *output.script_pubkey()
    {
        return Err(PqError::ReviewChanged);
    }
    let value = output.value().into_u64();
    let fee = child.fee().map_err(|_| PqError::Amounts)?.into_u64();
    if value == 0 || value.checked_add(fee) != Some(edge.value_zat) {
        return Err(PqError::Amounts);
    }
    // Compute the exact digest even during A's review, to reject an unsignable child.
    let input = move_in::tex_input(key, &child)?;
    if request.tex_approval().is_some() {
        *signing = Signing::TexPayment(Box::new(input));
        review.spend = PqSpend::TexPayment;
    }
    review.fee_above_standard |= fee > conventional_fee(&child, params, target, 0)?;
    review.fee = review.fee.checked_add(fee).ok_or(PqError::Amounts)?;
    review.intermediate = Some(intermediate);
    review.outputs[0].kind = PqOutputKind::Ephemeral;
    review.outputs.push(PqReviewOutput {
        kind: PqOutputKind::Transparent,
        address,
        value,
        claimed_own_key: false,
        unusual_index: false,
    });
    Ok(())
}
