//! One unified scan: classification, selection and retirement.
//!
//! Native reports what its camera, capture and selected owner did and runs the
//! effects this returns. Rust keeps the one phase, the bounded candidate
//! bytes, the guidance, the selected mailbox and what a close still waits for.
//! The flow is named by the unified-scan work ticket native already registered.

use super::{admission::*, lifecycle::*, private_work::*, *};
use crate::{address_api, native_api, unified_scan_api};
use vizor_vault_core::address_check::MAX_SCANNED_ADDRESS_BYTES;

pub const LIFECYCLE_UNIFIED_SCAN_START: u32 = 47;
/// The request candidate's source capture was fenced and drained.
pub const LIFECYCLE_UNIFIED_CAMERA_QUIET: u32 = 48;
/// The address candidate's capture closed and drained.
pub const LIFECYCLE_UNIFIED_CAMERA_CLOSED: u32 = 49;
/// Native bound the selected capture, owner and alias for the adopted kind.
pub const LIFECYCLE_UNIFIED_SELECTED: u32 = 50;
/// A native effect or selected handoff could not complete.
pub const LIFECYCLE_UNIFIED_WORK_FAILED: u32 = 51;
/// Dart acknowledged the selected scan after the native alias CAS.
pub const LIFECYCLE_UNIFIED_SELECTION_SEEN: u32 = 52;
/// Dart cancelled the scan, or native interrupted or retired it.
pub const LIFECYCLE_UNIFIED_CANCEL: u32 = 53;
/// Dart confirmed the closed scan is hidden.
pub const LIFECYCLE_UNIFIED_CANCELLED_HIDDEN: u32 = 54;
/// The selected presentation or cleanup no longer holds the mailbox.
pub const LIFECYCLE_UNIFIED_SELECTED_RETIRED: u32 = 55;
/// Native confirmed the retire effect completed, with the cleanup-fault fact.
pub const LIFECYCLE_UNIFIED_EFFECTS_DONE: u32 = 56;

/// Protect the scene from the failed or forced close.
pub const LIFECYCLE_EFFECT_UNIFIED_COVER: u32 = 1 << 25;
/// Revoke, cancel any selected owner, clear the alias and release wake, then
/// report `UNIFIED_EFFECTS_DONE`.
pub const LIFECYCLE_EFFECT_UNIFIED_RETIRE: u32 = 1 << 26;
/// Read the unified snapshot and publish its event, change or hint.
pub const SCAN_SIGNAL_UNIFIED_CHANGED: u32 = 1 << 27;

pub const UNIFIED_PHASE_NONE: u32 = 0;
pub const UNIFIED_PHASE_SCANNING: u32 = 1;
/// A candidate was accepted and its capture is closing or fencing.
pub const UNIFIED_PHASE_STOPPING: u32 = 2;
/// The capture stopped; the candidate event may be published and adopted.
pub const UNIFIED_PHASE_CANDIDATE: u32 = 3;
/// The adoption data call transferred the neutral owner; native binds it.
pub const UNIFIED_PHASE_TRANSFERRING: u32 = 4;
/// The selected session exists; native waits for Dart's selection ACK.
pub const UNIFIED_PHASE_HANDOFF: u32 = 5;
/// Dart acknowledged the selection; the selected owner carries the work.
pub const UNIFIED_PHASE_PASSIVE: u32 = 6;
/// Native owes the retire effect, selected cleanup or capture closure.
pub const UNIFIED_PHASE_CLOSING: u32 = 7;
/// Native confirmed cleanup; only the hidden acknowledgement is missing.
pub const UNIFIED_PHASE_DRAINED: u32 = 8;
/// The hidden acknowledgement confirmed; the root may close.
pub const UNIFIED_PHASE_CLOSED: u32 = 9;

pub const UNIFIED_KIND_NONE: u32 = 0;
pub const UNIFIED_KIND_ADDRESS: u32 = 1;
pub const UNIFIED_KIND_REQUEST: u32 = 2;

/// Stable local causes that have no native status number.
pub const FLOW_CODE_NONE: u32 = 0;
pub const FLOW_CODE_UNSUPPORTED_QR: u32 = 1;
pub const FLOW_CODE_PAYMENT_LINK: u32 = 2;
pub const FLOW_CODE_ADDRESS_MALFORMED: u32 = 3;
pub const FLOW_CODE_ADDRESS_TOO_LONG: u32 = 4;
pub const FLOW_CODE_ADDRESS_TOO_LONG_WRONG_NETWORK: u32 = 5;
pub const FLOW_CODE_ADDRESS_TOO_LONG_UNAVAILABLE_NETWORK: u32 = 6;
pub const FLOW_CODE_INACTIVE: u32 = 7;
pub const FLOW_CODE_BUSY: u32 = 8;
pub const FLOW_CODE_CANCELLED: u32 = 9;
pub const FLOW_CODE_EXPIRED: u32 = 10;
pub const FLOW_CODE_DENIED: u32 = 11;
pub const FLOW_CODE_UNAVAILABLE: u32 = 12;
pub const FLOW_CODE_CAMERA_PERMISSION: u32 = 13;
pub const FLOW_CODE_STORAGE: u32 = 14;
pub const FLOW_CODE_NATIVE: u32 = 15;
pub const FLOW_CODE_SCAN_PURPOSE_REQUEST_NOT_ALLOWED: u32 = 16;
pub const FLOW_CODE_CONTEXT_CHANGED: u32 = 17;

pub const FLOW_FLAG_CONSUMED: u32 = 1;
pub const FLOW_FLAG_RETAINED: u32 = 2;
pub const FLOW_FLAG_REPLACEMENT: u32 = 4;
pub const FLOW_FLAG_REPLAY: u32 = 8;
pub const FLOW_FLAG_MAILBOX_SCANNING: u32 = 1 << 4;
pub const FLOW_FLAG_MAILBOX_READY: u32 = 1 << 5;
pub const FLOW_FLAG_MAILBOX_ERROR: u32 = 1 << 6;
pub const FLOW_FLAG_MAILBOX_REVOKED: u32 = 1 << 7;
pub const FLOW_FLAG_MAILBOX_RETIRED: u32 = 1 << 8;
pub const FLOW_FLAG_MAILBOX_FAULT: u32 = 1 << 9;

pub const FLOW_CONSUME_CONSUMED: u32 = 1;
pub const FLOW_CONSUME_CHANGED: u32 = 2;
pub const FLOW_CONSUME_BUSY: u32 = 3;
pub const FLOW_CONSUME_ABSENT: u32 = 4;

/// Unknown code or network name from the flat C string helpers.
pub const FLOW_NAME_UNKNOWN: u32 = u32::MAX;

fn flow_code_name(code: u32) -> &'static std::ffi::CStr {
    match code {
        FLOW_CODE_UNSUPPORTED_QR => c"unsupported_qr",
        FLOW_CODE_PAYMENT_LINK => c"payment_link",
        FLOW_CODE_ADDRESS_MALFORMED => c"address_malformed",
        FLOW_CODE_ADDRESS_TOO_LONG => c"address_too_long",
        FLOW_CODE_ADDRESS_TOO_LONG_WRONG_NETWORK => c"address_too_long_wrong_network",
        FLOW_CODE_ADDRESS_TOO_LONG_UNAVAILABLE_NETWORK => c"address_too_long_unavailable_network",
        FLOW_CODE_INACTIVE => c"inactive",
        FLOW_CODE_BUSY => c"busy",
        FLOW_CODE_CANCELLED => c"cancelled",
        FLOW_CODE_EXPIRED => c"expired",
        FLOW_CODE_DENIED => c"denied",
        FLOW_CODE_UNAVAILABLE => c"unavailable",
        FLOW_CODE_CAMERA_PERMISSION => c"camera_permission",
        FLOW_CODE_STORAGE => c"storage",
        FLOW_CODE_NATIVE => c"native",
        FLOW_CODE_SCAN_PURPOSE_REQUEST_NOT_ALLOWED => c"scan_purpose_request_not_allowed",
        FLOW_CODE_CONTEXT_CHANGED => c"context_changed",
        _ => c"native",
    }
}

fn flow_code_for_name(name: &str) -> Option<u32> {
    Some(match name {
        "unsupported_qr" => FLOW_CODE_UNSUPPORTED_QR,
        "payment_link" => FLOW_CODE_PAYMENT_LINK,
        "address_malformed" => FLOW_CODE_ADDRESS_MALFORMED,
        "address_too_long" => FLOW_CODE_ADDRESS_TOO_LONG,
        "address_too_long_wrong_network" => FLOW_CODE_ADDRESS_TOO_LONG_WRONG_NETWORK,
        "address_too_long_unavailable_network" => FLOW_CODE_ADDRESS_TOO_LONG_UNAVAILABLE_NETWORK,
        "inactive" => FLOW_CODE_INACTIVE,
        "busy" => FLOW_CODE_BUSY,
        "cancelled" => FLOW_CODE_CANCELLED,
        "expired" => FLOW_CODE_EXPIRED,
        "denied" => FLOW_CODE_DENIED,
        "unavailable" => FLOW_CODE_UNAVAILABLE,
        "camera_permission" => FLOW_CODE_CAMERA_PERMISSION,
        "storage" => FLOW_CODE_STORAGE,
        "native" => FLOW_CODE_NATIVE,
        "scan_purpose_request_not_allowed" => FLOW_CODE_SCAN_PURPOSE_REQUEST_NOT_ALLOWED,
        "context_changed" => FLOW_CODE_CONTEXT_CHANGED,
        _ => return None,
    })
}

pub(crate) fn flow_code_name_text(code: u32) -> &'static str {
    flow_code_name(code).to_str().unwrap_or("native")
}

/// Flow code for a flat UTF-8 name, or `FLOW_NAME_UNKNOWN`.
///
/// # Safety
/// `bytes` must remain readable for `len` bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_flow_code_named(bytes: *const u8, len: usize) -> u32 {
    crate::ffi_guard(
        || {
            if len > 64 || (len != 0 && bytes.is_null()) {
                return FLOW_NAME_UNKNOWN;
            }
            // SAFETY: The caller keeps the bounded region readable for this call.
            let input = if len == 0 {
                &[][..]
            } else {
                unsafe { std::slice::from_raw_parts(bytes, len) }
            };
            let Ok(name) = std::str::from_utf8(input) else {
                return FLOW_NAME_UNKNOWN;
            };
            flow_code_for_name(name).unwrap_or(FLOW_NAME_UNKNOWN)
        },
        || FLOW_NAME_UNKNOWN,
    )
}

fn unified_refusal_status(status: u32) -> bool {
    matches!(
        status,
        1 | 3
            | 8
            | 11
            | 13
            | 19
            | 20
            | 21
            | 22
            | 23
            | 26
            | 27
            | 28
            | 29
            | 30
            | 31
            | 35
            | 36
            | 37
            | 38
    )
}

fn unified_refusal_status_for_name(name: &str) -> u32 {
    for status in [
        VaultNativeStatus::InvalidInput,
        VaultNativeStatus::BindingMismatch,
        VaultNativeStatus::SigningFailed,
        VaultNativeStatus::NetworkMismatch,
        VaultNativeStatus::ResourceLimit,
        VaultNativeStatus::UnsupportedSapling,
        VaultNativeStatus::ConsensusBranchExpiry,
        VaultNativeStatus::OneTimeAddressVerificationDisabled,
        VaultNativeStatus::UnsupportedRequest,
        VaultNativeStatus::UnsupportedVersion,
        VaultNativeStatus::RoundContinuationUnavailable,
        VaultNativeStatus::ExternalSaplingRecipient,
        VaultNativeStatus::OrchardInflow,
        VaultNativeStatus::SaplingNewFunds,
        VaultNativeStatus::MixedPurpose,
        VaultNativeStatus::ExpiryOutOfRange,
        VaultNativeStatus::UnreviewableMemo,
        VaultNativeStatus::MainnetBlockedPendingAudit,
        VaultNativeStatus::HybridNotSupported,
        VaultNativeStatus::FeeExceedsMinimum,
    ] {
        if status.refusal_name() == Some(name) {
            return status as u32;
        }
    }
    0
}

unsafe fn bounded_utf8<'a>(bytes: *const u8, len: usize, max: usize) -> Option<&'a str> {
    if len > max || (len != 0 && bytes.is_null()) {
        return None;
    }
    // SAFETY: The caller keeps the bounded region readable for this call.
    let input = if len == 0 {
        &[][..]
    } else {
        unsafe { std::slice::from_raw_parts(bytes, len) }
    };
    std::str::from_utf8(input).ok()
}

/// Updates the selected request mailbox through `vault_unified_report`.
pub const FLOW_REPORT_PROGRESS: u32 = 1;
pub const FLOW_REPORT_READY: u32 = 2;
pub const FLOW_REPORT_FAILURE: u32 = 3;
pub const FLOW_REPORT_REVOKED: u32 = 4;
/// Reports a native-side failure that closes the unified flow `value` code,
/// with `extra` as the optional native refusal status.
pub const FLOW_REPORT_FLOW_FAILURE: u32 = 6;

const MAX_FRAGMENT_BYTES: usize = crate::MAX_ADDRESS_SCAN_INPUT_BYTES;

#[derive(Default)]
struct Mailbox {
    revision: u32,
    phase: u32,
    consumed: bool,
    unique: u32,
    expected: u32,
    failure_code: u32,
    native_status: u32,
    retired: bool,
    contract_fault: bool,
}

impl Mailbox {
    fn new(unique: u32, expected: u32) -> Self {
        Self {
            revision: 1,
            phase: FLOW_FLAG_MAILBOX_SCANNING,
            consumed: false,
            unique,
            expected,
            failure_code: 0,
            native_status: 0,
            retired: false,
            contract_fault: false,
        }
    }

    fn advance(&mut self) -> bool {
        if self.revision == u32::MAX {
            self.contract_fault = true;
            return false;
        }
        self.revision += 1;
        self.consumed = false;
        true
    }

    fn progress(&mut self, unique: u32, expected: u32) -> bool {
        if self.retired || self.contract_fault {
            return false;
        }
        if expected != self.expected || unique < self.unique {
            self.contract_fault = true;
            return false;
        }
        if self.phase != FLOW_FLAG_MAILBOX_SCANNING {
            return false;
        }
        if unique == self.unique {
            return true;
        }
        if !self.advance() {
            return false;
        }
        self.unique = unique;
        true
    }

    fn ready(&mut self, unique: u32, expected: u32) -> bool {
        if self.retired || self.contract_fault {
            return false;
        }
        if expected != self.expected || unique < self.unique {
            self.contract_fault = true;
            return false;
        }
        if self.phase == FLOW_FLAG_MAILBOX_READY && self.unique == unique {
            return true;
        }
        if matches!(
            self.phase,
            FLOW_FLAG_MAILBOX_ERROR | FLOW_FLAG_MAILBOX_REVOKED
        ) {
            return false;
        }
        if self.phase != FLOW_FLAG_MAILBOX_SCANNING {
            self.contract_fault = true;
            return false;
        }
        if !self.advance() {
            return false;
        }
        self.unique = unique;
        self.phase = FLOW_FLAG_MAILBOX_READY;
        true
    }

    fn failure(&mut self, phase: u32, code: u32, native_status: u32) -> bool {
        if self.retired || self.contract_fault {
            return false;
        }
        if self.phase == FLOW_FLAG_MAILBOX_ERROR || self.phase == FLOW_FLAG_MAILBOX_REVOKED {
            return false;
        }
        if self.phase == FLOW_FLAG_MAILBOX_READY && self.consumed {
            return false;
        }
        if !self.advance() {
            return false;
        }
        self.phase = phase;
        self.failure_code = code;
        self.native_status = native_status;
        true
    }

    fn live(&self) -> bool {
        !self.retired
            && !self.contract_fault
            && matches!(
                self.phase,
                FLOW_FLAG_MAILBOX_SCANNING | FLOW_FLAG_MAILBOX_READY
            )
    }

    fn flags(&self) -> u32 {
        let mut flags = self.phase;
        if self.consumed {
            flags |= FLOW_FLAG_CONSUMED;
        }
        if self.retired {
            flags |= FLOW_FLAG_MAILBOX_RETIRED;
        }
        if self.contract_fault {
            flags |= FLOW_FLAG_MAILBOX_FAULT;
        }
        flags
    }
}

struct UnifiedFlow {
    ticket: u64,
    address_only: bool,
    phase: u32,
    kind: u32,
    guidance: u32,
    detected_network: u32,
    refusal: u32,
    failure_code: u32,
    failure_native: u32,
    candidate: Option<Zeroizing<Vec<u8>>>,
    selected_transfer: bool,
    selected_ready: bool,
    selected_initial_unique: u32,
    selected_initial_expected: u32,
    capture_closed: bool,
    adopt_failure: Option<VaultNativeStatus>,
    adopt_pending_cancel: Option<u32>,
    mailbox: Option<Mailbox>,
    effects_done: bool,
    hidden: bool,
    closed_by_user: bool,
    covered: bool,
    selected_retired: bool,
    notice_guidance: Option<(u32, u32)>,
    notice_candidate: bool,
    notice_error: bool,
    hinted_revision: u32,
}

impl UnifiedFlow {
    fn new(ticket: u64, address_only: bool) -> Self {
        Self {
            ticket,
            address_only,
            phase: UNIFIED_PHASE_SCANNING,
            kind: UNIFIED_KIND_NONE,
            guidance: FLOW_CODE_NONE,
            detected_network: 0,
            refusal: 0,
            failure_code: FLOW_CODE_NONE,
            failure_native: 0,
            candidate: None,
            selected_transfer: false,
            selected_ready: false,
            selected_initial_unique: 0,
            selected_initial_expected: 0,
            capture_closed: false,
            adopt_failure: None,
            adopt_pending_cancel: None,
            mailbox: None,
            effects_done: false,
            hidden: false,
            closed_by_user: false,
            covered: false,
            selected_retired: false,
            notice_guidance: None,
            notice_candidate: false,
            notice_error: false,
            hinted_revision: 0,
        }
    }

    fn open(&self) -> bool {
        self.phase < UNIFIED_PHASE_CLOSING
    }

    fn snapshot(&self) -> VaultFlowSnapshot {
        let mut flags = 0;
        let closing = matches!(self.phase, UNIFIED_PHASE_CLOSING..=UNIFIED_PHASE_CLOSED);
        let (revision, unique, expected, guidance, refusal, detected) = match &self.mailbox {
            Some(mailbox) => {
                flags |= mailbox.flags();
                (
                    mailbox.revision,
                    mailbox.unique,
                    mailbox.expected,
                    if closing && self.failure_code != FLOW_CODE_NONE {
                        self.failure_code
                    } else if mailbox.failure_code != FLOW_CODE_NONE {
                        mailbox.failure_code
                    } else if closing {
                        FLOW_CODE_NONE
                    } else {
                        self.guidance
                    },
                    if closing && self.refusal != 0 {
                        self.refusal
                    } else {
                        mailbox.native_status
                    },
                    if closing { 0 } else { self.detected_network },
                )
            }
            None => (
                0,
                0,
                0,
                if closing {
                    self.failure_code
                } else {
                    self.guidance
                },
                if closing { self.refusal } else { 0 },
                if closing { 0 } else { self.detected_network },
            ),
        };
        VaultFlowSnapshot {
            status: 0,
            kind: self.kind,
            phase: self.phase,
            revision,
            unique_fragments: unique,
            expected_fragments: expected,
            guidance,
            detected_network: detected,
            refusal,
            flags,
        }
    }
}

#[derive(Default)]
pub(crate) struct UnifiedFlows {
    current: Option<UnifiedFlow>,
    resend: bool,
}

impl UnifiedFlows {
    pub(super) fn occupied(&self) -> bool {
        self.current.is_some()
    }

    fn exact(&mut self, ticket: u64) -> Option<&mut UnifiedFlow> {
        self.current.as_mut().filter(|flow| flow.ticket == ticket)
    }

    fn exact_ref(&self, ticket: u64) -> Option<&UnifiedFlow> {
        self.current.as_ref().filter(|flow| flow.ticket == ticket)
    }

    pub(super) fn snapshot(&self, ticket: u64) -> Option<VaultFlowSnapshot> {
        self.exact_ref(ticket).map(UnifiedFlow::snapshot)
    }
}

pub(crate) fn owns_ticket(owner: &ViewingOwner, ticket: u64) -> bool {
    owner.scans.unified_flows.exact_ref(ticket).is_some()
}

/// Whether this exact unified-scan ticket handed its request candidate to the
/// live signing round and has not started closing.
pub(crate) fn owns_adopted_request_round(owner: &ViewingOwner, ticket: u64) -> bool {
    owner
        .scans
        .unified_flows
        .exact_ref(ticket)
        .is_some_and(|flow| {
            flow.selected_transfer
                && flow.kind == UNIFIED_KIND_REQUEST
                && flow.phase < UNIFIED_PHASE_CLOSING
        })
}

fn release_neutral(ticket: u64) -> bool {
    let Ok(mut session) = OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
    else {
        return false;
    };
    unified_scan_api::cancel_ticket_transfer_locked(&mut session, ticket)
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum CloseReason {
    Cancelled,
    Refused,
    Protect,
}

fn faults(refusal: VaultNativeStatus) -> bool {
    !unified_refusal_status(refusal as u32)
        && !matches!(
            refusal,
            VaultNativeStatus::Ok
                | VaultNativeStatus::InvalidHandle
                | VaultNativeStatus::Pending
                | VaultNativeStatus::Expired
                | VaultNativeStatus::Unavailable
                | VaultNativeStatus::ViewingUnavailable
                | VaultNativeStatus::ViewingStale
        )
}

/// Closes an open flow at once. The caller drops the returned candidate after
/// the locks. Nothing waits for native: the retire effect runs the cleanup.
fn close_flow(
    owner: &mut ViewingOwner,
    refusal: VaultNativeStatus,
    reason: CloseReason,
    failure_code: u32,
) -> u32 {
    let ticket = match owner.scans.unified_flows.current.as_ref() {
        Some(flow) if flow.open() => flow.ticket,
        _ => return 0,
    };
    let fault = faults(refusal) || owner.lifecycle.session_control.cleanup_faulted();
    let (refusal, failure_code) = if fault {
        (VaultNativeStatus::Internal, FLOW_CODE_STORAGE)
    } else {
        (refusal, failure_code)
    };
    let covered = {
        let flow = owner
            .scans
            .unified_flows
            .current
            .as_mut()
            .expect("validated unified flow");
        let _ = flow.candidate.take();
        flow.phase = UNIFIED_PHASE_CLOSING;
        flow.refusal = refusal as u32;
        flow.failure_native = refusal as u32;
        flow.failure_code = failure_code;
        flow.closed_by_user = reason == CloseReason::Cancelled && !fault;
        flow.adopt_pending_cancel = None;
        flow.covered = reason == CloseReason::Protect || fault;
        if fault && let Some(mailbox) = flow.mailbox.as_mut() {
            let _ = mailbox.failure(
                FLOW_FLAG_MAILBOX_ERROR,
                FLOW_CODE_STORAGE,
                VaultNativeStatus::Internal as u32,
            );
        }
        flow.covered
    };
    if fault {
        owner
            .lifecycle
            .session_control
            .report_work_fault(1 << VAULT_WORK_UNIFIED_SCAN);
    }
    let mut effects = LIFECYCLE_EFFECT_UNIFIED_RETIRE | SCAN_SIGNAL_UNIFIED_CHANGED;
    if covered {
        effects |= LIFECYCLE_EFFECT_UNIFIED_COVER;
    }
    release_neutral(ticket);
    if let Some(epoch) = super::camera::epoch(owner, ticket) {
        super::camera::close_owned(owner, ticket, epoch, refusal);
    }
    effects
}

fn interruption(owner: &ViewingOwner, ticket: u64, facts: u32) -> Option<VaultNativeStatus> {
    if owner.lifecycle.session_control.cleanup_faulted() || facts & VAULT_FACT_CLEANUP_FAULT != 0 {
        Some(VaultNativeStatus::Internal)
    } else if !owner.lifecycle.private_work.live(ticket) || facts & VAULT_FACT_FOREGROUND == 0 {
        Some(VaultNativeStatus::Ok)
    } else {
        None
    }
}

fn start(owner: &mut ViewingOwner, facts: u32, ticket: u64) -> Result<(), VaultNativeStatus> {
    match interruption(owner, ticket, facts) {
        Some(VaultNativeStatus::Ok) => return Err(VaultNativeStatus::ViewingStale),
        Some(status) => return Err(status),
        None => {}
    }
    if owner.scans.unified_flows.current.is_some()
        || !owner.lifecycle.private_work.live(ticket)
        || owner.lifecycle.private_work.kinds_of(&[ticket]) != 1 << VAULT_WORK_UNIFIED_SCAN
    {
        return Err(VaultNativeStatus::Pending);
    }
    super::camera::register(owner, ticket, super::camera::VAULT_CAMERA_PURPOSE_UNIFIED)?;
    if let Err(status) = unified_scan_api::begin_neutral_locked(owner, ticket) {
        if let Some(epoch) = super::camera::epoch(owner, ticket) {
            super::camera::close_owned(owner, ticket, epoch, VaultNativeStatus::Ok);
        }
        return Err(status);
    }
    owner.scans.unified_flows.current = Some(UnifiedFlow::new(
        ticket,
        facts & VAULT_FACT_ADDRESS_ONLY != 0,
    ));
    Ok(())
}

/// One unified flow event. A stale or foreign ticket changes nothing.
pub(crate) fn event_locked(
    owner: Option<&mut ViewingOwner>,
    event: u32,
    now_ms: u64,
    facts: u32,
    ticket: u64,
) -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult::new(0, 0);
    let Some(owner) = owner else {
        result.status = VaultNativeStatus::Internal;
        result.merge_scan(SCAN_SIGNAL_UNIFIED_CHANGED);
        if event != LIFECYCLE_UNIFIED_EFFECTS_DONE {
            result.merge_scan(LIFECYCLE_EFFECT_UNIFIED_COVER | LIFECYCLE_EFFECT_UNIFIED_RETIRE);
        }
        return result;
    };
    if event == LIFECYCLE_UNIFIED_SCAN_START {
        match start(owner, facts, ticket) {
            Ok(()) => {}
            Err(status) => result.status = status,
        }
        return result;
    }
    let has_fault =
        facts & VAULT_FACT_CLEANUP_FAULT != 0 || owner.lifecycle.session_control.cleanup_faulted();
    // A cleanup fault may first arrive with a late camera event, effects ACK
    // or hidden ACK. Escalate only the matching close, then process the ACK.
    if has_fault
        && owner
            .scans
            .unified_flows
            .exact_ref(ticket)
            .is_some_and(|flow| !flow.open())
    {
        result.merge_scan(fault_close(owner, ticket));
    }
    if event == LIFECYCLE_UNIFIED_EFFECTS_DONE {
        let commands = effects_done(owner, ticket, &mut result);
        result.merge_scan(commands);
        if has_fault && owner.scans.unified_flows.exact_ref(ticket).is_some() {
            result.merge_scan(fault_close(owner, ticket));
        }
        return result;
    }
    if event == LIFECYCLE_UNIFIED_SELECTION_SEEN {
        let commands = selection_seen(owner, facts, ticket, &mut result);
        result.merge_scan(commands);
        return result;
    }
    if event == LIFECYCLE_UNIFIED_CANCELLED_HIDDEN {
        let commands = cancelled_hidden(owner, facts, ticket, &mut result);
        result.merge_scan(commands);
        return result;
    }
    if event == LIFECYCLE_UNIFIED_SELECTED_RETIRED {
        if has_fault && owner.scans.unified_flows.exact_ref(ticket).is_some() {
            result.merge_scan(fault_close(owner, ticket));
        }
        let status = selected_retired(owner, facts, ticket);
        result.status = status;
        return result;
    }
    step(owner, event, now_ms, facts, ticket, &mut result);
    if has_fault && owner.scans.unified_flows.exact_ref(ticket).is_some() {
        result.merge_scan(fault_close(owner, ticket));
    }
    result
}

#[cfg(test)]
pub(super) fn event(event: u32, now_ms: u64, facts: u32, arg: u64) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();

    let mut owner = healthy_lock().ok();
    event_locked(owner.as_deref_mut(), event, now_ms, facts, arg)
}

fn step(
    owner: &mut ViewingOwner,
    event: u32,
    _now_ms: u64,
    facts: u32,
    ticket: u64,
    result: &mut VaultLifecycleResult,
) {
    let fault = facts & VAULT_FACT_CLEANUP_FAULT != 0;
    // A fenced or closed capture keeps its accepted candidate through transient
    // inactivity; only a real cleanup fault or lost ticket ends the flow.
    let camera_refusal = if fault || owner.lifecycle.session_control.cleanup_faulted() {
        Some(VaultNativeStatus::Internal)
    } else if !owner.lifecycle.private_work.live(ticket) {
        Some(VaultNativeStatus::ViewingStale)
    } else {
        None
    };
    let safe_foreground = camera_refusal.is_none() && facts & VAULT_FACT_FOREGROUND != 0;
    let Some(flow_phase) = owner
        .scans
        .unified_flows
        .exact_ref(ticket)
        .map(|flow| (flow.phase, flow.kind))
    else {
        result.status = VaultNativeStatus::InvalidHandle;
        return;
    };
    // Only the exact ticket may escalate an existing close. A repeated failure
    // notification does not itself prove loss of custody or foreground.
    if matches!(
        event,
        LIFECYCLE_UNIFIED_WORK_FAILED | LIFECYCLE_UNIFIED_CANCEL | LIFECYCLE_UNIFIED_SELECTED
    ) {
        if camera_refusal == Some(VaultNativeStatus::Internal) {
            result.merge_scan(fault_close(owner, ticket));
            return;
        }
        if flow_phase.0 >= UNIFIED_PHASE_CLOSING {
            if (camera_refusal.is_some() || facts & VAULT_FACT_FOREGROUND == 0)
                && let Some(flow) = owner.scans.unified_flows.exact(ticket)
                && !std::mem::replace(&mut flow.covered, true)
            {
                result.merge_scan(LIFECYCLE_EFFECT_UNIFIED_COVER);
            }
            return;
        }
    }
    match event {
        LIFECYCLE_UNIFIED_CAMERA_QUIET if flow_phase.0 == UNIFIED_PHASE_STOPPING => {
            if flow_phase.1 != UNIFIED_KIND_REQUEST {
                result.status = VaultNativeStatus::Pending;
                return;
            }
            match camera_refusal {
                Some(refusal) => {
                    result.merge_scan(close_flow(
                        owner,
                        refusal,
                        CloseReason::Protect,
                        FLOW_CODE_NONE,
                    ));
                }
                None => {
                    if let Some(flow) = owner.scans.unified_flows.exact(ticket) {
                        flow.phase = UNIFIED_PHASE_CANDIDATE;
                        flow.guidance = FLOW_CODE_NONE;
                        flow.detected_network = 0;
                    }
                    result.merge_scan(SCAN_SIGNAL_UNIFIED_CHANGED);
                }
            }
        }
        LIFECYCLE_UNIFIED_CAMERA_CLOSED if flow_phase.0 == UNIFIED_PHASE_STOPPING => {
            if flow_phase.1 != UNIFIED_KIND_ADDRESS {
                result.status = VaultNativeStatus::Pending;
                return;
            }
            match camera_refusal {
                Some(refusal) => {
                    result.merge_scan(close_flow(
                        owner,
                        refusal,
                        CloseReason::Protect,
                        FLOW_CODE_NONE,
                    ));
                }
                None => {
                    if let Some(flow) = owner.scans.unified_flows.exact(ticket) {
                        flow.phase = UNIFIED_PHASE_CANDIDATE;
                        flow.guidance = FLOW_CODE_NONE;
                        flow.detected_network = 0;
                    }
                    result.merge_scan(SCAN_SIGNAL_UNIFIED_CHANGED);
                }
            }
        }
        LIFECYCLE_UNIFIED_SELECTED => {
            let Some(flow) = owner.scans.unified_flows.exact(ticket) else {
                result.status = VaultNativeStatus::InvalidHandle;
                return;
            };
            if flow.phase != UNIFIED_PHASE_TRANSFERRING || !flow.selected_transfer {
                result.status = VaultNativeStatus::Pending;
                return;
            }
            if let Some(deliberate) = flow.adopt_pending_cancel.take() {
                let _ = flow.candidate.take();
                let user = deliberate != 0 && safe_foreground;
                result.merge_scan(close_flow(
                    owner,
                    VaultNativeStatus::Ok,
                    if user {
                        CloseReason::Cancelled
                    } else {
                        CloseReason::Protect
                    },
                    FLOW_CODE_NONE,
                ));
                return;
            }
            if !safe_foreground {
                let _ = flow.candidate.take();
                result.merge_scan(close_flow(
                    owner,
                    camera_refusal.unwrap_or(VaultNativeStatus::Ok),
                    CloseReason::Protect,
                    FLOW_CODE_NONE,
                ));
                return;
            }
            let kind = flow.kind;
            let ready = flow.selected_ready;
            let closed = flow.capture_closed;
            let unique = flow.selected_initial_unique;
            let expected = flow.selected_initial_expected;
            flow.phase = UNIFIED_PHASE_HANDOFF;
            flow.hinted_revision = flow.mailbox.as_ref().map_or(0, |mailbox| mailbox.revision);
            if kind == UNIFIED_KIND_REQUEST
                && ready
                && closed
                && let Some(mailbox) = flow.mailbox.as_mut()
                && mailbox.phase == FLOW_FLAG_MAILBOX_SCANNING
            {
                let _ = mailbox.ready(unique, expected);
            }
            if let Some(epoch) = super::camera::epoch(owner, ticket) {
                let _ = super::camera::handoff(
                    owner,
                    ticket,
                    epoch,
                    super::camera::VAULT_CAMERA_PURPOSE_REQUEST_REVIEW,
                );
            }
            result.merge_scan(SCAN_SIGNAL_UNIFIED_CHANGED);
        }
        LIFECYCLE_UNIFIED_WORK_FAILED => {
            let Some(flow) = owner.scans.unified_flows.exact(ticket) else {
                result.status = VaultNativeStatus::InvalidHandle;
                return;
            };
            let failure = flow.adopt_failure.take();
            let reason = if failure.is_some_and(|status| unified_refusal_status(status as u32))
                && safe_foreground
            {
                CloseReason::Refused
            } else {
                CloseReason::Protect
            };
            result.merge_scan(close_flow(
                owner,
                failure.unwrap_or(VaultNativeStatus::Unavailable),
                reason,
                FLOW_CODE_NONE,
            ));
        }
        LIFECYCLE_UNIFIED_CANCEL => {
            let Some(flow) = owner.scans.unified_flows.exact(ticket) else {
                result.status = VaultNativeStatus::InvalidHandle;
                return;
            };
            let deliberate = facts & VAULT_FACT_DELIBERATE != 0 && safe_foreground;
            if flow.phase == UNIFIED_PHASE_TRANSFERRING {
                flow.adopt_pending_cancel = Some(u32::from(deliberate));
                if deliberate {
                    flow.closed_by_user = true;
                }
                return;
            }
            let reason = if deliberate {
                CloseReason::Cancelled
            } else {
                CloseReason::Protect
            };
            result.merge_scan(close_flow(
                owner,
                VaultNativeStatus::Ok,
                reason,
                FLOW_CODE_NONE,
            ));
        }
        _ => result.status = VaultNativeStatus::Pending,
    }
}

fn selection_seen(
    owner: &mut ViewingOwner,
    facts: u32,
    ticket: u64,
    result: &mut VaultLifecycleResult,
) -> u32 {
    let has_fault =
        facts & VAULT_FACT_CLEANUP_FAULT != 0 || owner.lifecycle.session_control.cleanup_faulted();
    let Some(phase) = owner
        .scans
        .unified_flows
        .exact_ref(ticket)
        .map(|flow| flow.phase)
    else {
        result.status = if owner.lifecycle.session_control.cleanup_faulted() {
            VaultNativeStatus::Internal
        } else {
            VaultNativeStatus::InvalidHandle
        };
        return 0;
    };
    if has_fault {
        result.status = VaultNativeStatus::Internal;
        return fault_close(owner, ticket);
    }
    let live = owner.lifecycle.private_work.live(ticket);
    let foreground = facts & VAULT_FACT_FOREGROUND != 0;
    if phase != UNIFIED_PHASE_HANDOFF {
        let mut effects = 0;
        if phase >= UNIFIED_PHASE_CLOSING
            && (!live || !foreground)
            && let Some(flow) = owner.scans.unified_flows.exact(ticket)
            && !std::mem::replace(&mut flow.covered, true)
        {
            effects |= LIFECYCLE_EFFECT_UNIFIED_COVER;
        }
        result.status = VaultNativeStatus::InvalidHandle;
        return effects;
    }
    if !live || !foreground {
        result.status = VaultNativeStatus::ViewingStale;
        let refusal = if live {
            VaultNativeStatus::Ok
        } else {
            VaultNativeStatus::ViewingStale
        };
        return close_flow(owner, refusal, CloseReason::Protect, FLOW_CODE_NONE);
    }
    if let Some(flow) = owner.scans.unified_flows.exact(ticket) {
        flow.phase = UNIFIED_PHASE_PASSIVE;
    }
    if let Some(epoch) = super::camera::epoch(owner, ticket) {
        let _ = super::camera::selection_seen(owner, ticket, epoch);
    }
    result.status = VaultNativeStatus::Ok;
    0
}

fn cancelled_hidden(
    owner: &mut ViewingOwner,
    facts: u32,
    ticket: u64,
    result: &mut VaultLifecycleResult,
) -> u32 {
    let has_fault =
        facts & VAULT_FACT_CLEANUP_FAULT != 0 || owner.lifecycle.session_control.cleanup_faulted();
    let Some(waiting) = owner.scans.unified_flows.exact_ref(ticket).map(|flow| {
        matches!(flow.phase, UNIFIED_PHASE_CLOSING | UNIFIED_PHASE_DRAINED)
            || (flow.phase == UNIFIED_PHASE_TRANSFERRING && flow.adopt_pending_cancel.is_some())
    }) else {
        result.status = VaultNativeStatus::InvalidHandle;
        return 0;
    };
    let mut effects = 0;
    if has_fault {
        effects |= fault_close(owner, ticket);
    }
    if !waiting {
        result.status = VaultNativeStatus::Pending;
        return effects;
    }
    let Some(flow) = owner.scans.unified_flows.exact(ticket) else {
        result.status = VaultNativeStatus::InvalidHandle;
        return effects;
    };
    flow.hidden = true;
    if flow.phase == UNIFIED_PHASE_DRAINED {
        flow.phase = UNIFIED_PHASE_CLOSED;
        effects |= SCAN_SIGNAL_UNIFIED_CHANGED;
    }
    effects
}

fn selected_retired(owner: &mut ViewingOwner, _facts: u32, ticket: u64) -> VaultNativeStatus {
    let Some(flow) = owner.scans.unified_flows.exact(ticket) else {
        return VaultNativeStatus::InvalidHandle;
    };
    flow.selected_retired = true;
    if let Some(mailbox) = flow.mailbox.as_mut() {
        mailbox.retired = true;
    }
    VaultNativeStatus::Ok
}

fn fault_close(owner: &mut ViewingOwner, ticket: u64) -> u32 {
    let Some(flow) = owner.scans.unified_flows.exact(ticket) else {
        return 0;
    };
    if flow.open() {
        return close_flow(
            owner,
            VaultNativeStatus::Internal,
            CloseReason::Protect,
            FLOW_CODE_STORAGE,
        );
    }
    if flow.covered
        && flow.failure_code == FLOW_CODE_STORAGE
        && flow.refusal == VaultNativeStatus::Internal as u32
    {
        return 0;
    }
    let mut effects = SCAN_SIGNAL_UNIFIED_CHANGED;
    flow.failure_native = VaultNativeStatus::Internal as u32;
    flow.closed_by_user = false;
    flow.refusal = VaultNativeStatus::Internal as u32;
    flow.failure_code = FLOW_CODE_STORAGE;
    flow.adopt_failure = None;
    owner
        .lifecycle
        .session_control
        .report_work_fault(1 << VAULT_WORK_UNIFIED_SCAN);
    if !flow.covered {
        flow.covered = true;
        effects |= LIFECYCLE_EFFECT_UNIFIED_COVER;
    }
    if let Some(mailbox) = flow.mailbox.as_mut() {
        let _ = mailbox.failure(
            FLOW_FLAG_MAILBOX_ERROR,
            FLOW_CODE_STORAGE,
            VaultNativeStatus::Internal as u32,
        );
    }
    effects
}

fn effects_done(owner: &mut ViewingOwner, ticket: u64, result: &mut VaultLifecycleResult) -> u32 {
    let Some(flow) = owner.scans.unified_flows.exact(ticket) else {
        result.status = VaultNativeStatus::InvalidHandle;
        return 0;
    };
    if flow.phase < UNIFIED_PHASE_CLOSING {
        result.status = VaultNativeStatus::Pending;
        return 0;
    }

    let mut effects = 0;
    flow.effects_done = true;
    if flow.phase == UNIFIED_PHASE_CLOSING {
        flow.phase = UNIFIED_PHASE_DRAINED;
        effects |= SCAN_SIGNAL_UNIFIED_CHANGED;
    }
    if flow.phase == UNIFIED_PHASE_DRAINED && flow.hidden {
        flow.phase = UNIFIED_PHASE_CLOSED;
        effects |= SCAN_SIGNAL_UNIFIED_CHANGED;
    }
    effects
}

#[cfg(test)]
thread_local! {
    static CLOSE_CAMERA_AFTER_FOLLOW_FOR_TEST: std::cell::Cell<bool> =
        const { std::cell::Cell::new(false) };
}

#[cfg(test)]
pub(crate) fn close_camera_after_follow_for_test() {
    CLOSE_CAMERA_AFTER_FOLLOW_FOR_TEST.with(|flag| flag.set(true));
}

/// Every other lifecycle event ends here. A retired ticket closes the flow and
/// lost effects are repeated.
pub(crate) fn follow_locked(
    owner: &mut crate::viewing_api::ViewingOwner,
    now_ms: u64,
    result: &mut VaultLifecycleResult,
) {
    #[cfg(test)]
    if CLOSE_CAMERA_AFTER_FOLLOW_FOR_TEST.with(|flag| flag.replace(false)) {
        owner.scans.camera.close_for_test();
    }
    let resend = std::mem::take(&mut owner.scans.unified_flows.resend);
    let Some(flow) = owner.scans.unified_flows.current.as_ref() else {
        return;
    };
    let ticket = flow.ticket;
    let open = flow.open();
    let closing = flow.phase == UNIFIED_PHASE_CLOSING;
    if !open && (resend || owner.lifecycle.session_control.cleanup_faulted()) {
        let retry_retire = resend && closing && !flow.effects_done;
        result.merge_scan(fault_close(owner, ticket));
        if retry_retire {
            result.merge_scan(
                LIFECYCLE_EFFECT_UNIFIED_COVER
                    | LIFECYCLE_EFFECT_UNIFIED_RETIRE
                    | SCAN_SIGNAL_UNIFIED_CHANGED,
            );
        } else if resend {
            result.merge_scan(SCAN_SIGNAL_UNIFIED_CHANGED);
        }
        return;
    }
    if resend {
        result.merge_scan(fault_close(owner, ticket));
        return;
    }
    let refusal = if !owner.lifecycle.private_work.live(ticket) {
        if owner.lifecycle.session_control.cleanup_faulted() {
            Some(VaultNativeStatus::Internal)
        } else {
            Some(VaultNativeStatus::Ok)
        }
    } else {
        None
    };
    if let Some(refusal) = refusal
        && open
    {
        result.merge_scan(close_flow(
            owner,
            refusal,
            CloseReason::Protect,
            FLOW_CODE_NONE,
        ));
    }
    let _ = now_ms;
}

pub(crate) fn ended(owner: &mut ViewingOwner, ticket: u64) -> SessionState {
    let Some(flow) = owner.scans.unified_flows.current.as_ref() else {
        return SessionState::Idle;
    };
    if flow.ticket != ticket {
        return SessionState::Idle;
    }
    let _ = owner.scans.unified_flows.current.take();
    native_api::with_owner(|session| {
        if unified_scan_api::cancel_ticket_transfer_locked(session, ticket) {
            std::mem::take(&mut session.state)
        } else {
            SessionState::Idle
        }
    })
    .unwrap_or(SessionState::Idle)
}

#[cfg(any(test, target_os = "android"))]
pub(crate) fn undelivered(owner: &mut ViewingOwner) {
    owner.scans.unified_flows.resend = true;
}

/// Test-only: starts a unified flow and feeds one fragment through the same
/// classification and camera-fenced events native uses. Returns the ticket in
/// whatever phase the event flow reached.
#[cfg(test)]
pub(crate) fn test_begin_unified(fragment: Option<&[u8]>) -> u64 {
    crate::viewing_api::camera::test_clear_round_fixture_camera();
    let ticket = crate::vault_work_begin(VAULT_WORK_UNIFIED_SCAN);
    assert_ne!(ticket, 0);
    let started = crate::vault_lifecycle_event(LIFECYCLE_UNIFIED_SCAN_START, 1, TEST_FRONT, ticket);
    assert_eq!(started.status, VaultNativeStatus::Ok);
    assert_ne!(
        crate::viewing_api::camera::test_start_flow_camera(
            ticket,
            crate::viewing_api::camera::VAULT_CAMERA_PURPOSE_UNIFIED
        ),
        0
    );
    if let Some(text) = fragment {
        // SAFETY: The owned string remains readable for this call.
        let scanned = unsafe { crate::vault_flow_fragment(ticket, text.as_ptr(), text.len()) };
        assert_eq!(scanned.status, VaultNativeStatus::Ok);
        let state = crate::vault_unified_flow_snapshot(ticket);
        if state.kind == UNIFIED_KIND_REQUEST && state.phase == UNIFIED_PHASE_STOPPING {
            let _ = crate::viewing_api::camera::test_camera_event(
                crate::viewing_api::camera::LIFECYCLE_CAMERA_FENCED,
                TEST_FRONT,
            );
            let quiet =
                crate::vault_lifecycle_event(LIFECYCLE_UNIFIED_CAMERA_QUIET, 2, TEST_FRONT, ticket);
            assert_eq!(quiet.status, VaultNativeStatus::Ok);
        } else if state.kind == UNIFIED_KIND_ADDRESS && state.phase == UNIFIED_PHASE_STOPPING {
            let closed = crate::vault_lifecycle_event(
                LIFECYCLE_UNIFIED_CAMERA_CLOSED,
                2,
                TEST_FRONT,
                ticket,
            );
            assert_eq!(closed.status, VaultNativeStatus::Ok);
        }
    }
    ticket
}

/// Adopts the stored request candidate through the product entry and drops the
/// now-unused work ticket so a later test step can start a fresh flow.
#[cfg(test)]
pub(crate) fn test_adopt_round(ticket: u64) -> crate::round_abi::VaultRoundScanResult {
    let adopted = crate::round_abi::adopt_unified_round_ticket(ticket);
    let _ = crate::viewing_api::camera::test_activate_round_camera(ticket);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    crate::viewing_api::camera::test_finish_flow_camera(ticket);
    adopted
}

/// Test-only: starts a flow with no candidate, optionally retires it, and
/// reports whether its work ticket ended cleanly.
#[cfg(test)]
pub(crate) fn test_cancel_and_end(ticket: u64) {
    let state = crate::vault_unified_flow_snapshot(ticket);
    if state.phase != UNIFIED_PHASE_NONE && state.phase < UNIFIED_PHASE_CLOSING {
        let cancel = crate::vault_lifecycle_event(
            LIFECYCLE_UNIFIED_CANCEL,
            3,
            TEST_FRONT | VAULT_FACT_DELIBERATE,
            ticket,
        );
        assert_eq!(cancel.status, VaultNativeStatus::Ok);
    }
    let state = crate::vault_unified_flow_snapshot(ticket);
    if state.phase == UNIFIED_PHASE_CLOSING {
        let done =
            crate::vault_lifecycle_event(LIFECYCLE_UNIFIED_EFFECTS_DONE, 4, TEST_FRONT, ticket);
        assert_eq!(done.status, VaultNativeStatus::Ok);
    }
    let state = crate::vault_unified_flow_snapshot(ticket);
    if state.phase == UNIFIED_PHASE_CLOSING || state.phase == UNIFIED_PHASE_DRAINED {
        let hidden =
            crate::vault_lifecycle_event(LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, 5, TEST_FRONT, ticket);
        assert_eq!(hidden.status, VaultNativeStatus::Ok);
    }
    crate::viewing_api::camera::test_finish_flow_camera(ticket);
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
}

/// Test-only: a fresh unified flow still admits after earlier work retired.
#[cfg(test)]
pub(crate) fn test_fresh_flow_available() {
    let fresh = test_begin_unified(None);
    test_cancel_and_end(fresh);
}

#[cfg(test)]
mod tests;

mod intake;
pub(crate) use intake::*;

mod mailbox_abi;
pub use mailbox_abi::*;
