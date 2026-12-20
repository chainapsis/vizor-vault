//! One unified scan: classification, selection and retirement.
//!
//! Native reports what its camera, capture and selected owner did and runs the
//! effects this returns. Rust keeps the one phase, the bounded candidate
//! bytes, the guidance, the selected mailbox and what a close still waits for.
//! The flow is named by the unified-scan work ticket native already registered.

use super::{admission::*, lifecycle::*, private_work::*, *};
use crate::{address_api, native_api, unified_scan_api};
use vault_core::address_check::MAX_SCANNED_ADDRESS_BYTES;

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
        1 | 3 | 8 | 11 | 13 | 19 | 20 | 21 | 22 | 23 | 26 | 27 | 28 | 29 | 30 | 31 | 34 | 35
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
        VaultNativeStatus::MultipleExternalRecipients,
        VaultNativeStatus::RetiredRequest,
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

const MAX_FRAGMENT_BYTES: usize = vault_protocol::MAX_UR_FRAGMENT_BYTES;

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
    owner.unified_flows.exact_ref(ticket).is_some()
}

/// Whether this exact unified-scan ticket handed its request candidate to the
/// live signing round and has not started closing.
pub(crate) fn owns_adopted_request_round(owner: &ViewingOwner, ticket: u64) -> bool {
    owner.unified_flows.exact_ref(ticket).is_some_and(|flow| {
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

fn faults(refusal: VaultNativeStatus) -> bool {
    !matches!(
        refusal,
        VaultNativeStatus::Ok
            | VaultNativeStatus::InvalidInput
            | VaultNativeStatus::InvalidHandle
            | VaultNativeStatus::Pending
            | VaultNativeStatus::Expired
            | VaultNativeStatus::Unavailable
            | VaultNativeStatus::ViewingUnavailable
            | VaultNativeStatus::ViewingStale
            | VaultNativeStatus::ResourceLimit
            | VaultNativeStatus::UnsupportedRequest
            | VaultNativeStatus::UnsupportedVersion
            | VaultNativeStatus::RetiredRequest
    )
}

/// Closes an open flow at once. The caller drops the returned candidate after
/// the locks. Nothing waits for native: the retire effect runs the cleanup.
fn close_flow(
    owner: &mut ViewingOwner,
    refusal: VaultNativeStatus,
    user: bool,
    failure_code: u32,
) -> u32 {
    let ticket = match owner.unified_flows.current.as_ref() {
        Some(flow) if flow.open() => flow.ticket,
        _ => return 0,
    };
    let covered = {
        let flow = owner
            .unified_flows
            .current
            .as_mut()
            .expect("validated unified flow");
        let _ = flow.candidate.take();
        flow.phase = UNIFIED_PHASE_CLOSING;
        flow.refusal = refusal as u32;
        flow.failure_native = refusal as u32;
        flow.failure_code = failure_code;
        flow.closed_by_user = user;
        flow.adopt_pending_cancel = None;
        let fault = faults(refusal) || refusal == VaultNativeStatus::Internal;
        flow.covered = !user || fault;
        flow.covered
    };
    let fault = faults(refusal) || refusal == VaultNativeStatus::Internal;
    if fault {
        owner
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
    if owner.session_control.cleanup_faulted() {
        Some(VaultNativeStatus::Internal)
    } else if !owner.private_work.live(ticket) || facts & VAULT_FACT_FOREGROUND == 0 {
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
    if owner.unified_flows.current.is_some()
        || !owner.private_work.live(ticket)
        || owner.private_work.kinds_of(&[ticket]) != 1 << VAULT_WORK_UNIFIED_SCAN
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
    owner.unified_flows.current = Some(UnifiedFlow::new(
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
    if event == LIFECYCLE_UNIFIED_EFFECTS_DONE {
        {
            let commands = effects_done(owner, facts, ticket, &mut result);
            result.merge_scan(commands);
        }
        return result;
    }
    if event == LIFECYCLE_UNIFIED_SELECTION_SEEN {
        let status = selection_seen(owner, facts, ticket);
        result.status = status;
        return result;
    }
    if event == LIFECYCLE_UNIFIED_CANCELLED_HIDDEN {
        {
            let commands = cancelled_hidden(owner, facts, ticket, &mut result);
            result.merge_scan(commands);
        }
        return result;
    }
    if event == LIFECYCLE_UNIFIED_SELECTED_RETIRED {
        let status = selected_retired(owner, facts, ticket);
        result.status = status;
        return result;
    }
    step(owner, event, now_ms, facts, ticket, &mut result);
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
    let camera_refusal = if fault || owner.session_control.cleanup_faulted() {
        Some(VaultNativeStatus::Internal)
    } else if !owner.private_work.live(ticket) {
        Some(VaultNativeStatus::ViewingStale)
    } else {
        None
    };
    let Some(flow_phase) = owner
        .unified_flows
        .exact_ref(ticket)
        .map(|flow| (flow.phase, flow.kind))
    else {
        result.status = VaultNativeStatus::InvalidHandle;
        return;
    };
    match event {
        LIFECYCLE_UNIFIED_CAMERA_QUIET if flow_phase.0 == UNIFIED_PHASE_STOPPING => {
            if flow_phase.1 != UNIFIED_KIND_REQUEST {
                result.status = VaultNativeStatus::Pending;
                return;
            }
            match camera_refusal {
                Some(refusal) => {
                    result.merge_scan(close_flow(owner, refusal, false, FLOW_CODE_NONE));
                }
                None => {
                    if let Some(flow) = owner.unified_flows.exact(ticket) {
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
                    result.merge_scan(close_flow(owner, refusal, false, FLOW_CODE_NONE));
                }
                None => {
                    if let Some(flow) = owner.unified_flows.exact(ticket) {
                        flow.phase = UNIFIED_PHASE_CANDIDATE;
                        flow.guidance = FLOW_CODE_NONE;
                        flow.detected_network = 0;
                    }
                    result.merge_scan(SCAN_SIGNAL_UNIFIED_CHANGED);
                }
            }
        }
        LIFECYCLE_UNIFIED_SELECTED => {
            let Some(flow) = owner.unified_flows.exact(ticket) else {
                result.status = VaultNativeStatus::InvalidHandle;
                return;
            };
            if flow.phase != UNIFIED_PHASE_TRANSFERRING || !flow.selected_transfer {
                result.status = VaultNativeStatus::Pending;
                return;
            }
            if let Some(deliberate) = flow.adopt_pending_cancel.take() {
                let _ = flow.candidate.take();
                let user = deliberate != 0;
                result.merge_scan(close_flow(
                    owner,
                    VaultNativeStatus::Ok,
                    user,
                    FLOW_CODE_NONE,
                ));
                return;
            }
            if fault {
                let refusal = flow.adopt_failure.unwrap_or(VaultNativeStatus::Internal);
                result.merge_scan(close_flow(owner, refusal, false, FLOW_CODE_NONE));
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
            let Some(flow) = owner.unified_flows.exact(ticket) else {
                result.status = VaultNativeStatus::InvalidHandle;
                return;
            };
            if flow.phase >= UNIFIED_PHASE_CLOSING {
                if !flow.covered {
                    flow.covered = true;
                    result.merge_scan(LIFECYCLE_EFFECT_UNIFIED_COVER);
                }
                return;
            }
            let status = flow.adopt_failure.unwrap_or(if fault {
                VaultNativeStatus::Internal
            } else {
                VaultNativeStatus::Unavailable
            });
            flow.adopt_failure = None;
            result.merge_scan(close_flow(owner, status, false, FLOW_CODE_NONE));
        }
        LIFECYCLE_UNIFIED_CANCEL => {
            let Some(flow) = owner.unified_flows.exact(ticket) else {
                result.status = VaultNativeStatus::InvalidHandle;
                return;
            };
            let deliberate = facts & VAULT_FACT_DELIBERATE != 0;
            if flow.phase == UNIFIED_PHASE_TRANSFERRING {
                flow.adopt_pending_cancel = Some(u32::from(deliberate));
                if deliberate {
                    flow.closed_by_user = true;
                }
                return;
            }
            if flow.phase >= UNIFIED_PHASE_CLOSING {
                if !deliberate && !flow.covered {
                    flow.covered = true;
                    result.merge_scan(LIFECYCLE_EFFECT_UNIFIED_COVER);
                }
                return;
            }
            let refusal = if fault {
                VaultNativeStatus::Internal
            } else {
                VaultNativeStatus::Ok
            };
            result.merge_scan(close_flow(owner, refusal, deliberate, FLOW_CODE_NONE));
        }
        _ => result.status = VaultNativeStatus::Pending,
    }
}

fn selection_seen(owner: &mut ViewingOwner, facts: u32, ticket: u64) -> VaultNativeStatus {
    if owner.session_control.cleanup_faulted() || facts & VAULT_FACT_CLEANUP_FAULT != 0 {
        return VaultNativeStatus::Internal;
    }
    let Some(flow) = owner.unified_flows.exact(ticket) else {
        return VaultNativeStatus::InvalidHandle;
    };
    if flow.phase != UNIFIED_PHASE_HANDOFF {
        return VaultNativeStatus::InvalidHandle;
    }
    flow.phase = UNIFIED_PHASE_PASSIVE;
    if let Some(epoch) = super::camera::epoch(owner, ticket) {
        let _ = super::camera::selection_seen(owner, ticket, epoch);
    }
    VaultNativeStatus::Ok
}

fn cancelled_hidden(
    owner: &mut ViewingOwner,
    _facts: u32,
    ticket: u64,
    result: &mut VaultLifecycleResult,
) -> u32 {
    let Some(flow) = owner.unified_flows.exact(ticket) else {
        result.status = VaultNativeStatus::InvalidHandle;
        return 0;
    };
    let waiting = matches!(flow.phase, UNIFIED_PHASE_CLOSING | UNIFIED_PHASE_DRAINED)
        || (flow.phase == UNIFIED_PHASE_TRANSFERRING && flow.adopt_pending_cancel.is_some());
    if !waiting {
        result.status = VaultNativeStatus::Pending;
        return 0;
    }
    flow.hidden = true;
    let mut effects = 0;
    if flow.phase == UNIFIED_PHASE_DRAINED {
        flow.phase = UNIFIED_PHASE_CLOSED;
        effects |= SCAN_SIGNAL_UNIFIED_CHANGED;
    }
    effects
}

fn selected_retired(owner: &mut ViewingOwner, _facts: u32, ticket: u64) -> VaultNativeStatus {
    let Some(flow) = owner.unified_flows.exact(ticket) else {
        return VaultNativeStatus::InvalidHandle;
    };
    flow.selected_retired = true;
    if let Some(mailbox) = flow.mailbox.as_mut() {
        mailbox.retired = true;
    }
    VaultNativeStatus::Ok
}

fn effects_done(
    owner: &mut ViewingOwner,
    facts: u32,
    ticket: u64,
    result: &mut VaultLifecycleResult,
) -> u32 {
    let fault = facts & VAULT_FACT_CLEANUP_FAULT != 0;
    let Some(flow) = owner.unified_flows.exact(ticket) else {
        result.status = VaultNativeStatus::InvalidHandle;
        return 0;
    };
    if flow.phase < UNIFIED_PHASE_CLOSING {
        result.status = VaultNativeStatus::Pending;
        return 0;
    }
    let mut effects = 0;
    if fault {
        flow.refusal = VaultNativeStatus::Internal as u32;
        flow.failure_code = FLOW_CODE_STORAGE;
        flow.adopt_failure = None;
        owner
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
    }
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
        owner.camera.close_for_test();
    }
    let resend = std::mem::take(&mut owner.unified_flows.resend);
    let Some(flow) = owner.unified_flows.current.as_ref() else {
        return;
    };
    let ticket = flow.ticket;
    let open = flow.open();
    let closing = flow.phase == UNIFIED_PHASE_CLOSING;
    if resend {
        if open {
            result.merge_scan(close_flow(
                owner,
                VaultNativeStatus::Internal,
                false,
                FLOW_CODE_NONE,
            ));
        } else if closing && !flow.effects_done {
            result.merge_scan(
                LIFECYCLE_EFFECT_UNIFIED_COVER
                    | LIFECYCLE_EFFECT_UNIFIED_RETIRE
                    | SCAN_SIGNAL_UNIFIED_CHANGED,
            );
        } else {
            result.merge_scan(SCAN_SIGNAL_UNIFIED_CHANGED);
        }
        return;
    }
    let refusal = if !owner.private_work.live(ticket) {
        if owner.session_control.cleanup_faulted() {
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
        result.merge_scan(close_flow(owner, refusal, false, FLOW_CODE_NONE));
    }
    let _ = now_ms;
}

pub(crate) fn ended(owner: &mut ViewingOwner, ticket: u64) -> SessionState {
    let Some(flow) = owner.unified_flows.current.as_ref() else {
        return SessionState::Idle;
    };
    if flow.ticket != ticket {
        return SessionState::Idle;
    }
    let _ = owner.unified_flows.current.take();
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
    owner.unified_flows.resend = true;
}

pub(crate) fn fragment_too_large(ticket: u64) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    let mut result = VaultLifecycleResult::new(0, 0);
    let Ok(mut owner) = healthy_lock() else {
        result.status = VaultNativeStatus::Internal;
        result.merge_scan(
            LIFECYCLE_EFFECT_UNIFIED_COVER
                | LIFECYCLE_EFFECT_UNIFIED_RETIRE
                | SCAN_SIGNAL_UNIFIED_CHANGED,
        );
        return result;
    };
    let ok = owner
        .unified_flows
        .exact_ref(ticket)
        .is_some_and(|flow| flow.phase == UNIFIED_PHASE_SCANNING && flow.open());
    if !ok {
        result.status = VaultNativeStatus::InvalidHandle;
        result.reply = super::camera::VAULT_CAMERA_FRAME_IGNORED;
        return result;
    }
    let reply = super::camera::frame_reply(
        &owner,
        ticket,
        super::camera::VAULT_CAMERA_PURPOSE_UNIFIED,
        None,
        true,
    );
    if reply != super::camera::VAULT_CAMERA_FRAME_PROGRESS
        && reply != super::camera::VAULT_CAMERA_FRAME_TERMINAL
    {
        result.reply = reply;
        return result;
    }
    result.merge_scan(close_flow(
        &mut owner,
        VaultNativeStatus::ResourceLimit,
        false,
        FLOW_CODE_NONE,
    ));
    result.reply = super::camera::VAULT_CAMERA_FRAME_TERMINAL;
    result
}

pub(crate) fn fragment_for_epoch(
    ticket: u64,
    bytes: &[u8],
    epoch: Option<u64>,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    if bytes.len() > MAX_FRAGMENT_BYTES {
        return fragment_too_large(ticket);
    }
    let mut result = VaultLifecycleResult::new(0, 0);
    if bytes.is_empty() {
        let Ok(owner) = healthy_lock() else {
            result.status = VaultNativeStatus::Internal;
            return result;
        };
        result.status = if owner.unified_flows.exact_ref(ticket).is_some() {
            VaultNativeStatus::Ok
        } else {
            VaultNativeStatus::InvalidHandle
        };
        result.reply = if result.status == VaultNativeStatus::Ok {
            super::camera::frame_reply(
                &owner,
                ticket,
                super::camera::VAULT_CAMERA_PURPOSE_UNIFIED,
                epoch,
                false,
            )
        } else {
            super::camera::VAULT_CAMERA_FRAME_IGNORED
        };
        return result;
    }
    let Ok(mut owner) = healthy_lock() else {
        result.status = VaultNativeStatus::Internal;
        result.merge_scan(
            LIFECYCLE_EFFECT_UNIFIED_COVER
                | LIFECYCLE_EFFECT_UNIFIED_RETIRE
                | SCAN_SIGNAL_UNIFIED_CHANGED,
        );
        return result;
    };
    let Some((phase, address_only)) = owner
        .unified_flows
        .exact_ref(ticket)
        .map(|flow| (flow.phase, flow.address_only))
    else {
        result.status = VaultNativeStatus::InvalidHandle;
        result.reply = super::camera::VAULT_CAMERA_FRAME_IGNORED;
        return result;
    };
    if phase != UNIFIED_PHASE_SCANNING || phase >= UNIFIED_PHASE_CLOSING {
        result.status = VaultNativeStatus::InvalidHandle;
        result.reply = super::camera::VAULT_CAMERA_FRAME_IGNORED;
        return result;
    }
    if let Some(refusal) = interruption(&owner, ticket, VAULT_FACT_FOREGROUND) {
        result.merge_scan(close_flow(&mut owner, refusal, false, FLOW_CODE_NONE));
        result.reply = super::camera::VAULT_CAMERA_FRAME_IGNORED;
        return result;
    }
    let reply = super::camera::frame_reply(
        &owner,
        ticket,
        super::camera::VAULT_CAMERA_PURPOSE_UNIFIED,
        epoch,
        true,
    );
    if reply != super::camera::VAULT_CAMERA_FRAME_PROGRESS
        && reply != super::camera::VAULT_CAMERA_FRAME_TERMINAL
    {
        result.reply = reply;
        return result;
    }
    result.reply = super::camera::VAULT_CAMERA_FRAME_PROGRESS;
    let ascii = bytes.iter().all(u8::is_ascii);
    let bounded = bytes.len() <= MAX_FRAGMENT_BYTES;
    let message_type = crate::native_ur_message_type(bytes);
    if message_type == crate::UR_RETIRED_PROTOCOL {
        result.merge_scan(close_flow(
            &mut owner,
            VaultNativeStatus::RetiredRequest,
            false,
            FLOW_CODE_NONE,
        ));
        result.reply = super::camera::VAULT_CAMERA_FRAME_TERMINAL;
        return result;
    }
    if message_type == crate::UR_UNSUPPORTED_PROTOCOL {
        result.merge_scan(close_flow(
            &mut owner,
            VaultNativeStatus::UnsupportedVersion,
            false,
            FLOW_CODE_NONE,
        ));
        result.reply = super::camera::VAULT_CAMERA_FRAME_TERMINAL;
        return result;
    }
    let round_request = vault_protocol::UrMessageType::RoundRequest as u32;
    let is_request = ascii
        && bounded
        && message_type == round_request
        && !bytes.iter().any(u8::is_ascii_uppercase);
    if ascii && bounded && message_type == round_request && address_only {
        result.merge_scan(close_flow(
            &mut owner,
            VaultNativeStatus::Ok,
            false,
            FLOW_CODE_SCAN_PURPOSE_REQUEST_NOT_ALLOWED,
        ));
        result.reply = super::camera::VAULT_CAMERA_FRAME_TERMINAL;
        return result;
    }
    if ascii
        && bounded
        && message_type != round_request
        && message_type != vault_protocol::UrMessageType::Unknown as u32
    {
        result.merge_scan(close_flow(
            &mut owner,
            VaultNativeStatus::UnsupportedRequest,
            false,
            FLOW_CODE_NONE,
        ));
        result.reply = super::camera::VAULT_CAMERA_FRAME_TERMINAL;
        return result;
    }
    if ascii
        && bounded
        && message_type == vault_protocol::UrMessageType::Unknown as u32
        && bytes.starts_with(b"ur:")
    {
        result.merge_scan(close_flow(
            &mut owner,
            VaultNativeStatus::UnsupportedRequest,
            false,
            FLOW_CODE_NONE,
        ));
        result.reply = super::camera::VAULT_CAMERA_FRAME_TERMINAL;
        return result;
    }
    if is_request {
        if let Some(flow) = owner.unified_flows.exact(ticket) {
            flow.candidate = Some(Zeroizing::new(bytes.to_vec()));
            flow.kind = UNIFIED_KIND_REQUEST;
            flow.phase = UNIFIED_PHASE_STOPPING;
            flow.guidance = FLOW_CODE_NONE;
            flow.detected_network = 0;
        }
        if let Some(epoch) = super::camera::epoch(&owner, ticket) {
            let _ = super::camera::fence(&mut owner, ticket, epoch);
        }
        result.reply = super::camera::VAULT_CAMERA_FRAME_TERMINAL;
        return result;
    }
    // Address classification for every other ASCII input.
    if ascii {
        let classified = address_api::classify_bytes(bytes);
        if classified.status != VaultNativeStatus::Ok {
            result.merge_scan(close_flow(
                &mut owner,
                classified.status,
                false,
                FLOW_CODE_NONE,
            ));
            return result;
        }
        match classified.category {
            1 => {
                if let Some(flow) = owner.unified_flows.exact(ticket) {
                    flow.candidate = Some(Zeroizing::new(bytes.to_vec()));
                    flow.kind = UNIFIED_KIND_ADDRESS;
                    flow.phase = UNIFIED_PHASE_STOPPING;
                    flow.guidance = FLOW_CODE_NONE;
                    flow.detected_network = 0;
                }
                if let Some(epoch) = super::camera::epoch(&owner, ticket) {
                    super::camera::close_owned(&mut owner, ticket, epoch, VaultNativeStatus::Ok);
                }
                result.reply = super::camera::VAULT_CAMERA_FRAME_TERMINAL;
                return result;
            }
            2 => {
                let selected = selected_network() as u32;
                let detected = classified.detected_network;
                let (code, network) = match detected {
                    3 => (FLOW_CODE_ADDRESS_TOO_LONG_UNAVAILABLE_NETWORK, 3),
                    1 | 2 => {
                        if detected == selected {
                            (FLOW_CODE_ADDRESS_TOO_LONG, detected)
                        } else {
                            (FLOW_CODE_ADDRESS_TOO_LONG_WRONG_NETWORK, detected)
                        }
                    }
                    _ => {
                        result.merge_scan(close_flow(
                            &mut owner,
                            VaultNativeStatus::Internal,
                            false,
                            FLOW_CODE_NONE,
                        ));
                        return result;
                    }
                };
                result.merge_scan(set_guidance(&mut owner, ticket, code, network));
            }
            3 => {
                result.merge_scan(set_guidance(
                    &mut owner,
                    ticket,
                    FLOW_CODE_ADDRESS_MALFORMED,
                    0,
                ));
            }
            4 => {
                let payment_link = bytes.len() > 6
                    && bytes.starts_with(b"zcash:")
                    && bytes.iter().all(|byte| (0x21..=0x7e).contains(byte));
                let code = if payment_link {
                    FLOW_CODE_PAYMENT_LINK
                } else {
                    FLOW_CODE_UNSUPPORTED_QR
                };
                result.merge_scan(set_guidance(&mut owner, ticket, code, 0));
            }
            _ => {
                result.merge_scan(close_flow(
                    &mut owner,
                    VaultNativeStatus::Internal,
                    false,
                    FLOW_CODE_NONE,
                ));
            }
        }
        return result;
    }
    // Non-ASCII text never selects; printable-invalid input may guide.
    if bounded && bytes.iter().any(|byte| !(0x21..=0x7e).contains(byte)) {
        result.merge_scan(set_guidance(
            &mut owner,
            ticket,
            FLOW_CODE_UNSUPPORTED_QR,
            0,
        ));
    }
    result
}

fn set_guidance(owner: &mut ViewingOwner, ticket: u64, code: u32, detected_network: u32) -> u32 {
    let Some(flow) = owner.unified_flows.exact(ticket) else {
        return 0;
    };
    if flow.phase != UNIFIED_PHASE_SCANNING {
        return 0;
    }
    if flow.guidance == code && flow.detected_network == detected_network {
        return 0;
    }
    flow.guidance = code;
    flow.detected_network = detected_network;
    SCAN_SIGNAL_UNIFIED_CHANGED
}

/// Extracts the accepted request candidate for round adoption and enters the
/// transfer phase. The candidate bytes stay zeroizing and native keeps none.
pub(crate) fn begin_round_adopt(ticket: u64) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    let mut owner = healthy_lock()?;
    if owner.session_control.cleanup_faulted() {
        return Err(VaultNativeStatus::Internal);
    }
    if !owner.private_work.live(ticket) {
        return Err(VaultNativeStatus::Pending);
    }
    let Some(flow) = owner.unified_flows.exact(ticket) else {
        return Err(VaultNativeStatus::InvalidHandle);
    };
    if flow.phase != UNIFIED_PHASE_CANDIDATE
        || flow.kind != UNIFIED_KIND_REQUEST
        || flow.refusal != 0
    {
        return Err(VaultNativeStatus::InvalidHandle);
    }
    let candidate = flow
        .candidate
        .take()
        .ok_or(VaultNativeStatus::InvalidHandle)?;
    flow.phase = UNIFIED_PHASE_TRANSFERRING;
    flow.adopt_failure = None;
    Ok(candidate)
}

pub(crate) fn round_adopt_failed(ticket: u64, status: VaultNativeStatus) {
    if let Ok(mut owner) = healthy_lock()
        && let Some(flow) = owner.unified_flows.exact(ticket)
    {
        flow.adopt_failure = Some(status);
    }
}

pub(crate) fn round_adopt_succeeded(ticket: u64, ready: bool, unique: u32, expected: u32) {
    if let Ok(mut owner) = healthy_lock()
        && let Some(flow) = owner.unified_flows.exact(ticket)
        && flow.phase == UNIFIED_PHASE_TRANSFERRING
    {
        flow.selected_transfer = true;
        flow.kind = UNIFIED_KIND_REQUEST;
        flow.selected_ready = ready;
        flow.selected_initial_unique = unique;
        flow.selected_initial_expected = expected;
        flow.mailbox = Some(Mailbox::new(unique, expected));
        flow.adopt_failure = None;
    }
}

/// Records the physical capture close for an owning unified flow. A ready
/// selected request mailbox becomes ready exactly once from this fact whether
/// the close arrives before or after `UNIFIED_SELECTED`.
pub(super) fn capture_closed_locked(owner: &mut ViewingOwner, ticket: u64) -> u32 {
    let Some(flow) = owner.unified_flows.exact(ticket) else {
        return 0;
    };
    flow.capture_closed = true;
    if flow.phase == UNIFIED_PHASE_HANDOFF
        && flow.kind == UNIFIED_KIND_REQUEST
        && flow.selected_ready
    {
        let unique = flow.selected_initial_unique;
        let expected = flow.selected_initial_expected;
        if let Some(mailbox) = flow.mailbox.as_mut()
            && mailbox.phase == FLOW_FLAG_MAILBOX_SCANNING
        {
            let before = mailbox.revision;
            if mailbox.ready(unique, expected) && mailbox.revision != before {
                return SCAN_SIGNAL_UNIFIED_CHANGED;
            }
        }
    }
    0
}

/// Transfers the neutral owner into the address flow on this same ticket.
/// Native keeps no copy of the address bytes.
pub(crate) fn adopt_address(ticket: u64) -> Result<(), VaultNativeStatus> {
    let _network_entry = crate::network_api::entry();
    let mut owner = healthy_lock()?;
    let result = (|| -> Result<(), VaultNativeStatus> {
        if owner.session_control.cleanup_faulted() {
            return Err(VaultNativeStatus::Internal);
        }
        if !owner.private_work.live(ticket) {
            return Err(VaultNativeStatus::Pending);
        }
        let candidate = {
            let Some(flow) = owner.unified_flows.exact(ticket) else {
                return Err(VaultNativeStatus::InvalidHandle);
            };
            if flow.phase != UNIFIED_PHASE_CANDIDATE || flow.kind != UNIFIED_KIND_ADDRESS {
                return Err(VaultNativeStatus::InvalidHandle);
            }
            flow.candidate
                .take()
                .ok_or(VaultNativeStatus::InvalidHandle)?
        };
        if candidate.len() > MAX_SCANNED_ADDRESS_BYTES {
            return Err(VaultNativeStatus::ResourceLimit);
        }
        address_api::candidate(&candidate)?;
        if !address_flow::admits(&owner, ticket, VAULT_WORK_UNIFIED_SCAN) {
            return Err(VaultNativeStatus::Pending);
        }
        let handle = unified_scan_api::adopt_address_ticket_locked(&mut owner, ticket, candidate)?;
        address_flow::install(&mut owner, ticket, handle, address_flow::FLOW_CANDIDATE);
        if let Some(flow) = owner.unified_flows.exact(ticket) {
            flow.phase = UNIFIED_PHASE_TRANSFERRING;
            flow.selected_transfer = true;
            flow.kind = UNIFIED_KIND_ADDRESS;
            flow.adopt_failure = None;
        }
        Ok(())
    })();
    if let Err(status) = result
        && let Some(flow) = owner.unified_flows.exact(ticket)
    {
        flow.adopt_failure = Some(status);
    }
    result
}

/// Reads the unified snapshot, even while an address flow shares the ticket.
#[unsafe(no_mangle)]
pub extern "C" fn vault_unified_flow_snapshot(ticket: u64) -> VaultFlowSnapshot {
    crate::ffi_guard(
        || {
            let Ok(owner) = healthy_lock() else {
                return closed_snapshot();
            };
            owner.unified_flows.exact_ref(ticket).map_or(
                VaultFlowSnapshot {
                    status: 0,
                    kind: 0,
                    phase: UNIFIED_PHASE_NONE,
                    revision: 0,
                    unique_fragments: 0,
                    expected_fragments: 0,
                    guidance: 0,
                    detected_network: 0,
                    refusal: 0,
                    flags: 0,
                },
                UnifiedFlow::snapshot,
            )
        },
        closed_snapshot,
    )
}

fn closed_snapshot() -> VaultFlowSnapshot {
    VaultFlowSnapshot {
        status: VaultNativeStatus::Internal as u32,
        kind: 0,
        phase: UNIFIED_PHASE_CLOSED,
        revision: 0,
        unique_fragments: 0,
        expected_fragments: 0,
        guidance: 0,
        detected_network: 0,
        refusal: VaultNativeStatus::Internal as u32,
        flags: 0,
    }
}

/// Packed phase/kind/flags snapshot for one native relay call.
#[unsafe(no_mangle)]
pub extern "C" fn vault_unified_flow_state(ticket: u64) -> u32 {
    crate::ffi_guard(
        || {
            let state = vault_unified_flow_snapshot(ticket);
            (state.phase & 0xff) | ((state.kind & 0xff) << 8) | ((state.flags & 0xffff) << 16)
        },
        || UNIFIED_PHASE_CLOSED,
    )
}

/// Packed unique/expected mailbox counts for one native adoption reply.
#[unsafe(no_mangle)]
pub extern "C" fn vault_unified_flow_progress(ticket: u64) -> u64 {
    crate::ffi_guard(
        || {
            let state = vault_unified_flow_snapshot(ticket);
            (u64::from(state.unique_fragments) << 32) | u64::from(state.expected_fragments)
        },
        || 0,
    )
}

/// Consumes the exact selected mailbox revision. Returns one of `FLOW_CONSUME_*`.
#[unsafe(no_mangle)]
pub extern "C" fn vault_flow_consume(ticket: u64, requested: u32) -> u32 {
    crate::ffi_guard(
        || {
            let _network_entry = crate::network_api::entry();
            let Ok(mut owner) = healthy_lock() else {
                return FLOW_CONSUME_ABSENT;
            };
            let Some(flow) = owner.unified_flows.exact(ticket) else {
                return FLOW_CONSUME_ABSENT;
            };
            let Some(mailbox) = flow.mailbox.as_mut() else {
                return FLOW_CONSUME_ABSENT;
            };
            if requested == 0 || requested > mailbox.revision {
                return FLOW_CONSUME_ABSENT;
            }
            if requested < mailbox.revision {
                return FLOW_CONSUME_CHANGED;
            }
            if mailbox.phase == FLOW_FLAG_MAILBOX_SCANNING {
                return FLOW_CONSUME_BUSY;
            }
            if mailbox.retired {
                return FLOW_CONSUME_CHANGED;
            }
            mailbox.consumed = true;
            FLOW_CONSUME_CONSUMED
        },
        || FLOW_CONSUME_ABSENT,
    )
}

/// Value-carrying reports for the selected mailbox and native-side flow
/// failures. Returned effects follow the ordinary lifecycle rules.
#[unsafe(no_mangle)]
pub extern "C" fn vault_unified_report(
    ticket: u64,
    report: u32,
    value: u32,
    extra: u32,
) -> VaultLifecycleResult {
    crate::ffi_guard(
        || {
            let mut result = unified_report(ticket, report, value, extra);
            super::camera::follow_clocked(&mut result);
            result
        },
        || VaultLifecycleResult::fail_closed(crate::VaultNativeStatus::Internal),
    )
}

fn unified_report(ticket: u64, report: u32, value: u32, extra: u32) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    let mut result = VaultLifecycleResult::new(0, 0);
    let Ok(mut owner) = healthy_lock() else {
        result.status = VaultNativeStatus::Internal;
        result.merge_scan(SCAN_SIGNAL_UNIFIED_CHANGED);
        return result;
    };
    report_locked(&mut owner, ticket, report, value, extra, &mut result);
    result
}

fn report_locked(
    owner: &mut ViewingOwner,
    ticket: u64,
    report: u32,
    value: u32,
    extra: u32,
    result: &mut VaultLifecycleResult,
) {
    let Some(flow) = owner.unified_flows.exact(ticket) else {
        result.status = VaultNativeStatus::InvalidHandle;
        return;
    };
    match report {
        FLOW_REPORT_PROGRESS => {
            let Some(mailbox) = flow.mailbox.as_mut() else {
                result.status = VaultNativeStatus::InvalidHandle;
                return;
            };
            let before = mailbox.revision;
            if mailbox.progress(value, extra) && mailbox.revision != before {
                result.merge_scan(SCAN_SIGNAL_UNIFIED_CHANGED);
            }
            if mailbox.contract_fault {
                result.status = VaultNativeStatus::Internal;
            }
        }
        FLOW_REPORT_READY => {
            let Some(mailbox) = flow.mailbox.as_mut() else {
                result.status = VaultNativeStatus::InvalidHandle;
                return;
            };
            let before = mailbox.revision;
            if mailbox.ready(value, extra) && mailbox.revision != before {
                result.merge_scan(SCAN_SIGNAL_UNIFIED_CHANGED);
            }
            if mailbox.contract_fault {
                result.status = VaultNativeStatus::Internal;
            }
        }
        FLOW_REPORT_FAILURE | FLOW_REPORT_REVOKED => {
            let Some(mailbox) = flow.mailbox.as_mut() else {
                result.status = VaultNativeStatus::InvalidHandle;
                return;
            };
            if extra != 0 && !unified_refusal_status(extra) {
                mailbox.contract_fault = true;
                result.status = VaultNativeStatus::Internal;
                return;
            }
            let phase = if report == FLOW_REPORT_FAILURE {
                FLOW_FLAG_MAILBOX_ERROR
            } else {
                FLOW_FLAG_MAILBOX_REVOKED
            };
            let before = (mailbox.revision, mailbox.phase);
            if mailbox.failure(phase, value, extra) && (mailbox.revision, mailbox.phase) != before {
                result.merge_scan(SCAN_SIGNAL_UNIFIED_CHANGED);
            }
            if mailbox.contract_fault {
                result.status = VaultNativeStatus::Internal;
            }
        }
        FLOW_REPORT_FLOW_FAILURE => {
            if flow.open() {
                flow.failure_code = value;
                flow.failure_native = extra;
                result.merge_scan(close_flow_with_code(owner, ticket, value, extra));
            }
        }
        _ => result.status = VaultNativeStatus::InvalidInput,
    }
}

fn selected_absent_json(id: &str, handle: &str, status: &str) -> serde_json::Value {
    serde_json::json!({
        "version": 1,
        "id": id,
        "handle": handle,
        "status": status,
    })
}

/// Complete selected-scan read reply serialized as JSON for the channel.
/// The caller already matched the selected channel id and handle.
///
/// # Safety
/// `id` and `handle` must remain readable for their lengths during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_flow_selected_read(
    ticket: u64,
    id: *const u8,
    id_len: usize,
    handle: *const u8,
    handle_len: usize,
) -> crate::VaultMobileBuffer {
    crate::ffi_guard(
        || {
            let _network_entry = crate::network_api::entry();
            let Some(id) = (unsafe { bounded_utf8(id, id_len, 128) }) else {
                return crate::into_buffer(Vec::new());
            };
            let Some(handle) = (unsafe { bounded_utf8(handle, handle_len, 128) }) else {
                return crate::into_buffer(Vec::new());
            };
            let reply = (|| -> serde_json::Value {
                let Ok(owner) = healthy_lock() else {
                    return selected_absent_json(id, handle, "absent");
                };
                let Some(flow) = owner.unified_flows.exact_ref(ticket) else {
                    return selected_absent_json(id, handle, "absent");
                };
                let state = flow.snapshot();
                if state.status != 0 {
                    return selected_absent_json(id, handle, "absent");
                }
                if state.flags & FLOW_FLAG_MAILBOX_RETIRED != 0 {
                    return selected_absent_json(id, handle, "retired");
                }
                if state.phase == UNIFIED_PHASE_NONE || state.revision == 0 {
                    return selected_absent_json(id, handle, "absent");
                }
                let phase = if state.flags & FLOW_FLAG_MAILBOX_REVOKED != 0 {
                    "revoked"
                } else if state.flags & FLOW_FLAG_MAILBOX_ERROR != 0 {
                    "error"
                } else if state.flags & FLOW_FLAG_MAILBOX_READY != 0 {
                    "scanReady"
                } else {
                    "scanning"
                };
                let mut reply = serde_json::Map::new();
                reply.insert("version".into(), serde_json::json!(1));
                reply.insert("id".into(), serde_json::json!(id));
                reply.insert("handle".into(), serde_json::json!(handle));
                reply.insert("status".into(), serde_json::json!("snapshot"));
                reply.insert("revision".into(), serde_json::json!(state.revision));
                reply.insert("phase".into(), serde_json::json!(phase));
                reply.insert(
                    "consumed".into(),
                    serde_json::json!(state.flags & FLOW_FLAG_CONSUMED != 0),
                );
                if phase == "error" || phase == "revoked" {
                    if phase == "error"
                        && state.refusal != 0
                        && unified_refusal_status(state.refusal)
                    {
                        reply.insert("nativeStatus".into(), serde_json::json!(state.refusal));
                    } else {
                        reply.insert(
                            "code".into(),
                            serde_json::json!(flow_code_name_text(state.guidance)),
                        );
                    }
                } else {
                    reply.insert(
                        "progress".into(),
                        serde_json::json!({
                            "uniqueFragments": state.unique_fragments,
                            "expectedFragments": state.expected_fragments,
                        }),
                    );
                }
                serde_json::Value::Object(reply)
            })();
            crate::into_buffer(serde_json::to_vec(&reply).unwrap_or_default())
        },
        || crate::into_buffer(Vec::new()),
    )
}

fn event_u32(value: Option<&serde_json::Value>) -> Option<u32> {
    match value? {
        serde_json::Value::Number(number) => {
            number.as_u64().and_then(|value| u32::try_from(value).ok())
        }
        _ => None,
    }
}

fn mailbox_error_report(result: &serde_json::Map<String, serde_json::Value>) -> (u32, u32) {
    if result.len() == 1 && result.contains_key("nativeStatus") {
        if let Some(status) = event_u32(result.get("nativeStatus"))
            && unified_refusal_status(status)
        {
            return (FLOW_CODE_NATIVE, status);
        }
        return (FLOW_CODE_NATIVE, 0);
    }
    let code = result
        .get("code")
        .and_then(serde_json::Value::as_str)
        .unwrap_or("native");
    if let Some(flow) = flow_code_for_name(code) {
        return (flow, 0);
    }
    (FLOW_CODE_NATIVE, unified_refusal_status_for_name(code))
}

/// Applies one selected-owner event map serialized as JSON to the Rust mailbox.
/// The caller already matched the event id to the selected channel identity.
///
/// `progress` packs `unique << 32 | expected`, or `u64::MAX` when native has
/// no final ready count to relay.
///
/// The returned `flags` sets `LIFECYCLE_FLAG_SELECTED_MAILBOX` only for a
/// `scanProgress` or `scanReady` event while this exact request's selected
/// mailbox is live and not retired. Native may omit the direct
/// `sharedSpendEvent` only when that bit is set; other phases, including
/// `error`, `revoked` and `cleanupDelayed`, leave it clear.
///
/// # Safety
/// `bytes` and `handle` must remain readable for their lengths during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_flow_selected_event(
    ticket: u64,
    bytes: *const u8,
    len: usize,
    handle: *const u8,
    handle_len: usize,
    progress: u64,
) -> VaultLifecycleResult {
    crate::ffi_guard(
        || {
            // SAFETY: This entry forwards the caller's pointer and length contract.
            let mut result =
                unsafe { flow_selected_event(ticket, bytes, len, handle, handle_len, progress) };
            super::camera::follow_clocked(&mut result);
            result
        },
        || VaultLifecycleResult::fail_closed(crate::VaultNativeStatus::Internal),
    )
}

/// # Safety
/// `bytes` and `handle` must remain readable for their lengths during this call.
unsafe fn flow_selected_event(
    ticket: u64,
    bytes: *const u8,
    len: usize,
    handle: *const u8,
    handle_len: usize,
    progress: u64,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    let mut result = VaultLifecycleResult::new(0, 0);
    let Some(raw) = (unsafe { bounded_utf8(bytes, len, 16 * 1024) }) else {
        result.status = VaultNativeStatus::InvalidInput;
        return result;
    };
    let Some(selected_handle) = (unsafe { bounded_utf8(handle, handle_len, 128) }) else {
        result.status = VaultNativeStatus::InvalidInput;
        return result;
    };
    let Ok(mut event) = serde_json::from_str::<serde_json::Value>(raw) else {
        result.status = VaultNativeStatus::InvalidInput;
        return result;
    };
    let Some(object) = event.as_object() else {
        result.status = VaultNativeStatus::InvalidInput;
        return result;
    };
    if event_u32(object.get("version")) != Some(1)
        || object.get("kind").and_then(serde_json::Value::as_str) != Some("sharedSpend")
        || object
            .get("id")
            .and_then(serde_json::Value::as_str)
            .is_none()
        || object
            .get("phase")
            .and_then(serde_json::Value::as_str)
            .is_none()
    {
        result.status = VaultNativeStatus::InvalidInput;
        return result;
    }
    let phase = object
        .get("phase")
        .and_then(serde_json::Value::as_str)
        .unwrap_or_default()
        .to_owned();
    if phase == "scanReady" && progress != u64::MAX {
        let Some(result_value) = event
            .as_object_mut()
            .and_then(|value| value.get_mut("result"))
            .and_then(serde_json::Value::as_object_mut)
        else {
            result.status = VaultNativeStatus::InvalidInput;
            return result;
        };
        result_value.insert("uniqueFragments".into(), serde_json::json!(progress >> 32));
        result_value.insert(
            "expectedFragments".into(),
            serde_json::json!(progress as u32),
        );
    }
    let Some(object) = event.as_object() else {
        result.status = VaultNativeStatus::InvalidInput;
        return result;
    };
    let Some(result_object) = object.get("result").and_then(serde_json::Value::as_object) else {
        result.status = VaultNativeStatus::InvalidInput;
        return result;
    };
    let (report, value, extra) = match phase.as_str() {
        "scanProgress" => {
            if result_object.len() != 2 {
                (FLOW_REPORT_FAILURE, FLOW_CODE_NATIVE, 0)
            } else {
                match (
                    event_u32(result_object.get("uniqueFragments")),
                    event_u32(result_object.get("expectedFragments")),
                ) {
                    (Some(unique), Some(expected)) => (FLOW_REPORT_PROGRESS, unique, expected),
                    _ => (FLOW_REPORT_FAILURE, FLOW_CODE_NATIVE, 0),
                }
            }
        }
        "scanReady" => {
            if result_object
                .get("handle")
                .and_then(serde_json::Value::as_str)
                != Some(selected_handle)
            {
                return result;
            }
            let Ok(owner) = healthy_lock() else {
                result.status = VaultNativeStatus::Internal;
                return result;
            };
            let Some(flow) = owner.unified_flows.exact_ref(ticket) else {
                result.status = VaultNativeStatus::InvalidHandle;
                return result;
            };
            let state = flow.snapshot();
            let unique =
                event_u32(result_object.get("uniqueFragments")).unwrap_or(state.unique_fragments);
            let expected = event_u32(result_object.get("expectedFragments"))
                .unwrap_or(state.expected_fragments);
            (FLOW_REPORT_READY, unique, expected)
        }
        "error" => {
            let (code, status) = mailbox_error_report(result_object);
            (FLOW_REPORT_FAILURE, code, status)
        }
        "revoked" => (FLOW_REPORT_REVOKED, FLOW_CODE_CANCELLED, 0),
        _ => return result,
    };
    let Ok(mut owner) = healthy_lock() else {
        result.status = VaultNativeStatus::Internal;
        result.merge_scan(SCAN_SIGNAL_UNIFIED_CHANGED);
        return result;
    };
    if owner.unified_flows.exact_ref(ticket).is_none() {
        result.status = VaultNativeStatus::InvalidHandle;
        return result;
    }
    report_locked(&mut owner, ticket, report, value, extra, &mut result);
    if matches!(phase.as_str(), "scanProgress" | "scanReady")
        && owner
            .unified_flows
            .exact_ref(ticket)
            .and_then(|flow| flow.mailbox.as_ref())
            .is_some_and(Mailbox::live)
    {
        result.flags |= LIFECYCLE_FLAG_SELECTED_MAILBOX;
    }
    result
}

fn close_flow_with_code(
    owner: &mut ViewingOwner,
    ticket: u64,
    code: u32,
    native_status: u32,
) -> u32 {
    let refusal =
        if code == FLOW_CODE_STORAGE || native_status == VaultNativeStatus::Internal as u32 {
            VaultNativeStatus::Internal
        } else {
            VaultNativeStatus::Ok
        };
    let effects = close_flow(owner, refusal, false, code);
    if let Some(flow) = owner.unified_flows.exact(ticket) {
        flow.failure_code = code;
        flow.failure_native = native_status;
        if native_status != 0 {
            flow.refusal = native_status;
        }
    }
    effects
}

fn unified_failure_name(status: u32) -> &'static str {
    match status {
        1 => "invalid_input",
        2 | 6 => "cancelled",
        3 => "binding_mismatch",
        4 => "busy",
        5 => "expired",
        7 | 14 | 15 => "unavailable",
        8 => "signing_failed",
        9 => "storage",
        11 => "network_mismatch",
        13 => "resource_limit",
        19 => "unsupported_address",
        20 => "consensus_branch_expiry",
        21 => "one_time_address_verification_disabled",
        22 => "unsupported_request",
        23 => "unsupported_version",
        26 => "round_continuation_unavailable",
        27 => "external_sapling_recipient",
        28 => "orchard_inflow",
        29 => "sapling_new_funds",
        30 => "mixed_purpose",
        31 => "expiry_out_of_range",
        34 => "multiple_external_recipients",
        35 => "retired_request",
        _ => "native",
    }
}

fn ios_failure_result(refusal: u32) -> serde_json::Value {
    if unified_refusal_status(refusal) {
        return serde_json::json!({"nativeStatus": refusal});
    }
    let code = match refusal {
        2 | 6 => "cancelled",
        4 => "busy",
        5 => "expired",
        7 | 14 | 15 => "unavailable",
        9 => "storage",
        _ => "native",
    };
    serde_json::json!({"code": code})
}

/// One flow change notification serialized as JSON: the event map to publish
/// and/or the new selected-mailbox hint revision. A repeated read returns none.
#[unsafe(no_mangle)]
pub extern "C" fn vault_flow_notice(ticket: u64) -> crate::VaultMobileBuffer {
    crate::ffi_guard(
        || notice_buffer(ticket, false),
        || crate::into_buffer(Vec::new()),
    )
}

/// iOS-formatted notification; refusals keep the native status form.
#[unsafe(no_mangle)]
pub extern "C" fn vault_flow_notice_ios(ticket: u64) -> crate::VaultMobileBuffer {
    crate::ffi_guard(
        || notice_buffer(ticket, true),
        || crate::into_buffer(Vec::new()),
    )
}

fn notice_buffer(ticket: u64, ios: bool) -> crate::VaultMobileBuffer {
    let _network_entry = crate::network_api::entry();
    let Ok(mut owner) = healthy_lock() else {
        return crate::into_buffer(Vec::new());
    };
    let Some(flow) = owner.unified_flows.exact(ticket) else {
        return crate::into_buffer(Vec::new());
    };
    let snapshot = flow.snapshot();
    let mut notice = serde_json::Map::new();
    if snapshot.phase == UNIFIED_PHASE_SCANNING
        && (FLOW_CODE_UNSUPPORTED_QR..=FLOW_CODE_ADDRESS_TOO_LONG_UNAVAILABLE_NETWORK)
            .contains(&snapshot.guidance)
        && flow.notice_guidance != Some((snapshot.guidance, snapshot.detected_network))
    {
        flow.notice_guidance = Some((snapshot.guidance, snapshot.detected_network));
        notice.insert(
            "event".into(),
            serde_json::json!({
                "phase": "unsupported",
                "result": {
                    "code": flow_code_name_text(snapshot.guidance),
                    "detectedNetwork": if snapshot.detected_network == 0 {
                        serde_json::Value::Null
                    } else {
                        serde_json::json!(match snapshot.detected_network {
                            1 => "mainnet",
                            2 => "testnet",
                            3 => "regtest",
                            _ => "",
                        })
                    },
                },
            }),
        );
    } else if snapshot.phase == UNIFIED_PHASE_CANDIDATE && !flow.notice_candidate {
        flow.notice_candidate = true;
        notice.insert(
            "event".into(),
            serde_json::json!({"phase": "candidate", "result": {}}),
        );
    } else if (snapshot.phase == UNIFIED_PHASE_CLOSING || snapshot.phase == UNIFIED_PHASE_DRAINED)
        && (snapshot.refusal != 0 || snapshot.guidance != FLOW_CODE_NONE)
        && !(snapshot.refusal == 0 && snapshot.guidance == FLOW_CODE_CANCELLED)
        && !flow.notice_error
    {
        flow.notice_error = true;
        let result = if ios {
            if snapshot.refusal != 0 {
                ios_failure_result(snapshot.refusal)
            } else {
                serde_json::json!({"code": flow_code_name_text(snapshot.guidance)})
            }
        } else if snapshot.refusal != 0 && snapshot.refusal != 24 {
            serde_json::json!({"code": unified_failure_name(snapshot.refusal)})
        } else {
            serde_json::json!({"code": flow_code_name_text(snapshot.guidance)})
        };
        notice.insert(
            "event".into(),
            serde_json::json!({"phase": "error", "result": result}),
        );
    }
    let hinted = flow.mailbox.as_ref().and_then(|mailbox| {
        (mailbox.flags() & FLOW_FLAG_MAILBOX_RETIRED == 0
            && snapshot.phase != UNIFIED_PHASE_NONE
            && mailbox.revision > flow.hinted_revision)
            .then_some(mailbox.revision)
    });
    if let Some(revision) = hinted {
        flow.hinted_revision = revision;
        notice.insert("hint".into(), serde_json::json!(revision));
    }
    crate::into_buffer(serde_json::to_vec(&serde_json::Value::Object(notice)).unwrap_or_default())
}

#[cfg(test)]
pub(crate) const TEST_FRONT: u32 = VAULT_FACT_DEVICE_SAFE | VAULT_FACT_FOREGROUND;

/// Test-only: starts a unified flow and feeds one fragment through the same
/// classification and camera-fenced events native uses. Returns the ticket in
/// whatever phase the event flow reached.
#[cfg(test)]
pub(crate) fn test_begin_unified(fragment: Option<&str>) -> u64 {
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
