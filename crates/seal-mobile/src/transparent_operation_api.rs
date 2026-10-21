//! Protected review admission for general transparent operations.

use super::*;
use crate::spend_api::{SpendClaimSession, SpendPreflightRequest};

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct TransparentOperationReviewResponse<'a> {
    ok: bool,
    handle: String,
    profile: &'static str,
    review: &'a TransparentOperationReview,
    operation_digest: String,
    review_hash: String,
    lifetime: qr_lifetime::QrLifetimeJson,
}

fn retire_claim(handle: [u8; HANDLE_BYTES]) {
    let _ = native_api::with_owner(|owner| {
        if matches!(&owner.state, SessionState::SpendReviewAuthenticating(value)
            if value.handle == handle && value.profile == 3)
        {
            owner.state = SessionState::Idle;
        }
    });
}

fn admit_response_shape(
    handle: [u8; HANDLE_BYTES],
    signature_locations: &[&[seal_core::spend_v2::SignatureLocationV2]],
) -> Result<(), SealNativeStatus> {
    match display::transparent_operation_response_shape_fits(signature_locations) {
        Ok(true) => Ok(()),
        Ok(false) | Err(_) => {
            retire_claim(handle);
            Err(SealNativeStatus::ResourceLimit)
        }
    }
}

fn protected_review(handle: SealNativeToken) -> Result<Zeroizing<Vec<u8>>, SealNativeStatus> {
    let request = native_api::with_owner(|owner| {
        let now = Instant::now();
        owner.clear_expired(now);
        let SessionState::SpendAwaitingReview(value) = &owner.state else {
            return Err(SealNativeStatus::InvalidHandle);
        };
        if value.handle != handle.bytes {
            return Err(SealNativeStatus::InvalidHandle);
        }
        if !matches!(
            value.request,
            SpendPreflightRequest::TransparentOperation(_)
        ) {
            return Err(SealNativeStatus::BindingMismatch);
        }
        let lifetime = value.lifetime;
        let SessionState::SpendAwaitingReview(value) = std::mem::replace(
            &mut owner.state,
            SessionState::SpendReviewAuthenticating(SpendClaimSession {
                handle: handle.bytes,
                lifetime,
                action_deadline: lifetime.bounded_action_deadline(spend_api::AUTH_TIMEOUT)?,
                profile: 3,
            }),
        ) else {
            unreachable!()
        };
        let SpendPreflightRequest::TransparentOperation(request) = value.request else {
            unreachable!()
        };
        Ok(*request)
    })??;
    let snapshot = match viewing_api::snapshot() {
        Ok(snapshot) => snapshot,
        Err(status) => {
            retire_claim(handle.bytes);
            return Err(status);
        }
    };
    let validated = request
        .validate(snapshot.identity.transparent_operation())
        .map_err(|error| {
            spend_api::transparent_operation_preflight_failure(&error)
                .unwrap_or(SealNativeStatus::SigningFailed)
        });
    let validated = match validated {
        Ok(value) => value,
        Err(status) => {
            retire_claim(handle.bytes);
            return Err(status);
        }
    };
    let signature_locations = validated
        .members()
        .iter()
        .map(|member| member.required_signatures())
        .collect::<Vec<_>>();
    admit_response_shape(handle.bytes, &signature_locations)?;
    viewing_api::with_publication_fence(snapshot.generation, |owner, current| {
        if !current {
            if matches!(&owner.state, SessionState::SpendReviewAuthenticating(value)
                if value.handle == handle.bytes && value.profile == 3)
            {
                owner.state = SessionState::Idle;
            }
            return Err(SealNativeStatus::ViewingStale);
        }
        let now = Instant::now();
        if owner.is_expired(now) {
            owner.state = SessionState::Idle;
            return Err(SealNativeStatus::Expired);
        }
        if !matches!(&owner.state, SessionState::SpendReviewAuthenticating(value)
            if value.handle == handle.bytes && value.profile == 3)
        {
            return Err(SealNativeStatus::InvalidHandle);
        }
        let SessionState::SpendReviewAuthenticating(claim) = &owner.state else {
            unreachable!()
        };
        let lifetime = claim.lifetime.bounded_phase(spend_api::REVIEW_TIMEOUT)?;
        let review = serialize_json(&TransparentOperationReviewResponse {
            ok: true,
            handle: hex::encode(handle.bytes),
            profile: "transparent_operation_v1",
            review: validated.review(),
            operation_digest: hex::encode(validated.operation_digest().0),
            review_hash: hex::encode(validated.review_hash().0),
            lifetime: lifetime.as_json(),
        })
        .map_err(|_| SealNativeStatus::ResponseLimit)?;
        if review.len() > 128 * 1024 {
            owner.state = SessionState::Idle;
            return Err(SealNativeStatus::ResponseLimit);
        }
        owner.state = SessionState::Reviewing(PendingSession {
            handle: handle.bytes,
            lifetime,
            viewing_generation: snapshot.generation,
            request: PendingRequest::TransparentOperation(Box::new(validated)),
        });
        Ok(Zeroizing::new(review))
    })?
}

/// Consumes only a keyless general transparent-operation request after capture
/// has stopped. Review uses the process viewing identity.
#[unsafe(no_mangle)]
pub extern "C" fn seal_vault_transparent_operation_review(
    handle: SealNativeToken,
) -> SealNativeFinishResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| protected_review(handle))).unwrap_or_else(|_| {
        retire_claim(handle.bytes);
        Err(SealNativeStatus::Internal)
    });
    match result {
        Ok(mut bytes) => SealNativeFinishResult {
            status: SealNativeStatus::Ok,
            response: into_buffer(std::mem::take(&mut *bytes)),
        },
        Err(status) => SealNativeFinishResult::failure(status),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use seal_core::{
        native_vault::{VaultDraft, VaultMaterial, WORD_COUNT},
        transparent_operation::TransparentOperationContext,
    };
    use seal_protocol::{
        Message, NetworkId, OperationEdge, OperationTransaction, RequestId,
        TransparentOperationRequest, encode_ur_fragments,
    };
    use serde_json::Value;

    const FUNDING: &[u8] =
        include_bytes!("../test-fixtures/linked-tex-native-vault/funding-base.pczt");
    const PAYMENT: &[u8] =
        include_bytes!("../test-fixtures/linked-tex-native-vault/payment-base.pczt");

    fn material() -> VaultMaterial {
        let mut words = [0; WORD_COUNT];
        words[23] = 102;
        let draft = VaultDraft::restore_for_network(&words, NetworkId::Testnet).unwrap();
        let answers = Zeroizing::new(
            draft
                .confirmation_positions()
                .map(|position| words[position as usize]),
        );
        draft.confirm(answers.as_slice()).unwrap()
    }

    fn request(material: &VaultMaterial) -> TransparentOperationRequest {
        let account = crate::vault_api::paired_account_envelope(material).unwrap();
        TransparentOperationRequest::new(
            RequestId([0x51; 32]),
            NetworkId::Testnet,
            account.base_account.account_commitment,
            account.operation_context_commitment().unwrap(),
            vec![
                OperationTransaction::new(
                    RequestId([0x52; 32]),
                    seal_test_host::transparent_operation::signer_view_bytes(FUNDING).unwrap(),
                )
                .unwrap(),
                OperationTransaction::new(
                    RequestId([0x53; 32]),
                    seal_test_host::transparent_operation::signer_view_bytes(PAYMENT).unwrap(),
                )
                .unwrap(),
            ],
            Some(OperationEdge {
                parent_output_index: 0,
                child_input_index: 0,
            }),
            None,
        )
        .unwrap()
    }

    fn scan(request: &TransparentOperationRequest) -> SealNativeToken {
        let begun = seal_spend_scan_begin();
        assert_eq!(begun.status, SealNativeStatus::Ok);
        let mut status = SealNativeStatus::Pending;
        for fragment in encode_ur_fragments(&Message::TransparentOperationRequest(Box::new(
            request.clone(),
        )))
        .unwrap()
        {
            // SAFETY: Each public transport fragment remains live for the call.
            status = unsafe {
                seal_spend_scan_frame(begun.handle, fragment.as_ptr(), fragment.len()).status
            };
        }
        assert_eq!(status, SealNativeStatus::Ok);
        assert_eq!(seal_request_profile(begun.handle), 3);
        assert_eq!(seal_spend_phase(begun.handle).phase, 2);
        assert_eq!(
            seal_spend_camera_stopped(begun.handle),
            SealNativeStatus::Ok
        );
        begun.handle
    }

    fn review(handle: SealNativeToken, payload: &[u8]) -> Result<Value, SealNativeStatus> {
        crate::install_viewing_for_test(payload);
        let result = seal_vault_transparent_operation_review(handle);
        if result.status != SealNativeStatus::Ok {
            assert!(result.response.data.is_null());
            return Err(result.status);
        }
        let value = serde_json::from_slice(unsafe {
            std::slice::from_raw_parts(result.response.data, result.response.len)
        })
        .unwrap();
        unsafe { seal_mobile_free(result.response) };
        Ok(value)
    }

    fn binding(value: &Value) -> SealNativeTransparentOperationBinding {
        let field = |key: &str| -> [u8; 32] {
            hex::decode(value[key].as_str().unwrap())
                .unwrap()
                .try_into()
                .unwrap()
        };
        SealNativeTransparentOperationBinding {
            handle: SealNativeToken {
                bytes: field("handle"),
            },
            operation_digest: field("operationDigest"),
            review_hash: field("reviewHash"),
        }
    }

    fn reset() {
        native_api::with_owner(|owner| owner.state = SessionState::Idle).unwrap();
    }

    #[test]
    fn general_operation_owner_is_terminal_on_failure_and_replay() {
        let _global = crate::global_c_abi_test_guard();
        // Select Testnet by deriving this same canonical public custody record.
        let material = material();
        let words = material.word_indices().unwrap();
        let canonical = VaultDraft::restore_for_network(words.as_slice(), NetworkId::Mainnet)
            .unwrap()
            .complete_restore()
            .unwrap();
        let payload = Zeroizing::new(canonical.protected_payload().unwrap().to_vec());
        crate::install_viewing_for_test(payload.as_slice());
        let generation = [1u8; 32];
        let switch =
            unsafe { crate::seal_network_switch_begin(2, generation.as_ptr(), generation.len()) };
        assert_eq!(switch.status, SealNativeStatus::Ok);
        assert_eq!(
            unsafe {
                crate::seal_network_switch_prepare(switch.token, payload.as_ptr(), payload.len())
            },
            SealNativeStatus::Ok
        );
        assert_eq!(
            crate::seal_network_switch_commit(switch.token),
            SealNativeStatus::Ok
        );
        reset();
        let request = request(&material);

        let failed_review = scan(&request);
        assert_eq!(seal_viewing_invalidate(), SealNativeStatus::Ok);
        assert_eq!(
            seal_vault_transparent_operation_review(failed_review).status,
            SealNativeStatus::InvalidHandle
        );
        assert_eq!(seal_request_profile(failed_review), 0);
        assert_eq!(
            seal_native_cancel_handle(failed_review),
            SealNativeStatus::InvalidHandle
        );

        crate::install_viewing_for_test(payload.as_slice());
        let failed_binding = scan(&request);
        let reviewed = review(failed_binding, &payload).unwrap();
        let mut wrong = binding(&reviewed);
        wrong.review_hash[0] ^= 1;
        assert_eq!(
            seal_native_begin_transparent_operation(wrong).status,
            SealNativeStatus::BindingMismatch
        );
        assert_eq!(
            seal_native_begin_transparent_operation(binding(&reviewed)).status,
            SealNativeStatus::InvalidHandle
        );

        let handle = scan(&request);
        let reviewed = review(handle, &payload).unwrap();
        assert_eq!(reviewed["profile"], "transparent_operation_v1");
        let approved = seal_native_begin_transparent_operation(binding(&reviewed));
        assert_eq!(approved.status, SealNativeStatus::Ok);
        assert_eq!(seal_request_profile(approved.lease), 3);
        assert_eq!(
            seal_native_begin_transparent_operation(binding(&reviewed)).status,
            SealNativeStatus::Pending
        );

        // SAFETY: The second fresh synthetic protected read remains live.
        let finished =
            unsafe { seal_native_finish(approved.lease, payload.as_ptr(), payload.len()) };
        assert_eq!(finished.status, SealNativeStatus::Ok);
        let response = unsafe {
            std::slice::from_raw_parts(finished.response.data, finished.response.len).to_vec()
        };
        let Message::TransparentOperationResponse(operation_response) =
            Message::decode(&response).unwrap()
        else {
            panic!("complete transparent operation response")
        };
        assert_eq!(operation_response.transactions.len(), 2);
        let account = crate::vault_api::paired_account_envelope(&material).unwrap();
        let context = TransparentOperationContext::from_pairing(&account).unwrap();
        seal_test_host::transparent_operation::verify_original_operation(
            &context,
            &request,
            &operation_response,
            &[FUNDING.to_vec(), PAYMENT.to_vec()],
        )
        .unwrap();
        let repeated_finish =
            unsafe { seal_native_finish(approved.lease, payload.as_ptr(), payload.len()) };
        assert_eq!(repeated_finish.status, SealNativeStatus::InvalidLease);

        let mut wrong_response = response.clone();
        let final_byte = wrong_response.len() - 1;
        wrong_response[final_byte] ^= 1;
        let wrong_display = unsafe {
            seal_native_render_response(
                approved.lease,
                wrong_response.as_ptr(),
                wrong_response.len(),
            )
        };
        assert_eq!(wrong_display.status, SealNativeStatus::BindingMismatch);
        let display = unsafe {
            seal_native_render_response(approved.lease, response.as_ptr(), response.len())
        };
        assert_eq!(display.status, SealNativeStatus::Ok);
        let display_json: Value = serde_json::from_slice(unsafe {
            std::slice::from_raw_parts(display.display.data, display.display.len)
        })
        .unwrap();
        assert_eq!(display_json["profile"], "transparent_operation_v1");
        assert_eq!(display_json["transactionCount"], 2);
        assert!(display_json["frames"].as_array().unwrap().len() <= 12);
        let replay = unsafe {
            seal_native_render_response(approved.lease, response.as_ptr(), response.len())
        };
        assert_eq!(replay.status, SealNativeStatus::InvalidLease);
        unsafe {
            seal_mobile_free(display.display);
            seal_mobile_free(finished.response);
        }
        assert_eq!(seal_native_abort(approved.lease, 1), SealNativeStatus::Ok);
        assert_eq!(seal_request_profile(approved.lease), 0);
        reset();
    }

    #[test]
    fn response_projection_error_retires_the_exact_claim() {
        use seal_core::spend_v2::{ReviewPoolV2, SignatureLocationV2};

        let _global = crate::global_c_abi_test_guard();
        let handle = [0x91; HANDLE_BYTES];
        native_api::with_owner(|owner| {
            owner.state = SessionState::SpendReviewAuthenticating(SpendClaimSession {
                handle,
                lifetime: qr_lifetime::QrLifetime::capture(spend_api::REVIEW_TIMEOUT).unwrap(),
                action_deadline: Instant::now() + spend_api::AUTH_TIMEOUT,
                profile: 3,
            });
        })
        .unwrap();
        let unsupported = [SignatureLocationV2 {
            pool: ReviewPoolV2::Sapling,
            action_index: 24,
        }];
        assert_eq!(
            admit_response_shape(handle, &[unsupported.as_slice()]),
            Err(SealNativeStatus::ResourceLimit)
        );
        native_api::with_owner(|owner| assert!(matches!(owner.state, SessionState::Idle))).unwrap();
    }
}
