//! Native-only, one-use adoption of the deployed testnet-encoded record by a
//! mainnet build. The platform owns consent, fresh protected retrieval and the
//! storage commit; this owner only re-encodes and verifies the exact record.

use super::*;
use seal_core::native_vault::{PAYLOAD_BYTES, VaultError, VaultMaterial};
use sha2::{Digest as _, Sha256};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum AdoptionStage {
    Reserved,
    Computing,
    Computed,
    Verified,
}

pub(super) struct AdoptionSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) opened_at: Instant,
    stage: AdoptionStage,
    adopted_sha256: Zeroizing<[u8; 32]>,
}

impl Drop for AdoptionSession {
    fn drop(&mut self) {
        self.handle.zeroize();
    }
}

/// Keyless adoption reservation, distinct from viewing, draft and signing.
#[repr(C)]
pub struct SealAdoptionBeginResult {
    pub status: SealNativeStatus,
    pub handle: SealNativeToken,
}

impl SessionOwner {
    /// The target is always this build's network. Only a mainnet build has
    /// a deployed record to adopt; others fail before reserving anything.
    fn adoption_begin_for(
        &mut self,
        build: NetworkId,
        now: Instant,
    ) -> Result<SealNativeToken, SealNativeStatus> {
        if build != NetworkId::Mainnet {
            return Err(SealNativeStatus::NetworkMismatch);
        }
        self.clear_expired(now);
        if !matches!(self.state, SessionState::Idle) || vault_api::has_draft(now) {
            return Err(SealNativeStatus::Pending);
        }
        let handle = random_handle().map_err(|_| SealNativeStatus::Unavailable)?;
        self.state = SessionState::Adoption(AdoptionSession {
            handle,
            opened_at: now,
            stage: AdoptionStage::Reserved,
            adopted_sha256: Zeroizing::new([0; 32]),
        });
        Ok(SealNativeToken { bytes: handle })
    }

    fn adoption_current(
        &mut self,
        handle: SealNativeToken,
        now: Instant,
    ) -> Result<&mut AdoptionSession, SealNativeStatus> {
        if self.is_expired(now) {
            self.state = SessionState::Idle;
            return Err(SealNativeStatus::Expired);
        }
        let SessionState::Adoption(current) = &mut self.state else {
            return Err(SealNativeStatus::InvalidHandle);
        };
        if current.handle != handle.bytes {
            return Err(SealNativeStatus::InvalidHandle);
        }
        Ok(current)
    }

    fn adoption_claim(
        &mut self,
        handle: SealNativeToken,
        now: Instant,
    ) -> Result<(), SealNativeStatus> {
        let current = self.adoption_current(handle, now)?;
        if current.stage != AdoptionStage::Reserved {
            return Err(SealNativeStatus::Pending);
        }
        current.stage = AdoptionStage::Computing;
        Ok(())
    }

    fn adoption_commit(
        &mut self,
        handle: SealNativeToken,
        computed: Result<Zeroizing<[u8; PAYLOAD_BYTES]>, SealNativeStatus>,
        now: Instant,
    ) -> Result<Zeroizing<[u8; PAYLOAD_BYTES]>, SealNativeStatus> {
        let current = self.adoption_current(handle, now)?;
        if current.stage != AdoptionStage::Computing {
            return Err(SealNativeStatus::InvalidHandle);
        }
        match computed {
            Ok(adopted) => {
                current.adopted_sha256 = Zeroizing::new(Sha256::digest(adopted.as_slice()).into());
                current.stage = AdoptionStage::Computed;
                Ok(adopted)
            }
            Err(status) => {
                self.state = SessionState::Idle;
                Err(status)
            }
        }
    }

    /// Accepts only the exact computed record, read back through a protected
    /// retrieval of the staged item. Any other input consumes the owner.
    fn adoption_verify(
        &mut self,
        handle: SealNativeToken,
        readback: &[u8],
        build: NetworkId,
        now: Instant,
    ) -> Result<(), SealNativeStatus> {
        let current = self.adoption_current(handle, now)?;
        if current.stage != AdoptionStage::Computed {
            return Err(SealNativeStatus::Pending);
        }
        let digest = Zeroizing::new(<[u8; 32]>::from(Sha256::digest(readback)));
        let status = if *digest != *current.adopted_sha256 {
            SealNativeStatus::BindingMismatch
        } else {
            match VaultMaterial::from_protected_payload_for_network(readback, build) {
                Ok(_) => SealNativeStatus::Ok,
                Err(VaultError::NetworkMismatch) => SealNativeStatus::NetworkMismatch,
                Err(_) => SealNativeStatus::InvalidInput,
            }
        };
        if status != SealNativeStatus::Ok {
            self.state = SessionState::Idle;
            return Err(status);
        }
        current.stage = AdoptionStage::Verified;
        Ok(())
    }
}

fn compute(payload: &[u8]) -> Result<Zeroizing<[u8; PAYLOAD_BYTES]>, SealNativeStatus> {
    VaultMaterial::adopt_testnet_record_for_mainnet(payload).map_err(|error| match error {
        VaultError::InvalidPayload => SealNativeStatus::InvalidInput,
        VaultError::NetworkMismatch => SealNativeStatus::NetworkMismatch,
        _ => SealNativeStatus::Internal,
    })
}

/// Reserves the exclusive shared owner for one adoption attempt, without key
/// access. Mainnet builds only; status 11 otherwise, with a zero handle.
#[unsafe(no_mangle)]
pub extern "C" fn seal_vault_adoption_begin() -> SealAdoptionBeginResult {
    let result = catch_unwind(|| {
        native_api::with_owner(|owner| owner.adoption_begin_for(SIGNER_NETWORK, Instant::now()))?
    })
    .unwrap_or(Err(SealNativeStatus::Internal));
    match result {
        Ok(handle) => SealAdoptionBeginResult {
            status: SealNativeStatus::Ok,
            handle,
        },
        Err(status) => SealAdoptionBeginResult {
            status,
            handle: SealNativeToken {
                bytes: [0; HANDLE_BYTES],
            },
        },
    }
}

/// Writes the mainnet-encoded record for the authenticated testnet record to
/// caller-owned native memory. The claim is one-use; computation releases the
/// owner mutex and a late completion cannot publish after cancellation, expiry
/// or replacement. Status 1 corrupt input, 11 not a testnet record.
/// # Safety
/// `output` must be exclusively writable for exactly 80 bytes during this call
/// and must not overlap `payload`. The 80-byte payload must remain readable and
/// unchanged during this call. Native callers erase both on every path.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_vault_adopt_network(
    handle: SealNativeToken,
    payload: *const u8,
    payload_len: usize,
    output: *mut u8,
    output_len: usize,
) -> SealNativeStatus {
    if output.is_null() || output_len != PAYLOAD_BYTES {
        return SealNativeStatus::InvalidInput;
    }
    // SAFETY: The caller supplies the exact nonoverlapping writable output.
    unsafe { std::slice::from_raw_parts_mut(output, output_len) }.zeroize();
    let mut admitted = false;
    let result = catch_unwind(AssertUnwindSafe(|| {
        if payload.is_null() || payload_len != PAYLOAD_BYTES {
            return Err(SealNativeStatus::InvalidInput);
        }
        native_api::with_owner(|owner| owner.adoption_claim(handle, Instant::now()))??;
        admitted = true;
        // SAFETY: The native caller owns the exact immutable protected region.
        let computed = compute(unsafe { std::slice::from_raw_parts(payload, payload_len) });
        native_api::with_owner(|owner| {
            let adopted = owner.adoption_commit(handle, computed, Instant::now())?;
            // Publish only inside the exact commit boundary.
            // SAFETY: Validated caller output; the zeroizing source is separate.
            unsafe { ptr::copy_nonoverlapping(adopted.as_ptr(), output, PAYLOAD_BYTES) };
            Ok(())
        })?
    }))
    .unwrap_or(Err(SealNativeStatus::Internal));
    match result {
        Ok(()) => SealNativeStatus::Ok,
        Err(status) => {
            if admitted {
                let _ = seal_native_cancel_handle(handle);
            }
            status
        }
    }
}

/// Verifies a protected readback of the staged record against the exact
/// computed record before the platform commit point. Any mismatch consumes the
/// owner (status 3 different bytes, 1 invalid, 11 wrong network).
/// # Safety
/// `payload` must be readable and unchanged for `len` bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_vault_adoption_verify(
    handle: SealNativeToken,
    payload: *const u8,
    len: usize,
) -> SealNativeStatus {
    catch_unwind(AssertUnwindSafe(|| {
        if payload.is_null() || len != PAYLOAD_BYTES {
            return SealNativeStatus::InvalidInput;
        }
        // SAFETY: Native caller's borrowed region is valid for the call.
        let readback = unsafe { std::slice::from_raw_parts(payload, len) };
        match native_api::with_owner(|owner| {
            owner.adoption_verify(handle, readback, SIGNER_NETWORK, Instant::now())
        }) {
            Ok(Ok(())) => SealNativeStatus::Ok,
            Ok(Err(status)) | Err(status) => status,
        }
    }))
    .unwrap_or(SealNativeStatus::Internal)
}

#[cfg(test)]
mod tests {
    use super::*;
    use seal_core::native_vault::{VaultDraft, WORD_COUNT};

    fn record(network: NetworkId) -> Zeroizing<[u8; PAYLOAD_BYTES]> {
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

    fn adopted(
        owner: &mut SessionOwner,
        now: Instant,
    ) -> (SealNativeToken, Zeroizing<[u8; PAYLOAD_BYTES]>) {
        let handle = owner.adoption_begin_for(NetworkId::Mainnet, now).unwrap();
        owner.adoption_claim(handle, now).unwrap();
        let output = owner
            .adoption_commit(handle, compute(record(NetworkId::Testnet).as_slice()), now)
            .unwrap();
        (handle, output)
    }

    #[test]
    fn mainnet_owner_adopts_once_and_verifies_only_the_exact_readback() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let (handle, output) = adopted(&mut owner, now);
        assert_eq!(*output, *record(NetworkId::Mainnet));
        assert_eq!(
            owner.adoption_claim(handle, now),
            Err(SealNativeStatus::Pending)
        );
        assert_eq!(owner.active_handle(), Some(handle.bytes));
        owner
            .adoption_verify(handle, output.as_slice(), NetworkId::Mainnet, now)
            .unwrap();
        // Verification is one-use; the owner remains until exact retirement.
        assert_eq!(
            owner.adoption_verify(handle, output.as_slice(), NetworkId::Mainnet, now),
            Err(SealNativeStatus::Pending)
        );
        owner.cancel_handle(handle.bytes, now).unwrap();
        assert!(matches!(owner.state, SessionState::Idle));
        assert_eq!(
            owner.adoption_claim(handle, now),
            Err(SealNativeStatus::InvalidHandle)
        );
        assert_eq!(std::mem::size_of::<SealAdoptionBeginResult>(), 36);
        assert_eq!(std::mem::offset_of!(SealAdoptionBeginResult, handle), 4);
    }

    #[test]
    fn testnet_build_never_reserves_an_adoption_owner() {
        let _global = crate::global_c_abi_test_guard();
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        assert_eq!(
            owner.adoption_begin_for(NetworkId::Testnet, now).err(),
            Some(SealNativeStatus::NetworkMismatch)
        );
        assert!(matches!(owner.state, SessionState::Idle));
        if SIGNER_NETWORK == NetworkId::Testnet {
            let result = seal_vault_adoption_begin();
            assert_eq!(result.status, SealNativeStatus::NetworkMismatch);
            assert_eq!(result.handle.bytes, [0; HANDLE_BYTES]);
        }
    }

    #[test]
    fn wrong_records_consume_the_claim_without_output() {
        let mut corrupt = record(NetworkId::Testnet);
        corrupt[48] ^= 1;
        for (input, expected) in [
            (
                record(NetworkId::Mainnet),
                SealNativeStatus::NetworkMismatch,
            ),
            (corrupt, SealNativeStatus::InvalidInput),
        ] {
            let now = Instant::now();
            let mut owner = SessionOwner::default();
            let handle = owner.adoption_begin_for(NetworkId::Mainnet, now).unwrap();
            owner.adoption_claim(handle, now).unwrap();
            assert_eq!(
                owner
                    .adoption_commit(handle, compute(input.as_slice()), now)
                    .err(),
                Some(expected)
            );
            assert!(matches!(owner.state, SessionState::Idle));
            assert_eq!(
                owner.adoption_claim(handle, now),
                Err(SealNativeStatus::InvalidHandle)
            );
        }
    }

    #[test]
    fn verification_rejects_different_or_foreign_readback_and_consumes_owner() {
        let mut different = record(NetworkId::Mainnet);
        different[20] ^= 1;
        for (readback, expected) in [
            (
                record(NetworkId::Testnet),
                SealNativeStatus::BindingMismatch,
            ),
            (different, SealNativeStatus::BindingMismatch),
        ] {
            let now = Instant::now();
            let mut owner = SessionOwner::default();
            let (handle, _) = adopted(&mut owner, now);
            assert_eq!(
                owner.adoption_verify(handle, readback.as_slice(), NetworkId::Mainnet, now),
                Err(expected)
            );
            assert!(matches!(owner.state, SessionState::Idle));
        }
        // A readback that matches bytes but not the build network is rejected.
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let (handle, output) = adopted(&mut owner, now);
        assert_eq!(
            owner.adoption_verify(handle, output.as_slice(), NetworkId::Testnet, now),
            Err(SealNativeStatus::NetworkMismatch)
        );
        assert!(matches!(owner.state, SessionState::Idle));
        // Verification before computation is not a substitute for adoption.
        let mut owner = SessionOwner::default();
        let handle = owner.adoption_begin_for(NetworkId::Mainnet, now).unwrap();
        assert_eq!(
            owner.adoption_verify(handle, output.as_slice(), NetworkId::Mainnet, now),
            Err(SealNativeStatus::Pending)
        );
    }

    #[test]
    fn deadline_cancellation_and_replacement_suppress_late_results() {
        for expired in [false, true] {
            let now = Instant::now();
            let mut owner = SessionOwner::default();
            let old = owner.adoption_begin_for(NetworkId::Mainnet, now).unwrap();
            owner.adoption_claim(old, now).unwrap();
            let computed = compute(record(NetworkId::Testnet).as_slice());
            let later = if expired { now + SESSION_TIMEOUT } else { now };
            if !expired {
                owner.cancel_handle(old.bytes, later).unwrap();
            }
            let replacement = owner.adoption_begin_for(NetworkId::Mainnet, later).unwrap();
            assert_eq!(
                owner.adoption_commit(old, computed, later).err(),
                Some(SealNativeStatus::InvalidHandle)
            );
            assert_eq!(owner.active_handle(), Some(replacement.bytes));
            assert!(owner.cancel_handle(old.bytes, later).is_err());
            assert_eq!(owner.active_handle(), Some(replacement.bytes));
        }
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let (handle, output) = adopted(&mut owner, now);
        assert_eq!(
            owner.adoption_verify(
                handle,
                output.as_slice(),
                NetworkId::Mainnet,
                now + SESSION_TIMEOUT
            ),
            Err(SealNativeStatus::Expired)
        );
        assert!(matches!(owner.state, SessionState::Idle));
    }

    #[test]
    fn adoption_excludes_every_other_owner_in_both_directions() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let handle = owner.adoption_begin_for(NetworkId::Mainnet, now).unwrap();
        let context = || {
            VaultMaterial::from_protected_payload_for_network(
                record(SIGNER_NETWORK).as_slice(),
                SIGNER_NETWORK,
            )
            .unwrap()
            .into_review_context()
            .unwrap()
        };
        assert!(matches!(
            owner.scan_begin_account(context(), SigningProfile::Ordinary, 0, now),
            Err(StableError::SessionPending)
        ));
        assert_eq!(
            owner.adoption_begin_for(NetworkId::Mainnet, now).err(),
            Some(SealNativeStatus::Pending)
        );
        assert!(owner.review(&hex::encode(handle.bytes), now).is_err());
        owner.cancel_handle(handle.bytes, now).unwrap();
        let request = owner
            .scan_begin_account(context(), SigningProfile::Ordinary, 0, now)
            .unwrap();
        assert_eq!(
            owner.adoption_begin_for(NetworkId::Mainnet, now).err(),
            Some(SealNativeStatus::Pending)
        );
        assert_eq!(
            owner.adoption_claim(handle, now),
            Err(SealNativeStatus::InvalidHandle)
        );
        assert_eq!(owner.active_handle(), Some(request));
    }

    #[test]
    fn abi_rejects_invalid_regions_and_zeroes_output() {
        let _global = crate::global_c_abi_test_guard();
        let mut output = [0xa5u8; PAYLOAD_BYTES];
        let payload = record(NetworkId::Testnet);
        let stale = SealNativeToken { bytes: [9; 32] };
        // SAFETY: Valid exact regions; the stale handle is rejected before use.
        let status = unsafe {
            seal_vault_adopt_network(
                stale,
                payload.as_ptr(),
                payload.len(),
                output.as_mut_ptr(),
                output.len(),
            )
        };
        assert_eq!(status, SealNativeStatus::InvalidHandle);
        assert_eq!(output, [0; PAYLOAD_BYTES]);
        output.fill(0xa5);
        // SAFETY: A null input is rejected before dereference.
        let status = unsafe {
            seal_vault_adopt_network(stale, ptr::null(), 80, output.as_mut_ptr(), output.len())
        };
        assert_eq!(status, SealNativeStatus::InvalidInput);
        assert_eq!(output, [0; PAYLOAD_BYTES]);
        // SAFETY: Wrong output length is rejected without writing.
        let status = unsafe {
            seal_vault_adopt_network(stale, payload.as_ptr(), 80, output.as_mut_ptr(), 79)
        };
        assert_eq!(status, SealNativeStatus::InvalidInput);
        // SAFETY: Null readback is rejected before dereference.
        let status = unsafe { seal_vault_adoption_verify(stale, ptr::null(), 80) };
        assert_eq!(status, SealNativeStatus::InvalidInput);
    }
}
