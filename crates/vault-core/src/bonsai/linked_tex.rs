//! A Bonsai payment A and the TEX payment B that spends its intermediate output,
//! reviewed and approved together. A's consensus signatures cannot commit to B,
//! so one review covers both and one approval signs both.

use super::*;
use crate::transparent_inputs::TransparentDependency;
use transparent::keys::TransparentKeyScope;
use zcash_primitives::transaction::{
    TxVersion,
    txid::{TxIdDigester, to_txid},
};

/// Checks that B spends A's intermediate output in full to one TEX address, and adds
/// B to A's review. Returns what B's only input signs.
pub(super) fn check(
    account: &PqAccount,
    parent: &Pczt,
    bytes: &[u8],
    review: &mut PqReview,
) -> Result<move_in::Input, PqError> {
    if parent.has_shielded_activity() {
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
    // The review hash commits to this digest, so it is computed before any approval.
    let input = move_in::tex_input(key, &child)?;
    review.fee_above_standard |= fee > conventional_fee(&child, params, target, 0)?;
    review.linked_tex = Some(PqLinkedTexFees {
        intermediate: edge.value_zat,
        transfer_fee: review.fee,
        payment_fee: fee,
    });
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
    Ok(input)
}
