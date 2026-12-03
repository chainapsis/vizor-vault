use std::sync::Arc;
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
    logical_manifest::{
        LogicalManifestChild, LogicalManifestEdge, LogicalManifestRound, LogicalOperationId,
        LogicalSigningManifest,
    },
    signing_round::{
        AcceptedPrefixDigest, SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse,
        SigningRoundResponseItem,
    },
};
#[path = "../../test-support/governance/governance_fixture.rs"]
mod fixtures;
#[path = "../../test-support/governance/governance.rs"]
mod support;

fn limits() -> SigningRoundLimits {
    SigningRoundLimits::new(64, 4096, 64, 256 * 1024, 256 * 1024, 64).unwrap()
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
fn manifest(
    requests: &[SigningRequest],
    partitions: &[(u32, u32)],
    edges: Vec<LogicalManifestEdge>,
) -> LogicalSigningManifest {
    LogicalSigningManifest::new(
        LogicalOperationId::new([0x57; 32]),
        requests[0].network,
        requests[0].account_commitment,
        requests
            .iter()
            .enumerate()
            .map(|(i, r)| LogicalManifestChild::new(i as u32, r.request_id, r.request_digest))
            .collect(),
        partitions
            .iter()
            .enumerate()
            .map(|(i, (start, end))| LogicalManifestRound::new(i as u32, *start, *end))
            .collect(),
        edges,
    )
    .unwrap()
}
fn request_for(
    manifest: &LogicalSigningManifest,
    requests: &[SigningRequest],
    index: usize,
    prefix: Option<[u8; 32]>,
) -> SigningRoundRequest {
    let round = &manifest.rounds()[index];
    let children = (round.start_ordinal()..round.end_ordinal_exclusive())
        .map(|i| SigningRoundRequestChild::new(i, requests[i as usize].clone()))
        .collect();
    match prefix {
        None => SigningRoundRequest::round_zero(manifest.clone(), children).unwrap(),
        Some(prefix) => SigningRoundRequest::later(
            manifest.operation_id(),
            manifest.network(),
            manifest.account_commitment(),
            manifest.digest(),
            index as u32,
            AcceptedPrefixDigest::new(prefix),
            children,
        )
        .unwrap(),
    }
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
        AcceptedPrefixDigest::new(prepared.projected_prefix_digest()),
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
            let manifest = manifest(&requests, &[(0, 1)], vec![]);
            assert!(
                rounds::prepare_round_zero(
                    &context,
                    policy,
                    request_for(&manifest, &requests, 0, None),
                    limits(),
                )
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
        let manifest = manifest(&requests, &[(0, requests.len() as u32)], vec![]);
        let request = request_for(&manifest, &requests, 0, None);
        let prepared =
            rounds::prepare_round_zero(&context, policy, request.clone(), limits()).unwrap();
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
fn governance_prefix_retains_prior_facts_and_rejects_duplicate_notes_in_current_or_later_round() {
    let f = &fixtures::FIXTURES[3];
    let context = fixtures::account(f);
    let policy = SpendPolicy::provisional(context.account_export().network);
    for duplicate in [false, true] {
        let mut requests = requests(f);
        if duplicate {
            requests[1] = SigningRequest::new(
                requests[1].request_id,
                requests[0].network,
                requests[0].account_commitment,
                requests[0].pczt().to_vec(),
            )
            .unwrap();
            let combined = manifest(&requests, &[(0, 2)], vec![]);
            assert!(matches!(
                rounds::prepare_round_zero(
                    &context,
                    policy,
                    request_for(&combined, &requests, 0, None),
                    limits()
                ),
                Err(Error::Graph)
            ));
        }
        let manifest = manifest(&requests, &[(0, 1), (1, 2)], vec![]);
        let first = request_for(&manifest, &requests, 0, None);
        let prepared =
            rounds::prepare_round_zero(&context, policy, first.clone(), limits()).unwrap();
        let encoded = response(&prepared, &first, f);
        let prefix = Arc::new(prepared.verify_response(&encoded).unwrap().into_parts().1);
        let next = request_for(&manifest, &requests, 1, Some(prefix.digest()));
        let prepared =
            rounds::prepare_round_continuation(&context, policy, next.clone(), prefix, limits());
        if duplicate {
            assert!(matches!(prepared, Err(Error::Graph)));
        } else {
            let prepared = prepared.unwrap();
            assert!(prepared.final_round());
            let encoded = response(&prepared, &next, f);
            prepared.verify_response(&encoded).unwrap();
        }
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
fn governance_prefix_rejects_mixed_metadata_and_declared_payment_dependencies() {
    let f = &fixtures::FIXTURES[3];
    let context = fixtures::account(f);
    let policy = SpendPolicy::provisional(context.account_export().network);
    for height in [false, true] {
        let mut requests = requests(f);
        requests[1] = replace_metadata(&requests[1], |w| {
            if height {
                w.snapshot_height += 1;
            } else {
                w.round_name.push('!');
            }
        });
        let manifest = manifest(&requests, &[(0, 2)], vec![]);
        assert!(matches!(
            rounds::prepare_round_zero(
                &context,
                policy,
                request_for(&manifest, &requests, 0, None),
                limits()
            ),
            Err(Error::Binding)
        ));
    }
    let requests = requests(f);
    let manifest = manifest(
        &requests,
        &[(0, 2)],
        vec![LogicalManifestEdge::new(
            0,
            PoolId::Ironwood,
            0,
            1,
            PoolId::Ironwood,
            0,
        )],
    );
    assert!(matches!(
        rounds::prepare_round_zero(
            &context,
            policy,
            request_for(&manifest, &requests, 0, None),
            limits()
        ),
        Err(Error::Graph)
    ));
}

#[test]
fn governance_prefix_charges_cumulative_member_and_note_fact_limits() {
    let f = &fixtures::FIXTURES[3];
    let context = fixtures::account(f);
    let policy = SpendPolicy::provisional(context.account_export().network);
    let requests = requests(f);
    let manifest = manifest(&requests, &[(0, 1), (1, 2)], vec![]);
    let first = request_for(&manifest, &requests, 0, None);
    let prepared = rounds::prepare_round_zero(&context, policy, first.clone(), limits()).unwrap();
    let encoded = response(&prepared, &first, f);
    let prefix = Arc::new(prepared.verify_response(&encoded).unwrap().into_parts().1);
    let next = request_for(&manifest, &requests, 1, Some(prefix.digest()));
    for (members, facts, pass) in [(2, 16, true), (1, 16, false), (2, 15, false)] {
        let bounds =
            SigningRoundLimits::new(members, facts, 64, 256 * 1024, 256 * 1024, 64).unwrap();
        let result = rounds::prepare_round_continuation(
            &context,
            policy,
            next.clone(),
            Arc::clone(&prefix),
            bounds,
        );
        if pass {
            assert!(result.is_ok());
        } else {
            assert!(matches!(result, Err(Error::ResourceLimit)));
        }
    }
    for bounds in [
        SigningRoundLimits::new(64, 4096, 64, 1, 256 * 1024, 64).unwrap(),
        SigningRoundLimits::new(64, 4096, 64, 256 * 1024, 1, 64).unwrap(),
    ] {
        assert!(matches!(
            rounds::prepare_round_continuation(
                &context,
                policy,
                next.clone(),
                Arc::clone(&prefix),
                bounds
            ),
            Err(Error::ResourceLimit)
        ));
    }
}

#[test]
fn governance_request_bound_response_rejects_title_or_snapshot_rebinding_with_same_sighash() {
    let f = &fixtures::FIXTURES[0];
    let context = fixtures::account(f);
    let policy = SpendPolicy::provisional(context.account_export().network);
    let original = requests(f);
    let old_manifest = manifest(&original, &[(0, 1)], vec![]);
    let old_request = request_for(&old_manifest, &original, 0, None);
    let prepared =
        rounds::prepare_round_zero(&context, policy, old_request.clone(), limits()).unwrap();
    let old_response = response(&prepared, &old_request, f);
    for height in [false, true] {
        let changed = vec![replace_metadata(&original[0], |w| {
            if height {
                w.snapshot_height += 1;
            } else {
                w.round_name.push('!');
            }
        })];
        let manifest = manifest(&changed, &[(0, 1)], vec![]);
        let request = request_for(&manifest, &changed, 0, None);
        let changed =
            rounds::prepare_round_zero(&context, policy, request.clone(), limits()).unwrap();
        assert!(matches!(
            changed.verify_response(&old_response),
            Err(rounds::SigningRoundVerificationError::Binding)
        ));
    }
}
