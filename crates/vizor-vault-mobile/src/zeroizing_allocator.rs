//! Defense in depth for heap intermediates released by Key Switch authorize().
//! This does NOT close Blocker #2. Stack, registers, cross-thread allocations and
//! buffers retained beyond the call still need upstream common/device.rs Zeroize.
use std::{
    alloc::{GlobalAlloc, Layout, System},
    cell::Cell,
    marker::PhantomData,
    ptr,
    sync::atomic::{Ordering, compiler_fence},
};

thread_local! {
    // No allocation or destructor: the allocator itself reads this TLS slot.
    static DEPTH: Cell<usize> = const { Cell::new(0) };
}

fn active() -> bool {
    DEPTH.try_with(|depth| depth.get() != 0).unwrap_or(false)
}

#[must_use]
pub(crate) struct Scope(PhantomData<*mut ()>); // Must drop on the entering thread.

impl Scope {
    pub(crate) fn enter() -> Self {
        DEPTH.set(DEPTH.get() + 1);
        Self(PhantomData)
    }
}

impl Drop for Scope {
    fn drop(&mut self) {
        DEPTH.set(DEPTH.get() - 1);
    }
}

// The quiz memory tests install this same wrapper around their observing System.
#[cfg(not(all(test, any(target_arch = "aarch64", target_arch = "x86_64"))))]
#[global_allocator]
static ALLOCATOR: ZeroizingScopeAllocator<System> = ZeroizingScopeAllocator(System);

pub(crate) struct ZeroizingScopeAllocator<A>(pub(crate) A);

// SAFETY: Every block belongs to the inner allocator. Only the caller's
// exclusively owned old allocation is overwritten, before releasing it.
unsafe impl<A: GlobalAlloc> GlobalAlloc for ZeroizingScopeAllocator<A> {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        // SAFETY: Forward the caller's valid layout unchanged.
        unsafe { self.0.alloc(layout) }
    }

    unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
        // SAFETY: Forward the caller's valid layout unchanged.
        unsafe { self.0.alloc_zeroed(layout) }
    }

    unsafe fn dealloc(&self, p: *mut u8, layout: Layout) {
        if active() {
            // SAFETY: The block remains writable for layout.size() bytes.
            unsafe { p.write_bytes(0, layout.size()) };
            compiler_fence(Ordering::SeqCst);
        }
        // SAFETY: The original pointer and layout are still paired.
        unsafe { self.0.dealloc(p, layout) };
    }

    unsafe fn realloc(&self, p: *mut u8, layout: Layout, size: usize) -> *mut u8 {
        if !active() {
            // SAFETY: Directly forward the original reallocation contract.
            return unsafe { self.0.realloc(p, layout, size) };
        }
        // System.realloc could free the old block before we can erase it.
        // SAFETY: GlobalAlloc::realloc requires a valid new size at this alignment.
        let new_layout = unsafe { Layout::from_size_align_unchecked(size, layout.align()) };
        // SAFETY: The new layout is valid and nonzero.
        let new = unsafe { self.0.alloc(new_layout) };
        if !new.is_null() {
            // SAFETY: The live blocks are disjoint. Preserve the common prefix,
            // then wipe the entire old block, including any truncated suffix.
            unsafe {
                ptr::copy_nonoverlapping(p, new, layout.size().min(size));
                self.dealloc(p, layout);
            }
        }
        // On failure the caller still owns the original block unchanged.
        new
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::panic::{AssertUnwindSafe, catch_unwind};

    #[derive(Default)]
    struct Probe {
        released: Cell<Option<bool>>,
    }

    // SAFETY: Delegate to System and inspect fully initialized test blocks
    // synchronously, before System takes back ownership.
    unsafe impl GlobalAlloc for Probe {
        unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
            unsafe { System.alloc(layout) }
        }
        unsafe fn dealloc(&self, p: *mut u8, layout: Layout) {
            let bytes = unsafe { std::slice::from_raw_parts(p, layout.size()) };
            self.released.set(Some(bytes.iter().all(|&b| b == 0)));
            unsafe { System.dealloc(p, layout) }
        }
    }

    #[test]
    fn wipes_on_free_resize_and_unwind_only_on_the_scoped_thread() {
        let allocator = ZeroizingScopeAllocator(Probe::default());
        let observed = &allocator.0.released;
        let release = || {
            let layout = Layout::new::<[u8; 32]>();
            // SAFETY: Initialize the exact test allocation before releasing it.
            unsafe {
                let p = allocator.alloc(layout);
                assert!(!p.is_null());
                p.write_bytes(0x5a, layout.size());
                allocator.dealloc(p, layout);
            }
        };
        struct OnDrop<F: Fn()>(F);
        impl<F: Fn()> Drop for OnDrop<F> {
            fn drop(&mut self) {
                (self.0)()
            }
        }

        release();
        assert_eq!(observed.take(), Some(false));
        let result = catch_unwind(AssertUnwindSafe(|| {
            let _outer = Scope::enter();
            assert!(!std::thread::spawn(active).join().unwrap());
            release();
            assert_eq!(observed.take(), Some(true));
            for size in [16, 64] {
                let old = Layout::new::<[u8; 32]>();
                let new = Layout::from_size_align(size, old.align()).unwrap();
                // SAFETY: Both layouts are valid and every inspected byte is
                // initialized, including the new tail after growing.
                unsafe {
                    let p = allocator.alloc(old);
                    assert!(!p.is_null());
                    p.write_bytes(0x5a, old.size());
                    let q = allocator.realloc(p, old, size);
                    assert!(!q.is_null());
                    assert_eq!(observed.take(), Some(true));
                    assert!(
                        std::slice::from_raw_parts(q, old.size().min(size))
                            .iter()
                            .all(|&b| b == 0x5a)
                    );
                    q.write_bytes(0x5a, size);
                    allocator.dealloc(q, new);
                    assert_eq!(observed.take(), Some(true));
                }
            }
            let _inner = Scope::enter();
            let _cleanup = OnDrop(release);
            assert_eq!(DEPTH.get(), 2);
            panic!("synthetic authorization panic");
        }));
        assert_eq!(
            result.unwrap_err().downcast_ref::<&str>(),
            Some(&"synthetic authorization panic")
        );
        assert_eq!(observed.take(), Some(true));
        assert_eq!(DEPTH.get(), 0);
        release();
        assert_eq!(observed.take(), Some(false));
    }
}
