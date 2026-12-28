//! Deterministic pauses and fault injection for round race tests.

use super::*;

#[derive(Default)]
pub(super) struct SigningPauseState {
    pub(super) armed: bool,
    pub(super) reached: bool,
    pub(super) released: bool,
}

pub(super) static SIGNING_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

pub(super) static REDISPLAY_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

pub(super) static RETIREMENT_DROP_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

pub(super) static RETIREMENT_FINAL_FENCE_PAUSE: OnceLock<(
    Mutex<SigningPauseState>,
    std::sync::Condvar,
)> = OnceLock::new();

pub(super) static DELIVERY_LOSS_RETIREMENT_DROP_PAUSE: OnceLock<(
    Mutex<SigningPauseState>,
    std::sync::Condvar,
)> = OnceLock::new();

pub(super) static PUBLICATION_RETIREMENT_DROP_PAUSE: OnceLock<(
    Mutex<SigningPauseState>,
    std::sync::Condvar,
)> = OnceLock::new();

pub(super) static INTAKE_CLEANUP_SELECTION_PAUSE: OnceLock<(
    Mutex<SigningPauseState>,
    std::sync::Condvar,
)> = OnceLock::new();

thread_local! {
    pub(super) static DEFERRED_PREPARATION_FAULT: std::cell::Cell<u8> = const { std::cell::Cell::new(0) };
}

pub(super) fn take_deferred_preparation_fault(expected: u8) -> bool {
    DEFERRED_PREPARATION_FAULT.with(|fault| {
        if fault.get() == expected {
            fault.set(0);
            true
        } else {
            false
        }
    })
}

pub(super) static FINISH_AUTHORIZATION_PAUSE: OnceLock<(
    Mutex<SigningPauseState>,
    std::sync::Condvar,
)> = OnceLock::new();

pub(super) static FINISH_PUBLICATION_PAUSE: OnceLock<(
    Mutex<SigningPauseState>,
    std::sync::Condvar,
)> = OnceLock::new();

pub(super) static EXACT_GUARD_FINAL_FENCE_PAUSE: OnceLock<(
    Mutex<SigningPauseState>,
    std::sync::Condvar,
)> = OnceLock::new();

pub(super) static PREPARE_FINAL_FENCE_PAUSE: OnceLock<(
    Mutex<SigningPauseState>,
    std::sync::Condvar,
)> = OnceLock::new();

pub(super) static PREPARE_REPLY_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

pub(super) static ROUND_PROJECTION_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

thread_local! {
    pub(super) static PROJECTED_RESPONSE_GEOMETRY_OVERRIDE: std::cell::RefCell<Option<(usize, usize)>> =
        const { std::cell::RefCell::new(None) };
    pub(super) static COMPLETED_RESPONSE_OVERRIDE: std::cell::RefCell<Option<SigningRoundResponse>> =
        const { std::cell::RefCell::new(None) };
}

pub(super) static APPROVE_FINAL_FENCE_PAUSE: OnceLock<(
    Mutex<SigningPauseState>,
    std::sync::Condvar,
)> = OnceLock::new();

pub(super) static LIFECYCLE_RETIREMENT_DROP_PAUSE: OnceLock<(
    Mutex<SigningPauseState>,
    std::sync::Condvar,
)> = OnceLock::new();

pub(super) static INTAKE_RECEIVE_PAUSE: OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)> =
    OnceLock::new();

pub(super) static INTAKE_FRAME_REPLY_PAUSE: OnceLock<(
    Mutex<SigningPauseState>,
    std::sync::Condvar,
)> = OnceLock::new();

pub(super) static INTAKE_FRAME_FINAL_FENCE_PAUSE: OnceLock<(
    Mutex<SigningPauseState>,
    std::sync::Condvar,
)> = OnceLock::new();

pub(super) static STAGE_ROLLBACK_DRAIN_PAUSE: OnceLock<(
    Mutex<SigningPauseState>,
    std::sync::Condvar,
)> = OnceLock::new();

pub(super) static STAGE_DETACHED_PAYLOAD_DROP_PAUSE: OnceLock<(
    Mutex<SigningPauseState>,
    std::sync::Condvar,
)> = OnceLock::new();

pub(super) static REPLAY_FINAL_FENCE_PAUSE: OnceLock<(
    Mutex<SigningPauseState>,
    std::sync::Condvar,
)> = OnceLock::new();

std::thread_local! {
    pub(super) static WORKER_PAYLOAD_PROBES: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
    pub(super) static WORKER_DRAIN_VIOLATIONS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

pub(super) fn pause_before_publication_for_test() {
    let (state, wake) = SIGNING_PAUSE
        .get_or_init(|| (Mutex::new(SigningPauseState::default()), Default::default()));
    let mut state = state.lock().unwrap();
    if !state.armed {
        return;
    }
    state.reached = true;
    wake.notify_all();
    while !state.released {
        state = wake.wait(state).unwrap();
    }
    *state = SigningPauseState::default();
}

pub(super) fn pause_before_round_projection_for_test() {
    pause_cleanup_once_for_test(&ROUND_PROJECTION_PAUSE);
}

pub(super) fn pause_before_redisplay_fence_for_test() {
    let (state, wake) = REDISPLAY_PAUSE
        .get_or_init(|| (Mutex::new(SigningPauseState::default()), Default::default()));
    let mut state = state.lock().unwrap();
    if !state.armed {
        return;
    }
    state.reached = true;
    wake.notify_all();
    while !state.released {
        state = wake.wait(state).unwrap();
    }
    *state = SigningPauseState::default();
}

pub(super) fn pause_cleanup_once_for_test(
    pause: &'static OnceLock<(Mutex<SigningPauseState>, std::sync::Condvar)>,
) {
    let (state, wake) =
        pause.get_or_init(|| (Mutex::new(SigningPauseState::default()), Default::default()));
    let mut state = state.lock().unwrap();
    if !state.armed {
        return;
    }
    state.armed = false;
    state.reached = true;
    wake.notify_all();
    while !state.released {
        state = wake.wait(state).unwrap();
    }
    *state = SigningPauseState::default();
}

pub(crate) fn pause_before_lifecycle_final_fence_for_test() {
    pause_cleanup_once_for_test(&RETIREMENT_FINAL_FENCE_PAUSE);
}

pub(crate) fn pause_before_lifecycle_retirement_drop_for_test() {
    pause_cleanup_once_for_test(&LIFECYCLE_RETIREMENT_DROP_PAUSE);
}
