//! Credential operation owner.
//!
//! Rust owns the one credential state machine: admission, the one-use token,
//! prompt/retry/rewind state, the original 120-second deadline on the
//! sleep-inclusive clock, the durable reservation order (probe, policy read,
//! optional biometric, commit, wallet ACK, and enrollment cleanup),
//! explicit outcomes and the terminal receipt. Native keeps only input buffers,
//! the OS biometric prompt, the Keychain/Keystore policy read, and the file
//! work it reports back. A secret never enters a snapshot, effect, reply or
//! debug output; it is borrowed by the one secret-bearing call, copied into a
//! zeroizing local, and consumed there.
//!
//! The ABI uses an independent dirty owner bit and a
//! `VaultCredentialSnapshot` whose ordered action bits and revision are
//! acknowledged by `vault_credential_ack_action`. Until that acknowledgement
//! Rust repeats the effect. One worker call, `vault_credential_step`, performs
//! the commit and wallet ACK steps for the current STEP action. Events 15 and
//! 35..=40 keep their existing meanings.

use super::{
    admission::{
        KNOWN_FACTS, VAULT_ADMISSION_INACTIVE, VAULT_ADMISSION_OK, VAULT_ADMISSION_STORAGE,
        VAULT_FACT_FOREGROUND,
    },
    auto_lock::AutoLockEvent,
    lifecycle::*,
    private_work::{VAULT_WORK_CREDENTIAL, VAULT_WORK_SETUP, VAULT_WORK_SIGNING_ROUND},
    *,
};
use crate::wallet_api::release::{ReleaseState, ReleaseTruth};
use crate::wallet_api::{CancelOutcome, steps};
use crate::{VaultMobileBuffer, VaultNativeStatus, into_buffer};
use std::sync::Arc;
use vault_store::multi_wallet::RootRecord;
use zeroize::{Zeroize, Zeroizing};
pub(crate) mod post_grant;

// Native reads the snapshot and executes the ordered action bits.
/// Credential flow kind. The native work ticket names one flow; `parent`
/// names a setup or signing-approval parent when nonzero.
pub const VAULT_CREDENTIAL_KIND_UNLOCK: u32 = 1;
pub const VAULT_CREDENTIAL_KIND_DELETE: u32 = 2;
pub const VAULT_CREDENTIAL_KIND_SETUP: u32 = 3;
pub const VAULT_CREDENTIAL_KIND_SIGNING_APPROVAL: u32 = 4;
pub const VAULT_CREDENTIAL_KIND_ACCOUNT_REVEAL: u32 = 5;
pub const VAULT_CREDENTIAL_KIND_PHRASE_VIEW: u32 = 6;
pub const VAULT_CREDENTIAL_KIND_NETWORK_SWITCH: u32 = 7;
pub const VAULT_CREDENTIAL_KIND_CHANGE: u32 = 8;

/// Operation wire purpose values.
pub const VAULT_CREDENTIAL_PURPOSE_UNLOCK: u32 = 1;
pub const VAULT_CREDENTIAL_PURPOSE_CURRENT: u32 = 2;
pub const VAULT_CREDENTIAL_PURPOSE_SET: u32 = 3;
pub const VAULT_CREDENTIAL_PURPOSE_CONFIRM: u32 = 4;
pub const VAULT_CREDENTIAL_PURPOSE_DELETE: u32 = 5;
pub const VAULT_CREDENTIAL_PURPOSE_AUTHORIZE: u32 = 6;

pub const VAULT_CREDENTIAL_METHOD_PIN: u32 = 1;
pub const VAULT_CREDENTIAL_METHOD_PASSWORD: u32 = 2;

pub const VAULT_CREDENTIAL_FEEDBACK_NONE: u32 = 0;
pub const VAULT_CREDENTIAL_FEEDBACK_MISMATCH: u32 = 1;
pub const VAULT_CREDENTIAL_FEEDBACK_CONFIRMATION_MISMATCH: u32 = 2;
pub const VAULT_CREDENTIAL_FEEDBACK_DUPLICATE: u32 = 3;
pub const VAULT_CREDENTIAL_FEEDBACK_BIOMETRIC_CANCELLED: u32 = 4;
#[cfg_attr(
    not(test),
    expect(
        dead_code,
        reason = "native credential ABI constant generated into the C header and Kotlin constants table"
    )
)]
pub const VAULT_CREDENTIAL_FEEDBACK_FACE_ID_UNAVAILABLE: u32 = 5;
#[cfg_attr(
    not(test),
    expect(
        dead_code,
        reason = "native credential ABI constant generated into the C header and Kotlin constants table"
    )
)]
pub const VAULT_CREDENTIAL_FEEDBACK_TOUCH_ID_UNAVAILABLE: u32 = 6;
pub const VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_UNAVAILABLE: u32 = 7;
pub const VAULT_CREDENTIAL_FEEDBACK_BIOMETRICS_LOCKED_OUT: u32 = 8;
pub const VAULT_CREDENTIAL_FEEDBACK_DELAYED: u32 = 9;

/// Ordered native actions in one snapshot revision. A snapshot names at most
/// one active action; native executes it, reports its result, then reads the
/// next revision. Acknowledgement clears the current action.
pub const VAULT_CREDENTIAL_ACTION_PROMPT: u32 = 1;
pub const VAULT_CREDENTIAL_ACTION_ROOT_READ: u32 = 1 << 1;
pub const VAULT_CREDENTIAL_ACTION_POLICY_READ: u32 = 1 << 2;
pub const VAULT_CREDENTIAL_ACTION_PROBE: u32 = 1 << 4;
pub const VAULT_CREDENTIAL_ACTION_BIOMETRIC: u32 = 1 << 6;
pub const VAULT_CREDENTIAL_ACTION_RETIRE_BIOMETRIC: u32 = 1 << 7;
pub const VAULT_CREDENTIAL_ACTION_STEP: u32 = 1 << 8;
pub const VAULT_CREDENTIAL_ACTION_CANCEL: u32 = 1 << 10;
pub const VAULT_CREDENTIAL_ACTION_REMOVE_ENROLLMENT: u32 = 1 << 12;

pub const VAULT_CREDENTIAL_WORK_NONE: u32 = 0;
pub const VAULT_CREDENTIAL_WORK_ROOT_READ: u32 = 1;
pub const VAULT_CREDENTIAL_WORK_POLICY_READ: u32 = 2;
pub const VAULT_CREDENTIAL_WORK_BIOMETRIC_RETIRE: u32 = 5;
pub const VAULT_CREDENTIAL_WORK_ENROLLMENT_REMOVE: u32 = 7;

pub const VAULT_CREDENTIAL_WORK_RESULT_OK: u32 = 0;
pub const VAULT_CREDENTIAL_WORK_RESULT_FAILED: u32 = 1;
pub const VAULT_CREDENTIAL_WORK_RESULT_UNREADABLE: u32 = 2;
pub const VAULT_CREDENTIAL_WORK_RESULT_UNCERTAIN: u32 = 3;
pub const VAULT_CREDENTIAL_WORK_RESULT_LOST: u32 = 4;
pub const VAULT_CREDENTIAL_WORK_RESULT_MISMATCH: u32 = 5;

pub const VAULT_CREDENTIAL_BIOMETRIC_SUCCESS: u32 = 1;
pub const VAULT_CREDENTIAL_BIOMETRIC_CANCELLED: u32 = 2;
pub const VAULT_CREDENTIAL_BIOMETRIC_UNAVAILABLE: u32 = 3;
pub const VAULT_CREDENTIAL_BIOMETRIC_LOCKED_OUT: u32 = 4;
pub const VAULT_CREDENTIAL_BIOMETRIC_INVALIDATED: u32 = 5;
pub const VAULT_CREDENTIAL_BIOMETRIC_STORAGE: u32 = 6;
pub const VAULT_CREDENTIAL_BIOMETRIC_NOT_CONFIGURED: u32 = 7;

pub const VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL: u32 = 1;
pub const VAULT_CREDENTIAL_SIGNING_POLICY_THEN_BIOMETRICS: u32 = 2;

pub const VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_NONE: u32 = 0;
pub const VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_SIGNING: u32 = 1;
pub const VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_ACCOUNT: u32 = 2;
pub const VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_PHRASE: u32 = 3;
pub const VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_UNLOCK: u32 = 4;
pub const VAULT_CREDENTIAL_BIOMETRIC_PURPOSE_DELETE: u32 = 5;

/// Explicit terminal outcome and immediate reply code. Native reads the code;
/// it never derives an answer from effect bits or a later phase read.
pub const VAULT_CREDENTIAL_OUTCOME_NONE: u32 = 0;
pub const VAULT_CREDENTIAL_OUTCOME_COMPLETED: u32 = 1;
pub const VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED: u32 = 2;
pub const VAULT_CREDENTIAL_OUTCOME_COMPLETED_RETIRED: u32 = 3;
pub const VAULT_CREDENTIAL_OUTCOME_COMPLETED_CHANGED_RETIRED: u32 = 4;
pub const VAULT_CREDENTIAL_OUTCOME_CANCELLED: u32 = 5;
pub const VAULT_CREDENTIAL_OUTCOME_ABSENT: u32 = 6;
pub const VAULT_CREDENTIAL_OUTCOME_STORAGE: u32 = 7;
pub const VAULT_CREDENTIAL_OUTCOME_STALE: u32 = 8;
pub const VAULT_CREDENTIAL_OUTCOME_STALE_OPERATION: u32 = 9;
pub const VAULT_CREDENTIAL_OUTCOME_BUSY: u32 = 10;
pub const VAULT_CREDENTIAL_OUTCOME_INACTIVE: u32 = 11;
pub const VAULT_CREDENTIAL_OUTCOME_EXPIRED: u32 = 12;
pub const VAULT_CREDENTIAL_OUTCOME_DENIED: u32 = 13;
pub const VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE: u32 = 14;
pub const VAULT_CREDENTIAL_OUTCOME_UNAVAILABLE_RETIRED: u32 = 15;
pub const VAULT_CREDENTIAL_OUTCOME_CLEANUP_UNCERTAIN: u32 = 16;
pub const VAULT_CREDENTIAL_OUTCOME_INVALID_REQUEST: u32 = 17;
#[cfg_attr(
    not(test),
    expect(
        dead_code,
        reason = "native credential ABI constant generated into the C header and Kotlin constants table"
    )
)]
pub const VAULT_CREDENTIAL_OUTCOME_CUSTODY_MISSING: u32 = 18;
#[cfg_attr(
    not(test),
    expect(
        dead_code,
        reason = "native credential ABI constant generated into the C header and Kotlin constants table"
    )
)]
pub const VAULT_CREDENTIAL_OUTCOME_CUSTODY_CORRUPT: u32 = 19;
#[cfg_attr(
    not(test),
    expect(
        dead_code,
        reason = "native credential ABI constant generated into the C header and Kotlin constants table"
    )
)]
pub const VAULT_CREDENTIAL_OUTCOME_INVALID_LEASE: u32 = 20;
pub const VAULT_CREDENTIAL_OUTCOME_CONSUMED: u32 = 21;

/// Set while an off-main cleanup worker still owns a release and `outcome` is
/// not final. Native latches a cleanup fault only when this bit is clear.
pub const VAULT_CREDENTIAL_FLAG_RELEASE_PENDING: u32 = 1;

/// Cancellation reasons. They are explicit so an expiry is never inferred
/// from a later phase read.
pub const VAULT_CREDENTIAL_REASON_USER: u32 = 1;
pub const VAULT_CREDENTIAL_REASON_BACKGROUND: u32 = 2;
pub const VAULT_CREDENTIAL_REASON_LOCK: u32 = 3;
pub const VAULT_CREDENTIAL_REASON_EXPIRED: u32 = 4;
pub const VAULT_CREDENTIAL_REASON_SELECTION_REPLACED: u32 = 5;
pub const VAULT_CREDENTIAL_REASON_DETACHED: u32 = 6;
pub const VAULT_CREDENTIAL_REASON_CAPTURE: u32 = 7;

pub const VAULT_CREDENTIAL_PROMPT_DONE_BACK: u32 = 1;
pub const VAULT_CREDENTIAL_PROMPT_DONE_CANCEL: u32 = 2;

const FLOW_TIMEOUT_MS: u64 = SESSION_TIMEOUT.as_millis() as u64;
const MAX_SECRET_BYTES: usize = 64;

#[cfg(test)]
pub(crate) mod test_hooks {
    use std::sync::{Condvar, Mutex, OnceLock};

    #[derive(Default)]
    struct Pause {
        armed: bool,
        reached: bool,
        released: bool,
    }

    type PauseCell = (Mutex<Pause>, Condvar);

    static RESERVE_PAUSE: OnceLock<PauseCell> = OnceLock::new();
    static PROBE_PAUSE: OnceLock<PauseCell> = OnceLock::new();
    static COMMIT_PAUSE: OnceLock<PauseCell> = OnceLock::new();
    static ACK_PAUSE: OnceLock<PauseCell> = OnceLock::new();
    static CANCEL_WALLET_PAUSE: OnceLock<PauseCell> = OnceLock::new();

    fn reserve_pause() -> &'static PauseCell {
        RESERVE_PAUSE.get_or_init(|| (Mutex::new(Pause::default()), Condvar::new()))
    }

    fn probe_pause() -> &'static PauseCell {
        PROBE_PAUSE.get_or_init(|| (Mutex::new(Pause::default()), Condvar::new()))
    }

    fn commit_pause() -> &'static PauseCell {
        COMMIT_PAUSE.get_or_init(|| (Mutex::new(Pause::default()), Condvar::new()))
    }

    fn ack_pause() -> &'static PauseCell {
        ACK_PAUSE.get_or_init(|| (Mutex::new(Pause::default()), Condvar::new()))
    }

    fn cancel_wallet_pause() -> &'static PauseCell {
        CANCEL_WALLET_PAUSE.get_or_init(|| (Mutex::new(Pause::default()), Condvar::new()))
    }

    fn arm(cell: &'static PauseCell) {
        let (lock, _) = cell;
        *lock.lock().unwrap() = Pause {
            armed: true,
            reached: false,
            released: false,
        };
    }

    fn wait(cell: &'static PauseCell) {
        let (lock, ready) = cell;
        let mut guard = lock.lock().unwrap();
        while !guard.reached {
            guard = ready.wait(guard).unwrap();
        }
    }

    fn release(cell: &'static PauseCell) {
        let (lock, ready) = cell;
        let mut guard = lock.lock().unwrap();
        guard.released = true;
        ready.notify_all();
    }

    fn pause(cell: &'static PauseCell) {
        let (lock, ready) = cell;
        let mut guard = lock.lock().unwrap();
        if !guard.armed {
            return;
        }
        guard.reached = true;
        ready.notify_all();
        while !guard.released {
            guard = ready.wait(guard).unwrap();
        }
        *guard = Pause::default();
    }

    pub(crate) fn arm_after_reserve() {
        arm(reserve_pause());
    }

    pub(crate) fn wait_reserve_reached() {
        wait(reserve_pause());
    }

    pub(crate) fn release_after_reserve() {
        release(reserve_pause());
    }

    pub(super) fn pause_after_reserve() {
        pause(reserve_pause());
    }

    pub(crate) fn arm_after_probe() {
        arm(probe_pause());
    }

    pub(crate) fn wait_probe_reached() {
        wait(probe_pause());
    }

    pub(crate) fn release_after_probe() {
        release(probe_pause());
    }

    pub(super) fn pause_after_probe() {
        pause(probe_pause());
    }

    pub(crate) fn arm_after_commit() {
        arm(commit_pause());
    }

    pub(crate) fn wait_commit_reached() {
        wait(commit_pause());
    }

    pub(crate) fn release_after_commit() {
        release(commit_pause());
    }

    pub(super) fn pause_after_commit() {
        pause(commit_pause());
    }

    pub(crate) fn arm_after_ack() {
        arm(ack_pause());
    }

    pub(crate) fn wait_ack_reached() {
        wait(ack_pause());
    }

    pub(crate) fn release_after_ack() {
        release(ack_pause());
    }

    pub(super) fn pause_after_ack() {
        pause(ack_pause());
    }

    pub(crate) fn arm_before_cancel_wallet() {
        arm(cancel_wallet_pause());
    }

    pub(crate) fn wait_before_cancel_wallet_reached() {
        wait(cancel_wallet_pause());
    }

    pub(crate) fn release_before_cancel_wallet() {
        release(cancel_wallet_pause());
    }

    pub(super) fn pause_before_cancel_wallet() {
        pause(cancel_wallet_pause());
    }
}

#[cfg(test)]
pub(crate) fn active_for_test() -> bool {
    healthy_lock()
        .ok()
        .is_some_and(|owner| owner.flows.operation.active())
}

#[cfg(test)]
pub(crate) fn flow_root_present_for_test(ticket: u64) -> bool {
    healthy_lock().ok().is_some_and(|owner| {
        owner
            .flows
            .operation
            .current(ticket)
            .is_some_and(|flow| flow.root.is_some())
    })
}

#[cfg(test)]
pub(crate) fn flow_revoked_material_cleared_for_test(ticket: u64) -> bool {
    healthy_lock().ok().is_some_and(|owner| {
        owner.flows.operation.current(ticket).is_some_and(|flow| {
            flow.root.is_none()
                && flow.challenge_token.is_none()
                && flow.grant.is_none()
                && flow.intent.is_empty()
                && flow.session.is_empty()
        })
    })
}

#[cfg(test)]
pub(crate) fn bump_generation_for_test(ticket: u64) -> bool {
    let Ok(mut owner) = healthy_lock() else {
        return false;
    };
    let Some(flow) = owner.flows.operation.current_mut(ticket) else {
        return false;
    };
    flow.generation = flow.generation.wrapping_add(1);
    true
}

#[cfg(test)]
pub(crate) fn flip_admission_identity_for_test(ticket: u64) -> bool {
    let Ok(mut owner) = healthy_lock() else {
        return false;
    };
    let Some(flow) = owner.flows.operation.current_mut(ticket) else {
        return false;
    };
    let Some(identity) = flow.admission_identity.as_mut() else {
        return false;
    };
    identity[0] ^= 0xff;
    true
}

#[cfg(test)]
pub(crate) fn flow_secrets_cleared_for_test(ticket: u64) -> bool {
    healthy_lock().ok().is_some_and(|owner| {
        owner.flows.operation.current(ticket).is_some_and(|flow| {
            flow.root.is_none()
                && flow.release.token().is_none()
                && flow.challenge_token.is_none()
                && flow.grant.is_none()
                && flow.intent.is_empty()
                && flow.session.is_empty()
        })
    })
}

#[cfg(test)]
mod tests;

mod model;
pub use model::*;

mod transitions;
pub(super) use transitions::*;

mod abi;
pub use abi::*;

mod commit;
pub(crate) use commit::*;

mod probe;
use probe::*;
