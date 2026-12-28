//! Table-driven contract for session lifecycle ordering.
//!
//! Cases live in `session_contract/cases.json`. This file is the adapter that
//! runs them against the current Rust owner through its public C ABI. Events or
//! observations the current Rust code cannot express make the case
//! `Unsupported`; ignored cases name their missing public test capability.
//! See `session_contract/README.md`.

use std::sync::{Mutex, OnceLock};

use serde::Deserialize;
use serde_json::{Value, json};
use vizor_vault_mobile::wallet_selection::{self, SwitchTicket};
use vizor_vault_mobile::{
    VAULT_WORK_ADDRESS_SCAN, VAULT_WORK_RETIRE_BACKGROUND, VAULT_WORK_RETIRE_INACTIVE,
    VAULT_WORK_RETIRE_LOCK, VAULT_WORK_SECRET_REVEAL, VAULT_WORK_SIGNING_ROUND, VaultNativeStatus,
    VaultNativeToken, vault_custody_passphrase_context_prepare, vault_lifecycle_event,
    vault_passphrase_context_begin, vault_passphrase_context_close_begin,
    vault_passphrase_context_close_commit, vault_passphrase_context_commit,
    vault_passphrase_context_status, vault_passphrase_context_submit, vault_privacy_transition,
    vault_session_snapshot, vault_session_transition, vault_work_begin, vault_work_end,
    vault_work_retirement,
};
use vizor_vault_protocol::NetworkId;
use vizor_vault_store::multi_wallet::{
    AttemptBudget, AttemptKind, Clock, Passcode, RootRecord, VaultDocument, WalletPlaintext,
};
use vizor_vault_store::native_vault::{VaultDraft, WORD_COUNT};
use zeroize::Zeroizing;

const CASES_JSON: &str = include_str!("session_contract/cases.json");
const HIDDEN_PASSPHRASE: &[u8] = b"public fixture passphrase";

/// The C ABI owner is process-global, so cases run one at a time.
static SERIAL: Mutex<()> = Mutex::new(());

/// Installs the process policy storage once and stores the Auto-lock delay the
/// native adapter would have persisted before reporting BACKGROUND.
fn set_stored_auto_lock_delay(seconds: u64) {
    static STORAGE: OnceLock<()> = OnceLock::new();
    STORAGE.get_or_init(|| {
        let mut nonce = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |value| value.as_nanos());
        nonce ^= u128::from(std::process::id());
        let path = std::env::temp_dir().join(format!(
            "vault-session-contract-{}-{nonce}",
            std::process::id()
        ));
        let bytes = path.as_os_str().as_encoded_bytes();
        // SAFETY: path is live and Android-like host tests pass no protection callback.
        let status = unsafe {
            vizor_vault_mobile::vault_storage_install(
                3,
                bytes.as_ptr(),
                bytes.len(),
                std::ptr::null(),
            )
        };
        assert_eq!(status, VaultNativeStatus::Ok);
    });
    let result = vizor_vault_mobile::vault_policy_setting_logged(
        2,
        3,
        u32::try_from(seconds).unwrap(),
        vizor_vault_mobile::VAULT_FACT_FOREGROUND,
        20_000,
    );
    assert_eq!(result.status, VaultNativeStatus::Ok);
    assert_eq!(result.value, u32::try_from(seconds).unwrap());
}

/// Device safe; a user Lock also needs the foreground and registered roots.
const SAFE: u32 = 1 << 10;
const USER_LOCK_FACTS: u32 = SAFE | 1 | 1 << 6;
const PUBLISH: u32 = 64;
const HOLD: u32 = 128;
const RELEASE: u32 = 256;
const RESUME: u32 = 512;
const REFRESH_COVER: u32 = 1024;

#[derive(Deserialize)]
struct Table {
    cases: Vec<Case>,
}

#[derive(Deserialize)]
struct Case {
    id: String,
    status: String,
    #[serde(default)]
    reason: Option<String>,
    start: serde_json::Map<String, Value>,
    events: Vec<Event>,
    end: serde_json::Map<String, Value>,
}

#[derive(Deserialize)]
struct Event {
    event: String,
    #[serde(default)]
    expect: Option<String>,
    #[serde(default)]
    now_ms: u64,
    #[serde(default)]
    delay_ms: Option<u64>,
    #[serde(default)]
    kind: Option<String>,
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
    now_ms: u64,
    deadline_ms: Option<u64>,
    cover_owner: u64,
    os_safe: bool,
    initial_generation: u64,
    initial_selection_epoch: u64,
    work: Vec<(String, u64)>,
    last_retire_reason: Option<&'static str>,
}

type Step<T> = Result<T, String>;

/// The status name the table uses for one Lock or close answer.
fn lock_status(reply: u32) -> VaultNativeStatus {
    match reply {
        1 | 5 | 6 => VaultNativeStatus::Ok,
        2 => VaultNativeStatus::Expired,
        4 => VaultNativeStatus::ViewingStale,
        _ => VaultNativeStatus::Internal,
    }
}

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
            now_ms: 0,
            deadline_ms: None,
            cover_owner: 0,
            os_safe: true,
            initial_generation: 0,
            initial_selection_epoch: 0,
            work: Vec::new(),
            last_retire_reason: None,
        }
    }

    /// Back to a locked process without any hidden context or switch.
    fn reset(&mut self) {
        for (_, ticket) in self.work.drain(..) {
            assert_eq!(vault_work_end(ticket), VaultNativeStatus::Ok);
        }
        self.last_retire_reason = None;
        self.opening = None;
        self.first_close = None;
        self.last_close = None;
        self.switch = None;
        self.now_ms = 0;
        self.deadline_ms = None;
        self.os_safe = true;
        let active = vault_lifecycle_event(1, 0, SAFE, 0);
        assert_eq!(active.status, VaultNativeStatus::Ok);
        for _ in 0..4 {
            if wallet_selection::lock() == VaultNativeStatus::Ok {
                return;
            }
        }
        panic!("could not reset the process owner");
    }

    fn install_base(&self) {
        let root = RootRecord::generate().unwrap();
        let mut document = VaultDocument::empty(&root).unwrap();
        let clock = Clock {
            boot: [1; 16],
            milliseconds: 0,
        };
        let mut budget = AttemptBudget::fresh(root.store_id(), clock);
        let reserved = budget.begin(AttemptKind::Duplicate, clock, &root).unwrap();
        let persisted = reserved.checkpoint().to_vec();
        let mut attempt = budget.acknowledge_reserved(reserved, &persisted).unwrap();
        let material =
            vizor_vault_store::native_vault::VerifiedVaultCustody::from_protected_payload(
                &self.payload,
            )
            .unwrap()
            .derive_network_material(NetworkId::Mainnet);
        let plaintext = WalletPlaintext::from_material(material, "", 0).unwrap();
        let opened = document
            .add_opened(
                &Passcode::from_digits(b"123456").unwrap(),
                plaintext,
                &mut attempt,
            )
            .unwrap();
        budget.complete(attempt, clock).unwrap();
        let pending = document.prepare_write(&root).unwrap();
        let persisted = pending.bytes().to_vec();
        let committed = pending.acknowledge(&persisted).unwrap();
        let ticket = wallet_selection::begin_switch().unwrap();
        assert_eq!(
            wallet_selection::commit_switch(ticket, opened, &committed),
            VaultNativeStatus::Ok
        );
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
        self.bind_cover();
    }

    fn bind_cover(&mut self) {
        let bound = vault_privacy_transition(1, 0, 2 | 4 | 8 | 512, 0, 0, 0);
        assert_eq!(bound.status, VaultNativeStatus::Ok);
        self.cover_owner = bound.owner;
        self.initial_selection_epoch = bound.selection_epoch;
        self.initial_generation = vault_session_transition(8, 0).generation;
        let ready = vault_privacy_transition(
            7,
            bound.owner,
            2 | 4 | 8,
            bound.cover_epoch,
            bound.selection_epoch,
            bound.state,
        );
        assert_eq!(ready.reply, 1);
        let removed = vault_privacy_transition(
            8,
            bound.owner,
            2 | 4 | 8 | 256,
            ready.cover_epoch,
            ready.selection_epoch,
            ready.state,
        );
        assert_eq!(removed.reply, 2);
    }

    fn protect(&self) {
        let facts = 2 | if self.os_safe { 4 | 8 } else { 0 };
        assert_eq!(
            vault_privacy_transition(2, self.cover_owner, facts, 0, 0, 0).status,
            VaultNativeStatus::Ok
        );
    }

    fn lock(&mut self) -> VaultNativeStatus {
        let lock = vault_lifecycle_event(8, self.now_ms, USER_LOCK_FACTS, 0);
        let status = match lock.reply {
            0 => self.answer(lock.ticket),
            reply => lock_status(reply),
        };
        self.protect();
        status
    }

    /// Runs the worker steps and wakes native would until `ticket` is answered.
    fn answer(&mut self, ticket: u64) -> VaultNativeStatus {
        for _ in 0..4 {
            vault_lifecycle_event(7, self.now_ms, 0, 0);
            self.acknowledge_retired_work();
            let wake = vault_lifecycle_event(5, self.now_ms, SAFE, ticket);
            if wake.reply != 0 {
                return lock_status(wake.reply);
            }
        }
        VaultNativeStatus::Pending
    }

    fn lifecycle(&mut self, event: &Event) -> VaultNativeStatus {
        let code = match event.event.as_str() {
            "foreground" => 1,
            "brief_pause" => 2,
            "background" => 3,
            "screen_off" => 4,
            "auto_lock_expiry" => 5,
            _ => unreachable!(),
        };
        if code != 5 {
            self.os_safe = code == 1;
        }
        if code == 3 {
            set_stored_auto_lock_delay(event.delay_ms.map_or(0, |value| value / 1_000));
        }
        let facts = if code == 4 { 0 } else { SAFE };
        let decision = vault_lifecycle_event(code, event.now_ms, facts, 0);
        assert_eq!(decision.status, VaultNativeStatus::Ok);
        let locks = decision.effects & PUBLISH != 0;
        self.deadline_ms =
            (!locks && decision.wake_ms != 0).then(|| event.now_ms + decision.wake_ms);
        if locks {
            vault_lifecycle_event(7, event.now_ms, 0, 0);
            self.acknowledge_retired_work();
            let settled = vault_lifecycle_event(5, event.now_ms, facts, 0);
            assert_eq!(settled.effects & !RELEASE, RESUME | REFRESH_COVER);
        } else if decision.effects & HOLD != 0 {
            // The background closes an passphrase-account vault during grace. Its wakes
            // end with the grace deadline as the one timer left.
            for _ in 0..4 {
                vault_lifecycle_event(7, event.now_ms, 0, 0);
                self.acknowledge_retired_work();
                let wake = vault_lifecycle_event(5, event.now_ms, SAFE, 0);
                if wake.effects & RELEASE != 0 {
                    self.deadline_ms = Some(event.now_ms + wake.wake_ms);
                    break;
                }
            }
        }
        self.protect();
        VaultNativeStatus::Ok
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
                context.clone(),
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
                context.clone(),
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
        self.now_ms = event.now_ms;
        if event.event == "admit_work" {
            let kind = event.kind.as_deref().ok_or("admit_work requires kind")?;
            let native_kind = match kind {
                "address_scan" => VAULT_WORK_ADDRESS_SCAN,
                "account_display" | "account_qr" => VAULT_WORK_SECRET_REVEAL,
                "signing_round" => VAULT_WORK_SIGNING_ROUND,
                other => return Err(format!("unsupported work kind {other}")),
            };
            let ticket = vault_work_begin(native_kind);
            if ticket == 0 {
                return Ok("Refused".into());
            }
            self.work.push((kind.into(), ticket));
            return Ok("Admitted".into());
        }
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
                self.last_close = Some(result.close.clone());
                if result.status == VaultNativeStatus::Ok {
                    self.first_close.get_or_insert(result.close);
                }
                result.status
            }
            "close_commit" => match self.last_close.clone() {
                Some(token) => vault_passphrase_context_close_commit(token),
                None => return Err("close_commit before close_begin".into()),
            },
            // A reply to a close that began earlier than the current context.
            "late_close_commit" => match self.first_close.clone() {
                Some(token) => vault_passphrase_context_close_commit(token),
                None => return Err("late_close_commit without an earlier close".into()),
            },
            "lock" => self.lock(),
            "background" | "foreground" | "brief_pause" | "screen_off" | "auto_lock_expiry" => {
                self.lifecycle(event)
            }
            "close_request" => vault_lifecycle_event(9, event.now_ms, 0, 0).status,
            "drain_failure" => vault_session_transition(11, 0).status,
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
        self.acknowledge_retired_work();
        Ok(name(status))
    }

    /// Synthetic native owners acknowledge only the exact tickets Rust
    /// retires. This models no camera/worker resources and proves no drain.
    fn acknowledge_retired_work(&mut self) {
        self.work.retain(|(_, ticket)| {
            let reason = vault_work_retirement(*ticket);
            if reason == 0 {
                return true;
            }
            self.last_retire_reason = Some(match reason {
                VAULT_WORK_RETIRE_INACTIVE => "inactive",
                VAULT_WORK_RETIRE_BACKGROUND => "background",
                VAULT_WORK_RETIRE_LOCK => "lock",
                _ => panic!("unknown work retirement {reason}"),
            });
            assert_eq!(vault_work_end(*ticket), VaultNativeStatus::Ok);
            false
        });
    }

    fn observe(&mut self, field: &str) -> Step<Value> {
        match field {
            "pending_work" => Ok(json!(
                self.work.iter().map(|(kind, _)| kind).collect::<Vec<_>>()
            )),
            "last_retire_reason" => Ok(json!(self.last_retire_reason)),
            "selection" => Ok(json!(match vault_session_snapshot(0).selection {
                1 => "locked",
                2 => "open",
                3 => "switching",
                4 => "locking",
                value => panic!("unknown selection {value}"),
            })),
            "fault" => Ok(json!(if vault_session_snapshot(0).fault == 0 {
                "none"
            } else {
                "latched"
            })),
            "deadline_ms" => Ok(json!(self.deadline_ms)),
            "generation_bumps" => Ok(json!(
                vault_session_transition(8, 0).generation - self.initial_generation
            )),
            "cover" | "selection_epoch_bumps" => {
                self.protect();
                let cover = vault_privacy_transition(10, self.cover_owner, 0, 0, 0, 0);
                assert_eq!(cover.status, VaultNativeStatus::Ok);
                let bumps = cover.selection_epoch - self.initial_selection_epoch;
                if field == "selection_epoch_bumps" {
                    return Ok(json!(bumps));
                }
                let ready = vault_privacy_transition(
                    7,
                    self.cover_owner,
                    2 | 8 | if self.os_safe { 4 } else { 0 },
                    cover.cover_epoch,
                    cover.selection_epoch,
                    cover.state,
                );
                Ok(
                    json!({"state": match cover.state { 1 => "open", 2 => "locked", 3 => "empty", 4 => "lockUnconfirmed", 5 => "unavailable", _ => panic!("unknown privacy state") },
                    "up": cover.flags & 1 != 0, "releasable": matches!(ready.reply, 1 | 2), "selection_epoch_bumps": bumps}),
                )
            }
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
    set_stored_auto_lock_delay(30);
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
    if vault_session_snapshot(0).fault == 0 {
        driver.reset();
    }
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
    // Fault latches and the clock high-water mark survive a wallet lock.
    // Each timed case starts its own timeline, including backward reports.
    if case(id)
        .events
        .iter()
        .any(|event| event.event == "drain_failure" || event.now_ms != 0)
        && std::env::var("VAULT_CONTRACT_ISOLATED_CASE").as_deref() != Ok(id)
    {
        let output = std::process::Command::new(std::env::current_exe().unwrap())
            .args(["--exact", &format!("cases::{id}"), "--nocapture"])
            .env("VAULT_CONTRACT_ISOLATED_CASE", id)
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "{id}: isolated session contract failed: {}{}",
            String::from_utf8_lossy(&output.stdout),
            String::from_utf8_lossy(&output.stderr)
        );
        return;
    }
    match run_case(&case(id)) {
        Outcome::Match => {}
        Outcome::Mismatch(found) => panic!("{id}: contract not met: {found:?}"),
        Outcome::Unsupported(reason) => panic!("{id}: driver cannot run the contract: {reason}"),
    }
}

macro_rules! contract_cases {
    (
        pass: [$($pass:ident),* $(,)?],
        ignored: [$($later:ident => $reason:literal),* $(,)?] $(,)?
    ) => {
        mod cases {
            use super::*;
            $( #[test] fn $pass() { expect_pass(stringify!($pass)); } )*
            $( #[test] #[ignore = $reason] fn $later() { expect_pass(stringify!($later)); } )*
        }
        /// (id, status, missing capability) as registered above.
        const REGISTRY: &[(&str, &str, Option<&str>)] = &[
            $( (stringify!($pass), "passes_today", None), )*
            $( (stringify!($later), "ignored", Some($reason)), )*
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
        r1a_lock_between_close_steps,
        lock_with_hidden_open_leaves_no_hidden,
        lock_from_base_only_is_clean,
        lock_twice_is_idempotent,
        stale_close_token_cannot_close_a_reopened_hidden,
        late_hidden_open_commit_after_lock_opens_nothing,
        lock_wins_over_switch_in_flight,
        second_switch_begin_is_refused,
        switch_retires_open_hidden,
        background_delay_zero_locks_and_closes_hidden,
        background_with_grace_uses_hidden_deadline,
        foreground_within_grace_stays_open,
        foreground_after_deadline_locks,
        timer_expiry_in_background_locks,
        stale_timer_after_foreground_changes_nothing,
        duplicate_background_keeps_first_deadline,
        unreadable_preference_at_background_means_lock,
        clock_going_backwards_does_not_lock_or_panic,
        brief_pause_keeps_selection_and_hidden,
        brief_pause_never_arms_a_deadline,
        screen_off_locks_and_closes_hidden,
        lock_then_background_has_no_fault,
        background_delay_zero_with_hidden_is_one_transition,
        screen_off_during_hidden_close_has_no_fault,
        lock_wins_over_switch_selection,
        brief_pause_raises_a_non_releasable_cover,
        foreground_makes_open_cover_releasable,
        lock_publishes_one_locked_cover_tuple,
        fault_latches_only_on_drain_failure,
        fault_is_process_sticky,
        explicit_lock_with_busy_custody_is_accepted,
        lock_retires_every_pending_work,
        background_retires_every_pending_work,
        brief_pause_retires_secret_reveal,
        brief_pause_keeps_signing_round,
    ],
    ignored: [
        r1a_lock_between_close_steps_drain_held => "The public ABI cannot retain an authorization claim; held-drain Rust unit tests cover this boundary.",
        r1b_close_begin_while_lock_drains => "The public ABI cannot retain an authorization claim; held-drain Rust unit tests cover this boundary.",
        cover_reads_lock_unconfirmed_while_lock_drains => "The public ABI cannot retain an authorization claim; held-drain Rust unit tests cover this boundary.",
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
        let (_, status, reason) = REGISTRY
            .iter()
            .find(|(id, _, _)| *id == case.id)
            .unwrap_or_else(|| panic!("case `{}` has no test", case.id));
        assert_eq!(case.status, *status, "status of `{}`", case.id);
        if *status == "ignored" {
            assert_eq!(
                case.reason.as_deref(),
                *reason,
                "missing capability of `{}`",
                case.id
            );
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
        driver.bind_cover();
        for _ in 0..12 {
            seed = seed
                .wrapping_mul(6364136223846793005)
                .wrapping_add(1442695040888963407);
            let pick = events[(seed >> 33) as usize % events.len()];
            let event = Event {
                event: pick.into(),
                expect: None,
                now_ms: 0,
                delay_ms: None,
                kind: None,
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
