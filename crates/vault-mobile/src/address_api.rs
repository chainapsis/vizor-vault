//! Native-only, one-use verification of a scanned receiving address.

use super::*;
use vault_core::{AddressScope, Error as CoreError, MAX_RECEIVE_ADDRESS_BYTES};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum AddressStage {
    Scanning,
    Verifying,
    Verified,
}

pub(super) struct AddressSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) lifetime: qr_lifetime::QrLifetime,
    stage: AddressStage,
    unified_selection: Option<unified_scan_api::UnifiedSelection>,
}

impl Drop for AddressSession {
    fn drop(&mut self) {
        self.handle.zeroize();
    }
}

/// All failure fields are zero. Ownership is 1 external, 2 internal, 3 not owned.
/// Canonical address bytes are private wallet data, never a spending capability.
#[repr(C)]
pub struct VaultAddressVerificationResult {
    pub status: VaultNativeStatus,
    pub ownership: u32,
    pub address_len: u32,
    pub canonical_address: [u8; MAX_RECEIVE_ADDRESS_BYTES],
}

impl Drop for VaultAddressVerificationResult {
    fn drop(&mut self) {
        self.canonical_address.zeroize();
        self.address_len = 0;
        self.ownership = 0;
    }
}

impl VaultAddressVerificationResult {
    pub(super) fn failure(status: VaultNativeStatus) -> Self {
        Self {
            status,
            ownership: 0,
            address_len: 0,
            canonical_address: [0; MAX_RECEIVE_ADDRESS_BYTES],
        }
    }
    fn completed(ownership: u32, address: &str) -> Self {
        let mut result = Self::failure(VaultNativeStatus::Ok);
        result.ownership = ownership;
        result.address_len = address.len() as u32;
        result.canonical_address[..address.len()].copy_from_slice(address.as_bytes());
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
    let mut packet = Zeroizing::new([0u8; 136]);
    packet[..4].copy_from_slice(&result.ownership.to_be_bytes());
    packet[4..8].copy_from_slice(&result.address_len.to_be_bytes());
    packet[8..].copy_from_slice(&result.canonical_address);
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
        if !matches!(self.state, SessionState::Idle) || vault_api::has_draft(now) {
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
    if input.is_empty() || input.len() > MAX_RECEIVE_ADDRESS_BYTES {
        return Err(VaultNativeStatus::InvalidInput);
    }
    let address = std::str::from_utf8(input).map_err(|_| VaultNativeStatus::InvalidInput)?;
    vault_core::validate_orchard_only_address_format(selected_network(), address)
        .map_err(|_| VaultNativeStatus::InvalidInput)?;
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

fn compute(
    account: &AccountContext,
    address: &str,
) -> Result<VaultAddressVerificationResult, VaultNativeStatus> {
    match account.verify_orchard_only_address(address) {
        Ok(mut owned) => {
            let ownership = match owned.scope {
                AddressScope::External => 1,
                AddressScope::Internal => 2,
            };
            let result = VaultAddressVerificationResult::completed(ownership, &owned.address);
            owned.address.zeroize();
            owned.diversifier_index.zeroize();
            Ok(result)
        }
        Err(CoreError::AddressNotOwned) => {
            Ok(VaultAddressVerificationResult::completed(3, address))
        }
        Err(CoreError::InvalidAddress | CoreError::UnsupportedReceiverSet) => {
            Err(VaultNativeStatus::InvalidInput)
        }
        Err(_) => Err(VaultNativeStatus::Internal),
    }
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

/// Stateless canonical/profile validation; performs no protected retrieval.
/// # Safety
/// `input` must be readable and unchanged for `len` bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_address_validate_candidate(
    input: *const u8,
    len: usize,
) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len == 0 || len > MAX_RECEIVE_ADDRESS_BYTES {
            return VaultNativeStatus::InvalidInput;
        }
        // SAFETY: Native camera caller supplies the bounded immutable candidate.
        candidate(unsafe { std::slice::from_raw_parts(input, len) })
            .map(|_| VaultNativeStatus::Ok)
            .unwrap_or_else(|status| status)
    }))
    .unwrap_or(VaultNativeStatus::Internal)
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
        if address.is_null() || address_len == 0 || address_len > MAX_RECEIVE_ADDRESS_BYTES {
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
            let result = compute(selection.identity.legacy_account(), address);
            unified_scan_api::with_address_publication_fence(&selection, |owner, current| {
                if !current {
                    let _ = owner.cancel_handle(handle.bytes, Instant::now());
                    return Err(VaultNativeStatus::ViewingStale);
                }
                owner.address_commit(handle, result, Instant::now())
            })?
        } else {
            let viewing = viewing_api::snapshot()?;
            let result = compute(viewing.identity.legacy_account(), address);
            viewing_api::with_address_publication_fence(viewing.generation, |owner, current| {
                if !current {
                    let _ = owner.cancel_handle(handle.bytes, Instant::now());
                    return Err(VaultNativeStatus::ViewingStale);
                }
                owner.address_commit(handle, result, Instant::now())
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
        compute(identity.legacy_account(), address)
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

    #[test]
    fn actual_protected_vault_distinguishes_rotation_internal_and_other_account() {
        let payload = payload();
        if selected_network() == NetworkId::Mainnet {
            for case in vectors()["cases"].as_array().unwrap() {
                assert_eq!(
                    candidate(case["address"].as_str().unwrap().as_bytes()),
                    Err(VaultNativeStatus::InvalidInput),
                );
            }
            let own = vault_core::derive_orchard_only_address(
                NetworkId::Mainnet,
                &vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
                [0; 11],
            )
            .unwrap();
            candidate(own.as_bytes()).unwrap();
            assert_eq!(
                compute_payload(payload.as_slice(), &own).unwrap().ownership,
                1
            );
            let other =
                vault_core::derive_orchard_only_address(NetworkId::Mainnet, &[1; 64], [0; 11])
                    .unwrap();
            candidate(other.as_bytes()).unwrap();
            assert_eq!(
                compute_payload(payload.as_slice(), &other)
                    .unwrap()
                    .ownership,
                3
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
    fn foreign_network_record_is_rejected_before_ownership_derivation() {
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
        assert_eq!(result.ownership, 1);

        let (foreign, expected) = match selected_network() {
            NetworkId::Mainnet => (NetworkId::Testnet, VaultNativeStatus::InvalidInput),
            NetworkId::Testnet => (NetworkId::Mainnet, VaultNativeStatus::InvalidInput),
        };
        let foreign = network_payload(foreign);
        assert_eq!(
            compute_payload(foreign.as_slice(), &address).err(),
            Some(expected)
        );
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let token = owner
            .address_begin(
                now,
                qr_lifetime::QrLifetime::capture(SESSION_TIMEOUT).unwrap(),
            )
            .unwrap();
        owner.address_claim(token, now).unwrap();
        assert_eq!(
            owner
                .address_commit(token, compute_payload(foreign.as_slice(), &address), now)
                .err(),
            Some(expected)
        );
        assert!(matches!(owner.state, SessionState::Idle));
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
            // The frozen "invalid_address" case is a valid mainnet address, i.e.
            // another network's address only for a testnet build.
            let other_network = case["expected_error"] == "invalid_address";
            if case["expected_error"] != "address_not_owned"
                && !(other_network && selected_network() == NetworkId::Mainnet)
            {
                inputs.push(case["address"].as_str().unwrap().as_bytes().to_vec());
            }
        }
        if selected_network() == NetworkId::Mainnet {
            // The equivalent other-network input: the vault's own testnet address.
            inputs.push(address.as_bytes().to_vec());
        }
        for input in inputs {
            assert_eq!(candidate(&input), Err(VaultNativeStatus::InvalidInput));
        }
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
                        .address_commit(
                            token,
                            Ok(VaultAddressVerificationResult::completed(1, &address())),
                            now + SESSION_TIMEOUT
                        )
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
        assert_eq!(result.ownership, 0);
        assert_eq!(result.address_len, 0);
        assert!(result.canonical_address.iter().all(|byte| *byte == 0));
        assert_eq!(std::mem::size_of::<VaultAddressVerificationResult>(), 140);
        assert_eq!(std::mem::align_of::<VaultAddressVerificationResult>(), 4);
        assert_eq!(
            std::mem::offset_of!(VaultAddressVerificationResult, canonical_address),
            12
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
            owner.scan_begin(&account, now),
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
                VaultAddressVerificationResult::completed(1, &address())
            } else {
                VaultAddressVerificationResult::failure(VaultNativeStatus::InvalidHandle)
            };
            let mut cancelled = false;
            let delivered: Result<(), _> = deliver_address_result(
                result,
                handle,
                |_, bytes| {
                    assert_eq!(bytes.len(), 136);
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
                VaultAddressVerificationResult::completed(1, &address()),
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
            VaultAddressVerificationResult::completed(1, &address()),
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
            VaultAddressVerificationResult::completed(1, &address()),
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
