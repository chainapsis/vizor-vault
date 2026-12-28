use super::*;
use crate::viewing_api::admission::{VAULT_FACT_DEVICE_SAFE, VAULT_FACT_FOREGROUND};
use crate::viewing_api::lifecycle::{
    LIFECYCLE_ACTIVE, LIFECYCLE_BACKGROUND, LIFECYCLE_INACTIVE, LIFECYCLE_USER_LOCK,
    LIFECYCLE_WAKE, vault_lifecycle_event,
};
use crate::viewing_api::private_work::VAULT_WORK_CREDENTIAL;
use crate::viewing_api::protected::test_support::{
    TEST_PIN as PIN, authorize_account_reveal_via_wallet, clock_bytes, finish_account_reveal_proof,
    wallet_call,
};
use crate::viewing_api::protected::{
    VAULT_PROTECTED_OUTCOME_CANCELLED, VAULT_PROTECTED_OUTCOME_EXPIRED,
    VAULT_PROTECTED_OUTCOME_INACTIVE, VAULT_PROTECTED_OUTCOME_INTERRUPTED,
    VAULT_PROTECTED_OUTCOME_LOCKED,
};
use crate::viewing_api::{owner, vault_work_begin, vault_work_end};

const NOW: u64 = 3_000_000;
const DEADLINE: u64 = NOW + PROTECTED_TIMEOUT_MS;
const FOREGROUND: u32 = VAULT_FACT_FOREGROUND | VAULT_FACT_DEVICE_SAFE;

fn setup_real_wallet() -> Box<Zeroizing<[u8; 64]>> {
    crate::viewing_api::protected::test_support::setup_real_wallet(NOW, "Public reveal")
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
    let root = setup_real_wallet();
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
    let lease = authorize_account_reveal_via_wallet(&root[..], NOW + 5);
    assert_eq!(
        vault_protected_reveal_step(ticket, VAULT_REVEAL_STEP_AUTHORIZED, NOW + 10).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    finish_account_reveal_proof(lease);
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
    owner()
        .lock()
        .unwrap()
        .lifecycle
        .auto_lock
        .set_delay_seconds(30);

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

    // Sleep-skipping 300s deadline via now_ms WAKE on a fresh unlocked wallet.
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

#[test]
fn r1_reveal_cancelled_while_render_held_ends_without_worker() {
    let _guard = crate::global_c_abi_test_guard();
    for (name, end_event, expected, background_grace) in [
        (
            "background",
            LIFECYCLE_BACKGROUND,
            VAULT_PROTECTED_OUTCOME_INACTIVE,
            true,
        ),
        (
            "lock",
            LIFECYCLE_USER_LOCK,
            VAULT_PROTECTED_OUTCOME_LOCKED,
            false,
        ),
        ("cancel", 0, VAULT_PROTECTED_OUTCOME_CANCELLED, false),
        ("deadline", 1, VAULT_PROTECTED_OUTCOME_EXPIRED, false),
        ("ticket_end", 2, VAULT_PROTECTED_OUTCOME_INTERRUPTED, false),
    ] {
        let root = setup_real_wallet();
        if background_grace {
            owner()
                .lock()
                .unwrap()
                .lifecycle
                .auto_lock
                .set_delay_seconds(30);
        }
        let t = vault_work_begin(VAULT_WORK_CREDENTIAL);
        assert_eq!(
            vault_protected_reveal_begin(t, VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL, NOW, FOREGROUND)
                .reply,
            VAULT_PROTECTED_OUTCOME_NONE
        );
        let lease = authorize_account_reveal_via_wallet(&root[..], NOW + 5);
        let _ = vault_lifecycle_event(LIFECYCLE_INACTIVE, NOW + 10, VAULT_FACT_DEVICE_SAFE, 0);
        assert_eq!(
            vault_protected_reveal_step(t, VAULT_REVEAL_STEP_AUTHORIZED, NOW + 20).reply,
            VAULT_PROTECTED_OUTCOME_NONE,
            "{name}: AUTHORIZED while inactive enters the RENDER hold"
        );
        finish_account_reveal_proof(lease);
        let held = vault_protected_reveal_snapshot(t);
        assert_eq!(held.phase, VAULT_REVEAL_PHASE_RENDERING, "{name}");
        assert_eq!(held.action, VAULT_REVEAL_ACTION_RENDER, "{name}");
        assert!(held.retry_delay_ms > 0, "{name}: RENDER is held");
        // F3: a second transient INACTIVE must not cancel the held render.
        let _ = vault_lifecycle_event(LIFECYCLE_INACTIVE, NOW + 25, VAULT_FACT_DEVICE_SAFE, 0);
        assert_eq!(
            crate::vault_protected_snapshot(t).outcome,
            VAULT_PROTECTED_OUTCOME_NONE
        );
        let still = vault_protected_reveal_snapshot(t);
        assert_eq!(still.phase, VAULT_REVEAL_PHASE_RENDERING, "{name}");
        assert_eq!(still.outcome, VAULT_PROTECTED_OUTCOME_NONE, "{name}");

        match end_event {
            0 => {
                let _ = vault_protected_reveal_cancel(t, VAULT_PROTECTED_REASON_USER, NOW + 30);
            }
            1 => {
                let _ = vault_lifecycle_event(LIFECYCLE_WAKE, held.deadline_ms, FOREGROUND, 0);
            }
            2 => {
                assert_eq!(vault_work_end(t), VaultNativeStatus::Ok);
            }
            _ => {
                let facts = if end_event == LIFECYCLE_BACKGROUND {
                    VAULT_FACT_DEVICE_SAFE
                } else {
                    FOREGROUND
                };
                let _ = vault_lifecycle_event(end_event, NOW + 20, facts, 0);
            }
        }
        // Only WAKE afterwards must not change the terminal result.
        let after = if end_event == 1 {
            held.deadline_ms + 1
        } else {
            NOW + 30
        };
        let wake = vault_lifecycle_event(LIFECYCLE_WAKE, after, FOREGROUND, 0);
        assert_eq!(wake.status, VaultNativeStatus::Ok, "{name}");
        let end = vault_protected_reveal_snapshot(t);
        assert_eq!(end.phase, VAULT_REVEAL_PHASE_TERMINAL, "{name}");
        assert_eq!(end.outcome, expected, "{name}");
        assert_ne!(end.action, 0, "{name}");
        assert_eq!(
            crate::viewing_api::protected::vault_protected_is_slot_free(),
            1,
            "{name}: slot must be free after held cancellation"
        );
        let _ = vault_lifecycle_event(LIFECYCLE_ACTIVE, after + 1, FOREGROUND, 0);
        if end_event != 2 {
            let _ = vault_work_end(t);
        }
        if end_event == LIFECYCLE_USER_LOCK {
            // A real Lock blocks new work through admission; the slot itself
            // is already free above.
            continue;
        }
        let next = vault_work_begin(VAULT_WORK_CREDENTIAL);
        assert_ne!(next, 0, "{name}");
        assert_eq!(
            vault_protected_reveal_begin(
                next,
                VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL,
                after + 2,
                FOREGROUND
            )
            .reply,
            VAULT_PROTECTED_OUTCOME_NONE,
            "{name}: new reveal starts after ACTIVE"
        );
        let _ = vault_protected_reveal_cancel(next, VAULT_PROTECTED_REASON_USER, after + 3);
        let _ = vault_work_end(next);
    }
}

#[test]
fn reveal_step_requires_its_own_proof_no_proof_no_account() {
    let _guard = crate::global_c_abi_test_guard();
    let _root = setup_real_wallet();
    for intent in [
        VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL,
        VAULT_PROTECTED_INTENT_QUANTUM_ACCOUNT_REVEAL,
    ] {
        let ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
        assert_eq!(
            vault_protected_reveal_begin(ticket, intent, NOW, FOREGROUND).reply,
            VAULT_PROTECTED_OUTCOME_NONE
        );
        // An account export lease alone is not a proof: it has no verified
        // credential until the kind-8 proof finishes, and QS needs its grant.
        if intent == VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL {
            let raw_intent = [7u8; 32];
            // SAFETY: Fixed array lives across the synchronous call.
            let begun = unsafe {
                crate::export_api::vault_custody_export_begin(
                    crate::export_api::ACCOUNT_EXPORT_KIND,
                    raw_intent.as_ptr(),
                    raw_intent.len(),
                )
            };
            assert_eq!(begun.status, VaultNativeStatus::Ok);
        }
        let denied = vault_protected_reveal_step(ticket, VAULT_REVEAL_STEP_AUTHORIZED, NOW + 10);
        assert_eq!(
            denied.reply, VAULT_PROTECTED_OUTCOME_DENIED,
            "intent {intent}"
        );
        let snap = vault_protected_reveal_snapshot(ticket);
        assert_eq!(snap.phase, VAULT_REVEAL_PHASE_TERMINAL);
        assert_eq!(snap.outcome, VAULT_PROTECTED_OUTCOME_DENIED);
        let bytes = b"must-not-appear";
        // SAFETY: Static slice lives across the call.
        let stored =
            unsafe { vault_protected_reveal_store(ticket, bytes.as_ptr(), bytes.len(), NOW + 20) };
        assert_eq!(stored.reply, VAULT_PROTECTED_OUTCOME_ABSENT);
        let mut out = [0u8; 64];
        let mut out_len = 99usize;
        // SAFETY: Writable stack buffers live across the call.
        let read = unsafe {
            vault_protected_reveal_read(ticket, out.as_mut_ptr(), out.len(), &mut out_len, NOW + 30)
        };
        assert_eq!(out_len, 0);
        assert_ne!(read.outcome, VAULT_PROTECTED_OUTCOME_COMPLETED);
        assert_eq!(
            crate::viewing_api::protected::vault_protected_is_slot_free(),
            1
        );
        let _ = vault_work_end(ticket);
    }
}

#[test]
fn reveal_lost_native_work_at_total_limit_ends_uncertain_locks_and_frees_slot() {
    let _guard = crate::global_c_abi_test_guard();
    let root = setup_real_wallet();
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
    assert_ne!(
        vault_protected_reveal_snapshot(ticket).flags & VAULT_REVEAL_FLAG_RELEASE_PENDING,
        0
    );
    assert_ne!(root.len(), 0);
    // Only WAKE at the sleep-inclusive total limit; native never reports the
    // render worker.
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, DEADLINE, FOREGROUND, 0);
    let snap = vault_protected_reveal_snapshot(ticket);
    assert_eq!(snap.phase, VAULT_REVEAL_PHASE_TERMINAL);
    assert_eq!(snap.outcome, VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN);
    assert_eq!(snap.flags & VAULT_REVEAL_FLAG_RELEASE_PENDING, 0);
    assert_ne!(snap.flags & VAULT_REVEAL_FLAG_CLEANUP_UNCERTAIN, 0);
    assert_eq!(
        crate::viewing_api::protected::vault_protected_is_slot_free(),
        1
    );
    assert!(crate::viewing_api::wallet_locked_for_test());
    // A late render result must not resurrect or change the terminal flow.
    let late = vault_protected_reveal_step(ticket, VAULT_REVEAL_STEP_RENDER_FAILED, DEADLINE + 10);
    assert_eq!(late.reply, VAULT_PROTECTED_OUTCOME_INVALID_REQUEST);
    let after = vault_protected_reveal_snapshot(ticket);
    assert_eq!(after.outcome, VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN);
    assert_eq!(after.phase, VAULT_REVEAL_PHASE_TERMINAL);
    let _ = vault_work_end(ticket);
}

#[test]
fn reveal_first_cancel_reason_wins_over_later_events() {
    let _guard = crate::global_c_abi_test_guard();
    for (first, second, expected) in [
        (
            crate::viewing_api::protected::VAULT_PROTECTED_REASON_USER,
            crate::viewing_api::protected::VAULT_PROTECTED_REASON_LOCK,
            VAULT_PROTECTED_OUTCOME_CANCELLED,
        ),
        (
            crate::viewing_api::protected::VAULT_PROTECTED_REASON_LOCK,
            crate::viewing_api::protected::VAULT_PROTECTED_REASON_USER,
            VAULT_PROTECTED_OUTCOME_LOCKED,
        ),
    ] {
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
        let _ = vault_protected_reveal_cancel(ticket, first, NOW + 5);
        let _ = vault_protected_reveal_cancel(ticket, second, NOW + 6);
        let payload = b"first-reason";
        // SAFETY: Static slice lives across the synchronous call.
        let stored = unsafe {
            vault_protected_reveal_store(ticket, payload.as_ptr(), payload.len(), NOW + 10)
        };
        assert_eq!(stored.reply, expected);
        assert_eq!(vault_protected_reveal_snapshot(ticket).outcome, expected);
        let _ = vault_work_end(ticket);
    }
}
