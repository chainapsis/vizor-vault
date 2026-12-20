//! Camera slot and physical capture owner.
//!
//! Native keeps only OS effects: CameraX/AVFoundation configuration, preview
//! attachment, decoders, torch hardware, chunk drains and the real host
//! release. This module owns the one process-wide camera slot, the camera id
//! (separate from work tickets), the physical capture phase, consumer epoch,
//! pause/resume/fence/rebind/first-frame/close ordering, hidden/root release,
//! the two fault kinds and the start budget. Native reports facts through the
//! camera events and executes the snapshot actions in order.
//!
//! A returned reply is authoritative for that call. Native acceptance never
//! reads the live phase again to decide whether the reply won.
//!
//! The 10 s start budget ends at `CAMERA_OPENED` or the `WAKE` that proves it
//! expired; waiting between `CAMERA_OPENED` and `CAMERA_STREAMING` has no
//! limit. Every snapshot action must be safe to execute twice: a repeat can
//! arrive before its acknowledgement, native executes the snapshot actions in
//! order and acknowledges the snapshot revision, and an old or unknown
//! acknowledgement is ignored, never an error.
//!
//! `CAMERA_CHANGED` asks native to read `vault_camera_snapshot(0)` and run its
//! actions. `CAMERA_CLOSE` means close whatever camera this process holds
//! without reading the snapshot; it repeats until `CAMERA_CAPTURE_CLOSED`.

use super::{
    address_flow::LIFECYCLE_EFFECT_CAMERA_CLOSE, admission::*, auto_lock::AutoLockEvent,
    lifecycle::*, *,
};
use crate::round_api::{RoundRetirement, RoundScanHandle};
use sha2::{Digest, Sha256};

/// Native reports that the view asked to start capture. `arg` is the camera id.
pub const LIFECYCLE_CAMERA_START: u32 = 57;
/// Native bound/configured the physical capture. `arg` is the camera id.
pub const LIFECYCLE_CAMERA_OPENED: u32 = 58;
/// Preview frames are streaming. `arg` is the camera id.
pub const LIFECYCLE_CAMERA_STREAMING: u32 = 59;
/// The fenced source queue reached quiescence. `arg` is the camera id.
pub const LIFECYCLE_CAMERA_FENCED: u32 = 60;
/// The endpoint finished rebinding to the selected consumer. `arg` is the camera id.
pub const LIFECYCLE_CAMERA_REBOUND: u32 = 61;
/// Native released the opaque host after the hidden receipt. `arg` is the camera id.
pub const LIFECYCLE_CAMERA_RELEASED: u32 = 62;
/// The view/host is gone. It counts as hidden because Dart can no longer ack.
pub const LIFECYCLE_CAMERA_DISPOSED: u32 = 63;
/// Physical capture closed and all admitted app work drained. `arg` is the camera id.
pub const LIFECYCLE_CAMERA_CAPTURE_CLOSED: u32 = 64;
/// The app rendered the frozen capture hidden. `arg` is the camera id.
pub const LIFECYCLE_CAMERA_HIDDEN: u32 = 65;
/// A camera effect failed. `arg` is the camera id; `VAULT_FACT_CLEANUP_FAULT`
/// escalates it to a sticky cleanup fault, otherwise it is an ordinary close
/// (or a handoff fault while the slot is in `HANDOFF`).
pub const LIFECYCLE_CAMERA_WORK_FAILED: u32 = 66;
/// Acknowledges the current camera action revision. `arg` packs the camera id
/// in the low 32 bits and the acknowledged revision in the high 32 bits. An old
/// or unknown acknowledgement is ignored, never an error.
pub const LIFECYCLE_CAMERA_EFFECTS_DONE: u32 = 67;

/// Native reads `vault_camera_snapshot(0)` and executes the snapshot actions in
/// order (run, pause, resume, fence, rebind, first_frame, torch, release_host),
/// then acknowledges with [`LIFECYCLE_CAMERA_EFFECTS_DONE`].
pub const SCAN_SIGNAL_CAMERA_CHANGED: u32 = 1 << 29;

pub const VAULT_CAMERA_PHASE_NONE: u32 = 0;
/// Flow registered by work ticket; no view/capture exists yet. Closing it
/// completes inside Rust.
pub const VAULT_CAMERA_PHASE_REGISTERED: u32 = 1;
/// View reserved; camera id issued; waiting for `CAMERA_START`.
pub const VAULT_CAMERA_PHASE_RESERVED: u32 = 2;
/// Start accepted; the 10 s budget runs until `CAMERA_OPENED`.
pub const VAULT_CAMERA_PHASE_STARTING: u32 = 3;
pub const VAULT_CAMERA_PHASE_OPENED: u32 = 4;
pub const VAULT_CAMERA_PHASE_STREAMING: u32 = 5;
pub const VAULT_CAMERA_PHASE_PAUSED: u32 = 6;
pub const VAULT_CAMERA_PHASE_FENCING: u32 = 7;
pub const VAULT_CAMERA_PHASE_FENCED: u32 = 8;
/// Consumer rebound to the selected purpose; ingress stays closed until
/// `SELECTION_SEEN`.
pub const VAULT_CAMERA_PHASE_HANDOFF: u32 = 9;
pub const VAULT_CAMERA_PHASE_ACTIVE: u32 = 10;
pub const VAULT_CAMERA_PHASE_CLOSING: u32 = 11;
pub const VAULT_CAMERA_PHASE_CLOSED: u32 = 12;
pub const VAULT_CAMERA_PHASE_RELEASING: u32 = 13;
/// Failed handoff; released only after proven close, hidden and host release.
pub const VAULT_CAMERA_PHASE_HANDOFF_FAULT: u32 = 14;
/// Cleanup fault; sticky until process end.
pub const VAULT_CAMERA_PHASE_CLEANUP_FAULT: u32 = 15;

pub const VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS: u32 = 1;
pub const VAULT_CAMERA_PURPOSE_UNIFIED: u32 = 2;
pub const VAULT_CAMERA_PURPOSE_REQUEST_REVIEW: u32 = 3;

/// Actions are bits executed in the order listed by [`VAULT_CAMERA_ACTION_RUN`] ..
/// [`VAULT_CAMERA_ACTION_RELEASE_HOST`].
pub const VAULT_CAMERA_ACTION_RUN: u32 = 1;
pub const VAULT_CAMERA_ACTION_PAUSE: u32 = 1 << 1;
pub const VAULT_CAMERA_ACTION_RESUME: u32 = 1 << 2;
pub const VAULT_CAMERA_ACTION_FENCE: u32 = 1 << 3;
pub const VAULT_CAMERA_ACTION_REBIND: u32 = 1 << 4;
pub const VAULT_CAMERA_ACTION_FIRST_FRAME: u32 = 1 << 5;
pub const VAULT_CAMERA_ACTION_TORCH: u32 = 1 << 6;
pub const VAULT_CAMERA_ACTION_RELEASE_HOST: u32 = 1 << 7;

pub const VAULT_CAMERA_FAULT_NONE: u32 = 0;
pub const VAULT_CAMERA_FAULT_HANDOFF: u32 = 1;
pub const VAULT_CAMERA_FAULT_CLEANUP: u32 = 2;

/// Explicit frame outcome/reply returned by the Rust frame owner. `IGNORED`,
/// `PAUSED`, `PROGRESS` and `TERMINAL` keep the S8c frame reply meanings;
/// `BUSY`, `DUPLICATE`, `UNSUPPORTED`, `FATAL` and `ERROR` are explicit
/// policy outcomes.
pub const VAULT_CAMERA_FRAME_IGNORED: u32 = 1;
pub const VAULT_CAMERA_FRAME_PAUSED: u32 = 2;
pub const VAULT_CAMERA_FRAME_PROGRESS: u32 = 3;
pub const VAULT_CAMERA_FRAME_TERMINAL: u32 = 4;
pub const VAULT_CAMERA_FRAME_BUSY: u32 = 5;
pub const VAULT_CAMERA_FRAME_DUPLICATE: u32 = 6;
pub const VAULT_CAMERA_FRAME_UNSUPPORTED: u32 = 7;
pub const VAULT_CAMERA_FRAME_FATAL: u32 = 8;
pub const VAULT_CAMERA_FRAME_ERROR: u32 = 9;

pub const VAULT_CAMERA_FRAME_ERROR_NONE: u32 = 0;
pub const VAULT_CAMERA_FRAME_ERROR_INVALID_FRAME: u32 = 1;
pub const VAULT_CAMERA_FRAME_ERROR_RESOURCE_LIMIT: u32 = 2;
pub const VAULT_CAMERA_FRAME_ERROR_NATIVE: u32 = 3;

pub const VAULT_CAMERA_FRAME_DELIVERY_DELIVERED: u32 = 1;
pub const VAULT_CAMERA_FRAME_DELIVERY_FAILED: u32 = 2;

/// The S8d frame input bridge mirrors the bounded native scan result cap.
/// Frame policy still enforces the much smaller fragment limit below it.
pub(crate) const MAX_CAMERA_FRAME_INPUT_BYTES: usize = 128 * 1024;

/// Keeps the generated limit table and native tests on one value.
pub const CAMERA_START_MS: u64 = 10_000;
const CAMERA_CLOSE_WAKE_BASE_MS: u64 = 100;
const CAMERA_CLOSE_WAKE_MAX_MS: u64 = 5_000;

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct VaultCameraSnapshot {
    /// Camera id; zero while no capture exists (`REGISTERED` or no slot).
    pub ticket: u64,
    pub consumer_epoch: u64,
    pub phase: u32,
    pub purpose: u32,
    pub actions: u32,
    pub refusal: u32,
    pub revision: u32,
    pub fault: u32,
}

/// One S8d frame policy result. The first seven fields match
/// [`VaultLifecycleResult`] so native applies the same lifecycle driver.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct VaultCameraFrameResult {
    /// Lifecycle/frame status; flow outcomes carry the flow status.
    pub status: u32,
    pub effects: u32,
    pub dirty_owners: u32,
    pub reply: u32,
    pub flags: u32,
    pub ticket: u64,
    pub wake_ms: u64,
    /// Explicit `VAULT_CAMERA_FRAME_*` outcome, zero only for an unset result.
    pub outcome: u32,
    /// Explicit `VAULT_CAMERA_FRAME_ERROR_*` for `FATAL`.
    pub error: u32,
    /// Round intake `VaultNativeStatus` for `ERROR`.
    pub error_status: u32,
    /// Admitted `VAULT_CAMERA_PURPOSE_*` or zero before admission.
    pub purpose: u32,
    /// Exact in-flight delivery claim; native acknowledges with
    /// `vault_camera_frame_delivered` after it applies/emits the outcome.
    pub claim: u64,
    pub unique_fragments: u32,
    pub expected_fragments: u32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct FrameClaim {
    token: u64,
    epoch: u64,
    purpose: u32,
    owner_ticket: u64,
}

struct Slot {
    camera_id: u32,
    owner_ticket: u64,
    purpose: u32,
    view_id: Option<i64>,
    phase: u32,
    actions: u32,
    revision: u32,
    refusal: VaultNativeStatus,
    fault: u32,
    consumer_epoch: u64,
    start_deadline: u64,
    close_pending: bool,
    close_wait: bool,
    close_step: u32,
    closed: bool,
    hidden: bool,
    opened: bool,
    streamed: bool,
    first_frame_issued: bool,
    run_acked: bool,
    paused_from: Option<u32>,
    rebound: bool,
    selection_pending: bool,
    resend: bool,
    round_scan: Option<RoundScanHandle>,
    start_refused: bool,
    frame_claim: Option<FrameClaim>,
    frame_hash: Option<[u8; 32]>,
    frame_seq: u32,
}

impl Slot {
    fn new(owner_ticket: u64, purpose: u32) -> Self {
        Self {
            camera_id: 0,
            owner_ticket,
            purpose,
            view_id: None,
            phase: VAULT_CAMERA_PHASE_REGISTERED,
            actions: 0,
            revision: 0,
            refusal: VaultNativeStatus::Ok,
            fault: VAULT_CAMERA_FAULT_NONE,
            consumer_epoch: 0,
            start_deadline: 0,
            close_pending: false,
            close_wait: false,
            close_step: 0,
            closed: false,
            hidden: false,
            opened: false,
            streamed: false,
            first_frame_issued: false,
            run_acked: false,
            paused_from: None,
            rebound: false,
            selection_pending: false,
            resend: false,
            round_scan: None,
            start_refused: false,
            frame_claim: None,
            frame_hash: None,
            frame_seq: 0,
        }
    }

    fn snapshot(&self) -> VaultCameraSnapshot {
        VaultCameraSnapshot {
            ticket: u64::from(self.camera_id),
            consumer_epoch: self.consumer_epoch,
            phase: self.phase,
            purpose: self.purpose,
            actions: self.actions,
            refusal: self.refusal as u32,
            revision: self.revision,
            fault: self.fault,
        }
    }

    fn bump_revision(&mut self) {
        self.revision = self.revision.saturating_add(1).max(1);
    }

    fn add_actions(&mut self, bits: u32) {
        if bits & !self.actions != 0 {
            self.actions |= bits;
            self.bump_revision();
        }
    }

    fn remove_actions(&mut self, bits: u32) {
        if self.actions & bits != 0 {
            self.actions &= !bits;
            self.bump_revision();
        }
    }

    fn clear_actions(&mut self) {
        self.remove_actions(u32::MAX);
    }

    fn reset_frame(&mut self) {
        self.frame_claim = None;
        self.frame_hash = None;
    }

    fn supports_pause(&self) -> bool {
        matches!(
            self.purpose,
            VAULT_CAMERA_PURPOSE_UNIFIED | VAULT_CAMERA_PURPOSE_REQUEST_REVIEW
        )
    }

    fn live(&self) -> bool {
        self.phase != VAULT_CAMERA_PHASE_REGISTERED && self.phase != VAULT_CAMERA_PHASE_NONE
    }

    fn running(&self) -> bool {
        matches!(
            self.phase,
            VAULT_CAMERA_PHASE_STREAMING | VAULT_CAMERA_PHASE_ACTIVE
        )
    }

    fn issue_first_frame(&mut self) {
        if !self.first_frame_issued {
            self.add_actions(VAULT_CAMERA_ACTION_FIRST_FRAME | VAULT_CAMERA_ACTION_TORCH);
        }
    }

    fn begin_close(&mut self, refusal: VaultNativeStatus) {
        self.start_deadline = 0;
        self.run_acked = false;
        self.paused_from = None;
        self.selection_pending = false;
        self.resend = false;
        self.start_refused = false;
        self.clear_actions();
        self.reset_frame();
        self.refusal = refusal;
        self.close_pending = true;
        self.close_wait = true;
        self.close_step = 0;
        self.bump_revision();
        self.phase = match self.fault {
            VAULT_CAMERA_FAULT_CLEANUP => VAULT_CAMERA_PHASE_CLEANUP_FAULT,
            VAULT_CAMERA_FAULT_HANDOFF => VAULT_CAMERA_PHASE_HANDOFF_FAULT,
            _ => VAULT_CAMERA_PHASE_CLOSING,
        };
    }

    fn issue_release_host(&mut self) {
        if self.fault == VAULT_CAMERA_FAULT_CLEANUP || !self.closed || !self.hidden {
            return;
        }
        self.phase = VAULT_CAMERA_PHASE_RELEASING;
        self.add_actions(VAULT_CAMERA_ACTION_RELEASE_HOST);
    }

    fn ensure_close(&mut self, refusal: VaultNativeStatus) {
        if self.fault == VAULT_CAMERA_FAULT_CLEANUP {
            self.phase = VAULT_CAMERA_PHASE_CLEANUP_FAULT;
            self.start_deadline = 0;
            self.paused_from = None;
            self.selection_pending = false;
            self.clear_actions();
            if !self.closed && !self.close_pending {
                self.close_pending = true;
                self.close_wait = true;
                self.close_step = 0;
                self.bump_revision();
            }
            return;
        }
        if self.closed {
            if self.hidden {
                self.issue_release_host();
            }
            return;
        }
        if self.close_pending
            || matches!(
                self.phase,
                VAULT_CAMERA_PHASE_CLOSING
                    | VAULT_CAMERA_PHASE_HANDOFF_FAULT
                    | VAULT_CAMERA_PHASE_CLOSED
            )
        {
            self.start_deadline = 0;
            self.paused_from = None;
            self.selection_pending = false;
            self.clear_actions();
            if self.refusal == VaultNativeStatus::Ok
                && refusal != VaultNativeStatus::Ok
                && self.fault == VAULT_CAMERA_FAULT_NONE
            {
                self.refusal = refusal;
            }
            if self.phase == VAULT_CAMERA_PHASE_CLOSED {
                self.closed = true;
                if self.hidden {
                    self.issue_release_host();
                }
            } else if self.fault == VAULT_CAMERA_FAULT_HANDOFF {
                self.phase = VAULT_CAMERA_PHASE_HANDOFF_FAULT;
            } else {
                self.phase = VAULT_CAMERA_PHASE_CLOSING;
            }
            return;
        }
        self.begin_close(refusal);
    }

    fn cleanup_fault(&mut self) {
        self.fault = VAULT_CAMERA_FAULT_CLEANUP;
        self.phase = VAULT_CAMERA_PHASE_CLEANUP_FAULT;
        self.refusal = VaultNativeStatus::Internal;
        self.start_deadline = 0;
        self.paused_from = None;
        self.selection_pending = false;
        self.resend = false;
        self.start_refused = false;
        self.clear_actions();
        self.reset_frame();
        self.close_wait = false;
        self.close_step = 0;
        self.bump_revision();
        if !self.closed {
            self.close_pending = true;
        }
    }

    fn handoff_fault(&mut self) {
        if self.fault == VAULT_CAMERA_FAULT_CLEANUP {
            return;
        }
        self.fault = VAULT_CAMERA_FAULT_HANDOFF;
        self.phase = VAULT_CAMERA_PHASE_HANDOFF_FAULT;
        self.refusal = VaultNativeStatus::Unavailable;
        self.start_deadline = 0;
        self.paused_from = None;
        self.selection_pending = false;
        self.resend = false;
        self.start_refused = false;
        self.clear_actions();
        self.reset_frame();
        self.close_wait = true;
        self.close_step = 0;
        self.bump_revision();
        if !self.closed {
            self.close_pending = true;
        }
    }

    fn pause(&mut self) {
        if !self.supports_pause() {
            if self.fault != VAULT_CAMERA_FAULT_CLEANUP && !self.closed {
                self.ensure_close(VaultNativeStatus::Ok);
            }
            return;
        }
        let Some(current) = Some(self.phase).filter(|phase| {
            matches!(
                *phase,
                VAULT_CAMERA_PHASE_STARTING
                    | VAULT_CAMERA_PHASE_OPENED
                    | VAULT_CAMERA_PHASE_STREAMING
                    | VAULT_CAMERA_PHASE_FENCING
                    | VAULT_CAMERA_PHASE_FENCED
                    | VAULT_CAMERA_PHASE_HANDOFF
                    | VAULT_CAMERA_PHASE_ACTIVE
            )
        }) else {
            return;
        };
        self.paused_from = Some(current);
        self.phase = VAULT_CAMERA_PHASE_PAUSED;
        self.start_deadline = 0;
        self.reset_frame();
        self.remove_actions(VAULT_CAMERA_ACTION_RUN);
        self.remove_actions(VAULT_CAMERA_ACTION_RESUME);
        self.remove_actions(VAULT_CAMERA_ACTION_FIRST_FRAME);
        self.add_actions(VAULT_CAMERA_ACTION_PAUSE | VAULT_CAMERA_ACTION_TORCH);
    }

    fn resume(&mut self, now_ms: u64) {
        if self.phase != VAULT_CAMERA_PHASE_PAUSED {
            return;
        }
        let Some(from) = self.paused_from.take() else {
            return;
        };
        self.reset_frame();
        self.remove_actions(VAULT_CAMERA_ACTION_PAUSE);
        let mut next = from;
        if next == VAULT_CAMERA_PHASE_STARTING {
            if self.streamed {
                next = VAULT_CAMERA_PHASE_STREAMING;
            } else if self.opened {
                next = VAULT_CAMERA_PHASE_OPENED;
            }
        } else if next == VAULT_CAMERA_PHASE_OPENED && self.streamed {
            next = VAULT_CAMERA_PHASE_STREAMING;
        }
        self.phase = next;
        if next == VAULT_CAMERA_PHASE_STARTING {
            self.start_deadline = now_ms.saturating_add(CAMERA_START_MS);
            if self.run_acked {
                self.add_actions(VAULT_CAMERA_ACTION_RESUME | VAULT_CAMERA_ACTION_TORCH);
            } else {
                self.add_actions(VAULT_CAMERA_ACTION_RUN | VAULT_CAMERA_ACTION_TORCH);
            }
        } else {
            if next == VAULT_CAMERA_PHASE_STREAMING || next == VAULT_CAMERA_PHASE_ACTIVE {
                self.issue_first_frame();
            }
            self.add_actions(VAULT_CAMERA_ACTION_RESUME | VAULT_CAMERA_ACTION_TORCH);
        }
    }

    fn expire_start(&mut self, now_ms: u64) {
        if self.phase == VAULT_CAMERA_PHASE_STARTING
            && self.start_deadline != 0
            && now_ms >= self.start_deadline
        {
            self.begin_close(VaultNativeStatus::Expired);
        }
    }

    fn logical_phase(&self) -> Option<u32> {
        if self.phase == VAULT_CAMERA_PHASE_PAUSED {
            self.paused_from
        } else {
            Some(self.phase)
        }
    }

    fn set_phase(&mut self, next: u32) {
        if self.phase == VAULT_CAMERA_PHASE_PAUSED {
            self.paused_from = Some(next);
        } else {
            self.phase = next;
        }
    }

    fn on_start(&mut self, now_ms: u64, facts: u32) -> VaultNativeStatus {
        if facts & VAULT_FACT_FOREGROUND == 0 {
            if self.phase == VAULT_CAMERA_PHASE_RESERVED {
                self.start_refused = true;
            }
            return VaultNativeStatus::ViewingStale;
        }
        match self.phase {
            VAULT_CAMERA_PHASE_RESERVED => {
                self.phase = VAULT_CAMERA_PHASE_STARTING;
                self.start_deadline = now_ms.saturating_add(CAMERA_START_MS);
                self.run_acked = false;
                self.resend = false;
                self.start_refused = false;
                self.add_actions(VAULT_CAMERA_ACTION_RUN);
                VaultNativeStatus::Ok
            }
            VAULT_CAMERA_PHASE_STARTING
            | VAULT_CAMERA_PHASE_OPENED
            | VAULT_CAMERA_PHASE_STREAMING
            | VAULT_CAMERA_PHASE_PAUSED
            | VAULT_CAMERA_PHASE_FENCING
            | VAULT_CAMERA_PHASE_FENCED
            | VAULT_CAMERA_PHASE_HANDOFF
            | VAULT_CAMERA_PHASE_ACTIVE => VaultNativeStatus::Ok,
            _ => VaultNativeStatus::Pending,
        }
    }

    fn on_opened(&mut self) -> VaultNativeStatus {
        match self.phase {
            VAULT_CAMERA_PHASE_RESERVED => VaultNativeStatus::Pending,
            VAULT_CAMERA_PHASE_STARTING => {
                self.start_deadline = 0;
                self.opened = true;
                self.phase = VAULT_CAMERA_PHASE_OPENED;
                VaultNativeStatus::Ok
            }
            VAULT_CAMERA_PHASE_OPENED
            | VAULT_CAMERA_PHASE_STREAMING
            | VAULT_CAMERA_PHASE_FENCING
            | VAULT_CAMERA_PHASE_FENCED
            | VAULT_CAMERA_PHASE_HANDOFF
            | VAULT_CAMERA_PHASE_ACTIVE => {
                self.start_deadline = 0;
                self.opened = true;
                VaultNativeStatus::Ok
            }
            VAULT_CAMERA_PHASE_PAUSED => {
                self.start_deadline = 0;
                self.opened = true;
                VaultNativeStatus::Ok
            }
            // Late facts after a close, handoff failure or cleanup fault never
            // reopen capture or permit a first frame.
            _ => VaultNativeStatus::Ok,
        }
    }

    fn on_streaming(&mut self) -> VaultNativeStatus {
        match self.phase {
            VAULT_CAMERA_PHASE_RESERVED => VaultNativeStatus::Pending,
            VAULT_CAMERA_PHASE_STARTING => {
                self.start_deadline = 0;
                self.opened = true;
                self.streamed = true;
                self.phase = VAULT_CAMERA_PHASE_STREAMING;
                self.issue_first_frame();
                VaultNativeStatus::Ok
            }
            VAULT_CAMERA_PHASE_OPENED => {
                self.start_deadline = 0;
                self.opened = true;
                self.streamed = true;
                self.phase = VAULT_CAMERA_PHASE_STREAMING;
                self.issue_first_frame();
                VaultNativeStatus::Ok
            }
            VAULT_CAMERA_PHASE_STREAMING | VAULT_CAMERA_PHASE_ACTIVE => {
                self.start_deadline = 0;
                self.opened = true;
                self.streamed = true;
                self.issue_first_frame();
                VaultNativeStatus::Ok
            }
            VAULT_CAMERA_PHASE_PAUSED => {
                self.start_deadline = 0;
                self.opened = true;
                self.streamed = true;
                VaultNativeStatus::Ok
            }
            VAULT_CAMERA_PHASE_FENCING | VAULT_CAMERA_PHASE_FENCED | VAULT_CAMERA_PHASE_HANDOFF => {
                self.start_deadline = 0;
                self.opened = true;
                self.streamed = true;
                VaultNativeStatus::Ok
            }
            _ => VaultNativeStatus::Ok,
        }
    }

    fn on_fenced(&mut self) -> VaultNativeStatus {
        match self.logical_phase() {
            Some(VAULT_CAMERA_PHASE_FENCING) => {
                self.remove_actions(VAULT_CAMERA_ACTION_FENCE);
                self.set_phase(VAULT_CAMERA_PHASE_FENCED);
                VaultNativeStatus::Ok
            }
            Some(VAULT_CAMERA_PHASE_FENCED) => {
                self.remove_actions(VAULT_CAMERA_ACTION_FENCE);
                VaultNativeStatus::Ok
            }
            _ => VaultNativeStatus::Pending,
        }
    }

    fn apply_selection(&mut self) {
        let paused = self.phase == VAULT_CAMERA_PHASE_PAUSED;
        self.reset_frame();
        self.set_phase(VAULT_CAMERA_PHASE_ACTIVE);
        if !paused && self.streamed && !self.first_frame_issued {
            self.issue_first_frame();
        }
    }

    fn on_rebound(&mut self) -> VaultNativeStatus {
        match self.logical_phase() {
            Some(VAULT_CAMERA_PHASE_HANDOFF) => {
                self.remove_actions(VAULT_CAMERA_ACTION_REBIND);
                self.rebound = true;
                if self.selection_pending {
                    self.selection_pending = false;
                    self.apply_selection();
                }
                VaultNativeStatus::Ok
            }
            Some(VAULT_CAMERA_PHASE_ACTIVE) => {
                self.remove_actions(VAULT_CAMERA_ACTION_REBIND);
                self.rebound = true;
                VaultNativeStatus::Ok
            }
            _ => VaultNativeStatus::Pending,
        }
    }

    fn finish_closed(&mut self) {
        self.reset_frame();
        self.close_pending = false;
        self.close_wait = false;
        self.close_step = 0;
        self.closed = true;
        self.start_deadline = 0;
        self.run_acked = false;
        self.paused_from = None;
        self.selection_pending = false;
        self.resend = false;
        if self.fault == VAULT_CAMERA_FAULT_CLEANUP {
            self.phase = VAULT_CAMERA_PHASE_CLEANUP_FAULT;
            return;
        }
        if self.hidden {
            self.issue_release_host();
        } else if self.fault == VAULT_CAMERA_FAULT_HANDOFF {
            self.phase = VAULT_CAMERA_PHASE_HANDOFF_FAULT;
        } else {
            self.phase = VAULT_CAMERA_PHASE_CLOSED;
        }
    }

    fn on_closed(&mut self) -> VaultNativeStatus {
        match self.phase {
            VAULT_CAMERA_PHASE_CLEANUP_FAULT => {
                self.closed = true;
                self.close_pending = false;
                self.close_wait = false;
                self.close_step = 0;
                VaultNativeStatus::Ok
            }
            VAULT_CAMERA_PHASE_CLOSING
            | VAULT_CAMERA_PHASE_CLOSED
            | VAULT_CAMERA_PHASE_RELEASING
            | VAULT_CAMERA_PHASE_HANDOFF_FAULT => {
                if self.close_pending || !self.closed {
                    self.finish_closed();
                }
                VaultNativeStatus::Ok
            }
            VAULT_CAMERA_PHASE_REGISTERED | VAULT_CAMERA_PHASE_NONE => VaultNativeStatus::Pending,
            _ => {
                // A spontaneous physical close still moves the slot into the
                // exact close/hidden/release path rather than leaving it live.
                self.clear_actions();
                self.start_deadline = 0;
                self.paused_from = None;
                self.finish_closed();
                VaultNativeStatus::Ok
            }
        }
    }

    fn on_hidden_or_disposed(&mut self) -> VaultNativeStatus {
        self.hidden = true;
        if self.fault == VAULT_CAMERA_FAULT_CLEANUP {
            self.phase = VAULT_CAMERA_PHASE_CLEANUP_FAULT;
            if !self.closed && !self.close_pending {
                self.close_pending = true;
                self.bump_revision();
            }
            return VaultNativeStatus::Ok;
        }
        if self.closed {
            self.issue_release_host();
            return VaultNativeStatus::Ok;
        }
        if self.close_pending
            || matches!(
                self.phase,
                VAULT_CAMERA_PHASE_CLOSING
                    | VAULT_CAMERA_PHASE_CLOSED
                    | VAULT_CAMERA_PHASE_HANDOFF_FAULT
            )
        {
            self.start_deadline = 0;
            self.paused_from = None;
            self.clear_actions();
            if self.fault == VAULT_CAMERA_FAULT_HANDOFF {
                self.phase = VAULT_CAMERA_PHASE_HANDOFF_FAULT;
            } else {
                self.phase = VAULT_CAMERA_PHASE_CLOSING;
            }
            return VaultNativeStatus::Ok;
        }
        let refusal = self.refusal;
        self.begin_close(refusal);
        VaultNativeStatus::Ok
    }

    fn on_released(&mut self) -> VaultNativeStatus {
        if self.fault == VAULT_CAMERA_FAULT_CLEANUP {
            self.phase = VAULT_CAMERA_PHASE_CLEANUP_FAULT;
            return VaultNativeStatus::Ok;
        }
        if self.phase != VAULT_CAMERA_PHASE_RELEASING {
            return VaultNativeStatus::Pending;
        }
        self.clear_actions();
        self.close_pending = false;
        VaultNativeStatus::Ok
    }

    fn on_work_failed(&mut self, facts: u32) -> VaultNativeStatus {
        if self.fault == VAULT_CAMERA_FAULT_CLEANUP {
            return VaultNativeStatus::Ok;
        }
        if facts & VAULT_FACT_CLEANUP_FAULT != 0 {
            self.cleanup_fault();
            return VaultNativeStatus::Ok;
        }
        if self.logical_phase() == Some(VAULT_CAMERA_PHASE_HANDOFF) {
            self.handoff_fault();
            return VaultNativeStatus::Ok;
        }
        if matches!(
            self.phase,
            VAULT_CAMERA_PHASE_CLOSING
                | VAULT_CAMERA_PHASE_CLOSED
                | VAULT_CAMERA_PHASE_RELEASING
                | VAULT_CAMERA_PHASE_HANDOFF_FAULT
        ) {
            self.ensure_close(VaultNativeStatus::Unavailable);
            return VaultNativeStatus::Ok;
        }
        self.ensure_close(VaultNativeStatus::Unavailable);
        VaultNativeStatus::Ok
    }

    fn fence(&mut self) -> bool {
        if !matches!(
            self.logical_phase(),
            Some(VAULT_CAMERA_PHASE_OPENED | VAULT_CAMERA_PHASE_STREAMING)
        ) || self.purpose != VAULT_CAMERA_PURPOSE_UNIFIED
            || self.fault != VAULT_CAMERA_FAULT_NONE
            || self.close_pending
        {
            return false;
        }
        self.start_deadline = 0;
        self.reset_frame();
        self.set_phase(VAULT_CAMERA_PHASE_FENCING);
        self.add_actions(VAULT_CAMERA_ACTION_FENCE);
        true
    }

    fn handoff(&mut self, from_epoch: u64, selected_purpose: u32) -> bool {
        if self.logical_phase() != Some(VAULT_CAMERA_PHASE_FENCED)
            || self.purpose != VAULT_CAMERA_PURPOSE_UNIFIED
            || self.fault != VAULT_CAMERA_FAULT_NONE
            || self.close_pending
            || self.consumer_epoch != from_epoch
            || selected_purpose != VAULT_CAMERA_PURPOSE_REQUEST_REVIEW
            || self.consumer_epoch == u64::MAX
        {
            return false;
        }
        self.purpose = selected_purpose;
        self.consumer_epoch += 1;
        self.reset_frame();
        self.rebound = false;
        self.selection_pending = false;
        self.set_phase(VAULT_CAMERA_PHASE_HANDOFF);
        self.start_deadline = 0;
        self.remove_actions(VAULT_CAMERA_ACTION_FENCE);
        self.add_actions(VAULT_CAMERA_ACTION_REBIND);
        true
    }

    fn selection_seen(&mut self, epoch: u64) -> bool {
        if self.logical_phase() != Some(VAULT_CAMERA_PHASE_HANDOFF)
            || self.fault != VAULT_CAMERA_FAULT_NONE
            || self.close_pending
            || self.consumer_epoch != epoch
        {
            return false;
        }
        if !self.rebound {
            self.selection_pending = true;
            return true;
        }
        self.selection_pending = false;
        self.apply_selection();
        true
    }

    fn frame_admitted(&self, ticket: u64, purpose: u32, epoch: Option<u64>) -> bool {
        self.live()
            && self.owner_ticket == ticket
            && self.purpose == purpose
            && self.fault == VAULT_CAMERA_FAULT_NONE
            && !self.close_pending
            && self.running()
            && epoch.is_none_or(|value| value == self.consumer_epoch)
    }
}

#[derive(Default)]
pub(super) struct CameraOwner {
    slot: Option<Slot>,
    next_camera_id: u32,
}

impl CameraOwner {
    pub(super) fn occupied(&self) -> bool {
        self.slot.is_some()
    }

    fn snapshot(&self, camera: u64) -> VaultCameraSnapshot {
        let Some(slot) = self.slot.as_ref() else {
            return VaultCameraSnapshot::default();
        };
        if camera == 0 {
            return slot.snapshot();
        }
        if camera > u64::from(u32::MAX)
            || slot.camera_id == 0
            || u64::from(slot.camera_id) != camera
        {
            return VaultCameraSnapshot::default();
        }
        slot.snapshot()
    }

    #[cfg(test)]
    pub(super) fn close_for_test(&mut self) {
        if let Some(slot) = self.slot.as_mut()
            && slot.fault != VAULT_CAMERA_FAULT_CLEANUP
            && slot.live()
            && !slot.closed
        {
            slot.ensure_close(VaultNativeStatus::Ok);
        }
    }

    /// A detach or user Lock closes any held capture and releases a
    /// registered slot without native work. A cleanup fault stays sticky.
    pub(super) fn close_for_lifecycle(&mut self) {
        if self.slot.as_ref().is_some_and(|slot| {
            slot.fault != VAULT_CAMERA_FAULT_CLEANUP && slot.phase == VAULT_CAMERA_PHASE_REGISTERED
        }) {
            self.slot = None;
            return;
        }
        let Some(slot) = self.slot.as_mut() else {
            return;
        };
        if slot.fault == VAULT_CAMERA_FAULT_CLEANUP || !slot.live() || slot.closed {
            return;
        }
        slot.ensure_close(VaultNativeStatus::Ok);
    }

    fn pending_effects(&self) -> u32 {
        let Some(slot) = self.slot.as_ref() else {
            return 0;
        };
        let mut effects = 0;
        if slot.actions != 0 || slot.resend {
            effects |= SCAN_SIGNAL_CAMERA_CHANGED;
        }
        if slot.close_pending {
            effects |= LIFECYCLE_EFFECT_CAMERA_CLOSE;
        }
        effects
    }

    pub(super) fn wake(&self, now_ms: u64) -> Option<u64> {
        let slot = self.slot.as_ref()?;
        if !slot.live() {
            return None;
        }
        if slot.close_pending && slot.fault != VAULT_CAMERA_FAULT_CLEANUP && slot.close_wait {
            let shift = slot.close_step.min(6);
            let delay = CAMERA_CLOSE_WAKE_BASE_MS
                .saturating_mul(1u64 << shift)
                .min(CAMERA_CLOSE_WAKE_MAX_MS);
            return Some(delay.max(2));
        }
        if slot.phase == VAULT_CAMERA_PHASE_STARTING && slot.start_deadline != 0 {
            return Some(slot.start_deadline.saturating_sub(now_ms).max(1));
        }
        None
    }

    pub(super) fn has_wait(&self) -> bool {
        self.slot.as_ref().is_some_and(|slot| {
            slot.close_pending
                || (slot.phase == VAULT_CAMERA_PHASE_STARTING && slot.start_deadline != 0)
        })
    }

    pub(super) fn observe(&mut self, event: AutoLockEvent, now_ms: u64, lock: bool) {
        let close_registered = self.slot.as_ref().is_some_and(|slot| {
            slot.phase == VAULT_CAMERA_PHASE_REGISTERED
                && (lock || matches!(event, AutoLockEvent::Background | AutoLockEvent::LockNow))
        });
        if close_registered {
            self.slot = None;
            return;
        }
        let Some(slot) = self.slot.as_mut() else {
            return;
        };
        if !slot.live() {
            return;
        }
        if lock {
            if slot.fault != VAULT_CAMERA_FAULT_CLEANUP && !slot.closed {
                slot.ensure_close(VaultNativeStatus::Ok);
            }
            return;
        }
        match event {
            AutoLockEvent::Inactive => {
                if !slot.supports_pause() {
                    if slot.fault != VAULT_CAMERA_FAULT_CLEANUP && !slot.closed {
                        slot.ensure_close(VaultNativeStatus::Ok);
                    }
                } else {
                    slot.pause();
                }
            }
            AutoLockEvent::Active => {
                if slot.phase == VAULT_CAMERA_PHASE_RESERVED && slot.start_refused {
                    slot.resend = true;
                }
                slot.resume(now_ms);
            }
            AutoLockEvent::Background | AutoLockEvent::LockNow => {
                if slot.fault != VAULT_CAMERA_FAULT_CLEANUP && !slot.closed {
                    slot.ensure_close(VaultNativeStatus::Ok);
                }
            }
            AutoLockEvent::Wake => {
                if slot.close_pending && slot.fault != VAULT_CAMERA_FAULT_CLEANUP && slot.close_wait
                {
                    slot.close_step = slot.close_step.saturating_add(1);
                }
                slot.expire_start(now_ms);
            }
            AutoLockEvent::Admission => {}
        }
    }

    fn ack(&mut self, arg: u64) {
        let camera = arg & u64::from(u32::MAX);
        let revision = (arg >> 32) as u32;
        if camera == 0 || revision == 0 {
            return;
        }
        let Some(slot) = self.slot.as_mut() else {
            return;
        };
        if !slot.live() || u64::from(slot.camera_id) != camera || slot.revision != revision {
            return;
        }
        if slot.actions & VAULT_CAMERA_ACTION_RUN != 0 {
            slot.run_acked = true;
        }
        if slot.actions & VAULT_CAMERA_ACTION_FIRST_FRAME != 0 {
            slot.first_frame_issued = true;
        }
        slot.actions = 0;
        slot.resend = false;
        if slot.close_pending {
            slot.close_wait = false;
            slot.close_step = 0;
        }
    }

    fn handle(&mut self, event: u32, now_ms: u64, facts: u32, arg: u64) -> VaultNativeStatus {
        if event == LIFECYCLE_CAMERA_EFFECTS_DONE {
            self.ack(arg);
            return VaultNativeStatus::Ok;
        }
        if arg == 0 || arg > u64::from(u32::MAX) {
            return VaultNativeStatus::InvalidHandle;
        }
        let mut release_slot = false;
        let status = {
            let Some(slot) = self.slot.as_mut() else {
                return VaultNativeStatus::InvalidHandle;
            };
            if !slot.live() || u64::from(slot.camera_id) != arg {
                return VaultNativeStatus::InvalidHandle;
            }
            match event {
                LIFECYCLE_CAMERA_START => slot.on_start(now_ms, facts),
                LIFECYCLE_CAMERA_OPENED => slot.on_opened(),
                LIFECYCLE_CAMERA_STREAMING => slot.on_streaming(),
                LIFECYCLE_CAMERA_FENCED => slot.on_fenced(),
                LIFECYCLE_CAMERA_REBOUND => slot.on_rebound(),
                LIFECYCLE_CAMERA_RELEASED => {
                    let status = slot.on_released();
                    if status == VaultNativeStatus::Ok && slot.fault != VAULT_CAMERA_FAULT_CLEANUP {
                        release_slot = true;
                    }
                    status
                }
                LIFECYCLE_CAMERA_DISPOSED => slot.on_hidden_or_disposed(),
                LIFECYCLE_CAMERA_CAPTURE_CLOSED => slot.on_closed(),
                LIFECYCLE_CAMERA_HIDDEN => slot.on_hidden_or_disposed(),
                LIFECYCLE_CAMERA_WORK_FAILED => slot.on_work_failed(facts),
                _ => VaultNativeStatus::InvalidInput,
            }
        };
        if release_slot {
            self.slot = None;
        }
        status
    }

    fn reserve_registered(&mut self, ticket: u64, view_id: i64) -> VaultLifecycleResult {
        let mut result = VaultLifecycleResult::new(0, 0);
        let Some(slot) = self.slot.as_mut() else {
            result.status = VaultNativeStatus::InvalidHandle;
            return result;
        };
        if slot.phase == VAULT_CAMERA_PHASE_REGISTERED {
            if slot.owner_ticket != ticket {
                result.status = VaultNativeStatus::InvalidHandle;
                return result;
            }
            let Some(next) = self.next_camera_id.checked_add(1) else {
                result.status = VaultNativeStatus::Internal;
                return result;
            };
            self.next_camera_id = next;
            slot.camera_id = next;
            slot.view_id = Some(view_id);
            slot.phase = VAULT_CAMERA_PHASE_RESERVED;
            slot.actions = 0;
            slot.revision = 1;
            slot.refusal = VaultNativeStatus::Ok;
            slot.fault = VAULT_CAMERA_FAULT_NONE;
            slot.consumer_epoch = 1;
            slot.start_deadline = 0;
            slot.close_pending = false;
            slot.close_wait = false;
            slot.close_step = 0;
            slot.closed = false;
            slot.hidden = false;
            slot.opened = false;
            slot.streamed = false;
            slot.first_frame_issued = false;
            slot.run_acked = false;
            slot.paused_from = None;
            slot.rebound = false;
            slot.selection_pending = false;
            slot.resend = false;
            slot.start_refused = false;
            slot.reset_frame();
            result.ticket = u64::from(next);
            return result;
        }
        if slot.fault == VAULT_CAMERA_FAULT_CLEANUP
            || slot.fault == VAULT_CAMERA_FAULT_HANDOFF
            || slot.phase == VAULT_CAMERA_PHASE_RELEASING
        {
            result.reply = LIFECYCLE_REPLY_BUSY;
            return result;
        }
        if slot.phase == VAULT_CAMERA_PHASE_RESERVED
            && slot.owner_ticket == ticket
            && slot.view_id == Some(view_id)
        {
            result.ticket = u64::from(slot.camera_id);
            slot.resend = false;
            return result;
        }
        result.reply = LIFECYCLE_REPLY_BUSY;
        result
    }
}

fn valid_purpose(purpose: u32) -> bool {
    matches!(
        purpose,
        VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS
            | VAULT_CAMERA_PURPOSE_UNIFIED
            | VAULT_CAMERA_PURPOSE_REQUEST_REVIEW
    )
}

/// A camera cleanup fault latches the exact private work kind of its slot.
fn work_fault_mask(purpose: u32) -> u32 {
    use super::private_work::{
        UNATTRIBUTED, VAULT_WORK_ADDRESS_SCAN, VAULT_WORK_SIGNING_ROUND, VAULT_WORK_UNIFIED_SCAN,
    };
    match purpose {
        VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS => 1 << VAULT_WORK_ADDRESS_SCAN,
        VAULT_CAMERA_PURPOSE_UNIFIED => 1 << VAULT_WORK_UNIFIED_SCAN,
        VAULT_CAMERA_PURPOSE_REQUEST_REVIEW => 1 << VAULT_WORK_SIGNING_ROUND,
        _ => UNATTRIBUTED,
    }
}

/// Flow registration before a view exists. Returns `Pending` while another
/// slot owns the process or while the flow already registered.
pub(super) fn register(
    owner: &mut ViewingOwner,
    ticket: u64,
    purpose: u32,
) -> Result<(), VaultNativeStatus> {
    if ticket == 0 || !valid_purpose(purpose) {
        return Err(VaultNativeStatus::InvalidInput);
    }
    if owner.session_control.cleanup_faulted() {
        return Err(VaultNativeStatus::Internal);
    }
    if let Some(slot) = owner.camera.slot.as_ref() {
        return if slot.fault == VAULT_CAMERA_FAULT_CLEANUP {
            Err(VaultNativeStatus::Internal)
        } else {
            Err(VaultNativeStatus::Pending)
        };
    }
    owner.camera.slot = Some(Slot::new(ticket, purpose));
    Ok(())
}

/// Registers the currently live signing-round work ticket for a plain round
/// scan when no slot is held yet. The one round owner carries that ticket.
pub(crate) fn register_round_scan(owner: &mut ViewingOwner) -> Result<(), VaultNativeStatus> {
    if owner.camera.slot.is_some() {
        return Ok(());
    }
    use super::private_work::VAULT_WORK_SIGNING_ROUND;
    let ticket = owner.private_work.tickets().into_iter().find(|ticket| {
        owner.private_work.live(*ticket)
            && owner.private_work.kinds_of(&[*ticket]) == 1 << VAULT_WORK_SIGNING_ROUND
    });
    if let Some(ticket) = ticket {
        register(owner, ticket, VAULT_CAMERA_PURPOSE_REQUEST_REVIEW)?;
    }
    Ok(())
}

/// Closes the exact owner ticket and consumer epoch. A former owner or stale
/// epoch is ignored; a registered slot with no view has no native work and
/// finishes inside Rust.
pub(super) fn close_owned(
    owner: &mut ViewingOwner,
    ticket: u64,
    epoch: u64,
    refusal: VaultNativeStatus,
) -> bool {
    let Some(slot) = owner.camera.slot.as_ref() else {
        return false;
    };
    if slot.owner_ticket != ticket || slot.consumer_epoch != epoch {
        return false;
    }
    if slot.phase == VAULT_CAMERA_PHASE_REGISTERED {
        owner.camera.slot = None;
        return true;
    }
    owner
        .camera
        .slot
        .as_mut()
        .expect("slot")
        .ensure_close(refusal);
    true
}

pub(super) fn fence(owner: &mut ViewingOwner, ticket: u64, epoch: u64) -> bool {
    let Some(slot) = owner.camera.slot.as_mut() else {
        return false;
    };
    if slot.owner_ticket != ticket || slot.consumer_epoch != epoch {
        return false;
    }
    slot.fence()
}

pub(super) fn handoff(
    owner: &mut ViewingOwner,
    ticket: u64,
    from_epoch: u64,
    selected_purpose: u32,
) -> bool {
    let Some(slot) = owner.camera.slot.as_mut() else {
        return false;
    };
    if slot.owner_ticket != ticket {
        return false;
    }
    slot.handoff(from_epoch, selected_purpose)
}

pub(super) fn selection_seen(owner: &mut ViewingOwner, ticket: u64, epoch: u64) -> bool {
    let Some(slot) = owner.camera.slot.as_mut() else {
        return false;
    };
    if slot.owner_ticket != ticket {
        return false;
    }
    slot.selection_seen(epoch)
}

/// R8 slot gate shared by both Rust frame intake paths. Acceptance requires
/// the exact owner ticket, purpose, running phase and, when present, consumer
/// epoch; nothing about native effects or a later phase read participates.
pub(super) fn frame_admitted(
    owner: &ViewingOwner,
    ticket: u64,
    purpose: u32,
    epoch: Option<u64>,
) -> bool {
    owner
        .camera
        .slot
        .as_ref()
        .is_some_and(|slot| slot.frame_admitted(ticket, purpose, epoch))
}

/// Explicit frame reply for the flow intake entries. A paused exact slot
/// answers PAUSED; any other non-admitted call is IGNORED. The caller promotes
/// an admitted frame to TERMINAL when it consumed a terminal candidate.
pub(super) fn frame_reply(
    owner: &ViewingOwner,
    ticket: u64,
    purpose: u32,
    epoch: Option<u64>,
    terminal: bool,
) -> u32 {
    if let Some(slot) = owner.camera.slot.as_ref()
        && slot.live()
        && slot.owner_ticket == ticket
        && slot.purpose == purpose
        && slot.fault == VAULT_CAMERA_FAULT_NONE
        && !slot.close_pending
        && slot.phase == VAULT_CAMERA_PHASE_PAUSED
    {
        return VAULT_CAMERA_FRAME_PAUSED;
    }
    if frame_admitted(owner, ticket, purpose, epoch) {
        if terminal {
            VAULT_CAMERA_FRAME_TERMINAL
        } else {
            VAULT_CAMERA_FRAME_PROGRESS
        }
    } else {
        VAULT_CAMERA_FRAME_IGNORED
    }
}

/// Explicit frame reply for the round intake entry. The bound round scan is
/// the exact capture identity; a paused exact slot answers PAUSED.
pub(crate) fn scan_frame_reply(
    owner: &ViewingOwner,
    scan: &RoundScanHandle,
    epoch: Option<u64>,
    terminal: bool,
) -> u32 {
    let Some(slot) = owner
        .camera
        .slot
        .as_ref()
        .filter(|slot| slot.round_scan.as_ref() == Some(scan))
    else {
        return VAULT_CAMERA_FRAME_IGNORED;
    };
    if slot.live()
        && slot.purpose == VAULT_CAMERA_PURPOSE_REQUEST_REVIEW
        && slot.fault == VAULT_CAMERA_FAULT_NONE
        && !slot.close_pending
        && slot.phase == VAULT_CAMERA_PHASE_PAUSED
    {
        return VAULT_CAMERA_FRAME_PAUSED;
    }
    if slot.frame_admitted(
        slot.owner_ticket,
        VAULT_CAMERA_PURPOSE_REQUEST_REVIEW,
        epoch,
    ) {
        if terminal {
            VAULT_CAMERA_FRAME_TERMINAL
        } else {
            VAULT_CAMERA_FRAME_PROGRESS
        }
    } else {
        VAULT_CAMERA_FRAME_IGNORED
    }
}

/// Test fixture: a standalone round scan runs against a real streaming slot.
#[cfg(test)]
pub(super) fn install_test_round_camera(owner: &mut ViewingOwner, scan: RoundScanHandle) -> u64 {
    if let Some(slot) = owner.camera.slot.as_mut()
        && slot.purpose == VAULT_CAMERA_PURPOSE_REQUEST_REVIEW
        && slot.live()
        && slot.fault == VAULT_CAMERA_FAULT_NONE
        && !slot.close_pending
    {
        slot.round_scan = Some(scan);
        return u64::from(slot.camera_id);
    }
    if owner.camera.slot.is_some() {
        return 0;
    }
    let next = owner.camera.next_camera_id.checked_add(1).unwrap_or(1);
    owner.camera.next_camera_id = next;
    let mut slot = Slot::new(0, VAULT_CAMERA_PURPOSE_REQUEST_REVIEW);
    slot.camera_id = next;
    slot.view_id = Some(7);
    slot.phase = VAULT_CAMERA_PHASE_STREAMING;
    slot.consumer_epoch = 1;
    slot.opened = true;
    slot.streamed = true;
    slot.revision = 1;
    slot.round_scan = Some(scan);
    owner.camera.slot = Some(slot);
    u64::from(next)
}

/// Test fixture: ensures a standalone round scan has a bound streaming slot.
#[cfg(test)]
pub(crate) fn ensure_test_round_camera(owner: &mut ViewingOwner, scan: RoundScanHandle) -> u64 {
    if owner
        .camera
        .slot
        .as_ref()
        .is_some_and(|slot| slot.round_scan.as_ref() == Some(&scan))
    {
        return owner
            .camera
            .slot
            .as_ref()
            .map_or(0, |slot| u64::from(slot.camera_id));
    }
    install_test_round_camera(owner, scan)
}

/// Test fixture: promotes the flow's registered slot to a streaming capture.
#[cfg(test)]
pub(crate) fn test_start_flow_camera(ticket: u64, purpose: u32) -> u64 {
    let Ok(mut owner) = super::owner().lock() else {
        return 0;
    };
    let Some(slot) = owner.camera.slot.as_ref() else {
        return 0;
    };
    if slot.owner_ticket != ticket || slot.purpose != purpose {
        return 0;
    }
    if slot.camera_id == 0 {
        let next = owner.camera.next_camera_id.checked_add(1).unwrap_or(1);
        owner.camera.next_camera_id = next;
        if let Some(slot) = owner.camera.slot.as_mut() {
            slot.camera_id = next;
        }
    }
    let slot = owner
        .camera
        .slot
        .as_mut()
        .expect("validated test flow camera");
    slot.view_id = Some(7);
    slot.phase = VAULT_CAMERA_PHASE_STREAMING;
    slot.actions = 0;
    slot.refusal = VaultNativeStatus::Ok;
    slot.fault = VAULT_CAMERA_FAULT_NONE;
    slot.consumer_epoch = slot.consumer_epoch.max(1);
    slot.start_deadline = 0;
    slot.close_pending = false;
    slot.close_wait = false;
    slot.close_step = 0;
    slot.closed = false;
    slot.hidden = false;
    slot.opened = true;
    slot.streamed = true;
    slot.first_frame_issued = true;
    slot.run_acked = true;
    slot.paused_from = None;
    slot.rebound = false;
    slot.selection_pending = false;
    slot.resend = false;
    slot.start_refused = false;
    slot.reset_frame();
    slot.revision = slot.revision.max(1);
    u64::from(slot.camera_id)
}

/// Test fixture: makes a unified-adopted round scan's bound slot active for
/// standalone round intake tests.
#[cfg(test)]
pub(crate) fn test_activate_round_camera(ticket: u64) -> bool {
    let Ok(mut owner) = super::owner().lock() else {
        return false;
    };
    let Some(slot) = owner.camera.slot.as_mut() else {
        return false;
    };
    if slot.owner_ticket != ticket || slot.round_scan.is_none() {
        return false;
    }
    slot.purpose = VAULT_CAMERA_PURPOSE_REQUEST_REVIEW;
    slot.phase = VAULT_CAMERA_PHASE_ACTIVE;
    slot.actions = 0;
    slot.fault = VAULT_CAMERA_FAULT_NONE;
    slot.close_pending = false;
    slot.opened = true;
    slot.streamed = true;
    slot.consumer_epoch = slot.consumer_epoch.max(1);
    slot.reset_frame();
    true
}

/// Test fixture: drops any standalone round fixture camera before a unified
/// flow test starts its own real flow slot.
#[cfg(test)]
pub(crate) fn test_clear_round_fixture_camera() {
    let Ok(mut owner) = super::owner().lock() else {
        return;
    };
    if owner.camera.slot.as_ref().is_some_and(|slot| {
        slot.purpose == VAULT_CAMERA_PURPOSE_REQUEST_REVIEW && slot.owner_ticket == 0
    }) {
        owner.camera.slot = None;
    }
}

/// Test fixture: drops a standalone round fixture slot for this scan.
#[cfg(test)]
pub(crate) fn test_finish_round_camera(scan: &RoundScanHandle) {
    let Ok(mut owner) = super::owner().lock() else {
        return;
    };
    if owner
        .camera
        .slot
        .as_ref()
        .is_some_and(|slot| slot.round_scan.as_ref() == Some(scan))
    {
        owner.camera.slot = None;
    }
}

/// Test fixture: drops the flow's fixture camera slot after its test ends.
#[cfg(test)]
pub(crate) fn test_finish_flow_camera(ticket: u64) {
    let Ok(mut owner) = super::owner().lock() else {
        return;
    };
    if owner
        .camera
        .slot
        .as_ref()
        .is_some_and(|slot| slot.owner_ticket == ticket)
    {
        owner.camera.slot = None;
    }
}

/// Test fixture: sends one physical camera event to the current capture.
#[cfg(test)]
pub(crate) fn test_camera_event(event: u32, facts: u32) -> VaultLifecycleResult {
    let camera = vault_camera_snapshot(0).ticket;
    crate::vault_lifecycle_event(event, 2, facts, camera)
}

/// Current consumer epoch of a live slot owned by `ticket`.
pub(super) fn epoch(owner: &ViewingOwner, ticket: u64) -> Option<u64> {
    owner
        .camera
        .slot
        .as_ref()
        .filter(|slot| {
            slot.owner_ticket == ticket
                && (slot.live() || slot.phase == VAULT_CAMERA_PHASE_REGISTERED)
        })
        .map(|slot| slot.consumer_epoch)
}

/// Releases the unbound slot a flow registered before its view existed.
pub(super) fn drop_registered(owner: &mut ViewingOwner, ticket: u64) {
    if owner.camera.slot.as_ref().is_some_and(|slot| {
        slot.phase == VAULT_CAMERA_PHASE_REGISTERED && slot.owner_ticket == ticket
    }) {
        owner.camera.slot = None;
    }
}

/// Binds the round scan created on a unified flow ticket to its camera slot.
pub(crate) fn bind_round_scan(
    owner: &mut ViewingOwner,
    ticket: u64,
    scan: RoundScanHandle,
) -> bool {
    let Some(slot) = owner.camera.slot.as_mut() else {
        return false;
    };
    if !slot.live()
        || slot.owner_ticket != ticket
        || slot.fault != VAULT_CAMERA_FAULT_NONE
        || slot.close_pending
        || slot.round_scan.is_some()
    {
        return false;
    }
    slot.round_scan = Some(scan);
    true
}

/// Binds a plain round scan to its already registered request-review slot.
pub(crate) fn bind_round_scan_to_waiting_slot(
    owner: &mut ViewingOwner,
    scan: RoundScanHandle,
) -> bool {
    let Some(slot) = owner.camera.slot.as_mut() else {
        return false;
    };
    if !(slot.live() || slot.phase == VAULT_CAMERA_PHASE_REGISTERED)
        || slot.purpose != VAULT_CAMERA_PURPOSE_REQUEST_REVIEW
        || slot.fault != VAULT_CAMERA_FAULT_NONE
        || slot.close_pending
        || slot.round_scan.is_some()
        || !owner.private_work.live(slot.owner_ticket)
    {
        return false;
    }
    slot.round_scan = Some(scan);
    true
}

/// A JNI delivery failure repeats the pending camera effect on the next event.
#[cfg(any(test, target_os = "android"))]
pub(super) fn undelivered(owner: &mut ViewingOwner) {
    if let Some(slot) = owner.camera.slot.as_mut()
        && slot.camera_id != 0
    {
        slot.resend = true;
    }
}

/// Marks a result from an unhealthy owner fail-closed for any camera this
/// process still holds.
fn mark_unhealthy(result: &mut VaultLifecycleResult) {
    result.status = VaultNativeStatus::Internal;
    result.effects |= LIFECYCLE_EFFECT_CAMERA_CLOSE;
}

/// Follow entries must leave an unhealthy result untouched when no slot is
/// held: today's apps only understand bit 17 as closing an existing camera.
pub(super) fn mark_unhealthy_if_slot(result: &mut VaultLifecycleResult) {
    if super::cleanup_lock().camera.slot.is_some() {
        mark_unhealthy(result);
    }
}

/// Merges pending camera effects and the camera's wake into a result produced
/// by another entry while the viewing owner is locked.
fn augment_locked(owner: &mut ViewingOwner, now_ms: u64, result: &mut VaultLifecycleResult) {
    let effects = owner.camera.pending_effects();
    result.merge_scan(effects);
    if effects != 0 || owner.camera.has_wait() {
        let existing = result.wake_ms;
        super::lifecycle::wait(owner, now_ms, result);
        if existing != 0 && (result.wake_ms == 0 || existing < result.wake_ms) {
            result.wake_ms = existing;
        }
    }
}

/// One camera event through the shared lifecycle entry.
pub(super) fn event_locked(
    owner: Option<&mut ViewingOwner>,
    post: &mut super::lifecycle::PostLockActions,
    event_num: u32,
    now_ms: u64,
    facts: u32,
    arg: u64,
) -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult::new(0, 0);
    let Some(owner) = owner else {
        mark_unhealthy(&mut result);
        return result;
    };
    let previous_fault = owner.camera.slot.as_ref().map(|slot| slot.fault);
    let capture = owner.camera.slot.as_ref().and_then(|slot| {
        (slot.live() && slot.camera_id != 0 && u64::from(slot.camera_id) == arg)
            .then(|| (slot.owner_ticket, slot.round_scan.clone()))
    });
    result.status = owner.camera.handle(event_num, now_ms, facts, arg);
    let mut deferred: Option<RoundRetirement> = None;
    let mut extra_effects = 0;
    if event_num == LIFECYCLE_CAMERA_CAPTURE_CLOSED
        && result.status == VaultNativeStatus::Ok
        && let Some((ticket, scan)) = capture
    {
        extra_effects |= super::unified_flow::capture_closed_locked(owner, ticket);
        if let Some(scan) = scan {
            let (_stopped, retirement) = crate::round_api::camera_stopped_locked(owner, &scan);
            deferred = retirement;
        }
    }
    let latched = owner.camera.slot.as_ref().and_then(|slot| {
        (slot.fault == VAULT_CAMERA_FAULT_CLEANUP
            && previous_fault != Some(VAULT_CAMERA_FAULT_CLEANUP))
        .then(|| work_fault_mask(slot.purpose))
    });
    if let Some(mask) = latched {
        owner.session_control.report_work_fault(mask);
    }
    result.merge_scan(owner.camera.pending_effects() | extra_effects);
    if latched.is_some() {
        result.effects |= LIFECYCLE_EFFECT_COVER | LIFECYCLE_EFFECT_RETIRE;
    }
    if owner.camera.has_wait() {
        super::lifecycle::wait(owner, now_ms, &mut result);
    }
    post.round = deferred;
    result
}

/// Runs last after every ordinary lifecycle result and every other direct
/// entry, adding pending camera effects and wait so none is lost.
pub(super) fn follow_locked(
    owner: &mut crate::viewing_api::ViewingOwner,
    now_ms: u64,
    result: &mut VaultLifecycleResult,
) {
    augment_locked(owner, now_ms, result);
}

/// Same as [`follow`] for direct entries that carry no native clock.
pub(super) fn follow_clocked(result: &mut VaultLifecycleResult) {
    let Ok(mut owner) = healthy_lock() else {
        mark_unhealthy_if_slot(result);
        return;
    };
    let now_ms = owner.round.now_ms();
    augment_locked(&mut owner, now_ms, result);
}

/// Reads the current slot when `camera` is zero, otherwise that exact camera id.
#[unsafe(no_mangle)]
pub extern "C" fn vault_camera_snapshot(camera: u64) -> VaultCameraSnapshot {
    crate::ffi_guard(
        || {
            let Ok(owner) = healthy_lock() else {
                return VaultCameraSnapshot::default();
            };
            owner.camera.snapshot(camera)
        },
        VaultCameraSnapshot::default,
    )
}

/// Reserves the view for a registered flow by work ticket and view id. The
/// returned `ticket` is the camera id.
#[unsafe(no_mangle)]
pub extern "C" fn vault_camera_reserve(
    ticket: u64,
    view_id: i64,
    now_ms: u64,
    facts: u32,
) -> VaultLifecycleResult {
    crate::ffi_guard(
        || {
            let mut result = VaultLifecycleResult::new(0, 0);
            if ticket == 0
                || facts & !KNOWN_FACTS != 0
                || crate::round_api::validate_now_ms(now_ms).is_err()
            {
                result.status = VaultNativeStatus::InvalidInput;
                return result;
            }
            if crate::ensure_custody_healthy().is_err() {
                mark_unhealthy(&mut result);
                return result;
            }
            let Ok(mut owner) = owner().lock() else {
                mark_unhealthy(&mut result);
                return result;
            };
            let admission = super::admission::decide(&owner, VAULT_ADMIT_CAMERA, facts);
            if admission != VAULT_ADMISSION_OK {
                result.reply = match admission {
                    VAULT_ADMISSION_STORAGE => LIFECYCLE_REPLY_STORAGE,
                    VAULT_ADMISSION_INACTIVE => LIFECYCLE_REPLY_INTERRUPTED,
                    _ => LIFECYCLE_REPLY_BUSY,
                };
            } else if !owner.private_work.live(ticket) {
                result.status = VaultNativeStatus::InvalidHandle;
            } else {
                result = owner.camera.reserve_registered(ticket, view_id);
            }
            augment_locked(&mut owner, now_ms, &mut result);
            result
        },
        || VaultLifecycleResult::fail_closed(crate::VaultNativeStatus::Internal),
    )
}

struct NormalizedFrame {
    bytes: Zeroizing<Vec<u8>>,
    hash: [u8; 32],
    empty: bool,
    valid_utf8: bool,
    non_ascii: bool,
    bounded: bool,
}

fn normalize_frame(raw: &[u8]) -> NormalizedFrame {
    let valid_utf8 = std::str::from_utf8(raw).is_ok();
    let mut bytes = Zeroizing::new(raw.to_vec());
    if raw.starts_with(b"UR:") {
        bytes.make_ascii_lowercase();
    }
    let empty = bytes.is_empty();
    let non_ascii = bytes.iter().any(|byte| !byte.is_ascii());
    let bounded = bytes.len() <= vault_protocol::MAX_UR_FRAGMENT_BYTES;
    let hash: [u8; 32] = Sha256::digest(bytes.as_slice()).into();
    NormalizedFrame {
        bytes,
        hash,
        empty,
        valid_utf8,
        non_ascii,
        bounded,
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum FrameAction {
    Ignore,
    Unsupported,
    Fatal(u32),
    Submit,
}

fn decide_frame(purpose: u32, frame: &NormalizedFrame) -> FrameAction {
    match purpose {
        VAULT_CAMERA_PURPOSE_REQUEST_REVIEW => {
            if frame.empty || !frame.valid_utf8 || frame.non_ascii {
                FrameAction::Fatal(VAULT_CAMERA_FRAME_ERROR_INVALID_FRAME)
            } else if !frame.bounded {
                FrameAction::Fatal(VAULT_CAMERA_FRAME_ERROR_RESOURCE_LIMIT)
            } else {
                FrameAction::Submit
            }
        }
        VAULT_CAMERA_PURPOSE_UNIFIED => {
            if frame.empty {
                FrameAction::Ignore
            } else if !frame.valid_utf8 || (frame.non_ascii && !frame.bounded) {
                FrameAction::Fatal(VAULT_CAMERA_FRAME_ERROR_INVALID_FRAME)
            } else if frame.non_ascii {
                FrameAction::Unsupported
            } else if !frame.bounded {
                FrameAction::Fatal(VAULT_CAMERA_FRAME_ERROR_RESOURCE_LIMIT)
            } else {
                FrameAction::Submit
            }
        }
        VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS => {
            if frame.empty || !frame.valid_utf8 || frame.non_ascii || !frame.bounded {
                FrameAction::Ignore
            } else {
                FrameAction::Submit
            }
        }
        _ => FrameAction::Ignore,
    }
}

fn frame_result(outcome: u32, purpose: u32) -> VaultCameraFrameResult {
    VaultCameraFrameResult {
        outcome,
        purpose,
        ..VaultCameraFrameResult::default()
    }
}

fn frame_failure(status: VaultNativeStatus, error: u32, purpose: u32) -> VaultCameraFrameResult {
    VaultCameraFrameResult {
        status: status as u32,
        outcome: VAULT_CAMERA_FRAME_FATAL,
        error,
        purpose,
        ..VaultCameraFrameResult::default()
    }
}

fn frame_lifecycle_result(
    outcome: u32,
    purpose: u32,
    claim: u64,
    lifecycle: VaultLifecycleResult,
    error_status: VaultNativeStatus,
    unique_fragments: u32,
    expected_fragments: u32,
) -> VaultCameraFrameResult {
    VaultCameraFrameResult {
        status: lifecycle.status as u32,
        effects: lifecycle.effects,
        dirty_owners: lifecycle.dirty_owners,
        reply: lifecycle.reply,
        flags: lifecycle.flags,
        ticket: lifecycle.ticket,
        wake_ms: lifecycle.wake_ms,
        outcome,
        error: VAULT_CAMERA_FRAME_ERROR_NONE,
        error_status: error_status as u32,
        purpose,
        claim,
        unique_fragments,
        expected_fragments,
    }
}

/// Why this slot may admit a frame: zero admitted, one paused, two ignored.
fn frame_slot_state(slot: &Slot, camera: u64, epoch: u64) -> u32 {
    if slot.camera_id == 0
        || u64::from(slot.camera_id) != camera
        || slot.consumer_epoch != epoch
        || !slot.live()
        || slot.fault != VAULT_CAMERA_FAULT_NONE
        || slot.close_pending
    {
        return 2;
    }
    if slot.phase == VAULT_CAMERA_PHASE_PAUSED {
        return 1;
    }
    if !slot.running() { 2 } else { 0 }
}

fn frame_hash_claim(camera: u64, epoch: u64, purpose: u32, token: u64, hash: [u8; 32]) {
    if let Ok(mut owner) = healthy_lock()
        && let Some(slot) = owner.camera.slot.as_mut()
        && slot.camera_id != 0
        && u64::from(slot.camera_id) == camera
        && slot.consumer_epoch == epoch
        && slot.purpose == purpose
        && slot
            .frame_claim
            .as_ref()
            .is_some_and(|claim| claim.token == token)
    {
        slot.frame_hash = Some(hash);
    }
}

fn frame_inner(
    camera: u64,
    consumer_epoch: u64,
    bytes_ptr: *const u8,
    len: usize,
) -> VaultCameraFrameResult {
    let _network_entry = crate::network_api::entry();
    if camera == 0 || camera > u64::from(u32::MAX) || consumer_epoch == 0 {
        return frame_result(VAULT_CAMERA_FRAME_IGNORED, 0);
    }
    let Ok(mut owner) = healthy_lock() else {
        return frame_failure(
            VaultNativeStatus::Internal,
            VAULT_CAMERA_FRAME_ERROR_NATIVE,
            0,
        );
    };
    let Some(slot) = owner.camera.slot.as_mut() else {
        return frame_result(VAULT_CAMERA_FRAME_IGNORED, 0);
    };
    let state = frame_slot_state(slot, camera, consumer_epoch);
    if state == 2 {
        return frame_result(VAULT_CAMERA_FRAME_IGNORED, slot.purpose);
    }
    if state == 1 {
        return frame_result(VAULT_CAMERA_FRAME_PAUSED, slot.purpose);
    }
    if slot.frame_claim.is_some() {
        return frame_result(VAULT_CAMERA_FRAME_BUSY, slot.purpose);
    }
    let seq = slot.frame_seq.wrapping_add(1);
    let seq = if seq == 0 { 1 } else { seq };
    slot.frame_seq = seq;
    let token = (u64::from(slot.camera_id) << 32) | u64::from(seq);
    let claim = FrameClaim {
        token,
        epoch: consumer_epoch,
        purpose: slot.purpose,
        owner_ticket: slot.owner_ticket,
    };
    slot.frame_claim = Some(claim);
    drop(owner);

    if len > MAX_CAMERA_FRAME_INPUT_BYTES || (bytes_ptr.is_null() && len != 0) {
        let error = if len > MAX_CAMERA_FRAME_INPUT_BYTES {
            VAULT_CAMERA_FRAME_ERROR_RESOURCE_LIMIT
        } else {
            VAULT_CAMERA_FRAME_ERROR_INVALID_FRAME
        };
        let mut result = frame_failure(VaultNativeStatus::InvalidInput, error, claim.purpose);
        result.claim = claim.token;
        return result;
    }
    let raw = Zeroizing::new(if len == 0 {
        Vec::new()
    } else {
        // SAFETY: The C ABI caller contract keeps these bytes readable for
        // this synchronous call and the owned copy is zeroized on exit.
        unsafe { std::slice::from_raw_parts(bytes_ptr, len) }.to_vec()
    });
    let frame = normalize_frame(raw.as_slice());
    let action = decide_frame(claim.purpose, &frame);

    let round_scan = {
        let Ok(mut owner) = healthy_lock() else {
            return frame_failure(
                VaultNativeStatus::Internal,
                VAULT_CAMERA_FRAME_ERROR_NATIVE,
                claim.purpose,
            );
        };
        let Some(slot) = owner.camera.slot.as_mut() else {
            return frame_result(VAULT_CAMERA_FRAME_IGNORED, claim.purpose);
        };
        let current_claim = slot.frame_claim.as_ref().is_some_and(|current| {
            current.token == claim.token
                && current.epoch == claim.epoch
                && current.purpose == claim.purpose
                && current.owner_ticket == claim.owner_ticket
        });
        if !current_claim || u64::from(slot.camera_id) != camera {
            return frame_result(VAULT_CAMERA_FRAME_IGNORED, claim.purpose);
        }
        let state = frame_slot_state(slot, camera, consumer_epoch);
        if state != 0 {
            slot.frame_claim = None;
            return frame_result(
                if state == 1 {
                    VAULT_CAMERA_FRAME_PAUSED
                } else {
                    VAULT_CAMERA_FRAME_IGNORED
                },
                claim.purpose,
            );
        }
        if slot.frame_hash == Some(frame.hash) {
            slot.frame_claim = None;
            return frame_result(VAULT_CAMERA_FRAME_DUPLICATE, claim.purpose);
        }
        match action {
            FrameAction::Ignore => {
                slot.frame_claim = None;
                return frame_result(VAULT_CAMERA_FRAME_IGNORED, claim.purpose);
            }
            FrameAction::Fatal(error) => {
                let mut result = frame_failure(VaultNativeStatus::Ok, error, claim.purpose);
                result.claim = claim.token;
                return result;
            }
            FrameAction::Unsupported | FrameAction::Submit => {}
        }
        if claim.purpose == VAULT_CAMERA_PURPOSE_REQUEST_REVIEW {
            let Some(scan) = slot.round_scan.clone() else {
                slot.frame_claim = None;
                return frame_result(VAULT_CAMERA_FRAME_IGNORED, claim.purpose);
            };
            Some(scan)
        } else {
            None
        }
    };

    let (outcome, lifecycle, error_status, unique, expected, consumed) = match claim.purpose {
        VAULT_CAMERA_PURPOSE_UNIFIED => {
            let marker = [0xff_u8];
            let mut value = if action == FrameAction::Unsupported {
                super::unified_flow::fragment_for_epoch(
                    claim.owner_ticket,
                    &marker,
                    Some(consumer_epoch),
                )
            } else {
                super::unified_flow::fragment_for_epoch(
                    claim.owner_ticket,
                    frame.bytes.as_slice(),
                    Some(consumer_epoch),
                )
            };
            follow_clocked(&mut value);
            let outcome = if action == FrameAction::Unsupported {
                VAULT_CAMERA_FRAME_UNSUPPORTED
            } else {
                match value.reply {
                    VAULT_CAMERA_FRAME_TERMINAL => VAULT_CAMERA_FRAME_TERMINAL,
                    VAULT_CAMERA_FRAME_PAUSED => VAULT_CAMERA_FRAME_PAUSED,
                    VAULT_CAMERA_FRAME_IGNORED => VAULT_CAMERA_FRAME_IGNORED,
                    _ => VAULT_CAMERA_FRAME_PROGRESS,
                }
            };
            let consumed = value.status == VaultNativeStatus::Ok
                && matches!(
                    outcome,
                    VAULT_CAMERA_FRAME_PROGRESS
                        | VAULT_CAMERA_FRAME_TERMINAL
                        | VAULT_CAMERA_FRAME_UNSUPPORTED
                );
            (outcome, value, VaultNativeStatus::Ok, 0, 0, consumed)
        }
        VAULT_CAMERA_PURPOSE_RECEIVE_ADDRESS => {
            let mut value = super::address_flow::fragment_bytes(
                claim.owner_ticket,
                frame.bytes.as_slice(),
                Some(consumer_epoch),
            );
            follow_clocked(&mut value);
            let outcome = match value.reply {
                VAULT_CAMERA_FRAME_TERMINAL => VAULT_CAMERA_FRAME_TERMINAL,
                VAULT_CAMERA_FRAME_PAUSED => VAULT_CAMERA_FRAME_PAUSED,
                VAULT_CAMERA_FRAME_IGNORED => VAULT_CAMERA_FRAME_IGNORED,
                _ => VAULT_CAMERA_FRAME_PROGRESS,
            };
            let consumed = value.status == VaultNativeStatus::Ok
                && matches!(
                    outcome,
                    VAULT_CAMERA_FRAME_PROGRESS | VAULT_CAMERA_FRAME_TERMINAL
                );
            (outcome, value, VaultNativeStatus::Ok, 0, 0, consumed)
        }
        VAULT_CAMERA_PURPOSE_REQUEST_REVIEW => {
            let scan = round_scan.expect("validated round scan");
            let text = match std::str::from_utf8(frame.bytes.as_slice()) {
                Ok(text) => text,
                Err(_) => {
                    let mut result = frame_failure(
                        VaultNativeStatus::Ok,
                        VAULT_CAMERA_FRAME_ERROR_INVALID_FRAME,
                        claim.purpose,
                    );
                    result.claim = claim.token;
                    return result;
                }
            };
            match crate::round_api::scan_frame_for_epoch(&scan, text, Some(consumer_epoch)) {
                Ok(result) => {
                    let (outcome, unique, expected, consumed) = match result.status {
                        crate::round_api::RoundScanFrameStatus::Refused { reply } => (
                            if reply == VAULT_CAMERA_FRAME_PAUSED {
                                VAULT_CAMERA_FRAME_PAUSED
                            } else {
                                VAULT_CAMERA_FRAME_IGNORED
                            },
                            0,
                            0,
                            false,
                        ),
                        crate::round_api::RoundScanFrameStatus::Incomplete {
                            unique_fragments,
                            expected_fragments,
                        }
                        | crate::round_api::RoundScanFrameStatus::Duplicate {
                            unique_fragments,
                            expected_fragments,
                        } => (
                            VAULT_CAMERA_FRAME_PROGRESS,
                            unique_fragments,
                            expected_fragments,
                            true,
                        ),
                        crate::round_api::RoundScanFrameStatus::RequestReady {
                            unique_fragments,
                            expected_fragments,
                        } => (
                            VAULT_CAMERA_FRAME_TERMINAL,
                            unique_fragments,
                            expected_fragments,
                            true,
                        ),
                    };
                    let mut lifecycle = VaultLifecycleResult::new(0, 0);
                    if outcome == VAULT_CAMERA_FRAME_TERMINAL {
                        if let Ok(mut owner) = healthy_lock() {
                            let _ = close_owned(
                                &mut owner,
                                claim.owner_ticket,
                                consumer_epoch,
                                VaultNativeStatus::Ok,
                            );
                        }
                        follow_clocked(&mut lifecycle);
                    }
                    (
                        outcome,
                        lifecycle,
                        VaultNativeStatus::Ok,
                        unique,
                        expected,
                        consumed,
                    )
                }
                Err(status) => {
                    let mut result = frame_lifecycle_result(
                        VAULT_CAMERA_FRAME_ERROR,
                        claim.purpose,
                        claim.token,
                        VaultLifecycleResult::new(0, 0),
                        status,
                        0,
                        0,
                    );
                    result.status = VaultNativeStatus::Ok as u32;
                    return result;
                }
            }
        }
        _ => {
            let result = frame_result(VAULT_CAMERA_FRAME_IGNORED, claim.purpose);
            if let Ok(mut owner) = healthy_lock()
                && let Some(slot) = owner.camera.slot.as_mut()
                && slot
                    .frame_claim
                    .as_ref()
                    .is_some_and(|current| current.token == claim.token)
            {
                slot.frame_claim = None;
            }
            return result;
        }
    };

    if consumed {
        // Commit the consecutive-duplicate hash only while this exact claim is
        // still live; a terminal flow transition may already have reset it.
        frame_hash_claim(
            camera,
            consumer_epoch,
            claim.purpose,
            claim.token,
            frame.hash,
        );
    }
    frame_lifecycle_result(
        outcome,
        claim.purpose,
        claim.token,
        lifecycle,
        error_status,
        unique,
        expected,
    )
}

/// Read-only rejection on the metadata queue. A miss grants no admission:
/// it must still pass the platform owner and the entire frame path. Never
/// suppress a paused, busy, invalid or stale callback here.
///
/// # Safety
/// A non-null pointer must be readable and unchanged for `len` bytes until return.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_camera_frame_duplicate(
    camera: u64,
    consumer_epoch: u64,
    bytes: *const u8,
    len: usize,
) -> u32 {
    std::panic::catch_unwind(|| {
        if camera == 0
            || consumer_epoch == 0
            || bytes.is_null()
            || len == 0
            || len > vault_protocol::MAX_UR_FRAGMENT_BYTES
        {
            return 0;
        }
        let _entry = crate::network_api::entry();
        // SAFETY: Borrow only for this call under the caller's contract.
        // normalize_frame owns and erases its bounded normalized copy.
        let frame = normalize_frame(unsafe { std::slice::from_raw_parts(bytes, len) });
        let Ok(owner) = healthy_lock() else { return 0 };
        u32::from(owner.camera.slot.as_ref().is_some_and(|slot| {
            frame_slot_state(slot, camera, consumer_epoch) == 0
                && slot.frame_claim.is_none()
                && matches!(decide_frame(slot.purpose, &frame), FrameAction::Submit)
                && slot.frame_hash == Some(frame.hash)
        }))
    })
    .unwrap_or(0)
}

/// One decoded QR frame for the exact live camera id and consumer epoch.
///
/// The return is the complete S8d decision: slot/epoch admission, the explicit
/// outcome (`IGNORED`, `PAUSED`, `BUSY`, `DUPLICATE`, `UNSUPPORTED`, `PROGRESS`,
/// `TERMINAL`, `FATAL`, `ERROR`), byte/charset/frame-size policy, consecutive
/// duplicate/rate suppression, in-flight delivery claim and flow lifecycle
/// fields. Callers treat the reply as authoritative without a live snapshot
/// read. A nonzero `claim` is acknowledged with `vault_camera_frame_delivered`
/// after the native outcome is applied or emitted; until then the next frame is
/// `BUSY`. Every outcome is explicit and fail-closed.
///
/// # Safety
/// `bytes` must be readable and unchanged for `len` bytes during this call.
#[unsafe(no_mangle)]
pub extern "C" fn vault_camera_frame(
    camera: u64,
    consumer_epoch: u64,
    bytes: *const u8,
    len: usize,
) -> VaultCameraFrameResult {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        frame_inner(camera, consumer_epoch, bytes, len)
    }))
    .unwrap_or_else(|_| {
        frame_failure(
            VaultNativeStatus::Internal,
            VAULT_CAMERA_FRAME_ERROR_NATIVE,
            0,
        )
    })
}

/// Acknowledges the exact in-flight frame delivery claim. Stale or foreign
/// claims are ignored; a failed delivery releases the consecutive duplicate
/// hash so the same static QR can be read again.
#[unsafe(no_mangle)]
pub extern "C" fn vault_camera_frame_delivered(camera: u64, claim: u64, delivered: u32) -> u32 {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        if delivered != VAULT_CAMERA_FRAME_DELIVERY_DELIVERED
            && delivered != VAULT_CAMERA_FRAME_DELIVERY_FAILED
        {
            return VaultNativeStatus::InvalidInput as u32;
        }
        let Ok(mut owner) = healthy_lock() else {
            return VaultNativeStatus::Internal as u32;
        };
        let Some(slot) = owner.camera.slot.as_mut() else {
            return VaultNativeStatus::Ok as u32;
        };
        if slot.camera_id == 0
            || u64::from(slot.camera_id) != camera
            || !slot
                .frame_claim
                .as_ref()
                .is_some_and(|current| current.token == claim)
        {
            return VaultNativeStatus::Ok as u32;
        }
        slot.frame_claim = None;
        if delivered == VAULT_CAMERA_FRAME_DELIVERY_FAILED {
            slot.frame_hash = None;
        }
        VaultNativeStatus::Ok as u32
    }))
    .unwrap_or(VaultNativeStatus::Internal as u32)
}

#[cfg(test)]
mod tests;
