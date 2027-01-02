//! Native-only, one-use verification of a scanned receiving address.

use super::*;
use vizor_vault_core::address_check::{
    AddressCheckError, AddressRecognition, AddressVerification, MAINNET_HYBRID_ADDRESS_BYTES,
    MAX_ADDRESS_RECOGNITION_BYTES, MAX_SCANNED_ADDRESS_BYTES, TESTNET_HYBRID_ADDRESS_BYTES,
    is_pir_address, recognize_address, verify_address_with_prepared_pq, verify_hybrid_address,
};

pub(super) const MAX_CANDIDATE_BYTES: usize = TESTNET_HYBRID_ADDRESS_BYTES;
// Keep the C layout free of implicit trailing padding, including on failure.
const ADDRESS_STORAGE: usize = MAX_CANDIDATE_BYTES.next_multiple_of(4);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum AddressStage {
    Scanning,
    Verifying,
    Verified,
}

pub(super) struct AddressSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) stage: AddressStage,
    unified_selection: Option<unified_scan_api::UnifiedSelection>,
    /// The accepted address, erased with this session or by the one check.
    candidate: Option<Zeroizing<Vec<u8>>>,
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
    pub sapling_state: u32,
    pub transparent_state: u32,
    pub unsupported_mask: u32,
    pub search_limit: u32,
    /// Which account key owns the Orchard receiver; zero unless it is owned.
    pub orchard_keys: u32,
    pub address_len: u32,
    pub original_address: [u8; ADDRESS_STORAGE],
}

const _: () = {
    assert!(std::mem::size_of::<VaultAddressClassificationResult>() == 20);
    assert!(std::mem::align_of::<VaultAddressClassificationResult>() == 4);
    assert!(std::mem::offset_of!(VaultAddressClassificationResult, status) == 0);
    assert!(std::mem::offset_of!(VaultAddressClassificationResult, category) == 4);
    assert!(std::mem::offset_of!(VaultAddressClassificationResult, detected_network) == 8);
    assert!(std::mem::offset_of!(VaultAddressClassificationResult, address_kind) == 12);
    assert!(std::mem::offset_of!(VaultAddressClassificationResult, receiver_mask) == 16);
    assert!(std::mem::size_of::<VaultAddressVerificationResult>() == 2680);
    assert!(std::mem::align_of::<VaultAddressVerificationResult>() == 4);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, status) == 0);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, verdict) == 4);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, address_kind) == 8);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, active_network) == 12);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, detected_network) == 16);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, receiver_mask) == 20);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, orchard_state) == 24);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, sapling_state) == 28);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, transparent_state) == 32);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, unsupported_mask) == 36);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, search_limit) == 40);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, orchard_keys) == 44);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, address_len) == 48);
    assert!(std::mem::offset_of!(VaultAddressVerificationResult, original_address) == 52);
};

impl Drop for VaultAddressVerificationResult {
    fn drop(&mut self) {
        self.original_address.zeroize();
        self.address_len = 0;
        self.orchard_keys = 0;
        self.search_limit = 0;
        self.unsupported_mask = 0;
        self.transparent_state = 0;
        self.sapling_state = 0;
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
            sapling_state: 0,
            transparent_state: 0,
            unsupported_mask: 0,
            search_limit: 0,
            orchard_keys: 0,
            address_len: 0,
            original_address: [0; ADDRESS_STORAGE],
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
        result.sapling_state = evidence.sapling_state as u32;
        result.transparent_state = evidence.transparent_state as u32;
        result.unsupported_mask = evidence.unsupported_mask;
        result.search_limit = evidence.search_limit;
        result.orchard_keys = evidence.orchard_keys as u32;
        let address = verification.original_address();
        if address.len() > ADDRESS_STORAGE {
            return Self::failure(VaultNativeStatus::ResourceLimit);
        }
        result.address_len = address.len() as u32;
        result.original_address[..address.len()].copy_from_slice(address.as_bytes());
        result
    }
}

#[cfg(any(target_os = "android", test))]
pub(super) fn deliver_address_result<T, H>(
    result: VaultAddressVerificationResult,
    handle: H,
    deliver: impl FnOnce(VaultNativeStatus, &[u8]) -> Result<T, VaultNativeStatus>,
    cancel: impl FnOnce(H) -> VaultNativeStatus,
) -> Result<T, VaultNativeStatus> {
    let mut packet = Zeroizing::new([0u8; 48 + ADDRESS_STORAGE]);
    for (index, value) in [
        result.verdict,
        result.address_kind,
        result.active_network,
        result.detected_network,
        result.receiver_mask,
        result.orchard_state,
        result.sapling_state,
        result.transparent_state,
        result.unsupported_mask,
        result.search_limit,
        result.orchard_keys,
        result.address_len,
    ]
    .into_iter()
    .enumerate()
    {
        packet[index * 4..index * 4 + 4].copy_from_slice(&value.to_be_bytes());
    }
    packet[48..].copy_from_slice(&result.original_address);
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
    pub(super) fn address_begin(
        &mut self,
        now: Instant,
    ) -> Result<VaultNativeToken, VaultNativeStatus> {
        if !self.is_idle() || vault_api::has_draft(now) {
            return Err(VaultNativeStatus::Pending);
        }
        let handle = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
        self.state = SessionState::Address(AddressSession {
            handle: handle.bytes,
            stage: AddressStage::Scanning,
            unified_selection: None,
            candidate: None,
        });
        Ok(handle)
    }

    fn exact_address(
        &mut self,
        handle: &VaultNativeToken,
    ) -> Result<&mut AddressSession, VaultNativeStatus> {
        match &mut self.state {
            SessionState::Address(current) if current.handle == handle.bytes => Ok(current),
            _ => Err(VaultNativeStatus::InvalidHandle),
        }
    }

    /// Keeps the accepted address with the exact scanning session.
    pub(super) fn address_candidate(
        &mut self,
        handle: &VaultNativeToken,
        candidate: Zeroizing<Vec<u8>>,
    ) -> Result<(), VaultNativeStatus> {
        self.exact_address(handle)?.candidate = Some(candidate);
        Ok(())
    }

    pub(super) fn address_take_candidate(
        &mut self,
        handle: &VaultNativeToken,
    ) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
        self.exact_address(handle)?
            .candidate
            .take()
            .ok_or(VaultNativeStatus::InvalidHandle)
    }

    fn address_claim(
        &mut self,
        handle: &VaultNativeToken,
        _now: Instant,
    ) -> Result<(), VaultNativeStatus> {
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
        handle: &VaultNativeToken,
        computed: Result<VaultAddressVerificationResult, VaultNativeStatus>,
        _now: Instant,
    ) -> Result<VaultAddressVerificationResult, VaultNativeStatus> {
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
        handle: &VaultNativeToken,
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
        handle: &VaultNativeToken,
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
    if input.len() <= MAX_ADDRESS_RECOGNITION_BYTES && is_pir_address(input) {
        return Err(VaultNativeStatus::HybridNotSupported);
    }
    if input.len() > MAX_SCANNED_ADDRESS_BYTES
        && !matches!(
            input.len(),
            MAINNET_HYBRID_ADDRESS_BYTES | TESTNET_HYBRID_ADDRESS_BYTES
        )
    {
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

pub(super) fn adopt_unified_ticket_locked(
    viewing: &mut viewing_api::ViewingOwner,
    session: &mut SessionOwner,
    ticket: u64,
    handle: VaultNativeToken,
    candidate: Zeroizing<Vec<u8>>,
) -> Result<VaultNativeToken, VaultNativeStatus> {
    unified_scan_api::validate_ticket_transfer_locked(viewing, session, ticket)?;
    let unified = unified_scan_api::take_ticket_transfer_locked(session, ticket);
    session.state = SessionState::Address(AddressSession {
        handle: handle.bytes,
        stage: AddressStage::Scanning,
        unified_selection: Some(unified.selection),
        candidate: Some(candidate),
    });
    Ok(handle)
}

fn map_check_error(error: AddressCheckError) -> VaultNativeStatus {
    match error {
        AddressCheckError::InvalidInput | AddressCheckError::NotAdmitted => {
            VaultNativeStatus::InvalidInput
        }
        AddressCheckError::HybridNotSupported => VaultNativeStatus::HybridNotSupported,
        AddressCheckError::ResourceLimit => VaultNativeStatus::ResourceLimit,
        AddressCheckError::Unavailable => VaultNativeStatus::Unavailable,
        AddressCheckError::Cancelled => VaultNativeStatus::ViewingStale,
        AddressCheckError::InvalidEvidence => VaultNativeStatus::Internal,
    }
}

fn compute(
    identity: &vizor_vault_store::native_vault::VaultProcessViewingIdentity,
    address: &str,
    current: impl FnMut(vizor_vault_core::address_check::CheckProgress) -> bool,
) -> Result<VaultAddressVerificationResult, VaultNativeStatus> {
    // The selected account already verified field 25 and prepared its switched FVK.
    let account = identity.signing_account().account_context();
    if address.len() > MAX_SCANNED_ADDRESS_BYTES {
        verify_hybrid_address(account, address, current)
    } else {
        verify_address_with_prepared_pq(
            account,
            address,
            identity.prepared_pq_receive_address(),
            current,
        )
    }
    .map(VaultAddressVerificationResult::completed)
    .map_err(map_check_error)
}

/// A bare session without a flow, for tests of the shared owner.
#[cfg(test)]
pub(super) fn address_scan_begin() -> VaultNativeLeaseResult {
    match native_api::with_owner(|owner| owner.address_begin(Instant::now()))
        .and_then(|begun| begun)
    {
        Ok(lease) => VaultNativeLeaseResult::success(lease),
        Err(status) => VaultNativeLeaseResult::failure(status),
    }
}

pub(super) fn classify_bytes(input: &[u8]) -> VaultAddressClassificationResult {
    if input.is_empty() {
        return VaultAddressClassificationResult::failure(VaultNativeStatus::InvalidInput);
    }
    if input.len() > MAX_ADDRESS_RECOGNITION_BYTES {
        return VaultAddressClassificationResult::failure(VaultNativeStatus::ResourceLimit);
    }
    let Ok(address) = std::str::from_utf8(input) else {
        return VaultAddressClassificationResult::failure(VaultNativeStatus::InvalidInput);
    };
    match recognize_address(address) {
        Ok(value) => VaultAddressClassificationResult::completed(value),
        Err(error) => VaultAddressClassificationResult::failure(map_check_error(error)),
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
        classify_bytes(input)
    }))
    .unwrap_or_else(|_| VaultAddressClassificationResult::failure(VaultNativeStatus::Internal))
}

/// Uses the process viewing identity for the frozen camera candidate.
/// Verification runs outside the owner mutex; cancellation suppresses late output.
pub(super) fn verify(handle: &VaultNativeToken, address: &[u8]) -> VaultAddressVerificationResult {
    let _network_entry = crate::network_api::entry();
    let mut admitted = false;
    let result = catch_unwind(AssertUnwindSafe(|| {
        let address = candidate(address)?;
        let _retirement = viewing_api::RetirementOnDrop;
        let unified_selection = native_api::with_owner(|owner| {
            owner.address_claim(handle, Instant::now())?;
            owner.address_unified_selection(handle)
        })??;
        admitted = true;
        if let Some(selection) = unified_selection {
            let result = compute(&selection.identity, address, |_| {
                unified_scan_api::address_compute_is_current(&selection, handle)
            });
            unified_scan_api::with_address_publication_fence(&selection, |owner, current| {
                owner.address_publish(handle, result, current, Instant::now())
            })?
        } else {
            let viewing = viewing_api::snapshot()?;
            let result = compute(&viewing.identity, address, |_| {
                viewing_api::address_compute_is_current(&viewing, handle)
            });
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
                let _ = vault_native_cancel_handle(handle.clone());
            }
            VaultAddressVerificationResult::failure(status)
        }
    }
}

#[cfg(test)]
mod tests;

#[cfg(test)]
mod atomic_contract_tests;
