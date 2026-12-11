use super::*;
use std::alloc::{GlobalAlloc, Layout, System};
use std::cell::Cell;
use std::sync::Weak;
use std::sync::atomic::{AtomicBool, AtomicPtr, AtomicUsize, Ordering};
use vault_store::multi_wallet::{
    AttemptBudget, AttemptKind, Clock, Passcode, RootRecord, VaultDocument, WalletPlaintext,
};

// Retain exactly one fixture allocation when its owner requests deallocation.
// System still owns the region until RetainedRegion drops, so the existing
// architectural-byte observer never reads released/reused allocator storage.
struct RetainingAllocator;
#[global_allocator]
static ALLOCATOR: RetainingAllocator = RetainingAllocator;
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

// SAFETY: Ordinary allocations delegate unchanged to System. The one watched
// region retains its original System allocation/layout through observation and
// is returned to System exactly once by RetainedRegion after all observations.
unsafe impl GlobalAlloc for RetainingAllocator {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        // SAFETY: GlobalAlloc supplies a valid allocation layout.
        let pointer = unsafe { System.alloc(layout) };
        observe_allocation(pointer, layout);
        pointer
    }
    unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
        // SAFETY: GlobalAlloc supplies a valid allocation layout.
        let pointer = unsafe { System.alloc_zeroed(layout) };
        observe_allocation(pointer, layout);
        pointer
    }
    unsafe fn dealloc(&self, pointer: *mut u8, layout: Layout) {
        if WATCHED.load(Ordering::Acquire) == pointer {
            DEALLOCATED.store(true, Ordering::Release);
        } else {
            // SAFETY: This unchanged allocation/layout belongs to System.
            unsafe { System.dealloc(pointer, layout) };
        }
    }
    unsafe fn realloc(&self, pointer: *mut u8, layout: Layout, size: usize) -> *mut u8 {
        if WATCHED.load(Ordering::Acquire) != pointer {
            // SAFETY: The caller supplies the original live System allocation.
            let next = unsafe { System.realloc(pointer, layout, size) };
            observe_allocation(next, Layout::from_size_align(size, layout.align()).unwrap());
            return next;
        }
        let next_layout = Layout::from_size_align(size, layout.align()).unwrap();
        // SAFETY: Preserve the watched old allocation while implementing realloc.
        let next = unsafe { System.alloc(next_layout) };
        if !next.is_null() {
            // SAFETY: The distinct regions cover the copied minimum extent.
            unsafe { std::ptr::copy_nonoverlapping(pointer, next, layout.size().min(size)) };
            DEALLOCATED.store(true, Ordering::Release);
        }
        next
    }
}

struct RetainedRegion;
impl RetainedRegion {
    fn capture<T>(layout: Layout, create: impl FnOnce() -> T) -> (T, Self) {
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
        let region = Self;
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
    fn deallocation_requested(&self) -> bool {
        DEALLOCATED.load(Ordering::Acquire)
    }
    /// # Safety
    /// The fixture must exclude concurrent mutation and finish/join any worker
    /// that could erase this region before observing it.
    unsafe fn snapshot(&self) -> Zeroizing<Vec<u8>> {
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

struct Fixture {
    region: RetainedRegion,
    wallet: Weak<vault_store::multi_wallet::SelectedWallet>,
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
    let plain = WalletPlaintext::from_material(material, "Public residue fixture", 1).unwrap();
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
        owner.wallet = Some(Arc::new(selected));
        owner.wallet_identity = owner.base_ready.clone();
    }
    // NativePassphrase allocates one fixed 1,024-byte normalization buffer.
    // The first candidate is the one retained by the hidden authorization.
    let ((), region) = RetainedRegion::capture(Layout::from_size_align(1024, 1).unwrap(), || {
        open_hidden(&payload)
    });
    let owner = owner().lock().unwrap();
    let hidden = owner.active_hidden.as_ref().unwrap();
    let fixture = Fixture {
        region,
        wallet: Arc::downgrade(owner.wallet.as_ref().unwrap()),
        base: Arc::downgrade(owner.base_ready.as_ref().unwrap()),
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
        owner.wallet.is_none()
            && owner.wallet_identity.is_none()
            && owner.base_ready.is_none()
            && owner.pending_hidden.is_none()
            && owner.active_hidden.is_none()
            && owner.closing_hidden.is_none()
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
    let authorization = selected_authorization_claim(&owner, owner.generation).unwrap();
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

#[test]
fn failed_lock_erases_owned_state_when_the_signing_ledger_is_faulted() {
    let _global = crate::global_c_abi_test_guard();
    let fixture = fixture();
    owner()
        .lock()
        .unwrap()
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
    assert!(owner().lock().unwrap().round.worker_faulted());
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
