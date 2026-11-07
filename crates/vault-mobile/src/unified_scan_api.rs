//! Neutral native QR admission and exact transfer into an existing owner.

use super::*;
use std::sync::Arc;
use vault_core::{
    NetworkId, address_check::MAX_SCANNED_ADDRESS_BYTES, native_vault::VaultProcessViewingIdentity,
};

#[derive(Clone)]
pub(super) struct UnifiedSelection {
    pub(super) network: NetworkId,
    pub(super) activation_epoch: u64,
    pub(super) generation: u64,
    pub(super) origin: viewing_api::SelectedOrigin,
    pub(super) identity: Arc<VaultProcessViewingIdentity>,
}

impl UnifiedSelection {
    pub(super) fn is_current(&self, viewing: &viewing_api::ViewingOwner) -> bool {
        !viewing_api::selection_mutation_pending(viewing)
            && viewing.accepted_round.is_none()
            && viewing.closing_round.is_none()
            && selected_network() == self.network
            && network_api::activation_epoch() == self.activation_epoch
            && viewing.generation == self.generation
            && viewing_api::selected_origin(viewing) == Some(self.origin)
            && viewing_api::selected_identity(viewing)
                .is_some_and(|identity| Arc::ptr_eq(&identity, &self.identity))
    }
}

pub(super) struct UnifiedScanSession {
    pub(super) token: Zeroizing<[u8; HANDLE_BYTES]>,
    pub(super) opened_at: Instant,
    // Structural metadata copied into RoundIntakeContext; `lifetime` alone
    // controls QR wall-clock expiry.
    pub(super) intake_context_deadline: Instant,
    pub(super) lifetime: qr_lifetime::QrLifetime,
    pub(super) selection: UnifiedSelection,
}

pub(super) fn fresh_handle_distinct_from(
    forbidden: &[[u8; HANDLE_BYTES]],
) -> Result<[u8; HANDLE_BYTES], VaultNativeStatus> {
    for _ in 0..2 {
        let candidate = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
        if forbidden.iter().all(|value| *value != candidate) {
            return Ok(candidate);
        }
    }
    Err(VaultNativeStatus::Unavailable)
}

pub(super) fn validate_transfer_locked(
    viewing: &viewing_api::ViewingOwner,
    session: &mut SessionOwner,
    neutral: VaultNativeToken,
    now: Instant,
) -> Result<(), VaultNativeStatus> {
    let SessionState::UnifiedScan(current) = &session.state else {
        return Err(VaultNativeStatus::InvalidHandle);
    };
    if *current.token != neutral.bytes {
        return Err(VaultNativeStatus::InvalidHandle);
    }
    if current.lifetime.is_expired_at(now) {
        session.state = SessionState::Idle;
        return Err(VaultNativeStatus::Expired);
    }
    if selected_network() != current.selection.network
        || network_api::activation_epoch() != current.selection.activation_epoch
    {
        session.state = SessionState::Idle;
        return Err(VaultNativeStatus::NetworkMismatch);
    }
    if !current.selection.is_current(viewing) {
        session.state = SessionState::Idle;
        return Err(VaultNativeStatus::ViewingStale);
    }
    Ok(())
}

pub(super) fn take_transfer_locked(
    session: &mut SessionOwner,
    neutral: VaultNativeToken,
) -> UnifiedScanSession {
    let state = std::mem::replace(&mut session.state, SessionState::Idle);
    let SessionState::UnifiedScan(current) = state else {
        unreachable!("validated unified scan owner")
    };
    debug_assert_eq!(*current.token, neutral.bytes);
    current
}

pub(super) fn with_address_publication_fence<T>(
    selection: &UnifiedSelection,
    publish: impl FnOnce(&mut SessionOwner, bool) -> T,
) -> Result<T, VaultNativeStatus> {
    let viewing = viewing_api::owner()
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)?;
    let current = selection.is_current(&viewing);
    let mut session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)?;
    Ok(publish(&mut session, current))
}

/// Cooperative address-work check under the existing viewing-before-session
/// lock order. No lock is retained across a derivation leaf.
pub(super) fn address_compute_is_current(
    selection: &UnifiedSelection,
    handle: VaultNativeToken,
) -> bool {
    let Ok(viewing) = viewing_api::owner().lock() else {
        return false;
    };
    if !selection.is_current(&viewing) {
        return false;
    }
    let Ok(session) = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
    else {
        return false;
    };
    matches!(
        &session.state,
        SessionState::Address(current)
            if current.handle == handle.bytes
                && current.stage == address_api::AddressStage::Verifying
    )
}

fn begin() -> Result<(VaultNativeToken, qr_lifetime::QrLifetime), VaultNativeStatus> {
    let now = Instant::now();
    let lifetime = qr_lifetime::QrLifetime::capture_at(now, SESSION_TIMEOUT)?;
    let intake_context_deadline = now
        .checked_add(SESSION_TIMEOUT)
        .ok_or(VaultNativeStatus::ResourceLimit)?;
    let token = fresh_handle_distinct_from(&[])?;
    let viewing = viewing_api::owner()
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)?;
    if viewing_api::selection_mutation_pending(&viewing)
        || viewing.accepted_round.is_some()
        || viewing.closing_round.is_some()
    {
        return Err(VaultNativeStatus::Pending);
    }
    if viewing.round_worker_fault {
        return Err(VaultNativeStatus::Internal);
    }
    let identity =
        viewing_api::selected_identity(&viewing).ok_or(VaultNativeStatus::ViewingUnavailable)?;
    let origin = viewing_api::selected_origin(&viewing).ok_or(VaultNativeStatus::ViewingStale)?;
    let selection = UnifiedSelection {
        network: selected_network(),
        activation_epoch: network_api::activation_epoch(),
        generation: viewing.generation,
        origin,
        identity,
    };
    let mut session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)?;
    session.clear_expired(now);
    if !matches!(session.state, SessionState::Idle) || vault_api::has_draft(now) {
        return Err(VaultNativeStatus::Pending);
    }
    session.state = SessionState::UnifiedScan(UnifiedScanSession {
        token: Zeroizing::new(token),
        opened_at: now,
        intake_context_deadline,
        lifetime,
        selection,
    });
    Ok((VaultNativeToken { bytes: token }, lifetime))
}

fn adopt_address(
    neutral: VaultNativeToken,
    address: &[u8],
) -> Result<(VaultNativeToken, qr_lifetime::QrLifetime), VaultNativeStatus> {
    address_api::candidate(address)?;
    let now = Instant::now();
    let mut viewing = viewing_api::owner()
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)?;
    let mut session = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)?;
    validate_transfer_locked(&viewing, &mut session, neutral, now)?;
    let handle = fresh_handle_distinct_from(&[neutral.bytes])?;
    address_api::adopt_unified_locked(&mut viewing, &mut session, neutral, handle)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_unified_scan_begin() -> VaultQrLifetimeLeaseResult {
    let _network_entry = network_api::entry();
    match catch_unwind(begin).unwrap_or(Err(VaultNativeStatus::Internal)) {
        Ok((lease, lifetime)) => VaultQrLifetimeLeaseResult::success(lease, lifetime),
        Err(status) => VaultQrLifetimeLeaseResult::failure(status),
    }
}

/// Transfers an exact neutral owner into the existing address verifier.
/// Invalid candidate input is rejected before the neutral owner is consumed.
/// # Safety
/// `address` must remain readable and unchanged for `len` bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_unified_scan_adopt_address(
    neutral: VaultNativeToken,
    address: *const u8,
    len: usize,
) -> VaultQrLifetimeLeaseResult {
    let _network_entry = network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| {
        if len > MAX_SCANNED_ADDRESS_BYTES {
            return Err(VaultNativeStatus::ResourceLimit);
        }
        if address.is_null() || len == 0 {
            return Err(VaultNativeStatus::InvalidInput);
        }
        // SAFETY: The bounded caller-owned bytes satisfy this function's contract.
        let address = Zeroizing::new(unsafe { std::slice::from_raw_parts(address, len) }.to_vec());
        adopt_address(neutral, address.as_slice())
    }))
    .unwrap_or(Err(VaultNativeStatus::Internal));
    match result {
        Ok((lease, lifetime)) => VaultQrLifetimeLeaseResult::success(lease, lifetime),
        Err(status) => VaultQrLifetimeLeaseResult::failure(status),
    }
}

/// Transfers one exact neutral camera owner into the shared sign/batch scan
/// path and replays the first typed request fragment once. Invalid coarse input
/// preserves the neutral owner; a failure after transfer retires the fresh
/// spend owner through the normal frame-ingest path.
///
/// # Safety
/// `fragment` must remain readable and unchanged for `len` bytes during this
/// call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_unified_scan_adopt_spend(
    neutral: VaultNativeToken,
    fragment: *const u8,
    len: usize,
) -> VaultSpendScanResult {
    let _network_entry = network_api::entry();
    let mut adopted_handle = None;
    let result = catch_unwind(AssertUnwindSafe(|| {
        if fragment.is_null() || len == 0 || len > vault_protocol::MAX_UR_FRAGMENT_BYTES {
            return VaultSpendScanResult::failure(if len > vault_protocol::MAX_UR_FRAGMENT_BYTES {
                VaultNativeStatus::ResourceLimit
            } else {
                VaultNativeStatus::InvalidInput
            });
        }
        // SAFETY: The bounded caller-owned bytes satisfy this function's contract.
        let fragment =
            Zeroizing::new(unsafe { std::slice::from_raw_parts(fragment, len).to_vec() });
        let Ok(text) = std::str::from_utf8(fragment.as_slice()) else {
            return VaultSpendScanResult::failure(VaultNativeStatus::InvalidInput);
        };
        if text.bytes().any(|byte| byte.is_ascii_uppercase())
            || !matches!(
                vault_protocol::ur_message_type(text),
                vault_protocol::UrMessageType::SignRequest
                    | vault_protocol::UrMessageType::BatchRequest
            )
        {
            return VaultSpendScanResult::failure(crate::unsupported_request_status(text));
        }
        let adopted = {
            let mut viewing = match viewing_api::owner().lock() {
                Ok(value) => value,
                Err(_) => {
                    return VaultSpendScanResult::failure(VaultNativeStatus::Internal);
                }
            };
            let mut owner = match OWNER
                .get_or_init(|| Mutex::new(SessionOwner::default()))
                .lock()
            {
                Ok(value) => value,
                Err(_) => {
                    return VaultSpendScanResult::failure(VaultNativeStatus::Internal);
                }
            };
            spend_api::adopt_unified_locked(&mut viewing, &mut owner, neutral, Instant::now())
        };
        let handle = match adopted {
            Ok(handle) => handle,
            Err(status) => return VaultSpendScanResult::failure(status),
        };
        adopted_handle = Some(handle);
        // SAFETY: `fragment` owns the exact immutable bytes through this call.
        unsafe { vault_spend_scan_frame(handle, fragment.as_ptr(), fragment.len()) }
    }));
    match result {
        Ok(result) => result,
        Err(_) => {
            if let Some(handle) = adopted_handle {
                let _ = vault_native_cancel_handle(handle);
            }
            VaultSpendScanResult::failure(VaultNativeStatus::Internal)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use vault_core::native_vault::{PAYLOAD_BYTES, VaultDraft, WORD_COUNT};
    use vault_protocol::{Message, UrMessageType, encode_ur_fragments};

    fn install_viewing() -> Zeroizing<[u8; PAYLOAD_BYTES]> {
        let mut words = Zeroizing::new([0u16; WORD_COUNT]);
        words[23] = 102;
        let draft = VaultDraft::restore_for_network(words.as_slice(), selected_network()).unwrap();
        let answers = Zeroizing::new(draft.confirmation_positions().map(|i| words[i as usize]));
        let payload = draft
            .confirm(answers.as_slice())
            .unwrap()
            .protected_payload()
            .unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        payload
    }

    fn own_address() -> String {
        vault_core::derive_orchard_only_address(
            selected_network(),
            &vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
            [0; 11],
        )
        .unwrap()
    }

    fn ordinary_fragments() -> Vec<String> {
        let wire = &crate::tests::selected_vault_wires().1;
        let request = Message::decode_for_ur_type(UrMessageType::SignRequest.as_str(), wire)
            .expect("typed signing request");
        encode_ur_fragments(&request).expect("typed signing request fragments")
    }

    #[test]
    fn neutral_address_transfer_is_fresh_exact_and_keeps_invalid_input_scanning() {
        let _guard = crate::global_c_abi_test_guard();
        let _payload = install_viewing();
        let neutral = vault_unified_scan_begin();
        assert_eq!(neutral.status, VaultNativeStatus::Ok);
        assert_eq!(crate::vault_request_profile(neutral.lease), 0);
        assert_ne!(neutral.lease.bytes, [0; HANDLE_BYTES]);
        assert_eq!(
            crate::vault_address_scan_begin().status,
            VaultNativeStatus::Pending
        );
        assert_eq!(
            crate::vault_custody_round_scan_begin().status,
            VaultNativeStatus::Pending
        );

        let uri = format!("zcash:{}", own_address());
        // SAFETY: The owned string remains readable for this call.
        let rejected =
            unsafe { vault_unified_scan_adopt_address(neutral.lease, uri.as_ptr(), uri.len()) };
        assert_eq!(rejected.status, VaultNativeStatus::InvalidInput);
        let over_limit = vec![b'a'; MAX_SCANNED_ADDRESS_BYTES + 1];
        // SAFETY: The test-owned bytes remain readable for this call.
        let rejected = unsafe {
            vault_unified_scan_adopt_address(neutral.lease, over_limit.as_ptr(), over_limit.len())
        };
        assert_eq!(rejected.status, VaultNativeStatus::ResourceLimit);
        assert_eq!(
            crate::vault_native_cancel_handle(neutral.lease),
            VaultNativeStatus::Ok
        );

        let neutral = vault_unified_scan_begin();
        let address = own_address();
        // SAFETY: The owned string remains readable for this call.
        let adopted = unsafe {
            vault_unified_scan_adopt_address(neutral.lease, address.as_ptr(), address.len())
        };
        assert_eq!(adopted.status, VaultNativeStatus::Ok);
        assert_ne!(adopted.lease.bytes, [0; HANDLE_BYTES]);
        assert_ne!(adopted.lease.bytes, neutral.lease.bytes);
        assert_eq!(
            crate::vault_native_cancel_handle(neutral.lease),
            VaultNativeStatus::InvalidHandle
        );
        // SAFETY: The owned string remains readable for this call.
        let verified = unsafe {
            crate::vault_custody_verify_address(adopted.lease, address.as_ptr(), address.len())
        };
        assert_eq!(verified.status, VaultNativeStatus::Ok);
        assert_eq!(verified.verdict, 1);
        assert_eq!(
            crate::vault_native_cancel_handle(adopted.lease),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn transfer_preserves_exact_lifetime_and_retires_expired_or_stale_neutral() {
        let _guard = crate::global_c_abi_test_guard();
        let _payload = install_viewing();
        assert_eq!(
            crate::vault_qr_lifetime_policy_set(qr_lifetime::QR_LIFETIME_TIMED).status,
            VaultNativeStatus::Ok
        );
        let neutral = vault_unified_scan_begin();
        assert_eq!(neutral.status, VaultNativeStatus::Ok);
        let captured = {
            let owner = OWNER.get().unwrap().lock().unwrap();
            let SessionState::UnifiedScan(value) = &owner.state else {
                panic!("neutral owner must be active")
            };
            value.lifetime
        };
        let address = own_address();
        // SAFETY: The owned string remains readable for this call.
        let adopted = unsafe {
            vault_unified_scan_adopt_address(neutral.lease, address.as_ptr(), address.len())
        };
        assert_eq!(adopted.status, VaultNativeStatus::Ok);
        let selected = {
            let owner = OWNER.get().unwrap().lock().unwrap();
            let SessionState::Address(value) = &owner.state else {
                panic!("address owner must be active")
            };
            value.lifetime
        };
        assert_eq!(selected, captured);
        assert!(adopted.remaining_ms <= neutral.remaining_ms);
        assert_eq!(
            crate::vault_native_cancel_handle(adopted.lease),
            VaultNativeStatus::Ok
        );

        let expired = vault_unified_scan_begin();
        {
            let mut owner = OWNER.get().unwrap().lock().unwrap();
            let SessionState::UnifiedScan(value) = &mut owner.state else {
                panic!("neutral owner must be active")
            };
            value.lifetime.set_deadline_for_test(Instant::now());
        }
        // SAFETY: The owned string remains readable for this call.
        let result = unsafe {
            vault_unified_scan_adopt_address(expired.lease, address.as_ptr(), address.len())
        };
        assert_eq!(result.status, VaultNativeStatus::Expired);
        assert!(matches!(
            OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));

        let stale = vault_unified_scan_begin();
        viewing_api::owner().lock().unwrap().generation += 1;
        // SAFETY: The owned string remains readable for this call.
        let result = unsafe {
            vault_unified_scan_adopt_address(stale.lease, address.as_ptr(), address.len())
        };
        assert_eq!(result.status, VaultNativeStatus::ViewingStale);
        assert!(matches!(
            OWNER.get().unwrap().lock().unwrap().state,
            SessionState::Idle
        ));
        let replacement = vault_unified_scan_begin();
        assert_eq!(replacement.status, VaultNativeStatus::Ok);
        assert_eq!(
            crate::vault_native_cancel_handle(replacement.lease),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn unknown_protocol_type_is_an_update_refusal_before_spend_adoption() {
        let _guard = crate::global_c_abi_test_guard();
        let _payload = install_viewing();
        for (fragment, status, classification) in [
            (
                "ur:vv-future-request/public",
                VaultNativeStatus::UnsupportedVersion,
                8,
            ),
            (
                "ur:zos-sign-request/public",
                VaultNativeStatus::UnsupportedRequest,
                0,
            ),
            (
                "ur:other-request/public",
                VaultNativeStatus::UnsupportedRequest,
                0,
            ),
        ] {
            let neutral = vault_unified_scan_begin();
            assert_eq!(neutral.status, VaultNativeStatus::Ok);
            // SAFETY: This static public input remains readable for each call.
            let (kind, rejected) = unsafe {
                (
                    crate::vault_ur_message_type(fragment.as_ptr(), fragment.len()),
                    vault_unified_scan_adopt_spend(
                        neutral.lease,
                        fragment.as_ptr(),
                        fragment.len(),
                    ),
                )
            };
            assert_eq!(kind, classification);
            assert_eq!(rejected.status, status);
            assert_eq!(rejected.handle.bytes, [0; HANDLE_BYTES]);
            assert_eq!(
                crate::vault_native_cancel_handle(neutral.lease),
                VaultNativeStatus::Ok
            );
        }
    }

    #[test]
    fn neutral_spend_transfer_rejects_other_families_without_consuming_owner() {
        let _guard = crate::global_c_abi_test_guard();
        let _payload = install_viewing();
        let neutral = vault_unified_scan_begin();
        assert_eq!(neutral.status, VaultNativeStatus::Ok);
        let account = Message::decode_for_ur_type(
            UrMessageType::Account.as_str(),
            &crate::tests::selected_vault_wires().0,
        )
        .unwrap();
        let fragment = encode_ur_fragments(&account).unwrap().remove(0);
        // SAFETY: The owned fragment remains readable for this call.
        let rejected = unsafe {
            vault_unified_scan_adopt_spend(neutral.lease, fragment.as_ptr(), fragment.len())
        };
        assert_eq!(rejected.status, VaultNativeStatus::UnsupportedRequest);
        assert_eq!(rejected.handle.bytes, [0; HANDLE_BYTES]);
        assert_eq!(
            crate::vault_native_cancel_handle(neutral.lease),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn neutral_spend_transfer_replays_first_frame_with_fresh_handle_and_lifetime() {
        let _guard = crate::global_c_abi_test_guard();
        let _payload = install_viewing();
        let neutral = vault_unified_scan_begin();
        assert_eq!(neutral.status, VaultNativeStatus::Ok);
        let captured = {
            let owner = OWNER.get().unwrap().lock().unwrap();
            let SessionState::UnifiedScan(value) = &owner.state else {
                panic!("neutral owner must be active")
            };
            value.lifetime
        };
        let mut fragments = ordinary_fragments();
        let fragment = fragments.remove(0);
        // SAFETY: The owned fragment remains readable for this call.
        let adopted = unsafe {
            vault_unified_scan_adopt_spend(neutral.lease, fragment.as_ptr(), fragment.len())
        };
        assert!(matches!(
            adopted.status,
            VaultNativeStatus::Pending | VaultNativeStatus::Ok
        ));
        assert_ne!(adopted.handle.bytes, [0; HANDLE_BYTES]);
        assert_ne!(adopted.handle.bytes, neutral.lease.bytes);
        if adopted.status == VaultNativeStatus::Pending {
            assert!(adopted.unique_fragments >= 1);
            assert_eq!(crate::vault_request_profile(adopted.handle), 0);
            let mut status = adopted.status;
            for fragment in fragments {
                // SAFETY: Each owned fragment remains readable for this call.
                status = unsafe {
                    vault_spend_scan_frame(adopted.handle, fragment.as_ptr(), fragment.len()).status
                };
                if status == VaultNativeStatus::Ok {
                    break;
                }
            }
            assert_eq!(status, VaultNativeStatus::Ok);
        }
        assert_eq!(crate::vault_request_profile(adopted.handle), 1);
        assert_eq!(
            crate::vault_native_cancel_handle(neutral.lease),
            VaultNativeStatus::InvalidHandle
        );
        let transferred_lifetime = {
            let owner = OWNER.get().unwrap().lock().unwrap();
            match &owner.state {
                SessionState::SpendScanning(value) => value.lifetime,
                SessionState::SpendAwaitingCameraStop(value)
                | SessionState::SpendAwaitingReview(value) => value.lifetime,
                _ => panic!("unexpected spend state after first frame"),
            }
        };
        assert_eq!(transferred_lifetime, captured);
        assert_eq!(
            crate::vault_native_cancel_handle(adopted.handle),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn cancelled_partial_spend_can_adopt_the_same_request_again() {
        let _guard = crate::global_c_abi_test_guard();
        let _payload = install_viewing();
        let first_fragment = ordinary_fragments().remove(0);

        for _ in 0..2 {
            let neutral = vault_unified_scan_begin();
            assert_eq!(neutral.status, VaultNativeStatus::Ok);
            // SAFETY: The owned fragment remains readable for this call.
            let adopted = unsafe {
                vault_unified_scan_adopt_spend(
                    neutral.lease,
                    first_fragment.as_ptr(),
                    first_fragment.len(),
                )
            };
            assert_eq!(adopted.status, VaultNativeStatus::Pending);
            assert_eq!(adopted.unique_fragments, 1);
            assert_ne!(adopted.handle.bytes, [0; HANDLE_BYTES]);
            assert_eq!(
                crate::vault_native_cancel_handle(adopted.handle),
                VaultNativeStatus::Ok
            );
        }
    }
}
