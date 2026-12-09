//! Table-driven contract for session lifecycle ordering.
//!
//! Cases live in `session_contract/cases.json`. This file is the adapter that
//! runs them against the current Rust owner through its public C ABI. Events or
//! observations the current Rust code cannot express make the case
//! `Unsupported`; those cases are `#[ignore]`d with the step that adds them.
//! See `session_contract/README.md`.

use std::sync::Mutex;

use serde::Deserialize;
use serde_json::{Value, json};
use vault_mobile::wallet_selection::{self, SwitchTicket};
use vault_mobile::{
    VaultNativeStatus, VaultNativeToken, vault_custody_passphrase_context_prepare,
    vault_custody_viewing_install_prepare, vault_network_bind_current,
    vault_passphrase_context_begin, vault_passphrase_context_close_begin,
    vault_passphrase_context_close_commit, vault_passphrase_context_commit,
    vault_passphrase_context_status, vault_passphrase_context_submit, vault_viewing_install_begin,
    vault_viewing_install_commit,
};
use vault_protocol::NetworkId;
use vault_store::native_vault::{VaultDraft, WORD_COUNT};
use zeroize::Zeroizing;

const CASES_JSON: &str = include_str!("session_contract/cases.json");
const HIDDEN_PASSPHRASE: &[u8] = b"public fixture passphrase";

/// The C ABI owner is process-global, so cases run one at a time.
static SERIAL: Mutex<()> = Mutex::new(());

#[derive(Deserialize)]
struct Table {
    cases: Vec<Case>,
}

#[derive(Deserialize)]
struct Case {
    id: String,
    status: String,
    #[serde(default)]
    step: Option<u32>,
    start: serde_json::Map<String, Value>,
    events: Vec<Event>,
    end: serde_json::Map<String, Value>,
}

#[derive(Deserialize)]
struct Event {
    event: String,
    #[serde(default)]
    expect: Option<String>,
}

fn table() -> Table {
    serde_json::from_str(CASES_JSON).expect("cases.json parses")
}

#[derive(Debug)]
enum Outcome {
    Match,
    Mismatch(Vec<String>),
    Unsupported(String),
}

fn payload() -> Zeroizing<Vec<u8>> {
    let mut words = Zeroizing::new([0u16; WORD_COUNT]);
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(words.as_slice(), NetworkId::Mainnet).unwrap();
    Zeroizing::new(
        draft
            .complete_restore()
            .unwrap()
            .protected_payload()
            .unwrap()
            .to_vec(),
    )
}

/// What the current Rust owner can do. Anything else is reported as
/// unsupported so a case that needs it cannot pass by accident.
struct Driver {
    payload: Zeroizing<Vec<u8>>,
    opening: Option<VaultNativeToken>,
    first_close: Option<VaultNativeToken>,
    last_close: Option<VaultNativeToken>,
    switch: Option<SwitchTicket>,
}

type Step<T> = Result<T, String>;

fn name(status: VaultNativeStatus) -> String {
    format!("{status:?}")
}

impl Driver {
    fn new() -> Self {
        Driver {
            payload: payload(),
            opening: None,
            first_close: None,
            last_close: None,
            switch: None,
        }
    }

    /// Back to a locked process without any hidden context or switch.
    fn reset(&mut self) {
        self.opening = None;
        self.first_close = None;
        self.last_close = None;
        self.switch = None;
        for _ in 0..4 {
            if wallet_selection::lock() == VaultNativeStatus::Ok {
                return;
            }
        }
        panic!("could not reset the process owner");
    }

    fn install_base(&self) {
        let begun = vault_viewing_install_begin();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        // SAFETY: The fixture payload stays readable for this call.
        let prepared = unsafe {
            vault_custody_viewing_install_prepare(
                begun.install,
                self.payload.as_ptr(),
                self.payload.len(),
            )
        };
        assert_eq!(prepared, VaultNativeStatus::Ok);
        assert_eq!(
            vault_viewing_install_commit(begun.install),
            VaultNativeStatus::Ok
        );
        // SAFETY: A 32-byte public constant is readable for this call.
        let bound = unsafe { vault_network_bind_current([1u8; 32].as_ptr(), 32) };
        assert_eq!(bound, VaultNativeStatus::Ok);
    }

    fn set_start(&mut self, start: &serde_json::Map<String, Value>) {
        self.reset();
        if start["viewing"] == "base" {
            self.install_base();
        }
        if start["hidden"] == "open" {
            assert_eq!(self.hidden_open_begin(), VaultNativeStatus::Ok);
            assert_eq!(self.hidden_open_commit(), VaultNativeStatus::Ok);
        }
    }

    fn hidden_open_begin(&mut self) -> VaultNativeStatus {
        let begun = vault_passphrase_context_begin();
        if begun.status != VaultNativeStatus::Ok {
            return begun.status;
        }
        let context = begun.context;
        // SAFETY: Fixture slices stay readable for this call.
        let submitted = unsafe {
            vault_passphrase_context_submit(
                context,
                HIDDEN_PASSPHRASE.as_ptr(),
                HIDDEN_PASSPHRASE.len(),
                HIDDEN_PASSPHRASE.as_ptr(),
                HIDDEN_PASSPHRASE.len(),
            )
        };
        if submitted != VaultNativeStatus::Ok {
            return submitted;
        }
        // SAFETY: The fixture payload stays readable for this call.
        let prepared = unsafe {
            vault_custody_passphrase_context_prepare(
                context,
                self.payload.as_ptr(),
                self.payload.len(),
            )
        };
        if prepared == VaultNativeStatus::Ok {
            self.opening = Some(context);
        }
        prepared
    }

    fn hidden_open_commit(&mut self) -> VaultNativeStatus {
        match self.opening.take() {
            Some(context) => vault_passphrase_context_commit(context),
            None => VaultNativeStatus::ViewingStale,
        }
    }

    fn run(&mut self, event: &Event) -> Step<String> {
        let status = match event.event.as_str() {
            "hidden_open_begin" => self.hidden_open_begin(),
            "hidden_open_commit" => self.hidden_open_commit(),
            "hidden_open" => {
                let status = self.hidden_open_begin();
                if status == VaultNativeStatus::Ok {
                    self.hidden_open_commit()
                } else {
                    status
                }
            }
            "close_begin" => {
                let result = vault_passphrase_context_close_begin();
                self.last_close = Some(result.close);
                if result.status == VaultNativeStatus::Ok {
                    self.first_close.get_or_insert(result.close);
                }
                result.status
            }
            "close_commit" => match self.last_close {
                Some(token) => vault_passphrase_context_close_commit(token),
                None => return Err("close_commit before close_begin".into()),
            },
            // A reply to a close that began earlier than the current context.
            "late_close_commit" => match self.first_close {
                Some(token) => vault_passphrase_context_close_commit(token),
                None => return Err("late_close_commit without an earlier close".into()),
            },
            "lock" => wallet_selection::lock(),
            "switch_begin" => match wallet_selection::begin_switch() {
                Ok(ticket) => {
                    self.switch.get_or_insert(ticket);
                    VaultNativeStatus::Ok
                }
                Err(status) => status,
            },
            "switch_poll" | "late_switch_poll" => match self.switch.as_ref() {
                Some(ticket) => wallet_selection::poll_switch(ticket),
                None => return Err("switch_poll without switch_begin".into()),
            },
            other => return Err(format!("unsupported event `{other}`: {}", why(other))),
        };
        Ok(name(status))
    }

    fn observe(&mut self, field: &str) -> Step<Value> {
        match field {
            "viewing" | "hidden" => {
                let state = vault_passphrase_context_status();
                let (viewing, hidden) = match (state.status, state.kind) {
                    (VaultNativeStatus::Ok, 2) => ("available", "open"),
                    (VaultNativeStatus::Ok, 1) => ("available", "none"),
                    (VaultNativeStatus::Pending, 1) => ("available", "transition"),
                    (VaultNativeStatus::Pending, 0) => ("unavailable", "transition"),
                    (VaultNativeStatus::ViewingUnavailable, _) => ("unavailable", "none"),
                    (status, kind) => panic!("unexpected context state {status:?}/{kind}"),
                };
                Ok(json!(if field == "viewing" { viewing } else { hidden }))
            }
            // Probe: a second begin is refused only while one is in flight.
            "switch_in_flight" => match wallet_selection::begin_switch() {
                Err(VaultNativeStatus::Pending) => Ok(json!(true)),
                Ok(_) => Ok(json!(false)),
                Err(status) => Err(format!("switch probe returned {status:?}")),
            },
            other => Err(format!("unsupported observation `{other}`: {}", why(other))),
        }
    }
}

/// Why an event or observation is not available from the current Rust code.
fn why(item: &str) -> &'static str {
    match item {
        "hold_drain" | "release_drain" => {
            "a held drain claim needs crate-private helpers (round_api::arm_worker_for_test); \
             the public C ABI cannot create one"
        }
        "background" | "foreground" | "brief_pause" | "screen_off" | "auto_lock_expiry"
        | "deadline_ms" => "presence and the Auto-lock deadline are native today (step 2)",
        "close_request" | "selection" | "last_close_outcome" | "generation_bumps" => {
            "one lock/close/switch transition does not exist yet (step 3)"
        }
        "cover" | "selection_epoch_bumps" => "the cover tuple is native today (step 4)",
        "admit_work" | "pending_work" | "last_retire_reason" | "drain_failure" | "fault" => {
            "no pending-work registry or fault latch in Rust (step 6)"
        }
        _ => "not part of the current Rust surface",
    }
}

/// Every expected key must match; object expectations match as subsets.
fn subset(expected: &Value, actual: &Value) -> bool {
    match (expected, actual) {
        (Value::Object(want), Value::Object(have)) => want
            .iter()
            .all(|(key, value)| have.get(key).is_some_and(|got| subset(value, got))),
        _ => expected == actual,
    }
}

fn run_case(case: &Case) -> Outcome {
    let _serial = SERIAL
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let mut driver = Driver::new();
    driver.set_start(&case.start);
    let mut mismatches = Vec::new();
    for (index, event) in case.events.iter().enumerate() {
        match driver.run(event) {
            Ok(result) => {
                if let Some(expected) = &event.expect
                    && *expected != result
                {
                    mismatches.push(format!(
                        "event {index} `{}`: expected {expected}, got {result}",
                        event.event
                    ));
                }
            }
            Err(reason) => {
                driver.reset();
                return Outcome::Unsupported(reason);
            }
        }
    }
    for (field, expected) in &case.end {
        match driver.observe(field) {
            Ok(actual) => {
                if !subset(expected, &actual) {
                    mismatches.push(format!("end `{field}`: expected {expected}, got {actual}"));
                }
            }
            Err(reason) => {
                driver.reset();
                return Outcome::Unsupported(reason);
            }
        }
    }
    driver.reset();
    if mismatches.is_empty() {
        Outcome::Match
    } else {
        Outcome::Mismatch(mismatches)
    }
}

fn case(id: &str) -> Case {
    table()
        .cases
        .into_iter()
        .find(|case| case.id == id)
        .unwrap_or_else(|| panic!("no case `{id}` in cases.json"))
}

fn expect_pass(id: &str) {
    match run_case(&case(id)) {
        Outcome::Match => {}
        other => panic!("{id}: contract not met: {other:?}"),
    }
}

/// A case that fails today for the design's stated reason. It must really run
/// and really disagree; when it starts to pass, move it to `pass` and set its
/// `status` to `passes_today`.
fn expect_fail_today(id: &str) {
    match run_case(&case(id)) {
        Outcome::Mismatch(found) => eprintln!("{id}: fails today as documented: {found:?}"),
        Outcome::Match => panic!("{id}: now passes; mark it passes_today"),
        Outcome::Unsupported(reason) => {
            panic!("{id}: expected a real mismatch but the driver cannot run it: {reason}")
        }
    }
}

const fn step_of(reason: &str) -> Option<u32> {
    // Reasons start with "step N".
    let bytes = reason.as_bytes();
    if bytes.len() > 5 && bytes[5].is_ascii_digit() {
        Some((bytes[5] - b'0') as u32)
    } else {
        None
    }
}

macro_rules! contract_cases {
    (
        pass: [$($pass:ident),* $(,)?],
        fails_today: [$($fail:ident),* $(,)?],
        needs_later_step: [$($later:ident => $reason:literal),* $(,)?] $(,)?
    ) => {
        mod cases {
            use super::*;
            $( #[test] fn $pass() { expect_pass(stringify!($pass)); } )*
            $( #[test] fn $fail() { expect_fail_today(stringify!($fail)); } )*
            $( #[test] #[ignore = $reason] fn $later() { expect_pass(stringify!($later)); } )*
        }
        /// (id, status, step) as registered above.
        const REGISTRY: &[(&str, &str, Option<u32>)] = &[
            $( (stringify!($pass), "passes_today", None), )*
            $( (stringify!($fail), "fails_today", None), )*
            $( (stringify!($later), "needs_later_step", step_of($reason)), )*
        ];
    };
}

contract_cases! {
    pass: [
        hidden_open_from_base,
        hidden_close_two_steps_clean,
        close_begin_without_hidden_is_absent,
        second_hidden_open_is_refused_while_open,
        hidden_open_is_refused_when_locked,
        hidden_status_between_close_steps_is_busy,
        r1d_close_commit_then_lock,
        r1c_close_begin_after_lock_finished,
        lock_with_hidden_open_leaves_no_hidden,
        lock_from_base_only_is_clean,
        lock_twice_is_idempotent,
        stale_close_token_cannot_close_a_reopened_hidden,
        late_hidden_open_commit_after_lock_opens_nothing,
        lock_wins_over_switch_in_flight,
        second_switch_begin_is_refused,
        switch_retires_open_hidden,
    ],
    fails_today: [
        r1a_lock_between_close_steps,
    ],
    needs_later_step: [
        r1a_lock_between_close_steps_drain_held => "step 1: needs a held drain claim; then InvalidHandle must become Superseded",
        r1b_close_begin_while_lock_drains => "step 1: needs a held drain claim; then Pending must become Superseded",
        background_delay_zero_locks_and_closes_hidden => "step 2: Auto-lock deadline and presence in Rust",
        background_with_grace_closes_hidden_keeps_base => "step 2: Auto-lock deadline and presence in Rust",
        foreground_within_grace_stays_open => "step 2: Auto-lock deadline and presence in Rust",
        foreground_after_deadline_locks => "step 2: Auto-lock deadline and presence in Rust",
        timer_expiry_in_background_locks => "step 2: Auto-lock deadline and presence in Rust",
        stale_timer_after_foreground_changes_nothing => "step 2: Auto-lock deadline and presence in Rust",
        duplicate_background_keeps_first_deadline => "step 2: Auto-lock deadline and presence in Rust",
        unreadable_preference_at_background_means_lock => "step 2: Auto-lock deadline and presence in Rust",
        clock_going_backwards_does_not_lock_or_panic => "step 2: Auto-lock deadline and presence in Rust",
        brief_pause_keeps_selection_and_hidden => "step 2: presence in Rust",
        brief_pause_never_arms_a_deadline => "step 2: Auto-lock deadline in Rust",
        screen_off_locks_and_closes_hidden => "step 2: DeviceLocked event in Rust",
        lock_then_background_has_no_fault => "step 3: single lock/close transition and fault latch",
        background_delay_zero_with_hidden_is_one_transition => "step 3: single lock/close transition",
        screen_off_during_hidden_close_has_no_fault => "step 3: single lock/close transition",
        close_request_then_lock_reports_superseded => "step 3: single lock/close transition",
        lock_wins_over_switch_selection => "step 3: selection state in Rust",
        explicit_lock_with_busy_custody_is_accepted => "step 3: owner decision pending, work registry",
        brief_pause_raises_a_non_releasable_cover => "step 4: cover tuple in Rust",
        foreground_makes_open_cover_releasable => "step 4: cover tuple in Rust",
        lock_publishes_one_locked_cover_tuple => "step 4: cover tuple in Rust",
        lock_then_background_bumps_selection_epoch_once => "step 4: cover tuple in Rust",
        cover_reads_lock_unconfirmed_while_lock_drains => "step 4: cover tuple in Rust, held drain",
        lock_retires_every_pending_work => "step 6: pending-work registry",
        background_retires_every_pending_work => "step 6: pending-work registry",
        brief_pause_retires_secret_reveal => "step 6: pending-work registry",
        brief_pause_keeps_signing_round => "step 6: pending-work registry, owner decision pending",
        work_is_refused_while_locked => "step 6: pending-work registry",
        fault_latches_only_on_drain_failure => "step 6: fault latch in Rust",
        fault_is_process_sticky => "step 6: fault latch in Rust",
    ],
}

/// The table and the test registry above must describe the same cases.
#[test]
fn registry_matches_the_table() {
    let table = table();
    let mut ids: Vec<&str> = table.cases.iter().map(|case| case.id.as_str()).collect();
    let count = ids.len();
    ids.sort_unstable();
    ids.dedup();
    assert_eq!(ids.len(), count, "duplicate case ids");
    assert_eq!(
        REGISTRY.len(),
        count,
        "registry and cases.json differ in size"
    );
    for case in &table.cases {
        let (_, status, step) = REGISTRY
            .iter()
            .find(|(id, _, _)| *id == case.id)
            .unwrap_or_else(|| panic!("case `{}` has no test", case.id));
        assert_eq!(case.status, *status, "status of `{}`", case.id);
        if *status == "needs_later_step" {
            assert_eq!(case.step, *step, "step of `{}`", case.id);
        }
        assert!(!case.events.is_empty(), "`{}` has no events", case.id);
        assert!(
            !case.end.is_empty(),
            "`{}` has no expected end state",
            case.id
        );
    }
}

/// Invariant from the design's property test that Rust can already check:
/// the hidden context is never open while the viewing state is unavailable,
/// and no event sequence panics. Deterministic pseudo-random sequences.
#[test]
fn hidden_is_never_open_while_unavailable_over_random_sequences() {
    let _serial = SERIAL
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let mut driver = Driver::new();
    driver.reset();
    let events = [
        "hidden_open",
        "hidden_open_begin",
        "hidden_open_commit",
        "close_begin",
        "close_commit",
        "late_close_commit",
        "lock",
        "switch_begin",
        "switch_poll",
    ];
    let mut seed: u64 = 0x5eed_0001;
    for round in 0..40 {
        driver.reset();
        driver.install_base();
        for _ in 0..12 {
            seed = seed
                .wrapping_mul(6364136223846793005)
                .wrapping_add(1442695040888963407);
            let pick = events[(seed >> 33) as usize % events.len()];
            let event = Event {
                event: pick.into(),
                expect: None,
            };
            let _ = driver.run(&event);
            let viewing = driver.observe("viewing").unwrap();
            let hidden = driver.observe("hidden").unwrap();
            if viewing == "unavailable" {
                assert_ne!(hidden, "open", "round {round} after `{pick}`");
            }
        }
    }
    driver.reset();
}
