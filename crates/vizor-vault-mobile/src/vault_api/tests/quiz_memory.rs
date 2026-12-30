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
static ALLOCATOR: crate::zeroizing_allocator::ZeroizingScopeAllocator<WatchedSystem> =
    crate::zeroizing_allocator::ZeroizingScopeAllocator(WatchedSystem);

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
