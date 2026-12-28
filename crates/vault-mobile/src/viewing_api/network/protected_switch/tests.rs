use super::*;
use crate::viewing_api::admission::{VAULT_FACT_DEVICE_SAFE, VAULT_FACT_FOREGROUND};
use crate::viewing_api::lifecycle::{
    LIFECYCLE_ACTIVE, LIFECYCLE_BACKGROUND, LIFECYCLE_INACTIVE, LIFECYCLE_USER_LOCK,
    LIFECYCLE_WAKE, vault_lifecycle_event,
};
use crate::viewing_api::private_work::VAULT_WORK_CREDENTIAL;
use crate::viewing_api::protected::test_support::{
    authorize_account_reveal_via_wallet, clock_bytes, finish_account_reveal_proof, wallet_call,
};
use crate::viewing_api::protected::{
    VAULT_PROTECTED_OUTCOME_CANCELLED, VAULT_PROTECTED_OUTCOME_EXPIRED,
    VAULT_PROTECTED_OUTCOME_INACTIVE, VAULT_PROTECTED_OUTCOME_LOCKED,
};
use crate::viewing_api::{vault_work_begin, vault_work_end};

const NOW: u64 = 2_000_000;
const DEADLINE: u64 = NOW + crate::viewing_api::protected::PROTECTED_TIMEOUT_MS;
const FOREGROUND: u32 = VAULT_FACT_FOREGROUND | VAULT_FACT_DEVICE_SAFE;

fn setup_real_wallet() -> (Box<Zeroizing<[u8; 64]>>, [u8; 32]) {
    let root_bytes =
        crate::viewing_api::protected::test_support::setup_real_wallet(NOW, "Public switch");
    let binding = wallet_call(13, [&[]; 8]);
    assert_eq!(binding.code, crate::wallet_api::OK);
    let custody_gen: [u8; 32] = binding.extra.as_slice().try_into().unwrap();
    // SAFETY: Fixed-size stack array lives across the synchronous call.
    assert_eq!(
        unsafe { vault_network_bind_current(custody_gen.as_ptr(), custody_gen.len()) },
        VaultNativeStatus::Ok
    );
    (root_bytes, custody_gen)
}

fn authorize_testnet_via_wallet(
    root_bytes: &[u8],
    custody_gen: &[u8; 32],
    now_ms: u64,
) -> VaultNativeToken {
    let session = wallet_call(15, [&[]; 8]);
    assert_eq!(session.code, crate::wallet_api::OK);
    // SAFETY: Stack array stays immutable for the call.
    let begun =
        unsafe { vault_network_authorization_begin(custody_gen.as_ptr(), custody_gen.len()) };
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    let clk = clock_bytes(now_ms);
    let r2 = wallet_call(
        2,
        [
            root_bytes,
            &[],
            &[],
            &[],
            &begun.token.bytes,
            &clk,
            session.extra.as_slice(),
            &[9],
        ],
    );
    assert_eq!(r2.code, crate::wallet_api::OK);
    crate::storage::with_wallet(|files| files.persist_counter(&r2.counter)).unwrap();
    let r3 = wallet_call(
        3,
        [
            root_bytes,
            &[],
            &[],
            crate::viewing_api::protected::test_support::TEST_PIN,
            &[],
            &clk,
            &r2.token,
            &[],
        ],
    );
    assert_eq!(r3.code, crate::wallet_api::PENDING);
    let r33 = wallet_call(33, [&[], &[], &[], &[], &[], &[], &r2.token, &[]]);
    assert_eq!(r33.code, crate::wallet_api::OK);
    let r4 = wallet_call(4, [&[], &[], &[], &[], &[], &[], &r2.token, &[]]);
    assert_eq!(r4.code, crate::wallet_api::OK);
    begun.token
}

#[test]
fn end_to_end_testnet_uncached_mainnet_return_and_cached_testnet_consume_proof() {
    let _guard = crate::global_c_abi_test_guard();
    let root_bytes =
        crate::viewing_api::protected::test_support::setup_real_wallet(NOW, "Public switch");

    // 1. Uncached Mainnet -> Testnet switch with real purpose-9 wallet proof.
    let t1 = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_ne!(t1, 0);
    let begun = vault_protected_switch_begin(t1, NetworkId::Testnet as u32, NOW, FOREGROUND);
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    assert_eq!(begun.reply, VAULT_PROTECTED_OUTCOME_NONE);
    let s = vault_protected_switch_snapshot(t1);
    assert_eq!(s.phase, VAULT_SWITCH_PHASE_AUTHORIZING);
    assert_eq!(s.action, VAULT_SWITCH_ACTION_AUTHORIZE);
    assert_eq!(s.retry_delay_ms, 0);

    let binding = wallet_call(13, [&[]; 8]);
    assert_eq!(binding.code, crate::wallet_api::OK);
    let custody_gen: [u8; 32] = binding.extra.as_slice().try_into().unwrap();
    // SAFETY: Fixed-size stack array lives across the synchronous call.
    assert_eq!(
        unsafe { vault_network_bind_current(custody_gen.as_ptr(), custody_gen.len()) },
        VaultNativeStatus::Ok
    );
    let auth_token = authorize_testnet_via_wallet(&root_bytes[..], &custody_gen, NOW + 10);
    let step_auth = vault_protected_switch_step(
        t1,
        VAULT_SWITCH_STEP_AUTHORIZED,
        VAULT_SWITCH_STEP_STATUS_OK,
        NOW + 20,
    );
    assert_eq!(step_auth.reply, VAULT_PROTECTED_OUTCOME_NONE);
    assert_eq!(
        vault_protected_switch_snapshot(t1).phase,
        VAULT_SWITCH_PHASE_STAGING
    );

    // SAFETY: Fixed buffers remain live and immutable across the call.
    let staged = unsafe {
        vault_network_switch_begin(
            NetworkId::Testnet as u32,
            custody_gen.as_ptr(),
            custody_gen.len(),
            auth_token.bytes.as_ptr(),
            auth_token.bytes.len(),
        )
    };
    assert_eq!(staged.status, VaultNativeStatus::Ok);
    assert_eq!(staged.requires_read, 1);

    let step_stage = vault_protected_switch_step(
        t1,
        VAULT_SWITCH_STEP_STAGED_READ,
        VAULT_SWITCH_STEP_STATUS_OK,
        NOW + 30,
    );
    assert_eq!(step_stage.reply, VAULT_PROTECTED_OUTCOME_NONE);
    let preparing = vault_protected_switch_snapshot(t1);
    assert_eq!(preparing.phase, VAULT_SWITCH_PHASE_PREPARING);
    assert_ne!(preparing.flags & VAULT_SWITCH_FLAG_RELEASE_PENDING, 0);
    assert_ne!(preparing.flags & VAULT_SWITCH_FLAG_REQUIRES_READ, 0);

    // Real protected read under the switch token (cmd 5).
    let r5 = wallet_call(
        5,
        [
            &root_bytes[..],
            &[],
            &[],
            &[],
            &[],
            &[],
            &staged.token.bytes,
            &[],
        ],
    );
    assert_eq!(r5.code, crate::wallet_api::OK);
    // SAFETY: Owned response slice lives across the synchronous call.
    assert_eq!(
        unsafe {
            vault_network_switch_prepare(staged.token.clone(), r5.extra.as_ptr(), r5.extra.len())
        },
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_network_state().network, NetworkId::Mainnet as u32);
    let step_prep = vault_protected_switch_step(
        t1,
        VAULT_SWITCH_STEP_PREPARED,
        VAULT_SWITCH_STEP_STATUS_OK,
        NOW + 40,
    );
    assert_eq!(step_prep.reply, VAULT_PROTECTED_OUTCOME_NONE);
    assert_eq!(
        vault_protected_switch_snapshot(t1).phase,
        VAULT_SWITCH_PHASE_COMMITTING
    );

    assert_eq!(
        vault_protected_switch_step(
            t1,
            VAULT_SWITCH_STEP_COMMIT_BEGIN,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 50
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    assert_eq!(
        vault_network_switch_commit(staged.token),
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_network_state().network, NetworkId::Testnet as u32);
    let step_commit = vault_protected_switch_step(
        t1,
        VAULT_SWITCH_STEP_COMMITTED,
        VAULT_SWITCH_STEP_STATUS_OK,
        NOW + 60,
    );
    assert_eq!(step_commit.reply, VAULT_PROTECTED_OUTCOME_COMPLETED);
    let done = vault_protected_switch_snapshot(t1);
    assert_eq!(done.phase, VAULT_SWITCH_PHASE_TERMINAL);
    assert_eq!(done.flags & VAULT_SWITCH_FLAG_RELEASE_PENDING, 0);
    assert_ne!(done.flags & VAULT_SWITCH_FLAG_SLOT_FREE, 0);
    let _ = vault_work_end(t1);

    // 2. Testnet -> Mainnet return needs NO credential or biometric prompt.
    let t2 = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_switch_begin(t2, NetworkId::Mainnet as u32, NOW + 100, FOREGROUND).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    assert_eq!(
        vault_protected_switch_snapshot(t2).phase,
        VAULT_SWITCH_PHASE_STAGING
    );
    // SAFETY: Fixed buffer lives across the synchronous call; null auth for Mainnet.
    let staged_main = unsafe {
        vault_network_switch_begin(
            NetworkId::Mainnet as u32,
            custody_gen.as_ptr(),
            custody_gen.len(),
            ptr::null(),
            0,
        )
    };
    assert_eq!(staged_main.status, VaultNativeStatus::Ok);
    assert_eq!(staged_main.requires_read, 0);
    assert_eq!(
        vault_protected_switch_step(
            t2,
            VAULT_SWITCH_STEP_STAGED_CACHED,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 110
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    assert_eq!(
        vault_protected_switch_step(
            t2,
            VAULT_SWITCH_STEP_COMMIT_BEGIN,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 120
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    assert_eq!(
        vault_network_switch_commit(staged_main.token),
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_network_state().network, NetworkId::Mainnet as u32);
    assert_eq!(
        vault_protected_switch_step(
            t2,
            VAULT_SWITCH_STEP_COMMITTED,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 130
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_COMPLETED
    );
    let _ = vault_work_end(t2);

    // 3. Cached Mainnet -> Testnet still requires and consumes a fresh proof once.
    let t3 = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_switch_begin(t3, NetworkId::Testnet as u32, NOW + 200, FOREGROUND).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    assert_eq!(
        vault_protected_switch_snapshot(t3).phase,
        VAULT_SWITCH_PHASE_AUTHORIZING
    );
    // Replaying the old token fails!
    assert_eq!(
        vault_protected_switch_step(
            t3,
            VAULT_SWITCH_STEP_AUTHORIZED,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 210
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_DENIED
    );
    assert_eq!(vault_network_state().network, NetworkId::Mainnet as u32);
    let _ = vault_work_end(t3);

    // Fresh proof for cached Testnet succeeds and is consumed.
    let t4 = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_switch_begin(t4, NetworkId::Testnet as u32, NOW + 300, FOREGROUND).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let fresh_auth = authorize_testnet_via_wallet(&root_bytes[..], &custody_gen, NOW + 310);
    assert_eq!(
        vault_protected_switch_step(
            t4,
            VAULT_SWITCH_STEP_AUTHORIZED,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 320
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    // SAFETY: Fixed buffers remain live across the call.
    let staged_cached = unsafe {
        vault_network_switch_begin(
            NetworkId::Testnet as u32,
            custody_gen.as_ptr(),
            custody_gen.len(),
            fresh_auth.bytes.as_ptr(),
            fresh_auth.bytes.len(),
        )
    };
    assert_eq!(staged_cached.status, VaultNativeStatus::Ok);
    assert_eq!(staged_cached.requires_read, 0);
    assert!(
        healthy_lock()
            .unwrap()
            .flows
            .network
            .authorization
            .is_none()
    );
    assert_eq!(
        vault_protected_switch_step(
            t4,
            VAULT_SWITCH_STEP_STAGED_CACHED,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 330
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    assert_eq!(
        vault_network_switch_commit(staged_cached.token),
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_protected_switch_step(
            t4,
            VAULT_SWITCH_STEP_COMMITTED,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 340
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_COMPLETED
    );
    assert_eq!(vault_network_state().network, NetworkId::Testnet as u32);
    let _ = vault_work_end(t4);

    // 4. Same-process Lock preserves selected network (Testnet).
    let _ = vault_lifecycle_event(LIFECYCLE_USER_LOCK, NOW + 400, FOREGROUND, 0);
    assert_eq!(vault_network_state().network, NetworkId::Testnet as u32);
}

#[test]
fn hidden_wallet_and_network_switch_refuse_each_other_both_ways() {
    let _guard = crate::global_c_abi_test_guard();
    let (_root, _gen) = setup_real_wallet();

    // Direction 1: switch active -> passphrase context open refused.
    let t1 = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_switch_begin(t1, NetworkId::Testnet as u32, NOW, FOREGROUND).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let hidden = crate::viewing_api::passphrase_context::vault_passphrase_context_begin();
    assert_eq!(hidden.status, VaultNativeStatus::Pending);
    let _ = vault_protected_switch_cancel(t1, VAULT_PROTECTED_REASON_USER, NOW + 10);
    let _ = vault_work_end(t1);

    // Direction 2: hidden context open -> switch begin refused.
    let hidden_ok = crate::viewing_api::passphrase_context::vault_passphrase_context_begin();
    assert_eq!(hidden_ok.status, VaultNativeStatus::Ok);
    let t2 = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_switch_begin(t2, NetworkId::Testnet as u32, NOW + 20, FOREGROUND).reply,
        VAULT_PROTECTED_OUTCOME_DENIED
    );
    assert_eq!(vault_network_state().network, NetworkId::Mainnet as u32);
    assert_eq!(
        crate::viewing_api::passphrase_context::vault_passphrase_context_cancel(hidden_ok.context),
        VaultNativeStatus::Ok
    );
    let _ = vault_work_end(t2);
}

#[test]
fn inactive_waits_background_cancels_and_sleep_skipping_deadline_expires() {
    let _guard = crate::global_c_abi_test_guard();
    let (root_bytes, custody_gen) = setup_real_wallet();
    owner()
        .lock()
        .unwrap()
        .lifecycle
        .auto_lock
        .set_delay_seconds(30);

    let t1 = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_switch_begin(t1, NetworkId::Testnet as u32, NOW, FOREGROUND).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    // Transient Inactive keeps an idle authorization unarmed.
    let _ = vault_lifecycle_event(LIFECYCLE_INACTIVE, NOW + 1_000, VAULT_FACT_DEVICE_SAFE, 0);
    assert_eq!(
        vault_protected_switch_snapshot(t1).phase,
        VAULT_SWITCH_PHASE_AUTHORIZING
    );
    assert_eq!(vault_protected_switch_snapshot(t1).deadline_ms, 0);
    let _ = vault_lifecycle_event(LIFECYCLE_ACTIVE, NOW + 2_000, FOREGROUND, 0);

    // Background cancels immediately and leaves Mainnet selected.
    let _ = vault_lifecycle_event(LIFECYCLE_BACKGROUND, NOW + 3_000, VAULT_FACT_DEVICE_SAFE, 0);
    assert_eq!(
        vault_protected_switch_snapshot(t1).outcome,
        VAULT_PROTECTED_OUTCOME_INACTIVE
    );
    assert_eq!(vault_network_state().network, NetworkId::Mainnet as u32);
    let _ = vault_work_end(t1);

    // Sleep-skipping 300s deadline via now_ms WAKE expires and drops unused proof.
    let _ = vault_lifecycle_event(LIFECYCLE_ACTIVE, NOW + 4_000, FOREGROUND, 0);
    let t2 = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_switch_begin(t2, NetworkId::Testnet as u32, NOW + 4_000, FOREGROUND).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let _ = authorize_testnet_via_wallet(&root_bytes[..], &custody_gen, NOW + 4_010);
    assert_eq!(
        vault_protected_switch_step(
            t2,
            VAULT_SWITCH_STEP_AUTHORIZED,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 4_020
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, DEADLINE + 4_020, FOREGROUND, 0);
    assert_eq!(
        vault_protected_switch_snapshot(t2).outcome,
        VAULT_PROTECTED_OUTCOME_EXPIRED
    );
    assert!(
        healthy_lock()
            .unwrap()
            .flows
            .network
            .authorization
            .is_none()
    );
    assert_eq!(vault_network_state().network, NetworkId::Mainnet as u32);
    let _ = vault_work_end(t2);
}

#[test]
fn prepare_cancel_and_uncertain_keep_former_network_and_hold_release_pending() {
    let _guard = crate::global_c_abi_test_guard();
    let (root_bytes, custody_gen) = setup_real_wallet();

    let t1 = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_switch_begin(t1, NetworkId::Testnet as u32, NOW, FOREGROUND).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let auth = authorize_testnet_via_wallet(&root_bytes[..], &custody_gen, NOW + 10);
    assert_eq!(
        vault_protected_switch_step(
            t1,
            VAULT_SWITCH_STEP_AUTHORIZED,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 20
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    // SAFETY: Fixed buffers remain live across the call.
    let staged = unsafe {
        vault_network_switch_begin(
            NetworkId::Testnet as u32,
            custody_gen.as_ptr(),
            custody_gen.len(),
            auth.bytes.as_ptr(),
            auth.bytes.len(),
        )
    };
    assert_eq!(staged.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_protected_switch_step(
            t1,
            VAULT_SWITCH_STEP_STAGED_READ,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 30
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );

    // Cancel while prepare is in flight: RELEASE_PENDING stays set!
    let _ = vault_protected_switch_cancel(t1, VAULT_PROTECTED_REASON_USER, NOW + 40);
    let c1 = vault_protected_switch_snapshot(t1);
    assert_eq!(c1.phase, VAULT_SWITCH_PHASE_CANCELLING);
    assert_eq!(c1.deadline_ms, NOW + 40 + 120_000);
    assert_ne!(c1.flags & VAULT_SWITCH_FLAG_RELEASE_PENDING, 0);
    assert_eq!(vault_network_state().network, NetworkId::Mainnet as u32);

    // Second cancel does not report clean CANCELLED while in flight.
    let _ = vault_protected_switch_cancel(t1, VAULT_PROTECTED_REASON_USER, NOW + 45);
    assert_ne!(
        vault_protected_switch_snapshot(t1).flags & VAULT_SWITCH_FLAG_RELEASE_PENDING,
        0
    );

    // Worker returns UNCERTAIN -> outcome is CLEANUP_UNCERTAIN, Mainnet stays selected.
    let done = vault_protected_switch_step(
        t1,
        VAULT_SWITCH_STEP_PREPARED,
        VAULT_SWITCH_STEP_STATUS_UNCERTAIN,
        NOW + 50,
    );
    assert_eq!(done.reply, VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN);
    let final_snap = vault_protected_switch_snapshot(t1);
    assert_eq!(final_snap.phase, VAULT_SWITCH_PHASE_TERMINAL);
    assert_eq!(final_snap.flags & VAULT_SWITCH_FLAG_RELEASE_PENDING, 0);
    assert_ne!(final_snap.flags & VAULT_SWITCH_FLAG_CLEANUP_UNCERTAIN, 0);
    assert_ne!(final_snap.flags & VAULT_SWITCH_FLAG_SLOT_FREE, 0);
    assert_eq!(vault_network_state().network, NetworkId::Mainnet as u32);
    let _ = vault_work_end(t1);
}

#[test]
fn every_protected_switch_export_catches_panics() {
    let _guard = crate::global_c_abi_test_guard();
    arm_export_panic_for_test();
    assert_eq!(
        vault_protected_switch_begin(1, NetworkId::Testnet as u32, NOW, FOREGROUND).status,
        VaultNativeStatus::Internal
    );
    arm_export_panic_for_test();
    assert_eq!(
        vault_protected_switch_snapshot(1).outcome,
        VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN
    );
    arm_export_panic_for_test();
    assert_eq!(
        vault_protected_switch_step(
            1,
            VAULT_SWITCH_STEP_AUTHORIZED,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW
        )
        .status,
        VaultNativeStatus::Internal
    );
    arm_export_panic_for_test();
    assert_eq!(
        vault_protected_switch_cancel(1, VAULT_PROTECTED_REASON_USER, NOW).status,
        VaultNativeStatus::Internal
    );
    arm_export_panic_for_test();
    assert_eq!(
        vault_protected_switch_ack(1, 1, NOW).status,
        VaultNativeStatus::Internal
    );
}

#[test]
fn review1_b1_reveal_survives_inactive_in_authorizing_and_holds_render_until_active() {
    let _guard = crate::global_c_abi_test_guard();
    let (wallet, _gen) = setup_real_wallet();
    let t = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        crate::viewing_api::reveal_flow::vault_protected_reveal_begin(
            t,
            crate::viewing_api::protected::VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL,
            NOW,
            FOREGROUND,
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let lease = authorize_account_reveal_via_wallet(&wallet[..], NOW + 5);
    let _ = vault_lifecycle_event(LIFECYCLE_INACTIVE, NOW + 10, VAULT_FACT_DEVICE_SAFE, 0);
    let after_inactive = crate::viewing_api::reveal_flow::vault_protected_reveal_snapshot(t);
    assert_eq!(
        after_inactive.phase,
        crate::viewing_api::reveal_flow::VAULT_REVEAL_PHASE_AUTHORIZING,
        "B1: reveal must survive INACTIVE while AUTHORIZING"
    );
    let auth = crate::viewing_api::reveal_flow::vault_protected_reveal_step(
        t,
        crate::viewing_api::reveal_flow::VAULT_REVEAL_STEP_AUTHORIZED,
        NOW + 20,
    );
    assert_eq!(auth.reply, VAULT_PROTECTED_OUTCOME_NONE);
    finish_account_reveal_proof(lease);
    let held = crate::viewing_api::reveal_flow::vault_protected_reveal_snapshot(t);
    assert!(
        held.retry_delay_ms > 0,
        "B1: RENDER must be held while inactive"
    );
    let _ = vault_lifecycle_event(LIFECYCLE_ACTIVE, NOW + 30, FOREGROUND, 0);
    let active = crate::viewing_api::reveal_flow::vault_protected_reveal_snapshot(t);
    assert_eq!(active.retry_delay_ms, 0, "B1: RENDER due after ACTIVE");
    assert_eq!(
        active.action,
        crate::viewing_api::reveal_flow::VAULT_REVEAL_ACTION_RENDER
    );
    let payload = b"account-payload";
    let stored = unsafe {
        crate::viewing_api::reveal_flow::vault_protected_reveal_store(
            t,
            payload.as_ptr(),
            payload.len(),
            NOW + 40,
        )
    };
    assert_eq!(stored.reply, VAULT_PROTECTED_OUTCOME_NONE);
    let mut out = [0u8; 64];
    let mut out_len = 0usize;
    let read = unsafe {
        crate::viewing_api::reveal_flow::vault_protected_reveal_read(
            t,
            out.as_mut_ptr(),
            out.len(),
            &mut out_len,
            NOW + 50,
        )
    };
    assert_eq!(read.outcome, VAULT_PROTECTED_OUTCOME_COMPLETED);
    assert_eq!(&out[..out_len], payload);
    let _ = vault_work_end(t);
}

#[test]
fn review1_b1_switch_holds_begin_until_active() {
    let _guard = crate::global_c_abi_test_guard();
    let (root_bytes, custody_gen) = setup_real_wallet();
    let t = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_switch_begin(t, NetworkId::Testnet as u32, NOW, FOREGROUND).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let _ = vault_lifecycle_event(LIFECYCLE_INACTIVE, NOW + 10, VAULT_FACT_DEVICE_SAFE, 0);
    let _auth_token = authorize_testnet_via_wallet(&root_bytes[..], &custody_gen, NOW + 15);
    assert_eq!(
        vault_protected_switch_step(
            t,
            VAULT_SWITCH_STEP_AUTHORIZED,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 20,
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let held = vault_protected_switch_snapshot(t);
    assert_eq!(held.action, VAULT_SWITCH_ACTION_BEGIN);
    assert!(
        held.retry_delay_ms > 0,
        "B1: BEGIN must be held while inactive"
    );
    let active_res = vault_lifecycle_event(LIFECYCLE_ACTIVE, NOW + 30, FOREGROUND, 0);
    assert_ne!(
        active_res.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SWITCH,
        0,
        "B1: ACTIVE must raise the dirty bit to release held BEGIN"
    );
    let ready = vault_protected_switch_snapshot(t);
    assert_eq!(ready.retry_delay_ms, 0, "B1: BEGIN due after ACTIVE");
    let _ = vault_protected_switch_cancel(t, VAULT_PROTECTED_REASON_USER, NOW + 40);
    let _ = vault_work_end(t);
}

#[test]
fn review1_b2_cancel_after_commit_begin_stops_real_network_commit() {
    let _guard = crate::global_c_abi_test_guard();
    let (root_bytes, custody_gen) = setup_real_wallet();
    let t = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_switch_begin(t, NetworkId::Testnet as u32, NOW, FOREGROUND).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let auth_token = authorize_testnet_via_wallet(&root_bytes[..], &custody_gen, NOW + 5);
    assert_eq!(
        vault_protected_switch_step(
            t,
            VAULT_SWITCH_STEP_AUTHORIZED,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 10
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let staged = unsafe {
        vault_network_switch_begin(
            NetworkId::Testnet as u32,
            custody_gen.as_ptr(),
            custody_gen.len(),
            auth_token.bytes.as_ptr(),
            auth_token.bytes.len(),
        )
    };
    assert_eq!(staged.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_protected_switch_step(
            t,
            VAULT_SWITCH_STEP_STAGED_READ,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 20
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let r5 = wallet_call(
        5,
        [
            &root_bytes[..],
            &[],
            &[],
            &[],
            &[],
            &[],
            &staged.token.bytes,
            &[],
        ],
    );
    assert_eq!(r5.code, crate::wallet_api::OK);
    assert_eq!(
        unsafe {
            vault_network_switch_prepare(staged.token.clone(), r5.extra.as_ptr(), r5.extra.len())
        },
        VaultNativeStatus::Ok
    );
    let _ = vault_protected_switch_step(
        t,
        VAULT_SWITCH_STEP_PREPARED,
        VAULT_SWITCH_STEP_STATUS_OK,
        NOW + 30,
    );
    // Begin commit, then cancel BEFORE calling vault_network_switch_commit!
    assert_eq!(
        vault_protected_switch_step(
            t,
            VAULT_SWITCH_STEP_COMMIT_BEGIN,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 40
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let _ = vault_protected_switch_cancel(t, VAULT_PROTECTED_REASON_USER, NOW + 50);
    let commit = vault_network_switch_commit(staged.token);
    assert_ne!(
        commit,
        VaultNativeStatus::Ok,
        "B2: cancel after COMMIT_BEGIN must stop real commit"
    );
    assert_eq!(vault_network_state().network, NetworkId::Mainnet as u32);
    let _ = vault_protected_switch_step(
        t,
        VAULT_SWITCH_STEP_COMMITTED,
        VAULT_SWITCH_STEP_STATUS_FAILED,
        NOW + 60,
    );
    assert_eq!(
        crate::viewing_api::protected::vault_protected_is_slot_free(),
        1
    );
    let _ = vault_work_end(t);
}

#[test]
fn review1_b2_cancel_during_preparing_blocks_wallet_cmd5_seed_read() {
    let _guard = crate::global_c_abi_test_guard();
    let (root_bytes, custody_gen) = setup_real_wallet();
    let t = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_switch_begin(t, NetworkId::Testnet as u32, NOW, FOREGROUND).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let auth_token = authorize_testnet_via_wallet(&root_bytes[..], &custody_gen, NOW + 5);
    assert_eq!(
        vault_protected_switch_step(
            t,
            VAULT_SWITCH_STEP_AUTHORIZED,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 10
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let staged = unsafe {
        vault_network_switch_begin(
            NetworkId::Testnet as u32,
            custody_gen.as_ptr(),
            custody_gen.len(),
            auth_token.bytes.as_ptr(),
            auth_token.bytes.len(),
        )
    };
    assert_eq!(staged.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_protected_switch_step(
            t,
            VAULT_SWITCH_STEP_STAGED_READ,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 20
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let _ = vault_protected_switch_cancel(t, VAULT_PROTECTED_REASON_USER, NOW + 25);
    let r5 = wallet_call(
        5,
        [
            &root_bytes[..],
            &[],
            &[],
            &[],
            &[],
            &[],
            &staged.token.bytes,
            &[],
        ],
    );
    assert_ne!(
        r5.code,
        crate::wallet_api::OK,
        "B2: cmd 5 seed read must be refused after cancel during PREPARING"
    );
    let _ = vault_protected_switch_step(
        t,
        VAULT_SWITCH_STEP_PREPARED,
        VAULT_SWITCH_STEP_STATUS_FAILED,
        NOW + 30,
    );
    assert_eq!(vault_network_state().network, NetworkId::Mainnet as u32);
    let _ = vault_work_end(t);
}

#[test]
fn review1_b3_wake_never_spins_at_1ms_after_deadline_or_10ms_forever() {
    let _guard = crate::global_c_abi_test_guard();
    let (root_bytes, custody_gen) = setup_real_wallet();
    let t = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_switch_begin(t, NetworkId::Testnet as u32, NOW, FOREGROUND).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let auth_token = authorize_testnet_via_wallet(&root_bytes[..], &custody_gen, NOW + 5);
    assert_eq!(
        vault_protected_switch_step(
            t,
            VAULT_SWITCH_STEP_AUTHORIZED,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 10
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let staged = unsafe {
        vault_network_switch_begin(
            NetworkId::Testnet as u32,
            custody_gen.as_ptr(),
            custody_gen.len(),
            auth_token.bytes.as_ptr(),
            auth_token.bytes.len(),
        )
    };
    assert_eq!(staged.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_protected_switch_step(
            t,
            VAULT_SWITCH_STEP_STAGED_READ,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 20
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    // Ack ONLY via flow export (never vault_protected_ack) — B3b must also ack slot.
    let snap = vault_protected_switch_snapshot(t);
    let ack = vault_protected_switch_ack(t, snap.revision, NOW + 25);
    assert_eq!(
        ack.dirty_owners & crate::viewing_api::lifecycle::VAULT_DIRTY_SWITCH,
        0,
        "B3b: flow-only ack must also clear slot's the dirty bit"
    );
    // Worker in flight past deadline: wake must NEVER spin at 1 ms, and after
    // acking CANCEL it backs off cleanly to 1000 ms (B3a + B3b).
    let mut now = DEADLINE + 10;
    let mut wakes = Vec::new();
    for _ in 0..20 {
        let r = vault_lifecycle_event(LIFECYCLE_WAKE, now, FOREGROUND, 0);
        wakes.push(r.wake_ms);
        let snap = vault_protected_switch_snapshot(t);
        if snap.action != VAULT_SWITCH_ACTION_NONE {
            let _ = vault_protected_switch_ack(t, snap.revision, now);
        }
        now += r.wake_ms.max(10);
    }
    assert!(
        !wakes.contains(&1),
        "B3a: wake spun at 1 ms after deadline: {wakes:?}"
    );
    assert!(
        wakes.iter().any(|&w| w >= 1_000),
        "B3b: wake did not back off to 1000 ms: {wakes:?}"
    );
    let _ = vault_protected_switch_step(
        t,
        VAULT_SWITCH_STEP_PREPARED,
        VAULT_SWITCH_STEP_STATUS_FAILED,
        now,
    );
    let _ = vault_work_end(t);
}

#[test]
fn review1_b3c_settle_after_lock_reports_positive_delay_and_raises_settle_after_ack() {
    let _guard = crate::global_c_abi_test_guard();
    let (root_bytes, custody_gen) = setup_real_wallet();
    let t = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_switch_begin(t, NetworkId::Testnet as u32, NOW, FOREGROUND).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let auth_token = authorize_testnet_via_wallet(&root_bytes[..], &custody_gen, NOW + 5);
    assert_eq!(
        vault_protected_switch_step(
            t,
            VAULT_SWITCH_STEP_AUTHORIZED,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 10
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let staged = unsafe {
        vault_network_switch_begin(
            NetworkId::Testnet as u32,
            custody_gen.as_ptr(),
            custody_gen.len(),
            auth_token.bytes.as_ptr(),
            auth_token.bytes.len(),
        )
    };
    let _ = vault_protected_switch_step(
        t,
        VAULT_SWITCH_STEP_STAGED_READ,
        VAULT_SWITCH_STEP_STATUS_OK,
        NOW + 20,
    );
    let r5 = wallet_call(
        5,
        [
            &root_bytes[..],
            &[],
            &[],
            &[],
            &[],
            &[],
            &staged.token.bytes,
            &[],
        ],
    );
    assert_eq!(
        unsafe {
            vault_network_switch_prepare(staged.token.clone(), r5.extra.as_ptr(), r5.extra.len())
        },
        VaultNativeStatus::Ok
    );
    let _ = vault_protected_switch_step(
        t,
        VAULT_SWITCH_STEP_PREPARED,
        VAULT_SWITCH_STEP_STATUS_OK,
        NOW + 30,
    );
    let _ = vault_protected_switch_step(
        t,
        VAULT_SWITCH_STEP_COMMIT_BEGIN,
        VAULT_SWITCH_STEP_STATUS_OK,
        NOW + 40,
    );
    assert_eq!(
        vault_network_switch_commit(staged.token),
        VaultNativeStatus::Ok
    );
    // Lock arrives before COMMITTED -> SETTLING.
    let _ = vault_lifecycle_event(LIFECYCLE_USER_LOCK, NOW + 45, FOREGROUND, 0);
    let _ = vault_protected_switch_step(
        t,
        VAULT_SWITCH_STEP_COMMITTED,
        VAULT_SWITCH_STEP_STATUS_OK,
        NOW + 50,
    );
    assert_eq!(
        vault_protected_switch_snapshot(t).phase,
        VAULT_SWITCH_PHASE_SETTLING
    );
    let settled = vault_protected_switch_step(
        t,
        VAULT_SWITCH_STEP_SETTLED,
        VAULT_SWITCH_STEP_STATUS_OK,
        NOW + 55,
    );
    assert_eq!(settled.reply, VAULT_PROTECTED_OUTCOME_NONE);
    let retry_snap = vault_protected_switch_snapshot(t);
    assert!(
        retry_snap.retry_delay_ms > 0,
        "B3c: SETTLE retry must carry positive delay"
    );
    assert_eq!(retry_snap.action, VAULT_SWITCH_ACTION_SETTLE);
    // Native acks the held SETTLE action early; when its delay is over WAKE
    // must raise the SETTLE action again (F4).
    let acked = vault_protected_switch_ack(t, retry_snap.revision, NOW + 56);
    assert_eq!(acked.status, VaultNativeStatus::Ok);
    let held = vault_protected_switch_snapshot(t);
    assert_eq!(held.action, VAULT_SWITCH_ACTION_NONE);
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, NOW + 70, FOREGROUND, 0);
    let due = vault_protected_switch_snapshot(t);
    assert_eq!(due.action, VAULT_SWITCH_ACTION_SETTLE);
    assert_eq!(due.retry_delay_ms, 0);
    assert!(due.revision > held.revision);
    let _ = vault_work_end(t);
}

#[test]
fn review1_n3_n4_n5_denied_drops_auth_failed_matches_slot_and_late_store_is_absent() {
    let _guard = crate::global_c_abi_test_guard();
    let (root_bytes, custody_gen) = setup_real_wallet();

    // N3: AUTHORIZED without valid proof (DENIED) drops any unused authorization.
    let t1 = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_switch_begin(t1, NetworkId::Testnet as u32, NOW, FOREGROUND).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    assert_eq!(
        vault_protected_switch_step(
            t1,
            VAULT_SWITCH_STEP_AUTHORIZED,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 10
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_DENIED
    );
    let _ = vault_work_end(t1);
    // Unused authorization is clear, so a fresh switch starts cleanly.
    let t2 = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_switch_begin(t2, NetworkId::Testnet as u32, NOW + 20, FOREGROUND).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    // N4: AUTHORIZING FAILED sets slot outcome to FAILED, not CANCELLED.
    assert_eq!(
        vault_protected_switch_step(
            t2,
            VAULT_SWITCH_STEP_AUTHORIZED,
            VAULT_SWITCH_STEP_STATUS_FAILED,
            NOW + 25
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_FAILED
    );
    assert_eq!(
        crate::viewing_api::protected::vault_protected_snapshot(t2).outcome,
        VAULT_PROTECTED_OUTCOME_FAILED
    );
    let _ = vault_work_end(t2);
    let _auth = authorize_testnet_via_wallet(&root_bytes[..], &custody_gen, NOW + 28);

    // N5: Second/late store on an ended reveal returns ABSENT without overwriting COMPLETED.
    let t3 = vault_work_begin(VAULT_WORK_CREDENTIAL);
    let _ = crate::viewing_api::reveal_flow::vault_protected_reveal_begin(
        t3,
        crate::viewing_api::protected::VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL,
        NOW + 30,
        FOREGROUND,
    );
    let lease = authorize_account_reveal_via_wallet(&root_bytes[..], NOW + 31);
    assert_eq!(
        crate::viewing_api::reveal_flow::vault_protected_reveal_step(
            t3,
            crate::viewing_api::reveal_flow::VAULT_REVEAL_STEP_AUTHORIZED,
            NOW + 35,
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    finish_account_reveal_proof(lease);
    let payload = b"ok-bytes";
    assert_eq!(
        unsafe {
            crate::viewing_api::reveal_flow::vault_protected_reveal_store(
                t3,
                payload.as_ptr(),
                payload.len(),
                NOW + 40,
            )
        }
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let mut out = [0u8; 32];
    let mut out_len = 0usize;
    assert_eq!(
        unsafe {
            crate::viewing_api::reveal_flow::vault_protected_reveal_read(
                t3,
                out.as_mut_ptr(),
                out.len(),
                &mut out_len,
                NOW + 45,
            )
        }
        .outcome,
        VAULT_PROTECTED_OUTCOME_COMPLETED
    );
    let late = unsafe {
        crate::viewing_api::reveal_flow::vault_protected_reveal_store(
            t3,
            payload.as_ptr(),
            payload.len(),
            NOW + 50,
        )
    };
    assert_eq!(late.reply, VAULT_PROTECTED_OUTCOME_ABSENT);
    assert_eq!(
        crate::viewing_api::reveal_flow::vault_protected_reveal_snapshot(t3).outcome,
        VAULT_PROTECTED_OUTCOME_COMPLETED
    );
    let _ = vault_work_end(t3);
}

#[derive(Clone, Copy, Debug)]
enum SwitchOrderPhase {
    Staged,
    Preparing,
    Prepared,
    CommitBegin,
    Settling,
}

#[derive(Clone, Copy, Debug)]
enum OrderEvent {
    Cancel,
    Lock,
    Background,
    Deadline,
    TicketEnd,
}

const SWITCH_ORDER_PHASES: [SwitchOrderPhase; 5] = [
    SwitchOrderPhase::Staged,
    SwitchOrderPhase::Preparing,
    SwitchOrderPhase::Prepared,
    SwitchOrderPhase::CommitBegin,
    SwitchOrderPhase::Settling,
];

const ORDER_EVENTS: [OrderEvent; 5] = [
    OrderEvent::Cancel,
    OrderEvent::Lock,
    OrderEvent::Background,
    OrderEvent::Deadline,
    OrderEvent::TicketEnd,
];

fn apply_switch_order_event(event: OrderEvent, ticket: u64, now_ms: u64) -> bool {
    match event {
        OrderEvent::Cancel => {
            let _ = vault_protected_switch_cancel(ticket, VAULT_PROTECTED_REASON_USER, now_ms);
        }
        OrderEvent::Lock => {
            let _ = vault_lifecycle_event(LIFECYCLE_USER_LOCK, now_ms, FOREGROUND, 0);
        }
        OrderEvent::Background => {
            let _ = vault_lifecycle_event(LIFECYCLE_BACKGROUND, now_ms, VAULT_FACT_DEVICE_SAFE, 0);
        }
        OrderEvent::Deadline => {
            let _ = vault_lifecycle_event(LIFECYCLE_WAKE, DEADLINE + 10, FOREGROUND, 0);
        }
        OrderEvent::TicketEnd => {
            let _ = vault_work_end(ticket);
            return true;
        }
    }
    false
}

fn run_switch_order_case(phase: SwitchOrderPhase, event: OrderEvent) {
    let (root_bytes, custody_gen) = setup_real_wallet();
    owner()
        .lock()
        .unwrap()
        .lifecycle
        .auto_lock
        .set_delay_seconds(30);
    let ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_switch_begin(ticket, NetworkId::Testnet as u32, NOW, FOREGROUND).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let auth = authorize_testnet_via_wallet(&root_bytes[..], &custody_gen, NOW + 5);
    assert_eq!(
        vault_protected_switch_step(
            ticket,
            VAULT_SWITCH_STEP_AUTHORIZED,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 10,
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    // SAFETY: Fixed buffers remain live across the synchronous call.
    let staged = unsafe {
        vault_network_switch_begin(
            NetworkId::Testnet as u32,
            custody_gen.as_ptr(),
            custody_gen.len(),
            auth.bytes.as_ptr(),
            auth.bytes.len(),
        )
    };
    assert_eq!(staged.status, VaultNativeStatus::Ok);
    let token = staged.token;
    let mut now = NOW + 20;
    let prepare_and_read = |ticket: u64, token: &VaultNativeToken, now_ms: u64| {
        assert_eq!(
            vault_protected_switch_step(
                ticket,
                VAULT_SWITCH_STEP_STAGED_READ,
                VAULT_SWITCH_STEP_STATUS_OK,
                now_ms,
            )
            .reply,
            VAULT_PROTECTED_OUTCOME_NONE
        );
        let r5 = wallet_call(
            5,
            [&root_bytes[..], &[], &[], &[], &[], &[], &token.bytes, &[]],
        );
        assert_eq!(r5.code, crate::wallet_api::OK);
        // SAFETY: Owned response slice lives across the synchronous call.
        assert_eq!(
            unsafe {
                vault_network_switch_prepare(token.clone(), r5.extra.as_ptr(), r5.extra.len())
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_protected_switch_step(
                ticket,
                VAULT_SWITCH_STEP_PREPARED,
                VAULT_SWITCH_STEP_STATUS_OK,
                now_ms + 5,
            )
            .reply,
            VAULT_PROTECTED_OUTCOME_NONE
        );
    };
    match phase {
        SwitchOrderPhase::Staged => {}
        SwitchOrderPhase::Preparing => {
            assert_eq!(
                vault_protected_switch_step(
                    ticket,
                    VAULT_SWITCH_STEP_STAGED_READ,
                    VAULT_SWITCH_STEP_STATUS_OK,
                    now,
                )
                .reply,
                VAULT_PROTECTED_OUTCOME_NONE
            );
        }
        SwitchOrderPhase::Prepared => {
            prepare_and_read(ticket, &token, now);
            now += 10;
        }
        SwitchOrderPhase::CommitBegin => {
            prepare_and_read(ticket, &token, now);
            now += 10;
            assert_eq!(
                vault_protected_switch_step(
                    ticket,
                    VAULT_SWITCH_STEP_COMMIT_BEGIN,
                    VAULT_SWITCH_STEP_STATUS_OK,
                    now,
                )
                .reply,
                VAULT_PROTECTED_OUTCOME_NONE
            );
        }
        SwitchOrderPhase::Settling => {
            prepare_and_read(ticket, &token, now);
            now += 10;
            assert_eq!(
                vault_protected_switch_step(
                    ticket,
                    VAULT_SWITCH_STEP_COMMIT_BEGIN,
                    VAULT_SWITCH_STEP_STATUS_OK,
                    now,
                )
                .reply,
                VAULT_PROTECTED_OUTCOME_NONE
            );
            assert_eq!(
                vault_network_switch_commit(token.clone()),
                VaultNativeStatus::Ok
            );
            assert_eq!(vault_network_state().network, NetworkId::Testnet as u32);
            let _ = vault_lifecycle_event(LIFECYCLE_USER_LOCK, now + 1, FOREGROUND, 0);
            assert_eq!(
                vault_protected_switch_step(
                    ticket,
                    VAULT_SWITCH_STEP_COMMITTED,
                    VAULT_SWITCH_STEP_STATUS_OK,
                    now + 2,
                )
                .reply,
                VAULT_PROTECTED_OUTCOME_NONE
            );
            assert_eq!(
                vault_protected_switch_snapshot(ticket).phase,
                VAULT_SWITCH_PHASE_SETTLING
            );
        }
    }
    let before_commit_network = if matches!(phase, SwitchOrderPhase::Settling) {
        NetworkId::Testnet
    } else {
        NetworkId::Mainnet
    };
    assert_eq!(vault_network_state().network, before_commit_network as u32);
    let event_now = now + 5;
    let ended = apply_switch_order_event(event, ticket, event_now);
    // The real commit is both the truth check and the step that must not
    // activate after a cancel/Lock/background/deadline/ticket end.
    let commit = vault_network_switch_commit(token.clone());
    assert_ne!(
        commit,
        VaultNativeStatus::Ok,
        "phase={phase:?} event={event:?}"
    );
    if matches!(phase, SwitchOrderPhase::Settling) {
        // A durable commit already activated Testnet and stays honest.
        assert_eq!(vault_network_state().network, NetworkId::Testnet as u32);
        assert_eq!(
            vault_protected_switch_snapshot(ticket).outcome,
            VAULT_PROTECTED_OUTCOME_COMPLETED
        );
        let _ = vault_protected_switch_step(
            ticket,
            VAULT_SWITCH_STEP_SETTLED,
            VAULT_SWITCH_STEP_STATUS_OK,
            event_now + 10,
        );
        if !ended {
            let _ = vault_work_end(ticket);
        }
        return;
    }
    assert_eq!(
        vault_network_state().network,
        NetworkId::Mainnet as u32,
        "phase={phase:?} event={event:?}"
    );
    // Drive lost native work to the one total limit with WAKE only.
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, DEADLINE + 10, FOREGROUND, 0);
    let snap = vault_protected_switch_snapshot(ticket);
    assert_eq!(
        snap.phase, VAULT_SWITCH_PHASE_TERMINAL,
        "phase={phase:?} event={event:?} snap={snap:?}"
    );
    assert_ne!(snap.outcome, VAULT_PROTECTED_OUTCOME_COMPLETED);
    assert_eq!(vault_network_state().network, NetworkId::Mainnet as u32);
    assert_eq!(
        crate::viewing_api::protected::vault_protected_is_slot_free(),
        1,
        "phase={phase:?} event={event:?}"
    );
    if !ended {
        let _ = vault_work_end(ticket);
    }
}

#[derive(Clone, Copy, Debug)]
enum RevealOrderPhase {
    Authorizing,
    HeldRender,
    Rendering,
    Ready,
}

const REVEAL_ORDER_PHASES: [RevealOrderPhase; 4] = [
    RevealOrderPhase::Authorizing,
    RevealOrderPhase::HeldRender,
    RevealOrderPhase::Rendering,
    RevealOrderPhase::Ready,
];

fn assert_reveal_read_has_no_bytes(ticket: u64, now_ms: u64, label: String) {
    let mut out = [0u8; 64];
    let mut out_len = 99usize;
    // SAFETY: Writable stack buffers live across the call.
    let read = unsafe {
        crate::viewing_api::reveal_flow::vault_protected_reveal_read(
            ticket,
            out.as_mut_ptr(),
            out.len(),
            &mut out_len,
            now_ms,
        )
    };
    assert_eq!(out_len, 0, "{label}: disclosed bytes");
    assert_ne!(read.outcome, VAULT_PROTECTED_OUTCOME_COMPLETED, "{label}");
}

fn apply_reveal_order_event(event: OrderEvent, ticket: u64, now_ms: u64) -> bool {
    match event {
        OrderEvent::Cancel => {
            let _ = crate::viewing_api::reveal_flow::vault_protected_reveal_cancel(
                ticket,
                VAULT_PROTECTED_REASON_USER,
                now_ms,
            );
        }
        OrderEvent::Lock => {
            let _ = vault_lifecycle_event(LIFECYCLE_USER_LOCK, now_ms, FOREGROUND, 0);
        }
        OrderEvent::Background => {
            let _ = vault_lifecycle_event(LIFECYCLE_BACKGROUND, now_ms, VAULT_FACT_DEVICE_SAFE, 0);
        }
        OrderEvent::Deadline => {
            let _ = vault_lifecycle_event(LIFECYCLE_WAKE, DEADLINE + 20, FOREGROUND, 0);
        }
        OrderEvent::TicketEnd => {
            let _ = vault_work_end(ticket);
            return true;
        }
    }
    false
}

fn run_reveal_order_case(phase: RevealOrderPhase, event: OrderEvent) {
    let (root, _gen) = setup_real_wallet();
    owner()
        .lock()
        .unwrap()
        .lifecycle
        .auto_lock
        .set_delay_seconds(30);
    let ticket = vault_work_begin(VAULT_WORK_CREDENTIAL);
    let intent = if matches!(phase, RevealOrderPhase::Ready) {
        crate::viewing_api::protected::VAULT_PROTECTED_INTENT_RECEIVE_ADDRESS_REVEAL
    } else {
        crate::viewing_api::protected::VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL
    };
    assert_eq!(
        crate::viewing_api::reveal_flow::vault_protected_reveal_begin(
            ticket, intent, NOW, FOREGROUND,
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    match phase {
        RevealOrderPhase::Authorizing => {
            assert_eq!(
                crate::viewing_api::reveal_flow::vault_protected_reveal_snapshot(ticket).phase,
                crate::viewing_api::reveal_flow::VAULT_REVEAL_PHASE_AUTHORIZING
            );
        }
        RevealOrderPhase::HeldRender => {
            let lease = authorize_account_reveal_via_wallet(&root[..], NOW + 5);
            let _ = vault_lifecycle_event(LIFECYCLE_INACTIVE, NOW + 10, VAULT_FACT_DEVICE_SAFE, 0);
            assert_eq!(
                crate::viewing_api::reveal_flow::vault_protected_reveal_step(
                    ticket,
                    crate::viewing_api::reveal_flow::VAULT_REVEAL_STEP_AUTHORIZED,
                    NOW + 20,
                )
                .reply,
                VAULT_PROTECTED_OUTCOME_NONE
            );
            finish_account_reveal_proof(lease);
            let held = crate::viewing_api::reveal_flow::vault_protected_reveal_snapshot(ticket);
            assert_eq!(
                held.phase,
                crate::viewing_api::reveal_flow::VAULT_REVEAL_PHASE_RENDERING
            );
            assert!(held.retry_delay_ms > 0);
        }
        RevealOrderPhase::Rendering => {
            let lease = authorize_account_reveal_via_wallet(&root[..], NOW + 5);
            assert_eq!(
                crate::viewing_api::reveal_flow::vault_protected_reveal_step(
                    ticket,
                    crate::viewing_api::reveal_flow::VAULT_REVEAL_STEP_AUTHORIZED,
                    NOW + 20,
                )
                .reply,
                VAULT_PROTECTED_OUTCOME_NONE
            );
            finish_account_reveal_proof(lease);
            let rendering =
                crate::viewing_api::reveal_flow::vault_protected_reveal_snapshot(ticket);
            assert_eq!(
                rendering.phase,
                crate::viewing_api::reveal_flow::VAULT_REVEAL_PHASE_RENDERING
            );
            assert_ne!(
                rendering.flags
                    & crate::viewing_api::reveal_flow::VAULT_REVEAL_FLAG_RELEASE_PENDING,
                0
            );
        }
        RevealOrderPhase::Ready => {
            let intent = [0x44u8; 32];
            // SAFETY: Fixed array lives across the synchronous call.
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
                unsafe {
                    crate::viewing_api::reveal_flow::vault_protected_reveal_store(
                        ticket,
                        bytes.as_ptr(),
                        bytes.len(),
                        NOW + 10,
                    )
                }
                .status,
                VaultNativeStatus::Ok
            );
            assert_eq!(
                crate::viewing_api::reveal_flow::vault_protected_reveal_snapshot(ticket).phase,
                crate::viewing_api::reveal_flow::VAULT_REVEAL_PHASE_READY
            );
        }
    }
    let event_now = NOW + 40;
    let ended = apply_reveal_order_event(event, ticket, event_now);
    if matches!(phase, RevealOrderPhase::Authorizing) && matches!(event, OrderEvent::Deadline) {
        let idle = crate::vault_protected_reveal_snapshot(ticket);
        assert_eq!(
            idle.phase,
            crate::viewing_api::reveal_flow::VAULT_REVEAL_PHASE_AUTHORIZING
        );
        assert_eq!(idle.deadline_ms, 0);
        assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
        return;
    }
    let label = format!("phase={phase:?} event={event:?}");
    let after = if matches!(event, OrderEvent::Deadline) {
        DEADLINE + 21
    } else {
        event_now + 1
    };
    assert_reveal_read_has_no_bytes(ticket, after, label.clone());
    // End any native work that never reported at the one total limit.
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, DEADLINE + 20, FOREGROUND, 0);
    let snap = crate::viewing_api::reveal_flow::vault_protected_reveal_snapshot(ticket);
    assert_eq!(
        snap.phase,
        crate::viewing_api::reveal_flow::VAULT_REVEAL_PHASE_TERMINAL,
        "{label} snap={snap:?}"
    );
    assert_ne!(snap.outcome, VAULT_PROTECTED_OUTCOME_COMPLETED, "{label}");
    assert_eq!(
        crate::viewing_api::protected::vault_protected_is_slot_free(),
        1,
        "{label}"
    );
    if !ended {
        let _ = vault_work_end(ticket);
    }
}

#[test]
fn real_export_switch_and_reveal_order_table() {
    let _guard = crate::global_c_abi_test_guard();
    for phase in SWITCH_ORDER_PHASES {
        for event in ORDER_EVENTS {
            run_switch_order_case(phase, event);
        }
    }
    for phase in REVEAL_ORDER_PHASES {
        for event in ORDER_EVENTS {
            run_reveal_order_case(phase, event);
        }
    }
}

#[test]
fn review1_b4_no_s6d_flow_does_not_add_wait_to_inactive_or_admission() {
    let _guard = crate::global_c_abi_test_guard();
    crate::viewing_api::reset_for_test();
    crate::viewing_api::protected::reset_for_test();
    reset_for_test();
    let _ = vault_lifecycle_event(LIFECYCLE_ACTIVE, NOW, FOREGROUND, 0);
    // Trigger a Lock drain owed with NO S6d flow present.
    let _ = vault_lifecycle_event(LIFECYCLE_USER_LOCK, NOW + 10, FOREGROUND, 0);
    let adm = vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_ADMISSION,
        NOW + 15,
        FOREGROUND,
        0,
    );
    let inact = vault_lifecycle_event(LIFECYCLE_INACTIVE, NOW + 20, VAULT_FACT_DEVICE_SAFE, 0);
    assert_eq!(
        adm.wake_ms, 0,
        "B4: ADMISSION must not gain a wake without an S6d flow (got {})",
        adm.wake_ms
    );
    assert_eq!(
        inact.wake_ms, 0,
        "B4: INACTIVE must not gain a wake without an S6d flow (got {})",
        inact.wake_ms
    );
}

#[test]
fn review1_n2_direct_wallet_lock_clears_ready_reveal_and_frees_slot() {
    let _guard = crate::global_c_abi_test_guard();
    let (wallet, _gen) = setup_real_wallet();
    let t = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        crate::viewing_api::reveal_flow::vault_protected_reveal_begin(
            t,
            crate::viewing_api::protected::VAULT_PROTECTED_INTENT_ACCOUNT_REVEAL,
            NOW,
            FOREGROUND,
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let lease = authorize_account_reveal_via_wallet(&wallet[..], NOW + 5);
    assert_eq!(
        crate::viewing_api::reveal_flow::vault_protected_reveal_step(
            t,
            crate::viewing_api::reveal_flow::VAULT_REVEAL_STEP_AUTHORIZED,
            NOW + 10,
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    finish_account_reveal_proof(lease);
    let payload = b"secret-account";
    assert_eq!(
        unsafe {
            crate::viewing_api::reveal_flow::vault_protected_reveal_store(
                t,
                payload.as_ptr(),
                payload.len(),
                NOW + 20,
            )
        }
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let _ = crate::viewing_api::wallet_selection::lock();
    let snap = crate::viewing_api::reveal_flow::vault_protected_reveal_snapshot(t);
    assert_eq!(
        snap.phase,
        crate::viewing_api::reveal_flow::VAULT_REVEAL_PHASE_TERMINAL,
        "N2: direct wallet lock must end READY reveal immediately"
    );
    assert_eq!(
        crate::viewing_api::protected::vault_protected_is_slot_free(),
        1
    );
    let _ = vault_work_end(t);
}

#[test]
fn switch_lost_native_work_at_total_limit_ends_uncertain_locks_and_frees_slot() {
    let _guard = crate::global_c_abi_test_guard();
    let (root_bytes, custody_gen) = setup_real_wallet();
    let t = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_switch_begin(t, NetworkId::Testnet as u32, NOW, FOREGROUND).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let auth = authorize_testnet_via_wallet(&root_bytes[..], &custody_gen, NOW + 5);
    assert_eq!(
        vault_protected_switch_step(
            t,
            VAULT_SWITCH_STEP_AUTHORIZED,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 10
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let staged = unsafe {
        vault_network_switch_begin(
            NetworkId::Testnet as u32,
            custody_gen.as_ptr(),
            custody_gen.len(),
            auth.bytes.as_ptr(),
            auth.bytes.len(),
        )
    };
    assert_eq!(staged.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_protected_switch_step(
            t,
            VAULT_SWITCH_STEP_STAGED_READ,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 20
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, DEADLINE + 10, FOREGROUND, 0);
    let snap = vault_protected_switch_snapshot(t);
    assert_eq!(snap.phase, VAULT_SWITCH_PHASE_TERMINAL);
    assert_eq!(snap.outcome, VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN);
    assert_eq!(snap.flags & VAULT_SWITCH_FLAG_RELEASE_PENDING, 0);
    assert_ne!(snap.flags & VAULT_SWITCH_FLAG_CLEANUP_UNCERTAIN, 0);
    assert_eq!(vault_network_state().network, NetworkId::Mainnet as u32);
    assert_eq!(
        crate::viewing_api::protected::vault_protected_is_slot_free(),
        1
    );
    assert!(crate::viewing_api::wallet_locked_for_test());
    // Late worker result must not resurrect or change the terminal switch.
    let late = vault_protected_switch_step(
        t,
        VAULT_SWITCH_STEP_PREPARED,
        VAULT_SWITCH_STEP_STATUS_OK,
        DEADLINE + 5,
    );
    assert_ne!(late.reply, VAULT_PROTECTED_OUTCOME_NONE);
    assert_eq!(
        vault_protected_switch_snapshot(t).outcome,
        VAULT_PROTECTED_OUTCOME_CLEANUP_UNCERTAIN
    );
    assert_eq!(vault_network_state().network, NetworkId::Mainnet as u32);
    assert_ne!(
        vault_network_switch_commit(staged.token),
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_network_state().network, NetworkId::Mainnet as u32);
    let _ = vault_work_end(t);
}

#[test]
fn commit_window_cancel_after_first_check_leaves_mainnet_selected() {
    let _guard = crate::global_c_abi_test_guard();
    let (root_bytes, custody_gen) = setup_real_wallet();
    let t = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_switch_begin(t, NetworkId::Testnet as u32, NOW, FOREGROUND).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let auth = authorize_testnet_via_wallet(&root_bytes[..], &custody_gen, NOW + 5);
    assert_eq!(
        vault_protected_switch_step(
            t,
            VAULT_SWITCH_STEP_AUTHORIZED,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 10
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    // SAFETY: Fixed buffers remain live across the synchronous call.
    let staged = unsafe {
        vault_network_switch_begin(
            NetworkId::Testnet as u32,
            custody_gen.as_ptr(),
            custody_gen.len(),
            auth.bytes.as_ptr(),
            auth.bytes.len(),
        )
    };
    assert_eq!(staged.status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_protected_switch_step(
            t,
            VAULT_SWITCH_STEP_STAGED_READ,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 20
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let r5 = wallet_call(
        5,
        [
            &root_bytes[..],
            &[],
            &[],
            &[],
            &[],
            &[],
            &staged.token.bytes,
            &[],
        ],
    );
    assert_eq!(r5.code, crate::wallet_api::OK);
    // SAFETY: Owned response slice lives across the synchronous call.
    assert_eq!(
        unsafe {
            vault_network_switch_prepare(staged.token.clone(), r5.extra.as_ptr(), r5.extra.len())
        },
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_protected_switch_step(
            t,
            VAULT_SWITCH_STEP_PREPARED,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 30
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    assert_eq!(
        vault_protected_switch_step(
            t,
            VAULT_SWITCH_STEP_COMMIT_BEGIN,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 40
        )
        .reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let hook_ran = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
    let hook_ran_in = std::sync::Arc::clone(&hook_ran);
    crate::viewing_api::network::arm_commit_window_hook_for_test(move || {
        let _ = vault_protected_switch_cancel(t, VAULT_PROTECTED_REASON_USER, NOW + 50);
        hook_ran_in.store(true, std::sync::atomic::Ordering::SeqCst);
    });
    let commit = vault_network_switch_commit(staged.token);
    assert!(hook_ran.load(std::sync::atomic::Ordering::SeqCst));
    assert_ne!(
        commit,
        VaultNativeStatus::Ok,
        "F2: a cancel inside the commit window must stop activation"
    );
    assert_eq!(vault_network_state().network, NetworkId::Mainnet as u32);
    let _ = vault_work_end(t);
}

#[test]
fn switch_first_cancel_reason_wins_over_later_events() {
    let _guard = crate::global_c_abi_test_guard();
    for (first, second, expected) in [
        (
            VAULT_PROTECTED_REASON_USER,
            VAULT_PROTECTED_REASON_LOCK,
            VAULT_PROTECTED_OUTCOME_CANCELLED,
        ),
        (
            VAULT_PROTECTED_REASON_LOCK,
            VAULT_PROTECTED_REASON_USER,
            VAULT_PROTECTED_OUTCOME_LOCKED,
        ),
    ] {
        let (root_bytes, custody_gen) = setup_real_wallet();
        let t = vault_work_begin(VAULT_WORK_CREDENTIAL);
        assert_eq!(
            vault_protected_switch_begin(t, NetworkId::Testnet as u32, NOW, FOREGROUND).reply,
            VAULT_PROTECTED_OUTCOME_NONE
        );
        let auth = authorize_testnet_via_wallet(&root_bytes[..], &custody_gen, NOW + 5);
        assert_eq!(
            vault_protected_switch_step(
                t,
                VAULT_SWITCH_STEP_AUTHORIZED,
                VAULT_SWITCH_STEP_STATUS_OK,
                NOW + 10
            )
            .reply,
            VAULT_PROTECTED_OUTCOME_NONE
        );
        // SAFETY: Fixed buffers remain live across the synchronous call.
        let staged = unsafe {
            vault_network_switch_begin(
                NetworkId::Testnet as u32,
                custody_gen.as_ptr(),
                custody_gen.len(),
                auth.bytes.as_ptr(),
                auth.bytes.len(),
            )
        };
        assert_eq!(staged.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_protected_switch_step(
                t,
                VAULT_SWITCH_STEP_STAGED_READ,
                VAULT_SWITCH_STEP_STATUS_OK,
                NOW + 20
            )
            .reply,
            VAULT_PROTECTED_OUTCOME_NONE
        );
        // Prepare is in flight; the first cancel reason decides the outcome.
        let _ = vault_protected_switch_cancel(t, first, NOW + 25);
        let _ = vault_protected_switch_cancel(t, second, NOW + 26);
        let done = vault_protected_switch_step(
            t,
            VAULT_SWITCH_STEP_PREPARED,
            VAULT_SWITCH_STEP_STATUS_OK,
            NOW + 30,
        );
        assert_eq!(done.reply, expected);
        assert_eq!(vault_protected_switch_snapshot(t).outcome, expected);
        assert_eq!(vault_network_state().network, NetworkId::Mainnet as u32);
        let _ = vault_work_end(t);
    }
}
