use super::*;
use sha2::{Digest as _, Sha256};

#[test]
fn managed_lock_retires_generated_restored_and_confirming_recovery_leases() {
    let _global = crate::global_c_abi_test_guard();
    for stage in 0..3 {
        reset_draft();
        let begun = if stage == 0 {
            vault_custody_create()
        } else {
            let mut words = [0_u8; WORD_COUNT * 2];
            words[WORD_COUNT * 2 - 1] = 102;
            // SAFETY: The exact public fixture stays readable for the bounded call.
            unsafe { vault_custody_restore(words.as_ptr(), words.len()) }
        };
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        if stage == 2 {
            let draft =
                with_draft(|owner| owner.take_restore_completion(&begun.lease, Instant::now()))
                    .unwrap()
                    .unwrap();
            drop(draft);
        }
        assert!(has_draft(Instant::now()));
        let transition = viewing_api::vault_session_transition;
        let claim = transition(2, 0, 0);
        assert_eq!(claim.status, VaultNativeStatus::Ok);
        assert_eq!(transition(3, 1, claim.ticket).status, VaultNativeStatus::Ok);
        assert_eq!(
            transition(12, 2, claim.ticket).status,
            VaultNativeStatus::Ok
        );
        assert!(!has_draft(Instant::now()));
        let words = vault_custody_words(begun.lease.clone());
        let words_status = words.status;
        // SAFETY: This is the exact owned ABI buffer, released once without logging it.
        unsafe { crate::vault_mobile_free(words.response) };
        assert_eq!(words_status, VaultNativeStatus::InvalidLease);
        assert!(matches!(
            with_draft(|owner| owner.commit_confirmation(
                &begun.lease,
                Ok(Zeroizing::new(Vec::new())),
                Instant::now()
            ))
            .unwrap(),
            Err(VaultNativeStatus::InvalidLease)
        ));
        // Fresh recovery supersedes any undelivered old Lock receipt.
        let fresh = vault_custody_create();
        assert_eq!(fresh.status, VaultNativeStatus::Ok);
        assert_eq!(
            transition(12, 3, claim.ticket).status,
            VaultNativeStatus::ViewingStale
        );
        assert_eq!(
            transition(3, 3, claim.ticket).status,
            VaultNativeStatus::ViewingStale
        );
        let words = vault_custody_words(fresh.lease.clone());
        let words_status = words.status;
        // SAFETY: The fresh result owns this one allocation through this release.
        unsafe { crate::vault_mobile_free(words.response) };
        assert_eq!(words_status, VaultNativeStatus::Ok);
        assert_eq!(vault_custody_abort(fresh.lease), VaultNativeStatus::Ok);
    }
}

#[test]
fn managed_lock_fence_blocks_empty_recovery_admission_until_completion() {
    let _global = crate::global_c_abi_test_guard();
    reset_draft();
    let transition = viewing_api::vault_session_transition;
    let claim = transition(2, 0, 0);
    assert_eq!(claim.status, VaultNativeStatus::Ok);
    assert_eq!(vault_custody_create().status, VaultNativeStatus::Pending);
    assert_eq!(transition(3, 1, claim.ticket).status, VaultNativeStatus::Ok);
    let fresh = vault_custody_create();
    assert_eq!(fresh.status, VaultNativeStatus::Ok);
    assert_eq!(vault_custody_abort(fresh.lease), VaultNativeStatus::Ok);
}

#[cfg(any(target_arch = "aarch64", target_arch = "x86_64"))]
fn check_secret_source_slot_after_draft_transfer(restored: bool) {
    let _global = crate::global_c_abi_test_guard();
    reset_draft();
    let mut owner = DRAFT.get().unwrap().lock().unwrap();
    let now = Instant::now();
    let restore_words = words_from_entropy([0x42; 32]);
    let token = owner
        .begin(restored.then_some(restore_words.as_slice()), now)
        .unwrap();
    let words = packet_words(owner.words(&token, now).unwrap().as_slice());
    let entropy = Zeroizing::new(entropy_from_words(&words));
    let address = std::ptr::from_ref(&*owner).cast::<u8>();
    let length = std::mem::size_of_val(&*owner);
    let draft = if restored {
        owner.take_restore_completion(&token, now).unwrap()
    } else {
        finish_quiz(&mut owner, token.clone(), now);
        std::hint::black_box(&mut *owner);
        owner.take_quiz_completion(&token, now).unwrap()
    };
    let moved_words_match = draft.word_indices().unwrap().as_slice() == words.as_slice();
    // SAFETY: DRAFT's mutex still owns the original live allocation and
    // excludes mutation. The observer does not read a moved Rust value.
    let bytes = unsafe { crate::secret_memory::snapshot(address, length) };
    let residue = bytes
        .windows(entropy.len())
        .any(|value| value == entropy.as_slice());
    drop(owner);
    reset_draft();
    drop(draft);
    assert!(moved_words_match);
    assert!(
        !residue,
        "the original draft owner still contains moved entropy"
    );
}

#[cfg(any(target_arch = "aarch64", target_arch = "x86_64"))]
#[test]
fn secret_source_slot_is_clear_after_create_transfer() {
    check_secret_source_slot_after_draft_transfer(false);
}

#[cfg(any(target_arch = "aarch64", target_arch = "x86_64"))]
#[test]
fn secret_source_slot_is_clear_after_restore_transfer() {
    check_secret_source_slot_after_draft_transfer(true);
}

// Quarantine only the fixture's watched allocations until their post-drop bytes
// have been observed. Every other allocation uses System unchanged.
#[cfg(any(target_arch = "aarch64", target_arch = "x86_64"))]
pub(super) mod quiz_memory {
    use std::{
        alloc::{GlobalAlloc, Layout, System},
        cell::Cell,
    };

    use std::sync::atomic::{AtomicBool, AtomicPtr, AtomicUsize, Ordering};
    use zeroize::Zeroizing;

    static WATCHED: AtomicPtr<u8> = AtomicPtr::new(std::ptr::null_mut());
    static DEALLOCATED: AtomicBool = AtomicBool::new(false);
    static SIZE: AtomicUsize = AtomicUsize::new(0);
    static ALIGN: AtomicUsize = AtomicUsize::new(0);
    thread_local! {
        static NEXT: Cell<Option<Layout>> = const { Cell::new(None) };
    }

    fn observe_allocation(pointer: *mut u8, layout: Layout) {
        if pointer.is_null() {
            return;
        }
        let _ = NEXT.try_with(|next| {
            if next.get() == Some(layout) {
                next.set(None);
                SIZE.store(layout.size(), Ordering::Relaxed);
                ALIGN.store(layout.align(), Ordering::Relaxed);
                WATCHED.store(pointer, Ordering::Release);
            }
        });
    }

    pub(crate) struct RetainedRegion {
        _private: (),
    }
    impl RetainedRegion {
        pub(crate) fn capture<T>(layout: Layout, create: impl FnOnce() -> T) -> (T, Self) {
            assert!(
                WATCHED
                    .compare_exchange(
                        std::ptr::null_mut(),
                        std::ptr::dangling_mut(),
                        Ordering::AcqRel,
                        Ordering::Acquire
                    )
                    .is_ok(),
                "one memory observer at a time"
            );
            DEALLOCATED.store(false, Ordering::Release);
            let region = Self { _private: () };
            NEXT.with(|next| next.set(Some(layout)));
            let value = create();
            NEXT.with(|next| next.set(None));
            assert_ne!(
                WATCHED.load(Ordering::Acquire),
                std::ptr::dangling_mut(),
                "the fixture must allocate the exact observed region"
            );
            (value, region)
        }
        pub(crate) fn deallocation_requested(&self) -> bool {
            DEALLOCATED.load(Ordering::Acquire)
        }
        /// # Safety
        /// The fixture must exclude concurrent mutation and finish/join any worker
        /// that could erase this region before observing it.
        pub(crate) unsafe fn snapshot(&self) -> Zeroizing<Vec<u8>> {
            // SAFETY: System retains the region until this observer drops; the
            // caller excludes mutation. No moved-out Rust value is reconstructed.
            unsafe {
                crate::secret_memory::snapshot(
                    WATCHED.load(Ordering::Acquire),
                    SIZE.load(Ordering::Relaxed),
                )
            }
        }
    }
    impl Drop for RetainedRegion {
        fn drop(&mut self) {
            NEXT.with(|next| next.set(None));
            let pointer = WATCHED.swap(std::ptr::null_mut(), Ordering::AcqRel);
            if DEALLOCATED.swap(false, Ordering::AcqRel) {
                let layout = Layout::from_size_align(
                    SIZE.load(Ordering::Relaxed),
                    ALIGN.load(Ordering::Relaxed),
                )
                .unwrap();
                // SAFETY: The recorded owner already requested deallocation. This
                // exact region/layout was retained by the allocator, never reused.
                unsafe { System.dealloc(pointer, layout) };
            }
        }
    }

    #[derive(Clone, Copy, Default)]
    pub(super) struct Observed {
        pub capturing: bool,
        pub shown_allocations: usize,
        pub shown: usize,
        pub bank: usize,
        pub released: [usize; 2],
        layouts: [Option<Layout>; 2],
    }

    thread_local! {
        pub(super) static OBSERVED: Cell<Option<Observed>> = const { Cell::new(None) };
    }

    struct WatchedSystem;
    #[global_allocator]
    static ALLOCATOR: WatchedSystem = WatchedSystem;

    // SAFETY: Allocation requests go directly to System. Only allocations
    // owned by the current test's probe are retained after dealloc; its
    // guard releases them exactly once with the original allocator/layout.
    unsafe impl GlobalAlloc for WatchedSystem {
        unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
            // SAFETY: Forward the caller's valid allocation layout unchanged.
            let pointer = unsafe { System.alloc(layout) };
            observe_allocation(pointer, layout);
            if !pointer.is_null() && layout.size() == std::mem::size_of::<[u16; 5]>() {
                let _ = OBSERVED.try_with(|cell| {
                    if let Some(mut state) = cell.get()
                        && state.capturing
                    {
                        state.shown_allocations += 1;
                        state.shown = pointer as usize;
                        cell.set(Some(state));
                    }
                });
            }
            pointer
        }

        unsafe fn dealloc(&self, pointer: *mut u8, layout: Layout) {
            if WATCHED.load(Ordering::Acquire) == pointer {
                DEALLOCATED.store(true, Ordering::Release);
                return;
            }
            let retained = OBSERVED
                .try_with(|cell| {
                    let Some(mut state) = cell.get() else {
                        return false;
                    };
                    let slot = if pointer as usize == state.bank {
                        0
                    } else if pointer as usize == state.shown {
                        1
                    } else {
                        return false;
                    };
                    state.released[slot] += 1;
                    state.layouts[slot] = Some(layout);
                    cell.set(Some(state));
                    true
                })
                .unwrap_or(false);
            if !retained {
                // SAFETY: The unretained pointer/layout belongs to System.
                unsafe { System.dealloc(pointer, layout) };
            }
        }
    }

    pub(super) struct Probe;
    impl Probe {
        pub fn new() -> Self {
            OBSERVED.with(|cell| {
                assert!(cell.get().is_none());
                cell.set(Some(Observed {
                    capturing: true,
                    ..Observed::default()
                }));
            });
            Self
        }
    }
    impl Drop for Probe {
        fn drop(&mut self) {
            // Also retire a still-live draft after an assertion failure.
            super::reset_draft();
            let state = OBSERVED.with(|cell| cell.replace(None)).unwrap();
            for (pointer, layout) in [state.bank, state.shown].into_iter().zip(state.layouts) {
                if let Some(layout) = layout {
                    // SAFETY: System allocated this exact pointer/layout;
                    // the probe intercepted its release and kept it live.
                    // No Rust owner remains, and this is the sole release.
                    unsafe { System.dealloc(pointer as *mut u8, layout) };
                }
            }
        }
    }
}

#[cfg(any(target_arch = "aarch64", target_arch = "x86_64"))]
#[test]
fn mid_quiz_retirement_erases_live_distractors_and_active_options() {
    use quiz_memory::{OBSERVED, Probe};
    use vault_store::native_vault::BACKUP_QUIZ_OPTIONS;
    type Entry = Option<Zeroizing<[u16; BACKUP_QUIZ_OPTIONS - 1]>>;

    fn packet(result: VaultNativeFinishResult) -> Zeroizing<Vec<u8>> {
        assert_eq!(result.status, VaultNativeStatus::Ok);
        // SAFETY: A successful native result owns these initialized bytes
        // until the sole matching free below; this thread excludes mutation.
        let bytes = Zeroizing::new(unsafe {
            std::slice::from_raw_parts(result.response.data, result.response.len).to_vec()
        });
        // SAFETY: This is the exact unreleased result allocation.
        unsafe { vault_mobile_free(result.response) };
        bytes
    }

    let _global = crate::global_c_abi_test_guard();
    let stride = std::mem::size_of::<Entry>();
    let marker: Entry = Some(Zeroizing::new([0xA55A; BACKUP_QUIZ_OPTIONS - 1]));
    // SAFETY: The stack marker remains allocated and unmutated throughout
    // this architectural layout observation, including padding bytes.
    let layout =
        unsafe { crate::secret_memory::snapshot(std::ptr::from_ref(&marker).cast::<u8>(), stride) };
    let payload = (0..stride - 1)
        .find(|offset| layout[*offset..*offset + 2] == 0xA55Au16.to_ne_bytes())
        .unwrap();
    for abort in [true, false] {
        reset_draft();
        let _probe = Probe::new();
        let created = vault_custody_create();
        assert_eq!(created.status, VaultNativeStatus::Ok);
        OBSERVED.with(|cell| {
            let mut state = cell.get().unwrap();
            state.capturing = false;
            assert_eq!(
                state.shown_allocations, 1,
                "ambiguous active option allocation"
            );
            cell.set(Some(state));
        });
        let words = Zeroizing::new(packet_words(&packet(vault_custody_words(
            created.lease.clone(),
        ))));
        let mut current = packet(vault_custody_quiz_begin(created.lease.clone()));
        // Populate four positions, leaving the fourth challenge active.
        for index in 0..3 {
            assert_eq!(usize::from(current[2]), index);
            let generation = u64::from_be_bytes(current[4..12].try_into().unwrap());
            let answer = current[12..]
                .chunks_exact(2)
                .position(|option| u16::from_be_bytes(option.try_into().unwrap()) == words[index])
                .unwrap() as u8;
            current = packet(vault_custody_quiz_choose(
                created.lease.clone(),
                generation,
                answer,
            ));
        }
        assert_eq!(current[2], 3);
        let (bank, length) = with_draft(|owner| {
            let draft = &owner.pending.as_ref().unwrap().draft;
            assert!(!draft.backup_quiz_verified());
            draft.backup_quiz_bank_region_for_test()
        })
        .unwrap();
        assert_eq!(length, stride * WORD_COUNT);
        OBSERVED.with(|cell| {
            let mut state = cell.get().unwrap();
            state.bank = bank as usize;
            cell.set(Some(state));
        });
        let shown = OBSERVED.with(|cell| cell.get().unwrap().shown) as *const u8;
        // SAFETY: DRAFT still exclusively owns both live allocations; the
        // global ABI test guard excludes concurrent retirement or mutation.
        let before_bank = unsafe { crate::secret_memory::snapshot(bank, length) };
        // SAFETY: The probe recorded the sole ten-byte allocation made by
        // draft creation. Its exact current packet comparison below binds
        // the observer to the live active set; the draft is still alive.
        let before_shown = unsafe { crate::secret_memory::snapshot(shown, 10) };
        assert!(
            before_shown
                .chunks_exact(2)
                .zip(current[12..].chunks_exact(2))
                .all(
                    |(stored, wire)| u16::from_ne_bytes(stored.try_into().unwrap())
                        == u16::from_be_bytes(wire.try_into().unwrap())
                ),
            "observer must identify the populated active option owner"
        );
        assert!(before_shown.iter().any(|byte| *byte != 0));
        for index in 0..4 {
            let set = &before_bank[index * stride + payload..][..8];
            assert!(
                set.iter().any(|byte| *byte != 0),
                "bank entry must be populated"
            );
            assert!(
                !set.chunks_exact(2)
                    .any(|value| u16::from_ne_bytes(value.try_into().unwrap()) == words[index]),
                "a cached position retained its correct answer"
            );
        }
        if abort {
            assert_eq!(
                vault_custody_abort(created.lease.clone()),
                VaultNativeStatus::Ok
            );
        } else {
            drop(retire_draft());
        }
        let observed = OBSERVED.with(|cell| cell.get().unwrap());
        assert_eq!(
            observed.released,
            [1, 1],
            "retirement must destroy both owners exactly once"
        );
        // SAFETY: The probe intercepted deallocation and keeps both regions
        // allocated until its Drop. No Rust value is reconstructed or used
        // after Drop, and there is no surviving writer.
        let after_bank = unsafe { crate::secret_memory::snapshot(bank, length) };
        // SAFETY: The same quarantine/lifetime contract covers the shown set.
        let after_shown = unsafe { crate::secret_memory::snapshot(shown, 10) };
        assert!(
            after_shown.iter().all(|byte| *byte == 0),
            "active options were not erased"
        );
        for index in 0..4 {
            assert!(
                after_bank[index * stride + payload..][..8]
                    .iter()
                    .all(|byte| *byte == 0),
                "a retired distractor payload was not erased"
            );
        }
        let stale = vault_custody_quiz_resume(created.lease, 1);
        assert_eq!(stale.status, VaultNativeStatus::InvalidLease);
        // SAFETY: Release this exact native result once, even when empty.
        unsafe { vault_mobile_free(stale.response) };
    }
}

fn finish_quiz(owner: &mut DraftOwner, token: VaultNativeToken, now: Instant) {
    let words = packet_words(&owner.words(&token, now).unwrap());
    let mut state = owner
        .quiz_payload(&token, now, VaultDraft::begin_backup_quiz)
        .unwrap();
    for word in words {
        let generation = u64::from_be_bytes(state[4..12].try_into().unwrap());
        let position = state[12..]
            .chunks_exact(2)
            .position(|v| u16::from_be_bytes(v.try_into().unwrap()) == word)
            .unwrap() as u8;
        state = owner
            .quiz_payload(&token, now, |draft| {
                draft.choose_backup_word(generation, position)
            })
            .unwrap();
    }
    assert_eq!(
        state[1],
        vault_store::native_vault::BackupQuizOutcome::Complete as u8
    );
}

fn complete_creation(
    owner: &mut DraftOwner,
    token: VaultNativeToken,
    now: Instant,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    let draft = owner.take_quiz_completion(&token, now)?;
    owner.commit_confirmation(&token, derive_quiz_payload(draft), now)
}

fn complete_restore(
    owner: &mut DraftOwner,
    token: VaultNativeToken,
    now: Instant,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    let draft = owner.take_restore_completion(&token, now)?;
    let payload = derive_restored_payload(draft);
    owner.commit_confirmation(&token, payload, now)
}

fn words() -> Zeroizing<Vec<u16>> {
    let mut words = Zeroizing::new(vec![0; WORD_COUNT]);
    words[23] = 102;
    words
}

fn packet_words(bytes: &[u8]) -> [u16; WORD_COUNT] {
    assert_eq!(bytes.len(), WORD_COUNT * 2);
    let mut words = [0; WORD_COUNT];
    for (target, pair) in words.iter_mut().zip(bytes.chunks_exact(2)) {
        *target = u16::from_be_bytes([pair[0], pair[1]]);
    }
    words
}

fn entropy_from_words(words: &[u16; WORD_COUNT]) -> [u8; 32] {
    let mut entropy = [0; 32];
    for (index, word) in words.iter().enumerate() {
        for bit in 0..11 {
            let offset = index * 11 + bit;
            if offset < 256 {
                entropy[offset / 8] |= (((word >> (10 - bit)) & 1) as u8) << (7 - offset % 8);
            }
        }
    }
    let checksum = <[u8; 32]>::from(Sha256::digest(entropy));
    assert_eq!((words[23] & 0xff) as u8, checksum[0]);
    entropy
}

fn words_from_entropy(entropy: [u8; 32]) -> [u16; WORD_COUNT] {
    let checksum = <[u8; 32]>::from(Sha256::digest(entropy));
    let mut bits = [0; 33];
    bits[..32].copy_from_slice(&entropy);
    bits[32] = checksum[0];
    let mut words = [0; WORD_COUNT];
    for (index, target) in words.iter_mut().enumerate() {
        let mut word = 0u16;
        for bit in 0..11 {
            let offset = index * 11 + bit;
            word |= u16::from((bits[offset / 8] >> (7 - offset % 8)) & 1) << (10 - bit);
        }
        *target = word;
    }
    words
}

#[test]
fn backup_quiz_statuses_are_fixed() {
    assert_eq!(VaultNativeStatus::BackupMismatch as u32, 24);
    assert_eq!(VaultNativeStatus::BackupExhausted as u32, 25);
}

#[test]
fn backup_check_budget_is_nonconsuming_and_correct_third_is_idempotent() {
    let mut owner = DraftOwner::default();
    let now = Instant::now();
    let token = owner.begin(None, now).unwrap();
    assert_eq!(
        owner.take_quiz_completion(&token, now).err(),
        Some(VaultNativeStatus::BindingMismatch)
    );
    let words = packet_words(&owner.words(&token, now).unwrap());
    let mut state = owner
        .quiz_payload(&token, now, VaultDraft::begin_backup_quiz)
        .unwrap();
    for remaining in [2, 1] {
        let generation = u64::from_be_bytes(state[4..12].try_into().unwrap());
        let wrong = state[12..]
            .chunks_exact(2)
            .position(|v| u16::from_be_bytes(v.try_into().unwrap()) != words[0])
            .unwrap() as u8;
        state = owner
            .quiz_payload(&token, now, |d| d.choose_backup_word(generation, wrong))
            .unwrap();
        assert_eq!(state[3], remaining);
        assert_eq!(packet_words(&owner.words(&token, now).unwrap()), words);
        assert!(owner.confirming.is_none());
        assert!(owner.take_quiz_completion(&token, now).is_err());
    }
    for word in words {
        let generation = u64::from_be_bytes(state[4..12].try_into().unwrap());
        let correct = state[12..]
            .chunks_exact(2)
            .position(|v| u16::from_be_bytes(v.try_into().unwrap()) == word)
            .unwrap() as u8;
        state = owner
            .quiz_payload(&token, now, |d| d.choose_backup_word(generation, correct))
            .unwrap();
    }
    assert!(complete_creation(&mut owner, token.clone(), now).is_ok());
    assert_eq!(
        owner.take_quiz_completion(&token, now).err(),
        Some(VaultNativeStatus::InvalidLease)
    );
}

#[test]
fn exhausted_and_stale_checks_cannot_reset_a_replacement() {
    let mut owner = DraftOwner::default();
    let now = Instant::now();
    let token = owner.begin(None, now).unwrap();
    let words = packet_words(&owner.words(&token, now).unwrap());
    let mut state = owner
        .quiz_payload(&token, now, VaultDraft::begin_backup_quiz)
        .unwrap();
    for remaining in [2, 1, 0] {
        let generation = u64::from_be_bytes(state[4..12].try_into().unwrap());
        let wrong = state[12..]
            .chunks_exact(2)
            .position(|v| u16::from_be_bytes(v.try_into().unwrap()) != words[0])
            .unwrap() as u8;
        state = owner
            .quiz_payload(&token, now, |d| d.choose_backup_word(generation, wrong))
            .unwrap();
        assert_eq!(state[3], remaining);
    }
    assert!(owner.take_quiz_completion(&token, now).is_err());
    assert_eq!(owner.abort(&token, now), VaultNativeStatus::Ok);
    let next = owner.begin(None, now).unwrap();
    assert!(
        owner
            .quiz_payload(&token, now, VaultDraft::begin_backup_quiz)
            .is_err()
    );
    assert_eq!(owner.abort(&token, now), VaultNativeStatus::InvalidLease);
    finish_quiz(&mut owner, next.clone(), now);
    assert!(complete_creation(&mut owner, next, now).is_ok());
}

#[test]
fn draft_confirmation_is_one_use_and_stale_tokens_preserve_replacement() {
    let mut owner = DraftOwner::default();
    let now = Instant::now();
    let token = owner.begin(None, now).unwrap();
    assert_eq!(
        owner.begin(None, now).err(),
        Some(VaultNativeStatus::Pending)
    );
    finish_quiz(&mut owner, token.clone(), now);
    let payload = complete_creation(&mut owner, token.clone(), now).unwrap();
    assert_eq!(payload.len(), PAYLOAD_BYTES);
    assert!(VaultMaterial::from_protected_payload(&payload).is_ok());
    assert_eq!(
        complete_creation(&mut owner, token.clone(), now).err(),
        Some(VaultNativeStatus::InvalidLease)
    );
    let next = owner.begin(None, now).unwrap();
    assert_eq!(owner.abort(&token, now), VaultNativeStatus::InvalidLease);
    assert_eq!(
        owner.words(&token, now).err(),
        Some(VaultNativeStatus::InvalidLease)
    );
    assert!(owner.words(&next, now).is_ok());
    assert_eq!(owner.abort(&next, now), VaultNativeStatus::Ok);
}

#[test]
fn restore_completion_is_one_use_and_creation_drafts_cannot_bypass_confirmation() {
    let now = Instant::now();
    let mut owner = DraftOwner::default();
    let words = words();
    let restored = owner.begin(Some(&words), now).unwrap();
    assert_eq!(
        owner
            .quiz_payload(&restored, now, VaultDraft::begin_backup_quiz)
            .err(),
        Some(VaultNativeStatus::BindingMismatch)
    );
    assert_eq!(
        owner.take_quiz_completion(&restored, now).err(),
        Some(VaultNativeStatus::BindingMismatch)
    );
    let payload = complete_restore(&mut owner, restored.clone(), now).unwrap();
    assert_eq!(payload.len(), PAYLOAD_BYTES);
    assert!(VaultMaterial::from_protected_payload(&payload).is_ok());
    assert_eq!(
        complete_restore(&mut owner, restored, now).err(),
        Some(VaultNativeStatus::InvalidLease)
    );

    let generated = owner.begin(None, now).unwrap();
    assert_eq!(
        owner.take_restore_completion(&generated, now).err(),
        Some(VaultNativeStatus::BindingMismatch)
    );
    assert!(
        owner
            .quiz_payload(&generated, now, VaultDraft::begin_backup_quiz)
            .is_ok()
    );
    assert_eq!(owner.abort(&generated, now), VaultNativeStatus::Ok);
}

#[test]
fn restore_completion_uses_a_fresh_bounded_confirmation_and_cancels_before_publication() {
    let now = Instant::now();
    let mut owner = DraftOwner::default();
    let mut invalid = words();
    invalid[23] ^= 1;
    assert_eq!(
        owner.begin(Some(&invalid), now).err(),
        Some(VaultNativeStatus::InvalidInput)
    );

    let delayed = owner.begin(Some(&words()), now).unwrap();
    let submitted_at = now + DRAFT_TIMEOUT + Duration::from_secs(1);
    let draft = owner
        .take_restore_completion(&delayed, submitted_at)
        .unwrap();
    let confirming = owner.confirming.as_ref().unwrap();
    assert_eq!(confirming.opened_at, submitted_at);
    assert_eq!(confirming.timeout, DRAFT_TIMEOUT);
    assert!(!owner.expire(submitted_at + DRAFT_TIMEOUT - Duration::from_nanos(1)));
    assert!(owner.expire(submitted_at + DRAFT_TIMEOUT));
    assert_eq!(
        owner
            .commit_confirmation(&delayed, derive_restored_payload(draft), submitted_at)
            .err(),
        Some(VaultNativeStatus::InvalidLease)
    );

    let cancelled = owner.begin(Some(&words()), now).unwrap();
    let draft = owner.take_restore_completion(&cancelled, now).unwrap();
    let payload = derive_restored_payload(draft);
    assert_eq!(owner.abort(&cancelled, now), VaultNativeStatus::Ok);
    assert_eq!(
        owner.commit_confirmation(&cancelled, payload, now).err(),
        Some(VaultNativeStatus::InvalidLease)
    );
    assert!(owner.pending.is_none());
    assert!(owner.confirming.is_none());
}

#[test]
fn restore_completion_c_abi_returns_the_exact_payload_and_preserves_creation_challenge() {
    let _global = crate::global_c_abi_test_guard();
    reset_draft();
    let encoded = Zeroizing::new(
        words()
            .iter()
            .flat_map(|word| word.to_be_bytes())
            .collect::<Vec<_>>(),
    );
    // SAFETY: The encoded 24-word region remains readable for the call.
    let restored = unsafe { vault_custody_restore(encoded.as_ptr(), encoded.len()) };
    assert_eq!(restored.status, VaultNativeStatus::Ok);
    let obsolete_challenge = vault_custody_quiz_begin(restored.lease.clone());
    assert_eq!(
        obsolete_challenge.status,
        VaultNativeStatus::BindingMismatch
    );
    assert!(obsolete_challenge.response.data.is_null());
    assert_eq!(obsolete_challenge.response.len, 0);
    let completed = vault_custody_complete_restore(restored.lease.clone());
    assert_eq!(completed.status, VaultNativeStatus::Ok);
    assert_eq!(completed.response.len, PAYLOAD_BYTES);
    let payload = unsafe {
        std::slice::from_raw_parts(completed.response.data, completed.response.len).to_vec()
    };
    unsafe { vault_mobile_free(completed.response) };
    assert!(VaultMaterial::from_protected_payload(&payload).is_ok());
    let replay = vault_custody_complete_restore(restored.lease);
    assert_eq!(replay.status, VaultNativeStatus::InvalidLease);
    assert!(replay.response.data.is_null());
    assert_eq!(replay.response.len, 0);

    let created = vault_custody_create();
    assert_eq!(created.status, VaultNativeStatus::Ok);
    let bypass = vault_custody_complete_restore(created.lease.clone());
    assert_eq!(bypass.status, VaultNativeStatus::BindingMismatch);
    assert!(bypass.response.data.is_null());
    assert_eq!(bypass.response.len, 0);
    let challenge = vault_custody_quiz_begin(created.lease.clone());
    assert_eq!(challenge.status, VaultNativeStatus::Ok);
    assert_eq!(challenge.response.len, 22);
    unsafe { vault_mobile_free(challenge.response) };
    assert_eq!(vault_custody_abort(created.lease), VaultNativeStatus::Ok);
    reset_draft();
}

#[test]
fn wrong_confirmation_untimed_pending_and_reset_drop_secret_drafts() {
    let mut owner = DraftOwner::default();
    let now = Instant::now();
    let token = owner.begin(None, now).unwrap();
    assert_eq!(
        complete_creation(&mut owner, token.clone(), now).err(),
        Some(VaultNativeStatus::BindingMismatch)
    );
    assert!(owner.pending.is_some());
    let later = now + DRAFT_TIMEOUT + Duration::from_secs(1);
    assert!(owner.words(&token, later).is_ok());
    assert_eq!(owner.abort(&token, later), VaultNativeStatus::Ok);
    let token = owner.begin(None, later).unwrap();
    owner.reset();
    assert_eq!(
        owner.words(&token, later).err(),
        Some(VaultNativeStatus::InvalidLease)
    );
}

#[test]
fn word_packets_have_exact_lengths_and_ranges() {
    assert_eq!(decode_words(&[0; 48], 24).unwrap().len(), 24);
    assert!(decode_words(&[0; 47], 24).is_err());
    assert!(decode_words(&[0; 49], 24).is_err());
    assert!(decode_words(&[8, 0], 1).is_err());
    assert_eq!(*decode_words(&[7, 255], 1).unwrap(), vec![2047]);
}

#[test]
fn reset_abort_and_timeout_withhold_inflight_confirmation_and_preserve_newer_draft() {
    for interruption in 0..3 {
        let mut owner = DraftOwner::default();
        let now = Instant::now();
        let token = owner.begin(None, now).unwrap();
        finish_quiz(&mut owner, token.clone(), now);
        let draft = owner.take_quiz_completion(&token, now).unwrap();
        assert_eq!(
            owner.take_quiz_completion(&token, now).err(),
            Some(VaultNativeStatus::Pending)
        );
        assert_eq!(
            owner.begin(None, now).err(),
            Some(VaultNativeStatus::Pending)
        );
        let later = if interruption == 2 {
            now + DRAFT_TIMEOUT
        } else {
            now
        };
        match interruption {
            0 => owner.reset(),
            1 => assert_eq!(owner.abort(&token, now), VaultNativeStatus::Ok),
            _ => assert!(owner.expire(later)),
        }
        let next = owner.begin(None, later).unwrap();
        let payload = derive_quiz_payload(draft);
        assert_eq!(
            owner.commit_confirmation(&token, payload, later).err(),
            Some(VaultNativeStatus::InvalidLease)
        );
        assert!(owner.words(&next, later).is_ok());
    }
}

#[test]
fn generated_confirmation_starts_a_fresh_subordinate_300_second_bound() {
    let now = Instant::now();
    let mut owner = DraftOwner::default();
    let token = owner.begin(None, now).unwrap();
    let submitted = now + DRAFT_TIMEOUT + Duration::from_secs(1);
    finish_quiz(&mut owner, token.clone(), submitted);
    let _draft = owner.take_quiz_completion(&token, submitted).unwrap();
    let confirming = owner.confirming.as_ref().unwrap();
    assert_eq!(confirming.opened_at, submitted);
    assert_eq!(confirming.timeout, DRAFT_TIMEOUT);
    assert!(!owner.expire(submitted + DRAFT_TIMEOUT - Duration::from_nanos(1)));
    assert!(owner.expire(submitted + DRAFT_TIMEOUT));
}
