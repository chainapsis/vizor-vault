//! Payment UI facts computed only from the verified members and their edges.
use super::*;

#[derive(Debug, Serialize, Deserialize, PartialEq, Eq)]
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
#[derive(Debug, Serialize, Deserialize, PartialEq, Eq)]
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

#[derive(Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub(super) enum CoinWarning {
    Payment,
    BatchPayment,
    BatchPaymentCrossPool,
    ShieldedRecipient,
    ShieldedRecipientPublicReturn,
    TexPayment,
    MoveIn,
    MoveOut,
    Shielding,
    Move,
}

#[derive(Debug, Serialize, PartialEq, Eq)]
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
    /// External outputs summed across the verified aggregate pools.
    pub(super) external_outgoing_zat: u64,
    /// Owned change outside the shown destinations and verified intermediates.
    pub(super) unlisted_change_zat: u64,
    /// What a linked TEX payment takes from the vault to fund its temporary
    /// address: that transfer and its fee.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) vault_funds_zat: Option<u64>,
}

/// Display-only amounts of one verified member. They are derived from that
/// member's outputs, so the review hash and binding do not cover them; the
/// strict read-back recomputes each before Flutter receives the review.
#[derive(Serialize, PartialEq, Eq, Debug)]
pub(super) struct MemberAmounts {
    /// The paying outputs, or the owned destinations of a move.
    pub(super) destination_zat: u64,
    /// Owned internal outputs.
    pub(super) change_zat: u64,
    /// Change that is not already shown as a destination.
    pub(super) unlisted_change_zat: u64,
}

fn add(sum: &mut u64, amount: u64) -> Result<(), VaultNativeStatus> {
    *sum = sum
        .checked_add(amount)
        .ok_or(VaultNativeStatus::BindingMismatch)?;
    Ok(())
}

fn sum<'a>(
    outputs: impl Iterator<Item = &'a vizor_vault_core::spend::SpendOutput>,
) -> Result<u64, VaultNativeStatus> {
    let mut total = 0;
    for output in outputs {
        add(&mut total, output.amount_zat)?;
    }
    Ok(total)
}

/// Member output classes shared by the payment review screens.
struct MemberOutputs<'a> {
    review: &'a SpendReview,
    sapling_spends: bool,
    sapling_move: bool,
}

impl<'a> MemberOutputs<'a> {
    fn new(review: &'a SpendReview) -> Self {
        let sapling_spends = review
            .required_signatures
            .iter()
            .any(|signature| signature.pool == ReviewPool::Sapling);
        let mut member = Self {
            review,
            sapling_spends,
            sapling_move: false,
        };
        // A self-only Sapling move keeps a proven owned transparent payment public.
        member.sapling_move = review
            .action_counts
            .iter()
            .any(|count| count.pool == ReviewPool::Sapling)
            && review
                .outputs
                .iter()
                .all(|output| output.role != OutputRole::ExternalPayment)
            && !member
                .destinations()
                .any(|output| output.pool == ReviewPool::Transparent);
        member
    }

    /// Owned zero Sapling padding is not a payment destination.
    fn destinations(&self) -> impl Iterator<Item = &'a vizor_vault_core::spend::SpendOutput> + '_ {
        self.review.outputs.iter().filter(|output| {
            output.role != OutputRole::OwnedInternal
                && (!self.sapling_spends || output.amount_zat > 0)
        })
    }

    /// The outputs a payment review lists as destinations.
    fn is_primary(&self, output: &vizor_vault_core::spend::SpendOutput) -> bool {
        if self.sapling_move {
            output.amount_zat > 0
        } else {
            output.role != OutputRole::OwnedInternal
                && (!self.sapling_spends || output.amount_zat > 0)
        }
    }

    fn change(&self) -> impl Iterator<Item = &'a vizor_vault_core::spend::SpendOutput> {
        self.review
            .outputs
            .iter()
            .filter(|output| output.role == OutputRole::OwnedInternal)
    }
}

pub(super) fn member_amounts(review: &SpendReview) -> Result<MemberAmounts, VaultNativeStatus> {
    let member = MemberOutputs::new(review);
    let paying = || {
        member.destinations().filter(|output| {
            matches!(
                output.role,
                OutputRole::ExternalPayment | OutputRole::ClaimedOwnPayment
            )
        })
    };
    let destination_zat = if paying().next().is_some() {
        sum(paying())?
    } else if member.sapling_move || member.destinations().next().is_none() {
        sum(review.outputs.iter())?
    } else {
        sum(member.destinations())?
    };
    let change_zat = sum(member.change())?;
    let has_primary = review
        .outputs
        .iter()
        .any(|output| member.is_primary(output));
    Ok(MemberAmounts {
        destination_zat,
        change_zat,
        unlisted_change_zat: if has_primary && !member.sapling_move {
            change_zat
        } else {
            0
        },
    })
}

fn is_intermediate(
    edges: &[SigningRoundVerifiedIntermediate],
    ordinal: u32,
    output: &vizor_vault_core::spend::SpendOutput,
) -> bool {
    edges.iter().any(|edge| {
        edge.parent_ordinal() == ordinal
            && edge.action_index() == output.action_index
            && edge.pool() == vizor_vault_protocol::PoolId::from(output.pool)
    })
}

/// Round change outside every shown destination and verified intermediate.
fn unlisted_round_change(
    members: &[RoundMemberEnvelope<'_>],
    edges: &[SigningRoundVerifiedIntermediate],
) -> Result<u64, VaultNativeStatus> {
    let mut shown = false;
    let mut change = 0;
    for envelope in members {
        let member = MemberOutputs::new(envelope.review.source);
        let current = |output: &&vizor_vault_core::spend::SpendOutput| {
            !is_intermediate(edges, envelope.ordinal, output)
        };
        shown |= member
            .review
            .outputs
            .iter()
            .filter(current)
            .any(|output| member.is_primary(output));
        if !member.sapling_move {
            add(&mut change, sum(member.change().filter(current))?)?;
        }
    }
    Ok(if shown { change } else { 0 })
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
        && link.pool() == vizor_vault_protocol::PoolId::Transparent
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
    pools: &[SigningRoundPoolReview],
) -> Result<Presentation, VaultNativeStatus> {
    let mut external_outgoing_zat = 0;
    for pool in pools {
        add(&mut external_outgoing_zat, pool.external_output_zat())?;
    }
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
            if is_intermediate(edges, member.ordinal, o) || (sapling && o.amount_zat == 0) {
                continue;
            }
            public_output |= o.pool == ReviewPool::Transparent;
            if o.role == OutputRole::ExternalPayment {
                shielded_recipient |= o.pool != ReviewPool::Transparent;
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
    let vault_funds_zat = if action == Action::TexPayment {
        let mut funds = edges[0].value_zat();
        add(&mut funds, members[0].review.source.fee_zat)?;
        Some(funds)
    } else {
        None
    };
    let transfers = edges
        .iter()
        .filter(|e| e.pool() == vizor_vault_protocol::PoolId::Transparent)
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
        Action::Send if members.len() > 1 || (shielded_recipient && public_recipients > 0) => {
            CoinWarning::BatchPayment
        }
        // Only an owned transparent output counts as a public return.
        Action::Send if shielded_recipient && public_recipients == 0 && public_output => {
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
        external_outgoing_zat,
        unlisted_change_zat: unlisted_round_change(members, edges)?,
        vault_funds_zat,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use vizor_vault_core::ReviewNetwork;
    use vizor_vault_core::spend::{
        QuantumSafeInput, ReceiverKind, ResourceUsage, SpendMemoKind, SpendOutput, SpendScope,
    };

    fn quantum_safe_review(outputs: Vec<SpendOutput>) -> SpendReview {
        SpendReview {
            schema_version: 1,
            request_id: [0x11; 32],
            request_digest: [0x22; 32],
            network: ReviewNetwork::Testnet,
            account_commitment: [0x33; 32],
            transaction_version: 7,
            consensus_branch_id: 0,
            expiry_height: 0,
            scope: SpendScope::Single,
            effect_hash: [0x44; 32],
            shielded_sighash: [0x55; 32],
            inputs: vec![],
            transparent_inputs: vec![],
            quantum_safe_inputs: vec![QuantumSafeInput {
                receiver_kind: ReceiverKind::QuantumSafe,
                action_index: 0,
                prevout_txid: [0x66; 32],
                prevout_index: 0,
                value_zat: 1_500_000,
                commitment: [0x77; 32],
                key_index: 0,
                digest: [0x88; 32],
            }],
            outputs,
            opaque_zero_outputs: vec![],
            pool_balances: vec![],
            fee_zat: 50_000,
            conventional_fee_zat: 50_000,
            fee_overpay_zat: 0,
            change_index_unusual: false,
            external_payment_zat: 0,
            external_debit_zat: 0,
            required_signatures: vec![],
            action_counts: vec![],
            resource_usage: ResourceUsage {
                signer_pczt_bytes: 1,
                total_actions: 1,
                required_signatures: 1,
                review_protobuf_bytes: 1,
            },
        }
    }

    fn output(
        pool: ReviewPool,
        action_index: u32,
        role: OutputRole,
        address_kind: AddressKind,
        receiver_kind: ReceiverKind,
        amount_zat: u64,
    ) -> SpendOutput {
        SpendOutput {
            pool,
            action_index,
            role,
            address_kind,
            receiver_kind,
            address: String::from("test-address"),
            receiver: vec![0xaa],
            amount_zat,
            memo: None,
            memo_kind: SpendMemoKind::None,
        }
    }

    #[test]
    fn single_quantum_safe_mixed_pool_external_recipients_use_batch_payment_warning() {
        let review = quantum_safe_review(vec![
            output(
                ReviewPool::Ironwood,
                0,
                OutputRole::ExternalPayment,
                AddressKind::Unified,
                ReceiverKind::Orchard,
                400_000,
            ),
            output(
                ReviewPool::Transparent,
                0,
                OutputRole::ExternalPayment,
                AddressKind::Transparent,
                ReceiverKind::Transparent,
                300_000,
            ),
            output(
                ReviewPool::Transparent,
                1,
                OutputRole::OwnedInternal,
                AddressKind::QuantumSafe,
                ReceiverKind::QuantumSafe,
                750_000,
            ),
        ]);
        let members = [RoundMemberEnvelope {
            ordinal: 0,
            change_index_unusual: false,
            coin_funding: member_coin_funding(&review),
            amounts: member_amounts(&review).unwrap(),
            review: RoundMemberJson::new(&review, [0x99; 32]),
        }];

        let shown = presentation(&members, &[], &[]).unwrap();
        assert_eq!(shown.action, Action::Send);
        assert_eq!(shown.coin_funding, Some(CoinFunding::QuantumSafe));
        assert_eq!(shown.coin_warning, Some(CoinWarning::BatchPayment));
        assert_eq!(shown.recipient_count, 2);
        assert_eq!(shown.public_recipient_count, Some(1));
        assert_eq!(shown.headline_zat, 700_000);
    }

    #[test]
    fn single_quantum_safe_shielded_recipient_with_owned_public_return_keeps_public_return_warning()
    {
        let review = quantum_safe_review(vec![
            output(
                ReviewPool::Ironwood,
                0,
                OutputRole::ExternalPayment,
                AddressKind::Unified,
                ReceiverKind::Orchard,
                400_000,
            ),
            output(
                ReviewPool::Transparent,
                0,
                OutputRole::OwnedInternal,
                AddressKind::QuantumSafe,
                ReceiverKind::QuantumSafe,
                1_050_000,
            ),
        ]);
        let members = [RoundMemberEnvelope {
            ordinal: 0,
            change_index_unusual: false,
            coin_funding: member_coin_funding(&review),
            amounts: member_amounts(&review).unwrap(),
            review: RoundMemberJson::new(&review, [0x99; 32]),
        }];

        let shown = presentation(&members, &[], &[]).unwrap();
        assert_eq!(shown.action, Action::Send);
        assert_eq!(shown.coin_funding, Some(CoinFunding::QuantumSafe));
        assert_eq!(
            shown.coin_warning,
            Some(CoinWarning::ShieldedRecipientPublicReturn)
        );
        assert_eq!(shown.recipient_count, 1);
        assert_eq!(shown.public_recipient_count, None);
        assert_eq!(shown.headline_zat, 400_000);
    }
}
