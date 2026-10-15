//! Native-only, one-use recovery viewing after protected vault retrieval.

use super::*;
use haze_core::native_vault::{PAYLOAD_BYTES, VaultMaterial, WORD_COUNT};

const WORD_BYTES: usize = WORD_COUNT * 2;

#[derive(Clone, Copy, PartialEq, Eq)]
enum PhraseStage {
    Reserved,
    Deriving,
    Revealed,
}

pub(super) struct PhraseSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) opened_at: Instant,
    stage: PhraseStage,
}

impl Drop for PhraseSession {
    fn drop(&mut self) {
        self.handle.zeroize();
    }
}

/// Keyless viewing reservation, distinct from draft and signing authorization.
#[repr(C)]
pub struct HazePhraseBeginResult {
    pub status: HazeNativeStatus,
    pub handle: HazeNativeToken,
}

impl SessionOwner {
    fn phrase_begin(&mut self, now: Instant) -> Result<HazeNativeToken, HazeNativeStatus> {
        self.clear_expired(now);
        if !matches!(self.state, SessionState::Idle) || vault_api::has_draft(now) {
            return Err(HazeNativeStatus::Pending);
        }
        let handle = random_handle().map_err(|_| HazeNativeStatus::Unavailable)?;
        self.state = SessionState::Phrase(PhraseSession {
            handle,
            opened_at: now,
            stage: PhraseStage::Reserved,
        });
        Ok(HazeNativeToken { bytes: handle })
    }

    fn phrase_claim(
        &mut self,
        handle: HazeNativeToken,
        now: Instant,
    ) -> Result<(), HazeNativeStatus> {
        if self.is_expired(now) {
            self.state = SessionState::Idle;
            return Err(HazeNativeStatus::Expired);
        }
        let SessionState::Phrase(current) = &mut self.state else {
            return Err(HazeNativeStatus::InvalidHandle);
        };
        if current.handle != handle.bytes {
            return Err(HazeNativeStatus::InvalidHandle);
        }
        if current.stage != PhraseStage::Reserved {
            return Err(HazeNativeStatus::Pending);
        }
        current.stage = PhraseStage::Deriving;
        Ok(())
    }

    fn phrase_commit(
        &mut self,
        handle: HazeNativeToken,
        computed: Result<Zeroizing<[u8; WORD_BYTES]>, HazeNativeStatus>,
        now: Instant,
    ) -> Result<Zeroizing<[u8; WORD_BYTES]>, HazeNativeStatus> {
        if self.is_expired(now) {
            self.state = SessionState::Idle;
            return Err(HazeNativeStatus::Expired);
        }
        let SessionState::Phrase(current) = &mut self.state else {
            return Err(HazeNativeStatus::InvalidHandle);
        };
        if current.handle != handle.bytes || current.stage != PhraseStage::Deriving {
            return Err(HazeNativeStatus::InvalidHandle);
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

fn compute(payload: &[u8]) -> Result<Zeroizing<[u8; WORD_BYTES]>, HazeNativeStatus> {
    let material = VaultMaterial::from_protected_payload(payload)
        .map_err(|_| HazeNativeStatus::InvalidInput)?;
    let words = material
        .word_indices()
        .map_err(|_| HazeNativeStatus::Internal)?;
    let mut encoded = Zeroizing::new([0; WORD_BYTES]);
    for (target, word) in encoded.chunks_exact_mut(2).zip(words.iter()) {
        target.copy_from_slice(&word.to_be_bytes());
    }
    Ok(encoded)
}

/// Reserves an exclusive native viewing owner without retrieving a key.
#[unsafe(no_mangle)]
pub extern "C" fn haze_phrase_reveal_begin() -> HazePhraseBeginResult {
    let result =
        catch_unwind(|| native_api::with_owner(|owner| owner.phrase_begin(Instant::now()))?)
            .unwrap_or(Err(HazeNativeStatus::Internal));
    match result {
        Ok(handle) => HazePhraseBeginResult {
            status: HazeNativeStatus::Ok,
            handle,
        },
        Err(status) => HazePhraseBeginResult {
            status,
            handle: HazeNativeToken {
                bytes: [0; HANDLE_BYTES],
            },
        },
    }
}

/// Writes exactly 24 big-endian word indices to caller-owned native memory.
/// Claim is one-use; computation releases the owner mutex and a late completion
/// cannot publish after cancellation or replace a newer owner. The platform
/// must separately enforce fresh key access, display expiry and buffer erasure.
/// # Safety
/// `output` must be exclusively writable for exactly 48 bytes during this call
/// and must not overlap `payload` or be accessed concurrently by another caller.
/// The 80-byte payload must remain readable and unchanged during this call.
/// Native callers must erase the output and protected record on every path.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn haze_vault_reveal_phrase(
    handle: HazeNativeToken,
    payload: *const u8,
    payload_len: usize,
    output: *mut u8,
    output_len: usize,
) -> HazeNativeStatus {
    if output.is_null() || output_len != WORD_BYTES {
        return HazeNativeStatus::InvalidInput;
    }
    // SAFETY: The caller supplies the exact nonoverlapping writable output.
    unsafe { std::slice::from_raw_parts_mut(output, output_len) }.zeroize();
    let mut admitted = false;
    let result = catch_unwind(AssertUnwindSafe(|| {
        if payload.is_null() || payload_len != PAYLOAD_BYTES {
            return Err(HazeNativeStatus::InvalidInput);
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
    .unwrap_or(Err(HazeNativeStatus::Internal));
    match result {
        Ok(()) => HazeNativeStatus::Ok,
        Err(status) => {
            if admitted {
                let _ = haze_native_cancel_handle(handle);
            }
            status
        }
    }
}

#[cfg(any(target_os = "android", test))]
pub(super) fn deliver_phrase_packet<T>(
    status: HazeNativeStatus,
    handle: HazeNativeToken,
    packet: &[u8],
    deliver: impl FnOnce(HazeNativeStatus, &[u8]) -> Result<T, HazeNativeStatus>,
    cancel: impl FnOnce(HazeNativeToken) -> HazeNativeStatus,
) -> Result<T, HazeNativeStatus> {
    let delivered = catch_unwind(AssertUnwindSafe(|| deliver(status, packet)))
        .unwrap_or(Err(HazeNativeStatus::Internal));
    if status == HazeNativeStatus::Ok && delivered.is_err() {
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

#[cfg(test)]
mod tests {
    use super::*;
    use haze_core::native_vault::VaultDraft;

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
            Err(HazeNativeStatus::Pending)
        );
        assert!(
            matches!(&owner.state, SessionState::Phrase(phrase) if phrase.stage == PhraseStage::Revealed && phrase.opened_at == now)
        );
        owner.cancel_handle(token.bytes, now).unwrap();
        assert_eq!(
            owner.phrase_claim(token, now),
            Err(HazeNativeStatus::InvalidHandle)
        );
        assert_eq!(std::mem::size_of::<HazePhraseBeginResult>(), 36);
        assert_eq!(std::mem::align_of::<HazePhraseBeginResult>(), 4);
        assert_eq!(std::mem::offset_of!(HazePhraseBeginResult, handle), 4);
    }

    #[test]
    fn original_deadline_applies_before_claim_and_after_derivation() {
        for at_claim in [true, false] {
            let now = Instant::now();
            let mut owner = SessionOwner::default();
            let token = owner.phrase_begin(now).unwrap();
            if at_claim {
                assert_eq!(
                    owner.phrase_claim(token, now + SESSION_TIMEOUT),
                    Err(HazeNativeStatus::Expired)
                );
            } else {
                owner
                    .phrase_claim(token, now + SESSION_TIMEOUT - Duration::from_millis(1))
                    .unwrap();
                assert_eq!(
                    owner
                        .phrase_commit(token, compute(payload().as_slice()), now + SESSION_TIMEOUT)
                        .err(),
                    Some(HazeNativeStatus::Expired)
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
        assert!(owner.is_expired(now + SESSION_TIMEOUT));
    }

    #[test]
    fn wrong_or_duplicate_claim_and_late_completion_preserve_replacement() {
        for expired in [false, true] {
            let now = Instant::now();
            let mut owner = SessionOwner::default();
            let old = owner.phrase_begin(now).unwrap();
            assert_eq!(
                owner.phrase_claim(HazeNativeToken { bytes: [0; 32] }, now),
                Err(HazeNativeStatus::InvalidHandle)
            );
            owner.phrase_claim(old, now).unwrap();
            assert_eq!(owner.phrase_claim(old, now), Err(HazeNativeStatus::Pending));
            let computed = compute(payload().as_slice());
            let later = if expired { now + SESSION_TIMEOUT } else { now };
            if !expired {
                owner.cancel_handle(old.bytes, later).unwrap();
            }
            let replacement = owner.phrase_begin(later).unwrap();
            assert_eq!(
                owner.phrase_commit(old, computed, later).err(),
                Some(HazeNativeStatus::InvalidHandle)
            );
            assert_eq!(owner.active_handle(), Some(replacement.bytes));
            assert!(owner.cancel_handle(old.bytes, later).is_err());
            assert_eq!(owner.active_handle(), Some(replacement.bytes));
        }
    }

    #[test]
    fn corrupted_record_and_derivation_error_are_terminal() {
        let mut corrupted = payload();
        corrupted[48] ^= 1;
        assert_eq!(
            compute(corrupted.as_slice()).err(),
            Some(HazeNativeStatus::InvalidInput)
        );
        for error in [HazeNativeStatus::InvalidInput, HazeNativeStatus::Internal] {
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
                Err(HazeNativeStatus::InvalidHandle)
            );
        }
    }

    #[test]
    fn phrase_and_request_owners_are_mutually_exclusive() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let phrase = owner.phrase_begin(now).unwrap();
        let account = hex::encode(include_bytes!(
            "../../../fixtures/native-vault/account-export.cbor"
        ));
        assert!(matches!(
            owner.scan_begin(&account, now),
            Err(StableError::SessionPending)
        ));
        assert_eq!(
            owner.phrase_begin(now).err(),
            Some(HazeNativeStatus::Pending)
        );
        assert!(owner.review(&hex::encode(phrase.bytes), now).is_err());
        owner.cancel_handle(phrase.bytes, now).unwrap();
        owner.scan_begin(&account, now).unwrap();
        let request = owner.active_handle().unwrap();
        assert_eq!(
            owner.phrase_begin(now).err(),
            Some(HazeNativeStatus::Pending)
        );
        assert!(owner.phrase_claim(phrase, now).is_err());
        assert_eq!(owner.active_handle(), Some(request));
    }

    #[test]
    fn failed_delivery_retires_only_successful_exact_ownership() {
        let handle = HazeNativeToken { bytes: [7; 32] };
        for success in [false, true] {
            for panicked in [false, true] {
                let mut cancelled = false;
                let delivered: Result<(), _> = deliver_phrase_packet(
                    if success {
                        HazeNativeStatus::Ok
                    } else {
                        HazeNativeStatus::InvalidHandle
                    },
                    handle,
                    &[0; 48],
                    |_, _| {
                        if panicked {
                            panic!("synthetic delivery failure");
                        }
                        Err(HazeNativeStatus::Unavailable)
                    },
                    |exact| {
                        assert_eq!(exact.bytes, handle.bytes);
                        cancelled = true;
                        HazeNativeStatus::Ok
                    },
                );
                assert_eq!(cancelled, success);
                assert_eq!(
                    delivered,
                    Err(if panicked {
                        HazeNativeStatus::Internal
                    } else {
                        HazeNativeStatus::Unavailable
                    })
                );
            }
        }
        for cleaned in [
            HazeNativeStatus::Ok,
            HazeNativeStatus::InvalidHandle,
            HazeNativeStatus::Expired,
            HazeNativeStatus::Pending,
            HazeNativeStatus::Internal,
        ] {
            let delivered: Result<(), _> = deliver_phrase_packet(
                HazeNativeStatus::Ok,
                handle,
                &[0; 48],
                |_, _| Err(HazeNativeStatus::Unavailable),
                |_| cleaned,
            );
            assert_eq!(
                delivered,
                Err(
                    if matches!(
                        cleaned,
                        HazeNativeStatus::Ok
                            | HazeNativeStatus::InvalidHandle
                            | HazeNativeStatus::Expired
                    ) {
                        HazeNativeStatus::Unavailable
                    } else {
                        HazeNativeStatus::Internal
                    }
                )
            );
        }
        let delivered: Result<(), _> = deliver_phrase_packet(
            HazeNativeStatus::Ok,
            handle,
            &[0; 48],
            |_, _| Err(HazeNativeStatus::Unavailable),
            |_| panic!("synthetic cleanup failure"),
        );
        assert_eq!(delivered, Err(HazeNativeStatus::Internal));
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
            HazeNativeStatus::Ok,
            old,
            words.as_slice(),
            |_, _| Err(HazeNativeStatus::Unavailable),
            |exact| {
                if owner.cancel_handle(exact.bytes, now).is_err() {
                    HazeNativeStatus::InvalidHandle
                } else {
                    HazeNativeStatus::Ok
                }
            },
        );
        assert_eq!(delivered, Err(HazeNativeStatus::Unavailable));
        assert_eq!(owner.active_handle(), Some(replacement.bytes));
    }
}
