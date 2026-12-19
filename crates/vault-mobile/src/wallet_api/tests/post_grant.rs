use super::*;
use crate::viewing_api::lifecycle::{
    LIFECYCLE_ACTIVE, LIFECYCLE_BACKGROUND, LIFECYCLE_USER_LOCK, vault_lifecycle_event,
};
use crate::viewing_api::*;
use zeroize::Zeroizing;

const NOW: u64 = 1_000_000;
const FRONT: u32 = 1 | crate::VAULT_FACT_DEVICE_SAFE | crate::VAULT_FACT_UNCOVERED;
const PIN: &[u8] = b"012345";

fn purpose_phrase() -> (Vec<u8>, Vec<u8>) {
    let session = {
        let reply = call(15, [&[]; 8]);
        assert_eq!(reply.code, OK);
        reply.extra.to_vec()
    };
    let mut intent = vec![0x5a; 33];
    intent[0] = 4;
    (session, intent)
}

fn ticket() -> u64 {
    let ticket = crate::vault_work_begin(crate::VAULT_WORK_CREDENTIAL);
    assert_ne!(ticket, 0);
    ticket
}

fn snap(ticket: u64) -> VaultCredentialSnapshot {
    crate::vault_credential_snapshot(ticket)
}

fn token(ticket: u64) -> Vec<u8> {
    let mut out = [0u8; 32];
    assert_eq!(
        unsafe { crate::vault_credential_token(ticket, out.as_mut_ptr()) },
        VaultNativeStatus::Ok
    );
    out.to_vec()
}

fn submit(ticket: u64, token: &[u8], now_ms: u64) -> VaultLifecycleResult {
    unsafe { crate::vault_credential_submit(ticket, token.as_ptr(), token.len(), now_ms) }
}

fn probe(ticket: u64) -> VaultLifecycleResult {
    unsafe {
        crate::vault_credential_probe(ticket, PIN.as_ptr(), PIN.len(), std::ptr::null(), 0, NOW)
    }
}

fn work_done(ticket: u64, work: u32, bytes: &[u8], now_ms: u64) -> VaultLifecycleResult {
    let ptr = if bytes.is_empty() {
        std::ptr::null()
    } else {
        bytes.as_ptr()
    };
    unsafe {
        crate::vault_credential_work_done(
            ticket,
            work,
            VAULT_CREDENTIAL_WORK_RESULT_OK,
            snap(ticket).revision,
            ptr,
            bytes.len(),
            now_ms,
        )
    }
}

fn ack(ticket: u64, now_ms: u64) -> VaultLifecycleResult {
    crate::vault_credential_ack_action(ticket, snap(ticket).revision, now_ms)
}

fn grant_phrase(ticket: u64, root: &[u8], session: &[u8], intent: &[u8], now_ms: u64) {
    assert_eq!(
        vault_lifecycle_event(LIFECYCLE_ACTIVE, now_ms, FRONT, 0).status,
        VaultNativeStatus::Ok
    );
    let boot = [1u8; 24];
    let begun = unsafe {
        crate::vault_credential_begin(
            ticket,
            VAULT_CREDENTIAL_KIND_PHRASE_VIEW,
            VAULT_CREDENTIAL_PURPOSE_AUTHORIZE,
            0,
            VAULT_CREDENTIAL_METHOD_PIN,
            intent.as_ptr(),
            intent.len(),
            session.as_ptr(),
            session.len(),
            now_ms,
            FRONT,
            VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL,
            boot.as_ptr(),
            boot.len(),
        )
    };
    assert_eq!(begun.reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(ack(ticket, now_ms).reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    let issued = token(ticket);
    assert_eq!(
        submit(ticket, &issued, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        work_done(ticket, VAULT_CREDENTIAL_WORK_ROOT_READ, root, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(probe(ticket).reply, VAULT_CREDENTIAL_OUTCOME_NONE);
    assert_eq!(
        work_done(
            ticket,
            VAULT_CREDENTIAL_WORK_POLICY_READ,
            &[0, VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL as u8],
            now_ms,
        )
        .reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        crate::vault_credential_step(ticket, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(
        crate::vault_credential_step(ticket, now_ms).reply,
        VAULT_CREDENTIAL_OUTCOME_NONE
    );
    assert_eq!(snap(ticket).outcome, VAULT_CREDENTIAL_OUTCOME_COMPLETED);
}

fn authorized_read(
    ticket: u64,
    root: &[u8],
    intent: &[u8],
    now_ms: u64,
) -> (VaultNativeStatus, VaultCredentialWork) {
    let work = unsafe {
        crate::vault_credential_authorized_read(
            ticket,
            root.as_ptr(),
            root.len(),
            intent.as_ptr(),
            intent.len(),
            now_ms,
        )
    };
    (work.status, work)
}

fn free_work(work: VaultCredentialWork) {
    if !work.bytes.data.is_null() {
        unsafe {
            crate::vault_mobile_free(crate::VaultMobileBuffer {
                data: work.bytes.data,
                len: work.bytes.len,
            });
        }
    }
}

#[test]
fn phrase_authorized_read_uses_grant_once_and_releases_command10() {
    let _global = crate::global_c_abi_test_guard();
    let (root, _current) = open_account_wallet(NetworkId::Mainnet);
    let (session, intent) = purpose_phrase();
    let ticket = ticket();
    grant_phrase(ticket, &root, &session, &intent, NOW);
    crate::wallet_api::steps::reset_cancel_records();
    let (status, work) = authorized_read(ticket, &root, &intent, NOW + 1);
    assert_eq!(status, VaultNativeStatus::Ok);
    assert_eq!(work.bytes.len, 80);
    free_work(work);
    let records = crate::wallet_api::steps::cancel_records_for_test();
    assert_eq!(records.len(), 1, "one command 10 release for the consumed grant");
    assert!(records[0].1, "command 10 runs with the Viewing lock free");
    let (second, work) = authorized_read(ticket, &root, &intent, NOW + 2);
    assert_eq!(second, VaultNativeStatus::InvalidHandle);
    assert!(work.bytes.data.is_null());
    let _ = crate::vault_work_end(ticket);
}

#[test]
fn phrase_grant_endings_before_read_release_it_and_refuse_the_read() {
    for ending in ["lock", "background", "cancel", "expiry", "ended"] {
        let _global = crate::global_c_abi_test_guard();
        let (root, _current) = open_account_wallet(NetworkId::Mainnet);
        let (session, intent) = purpose_phrase();
        let ticket = ticket();
        grant_phrase(ticket, &root, &session, &intent, NOW);
        crate::wallet_api::steps::reset_cancel_records();
        match ending {
            "lock" => {
                let _ = vault_lifecycle_event(LIFECYCLE_USER_LOCK, NOW + 1, FRONT, 0);
            }
            "background" => {
                let _ = vault_lifecycle_event(LIFECYCLE_BACKGROUND, NOW + 1, 0, 0);
            }
            "cancel" => {
                let _ = crate::vault_credential_cancel(
                    ticket,
                    VAULT_CREDENTIAL_REASON_USER,
                    NOW + 1,
                );
            }
            "expiry" => {
                let now = NOW + 120_000;
                let (status, work) = authorized_read(ticket, &root, &intent, now);
                assert_eq!(status, VaultNativeStatus::InvalidHandle);
                assert!(work.bytes.data.is_null());
            }
            "ended" => {
                assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
            }
            _ => unreachable!(),
        }
        if ending != "expiry" && ending != "ended" {
            let (status, work) = authorized_read(ticket, &root, &intent, NOW + 2);
            assert_eq!(status, VaultNativeStatus::InvalidHandle, "{ending}");
            assert!(work.bytes.data.is_null());
        }
        let records = crate::wallet_api::steps::cancel_records_for_test();
        assert_eq!(records.len(), 1, "{ending} releases the grant exactly once");
        assert!(records[0].1);
        if ending != "ended" {
            let _ = crate::vault_work_end(ticket);
        }
    }
}
