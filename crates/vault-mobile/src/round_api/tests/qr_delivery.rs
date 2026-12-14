use super::*;
use crate::{VaultMobileBuffer, VaultNativeToken};
use serde_json::Value;
use vault_protocol::pq_transparent::PqTransparentRequest;

#[path = "lifecycle.rs"]
mod lifecycle;

#[path = "prefix_replay.rs"]
mod prefix_replay;

#[derive(Clone, Copy)]
enum PublicCase {
    Ordinary,
    Batch,
    Voting(usize),
    Pq(&'static str),
}

const CASES: [PublicCase; 8] = [
    PublicCase::Ordinary,
    PublicCase::Batch,
    PublicCase::Voting(0),
    PublicCase::Voting(2),
    PublicCase::Pq("send"),
    PublicCase::Pq("move_in"),
    PublicCase::Pq("move_out"),
    PublicCase::Pq("shielding"),
];

struct Buffer(VaultMobileBuffer);
impl Buffer {
    fn bytes(&self) -> &[u8] {
        if self.0.len == 0 {
            return &[];
        }
        assert!(!self.0.data.is_null());
        // SAFETY: This guard owns the unchanged allocation until after this borrow.
        unsafe { std::slice::from_raw_parts(self.0.data, self.0.len) }
    }
}
impl Drop for Buffer {
    fn drop(&mut self) {
        // SAFETY: The guard owns this unchanged ABI allocation and releases it once.
        unsafe {
            crate::vault_mobile_free(std::mem::replace(&mut self.0, VaultMobileBuffer::empty()))
        };
    }
}

struct Setup {
    selection: fixture_tests::InstalledSelection,
    request: RoundRequest,
    predecessor: Option<(RoundResponseHandle, RoundTerminalCancelToken)>,
}

fn setup(case: PublicCase) -> Setup {
    if let PublicCase::Pq(family) = case {
        let selection = install_one_time_testnet_selection();
        assert_eq!(
            crate::vault_pq_transparent_signing_policy_set(1),
            VaultNativeStatus::Ok
        );
        let raw = std::fs::read(
            std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(format!(
                "../../fixtures/adapter-contracts/pq-inputs/{family}.request.cbor"
            )),
        )
        .unwrap();
        let request = PqTransparentRequest::decode(&raw).unwrap();
        assert_eq!(request.encode().unwrap().as_slice(), raw);
        return Setup {
            selection,
            request: RoundRequest::Pq(request),
            predecessor: None,
        };
    }
    let selection = install_base_selection();
    let mut predecessor = None;
    let request = match case {
        PublicCase::Ordinary => retained_round_fixture(RetainedRoundCase::Ordinary).request,
        PublicCase::Voting(index) => crate::test_governance::recoverable::request(
            &crate::test_governance::recoverable::FIXTURES[index],
        ),
        PublicCase::Batch => {
            let requests: Vec<_> = (0..3)
                .map(|ordinal| {
                    let raw = std::fs::read(std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(
                        format!("../../fixtures/adapter-contracts/batch-inputs/{ordinal:03}.pczt"),
                    ))
                    .unwrap();
                    SigningRequest::new(
                        RequestId::new([0xa0 + ordinal as u8; 32]),
                        crate::selected_network(),
                        selection.account_commitment,
                        raw,
                    )
                    .unwrap()
                })
                .collect();
            let manifest = LogicalSigningManifest::new(
                LogicalOperationId::new(*requests[0].request_id.as_bytes()),
                crate::selected_network(),
                selection.account_commitment,
                requests
                    .iter()
                    .enumerate()
                    .map(|(i, request)| {
                        LogicalManifestChild::new(
                            i as u32,
                            request.request_id,
                            request.request_digest,
                        )
                    })
                    .collect(),
                vec![
                    LogicalManifestRound::new(0, 0, 1),
                    LogicalManifestRound::new(1, 1, 3),
                ],
                vec![],
            )
            .unwrap();
            let zero = prepare_round_zero(
                SigningRoundRequest::round_zero(
                    manifest.clone(),
                    vec![SigningRoundRequestChild::new(0, requests[0].clone())],
                )
                .unwrap(),
                SpendPolicy::provisional(crate::selected_network()),
                limits(),
            )
            .unwrap();
            let snapshot = review(zero.review()).unwrap();
            let binding = snapshot.review_binding();
            drop(snapshot);
            let response = finish(
                approve(zero.review(), binding).unwrap().lease,
                selection.payload.as_slice(),
            )
            .unwrap()
            .response;
            let prefix = AcceptedPrefixDigest::new(
                viewing_api::owner()
                    .lock()
                    .unwrap()
                    .round
                    .accepted
                    .as_ref()
                    .unwrap()
                    .accepted
                    .prefix
                    .digest(),
            );
            predecessor = Some((response, zero.terminal_cancel().clone()));
            SigningRoundRequest::later(
                manifest.operation_id(),
                manifest.network(),
                manifest.account_commitment(),
                manifest.digest(),
                1,
                prefix,
                vec![
                    SigningRoundRequestChild::new(1, requests[1].clone()),
                    SigningRoundRequestChild::new(2, requests[2].clone()),
                ],
            )
            .unwrap()
        }
        PublicCase::Pq(_) => unreachable!(),
    };
    Setup {
        selection,
        request: RoundRequest::Round(Box::new(request)),
        predecessor,
    }
}

fn fragments(request: &RoundRequest) -> Vec<String> {
    let mut encoder = match request {
        RoundRequest::Round(request) => UrFragmentEncoder::for_signing_round_request(request, 200),
        RoundRequest::Pq(request) => UrFragmentEncoder::for_pq_transparent_request(request, 200),
    }
    .unwrap();
    let result = (0..encoder.fragment_count())
        .map(|_| encoder.next_fragment().unwrap())
        .collect::<Vec<_>>();
    assert!(result.len() > 1);
    result
}

fn frame(scan: &VaultNativeToken, bytes: &[u8]) -> crate::VaultRoundScanResult {
    // SAFETY: The owned bounded fragment remains readable and immutable for this call.
    unsafe { crate::vault_round_scan_frame(scan.clone(), bytes.as_ptr(), bytes.len()) }
}

fn assert_no_scan_payload(result: crate::VaultRoundScanResult, status: VaultNativeStatus) {
    assert_eq!(result.status, status);
    assert_eq!(result.scan.bytes, [0; 32]);
    assert_eq!(
        (
            result.unique_fragments,
            result.expected_fragments,
            result.frame_state
        ),
        (0, 0, 0)
    );
}

fn assert_no_hidden_payload(
    result: crate::VaultRoundHiddenAcknowledgeResult,
    status: VaultNativeStatus,
) {
    assert_eq!(result.status, status);
    assert_eq!(result.outcome, 0);
    for token in [
        result.review,
        result.request_retire,
        result.terminal_cancel,
        result.response.display,
        result.response.acknowledgement,
    ] {
        assert_eq!(token.bytes, [0; 32]);
    }
}

fn tolerant_intake(
    fragments: &[String],
    reverse: bool,
) -> crate::VaultRoundHiddenAcknowledgeResult {
    let begun = crate::vault_custody_round_scan_begin();
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    let scan = begun.scan;
    for (bytes, status) in [
        (Vec::new(), VaultNativeStatus::InvalidInput),
        (vec![0xff], VaultNativeStatus::InvalidInput),
        (
            vec![b'x'; vault_protocol::MAX_UR_FRAGMENT_BYTES + 1],
            VaultNativeStatus::ResourceLimit,
        ),
    ] {
        assert_no_scan_payload(frame(&scan, &bytes), status);
    }
    let order: Vec<_> = if reverse {
        fragments.iter().rev().collect()
    } else {
        fragments.iter().collect()
    };
    for (index, fragment) in order.iter().enumerate() {
        let pending = crate::vault_round_camera_stopped(scan.clone());
        assert_eq!(pending.status, VaultNativeStatus::Pending);
        assert_eq!(pending.hidden.bytes, [0; 32]);
        assert_no_hidden_payload(
            crate::vault_round_acknowledge_hidden(scan.clone()),
            VaultNativeStatus::Pending,
        );
        let received = frame(&scan, fragment.as_bytes());
        assert_eq!(received.scan.bytes, scan.bytes);
        assert_eq!(received.unique_fragments, index as u32 + 1);
        assert_eq!(received.expected_fragments, order.len() as u32);
        if index + 1 == order.len() {
            assert_eq!(received.status, VaultNativeStatus::Ok);
            assert_eq!(received.frame_state, 3);
        } else {
            assert_eq!(received.status, VaultNativeStatus::Pending);
            let progress = (received.unique_fragments, received.expected_fragments);
            let duplicate = frame(&scan, fragment.as_bytes());
            assert_eq!(duplicate.status, VaultNativeStatus::Pending);
            assert_eq!(duplicate.scan.bytes, scan.bytes);
            assert_eq!(
                (duplicate.unique_fragments, duplicate.expected_fragments),
                progress
            );
            assert_eq!(duplicate.frame_state, 2);
            let status = crate::vault_round_scan_status(scan.clone());
            assert_eq!(status.status, VaultNativeStatus::Ok);
            assert_eq!(status.phase, 1);
            assert_eq!(
                (status.unique_fragments, status.expected_fragments),
                progress
            );
        }
    }
    let hidden = crate::vault_round_camera_stopped(scan);
    assert_eq!(hidden.status, VaultNativeStatus::Ok);
    let reviewed = crate::vault_round_acknowledge_hidden(hidden.hidden.clone());
    assert_eq!(reviewed.status, VaultNativeStatus::Ok);
    assert_eq!(reviewed.outcome, 1);
    assert_no_hidden_payload(
        crate::vault_round_acknowledge_hidden(hidden.hidden),
        VaultNativeStatus::InvalidHandle,
    );
    reviewed
}

fn assert_empty_frame(result: crate::VaultRoundFrameResult, status: VaultNativeStatus) {
    let modules = Buffer(result.modules);
    assert_eq!(result.status, status);
    assert_eq!((result.index, result.frame_count, result.side), (0, 0, 0));
    assert!(modules.0.data.is_null());
    assert!(modules.bytes().is_empty());
}

#[test]
fn public_qr_permutations_and_duplicates_produce_one_review_and_indexed_response() {
    for case in CASES {
        for reverse in [false, true] {
            let _guard = crate::lock_process_owner_for_test();
            let setup = setup(case);
            let expected = setup.request.identity().unwrap();
            let reviewed = tolerant_intake(&fragments(&setup.request), reverse);
            let review = crate::vault_custody_round_review(reviewed.review.clone());
            let bytes = Buffer(review.review_json);
            assert_eq!(review.status, VaultNativeStatus::Ok);
            assert_eq!(review.review.bytes, reviewed.review.bytes);
            let projected: Value = serde_json::from_slice(bytes.bytes()).unwrap();
            assert_eq!(
                projected["operation_id"],
                hex::encode(expected.operation_id.as_bytes())
            );
            assert_eq!(
                projected["manifest_digest"],
                hex::encode(expected.manifest_digest.as_bytes())
            );
            assert_eq!(projected["round_index"], expected.round_index);
            assert_eq!(projected["first_ordinal"], expected.first_ordinal);
            assert_eq!(projected["end_ordinal"], expected.end_ordinal);
            assert_eq!(
                projected["review_binding"],
                hex::encode(review.review_binding)
            );
            {
                let owner = OWNER.get().unwrap().lock().unwrap();
                let SessionState::Round(round) = &owner.state else {
                    panic!("round owner")
                };
                let RoundSession::Active(active) = round.as_ref() else {
                    panic!("active review")
                };
                let ActiveRoundPhase::Reviewing(current) = &active.phase else {
                    panic!("reviewing")
                };
                assert_eq!(current.binding.request, expected);
            }
            // SAFETY: This exact immutable 32-byte binding remains live through approval.
            let approved = unsafe {
                crate::vault_round_approve(
                    reviewed.review.clone(),
                    review.review_binding.as_ptr(),
                    review.review_binding.len(),
                )
            };
            assert_eq!(approved.status, VaultNativeStatus::Ok);
            // SAFETY: The public fixture's complete owned record remains immutable during each call.
            let finished = unsafe {
                crate::vault_custody_round_finish(
                    approved.lease.clone(),
                    setup.selection.payload.as_ptr(),
                    setup.selection.payload.len(),
                )
            };
            assert_eq!(finished.status, VaultNativeStatus::Ok);
            // SAFETY: The same public fixture record remains readable and immutable.
            let duplicate = unsafe {
                crate::vault_custody_round_finish(
                    approved.lease,
                    setup.selection.payload.as_ptr(),
                    setup.selection.payload.len(),
                )
            };
            assert_eq!(duplicate.status, VaultNativeStatus::InvalidLease);
            assert_eq!(duplicate.response.display.bytes, [0; 32]);
            assert_eq!(duplicate.response.acknowledgement.bytes, [0; 32]);
            let metadata = crate::vault_round_redisplay(finished.response.clone());
            let json = Buffer(metadata.metadata_json);
            assert_eq!(metadata.status, VaultNativeStatus::Ok);
            let value: Value = serde_json::from_slice(json.bytes()).unwrap();
            assert_eq!(value["operationId"], projected["operation_id"]);
            assert_eq!(value["roundIndex"], expected.round_index);
            assert_eq!(
                value["roundDigest"],
                hex::encode(expected.round_digest.as_bytes())
            );
            assert_eq!(value["aggregateReviewHash"], projected["review_binding"]);
            assert_eq!(
                value["acceptedPrefixDigest"],
                projected["projected_prefix_digest"]
            );
            assert_eq!(
                value["canonicalBytes"],
                projected["projected_response_geometry"]["canonical_bytes"]
            );
            assert_eq!(
                value["frameCount"],
                projected["projected_response_geometry"]["fragment_count"]
            );
            let count = value["frameCount"].as_u64().unwrap() as u32;
            let coarse = value["coarserFrameCounts"].as_array().unwrap();
            let repair = value["repairFrameCount"].as_u64().unwrap() as u32;
            let total = count
                + coarse
                    .iter()
                    .map(|n| n.as_u64().unwrap() as u32)
                    .sum::<u32>()
                + repair;
            let mut first = None;
            let last_count = if repair > 0 {
                count
            } else {
                coarse
                    .last()
                    .map_or(count, |value| value.as_u64().unwrap() as u32)
            };
            for (index, expected_count) in [
                (0, count),
                (count - 1, count),
                (total - 1, last_count),
                (0, count),
            ] {
                let result = crate::vault_round_response_frame(finished.response.clone(), index);
                let modules = Buffer(result.modules);
                assert_eq!(result.status, VaultNativeStatus::Ok);
                assert_eq!(result.index, index);
                assert_eq!(result.frame_count, expected_count);
                assert!((21..=crate::display::MAX_SIDE as u32).contains(&result.side));
                assert_eq!(result.side % 4, 1);
                if index < count || (repair > 0 && index == total - 1) {
                    assert!(u64::from(result.side) <= value["maxSide"].as_u64().unwrap());
                }
                assert_eq!(
                    modules.bytes().len(),
                    result.side as usize * result.side as usize
                );
                assert!(modules.bytes().iter().all(|v| matches!(*v, b'0' | b'1')));
                if index == 0 {
                    if let Some(first) = first.as_ref() {
                        assert_eq!(modules.bytes(), first);
                    } else {
                        first = Some(modules.bytes().to_vec());
                    }
                }
            }
            for index in [total, u32::MAX] {
                assert_empty_frame(
                    crate::vault_round_response_frame(finished.response.clone(), index),
                    VaultNativeStatus::InvalidInput,
                );
            }
            let mut foreign = finished.response.clone();
            foreign.acknowledgement.bytes[0] ^= 1;
            assert_empty_frame(
                crate::vault_round_response_frame(foreign, 0),
                VaultNativeStatus::InvalidHandle,
            );
            assert_eq!(
                crate::vault_round_terminal_cancel(reviewed.terminal_cancel),
                VaultNativeStatus::Ok
            );
            assert_empty_frame(
                crate::vault_round_response_frame(finished.response, 0),
                VaultNativeStatus::ViewingStale,
            );
        }
    }
}

#[test]
fn truncated_and_mixed_public_qr_streams_retire_only_their_intake() {
    for case in CASES {
        for mixed in [false, true] {
            let _guard = crate::lock_process_owner_for_test();
            let setup = setup(case);
            let fragments = fragments(&setup.request);
            let begun = crate::vault_custody_round_scan_begin();
            assert_eq!(begun.status, VaultNativeStatus::Ok);
            assert_eq!(
                frame(&begun.scan, fragments[0].as_bytes()).status,
                VaultNativeStatus::Pending
            );
            let bad = if mixed {
                let foreign = match case {
                    PublicCase::Pq(family) => {
                        let other = if family == "send" { "move_in" } else { "send" };
                        let raw = std::fs::read(
                            std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(format!(
                                "../../fixtures/adapter-contracts/pq-inputs/{other}.request.cbor"
                            )),
                        )
                        .unwrap();
                        RoundRequest::Pq(PqTransparentRequest::decode(&raw).unwrap())
                    }
                    PublicCase::Ordinary => {
                        RoundRequest::Round(Box::new(crate::test_governance::recoverable::request(
                            &crate::test_governance::recoverable::FIXTURES[0],
                        )))
                    }
                    _ => RoundRequest::Round(Box::new(
                        retained_round_fixture(RetainedRoundCase::Ordinary).request,
                    )),
                };
                self::fragments(&foreign)[0].clone()
            } else {
                let mut bad = fragments[0].clone();
                bad.pop();
                bad
            };
            assert_no_scan_payload(
                frame(&begun.scan, bad.as_bytes()),
                VaultNativeStatus::InvalidInput,
            );
            assert_eq!(
                crate::vault_round_scan_status(begun.scan.clone()).status,
                VaultNativeStatus::InvalidHandle
            );
            assert_no_hidden_payload(
                crate::vault_round_acknowledge_hidden(begun.scan),
                VaultNativeStatus::InvalidHandle,
            );
            if let Some((response, terminal)) = setup.predecessor {
                assert!(redisplay(&response).is_ok());
                terminal_cancel(&terminal).unwrap();
            }
            assert_fresh_neutral_admission();
        }
    }
}
