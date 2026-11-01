//! Native-only, one-use recovery viewing after protected vault retrieval.

use super::*;
use vault_core::native_vault::{PAYLOAD_BYTES, VerifiedVaultCustody, WORD_COUNT};

const WORD_BYTES: usize = WORD_COUNT * 2;

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum PhraseStage {
    Reserved,
    Deriving,
    Revealed,
}

pub(super) struct PhraseSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) opened_at: Instant,
    pub(super) stage: PhraseStage,
}

impl Drop for PhraseSession {
    fn drop(&mut self) {
        self.handle.zeroize();
    }
}

/// Keyless viewing reservation, distinct from draft and signing authorization.
#[repr(C)]
pub struct VaultPhraseBeginResult {
    pub status: VaultNativeStatus,
    pub handle: VaultNativeToken,
}

impl SessionOwner {
    fn phrase_begin(&mut self, now: Instant) -> Result<VaultNativeToken, VaultNativeStatus> {
        self.clear_expired(now);
        if !matches!(self.state, SessionState::Idle) || vault_api::has_draft(now) {
            return Err(VaultNativeStatus::Pending);
        }
        let handle = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
        self.state = SessionState::Phrase(PhraseSession {
            handle,
            opened_at: now,
            stage: PhraseStage::Reserved,
        });
        Ok(VaultNativeToken { bytes: handle })
    }

    fn phrase_claim(
        &mut self,
        handle: VaultNativeToken,
        now: Instant,
    ) -> Result<(), VaultNativeStatus> {
        let SessionState::Phrase(current) = &self.state else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        if current.handle != handle.bytes {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        if self.is_expired(now) {
            self.state = SessionState::Idle;
            return Err(VaultNativeStatus::Expired);
        }
        let SessionState::Phrase(current) = &mut self.state else {
            unreachable!("phrase owner checked above")
        };
        if current.stage != PhraseStage::Reserved {
            return Err(VaultNativeStatus::Pending);
        }
        current.stage = PhraseStage::Deriving;
        Ok(())
    }

    fn phrase_commit(
        &mut self,
        handle: VaultNativeToken,
        computed: Result<Zeroizing<[u8; WORD_BYTES]>, VaultNativeStatus>,
        now: Instant,
    ) -> Result<Zeroizing<[u8; WORD_BYTES]>, VaultNativeStatus> {
        let SessionState::Phrase(current) = &self.state else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        if current.handle != handle.bytes {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        if self.is_expired(now) {
            self.state = SessionState::Idle;
            return Err(VaultNativeStatus::Expired);
        }
        let SessionState::Phrase(current) = &mut self.state else {
            unreachable!("phrase owner checked above")
        };
        if current.stage != PhraseStage::Deriving {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        match computed {
            Ok(words) => {
                current.stage = PhraseStage::Revealed;
                Ok(words)
            }
            Err(status) => {
                self.state = SessionState::Idle;
                Err(status)
            }
        }
    }
}

fn compute(payload: &[u8]) -> Result<Zeroizing<[u8; WORD_BYTES]>, VaultNativeStatus> {
    let material = VerifiedVaultCustody::from_protected_payload(payload)
        .map(|custody| custody.derive_network_material(NetworkId::Mainnet))
        .map_err(|_| VaultNativeStatus::InvalidInput)?;
    let words = material
        .word_indices()
        .map_err(|_| VaultNativeStatus::Internal)?;
    let mut encoded = Zeroizing::new([0; WORD_BYTES]);
    for (target, word) in encoded.chunks_exact_mut(2).zip(words.iter()) {
        target.copy_from_slice(&word.to_be_bytes());
    }
    Ok(encoded)
}

/// Reserves an exclusive native viewing owner without retrieving a key.
#[unsafe(no_mangle)]
pub extern "C" fn vault_phrase_reveal_begin() -> VaultPhraseBeginResult {
    let _network_entry = crate::network_api::entry();
    let result =
        catch_unwind(|| native_api::with_owner(|owner| owner.phrase_begin(Instant::now()))?)
            .unwrap_or(Err(VaultNativeStatus::Internal));
    match result {
        Ok(handle) => VaultPhraseBeginResult {
            status: VaultNativeStatus::Ok,
            handle,
        },
        Err(status) => VaultPhraseBeginResult {
            status,
            handle: VaultNativeToken {
                bytes: [0; HANDLE_BYTES],
            },
        },
    }
}

/// Writes exactly 24 big-endian word indices to caller-owned native memory.
/// Claim is one-use; computation releases the owner mutex and a late completion
/// cannot publish after cancellation or replace a newer owner. The platform
/// must separately enforce fresh key access, action expiry and display-buffer
/// erasure. A successfully revealed owner is untimed until exact cancellation.
/// # Safety
/// `output` must be exclusively writable for exactly 48 bytes during this call
/// and must not overlap `payload` or be accessed concurrently by another caller.
/// The 80-byte payload must remain readable and unchanged during this call.
/// Native callers must erase the output and protected record on every path.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_custody_reveal_phrase(
    handle: VaultNativeToken,
    payload: *const u8,
    payload_len: usize,
    output: *mut u8,
    output_len: usize,
) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    if output.is_null() || output_len != WORD_BYTES {
        return VaultNativeStatus::InvalidInput;
    }
    // SAFETY: The caller supplies the exact nonoverlapping writable output.
    unsafe { std::slice::from_raw_parts_mut(output, output_len) }.zeroize();
    let mut admitted = false;
    let result = catch_unwind(AssertUnwindSafe(|| {
        if payload.is_null() || payload_len != PAYLOAD_BYTES {
            return Err(VaultNativeStatus::InvalidInput);
        }
        native_api::with_owner(|owner| owner.phrase_claim(handle, Instant::now()))??;
        admitted = true;
        // SAFETY: The native caller owns the exact immutable protected region.
        let computed = compute(unsafe { std::slice::from_raw_parts(payload, payload_len) });
        native_api::with_owner(|owner| {
            let words = owner.phrase_commit(handle, computed, Instant::now())?;
            // Keep the final 48-byte copy within the exact commit boundary;
            // cancellation must not interleave between commit and publication.
            // SAFETY: Validated caller output; the zeroizing source is separate.
            unsafe { ptr::copy_nonoverlapping(words.as_ptr(), output, WORD_BYTES) };
            Ok(())
        })?
    }))
    .unwrap_or(Err(VaultNativeStatus::Internal));
    match result {
        Ok(()) => VaultNativeStatus::Ok,
        Err(status) => {
            if admitted {
                let _ = vault_native_cancel_handle(handle);
            }
            status
        }
    }
}

#[cfg(any(target_os = "android", test))]
pub(super) fn deliver_phrase_packet<T>(
    status: VaultNativeStatus,
    handle: VaultNativeToken,
    packet: &[u8],
    deliver: impl FnOnce(VaultNativeStatus, &[u8]) -> Result<T, VaultNativeStatus>,
    cancel: impl FnOnce(VaultNativeToken) -> VaultNativeStatus,
) -> Result<T, VaultNativeStatus> {
    let delivered = catch_unwind(AssertUnwindSafe(|| deliver(status, packet)))
        .unwrap_or(Err(VaultNativeStatus::Internal));
    if status == VaultNativeStatus::Ok && delivered.is_err() {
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

#[cfg(test)]
mod tests {
    use super::*;
    use vault_core::native_vault::VaultDraft;

    fn payload() -> Zeroizing<[u8; PAYLOAD_BYTES]> {
        let mut words = Zeroizing::new([0u16; WORD_COUNT]);
        words[23] = 102;
        let draft = VaultDraft::restore_for_network(words.as_slice(), NetworkId::Mainnet).unwrap();
        let answers = Zeroizing::new(draft.confirmation_positions().map(|i| words[i as usize]));
        draft
            .confirm(answers.as_slice())
            .unwrap()
            .protected_payload()
            .unwrap()
    }

    fn foreign_payload() -> Zeroizing<[u8; PAYLOAD_BYTES]> {
        let mut words = Zeroizing::new([0u16; WORD_COUNT]);
        words[23] = 102;
        let draft = VaultDraft::restore_for_network(words.as_slice(), NetworkId::Testnet).unwrap();
        let answers = Zeroizing::new(draft.confirmation_positions().map(|i| words[i as usize]));
        draft
            .confirm(answers.as_slice())
            .unwrap()
            .protected_payload()
            .unwrap()
    }

    #[test]
    fn confirmed_public_vault_reveals_exact_words_once_without_retaining_them() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let token = owner.phrase_begin(now).unwrap();
        owner.phrase_claim(token, now).unwrap();
        let result = owner
            .phrase_commit(token, compute(payload().as_slice()), now)
            .unwrap();
        assert_eq!(result.len(), 48);
        assert!(result[..46].iter().all(|byte| *byte == 0));
        assert_eq!(&result[46..], &[0, 102]);
        assert!(
            result
                .chunks_exact(2)
                .all(|word| u16::from_be_bytes([word[0], word[1]]) < 2048)
        );
        assert_eq!(
            owner.phrase_claim(token, now),
            Err(VaultNativeStatus::Pending)
        );
        assert!(
            matches!(&owner.state, SessionState::Phrase(phrase) if phrase.stage == PhraseStage::Revealed && phrase.opened_at == now)
        );
        owner.cancel_handle(token.bytes, now).unwrap();
        assert_eq!(
            owner.phrase_claim(token, now),
            Err(VaultNativeStatus::InvalidHandle)
        );
        assert_eq!(std::mem::size_of::<VaultPhraseBeginResult>(), 36);
        assert_eq!(std::mem::align_of::<VaultPhraseBeginResult>(), 4);
        assert_eq!(std::mem::offset_of!(VaultPhraseBeginResult, handle), 4);
    }

    #[test]
    fn foreign_custody_record_is_rejected_before_phrase_derivation() {
        assert_eq!(
            compute(foreign_payload().as_slice()).err(),
            Some(VaultNativeStatus::InvalidInput)
        );
        assert!(compute(payload().as_slice()).is_ok());
    }

    #[test]
    fn original_action_deadline_applies_before_reveal_but_revealed_owner_is_untimed() {
        for at_claim in [true, false] {
            let now = Instant::now();
            let mut owner = SessionOwner::default();
            let token = owner.phrase_begin(now).unwrap();
            if at_claim {
                assert_eq!(
                    owner.phrase_claim(token, now + SESSION_TIMEOUT),
                    Err(VaultNativeStatus::Expired)
                );
            } else {
                owner
                    .phrase_claim(token, now + SESSION_TIMEOUT - Duration::from_millis(1))
                    .unwrap();
                assert_eq!(
                    owner
                        .phrase_commit(token, compute(payload().as_slice()), now + SESSION_TIMEOUT)
                        .err(),
                    Some(VaultNativeStatus::Expired)
                );
            }
            assert!(matches!(owner.state, SessionState::Idle));
        }
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let token = owner.phrase_begin(now).unwrap();
        let last = now + SESSION_TIMEOUT - Duration::from_millis(1);
        owner.phrase_claim(token, last).unwrap();
        owner
            .phrase_commit(token, compute(payload().as_slice()), last)
            .unwrap();
        assert!(!owner.is_expired(now + SESSION_TIMEOUT));
        assert_eq!(owner.active_handle(), Some(token.bytes));
        owner
            .cancel_handle(token.bytes, now + SESSION_TIMEOUT)
            .unwrap();
    }

    #[test]
    fn wrong_or_duplicate_claim_and_late_completion_preserve_replacement() {
        for expired in [false, true] {
            let now = Instant::now();
            let mut owner = SessionOwner::default();
            let old = owner.phrase_begin(now).unwrap();
            assert_eq!(
                owner.phrase_claim(VaultNativeToken { bytes: [0; 32] }, now),
                Err(VaultNativeStatus::InvalidHandle)
            );
            owner.phrase_claim(old, now).unwrap();
            assert_eq!(
                owner.phrase_claim(old, now),
                Err(VaultNativeStatus::Pending)
            );
            let computed = compute(payload().as_slice());
            let later = if expired { now + SESSION_TIMEOUT } else { now };
            if !expired {
                owner.cancel_handle(old.bytes, later).unwrap();
            }
            let replacement = owner.phrase_begin(later).unwrap();
            assert_eq!(
                owner.phrase_commit(old, computed, later).err(),
                Some(VaultNativeStatus::InvalidHandle)
            );
            assert_eq!(owner.active_handle(), Some(replacement.bytes));
            assert!(owner.cancel_handle(old.bytes, later).is_err());
            assert_eq!(owner.active_handle(), Some(replacement.bytes));
        }
    }

    #[test]
    fn stale_phrase_operations_cannot_expire_a_replacement_owner() {
        let now = Instant::now();

        let mut claim_owner = SessionOwner::default();
        let old = claim_owner.phrase_begin(now).unwrap();
        claim_owner.cancel_handle(old.bytes, now).unwrap();
        let replacement = claim_owner.phrase_begin(now).unwrap();
        assert_eq!(
            claim_owner.phrase_claim(old, now + SESSION_TIMEOUT),
            Err(VaultNativeStatus::InvalidHandle)
        );
        assert_eq!(claim_owner.active_handle(), Some(replacement.bytes));
        assert_eq!(
            claim_owner.phrase_claim(replacement, now + SESSION_TIMEOUT),
            Err(VaultNativeStatus::Expired)
        );

        let mut commit_owner = SessionOwner::default();
        let old = commit_owner.phrase_begin(now).unwrap();
        commit_owner.phrase_claim(old, now).unwrap();
        commit_owner.cancel_handle(old.bytes, now).unwrap();
        let replacement = commit_owner.phrase_begin(now).unwrap();
        assert_eq!(
            commit_owner
                .phrase_commit(old, compute(payload().as_slice()), now + SESSION_TIMEOUT,)
                .err(),
            Some(VaultNativeStatus::InvalidHandle)
        );
        assert_eq!(commit_owner.active_handle(), Some(replacement.bytes));
        assert_eq!(
            commit_owner.phrase_claim(replacement, now + SESSION_TIMEOUT),
            Err(VaultNativeStatus::Expired)
        );

        let mut cancel_owner = SessionOwner::default();
        let old = cancel_owner.phrase_begin(now).unwrap();
        cancel_owner.cancel_handle(old.bytes, now).unwrap();
        let replacement = cancel_owner.phrase_begin(now).unwrap();
        assert!(matches!(
            cancel_owner.cancel_handle(old.bytes, now + SESSION_TIMEOUT),
            Err(StableError::InvalidHandle)
        ));
        assert_eq!(cancel_owner.active_handle(), Some(replacement.bytes));
        assert!(matches!(
            cancel_owner.cancel_handle(replacement.bytes, now + SESSION_TIMEOUT),
            Err(StableError::SessionExpired)
        ));
        assert_eq!(cancel_owner.active_handle(), None);
    }

    #[test]
    fn ownerless_phrase_begin_reaps_only_an_expired_action_owner() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let expired = owner.phrase_begin(now).unwrap();
        let replacement = owner.phrase_begin(now + SESSION_TIMEOUT).unwrap();
        assert_ne!(replacement.bytes, expired.bytes);
        assert_eq!(owner.active_handle(), Some(replacement.bytes));
    }

    #[test]
    fn corrupted_record_and_derivation_error_are_terminal() {
        let mut corrupted = payload();
        corrupted[48] ^= 1;
        assert_eq!(
            compute(corrupted.as_slice()).err(),
            Some(VaultNativeStatus::InvalidInput)
        );
        for error in [VaultNativeStatus::InvalidInput, VaultNativeStatus::Internal] {
            let now = Instant::now();
            let mut owner = SessionOwner::default();
            let token = owner.phrase_begin(now).unwrap();
            owner.phrase_claim(token, now).unwrap();
            assert_eq!(
                owner.phrase_commit(token, Err(error), now).err(),
                Some(error)
            );
            assert!(matches!(owner.state, SessionState::Idle));
            assert_eq!(
                owner.phrase_claim(token, now),
                Err(VaultNativeStatus::InvalidHandle)
            );
        }
    }

    #[test]
    fn phrase_and_request_owners_are_mutually_exclusive() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let phrase = owner.phrase_begin(now).unwrap();
        let account = hex::encode(&crate::tests::selected_vault_wires().0);
        assert!(matches!(
            owner.scan_public_fixture(&account, now),
            Err(StableError::SessionPending)
        ));
        assert_eq!(
            owner.phrase_begin(now).err(),
            Some(VaultNativeStatus::Pending)
        );
        assert!(owner.review(&hex::encode(phrase.bytes), now).is_err());
        owner.cancel_handle(phrase.bytes, now).unwrap();
        owner.scan_public_fixture(&account, now).unwrap();
        let request = owner.active_handle().unwrap();
        assert_eq!(
            owner.phrase_begin(now).err(),
            Some(VaultNativeStatus::Pending)
        );
        assert!(owner.phrase_claim(phrase, now).is_err());
        assert_eq!(owner.active_handle(), Some(request));
    }

    #[test]
    fn failed_delivery_retires_only_successful_exact_ownership() {
        let handle = VaultNativeToken { bytes: [7; 32] };
        for success in [false, true] {
            for panicked in [false, true] {
                let mut cancelled = false;
                let delivered: Result<(), _> = deliver_phrase_packet(
                    if success {
                        VaultNativeStatus::Ok
                    } else {
                        VaultNativeStatus::InvalidHandle
                    },
                    handle,
                    &[0; 48],
                    |_, _| {
                        if panicked {
                            panic!("synthetic delivery failure");
                        }
                        Err(VaultNativeStatus::Unavailable)
                    },
                    |exact| {
                        assert_eq!(exact.bytes, handle.bytes);
                        cancelled = true;
                        VaultNativeStatus::Ok
                    },
                );
                assert_eq!(cancelled, success);
                assert_eq!(
                    delivered,
                    Err(if panicked {
                        VaultNativeStatus::Internal
                    } else {
                        VaultNativeStatus::Unavailable
                    })
                );
            }
        }
        for cleaned in [
            VaultNativeStatus::Ok,
            VaultNativeStatus::InvalidHandle,
            VaultNativeStatus::Expired,
            VaultNativeStatus::Pending,
            VaultNativeStatus::Internal,
        ] {
            let delivered: Result<(), _> = deliver_phrase_packet(
                VaultNativeStatus::Ok,
                handle,
                &[0; 48],
                |_, _| Err(VaultNativeStatus::Unavailable),
                |_| cleaned,
            );
            assert_eq!(
                delivered,
                Err(
                    if matches!(
                        cleaned,
                        VaultNativeStatus::Ok
                            | VaultNativeStatus::InvalidHandle
                            | VaultNativeStatus::Expired
                    ) {
                        VaultNativeStatus::Unavailable
                    } else {
                        VaultNativeStatus::Internal
                    }
                )
            );
        }
        let delivered: Result<(), _> = deliver_phrase_packet(
            VaultNativeStatus::Ok,
            handle,
            &[0; 48],
            |_, _| Err(VaultNativeStatus::Unavailable),
            |_| panic!("synthetic cleanup failure"),
        );
        assert_eq!(delivered, Err(VaultNativeStatus::Internal));
    }

    #[test]
    fn failed_delivery_of_old_words_cannot_cancel_a_replacement() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let old = owner.phrase_begin(now).unwrap();
        owner.phrase_claim(old, now).unwrap();
        let words = owner
            .phrase_commit(old, compute(payload().as_slice()), now)
            .unwrap();
        owner.cancel_handle(old.bytes, now).unwrap();
        let replacement = owner.phrase_begin(now).unwrap();
        let delivered: Result<(), _> = deliver_phrase_packet(
            VaultNativeStatus::Ok,
            old,
            words.as_slice(),
            |_, _| Err(VaultNativeStatus::Unavailable),
            |exact| {
                if owner.cancel_handle(exact.bytes, now).is_err() {
                    VaultNativeStatus::InvalidHandle
                } else {
                    VaultNativeStatus::Ok
                }
            },
        );
        assert_eq!(delivered, Err(VaultNativeStatus::Unavailable));
        assert_eq!(owner.active_handle(), Some(replacement.bytes));
    }
}
