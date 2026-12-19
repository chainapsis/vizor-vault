use super::*;
use crate::viewing_api::admission::{VAULT_FACT_DEVICE_SAFE, VAULT_FACT_FOREGROUND};
use crate::viewing_api::lifecycle::{
    LIFECYCLE_ACTIVE, LIFECYCLE_BACKGROUND, LIFECYCLE_INACTIVE, LIFECYCLE_USER_LOCK,
    LIFECYCLE_WAKE, vault_lifecycle_event,
};
use crate::viewing_api::private_work::VAULT_WORK_CREDENTIAL;
use crate::viewing_api::{owner, vault_work_begin, vault_work_end};
use vault_store::multi_wallet::{
    AttemptBudget, AttemptKind, Clock, Passcode, RootRecord, VaultDocument, WalletPlaintext,
};
use vault_store::native_vault::{VaultDraft, WORD_COUNT};

const NOW: u64 = 3_000_000;
const DEADLINE: u64 = NOW + PROTECTED_TIMEOUT_MS;
const FOREGROUND: u32 = VAULT_FACT_FOREGROUND | VAULT_FACT_DEVICE_SAFE;
const PIN: &[u8] = b"012345";

struct WalletReply {
    code: u32,
    token: Vec<u8>,
    counter: Vec<u8>,
    extra: Zeroizing<Vec<u8>>,
}

fn wallet_call(command: u32, f: [&[u8]; 8]) -> WalletReply {
    let mut input = Zeroizing::new(Vec::new());
    for field in f {
        input.extend_from_slice(&(field.len() as u32).to_be_bytes());
        input.extend_from_slice(field);
    }
    // SAFETY: Owned immutable buffer lives across the synchronous call.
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

fn clock_bytes(ms: u64) -> [u8; 24] {
    let mut out = [1u8; 24];
    out[16..].copy_from_slice(&ms.to_be_bytes());
    out
}

fn setup_real_wallet() -> Box<Zeroizing<[u8; 64]>> {
    crate::viewing_api::reset_for_test();
    crate::viewing_api::protected::reset_for_test();
    reset_for_test();
    crate::viewing_api::network::reset_network_for_test();
    crate::wallet_api::invalidate_pending();
    crate::storage::ensure_test_wallet_storage();
    crate::storage::with_wallet(|files| {
        files.reset_test_files();
        Ok(())
    })
    .unwrap();
    let _ = vault_lifecycle_event(LIFECYCLE_ACTIVE, NOW, FOREGROUND, 0);

    let root = RootRecord::generate().unwrap();
    let root_bytes = root.protected_record().unwrap();
    let mut document = VaultDocument::empty(&root).unwrap();
    let clock = Clock {
        boot: [1; 16],
        milliseconds: NOW,
    };
    let mut budget = AttemptBudget::fresh(root.store_id(), clock);
    let mut words = Zeroizing::new([0u16; WORD_COUNT]);
    words[23] = 102;
    let material = VaultDraft::restore_for_network(words.as_slice(), NetworkId::Mainnet)
        .unwrap()
        .complete_restore()
        .unwrap();
    let plain = WalletPlaintext::from_material(material, "Public reveal", 1).unwrap();
    let pin = Passcode::from_digits(PIN).unwrap();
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
    let clk = clock_bytes(NOW);
    let r2 = wallet_call(2, [&root_bytes[..], &[], &[], &[], &[], &clk, &[], &[1]]);
    assert_eq!(r2.code, crate::wallet_api::OK);
    crate::storage::with_wallet(|files| files.persist_counter(&r2.counter)).unwrap();
    let r3 = wallet_call(
        3,
        [&root_bytes[..], &[], &[], PIN, &[], &clk, &r2.token, &[]],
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

#[test]
fn end_to_end_plain_account_reveal_kind8_one_time_read_and_erase() {
    let _guard = crate::global_c_abi_test_guard();
    let root_bytes = setup_real_wallet();

    let ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_reveal_begin(
            ticket,
            VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL,
            NOW,
            FOREGROUND
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let snap = vault_protected_reveal_snapshot(ticket);
    assert_eq!(snap.phase, VAULT_REVEAL_PHASE_AUTHORIZING);
    assert_eq!(snap.action, VAULT_REVEAL_ACTION_AUTHORIZE);
    assert_eq!(snap.retry_delay_ms, 0);

    // Real export begin + real wallet kind-8 verification-only auth.
    let intent = [0x33u8; 32];
    // SAFETY: Fixed-size stack array stays immutable during the call.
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
    let clk = clock_bytes(NOW + 10);
    let r2 = wallet_call(
        2,
        [
            &root_bytes[..],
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
        [&root_bytes[..], &[], &[], PIN, &[], &clk, &r2.token, &[]],
    );
    assert_eq!(r3.code, crate::wallet_api::PENDING);
    assert_eq!(
        wallet_call(33, [&[], &[], &[], &[], &[], &[], &r2.token, &[]]).code,
        crate::wallet_api::OK
    );
    assert_eq!(
        wallet_call(4, [&[], &[], &[], &[], &[], &[], &r2.token, &[]]).code,
        crate::wallet_api::OK
    );

    assert_eq!(
        vault_protected_reveal_step(ticket, VAULT_REVEAL_STEP_AUTHORIZED, NOW + 20).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let finished = crate::export_api::vault_custody_export_finish(begun.lease);
    assert_eq!(finished.status, VaultNativeStatus::Ok);
    // SAFETY: Valid allocation returned by export_finish, freed below.
    let bytes = Zeroizing::new(unsafe {
        std::slice::from_raw_parts(finished.response.data, finished.response.len).to_vec()
    });
    // SAFETY: Exact allocation from export_finish.
    unsafe { crate::vault_mobile_free(finished.response) };
    assert!(!bytes.is_empty() && bytes.len() <= ACCOUNT_REVEAL_MAX_BYTES);

    // SAFETY: Owned byte slice lives across the synchronous call.
    let stored =
        unsafe { vault_protected_reveal_store(ticket, bytes.as_ptr(), bytes.len(), NOW + 30) };
    assert_eq!(stored.status, VaultNativeStatus::Ok);
    let ready = vault_protected_reveal_snapshot(ticket);
    assert_eq!(ready.phase, VAULT_REVEAL_PHASE_READY);
    assert_ne!(ready.flags & VAULT_REVEAL_FLAG_READY, 0);
    assert_eq!(ready.retry_delay_ms, 0);

    // First read succeeds and immediately erases the buffer.
    let mut out = Zeroizing::new(vec![0u8; ACCOUNT_REVEAL_MAX_BYTES]);
    let mut out_len = 0usize;
    // SAFETY: `out` is writable for `out.len()` bytes; `out_len` is valid.
    let read1 = unsafe {
        vault_protected_reveal_read(ticket, out.as_mut_ptr(), out.len(), &mut out_len, NOW + 40)
    };
    assert_eq!(read1.status, VaultNativeStatus::Ok);
    assert_eq!(read1.outcome, VAULT_PROTECTED_OUTCOME_COMPLETED);
    assert_eq!(out_len, bytes.len());
    assert_eq!(&out[..out_len], bytes.as_slice());

    // Second read returns empty and ABSENT.
    let mut out_len2 = 99usize;
    // SAFETY: `out` is writable for `out.len()` bytes; `out_len2` is valid.
    let read2 = unsafe {
        vault_protected_reveal_read(ticket, out.as_mut_ptr(), out.len(), &mut out_len2, NOW + 50)
    };
    assert_eq!(read2.status, VaultNativeStatus::InvalidHandle);
    assert_eq!(out_len2, 0);
    assert_ne!(
        vault_protected_reveal_snapshot(ticket).flags & VAULT_REVEAL_FLAG_CONSUMED,
        0
    );
    assert_eq!(
        crate::viewing_api::protected::vault_protected_is_slot_free(),
        1
    );
    let _ = vault_work_end(ticket);
}

#[test]
fn end_to_end_receive_address_reveal_needs_no_credential() {
    let _guard = crate::global_c_abi_test_guard();
    let _root = setup_real_wallet();

    let ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_reveal_begin(
            ticket,
            VAULT_PROTECTED_INTENT_RECEIVE_ADDRESS_REVEAL,
            NOW,
            FOREGROUND
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let snap = vault_protected_reveal_snapshot(ticket);
    assert_eq!(snap.phase, VAULT_REVEAL_PHASE_RENDERING);
    assert_ne!(snap.flags & VAULT_REVEAL_FLAG_RELEASE_PENDING, 0);

    let intent = [0x44u8; 32];
    // SAFETY: Fixed stack array lives across the call.
    let begun = unsafe {
        crate::export_api::vault_custody_export_begin(
            crate::export_api::RECEIVE_ADDRESS_EXPORT_KIND,
            intent.as_ptr(),
            intent.len(),
        )
    };
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    let finished = crate::export_api::vault_custody_export_finish(begun.lease);
    assert_eq!(finished.status, VaultNativeStatus::Ok);
    // SAFETY: Owned allocation from export_finish, freed below.
    let bytes = Zeroizing::new(unsafe {
        std::slice::from_raw_parts(finished.response.data, finished.response.len).to_vec()
    });
    // SAFETY: Exact allocation from export_finish.
    unsafe { crate::vault_mobile_free(finished.response) };

    // SAFETY: Owned slice lives across the synchronous call.
    assert_eq!(
        unsafe { vault_protected_reveal_store(ticket, bytes.as_ptr(), bytes.len(), NOW + 10) }
            .status,
        VaultNativeStatus::Ok
    );
    let mut out = Zeroizing::new(vec![0u8; DISPLAY_REVEAL_MAX_BYTES]);
    let mut out_len = 0usize;
    // SAFETY: `out` is writable for `out.len()` bytes; `out_len` is valid.
    let read = unsafe {
        vault_protected_reveal_read(ticket, out.as_mut_ptr(), out.len(), &mut out_len, NOW + 20)
    };
    assert_eq!(read.status, VaultNativeStatus::Ok);
    assert_eq!(out_len, bytes.len());
    let _ = vault_work_end(ticket);
}

#[test]
fn end_to_end_quantum_account_reveal_purpose6_consumes_grant_once() {
    let _guard = crate::global_c_abi_test_guard();
    let root_bytes = setup_real_wallet();

    let ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_reveal_begin(
            ticket,
            VAULT_PROTECTED_INTENT_QUANTUM_ACCOUNT_REVEAL,
            NOW,
            FOREGROUND
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    assert_eq!(
        vault_protected_reveal_snapshot(ticket).phase,
        VAULT_REVEAL_PHASE_AUTHORIZING
    );

    // Purpose-6 read via real wallet commands (cmd 2 kind [7] intent [6, ...]).
    let mut intent = [0x55u8; 33];
    intent[0] = 6;
    let session = wallet_call(15, [&[]; 8]);
    assert_eq!(session.code, crate::wallet_api::OK);
    let clk = clock_bytes(NOW + 10);
    let r2 = wallet_call(
        2,
        [
            &root_bytes[..],
            &[],
            &[],
            &[],
            &intent,
            &clk,
            session.extra.as_slice(),
            &[7],
        ],
    );
    assert_eq!(r2.code, crate::wallet_api::OK);
    crate::storage::with_wallet(|files| files.persist_counter(&r2.counter)).unwrap();
    let r3 = wallet_call(
        3,
        [&root_bytes[..], &[], &[], PIN, &[], &clk, &r2.token, &[]],
    );
    assert_eq!(r3.code, crate::wallet_api::PENDING);
    assert_eq!(
        wallet_call(33, [&[], &[], &[], &[], &[], &[], &r2.token, &[]]).code,
        crate::wallet_api::OK
    );
    let r4 = wallet_call(4, [&[], &[], &[], &[], &[], &[], &r2.token, &[]]);
    assert_eq!(r4.code, crate::wallet_api::OK);
    let read_token = r4.token;
    let r5 = wallet_call(
        5,
        [
            &root_bytes[..],
            &[],
            &[],
            &[],
            &intent,
            &[],
            &[],
            &read_token,
        ],
    );
    assert_eq!(r5.code, crate::wallet_api::OK);

    assert_eq!(
        vault_protected_reveal_step(ticket, VAULT_REVEAL_STEP_AUTHORIZED, NOW + 20).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    // SAFETY: Owned response slice lives across the synchronous call.
    let qr = unsafe {
        crate::pq_transparent_api::vault_custody_pq_account_qr(r5.extra.as_ptr(), r5.extra.len())
    };
    assert_eq!(qr.status, VaultNativeStatus::Ok);
    // SAFETY: Owned allocation from pq_account_qr, freed below.
    let bytes = Zeroizing::new(unsafe {
        std::slice::from_raw_parts(qr.response.data, qr.response.len).to_vec()
    });
    // SAFETY: Exact allocation from pq_account_qr.
    unsafe { crate::vault_mobile_free(qr.response) };

    // Grant was consumed once: reusing the exact same record reveals nothing.
    // SAFETY: Owned slice lives across the call.
    let replay = unsafe {
        crate::pq_transparent_api::vault_custody_pq_account_qr(r5.extra.as_ptr(), r5.extra.len())
    };
    assert_eq!(replay.status, VaultNativeStatus::BindingMismatch);

    // SAFETY: Owned slice lives across the call.
    assert_eq!(
        unsafe { vault_protected_reveal_store(ticket, bytes.as_ptr(), bytes.len(), NOW + 30) }
            .status,
        VaultNativeStatus::Ok
    );
    let mut out = Zeroizing::new(vec![0u8; DISPLAY_REVEAL_MAX_BYTES]);
    let mut out_len = 0usize;
    // SAFETY: `out` is writable for `out.len()` bytes; `out_len` is valid.
    let read = unsafe {
        vault_protected_reveal_read(ticket, out.as_mut_ptr(), out.len(), &mut out_len, NOW + 40)
    };
    assert_eq!(read.status, VaultNativeStatus::Ok);
    assert_eq!(out_len, bytes.len());
    let _ = vault_work_end(ticket);
}

#[test]
fn plain_account_reveal_enforces_1536_byte_cap() {
    let _guard = crate::global_c_abi_test_guard();
    let _root = setup_real_wallet();
    let ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_reveal_begin(
            ticket,
            VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL,
            NOW,
            FOREGROUND
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    assert_eq!(
        vault_protected_reveal_step(ticket, VAULT_REVEAL_STEP_AUTHORIZED, NOW + 10).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let too_big = vec![0xABu8; ACCOUNT_REVEAL_MAX_BYTES + 1];
    // SAFETY: Owned slice lives across the call.
    let res =
        unsafe { vault_protected_reveal_store(ticket, too_big.as_ptr(), too_big.len(), NOW + 20) };
    assert_eq!(res.status, VaultNativeStatus::ResponseLimit);
    assert_eq!(
        vault_protected_reveal_snapshot(ticket).phase,
        VAULT_REVEAL_PHASE_TERMINAL
    );
    assert_eq!(
        vault_protected_reveal_snapshot(ticket).flags & VAULT_REVEAL_FLAG_READY,
        0
    );
    let _ = vault_work_end(ticket);
}

#[test]
fn cancel_inactive_background_lock_and_expiry_erase_payload_and_show_no_account() {
    let _guard = crate::global_c_abi_test_guard();
    let _root = setup_real_wallet();
    owner().lock().unwrap().auto_lock.set_delay_seconds(30);

    for ev in [
        LIFECYCLE_INACTIVE,
        LIFECYCLE_BACKGROUND,
        LIFECYCLE_USER_LOCK,
    ] {
        let _ = vault_lifecycle_event(LIFECYCLE_ACTIVE, NOW, FOREGROUND, 0);
        let ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
        assert_eq!(
            vault_protected_reveal_begin(
                ticket,
                VAULT_PROTECTED_INTENT_RECEIVE_ADDRESS_REVEAL,
                NOW,
                FOREGROUND
            )
            .reply,
            VAULT_PROTECTED_OUTCOME_NONE
        );
        let sample = b"private-sample-bytes";
        // SAFETY: Static slice lives across the call.
        assert_eq!(
            unsafe { vault_protected_reveal_store(ticket, sample.as_ptr(), sample.len(), NOW + 5) }
                .status,
            VaultNativeStatus::Ok
        );
        let _ = vault_lifecycle_event(ev, NOW + 10, FOREGROUND, 0);
        let mut out = Zeroizing::new(vec![0u8; 64]);
        let mut out_len = 99usize;
        // SAFETY: Writable stack/heap buffers live across the call.
        let read = unsafe {
            vault_protected_reveal_read(ticket, out.as_mut_ptr(), out.len(), &mut out_len, NOW + 15)
        };
        assert_eq!(read.status, VaultNativeStatus::InvalidHandle);
        assert_eq!(out_len, 0);
        assert_eq!(
            vault_protected_reveal_snapshot(ticket).flags & VAULT_REVEAL_FLAG_READY,
            0
        );
        let _ = vault_work_end(ticket);
    }

    // Sleep-skipping 120s deadline via now_ms WAKE on a fresh unlocked wallet.
    let _root2 = setup_real_wallet();
    let _ = vault_lifecycle_event(LIFECYCLE_ACTIVE, NOW + 20, FOREGROUND, 0);
    let t_exp = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_reveal_begin(
            t_exp,
            VAULT_PROTECTED_INTENT_RECEIVE_ADDRESS_REVEAL,
            NOW + 20,
            FOREGROUND
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let sample = b"expiring-sample";
    // SAFETY: Static slice lives across the call.
    assert_eq!(
        unsafe { vault_protected_reveal_store(t_exp, sample.as_ptr(), sample.len(), NOW + 25) }
            .status,
        VaultNativeStatus::Ok
    );
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, DEADLINE + 20, FOREGROUND, 0);
    assert_eq!(
        vault_protected_reveal_snapshot(t_exp).outcome,
        VAULT_PROTECTED_OUTCOME_EXPIRED
    );
    let mut out = Zeroizing::new(vec![0u8; 64]);
    let mut out_len = 99usize;
    // SAFETY: Writable buffers live across the call.
    let read = unsafe {
        vault_protected_reveal_read(
            t_exp,
            out.as_mut_ptr(),
            out.len(),
            &mut out_len,
            DEADLINE + 25,
        )
    };
    assert_eq!(read.status, VaultNativeStatus::InvalidHandle);
    assert_eq!(out_len, 0);
    let _ = vault_work_end(t_exp);
}

#[test]
fn every_protected_reveal_export_catches_panics() {
    let _guard = crate::global_c_abi_test_guard();
    arm_export_panic_for_test();
    assert_eq!(
        vault_protected_reveal_begin(1, VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL, NOW, FOREGROUND)
            .status,
        VaultNativeStatus::Internal
    );
    arm_export_panic_for_test();
    assert_eq!(
        vault_protected_reveal_snapshot(1).outcome,
        VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN
    );
    arm_export_panic_for_test();
    assert_eq!(
        vault_protected_reveal_step(1, VAULT_REVEAL_STEP_AUTHORIZED, NOW).status,
        VaultNativeStatus::Internal
    );
    arm_export_panic_for_test();
    let sample = [1u8; 4];
    // SAFETY: Stack array lives across the call.
    assert_eq!(
        unsafe { vault_protected_reveal_store(1, sample.as_ptr(), sample.len(), NOW) }.status,
        VaultNativeStatus::Internal
    );
    arm_export_panic_for_test();
    let mut out = [0u8; 4];
    let mut out_len = 0usize;
    // SAFETY: Stack buffers live across the call.
    assert_eq!(
        unsafe { vault_protected_reveal_read(1, out.as_mut_ptr(), out.len(), &mut out_len, NOW) }
            .status,
        VaultNativeStatus::Internal
    );
    arm_export_panic_for_test();
    assert_eq!(
        vault_protected_reveal_cancel(1, VAULT_PROTECTED_REASON_USER, NOW).status,
        VaultNativeStatus::Internal
    );
    arm_export_panic_for_test();
    assert_eq!(
        vault_protected_reveal_ack(1, 1, NOW).status,
        VaultNativeStatus::Internal
    );
}
