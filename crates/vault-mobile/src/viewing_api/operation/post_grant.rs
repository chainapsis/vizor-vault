//! Post-grant work for the selected-wallet re-authorization kinds 4..=7.
//!
//! The accepted S6a flow owns authentication, the grant and every ending. This
//! module consumes that terminal one-use grant on the worker: wallet command 5
//! performs the bounded authorized read, then command 10 releases the grant
//! after the Viewing lock is dropped. Lock, expiry, cancel and ending the work
//! ticket reach the terminal flow through the existing credential owner and
//! drop its grant before this module can take it, or refuse the late result.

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

/// Holds the consumed grant for the whole read. Command 10 runs exactly once
/// on every return, early refusal and panic; the in-flight mark it clears lets
/// a concurrent Lock, expiry or cancel reach the terminal flow.
struct AuthorizedReadGrant {
    ticket: u64,
    grant: Arc<Zeroizing<Vec<u8>>>,
}

impl Drop for AuthorizedReadGrant {
    fn drop(&mut self) {
        if let Ok(mut owner) = healthy_lock()
            && let Some(flow) = owner.flows.operation.current_mut(self.ticket)
        {
            flow.post_grant_read = false;
        }
        let _ = cancel_wallet(Some(Arc::clone(&self.grant)));
    }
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
        let now_ms = owner.observe_clock(now_ms);
        let live = owner.lifecycle.private_work.live(ticket);
        let Some(flow) = owner.flows.operation.current_mut(ticket) else {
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
            || flow.release.reason().is_some()
            || flow.expired(now_ms)
        {
            flow.drop_grant();
            let ticket = flow.ticket;
            let dropped = flow.release.take_grants();
            drop(owner);
            release_credential_grants_off_main(ticket, dropped);
            return empty_work(VaultNativeStatus::InvalidHandle);
        }
        let Some(grant) = flow.grant.take() else {
            return empty_work(VaultNativeStatus::InvalidHandle);
        };
        flow.post_grant_read = true;
        (flow.kind, grant, flow.revision)
    };
    let grant = Arc::new(grant);
    let _release = AuthorizedReadGrant {
        ticket,
        grant: Arc::clone(&grant),
    };
    #[cfg(test)]
    if test_hooks::take_panic_before_read() {
        panic!("test-only authorized read panic");
    }
    let reply = steps::authorized_read(root.as_slice(), intent.as_slice(), grant.as_slice());
    drop(root);
    if reply.code != steps::STEP_OK || reply.extra.len() != 80 {
        return empty_work(VaultNativeStatus::ViewingStale);
    }
    let payload = Zeroizing::new(reply.extra.to_vec());
    {
        let Ok(mut owner) = healthy_lock() else {
            return empty_work(VaultNativeStatus::Internal);
        };
        let now_ms = owner.observe_clock(now_ms);
        let live = owner.lifecycle.private_work.live(ticket);
        let Some(flow) = owner.flows.operation.current(ticket) else {
            return empty_work(VaultNativeStatus::ViewingStale);
        };
        if !live
            || flow.kind != kind
            || flow.active()
            || flow.release.reason().is_some()
            || flow.expired(now_ms)
        {
            return empty_work(VaultNativeStatus::ViewingStale);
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

#[cfg(test)]
pub(crate) fn phrase_borrow_for_test(ticket: u64) -> Option<(u32, u32, u32)> {
    let owner = healthy_lock().ok()?;
    owner
        .flows
        .words
        .view_for(ticket)
        .map(|view| (view.kind, view.round, view.revision))
}

#[cfg(test)]
pub(crate) mod test_hooks {
    use std::cell::Cell;

    thread_local! {
        static PANIC_BEFORE_READ: Cell<bool> = const { Cell::new(false) };
    }

    pub(crate) fn panic_before_authorized_read() {
        PANIC_BEFORE_READ.with(|flag| flag.set(true));
    }

    pub(super) fn take_panic_before_read() -> bool {
        PANIC_BEFORE_READ.with(|flag| flag.replace(false))
    }
}
