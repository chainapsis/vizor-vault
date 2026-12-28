use super::*;
use crate::vault_api::RetainedRegion;
use std::alloc::Layout;
use std::sync::Weak;
use vizor_vault_store::multi_wallet::{
    AttemptBudget, AttemptKind, Clock, Passcode, RootRecord, VaultDocument, WalletPlaintext,
};

struct Fixture {
    region: RetainedRegion,
    wallet: Weak<vizor_vault_store::multi_wallet::SelectedWallet>,
    base: Weak<VaultProcessViewingIdentity>,
    hidden: Weak<VaultProcessViewingIdentity>,
    authorization: Weak<HiddenAuthorization>,
}

fn fixture() -> Fixture {
    let payload = payload();
    crate::install_viewing_for_test(&payload);
    let mut words = Zeroizing::new([0_u16; WORD_COUNT]);
    words[23] = 102;
    let material = VaultDraft::restore_for_network(words.as_slice(), NetworkId::Mainnet)
        .unwrap()
        .complete_restore()
        .unwrap();
    let root = RootRecord::generate().unwrap();
    let mut document = VaultDocument::empty(&root).unwrap();
    let now = Clock {
        boot: [1; 16],
        milliseconds: 0,
    };
    let mut budget = AttemptBudget::fresh(root.store_id(), now);
    let reservation = budget.begin(AttemptKind::Duplicate, now, &root).unwrap();
    let checkpoint = reservation.checkpoint().to_vec();
    let mut attempt = budget
        .acknowledge_reserved(reservation, &checkpoint)
        .unwrap();
    let plain = WalletPlaintext::from_material(material, "Public fixture", 1).unwrap();
    let (selected, plain) = document
        .add_opened(
            &Passcode::from_digits(b"012345").unwrap(),
            plain,
            &mut attempt,
        )
        .unwrap()
        .into_parts();
    drop(plain);
    budget.complete(attempt, now).unwrap();
    {
        let mut owner = owner().lock().unwrap();
        owner.selection.wallet = Some(Arc::new(selected));
        owner.selection.wallet_identity = owner.selection.base_ready.clone();
    }
    // NativePassphrase allocates one fixed 1,024-byte normalization buffer.
    // The first candidate is the one retained by the hidden authorization.
    let ((), region) = RetainedRegion::capture(Layout::from_size_align(1024, 1).unwrap(), || {
        open_hidden(&payload)
    });
    let owner = owner().lock().unwrap();
    let hidden = owner.selection.active_hidden.as_ref().unwrap();
    let fixture = Fixture {
        region,
        wallet: Arc::downgrade(owner.selection.wallet.as_ref().unwrap()),
        base: Arc::downgrade(owner.selection.base_ready.as_ref().unwrap()),
        hidden: Arc::downgrade(&hidden.identity),
        authorization: Arc::downgrade(&hidden.authorization),
    };
    // SAFETY: The completed fixture has no concurrent worker or mutation.
    let bytes = unsafe { fixture.region.snapshot() };
    assert!(
        bytes
            .windows(b"public transition fixture".len())
            .any(|s| s == b"public transition fixture")
    );
    drop(owner);
    fixture
}

fn assert_erased(fixture: &Fixture) {
    let cleared = {
        let owner = owner().lock().unwrap();
        owner.selection.wallet.is_none()
            && owner.selection.wallet_identity.is_none()
            && owner.selection.base_ready.is_none()
            && owner.selection.pending_hidden.is_none()
            && owner.selection.active_hidden.is_none()
            && owner.selection.closing_hidden.is_none()
    };
    // SAFETY: The test has synchronously released its last worker/borrow; the
    // allocator retains the observed region even after its owner drops.
    let bytes = unsafe { fixture.region.snapshot() };
    assert!(
        cleared
            && fixture.wallet.strong_count() == 0
            && fixture.base.strong_count() == 0
            && fixture.hidden.strong_count() == 0
            && fixture.authorization.strong_count() == 0
            && fixture.region.deallocation_requested()
            && bytes.iter().all(|byte| *byte == 0),
        "failed Lock must release its owned roots and erase the retained passphrase allocation"
    );
}

fn signing_claim() -> impl Sized {
    let mut owner = owner().lock().unwrap();
    let authorization = selected_authorization_claim(&owner, owner.selection.generation).unwrap();
    round_api::arm_worker_for_test(
        &mut owner,
        authorization.identity_arc(),
        Some(authorization),
    )
}

#[test]
fn memory_observer_checks_normal_lock_erasure_before_system_release() {
    let _global = crate::global_c_abi_test_guard();
    let fixture = fixture();
    let lock = lock_claim(0);
    drain_lock(lock, 1);
    assert_erased(&fixture);
}

#[test]
fn failed_lock_pays_retirement_when_the_signing_claim_releases() {
    let _global = crate::global_c_abi_test_guard();
    let fixture = fixture();
    let claim = signing_claim();
    let lock = lock_claim(0);
    assert_eq!(
        call(SESSION_LOCK_STEP, DRAIN_BUDGET_MS, lock).status,
        VaultNativeStatus::Expired
    );
    assert_ne!(
        call(SESSION_ADMISSION_BEGIN, DRAIN_BUDGET_MS, 0).status,
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Pending);
    drop(claim);
    assert_erased(&fixture);
    let failed = call(SESSION_STATE, 0, 0);
    assert_ne!(failed.flags & SESSION_LOCK_PENDING, 0);
    assert_ne!(failed.flags & SESSION_LOCK_FAILURE, 0);
    assert_eq!(failed.flags & SESSION_LOCK_IN_FLIGHT, 0);
    assert_eq!(
        call(SESSION_LOCK_RECEIPT, 0, lock).status,
        VaultNativeStatus::ViewingStale
    );
    let retry = lock_claim(DRAIN_BUDGET_MS + 1);
    drain_lock(retry, DRAIN_BUDGET_MS + 2);
}

fn run_paused<T>(
    fence: &OnceLock<(Mutex<Pause>, std::sync::Condvar)>,
    worker: impl FnOnce() -> VaultNativeStatus + Send + 'static,
    while_paused: impl FnOnce() -> T,
) -> (VaultNativeStatus, T) {
    let (state, wake) = fence.get_or_init(Default::default);
    *state.lock().unwrap() = Pause {
        armed: true,
        ..Pause::default()
    };
    let worker = std::thread::spawn(worker);
    let (observed, timed) = wake
        .wait_timeout_while(state.lock().unwrap(), Duration::from_secs(3), |s| {
            !s.reached
        })
        .unwrap();
    drop(observed);
    assert!(!timed.timed_out());
    let result = while_paused();
    state.lock().unwrap().released = true;
    wake.notify_all();
    (worker.join().unwrap(), result)
}

#[test]
fn late_retirement_preserves_the_successor_recovery_draft() {
    let _global = crate::global_c_abi_test_guard();
    let admission = call(SESSION_ADMISSION_BEGIN, 0, 0);
    assert_eq!(admission.status, VaultNativeStatus::Ok);
    let lock = lock_claim(0);
    assert_eq!(
        call(SESSION_LOCK_FAILED, 1, lock).status,
        VaultNativeStatus::Ok
    );
    let (status, fresh) = run_paused(
        &RETIRED_GATE_DROPPED,
        move || call(SESSION_ADMISSION_END, 2, admission.ticket).status,
        || {
            drain_lock(lock_claim(3), 4);
            crate::vault_custody_create()
        },
    );
    assert_eq!(status, VaultNativeStatus::Ok);
    assert_eq!(fresh.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_custody_abort(fresh.lease),
        VaultNativeStatus::Ok
    );
}

#[test]
fn viewing_invalidation_during_retirement_keeps_the_final_claim_responsible() {
    let _global = crate::global_c_abi_test_guard();
    let fixture = fixture();
    let claim = signing_claim();
    let lock = lock_claim(0);
    let (status, invalidation) = run_paused(
        &RETIREMENT_FINAL_FENCE,
        move || call(SESSION_LOCK_STEP, DRAIN_BUDGET_MS, lock).status,
        || vault_viewing_invalidate(),
    );
    assert_eq!(status, VaultNativeStatus::Expired);
    assert_eq!(invalidation, VaultNativeStatus::Pending);
    drop(claim);
    assert_erased(&fixture);
}

#[test]
fn temporary_executor_pays_retirement_after_the_last_claim_drops() {
    let _global = crate::global_c_abi_test_guard();
    let fixture = fixture();
    let claim = signing_claim();
    let lock = lock_claim(0);
    assert_eq!(
        call(SESSION_LOCK_STEP, DRAIN_BUDGET_MS, lock).status,
        VaultNativeStatus::Expired
    );
    let (status, ()) = run_paused(&BEFORE_EXECUTOR_RELEASE, wallet_selection::lock, || {
        drop(claim)
    });
    assert_eq!(status, VaultNativeStatus::Pending);
    assert_erased(&fixture);
    let flags = call(SESSION_STATE, 0, 0).flags;
    assert_ne!(flags & SESSION_LOCK_PENDING, 0);
    assert_eq!(flags & SESSION_LOCK_IN_FLIGHT, 0);
    assert_eq!(
        call(SESSION_LOCK_RECEIPT, 0, lock).status,
        VaultNativeStatus::ViewingStale
    );
}

#[test]
fn one_shot_lock_erases_owned_state_when_the_signing_ledger_is_faulted() {
    let _global = crate::global_c_abi_test_guard();
    let fixture = fixture();
    let claim = signing_claim();
    owner()
        .lock()
        .unwrap()
        .scans
        .round
        .set_worker_fault_for_test(true);
    assert_eq!(wallet_selection::lock(), VaultNativeStatus::Internal);
    {
        let owner = owner().lock().unwrap();
        assert_eq!(owner.scans.round.worker_count(), 1);
        assert!(owner.selection.active_hidden.is_none());
        assert!(owner.lifecycle.session_control.cleanup_faulted());
    }
    drop(claim);
    assert_erased(&fixture);
    let owner = owner().lock().unwrap();
    assert_eq!(owner.scans.round.worker_count(), 0);
    assert!(owner.scans.round.worker_faulted());
    assert!(owner.lifecycle.session_control.cleanup_faulted());
    assert!(!owner.lifecycle.session_control.lock_pending);
}

#[test]
fn failed_lock_erases_owned_state_when_the_signing_ledger_is_faulted() {
    let _global = crate::global_c_abi_test_guard();
    let fixture = fixture();
    owner()
        .lock()
        .unwrap()
        .scans
        .round
        .set_worker_fault_for_test(true);
    let lock = lock_claim(0);
    assert_eq!(
        call(SESSION_LOCK_STEP, 1, lock).status,
        VaultNativeStatus::Internal
    );
    assert_erased(&fixture);
    let failed = call(SESSION_STATE, 0, 0);
    assert_ne!(failed.flags & SESSION_LOCK_PENDING, 0);
    assert_ne!(failed.flags & SESSION_CLEANUP_FAULT, 0);
    assert!(owner().lock().unwrap().scans.round.worker_faulted());
}

#[test]
fn failed_lock_pays_retirement_after_native_admission_end() {
    let _global = crate::global_c_abi_test_guard();
    let fixture = fixture();
    let admission = call(SESSION_ADMISSION_BEGIN, 0, 0);
    assert_eq!(admission.status, VaultNativeStatus::Ok);
    let lock = lock_claim(0);
    assert_eq!(
        call(SESSION_LOCK_STEP, 1, lock).status,
        VaultNativeStatus::Pending
    );
    assert_eq!(
        call(SESSION_LOCK_STEP, DRAIN_BUDGET_MS, lock).status,
        VaultNativeStatus::Expired
    );
    assert!(!fixture.region.deallocation_requested());
    assert_eq!(
        call(SESSION_ADMISSION_END, DRAIN_BUDGET_MS + 1, admission.ticket).status,
        VaultNativeStatus::Ok
    );
    assert_erased(&fixture);
    assert_ne!(call(SESSION_STATE, 0, 0).flags & SESSION_LOCK_FAILURE, 0);
    assert_eq!(
        call(SESSION_LOCK_RECEIPT, 0, lock).status,
        VaultNativeStatus::ViewingStale
    );
}

#[test]
fn native_lock_failure_keeps_retirement_owed_until_admission_end() {
    let _global = crate::global_c_abi_test_guard();
    let fixture = fixture();
    let admission = call(SESSION_ADMISSION_BEGIN, 0, 0);
    assert_eq!(admission.status, VaultNativeStatus::Ok);
    let lock = lock_claim(0);
    assert_eq!(
        call(SESSION_LOCK_FAILED, 1, lock).status,
        VaultNativeStatus::Ok
    );
    assert!(!fixture.region.deallocation_requested());
    assert_eq!(
        call(SESSION_ADMISSION_END, 2, admission.ticket).status,
        VaultNativeStatus::Ok
    );
    assert_erased(&fixture);
    assert_ne!(call(SESSION_STATE, 0, 0).flags & SESSION_LOCK_PENDING, 0);
    assert_eq!(
        call(SESSION_LOCK_RECEIPT, 0, lock).status,
        VaultNativeStatus::ViewingStale
    );
}

#[test]
fn failed_lock_pays_retirement_after_last_export_claim() {
    let _global = crate::global_c_abi_test_guard();
    let fixture = fixture();
    let disclosure = begin_selected_disclosure(|_, claim| claim).unwrap();
    let (export, ()) = take_selected_export_viewing(|_| Ok((disclosure, ()))).unwrap();
    let lock = lock_claim(0);
    assert_eq!(
        call(SESSION_LOCK_STEP, DRAIN_BUDGET_MS, lock).status,
        VaultNativeStatus::Expired
    );
    drop(export);
    assert_erased(&fixture);
    assert_ne!(call(SESSION_STATE, 0, 0).flags & SESSION_LOCK_FAILURE, 0);
}

#[test]
fn retirement_debt_does_not_publish_a_hidden_close_receipt() {
    let _global = crate::global_c_abi_test_guard();
    let fixture = fixture();
    let claim = signing_claim();
    let lock = lock_claim(0);
    let close = call(SESSION_CLOSE_REQUEST, 1, 0);
    assert_eq!(close.status, VaultNativeStatus::Ok);
    assert_eq!(
        call(SESSION_LOCK_STEP, DRAIN_BUDGET_MS, lock).status,
        VaultNativeStatus::Expired
    );
    drop(claim);
    assert_erased(&fixture);
    assert_eq!(
        call(SESSION_CLOSE_STEP, DRAIN_BUDGET_MS, close.ticket).status,
        VaultNativeStatus::Pending
    );
    let retry = lock_claim(DRAIN_BUDGET_MS + 2);
    drain_lock(retry, DRAIN_BUDGET_MS + 3);
    assert_eq!(
        call(SESSION_CLOSE_STEP, DRAIN_BUDGET_MS + 4, close.ticket).status,
        VaultNativeStatus::Ok
    );
}

#[test]
fn faulted_retirement_tracks_the_wallet_worker_until_release() {
    let _global = crate::global_c_abi_test_guard();
    let fixture = fixture();
    let marker = Arc::new(());
    {
        let mut owner = owner().lock().unwrap();
        owner.selection.wallet_worker = Arc::downgrade(&marker);
        owner.scans.round.set_worker_fault_for_test(true);
    }

    assert_eq!(wallet_selection::lock(), VaultNativeStatus::Internal);
    let tracked = owner().lock().unwrap().selection.wallet_worker.clone();
    assert!(tracked.ptr_eq(&Arc::downgrade(&marker)));
    assert_eq!(tracked.strong_count(), 1);

    drop(marker);
    assert_erased(&fixture);
    let owner = owner().lock().unwrap();
    assert_eq!(owner.selection.wallet_worker.strong_count(), 0);
    assert!(owner.scans.round.worker_faulted());
    assert!(owner.lifecycle.session_control.cleanup_faulted());
}

#[test]
fn faulted_retirement_preserves_live_native_admission_accounting() {
    let _global = crate::global_c_abi_test_guard();
    let fixture = fixture();
    let admission = call(SESSION_ADMISSION_BEGIN, 0, 0);
    assert_eq!(admission.status, VaultNativeStatus::Ok);
    owner()
        .lock()
        .unwrap()
        .scans
        .round
        .set_worker_fault_for_test(true);
    let lock = lock_claim(0);
    assert_eq!(
        call(SESSION_LOCK_STEP, DRAIN_BUDGET_MS, lock).status,
        VaultNativeStatus::Expired
    );
    assert_erased(&fixture);
    assert_eq!(
        owner().lock().unwrap().lifecycle.session_control.admissions,
        [admission.ticket]
    );
    assert_eq!(
        call(SESSION_ADMISSION_END, DRAIN_BUDGET_MS + 1, admission.ticket).status,
        VaultNativeStatus::Ok
    );
    assert_ne!(call(SESSION_STATE, 0, 0).flags & SESSION_CLEANUP_FAULT, 0);
}

#[test]
fn review_pending_hidden_expiry_cannot_discard_failed_lock_retirement() {
    let _global = crate::global_c_abi_test_guard();
    let fixture = fixture();
    let admission = call(SESSION_ADMISSION_BEGIN, 0, 0);
    assert_eq!(admission.status, VaultNativeStatus::Ok);
    // Model the real submit/prepare-before-commit interval with the same
    // derived public-fixture owners, without waiting five minutes in a test.
    {
        let mut owner = owner().lock().unwrap();
        let active = owner.selection.active_hidden.take().unwrap();
        owner.selection.pending_hidden = Some(PendingHiddenContext {
            opened_at: Instant::now(),
            token: active.token,
            target_generation: owner.selection.generation.wrapping_add(1),
            authorization: Some(active.authorization),
            staged: Some(active.identity),
        });
    }
    let lock = lock_claim(0);
    assert_eq!(
        call(SESSION_LOCK_FAILED, 1, lock).status,
        VaultNativeStatus::Ok
    );
    owner()
        .lock()
        .unwrap()
        .selection
        .pending_hidden
        .as_mut()
        .unwrap()
        .opened_at = Instant::now() - crate::SESSION_TIMEOUT - Duration::from_secs(1);
    assert_eq!(
        call(SESSION_ADMISSION_END, DRAIN_BUDGET_MS + 2, admission.ticket).status,
        VaultNativeStatus::Ok
    );
    assert_erased(&fixture);
    assert_eq!(
        call(SESSION_LOCK_RECEIPT, 0, lock).status,
        VaultNativeStatus::ViewingStale
    );
    assert_ne!(call(SESSION_STATE, 0, 0).flags & SESSION_LOCK_PENDING, 0);
}

#[test]
fn review_abandoned_retry_cannot_leave_retirement_draining_forever() {
    let _global = crate::global_c_abi_test_guard();
    let fixture = fixture();
    let claim = signing_claim();
    let lock = lock_claim(0);
    assert_eq!(
        call(SESSION_LOCK_STEP, DRAIN_BUDGET_MS, lock).status,
        VaultNativeStatus::Expired
    );
    let (state, wake) = RETIREMENT_FINAL_FENCE.get_or_init(Default::default);
    *state.lock().unwrap() = Pause {
        armed: true,
        ..Pause::default()
    };
    let release = std::thread::spawn(move || drop(claim));
    let observed = state.lock().unwrap();
    let (observed, timed) = wake
        .wait_timeout_while(observed, Duration::from_secs(3), |state| !state.reached)
        .unwrap();
    assert!(!timed.timed_out());
    drop(observed);
    let retry = lock_claim(DRAIN_BUDGET_MS + 1);
    state.lock().unwrap().released = true;
    wake.notify_all();
    release.join().unwrap();
    let draining = owner()
        .lock()
        .unwrap()
        .lifecycle
        .session_control
        .retirement_owed
        .unwrap()
        .draining;
    assert_eq!(
        call(SESSION_LOCK_ABANDON, DRAIN_BUDGET_MS + 2, retry).status,
        VaultNativeStatus::Ok
    );
    assert!(
        !draining,
        "a temporary competing executor must requeue the same debt"
    );
    assert_erased(&fixture);
    assert_eq!(
        call(SESSION_LOCK_RECEIPT, 0, retry).status,
        VaultNativeStatus::ViewingStale
    );
    assert_ne!(call(SESSION_STATE, 0, 0).flags & SESSION_LOCK_PENDING, 0);
}

#[test]
fn a_stale_retirement_debt_cannot_erase_a_successor_identity() {
    let _global = crate::global_c_abi_test_guard();
    let fixture = fixture();
    let mut words = Zeroizing::new([0_u16; WORD_COUNT]);
    words[23] = 102;
    let successor = Arc::new(
        VaultDraft::restore_for_network(words.as_slice(), NetworkId::Mainnet)
            .unwrap()
            .complete_restore()
            .unwrap()
            .into_process_viewing_identity()
            .unwrap(),
    );
    let claim = signing_claim();
    let lock = lock_claim(0);
    assert_eq!(
        call(SESSION_LOCK_STEP, DRAIN_BUDGET_MS, lock).status,
        VaultNativeStatus::Expired
    );
    // Model an already completed superseding retirement/publication. Old debt
    // may discard only its own marker, never detach this successor's identity.
    let retired = {
        let mut owner = owner().lock().unwrap();
        owner.selection.generation += 1;
        owner.selection.wallet_epoch += 1;
        owner.selection.base_ready = Some(Arc::clone(&successor));
        owner.selection.wallet_identity = Some(Arc::clone(&successor));
        owner.selection.closing_hidden.take()
    };
    drop(retired);
    drop(claim);
    {
        let owner = owner().lock().unwrap();
        assert!(Arc::ptr_eq(
            owner.selection.base_ready.as_ref().unwrap(),
            &successor
        ));
        assert!(owner.lifecycle.session_control.retirement_owed.is_none());
    }
    assert_eq!(fixture.authorization.strong_count(), 0);
    assert!(fixture.region.deallocation_requested());
    // SAFETY: The old claim is gone and the quarantined region cannot be mutated.
    assert!(
        unsafe { fixture.region.snapshot() }
            .iter()
            .all(|byte| *byte == 0)
    );
}

#[test]
fn retirement_debt_yields_to_the_fresh_exact_lock_executor() {
    let _global = crate::global_c_abi_test_guard();
    let fixture = fixture();
    let claim = signing_claim();
    let lock = lock_claim(0);
    assert_eq!(
        call(SESSION_LOCK_STEP, DRAIN_BUDGET_MS, lock).status,
        VaultNativeStatus::Expired
    );
    let retry = lock_claim(DRAIN_BUDGET_MS + 1);
    drop(claim);
    drain_lock(retry, DRAIN_BUDGET_MS + 2);
    assert_erased(&fixture);
    assert!(
        owner()
            .lock()
            .unwrap()
            .lifecycle
            .session_control
            .retirement_owed
            .is_none()
    );
    assert_eq!(
        call(SESSION_LOCK_RECEIPT, 0, lock).status,
        VaultNativeStatus::ViewingStale
    );
    assert_eq!(
        call(SESSION_LOCK_RECEIPT, 0, retry).status,
        VaultNativeStatus::Ok
    );
}

#[test]
fn a_call_that_keeps_its_claim_retains_its_owned_secret_until_release() {
    let _global = crate::global_c_abi_test_guard();
    let fixture = fixture();
    let claim = signing_claim();
    let lock = lock_claim(0);
    assert_eq!(
        call(SESSION_LOCK_STEP, DRAIN_BUDGET_MS, lock).status,
        VaultNativeStatus::Expired
    );
    assert!(!fixture.region.deallocation_requested());
    // SAFETY: The held claim keeps this immutable passphrase alive; no worker
    // runs or mutates it. This models a call that has not returned.
    let bytes = unsafe { fixture.region.snapshot() };
    assert!(
        bytes
            .windows(b"public transition fixture".len())
            .any(|s| s == b"public transition fixture")
    );
    drop(bytes);
    // Release only for test isolation. Product code does not kill this worker.
    drop(claim);
    let retry = lock_claim(DRAIN_BUDGET_MS + 1);
    drain_lock(retry, DRAIN_BUDGET_MS + 2);
    assert_erased(&fixture);
}
