#[path = "../../test-support/current_account.rs"]
mod current_account;
#[path = "../../test-support/domain_capture.rs"]
mod domain_capture;
#[path = "../../test-support/domain_vector.rs"]
mod domain_vector;
use vault_core::{
    RequestId, SigningRequest,
    governance::{GovernanceContext, PaddingOpening, RealNoteOpening, context_key},
    signing_account::SigningAccountContext,
    signing_round_verification::{
        self as rounds, SigningPurpose, SigningRoundLimits, SigningRoundPrepareError as Error,
    },
    spend::SpendPolicy,
};
use vault_protocol::{
    ActionSignature, PoolId, ReviewHash, SigningResponse,
    logical_manifest::LogicalOperationId,
    signing_round::{
        SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse,
        SigningRoundResponseItem,
    },
};
#[path = "../../test-support/governance/governance_fixture.rs"]
mod fixtures;
#[path = "../../test-support/governance/governance.rs"]
mod support;

fn limits() -> SigningRoundLimits {
    SigningRoundLimits::new(40, 4096, 64, 256 * 1024, 40).unwrap()
}
fn requests(f: &fixtures::Fixture) -> Vec<SigningRequest> {
    let context = fixtures::account(f);
    (0..f.pczts.len())
        .map(|index| {
            let mut id = [0x51; 32];
            id[0] = index as u8;
            SigningRequest::new(
                RequestId::new(id),
                context.account_export().network,
                context.account_export().account_commitment,
                fixtures::decorate(f, index),
            )
            .unwrap()
        })
        .collect()
}
fn independent(requests: &[SigningRequest], id: u8) -> SigningRoundRequest {
    SigningRoundRequest::new(
        LogicalOperationId::new([id; 32]),
        requests[0].network,
        requests[0].account_commitment,
        requests
            .iter()
            .enumerate()
            .map(|(i, r)| SigningRoundRequestChild::new(i as u32, r.clone()))
            .collect(),
    )
    .unwrap()
}
fn response(
    prepared: &rounds::PreparedCustodyFreeRound,
    request: &SigningRoundRequest,
    f: &fixtures::Fixture,
) -> Vec<u8> {
    let hashes: Vec<_> = prepared.member_review_hashes().collect();
    SigningRoundResponse::new(
        request,
        ReviewHash::new(*prepared.review().binding().as_bytes()),
        request
            .children()
            .iter()
            .zip(hashes)
            .map(|(child, (ordinal, review_hash))| {
                let r = child.request();
                SigningRoundResponseItem::new(
                    (SigningResponse {
                        request_id: r.request_id,
                        account_commitment: r.account_commitment,
                        request_digest: r.request_digest,
                        review_hash,
                        signatures: vec![ActionSignature {
                            pool: PoolId::Ironwood,
                            action_index: 0,
                            signature: f.signatures[ordinal as usize].try_into().unwrap(),
                        }],
                    })
                    .signatures,
                )
            })
            .collect(),
    )
    .unwrap()
    .encode()
    .unwrap()
}

#[test]
fn context_free_delegation_is_rejected_as_a_payment_round_member() {
    let mut count = 0;
    for f in &fixtures::FIXTURES {
        let context = fixtures::account(f);
        let policy = SpendPolicy::provisional(context.account_export().network);
        for raw in f.pczts {
            let requests = vec![
                SigningRequest::new(
                    RequestId::new([0x51; 32]),
                    context.account_export().network,
                    context.account_export().account_commitment,
                    raw.to_vec(),
                )
                .unwrap(),
            ];

            assert!(
                rounds::prepare_request(&context, policy, independent(&requests, 0x57), limits(),)
                    .is_err()
            );
            count += 1;
        }
    }
    assert_eq!(count, 12);
}

#[test]
fn governance_rounds_verify_all_original_sdk_signatures_and_quantized_authority() {
    for f in &fixtures::FIXTURES {
        let context = fixtures::account(f);
        let policy = SpendPolicy::provisional(context.account_export().network);
        let requests = requests(f);
        let request = independent(&requests, 0x57);
        let prepared =
            rounds::prepare_request(&context, policy, request.clone(), limits()).unwrap();
        assert_eq!(
            prepared.review().purpose(),
            SigningPurpose::VotingDelegation
        );
        assert!(prepared.review().pools().is_empty());
        assert_eq!(prepared.review().fee_zat(), 0);
        assert_eq!(prepared.review().total_leaving_zat(), 0);
        let mut raw = 0;
        let mut delegated = 0;
        let mut ballots = 0;
        for (_, member) in prepared.member_reviews() {
            assert!(member.payment().is_none());
            let review = member.voting_delegation().unwrap();
            raw += review.raw_amount_zat;
            delegated += review.delegated_amount_zat;
            ballots += review.ballot_count;
        }
        let aggregate = prepared.review().voting_delegation().unwrap();
        assert_eq!(
            (
                aggregate.raw_amount_zat,
                aggregate.delegated_amount_zat,
                aggregate.ballot_count
            ),
            (raw, delegated, ballots)
        );
        let encoded = response(&prepared, &request, f);
        prepared.verify_response(&encoded).unwrap();
    }
}

#[test]
fn duplicate_notes_reject_within_request_but_no_cross_request_state_is_retained() {
    let f = &fixtures::FIXTURES[3];
    let context = fixtures::account(f);
    let policy = SpendPolicy::provisional(context.account_export().network);
    let mut rs = requests(f);
    rs[1] = SigningRequest::new(
        rs[1].request_id,
        rs[0].network,
        rs[0].account_commitment,
        rs[0].pczt().to_vec(),
    )
    .unwrap();
    assert!(matches!(
        rounds::prepare_request(&context, policy, independent(&rs, 0x57), limits()),
        Err(Error::Graph)
    ));
    for id in [0x58, 0x59] {
        let req = independent(&rs[..1], id);
        let p = rounds::prepare_request(&context, policy, req.clone(), limits()).unwrap();
        let encoded = response(&p, &req, f);
        p.verify_response(&encoded).unwrap();
    }
}

fn replace_metadata(
    request: &SigningRequest,
    update: impl FnOnce(&mut vault_core::governance::GovernanceContext),
) -> SigningRequest {
    use pczt::{Pczt, roles::updater::Updater};
    let pczt = Pczt::parse(request.pczt()).unwrap();
    let mut context = vault_core::governance::GovernanceContext::decode(
        &pczt.global().proprietary()[context_key()],
    )
    .unwrap();
    update(&mut context);
    let raw = Updater::new(pczt)
        .update_global_with(|mut global| {
            global.set_proprietary(context_key().into(), context.encode().unwrap())
        })
        .finish()
        .serialize()
        .unwrap();
    SigningRequest::new(
        request.request_id,
        request.network,
        request.account_commitment,
        raw,
    )
    .unwrap()
}

#[test]
fn governance_request_rejects_mixed_metadata_including_address() {
    let f = &fixtures::FIXTURES[3];
    let context = fixtures::account(f);
    let policy = SpendPolicy::provisional(context.account_export().network);
    for field in 0..2 {
        let mut rs = requests(f);
        rs[1] = replace_metadata(&rs[1], |w| match field {
            0 => w.snapshot_height += 1,
            1 => w.round_name.push('!'),
            _ => unreachable!(),
        });
        assert!(
            rounds::prepare_request(&context, policy, independent(&rs, 0x57), limits()).is_err()
        );
    }
    let mut rs = requests(f);
    let pczt = pczt::Pczt::parse(rs[1].pczt()).unwrap();
    let raw = pczt::roles::updater::Updater::new(pczt)
        .update_ironwood_with(|mut bundle| {
            bundle.update_action_with(0, |mut action| {
                action.set_output_user_address("x".repeat(129));
                Ok(())
            })
        })
        .unwrap()
        .finish()
        .serialize()
        .unwrap();
    rs[1] = SigningRequest::new(
        rs[1].request_id,
        rs[1].network,
        rs[1].account_commitment,
        raw,
    )
    .unwrap();
    assert!(rounds::prepare_request(&context, policy, independent(&rs, 0x57), limits()).is_err());
}

#[test]
fn voting_independent_hashes_have_exact_frozen_preimages() {
    use sha2::{Digest, Sha256};
    let mut vectors = Vec::new();
    for f in &fixtures::FIXTURES {
        let c = fixtures::account(f);
        let req = independent(&requests(f), 0x57);
        let p = rounds::prepare_request(
            &c,
            SpendPolicy::provisional(req.network()),
            req.clone(),
            limits(),
        )
        .unwrap();
        let mut e = minicbor::Encoder::new(Vec::new());
        e.array(4)
            .unwrap()
            .bytes(req.round_digest().as_bytes())
            .unwrap()
            .u8(2)
            .unwrap()
            .array(req.children().len() as u64)
            .unwrap();
        for (child, (ordinal, hash)) in req.children().iter().zip(p.member_review_hashes()) {
            e.array(4)
                .unwrap()
                .u32(ordinal)
                .unwrap()
                .bytes(child.request().request_id.as_bytes())
                .unwrap()
                .bytes(child.request().request_digest.as_bytes())
                .unwrap()
                .bytes(hash.as_bytes())
                .unwrap();
        }
        let v = p.review().voting_delegation().unwrap();
        e.array(8)
            .unwrap()
            .bytes(&v.round_id)
            .unwrap()
            .str(&v.round_name)
            .unwrap()
            .u32(v.snapshot_height)
            .unwrap()
            .str(&v.hotkey_address)
            .unwrap()
            .bytes(&v.hotkey_receiver)
            .unwrap()
            .u64(v.raw_amount_zat)
            .unwrap()
            .u64(v.delegated_amount_zat)
            .unwrap()
            .u64(v.ballot_count)
            .unwrap();
        let preimage = e.into_writer();
        let mut h = Sha256::new();
        h.update(vault_protocol::hash_domains::INDEPENDENT_REVIEW);
        h.update(&preimage);
        assert_eq!(
            p.review().binding().as_bytes(),
            &<[u8; 32]>::from(h.finalize())
        );
        let hex = |b: &[u8]| b.iter().map(|b| format!("{b:02x}")).collect::<String>();
        vectors.push(serde_json::json!({"hreq":hex(req.round_digest().as_bytes()),"preimage":hex(&preimage),"hreview":hex(p.review().binding().as_bytes())}));
    }
    domain_vector::assert_vector(
        "independent-request-voting-hashes.json",
        (serde_json::to_string_pretty(&vectors).unwrap() + "\n").as_bytes(),
    );
}

#[test]
fn governance_request_charges_member_note_signature_and_review_limits() {
    let f = &fixtures::FIXTURES[3];
    let context = fixtures::account(f);
    let policy = SpendPolicy::provisional(context.account_export().network);
    let req = independent(&requests(f), 0x57);
    for (members, facts, signatures, bytes, items, pass) in [
        (2, 16, 2, 262144, 2, true),
        (1, 16, 2, 262144, 2, false),
        (2, 15, 2, 262144, 2, false),
        (2, 16, 1, 262144, 2, false),
        (2, 16, 2, 1, 2, false),
        (2, 16, 2, 262144, 1, false),
    ] {
        let result = rounds::prepare_request(
            &context,
            policy,
            req.clone(),
            SigningRoundLimits::new(members, facts, signatures, bytes, items).unwrap(),
        );
        if pass {
            assert!(result.is_ok());
        } else {
            assert!(matches!(result, Err(Error::ResourceLimit)));
        }
    }
}

#[test]
fn governance_request_bound_response_rejects_title_or_snapshot_rebinding_with_same_sighash() {
    let f = &fixtures::FIXTURES[0];
    let context = fixtures::account(f);
    let policy = SpendPolicy::provisional(context.account_export().network);
    let original = requests(f);
    let old_request = independent(&original, 0x57);
    let prepared =
        rounds::prepare_request(&context, policy, old_request.clone(), limits()).unwrap();
    let old_response = response(&prepared, &old_request, f);
    for height in [false, true] {
        let changed = vec![replace_metadata(&original[0], |w| {
            if height {
                w.snapshot_height += 1;
            } else {
                w.round_name.push('!');
            }
        })];
        let request = independent(&changed, 0x57);
        let changed = rounds::prepare_request(&context, policy, request.clone(), limits());
        if !height {
            // The encrypted memo commits to the original title.
            assert!(matches!(changed, Err(Error::Validation)));
            continue;
        }
        let changed = changed.unwrap();
        assert!(matches!(
            changed.verify_response(&old_response),
            Err(rounds::SigningRoundVerificationError::Binding)
        ));
    }
}
