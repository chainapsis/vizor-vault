use super::*;
use vault_store::native_vault::english_word;

pub(crate) const RECOVERY_INPUT_TOKEN_BYTES: usize = 32;
pub(crate) const RECOVERY_INPUT_INDEX_BYTES: usize = 48;

/// Result of one restore-input submission. Only the exact capability token
/// admits a submission; an out-of-range or short index list is refused before
/// the token is spent; a checksum failure spends the token and leaves no draft.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum RecoverySubmit {
    Accepted,
    InvalidWords,
    OutOfRange,
    Stale,
    Failed,
}

/// One-use recovery-input capability owned by the live restore setup parent.
/// Only a zeroizing comparison token is kept; native owns the input buffer.
#[derive(Default)]
pub(crate) struct RecoveryInput {
    token: Option<Zeroizing<[u8; RECOVERY_INPUT_TOKEN_BYTES]>>,
}

fn constant_time_equal(left: &[u8], right: &[u8]) -> bool {
    if left.len() != right.len() {
        return false;
    }
    let mut difference = 0u8;
    for (a, b) in left.iter().zip(right.iter()) {
        difference |= a ^ b;
    }
    difference == 0
}

impl RecoveryInput {
    pub(crate) fn active(&self) -> bool {
        self.token.is_some()
    }

    /// Mints one fresh capability token for the restore input surface. The
    /// caller copies it once into native memory; Rust keeps only its copy.
    pub(crate) fn begin(&mut self) -> Result<[u8; RECOVERY_INPUT_TOKEN_BYTES], VaultNativeStatus> {
        if self.token.is_some() {
            return Err(VaultNativeStatus::Pending);
        }
        let mut bytes = [0u8; RECOVERY_INPUT_TOKEN_BYTES];
        if getrandom::fill(&mut bytes).is_err() || bytes.iter().all(|byte| *byte == 0) {
            bytes.zeroize();
            return Err(VaultNativeStatus::Unavailable);
        }
        self.token = Some(Zeroizing::new(bytes));
        Ok(bytes)
    }

    /// Clears one outstanding capability without a submission. Returns whether
    /// one was active so native receives an explicit closed/absent reply.
    pub(crate) fn cancel(&mut self) -> bool {
        self.token.take().is_some()
    }

    pub(crate) fn clear(&mut self) {
        self.token = None;
    }

    /// Borrows the forty-eight index bytes for this call only. The indices are
    /// copied into a zeroizing array for the draft checksum check and never
    /// enter a snapshot, effect or log.
    pub(crate) fn submit(&mut self, supplied: &[u8], indices: &[u8]) -> RecoverySubmit {
        let Some(stored) = self.token.as_ref() else {
            return RecoverySubmit::Stale;
        };
        if !constant_time_equal(stored.as_slice(), supplied) {
            return RecoverySubmit::Stale;
        }
        if indices.len() != RECOVERY_INPUT_INDEX_BYTES {
            return RecoverySubmit::OutOfRange;
        }
        let mut words = Zeroizing::new([0u16; WORD_COUNT]);
        for (index, pair) in indices.chunks_exact(2).enumerate() {
            let value = u16::from_be_bytes([pair[0], pair[1]]);
            if value as usize >= 2048 {
                return RecoverySubmit::OutOfRange;
            }
            words[index] = value;
        }
        // The one-use capability is spent before the checksum attempt; a
        // checksum failure leaves neither token nor draft.
        self.token = None;
        match setup_draft_restore(words.as_slice()) {
            Ok(()) => RecoverySubmit::Accepted,
            Err(VaultNativeStatus::InvalidInput) => {
                setup_draft_reset();
                RecoverySubmit::InvalidWords
            }
            Err(_) => {
                setup_draft_reset();
                RecoverySubmit::Failed
            }
        }
    }
}

fn begin(words: Option<&[u16]>) -> Result<VaultNativeToken, VaultNativeStatus> {
    // Serialize admission with Lock in Viewing -> Session -> Draft order.
    viewing_api::with_recovery_admission(|| {
        native_api::with_owner(|owner| {
            owner.clear_expired(Instant::now());
            if !owner.is_idle() {
                return Err(VaultNativeStatus::Pending);
            }
            with_draft(|draft| draft.begin(words, Instant::now()))?
        })?
    })
}

fn lease_result(result: Result<VaultNativeToken, VaultNativeStatus>) -> VaultNativeLeaseResult {
    match result {
        Ok(lease) => VaultNativeLeaseResult {
            status: VaultNativeStatus::Ok,
            lease,
        },
        Err(status) => VaultNativeLeaseResult::failure(status),
    }
}

fn buffer_result(result: Result<Zeroizing<Vec<u8>>, VaultNativeStatus>) -> VaultNativeFinishResult {
    match result {
        Ok(mut bytes) => VaultNativeFinishResult {
            status: VaultNativeStatus::Ok,
            response: into_buffer(std::mem::take(&mut *bytes)),
        },
        Err(status) => VaultNativeFinishResult::failure(status),
    }
}

/// Public English dictionary only; individual words are static public data.
#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_dictionary() -> VaultNativeFinishResult {
    let _network_entry = crate::network_api::entry();
    buffer_result(
        catch_unwind(|| {
            let mut bytes = Zeroizing::new(Vec::with_capacity(16 * 1024));
            for index in 0..2048 {
                bytes.extend_from_slice(
                    english_word(index)
                        .ok_or(VaultNativeStatus::Internal)?
                        .as_bytes(),
                );
                bytes.push(b'\n');
            }
            Ok(bytes)
        })
        .unwrap_or(Err(VaultNativeStatus::Internal)),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_create() -> VaultNativeLeaseResult {
    let _network_entry = crate::network_api::entry();
    lease_result(catch_unwind(|| begin(None)).unwrap_or(Err(VaultNativeStatus::Internal)))
}

/// # Safety
/// `input` must remain valid, readable, and unchanged for `len` bytes during
/// this call, with no concurrent mutation. The native caller clears it after
/// the call returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_custody_restore(
    input: *const u8,
    len: usize,
) -> VaultNativeLeaseResult {
    let _network_entry = crate::network_api::entry();
    lease_result(
        catch_unwind(AssertUnwindSafe(|| {
            if input.is_null() || len != WORD_COUNT * 2 {
                return Err(VaultNativeStatus::InvalidInput);
            }
            // SAFETY: The exact length was checked above, and the caller
            // contract keeps this region valid and unchanged without concurrent
            // mutation.
            let words = decode_words(
                unsafe { std::slice::from_raw_parts(input, len) },
                WORD_COUNT,
            )?;
            begin(Some(&words))
        }))
        .unwrap_or(Err(VaultNativeStatus::Internal)),
    )
}

/// Completes only the exact checksum-validated restore draft. Generated drafts
/// remain in the ordinary backup-confirmation flow.
#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_complete_restore(
    token: VaultNativeToken,
) -> VaultNativeFinishResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| {
        let draft = with_draft(|owner| owner.take_restore_completion(&token, Instant::now()))??;
        // Derivation holds no mutex, so background/reset can invalidate it.
        let payload = derive_restored_payload(draft);
        with_draft(|owner| owner.commit_confirmation(&token, payload, Instant::now()))?
    }))
    .unwrap_or_else(|_| {
        let _ = with_draft(|draft| draft.abort(&token, Instant::now()));
        Err(VaultNativeStatus::Internal)
    });
    buffer_result(result)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_words(token: VaultNativeToken) -> VaultNativeFinishResult {
    let _network_entry = crate::network_api::entry();
    buffer_result(
        catch_unwind(|| with_draft(|draft| draft.words(&token, Instant::now()))?)
            .unwrap_or(Err(VaultNativeStatus::Internal)),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_complete_creation(
    token: VaultNativeToken,
) -> VaultNativeFinishResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(|| {
        let draft = with_draft(|owner| owner.take_quiz_completion(&token, Instant::now()))??;
        let payload = draft
            .complete_backup_quiz()
            .and_then(|material| material.protected_payload())
            .map(|payload| Zeroizing::new(payload.to_vec()))
            .map_err(|_| VaultNativeStatus::Internal);
        with_draft(|owner| owner.commit_confirmation(&token, payload, Instant::now()))?
    })
    .unwrap_or_else(|_| {
        let _ = with_draft(|draft| draft.abort(&token, Instant::now()));
        Err(VaultNativeStatus::Internal)
    });
    buffer_result(result)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_quiz_begin(token: VaultNativeToken) -> VaultNativeFinishResult {
    let _network_entry = crate::network_api::entry();
    buffer_result(
        catch_unwind(|| {
            with_draft(|draft| {
                draft.quiz_payload(&token, Instant::now(), VaultDraft::begin_backup_quiz)
            })?
        })
        .unwrap_or(Err(VaultNativeStatus::Internal)),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_quiz_choose(
    token: VaultNativeToken,
    generation: u64,
    option_position: u8,
) -> VaultNativeFinishResult {
    let _network_entry = crate::network_api::entry();
    buffer_result(
        catch_unwind(|| {
            with_draft(|draft| {
                draft.quiz_payload(&token, Instant::now(), |phrase| {
                    phrase.choose_backup_word(generation, option_position)
                })
            })?
        })
        .unwrap_or(Err(VaultNativeStatus::Internal)),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_quiz_resume(
    token: VaultNativeToken,
    generation: u64,
) -> VaultNativeFinishResult {
    let _network_entry = crate::network_api::entry();
    buffer_result(
        catch_unwind(|| {
            with_draft(|draft| {
                draft.quiz_payload(&token, Instant::now(), |phrase| {
                    phrase.resume_backup_quiz(generation)
                })
            })?
        })
        .unwrap_or(Err(VaultNativeStatus::Internal)),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_quiz_return(token: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(|| with_draft(|draft| draft.quiz_return(&token, Instant::now())))
        .unwrap_or(Err(VaultNativeStatus::Internal))
        .unwrap_or(VaultNativeStatus::Internal)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_abort(token: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    if viewing_api::cleanup_if_poisoned() {
        return VaultNativeStatus::Internal;
    }
    catch_unwind(|| {
        with_draft(|draft| draft.abort(&token, Instant::now()))
            .unwrap_or(VaultNativeStatus::Internal)
    })
    .unwrap_or(VaultNativeStatus::Internal)
}
