//! Stateless offline recovery-phrase check against the active base vault's
//! 32-byte ZIP-32 seed fingerprint.
//!
//! No stored custody material is decrypted or read from disk, and no viewing
//! lock is held while PBKDF2 executes. Every secret-bearing buffer is zeroized
//! on return.

use super::*;
use vizor_vault_store::native_vault::{
    RecoveryPhraseCheck, WORD_COUNT, verify_recovery_words_against_fingerprint,
};

pub const VAULT_RECOVERY_CHECK_VERDICT_NONE: u32 = 0;
pub const VAULT_RECOVERY_CHECK_VERDICT_MATCHED: u32 = 1;
pub const VAULT_RECOVERY_CHECK_VERDICT_MISMATCH: u32 = 2;
pub const VAULT_RECOVERY_CHECK_VERDICT_INVALID_WORDS: u32 = 3;

const INDICES_BYTES: usize = WORD_COUNT * 2;

#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct VaultRecoveryCheckResult {
    pub status: VaultNativeStatus,
    pub verdict: u32,
}

impl VaultRecoveryCheckResult {
    fn failure(status: VaultNativeStatus) -> Self {
        Self {
            status,
            verdict: VAULT_RECOVERY_CHECK_VERDICT_NONE,
        }
    }

    fn verdict(verdict: u32) -> Self {
        Self {
            status: VaultNativeStatus::Ok,
            verdict,
        }
    }
}

fn parse_word_indices(bytes: &[u8]) -> Result<Zeroizing<[u16; WORD_COUNT]>, VaultNativeStatus> {
    if bytes.len() != INDICES_BYTES {
        return Err(VaultNativeStatus::InvalidInput);
    }
    let mut words = Zeroizing::new([0u16; WORD_COUNT]);
    for (slot, pair) in words.iter_mut().zip(bytes.chunks_exact(2)) {
        let word = u16::from_be_bytes([pair[0], pair[1]]);
        if word >= 2048 {
            return Err(VaultNativeStatus::InvalidInput);
        }
        *slot = word;
    }
    Ok(words)
}

struct BaseTarget {
    generation: u64,
    wallet_epoch: u64,
    cover_epoch: u64,
    identity: Arc<VaultProcessViewingIdentity>,
}

fn base_target() -> Result<BaseTarget, VaultNativeStatus> {
    let owner = healthy_lock()?;
    if owner.lifecycle.session_control.cleanup_faulted() {
        return Err(VaultNativeStatus::Internal);
    }
    if owner.selection.active_hidden.is_some() {
        return Err(VaultNativeStatus::ViewingUnavailable);
    }
    if selection_mutation_pending(&owner) {
        return Err(VaultNativeStatus::Pending);
    }
    if owner.selection.generation == 0 || owner.selection.wallet.is_none() {
        return Err(VaultNativeStatus::ViewingUnavailable);
    }
    Ok(BaseTarget {
        generation: owner.selection.generation,
        wallet_epoch: owner.selection.wallet_epoch,
        cover_epoch: owner
            .lifecycle
            .privacy_cover
            .uncovered_open_epoch()
            .ok_or(VaultNativeStatus::ViewingUnavailable)?,
        identity: owner
            .selection
            .base_ready
            .clone()
            .ok_or(VaultNativeStatus::ViewingUnavailable)?,
    })
}

fn verify_current_base(
    words: Zeroizing<[u16; WORD_COUNT]>,
    verify: impl FnOnce(
        &[u8; 32],
        &[u16; WORD_COUNT],
    ) -> Result<RecoveryPhraseCheck, vizor_vault_store::native_vault::VaultError>,
) -> Result<VaultRecoveryCheckResult, VaultNativeStatus> {
    let target = base_target()?;
    let expected = Zeroizing::new(
        target
            .identity
            .signing_account()
            .transparent_context()
            .seed_fingerprint(),
    );
    let check = verify(&expected, &words).map_err(|_| VaultNativeStatus::Internal)?;
    drop(words);
    drop(expected);

    let current = base_target().map_err(|status| match status {
        VaultNativeStatus::Pending | VaultNativeStatus::ViewingUnavailable => {
            VaultNativeStatus::ViewingStale
        }
        other => other,
    })?;
    if current.generation != target.generation
        || current.wallet_epoch != target.wallet_epoch
        || current.cover_epoch != target.cover_epoch
        || !Arc::ptr_eq(&current.identity, &target.identity)
    {
        return Err(VaultNativeStatus::ViewingStale);
    }

    let verdict = match check {
        RecoveryPhraseCheck::Matched => VAULT_RECOVERY_CHECK_VERDICT_MATCHED,
        RecoveryPhraseCheck::Mismatch => VAULT_RECOVERY_CHECK_VERDICT_MISMATCH,
        RecoveryPhraseCheck::InvalidWords => VAULT_RECOVERY_CHECK_VERDICT_INVALID_WORDS,
    };
    Ok(VaultRecoveryCheckResult::verdict(verdict))
}

/// Checks 24 big-endian BIP-39 word indices (48 bytes) against the active
/// unlocked base vault's ZIP-32 seed fingerprint. Refuses when locked, faulted,
/// transitioning, covered, or when a passphrase account is open.
///
/// # Safety
/// `indices` must be readable and unchanged for `indices_len` bytes for the
/// duration of this call. The caller remains responsible for erasing `indices`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_recovery_check_verify(
    indices: *const u8,
    indices_len: usize,
) -> VaultRecoveryCheckResult {
    crate::ffi_guard(
        || {
            let _entry = crate::network_api::entry();
            if indices.is_null() || indices_len != INDICES_BYTES {
                return VaultRecoveryCheckResult::failure(VaultNativeStatus::InvalidInput);
            }
            // SAFETY: Caller guarantees `indices` is valid for `INDICES_BYTES`.
            let slice = unsafe { std::slice::from_raw_parts(indices, indices_len) };
            let words = match parse_word_indices(slice) {
                Ok(words) => words,
                Err(status) => return VaultRecoveryCheckResult::failure(status),
            };
            verify_current_base(words, verify_recovery_words_against_fingerprint)
                .unwrap_or_else(VaultRecoveryCheckResult::failure)
        },
        || VaultRecoveryCheckResult::failure(VaultNativeStatus::Internal),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use vizor_vault_store::native_vault::VaultDraft;

    fn encode_indices(words: &[u16; WORD_COUNT]) -> Zeroizing<[u8; INDICES_BYTES]> {
        let mut out = Zeroizing::new([0u8; INDICES_BYTES]);
        for (index, &word) in words.iter().enumerate() {
            let pair = word.to_be_bytes();
            out[index * 2] = pair[0];
            out[index * 2 + 1] = pair[1];
        }
        out
    }

    fn base_words() -> Zeroizing<[u16; WORD_COUNT]> {
        let mut words = Zeroizing::new([0u16; WORD_COUNT]);
        words[23] = 102;
        words
    }

    fn payload_for_words(words: &[u16; WORD_COUNT]) -> Zeroizing<Vec<u8>> {
        let draft = VaultDraft::restore_for_network(words.as_slice(), NetworkId::Mainnet).unwrap();
        Zeroizing::new(
            draft
                .complete_restore()
                .unwrap()
                .protected_payload()
                .unwrap()
                .to_vec(),
        )
    }

    fn uncover() {
        use super::privacy::*;
        let safe = OS_SAFE | SURFACES_SAFE;
        let cover = vault_privacy_transition(BIND, 0, INVENTORY_OCCUPIED | ATTACH, 0, 0, 0);
        assert_eq!(cover.state, State::Open as u32);
        for (event, facts, expected) in [
            (READY, safe, Reply::Remove),
            (REMOVED, safe | DID_REMOVE, Reply::Released),
        ] {
            let result = vault_privacy_transition(
                event,
                cover.owner,
                facts,
                cover.cover_epoch,
                cover.selection_epoch,
                cover.state,
            );
            assert_eq!(result.reply, expected as u32);
        }
    }

    #[test]
    fn covered_or_changed_selection_cannot_publish_a_verdict() {
        let _global = crate::global_c_abi_test_guard();
        crate::install_viewing_for_test(&payload_for_words(&base_words()));
        wallet_selection::select_public_wallet_for_test();
        assert_eq!(
            verify_current_base(base_words(), |_, _| panic!("covered")),
            Err(VaultNativeStatus::ViewingUnavailable)
        );
        uncover();
        assert_eq!(
            verify_current_base(base_words(), |expected, words| {
                assert!(owner_lock_free_for_test());
                let result = verify_recovery_words_against_fingerprint(expected, words);
                owner().lock().unwrap().selection.generation += 1;
                result
            }),
            Err(VaultNativeStatus::ViewingStale)
        );
        assert_eq!(
            verify_current_base(base_words(), |_, _| {
                uncover();
                Ok(RecoveryPhraseCheck::InvalidWords)
            }),
            Err(VaultNativeStatus::ViewingStale)
        );
    }

    #[test]
    fn replacing_the_identity_or_requesting_lock_suppresses_an_in_flight_match() {
        let _global = crate::global_c_abi_test_guard();
        crate::install_viewing_for_test(&payload_for_words(&base_words()));
        wallet_selection::select_public_wallet_for_test();
        uncover();
        let replacement =
            VaultDraft::restore_for_network(base_words().as_slice(), NetworkId::Mainnet)
                .unwrap()
                .complete_restore()
                .unwrap()
                .into_process_viewing_identity()
                .unwrap();
        assert_eq!(
            verify_current_base(base_words(), |_, _| {
                owner().lock().unwrap().selection.base_ready = Some(Arc::new(replacement));
                Ok(RecoveryPhraseCheck::Matched)
            }),
            Err(VaultNativeStatus::ViewingStale)
        );
        assert_eq!(
            verify_current_base(base_words(), |_, _| {
                wallet_selection::request_lock_for_test();
                Ok(RecoveryPhraseCheck::Matched)
            }),
            Err(VaultNativeStatus::ViewingStale)
        );
    }

    #[test]
    fn matches_mismatches_and_reports_invalid_words_for_unlocked_base_vault() {
        let _global = crate::global_c_abi_test_guard();
        let words = base_words();
        let payload = payload_for_words(&words);
        crate::install_viewing_for_test(&payload);
        wallet_selection::select_public_wallet_for_test();
        uncover();

        let encoded = encode_indices(&words);
        let matched = unsafe { vault_recovery_check_verify(encoded.as_ptr(), encoded.len()) };
        assert_eq!(
            matched,
            VaultRecoveryCheckResult::verdict(VAULT_RECOVERY_CHECK_VERDICT_MATCHED)
        );

        let other = VaultDraft::generate().unwrap().word_indices().unwrap();
        let other_encoded = encode_indices(&other);
        let mismatched =
            unsafe { vault_recovery_check_verify(other_encoded.as_ptr(), other_encoded.len()) };
        assert_eq!(
            mismatched,
            VaultRecoveryCheckResult::verdict(VAULT_RECOVERY_CHECK_VERDICT_MISMATCH)
        );

        let mut bad_checksum = base_words();
        bad_checksum[23] ^= 1;
        let bad_encoded = encode_indices(&bad_checksum);
        let invalid =
            unsafe { vault_recovery_check_verify(bad_encoded.as_ptr(), bad_encoded.len()) };
        assert_eq!(
            invalid,
            VaultRecoveryCheckResult::verdict(VAULT_RECOVERY_CHECK_VERDICT_INVALID_WORDS)
        );
    }

    #[test]
    fn rejects_invalid_inputs_locked_vault_passphrase_account_and_cleanup_fault() {
        let _global = crate::global_c_abi_test_guard();
        let words = base_words();
        let encoded = encode_indices(&words);

        // Null or wrong length fails closed with InvalidInput.
        assert_eq!(
            unsafe { vault_recovery_check_verify(ptr::null(), INDICES_BYTES) },
            VaultRecoveryCheckResult::failure(VaultNativeStatus::InvalidInput)
        );
        assert_eq!(
            unsafe { vault_recovery_check_verify(encoded.as_ptr(), INDICES_BYTES - 2) },
            VaultRecoveryCheckResult::failure(VaultNativeStatus::InvalidInput)
        );

        // Out-of-range word index (>= 2048) fails closed with InvalidInput.
        let mut out_of_range = encode_indices(&words);
        out_of_range[0] = 8;
        out_of_range[1] = 0;
        assert_eq!(
            unsafe { vault_recovery_check_verify(out_of_range.as_ptr(), out_of_range.len()) },
            VaultRecoveryCheckResult::failure(VaultNativeStatus::InvalidInput)
        );

        // Locked vault (no base viewing identity installed) fails closed.
        assert_eq!(
            unsafe { vault_recovery_check_verify(encoded.as_ptr(), encoded.len()) },
            VaultRecoveryCheckResult::failure(VaultNativeStatus::ViewingUnavailable)
        );

        // Passphrase account open refuses base passphrase check.
        let payload = payload_for_words(&words);
        crate::install_viewing_for_test(&payload);
        wallet_selection::select_public_wallet_for_test();
        uncover();
        let begin = vault_passphrase_context_begin();
        assert_eq!(begin.status, VaultNativeStatus::Ok);
        let phrase = b"public test passphrase";
        assert_eq!(
            unsafe {
                vault_passphrase_context_submit(
                    begin.context.clone(),
                    phrase.as_ptr(),
                    phrase.len(),
                    phrase.as_ptr(),
                    phrase.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            unsafe {
                vault_custody_passphrase_context_prepare(
                    begin.context.clone(),
                    payload.as_ptr(),
                    payload.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_passphrase_context_commit(begin.context),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            unsafe { vault_recovery_check_verify(encoded.as_ptr(), encoded.len()) },
            VaultRecoveryCheckResult::failure(VaultNativeStatus::ViewingUnavailable)
        );

        // Cleanup fault refuses with Internal.
        owner()
            .lock()
            .unwrap()
            .lifecycle
            .session_control
            .report_cleanup_fault();
        assert_eq!(
            unsafe { vault_recovery_check_verify(encoded.as_ptr(), encoded.len()) },
            VaultRecoveryCheckResult::failure(VaultNativeStatus::Internal)
        );
    }
}
