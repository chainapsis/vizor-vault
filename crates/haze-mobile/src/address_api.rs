//! Native-only, one-use verification of a scanned receiving address.

use super::*;
use haze_core::{
    AddressScope, MAX_RECEIVE_ADDRESS_BYTES,
    native_vault::{PAYLOAD_BYTES, VaultAddressError, VaultMaterial},
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum AddressStage {
    Scanning,
    Verifying,
    Verified,
}

pub(super) struct AddressSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) opened_at: Instant,
    stage: AddressStage,
}

impl Drop for AddressSession {
    fn drop(&mut self) {
        self.handle.zeroize();
    }
}

/// All failure fields are zero. Ownership is 1 external, 2 internal, 3 not owned.
/// Canonical address bytes are private wallet data, never a spending capability.
#[repr(C)]
pub struct HazeAddressVerificationResult {
    pub status: HazeNativeStatus,
    pub ownership: u32,
    pub address_len: u32,
    pub canonical_address: [u8; MAX_RECEIVE_ADDRESS_BYTES],
}

impl Drop for HazeAddressVerificationResult {
    fn drop(&mut self) {
        self.canonical_address.zeroize();
        self.address_len = 0;
        self.ownership = 0;
    }
}

impl HazeAddressVerificationResult {
    pub(super) fn failure(status: HazeNativeStatus) -> Self {
        Self {
            status,
            ownership: 0,
            address_len: 0,
            canonical_address: [0; MAX_RECEIVE_ADDRESS_BYTES],
        }
    }
    fn completed(ownership: u32, address: &str) -> Self {
        let mut result = Self::failure(HazeNativeStatus::Ok);
        result.ownership = ownership;
        result.address_len = address.len() as u32;
        result.canonical_address[..address.len()].copy_from_slice(address.as_bytes());
        result
    }
}

#[cfg(any(target_os = "android", test))]
pub(super) fn deliver_address_result<T>(
    result: HazeAddressVerificationResult,
    handle: HazeNativeToken,
    deliver: impl FnOnce(HazeNativeStatus, &[u8]) -> Result<T, HazeNativeStatus>,
    cancel: impl FnOnce(HazeNativeToken) -> HazeNativeStatus,
) -> Result<T, HazeNativeStatus> {
    let mut packet = Zeroizing::new([0u8; 136]);
    packet[..4].copy_from_slice(&result.ownership.to_be_bytes());
    packet[4..8].copy_from_slice(&result.address_len.to_be_bytes());
    packet[8..].copy_from_slice(&result.canonical_address);
    let delivered = catch_unwind(AssertUnwindSafe(|| {
        deliver(result.status, packet.as_slice())
    }))
    .unwrap_or(Err(HazeNativeStatus::Internal));
    if result.status == HazeNativeStatus::Ok && delivered.is_err() {
        let cleaned =
            catch_unwind(AssertUnwindSafe(|| cancel(handle))).unwrap_or(HazeNativeStatus::Internal);
        if !matches!(
            cleaned,
            HazeNativeStatus::Ok | HazeNativeStatus::Expired | HazeNativeStatus::InvalidHandle
        ) {
            return Err(HazeNativeStatus::Internal);
        }
    }
    delivered
}

impl SessionOwner {
    fn address_begin(&mut self, now: Instant) -> Result<HazeNativeToken, HazeNativeStatus> {
        self.clear_expired(now);
        if !matches!(self.state, SessionState::Idle) || vault_api::has_draft(now) {
            return Err(HazeNativeStatus::Pending);
        }
        let handle = random_handle().map_err(|_| HazeNativeStatus::Unavailable)?;
        self.state = SessionState::Address(AddressSession {
            handle,
            opened_at: now,
            stage: AddressStage::Scanning,
        });
        Ok(HazeNativeToken { bytes: handle })
    }

    fn address_claim(
        &mut self,
        handle: HazeNativeToken,
        now: Instant,
    ) -> Result<(), HazeNativeStatus> {
        if self.is_expired(now) {
            self.state = SessionState::Idle;
            return Err(HazeNativeStatus::Expired);
        }
        let SessionState::Address(current) = &mut self.state else {
            return Err(HazeNativeStatus::InvalidHandle);
        };
        if current.handle != handle.bytes {
            return Err(HazeNativeStatus::InvalidHandle);
        }
        if current.stage != AddressStage::Scanning {
            return Err(HazeNativeStatus::Pending);
        }
        current.stage = AddressStage::Verifying;
        Ok(())
    }

    fn address_commit(
        &mut self,
        handle: HazeNativeToken,
        computed: Result<HazeAddressVerificationResult, HazeNativeStatus>,
        now: Instant,
    ) -> Result<HazeAddressVerificationResult, HazeNativeStatus> {
        if self.is_expired(now) {
            self.state = SessionState::Idle;
            return Err(HazeNativeStatus::Expired);
        }
        let SessionState::Address(current) = &mut self.state else {
            return Err(HazeNativeStatus::InvalidHandle);
        };
        if current.handle != handle.bytes || current.stage != AddressStage::Verifying {
            return Err(HazeNativeStatus::InvalidHandle);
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
}

fn candidate(input: &[u8]) -> Result<&str, HazeNativeStatus> {
    if input.is_empty() || input.len() > MAX_RECEIVE_ADDRESS_BYTES {
        return Err(HazeNativeStatus::InvalidInput);
    }
    let address = std::str::from_utf8(input).map_err(|_| HazeNativeStatus::InvalidInput)?;
    haze_core::validate_orchard_only_address_format(NetworkId::Testnet, address)
        .map_err(|_| HazeNativeStatus::InvalidInput)?;
    Ok(address)
}

fn compute(
    payload: &[u8],
    address: &str,
) -> Result<HazeAddressVerificationResult, HazeNativeStatus> {
    let material = VaultMaterial::from_protected_payload(payload)
        .map_err(|_| HazeNativeStatus::InvalidInput)?;
    match material.verify_address(address) {
        Ok(mut owned) => {
            let ownership = match owned.scope {
                AddressScope::External => 1,
                AddressScope::Internal => 2,
            };
            let result = HazeAddressVerificationResult::completed(ownership, &owned.address);
            owned.address.zeroize();
            owned.diversifier_index.zeroize();
            Ok(result)
        }
        Err(VaultAddressError::NotOwned) => {
            Ok(HazeAddressVerificationResult::completed(3, address))
        }
        Err(VaultAddressError::InvalidAddress | VaultAddressError::UnsupportedReceiverSet) => {
            Err(HazeNativeStatus::InvalidInput)
        }
        Err(VaultAddressError::DerivationFailed) => Err(HazeNativeStatus::Internal),
    }
}

/// Reserves the shared owner before camera capture, without retrieving a key.
#[unsafe(no_mangle)]
pub extern "C" fn haze_address_scan_begin() -> HazeVaultScanResult {
    let result =
        catch_unwind(|| native_api::with_owner(|owner| owner.address_begin(Instant::now()))?)
            .unwrap_or(Err(HazeNativeStatus::Internal));
    match result {
        Ok(handle) => HazeVaultScanResult {
            status: HazeNativeStatus::Ok,
            handle,
        },
        Err(status) => HazeVaultScanResult {
            status,
            handle: HazeNativeToken {
                bytes: [0; HANDLE_BYTES],
            },
        },
    }
}

/// Stateless canonical/profile validation; performs no protected retrieval.
/// # Safety
/// `input` must be readable and unchanged for `len` bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn haze_address_validate_candidate(
    input: *const u8,
    len: usize,
) -> HazeNativeStatus {
    catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len == 0 || len > MAX_RECEIVE_ADDRESS_BYTES {
            return HazeNativeStatus::InvalidInput;
        }
        // SAFETY: Native camera caller supplies the bounded immutable candidate.
        candidate(unsafe { std::slice::from_raw_parts(input, len) })
            .map(|_| HazeNativeStatus::Ok)
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(HazeNativeStatus::Internal)
}

/// Requires fresh native protected retrieval for the frozen camera candidate.
/// Derivation runs outside the owner mutex; cancellation suppresses late output.
/// # Safety
/// Both input regions must remain readable and unchanged for their exact lengths
/// during the call. The native caller must clear protected bytes after return.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn haze_vault_verify_address(
    handle: HazeNativeToken,
    payload: *const u8,
    payload_len: usize,
    address: *const u8,
    address_len: usize,
) -> HazeAddressVerificationResult {
    let mut admitted = false;
    let result = catch_unwind(AssertUnwindSafe(|| {
        if payload.is_null()
            || payload_len != PAYLOAD_BYTES
            || address.is_null()
            || address_len == 0
            || address_len > MAX_RECEIVE_ADDRESS_BYTES
        {
            return Err(HazeNativeStatus::InvalidInput);
        }
        // SAFETY: The native caller owns both immutable borrowed input regions.
        let address = candidate(unsafe { std::slice::from_raw_parts(address, address_len) })?;
        native_api::with_owner(|owner| owner.address_claim(handle, Instant::now()))??;
        admitted = true;
        // SAFETY: Exact canonical protected record, borrowed for this call only.
        let result = compute(
            unsafe { std::slice::from_raw_parts(payload, payload_len) },
            address,
        );
        native_api::with_owner(|owner| owner.address_commit(handle, result, Instant::now()))?
    }))
    .unwrap_or(Err(HazeNativeStatus::Internal));
    match result {
        Ok(result) => result,
        Err(status) => {
            if admitted {
                let _ = haze_native_cancel_handle(handle);
            }
            HazeAddressVerificationResult::failure(status)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use haze_core::native_vault::{VaultDraft, WORD_COUNT};

    fn payload() -> Zeroizing<[u8; PAYLOAD_BYTES]> {
        let mut words = Zeroizing::new([0u16; WORD_COUNT]);
        words[23] = 102;
        let draft = VaultDraft::restore(words.as_slice()).unwrap();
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

    #[test]
    fn actual_protected_vault_distinguishes_rotation_internal_and_other_account() {
        let payload = payload();
        for case in vectors()["cases"].as_array().unwrap() {
            let now = Instant::now();
            let mut owner = SessionOwner::default();
            let token = owner.address_begin(now).unwrap();
            let address = case["address"].as_str().unwrap();
            candidate(address.as_bytes()).unwrap();
            owner.address_claim(token, now).unwrap();
            let result = owner
                .address_commit(token, compute(payload.as_slice(), address), now)
                .unwrap();
            assert_eq!(result.status, HazeNativeStatus::Ok);
            assert_eq!(
                result.ownership,
                match case["ownership"].as_str().unwrap() {
                    "external" => 1,
                    "internal" => 2,
                    "not_owned" => 3,
                    _ => unreachable!(),
                }
            );
            assert_eq!(
                &result.canonical_address[..result.address_len as usize],
                address.as_bytes()
            );
            assert!(
                result.canonical_address[result.address_len as usize..]
                    .iter()
                    .all(|byte| *byte == 0)
            );
            assert_eq!(
                owner.address_claim(token, now),
                Err(HazeNativeStatus::Pending)
            );
            assert_eq!(owner.active_handle(), Some(token.bytes));
            owner.cancel_handle(token.bytes, now).unwrap();
        }
    }

    #[test]
    fn candidate_preflight_rejects_uri_case_whitespace_nonutf8_and_bounds() {
        let address = address();
        let mut inputs = vec![
            Vec::new(),
            vec![b'a'; MAX_RECEIVE_ADDRESS_BYTES],
            vec![b'a'; MAX_RECEIVE_ADDRESS_BYTES + 1],
            vec![255],
            format!("zcash:{address}").into_bytes(),
            format!(" {address}").into_bytes(),
            format!("{address}\n").into_bytes(),
            address.to_uppercase().into_bytes(),
        ];
        let original: serde_json::Value =
            serde_json::from_slice(include_bytes!("../../../fixtures/receive-addresses.json"))
                .unwrap();
        for case in original["invalid"].as_array().unwrap() {
            if case["expected_error"] != "address_not_owned" {
                inputs.push(case["address"].as_str().unwrap().as_bytes().to_vec());
            }
        }
        for input in inputs {
            assert_eq!(candidate(&input), Err(HazeNativeStatus::InvalidInput));
        }
    }

    #[test]
    fn wrong_handle_and_duplicate_claim_preserve_the_current_address_owner() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let token = owner.address_begin(now).unwrap();
        assert_eq!(
            owner.address_claim(HazeNativeToken { bytes: [0; 32] }, now),
            Err(HazeNativeStatus::InvalidHandle)
        );
        owner.address_claim(token, now).unwrap();
        assert_eq!(
            owner.address_claim(token, now),
            Err(HazeNativeStatus::Pending)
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
            let token = owner.address_begin(now).unwrap();
            if at_claim {
                assert_eq!(
                    owner.address_claim(token, now + SESSION_TIMEOUT),
                    Err(HazeNativeStatus::Expired)
                );
            } else {
                owner
                    .address_claim(token, now + SESSION_TIMEOUT - Duration::from_millis(1))
                    .unwrap();
                assert_eq!(
                    owner
                        .address_commit(
                            token,
                            Ok(HazeAddressVerificationResult::completed(1, &address())),
                            now + SESSION_TIMEOUT
                        )
                        .err(),
                    Some(HazeNativeStatus::Expired)
                );
            }
            assert!(matches!(owner.state, SessionState::Idle));
        }
    }

    #[test]
    fn cancelled_derivation_cannot_publish_or_clear_a_replacement() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let old = owner.address_begin(now).unwrap();
        owner.address_claim(old, now).unwrap();
        let computed = compute(payload().as_slice(), &address());
        owner.cancel_handle(old.bytes, now).unwrap();
        let replacement = owner.address_begin(now).unwrap();
        assert_ne!(old.bytes, replacement.bytes);
        assert_eq!(
            owner.address_commit(old, computed, now).err(),
            Some(HazeNativeStatus::InvalidHandle)
        );
        assert_eq!(owner.active_handle(), Some(replacement.bytes));
        assert!(owner.cancel_handle(old.bytes, now).is_err());
        assert_eq!(owner.active_handle(), Some(replacement.bytes));
    }

    #[test]
    fn corrupted_protected_payload_is_terminal_and_failure_shape_is_zero() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let token = owner.address_begin(now).unwrap();
        owner.address_claim(token, now).unwrap();
        let mut bytes = payload();
        bytes[48] ^= 1;
        assert_eq!(
            owner
                .address_commit(token, compute(bytes.as_slice(), &address()), now)
                .err(),
            Some(HazeNativeStatus::InvalidInput)
        );
        assert!(matches!(owner.state, SessionState::Idle));
        let result = HazeAddressVerificationResult::failure(HazeNativeStatus::InvalidInput);
        assert_eq!(result.ownership, 0);
        assert_eq!(result.address_len, 0);
        assert!(result.canonical_address.iter().all(|byte| *byte == 0));
        assert_eq!(std::mem::size_of::<HazeAddressVerificationResult>(), 140);
        assert_eq!(std::mem::align_of::<HazeAddressVerificationResult>(), 4);
        assert_eq!(
            std::mem::offset_of!(HazeAddressVerificationResult, canonical_address),
            12
        );
    }

    #[test]
    fn address_owner_cannot_be_reviewed_or_replaced_by_generic_request_scan() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let token = owner.address_begin(now).unwrap();
        let account = hex::encode(include_bytes!(
            "../../../fixtures/native-vault/account-export.cbor"
        ));
        assert!(matches!(
            owner.scan_begin(&account, now),
            Err(StableError::SessionPending)
        ));
        assert!(matches!(
            owner.review(&hex::encode(token.bytes), now),
            Err(StableError::InvalidHandle)
        ));
        assert_eq!(
            owner.address_begin(now).err(),
            Some(HazeNativeStatus::Pending)
        );
        assert_eq!(owner.active_handle(), Some(token.bytes));
    }

    #[test]
    fn failed_result_packaging_cancels_only_a_successfully_completed_address() {
        for completed in [false, true] {
            let handle = HazeNativeToken { bytes: [7; 32] };
            let result = if completed {
                HazeAddressVerificationResult::completed(1, &address())
            } else {
                HazeAddressVerificationResult::failure(HazeNativeStatus::InvalidHandle)
            };
            let mut cancelled = false;
            let delivered: Result<(), _> = deliver_address_result(
                result,
                handle,
                |_, bytes| {
                    assert_eq!(bytes.len(), 136);
                    Err(HazeNativeStatus::Internal)
                },
                |exact| {
                    assert_eq!(exact.bytes, handle.bytes);
                    cancelled = true;
                    HazeNativeStatus::Ok
                },
            );
            assert_eq!(delivered, Err(HazeNativeStatus::Internal));
            assert_eq!(cancelled, completed);
        }
    }

    #[test]
    fn failed_result_packaging_reports_uncertain_or_panicking_cleanup() {
        for cleaned in [
            HazeNativeStatus::Ok,
            HazeNativeStatus::Expired,
            HazeNativeStatus::InvalidHandle,
            HazeNativeStatus::Internal,
            HazeNativeStatus::Pending,
        ] {
            let delivered: Result<(), _> = deliver_address_result(
                HazeAddressVerificationResult::completed(1, &address()),
                HazeNativeToken { bytes: [7; 32] },
                |_, _| Err(HazeNativeStatus::Unavailable),
                |_| cleaned,
            );
            assert_eq!(
                delivered,
                Err(
                    if matches!(
                        cleaned,
                        HazeNativeStatus::Ok
                            | HazeNativeStatus::Expired
                            | HazeNativeStatus::InvalidHandle
                    ) {
                        HazeNativeStatus::Unavailable
                    } else {
                        HazeNativeStatus::Internal
                    }
                )
            );
        }
        let delivered: Result<(), _> = deliver_address_result(
            HazeAddressVerificationResult::completed(1, &address()),
            HazeNativeToken { bytes: [7; 32] },
            |_, _| Err(HazeNativeStatus::Unavailable),
            |_| panic!("synthetic cleanup failure"),
        );
        assert_eq!(delivered, Err(HazeNativeStatus::Internal));
    }

    #[test]
    fn failed_result_packaging_preserves_a_replacement_owner() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let stale = owner.address_begin(now).unwrap();
        owner.cancel_handle(stale.bytes, now).unwrap();
        let replacement = owner.address_begin(now).unwrap();
        let delivered: Result<(), _> = deliver_address_result(
            HazeAddressVerificationResult::completed(1, &address()),
            stale,
            |_, _| Err(HazeNativeStatus::Unavailable),
            |exact| {
                owner
                    .cancel_handle(exact.bytes, now)
                    .map(|_| HazeNativeStatus::Ok)
                    .unwrap_or_else(|error| match error {
                        StableError::InvalidHandle => HazeNativeStatus::InvalidHandle,
                        StableError::SessionExpired => HazeNativeStatus::Expired,
                        _ => HazeNativeStatus::Internal,
                    })
            },
        );
        assert_eq!(delivered, Err(HazeNativeStatus::Unavailable));
        assert_eq!(owner.active_handle(), Some(replacement.bytes));
    }
}
