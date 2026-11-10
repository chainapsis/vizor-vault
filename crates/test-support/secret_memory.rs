//! Test-only observation of architectural bytes in a still-live allocation.
//!
//! A moved-out payload may be logically uninitialized. Do not read it as a
//! Rust value (including through read_volatile). These native instructions
//! observe physical storage and return initialized integer register outputs.

use zeroize::Zeroizing;

/// # Safety
/// The entire region must remain allocated and readable, with no concurrent
/// mutation, for this call. This is solely a native-memory regression observer;
/// it makes no assertion about erased compiler temporaries or registers.
pub(crate) unsafe fn snapshot(address: *const u8, length: usize) -> Zeroizing<Vec<u8>> {
    let mut bytes = Zeroizing::new(vec![0; length]);
    for (offset, target) in bytes.iter_mut().enumerate() {
        let value: u32;
        // SAFETY: The caller keeps this byte inside a live readable allocation.
        // No logically uninitialized Rust value is loaded or reconstructed.
        unsafe {
            #[cfg(target_arch = "aarch64")]
            std::arch::asm!(
                "ldrb {value:w}, [{address}]",
                address = in(reg) address.add(offset),
                value = out(reg) value,
                options(readonly, nostack, preserves_flags),
            );
            #[cfg(target_arch = "x86_64")]
            std::arch::asm!(
                "movzx {value:e}, byte ptr [{address}]",
                address = in(reg) address.add(offset),
                value = out(reg) value,
                options(readonly, nostack, preserves_flags),
            );
        }
        *target = value as u8;
    }
    bytes
}
