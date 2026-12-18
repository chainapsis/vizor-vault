//! Payment UI facts computed only from the verified members and their edges.
use super::*;

#[derive(Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub(super) enum Action {
    Send,
    Move,
    MoveIn,
    MoveOut,
    Shielding,
    TexPayment,
}

#[derive(Serialize, PartialEq, Eq)]
pub(super) struct Presentation {
    pub(super) action: Action,
    pub(super) headline_zat: u64,
    pub(super) recipient_count: usize,
}

fn add(sum: &mut u64, amount: u64) -> Result<(), VaultNativeStatus> {
    *sum = sum
        .checked_add(amount)
        .ok_or(VaultNativeStatus::BindingMismatch)?;
    Ok(())
}

fn linked_tex(
    members: &[RoundMemberEnvelope<'_>],
    edges: &[SigningRoundVerifiedIntermediate],
) -> bool {
    let ([parent, child], [link]) = (members, edges) else {
        return false;
    };
    let a = parent.review.source;
    let b = child.review.source;
    let ([recipient], [input]) = (b.outputs.as_slice(), b.transparent_inputs.as_slice()) else {
        return false;
    };
    link.parent_ordinal() == parent.ordinal
        && link.pool() == vault_protocol::PoolId::Transparent
        && a.expiry_height == b.expiry_height
        && b.inputs.is_empty()
        && b.quantum_safe_inputs.is_empty()
        && b.opaque_zero_outputs.is_empty()
        && recipient.address_kind == AddressKind::Tex
        && recipient.role == OutputRole::ExternalPayment
        && input.value_zat == link.value_zat()
        && a.outputs.iter().all(|o| {
            if o.pool == ReviewPool::Transparent && o.action_index == link.action_index() {
                o.address_kind == AddressKind::Transparent && o.amount_zat == link.value_zat()
            } else {
                o.role != OutputRole::ExternalPayment
            }
        })
}

pub(super) fn presentation(
    members: &[RoundMemberEnvelope<'_>],
    edges: &[SigningRoundVerifiedIntermediate],
) -> Result<Presentation, VaultNativeStatus> {
    let mut recipients = 0;
    let mut paid = 0;
    let mut outgoing = 0;
    let mut has_outgoing = false;
    let mut owned = 0;
    let mut public_return = 0;
    let mut shielded_gain = 0;
    let mut external = false;
    let mut shielding = true;
    let mut moving_in = true;
    let mut spends_coins = false;
    for member in members {
        let r = member.review.source;
        let bonsai = !r.quantum_safe_inputs.is_empty();
        spends_coins |= bonsai;
        let move_in = r.transaction_version == 7
            && !r.transparent_inputs.is_empty()
            && r.outputs
                .iter()
                .any(|o| o.role == OutputRole::ClaimedOwnPayment);
        moving_in &= move_in;
        let sapling = r
            .action_counts
            .iter()
            .any(|a| a.pool == ReviewPool::Sapling);
        let self_sapling = sapling
            && !r.outputs.iter().any(|o| {
                o.role == OutputRole::ExternalPayment
                    || (o.amount_zat > 0
                        && o.pool == ReviewPool::Transparent
                        && o.role != OutputRole::OwnedInternal)
            });
        let (mut inputs, mut outputs) = (0, 0);
        for balance in &r.pool_balances {
            if matches!(balance.pool, ReviewPool::Ironwood | ReviewPool::Orchard) {
                add(&mut inputs, balance.input_zat)?;
                add(&mut outputs, balance.output_zat)?;
            }
        }
        let gain = outputs.saturating_sub(inputs);
        add(&mut shielded_gain, gain)?;
        shielding &= !self_sapling
            && gain > 0
            && (bonsai || r.transparent_inputs.iter().any(|i| i.value_zat > 0));
        for o in &r.outputs {
            if edges.iter().any(|e| {
                e.parent_ordinal() == member.ordinal
                    && e.action_index() == o.action_index
                    && e.pool() == vault_protocol::PoolId::from(o.pool)
            }) || (sapling && o.amount_zat == 0)
            {
                continue;
            }
            if o.role == OutputRole::OwnedInternal
                || (o.role == OutputRole::OwnedExternalPayment
                    && (bonsai || move_in || self_sapling))
            {
                add(&mut owned, o.amount_zat)?;
                if o.pool == ReviewPool::Transparent {
                    add(&mut public_return, o.amount_zat)?;
                }
            } else {
                recipients += 1;
                external |= o.role == OutputRole::ExternalPayment;
                if matches!(
                    o.role,
                    OutputRole::ExternalPayment | OutputRole::ClaimedOwnPayment
                ) {
                    has_outgoing = true;
                    add(&mut outgoing, o.amount_zat)?;
                }
                add(&mut paid, o.amount_zat)?;
            }
        }
    }
    let (action, headline_zat) = if linked_tex(members, edges) {
        // Claimed own outputs still count as leaving, but only the TEX payment is the headline.
        (
            Action::TexPayment,
            members[1].review.source.outputs[0].amount_zat,
        )
    } else if moving_in && !external {
        (Action::MoveIn, paid)
    } else if recipients > 0 {
        // A mixed collection labels its headline "To other recipients".
        // Proven self-payments remain in the rows but do not leave the account.
        (Action::Send, if has_outgoing { outgoing } else { paid })
    } else if spends_coins && public_return > 0 {
        (Action::MoveOut, owned)
    } else if shielding {
        (Action::Shielding, shielded_gain)
    } else {
        (Action::Move, owned)
    };
    Ok(Presentation {
        action,
        headline_zat,
        recipient_count: recipients,
    })
}
