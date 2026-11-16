//! Native-only, one-use verification of a scanned receiving address.

use super::*;
use vault_core::address_check::{
    AddressCheckError, AddressRecognition, AddressVerification, MAX_ADDRESS_RECOGNITION_BYTES,
    MAX_SCANNED_ADDRESS_BYTES, recognize_address, verify_address,
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum AddressStage {
    Scanning,
    Verifying,
    Verified,
}

pub(super) struct AddressSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) lifetime: qr_lifetime::QrLifetime,
    pub(super) stage: AddressStage,
    unified_selection: Option<unified_scan_api::UnifiedSelection>,
}

impl Drop for AddressSession {
    fn drop(&mut self) {
        self.handle.zeroize();
    }
}

/// Pure bounded recognition result. Every field after `status` is zero on an
/// operational failure; parser outcomes use status zero and a closed category.
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct VaultAddressClassificationResult {
    pub status: VaultNativeStatus,
    pub category: u32,
    pub detected_network: u32,
    pub address_kind: u32,
    pub receiver_mask: u32,
}

impl VaultAddressClassificationResult {
    pub(super) const fn failure(status: VaultNativeStatus) -> Self {
        Self {
            status,
            category: 0,
            detected_network: 0,
            address_kind: 0,
            receiver_mask: 0,
        }
    }

    fn completed(recognition: AddressRecognition) -> Self {
        Self {
            status: VaultNativeStatus::Ok,
            category: recognition.category as u32,
            detected_network: recognition.detected_network.map_or(0, |value| value as u32),
            address_kind: recognition.kind.map_or(0, |value| value as u32),
            receiver_mask: recognition.receiver_mask,
        }
    }
}

/// Fixed current address-verification result. All fields after `status` are
/// zero on failure. `original_address` is the exact admitted ASCII input.
#[repr(C)]
pub struct VaultAddressVerificationResult {
    pub status: VaultNativeStatus,
    pub verdict: u32,
    pub address_kind: u32,
    pub active_network: u32,
    pub detected_network: u32,
    pub receiver_mask: u32,
    pub orchard_state: u32,
    pub transparent_state: u32,
    pub unsupported_mask: u32,
    pub search_limit: u32,
    pub address_len: u32,
    pub original_address: [u8; MAX_SCANNED_ADDRESS_BYTES],
}

const _: () = {
    assert!(std::mem::size_of::<VaultAddressClassificationResult>() == 20);
    assert!(std::mem::align_of::<VaultAddressClassificationResult>() == 4);
    assert!(std::mem::offset_of!(VaultAddressClassificationResult, status) == 0);
    assert!(std::mem::offset_of!(VaultAddressClassificationResult, category) == 4);
    assert!(std::mem::offset_of!(VaultAddressClassificationResult, detected_network) == 8);
    assert!(std::mem::offset_of!(VaultAddressClassificationResult, address_kind) == 12);
    assert!(std::mem::offset_of!(VaultAddressClassificationResult, receiver_mask) == 16);
    assert!(std::mem::size_of::<VaultAddressVerificationResult>() == 556);
    assert!(std::mem::align_of::<VaultAddressVerificationResult>() == 4);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, status) == 0);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, verdict) == 4);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, address_kind) == 8);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, active_network) == 12);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, detected_network) == 16);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, receiver_mask) == 20);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, orchard_state) == 24);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, transparent_state) == 28);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, unsupported_mask) == 32);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, search_limit) == 36);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, address_len) == 40);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, original_address) == 44);
};

impl Drop for VaultAddressVerificationResult {
    fn drop(&mut self) {
        self.original_address.zeroize();
        self.address_len = 0;
        self.search_limit = 0;
        self.unsupported_mask = 0;
        self.transparent_state = 0;
        self.orchard_state = 0;
        self.receiver_mask = 0;
        self.detected_network = 0;
        self.active_network = 0;
        self.address_kind = 0;
        self.verdict = 0;
    }
}

impl VaultAddressVerificationResult {
    pub(super) fn failure(status: VaultNativeStatus) -> Self {
        Self {
            status,
            verdict: 0,
            address_kind: 0,
            active_network: 0,
            detected_network: 0,
            receiver_mask: 0,
            orchard_state: 0,
            transparent_state: 0,
            unsupported_mask: 0,
            search_limit: 0,
            address_len: 0,
            original_address: [0; MAX_SCANNED_ADDRESS_BYTES],
        }
    }

    fn completed(verification: AddressVerification) -> Self {
        let mut result = Self::failure(VaultNativeStatus::Ok);
        let evidence = verification.evidence();
        result.verdict = verification.verdict() as u32;
        result.address_kind = evidence.kind as u32;
        result.active_network = evidence.active_network as u32;
        result.detected_network = evidence.detected_network as u32;
        result.receiver_mask = evidence.receiver_mask;
        result.orchard_state = evidence.orchard_state as u32;
        result.transparent_state = evidence.transparent_state as u32;
        result.unsupported_mask = evidence.unsupported_mask;
        result.search_limit = evidence.search_limit;
        let address = verification.original_address();
        result.address_len = address.len() as u32;
        result.original_address[..address.len()].copy_from_slice(address.as_bytes());
        result
    }
}

#[cfg(any(target_os = "android", test))]
pub(super) fn deliver_address_result<T>(
    result: VaultAddressVerificationResult,
    handle: VaultNativeToken,
    deliver: impl FnOnce(VaultNativeStatus, &[u8]) -> Result<T, VaultNativeStatus>,
    cancel: impl FnOnce(VaultNativeToken) -> VaultNativeStatus,
) -> Result<T, VaultNativeStatus> {
    let mut packet = Zeroizing::new([0u8; 552]);
    for (index, value) in [
        result.verdict,
        result.address_kind,
        result.active_network,
        result.detected_network,
        result.receiver_mask,
        result.orchard_state,
        result.transparent_state,
        result.unsupported_mask,
        result.search_limit,
        result.address_len,
    ]
    .into_iter()
    .enumerate()
    {
        packet[index * 4..index * 4 + 4].copy_from_slice(&value.to_be_bytes());
    }
    packet[40..].copy_from_slice(&result.original_address);
    let delivered = catch_unwind(AssertUnwindSafe(|| {
        deliver(result.status, packet.as_slice())
    }))
    .unwrap_or(Err(VaultNativeStatus::Internal));
    if result.status == VaultNativeStatus::Ok && delivered.is_err() {
        let cleaned = catch_unwind(AssertUnwindSafe(|| cancel(handle)))
            .unwrap_or(VaultNativeStatus::Internal);
        if !matches!(
            cleaned,
            VaultNativeStatus::Ok | VaultNativeStatus::Expired | VaultNativeStatus::InvalidHandle
        ) {
            return Err(VaultNativeStatus::Internal);
        }
    }
    delivered
}

impl SessionOwner {
    fn address_begin(
        &mut self,
        now: Instant,
        lifetime: qr_lifetime::QrLifetime,
    ) -> Result<VaultNativeToken, VaultNativeStatus> {
        self.clear_expired(now);
        if !self.is_idle() || vault_api::has_draft(now) {
            return Err(VaultNativeStatus::Pending);
        }
        let handle = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
        self.state = SessionState::Address(AddressSession {
            handle,
            lifetime,
            stage: AddressStage::Scanning,
            unified_selection: None,
        });
        Ok(VaultNativeToken { bytes: handle })
    }

    fn address_claim(
        &mut self,
        handle: VaultNativeToken,
        now: Instant,
    ) -> Result<(), VaultNativeStatus> {
        if self.is_expired(now) {
            self.state = SessionState::Idle;
            return Err(VaultNativeStatus::Expired);
        }
        let SessionState::Address(current) = &mut self.state else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        if current.handle != handle.bytes {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        if current.stage != AddressStage::Scanning {
            return Err(VaultNativeStatus::Pending);
        }
        current.stage = AddressStage::Verifying;
        Ok(())
    }

    fn address_commit(
        &mut self,
        handle: VaultNativeToken,
        computed: Result<VaultAddressVerificationResult, VaultNativeStatus>,
        now: Instant,
    ) -> Result<VaultAddressVerificationResult, VaultNativeStatus> {
        if self.is_expired(now) {
            self.state = SessionState::Idle;
            return Err(VaultNativeStatus::Expired);
        }
        let SessionState::Address(current) = &mut self.state else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        if current.handle != handle.bytes || current.stage != AddressStage::Verifying {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        match computed {
            Ok(result) => {
                current.stage = AddressStage::Verified;
                Ok(result)
            }
            Err(status) => {
                self.state = SessionState::Idle;
                Err(status)
            }
        }
    }

    fn address_publish(
        &mut self,
        handle: VaultNativeToken,
        computed: Result<VaultAddressVerificationResult, VaultNativeStatus>,
        viewing_current: bool,
        now: Instant,
    ) -> Result<VaultAddressVerificationResult, VaultNativeStatus> {
        if !viewing_current || matches!(computed, Err(VaultNativeStatus::ViewingStale)) {
            if matches!(
                &self.state,
                SessionState::Address(current)
                    if current.handle == handle.bytes
                        && current.stage == AddressStage::Verifying
            ) {
                self.state = SessionState::Idle;
            }
            return Err(VaultNativeStatus::ViewingStale);
        }
        self.address_commit(handle, computed, now)
    }

    fn address_unified_selection(
        &self,
        handle: VaultNativeToken,
    ) -> Result<Option<unified_scan_api::UnifiedSelection>, VaultNativeStatus> {
        let SessionState::Address(current) = &self.state else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        if current.handle != handle.bytes || current.stage != AddressStage::Verifying {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        Ok(current.unified_selection.clone())
    }
}

pub(super) fn candidate(input: &[u8]) -> Result<&str, VaultNativeStatus> {
    if input.len() > MAX_SCANNED_ADDRESS_BYTES {
        return Err(VaultNativeStatus::ResourceLimit);
    }
    if input.is_empty() {
        return Err(VaultNativeStatus::InvalidInput);
    }
    let address = std::str::from_utf8(input).map_err(|_| VaultNativeStatus::InvalidInput)?;
    let recognition = recognize_address(address).map_err(map_check_error)?;
    if recognition.category as u32 != 1 {
        return Err(VaultNativeStatus::InvalidInput);
    }
    Ok(address)
}

pub(super) fn adopt_unified_locked(
    viewing: &mut viewing_api::ViewingOwner,
    session: &mut SessionOwner,
    neutral: VaultNativeToken,
    handle: [u8; HANDLE_BYTES],
) -> Result<(VaultNativeToken, qr_lifetime::QrLifetime), VaultNativeStatus> {
    unified_scan_api::validate_transfer_locked(viewing, session, neutral, Instant::now())?;
    let unified = unified_scan_api::take_transfer_locked(session, neutral);
    let lifetime = unified.lifetime;
    session.state = SessionState::Address(AddressSession {
        handle,
        lifetime,
        stage: AddressStage::Scanning,
        unified_selection: Some(unified.selection),
    });
    Ok((VaultNativeToken { bytes: handle }, lifetime))
}

fn map_check_error(error: AddressCheckError) -> VaultNativeStatus {
    match error {
        AddressCheckError::InvalidInput | AddressCheckError::NotAdmitted => {
            VaultNativeStatus::InvalidInput
        }
        AddressCheckError::ResourceLimit => VaultNativeStatus::ResourceLimit,
        AddressCheckError::Unavailable => VaultNativeStatus::Unavailable,
        AddressCheckError::Cancelled => VaultNativeStatus::ViewingStale,
        AddressCheckError::InvalidEvidence => VaultNativeStatus::Internal,
    }
}

fn compute(
    account: &AccountContext,
    address: &str,
    current: impl FnMut(vault_core::address_check::CheckProgress) -> bool,
) -> Result<VaultAddressVerificationResult, VaultNativeStatus> {
    verify_address(account, address, current)
        .map(VaultAddressVerificationResult::completed)
        .map_err(map_check_error)
}

/// Reserves the shared owner before camera capture, without retrieving a key.
#[unsafe(no_mangle)]
pub extern "C" fn vault_address_scan_begin() -> VaultQrLifetimeLeaseResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(|| {
        let lifetime = qr_lifetime::QrLifetime::capture(SESSION_TIMEOUT)?;
        native_api::with_owner(|owner| owner.address_begin(Instant::now(), lifetime))?
            .map(|lease| (lease, lifetime))
    })
    .unwrap_or(Err(VaultNativeStatus::Internal));
    match result {
        Ok((lease, lifetime)) => VaultQrLifetimeLeaseResult::success(lease, lifetime),
        Err(status) => VaultQrLifetimeLeaseResult::failure(status),
    }
}

/// Stateless, network-independent classification; performs no protected retrieval.
/// # Safety
/// `input` must be readable and unchanged for `len` bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_address_classify_candidate(
    input: *const u8,
    len: usize,
) -> VaultAddressClassificationResult {
    catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len == 0 {
            return VaultAddressClassificationResult::failure(VaultNativeStatus::InvalidInput);
        }
        if len > MAX_ADDRESS_RECOGNITION_BYTES {
            return VaultAddressClassificationResult::failure(VaultNativeStatus::ResourceLimit);
        }
        // SAFETY: Native camera caller supplies the bounded immutable candidate.
        let input = unsafe { std::slice::from_raw_parts(input, len) };
        let Ok(address) = std::str::from_utf8(input) else {
            return VaultAddressClassificationResult::failure(VaultNativeStatus::InvalidInput);
        };
        match recognize_address(address) {
            Ok(value) => VaultAddressClassificationResult::completed(value),
            Err(error) => VaultAddressClassificationResult::failure(map_check_error(error)),
        }
    }))
    .unwrap_or_else(|_| VaultAddressClassificationResult::failure(VaultNativeStatus::Internal))
}

/// Uses the process viewing identity for the frozen camera candidate.
/// Verification runs outside the owner mutex; cancellation suppresses late output.
/// # Safety
/// `address` must remain readable and unchanged for `address_len` bytes during
/// the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_custody_verify_address(
    handle: VaultNativeToken,
    address: *const u8,
    address_len: usize,
) -> VaultAddressVerificationResult {
    let _network_entry = crate::network_api::entry();
    let mut admitted = false;
    let result = catch_unwind(AssertUnwindSafe(|| {
        if address_len > MAX_SCANNED_ADDRESS_BYTES {
            return Err(VaultNativeStatus::ResourceLimit);
        }
        if address.is_null() || address_len == 0 {
            return Err(VaultNativeStatus::InvalidInput);
        }
        // SAFETY: The native caller owns both immutable borrowed input regions.
        let address = candidate(unsafe { std::slice::from_raw_parts(address, address_len) })?;
        let unified_selection = native_api::with_owner(|owner| {
            owner.address_claim(handle, Instant::now())?;
            owner.address_unified_selection(handle)
        })??;
        admitted = true;
        if let Some(selection) = unified_selection {
            let result = compute(
                selection.identity.signing_account().account_context(),
                address,
                |_| unified_scan_api::address_compute_is_current(&selection, handle),
            );
            unified_scan_api::with_address_publication_fence(&selection, |owner, current| {
                owner.address_publish(handle, result, current, Instant::now())
            })?
        } else {
            let viewing = viewing_api::snapshot()?;
            let result = compute(
                viewing.identity.signing_account().account_context(),
                address,
                |_| viewing_api::address_compute_is_current(&viewing, handle),
            );
            viewing_api::with_address_publication_fence(viewing.generation, |owner, current| {
                owner.address_publish(handle, result, current, Instant::now())
            })?
        }
    }))
    .unwrap_or(Err(VaultNativeStatus::Internal));
    match result {
        Ok(result) => result,
        Err(status) => {
            if admitted {
                let _ = vault_native_cancel_handle(handle);
            }
            VaultAddressVerificationResult::failure(status)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use vault_core::native_vault::{PAYLOAD_BYTES, VaultDraft, WORD_COUNT};

    fn compute_payload(
        payload: &[u8],
        address: &str,
    ) -> Result<VaultAddressVerificationResult, VaultNativeStatus> {
        let identity = vault_api::selected_material(payload)?
            .into_process_viewing_identity()
            .map_err(|_| VaultNativeStatus::Internal)?;
        compute(
            identity.signing_account().account_context(),
            address,
            |_| true,
        )
    }

    fn payload() -> Zeroizing<[u8; PAYLOAD_BYTES]> {
        let mut words = Zeroizing::new([0u16; WORD_COUNT]);
        words[23] = 102;
        let draft = VaultDraft::restore_for_network(words.as_slice(), selected_network()).unwrap();
        let answers = Zeroizing::new(draft.confirmation_positions().map(|i| words[i as usize]));
        draft
            .confirm(answers.as_slice())
            .unwrap()
            .protected_payload()
            .unwrap()
    }

    fn vectors() -> serde_json::Value {
        serde_json::from_slice(include_bytes!(
            "../../../fixtures/native-vault/receive-addresses.json"
        ))
        .unwrap()
    }

    fn address() -> String {
        vectors()["cases"][0]["address"]
            .as_str()
            .unwrap()
            .to_owned()
    }

    fn synthetic_completed() -> VaultAddressVerificationResult {
        compute_payload(payload().as_slice(), &address()).unwrap()
    }

    #[test]
    fn actual_protected_vault_distinguishes_rotation_internal_and_other_account() {
        let _process_owner = crate::global_c_abi_test_guard();
        let payload = payload();
        if selected_network() == NetworkId::Mainnet {
            let own = vault_core::derive_orchard_only_address(
                NetworkId::Mainnet,
                &vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
                [0; 11],
            )
            .unwrap();
            candidate(own.as_bytes()).unwrap();
            assert_eq!(
                compute_payload(payload.as_slice(), &own).unwrap().verdict,
                1
            );
            let other =
                vault_core::derive_orchard_only_address(NetworkId::Mainnet, &[1; 64], [0; 11])
                    .unwrap();
            candidate(other.as_bytes()).unwrap();
            assert_eq!(
                compute_payload(payload.as_slice(), &other).unwrap().verdict,
                4
            );
            return;
        }
        for case in vectors()["cases"].as_array().unwrap() {
            let now = Instant::now();
            let mut owner = SessionOwner::default();
            let token = owner
                .address_begin(
                    now,
                    qr_lifetime::QrLifetime::capture(SESSION_TIMEOUT).unwrap(),
                )
                .unwrap();
            let address = case["address"].as_str().unwrap();
            candidate(address.as_bytes()).unwrap();
            owner.address_claim(token, now).unwrap();
            let result = owner
                .address_commit(token, compute_payload(payload.as_slice(), address), now)
                .unwrap();
            assert_eq!(result.status, VaultNativeStatus::Ok);
            assert_eq!(
                result.verdict,
                match case["ownership"].as_str().unwrap() {
                    "external" => 1,
                    "internal" => 2,
                    "not_owned" => 4,
                    _ => unreachable!(),
                }
            );
            assert_eq!(
                &result.original_address[..result.address_len as usize],
                address.as_bytes()
            );
            assert!(
                result.original_address[result.address_len as usize..]
                    .iter()
                    .all(|byte| *byte == 0)
            );
            assert_eq!(
                owner.address_claim(token, now),
                Err(VaultNativeStatus::Pending)
            );
            assert_eq!(owner.active_handle(), Some(token.bytes));
            owner.cancel_handle(token.bytes, now).unwrap();
        }
    }

    fn network_payload(network: NetworkId) -> Zeroizing<[u8; PAYLOAD_BYTES]> {
        let mut words = Zeroizing::new([0u16; WORD_COUNT]);
        words[23] = 102;
        let draft = VaultDraft::restore_for_network(words.as_slice(), network).unwrap();
        let answers = Zeroizing::new(draft.confirmation_positions().map(|i| words[i as usize]));
        draft
            .confirm(answers.as_slice())
            .unwrap()
            .protected_payload()
            .unwrap()
    }

    #[test]
    fn foreign_network_address_is_a_domain_verdict_without_ownership_derivation() {
        let _process_owner = crate::global_c_abi_test_guard();
        // Published BIP39 entropy-zero seed with an empty passphrase.
        let seed: [u8; 64] = [
            0x40, 0x8b, 0x28, 0x5c, 0x12, 0x38, 0x36, 0x00, 0x4f, 0x4b, 0x88, 0x42, 0xc8, 0x93,
            0x24, 0xc1, 0xf0, 0x13, 0x82, 0x45, 0x0c, 0x0d, 0x43, 0x9a, 0xf3, 0x45, 0xba, 0x7f,
            0xc4, 0x9a, 0xcf, 0x70, 0x54, 0x89, 0xc6, 0xfc, 0x77, 0xdb, 0xd4, 0xe3, 0xdc, 0x1d,
            0xd8, 0xcc, 0x6b, 0xc9, 0xf0, 0x43, 0xdb, 0x8a, 0xda, 0x1e, 0x24, 0x3c, 0x4a, 0x0e,
            0xaf, 0xb2, 0x90, 0xd3, 0x99, 0x48, 0x08, 0x40,
        ];
        let address =
            vault_core::derive_orchard_only_address(selected_network(), &seed, [0; 11]).unwrap();
        candidate(address.as_bytes()).unwrap();
        let own = network_payload(NetworkId::Mainnet);
        let result = compute_payload(own.as_slice(), &address).unwrap();
        assert_eq!(result.verdict, 1);

        let foreign_network = match selected_network() {
            NetworkId::Mainnet => NetworkId::Testnet,
            NetworkId::Testnet => NetworkId::Mainnet,
        };
        let foreign_address =
            vault_core::derive_orchard_only_address(foreign_network, &seed, [0; 11]).unwrap();
        let result = compute_payload(own.as_slice(), &foreign_address).unwrap();
        assert_eq!(result.status, VaultNativeStatus::Ok);
        assert_eq!(result.verdict, 9);
        assert_eq!(result.search_limit, 0);
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let token = owner
            .address_begin(
                now,
                qr_lifetime::QrLifetime::capture(SESSION_TIMEOUT).unwrap(),
            )
            .unwrap();
        owner.address_claim(token, now).unwrap();
        let result = owner
            .address_commit(
                token,
                compute_payload(own.as_slice(), &foreign_address),
                now,
            )
            .unwrap();
        assert_eq!(result.verdict, 9);
        assert!(matches!(owner.state, SessionState::Address(_)));
    }

    #[test]
    fn candidate_preflight_rejects_uri_case_whitespace_nonutf8_and_bounds() {
        let address = address();
        let inputs = vec![
            Vec::new(),
            vec![b'a'; MAX_SCANNED_ADDRESS_BYTES],
            vec![255],
            format!("zcash:{address}").into_bytes(),
            format!(" {address}").into_bytes(),
            format!("{address}\n").into_bytes(),
            address.to_uppercase().into_bytes(),
        ];
        for input in inputs {
            assert_eq!(candidate(&input), Err(VaultNativeStatus::InvalidInput));
        }
        assert_eq!(
            candidate(&vec![b'a'; MAX_SCANNED_ADDRESS_BYTES + 1]),
            Err(VaultNativeStatus::ResourceLimit)
        );
    }

    #[test]
    fn address_verification_reports_over_limit_before_claiming_owner() {
        let _guard = crate::global_c_abi_test_guard();
        let begun = vault_address_scan_begin();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        let address = vec![b'a'; MAX_SCANNED_ADDRESS_BYTES + 1];
        // SAFETY: The test-owned bytes remain readable for this call.
        let result =
            unsafe { vault_custody_verify_address(begun.lease, address.as_ptr(), address.len()) };
        assert_eq!(result.status, VaultNativeStatus::ResourceLimit);
        assert_eq!(
            crate::vault_native_cancel_handle(begun.lease),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn wrong_handle_and_duplicate_claim_preserve_the_current_address_owner() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let token = owner
            .address_begin(
                now,
                qr_lifetime::QrLifetime::capture(SESSION_TIMEOUT).unwrap(),
            )
            .unwrap();
        assert_eq!(
            owner.address_claim(VaultNativeToken { bytes: [0; 32] }, now),
            Err(VaultNativeStatus::InvalidHandle)
        );
        owner.address_claim(token, now).unwrap();
        assert_eq!(
            owner.address_claim(token, now),
            Err(VaultNativeStatus::Pending)
        );
        assert!(
            matches!(&owner.state, SessionState::Address(current) if current.stage == AddressStage::Verifying)
        );
        assert_eq!(owner.active_handle(), Some(token.bytes));
    }

    #[test]
    fn address_lifetime_never_renews_on_claim_or_completion() {
        for at_claim in [true, false] {
            let now = Instant::now();
            let mut owner = SessionOwner::default();
            let token = owner
                .address_begin(
                    now,
                    qr_lifetime::QrLifetime::timed_for_test(now + SESSION_TIMEOUT),
                )
                .unwrap();
            if at_claim {
                assert_eq!(
                    owner.address_claim(token, now + SESSION_TIMEOUT),
                    Err(VaultNativeStatus::Expired)
                );
            } else {
                owner
                    .address_claim(token, now + SESSION_TIMEOUT - Duration::from_millis(1))
                    .unwrap();
                assert_eq!(
                    owner
                        .address_commit(token, Ok(synthetic_completed()), now + SESSION_TIMEOUT)
                        .err(),
                    Some(VaultNativeStatus::Expired)
                );
            }
            assert!(matches!(owner.state, SessionState::Idle));
        }
    }

    #[test]
    fn cancelled_derivation_cannot_publish_or_clear_a_replacement() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let old = owner
            .address_begin(
                now,
                qr_lifetime::QrLifetime::capture(SESSION_TIMEOUT).unwrap(),
            )
            .unwrap();
        owner.address_claim(old, now).unwrap();
        let computed = compute_payload(payload().as_slice(), &address());
        owner.cancel_handle(old.bytes, now).unwrap();
        let replacement = owner
            .address_begin(
                now,
                qr_lifetime::QrLifetime::capture(SESSION_TIMEOUT).unwrap(),
            )
            .unwrap();
        assert_ne!(old.bytes, replacement.bytes);
        assert_eq!(
            owner.address_commit(old, computed, now).err(),
            Some(VaultNativeStatus::InvalidHandle)
        );
        assert_eq!(owner.active_handle(), Some(replacement.bytes));
        assert!(owner.cancel_handle(old.bytes, now).is_err());
        assert_eq!(owner.active_handle(), Some(replacement.bytes));
    }

    #[test]
    fn cooperative_cancellation_reports_stale_without_clearing_a_replacement() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let stale = owner
            .address_begin(
                now,
                qr_lifetime::QrLifetime::capture(SESSION_TIMEOUT).unwrap(),
            )
            .unwrap();
        owner.address_claim(stale, now).unwrap();
        owner.cancel_handle(stale.bytes, now).unwrap();
        let replacement = owner
            .address_begin(
                now,
                qr_lifetime::QrLifetime::capture(SESSION_TIMEOUT).unwrap(),
            )
            .unwrap();

        assert_eq!(
            owner
                .address_publish(stale, Err(VaultNativeStatus::ViewingStale), true, now,)
                .err(),
            Some(VaultNativeStatus::ViewingStale)
        );
        assert_eq!(owner.active_handle(), Some(replacement.bytes));
    }

    #[test]
    fn corrupted_protected_payload_is_terminal_and_failure_shape_is_zero() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let token = owner
            .address_begin(
                now,
                qr_lifetime::QrLifetime::capture(SESSION_TIMEOUT).unwrap(),
            )
            .unwrap();
        owner.address_claim(token, now).unwrap();
        let mut bytes = payload();
        bytes[48] ^= 1;
        assert_eq!(
            owner
                .address_commit(token, compute_payload(bytes.as_slice(), &address()), now)
                .err(),
            Some(VaultNativeStatus::InvalidInput)
        );
        assert!(matches!(owner.state, SessionState::Idle));
        let result = VaultAddressVerificationResult::failure(VaultNativeStatus::InvalidInput);
        assert_eq!(result.verdict, 0);
        assert_eq!(result.address_len, 0);
        assert!(result.original_address.iter().all(|byte| *byte == 0));
        assert_eq!(std::mem::size_of::<VaultAddressVerificationResult>(), 556);
        assert_eq!(std::mem::align_of::<VaultAddressVerificationResult>(), 4);
        assert_eq!(
            std::mem::offset_of!(VaultAddressVerificationResult, original_address),
            44
        );
    }

    #[test]
    fn address_owner_cannot_be_reviewed_or_replaced_by_generic_request_scan() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let token = owner
            .address_begin(
                now,
                qr_lifetime::QrLifetime::capture(SESSION_TIMEOUT).unwrap(),
            )
            .unwrap();
        let account = hex::encode(include_bytes!(
            "../../../fixtures/native-vault/account-export.cbor"
        ));
        assert!(matches!(
            owner.scan_public_fixture(&account, now),
            Err(StableError::SessionPending)
        ));
        assert!(matches!(
            owner.review(&hex::encode(token.bytes), now),
            Err(StableError::InvalidHandle)
        ));
        assert_eq!(
            owner
                .address_begin(
                    now,
                    qr_lifetime::QrLifetime::capture(SESSION_TIMEOUT).unwrap()
                )
                .err(),
            Some(VaultNativeStatus::Pending)
        );
        assert_eq!(owner.active_handle(), Some(token.bytes));
    }

    #[test]
    fn failed_result_packaging_cancels_only_a_successfully_completed_address() {
        for completed in [false, true] {
            let handle = VaultNativeToken { bytes: [7; 32] };
            let result = if completed {
                synthetic_completed()
            } else {
                VaultAddressVerificationResult::failure(VaultNativeStatus::InvalidHandle)
            };
            let mut cancelled = false;
            let delivered: Result<(), _> = deliver_address_result(
                result,
                handle,
                |_, bytes| {
                    assert_eq!(bytes.len(), 552);
                    Err(VaultNativeStatus::Internal)
                },
                |exact| {
                    assert_eq!(exact.bytes, handle.bytes);
                    cancelled = true;
                    VaultNativeStatus::Ok
                },
            );
            assert_eq!(delivered, Err(VaultNativeStatus::Internal));
            assert_eq!(cancelled, completed);
        }
    }

    #[test]
    fn failed_result_packaging_reports_uncertain_or_panicking_cleanup() {
        for cleaned in [
            VaultNativeStatus::Ok,
            VaultNativeStatus::Expired,
            VaultNativeStatus::InvalidHandle,
            VaultNativeStatus::Internal,
            VaultNativeStatus::Pending,
        ] {
            let delivered: Result<(), _> = deliver_address_result(
                synthetic_completed(),
                VaultNativeToken { bytes: [7; 32] },
                |_, _| Err(VaultNativeStatus::Unavailable),
                |_| cleaned,
            );
            assert_eq!(
                delivered,
                Err(
                    if matches!(
                        cleaned,
                        VaultNativeStatus::Ok
                            | VaultNativeStatus::Expired
                            | VaultNativeStatus::InvalidHandle
                    ) {
                        VaultNativeStatus::Unavailable
                    } else {
                        VaultNativeStatus::Internal
                    }
                )
            );
        }
        let delivered: Result<(), _> = deliver_address_result(
            synthetic_completed(),
            VaultNativeToken { bytes: [7; 32] },
            |_, _| Err(VaultNativeStatus::Unavailable),
            |_| panic!("synthetic cleanup failure"),
        );
        assert_eq!(delivered, Err(VaultNativeStatus::Internal));
    }

    #[test]
    fn failed_result_packaging_preserves_a_replacement_owner() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let stale = owner
            .address_begin(
                now,
                qr_lifetime::QrLifetime::capture(SESSION_TIMEOUT).unwrap(),
            )
            .unwrap();
        owner.cancel_handle(stale.bytes, now).unwrap();
        let replacement = owner
            .address_begin(
                now,
                qr_lifetime::QrLifetime::capture(SESSION_TIMEOUT).unwrap(),
            )
            .unwrap();
        let delivered: Result<(), _> = deliver_address_result(
            synthetic_completed(),
            stale,
            |_, _| Err(VaultNativeStatus::Unavailable),
            |exact| {
                owner
                    .cancel_handle(exact.bytes, now)
                    .map(|_| VaultNativeStatus::Ok)
                    .unwrap_or_else(|error| match error {
                        StableError::InvalidHandle => VaultNativeStatus::InvalidHandle,
                        StableError::SessionExpired => VaultNativeStatus::Expired,
                        _ => VaultNativeStatus::Internal,
                    })
            },
        );
        assert_eq!(delivered, Err(VaultNativeStatus::Unavailable));
        assert_eq!(owner.active_handle(), Some(replacement.bytes));
    }
}

#[cfg(test)]
mod atomic_contract_tests {
    use super::*;

    #[test]
    fn address_classifier_and_verifier_have_the_atomic_fixed_layouts() {
        assert_eq!(std::mem::size_of::<VaultAddressClassificationResult>(), 20);
        assert_eq!(std::mem::align_of::<VaultAddressClassificationResult>(), 4);
        assert_eq!(std::mem::size_of::<VaultAddressVerificationResult>(), 556);
        assert_eq!(std::mem::align_of::<VaultAddressVerificationResult>(), 4);
        assert_eq!(
            std::mem::offset_of!(VaultAddressVerificationResult, original_address),
            44
        );
    }

    #[test]
    fn operational_failure_zeroes_every_non_status_byte() {
        let result = VaultAddressVerificationResult::failure(VaultNativeStatus::ViewingStale);
        let bytes = unsafe {
            std::slice::from_raw_parts(
                (&result as *const VaultAddressVerificationResult).cast::<u8>(),
                std::mem::size_of::<VaultAddressVerificationResult>(),
            )
        };
        assert_eq!(
            &bytes[..4],
            &(VaultNativeStatus::ViewingStale as u32).to_ne_bytes()
        );
        assert!(bytes[4..].iter().all(|byte| *byte == 0));
    }

    #[test]
    fn classifier_preserves_valid_wrong_network_metadata_and_size_guidance() {
        let mainnet = vault_core::derive_orchard_only_address(
            NetworkId::Mainnet,
            &vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
            [0; 11],
        )
        .unwrap();
        let classified =
            unsafe { vault_address_classify_candidate(mainnet.as_ptr(), mainnet.len()) };
        assert_eq!(classified.status, VaultNativeStatus::Ok);
        assert_eq!(classified.category, 1);
        assert_eq!(classified.detected_network, 1);
        assert_eq!(classified.address_kind, 1);
        assert_eq!(classified.receiver_mask, 1);

        let oversized = vec![b'a'; vault_core::address_check::MAX_ADDRESS_RECOGNITION_BYTES + 1];
        let rejected =
            unsafe { vault_address_classify_candidate(oversized.as_ptr(), oversized.len()) };
        assert_eq!(rejected.status, VaultNativeStatus::ResourceLimit);
        assert_eq!(rejected.category, 0);
        assert_eq!(rejected.detected_network, 0);
        assert_eq!(rejected.address_kind, 0);
        assert_eq!(rejected.receiver_mask, 0);
    }
}
