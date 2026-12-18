//! Public synthetic Gift Card group measurements. Stop at validation and
//! projection: request, review and response geometry of one group per
//! signing request. Signing goes through the vault-mobile gate tests.
use vault_core::{
    SupportedConsensusBranch, round_validation,
    round_validation::recompute_candidate_review,
    signing_account::SigningAccountContext,
    signing_round_verification::{SigningRoundLimits, SigningRoundPrepareError},
    spend::{CompactSignerView, OutputRole, SpendError, SpendPolicy, SpendShape},
};
use vault_protocol::{
    Error, MAX_SIGNING_TOTAL_PCZT_BYTES, NetworkId, RequestId, SigningRequest, UrFragmentEncoder,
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
    gift_card_fixture::{GIFT_CARD_ZAT, GiftCardFunding, GiftCardGroup, build_gift_card_group},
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
fn a_100_card_group_fits_one_request_from_either_pool() {
    let account = account();
    for funding in [GiftCardFunding::Orchard, GiftCardFunding::Ironwood] {
        let (group, request) = measure(&account, funding, 1, 100);
        assert_eq!(group.ironwood_actions, 100 + CHANGE);
        assert!(group.signer_pczt.len() > 64 * 1024, "the former child cap");
        // A one-note group still fits the Wallet's 256 Mobile frames.
        assert!(frames(&request, MOBILE_FRAGMENT_BYTES).is_some());
    }
}

#[test]
fn groups_funded_by_many_notes_fit_until_the_request_bytes() {
    let account = account();
    for notes in [16, vault_protocol::MAX_ACTION_SIGNATURES] {
        measure(&account, GiftCardFunding::Ironwood, notes, 100);
    }
    measure(&account, GiftCardFunding::Orchard, 16, 100);
    // Orchard spends cannot share the Ironwood card actions, so the request
    // bytes bind before the signature limit.
    let fits = |notes| {
        group(GiftCardFunding::Orchard, notes, 100)
            .signer_pczt
            .len()
            <= MAX_SIGNING_TOTAL_PCZT_BYTES
    };
    let (mut low, mut high) = (16, vault_protocol::MAX_ACTION_SIGNATURES);
    assert!(fits(low) && !fits(high));
    while high - low > 1 {
        let middle = (low + high) / 2;
        if fits(middle) {
            low = middle
        } else {
            high = middle
        }
    }
    println!("Orchard notes beside 100 cards: {low} fit, {high} exceed the request bytes");
    measure(&account, GiftCardFunding::Orchard, low, 100);
    assert!(matches!(
        request(
            &account,
            group(GiftCardFunding::Orchard, high, 100).signer_pczt
        ),
        Err(Error::PcztTooLarge(_))
    ));
}

#[test]
fn the_per_pool_action_limit_is_reachable_in_one_request() {
    let account = account();
    let cards = signing_limits::MAX_ACTIONS_PER_POOL - CHANGE;
    let (group, request) = measure(&account, GiftCardFunding::Ironwood, 1, cards);
    assert_eq!(group.ironwood_actions, signing_limits::MAX_ACTIONS_PER_POOL);
    // Only 600-byte fragments carry it.
    assert!(frames(&request, MOBILE_FRAGMENT_BYTES).is_none());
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
    for funding in [GiftCardFunding::Orchard, GiftCardFunding::Ironwood] {
        for cards in [50, 100] {
            let group = group(funding, 1, cards);
            assert_eq!(policy.check_shape(&producer_shape(&group, 1)), Ok(()));
            let view = producer_view(&group, cards);
            assert!(view.fits_one_request(), "{funding:?} {cards}");
            // The bound stays within a tenth of the measured view.
            let bound = view.upper_bound_bytes().unwrap();
            assert!(bound * 10 <= group.signer_pczt.len() * 11, "{bound}");
            assert!(request(&account, group.signer_pczt).is_ok());
        }
    }
    // One action over the per-pool limit, and one signature over a transaction's.
    let over_pool = group(
        GiftCardFunding::Ironwood,
        1,
        signing_limits::MAX_ACTIONS_PER_POOL - CHANGE + 1,
    );
    assert_eq!(
        policy.check_shape(&producer_shape(&over_pool, 1)),
        Err(SpendError::ResourceActions)
    );
    let notes = vault_protocol::MAX_ACTION_SIGNATURES + 1;
    let over_signatures = group(GiftCardFunding::Ironwood, notes, 100);
    assert_eq!(
        policy.check_shape(&producer_shape(&over_signatures, notes)),
        Err(SpendError::ResourceSignatures)
    );
    let core = account.validate_member(
        policy,
        request(&account, over_signatures.signer_pczt)
            .unwrap()
            .children()[0]
            .request(),
        vault_core::spend::SpendScope::Single,
    );
    assert!(matches!(core, Err(SpendError::ResourceSignatures)));
    // Many Orchard notes: the bound refuses before the request bytes would.
    let orchard = group(GiftCardFunding::Orchard, 50, 100);
    assert!(!producer_view(&orchard, 100).fits_one_request());
    assert!(request(&account, orchard.signer_pczt).is_err());
}
