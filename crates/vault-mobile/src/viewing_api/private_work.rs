//! Process registry of admitted private native work, sharing the session fault.
//!
//! Native owners register an operation when they admit it and unregister it
//! once its exact cleanup settles. They report uncertain cleanup here
//! as soon as they observe it, and ask here whether a fault is latched. The
//! latch lives in the existing session control inside ViewingOwner: no
//! production entry point clears it, and
//! lock, selection or viewing changes never touch it. Entry points take only
//! the viewing mutex and never call native code while it is held. Poison
//! still reads as a latched fault.

use super::owner;
use crate::native_api::VaultNativeStatus;

/// Native receive-address verification work, ending at its exact cleanup.
/// Camera/callback debt and the hidden presentation root have separate owners.
pub const VAULT_WORK_ADDRESS_SCAN: u32 = 1;
pub const VAULT_WORK_SECRET_REVEAL: u32 = 2;
pub const VAULT_WORK_SIGNING_ROUND: u32 = 3;
pub const VAULT_WORK_UNIFIED_SCAN: u32 = 4;
pub const VAULT_WORK_CREDENTIAL: u32 = 5;
pub const VAULT_WORK_SETUP: u32 = 6;

pub const VAULT_WORK_PHASE_PRIVATE: u32 = 1;
pub const VAULT_WORK_PHASE_RETAINED: u32 = 2;
pub const VAULT_WORK_PHASE_SIGNING_DISPLAY: u32 = 3;
pub const VAULT_WORK_RETIRE_INACTIVE: u32 = 1;
pub const VAULT_WORK_RETIRE_BACKGROUND: u32 = 2;
pub const VAULT_WORK_RETIRE_LOCK: u32 = 3;

#[derive(Debug, PartialEq, Eq)]
struct Work {
    ticket: u64,
    kind: u32,
    phase: u32,
    retirement: u32,
}

/// Fault bit for a cleanup result that names no known work.
pub(super) const UNATTRIBUTED: u32 = 1;
/// Bounds registrations across parent operations and their input/display owners.
const MAX_PENDING: usize = 16;

#[derive(Default)]
pub(super) struct Registry {
    last_ticket: u64,
    pending: Vec<Work>,
    inactive: bool,
}

impl Registry {
    pub(super) fn active(&mut self) {
        self.inactive = false;
        // A native display snapshot is valid for one background epoch only.
        for work in &mut self.pending {
            if work.phase == VAULT_WORK_PHASE_SIGNING_DISPLAY {
                work.phase = VAULT_WORK_PHASE_RETAINED;
            }
        }
    }

    pub(super) fn live(&self, ticket: u64) -> bool {
        self.pending
            .iter()
            .any(|work| work.ticket == ticket && ticket != 0 && work.retirement == 0)
    }

    pub(super) fn live_kind(&self, ticket: u64, kind: u32) -> bool {
        self.pending.iter().any(|work| {
            work.ticket == ticket && ticket != 0 && work.kind == kind && work.retirement == 0
        })
    }

    /// Registered kinds, `1 << kind`, until each exact cleanup settles.
    pub(super) fn kinds(&self) -> u32 {
        self.pending
            .iter()
            .fold(0, |mask, work| mask | (1 << work.kind))
    }

    pub(super) fn tickets(&self) -> Vec<u64> {
        self.pending.iter().map(|work| work.ticket).collect()
    }

    /// Kinds of these exact tickets that still owe their cleanup.
    pub(super) fn kinds_of(&self, tickets: &[u64]) -> u32 {
        self.pending
            .iter()
            .filter(|work| tickets.contains(&work.ticket))
            .fold(0, |mask, work| mask | (1 << work.kind))
    }

    pub(super) fn any_live(&self) -> bool {
        self.pending.iter().any(|work| work.retirement == 0)
    }

    /// Retired work that still owes its exact cleanup.
    pub(super) fn any_retired(&self) -> bool {
        self.pending.iter().any(|work| work.retirement != 0)
    }

    pub(super) fn inactive(&mut self) {
        self.inactive = true;
        for work in &mut self.pending {
            if work.phase == VAULT_WORK_PHASE_PRIVATE && work.retirement == 0 {
                work.retirement = VAULT_WORK_RETIRE_INACTIVE;
            }
        }
    }

    pub(super) fn background(&mut self, keep_display: bool, input_ticket: Option<u64>) {
        self.inactive = true;
        for work in &mut self.pending {
            if work.retirement == 0
                && !(Some(work.ticket) == input_ticket
                    && work.kind == VAULT_WORK_CREDENTIAL
                    && work.phase == VAULT_WORK_PHASE_RETAINED)
                && !(keep_display && work.phase == VAULT_WORK_PHASE_SIGNING_DISPLAY)
            {
                work.retirement = VAULT_WORK_RETIRE_BACKGROUND;
            }
        }
    }

    pub(super) fn retire_all(&mut self, reason: u32) {
        self.retire_all_except(reason, 0);
    }

    /// Retires every other ticket. Empty-store setup admission locks before
    /// its own flow exists and must keep the caller's setup ticket live.
    pub(super) fn retire_all_except(&mut self, reason: u32, preserve: u64) {
        for work in &mut self.pending {
            if work.ticket != preserve && work.retirement == 0 {
                work.retirement = reason;
            }
        }
    }
}

fn kind_bit(kind: u32) -> Option<u32> {
    match kind {
        VAULT_WORK_ADDRESS_SCAN..=VAULT_WORK_SETUP => Some(1 << kind),
        _ => None,
    }
}

/// Registers admitted private work and returns its nonzero ticket, below
/// 2^63 so JNI carries it as a positive long. Returns 0 while any cleanup
/// fault/session fence is latched, while inactive, for an unknown kind, or
/// when the registry is full. A registration is accounting, not custody or
/// wallet-context authorization; callers still need their existing admission.
#[unsafe(no_mangle)]
pub extern "C" fn vault_work_begin(kind: u32) -> u64 {
    crate::ffi_guard(
        || {
            let Some(_) = kind_bit(kind) else {
                return 0;
            };
            if crate::ensure_custody_healthy().is_err() {
                return 0;
            }
            let Ok(mut viewing) = owner().lock() else {
                return 0;
            };
            if viewing.lifecycle.session_control.admission_blocked()
                || viewing.lifecycle.private_work.inactive
            {
                return 0;
            }
            let registry = &mut viewing.lifecycle.private_work;
            let ticket = registry.last_ticket.saturating_add(1);
            if registry.pending.len() >= MAX_PENDING || ticket > i64::MAX as u64 {
                return 0;
            }
            registry.last_ticket = ticket;
            registry.pending.push(Work {
                ticket,
                kind,
                phase: if matches!(
                    kind,
                    VAULT_WORK_SIGNING_ROUND | VAULT_WORK_UNIFIED_SCAN | VAULT_WORK_CREDENTIAL
                ) {
                    VAULT_WORK_PHASE_RETAINED
                } else {
                    VAULT_WORK_PHASE_PRIVATE
                },
                retirement: 0,
            });
            ticket
        },
        || 0,
    )
}

/// Reports an actual owner phase. A retired ticket cannot become live again.
/// Reveal/address work can never opt into transient retention.
#[unsafe(no_mangle)]
pub extern "C" fn vault_work_phase(ticket: u64, phase: u32) -> VaultNativeStatus {
    crate::ffi_guard(
        || {
            if !matches!(
                phase,
                VAULT_WORK_PHASE_PRIVATE
                    | VAULT_WORK_PHASE_RETAINED
                    | VAULT_WORK_PHASE_SIGNING_DISPLAY
            ) {
                return VaultNativeStatus::InvalidInput;
            }
            let Ok(mut viewing) = owner().lock() else {
                return VaultNativeStatus::Internal;
            };
            let inactive = viewing.lifecycle.private_work.inactive;
            let Some(work) = viewing
                .lifecycle
                .private_work
                .pending
                .iter_mut()
                .find(|work| work.ticket == ticket && ticket != 0)
            else {
                return VaultNativeStatus::InvalidHandle;
            };
            if work.retirement != 0 {
                return VaultNativeStatus::ViewingStale;
            }
            if phase == VAULT_WORK_PHASE_RETAINED
                && matches!(
                    work.kind,
                    VAULT_WORK_ADDRESS_SCAN | VAULT_WORK_SECRET_REVEAL
                )
            {
                return VaultNativeStatus::InvalidInput;
            }
            if phase == VAULT_WORK_PHASE_SIGNING_DISPLAY
                && !matches!(
                    work.kind,
                    VAULT_WORK_SIGNING_ROUND | VAULT_WORK_UNIFIED_SCAN
                )
            {
                return VaultNativeStatus::InvalidInput;
            }
            work.phase = phase;
            if inactive && phase == VAULT_WORK_PHASE_PRIVATE {
                work.retirement = VAULT_WORK_RETIRE_INACTIVE;
                return VaultNativeStatus::ViewingStale;
            }
            VaultNativeStatus::Ok
        },
        || crate::VaultNativeStatus::Internal,
    )
}

/// Zero means live. A nonzero reason requires the native owner to perform its
/// exact cleanup outside this mutex, then end this ticket. Unknown/poisoned
/// tickets return UINT32_MAX; querying never claims cleanup has completed.
#[unsafe(no_mangle)]
pub extern "C" fn vault_work_retirement(ticket: u64) -> u32 {
    crate::ffi_guard(
        || {
            // A healthy viewing mutex cannot attest live work if another custody
            // owner is poisoned. Native must conceal and drain that exact work.
            if crate::ensure_custody_healthy().is_err() {
                return u32::MAX;
            }
            owner().lock().map_or(u32::MAX, |viewing| {
                viewing
                    .lifecycle
                    .private_work
                    .pending
                    .iter()
                    .find(|work| work.ticket == ticket && ticket != 0)
                    .map_or(u32::MAX, |work| work.retirement)
            })
        },
        || u32::MAX,
    )
}

/// Unregisters work once its exact cleanup settles. An unknown ticket is an unknown
/// cleanup result and latches a fault.
#[unsafe(no_mangle)]
pub extern "C" fn vault_work_end(ticket: u64) -> VaultNativeStatus {
    crate::ffi_guard(
        || {
            let Ok(mut viewing) = owner().lock() else {
                return VaultNativeStatus::Internal;
            };
            let registry = &mut viewing.lifecycle.private_work;
            let found = registry
                .pending
                .iter()
                .position(|work| ticket != 0 && work.ticket == ticket);
            match found {
                Some(index) => {
                    registry.pending.swap_remove(index);
                    super::extra_word::work_ended(&mut viewing, ticket);
                    super::addition_flow::work_ended(&mut viewing, ticket);
                    super::network::protected_switch::work_ended(&mut viewing, ticket);
                    super::reveal_flow::work_ended(&mut viewing, ticket);
                    viewing.flows.protected.work_ended(ticket);
                    let address_session = super::address_flow::ended(&mut viewing, ticket);
                    let unified_session = super::unified_flow::ended(&mut viewing, ticket);
                    super::camera::drop_registered(&mut viewing, ticket);
                    let settings_ended = viewing.settings.biometric_settings.ticket_ended(ticket);
                    let presentation_identity =
                        viewing.settings.presentation_write.identity_for(ticket);
                    let presentation_session_current =
                        presentation_identity.is_some_and(|identity| {
                            !viewing.lifecycle.session_control.lock_pending()
                                && super::wallet_settings_identity_current(&viewing, &identity)
                        });
                    let presentation_ended = viewing
                        .settings
                        .presentation_write
                        .ticket_ended(ticket, presentation_session_current);
                    let _ = viewing.flows.words.release_owner_gone(ticket);
                    let abandoned = super::setup_flow::work_ended(&mut viewing, ticket);
                    drop(viewing);
                    drop(address_session);
                    drop(unified_session);
                    crate::wallet_api::biometric_settings::release_ended_token(settings_ended);
                    crate::wallet_api::presentation::release_ended_token(presentation_ended);
                    super::operation::parent_work_ended(ticket);
                    super::setup_flow::release_abandoned(ticket, abandoned);
                    VaultNativeStatus::Ok
                }
                None => {
                    viewing.lifecycle.session_control.report_cleanup_fault();
                    VaultNativeStatus::InvalidHandle
                }
            }
        },
        || crate::VaultNativeStatus::Internal,
    )
}

/// Latches uncertain cleanup observed by a native owner. An unknown kind still
/// latches, as an unattributed fault.
#[unsafe(no_mangle)]
pub extern "C" fn vault_work_fault(kind: u32) -> VaultNativeStatus {
    crate::ffi_guard(
        || {
            let Ok(mut viewing) = owner().lock() else {
                return VaultNativeStatus::Internal;
            };
            viewing
                .lifecycle
                .session_control
                .report_work_fault(kind_bit(kind).unwrap_or(UNATTRIBUTED));
            if kind_bit(kind).is_some() {
                VaultNativeStatus::Ok
            } else {
                VaultNativeStatus::InvalidInput
            }
        },
        || crate::VaultNativeStatus::Internal,
    )
}

/// Latched fault bits, `1 << kind` with bit 0 unattributed. Nonzero refuses
/// private work for the rest of the process.
#[unsafe(no_mangle)]
pub extern "C" fn vault_work_faults() -> u32 {
    crate::ffi_guard(
        || {
            if crate::ensure_custody_healthy().is_err() {
                return u32::MAX;
            }
            owner().lock().map_or(u32::MAX, |viewing| {
                viewing.lifecycle.session_control.cleanup_faults()
            })
        },
        || u32::MAX,
    )
}

/// Kinds with registered work, `1 << kind`.
#[unsafe(no_mangle)]
pub extern "C" fn vault_work_pending() -> u32 {
    crate::ffi_guard(
        || {
            owner()
                .lock()
                .map_or(u32::MAX, |viewing| viewing.lifecycle.private_work.kinds())
        },
        || u32::MAX,
    )
}

#[cfg(test)]
pub(crate) fn reset_for_test() {
    let mut viewing = owner()
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    viewing.lifecycle.private_work = Registry::default();
    viewing
        .lifecycle
        .session_control
        .reset_work_faults_for_test();
    drop(viewing);
    owner().clear_poison();
}

#[cfg(test)]
mod tests;
