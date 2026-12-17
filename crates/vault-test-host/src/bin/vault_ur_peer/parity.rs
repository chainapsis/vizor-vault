//! Wallet's parity cases. Wallet builds these requests from a live proposal,
//! and every shielded bundle carries fresh randomness, so the peer cannot
//! rebuild the whole request the way it rebuilds `pq-dynamic`. Each case
//! instead pins the facts Vault's own review derives from the request: the
//! network, the request family, the QR rounds, the members, the linked
//! intermediates, every output that leaves the account (role, address and
//! amount) and the fee relation. Anything else Vault reviews as leaving makes
//! the case refuse to approve. Wallet checks the response against the
//! originals it holds.
use super::{DENY, R};
use vault_core::{
    bonsai::{PqAction, PqOutputKind, PqOutputRole, PqReview},
    spend::{OutputRole, ReviewPool},
};
use vault_protocol::NetworkId;
use vault_store::native_operation::PreparedSigningRound;
use zcash_address::unified::{self, Encoding};
use zcash_keys::address::Address;
use zcash_protocol::consensus::{MainNetwork, NetworkType, TestNetwork};

/// The QR family a case's requests travel in.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Family {
    Round,
    Pq,
}

/// An output the review must show leaving the account, or claimed as the
/// account's own Quantum-Safe key.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(super) enum Leaving {
    External(String, u64),
    /// Leaves the account by review rules; signing checks the claimed key.
    ClaimedOwn(u64),
}

/// An own destination the review must prove, by pool or Quantum-Safe kind.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Owned {
    None,
    Pool(ReviewPool),
    Pq(PqOutputKind),
}

pub(super) struct Case {
    pub(super) network: NetworkId,
    pub(super) family: Family,
    pub(super) rounds: u32,
    members: usize,
    intermediates: usize,
    action: Option<PqAction>,
    leaving: Vec<Leaving>,
    owned: Owned,
    voting: bool,
}

pub(super) const AMOUNT: u64 = 100_000;
pub(super) const CARD: u64 = 1_000;
pub(super) const CARDS: u32 = 50;
/// Vizor's public mainnet donation address (README.md of Vizor Wallet).
pub(super) const DONATION: &str = "u15kdlm6j5tp4tptue4fdra4qa50d6zfl76anf7dagzu9y0yz875qhtvxgd6dju7l7epjwwxvuzh7z67gnxfw9msqxtnjg96x77x4y3vmzfehm0p9l6q2yhuskztxl8dlrswp6nf3u2j35krarnntc85h92h64g29f73ze5tewugq8tg3y";

fn network_type(network: NetworkId) -> NetworkType {
    match network {
        NetworkId::Mainnet => NetworkType::Main,
        NetworkId::Testnet => NetworkType::Test,
    }
}

fn encode(network: NetworkId, address: Address) -> String {
    match network {
        NetworkId::Mainnet => address.encode(&MainNetwork),
        NetworkId::Testnet => address.encode(&TestNetwork),
    }
}

fn p2pkh(network: NetworkId, hash: [u8; 20]) -> String {
    encode(
        network,
        Address::Transparent(transparent::address::TransparentAddress::PublicKeyHash(
            hash,
        )),
    )
}

fn tex(network: NetworkId, hash: [u8; 20]) -> String {
    encode(network, Address::Tex(hash))
}

fn orchard_ua(network: NetworkId, address: orchard::Address) -> String {
    unified::Address::try_from_items(
        unified::Revision::R0,
        vec![unified::Uitem::Data(unified::Receiver::Orchard(
            address.to_raw_address_bytes(),
        ))],
    )
    .expect("an Orchard-only unified address")
    .encode(&network_type(network))
}

/// Another wallet's Ironwood receiver, as Wallet's tests derive it.
pub(super) fn external_ua(network: NetworkId) -> String {
    let key = orchard::keys::SpendingKey::from_zip32_seed(&[9; 32], 1, zip32::AccountId::ZERO)
        .expect("a public test key");
    orchard_ua(
        network,
        orchard::keys::FullViewingKey::from(&key).address_at(0u32, orchard::keys::Scope::External),
    )
}

/// The `index`th Gift Card address of a public test key.
pub(super) fn card(network: NetworkId, index: u32) -> String {
    let key = orchard::keys::SpendingKey::from_bytes([42; 32]).expect("a public test key");
    orchard_ua(
        network,
        orchard::keys::FullViewingKey::from(&key).address_at(index, orchard::keys::Scope::External),
    )
}

/// Another wallet's Quantum-Safe address.
pub(super) fn external_quantum_safe(network: NetworkId) -> String {
    zcash_client_backend::pq_transparent::PqTransparentReceiver::from_commitment(
        network_type(network),
        zcash_address::unified::PqScheme::Bonsai,
        [0x74; 32],
    )
    .address()
}

/// The case for `id`, written `<kind>@<test|main>`.
pub(super) fn case(id: &str) -> Option<Case> {
    let (kind, network) = id.split_once('@')?;
    let network = match network {
        "test" => NetworkId::Testnet,
        "main" => NetworkId::Mainnet,
        _ => return None,
    };
    let round = |members, intermediates, leaving: Vec<Leaving>, owned| Case {
        network,
        family: Family::Round,
        rounds: 1,
        members,
        intermediates,
        action: None,
        leaving,
        owned,
        voting: false,
    };
    let pq = |action, intermediates, leaving: Vec<Leaving>, owned| Case {
        network,
        family: Family::Pq,
        rounds: 1,
        members: 1,
        intermediates,
        action: Some(action),
        leaving,
        owned,
        voting: false,
    };
    let external = |address: String| vec![Leaving::External(address, AMOUNT)];
    Some(match kind {
        "send-ua" | "sapling-send" => round(1, 0, external(external_ua(network)), Owned::None),
        "send-transparent" => round(1, 0, external(p2pkh(network, [7; 20])), Owned::None),
        "send-tex" => round(2, 1, external(tex(network, [7; 20])), Owned::None),
        "donation" if network == NetworkId::Mainnet => {
            round(1, 0, external(DONATION.into()), Owned::None)
        }
        "swap-deposit" => round(1, 0, external(p2pkh(network, [0x5a; 20])), Owned::None),
        "gift-single" => round(
            1,
            0,
            vec![Leaving::External(card(network, 0), CARD)],
            Owned::None,
        ),
        "gift-group" => round(
            1,
            0,
            (0..CARDS)
                .map(|i| Leaving::External(card(network, i), CARD))
                .collect(),
            Owned::None,
        ),
        "shield" | "migration" => round(1, 0, vec![], Owned::Pool(ReviewPool::Ironwood)),
        "ironwood-own-qs" => round(1, 0, vec![Leaving::ClaimedOwn(AMOUNT)], Owned::None),
        "ironwood-external-qs" => {
            round(1, 0, external(external_quantum_safe(network)), Owned::None)
        }
        "voting" if network == NetworkId::Mainnet => Case {
            voting: true,
            ..round(2, 0, vec![], Owned::None)
        },
        "qs-transparent" => pq(
            PqAction::Send,
            0,
            external(p2pkh(network, [0x74; 20])),
            Owned::None,
        ),
        "qs-external-qs" | "transparent-external-qs" => pq(
            PqAction::Send,
            0,
            external(external_quantum_safe(network)),
            Owned::None,
        ),
        "qs-external-ua" => pq(
            PqAction::Send,
            0,
            external(external_ua(network)),
            Owned::None,
        ),
        "qs-tex" => pq(
            PqAction::TexPayment,
            1,
            external(tex(network, [0x74; 20])),
            Owned::None,
        ),
        "qs-deposit" => pq(
            PqAction::MoveIn,
            0,
            vec![],
            Owned::Pq(PqOutputKind::PqTransparent),
        ),
        "qs-withdraw" => pq(
            PqAction::Shielding,
            0,
            vec![],
            Owned::Pq(PqOutputKind::Shielded),
        ),
        "qs-own-qs" => pq(
            PqAction::Send,
            0,
            vec![Leaving::ClaimedOwn(AMOUNT)],
            Owned::None,
        ),
        "qs-own-transparent" => pq(
            PqAction::MoveOut,
            0,
            vec![],
            Owned::Pq(PqOutputKind::TransparentChange),
        ),
        _ => return None,
    })
}

fn same(mut found: Vec<Leaving>, expected: &[Leaving]) -> bool {
    let mut expected = expected.to_vec();
    found.sort();
    expected.sort();
    found == expected
}

/// Checks one reviewed round against its case.
pub(super) fn check_round(case: &Case, prepared: &PreparedSigningRound) -> R<()> {
    let review = prepared.review();
    if case.family != Family::Round
        || prepared.member_reviews().len() != case.members
        || review.verified_intermediates().len() != case.intermediates
        || review.voting_delegation().is_some() != case.voting
    {
        return Err(DENY);
    }
    if case.voting {
        return prepared
            .member_reviews()
            .all(|(_, member)| member.voting_delegation().is_some())
            .then_some(())
            .ok_or(DENY);
    }
    let mut leaving = vec![];
    let mut owned = false;
    for (_, member) in prepared.member_reviews() {
        let spend = member.payment().ok_or(DENY)?;
        for output in &spend.outputs {
            match output.role {
                OutputRole::ExternalPayment => {
                    leaving.push(Leaving::External(output.address.clone(), output.amount_zat))
                }
                OutputRole::ClaimedOwnPayment => {
                    leaving.push(Leaving::ClaimedOwn(output.amount_zat))
                }
                OutputRole::OwnedExternalPayment | OutputRole::OwnedInternal => {
                    owned |= matches!(case.owned, Owned::Pool(pool)
                        if pool == output.pool && output.amount_zat > 0);
                }
            }
        }
    }
    let pinned: u64 = case
        .leaving
        .iter()
        .map(|l| match l {
            Leaving::External(_, amount) | Leaving::ClaimedOwn(amount) => *amount,
        })
        .sum();
    if !same(leaving, &case.leaving)
        || review.total_leaving_zat() != pinned + review.fee_zat()
        || owned != (case.owned != Owned::None)
    {
        return Err(DENY);
    }
    Ok(())
}

/// Checks one reviewed Quantum-Safe request against its case.
pub(super) fn check_pq(case: &Case, review: &PqReview) -> R<()> {
    if case.family != Family::Pq || Some(review.action()) != case.action {
        return Err(DENY);
    }
    let mut leaving = vec![];
    let mut owned = false;
    let mut intermediates = 0;
    for output in review.outputs() {
        match output.role() {
            PqOutputRole::Recipient => leaving.push(Leaving::External(
                output.address().to_owned(),
                output.value(),
            )),
            PqOutputRole::OwnAddressPayment => {
                // Spent-key change of a partial payment is not pinned; a
                // pinned own payment must carry the case's amount.
                if case.leaving.contains(&Leaving::ClaimedOwn(output.value())) {
                    leaving.push(Leaving::ClaimedOwn(output.value()))
                } else if case.owned == Owned::Pq(PqOutputKind::PqTransparent) {
                    owned = true
                }
            }
            PqOutputRole::VerifiedReturn => {
                owned |= case.owned == Owned::Pq(output.kind());
            }
            PqOutputRole::Intermediate => intermediates += 1,
        }
    }
    if !same(leaving, &case.leaving)
        || intermediates != case.intermediates
        || owned != (case.owned != Owned::None)
    {
        return Err(DENY);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    const BOTH: [&str; 20] = [
        "send-ua",
        "sapling-send",
        "send-transparent",
        "send-tex",
        "swap-deposit",
        "gift-single",
        "gift-group",
        "shield",
        "migration",
        "ironwood-own-qs",
        "ironwood-external-qs",
        "qs-transparent",
        "qs-external-qs",
        "transparent-external-qs",
        "qs-external-ua",
        "qs-tex",
        "qs-deposit",
        "qs-withdraw",
        "qs-own-qs",
        "qs-own-transparent",
    ];

    #[test]
    fn every_case_names_its_network_and_mainnet_only_cases_stay_there() {
        for kind in BOTH {
            for (suffix, network) in [("test", NetworkId::Testnet), ("main", NetworkId::Mainnet)] {
                let case = case(&format!("{kind}@{suffix}")).unwrap();
                assert!(case.network == network, "{kind}@{suffix}");
            }
        }
        for kind in ["donation", "voting"] {
            assert!(case(&format!("{kind}@main")).is_some());
            assert!(case(&format!("{kind}@test")).is_none());
        }
        for id in [
            "send-ua",
            "send-ua@",
            "send-ua@regtest",
            "unknown@test",
            "@main",
        ] {
            assert!(case(id).is_none(), "{id}");
        }
    }

    #[test]
    fn pinned_recipients_are_distinct_and_network_bound() {
        assert_ne!(
            external_ua(NetworkId::Mainnet),
            external_ua(NetworkId::Testnet)
        );
        assert_ne!(card(NetworkId::Mainnet, 0), card(NetworkId::Mainnet, 1));
        assert!(
            external_quantum_safe(NetworkId::Mainnet) != external_quantum_safe(NetworkId::Testnet)
        );
        let group = case("gift-group@main").unwrap();
        assert_eq!(group.leaving.len(), CARDS as usize);
        assert!(same(group.leaving.clone(), &group.leaving));
        assert!(!same(group.leaving[1..].to_vec(), &group.leaving));
    }
}
