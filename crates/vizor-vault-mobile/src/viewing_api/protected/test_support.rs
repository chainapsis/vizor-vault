//! Shared test-only wallet fixture for `protected_switch` and `reveal_flow`
//! tests. Keeps real on-disk wallet creation and command 2->3->33->4 unlock in
//! one place instead of copying ~125 lines per test module.

use zeroize::Zeroizing;

use crate::{NetworkId, VaultNativeStatus};
use vizor_vault_store::multi_wallet::{
    AttemptBudget, AttemptKind, Clock, Passcode, RootRecord, VaultDocument, WalletPlaintext,
};
use vizor_vault_store::native_vault::{VaultDraft, WORD_COUNT};

use crate::viewing_api::admission::{VAULT_FACT_DEVICE_SAFE, VAULT_FACT_FOREGROUND};
use crate::viewing_api::lifecycle::{LIFECYCLE_ACTIVE, vault_lifecycle_event};

pub(in crate::viewing_api) const TEST_FOREGROUND: u32 =
    VAULT_FACT_FOREGROUND | VAULT_FACT_DEVICE_SAFE;
pub(in crate::viewing_api) const TEST_PIN: &[u8] = b"012345";

pub(in crate::viewing_api) struct WalletReply {
    pub code: u32,
    pub token: Vec<u8>,
    pub counter: Vec<u8>,
    pub extra: Zeroizing<Vec<u8>>,
}

pub(in crate::viewing_api) fn wallet_call(command: u32, f: [&[u8]; 8]) -> WalletReply {
    let mut input = Zeroizing::new(Vec::new());
    for field in f {
        input.extend_from_slice(&(field.len() as u32).to_be_bytes());
        input.extend_from_slice(field);
    }
    // SAFETY: Owned immutable buffer lives for the entire synchronous call.
    let result =
        unsafe { crate::wallet_api::vault_wallet_call(command, input.as_ptr(), input.len()) };
    assert_eq!(result.status, VaultNativeStatus::Ok);
    // SAFETY: Owned allocation returned by vault_wallet_call, freed below.
    let bytes = Zeroizing::new(unsafe {
        std::slice::from_raw_parts(result.response.data, result.response.len).to_vec()
    });
    // SAFETY: Exact allocation from vault_wallet_call.
    unsafe { crate::vault_mobile_free(result.response) };
    let code = u32::from_be_bytes(bytes[..4].try_into().unwrap());
    let token = bytes[12..44].to_vec();
    let mut cursor = 44;
    let mut next = || {
        let n = u32::from_be_bytes(bytes[cursor..cursor + 4].try_into().unwrap()) as usize;
        cursor += 4;
        let value = bytes[cursor..cursor + n].to_vec();
        cursor += n;
        value
    };
    let counter = next();
    let _doc = next();
    let extra = Zeroizing::new(next());
    WalletReply {
        code,
        token,
        counter,
        extra,
    }
}

/// Runs the real export-begin + kind-8 verification-only credential flow for
/// the selected real wallet. Returns the still-authorizing account export lease
/// so callers can finish or cancel it after `reveal_step(AUTHORIZED)` has
/// checked the proof.
pub(in crate::viewing_api) fn authorize_account_reveal_via_wallet(
    root_bytes: &[u8],
    now_ms: u64,
) -> crate::VaultNativeToken {
    let intent = [0x5au8; 32];
    // SAFETY: Fixed-size stack array lives across the synchronous call.
    let begun = unsafe {
        crate::export_api::vault_custody_export_begin(
            crate::export_api::ACCOUNT_EXPORT_KIND,
            intent.as_ptr(),
            intent.len(),
        )
    };
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    let session = wallet_call(15, [&[]; 8]);
    assert_eq!(session.code, crate::wallet_api::OK);
    let clk = clock_bytes(now_ms);
    let r2 = wallet_call(
        2,
        [
            root_bytes,
            &[],
            &[],
            &[],
            &begun.lease.bytes,
            &clk,
            session.extra.as_slice(),
            &[8],
        ],
    );
    assert_eq!(r2.code, crate::wallet_api::OK);
    crate::storage::with_wallet(|files| files.persist_counter(&r2.counter)).unwrap();
    let r3 = wallet_call(
        3,
        [root_bytes, &[], &[], TEST_PIN, &[], &clk, &r2.token, &[]],
    );
    assert_eq!(r3.code, crate::wallet_api::PENDING);
    assert_eq!(
        wallet_call(33, [&[], &[], &[], &[], &[], &[], &r2.token, &[]]).code,
        crate::wallet_api::OK
    );
    let r4 = wallet_call(4, [&[], &[], &[], &[], &[], &[], &r2.token, &[]]);
    assert_eq!(r4.code, crate::wallet_api::OK);
    begun.lease
}

/// Completes and frees the account export bytes after a proof-only step.
pub(in crate::viewing_api) fn finish_account_reveal_proof(lease: crate::VaultNativeToken) {
    let finished = crate::export_api::vault_custody_export_finish(lease);
    assert_eq!(finished.status, VaultNativeStatus::Ok);
    // SAFETY: Owned allocation returned by vault_custody_export_finish.
    unsafe { crate::vault_mobile_free(finished.response) };
}

pub(in crate::viewing_api) fn clock_bytes(ms: u64) -> [u8; 24] {
    let mut out = [1u8; 24];
    out[16..].copy_from_slice(&ms.to_be_bytes());
    out
}

/// Installs a real single-wallet store on disk, unlocks it via real wallet
/// commands (2 -> 3 -> 33 -> 4), and returns its protected root record bytes.
pub(in crate::viewing_api) fn setup_real_wallet(now: u64, label: &str) -> Box<Zeroizing<[u8; 64]>> {
    crate::viewing_api::reset_for_test();
    crate::round_api::freeze_elapsed_time_for_test();
    crate::viewing_api::protected::reset_for_test();
    crate::viewing_api::network::protected_switch::reset_for_test();
    crate::viewing_api::reveal_flow::reset_for_test();
    crate::viewing_api::network::reset_network_for_test();
    crate::wallet_api::invalidate_pending();
    crate::storage::ensure_test_wallet_storage();
    crate::storage::with_wallet(|files| {
        files.reset_test_files();
        Ok(())
    })
    .unwrap();
    let _ = vault_lifecycle_event(LIFECYCLE_ACTIVE, now, TEST_FOREGROUND, 0);

    let root = RootRecord::generate().unwrap();
    let root_bytes = root.protected_record().unwrap();
    let mut document = VaultDocument::empty(&root).unwrap();
    let clock = Clock {
        boot: [1; 16],
        milliseconds: now,
    };
    let mut budget = AttemptBudget::fresh(root.store_id(), clock);
    let mut words = Zeroizing::new([0u16; WORD_COUNT]);
    words[23] = 102;
    let material = VaultDraft::restore_for_network(words.as_slice(), NetworkId::Mainnet)
        .unwrap()
        .complete_restore()
        .unwrap();
    let plain = WalletPlaintext::from_material(material, label, 1).unwrap();
    let pin = Passcode::from_digits(TEST_PIN).unwrap();
    let reserved = budget.begin(AttemptKind::Duplicate, clock, &root).unwrap();
    let persisted = reserved.checkpoint().to_vec();
    let mut attempt = budget.acknowledge_reserved(reserved, &persisted).unwrap();
    document.add(&pin, plain, &mut attempt).unwrap();
    budget.complete(attempt, clock).unwrap();
    let write = document.prepare_write(&root).unwrap();
    let doc_bytes = write.bytes().to_vec();
    let counter_bytes = budget.seal(&root).unwrap();
    crate::storage::with_wallet(|files| {
        files.persist_document(&doc_bytes)?;
        files.persist_counter(&counter_bytes)?;
        Ok(())
    })
    .unwrap();

    // Unlock via real wallet commands 2 -> 3 -> 33 -> 4.
    let clk = clock_bytes(now);
    let r2 = wallet_call(2, [&root_bytes[..], &[], &[], &[], &[], &clk, &[], &[1]]);
    assert_eq!(r2.code, crate::wallet_api::OK);
    crate::storage::with_wallet(|files| files.persist_counter(&r2.counter)).unwrap();
    let r3 = wallet_call(
        3,
        [
            &root_bytes[..],
            &[],
            &[],
            TEST_PIN,
            &[],
            &clk,
            &r2.token,
            &[],
        ],
    );
    assert_eq!(r3.code, crate::wallet_api::PENDING);
    assert_eq!(
        wallet_call(33, [&[], &[], &[], &[], &[], &[], &r2.token, &[]]).code,
        crate::wallet_api::OK
    );
    let mut r4 = wallet_call(4, [&[], &[], &[], &[], &[], &[], &r2.token, &[]]);
    let mut tries = 0;
    while r4.code == crate::wallet_api::PENDING && tries < 200 {
        std::thread::sleep(std::time::Duration::from_millis(2));
        r4 = wallet_call(4, [&[], &[], &[], &[], &[], &[], &r2.token, &[]]);
        tries += 1;
    }
    assert_eq!(r4.code, crate::wallet_api::OK);
    assert_eq!(
        crate::viewing_api::vault_viewing_status(),
        VaultNativeStatus::Ok
    );
    root_bytes
}
