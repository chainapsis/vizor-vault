//! Inline ownership for the pinned, non-erasing Sapling proof-generation key.
//!
//! The proof-generation key is an inline value with no allocations,
//! references or other resources requiring destruction. `MaybeUninit` permits
//! erasing their storage without constructing a zero-valued live key. Re-audit
//! this ownership argument whenever the dependency representation changes.

use core::mem::{MaybeUninit, needs_drop};
use zeroize::Zeroize;

// MaybeUninit suppresses nested destructors. A dependency adding one must fail
// compilation instead of silently bypassing its resource or cleanup contract.
const _: () = assert!(!needs_drop::<sapling::ProofGenerationKey>());

/// One initialized key, borrowed in place and erased before its storage retires.
/// Assignment of a replacement owner drops and erases the previous owner.
pub(crate) struct SaplingKeySlot {
    key: MaybeUninit<sapling::ProofGenerationKey>,
}

impl SaplingKeySlot {
    pub(crate) fn new(key: sapling::ProofGenerationKey) -> Self {
        Self {
            key: MaybeUninit::new(key),
        }
    }

    pub(crate) fn as_ref(&self) -> &sapling::ProofGenerationKey {
        // SAFETY: new initializes the slot exactly once. There is no mutable
        // access or move-out; this borrow prevents exclusive Drop access until
        // it ends. Drop erases the slot only at retirement and never reads T
        // again. The inline proof key owns no resources that skipped Drop
        // could leak; the compile-time guard rejects new nested destructors.
        unsafe { self.key.assume_init_ref() }
    }
}

impl Drop for SaplingKeySlot {
    fn drop(&mut self) {
        self.key.zeroize();
        #[cfg(all(test, any(target_arch = "aarch64", target_arch = "x86_64")))]
        tests::observe_erasure(&self.key);
    }
}

#[cfg(all(test, any(target_arch = "aarch64", target_arch = "x86_64")))]
#[path = "../../test-support/current_account.rs"]
mod current_account;

#[cfg(all(test, any(target_arch = "aarch64", target_arch = "x86_64")))]
mod tests {
    use super::*;
    use core::{any::type_name, hint::black_box, mem::size_of};
    use std::cell::RefCell;

    #[derive(Debug, PartialEq, Eq)]
    struct Erasure {
        kind: &'static str,
        cleared: bool,
    }

    thread_local! {
        static ERASURES: RefCell<Option<Vec<Erasure>>> = const { RefCell::new(None) };
    }

    pub(super) fn observe_erasure<T>(key: &MaybeUninit<T>) {
        ERASURES.with_borrow_mut(|observations| {
            if let Some(observations) = observations {
                // SAFETY: Drop still owns this live, aligned slot exclusively;
                // its allocation remains readable and has no concurrent writer.
                // Observe architectural bytes only, never an erased T or freed
                // memory. The audited inline types need no skipped destructor.
                let bytes = unsafe {
                    crate::secret_memory::snapshot(key.as_ptr().cast::<u8>(), size_of::<T>())
                };
                observations.push(Erasure {
                    kind: type_name::<T>(),
                    cleared: bytes.iter().all(|byte| *byte == 0),
                });
            }
        });
    }

    fn observe<R>(f: impl FnOnce() -> R) -> (R, Vec<Erasure>) {
        ERASURES.with_borrow_mut(|observations| {
            assert!(observations.is_none());
            *observations = Some(Vec::new());
        });
        let result = f();
        let observations = ERASURES.with_borrow_mut(|observations| observations.take().unwrap());
        (result, observations)
    }

    fn expected<T>(count: usize) -> Vec<Erasure> {
        (0..count)
            .map(|_| Erasure {
                kind: type_name::<T>(),
                cleared: true,
            })
            .collect()
    }

    fn check_drop(key: sapling::ProofGenerationKey) {
        let ((), observations) = observe(|| {
            let slot = SaplingKeySlot::new(key);
            black_box(slot.as_ref());
        });
        assert_eq!(observations, expected::<sapling::ProofGenerationKey>(1));
    }

    fn check_error(key: sapling::ProofGenerationKey) {
        fn fail(key: sapling::ProofGenerationKey) -> Result<(), ()> {
            let slot = SaplingKeySlot::new(key);
            black_box(slot.as_ref());
            Err(())?;
            Ok(())
        }
        let (result, observations) = observe(|| fail(key));
        assert_eq!(result, Err(()));
        assert_eq!(observations, expected::<sapling::ProofGenerationKey>(1));
    }

    fn check_replacement(first: sapling::ProofGenerationKey, second: sapling::ProofGenerationKey) {
        let ((), observations) = observe(|| {
            let mut slot = SaplingKeySlot::new(first);
            black_box(slot.as_ref());
            slot = SaplingKeySlot::new(second);
            ERASURES.with_borrow(|observations| {
                assert_eq!(
                    observations.as_ref().unwrap(),
                    &expected::<sapling::ProofGenerationKey>(1)
                );
            });
            black_box(slot.as_ref());
        });
        assert_eq!(observations, expected::<sapling::ProofGenerationKey>(2));
    }

    fn proof_key(byte: u8) -> sapling::ProofGenerationKey {
        use pasta_curves::group::ff::PrimeField;
        let vault_protocol::Message::AccountExport(export) =
            vault_protocol::Message::decode_for_ur_type(
                vault_protocol::UrMessageType::Account.as_str(),
                &super::current_account::encoded(include_bytes!(
                    "../../../fixtures/native-vault-v2/mainnet/mainnet-account-export.cbor"
                )),
            )
            .unwrap()
        else {
            panic!("synthetic fixture must be an account export")
        };
        let account = crate::AccountContext::from_account_export(&export).unwrap();
        let mut nsk = [0; 32];
        nsk[0] = byte;
        sapling::ProofGenerationKey {
            ak: account.sapling_dfvk().fvk().vk.ak.clone(),
            nsk: Option::from(<_ as PrimeField>::from_repr(nsk)).unwrap(),
        }
    }

    #[test]
    fn drop_erases_inline_proof_key() {
        check_drop(proof_key(0x42));
    }

    #[test]
    fn early_error_erases_inline_proof_key() {
        check_error(proof_key(0x42));
    }

    #[test]
    fn replacement_erases_each_previous_slot_before_retirement() {
        check_replacement(proof_key(0x42), proof_key(0x43));
    }
}
