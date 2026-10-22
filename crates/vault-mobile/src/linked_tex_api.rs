//! Keyless TEX admission into the same process-wide request and custody owner.

use super::*;
use crate::spend_api::{SpendClaimSession, SpendPreflightRequest};

/// Native-only route discriminator for an exact current handle or lease.
/// Zero means unknown; no profile can be inferred from a token's byte size.
#[unsafe(no_mangle)]
pub extern "C" fn vault_request_profile(token: VaultNativeToken) -> u32 {
    let _network_entry = crate::network_api::entry();
    catch_unwind(AssertUnwindSafe(|| {
        native_api::with_owner(|owner| {
            let now = Instant::now();
            owner.clear_expired(now);
            profile(&owner.state, &token.bytes, now)
        })
        .unwrap_or(0)
    }))
    .unwrap_or(0)
}

fn profile(state: &SessionState, token: &[u8; HANDLE_BYTES], now: Instant) -> u32 {
    match state {
        SessionState::SpendScanning(_) => 0,
        SessionState::SpendAwaitingCameraStop(value) | SessionState::SpendAwaitingReview(value)
            if value.handle == *token =>
        {
            match value.request {
                SpendPreflightRequest::LinkedTex(_) => 2,
                SpendPreflightRequest::TransparentOperation(_) => 3,
                _ => 1,
            }
        }
        SessionState::SpendReviewAuthenticating(value) if value.handle == *token => value.profile,
        state if native_api::is_linked_tex_token(state, token) => 2,
        state if native_api::is_transparent_operation_token(state, token) => 3,
        state
            if spend_api::is_spend_state(state)
                && spend_api::phase_snapshot(state, token, now).is_some() =>
        {
            1
        }
        _ => 0,
    }
}

fn retire_claim(handle: [u8; HANDLE_BYTES]) {
    let _ = native_api::with_owner(|owner| {
        if matches!(&owner.state, SessionState::SpendReviewAuthenticating(value)
            if value.handle == handle && value.profile == 2)
        {
            owner.state = SessionState::Idle;
        }
    });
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
        if !matches!(value.request, SpendPreflightRequest::LinkedTex(_)) {
            return Err(VaultNativeStatus::BindingMismatch);
        }
        let lifetime = value.lifetime;
        let SessionState::SpendAwaitingReview(value) = std::mem::replace(
            &mut owner.state,
            SessionState::SpendReviewAuthenticating(SpendClaimSession {
                handle: handle.bytes,
                lifetime,
                action_deadline: lifetime.bounded_action_deadline(spend_api::AUTH_TIMEOUT)?,
                profile: 2,
            }),
        ) else {
            unreachable!()
        };
        let SpendPreflightRequest::LinkedTex(request) = value.request else {
            unreachable!()
        };
        Ok(request)
    })??;
    let snapshot = match viewing_api::snapshot() {
        Ok(snapshot) => snapshot,
        Err(status) => {
            retire_claim(handle.bytes);
            return Err(status);
        }
    };
    let validated = request
        .validate(
            snapshot.identity.tex_extension(),
            snapshot.identity.legacy_account(),
        )
        .map_err(|_| VaultNativeStatus::SigningFailed);
    let validated = match validated {
        Ok(value) => value,
        Err(status) => {
            retire_claim(handle.bytes);
            return Err(status);
        }
    };
    viewing_api::with_publication_fence(snapshot.generation, |owner, current| {
        if !current {
            if matches!(&owner.state, SessionState::SpendReviewAuthenticating(value)
                if value.handle == handle.bytes && value.profile == 2)
            {
                owner.state = SessionState::Idle;
            }
            return Err(VaultNativeStatus::ViewingStale);
        }
        let now = Instant::now();
        if owner.is_expired(now) {
            owner.state = SessionState::Idle;
            return Err(VaultNativeStatus::Expired);
        }
        if !matches!(&owner.state, SessionState::SpendReviewAuthenticating(value)
            if value.handle == handle.bytes && value.profile == 2)
        {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        let SessionState::SpendReviewAuthenticating(claim) = &owner.state else {
            unreachable!()
        };
        let lifetime = claim.lifetime.bounded_phase(spend_api::REVIEW_TIMEOUT)?;
        owner.state = SessionState::Reviewing(PendingSession {
            handle: handle.bytes,
            lifetime,
            viewing_generation: snapshot.generation,
            request: PendingRequest::LinkedTex(Box::new(validated)),
        });
        match owner.review_for_handle(handle.bytes) {
            Ok(bytes) if bytes.len() <= 128 * 1024 => Ok(Zeroizing::new(bytes)),
            _ => {
                owner.state = SessionState::Idle;
                Err(VaultNativeStatus::ResponseLimit)
            }
        }
    })?
}

/// Consumes only a keyless TEX request after stopped/hidden capture and fresh
/// the process viewing identity. Returns verified review JSON, never a key or PCZT.
#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_linked_tex_review(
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
    use vault_core::native_vault::{VaultDraft, WORD_COUNT};

    fn reset() {
        native_api::with_owner(|owner| owner.state = SessionState::Idle).unwrap();
    }

    fn payload() -> Zeroizing<Vec<u8>> {
        let mut words = Zeroizing::new([0; WORD_COUNT]);
        words[23] = 102;
        let draft = VaultDraft::restore_for_network(words.as_slice(), selected_network()).unwrap();
        let answers = Zeroizing::new(
            draft
                .confirmation_positions()
                .map(|position| words[position as usize]),
        );
        Zeroizing::new(
            draft
                .confirm(answers.as_slice())
                .unwrap()
                .protected_payload()
                .unwrap()
                .to_vec(),
        )
    }

    fn scan() -> (VaultNativeToken, VaultNativeStatus) {
        let started = vault_spend_scan_begin();
        assert_eq!(started.status, VaultNativeStatus::Ok);
        assert_eq!(vault_request_profile(started.handle), 0);
        let request = Message::decode(&crate::tests::selected_linked_tex_wires().0).unwrap();
        let mut status = VaultNativeStatus::Pending;
        for frame in vault_protocol::encode_ur_fragments(&request).unwrap() {
            // SAFETY: The public synthetic fragment is live for this call.
            status = unsafe {
                vault_spend_scan_frame(started.handle, frame.as_ptr(), frame.len()).status
            };
        }
        (started.handle, status)
    }

    fn review(handle: VaultNativeToken, payload: &[u8]) -> Result<Value, VaultNativeStatus> {
        crate::install_viewing_for_test(payload);
        let result = vault_custody_linked_tex_review(handle);
        if result.status != VaultNativeStatus::Ok {
            assert!(result.response.data.is_null());
            return Err(result.status);
        }
        // SAFETY: Rust owns this bounded allocation until exact free below.
        let json = unsafe {
            serde_json::from_slice(std::slice::from_raw_parts(
                result.response.data,
                result.response.len,
            ))
        }
        .unwrap();
        unsafe { vault_mobile_free(result.response) };
        Ok(json)
    }

    fn binding(value: &Value) -> VaultNativeLinkedTexBinding {
        let field = |key: &str| -> [u8; 32] {
            hex::decode(value[key].as_str().unwrap())
                .unwrap()
                .try_into()
                .unwrap()
        };
        VaultNativeLinkedTexBinding {
            handle: VaultNativeToken {
                bytes: field("handle"),
            },
            linked_digest: field("linkedDigest"),
            review_hash: field("reviewHash"),
        }
    }

    #[test]
    fn keyless_tex_requires_hidden_capture_then_two_distinct_protected_reads() {
        let _global = crate::global_c_abi_test_guard();
        reset();
        let (handle, status) = scan();
        assert_eq!(status, VaultNativeStatus::Ok);
        assert_eq!(vault_request_profile(handle), 2);
        let first_access = payload();
        assert_eq!(
            review(handle, &first_access),
            Err(VaultNativeStatus::InvalidHandle)
        );
        assert_eq!(vault_spend_phase(handle).phase, 2);
        assert_eq!(vault_spend_camera_stopped(handle), VaultNativeStatus::Ok);

        // The ordinary API cannot consume or reinterpret this linked request.
        let ordinary = vault_custody_spend_review(handle);
        assert_eq!(ordinary.status, VaultNativeStatus::BindingMismatch);
        assert_eq!(vault_request_profile(handle), 2);
        let value = review(handle, &first_access).unwrap();
        drop(first_access);
        assert_eq!(value["profile"], "linked_tex_v1");
        let approved = binding(&value);
        assert_eq!(vault_spend_phase(handle).phase, 5);
        assert_eq!(
            review(handle, &payload()),
            Err(VaultNativeStatus::InvalidHandle)
        );
        let begun = vault_native_begin_linked_tex(approved);
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        assert_eq!(vault_request_profile(begun.lease), 2);
        assert_eq!(
            vault_spend_phase(handle).status,
            VaultNativeStatus::InvalidHandle
        );
        assert_eq!(vault_spend_phase(begun.lease).phase, 6);

        let second_access = payload();
        let finished = unsafe {
            vault_native_finish(begun.lease, second_access.as_ptr(), second_access.len())
        };
        drop(second_access);
        assert_eq!(finished.status, VaultNativeStatus::Ok);
        let response_bytes =
            unsafe { std::slice::from_raw_parts(finished.response.data, finished.response.len) };
        let Message::LinkedTexResponse(response) = Message::decode(response_bytes).unwrap() else {
            panic!("complete linked TEX response")
        };
        let Message::LinkedTexRequest(request) =
            Message::decode(&crate::tests::selected_linked_tex_wires().0).unwrap()
        else {
            panic!("linked TEX request")
        };
        response.verify_binding(&request).unwrap();
        if selected_network() == NetworkId::Testnet {
            let (funding, payment) =
                vault_test_host::linked_tex_fixture::verify_and_finalize_linked_tex(
                    include_bytes!("../test-fixtures/linked-tex-native-vault/funding-proven.pczt"),
                    &request,
                    &response,
                )
                .unwrap();
            assert_eq!(funding.effect_hash, *request.funding.effect_hash.as_bytes());
            assert_eq!(payment.effect_hash, *request.payment.effect_hash.as_bytes());
        }
        assert_eq!(vault_spend_phase(begun.lease).phase, 8);
        let rendered = unsafe {
            vault_native_render_response(begun.lease, response_bytes.as_ptr(), response_bytes.len())
        };
        assert_eq!(rendered.status, VaultNativeStatus::Ok);
        let display: Value = unsafe {
            serde_json::from_slice(std::slice::from_raw_parts(
                rendered.display.data,
                rendered.display.len,
            ))
        }
        .unwrap();
        assert_eq!(display["profile"], "linked_tex_v1");
        assert_eq!(display["linkedDigest"], value["linkedDigest"]);
        assert_eq!(display["reviewHash"], value["reviewHash"]);
        let repeated = unsafe {
            vault_native_render_response(begun.lease, response_bytes.as_ptr(), response_bytes.len())
        };
        assert_ne!(repeated.status, VaultNativeStatus::Ok);
        unsafe {
            vault_mobile_free(rendered.display);
            vault_mobile_free(finished.response);
        }
        assert_eq!(vault_native_abort(begun.lease, 1), VaultNativeStatus::Ok);
        assert_eq!(vault_request_profile(begun.lease), 0);
        let replacement = vault_spend_scan_begin();
        assert_eq!(replacement.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_native_cancel_handle(handle),
            VaultNativeStatus::InvalidHandle
        );
        assert_eq!(vault_spend_phase(replacement.handle).phase, 1);
        assert_eq!(
            vault_native_cancel_handle(replacement.handle),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn tex_failed_review_retires_exact_owner_and_signing_keeps_original_deadline() {
        let _global = crate::global_c_abi_test_guard();
        reset();
        assert_eq!(
            qr_lifetime::vault_qr_lifetime_policy_set(qr_lifetime::QR_LIFETIME_TIMED).status,
            VaultNativeStatus::Ok
        );
        let (handle, status) = scan();
        assert_eq!(status, VaultNativeStatus::Ok);
        assert_eq!(vault_spend_camera_stopped(handle), VaultNativeStatus::Ok);
        let valid = payload();
        crate::install_viewing_for_test(valid.as_slice());
        assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Ok);
        assert_eq!(
            vault_custody_linked_tex_review(handle).status,
            VaultNativeStatus::InvalidHandle
        );
        assert_eq!(vault_request_profile(handle), 0);
        let (current, status) = scan();
        assert_eq!(status, VaultNativeStatus::Ok);
        let before_camera_stop = vault_spend_phase(current).remaining_ms;
        assert!((119_000..=120_000).contains(&before_camera_stop));
        assert_eq!(vault_spend_camera_stopped(current), VaultNativeStatus::Ok);
        assert!(vault_spend_phase(current).remaining_ms <= before_camera_stop);
        assert_eq!(
            review(handle, &payload()),
            Err(VaultNativeStatus::InvalidHandle)
        );
        assert_eq!(vault_request_profile(current), 2);
        crate::install_viewing_for_test(valid.as_slice());
        let verified = review(current, valid.as_slice()).unwrap();
        native_api::with_owner(|owner| {
            let SessionState::Reviewing(value) = &mut owner.state else {
                panic!("review owner")
            };
            value
                .lifetime
                .set_deadline_for_test(Instant::now() + Duration::from_secs(73));
        })
        .unwrap();
        let before = vault_spend_phase(current).remaining_ms;
        assert!((70_000..=73_000).contains(&before));
        let begun = vault_native_begin_linked_tex(binding(&verified));
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        assert!(vault_spend_phase(begun.lease).remaining_ms <= before);
        native_api::with_owner(|owner| {
            let SessionState::Authorizing(value) = &mut owner.state else {
                panic!("authorizing owner")
            };
            value.action_deadline = Instant::now();
        })
        .unwrap();
        assert_eq!(
            vault_spend_phase(begun.lease).status,
            VaultNativeStatus::Expired
        );
        assert_eq!(vault_request_profile(begun.lease), 0);
        assert_eq!(vault_spend_scan_begin().status, VaultNativeStatus::Ok);
        reset();
    }
}
