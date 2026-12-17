//! A hostile funding transaction cannot make the signer reserve memory for
//! bytes it never sent. This file holds one test because it owns the allocator.

use std::{
    alloc::{GlobalAlloc, Layout, System},
    sync::atomic::{AtomicUsize, Ordering},
};

use vault_protocol::{
    AccountCommitment, NetworkId, RequestId,
    pq_transparent::{MAX_PQ_FUNDING_BYTES, PqTransparentRequest},
};
use vault_test_host::pq_wallet::PqWallet;

static LARGEST: AtomicUsize = AtomicUsize::new(0);

struct Recording;

// SAFETY: Every call is forwarded unchanged to the system allocator.
unsafe impl GlobalAlloc for Recording {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        LARGEST.fetch_max(layout.size(), Ordering::Relaxed);
        // SAFETY: The caller upholds this method's contract.
        unsafe { System.alloc(layout) }
    }

    unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
        LARGEST.fetch_max(layout.size(), Ordering::Relaxed);
        // SAFETY: The caller upholds this method's contract.
        unsafe { System.alloc_zeroed(layout) }
    }

    unsafe fn realloc(&self, pointer: *mut u8, layout: Layout, size: usize) -> *mut u8 {
        LARGEST.fetch_max(size, Ordering::Relaxed);
        // SAFETY: The caller upholds this method's contract.
        unsafe { System.realloc(pointer, layout, size) }
    }

    unsafe fn dealloc(&self, pointer: *mut u8, layout: Layout) {
        // SAFETY: The caller upholds this method's contract.
        unsafe { System.dealloc(pointer, layout) }
    }
}

#[global_allocator]
static ALLOCATOR: Recording = Recording;

#[test]
fn claimed_lengths_reserve_no_more_than_the_request_limit() {
    let wallet = PqWallet::public("").unwrap();
    let unsigned = wallet.build(&wallet.payment().unwrap()).unwrap();
    let account = vault_core::bonsai::PqAccount {
        account_index: vault_protocol::VaultAccountIndex::SELECTED,
        network: NetworkId::Testnet,
        commitment: AccountCommitment::new([7; 32]),
        seed_fingerprint: wallet.origin(0).unwrap().seed_fingerprint,
        transparent_account: wallet.account_public_key().unwrap(),
        orchard_viewing_key: wallet.orchard_viewing_key().unwrap(),
    };
    let funding = &unsigned.funding[0];
    let review = |funding: &[u8]| {
        let request = PqTransparentRequest::new(
            RequestId::new([9; 32]),
            account.network,
            account.commitment,
            &unsigned.pczt,
            &[funding],
        )
        .unwrap();
        LARGEST.store(0, Ordering::Relaxed);
        let accepted = vault_core::bonsai::review(account, &request).is_ok();
        (accepted, LARGEST.load(Ordering::Relaxed))
    };
    assert!(review(funding).0);

    // The largest length the encoding allows, written over and before each byte.
    let claim = [0xfe, 0x00, 0x00, 0x00, 0x02];
    for at in 0..funding.len() {
        let rest = (at + claim.len()).min(funding.len());
        for tail in [&funding[rest..], &funding[at..]] {
            let (_, largest) = review(&[&funding[..at], &claim, tail].concat());
            assert!(largest <= MAX_PQ_FUNDING_BYTES, "{at}: {largest}");
        }
    }
    // The recorder does see a reservation of that size.
    LARGEST.store(0, Ordering::Relaxed);
    drop(std::hint::black_box(Vec::<u8>::with_capacity(1 << 25)));
    assert!(LARGEST.load(Ordering::Relaxed) >= 1 << 25);
}
