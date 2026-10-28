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

fn retire_exact_claim(owner: &mut SessionOwner, handle: [u8; HANDLE_BYTES]) {
    if matches!(&owner.state, SessionState::SpendReviewAuthenticating(value)
        if value.handle == handle && value.profile == 3)
    {
        owner.state = SessionState::Idle;
    }
}

fn retire_claim(handle: [u8; HANDLE_BYTES]) {
    let _ = native_api::with_owner(|owner| retire_exact_claim(owner, handle));
}

fn admit_response_shape(
    handle: [u8; HANDLE_BYTES],
    signature_locations: &[&[vault_core::spend_v2::SignatureLocationV2]],
) -> Result<(), VaultNativeStatus> {
    match display::transparent_operation_response_shape_fits(signature_locations) {
        Ok(true) => Ok(()),
        Ok(false) | Err(_) => {
            retire_claim(handle);
            Err(VaultNativeStatus::ResourceLimit)
        }
    }
}

fn protected_review(handle: VaultNativeToken) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    let request = native_api::with_owner(|owner| {
        let now = Instant::now();
        owner.clear_expired(now);
        let SessionState::SpendAwaitingReview(value) = &owner.state else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        if value.handle != handle.bytes {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        if !matches!(
            value.request,
            SpendPreflightRequest::TransparentOperation(_)
        ) {
            return Err(VaultNativeStatus::BindingMismatch);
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
    let context = snapshot.identity.transparent_operation();
    let validated = request.validate(context).map_err(|error| match &error {
        vault_core::transparent_operation::OperationError::Binding(_) => {
            VaultNativeStatus::BindingMismatch
        }
        _ => spend_api::transparent_operation_preflight_failure(&error)
            .unwrap_or(VaultNativeStatus::SigningFailed),
    });
    let validated = match validated {
        Ok(value) => value,
        Err(status) => {
            retire_claim(handle.bytes);
            return Err(status);
        }
    };
    let policy =
        crate::one_time_policy::Claim::capture(validated.members().iter().any(|member| {
            member.review().inputs.iter().any(|input| {
                input.address_source != vault_core::spend_v2::AddressSourceV2::Standard
            })
        }))
        .inspect_err(|_| {
            retire_claim(handle.bytes);
        })?;
    let signature_locations = validated
        .members()
        .iter()
        .map(|member| member.required_signatures())
        .collect::<Vec<_>>();
    admit_response_shape(handle.bytes, &signature_locations)?;
    viewing_api::with_publication_fence(snapshot.generation, |owner, current| {
        if let Err(status) = policy.check() {
            retire_exact_claim(owner, handle.bytes);
            return Err(status);
        }
        if !current {
            retire_exact_claim(owner, handle.bytes);
            return Err(VaultNativeStatus::ViewingStale);
        }
        let now = Instant::now();
        if owner.is_expired(now) {
            owner.state = SessionState::Idle;
            return Err(VaultNativeStatus::Expired);
        }
        if !matches!(&owner.state, SessionState::SpendReviewAuthenticating(value)
            if value.handle == handle.bytes && value.profile == 3)
        {
            return Err(VaultNativeStatus::InvalidHandle);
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
        .map_err(|_| VaultNativeStatus::ResponseLimit)?;
        if review.len() > 128 * 1024 {
            owner.state = SessionState::Idle;
            return Err(VaultNativeStatus::ResponseLimit);
        }
        owner.state = SessionState::Reviewing(PendingSession {
            handle: handle.bytes,
            lifetime,
            viewing_generation: snapshot.generation,
            request: PendingRequest::TransparentOperation(Box::new(validated), policy),
        });
        Ok(Zeroizing::new(review))
    })?
}

/// Consumes only a keyless general transparent-operation request after capture
/// has stopped. Review uses the process viewing identity.
#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_transparent_operation_review(
    handle: VaultNativeToken,
) -> VaultNativeFinishResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| protected_review(handle))).unwrap_or_else(|_| {
        retire_claim(handle.bytes);
        Err(VaultNativeStatus::Internal)
    });
    match result {
        Ok(mut bytes) => VaultNativeFinishResult {
            status: VaultNativeStatus::Ok,
            response: into_buffer(std::mem::take(&mut *bytes)),
        },
        Err(status) => VaultNativeFinishResult::failure(status),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::Value;
    use vault_core::{
        native_vault::{VaultDraft, VaultMaterial, WORD_COUNT},
        transparent_operation::TransparentOperationContext,
    };
    use vault_protocol::{
        Message, NetworkId, OperationEdge, OperationTransaction, RequestId,
        TransparentOperationRequest, encode_ur_fragments,
    };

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
                    vault_test_host::transparent_operation::signer_view_bytes(FUNDING).unwrap(),
                )
                .unwrap(),
                OperationTransaction::new(
                    RequestId([0x53; 32]),
                    vault_test_host::transparent_operation::signer_view_bytes(PAYMENT).unwrap(),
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

    fn scan(request: &TransparentOperationRequest) -> VaultNativeToken {
        let begun = vault_spend_scan_begin();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        let mut status = VaultNativeStatus::Pending;
        for fragment in encode_ur_fragments(&Message::TransparentOperationRequest(Box::new(
            request.clone(),
        )))
        .unwrap()
        {
            // SAFETY: Each public transport fragment remains live for the call.
            status = unsafe {
                vault_spend_scan_frame(begun.handle, fragment.as_ptr(), fragment.len()).status
            };
        }
        assert_eq!(status, VaultNativeStatus::Ok);
        assert_eq!(vault_request_profile(begun.handle), 3);
        assert_eq!(vault_spend_phase(begun.handle).phase, 2);
        assert_eq!(
            vault_spend_camera_stopped(begun.handle),
            VaultNativeStatus::Ok
        );
        begun.handle
    }

    fn review(handle: VaultNativeToken, payload: &[u8]) -> Result<Value, VaultNativeStatus> {
        crate::install_viewing_for_test(payload);
        let result = vault_custody_transparent_operation_review(handle);
        if result.status != VaultNativeStatus::Ok {
            assert!(result.response.data.is_null());
            return Err(result.status);
        }
        let value = serde_json::from_slice(unsafe {
            std::slice::from_raw_parts(result.response.data, result.response.len)
        })
        .unwrap();
        unsafe { vault_mobile_free(result.response) };
        Ok(value)
    }

    fn binding(value: &Value) -> VaultNativeTransparentOperationBinding {
        let field = |key: &str| -> [u8; 32] {
            hex::decode(value[key].as_str().unwrap())
                .unwrap()
                .try_into()
                .unwrap()
        };
        VaultNativeTransparentOperationBinding {
            handle: VaultNativeToken {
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
    fn removed_feature_contexts_refuse_before_review_or_signing_lease() {
        use sha2::{Digest, Sha256};

        let _global = crate::global_c_abi_test_guard();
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
            unsafe { crate::vault_network_switch_begin(2, generation.as_ptr(), generation.len()) };
        assert_eq!(switch.status, VaultNativeStatus::Ok);
        assert_eq!(
            unsafe {
                crate::vault_network_switch_prepare(switch.token, payload.as_ptr(), payload.len())
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            crate::vault_network_switch_commit(switch.token),
            VaultNativeStatus::Ok
        );
        reset();
        let network = NetworkId::Testnet;
        let original = request(&material);
        let pairing = viewing_api::snapshot()
            .unwrap()
            .identity
            .account_pairing_envelope()
            .unwrap();
        let current_context = pairing.operation_context_commitment().unwrap();
        for removed_word in [7, 23] {
            // Explicit negative vectors only: restore the removed slot and its
            // historical full-context hash, without a compatibility decoder.
            let mut old_account = Message::AccountExport(pairing.base_account.clone())
                .encode()
                .unwrap();
            assert_eq!(old_account[0], 0x87);
            old_account[0] = 0x88;
            let slot = old_account.len() - 34;
            assert_eq!(&old_account[slot..slot + 2], &[0x58, 0x20]);
            old_account.insert(slot, removed_word);
            let length = u16::try_from(old_account.len()).unwrap();
            assert!(length > 255);
            let mut old_pairing = vec![0x83, 1, 9, 0x59];
            old_pairing.extend_from_slice(&length.to_be_bytes());
            old_pairing.extend_from_slice(&old_account);
            assert!(Message::decode(&old_pairing).is_err());
            let mut hash = Sha256::new();
            hash.update(b"zcash-offline-signer/account-operation-context/v1\0");
            hash.update(&old_pairing);
            let stale_context = vault_protocol::OperationContextCommitment(hash.finalize().into());
            assert_ne!(stale_context, current_context);
            for enabled in [0, 1] {
                assert_eq!(
                    crate::vault_one_time_address_verification_policy_set(enabled),
                    VaultNativeStatus::Ok
                );
                let request = TransparentOperationRequest::new(
                    original.operation_id,
                    network,
                    pairing.base_account.account_commitment,
                    stale_context,
                    original.transactions.clone(),
                    original.edge,
                    original.tex_recipient.clone(),
                )
                .unwrap();
                let handle = scan(&request);
                assert_eq!(
                    review(handle, payload.as_slice()),
                    Err(VaultNativeStatus::BindingMismatch)
                );
                assert_eq!(vault_request_profile(handle), 0);
                native_api::with_owner(|owner| assert!(matches!(owner.state, SessionState::Idle)))
                    .unwrap();
                let begin = vault_native_begin_transparent_operation(
                    VaultNativeTransparentOperationBinding {
                        handle,
                        operation_digest: request.operation_digest.0,
                        review_hash: [0; 32],
                    },
                );
                assert_eq!(begin.status, VaultNativeStatus::InvalidHandle);
            }
        }
    }

    #[test]
    fn one_time_policy_standard_direct_current_context_preserves_real_signing() {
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
            unsafe { crate::vault_network_switch_begin(2, generation.as_ptr(), generation.len()) };
        assert_eq!(switch.status, VaultNativeStatus::Ok);
        assert_eq!(
            unsafe {
                crate::vault_network_switch_prepare(switch.token, payload.as_ptr(), payload.len())
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            crate::vault_network_switch_commit(switch.token),
            VaultNativeStatus::Ok
        );
        reset();

        for local in [0, 1] {
            assert_eq!(
                crate::vault_one_time_address_verification_policy_set(local),
                VaultNativeStatus::Ok
            );
            let request = request(&material);
            let context = viewing_api::snapshot()
                .unwrap()
                .identity
                .transparent_operation()
                .clone();
            assert_eq!(
                request.context_commitment,
                context
                    .paired_account()
                    .operation_context_commitment()
                    .unwrap()
            );
            let handle = scan(&request);
            let reviewed = review(handle, &payload).unwrap();
            let approved = vault_native_begin_transparent_operation(binding(&reviewed));
            assert_eq!(approved.status, VaultNativeStatus::Ok);
            // SAFETY: Public synthetic payload remains readable; the owned response is released below.
            let finished =
                unsafe { vault_native_finish(approved.lease, payload.as_ptr(), payload.len()) };
            assert_eq!(finished.status, VaultNativeStatus::Ok);
            let Message::TransparentOperationResponse(response) = Message::decode(unsafe {
                std::slice::from_raw_parts(finished.response.data, finished.response.len)
            })
            .unwrap() else {
                panic!("signed direct operation")
            };
            vault_test_host::transparent_operation::verify_original_operation(
                &context,
                &request,
                &response,
                &[FUNDING.to_vec(), PAYMENT.to_vec()],
            )
            .unwrap();
            // SAFETY: This is the single release of this owned native response allocation.
            unsafe { vault_mobile_free(finished.response) };
            assert_eq!(vault_native_abort(approved.lease, 1), VaultNativeStatus::Ok);
        }
        let mut tampered = request(&material);
        tampered.context_commitment.0[0] ^= 1;
        let tampered = TransparentOperationRequest::new(
            tampered.operation_id,
            tampered.network,
            tampered.account_commitment,
            tampered.context_commitment,
            tampered.transactions,
            tampered.edge,
            tampered.tex_recipient,
        )
        .unwrap();
        let handle = scan(&tampered);
        assert_eq!(
            review(handle, &payload),
            Err(VaultNativeStatus::BindingMismatch)
        );
        assert_eq!(vault_request_profile(handle), 0);
        native_api::with_owner(|owner| assert!(matches!(owner.state, SessionState::Idle))).unwrap();
    }

    #[test]
    fn one_time_direct_on_control_verifies_original_signatures() {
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
            unsafe { crate::vault_network_switch_begin(2, generation.as_ptr(), generation.len()) };
        assert_eq!(switch.status, VaultNativeStatus::Ok);
        assert_eq!(
            unsafe {
                crate::vault_network_switch_prepare(switch.token, payload.as_ptr(), payload.len())
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            crate::vault_network_switch_commit(switch.token),
            VaultNativeStatus::Ok
        );
        reset();

        assert_eq!(
            crate::vault_one_time_address_verification_policy_set(1),
            VaultNativeStatus::Ok
        );
        let Message::TransparentOperationRequest(request) = Message::decode(include_bytes!(
            "../test-fixtures/one-time-mixed-request.direct-mixed.cbor"
        ))
        .unwrap() else {
            panic!("public direct one-time operation")
        };

        let context = viewing_api::snapshot()
            .unwrap()
            .identity
            .transparent_operation()
            .clone();
        assert_eq!(
            request.context_commitment,
            context
                .paired_account()
                .operation_context_commitment()
                .unwrap()
        );
        let handle = scan(&request);
        let reviewed = review(handle, &payload).unwrap();
        let approved = vault_native_begin_transparent_operation(binding(&reviewed));
        assert_eq!(approved.status, VaultNativeStatus::Ok);
        // SAFETY: The public synthetic payload is readable and the returned allocation is released once below.
        let finished =
            unsafe { vault_native_finish(approved.lease, payload.as_ptr(), payload.len()) };
        assert_eq!(finished.status, VaultNativeStatus::Ok);
        let Message::TransparentOperationResponse(response) = Message::decode(unsafe {
            std::slice::from_raw_parts(finished.response.data, finished.response.len)
        })
        .unwrap() else {
            panic!("signed direct operation")
        };
        vault_test_host::transparent_operation::verify_original_operation(
            &context,
            &request,
            &response,
            &[request.transactions[0].pczt().to_vec()],
        )
        .unwrap();
        // SAFETY: This is the single release of the native response allocation.
        unsafe { vault_mobile_free(finished.response) };
        assert_eq!(vault_native_abort(approved.lease, 1), VaultNativeStatus::Ok);
    }

    #[test]
    fn one_time_policy_retirement_cannot_erase_replacement_review_worker() {
        let _global = crate::global_c_abi_test_guard();
        let old = [1; HANDLE_BYTES];
        let replacement = [2; HANDLE_BYTES];
        let now = Instant::now();
        native_api::with_owner(|owner| {
            owner.state = SessionState::SpendReviewAuthenticating(SpendClaimSession {
                handle: replacement,
                lifetime: qr_lifetime::QrLifetime::capture_at(now, Duration::from_secs(120))
                    .unwrap(),
                action_deadline: now + Duration::from_secs(120),
                profile: 3,
            })
        })
        .unwrap();
        retire_claim(old);
        native_api::with_owner(|owner| {
            assert!(matches!(&owner.state,
            SessionState::SpendReviewAuthenticating(value) if value.handle == replacement))
        })
        .unwrap();
        retire_claim(replacement);
        native_api::with_owner(|owner| assert!(matches!(owner.state, SessionState::Idle))).unwrap();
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
            unsafe { crate::vault_network_switch_begin(2, generation.as_ptr(), generation.len()) };
        assert_eq!(switch.status, VaultNativeStatus::Ok);
        assert_eq!(
            unsafe {
                crate::vault_network_switch_prepare(switch.token, payload.as_ptr(), payload.len())
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            crate::vault_network_switch_commit(switch.token),
            VaultNativeStatus::Ok
        );
        reset();
        let request = request(&material);

        let failed_review = scan(&request);
        assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Ok);
        assert_eq!(
            vault_custody_transparent_operation_review(failed_review).status,
            VaultNativeStatus::InvalidHandle
        );
        assert_eq!(vault_request_profile(failed_review), 0);
        assert_eq!(
            vault_native_cancel_handle(failed_review),
            VaultNativeStatus::InvalidHandle
        );

        crate::install_viewing_for_test(payload.as_slice());
        let failed_binding = scan(&request);
        let reviewed = review(failed_binding, &payload).unwrap();
        let mut wrong = binding(&reviewed);
        wrong.review_hash[0] ^= 1;
        assert_eq!(
            vault_native_begin_transparent_operation(wrong).status,
            VaultNativeStatus::BindingMismatch
        );
        assert_eq!(
            vault_native_begin_transparent_operation(binding(&reviewed)).status,
            VaultNativeStatus::InvalidHandle
        );

        let handle = scan(&request);
        let reviewed = review(handle, &payload).unwrap();
        assert_eq!(reviewed["profile"], "transparent_operation_v1");
        let approved = vault_native_begin_transparent_operation(binding(&reviewed));
        assert_eq!(approved.status, VaultNativeStatus::Ok);
        assert_eq!(vault_request_profile(approved.lease), 3);
        assert_eq!(
            vault_native_begin_transparent_operation(binding(&reviewed)).status,
            VaultNativeStatus::Pending
        );

        // SAFETY: The second fresh synthetic protected read remains live.
        let finished =
            unsafe { vault_native_finish(approved.lease, payload.as_ptr(), payload.len()) };
        assert_eq!(finished.status, VaultNativeStatus::Ok);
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
        vault_test_host::transparent_operation::verify_original_operation(
            &context,
            &request,
            &operation_response,
            &[FUNDING.to_vec(), PAYMENT.to_vec()],
        )
        .unwrap();
        let repeated_finish =
            unsafe { vault_native_finish(approved.lease, payload.as_ptr(), payload.len()) };
        assert_eq!(repeated_finish.status, VaultNativeStatus::InvalidLease);

        let mut wrong_response = response.clone();
        let final_byte = wrong_response.len() - 1;
        wrong_response[final_byte] ^= 1;
        let wrong_display = unsafe {
            vault_native_render_response(
                approved.lease,
                wrong_response.as_ptr(),
                wrong_response.len(),
            )
        };
        assert_eq!(wrong_display.status, VaultNativeStatus::BindingMismatch);
        let display = unsafe {
            vault_native_render_response(approved.lease, response.as_ptr(), response.len())
        };
        assert_eq!(display.status, VaultNativeStatus::Ok);
        let display_json: Value = serde_json::from_slice(unsafe {
            std::slice::from_raw_parts(display.display.data, display.display.len)
        })
        .unwrap();
        assert_eq!(display_json["profile"], "transparent_operation_v1");
        assert_eq!(display_json["transactionCount"], 2);
        assert!(display_json["frames"].as_array().unwrap().len() <= 12);
        let replay = unsafe {
            vault_native_render_response(approved.lease, response.as_ptr(), response.len())
        };
        assert_eq!(replay.status, VaultNativeStatus::InvalidLease);
        unsafe {
            vault_mobile_free(display.display);
            vault_mobile_free(finished.response);
        }
        assert_eq!(vault_native_abort(approved.lease, 1), VaultNativeStatus::Ok);
        assert_eq!(vault_request_profile(approved.lease), 0);
        reset();
    }

    #[test]
    fn response_projection_error_retires_the_exact_claim() {
        use vault_core::spend_v2::{ReviewPoolV2, SignatureLocationV2};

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
            Err(VaultNativeStatus::ResourceLimit)
        );
        native_api::with_owner(|owner| assert!(matches!(owner.state, SessionState::Idle))).unwrap();
    }
}
