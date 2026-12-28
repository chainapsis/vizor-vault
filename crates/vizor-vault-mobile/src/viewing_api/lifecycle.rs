//! The one entry for OS lifecycle, Lock and hidden-close waiting.
//!
//! Native reports an event with the facts it sees and runs the effects this
//! returns, from the lowest bit up. It keeps one timer and the replies it owes;
//! order, waiting, retry and every answer are decided here. Events come from the
//! main thread with every fact, except `ADMISSION`, which any thread may ask and
//! which reads only the device, and `DRAIN`, which the native worker runs because
//! it may erase secrets. Events of an address check belong to `address_flow` and
//! use this same shape with the two facts that check reads.

use std::sync::atomic::{AtomicBool, Ordering};

use super::{
    address_flow::{self, LIFECYCLE_EFFECTS_DONE, LIFECYCLE_SCAN_START},
    admission::*,
    auto_lock::{AutoLockDecision, AutoLockEvent},
    camera, camera_permission, operation, *,
};

pub const LIFECYCLE_ACTIVE: u32 = 1;
pub const LIFECYCLE_INACTIVE: u32 = 2;
/// Reports that the last screen left the foreground. Auto-lock uses the delay
/// Rust loaded and persisted, never an event argument.
pub const LIFECYCLE_BACKGROUND: u32 = 3;
/// `arg` is one when the screen can no longer show private work.
pub const LIFECYCLE_LOCK_NOW: u32 = 4;
/// The timer fired. `arg` is a ticket native still owes a reply, or zero.
pub const LIFECYCLE_WAKE: u32 = 5;
/// Only `VAULT_FACT_DEVICE_SAFE` is read.
pub const LIFECYCLE_ADMISSION: u32 = 6;
/// One bounded worker step. No fact is read.
pub const LIFECYCLE_DRAIN: u32 = 7;
/// `arg` is one when the public frame already replaced the wallet on screen.
pub const LIFECYCLE_USER_LOCK: u32 = 8;
/// Closes the passphrase-account vault for a user, who asks [`vault_admission`] first.
/// `BACKGROUND` closes it by itself.
pub const LIFECYCLE_CLOSE_HIDDEN: u32 = 9;
/// A network switch ended. Its answer waits until no Lock or hidden close is
/// still draining, so the caller's next request is not refused as busy.
pub const LIFECYCLE_SETTLE: u32 = 10;
/// The screen that private work was shown on is replaced, or, when `arg` is
/// one, destroyed.
pub const LIFECYCLE_DETACHED: u32 = 11;

/// Cancels the scan of the one signing round. An earlier response stays.
pub const LIFECYCLE_ROUND_CANCEL: u32 = 12;
/// Ends the whole signing round.
pub const LIFECYCLE_ROUND_END: u32 = 13;
/// Native hid the response.
pub const LIFECYCLE_ROUND_HIDE: u32 = 14;
/// The credential work of an approval drained. `arg` is one when the prompt was
/// closed or expired, so the review may stay.
pub const LIFECYCLE_ROUND_SETTLED: u32 = 15;

/// Cover private content.
pub const LIFECYCLE_EFFECT_COVER: u32 = 1;
/// Release the response QR, previews and keep-awake, and retire registered work.
pub const LIFECYCLE_EFFECT_RETIRE: u32 = 2;
/// End every flow that was bound to the replaced screen.
pub const LIFECYCLE_EFFECT_END_OWNERS: u32 = 4;
/// Cancel the protected operation and a camera permission request.
pub const LIFECYCLE_EFFECT_STOP: u32 = 8;
/// Reset the native session that no work owns.
pub const LIFECYCLE_EFFECT_IDLE_RESET: u32 = 32;
/// Publish the retired session.
pub const LIFECYCLE_EFFECT_PUBLISH: u32 = 64;
/// Ask the OS not to suspend the process until `RELEASE`.
pub const LIFECYCLE_EFFECT_HOLD: u32 = 128;
pub const LIFECYCLE_EFFECT_RELEASE: u32 = 256;
/// Resume owners that waited for the Lock, if the app is in the foreground.
pub const LIFECYCLE_EFFECT_RESUME: u32 = 512;
/// Ask for a fresh public frame behind the cover.
pub const LIFECYCLE_EFFECT_REFRESH_COVER: u32 = 1024;
/// The painted public frame stays. The cover only observes that Lock settled.
pub const LIFECYCLE_EFFECT_KEEP_FRAME: u32 = 2048;
/// Show the public retry screen. The fence stays.
pub const LIFECYCLE_EFFECT_LOCK_FAILED: u32 = 4096;
/// The signing approval ran out of time. End its credential work as expired.
pub const LIFECYCLE_EFFECT_EXPIRE_APPROVAL: u32 = 8192;
/// The signing round is closing. Cancel its credential work.
pub const LIFECYCLE_EFFECT_CANCEL_APPROVAL: u32 = 16384;
/// A signing cleanup still waits after the protected-action cap. Tell the user.
pub const LIFECYCLE_EFFECT_CLEANUP_DELAYED: u32 = 32768;

pub const LIFECYCLE_REPLY_LOCKED: u32 = 1;
pub const LIFECYCLE_REPLY_BUSY: u32 = 2;
pub const LIFECYCLE_REPLY_STORAGE: u32 = 3;
/// A newer Lock or selection replaced the ticket.
pub const LIFECYCLE_REPLY_INTERRUPTED: u32 = 4;
pub const LIFECYCLE_REPLY_CLOSED: u32 = 5;
pub const LIFECYCLE_REPLY_NOT_OPEN: u32 = 6;
pub const LIFECYCLE_REPLY_SETTLED: u32 = 7;
/// Nothing of the signing round is left.
pub const LIFECYCLE_REPLY_ROUND_CLOSED: u32 = 8;
/// The scan ended and the earlier response stays.
pub const LIFECYCLE_REPLY_ROUND_RETAINED: u32 = 9;
/// There was nothing to cancel or end.
pub const LIFECYCLE_REPLY_ROUND_ABSENT: u32 = 10;
pub const LIFECYCLE_REPLY_ROUND_HIDDEN: u32 = 11;
/// The same review may be approved again.
pub const LIFECYCLE_REPLY_ROUND_REVIEW: u32 = 12;
/// The round signed.
pub const LIFECYCLE_REPLY_ROUND_RESPONSE: u32 = 13;
/// Rust decided a camera permission answer from the OS authorization status.
pub const LIFECYCLE_REPLY_PERMISSION_GRANTED: u32 = 14;
pub const LIFECYCLE_REPLY_PERMISSION_DENIED: u32 = 15;
pub const LIFECYCLE_REPLY_PERMISSION_UNAVAILABLE: u32 = 16;

/// Auto-lock admits protected work in this foreground.
pub const LIFECYCLE_FLAG_ADMITTED: u32 = 1;
/// Run one `DRAIN` on the native worker now.
pub const LIFECYCLE_FLAG_DRAIN: u32 = 2;
/// The pending permission prompt consumed this Android leave hint.
pub const LIFECYCLE_FLAG_USER_LEAVE_CONSUMED: u32 = 4;
/// `vault_flow_selected_event` only: this exact selected request mailbox is
/// live and owns the scanProgress/scanReady event, so native omits the direct
/// sharedSpendEvent and relies on the mailbox hint and read.
pub const LIFECYCLE_FLAG_SELECTED_MAILBOX: u32 = 8;

const LOCK_EFFECTS: u32 =
    LIFECYCLE_EFFECT_COVER | LIFECYCLE_EFFECT_RETIRE | LIFECYCLE_EFFECT_PUBLISH;
/// Leaves nothing private on screen or running, whatever the owner can report.
const LEAVE_EFFECTS: u32 = LIFECYCLE_EFFECT_COVER | LIFECYCLE_EFFECT_RETIRE | LIFECYCLE_EFFECT_STOP;

/// A failed report cannot reach the owner's request state. Native still locks
/// only once until a report succeeds again.
static FAILED_REPORT_LOCK: AtomicBool = AtomicBool::new(false);

pub const VAULT_DIRTY_CREDENTIAL: u32 = 1 << 0;
pub const VAULT_DIRTY_PROTECTED: u32 = 1 << 1;
pub const VAULT_DIRTY_REVEAL: u32 = 1 << 2;
pub const VAULT_DIRTY_SWITCH: u32 = 1 << 3;
pub const VAULT_DIRTY_SETTINGS: u32 = 1 << 4;
pub const VAULT_DIRTY_PRESENTATION: u32 = 1 << 5;
pub const VAULT_DIRTY_SETUP: u32 = 1 << 6;
pub const VAULT_DIRTY_PASSPHRASE_ACCOUNT: u32 = 1 << 7;
pub const VAULT_DIRTY_ADDITION: u32 = 1 << 8;
pub const VAULT_DIRTY_CAMERA: u32 = 1 << 9;
pub const VAULT_DIRTY_PERMISSION: u32 = 1 << 10;
pub const VAULT_DIRTY_ADDRESS_FLOW: u32 = 1 << 11;
pub const VAULT_DIRTY_UNIFIED_FLOW: u32 = 1 << 12;

#[repr(C)]
#[derive(Debug, PartialEq, Eq)]
pub struct VaultLifecycleResult {
    pub status: VaultNativeStatus,
    pub effects: u32,
    pub dirty_owners: u32,
    /// The answer for the asked ticket, or zero while it waits.
    pub reply: u32,
    pub flags: u32,
    /// A `USER_LOCK` or `CLOSE_HIDDEN` that waits. Zero when refused.
    pub ticket: u64,
    /// Zero leaves the timer alone. Otherwise replace it: `WAKE` in this many ms.
    pub wake_ms: u64,
}

impl VaultLifecycleResult {
    /// Scan state machines return local commands. Only OS actions enter effects.
    pub(super) fn merge_scan(&mut self, commands: u32) {
        let mut actions = commands;
        for (signal, dirty) in [
            (
                address_flow::SCAN_SIGNAL_FLOW_CHANGED,
                VAULT_DIRTY_ADDRESS_FLOW,
            ),
            (camera::SCAN_SIGNAL_CAMERA_CHANGED, VAULT_DIRTY_CAMERA),
            (
                super::unified_flow::SCAN_SIGNAL_UNIFIED_CHANGED,
                VAULT_DIRTY_UNIFIED_FLOW,
            ),
            (
                camera_permission::SCAN_SIGNAL_PERMISSION_CHANGED,
                VAULT_DIRTY_PERMISSION,
            ),
        ] {
            if actions & signal != 0 {
                self.dirty_owners |= dirty;
                actions &= !signal;
            }
        }
        self.effects |= actions;
    }

    #[cfg(test)]
    pub(crate) fn scan_commands(&self) -> u32 {
        let mut commands = self.effects;
        for (signal, dirty) in [
            (
                address_flow::SCAN_SIGNAL_FLOW_CHANGED,
                VAULT_DIRTY_ADDRESS_FLOW,
            ),
            (camera::SCAN_SIGNAL_CAMERA_CHANGED, VAULT_DIRTY_CAMERA),
            (
                super::unified_flow::SCAN_SIGNAL_UNIFIED_CHANGED,
                VAULT_DIRTY_UNIFIED_FLOW,
            ),
            (
                camera_permission::SCAN_SIGNAL_PERMISSION_CHANGED,
                VAULT_DIRTY_PERMISSION,
            ),
        ] {
            assert_eq!(self.effects & signal, 0);
            if self.dirty_owners & dirty != 0 {
                commands |= signal;
            }
        }
        commands
    }

    pub(crate) fn new(effects: u32, flags: u32) -> Self {
        Self {
            status: VaultNativeStatus::Ok,
            effects,
            dirty_owners: 0,
            reply: 0,
            flags,
            ticket: 0,
            wake_ms: 0,
        }
    }

    /// A failure admits nothing and locks once. The worker step still erases
    /// what a poisoned owner holds.
    pub(crate) fn fail_closed(status: VaultNativeStatus) -> Self {
        let first = !FAILED_REPORT_LOCK.swap(true, Ordering::SeqCst);
        Self {
            status,
            reply: LIFECYCLE_REPLY_STORAGE,
            ..Self::new(
                if first { LOCK_EFFECTS } else { 0 },
                if first { LIFECYCLE_FLAG_DRAIN } else { 0 },
            )
        }
    }
}

/// Reports one event. `now_ms` is the native sleep-inclusive monotonic clock.
#[unsafe(no_mangle)]
pub extern "C" fn vault_lifecycle_event(
    event: u32,
    now_ms: u64,
    facts: u32,
    arg: u64,
) -> VaultLifecycleResult {
    let mut result = catch_unwind(|| {
        let setup = (setup_flow::LIFECYCLE_SETUP_FLOW_END..=setup_flow::LIFECYCLE_SETUP_RESUME)
            .contains(&event);
        // Only the native report must leave room for a new approval window.
        // Elapsed time can legitimately take the effective time past that bound.
        if crate::round_api::validate_now_ms(now_ms).is_err()
            || (!setup && facts & !KNOWN_FACTS != 0)
        {
            return if setup {
                setup_flow::invalid_input_result()
            } else {
                VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput)
            };
        }
        // Drain owns a Gate-backed worker phase. Never run it under Viewing.
        let drained = (event == LIFECYCLE_DRAIN).then(|| drain(now_ms));
        if matches!(event, LIFECYCLE_USER_LOCK | LIFECYCLE_CLOSE_HIDDEN) && cleanup_if_poisoned() {
            if event == LIFECYCLE_USER_LOCK {
                crate::wallet_api::invalidate_pending();
            }
            let mut result = VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal);
            unhealthy_follow(&mut result);
            return result;
        }
        let mut post = PostLockActions::default();
        let network_entry = (matches!(
            event,
            LIFECYCLE_BACKGROUND | LIFECYCLE_WAKE | LIFECYCLE_USER_LOCK | LIFECYCLE_CLOSE_HIDDEN
        ) || (LIFECYCLE_SCAN_START..=LIFECYCLE_EFFECTS_DONE).contains(&event)
            || (super::unified_flow::LIFECYCLE_UNIFIED_SCAN_START
                ..=super::unified_flow::LIFECYCLE_UNIFIED_EFFECTS_DONE)
                .contains(&event)
            || (camera::LIFECYCLE_CAMERA_START..=camera::LIFECYCLE_CAMERA_EFFECTS_DONE)
                .contains(&event))
        .then(crate::network_api::entry);
        let mut guard = transition_lock().ok();
        let now_ms = guard
            .as_deref_mut()
            .map_or(now_ms, |owner| owner.observe_clock(now_ms));
        let mut full = false;
        let mut camera_event = false;
        let mut result = if setup {
            setup_flow::event_locked(guard.as_deref_mut(), event, now_ms, facts, arg)
        } else if event == LIFECYCLE_EFFECTS_DONE {
            if camera_permission::is_effect_ack(arg) {
                camera_permission::event_locked(guard.as_deref_mut(), event, now_ms, facts, arg)
            } else {
                address_flow::event_locked(
                    guard.as_deref_mut(),
                    &mut post,
                    event,
                    now_ms,
                    facts,
                    arg,
                )
            }
        } else if (LIFECYCLE_SCAN_START..LIFECYCLE_EFFECTS_DONE).contains(&event) {
            address_flow::event_locked(guard.as_deref_mut(), &mut post, event, now_ms, facts, arg)
        } else if (super::unified_flow::LIFECYCLE_UNIFIED_SCAN_START
            ..=super::unified_flow::LIFECYCLE_UNIFIED_EFFECTS_DONE)
            .contains(&event)
        {
            super::unified_flow::event_locked(guard.as_deref_mut(), event, now_ms, facts, arg)
        } else if (camera_permission::LIFECYCLE_PERMISSION_REQUEST
            ..=camera_permission::LIFECYCLE_USER_LEAVE)
            .contains(&event)
        {
            camera_permission::event_locked(guard.as_deref_mut(), event, now_ms, facts, arg)
        } else if (camera::LIFECYCLE_CAMERA_START..=camera::LIFECYCLE_CAMERA_EFFECTS_DONE)
            .contains(&event)
        {
            camera_event = true;
            camera::event_locked(guard.as_deref_mut(), &mut post, event, now_ms, facts, arg)
        } else {
            full = true;
            if let Some(value) = drained {
                value
            } else if let Some(owner) = guard.as_deref_mut() {
                lifecycle_event(owner, &mut post, event, now_ms, facts, arg)
            } else {
                VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal)
            }
        };
        if let Some(owner) = guard.as_deref_mut() {
            if full || setup {
                follow_locked(owner, &mut post, event, now_ms, &mut result, full);
            }
            if !camera_event {
                camera::follow_locked(owner, now_ms, &mut result);
            }
            if !setup {
                crate::wallet_api::biometric_settings::settings_follow_locked(
                    owner,
                    now_ms,
                    &mut result,
                );
                crate::wallet_api::presentation::presentation_follow_locked(
                    owner,
                    now_ms,
                    &mut result,
                );
            }
            // Admission and scan acknowledgements must not start an unrelated
            // grace timer. An existing timer stays armed on zero.
            let scheduled = result.wake_ms != 0 || setup;
            finalize_envelope_locked(owner, now_ms, &mut result);
            if !scheduled && result.dirty_owners & (VAULT_DIRTY_CAMERA - 1) == 0 {
                result.wake_ms = 0;
            }
        } else {
            if full || setup {
                unhealthy_follow(&mut result);
            } else {
                camera::mark_unhealthy_if_slot(&mut result);
            }
        }
        drop(guard);
        drop(network_entry);
        post.run(now_ms, &mut result);
        result
    })
    .unwrap_or_else(|_| VaultLifecycleResult::fail_closed(VaultNativeStatus::Internal));

    // An owner that cannot answer still may not leave private work running.
    if result.status != VaultNativeStatus::Ok
        && matches!(event, LIFECYCLE_ACTIVE..=LIFECYCLE_LOCK_NOW)
    {
        result.effects |= LEAVE_EFFECTS;
    }
    result
}

fn unhealthy_follow(result: &mut VaultLifecycleResult) {
    if result.effects != 0 {
        result.merge_scan(
            address_flow::CLOSE_EFFECTS
                | address_flow::SCAN_SIGNAL_FLOW_CHANGED
                | super::unified_flow::LIFECYCLE_EFFECT_UNIFIED_COVER
                | super::unified_flow::LIFECYCLE_EFFECT_UNIFIED_RETIRE
                | super::unified_flow::SCAN_SIGNAL_UNIFIED_CHANGED,
        );
    }
    camera::mark_unhealthy_if_slot(result);
}

/// A direct export or lifecycle call owns its timeout request, including early
/// returns and unwinding. Take the request before releasing Viewing and only
/// then enter the wallet gate. No unrelated thread can consume the request.
pub(super) struct TransitionLock(Option<std::sync::MutexGuard<'static, ViewingOwner>>);
pub(super) fn transition_lock() -> Result<TransitionLock, VaultNativeStatus> {
    healthy_lock().map(|guard| TransitionLock(Some(guard)))
}
impl std::ops::Deref for TransitionLock {
    type Target = ViewingOwner;
    fn deref(&self) -> &ViewingOwner {
        self.0.as_deref().expect("live transition")
    }
}
impl std::ops::DerefMut for TransitionLock {
    fn deref_mut(&mut self) -> &mut ViewingOwner {
        self.0.as_deref_mut().expect("live transition")
    }
}
impl Drop for TransitionLock {
    fn drop(&mut self) {
        let lock = std::mem::take(&mut self.flows.protected.lock_requested);
        drop(self.0.take());
        if lock {
            let _ = wallet_selection::lock();
        }
    }
}

#[derive(Default)]
pub(super) struct PostLockActions {
    pub(super) session: Option<crate::SessionState>,
    pub(super) round: Option<crate::round_api::RoundRetirement>,
    grants: Option<(u64, Vec<zeroize::Zeroizing<Vec<u8>>>)>,
    setup: Option<setup_flow::DeferredWork>,
    pub(super) extra: Option<(u64, bool, bool)>,
    pub(super) failed_lock: bool,
}
impl PostLockActions {
    pub(super) fn run(self, now_ms: u64, result: &mut VaultLifecycleResult) {
        #[cfg(test)]
        if self.session.is_some() {
            assert!(
                owner().try_lock().is_ok(),
                "detached session still under Viewing"
            );
        }
        drop(self.session);
        drop(self.round);
        if self.failed_lock {
            session::retire_failed_user_lock();
        }
        if let Some((ticket, grants)) = self.grants {
            operation::release_credential_grants_off_main(ticket, grants);
        }
        if let Some(work) = self.setup {
            setup_flow::run_deferred(work, now_ms);
        }
        if let Some(work) = self.extra {
            passphrase_account::run_follow(work, now_ms);
            if let Ok(mut owner) = healthy_lock() {
                passphrase_account::merge_owner_result(&mut owner, now_ms, result);
                finalize_envelope_locked(&owner, now_ms, result);
            }
        }
    }
}

fn follow_locked(
    owner: &mut ViewingOwner,
    post: &mut PostLockActions,
    event: u32,
    now_ms: u64,
    result: &mut VaultLifecycleResult,
    full: bool,
) {
    let ready_wake = if matches!(
        event,
        LIFECYCLE_DRAIN | LIFECYCLE_CLOSE_HIDDEN | LIFECYCLE_SETTLE
    ) {
        result.wake_ms
    } else {
        0
    };
    address_flow::follow_locked(owner, post, now_ms, result);
    camera_permission::follow_locked(owner, event, result);
    super::unified_flow::follow_locked(owner, now_ms, result);
    if full {
        operation::credential_follow_locked(owner, now_ms, result);
        protected::follow_locked(owner, now_ms, result);
        reveal_flow::follow_locked(owner, now_ms, result);
        network::protected_switch::follow_locked(owner, now_ms, result);
    }
    post.setup = setup_flow::take_deferred(owner);
    setup_flow::follow_locked(owner, now_ms, result);
    post.grants = operation::take_grants_locked(owner);
    passphrase_account::follow_locked(owner, post, now_ms, result);
    addition_flow::follow_locked(owner, now_ms, result);
    keep_earlier_wake(result, ready_wake);
}

fn lifecycle_event(
    owner: &mut ViewingOwner,
    post: &mut PostLockActions,
    event: u32,
    now_ms: u64,
    facts: u32,
    arg: u64,
) -> VaultLifecycleResult {
    match event {
        LIFECYCLE_ACTIVE => report(owner, AutoLockEvent::Active, now_ms, facts, 0),
        LIFECYCLE_INACTIVE => report(owner, AutoLockEvent::Inactive, now_ms, facts, 0),
        LIFECYCLE_BACKGROUND => {
            let event = AutoLockEvent::Background;
            let mut result = report(owner, event, now_ms, facts, 0);
            // Only an established hidden account can outlive this leave event.
            if result.effects & (LIFECYCLE_EFFECT_STOP | LIFECYCLE_EFFECT_PUBLISH)
                == LIFECYCLE_EFFECT_STOP
                && owner.selection.active_hidden.is_none()
                && session::request_close_locked(owner, now_ms).is_ok()
            {
                hold(owner, now_ms, facts, &mut result);
                wait(owner, now_ms, &mut result);
            }
            result
        }
        LIFECYCLE_LOCK_NOW => report(owner, AutoLockEvent::LockNow, now_ms, facts, arg),
        LIFECYCLE_ADMISSION => report(owner, AutoLockEvent::Admission, now_ms, facts, 0),
        LIFECYCLE_WAKE => {
            let settled = session::settle(owner, now_ms, facts);
            let mut result = report(owner, AutoLockEvent::Wake, now_ms, facts, arg);
            result.effects |= settled;
            result
        }

        LIFECYCLE_ROUND_CANCEL..=LIFECYCLE_ROUND_SETTLED => round(owner, event, now_ms, arg),
        LIFECYCLE_USER_LOCK => user_lock(owner, post, now_ms, facts, arg != 0),
        LIFECYCLE_CLOSE_HIDDEN => close_hidden(owner, now_ms),
        LIFECYCLE_SETTLE => settled(owner, now_ms),
        // Native already covered the screen it is replacing. A held camera
        // still closes, whatever the argument.
        LIFECYCLE_DETACHED => {
            owner.scans.camera.close_for_lifecycle();
            let mut result = VaultLifecycleResult::new(
                LIFECYCLE_EFFECT_END_OWNERS
                    | if arg != 0 {
                        LEAVE_EFFECTS & !LIFECYCLE_EFFECT_COVER
                    } else {
                        0
                    },
                0,
            );
            for (changed, bit) in [
                (
                    network::protected_switch::detached(owner, now_ms),
                    VAULT_DIRTY_SWITCH,
                ),
                (reveal_flow::detached(owner, now_ms), VAULT_DIRTY_REVEAL),
                (
                    protected::ProtectedSlot::detached(owner, now_ms),
                    VAULT_DIRTY_PROTECTED,
                ),
                (
                    setup_flow::detached_locked(owner, now_ms),
                    VAULT_DIRTY_SETUP,
                ),
                (
                    passphrase_account::detached_locked(owner, now_ms),
                    VAULT_DIRTY_PASSPHRASE_ACCOUNT,
                ),
                (
                    addition_flow::detached_locked(owner, now_ms),
                    VAULT_DIRTY_ADDITION,
                ),
            ] {
                if changed {
                    result.dirty_owners |= bit;
                }
            }
            result
        }
        _ => VaultLifecycleResult::fail_closed(VaultNativeStatus::InvalidInput),
    }
}

/// `arg` is the ticket of a `Wake`, or whether a `LockNow` also lost its screen.
fn report(
    owner: &mut ViewingOwner,
    event: AutoLockEvent,
    now_ms: u64,
    facts: u32,
    arg: u64,
) -> VaultLifecycleResult {
    FAILED_REPORT_LOCK.store(false, Ordering::SeqCst);
    let device_safe = facts & VAULT_FACT_DEVICE_SAFE != 0;
    let was_foreground = owner.lifecycle.auto_lock.is_foreground();
    let decision = decide(owner, event, now_ms, device_safe);
    owner
        .scans
        .camera_permission
        .observe(event, now_ms, decision.lock);
    owner.scans.camera.observe(event, now_ms, decision.lock);
    owner.flows.operation.observe(event, now_ms, decision.lock);
    network::protected_switch::observe(owner, event, now_ms, decision.lock);
    reveal_flow::observe(owner, event, now_ms, decision.lock);
    protected::ProtectedSlot::observe(owner, event, now_ms, decision.lock);
    owner
        .settings
        .biometric_settings
        .observe(event, now_ms, decision.lock);
    owner
        .settings
        .presentation_write
        .observe(event, now_ms, decision.lock);
    setup_flow::observe(owner, event, now_ms, decision.lock);
    passphrase_account::observe(owner, event, now_ms, decision.lock);
    addition_flow::observe(owner, event, now_ms, decision.lock);
    let control = &mut owner.lifecycle.session_control;
    let mut flags = 0;
    if decision.admitted {
        flags |= LIFECYCLE_FLAG_ADMITTED;
    }
    let mut waits = decision.request
        || decision.entered
        || owner.lifecycle.auto_lock.grace_ms(now_ms).is_some();
    match event {
        AutoLockEvent::Active if device_safe => {
            control.foreground_returned();
            waits = true;
        }
        // A failed lifecycle Lock is idle behind its fence. Ask again.
        AutoLockEvent::LockNow => {
            control.retry_idle_lock();
            waits = true;
        }
        AutoLockEvent::Inactive | AutoLockEvent::Background => control.foreground_left(),
        AutoLockEvent::Wake => waits = true,
        _ => {}
    }
    let mut result = VaultLifecycleResult::new(0, flags);
    let round_ticket = crate::round_api::flow::owns(arg);
    if event == AutoLockEvent::Wake && arg != 0 && !round_ticket {
        result.reply = control.reply(arg, owner.selection.generation);
        if result.reply != 0 {
            control.answered(arg);
        }
    }
    result.effects = effects(owner, event, facts, arg != 0, &decision);
    if event == AutoLockEvent::Wake {
        let round = crate::round_api::flow::wake(owner, now_ms, arg);
        result.effects |= round.effects;
        if round_ticket {
            result.reply = round.reply;
        }
    }
    if matches!(event, AutoLockEvent::Active | AutoLockEvent::Wake)
        && crate::round_api::approval_expired(owner)
    {
        result.effects |= LIFECYCLE_EFFECT_EXPIRE_APPROVAL;
    }
    if event == AutoLockEvent::Inactive && !was_foreground {
        // One inactive interval resets once, however often the OS reports it.
        result.effects &= !LIFECYCLE_EFFECT_IDLE_RESET;
    }
    if decision.entered || event == AutoLockEvent::Wake || event == AutoLockEvent::Active {
        hold(owner, now_ms, facts, &mut result);
    }
    if waits || owner.scans.camera.has_wait() || owner.flows.protected.has_hidden_closing() {
        wait(owner, now_ms, &mut result);
    }
    result
}

/// What native runs for this event, after the registry already retired its work.
fn effects(
    owner: &ViewingOwner,
    event: AutoLockEvent,
    facts: u32,
    screen_lost: bool,
    decision: &AutoLockDecision,
) -> u32 {
    let lock = if decision.request { LOCK_EFFECTS } else { 0 };
    let inactive = event == AutoLockEvent::Inactive;
    // Only an OS transition may stop native owners. A wake or an admission check
    // that finds the grace over reports the Lock and nothing else.
    let leaves = inactive
        || decision.entered
        || decision.lock && matches!(event, AutoLockEvent::Active | AutoLockEvent::LockNow);
    if !leaves {
        let idle = event == AutoLockEvent::Active
            && decision.admitted
            && facts & VAULT_FACT_FOREGROUND != 0
            && session_is_idle(owner, facts);
        return lock | if idle { LIFECYCLE_EFFECT_IDLE_RESET } else { 0 };
    }
    let mut effects = lock | LIFECYCLE_EFFECT_RETIRE;
    if decision.lock {
        effects |= LIFECYCLE_EFFECT_COVER;
    }
    // Retained work keeps its exact operation, and Rust's pending camera
    // permission prompt is the reason for this inactivity. A Lock in a
    // foreground that stays on screen retires registered work and resumes after
    // it drains.
    let prompt = inactive && !decision.lock && owner.scans.camera_permission.pending();
    let stays = event == AutoLockEvent::LockNow
        && !screen_lost
        && facts & VAULT_FACT_DEVICE_SAFE != 0
        && owner.lifecycle.auto_lock.is_foreground();
    if !owner.lifecycle.private_work.any_live() && !prompt && !stays {
        effects |= LIFECYCLE_EFFECT_STOP;
        if inactive && !decision.lock && session_is_idle(owner, facts) {
            effects |= LIFECYCLE_EFFECT_IDLE_RESET;
        }
    }
    effects
}

/// Keeps the process running while the background still owes a Lock, a close or
/// a native cleanup. A kept signing display and a grace period owe nothing.
fn hold(owner: &mut ViewingOwner, now_ms: u64, facts: u32, result: &mut VaultLifecycleResult) {
    let live = owner.lifecycle.private_work.any_live();
    let owes = owner.lifecycle.auto_lock.is_background()
        && (owner.lifecycle.session_control.next_wake(now_ms).is_some()
            || owner.lifecycle.private_work.any_retired()
            || !live && facts & VAULT_FACT_OPERATION != 0);
    result.effects |= owner.lifecycle.session_control.hold(now_ms, owes);
}

/// Asks for a worker step when one is due, and for the next wake.
pub(super) fn wait(owner: &mut ViewingOwner, now_ms: u64, result: &mut VaultLifecycleResult) {
    if owner.lifecycle.session_control.queue_drain() | crate::round_api::flow::queue_step(owner) {
        result.flags |= LIFECYCLE_FLAG_DRAIN;
    }
    result.wake_ms = next_wake(owner, now_ms).unwrap_or(0);
}

pub(super) fn keep_earlier_wake(result: &mut VaultLifecycleResult, earlier: u64) {
    result.wake_ms = match (result.wake_ms, earlier) {
        (0, earlier) | (earlier, 0) => earlier,
        (current, earlier) => current.min(earlier),
    };
}

/// Direct credential/setup results carry every other owner's pending effect
/// and the single earliest wake, because native keeps one timer across all
/// owners.
pub(crate) fn merge_credential_result(now_ms: u64, result: &mut VaultLifecycleResult) {
    let mut post = PostLockActions::default();
    let Ok(mut owner) = transition_lock() else {
        unhealthy_follow(result);
        return;
    };
    let now_ms = owner.observe_clock(now_ms);
    follow_locked(&mut owner, &mut post, u32::MAX, now_ms, result, false);
    camera::follow_locked(&mut owner, now_ms, result);
    finalize_envelope_locked(&owner, now_ms, result);
    drop(owner);
    post.run(now_ms, result);
}

pub(super) fn finalize_envelope_locked(
    owner: &ViewingOwner,
    now_ms: u64,
    result: &mut VaultLifecycleResult,
) {
    if owner.flows.operation.pending_effect() {
        result.dirty_owners |= VAULT_DIRTY_CREDENTIAL;
    }
    if owner.flows.protected.pending_effect() {
        result.dirty_owners |= VAULT_DIRTY_PROTECTED;
    }
    if owner.flows.reveal.pending_effect() {
        result.dirty_owners |= VAULT_DIRTY_REVEAL;
    }
    if owner.flows.network.switch_flow.pending_effect() {
        result.dirty_owners |= VAULT_DIRTY_SWITCH;
    }
    if owner.settings.biometric_settings.pending_effect() {
        result.dirty_owners |= VAULT_DIRTY_SETTINGS;
    }
    if owner.settings.presentation_write.pending_effect() {
        result.dirty_owners |= VAULT_DIRTY_PRESENTATION;
    }
    if owner.flows.setup.pending_effect() {
        result.dirty_owners |= VAULT_DIRTY_SETUP;
    }
    if owner.flows.passphrase_account.pending_effect() {
        result.dirty_owners |= VAULT_DIRTY_PASSPHRASE_ACCOUNT;
    }
    if owner.flows.addition.pending_effect() {
        result.dirty_owners |= VAULT_DIRTY_ADDITION;
    }
    if owner.scans.camera_permission.has_pending_effect() {
        result.dirty_owners |= VAULT_DIRTY_PERMISSION;
    }
    if let Some(wake) = next_wake(owner, now_ms) {
        result.wake_ms = if result.wake_ms == 0 {
            wake
        } else {
            result.wake_ms.min(wake)
        };
    }
}

pub(super) fn merge_setup_result(now_ms: u64, result: &mut VaultLifecycleResult) {
    merge_credential_result(now_ms, result);
}

/// The earliest of everything that waits, because native keeps one timer.
fn next_wake(owner: &ViewingOwner, now_ms: u64) -> Option<u64> {
    let now_ms = now_ms.max(owner.scans.round.reported_ms());
    owner
        .lifecycle
        .session_control
        .next_wake(now_ms)
        .into_iter()
        .chain(owner.lifecycle.auto_lock.grace_ms(now_ms))
        .chain(owner.scans.address_flows.wake(now_ms))
        .chain(owner.lifecycle.session_control.hold_wake())
        .chain(owner.scans.camera_permission.wake(now_ms))
        .chain(owner.scans.camera.wake(now_ms))
        .chain(owner.flows.operation.wake(now_ms))
        .chain(owner.flows.protected.wake(now_ms))
        .chain(owner.flows.reveal.wake(now_ms))
        .chain(owner.flows.network.switch_flow.wake(now_ms))
        .chain(owner.settings.biometric_settings.wake(now_ms))
        .chain(owner.settings.presentation_write.wake(now_ms))
        .chain(owner.flows.setup.wake(now_ms))
        .chain(owner.flows.passphrase_account.wake(now_ms))
        .chain(owner.flows.addition.wake(now_ms))
        .chain(crate::round_api::approval_wake(owner))
        .chain(crate::round_api::flow::next_wake(owner, now_ms))
        .min()
}

fn decide(
    owner: &mut ViewingOwner,
    event: AutoLockEvent,
    now_ms: u64,
    device_safe: bool,
) -> AutoLockDecision {
    let lock_pending = owner.lifecycle.session_control.lock_pending();
    let prompt = owner.scans.camera_permission.pending()
        || owner.flows.operation.biometric_prompt_pending()
        || owner.settings.biometric_settings.biometric_prompt_pending();
    let hidden = owner.selection.active_hidden.is_some()
        || owner.selection.pending_hidden.is_some()
        || owner.flows.passphrase_account.opening_in_flight();
    owner
        .lifecycle
        .auto_lock
        .observe_hidden(event, now_ms, hidden, prompt);
    let decision = owner
        .lifecycle
        .auto_lock
        .apply(event, now_ms, device_safe, lock_pending);
    match event {
        AutoLockEvent::Active if !decision.lock && !lock_pending => {
            owner.lifecycle.private_work.active()
        }
        AutoLockEvent::Inactive => owner.lifecycle.private_work.inactive(),
        AutoLockEvent::Background => {
            let keep_display = !decision.lock
                && decision.background
                && !owner.lifecycle.session_control.admission_blocked()
                && crate::round_api::can_retain_display(owner);
            owner.lifecycle.private_work.background(keep_display);
        }
        _ => {}
    }
    if decision.request {
        // Publish the session fence in the same viewing critical section as
        // expiry. The drain runs later on the worker.
        owner.lifecycle.session_control.request_lock();
    }
    if decision.lock {
        owner
            .lifecycle
            .private_work
            .retire_all(private_work::VAULT_WORK_RETIRE_LOCK);
    }
    decision
}

fn drain(now_ms: u64) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    if cleanup_if_poisoned() {
        crate::wallet_api::invalidate_pending();
        return VaultLifecycleResult {
            status: VaultNativeStatus::Internal,
            reply: LIFECYCLE_REPLY_STORAGE,
            // `WAKE` fails closed too and answers what native still owes.
            wake_ms: 1,
            ..VaultLifecycleResult::new(LIFECYCLE_EFFECT_LOCK_FAILED, 0)
        };
    }
    // Drain runs before the main transition lock. Release Viewing before
    // the worker takes the Gate, then sample again at the final transition.
    let now_ms = healthy_lock().map_or(now_ms, |mut owner| owner.observe_clock(now_ms));
    let mut result = VaultLifecycleResult::new(
        if session::drain(now_ms) {
            0
        } else {
            LIFECYCLE_EFFECT_LOCK_FAILED
        },
        0,
    );
    crate::round_api::flow::step();
    // The step may have finished something, and `WAKE` gives the answer.
    result.wake_ms = healthy_lock()
        .ok()
        .filter(|owner| {
            owner.lifecycle.session_control.next_wake(now_ms).is_some()
                || crate::round_api::flow::next_wake(owner, now_ms).is_some()
                || owner.flows.operation.wake(now_ms).is_some()
                || owner.flows.protected.wake(now_ms).is_some()
                || owner.flows.reveal.wake(now_ms).is_some()
                || owner.flows.network.switch_flow.wake(now_ms).is_some()
                || owner.settings.biometric_settings.wake(now_ms).is_some()
                || owner.settings.presentation_write.wake(now_ms).is_some()
        })
        .and_then(|owner| next_wake(&owner, now_ms))
        .unwrap_or(1);
    result
}

fn round(owner: &mut ViewingOwner, event: u32, now_ms: u64, arg: u64) -> VaultLifecycleResult {
    let report = crate::round_api::flow::report(owner, event, now_ms, arg);
    let mut result = VaultLifecycleResult {
        reply: report.reply,
        ticket: report.ticket,
        ..VaultLifecycleResult::new(report.effects, 0)
    };
    wait(owner, now_ms, &mut result);
    result
}

fn user_lock(
    owner: &mut ViewingOwner,
    post: &mut PostLockActions,
    now_ms: u64,
    facts: u32,
    painted: bool,
) -> VaultLifecycleResult {
    owner.scans.camera.close_for_lifecycle();
    let ticket = match session::user_lock_locked(owner, post, now_ms, facts, painted) {
        Ok(ticket) => ticket,
        Err(reply) => {
            // A cleanup that is not confirmed keeps the wallet covered.
            let effects = if reply == LIFECYCLE_REPLY_STORAGE {
                LIFECYCLE_EFFECT_COVER | LIFECYCLE_EFFECT_RETIRE
            } else {
                0
            };
            return VaultLifecycleResult {
                reply,
                ..VaultLifecycleResult::new(effects, 0)
            };
        }
    };
    let mut result = VaultLifecycleResult {
        ticket,
        ..VaultLifecycleResult::new(LIFECYCLE_EFFECT_COVER | LIFECYCLE_EFFECT_RETIRE, 0)
    };
    {
        owner
            .flows
            .operation
            .revoke(operation::VAULT_CREDENTIAL_REASON_LOCK);
        network::protected_switch::observe(owner, AutoLockEvent::LockNow, now_ms, true);
        reveal_flow::observe(owner, AutoLockEvent::LockNow, now_ms, true);
        protected::ProtectedSlot::observe(owner, AutoLockEvent::LockNow, now_ms, true);

        owner
            .settings
            .biometric_settings
            .revoke(crate::wallet_api::biometric_settings::VAULT_SETTINGS_REASON_LOCK);
        owner
            .settings
            .presentation_write
            .revoke(crate::wallet_api::presentation::VAULT_PRESENTATION_WRITE_REASON_LOCK);
        if owner.lifecycle.session_control.keeps_frame() {
            result.effects = LIFECYCLE_EFFECT_RETIRE;
        }
        setup_flow::observe(owner, AutoLockEvent::LockNow, now_ms, true);
        passphrase_account::observe(owner, AutoLockEvent::LockNow, now_ms, true);
        addition_flow::observe(owner, AutoLockEvent::LockNow, now_ms, true);

        wait(owner, now_ms, &mut result);
    }
    result
}

fn close_hidden(owner: &mut ViewingOwner, now_ms: u64) -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult::new(0, 0);
    match session::request_close_locked(owner, now_ms) {
        Ok((ticket, _)) => result.ticket = ticket,
        Err(status) => {
            result.status = status;
            result.reply = LIFECYCLE_REPLY_STORAGE;
            return result;
        }
    }
    {
        owner.lifecycle.session_control.close_granted(result.ticket);
        wait(owner, now_ms, &mut result);
        if owner
            .lifecycle
            .session_control
            .reply(result.ticket, owner.selection.generation)
            != 0
        {
            // Nothing was open, so the next wake already has the answer.
            result.wake_ms = 1;
        }
    }
    result
}

fn settled(owner: &mut ViewingOwner, now_ms: u64) -> VaultLifecycleResult {
    let mut result = VaultLifecycleResult::new(0, 0);

    match owner.lifecycle.session_control.await_settled() {
        Ok(Some(ticket)) => {
            result.ticket = ticket;
            wait(owner, now_ms, &mut result);
            // Only an uncollected answer is left, and the next wake collects it.
            result.wake_ms = result.wake_ms.max(1);
        }
        Ok(None) => result.reply = LIFECYCLE_REPLY_SETTLED,
        Err(status) => {
            result.status = status;
            result.reply = LIFECYCLE_REPLY_STORAGE;
        }
    }
    result
}

/// A result JNI could not deliver leaves its worker step to the next event.
#[cfg(any(test, target_os = "android"))]
pub(crate) fn lifecycle_delivery_failed() {
    if let Ok(mut owner) = owner().lock() {
        owner.lifecycle.session_control.drain_undelivered();
        crate::round_api::flow::step_undelivered(&mut owner);
        address_flow::undelivered(&mut owner);
        owner.flows.operation.undelivered();
        owner.flows.protected.undelivered();
        owner.flows.reveal.undelivered();
        owner.flows.network.switch_flow.undelivered();
        owner.settings.biometric_settings.undelivered();
        owner.settings.presentation_write.undelivered();
        super::unified_flow::undelivered(&mut owner);
        camera::undelivered(&mut owner);
        owner.flows.setup.undelivered();
        owner.flows.passphrase_account.undelivered();
        owner.flows.addition.undelivered();
    }
}

#[cfg(test)]
pub(crate) mod tests;
