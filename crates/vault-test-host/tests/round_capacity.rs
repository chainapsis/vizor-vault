//! Public synthetic Gift Card measurements. Stop at validation and projection:
//! request, review and response geometry of the transactions a group splits
//! into. Signing goes through the vault-mobile gate tests.
use vault_core::{
    SupportedConsensusBranch, round_validation,
    round_validation::recompute_candidate_review,
    signing_account::SigningAccountContext,
    signing_round_verification::{SigningRoundLimits, SigningRoundPrepareError},
    spend::{CompactSignerView, OutputRole, SpendError, SpendPolicy, SpendShape},
};
use vault_protocol::{
    Error, NetworkId, RequestId, SigningRequest, UrFragmentEncoder,
    logical_manifest::LogicalOperationId,
    signing_limits,
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};
use vault_store::native_vault::VaultDraft;
use vault_test_host::{
    fixture::{
        SYNTHETIC_SENDER_SEED, build_multiple_recipient_vault_fixture_for_seed_and_network,
        synthetic_nu7_target_height, synthetic_nu8_target_height,
    },
    gift_card_fixture::{
        GIFT_CARD_ZAT, GiftCardFunding, GiftCardGroup, GiftCardTransaction, build_gift_card_group,
        build_gift_card_transaction,
    },
    round_fixture,
};

const NETWORK: NetworkId = NetworkId::Testnet;
const CHANGE: usize = 4;
/// The Wallet's Mobile request profile: at most 256 fragments of 300 bytes.
const MOBILE_FRAGMENT_BYTES: usize = 300;
const WIDE_FRAGMENT_BYTES: usize = 600;

fn account() -> SigningAccountContext {
    let mut words = [0; 24];
    words[23] = 102;
    let material = VaultDraft::restore_for_network(&words, NETWORK)
        .unwrap()
        .complete_restore()
        .unwrap();
    SigningAccountContext::from_account_export(&material.account_export().unwrap()).unwrap()
}

fn group(funding: GiftCardFunding, notes: usize, cards: usize) -> GiftCardGroup {
    // Each note covers its share of the cards and a generous fee.
    let note_zat = (cards as u64 * GIFT_CARD_ZAT + 2_000_000).div_ceil(notes as u64) + 100_000;
    build_gift_card_group(
        NETWORK,
        synthetic_nu7_target_height(NETWORK).unwrap(),
        funding,
        notes,
        note_zat,
        cards,
        CHANGE,
    )
    .unwrap()
}

fn request(account: &SigningAccountContext, pczt: Vec<u8>) -> Result<SigningRoundRequest, Error> {
    let commitment = account.account_export().account_commitment;
    let child = SigningRequest::new(RequestId::new([0x91; 32]), NETWORK, commitment, pczt)?;
    SigningRoundRequest::new(
        LogicalOperationId::new([0x92; 32]),
        NETWORK,
        commitment,
        vec![SigningRoundRequestChild::new(0, child)],
    )
}

fn frames(request: &SigningRoundRequest, piece: usize) -> Option<usize> {
    UrFragmentEncoder::for_signing_round_request(request, piece)
        .map(|encoder| encoder.fragment_count())
        .ok()
}

fn limits(review_bytes: usize) -> SigningRoundLimits {
    SigningRoundLimits::new(
        signing_limits::MEMBERS,
        signing_limits::FACTS,
        signing_limits::SIGNATURES,
        review_bytes,
        signing_limits::MEMBERS,
    )
    .unwrap()
}

/// Prepares the group under the product policy and prints its geometry.
fn measure(
    account: &SigningAccountContext,
    funding: GiftCardFunding,
    notes: usize,
    cards: usize,
) -> (GiftCardGroup, SigningRoundRequest) {
    let group = group(funding, notes, cards);
    let request = request(account, group.signer_pczt.clone()).unwrap();
    let envelope = request.encode_sensitive().unwrap().len();
    let mobile = frames(&request, MOBILE_FRAGMENT_BYTES);
    let wide = frames(&request, WIDE_FRAGMENT_BYTES).unwrap();
    let prepared = round_validation::prepare(
        account,
        SpendPolicy::provisional_exact(NETWORK, SupportedConsensusBranch::Nu7),
        request.clone(),
        limits(signing_limits::ACCOUNTED_REVIEW_BYTES),
    )
    .unwrap();
    let (_, member) = prepared.members().next().unwrap();
    let spend = member.as_payment().unwrap();
    let review = spend.review();
    let json = round_fixture::review_json(review, member.review_hash().as_bytes()).unwrap();
    let projection = prepared.response_projection(WIDE_FRAGMENT_BYTES).unwrap();
    // The smallest accepted accounting budget over the same verified member.
    let members: Vec<_> = prepared.members().collect();
    let check = |bytes| recompute_candidate_review(&request, &members, &limits(bytes));
    let (mut low, mut high) = (1, signing_limits::ACCOUNTED_REVIEW_BYTES);
    while low < high {
        let middle = low + (high - low) / 2;
        match check(middle) {
            Ok(_) => high = middle,
            Err(SigningRoundPrepareError::ResourceLimit) => low = middle + 1,
            Err(_) => panic!("unexpected review error"),
        }
    }
    println!(
        "{funding:?} notes={notes} cards={cards} orchard={} ironwood={} compact={} \
         envelope={envelope} frames300={mobile:?} frames600={wide} review_cbor={} \
         member_json={} signatures={} response={} response_frames={} core_budget={low}",
        group.orchard_actions,
        group.ironwood_actions,
        group.signer_pczt.len(),
        review.resource_usage.review_cbor_bytes,
        json.len(),
        member.required_signatures().len(),
        projection.canonical_bytes(),
        projection.fragment_count(),
    );
    let paid = review
        .outputs
        .iter()
        .filter(|output| output.role == OutputRole::ExternalPayment);
    assert_eq!(paid.count(), cards);
    assert!(
        review.resource_usage.review_cbor_bytes as usize <= signing_limits::MAX_REVIEW_CBOR_BYTES
    );
    assert!(json.len() <= signing_limits::MEMBER_JSON_BYTES);
    (group, request)
}

#[test]
fn the_largest_one_note_transaction_fits_every_per_transaction_limit() {
    let account = account();
    // Ironwood funding shares the card actions; Orchard funding adds two
    // Orchard actions, which count against the review items of both pools.
    let ironwood = signing_limits::MAX_ACTIONS_PER_POOL - CHANGE;
    let orchard = signing_limits::MAX_REVIEW_ITEMS / 2 - 2 - CHANGE;
    for (funding, cards) in [
        (GiftCardFunding::Ironwood, ironwood),
        (GiftCardFunding::Orchard, orchard),
    ] {
        let (group, request) = measure(&account, funding, 1, cards);
        assert!(group.signer_pczt.len() <= vault_protocol::MAX_PCZT_BYTES);
        assert!(frames(&request, MOBILE_FRAGMENT_BYTES).is_some());
    }
    for notes in [16, 50] {
        measure(&account, GiftCardFunding::Ironwood, notes, 50);
    }
    measure(&account, GiftCardFunding::Orchard, 8, 50);
}

#[test]
fn a_round_packed_to_the_request_bytes_fits_the_round_review() {
    let account = account();
    let commitment = account.account_export().account_commitment;
    let mut first_card = 0;
    let children = [60, 60, 40]
        .into_iter()
        .enumerate()
        .map(|(index, cards)| {
            let transaction = GiftCardTransaction {
                funding: GiftCardFunding::Ironwood,
                notes: 1,
                note_zat: cards as u64 * GIFT_CARD_ZAT + 2_000_000,
                cards,
                change: CHANGE,
                first_card,
                first_note: index,
                card_memo_bytes: 0,
            };
            first_card += cards;
            let group = build_gift_card_transaction(
                NETWORK,
                synthetic_nu7_target_height(NETWORK).unwrap(),
                transaction,
            )
            .unwrap();
            let child = SigningRequest::new(
                RequestId::new([0xa0 + index as u8; 32]),
                NETWORK,
                commitment,
                group.signer_pczt,
            )
            .unwrap();
            SigningRoundRequestChild::new(index as u32, child)
        })
        .collect();
    let request = SigningRoundRequest::new(
        LogicalOperationId::new([0xaf; 32]),
        NETWORK,
        commitment,
        children,
    )
    .unwrap();
    let pczt_bytes: usize = request
        .children()
        .iter()
        .map(|c| c.request().pczt().len())
        .sum();
    let prepared = round_validation::prepare(
        &account,
        SpendPolicy::provisional_exact(NETWORK, SupportedConsensusBranch::Nu7),
        request,
        limits(signing_limits::ACCOUNTED_REVIEW_BYTES),
    )
    .unwrap();
    let members: Vec<usize> = prepared
        .members()
        .map(|(_, member)| {
            let spend = member.as_payment().unwrap();
            round_fixture::review_json(spend.review(), member.review_hash().as_bytes())
                .unwrap()
                .len()
        })
        .collect();
    let review: usize = members.iter().sum();
    println!(
        "160 cards in 3 transactions: {pczt_bytes} PCZT bytes, member review JSON {members:?}, {review} in all"
    );
    assert!(
        members
            .iter()
            .all(|&bytes| bytes <= signing_limits::MEMBER_JSON_BYTES)
    );
    // The round review limit holds a request packed to its bytes.
    assert!(review < signing_limits::REVIEW_JSON_BYTES);
}

/// What a producer knows about a group before it builds the request.
fn producer_view(group: &GiftCardGroup, cards: usize) -> CompactSignerView {
    CompactSignerView {
        actions: group.orchard_actions + group.ironwood_actions,
        paying_outputs: cards + CHANGE,
        user_address_bytes: group.card_addresses.iter().map(String::len).sum(),
        memos: 0,
    }
}

fn producer_shape(group: &GiftCardGroup, notes: usize) -> SpendShape {
    SpendShape {
        orchard_actions: group.orchard_actions,
        ironwood_actions: group.ironwood_actions,
        sapling_spends: 0,
        sapling_outputs: 0,
        transparent_inputs: 0,
        transparent_outputs: 0,
        transparent_actions: 0,
        required_signatures: notes,
    }
}

#[test]
fn the_compact_view_bound_holds_for_every_group_shape() {
    for network in [NetworkId::Testnet, NetworkId::Mainnet] {
        for target in [
            synthetic_nu7_target_height(network).unwrap(),
            synthetic_nu8_target_height(network).unwrap(),
        ] {
            for funding in [GiftCardFunding::Orchard, GiftCardFunding::Ironwood] {
                for (notes, cards) in [
                    (1, 1),
                    (2, 1),
                    (8, 1),
                    (1, 10),
                    (32, 10),
                    (1, 50),
                    (50, 50),
                    (1, 100),
                    (16, 100),
                    (49, 100),
                    (64, 100),
                    (1, 124),
                ] {
                    let note_zat =
                        (cards as u64 * GIFT_CARD_ZAT + 2_000_000).div_ceil(notes as u64) + 100_000;
                    let group = build_gift_card_group(
                        network, target, funding, notes, note_zat, cards, CHANGE,
                    )
                    .unwrap();
                    let bound = producer_view(&group, cards).upper_bound_bytes().unwrap();
                    let actual = group.signer_pczt.len();
                    assert!(
                        actual <= bound,
                        "{network:?} {funding:?} {notes} notes {cards} cards: {actual} > {bound}"
                    );
                }
            }
        }
    }
    // Text and binary memos, and a change output without a user address.
    for network in [NetworkId::Testnet, NetworkId::Mainnet] {
        let fixture = build_multiple_recipient_vault_fixture_for_seed_and_network(
            &SYNTHETIC_SENDER_SEED,
            4,
            network,
        )
        .unwrap();
        let view = CompactSignerView {
            actions: 5,
            paying_outputs: 5,
            user_address_bytes: fixture.recipient_addresses.iter().map(String::len).sum(),
            memos: 3,
        };
        assert!(fixture.signer_pczt.len() <= view.upper_bound_bytes().unwrap());
    }
}

#[test]
fn a_producer_sees_the_same_limits_vault_enforces() {
    let account = account();
    let policy = SpendPolicy::provisional_exact(NETWORK, SupportedConsensusBranch::Nu7);
    let largest = signing_limits::MAX_ACTIONS_PER_POOL - CHANGE;
    for funding in [GiftCardFunding::Orchard, GiftCardFunding::Ironwood] {
        for cards in [25, 50] {
            let group = group(funding, 1, cards);
            assert_eq!(policy.check_shape(&producer_shape(&group, 1)), Ok(()));
            let view = producer_view(&group, cards);
            assert!(view.fits_signer_pczt(), "{funding:?} {cards}");
            // For a full transaction the bound stays within a tenth of the
            // measured view; its fixed part weighs more on a small one.
            let bound = view.upper_bound_bytes().unwrap();
            if cards == 50 {
                assert!(bound * 10 <= group.signer_pczt.len() * 11, "{bound}");
            }
            assert!(request(&account, group.signer_pczt).is_ok());
        }
    }
    let refused = |group: &GiftCardGroup, notes, cause| {
        assert_eq!(
            policy.check_shape(&producer_shape(group, notes)),
            Err(cause)
        );
        let request = request(&account, group.signer_pczt.clone()).unwrap();
        let core = account.validate_member(
            policy,
            request.children()[0].request(),
            vault_core::spend::SpendScope::Single,
        );
        assert!(
            core.is_err(),
            "Vault refuses what the producer check refuses"
        );
    };
    // One Ironwood action over the per-pool limit.
    let over_pool = group(GiftCardFunding::Ironwood, 1, largest + 1);
    refused(&over_pool, 1, SpendError::ResourceActions);
    // Orchard funding: the largest Ironwood transaction is two review items over.
    let over_items = group(GiftCardFunding::Orchard, 1, largest);
    refused(&over_items, 1, SpendError::ResourceReviewItems);
}
