//! The one admission decision for protected work.
//!
//! Native reports facts only it can see and relays the answer. Session, Auto-lock
//! and registered-work state come from this owner, so no platform repeats them.
//! Both platforms get one order: storage, then inactive, then busy. Admission
//! is a decision, not a grant: `vault_work_begin` and the native storage root
//! still refuse atomically whatever changed since.

use super::private_work::{
    VAULT_WORK_ADDRESS_SCAN, VAULT_WORK_CREDENTIAL, VAULT_WORK_SIGNING_ROUND,
    VAULT_WORK_UNIFIED_SCAN,
};
use super::{ViewingOwner, owner};

/// New exclusive work, including a wallet switch or addition.
pub const VAULT_ADMIT_START: u32 = 1;
/// Public settings and inventory. It takes no storage root.
pub const VAULT_ADMIT_READ: u32 = 2;
/// A user closing the open passphrase-account vault. Background retirement never asks.
pub const VAULT_ADMIT_CLOSE: u32 = 3;
/// The next step of the signing round or scan that already owns the root.
pub const VAULT_ADMIT_RESUME: u32 = 4;
/// Camera use by whichever scan owns it.
pub const VAULT_ADMIT_CAMERA: u32 = 5;
/// A step of work that already holds its root and display, such as a retained
/// signing response. Only the session can refuse it.
pub const VAULT_ADMIT_OWNED: u32 = 6;

pub const VAULT_FACT_FOREGROUND: u32 = 1;
pub const VAULT_FACT_CLEANUP_FAULT: u32 = 2;
/// A storage root or a removal is reserved.
pub const VAULT_FACT_ROOT: u32 = 4;
/// Native work that is starting, running or draining without a registration.
pub const VAULT_FACT_OPERATION: u32 = 8;
/// A preview image or a hidden acknowledgement is still outstanding.
pub const VAULT_FACT_PRESENTATION: u32 = 32;
/// The reserved root belongs to registered work, so a user Lock can join it.
pub const VAULT_FACT_ROOT_REGISTERED: u32 = 64;
/// A removal, storage observation or camera permission request holds custody.
/// No Lock can join it.
pub const VAULT_FACT_EXCLUSIVE: u32 = 128;
/// Credential work that holds no registration.
pub const VAULT_FACT_UNREGISTERED: u32 = 256;
/// The app shows its frame in the foreground without the privacy cover.
pub const VAULT_FACT_UNCOVERED: u32 = 512;
/// The OS reports the device unlocked and its protected data available.
pub const VAULT_FACT_DEVICE_SAFE: u32 = 1024;
/// The answer is for a read that was interrupted after it began.
pub const VAULT_FACT_STALE: u32 = 2048;
/// The unified scan accepts only a receive-address QR.
pub const VAULT_FACT_ADDRESS_ONLY: u32 = 1 << 14;
/// The user deliberately left the current flow.
pub const VAULT_FACT_DELIBERATE: u32 = 1 << 15;
pub(super) const KNOWN_FACTS: u32 =
    ((1 << 12) - 1) | VAULT_FACT_ADDRESS_ONLY | VAULT_FACT_DELIBERATE;

pub(super) fn decide_start(owner: &ViewingOwner, facts: u32) -> u32 {
    decide(owner, VAULT_ADMIT_START, facts)
}

/// A credential child borrows its live setup or signing-round parent's
/// admission instead of asking for a second exclusive start.
pub(super) fn decide_child(owner: &ViewingOwner, facts: u32) -> u32 {
    decide(owner, VAULT_ADMIT_OWNED, facts)
}

pub const VAULT_ADMISSION_OK: u32 = 0;
pub const VAULT_ADMISSION_STORAGE: u32 = 1;
pub const VAULT_ADMISSION_INACTIVE: u32 = 2;
pub const VAULT_ADMISSION_BUSY: u32 = 3;

/// A credential operation registers before its own start handler asks, so it
/// never refuses by itself. One that really began also holds the storage root.
const CREDENTIAL: u32 = 1 << VAULT_WORK_CREDENTIAL;
const ROUND: u32 = 1 << VAULT_WORK_SIGNING_ROUND | 1 << VAULT_WORK_UNIFIED_SCAN;
const SCANS: u32 = ROUND | 1 << VAULT_WORK_ADDRESS_SCAN;

use super::presentation::{SNAPSHOT_PRIVATE_PRESENTATION, SNAPSHOT_RUST_OPERATION_ACTIVE};

pub(super) struct ActivitySummary {
    operation: bool,
    presentation: bool,
    fault: bool,
    registered: u32,
}

impl ActivitySummary {
    pub(super) fn flags(&self) -> u32 {
        let active = self.operation || self.fault;
        let private = active || self.presentation || self.registered != 0;
        (u32::from(active) * SNAPSHOT_RUST_OPERATION_ACTIVE)
            | (u32::from(private) * SNAPSHOT_PRIVATE_PRESENTATION)
    }
}

impl ViewingOwner {
    pub(super) fn activity_summary(&self) -> ActivitySummary {
        self.activity_except(0)
    }

    fn activity_except(&self, credential_ticket: u64) -> ActivitySummary {
        // A registered ticket alone may be the caller's own START or camera
        // resume. Keep registration separate until the purpose is known.
        ActivitySummary {
            operation: self.flows.operation.busy()
                || self.flows.protected.slot_busy_except(credential_ticket)
                || self.settings.biometric_settings.active()
                || self.settings.presentation_write.active()
                || self.flows.setup.busy()
                || self.flows.passphrase_account.active()
                || self.flows.addition.active()
                || self.flows.words.view().is_some()
                || self.selection.wallet_transition,
            // An ended settings ticket can drain its own late grant while a
            // successor runs. Keep the presentation private during that drain.
            presentation: self.settings.biometric_settings.busy()
                || self.settings.presentation_write.busy()
                || self.scans.camera.occupied()
                || self.scans.camera_permission.busy()
                || self.scans.address_flows.occupied()
                || self.scans.unified_flows.occupied()
                || self.scans.round.worker_count() != 0,
            registered: self.lifecycle.private_work.kinds(),
            fault: self.lifecycle.session_control.cleanup_faulted(),
        }
    }
}

/// Snapshot both observations atomically. An unavailable owner blocks disclosure.
#[unsafe(no_mangle)]
pub extern "C" fn vault_activity_flags() -> u32 {
    const DENY: u32 = SNAPSHOT_RUST_OPERATION_ACTIVE | SNAPSHOT_PRIVATE_PRESENTATION;
    crate::ffi_guard(
        || super::healthy_lock().map_or(DENY, |owner| owner.activity_summary().flags()),
        || DENY,
    )
}

pub(super) fn decide(owner: &ViewingOwner, purpose: u32, facts: u32) -> u32 {
    decide_except(owner, purpose, facts, 0)
}

/// Only the protected ticket's own credential may share that slot. Keep
/// every other START gate, including native facts and registered work.
pub(super) fn credential_start(owner: &ViewingOwner, facts: u32, ticket: u64) -> u32 {
    decide_except(owner, VAULT_ADMIT_START, facts, ticket)
}

fn decide_except(owner: &ViewingOwner, purpose: u32, facts: u32, ticket: u64) -> u32 {
    use {
        VAULT_FACT_OPERATION as OPERATION, VAULT_FACT_PRESENTATION as PRESENTATION,
        VAULT_FACT_ROOT as ROOT,
    };
    // Facts that refuse this purpose, and registered kinds that do not.
    let (blocking, allowed) = match purpose {
        VAULT_ADMIT_START => (ROOT | OPERATION | PRESENTATION, 0),
        VAULT_ADMIT_READ => (OPERATION | PRESENTATION, 0),
        VAULT_ADMIT_CLOSE => (ROOT, 0),
        VAULT_ADMIT_RESUME => (OPERATION, ROUND),
        VAULT_ADMIT_CAMERA => (OPERATION, SCANS),
        VAULT_ADMIT_OWNED => (0, u32::MAX),
        _ => return VAULT_ADMISSION_STORAGE,
    };
    let activity = owner.activity_except(ticket);
    let session = &owner.lifecycle.session_control;
    if facts & VAULT_FACT_CLEANUP_FAULT != 0 || activity.fault {
        VAULT_ADMISSION_STORAGE
    } else if facts & VAULT_FACT_FOREGROUND == 0
        || facts & VAULT_FACT_STALE != 0
        || !owner.lifecycle.auto_lock.admitted()
    {
        VAULT_ADMISSION_INACTIVE
    } else if session.admission_blocked()
        || owner.selection.wallet_transition
        || owner.scans.camera_permission.busy()
        || facts & blocking != 0
        || (activity.operation && blocking & OPERATION != 0)
        || activity.registered & !(CREDENTIAL | allowed) != 0
    {
        VAULT_ADMISSION_BUSY
    } else {
        VAULT_ADMISSION_OK
    }
}

/// Whether nothing owns the native session, so it may be reset. The foreground
/// is the caller's question, because leaving it resets too.
pub(super) fn session_is_idle(owner: &ViewingOwner, facts: u32) -> bool {
    decide(owner, VAULT_ADMIT_START, facts | VAULT_FACT_FOREGROUND) == VAULT_ADMISSION_OK
}

/// Decides whether native may begin `purpose` now. Unknown input and an
/// unhealthy custody owner read as a storage fault.
#[unsafe(no_mangle)]
pub extern "C" fn vault_admission(purpose: u32, facts: u32) -> u32 {
    crate::ffi_guard(
        || {
            if facts & !KNOWN_FACTS != 0 || crate::ensure_custody_healthy().is_err() {
                return VAULT_ADMISSION_STORAGE;
            }
            owner().lock().map_or(VAULT_ADMISSION_STORAGE, |owner| {
                decide(&owner, purpose, facts)
            })
        },
        || VAULT_ADMISSION_STORAGE,
    )
}

/// The native operation began its own cleanup.
pub const VAULT_RETAIN_CLOSING: u32 = 1;
/// Its storage root closed, faulted or was replaced.
pub const VAULT_RETAIN_ROOT_LOST: u32 = 2;

/// One while a registered signing round or scan may keep its display and
/// continue: registered, not retired, no cleanup fault and no native fact
/// against it. Native identifies the object; this decides its eligibility.
#[unsafe(no_mangle)]
pub extern "C" fn vault_work_retained(ticket: u64, facts: u32) -> u32 {
    crate::ffi_guard(
        || {
            if facts != 0 || crate::ensure_custody_healthy().is_err() {
                return 0;
            }
            owner().lock().map_or(0, |owner| {
                u32::from(
                    !owner.lifecycle.session_control.cleanup_faulted()
                        && owner.lifecycle.private_work.live(ticket),
                )
            })
        },
        || 0,
    )
}

/// The id names the account display that is current now.
pub const VAULT_QR_ACCOUNT: u32 = 1;
/// The id names the published signing response.
pub const VAULT_QR_RESPONSE: u32 = 2;
/// Flutter asked for full brightness.
pub const VAULT_QR_BOOST: u32 = 4;
/// Another id already holds the one QR display.
pub const VAULT_QR_HELD: u32 = 8;
pub const VAULT_QR_SHOW: u32 = 1;
pub const VAULT_QR_BRIGHT: u32 = 2;

/// Whether an id may hold the QR display, and whether it may raise brightness.
/// Only a signing response is scanned across the room, so an account QR never
/// brightens the screen. Unknown facts show nothing.
#[unsafe(no_mangle)]
pub extern "C" fn vault_qr_display(facts: u32) -> u32 {
    crate::ffi_guard(
        || {
            let has = |fact| facts & fact != 0;
            let known = VAULT_QR_ACCOUNT | VAULT_QR_RESPONSE | VAULT_QR_BOOST | VAULT_QR_HELD;
            if has(!known) || has(VAULT_QR_HELD) || !has(VAULT_QR_ACCOUNT | VAULT_QR_RESPONSE) {
                0
            } else if has(VAULT_QR_BOOST) && !has(VAULT_QR_ACCOUNT) {
                VAULT_QR_SHOW | VAULT_QR_BRIGHT
            } else {
                VAULT_QR_SHOW
            }
        },
        || 0,
    )
}

#[cfg(test)]
mod tests;
