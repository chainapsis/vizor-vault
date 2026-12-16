//! Native-only, one-use recovery viewing after protected vault retrieval.

use super::*;
use vault_store::native_vault::{PAYLOAD_BYTES, VerifiedVaultCustody, WORD_COUNT};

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
        if !self.is_idle() || vault_api::has_draft(now) {
            return Err(VaultNativeStatus::Pending);
        }
        let handle = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
        self.state = SessionState::Phrase(PhraseSession {
            handle: handle.bytes,
            opened_at: now,
            stage: PhraseStage::Reserved,
        });
        Ok(handle)
    }

    fn phrase_claim(
        &mut self,
        handle: &VaultNativeToken,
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
        handle: &VaultNativeToken,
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
        native_api::with_owner(|owner| owner.phrase_claim(&handle, Instant::now()))??;
        admitted = true;
        // SAFETY: The native caller owns the exact immutable protected region.
        let computed = compute(unsafe { std::slice::from_raw_parts(payload, payload_len) });
        native_api::with_owner(|owner| {
            let words = owner.phrase_commit(&handle, computed, Instant::now())?;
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
    handle: &VaultNativeToken,
    packet: &[u8],
    deliver: impl FnOnce(VaultNativeStatus, &[u8]) -> Result<T, VaultNativeStatus>,
    cancel: impl FnOnce(VaultNativeToken) -> VaultNativeStatus,
) -> Result<T, VaultNativeStatus> {
    let delivered = catch_unwind(AssertUnwindSafe(|| deliver(status, packet)))
        .unwrap_or(Err(VaultNativeStatus::Internal));
    if status == VaultNativeStatus::Ok && delivered.is_err() {
        let cleaned = catch_unwind(AssertUnwindSafe(|| cancel(handle.clone())))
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
mod tests;
