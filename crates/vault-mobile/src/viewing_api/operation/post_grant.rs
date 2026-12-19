//! Post-grant work for the selected-wallet re-authorization kinds 4..=7.
//!
//! The accepted S6a flow owns authentication, the grant and every ending. This
//! module consumes that terminal one-use grant on the worker: wallet command 5
//! performs the bounded authorized read, then command 10 releases the grant
//! after the Viewing lock is dropped. Lock, expiry and cancel reach the terminal
//! flow through the existing credential owner and drop its grant before this
//! module can take it.

use super::*;
use crate::wallet_api::steps;
use zeroize::Zeroizing;

fn empty_work(status: VaultNativeStatus) -> VaultCredentialWork {
    VaultCredentialWork {
        status,
        work: VAULT_CREDENTIAL_WORK_NONE,
        revision: 0,
        reserved: 0,
        bytes: VaultMobileBuffer::empty(),
    }
}

/// Single seam with S5a's word borrow for the phrase view entry. S5a's pending
/// signatures are `SETUP_BORROW_KIND_PHRASE = 3`,
/// `WordBorrows::open(ticket, revision, kind, round) -> Result<u64, BorrowRefusal>`,
/// `WordBorrows::view_for(ticket) -> Option<BorrowView>` (never `view()` for
/// this owner's state), and `WordBorrows::release_owner_gone(ticket)`. The call
/// stays here until the S5a interface is accepted and merged.
fn begin_phrase_word_view(ticket: u64, payload: &[u8], now_ms: u64) -> VaultNativeStatus {
    let _ = (ticket, payload, now_ms);
    VaultNativeStatus::Ok
}

pub(super) unsafe fn authorized_read(
    ticket: u64,
    root: *const u8,
    root_len: usize,
    intent: *const u8,
    intent_len: usize,
    now_ms: u64,
) -> VaultCredentialWork {
    if ticket == 0
        || root_len == 0
        || root_len > crate::storage::wallet_files::ROOT_RECORD_BYTES.max(128)
        || (root_len != 0 && root.is_null())
        || intent_len != 33
        || intent.is_null()
        || crate::round_api::validate_now_ms(now_ms).is_err()
    {
        return empty_work(VaultNativeStatus::InvalidInput);
    }
    let root = match copy_bounded(
        root,
        root_len,
        crate::storage::wallet_files::ROOT_RECORD_BYTES.max(128),
    ) {
        Ok(value) => value,
        Err(_) => return empty_work(VaultNativeStatus::InvalidInput),
    };
    let intent = match copy_bounded(intent, intent_len, 33) {
        Ok(value) => value,
        Err(_) => return empty_work(VaultNativeStatus::InvalidInput),
    };
    let (kind, grant, revision) = {
        let Ok(mut owner) = healthy_lock() else {
            return empty_work(VaultNativeStatus::Internal);
        };
        let live = owner.private_work.live(ticket);
        let Some(flow) = owner.operation.current_mut(ticket) else {
            return empty_work(VaultNativeStatus::InvalidHandle);
        };
        flow.now_ms = now_ms;
        if flow.active() {
            return empty_work(VaultNativeStatus::Pending);
        }
        let reauth_kind = matches!(
            flow.kind,
            VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL
                | VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL
                | VAULT_CREDENTIAL_KIND_PHRASE_VIEW
                | VAULT_CREDENTIAL_KIND_NETWORK_SWITCH
        );
        let completed = matches!(
            flow.outcome,
            VAULT_CREDENTIAL_OUTCOME_COMPLETED
                | VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED
                | VAULT_CREDENTIAL_OUTCOME_COMPLETED_RETIRED
                | VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED_RETIRED
        );
        if !reauth_kind
            || flow.verification_only
            || !live
            || !completed
            || flow.cancel_reason.is_some()
            || flow.expired(now_ms)
        {
            flow.drop_grant();
            let dropped = std::mem::take(&mut flow.dropped_grants);
            let status = VaultNativeStatus::InvalidHandle;
            drop(owner);
            release_dropped_grants(dropped);
            return empty_work(status);
        }
        let Some(grant) = flow.grant.take() else {
            return empty_work(VaultNativeStatus::InvalidHandle);
        };
        (flow.kind, grant, flow.revision)
    };
    let grant = Arc::new(grant);
    let reply = steps::authorized_read(
        root.as_slice(),
        intent.as_slice(),
        grant.as_slice(),
    );
    // Command 5 consumed the read authorization when it succeeded. Command 10
    // verifies or releases the same one-use token after the Viewing lock was
    // dropped; both the success and failure paths clear it exactly once.
    let _ = cancel_wallet(Some(Arc::clone(&grant)));
    drop(root);
    if reply.code != steps::STEP_OK || reply.extra.len() != 80 {
        return empty_work(VaultNativeStatus::ViewingStale);
    }
    let payload = Zeroizing::new(reply.extra.to_vec());
    let Ok(owner) = healthy_lock() else {
        return empty_work(VaultNativeStatus::Internal);
    };
    let Some(flow) = owner.operation.current(ticket) else {
        return empty_work(VaultNativeStatus::ViewingStale);
    };
    if flow.active() || flow.cancel_reason.is_some() || flow.expired(now_ms) {
        return empty_work(VaultNativeStatus::ViewingStale);
    }
    if kind == VAULT_CREDENTIAL_KIND_PHRASE_VIEW {
        let status = begin_phrase_word_view(ticket, payload.as_slice(), now_ms);
        if status != VaultNativeStatus::Ok {
            return empty_work(status);
        }
    }
    VaultCredentialWork {
        status: VaultNativeStatus::Ok,
        work: VAULT_CREDENTIAL_WORK_NONE,
        revision,
        reserved: 0,
        bytes: into_buffer(payload.to_vec()),
    }
}
