use super::*;

fn intake(
    request: &RoundRequest,
) -> Result<crate::VaultRoundHiddenAcknowledgeResult, VaultNativeStatus> {
    let begun = crate::vault_custody_round_scan_begin();
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    let parts = fragments(request);
    for (index, part) in parts.iter().enumerate() {
        let received = frame(&begun.scan, part.as_bytes());
        if index + 1 < parts.len() {
            assert_eq!(received.status, VaultNativeStatus::Pending);
        } else if received.status != VaultNativeStatus::Ok {
            let status = received.status;
            assert_no_scan_payload(received, status);
            return Err(status);
        }
    }
    let hidden = crate::vault_round_camera_stopped(begun.scan);
    assert_eq!(hidden.status, VaultNativeStatus::Ok);
    let result = crate::vault_round_acknowledge_hidden(hidden.hidden);
    assert_eq!(result.status, VaultNativeStatus::Ok);
    Ok(result)
}

fn metadata(response: crate::VaultRoundResponseHandle) -> Value {
    let result = crate::vault_round_redisplay(response);
    let bytes = Buffer(result.metadata_json);
    assert_eq!(result.status, VaultNativeStatus::Ok);
    serde_json::from_slice(bytes.bytes()).unwrap()
}

fn assert_request_metadata(request: &RoundRequest, actual: &Value) {
    let expected = request.identity().unwrap();
    assert_eq!(
        actual["operationId"],
        hex::encode(expected.operation_id.as_bytes())
    );
    assert_eq!(
        actual["requestDigest"],
        hex::encode(expected.request_digest.as_bytes())
    );
}

fn finish_public(
    ready: &crate::VaultRoundHiddenAcknowledgeResult,
    selection: &fixture_tests::InstalledSelection,
) -> crate::VaultRoundResponseHandle {
    let reviewed = crate::vault_custody_round_review(ready.review.clone());
    let bytes = Buffer(reviewed.review_json);
    assert_eq!(reviewed.status, VaultNativeStatus::Ok);
    let projected: Value = serde_json::from_slice(bytes.bytes()).unwrap();
    // SAFETY: The exact native review binding remains readable during approval.
    let approved = unsafe {
        crate::vault_round_approve(
            ready.review.clone(),
            reviewed.review_binding.as_ptr(),
            reviewed.review_binding.len(),
        )
    };
    assert_eq!(approved.status, VaultNativeStatus::Ok);
    // SAFETY: The unchanged public fixture record outlives the synchronous call.
    let finished = unsafe {
        crate::vault_custody_round_finish(
            approved.lease,
            selection.payload.as_ptr(),
            selection.payload.len(),
        )
    };
    assert_eq!(finished.status, VaultNativeStatus::Ok);
    let actual = metadata(finished.response.clone());
    assert_eq!(actual["operationId"], projected["operation_id"]);
    assert_eq!(actual["requestDigest"], projected["request_digest"]);
    assert_eq!(actual["aggregateReviewHash"], projected["review_binding"]);
    assert!(actual.get("acceptedPrefixDigest").is_none());
    assert!(actual.get("roundIndex").is_none());
    finished.response
}

fn replacement(request: &RoundRequest) -> RoundRequest {
    match request {
        RoundRequest::Pq(value) => RoundRequest::Pq(
            PqTransparentRequest::new(
                RequestId::new([0xee; 32]),
                value.network(),
                value.account_commitment(),
                value.pczt(),
                &value.funding().collect::<Vec<_>>(),
            )
            .unwrap(),
        ),
        RoundRequest::Round(value) => {
            // A new logical operation over the same immutable public PCZTs.
            // Batch's two continuation members become a new independent round zero.
            let children: Vec<_> = value
                .children()
                .iter()
                .enumerate()
                .map(|(index, child)| {
                    SigningRoundRequestChild::new(index as u32, child.request().clone())
                })
                .collect();
            RoundRequest::Round(Box::new(
                SigningRoundRequest::new(
                    LogicalOperationId::new([0xee; 32]),
                    value.network(),
                    value.account_commitment(),
                    children,
                )
                .unwrap(),
            ))
        }
    }
}

#[test]
fn independent_header_drift_preserves_the_exact_predecessor() {
    for fault in 0..3 {
        let _guard = crate::lock_process_owner_for_test();
        let setup = setup(PublicCase::Batch);
        let RoundRequest::Round(request) = &setup.request else {
            panic!("batch request")
        };
        let (prior, prior_terminal) = setup.predecessor.as_ref().unwrap();
        let baseline = metadata(prior.clone().into());
        let (prior_owner, operation_id) = {
            let viewing = viewing_api::owner().lock().unwrap();
            let accepted = &viewing.round.accepted.as_ref().unwrap().accepted;
            (
                Arc::downgrade(accepted),
                accepted.binding.request.operation_id,
            )
        };
        let network = if fault == 1 {
            match request.network() {
                NetworkId::Mainnet => NetworkId::Testnet,
                NetworkId::Testnet => NetworkId::Mainnet,
            }
        } else {
            request.network()
        };
        let account = if fault == 2 {
            AccountCommitment::new([0xed; 32])
        } else {
            request.account_commitment()
        };
        let children = request
            .children()
            .iter()
            .map(|child| {
                SigningRoundRequestChild::new(
                    child.ordinal(),
                    SigningRequest::new(
                        child.request().request_id,
                        network,
                        account,
                        child.request().pczt().to_vec(),
                    )
                    .unwrap(),
                )
            })
            .collect();
        let faulty = RoundRequest::Round(Box::new(
            SigningRoundRequest::new(operation_id, network, account, children).unwrap(),
        ));
        let expected = if fault == 1 {
            VaultNativeStatus::NetworkMismatch
        } else {
            VaultNativeStatus::BindingMismatch
        };
        assert!(matches!(intake(&faulty), Err(status) if status == expected));
        assert_eq!(metadata(prior.clone().into()), baseline);
        {
            let viewing = viewing_api::owner().lock().unwrap();
            assert!(Arc::ptr_eq(
                &prior_owner.upgrade().unwrap(),
                &viewing.round.accepted.as_ref().unwrap().accepted
            ));
        }
        let valid = intake(&setup.request).unwrap();
        assert_eq!(valid.outcome, 3);
        assert_ne!(valid.terminal_cancel.bytes, prior_terminal.0.bytes);
        let signed = finish_public(&valid, &setup.selection);
        assert_request_metadata(&setup.request, &metadata(signed));
        let stale = crate::vault_round_redisplay(prior.clone().into());
        let bytes = Buffer(stale.metadata_json);
        assert_eq!(stale.status, VaultNativeStatus::InvalidHandle);
        assert!(bytes.bytes().is_empty());
        assert_eq!(
            crate::vault_round_terminal_cancel(valid.terminal_cancel),
            VaultNativeStatus::Ok
        );
    }
}

#[test]
fn public_family_replay_keeps_prefix_and_replacement_retires_old_authority() {
    for case in CASES {
        let _guard = crate::lock_process_owner_for_test();
        let setup = setup(case);
        let first = intake(&setup.request).unwrap();
        assert_eq!(
            first.outcome,
            if setup.predecessor.is_some() { 3 } else { 1 }
        );
        let original = finish_public(&first, &setup.selection);
        let baseline = metadata(original.clone());
        assert_request_metadata(&setup.request, &baseline);
        let prior_prefix = {
            let viewing = viewing_api::owner().lock().unwrap();
            Arc::downgrade(&viewing.round.accepted.as_ref().unwrap().accepted)
        };
        let next = replacement(&setup.request);
        assert_ne!(setup.request.identity().unwrap(), next.identity().unwrap());
        let replay = intake(&setup.request).unwrap();
        assert_eq!(replay.outcome, 2);
        assert_eq!(replay.review.bytes, [0; 32]);
        assert_eq!(replay.request_retire.bytes, [0; 32]);
        assert_eq!(replay.terminal_cancel.bytes, [0; 32]);
        assert_eq!(replay.response.display.bytes, original.display.bytes);
        assert_eq!(
            replay.response.acknowledgement.bytes,
            original.acknowledgement.bytes
        );
        assert_eq!(metadata(replay.response), baseline);
        {
            let viewing = viewing_api::owner().lock().unwrap();
            assert!(Arc::ptr_eq(
                &prior_prefix.upgrade().unwrap(),
                &viewing.round.accepted.as_ref().unwrap().accepted
            ));
        }
        let adopted = intake(&next).unwrap();
        assert_eq!(adopted.outcome, 3);
        let old_review = crate::vault_custody_round_review(first.review);
        let bytes = Buffer(old_review.review_json);
        assert_eq!(old_review.status, VaultNativeStatus::InvalidHandle);
        assert!(bytes.bytes().is_empty());
        let current = finish_public(&adopted, &setup.selection);
        assert!(prior_prefix.upgrade().is_none());
        let current_metadata = metadata(current.clone());
        assert_request_metadata(&next, &current_metadata);
        assert_eq!(
            crate::vault_round_terminal_cancel(first.terminal_cancel),
            VaultNativeStatus::InvalidHandle
        );
        assert_eq!(metadata(current), current_metadata);
        let old = crate::vault_round_redisplay(original);
        let bytes = Buffer(old.metadata_json);
        assert_eq!(old.status, VaultNativeStatus::InvalidHandle);
        assert!(bytes.bytes().is_empty());
        assert_eq!(
            crate::vault_round_terminal_cancel(adopted.terminal_cancel),
            VaultNativeStatus::Ok
        );
    }
}
