//! The one receive-address check: scan, camera stop, verification and close.
//!
//! Native reports what happened to its camera, worker and screen, and runs the
//! effects this returns. The flow is named by the work ticket native already
//! registered, and native alone ends that ticket. The session keeps the lease
//! and the candidate bytes; this keeps the one phase, its deadline and what
//! the close still waits for.

use super::{admission::*, lifecycle::*, private_work::*, *};
use crate::{SessionState, address_api, native_api};

/// A scan begins. The ticket is live `VAULT_WORK_ADDRESS_SCAN` work.
pub const LIFECYCLE_SCAN_START: u32 = 32;
/// The capture closed and drained.
pub const LIFECYCLE_CAMERA_CLOSED: u32 = 33;
pub const LIFECYCLE_ADDRESS_VERIFY: u32 = 34;
/// The user leaves. Every other way out is `FLOW_END`.
pub const LIFECYCLE_SCAN_CANCEL: u32 = 35;
pub const LIFECYCLE_FLOW_END: u32 = 36;
/// A camera effect could not run.
pub const LIFECYCLE_WORK_FAILED: u32 = 37;
/// The verify worker returned, with or without a result. The cleanup-fault
/// fact says native could not decode it.
pub const LIFECYCLE_WORK_DONE: u32 = 38;
/// Dart confirmed that the closed check is off screen.
pub const LIFECYCLE_HIDDEN: u32 = 39;
/// `FLOW_RETIRE` ran. The cleanup-fault fact says it did not confirm.
pub const LIFECYCLE_EFFECTS_DONE: u32 = 40;

/// Close the capture, then report `CAMERA_CLOSED`.
pub const LIFECYCLE_EFFECT_CAMERA_CLOSE: u32 = 1 << 17;
/// Call [`vault_address_verify`] on a worker, then report `WORK_DONE`.
pub const LIFECYCLE_EFFECT_ADDRESS_VERIFY: u32 = 1 << 18;
/// Cover the scene. A deliberate cancel of a healthy check omits this.
pub const LIFECYCLE_EFFECT_FLOW_COVER: u32 = 1 << 19;
/// Drop the result, revoke the screen and clear the camera, then report
/// `EFFECTS_DONE`.
pub const LIFECYCLE_EFFECT_FLOW_RETIRE: u32 = 1 << 20;
/// Read the snapshot and answer whoever it settles.
pub const SCAN_SIGNAL_FLOW_CHANGED: u32 = 1 << 21;

/// No such flow.
pub const FLOW_NONE: u32 = 0;
pub const FLOW_SCANNING: u32 = 1;
pub const FLOW_STOPPING: u32 = 2;
pub const FLOW_CANDIDATE: u32 = 3;
pub const FLOW_VERIFYING: u32 = 4;
pub const FLOW_PRESENTING: u32 = 5;
/// Native still owes its effects or its worker.
pub const FLOW_CLOSING: u32 = 6;
/// Only the hidden acknowledgement is missing.
pub const FLOW_DRAINED: u32 = 7;
/// Native may release the storage root. Ending the ticket removes the flow.
pub const FLOW_CLOSED: u32 = 8;

pub(super) const CLOSE_EFFECTS: u32 = LIFECYCLE_EFFECT_FLOW_COVER | LIFECYCLE_EFFECT_FLOW_RETIRE;

/// One read-only flow view. The address check uses `phase` and `refusal`;
/// the unified flow also publishes its candidate kind, guidance, selected
/// mailbox and flags. It holds no address, request bytes or token.
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct VaultFlowSnapshot {
    pub status: u32,
    pub kind: u32,
    pub phase: u32,
    pub revision: u32,
    pub unique_fragments: u32,
    pub expected_fragments: u32,
    pub guidance: u32,
    pub detected_network: u32,
    pub refusal: u32,
    pub flags: u32,
}

struct AddressFlow {
    ticket: u64,
    handle: VaultNativeToken,
    network: NetworkId,
    phase: u32,
    /// `Ok` closes as a plain cancel.
    refusal: VaultNativeStatus,
    expires: u64,
    /// Native owes `WORK_DONE`.
    worker: bool,
    claimed: bool,
    outcome: Option<VaultNativeStatus>,
    covered: bool,
    /// Native confirmed `FLOW_RETIRE`.
    retired: bool,
    hidden: bool,
}

impl AddressFlow {
    fn open(&self) -> bool {
        self.phase < FLOW_CLOSING
    }
}

#[derive(Default)]
pub(super) struct AddressFlows {
    current: Option<AddressFlow>,
    /// A result never reached native, so its effects are due again.
    resend: bool,
}

impl AddressFlows {
    pub(super) fn occupied(&self) -> bool {
        self.current.is_some()
    }

    fn exact(&mut self, ticket: u64) -> Option<&mut AddressFlow> {
        self.current.as_mut().filter(|flow| flow.ticket == ticket)
    }

    pub(super) fn has_ticket(&self, ticket: u64) -> bool {
        self.current
            .as_ref()
            .is_some_and(|flow| flow.ticket == ticket)
    }

    /// Milliseconds until a running verification expires.
    pub(super) fn wake(&self, now_ms: u64) -> Option<u64> {
        self.current
            .as_ref()
            .filter(|flow| flow.phase == FLOW_VERIFYING)
            .map(|flow| flow.expires.saturating_sub(now_ms).max(1))
    }
}

/// Whether `ticket` may carry a new flow of this kind.
pub(crate) fn admits(owner: &ViewingOwner, ticket: u64, kind: u32) -> bool {
    owner
        .scans
        .address_flows
        .current
        .as_ref()
        .is_none_or(|flow| flow.phase == FLOW_CLOSED)
        && owner.lifecycle.private_work.live(ticket)
        && owner.lifecycle.private_work.kinds_of(&[ticket]) == 1 << kind
}

/// Installs the flow that owns `handle` from now on.
pub(crate) fn install(owner: &mut ViewingOwner, ticket: u64, handle: VaultNativeToken, phase: u32) {
    owner.scans.address_flows.current = Some(AddressFlow {
        ticket,
        handle,
        network: selected_network(),
        phase,
        refusal: VaultNativeStatus::Ok,
        expires: 0,
        worker: false,
        claimed: false,
        outcome: None,
        covered: false,
        retired: false,
        hidden: false,
    });
}

/// Takes the exact session, so its candidate is erased after the locks.
fn take_session(handle: &VaultNativeToken) -> Result<SessionState, VaultNativeStatus> {
    native_api::with_owner(|session| match &session.state {
        SessionState::Address(current) if current.handle == handle.bytes => {
            std::mem::take(&mut session.state)
        }
        _ => SessionState::Idle,
    })
}

/// Refusals that mean a broken contract rather than an ordinary failure.
fn faults(refusal: VaultNativeStatus) -> bool {
    !matches!(
        refusal,
        VaultNativeStatus::Ok
            | VaultNativeStatus::InvalidInput
            | VaultNativeStatus::HybridNotSupported
            | VaultNativeStatus::InvalidHandle
            | VaultNativeStatus::Pending
            | VaultNativeStatus::Expired
            | VaultNativeStatus::Unavailable
            | VaultNativeStatus::ViewingUnavailable
            | VaultNativeStatus::ViewingStale
    )
}

/// Closes an open flow at once and returns its effects. Nothing here waits for
/// native: the caller drops the returned session after the locks.
fn close(owner: &mut ViewingOwner, refusal: VaultNativeStatus, cover: bool) -> (u32, SessionState) {
    let Some(ticket) = owner
        .scans
        .address_flows
        .current
        .as_ref()
        .map(|flow| flow.ticket)
    else {
        return (0, SessionState::Idle);
    };
    let (refusal, session) = {
        let flow = owner
            .scans
            .address_flows
            .current
            .as_mut()
            .expect("validated address flow");
        let (refusal, session) = match take_session(&flow.handle) {
            Ok(session) => (refusal, session),
            Err(status) => (status, SessionState::Idle),
        };
        flow.phase = FLOW_CLOSING;
        flow.refusal = refusal;
        flow.covered = cover || faults(refusal);
        (refusal, session)
    };
    let covered = owner
        .scans
        .address_flows
        .current
        .as_ref()
        .is_some_and(|flow| flow.covered);
    if faults(refusal) {
        owner
            .lifecycle
            .session_control
            .report_work_fault(1 << VAULT_WORK_ADDRESS_SCAN);
    }
    if let Some(epoch) = super::camera::epoch(owner, ticket) {
        super::camera::close_owned(owner, ticket, epoch, refusal);
    }
    let effects = if covered {
        CLOSE_EFFECTS
    } else {
        LIFECYCLE_EFFECT_FLOW_RETIRE
    };
    (effects, session)
}

/// Why an open flow may not go on, if anything. `Ok` is a plain cancel.
fn interruption(owner: &ViewingOwner, ticket: u64, facts: u32) -> Option<VaultNativeStatus> {
    if owner.lifecycle.session_control.cleanup_faulted() {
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
    if !admits(owner, ticket, VAULT_WORK_ADDRESS_SCAN) {
        return Err(VaultNativeStatus::Pending);
    }
    super::camera::register(
        owner,
        ticket,
        super::camera::VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS,
    )?;
    let handle = match native_api::with_owner(|session| session.address_begin(Instant::now())) {
        Ok(Ok(handle)) => handle,
        Ok(Err(status)) => {
            if let Some(epoch) = super::camera::epoch(owner, ticket) {
                super::camera::close_owned(owner, ticket, epoch, VaultNativeStatus::Ok);
            }
            return Err(status);
        }
        Err(status) => {
            if let Some(epoch) = super::camera::epoch(owner, ticket) {
                super::camera::close_owned(owner, ticket, epoch, VaultNativeStatus::Ok);
            }
            return Err(status);
        }
    };
    install(owner, ticket, handle, FLOW_SCANNING);
    Ok(())
}

/// One flow event. A stale or foreign ticket changes nothing and locks nothing.
pub(super) fn event_locked(
    owner: Option<&mut ViewingOwner>,
    post: &mut super::lifecycle::PostLockActions,
    event: u32,
    now_ms: u64,
    facts: u32,
    ticket: u64,
) -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult::new(0, 0);
    let Some(owner) = owner else {
        // Native must still conceal what it shows. Its report asks for no more.
        result.status = VaultNativeStatus::Internal;
        result.merge_scan(SCAN_SIGNAL_FLOW_CHANGED);
        if event != LIFECYCLE_EFFECTS_DONE {
            result.merge_scan(CLOSE_EFFECTS);
        }
        return result;
    };
    if event == LIFECYCLE_SCAN_START {
        match start(owner, facts, ticket) {
            Ok(()) => {}
            Err(status) => result.status = status,
        }
        return result;
    }
    let session = step(owner, event, now_ms, facts, ticket, &mut result);
    if result.effects & LIFECYCLE_EFFECT_ADDRESS_VERIFY != 0 {
        wait(owner, now_ms, &mut result);
    }
    post.session = Some(session);
    result
}

#[cfg(test)]
pub(super) fn event(event: u32, now_ms: u64, facts: u32, arg: u64) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    let mut post = super::lifecycle::PostLockActions::default();
    let mut owner = healthy_lock().ok();
    event_locked(owner.as_deref_mut(), &mut post, event, now_ms, facts, arg)
}

fn step(
    owner: &mut ViewingOwner,
    event: u32,
    now_ms: u64,
    facts: u32,
    ticket: u64,
    result: &mut VaultLifecycleResult,
) -> SessionState {
    let interruption = interruption(owner, ticket, facts);
    let native_fault = facts & VAULT_FACT_CLEANUP_FAULT != 0;
    let Some(flow) = owner.scans.address_flows.exact(ticket) else {
        result.status = VaultNativeStatus::InvalidHandle;
        return SessionState::Idle;
    };
    // The refusal to close with, and whether the close covers the scene.
    let mut ends = None;
    match event {
        LIFECYCLE_CAMERA_CLOSED if flow.phase == FLOW_STOPPING => match interruption {
            Some(refusal) => ends = Some((refusal, true)),
            None => flow.phase = FLOW_CANDIDATE,
        },
        LIFECYCLE_ADDRESS_VERIFY if flow.phase == FLOW_CANDIDATE => match interruption {
            Some(refusal) => ends = Some((refusal, true)),
            None => {
                flow.phase = FLOW_VERIFYING;
                flow.expires = now_ms.saturating_add(120_000);
                flow.worker = true;
                result.merge_scan(LIFECYCLE_EFFECT_ADDRESS_VERIFY);
            }
        },
        LIFECYCLE_SCAN_CANCEL if flow.open() => {
            ends = Some((VaultNativeStatus::Ok, interruption.is_some()));
        }
        LIFECYCLE_FLOW_END if flow.open() => ends = Some((VaultNativeStatus::Ok, true)),
        LIFECYCLE_FLOW_END if !flow.covered => {
            flow.covered = true;
            result.merge_scan(LIFECYCLE_EFFECT_FLOW_COVER);
        }
        LIFECYCLE_WORK_FAILED if flow.open() => {
            ends = Some((VaultNativeStatus::InvalidHandle, true));
        }
        LIFECYCLE_WORK_DONE if flow.worker => {
            flow.worker = false;
            if flow.phase == FLOW_VERIFYING {
                let refusal = if native_fault {
                    Some(VaultNativeStatus::Internal)
                } else if interruption.is_some() {
                    interruption
                } else if now_ms >= flow.expires {
                    Some(VaultNativeStatus::Expired)
                } else {
                    match flow.outcome {
                        Some(VaultNativeStatus::Ok) => None,
                        Some(status) => Some(status),
                        // The worker never reached the check.
                        None => Some(VaultNativeStatus::InvalidHandle),
                    }
                };
                match refusal {
                    Some(refusal) => {
                        ends = Some((refusal, refusal != VaultNativeStatus::InvalidInput))
                    }
                    None => {
                        flow.phase = FLOW_PRESENTING;
                        result.merge_scan(SCAN_SIGNAL_FLOW_CHANGED);
                    }
                }
            }
        }
        LIFECYCLE_EFFECTS_DONE if !flow.open() => flow.retired = true,
        LIFECYCLE_HIDDEN if !flow.open() => flow.hidden = true,
        LIFECYCLE_SCAN_CANCEL | LIFECYCLE_FLOW_END | LIFECYCLE_WORK_FAILED => {}
        _ => result.status = VaultNativeStatus::Pending,
    }
    let session = match ends {
        Some((refusal, cover)) => {
            let (effects, session) = close(owner, refusal, cover);
            result.merge_scan(effects);
            session
        }
        None => SessionState::Idle,
    };
    let fault = native_fault || owner.lifecycle.session_control.cleanup_faulted();
    settle(owner, fault, result);
    session
}

/// Moves a closing flow on once native owes nothing more. A fault seen on the
/// way covers a check whose deliberate cancel had skipped the plate.
fn settle(owner: &mut ViewingOwner, fault: bool, result: &mut VaultLifecycleResult) {
    let Some(flow) = owner
        .scans
        .address_flows
        .current
        .as_mut()
        .filter(|flow| !flow.open())
    else {
        return;
    };
    if fault {
        flow.refusal = VaultNativeStatus::Internal;
        if !std::mem::replace(&mut flow.covered, true) {
            result.merge_scan(LIFECYCLE_EFFECT_FLOW_COVER);
        }
        owner
            .lifecycle
            .session_control
            .report_work_fault(1 << VAULT_WORK_ADDRESS_SCAN);
    }
    if flow.phase == FLOW_CLOSING && flow.retired && !flow.worker {
        flow.phase = FLOW_DRAINED;
        result.merge_scan(SCAN_SIGNAL_FLOW_CHANGED);
    }
    if flow.phase == FLOW_DRAINED && flow.hidden {
        flow.phase = FLOW_CLOSED;
        result.merge_scan(SCAN_SIGNAL_FLOW_CHANGED);
    }
}

/// Every other lifecycle event ends with this. It closes a flow whose ticket
/// that event retired or whose deadline passed, and repeats lost effects.
pub(super) fn follow_locked(
    owner: &mut crate::viewing_api::ViewingOwner,
    post: &mut super::lifecycle::PostLockActions,
    now_ms: u64,
    result: &mut VaultLifecycleResult,
) {
    let resend = std::mem::take(&mut owner.scans.address_flows.resend);
    if resend {
        result.merge_scan(SCAN_SIGNAL_FLOW_CHANGED);
    }
    let Some(flow) = owner.scans.address_flows.current.as_ref() else {
        return;
    };
    let refusal = if !owner.lifecycle.private_work.live(flow.ticket) {
        Some(VaultNativeStatus::Ok)
    } else if flow.phase == FLOW_VERIFYING && now_ms >= flow.expires {
        Some(VaultNativeStatus::Expired)
    } else {
        None
    };
    let session = match refusal {
        // Lost effects leave native in an unknown place, so start over.
        _ if resend && flow.open() => close(owner, VaultNativeStatus::Internal, true),
        _ if resend => (CLOSE_EFFECTS, SessionState::Idle),
        Some(refusal) if flow.open() => close(owner, refusal, true),
        _ => return,
    };
    result.merge_scan(session.0);
    post.session = Some(session.1);
}

/// The ticket's every resource drained, so no flow can outlive it.
pub(super) fn ended(owner: &mut ViewingOwner, ticket: u64) -> SessionState {
    if owner.scans.address_flows.exact(ticket).is_none() {
        return SessionState::Idle;
    }
    owner
        .scans
        .address_flows
        .current
        .take()
        .and_then(|flow| take_session(&flow.handle).ok())
        .unwrap_or_default()
}

/// Leaves the session of the current flow on its own.
#[cfg(test)]
pub(crate) fn detach_for_test() -> Option<VaultNativeToken> {
    let mut owner = owner().lock().unwrap();
    owner
        .scans
        .address_flows
        .current
        .take()
        .map(|flow| flow.handle)
}

/// JNI could not deliver a result. The next event repeats what it asked for.
#[cfg(any(test, target_os = "android"))]
pub(super) fn undelivered(owner: &mut ViewingOwner) {
    let flows = &mut owner.scans.address_flows;
    flows.resend = true;
    if let Some(flow) = flows.current.as_mut().filter(|flow| !flow.claimed) {
        flow.worker = false;
    }
}

/// JNI could not deliver a verified result, so it can no longer be shown.
#[cfg(any(test, target_os = "android"))]
pub(crate) fn result_undelivered(ticket: u64) -> VaultNativeStatus {
    let session = healthy_lock().and_then(|mut owner| {
        let flow = owner
            .scans
            .address_flows
            .exact(ticket)
            .ok_or(VaultNativeStatus::InvalidHandle)?;
        flow.outcome = Some(VaultNativeStatus::Internal);
        take_session(&flow.handle)
    });
    session.err().unwrap_or(VaultNativeStatus::Ok)
}

/// Reads one flow. A poisoned owner reads as drained, so every waiter hears
/// the storage failure.
fn empty_snapshot(phase: u32, refusal: u32) -> VaultFlowSnapshot {
    VaultFlowSnapshot {
        status: 0,
        kind: 0,
        phase,
        revision: 0,
        unique_fragments: 0,
        expected_fragments: 0,
        guidance: 0,
        detected_network: 0,
        refusal,
        flags: 0,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_flow_snapshot(ticket: u64) -> VaultFlowSnapshot {
    crate::ffi_guard(
        || {
            let Ok(mut owner) = healthy_lock() else {
                return empty_snapshot(FLOW_DRAINED, VaultNativeStatus::Internal as u32);
            };
            if let Some(flow) = owner.scans.address_flows.exact(ticket) {
                return VaultFlowSnapshot {
                    phase: flow.phase,
                    refusal: flow.refusal as u32,
                    ..empty_snapshot(0, 0)
                };
            }
            if let Some(snapshot) = owner.scans.unified_flows.snapshot(ticket) {
                return snapshot;
            }
            empty_snapshot(FLOW_NONE, 0)
        },
        || empty_snapshot(FLOW_DRAINED, VaultNativeStatus::Internal as u32),
    )
}

#[cfg(test)]
thread_local! {
    static CLASSIFICATION_FAULT_FOR_TEST: std::cell::Cell<Option<VaultNativeStatus>> =
        const { std::cell::Cell::new(None) };
}

/// One decoded QR text for a scanning flow. Anything that is not an exact
/// address leaves it scanning. The first address is copied here, closes the
/// camera and is never asked for again.
/// # Safety
/// `bytes` must be readable and unchanged for `len` bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_flow_fragment(
    ticket: u64,
    bytes: *const u8,
    len: usize,
) -> VaultLifecycleResult {
    crate::ffi_guard(
        || {
            // SAFETY: This entry forwards the caller's pointer and length contract.
            let mut result = unsafe { flow_fragment(ticket, bytes, len) };
            super::camera::follow_clocked(&mut result);
            if result.reply == 0 {
                result.reply = super::camera::VAULT_CAMERA_FRAME_IGNORED;
            }
            result
        },
        || VaultLifecycleResult::fail_closed(crate::VaultNativeStatus::Internal),
    )
}

/// # Safety
/// `bytes` must be readable and unchanged for `len` bytes during this call.
unsafe fn flow_fragment(ticket: u64, bytes: *const u8, len: usize) -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult::new(0, 0);
    if bytes.is_null() {
        result.reply = super::camera::VAULT_CAMERA_FRAME_IGNORED;
        return result;
    }
    let unified = healthy_lock().ok().is_some_and(|owner| {
        !owner.scans.address_flows.has_ticket(ticket)
            && super::unified_flow::owns_ticket(&owner, ticket)
    });
    if unified {
        if len > crate::MAX_ADDRESS_SCAN_INPUT_BYTES {
            return super::unified_flow::fragment_too_large(ticket);
        }
        // SAFETY: The caller contract keeps the bounded region readable for `len` bytes.
        let input = unsafe { std::slice::from_raw_parts(bytes, len) };
        return super::unified_flow::fragment_for_epoch(ticket, input, None);
    }
    // SAFETY: The caller contract keeps the region readable for `len` bytes.
    let input = if len == 0 {
        &[][..]
    } else {
        unsafe { std::slice::from_raw_parts(bytes, len) }
    };
    fragment_bytes(ticket, input, None)
}

/// One decoded address candidate against the exact flow ticket and, when
/// provided, its live camera consumer epoch.
pub(super) fn fragment_bytes(
    ticket: u64,
    bytes: &[u8],
    epoch: Option<u64>,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    let mut result = VaultLifecycleResult::new(0, 0);
    // A PIR prefix can be refused without retaining an oversized candidate.
    if bytes.is_empty()
        || bytes.len() > crate::MAX_ADDRESS_SCAN_INPUT_BYTES
        || (bytes.len() > address_api::MAX_CANDIDATE_BYTES
            && !vizor_vault_core::address_check::is_pir_address(bytes))
    {
        result.reply = super::camera::VAULT_CAMERA_FRAME_IGNORED;
        return result;
    }
    if !bytes.iter().all(u8::is_ascii_graphic) {
        result.reply = super::camera::VAULT_CAMERA_FRAME_IGNORED;
        return result;
    }
    let recognized = {
        #[cfg(test)]
        if let Some(status) = CLASSIFICATION_FAULT_FOR_TEST.with(|fault| fault.get()) {
            Err(status)
        } else {
            catch_unwind(|| address_api::candidate(bytes).map(|_| ()))
                .unwrap_or(Err(VaultNativeStatus::Internal))
        }
        #[cfg(not(test))]
        {
            catch_unwind(|| address_api::candidate(bytes).map(|_| ()))
                .unwrap_or(Err(VaultNativeStatus::Internal))
        }
    };
    let invalid_input = recognized == Err(VaultNativeStatus::InvalidInput);
    let candidate = if recognized.is_err() {
        Zeroizing::new(Vec::new())
    } else {
        Zeroizing::new(bytes.to_vec())
    };
    let Ok(mut owner) = healthy_lock() else {
        if invalid_input {
            result.reply = super::camera::VAULT_CAMERA_FRAME_IGNORED;
            return result;
        }
        result.status = VaultNativeStatus::Internal;
        result.merge_scan(CLOSE_EFFECTS | SCAN_SIGNAL_FLOW_CHANGED);
        return result;
    };
    // The camera admission this frame passed already read the foreground.
    let Some(flow_handle) = owner
        .scans
        .address_flows
        .exact(ticket)
        .filter(|flow| flow.phase == FLOW_SCANNING)
        .map(|flow| flow.handle.clone())
    else {
        if !invalid_input {
            result.status = VaultNativeStatus::InvalidHandle;
        }
        result.reply = super::camera::VAULT_CAMERA_FRAME_IGNORED;
        return result;
    };
    let interruption = interruption(&owner, ticket, VAULT_FACT_FOREGROUND);
    let reply = super::camera::frame_reply(
        &owner,
        ticket,
        super::camera::VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS,
        epoch,
        false,
    );
    let admitted = reply == super::camera::VAULT_CAMERA_FRAME_PROGRESS
        || reply == super::camera::VAULT_CAMERA_FRAME_TERMINAL;
    if invalid_input {
        result.reply = if interruption.is_none() && admitted {
            super::camera::VAULT_CAMERA_FRAME_PROGRESS
        } else {
            super::camera::VAULT_CAMERA_FRAME_IGNORED
        };
        return result;
    }
    if interruption.is_none() && !admitted {
        result.reply = reply;
        return result;
    }
    let refusal = match (interruption, recognized) {
        (Some(refusal), _) => Err(refusal),
        (
            None,
            Err(status @ (VaultNativeStatus::Internal | VaultNativeStatus::HybridNotSupported)),
        ) => Err(status),
        (None, Err(_)) => Err(VaultNativeStatus::InvalidHandle),
        (None, Ok(())) => {
            native_api::with_owner(|session| session.address_candidate(&flow_handle, candidate))
                .and_then(|kept| kept)
        }
    };
    let session = match refusal {
        Ok(()) => {
            if let Some(flow) = owner.scans.address_flows.exact(ticket) {
                flow.phase = FLOW_STOPPING;
            }
            result.reply = super::camera::VAULT_CAMERA_FRAME_TERMINAL;
            if let Some(epoch) = super::camera::epoch(&owner, ticket) {
                super::camera::close_owned(&mut owner, ticket, epoch, VaultNativeStatus::Ok);
            }
            SessionState::Idle
        }
        Err(refusal) => {
            let (effects, session) = close(
                &mut owner,
                refusal,
                interruption.is_some() || refusal != VaultNativeStatus::InvalidInput,
            );
            result.merge_scan(effects);
            result.reply = super::camera::VAULT_CAMERA_FRAME_PROGRESS;
            session
        }
    };
    drop(owner);
    drop(session);
    result
}

/// Runs `ADDRESS_VERIFY` on a native worker against the candidate this flow
/// keeps. Derivation holds no lock; a flow that closes meanwhile stops it and
/// refuses its late result.
#[unsafe(no_mangle)]
pub extern "C" fn vault_address_verify(ticket: u64) -> address_api::VaultAddressVerificationResult {
    crate::ffi_guard(
        || {
            let claimed = healthy_lock().and_then(|mut owner| {
                let flow = owner
                    .scans
                    .address_flows
                    .exact(ticket)
                    .filter(|flow| flow.phase == FLOW_VERIFYING && !flow.claimed)
                    .ok_or(VaultNativeStatus::InvalidHandle)?;
                flow.claimed = true;
                let candidate = native_api::with_owner(|session| {
                    session.address_take_candidate(&flow.handle)
                })??;
                Ok((flow.handle.clone(), flow.network, candidate))
            });
            let (handle, network, candidate) = match claimed {
                Ok(claimed) => claimed,
                Err(status) => return address_api::VaultAddressVerificationResult::failure(status),
            };
            let mut result = address_api::verify(&handle, &candidate);
            drop(candidate);
            let expected = match network {
                NetworkId::Mainnet => 1,
                NetworkId::Testnet => 2,
            };
            if result.status == VaultNativeStatus::Ok && result.active_network != expected {
                result = address_api::VaultAddressVerificationResult::failure(
                    VaultNativeStatus::NetworkMismatch,
                );
            }
            if let Ok(mut owner) = healthy_lock()
                && let Some(flow) = owner.scans.address_flows.exact(ticket)
            {
                flow.outcome = Some(result.status);
            }
            result
        },
        || address_api::VaultAddressVerificationResult::failure(crate::VaultNativeStatus::Internal),
    )
}

#[cfg(test)]
mod tests;
