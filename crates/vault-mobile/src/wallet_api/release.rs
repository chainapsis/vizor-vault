//! Shared cleanup release state for the credential, settings, presentation
//! and setup-addition owners.
//!
//! One value owns the held wallet token and queued grants, whether command 10
//! (or the deferred addition decision) is still running, the first cancel
//! reason, the strongest truth observed so far, retry attempts/back-off and the
//! worker result.  Owners map the final truth to their own outcome codes, while
//! the rules for what may be reported while a release runs live here.

use std::sync::Arc;
use zeroize::Zeroizing;

use super::CancelOutcome;

/// How much is known about the wallet after attempts so far.  Ordered from
/// clean (no durable change/uncertainty) to worst; a final outcome may never
/// be cleaner than the truth.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) enum ReleaseTruth {
    Clean = 0,
    Changed = 1,
    Uncertain = 2,
}

impl ReleaseTruth {
    pub(crate) fn strongest(self, other: Self) -> Self {
        self.max(other)
    }

    pub(crate) fn from_cancel(cancel: CancelOutcome, commit_sent: bool) -> Self {
        match cancel {
            CancelOutcome::NoToken | CancelOutcome::Unchanged => Self::Clean,
            CancelOutcome::Changed => Self::Changed,
            CancelOutcome::Uncertain => Self::Uncertain,
            CancelOutcome::Unknown => {
                if commit_sent {
                    Self::Uncertain
                } else {
                    Self::Clean
                }
            }
        }
    }
}

/// The one back-off rule for every cleanup wait: first report 10 ms, then
/// double each WAKE/attempt up to 1 s.  Native follows the snapshot
/// `retry_delay_ms` and sends WAKE after it.
pub(crate) const RETRY_FIRST_MS: u64 = 10;
pub(crate) const RETRY_MAX_MS: u64 = 1_000;

pub(crate) fn next_retry_delay(current: u64) -> u64 {
    if current == 0 {
        RETRY_FIRST_MS
    } else {
        current.saturating_mul(2).min(RETRY_MAX_MS)
    }
}

/// The shared release state.  It intentionally has no Clone/Debug: the token
/// and grants are zeroizing secrets owned only here.
pub(crate) struct ReleaseState {
    token: Option<Arc<Zeroizing<Vec<u8>>>>,
    grants: Vec<Zeroizing<Vec<u8>>>,
    running: bool,
    reason: Option<u32>,
    truth: ReleaseTruth,
    attempts: u32,
    retry_delay_ms: u64,
    retry_at_ms: u64,
    worker_result: Option<ReleaseTruth>,
}

impl Default for ReleaseState {
    fn default() -> Self {
        Self {
            token: None,
            grants: Vec::new(),
            running: false,
            reason: None,
            truth: ReleaseTruth::Clean,
            attempts: 0,
            retry_delay_ms: 0,
            retry_at_ms: 0,
            worker_result: None,
        }
    }
}

impl ReleaseState {
    pub(crate) fn new() -> Self {
        Self::default()
    }

    pub(crate) fn token(&self) -> Option<&Arc<Zeroizing<Vec<u8>>>> {
        self.token.as_ref()
    }

    pub(crate) fn token_cloned(&self) -> Option<Arc<Zeroizing<Vec<u8>>>> {
        self.token.clone()
    }

    pub(crate) fn set_token(&mut self, token: Option<Arc<Zeroizing<Vec<u8>>>>) {
        self.token = token;
    }

    pub(crate) fn take_token(&mut self) -> Option<Arc<Zeroizing<Vec<u8>>>> {
        self.token.take()
    }

    pub(crate) fn clear_token(&mut self) {
        self.token = None;
    }

    pub(crate) fn push_grant(&mut self, grant: Zeroizing<Vec<u8>>) {
        self.grants.push(grant);
    }

    pub(crate) fn take_grants(&mut self) -> Vec<Zeroizing<Vec<u8>>> {
        std::mem::take(&mut self.grants)
    }

    #[cfg(test)]
    pub(crate) fn grant_count(&self) -> usize {
        self.grants.len()
    }

    pub(crate) fn remember_reason(&mut self, reason: u32) -> u32 {
        *self.reason.get_or_insert(reason)
    }

    pub(crate) fn reason(&self) -> Option<u32> {
        self.reason
    }

    pub(crate) fn running(&self) -> bool {
        self.running
    }

    pub(crate) fn pending(&self) -> bool {
        self.running
    }

    /// Snapshot retry delay and the matching next wake while a release runs.
    /// Zero once it has settled.
    pub(crate) fn pending_wait_ms(&self, now_ms: u64) -> u64 {
        if !self.running {
            return 0;
        }
        if self.retry_at_ms == 0 {
            RETRY_FIRST_MS
        } else {
            self.retry_at_ms.saturating_sub(now_ms).max(1)
        }
    }

    /// One WAKE while the release runs grows the waiting back-off from 10 ms
    /// to 1 s, matching the native-owned workers' single delay rule.
    pub(crate) fn on_wake(&mut self, now_ms: u64) -> bool {
        if !self.running || (self.retry_at_ms != 0 && now_ms < self.retry_at_ms) {
            return false;
        }
        let next = next_retry_delay(self.retry_delay_ms);
        self.retry_delay_ms = next;
        self.retry_at_ms = now_ms.saturating_add(next);
        self.attempts = self.attempts.saturating_add(1);
        true
    }

    #[cfg(test)]
    pub(crate) fn attempts(&self) -> u32 {
        self.attempts
    }

    #[cfg(test)]
    pub(crate) fn truth(&self) -> ReleaseTruth {
        self.truth
    }

    #[cfg(test)]
    pub(crate) fn worker_result(&self) -> Option<ReleaseTruth> {
        self.worker_result
    }

    /// Starts one release.  A second start while it runs only remembers the
    /// first reason and returns false; it never changes truth or the token.
    pub(crate) fn start(&mut self, reason: Option<u32>) -> bool {
        if let Some(reason) = reason {
            self.remember_reason(reason);
        }
        if self.running {
            return false;
        }
        self.running = true;
        self.attempts = 0;
        self.retry_delay_ms = 0;
        self.retry_at_ms = 0;
        self.worker_result = None;
        true
    }

    /// Finishes the running release with a command-10 answer, using the
    /// shared "unknown after commit is uncertain" rule.
    pub(crate) fn complete_cancel(
        &mut self,
        cancel: CancelOutcome,
        commit_sent: bool,
    ) -> ReleaseTruth {
        self.finish(ReleaseTruth::from_cancel(cancel, commit_sent))
    }

    /// Panic, failed worker start, caller lock loss or time limit: always ends
    /// the release as cleanup uncertainty.
    pub(crate) fn fail(&mut self) -> ReleaseTruth {
        self.finish(ReleaseTruth::Uncertain)
    }

    /// Ends the running release with an owner-classified truth.
    pub(crate) fn finish_truth(&mut self, result: ReleaseTruth) -> ReleaseTruth {
        self.finish(result)
    }

    fn finish(&mut self, result: ReleaseTruth) -> ReleaseTruth {
        self.running = false;
        self.attempts = 0;
        self.retry_delay_ms = 0;
        self.retry_at_ms = 0;
        self.worker_result = Some(result);
        self.truth = self.truth.strongest(result);
        self.truth
    }

    /// Drops the held wallet token only when no release is running.  A flow
    /// that ends while its release is still running keeps the state for the
    /// worker.  Queued grants stay until their caller hands them to cleanup.
    pub(crate) fn clear_if_idle(&mut self) {
        if !self.running {
            self.token = None;
        }
    }
}

#[cfg(test)]
pub(crate) mod control {
    use std::cell::RefCell;
    use std::collections::VecDeque;
    use std::sync::{Condvar, Mutex, OnceLock};

    /// One scripted release attempt result for the deterministic tests.
    #[derive(Clone, Copy, Debug, PartialEq, Eq)]
    pub(crate) enum Attempt {
        Unchanged,
        Pending,
        Uncertain,
        Panic,
        StartFailure,
    }

    pub(crate) struct Job {
        body: Option<Box<dyn FnOnce() + Send>>,
        on_panic: Option<Box<dyn FnOnce() + Send>>,
    }

    #[derive(Default)]
    struct State {
        armed: bool,
        waiting: bool,
        script: Option<Attempt>,
        event_done: bool,
        jobs: VecDeque<Job>,
    }

    fn state() -> &'static (Mutex<State>, Condvar) {
        static STATE: OnceLock<(Mutex<State>, Condvar)> = OnceLock::new();
        STATE.get_or_init(|| (Mutex::new(State::default()), Condvar::new()))
    }

    thread_local! {
        static IMMEDIATE: RefCell<VecDeque<Attempt>> = const { RefCell::new(VecDeque::new()) };
    }

    pub(crate) struct Guard;

    impl Drop for Guard {
        fn drop(&mut self) {
            disarm();
        }
    }

    pub(crate) fn arm() -> Guard {
        let (lock, ready) = state();
        let mut state = lock.lock().unwrap();
        *state = State::default();
        state.armed = true;
        ready.notify_all();
        Guard
    }

    fn disarm() {
        let (lock, ready) = state();
        let mut state = lock.lock().unwrap();
        state.armed = false;
        state.waiting = false;
        state.script = None;
        state.event_done = true;
        state.jobs.clear();
        ready.notify_all();
    }

    pub(crate) fn armed() -> bool {
        let (lock, _) = state();
        lock.lock().unwrap().armed
    }

    /// Registers a cleanup worker instead of spawning a thread.
    pub(crate) fn register_job(body: Box<dyn FnOnce() + Send>, on_panic: Box<dyn FnOnce() + Send>) {
        let (lock, ready) = state();
        lock.lock().unwrap().jobs.push_back(Job {
            body: Some(body),
            on_panic: Some(on_panic),
        });
        ready.notify_all();
    }

    pub(crate) fn job_pending() -> bool {
        let (lock, _) = state();
        !lock.lock().unwrap().jobs.is_empty()
    }

    /// Supplies a scripted attempt to the calling thread (worker job body).
    pub(crate) fn run_job_with(attempt: Attempt) -> bool {
        let job = {
            let (lock, _) = state();
            let mut state = lock.lock().unwrap();
            state.jobs.pop_front()
        };
        let Some(mut job) = job else {
            return false;
        };
        if let Some(body) = job.body.take() {
            IMMEDIATE.with(|slot| slot.borrow_mut().push_back(attempt));
            body();
            IMMEDIATE.with(|slot| slot.borrow_mut().clear());
        }
        true
    }

    /// Drops one controlled job without running its body or callback.
    pub(crate) fn discard_job() -> bool {
        let job = {
            let (lock, _) = state();
            let mut state = lock.lock().unwrap();
            state.jobs.pop_front()
        };
        job.is_some()
    }

    /// Drops the worker body (its token zeroizes) and runs the panic/start
    /// failure callback synchronously, matching a failed start or worker panic.
    pub(crate) fn fail_job() -> bool {
        let job = {
            let (lock, _) = state();
            let mut state = lock.lock().unwrap();
            state.jobs.pop_front()
        };
        let Some(mut job) = job else {
            return false;
        };
        drop(job.body.take());
        crate::wallet_api::invalidate_pending();
        if let Some(on_panic) = job.on_panic.take() {
            on_panic();
        }
        true
    }

    /// Called by the test event thread when it finishes.
    pub(crate) fn event_finished() {
        let (lock, ready) = state();
        let mut state = lock.lock().unwrap();
        state.event_done = true;
        ready.notify_all();
    }

    pub(crate) fn reset_event_done() {
        let (lock, _) = state();
        lock.lock().unwrap().event_done = false;
    }

    pub(crate) fn wait_event_step() {
        let (lock, ready) = state();
        let mut state = lock.lock().unwrap();
        while !state.waiting && !state.event_done {
            state = ready.wait(state).unwrap();
        }
    }

    pub(crate) fn event_done() -> bool {
        let (lock, _) = state();
        lock.lock().unwrap().event_done
    }

    pub(crate) fn attempt_waiting() -> bool {
        let (lock, _) = state();
        lock.lock().unwrap().waiting
    }

    /// Supplies the next result to a blocked synchronous release thread and
    /// waits until that thread consumes it.
    pub(crate) fn supply(attempt: Attempt) {
        let (lock, ready) = state();
        let mut state = lock.lock().unwrap();
        state.script = Some(attempt);
        state.waiting = false;
        ready.notify_all();
        while state.script.is_some() {
            state = ready.wait(state).unwrap();
        }
    }

    /// Blocks a synchronous release thread until the test supplies an attempt.
    fn next_attempt() -> Attempt {
        if let Some(attempt) = IMMEDIATE.with(|slot| slot.borrow_mut().pop_front()) {
            return attempt;
        }
        let (lock, ready) = state();
        let mut state = lock.lock().unwrap();
        if !state.armed {
            // Control was disarmed while a worker body was running; behave as
            // an unchanged release instead of hanging.
            return Attempt::Unchanged;
        }
        state.waiting = true;
        ready.notify_all();
        while state.script.is_none() {
            state = ready.wait(state).unwrap();
        }
        let attempt = state.script.take().expect("scripted attempt");
        state.waiting = false;
        ready.notify_all();
        attempt
    }

    /// A synchronously executing event that may block in a controlled release
    /// attempt. Used by the exhaustive order harnesses.
    pub(crate) struct Deferred<R> {
        rx: std::sync::mpsc::Receiver<Option<R>>,
        handle: Option<std::thread::JoinHandle<()>>,
    }

    impl<R: Send + 'static> Deferred<R> {
        pub(crate) fn try_finish(&mut self) -> Option<Option<R>> {
            self.handle.as_ref()?;
            if !event_done() {
                return None;
            }
            let handle = self.handle.take().expect("pending event handle");
            let _ = handle.join();
            Some(self.rx.recv().ok().flatten())
        }
    }

    pub(crate) fn spawn_call<F, R>(call: F) -> Deferred<R>
    where
        F: FnOnce() -> R + Send + 'static,
        R: Send + 'static,
    {
        reset_event_done();
        let (sender, rx) = std::sync::mpsc::channel();
        let handle = std::thread::spawn(move || {
            let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(call)).ok();
            let _ = sender.send(result);
            event_finished();
        });
        wait_event_step();
        Deferred {
            rx,
            handle: Some(handle),
        }
    }

    /// Delivers one scripted attempt to a waiting synchronous release thread
    /// and waits until that thread either finishes or waits on a new attempt.
    pub(crate) fn supply_and_step(attempt: Attempt) {
        supply(attempt);
        wait_event_step();
    }

    /// All ordered sequences of 1..=4 distinct event kinds from a 12-kind
    /// alphabet, used by the per-owner exhaustive order tests.
    pub(crate) fn each_order(mut visit: impl FnMut(&[u8])) {
        fn recurse(order: &mut Vec<u8>, visit: &mut impl FnMut(&[u8])) {
            if !order.is_empty() {
                visit(order);
            }
            if order.len() == 4 {
                return;
            }
            for event in 0..12u8 {
                if !order.contains(&event) {
                    order.push(event);
                    recurse(order, visit);
                    order.pop();
                }
            }
        }
        let mut order = Vec::with_capacity(4);
        recurse(&mut order, &mut visit);
    }

    type Hook = Box<dyn Fn(&std::panic::PanicHookInfo<'_>) + Sync + Send + 'static>;

    /// Keeps the intentionally caught controlled-release panic out of test
    /// output while forwarding every other panic to the previous hook.
    pub(crate) struct PanicSilencer {
        previous: std::sync::Arc<Mutex<Option<Hook>>>,
    }

    impl PanicSilencer {
        pub(crate) fn new() -> Self {
            let previous = std::sync::Arc::new(Mutex::new(Some(std::panic::take_hook())));
            let hook_previous = std::sync::Arc::clone(&previous);
            std::panic::set_hook(Box::new(move |info| {
                let expected = info
                    .payload()
                    .downcast_ref::<&str>()
                    .is_some_and(|message| *message == "controlled release panic");
                if !expected
                    && let Ok(guard) = hook_previous.lock()
                    && let Some(previous) = guard.as_ref()
                {
                    previous(info);
                }
            }));
            Self { previous }
        }
    }

    impl Drop for PanicSilencer {
        fn drop(&mut self) {
            let previous = self.previous.lock().ok().and_then(|mut slot| slot.take());
            if let Some(previous) = previous {
                std::panic::set_hook(previous);
            }
        }
    }

    fn finish_token_release() {
        crate::wallet_api::invalidate_pending();
    }

    /// Runs one scripted command-10 release loop, including PENDING repeats,
    /// panics, uncertain answers and start-failure uncertainty. Returns None
    /// when no token was held so the normal NoToken path applies.
    pub(crate) fn run(token_present: bool) -> Option<super::CancelOutcome> {
        let immediate = IMMEDIATE.with(|slot| !slot.borrow().is_empty());
        if !immediate && !armed() {
            return None;
        }
        if !token_present {
            return Some(super::CancelOutcome::NoToken);
        }
        loop {
            match next_attempt() {
                Attempt::Unchanged => {
                    finish_token_release();
                    return Some(super::CancelOutcome::Unchanged);
                }
                Attempt::Uncertain | Attempt::StartFailure => {
                    finish_token_release();
                    return Some(super::CancelOutcome::Uncertain);
                }
                Attempt::Pending => continue,
                Attempt::Panic => panic!("controlled release panic"),
            }
        }
    }
}
