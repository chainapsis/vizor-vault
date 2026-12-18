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

/// A member spends its immediate inputs. The round excludes verified transfers.
#[derive(Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub(super) enum CoinFunding {
    QuantumSafe,
    Transparent,
    Mixed,
}

pub(super) fn member_coin_funding(review: &SpendReview) -> Option<CoinFunding> {
    if !review.quantum_safe_inputs.is_empty() {
        Some(CoinFunding::QuantumSafe)
    } else if review.transaction_version == 7 && !review.transparent_inputs.is_empty() {
        Some(CoinFunding::Transparent)
    } else {
        None
    }
}

#[derive(Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub(super) enum CoinWarning {
    Payment,
    BatchPayment,
    BatchPaymentCrossPool,
    ShieldedRecipient,
    ShieldedRecipientPublicReturn,
    MixedRecipients,
    TexPayment,
    MoveIn,
    MoveOut,
    Shielding,
    Move,
}

#[derive(Serialize, PartialEq, Eq)]
pub(super) struct Presentation {
    pub(super) action: Action,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) coin_funding: Option<CoinFunding>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) coin_warning: Option<CoinWarning>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) public_recipient_count: Option<usize>,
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
    let mut public_recipients = 0;
    let mut moves_between_pools = false;
    let mut paid = 0;
    let mut outgoing = 0;
    let mut has_outgoing = false;
    let mut owned = 0;
    let mut public_return = 0;
    let mut shielded_gain = 0;
    let mut external = false;
    let mut shielded_recipient = false;
    let mut public_recipient = false;
    let mut public_output = false;
    let mut shielding = true;
    let mut moving_in = true;
    let mut spends_coins = false;
    let mut transparent_inputs = 0;
    let mut v7_transparent = false;
    for member in members {
        let r = member.review.source;
        let bonsai = member.coin_funding == Some(CoinFunding::QuantumSafe);
        spends_coins |= bonsai;
        transparent_inputs += r.transparent_inputs.len();
        let transparent = member.coin_funding == Some(CoinFunding::Transparent);
        v7_transparent |= transparent;
        let move_in = transparent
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
        // Check each transaction before opposing flows can cancel in round totals.
        let mut changed_pools = 0;
        for balance in &r.pool_balances {
            changed_pools += usize::from(balance.net_zat != 0);
            if matches!(balance.pool, ReviewPool::Ironwood | ReviewPool::Orchard) {
                add(&mut inputs, balance.input_zat)?;
                add(&mut outputs, balance.output_zat)?;
            }
        }
        moves_between_pools |= changed_pools > 1;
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
            public_output |= o.pool == ReviewPool::Transparent;
            if o.role == OutputRole::ExternalPayment {
                shielded_recipient |= o.pool != ReviewPool::Transparent;
                public_recipient |= o.pool == ReviewPool::Transparent;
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
                // Count the same final payment rows as the headline, including
                // claimed-own destinations until signing proves ownership.
                recipients += 1;
                public_recipients += usize::from(o.pool == ReviewPool::Transparent);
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
    let transfers = edges
        .iter()
        .filter(|e| e.pool() == vault_protocol::PoolId::Transparent)
        .count();
    let coin_funding = match (spends_coins, transparent_inputs > transfers) {
        (true, true) => Some(CoinFunding::Mixed),
        (true, false) => Some(CoinFunding::QuantumSafe),
        (false, true) if v7_transparent => Some(CoinFunding::Transparent),
        _ => None,
    };
    let coin_warning = coin_funding.as_ref().map(|_| match action {
        // Coin inputs expose the vault even if all recipients are shielded.
        Action::Send if members.len() > 1 && moves_between_pools => {
            CoinWarning::BatchPaymentCrossPool
        }
        Action::Send if members.len() > 1 => CoinWarning::BatchPayment,
        Action::Send if shielded_recipient && public_recipient => CoinWarning::MixedRecipients,
        Action::Send if shielded_recipient && public_output => {
            CoinWarning::ShieldedRecipientPublicReturn
        }
        Action::Send if shielded_recipient => CoinWarning::ShieldedRecipient,
        Action::Send => CoinWarning::Payment,
        Action::TexPayment => CoinWarning::TexPayment,
        Action::MoveIn => CoinWarning::MoveIn,
        Action::MoveOut => CoinWarning::MoveOut,
        Action::Shielding => CoinWarning::Shielding,
        Action::Move => CoinWarning::Move,
    });
    Ok(Presentation {
        action,
        coin_funding,
        public_recipient_count: matches!(
            coin_warning,
            Some(CoinWarning::BatchPayment | CoinWarning::BatchPaymentCrossPool)
        )
        .then_some(public_recipients),
        coin_warning,
        headline_zat,
        recipient_count: recipients,
    })
}
