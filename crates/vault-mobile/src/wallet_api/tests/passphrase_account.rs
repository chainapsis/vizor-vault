use super::*;
use crate::viewing_api::admission::{
    VAULT_FACT_DEVICE_SAFE, VAULT_FACT_FOREGROUND, VAULT_FACT_UNCOVERED,
};
use crate::viewing_api::lifecycle::{LIFECYCLE_ACTIVE, vault_lifecycle_event};

const FRONT: u32 = VAULT_FACT_FOREGROUND | VAULT_FACT_DEVICE_SAFE | VAULT_FACT_UNCOVERED;

#[test]
fn passphrase_account_prepare_uses_the_payload_read_through_the_real_wallet() {
    exercise_passphrase_account_read(false);
}

#[test]
fn passphrase_account_root_read_requires_the_current_prepare_revision() {
    exercise_passphrase_account_read(true);
}

fn exercise_passphrase_account_read(from_root: bool) {
    let _global = crate::global_c_abi_test_guard();
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let root = call(0, [&[]; 8]).extra.to_vec();
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (mut current, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    // The 80-byte prepare record comes from the real command 5 protected read,
    // after a fresh passcode authorization, rather than a hand-built payload.
    let session = call(15, [&[]; 8]).extra;
    let mut intent = [42u8; 33];
    intent[0] = 6;
    let (next, granted) = reauthorize(
        &root,
        &current.doc,
        &current.counter,
        b"012345",
        &intent,
        &session,
    );
    assert_eq!(granted.code, OK);
    let read = call(
        5,
        [
            &root,
            &next.doc,
            &[],
            &[],
            &intent,
            &[],
            &[],
            &granted.token,
        ],
    );
    assert_eq!(read.code, OK);
    assert_eq!(read.extra.len(), 80);
    let payload = Zeroizing::new(read.extra.to_vec());
    current.doc = next.doc;
    current.counter = next.counter;

    crate::install_viewing_for_test(&payload);
    assert_eq!(
        vault_lifecycle_event(LIFECYCLE_ACTIVE, 1_000, FRONT, 0).status,
        VaultNativeStatus::Ok
    );
    let ticket = crate::vault_work_begin(VAULT_WORK_CREDENTIAL);
    assert_ne!(ticket, 0);
    assert_eq!(
        crate::vault_passphrase_account_begin(ticket, 1_000, FRONT).reply,
        0
    );
    let mut token = [0u8; 32];
    // SAFETY: `token` owns 32 writable bytes.
    assert_eq!(
        unsafe { crate::vault_passphrase_account_token(ticket, token.as_mut_ptr()) },
        VaultNativeStatus::Ok
    );
    let first = b"public extra phrase";
    let submitted = unsafe {
        crate::vault_passphrase_account_submit(
            ticket,
            token.as_ptr(),
            token.len(),
            first.as_ptr(),
            first.len(),
            first.as_ptr(),
            first.len(),
            1_001,
            FRONT,
        )
    };
    assert_eq!(submitted.reply, 0);
    let prepare_rev = crate::vault_passphrase_account_snapshot(ticket).revision;
    let prepared = if from_root {
        // SAFETY: the test owns the immutable root for both synchronous calls.
        unsafe {
            let stale = crate::vault_passphrase_account_prepare_from_root(
                ticket,
                prepare_rev + 1,
                root.as_ptr(),
                root.len(),
                1_002,
            );
            assert_eq!(
                stale.reply,
                crate::viewing_api::passphrase_account::VAULT_PASSPHRASE_ACCOUNT_OUTCOME_STALE
            );
            crate::vault_passphrase_account_prepare_from_root(
                ticket,
                prepare_rev,
                root.as_ptr(),
                root.len(),
                1_002,
            )
        }
    } else {
        // SAFETY: The read payload remains readable for this exact call.
        unsafe {
            crate::vault_passphrase_account_prepare(
                ticket,
                prepare_rev,
                payload.as_ptr(),
                payload.len(),
                1_002,
            )
        }
    };
    assert_eq!(prepared.reply, 0);
    let commit_rev = crate::vault_passphrase_account_snapshot(ticket).revision;
    let committed = crate::vault_passphrase_account_commit(ticket, commit_rev, 1_003);
    assert_eq!(
        committed.reply,
        crate::viewing_api::passphrase_account::VAULT_PASSPHRASE_ACCOUNT_OUTCOME_OPENED
    );
    assert_eq!(crate::vault_passphrase_context_status().kind, 2);
    assert_eq!(vault_work_faults(), 0);
    let terminal_rev = crate::vault_passphrase_account_snapshot(ticket).revision;
    crate::vault_passphrase_account_effects_done(ticket, terminal_rev, 0, 1_004);
    assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
}

#[cfg(any(target_arch = "aarch64", target_arch = "x86_64"))]
#[test]
fn worker_step_raw_reply_bytes_are_wiped_after_parse() {
    let _global = crate::global_c_abi_test_guard();
    assert_eq!(call(6, [&[]; 8]).code, OK);
    let root = call(0, [&[]; 8]).extra.to_vec();
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    let (_, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
    assert_eq!(done.code, OK);
    // Command 16 returns a 57-byte raw reply: 56 framing bytes + one hint byte.
    let layout = std::alloc::Layout::from_size_align(57, 1).unwrap();
    let (reply, region) =
        crate::vault_api::RetainedRegion::capture(layout, crate::wallet_api::steps::capacity);
    assert_eq!(reply.code, crate::wallet_api::steps::STEP_OK);
    assert_eq!(reply.extra.as_slice(), &[0]);
    assert!(region.deallocation_requested());
    // SAFETY: the synchronous half held the only reference and no worker can
    // touch this retained raw reply allocation now.
    let raw = unsafe { region.snapshot() };
    assert_eq!(raw.len(), 57);
    assert!(
        raw.iter().all(|byte| *byte == 0),
        "the raw wallet reply must be zeroized before its allocation returns"
    );
}
