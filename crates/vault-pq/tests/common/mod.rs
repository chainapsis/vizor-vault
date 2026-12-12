//! Helpers shared by the vault-pq integration tests: the public test wallet, the account
//! that viewing data describes for it, and byte edits on an exported PCZT.

// Each test file uses its own subset.
#![allow(dead_code)]

use vault_pq::{PqAccount, PqReview, review};
use vault_protocol::{AccountCommitment, NetworkId, pq_transparent::PqTransparentRequest};
use vault_test_host::pq_wallet::PqWallet;

pub const COMMITMENT: AccountCommitment = AccountCommitment::new([7; 32]);
/// Testnet NU8 activation: the earliest expiry a post-quantum request may carry.
pub const TESTNET_NU8: u32 = 4_726_000;
pub const HARDENED: u32 = 1 << 31;

pub fn wallet() -> PqWallet {
    PqWallet::public("").unwrap()
}

/// The same public words with a passphrase: another seed.
pub fn other_wallet() -> PqWallet {
    PqWallet::public("other").unwrap()
}

/// What viewing data says about the wallet's account.
pub fn account() -> PqAccount {
    PqAccount {
        network: NetworkId::Testnet,
        commitment: COMMITMENT,
        seed_fingerprint: wallet().origin(0).unwrap().seed_fingerprint,
        transparent_account: wallet().account_public_key().unwrap(),
        orchard_viewing_key: wallet().orchard_viewing_key().unwrap(),
    }
}

pub fn accept(request: &PqTransparentRequest) -> PqReview {
    review(account(), request).unwrap()
}

pub fn varint(value: impl Into<u64>) -> Vec<u8> {
    let mut value = value.into();
    let mut bytes = Vec::new();
    while value >= 0x80 {
        bytes.push(value as u8 | 0x80);
        value >>= 7;
    }
    bytes.push(value as u8);
    bytes
}

/// Where `pattern` occurs in `bytes`, which must be exactly once.
pub fn find(bytes: &[u8], pattern: &[u8]) -> usize {
    let mut at = bytes
        .windows(pattern.len())
        .enumerate()
        .filter(|(_, window)| *window == pattern)
        .map(|(position, _)| position);
    let position = at.next().expect("pattern present");
    assert_eq!(at.next(), None, "pattern is unique");
    position
}

pub fn replace_once(bytes: &[u8], from: &[u8], to: &[u8]) -> Vec<u8> {
    let at = find(bytes, from);
    [&bytes[..at], to, &bytes[at + from.len()..]].concat()
}

/// One more zatoshi of fee in the global, which ZIP 374 states explicitly. It is followed
/// by no burn, Testnet's coin type, no modifiable flag or proprietary field, and the
/// transparent bundle.
pub fn with_fee_plus_one(pczt: &[u8], fee: u64) -> Vec<u8> {
    let global = |fee: u64| [varint(fee), vec![0, 1, 0, 0, 1]].concat();
    replace_once(pczt, &global(fee), &global(fee + 1))
}
