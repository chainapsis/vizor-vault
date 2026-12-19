use super::*;
use crate::viewing_api::admission::{VAULT_FACT_DEVICE_SAFE, VAULT_FACT_FOREGROUND};
use crate::viewing_api::lifecycle::{
    LIFECYCLE_ACTIVE, LIFECYCLE_BACKGROUND, LIFECYCLE_INACTIVE, LIFECYCLE_USER_LOCK,
    LIFECYCLE_WAKE, vault_lifecycle_event,
};
use crate::viewing_api::private_work::VAULT_WORK_CREDENTIAL;
use crate::viewing_api::{vault_work_begin, vault_work_end};
use vault_store::multi_wallet::{
    AttemptBudget, AttemptKind, Clock, Passcode, RootRecord, VaultDocument, WalletPlaintext,
};
use vault_store::native_vault::{VaultDraft, WORD_COUNT};

const NOW: u64 = 2_000_000;
const DEADLINE: u64 = NOW + crate::viewing_api::protected::PROTECTED_TIMEOUT_MS;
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

fn clock_bytes(ms: u64) -> [u8; 24] {
    let mut out = [1u8; 24];
    out[16..].copy_from_slice(&ms.to_be_bytes());
    out
}

/// Installs a real single-wallet store on disk (via `ensure_test_wallet_storage`),
/// unlocks it with real wallet commands, binds custody generation, and installs
/// the Mainnet viewing identity.
fn setup_real_wallet() -> (Box<Zeroizing<[u8; 64]>>, [u8; 32]) {
    crate::viewing_api::reset_for_test();
    crate::viewing_api::protected::reset_for_test();
    reset_for_test();
    reset_network_for_test();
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
    let plain = WalletPlaintext::from_material(material, "Public switch", 1).unwrap();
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

    // Unlock through the real wallet commands (2 -> 3 -> 33 -> 4).
    let clk = clock_bytes(NOW);
    let r2 = wallet_call(2, [&root_bytes[..], &[], &[], &[], &[], &clk, &[], &[1]]);
    assert_eq!(r2.code, crate::wallet_api::OK);
    crate::storage::with_wallet(|files| files.persist_counter(&r2.counter)).unwrap();
    let r3 = wallet_call(
        3,
        [&root_bytes[..], &[], &[], PIN, &[], &clk, &r2.token, &[]],
    );
    assert_eq!(r3.code, crate::wallet_api::PENDING);
    let r33 = wallet_call(33, [&[], &[], &[], &[], &[], &[], &r2.token, &[]]);
    assert_eq!(r33.code, crate::wallet_api::OK);
    let mut r4 = wallet_call(4, [&[], &[], &[], &[], &[], &[], &r2.token, &[]]);
    let mut tries = 0;
    while r4.code == crate::wallet_api::PENDING && tries < 200 {
        std::thread::sleep(std::time::Duration::from_millis(2));
        r4 = wallet_call(4, [&[], &[], &[], &[], &[], &[], &r2.token, &[]]);
        tries += 1;
    }
    assert_eq!(r4.code, crate::wallet_api::OK);

    // Unlock (cmd 4) already installed the Mainnet viewing identity from the real slot.
    assert_eq!(
        crate::viewing_api::vault_viewing_status(),
        VaultNativeStatus::Ok
    );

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
    let r3 = wallet_call(3, [root_bytes, &[], &[], PIN, &[], &clk, &r2.token, &[]]);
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
    let (root_bytes, custody_gen) = setup_real_wallet();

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
    assert!(healthy_lock().unwrap().network.authorization.is_none());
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
    owner().lock().unwrap().auto_lock.set_delay_seconds(30);

    let t1 = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_switch_begin(t1, NetworkId::Testnet as u32, NOW, FOREGROUND).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    // Transient Inactive (OS prompt) keeps switch live inside original deadline.
    let _ = vault_lifecycle_event(LIFECYCLE_INACTIVE, NOW + 1_000, VAULT_FACT_DEVICE_SAFE, 0);
    assert_eq!(
        vault_protected_switch_snapshot(t1).phase,
        VAULT_SWITCH_PHASE_AUTHORIZING
    );
    assert_eq!(vault_protected_switch_snapshot(t1).deadline_ms, DEADLINE);
    let _ = vault_lifecycle_event(LIFECYCLE_ACTIVE, NOW + 2_000, FOREGROUND, 0);

    // Background cancels immediately and leaves Mainnet selected.
    let _ = vault_lifecycle_event(LIFECYCLE_BACKGROUND, NOW + 3_000, VAULT_FACT_DEVICE_SAFE, 0);
    assert_eq!(
        vault_protected_switch_snapshot(t1).outcome,
        VAULT_PROTECTED_OUTCOME_INACTIVE
    );
    assert_eq!(vault_network_state().network, NetworkId::Mainnet as u32);
    let _ = vault_work_end(t1);

    // Sleep-skipping 120s deadline via now_ms WAKE expires and drops unused proof.
    let _ = vault_lifecycle_event(LIFECYCLE_ACTIVE, NOW + 4_000, FOREGROUND, 0);
    let t2 = vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_eq!(
        vault_protected_switch_begin(t2, NetworkId::Testnet as u32, NOW + 4_000, FOREGROUND).reply,
        VAULT_PROTECTED_OUTCOME_NONE
    );
    let _ = authorize_testnet_via_wallet(&root_bytes[..], &custody_gen, NOW + 4_010);
    let _ = vault_lifecycle_event(LIFECYCLE_WAKE, DEADLINE + 4_000, FOREGROUND, 0);
    assert_eq!(
        vault_protected_switch_snapshot(t2).outcome,
        VAULT_PROTECTED_OUTCOME_EXPIRED
    );
    assert!(healthy_lock().unwrap().network.authorization.is_none());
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
