//! Cancel, end, hide and approval settlement of the one signing round.
//!
//! The phase is read from the live session, never stored twice. This owner adds
//! only what the session cannot know: the answers native waits for, whether an
//! approval's credential work still runs, and when a silent wait gets its notice.
//!
//! Native reports on its main thread, which also starts every round, so a late
//! report cannot name a newer request. A report changes state under Viewing and
//! returns; the worker step drops payloads, outside both locks.

use super::*;
use crate::viewing_api::lifecycle::*;

pub const ROUND_PHASE_NONE: u32 = 0;
pub const ROUND_PHASE_SCANNING: u32 = 1;
/// The request is complete and its camera still has to stop.
pub const ROUND_PHASE_STOPPING: u32 = 2;
pub const ROUND_PHASE_STOPPED: u32 = 3;
pub const ROUND_PHASE_PREPARING: u32 = 4;
pub const ROUND_PHASE_REVIEW: u32 = 5;
pub const ROUND_PHASE_APPROVAL: u32 = 6;
pub const ROUND_PHASE_RESPONSE: u32 = 7;
pub const ROUND_PHASE_CLOSING: u32 = 8;

const POLL_MS: u64 = 10;
const NOTICE_MS: u64 = SESSION_TIMEOUT.as_millis() as u64;
/// Keeps these tickets apart from Lock attempts, and positive in JNI.
const TICKETS: u64 = 1 << 62;

#[derive(Clone)]
enum Scope {
    /// Only this scan. An eligible earlier response stays.
    Scan(VaultNativeToken),
    Round,
}

struct Close {
    ticket: u64,
    scope: Scope,
    /// The native owners are gone. Credential work may still run.
    released: bool,
    failed: bool,
}

#[derive(Default)]
pub(super) struct RoundFlow {
    last_ticket: u64,
    close: Option<Close>,
    hide: Option<u64>,
    /// The credential work of an approval has not reported its end.
    approval: bool,
    /// The worker owes one step.
    queued: bool,
    /// When a wait that started became worth a notice, and whether it was sent.
    notice: Option<(u64, bool)>,
    /// Answers whose wake native has not collected yet, by ticket.
    answered: std::collections::BTreeMap<u64, u32>,
}

impl RoundFlow {
    fn ticket(&mut self) -> u64 {
        self.last_ticket += 1;
        TICKETS | self.last_ticket
    }

    /// Arms one notice for a whole wait. A caller that joins a late one is told again.
    fn join(&mut self, now_ms: u64) -> u32 {
        match self.notice {
            Some((_, true)) => LIFECYCLE_EFFECT_CLEANUP_DELAYED,
            Some(_) => 0,
            None => {
                self.notice = Some((now_ms.saturating_add(NOTICE_MS), false));
                0
            }
        }
    }

    fn answer(&mut self, ticket: u64, reply: u32) {
        self.answered.insert(ticket, reply);
        if self.close.is_none() && self.hide.is_none() {
            self.notice = None;
        }
    }
}

/// What one report returns: effects, an answer, or the ticket that waits for it.
#[derive(Debug, Default, PartialEq, Eq)]
pub(crate) struct FlowReport {
    pub(crate) effects: u32,
    pub(crate) reply: u32,
    pub(crate) ticket: u64,
}

impl FlowReport {
    fn reply(reply: u32) -> Self {
        Self {
            reply,
            ..Self::default()
        }
    }
}

fn session() -> Option<std::sync::MutexGuard<'static, SessionOwner>> {
    OWNER
        .get_or_init(|| Mutex::new(SessionOwner::default()))
        .lock()
        .ok()
}

fn intake_phase(phase: &RoundIntakePhase) -> u32 {
    match phase {
        RoundIntakePhase::Collecting(_) | RoundIntakePhase::Receiving(_) => ROUND_PHASE_SCANNING,
        RoundIntakePhase::AwaitingCameraStop(_) => ROUND_PHASE_STOPPING,
        RoundIntakePhase::AwaitingHiddenAcknowledgement(_) => ROUND_PHASE_STOPPED,
    }
}

fn session_phase(session: &SessionOwner) -> u32 {
    let SessionState::Round(round) = &session.state else {
        return ROUND_PHASE_NONE;
    };
    match round.as_ref() {
        RoundSession::Intake(value) => intake_phase(&value.phase),
        RoundSession::Staging(value) => match &value.phase {
            RoundStagePhase::Intake(phase) => intake_phase(phase),
            RoundStagePhase::Preparing(_) => ROUND_PHASE_PREPARING,
            RoundStagePhase::Closing(_) => ROUND_PHASE_CLOSING,
        },
        RoundSession::Active(value) => match &value.phase {
            ActiveRoundPhase::Preparing(_) => ROUND_PHASE_PREPARING,
            ActiveRoundPhase::Reviewing(_) => ROUND_PHASE_REVIEW,
            ActiveRoundPhase::Approving(_)
            | ActiveRoundPhase::Authorizing(_)
            | ActiveRoundPhase::Signing(_) => ROUND_PHASE_APPROVAL,
        },
        RoundSession::Responded(_) => ROUND_PHASE_RESPONSE,
    }
}

/// The scan a cancel may name. A review still belongs to its scan until an
/// approval proves that the review arrived.
fn cancellable_scan(viewing: &viewing_api::ViewingOwner, session: &SessionOwner) -> Option<Scope> {
    let SessionState::Round(round) = &session.state else {
        return None;
    };
    match round.as_ref() {
        RoundSession::Intake(value) => Some(Scope::Scan(match &value.phase {
            RoundIntakePhase::Receiving(value) => value.scan.clone(),
            phase => phase.retained_context()?.scan.clone(),
        })),
        RoundSession::Staging(value) => stage_phase_scan(&value.phase).cloned().map(Scope::Scan),
        RoundSession::Active(value) => match &value.phase {
            ActiveRoundPhase::Preparing(value) => value.intake_scan.clone().map(Scope::Scan),
            ActiveRoundPhase::Reviewing(_) => viewing
                .scans
                .round
                .commit_receipt
                .as_ref()
                .map(|_| Scope::Round),
            _ => None,
        },
        RoundSession::Responded(_) => None,
    }
}

fn live(viewing: &viewing_api::ViewingOwner, session: &SessionOwner) -> bool {
    matches!(session.state, SessionState::Round(_))
        || viewing.scans.round.accepted.is_some()
        || viewing.scans.round.closing.is_some()
}

/// `vault_round_phase`: what the one round is doing now.
pub(crate) fn phase() -> u32 {
    let Ok(viewing) = viewing_api::healthy_lock() else {
        return ROUND_PHASE_CLOSING;
    };
    if viewing.scans.round.flow.close.is_some() || viewing.scans.round.closing.is_some() {
        return ROUND_PHASE_CLOSING;
    }
    session().map_or(ROUND_PHASE_CLOSING, |session| session_phase(&session))
}

/// A new scan waits until the last close has been answered.
pub(super) fn admits(viewing: &viewing_api::ViewingOwner) -> bool {
    viewing.scans.round.flow.close.is_none()
}

/// Called by `approve` once its lease exists.
pub(super) fn approval_started(viewing: &mut viewing_api::ViewingOwner) {
    viewing.scans.round.flow.approval = true;
}

/// Applies one native report. `arg` is one when credential work ended in a way
/// that keeps the review: the user closed the prompt, or its window expired.
pub(crate) fn report(
    viewing: &mut viewing_api::ViewingOwner,
    event: u32,
    now_ms: u64,
    arg: u64,
) -> FlowReport {
    viewing.scans.round.observe_clock(now_ms);
    match event {
        LIFECYCLE_ROUND_HIDE => hide(viewing, now_ms),
        LIFECYCLE_ROUND_SETTLED => settled(viewing, now_ms, arg != 0),
        _ => close(viewing, now_ms, event == LIFECYCLE_ROUND_END),
    }
}

fn close(viewing: &mut viewing_api::ViewingOwner, now_ms: u64, whole: bool) -> FlowReport {
    let Some(session) = session() else {
        return FlowReport::reply(LIFECYCLE_REPLY_STORAGE);
    };
    let scope = if whole {
        live(viewing, &session).then_some(Scope::Round)
    } else {
        cancellable_scan(viewing, &session)
    };
    drop(session);
    let flow = &mut viewing.scans.round.flow;
    let scope = match (&mut flow.close, scope) {
        (Some(close), _) => {
            if whole && !matches!(close.scope, Scope::Round) {
                // The earlier caller gets the stronger answer too.
                close.scope = Scope::Round;
                close.released = false;
            }
            let ticket = close.ticket;
            return FlowReport {
                effects: flow.join(now_ms) | stop_approval(flow),
                reply: 0,
                ticket,
            };
        }
        (None, Some(scope)) => scope,
        (None, None) if whole && flow.approval => Scope::Round,
        (None, None) => return FlowReport::reply(LIFECYCLE_REPLY_ROUND_ABSENT),
    };
    let ticket = flow.ticket();
    flow.close = Some(Close {
        ticket,
        scope,
        released: false,
        failed: false,
    });
    FlowReport {
        effects: flow.join(now_ms) | stop_approval(flow),
        reply: 0,
        ticket,
    }
}

fn stop_approval(flow: &RoundFlow) -> u32 {
    if flow.approval {
        LIFECYCLE_EFFECT_CANCEL_APPROVAL
    } else {
        0
    }
}

/// Native already hid the response. The answer waits for the worker that may
/// still hold its frame.
fn hide(viewing: &mut viewing_api::ViewingOwner, now_ms: u64) -> FlowReport {
    if !viewing.scans.round.workers_pending() {
        return FlowReport::reply(LIFECYCLE_REPLY_ROUND_HIDDEN);
    }
    let flow = &mut viewing.scans.round.flow;
    let ticket = match flow.hide {
        Some(ticket) => ticket,
        None => flow.ticket(),
    };
    flow.hide = Some(ticket);
    FlowReport {
        effects: flow.join(now_ms),
        reply: 0,
        ticket,
    }
}

/// The credential work drained. An unused lease rolls back to the same review;
/// a signature stays; anything else ends the round.
fn settled(viewing: &mut viewing_api::ViewingOwner, now_ms: u64, keeps: bool) -> FlowReport {
    viewing.scans.round.flow.approval = false;
    if viewing.scans.round.flow.close.is_some() {
        return close(viewing, now_ms, true);
    }
    let lease = session().and_then(|session| match &session.state {
        SessionState::Round(round) => match round.as_ref() {
            RoundSession::Active(ActiveRoundSession {
                phase: ActiveRoundPhase::Authorizing(value),
            }) => Some(Some(RoundLease(value.lease.clone()))),
            RoundSession::Responded(_) => Some(None),
            _ => None,
        },
        _ => None,
    });
    match lease {
        Some(None) => return FlowReport::reply(LIFECYCLE_REPLY_ROUND_RESPONSE),
        Some(Some(lease)) if keeps => {
            if signing::rollback_locked(viewing, lease).is_ok() {
                return FlowReport::reply(LIFECYCLE_REPLY_ROUND_REVIEW);
            }
        }
        _ => {}
    }
    match close(viewing, now_ms, true) {
        // It already ended by itself.
        report if report.reply == LIFECYCLE_REPLY_ROUND_ABSENT => {
            FlowReport::reply(LIFECYCLE_REPLY_ROUND_CLOSED)
        }
        report => report,
    }
}

/// Whether native must run one worker step now.
pub(crate) fn queue_step(viewing: &mut viewing_api::ViewingOwner) -> bool {
    let flow = &mut viewing.scans.round.flow;
    let due = flow
        .close
        .as_ref()
        .is_some_and(|close| !close.released && !close.failed)
        && !flow.queued;
    flow.queued |= due;
    due
}

/// A step whose result was lost is asked for again.
#[cfg(any(test, target_os = "android"))]
pub(crate) fn step_undelivered(viewing: &mut viewing_api::ViewingOwner) {
    viewing.scans.round.flow.queued = false;
}

pub(crate) fn next_wake(viewing: &viewing_api::ViewingOwner, now_ms: u64) -> Option<u64> {
    let flow = &viewing.scans.round.flow;
    let waits = flow.close.is_some() || flow.hide.is_some();
    waits.then(|| {
        let notice = match flow.notice {
            Some((at, false)) => at.saturating_sub(now_ms).max(1),
            _ => u64::MAX,
        };
        // While the worker owes a step, or credential work runs, they wake this.
        let idle = flow.hide.is_none()
            && (flow.queued
                || flow.approval && flow.close.as_ref().is_some_and(|close| close.released));
        if idle { notice.min(NOTICE_MS) } else { POLL_MS }
    })
}

/// One bounded worker step of the running close.
pub(crate) fn step() {
    let Some(scope) = viewing_api::healthy_lock().ok().and_then(|viewing| {
        let close = viewing.scans.round.flow.close.as_ref()?;
        (!close.released && !close.failed).then(|| close.scope.clone())
    }) else {
        return;
    };
    let round = matches!(scope, Scope::Round);
    let result = match &scope {
        Scope::Scan(scan) => match cancel_intake(&RoundScanHandle(scan.clone())) {
            Ok(()) => Ok(true),
            Err(VaultNativeStatus::Pending) => Ok(false),
            Err(VaultNativeStatus::Internal) => Err(()),
            // A lifecycle retirement or a refused preparation ended it first.
            Err(_) => ended(false),
        },
        Scope::Round => end_step(),
    };
    let Ok(mut viewing) = viewing_api::healthy_lock() else {
        return;
    };
    let finished = {
        let flow = &mut viewing.scans.round.flow;
        flow.queued = false;
        if let Some(close) = flow.close.as_mut()
            && matches!(close.scope, Scope::Round) == round
        {
            match result {
                Ok(released) => close.released = released,
                Err(()) => close.failed = true,
            }
        }
        flow.close
            .as_ref()
            .filter(|close| close.failed || close.released && !flow.approval)
            .map(|close| (close.ticket, close.failed))
    };
    // The finished close frees the round now and keeps its answer for the wake.
    if let Some((ticket, failed)) = finished {
        let kept = session().is_some_and(|session| session_phase(&session) == ROUND_PHASE_RESPONSE);
        settle_close(&mut viewing, ticket, failed, kept);
    }
}

/// Reads the token from the live owner each time, so no lost reply can leave a
/// round that only an old token would close.
fn end_step() -> Result<bool, ()> {
    let token = {
        let viewing = viewing_api::healthy_lock().map_err(|_| ())?;
        let session = session().ok_or(())?;
        let round = &viewing.scans.round;
        round
            .closing
            .as_ref()
            .map(|closing| &closing.terminal_cancel)
            .or_else(|| round.accepted.as_ref().map(|owner| &owner.terminal_cancel))
            .or_else(|| match &session.state {
                SessionState::Round(round) => round.terminal_cancel(),
                _ => None,
            })
            .cloned()
    };
    if let Some(token) = token
        && terminal_cancel(&RoundTerminalCancelToken(token)) == Err(VaultNativeStatus::Internal)
    {
        return Err(());
    }
    ended(true)
}

fn ended(whole: bool) -> Result<bool, ()> {
    let viewing = viewing_api::healthy_lock().map_err(|_| ())?;
    if viewing.scans.round.worker_faulted() {
        return Err(());
    }
    if viewing.scans.round.workers_pending() {
        return Ok(false);
    }
    let session = session().ok_or(())?;
    Ok(!whole || !live(&viewing, &session))
}

/// Called by each wake: settles what is ready, then answers `ticket`.
pub(crate) fn wake(
    viewing: &mut viewing_api::ViewingOwner,
    now_ms: u64,
    ticket: u64,
) -> FlowReport {
    let mut report = FlowReport::default();
    let idle = !viewing.scans.round.workers_pending();
    if idle && let Some(ticket) = viewing.scans.round.flow.hide.take() {
        viewing
            .scans
            .round
            .flow
            .answer(ticket, LIFECYCLE_REPLY_ROUND_HIDDEN);
    }
    let done = viewing
        .scans
        .round
        .flow
        .close
        .as_ref()
        .filter(|close| close.failed || close.released && !viewing.scans.round.flow.approval)
        .map(|close| (close.ticket, close.failed));
    if let Some((ticket, failed)) = done {
        let kept = session().is_some_and(|session| session_phase(&session) == ROUND_PHASE_RESPONSE);
        settle_close(viewing, ticket, failed, kept);
    }
    let flow = &mut viewing.scans.round.flow;
    if let Some((at, told @ false)) = flow.notice.as_mut()
        && now_ms >= *at
    {
        *told = true;
        report.effects = LIFECYCLE_EFFECT_CLEANUP_DELAYED;
    }
    if let Some(reply) = flow.answered.remove(&ticket) {
        report.reply = reply;
    }
    report
}

/// Ends the close and keeps its answer until native wakes for `ticket`.
fn settle_close(viewing: &mut viewing_api::ViewingOwner, ticket: u64, failed: bool, kept: bool) {
    let reply = if failed {
        viewing_api::latch_signing_fault(viewing);
        LIFECYCLE_REPLY_STORAGE
    } else if kept {
        LIFECYCLE_REPLY_ROUND_RETAINED
    } else {
        LIFECYCLE_REPLY_ROUND_CLOSED
    };
    viewing.scans.round.flow.close = None;
    viewing.scans.round.flow.answer(ticket, reply);
}

/// Whether `ticket` belongs to this owner, answered or not.
pub(crate) fn owns(ticket: u64) -> bool {
    ticket & TICKETS != 0
}
