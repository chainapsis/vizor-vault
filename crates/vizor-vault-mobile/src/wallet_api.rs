//! Direct native-only multi-wallet commit protocol. No JSON/Flutter dispatch can reach it.
//! Inputs are eight length-prefixed binary fields; credentials/root/material never become strings.

use super::*;
use std::sync::atomic::{AtomicUsize, Ordering};
use viewing_api::wallet_selection::{self as selection, SwitchTicket, WalletAction};
use vizor_vault_store::multi_wallet::{
    AttemptBudget, AttemptReservation, Clock, CommittedDocument, MultiWalletError, Passcode,
    PasscodeChange, PendingWrite, PreparedAddition, RootRecord, SelectedWallet, SetupOrigin,
    UnlockedWallet, VAULT_NAME_ADJECTIVES, VAULT_NAME_ARCHETYPES, VaultDocument, is_setup_month,
    is_valid_wallet_name,
};

mod addition;
mod authorization;
pub(crate) mod biometric_settings;
#[cfg(test)]
pub(crate) mod flow_test_hooks;
pub(crate) mod presentation;
pub(crate) mod release;
mod settlement;
pub(crate) mod steps;

#[cfg(test)]
thread_local! {
    /// Runs once on this thread between a selected read's last currentness check and
    /// the reveal grant it leaves.
    static AFTER_SELECTED_PAYLOAD: std::cell::Cell<Option<fn()>> =
        const { std::cell::Cell::new(None) };
}

const MAX_PACKET: usize = 4096;
#[cfg(test)]
pub(crate) const VAULT_WALLET_COMMAND_COMMIT: u32 = 33;
#[cfg(test)]
pub(crate) const VAULT_WALLET_COMMAND_OBSERVE: u32 = 34;
#[cfg(test)]
pub(crate) const VAULT_WALLET_COMMAND_ROOT_RECORD: u32 = 35;
#[cfg(test)]
pub(crate) const VAULT_WALLET_COMMAND_READ_ROOT_RECORD: u32 = 36;

pub(crate) const OK: u32 = 0;
pub(crate) const MISMATCH: u32 = 1;
pub(crate) const DUPLICATE: u32 = 2;
pub(crate) const FULL: u32 = 3;
pub(crate) const DELAYED: u32 = 4;
pub(crate) const STORAGE: u32 = 5;
pub(crate) const STALE: u32 = 6;
pub(crate) const PENDING: u32 = 7;
pub(crate) const INVALID: u32 = 8;
pub(crate) const CORRUPT: u32 = 9;
const EMPTY_TOKEN: [u8; 32] = [0; 32];
pub(crate) const VAULT_AVATAR_COUNT: usize = 15;

// What a credential entry is for: the first byte of the reserve command's last field.
pub(crate) const ENTRY_UNLOCK: u8 = 1;
pub(crate) const ENTRY_OLD_PASSCODE: u8 = 3;
pub(crate) const ENTRY_NEW_PASSCODE: u8 = 4;
pub(crate) const ENTRY_DELETE: u8 = 5;
pub(crate) const ENTRY_ADD: u8 = 6;

// What a one-use read grant is for: the first byte of its intent. 4 and 5 are not accepted.
pub(crate) const READ_ORDINARY_SIGN: u8 = 1;
pub(crate) const READ_SHARED_SPEND_FINISH: u8 = 2;
pub(crate) const READ_SIGNING_ROUND_FINISH: u8 = 3;
/// The account QR with post-quantum keys.
pub(crate) const READ_PQ_ACCOUNT_QR: u8 = 6;

static GATE: OnceLock<Mutex<Gate>> = OnceLock::new();
static WORKERS: AtomicUsize = AtomicUsize::new(0);

// Moving an admission out of the gate must leave no inline token bytes behind.
// The allocation stays with the claim through retries and is wiped at final drop.
type GateToken = Box<VaultNativeToken>;

struct RetiredEntry {
    handle: [u8; 32],
    result: SettlementResult,
    retired_log_wallet: Option<Zeroizing<[u8; 16]>>,
}

#[derive(Default)]
struct Gate {
    epoch: u64,
    busy: bool,
    entry: Option<(GateToken, Entry)>,
    entry_deadline: Option<Instant>,
    change: Option<(GateToken, Authorization)>,
    addition: Option<(GateToken, AdditionAuthorization)>,
    read: Option<(Zeroizing<[u8; 32]>, ReadAuthorization)>,
    last_retired: Option<RetiredEntry>,
}
enum Entry {
    Reserved(Reserved),
    Prepared(Prepared),
    Cancelling(SwitchTicket, SettlementResult),
}
struct Authorization {
    action: WalletAction,
    change: PasscodeChange,
    deadline: Instant,
}
struct AdditionAuthorization {
    ticket: selection::SetupTicket,
    prepared: PreparedAddition,
    document: Zeroizing<Vec<u8>>,
    counter: Zeroizing<Vec<u8>>,
    original_counter: Option<Zeroizing<Vec<u8>>>,
    counter_written: bool,
    deadline: Option<Instant>,
}
struct ReadAuthorization {
    action: WalletAction,
    intent: [u8; 33],
    deadline: Instant,
}
enum Operation {
    Open(selection::SetupTicket),
    Add(selection::SetupTicket, AdditionLifetime),
    BeginChange(WalletAction),
    Change(Authorization),
    Remove(WalletAction),
    Reauthorize(ReadAuthorization),
    VerifyAccountReveal(WalletAction, crate::export_api::AccountRevealAuthorization),
    VerifyNetworkSwitch(WalletAction, crate::network_api::NetworkSwitchAuthorization),
}
#[derive(Clone, Copy)]
enum AdditionLifetime {
    Immediate,
    RecoveryOwner,
}

struct Reserved {
    snapshot: Zeroizing<Vec<u8>>,
    budget: AttemptBudget,
    reservation: AttemptReservation,
    operation: Operation,
    session_fence: Option<[u8; 8]>,
}
/// Bytes durably written and read back by the commit command for ACK.
struct Receipt {
    counter: Zeroizing<Vec<u8>>,
    document: Zeroizing<Vec<u8>>,
}
/// Explicit settlement result carried as one extra byte by commit and cancel.
pub(crate) const UNCHANGED: u8 = 0;
pub(crate) const COMMITTED_CHANGED: u8 = 1;
pub(crate) const UNCERTAIN: u8 = 2;
pub(crate) const UNKNOWN_HANDLE: u8 = 3;
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum SettlementResult {
    Unchanged,
    CommittedChanged,
    Uncertain,
    Unknown,
}
impl SettlementResult {
    pub(crate) const fn byte(self) -> u8 {
        match self {
            Self::Unchanged => UNCHANGED,
            Self::CommittedChanged => COMMITTED_CHANGED,
            Self::Uncertain => UNCERTAIN,
            Self::Unknown => UNKNOWN_HANDLE,
        }
    }
}
struct Proof {
    draft: Option<Box<VaultNativeToken>>,
    pending: Option<PendingWrite>,
    committed: Option<CommittedDocument>,
}
impl Proof {
    fn acknowledge(self, bytes: &[u8]) -> Result<CommittedDocument, MultiWalletError> {
        let committed = match (self.pending, self.committed) {
            (Some(write), None) => write.acknowledge(bytes),
            (None, Some(committed)) => Ok(committed),
            _ => Err(MultiWalletError::InvalidDocument),
        }?;
        if let Some(token) = self.draft {
            crate::vault_api::commit_wallet_storage(&token)
                .map_err(|_| MultiWalletError::StaleSelection)?;
        }
        Ok(committed)
    }
}
enum Publication {
    Open(selection::SetupTicket, UnlockedWallet, Proof),
    Opening(SwitchTicket, UnlockedWallet, CommittedDocument),
    ChangeAuthorization(Authorization),
    AdditionAuthorization(selection::SetupTicket, PreparedAddition, AdditionLifetime),
    AdditionRetry(MultiWalletError, selection::SetupTicket),
    ReadAuthorization(ReadAuthorization),
    AccountRevealVerified(WalletAction, crate::export_api::AccountRevealAuthorization),
    NetworkSwitchVerified(WalletAction, crate::network_api::NetworkSwitchAuthorization),
    Changed(WalletAction, SelectedWallet, Proof),
    Removal(selection::PreparedRemoval),
    RemovalDraining(selection::CommittedRemoval),
    Failure(MultiWalletError, Option<Authorization>),
}
impl Publication {
    fn credential_identity(&self) -> Option<[u8; 17]> {
        match self {
            Self::Open(_, opened, _) => {
                let mut identity = [0; 17];
                identity[0] = opened.credential_method() as u8;
                identity[1..].copy_from_slice(&opened.selection().wallet_id());
                Some(identity)
            }
            Self::ChangeAuthorization(authorization) => {
                Some(authorization.action.credential_identity())
            }
            Self::ReadAuthorization(authorization) => {
                Some(authorization.action.credential_identity())
            }
            Self::AccountRevealVerified(action, _) => Some(action.credential_identity()),
            Self::NetworkSwitchVerified(action, _) => Some(action.credential_identity()),
            Self::Removal(removal) => Some(removal.credential_identity()),
            _ => None,
        }
    }
}
struct Prepared {
    remaining_delay_ms: u64,
    /// Wrong PIN or password entries since the previous successful check, reported
    /// only from FAILED_UNLOCK_THRESHOLD and saturated at 255; otherwise 0.
    cleared_failures: u8,
    original_document: Zeroizing<Vec<u8>>,
    original_counter: Option<Zeroizing<Vec<u8>>>,
    counter_written: bool,
    document: Zeroizing<Vec<u8>>,
    counter: Zeroizing<Vec<u8>>,
    publication: Publication,
    receipt: Option<Receipt>,
    session_fence: Option<[u8; 8]>,
    /// Wallet whose security log was retired before a removal document write.
    /// Released only on exact unchanged-document cancellation proof.
    retired_log_wallet: Option<Zeroizing<[u8; 16]>>,
}
thread_local! {
    static CURRENT_WORKERS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

// Claims never move threads: the local depth identifies only the new selection's
// own ACK work, which must not wait for itself during its owned switch drain.
// Drop only after releasing Gate and Viewing guards: retirement payment takes
// Viewing even without debt, and Gate -> Viewing when debt is outstanding.
pub(crate) struct Worker(std::marker::PhantomData<std::rc::Rc<()>>);
impl Worker {
    pub(crate) fn begin() -> Self {
        WORKERS.fetch_add(1, Ordering::AcqRel);
        CURRENT_WORKERS.with(|depth| depth.set(depth.get() + 1));
        Self(std::marker::PhantomData)
    }
}
impl Drop for Worker {
    fn drop(&mut self) {
        CURRENT_WORKERS.with(|depth| depth.set(depth.get() - 1));
        WORKERS.fetch_sub(1, Ordering::AcqRel);
        crate::viewing_api::pay_retirement_owed();
    }
}
pub(crate) fn workers_pending() -> bool {
    WORKERS.load(Ordering::Acquire) != 0
}

pub(crate) fn other_workers_pending_for_switch() -> bool {
    WORKERS.load(Ordering::Acquire) > CURRENT_WORKERS.with(std::cell::Cell::get)
}

pub(crate) fn invalidate_pending() {
    if let Ok(mut gate) = transition_gate() {
        let retired = gate.invalidate_pending();
        drop(gate);
        drop(retired);
    }
}

/// Session transitions acquire this gate before Viewing and Session. No guard
/// survives payload destruction or a scheduled drain poll.
pub(crate) struct WalletTransitionGate(std::sync::MutexGuard<'static, Gate>);

pub(crate) struct RetiredWalletAdmissions {
    entry: Option<(GateToken, Entry)>,
    change: Option<(GateToken, Authorization)>,
    addition: Option<(GateToken, AdditionAuthorization)>,
    read: Option<(Zeroizing<[u8; 32]>, ReadAuthorization)>,
    draft: Option<crate::vault_api::RetiredDraft>,
    worker: Option<Worker>,
}

impl WalletTransitionGate {
    /// The verified managed executor also retires recovery state under
    /// Gate -> Viewing -> Session -> Draft. One claim covers all detached owners.
    pub(crate) fn invalidate_for_lock(&mut self) -> RetiredWalletAdmissions {
        let mut retired = self.invalidate_pending();
        let draft = crate::vault_api::retire_draft();
        if !draft.is_empty() {
            retired.worker.get_or_insert_with(Worker::begin);
            retired.draft = Some(draft);
        }
        retired
    }

    pub(crate) fn invalidate_pending(&mut self) -> RetiredWalletAdmissions {
        // A reveal grant goes with the read token it was made under.
        crate::pq_transparent_api::withdraw_reveal_grant();
        let gate = &mut self.0;
        gate.epoch = gate.epoch.saturating_add(1);
        gate.busy = false;
        gate.entry_deadline = None;
        let remembered = gate.entry.as_ref().map(|(token, entry)| {
            let result = entry_disposition(entry);
            let retired_log_wallet = match entry {
                Entry::Prepared(prepared) if result == SettlementResult::Unchanged => {
                    prepared.retired_log_wallet.clone()
                }
                _ => None,
            };
            RetiredEntry {
                handle: token.bytes,
                result,
                retired_log_wallet,
            }
        });
        if let Some(value) = remembered {
            gate.last_retired = Some(value);
        }
        // These capabilities are retired rather than transferred. Erase the
        // original slot before moving the owned authorization out for drop.
        if let Some((token, _)) = gate.entry.as_mut() {
            token.zeroize();
        }
        if let Some((token, _)) = gate.change.as_mut() {
            token.zeroize();
        }
        if let Some((token, _)) = gate.addition.as_mut() {
            token.zeroize();
        }
        if let Some((token, _)) = gate.read.as_mut() {
            token.zeroize();
        }
        RetiredWalletAdmissions {
            // Claim before detaching under Gate. A replacement Lock executor
            // must still drain these owners after their original executor exits.
            worker: (gate.entry.is_some()
                || gate.change.is_some()
                || gate.addition.is_some()
                || gate.read.is_some())
            .then(Worker::begin),
            entry: gate.entry.take(),
            change: gate.change.take(),
            addition: gate.addition.take(),
            read: gate.read.take(),
            draft: None,
        }
    }
}

impl Drop for RetiredWalletAdmissions {
    fn drop(&mut self) {
        #[cfg(test)]
        if self.worker.is_some() {
            tests::pause_retired_admissions_drop();
        }
        drop(self.entry.take());
        let _ = self.change.take();
        drop(self.addition.take());
        drop(self.read.take());
        drop(self.draft.take());
        // Release the drain claim only after every detached payload is gone.
        drop(self.worker.take());
    }
}

pub(crate) fn transition_gate() -> Result<WalletTransitionGate, VaultNativeStatus> {
    gate()
        .map(WalletTransitionGate)
        .map_err(|_| VaultNativeStatus::Internal)
}

#[cfg(test)]
static CLEANUP_SPAWN_FAILS: std::sync::atomic::AtomicBool =
    std::sync::atomic::AtomicBool::new(false);
#[cfg(test)]
static CLEANUP_WORKER_PANICS: std::sync::atomic::AtomicBool =
    std::sync::atomic::AtomicBool::new(false);

#[cfg(test)]
pub(crate) fn fail_next_cleanup_spawn() {
    CLEANUP_SPAWN_FAILS.store(true, std::sync::atomic::Ordering::SeqCst);
}

#[cfg(test)]
pub(crate) fn panic_next_cleanup_worker() {
    CLEANUP_WORKER_PANICS.store(true, std::sync::atomic::Ordering::SeqCst);
}

#[cfg(test)]
pub(crate) fn reset_cleanup_test_hooks() {
    CLEANUP_SPAWN_FAILS.store(false, std::sync::atomic::Ordering::SeqCst);
    CLEANUP_WORKER_PANICS.store(false, std::sync::atomic::Ordering::SeqCst);
    steps::reset_cleanup_test_hooks();
}

/// Starts one off-main-thread cleanup worker from an extern "C" ticket ending.
/// Spawn failure is returned to the caller; a worker panic is contained and
/// reported to `on_panic` as cleanup uncertainty instead of aborting.
pub(crate) fn spawn_cleanup_worker<F, P>(name: &str, body: F, on_panic: P) -> Result<(), ()>
where
    F: FnOnce() + Send + 'static,
    P: FnOnce() + Send + 'static,
{
    #[cfg(test)]
    if CLEANUP_SPAWN_FAILS.swap(false, std::sync::atomic::Ordering::SeqCst) {
        return Err(());
    }
    #[cfg(test)]
    if release::control::armed() {
        release::control::register_job(Box::new(body), Box::new(on_panic));
        return Ok(());
    }
    std::thread::Builder::new()
        .name(name.to_owned())
        .spawn(move || {
            let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                #[cfg(test)]
                if CLEANUP_WORKER_PANICS.swap(false, std::sync::atomic::Ordering::SeqCst) {
                    panic!("test-only cleanup worker panic");
                }
                body();
            }));
            if result.is_err() {
                let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(on_panic));
                let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    invalidate_pending();
                    let _ = crate::wallet_selection::lock();
                }));
            }
        })
        .map(|_| ())
        .map_err(|_| ())
}

pub(crate) const CLEANUP_RETRY_FIRST_MS: u64 = release::RETRY_FIRST_MS;

pub(crate) fn cleanup_next_retry_ms(delay_ms: u64) -> u64 {
    release::next_retry_delay(delay_ms)
}

/// One hard cleanup deadline shared by the credential, settings and
/// presentation release loops: total waiting never exceeds the 120-second
/// budget, including after a process sleep gap.
#[derive(Clone, Copy, Debug)]
pub(crate) struct CleanupBudget {
    base_ms: u64,
}

impl CleanupBudget {
    pub(crate) fn new(_now_ms: u64, base_ms: u64) -> Self {
        Self { base_ms }
    }

    pub(crate) fn due_ms(&self) -> u64 {
        self.base_ms
    }

    /// Records a PENDING cleanup reply at `now_ms` and returns whether the
    /// cleanup budget has ended with the claim still held.
    pub(crate) fn pending(&mut self, now_ms: u64) -> bool {
        now_ms >= self.base_ms
    }

    pub(crate) fn sleep_ms(&self, now_ms: u64, retry_delay_ms: u64) -> u64 {
        retry_delay_ms.min(self.due_ms().saturating_sub(now_ms))
    }
}

/// Result of one off-main command-10 release attempt with retries.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum CancelOutcome {
    NoToken,
    Unchanged,
    Changed,
    Uncertain,
    Unknown,
}

fn cancel_reply_outcome(reply: &steps::StepReply) -> CancelOutcome {
    match reply
        .extra
        .first()
        .copied()
        .filter(|_| reply.extra.len() == 1)
    {
        Some(0) => CancelOutcome::Unchanged,
        Some(1) => CancelOutcome::Changed,
        Some(2) => CancelOutcome::Uncertain,
        Some(3) => CancelOutcome::Unknown,
        _ => CancelOutcome::Uncertain,
    }
}

/// The one shared command-10 release retry loop for credential, settings and
/// presentation owners. PENDING retries use the 10 ms..1 s back-off inside one
/// hard 120-second total limit.
pub(crate) fn cancel_wallet_with_retry(
    token: Option<std::sync::Arc<Zeroizing<Vec<u8>>>>,
) -> CancelOutcome {
    #[cfg(test)]
    if let Some(outcome) = release::control::run(token.is_some()) {
        return outcome;
    }
    let Some(token) = token else {
        return CancelOutcome::NoToken;
    };
    let started = std::time::Instant::now();
    let mut budget = CleanupBudget::new(0, crate::CLEANUP_TIMEOUT_MS);
    let mut delay_ms = CLEANUP_RETRY_FIRST_MS;
    loop {
        let reply = steps::cancel(token.as_slice());
        if reply.code == steps::STEP_OK {
            return cancel_reply_outcome(&reply);
        }
        if reply.code != steps::STEP_PENDING {
            return CancelOutcome::Uncertain;
        }
        let now_ms = u64::try_from(started.elapsed().as_millis()).unwrap_or(u64::MAX);
        if budget.pending(now_ms) {
            return CancelOutcome::Uncertain;
        }
        let sleep_ms = budget.sleep_ms(now_ms, delay_ms);
        if sleep_ms == 0 {
            continue;
        }
        std::thread::sleep(std::time::Duration::from_millis(sleep_ms));
        delay_ms = cleanup_next_retry_ms(delay_ms);
    }
}

#[cfg(test)]
mod cleanup_budget_tests {
    use super::*;

    #[test]
    fn hard_deadline_latches_at_120_seconds_even_after_a_sleep_gap() {
        let mut budget = CleanupBudget::new(1_000, 121_000);
        let mut now = 1_000;
        while now < 121_000 {
            assert!(!budget.pending(now));
            now += 1_000;
        }
        assert!(budget.pending(now));
        // A sleep past the deadline never extends the total budget.
        let mut slept = CleanupBudget::new(1_000, 121_000);
        assert!(!slept.pending(1_000));
        assert!(slept.pending(200_000));
        assert_eq!(slept.due_ms(), 121_000);
    }

    #[test]
    fn retry_backoff_runs_from_ten_ms_to_one_second_and_deadline_caps_it() {
        let mut delay = CLEANUP_RETRY_FIRST_MS;
        assert_eq!(delay, 10);
        let mut seen = vec![delay];
        for _ in 0..8 {
            delay = cleanup_next_retry_ms(delay);
            seen.push(delay);
        }
        assert_eq!(seen, [10, 20, 40, 80, 160, 320, 640, 1_000, 1_000]);
        let budget = CleanupBudget::new(120_000, 121_000);
        assert_eq!(budget.sleep_ms(120_995, 1_000), 5);
        assert_eq!(budget.sleep_ms(120_999, 1_000), 1);
        let mut ended = CleanupBudget::new(120_000, 121_000);
        assert!(ended.pending(121_000));
    }
}

fn gate() -> Result<std::sync::MutexGuard<'static, Gate>, MultiWalletError> {
    match GATE.get_or_init(|| Mutex::new(Gate::default())).lock() {
        Ok(guard) => Ok(guard),
        Err(poisoned) => {
            let mut guard = poisoned.into_inner();
            guard.entry = None;
            guard.entry_deadline = None;
            guard.change = None;
            guard.addition = None;
            guard.read = None;
            Err(MultiWalletError::InvalidDocument)
        }
    }
}

fn fill_token(bytes: &mut [u8; HANDLE_BYTES]) -> Result<(), MultiWalletError> {
    getrandom::fill(bytes).map_err(|_| MultiWalletError::Random)?;
    if *bytes == EMPTY_TOKEN {
        return Err(MultiWalletError::Random);
    }
    Ok(())
}

fn token() -> Result<GateToken, MultiWalletError> {
    let mut token = GateToken::default();
    fill_token(&mut token.bytes)?;
    Ok(token)
}

fn random_index(upper: usize) -> Result<usize, MultiWalletError> {
    let accepted = 256 - (256 % upper);
    loop {
        let mut value = [0];
        getrandom::fill(&mut value).map_err(|_| MultiWalletError::Random)?;
        let value = usize::from(value[0]);
        if value < accepted {
            return Ok(value % upper);
        }
    }
}
fn vault_persona_name(adjective: usize, archetype: usize) -> String {
    format!(
        "{} {}",
        VAULT_NAME_ADJECTIVES[adjective], VAULT_NAME_ARCHETYPES[archetype]
    )
}
fn random_vault_presentation() -> Result<(String, u8), MultiWalletError> {
    let name = vault_persona_name(
        random_index(VAULT_NAME_ADJECTIVES.len())?,
        random_index(VAULT_NAME_ARCHETYPES.len())?,
    );
    let avatar = u8::try_from(random_index(VAULT_AVATAR_COUNT)? + 1)
        .map_err(|_| MultiWalletError::Overflow)?;
    Ok((name, avatar))
}
fn fields(bytes: &[u8]) -> Result<[&[u8]; 8], MultiWalletError> {
    let mut remaining = bytes;
    let mut fields = [&[][..]; 8];
    for field in &mut fields {
        let (length, rest) = remaining
            .split_at_checked(4)
            .ok_or(MultiWalletError::InvalidInput)?;
        let length =
            u32::from_be_bytes(length.try_into().expect("fixed binary field length")) as usize;
        let (value, rest) = rest
            .split_at_checked(length)
            .ok_or(MultiWalletError::InvalidInput)?;
        *field = value;
        remaining = rest;
    }
    if !remaining.is_empty() {
        return Err(MultiWalletError::InvalidInput);
    }
    Ok(fields)
}
fn network_read_token(bytes: &[u8]) -> Result<Option<crate::VaultNativeToken>, MultiWalletError> {
    if bytes.is_empty() {
        Ok(None)
    } else {
        Ok(Some(crate::VaultNativeToken {
            bytes: bytes
                .try_into()
                .map_err(|_| MultiWalletError::InvalidInput)?,
        }))
    }
}

fn clock(bytes: &[u8]) -> Result<Clock, MultiWalletError> {
    if bytes.len() != 24 {
        return Err(MultiWalletError::InvalidInput);
    }
    Ok(Clock {
        boot: bytes[..16].try_into().expect("fixed boot id"),
        milliseconds: u64::from_be_bytes(bytes[16..].try_into().expect("fixed clock")),
    })
}
fn outcome(error: &MultiWalletError) -> (u32, u64) {
    match error {
        MultiWalletError::PasscodeMismatch => (MISMATCH, 0),
        MultiWalletError::DuplicatePasscode => (DUPLICATE, 0),
        MultiWalletError::Full => (FULL, 0),
        MultiWalletError::Delayed(ms) => (DELAYED, *ms),
        MultiWalletError::StaleSelection | MultiWalletError::InvalidAttempt => (STALE, 0),
        MultiWalletError::AttemptInProgress => (PENDING, 0),
        MultiWalletError::InvalidPasscode | MultiWalletError::InvalidInput => (INVALID, 0),
        _ => (STORAGE, 0),
    }
}
fn response(
    code: u32,
    delay: u64,
    handle: &[u8; 32],
    counter: &[u8],
    document: &[u8],
    extra: &[u8],
) -> Vec<u8> {
    let mut bytes = Vec::with_capacity(56 + counter.len() + document.len() + extra.len());
    bytes.extend_from_slice(&code.to_be_bytes());
    bytes.extend_from_slice(&delay.to_be_bytes());
    bytes.extend_from_slice(handle);
    for value in [counter, document, extra] {
        bytes.extend_from_slice(&(value.len() as u32).to_be_bytes());
        bytes.extend_from_slice(value);
    }
    bytes
}

/// Fewer wrong entries than this are not reported to the activity log.
const FAILED_UNLOCK_THRESHOLD: u32 = 3;

fn reported_failures(cleared: u32) -> u8 {
    if cleared < FAILED_UNLOCK_THRESHOLD {
        0
    } else {
        u8::try_from(cleared).unwrap_or(u8::MAX)
    }
}

// The matching gate owner has already been transferred back to pending state.
fn pending_reply(handle: &[u8]) -> Result<Vec<u8>, MultiWalletError> {
    let handle = handle
        .try_into()
        .map_err(|_| MultiWalletError::InvalidAttempt)?;
    Ok(response(PENDING, 0, handle, &[], &[], &[]))
}

fn refused(error: MultiWalletError) -> Vec<u8> {
    let (code, delay) = outcome(&error);
    response(code, delay, &EMPTY_TOKEN, &[], &[], &[])
}

fn claim(handle: &[u8]) -> Result<(Worker, u64, GateToken, Entry), MultiWalletError> {
    // Declare first so Gate drops before a worker on any early exit/unwind.
    let worker;
    let mut gate = gate()?;
    if gate.busy {
        return Err(MultiWalletError::AttemptInProgress);
    }
    if !gate
        .entry
        .as_ref()
        .is_some_and(|(token, _)| handle == token.bytes)
    {
        return Err(MultiWalletError::InvalidAttempt);
    }
    // Increment under the gate before detaching any secret owner. Invalidation
    // cannot observe an empty gate and zero workers while this claim is live.
    worker = Worker::begin();
    let (token, entry) = gate.entry.take().ok_or(MultiWalletError::InvalidAttempt)?;
    gate.busy = true;
    Ok((worker, gate.epoch, token, entry))
}
fn publish(epoch: u64, token: GateToken, entry: Entry) -> Result<(), MultiWalletError> {
    let mut gate = gate()?;
    if gate.epoch != epoch
        || !gate.busy
        || gate
            .entry_deadline
            .is_some_and(|deadline| deadline <= Instant::now())
    {
        drop(gate);
        retire_claim(epoch, token, entry)?;
        return Err(MultiWalletError::StaleSelection);
    }
    if matches!(entry, Entry::Cancelling(..)) {
        gate.entry_deadline = None;
    }
    gate.entry = Some((token, entry));
    gate.busy = false;
    Ok(())
}

fn publish_prepared(
    epoch: u64,
    handle: GateToken,
    prepared: Prepared,
) -> Result<Vec<u8>, MultiWalletError> {
    let credential_identity = prepared.publication.credential_identity();
    // Publication can still lose the gate. Keep the serialized handle owned
    // until the gate accepts the matching admission.
    let mut reply = Zeroizing::new(response(
        PENDING,
        prepared.remaining_delay_ms,
        &handle.bytes,
        &prepared.counter,
        &prepared.document,
        credential_identity
            .as_ref()
            .map_or(&[], |identity| identity.as_slice()),
    ));
    publish(epoch, handle, Entry::Prepared(prepared))?;
    Ok(std::mem::take(&mut *reply))
}

fn clear_claim(epoch: u64) {
    if let Ok(mut gate) = gate()
        && gate.epoch == epoch
    {
        gate.busy = false;
        gate.entry_deadline = None;
    }
}

fn counter_matches_staged(
    disk: Option<&[u8]>,
    original: Option<&[u8]>,
    counter_written: bool,
    staged: &[u8],
) -> bool {
    disk == original || (counter_written && disk == Some(staged))
}

fn settlement_state(prepared: &Prepared) -> SettlementResult {
    let state = crate::storage::with_wallet(|files| Ok((files.document()?, files.is_uncertain())));
    let (document, uncertain) = match state {
        Ok(value) => value,
        Err(_) => return SettlementResult::Uncertain,
    };
    if uncertain {
        return SettlementResult::Uncertain;
    }
    let document = document.as_ref().map(|value| &value[..]);
    let original = Some(prepared.original_document.as_slice());
    let matches_original = document == original && !prepared.original_document.is_empty();
    let changes_document = prepared.document != prepared.original_document;
    if prepared.receipt.is_some() && changes_document {
        if document == Some(prepared.document.as_slice()) {
            SettlementResult::CommittedChanged
        } else {
            SettlementResult::Uncertain
        }
    } else if matches_original {
        SettlementResult::Unchanged
    } else {
        SettlementResult::Uncertain
    }
}

fn entry_disposition(entry: &Entry) -> SettlementResult {
    match entry {
        Entry::Prepared(prepared) => {
            if prepared.receipt.is_some() && prepared.document != prepared.original_document {
                SettlementResult::CommittedChanged
            } else {
                // A prepared entry still held in the Gate has not replaced the
                // document unless its receipt records the completed commit.
                SettlementResult::Unchanged
            }
        }
        Entry::Cancelling(_, result) => *result,
        Entry::Reserved(_) => SettlementResult::Unchanged,
    }
}

fn remember_retired(handle: &[u8], result: SettlementResult) {
    if handle.len() != 32 {
        return;
    }
    let mut bytes = [0u8; 32];
    bytes.copy_from_slice(handle);
    if let Ok(mut gate) = gate() {
        gate.last_retired = Some(RetiredEntry {
            handle: bytes,
            result,
            retired_log_wallet: None,
        });
    }
}

fn release_retired_log_if_unchanged(entry: &mut Entry, result: SettlementResult) {
    if let Entry::Prepared(prepared) = entry {
        release_retired_log_if_unchanged_prepared(prepared, result);
    }
}

/// Releases the delete-fence only after a proved unchanged document result.
fn release_retired_log_if_unchanged_prepared(prepared: &mut Prepared, result: SettlementResult) {
    if result == SettlementResult::Unchanged
        && let Some(wallet_id) = prepared.retired_log_wallet.take()
    {
        crate::storage::security_log::release_retirement(&wallet_id);
    }
}

// Retire every detached transition, including wrong-command and failed publication
// paths. A pending ticket contains no wallet entropy and stays exact-token owned.
fn retire_claim(epoch: u64, handle: GateToken, mut entry: Entry) -> Result<bool, MultiWalletError> {
    let handle_bytes = handle.bytes;
    let result = match &entry {
        Entry::Prepared(prepared) => settlement_state(prepared),
        Entry::Cancelling(_, result) => *result,
        _ => SettlementResult::Unchanged,
    };
    release_retired_log_if_unchanged(&mut entry, result);
    if let Entry::Prepared(prepared) = &entry
        && matches!(
            &prepared.publication,
            Publication::Open(..) | Publication::Changed(..) | Publication::Removal(_)
        )
    {
        if result == SettlementResult::Unchanged {
            // Rust reads the exact current document under its writer owner. A
            // counter settlement is not refunded. The readback is bound to this
            // exact candidate before clearing the claim.
            drop(entry);
            clear_claim(epoch);
            remember_retired(&handle_bytes, result);
            return Ok(false);
        }
        // The document may already hold a durable mutation whose ACK has not
        // arrived. Invalidate the selected key and require authenticated storage
        // reconciliation instead of claiming that no mutation happened.
        remember_retired(&handle_bytes, result);
        drop(entry);
        let _ = selection::lock();
        return Err(MultiWalletError::InvalidDocument);
    }
    let ticket = match entry {
        Entry::Cancelling(ticket, _) => Some(ticket),
        Entry::Prepared(Prepared {
            publication: Publication::Opening(ticket, _, _),
            ..
        }) => Some(ticket),
        Entry::Prepared(Prepared {
            publication: Publication::RemovalDraining(removal),
            ..
        }) => removal.into_drain(),
        _ => None,
    };
    if let Some(ticket) = ticket {
        match selection::cancel_switch(&ticket) {
            VaultNativeStatus::Ok => {}
            VaultNativeStatus::Pending => {
                let mut gate = gate()?;
                if gate.epoch != epoch || !gate.busy {
                    return Err(MultiWalletError::StaleSelection);
                }
                gate.entry = Some((handle, Entry::Cancelling(ticket, result)));
                gate.entry_deadline = None;
                gate.busy = false;
                return Ok(true);
            }
            _ => {
                let _ = selection::lock();
                return Err(MultiWalletError::StaleSelection);
            }
        }
    }
    clear_claim(epoch);
    remember_retired(&handle_bytes, result);
    Ok(false)
}

// Cancel must report an explicit unchanged / committed-changed / uncertain
// result instead of treating an absent or changed owner as unchanged.
fn retire_cancel_claim(
    epoch: u64,
    handle: GateToken,
    mut entry: Entry,
) -> Result<(bool, SettlementResult), MultiWalletError> {
    let result = match &entry {
        Entry::Prepared(prepared) => settlement_state(prepared),
        Entry::Cancelling(_, result) => *result,
        _ => SettlementResult::Unchanged,
    };
    release_retired_log_if_unchanged(&mut entry, result);
    if let Entry::Prepared(prepared) = &entry
        && matches!(
            &prepared.publication,
            Publication::Open(..) | Publication::Changed(..) | Publication::Removal(_)
        )
    {
        drop(entry);
        clear_claim(epoch);
        if result != SettlementResult::Unchanged {
            let _ = selection::lock();
        }
        return Ok((false, result));
    }
    let ticket = match entry {
        Entry::Cancelling(ticket, _) => Some(ticket),
        Entry::Prepared(Prepared {
            publication: Publication::Opening(ticket, _, _),
            ..
        }) => Some(ticket),
        Entry::Prepared(Prepared {
            publication: Publication::RemovalDraining(removal),
            ..
        }) => removal.into_drain(),
        _ => None,
    };
    if let Some(ticket) = ticket {
        match selection::cancel_switch(&ticket) {
            VaultNativeStatus::Ok => {
                clear_claim(epoch);
                if result != SettlementResult::Unchanged {
                    let _ = selection::lock();
                }
                return Ok((false, result));
            }
            VaultNativeStatus::Pending => {
                let mut gate = gate()?;
                if gate.epoch != epoch || !gate.busy {
                    return Err(MultiWalletError::StaleSelection);
                }
                gate.entry = Some((handle, Entry::Cancelling(ticket, result)));
                gate.entry_deadline = None;
                gate.busy = false;
                return Ok((true, result));
            }
            _ => {
                clear_claim(epoch);
                let _ = selection::lock();
                return Ok((false, SettlementResult::Uncertain));
            }
        }
    }
    clear_claim(epoch);
    Ok((false, result))
}

// Native owns the wall-clock deadline timer. Every ABI entry additionally expires
// forgotten authorizations and staged secret owners before admitting another call.
#[cfg(test)]
fn expire_pending(now: Instant) -> Result<(), MultiWalletError> {
    expire_pending_for(now, None)
}

fn expire_pending_for(
    now: Instant,
    preserve_cancel: Option<&[u8]>,
) -> Result<(), MultiWalletError> {
    let expired = {
        let mut gate = gate()?;
        if gate
            .change
            .as_ref()
            .is_some_and(|(_, auth)| auth.deadline <= now)
        {
            gate.change = None;
        }
        if gate
            .addition
            .as_ref()
            .is_some_and(|(_, auth)| auth.deadline.is_some_and(|deadline| deadline <= now))
        {
            gate.addition = None;
        }
        if gate
            .read
            .as_ref()
            .is_some_and(|(_, auth)| auth.deadline <= now)
        {
            gate.read = None;
        }
        let preserve_cancel = preserve_cancel.is_some_and(|handle| {
            gate.entry.as_ref().is_some_and(|(token, entry)| {
                token.bytes.as_slice() == handle && matches!(entry, Entry::Cancelling(..))
            })
        });
        if !gate.busy
            && !preserve_cancel
            && (gate.entry_deadline.is_some_and(|deadline| deadline <= now)
                || matches!(gate.entry.as_ref(), Some((_, Entry::Cancelling(..)))))
        {
            gate.entry_deadline = None;
            gate.entry.take().map(|(handle, entry)| {
                let worker = Worker::begin();
                gate.busy = true;
                (worker, gate.epoch, handle, entry)
            })
        } else {
            None
        }
    };
    if let Some((_worker, epoch, handle, mut entry)) = expired {
        let handle_bytes = handle.bytes;
        let result = entry_disposition(&entry);
        let _pending = if matches!(
            &entry,
            Entry::Prepared(Prepared {
                publication: Publication::Changed(..)
                    | Publication::Removal(_)
                    | Publication::RemovalDraining(_),
                ..
            })
        ) {
            if let Entry::Prepared(prepared) = &mut entry
                && prepared.retired_log_wallet.is_some()
                && settlement_state(prepared) == SettlementResult::Unchanged
                && let Some(wallet_id) = prepared.retired_log_wallet.take()
            {
                crate::storage::security_log::release_retirement(&wallet_id);
            }
            drop(entry);
            let _ = selection::lock();
            // This branch retires without retire_claim, so remember its exact
            // result here. An uncommitted staged change is Unchanged.
            remember_retired(&handle_bytes, result);
            false
        } else {
            match retire_claim(epoch, handle, entry) {
                Ok(pending) => pending,
                Err(MultiWalletError::InvalidDocument) => {
                    // The active selection was already locked by retire_claim
                    // and the real result remembered; expiry must not fail the
                    // unrelated next command with STORAGE.
                    clear_claim(epoch);
                    remember_retired(&handle_bytes, result);
                    false
                }
                Err(error) => {
                    clear_claim(epoch);
                    remember_retired(&handle_bytes, result);
                    return Err(error);
                }
            }
        };
    }
    Ok(())
}

#[cfg(test)]
pub(crate) fn gate_entry_present_for_test() -> bool {
    gate().is_ok_and(|gate| gate.entry.is_some())
}

#[cfg(test)]
pub(crate) fn gate_addition_present_for_test() -> bool {
    gate().is_ok_and(|gate| gate.addition.is_some())
}

#[cfg(test)]
pub(crate) fn read_grant_token_for_test() -> Option<Zeroizing<Vec<u8>>> {
    let gate = gate().ok()?;
    gate.read
        .as_ref()
        .map(|(token, _)| Zeroizing::new(token[..].to_vec()))
}

#[cfg(test)]
pub(crate) fn change_grant_token_for_test() -> Option<Zeroizing<Vec<u8>>> {
    let gate = gate().ok()?;
    gate.change
        .as_ref()
        .map(|(token, _)| Zeroizing::new(token.bytes.to_vec()))
}

#[cfg(test)]
pub(crate) fn gate_entry_token_for_test() -> Option<Zeroizing<Vec<u8>>> {
    let gate = gate().ok()?;
    gate.entry
        .as_ref()
        .map(|(token, _)| Zeroizing::new(token.bytes.to_vec()))
}

#[cfg(test)]
pub(crate) fn addition_grant_token_for_test() -> Option<Zeroizing<Vec<u8>>> {
    let gate = gate().ok()?;
    gate.addition
        .as_ref()
        .map(|(token, _)| Zeroizing::new(token.bytes.to_vec()))
}

#[cfg(test)]
pub(crate) fn mark_entry_deadline_expired_for_test() {
    if let Ok(mut gate) = gate() {
        gate.entry_deadline = Some(Instant::now() - std::time::Duration::from_secs(1));
    }
}

fn storage_writer_exclusion() -> Result<std::sync::MutexGuard<'static, Gate>, MultiWalletError> {
    let gate = gate()?;
    if gate.busy || gate.entry.is_some() {
        return Err(MultiWalletError::AttemptInProgress);
    }
    Ok(gate)
}

pub(crate) enum WalletSetupEntry {
    EmptyStore,
    Addition([u8; 8]),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum WalletSetupAddition {
    Renewed,
    Locked,
}

fn response_extra(bytes: &[u8]) -> Option<&[u8]> {
    if bytes.len() < 56 {
        return None;
    }
    let mut cursor = 44;
    for _ in 0..2 {
        let len = u32::from_be_bytes(bytes.get(cursor..cursor + 4)?.try_into().ok()?) as usize;
        cursor = cursor.checked_add(4)?.checked_add(len)?;
        if cursor > bytes.len() {
            return None;
        }
    }
    let len = u32::from_be_bytes(bytes.get(cursor..cursor + 4)?.try_into().ok()?) as usize;
    let start = cursor + 4;
    let end = start.checked_add(len)?;
    bytes.get(start..end)
}

/// Decides the recovery entry from authenticated-public occupancy: an empty
/// store locks then resets its draft; an occupied locked store claims its one
/// pending addition through the same command 18 rules. Called with no Viewing
/// lock held.
pub(crate) fn setup_entry_prepare(ticket: u64) -> Result<WalletSetupEntry, MultiWalletError> {
    let document = crate::storage::with_wallet(|files| files.document())
        .map_err(|_| MultiWalletError::InvalidDocument)?;
    let occupied = match document.as_ref() {
        None => false,
        Some(bytes) => {
            let hint = VaultDocument::startup_hint(&bytes[..])?;
            matches!(
                hint.screen(),
                vizor_vault_store::multi_wallet::StartupScreen::Passcode
            )
        }
    };
    if !occupied {
        if selection::lock_preserving_setup(ticket) != VaultNativeStatus::Ok {
            return Err(MultiWalletError::AttemptInProgress);
        }
        crate::vault_api::setup_draft_reset();
        return Ok(WalletSetupEntry::EmptyStore);
    }
    let reply = addition::addition_entry(18, [&[]; 8])?;
    let code = u32::from_be_bytes(reply[..4].try_into().expect("response code"));
    if code != OK {
        return Err(if code == STALE {
            MultiWalletError::StaleSelection
        } else if code == PENDING {
            MultiWalletError::AttemptInProgress
        } else {
            MultiWalletError::InvalidDocument
        });
    }
    let extra = response_extra(&reply).ok_or(MultiWalletError::InvalidDocument)?;
    let attempt: [u8; 8] = extra
        .try_into()
        .map_err(|_| MultiWalletError::InvalidDocument)?;
    Ok(WalletSetupEntry::Addition(attempt))
}

#[cfg(test)]
static SETUP_ADDITION_RENEW_BUSY: std::sync::atomic::AtomicUsize =
    std::sync::atomic::AtomicUsize::new(0);

#[cfg(test)]
pub(crate) fn setup_addition_renew_busy_attempts_for_test() -> usize {
    SETUP_ADDITION_RENEW_BUSY.load(std::sync::atomic::Ordering::SeqCst)
}

#[cfg(test)]
pub(crate) fn set_gate_busy_for_test(busy: bool) {
    if let Ok(mut gate) = gate() {
        gate.busy = busy;
    }
}

/// Ends a claimed addition flow after its terminal cleanup: renew the one-use
/// addition permission through the same command 26 rules when cancellation and
/// quiz cleanup allow it, otherwise lock the wallet. Called with no lock held.
/// A busy gate is retried with the shared cleanup back-off inside one hard
/// 120-second total limit instead of locking the wallet at once.
pub(crate) fn setup_finish_addition(
    attempt: [u8; 8],
    allow_renew: bool,
    lock_reason: bool,
) -> WalletSetupAddition {
    if allow_renew {
        let fields: [&[u8]; 8] = [&[], &[], &[], &[], &[], &[], &attempt, &[]];
        let started = std::time::Instant::now();
        let mut budget = CleanupBudget::new(0, crate::CLEANUP_TIMEOUT_MS);
        let mut delay_ms = CLEANUP_RETRY_FIRST_MS;
        loop {
            match addition::renew_addition(fields) {
                Ok(_) => return WalletSetupAddition::Renewed,
                Err(MultiWalletError::AttemptInProgress) => {
                    #[cfg(test)]
                    SETUP_ADDITION_RENEW_BUSY.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
                    let now_ms = u64::try_from(started.elapsed().as_millis()).unwrap_or(u64::MAX);
                    if budget.pending(now_ms) {
                        break;
                    }
                    let sleep_ms = budget.sleep_ms(now_ms, delay_ms);
                    if sleep_ms == 0 {
                        continue;
                    }
                    std::thread::sleep(std::time::Duration::from_millis(sleep_ms));
                    delay_ms = cleanup_next_retry_ms(delay_ms);
                }
                Err(_) => break,
            }
        }
    }
    let epoch = u64::from_be_bytes(attempt);
    if !lock_reason && selection::addition_attempt_is_current(epoch) {
        let _ = selection::lock();
    }
    WalletSetupAddition::Locked
}

fn setup_metadata(bytes: &[u8]) -> Result<(SetupOrigin, &str), MultiWalletError> {
    if bytes.len() != 8 {
        return Err(MultiWalletError::InvalidDocument);
    }
    let origin = match bytes[0] {
        1 => SetupOrigin::Created,
        2 => SetupOrigin::Restored,
        _ => return Err(MultiWalletError::InvalidDocument),
    };
    let month = std::str::from_utf8(&bytes[1..])
        .ok()
        .filter(|month| is_setup_month(month))
        .ok_or(MultiWalletError::InvalidDocument)?;
    Ok((origin, month))
}

fn execute(command: u32, f: [&[u8]; 8]) -> Result<Vec<u8>, MultiWalletError> {
    expire_pending_for(Instant::now(), (command == 10).then_some(f[6]))?;
    match command {
        17 | 18 => addition::addition_entry(command, f),
        26 => addition::renew_addition(f),
        21 | 27 => {
            if f[6].len() != 8
                || (command == 27 && f[7].len() != 8)
                || f.iter()
                    .enumerate()
                    .any(|(i, field)| i != 6 && !(command == 27 && i == 7) && !field.is_empty())
            {
                return Err(MultiWalletError::InvalidInput);
            }
            if command == 27 {
                let display = selection::selected_display_identity(f[6], f[7])?;
                Ok(response(OK, 0, &EMPTY_TOKEN, &[], &[], &display))
            } else {
                let summary = selection::selected_wallet_summary(f[6])?;
                Ok(response(OK, 0, &EMPTY_TOKEN, &[], &[], &summary))
            }
        }
        0 => {
            if f[7].len() != 1 || f[..7].iter().any(|field| !field.is_empty()) {
                return Err(MultiWalletError::InvalidInput);
            }
            let root_fact = crate::storage::wallet_files::RootFact::from_code(f[7][0])
                .ok_or(MultiWalletError::InvalidInput)?;
            let _exclusive = storage_writer_exclusion()?;
            crate::storage::with_wallet(|files| {
                if !matches!(root_fact, crate::storage::wallet_files::RootFact::Absent) {
                    return Err(crate::storage::wallet_files::storage_error());
                }
                if files.reconcile_empty().is_err() {
                    if files.document()?.is_some()
                        || files.root_record()?.is_some()
                        || files.counter()?.is_some()
                    {
                        return Err(crate::storage::wallet_files::storage_error());
                    }
                    files.clear_prepare_only(false)?;
                    files.reconcile_empty()?;
                }
                Ok(())
            })
            .map_err(|_| MultiWalletError::InvalidDocument)?;
            let root = RootRecord::generate()?;
            let store_id = root.store_id();
            crate::storage::with_wallet(|files| files.prepare_root(&store_id))
                .map_err(|_| MultiWalletError::InvalidDocument)?;
            Ok(response(
                OK,
                0,
                &EMPTY_TOKEN,
                &[],
                &[],
                root.protected_record()?.as_slice(),
            ))
        }
        1 => {
            let _exclusive = storage_writer_exclusion()?;
            let root = RootRecord::from_protected_record(f[0])?;
            let doc = VaultDocument::empty(&root)?.seal(&root)?;
            let store_id = root.store_id();
            crate::storage::with_wallet(|files| {
                // A post-rename setup fault latches uncertainty with no document.
                // Reread and validate the rooted store, then continue without a
                // restart and without deleting any root.
                if files.is_uncertain() {
                    files.recover_pending_setup(&store_id)?;
                }
                files.finish_root_if_present(&store_id)?;
                files.create_document(&doc, &store_id)
            })
            .map_err(|_| MultiWalletError::InvalidDocument)?;
            Ok(response(OK, 0, &EMPTY_TOKEN, &[], &doc, &[]))
        }
        34 => {
            if f[7].len() != 1
                || f.iter()
                    .enumerate()
                    .any(|(i, field)| i != 7 && !field.is_empty())
            {
                return Err(MultiWalletError::InvalidInput);
            }
            let Some(root_fact) = crate::storage::wallet_files::RootFact::from_code(f[7][0]) else {
                return Err(MultiWalletError::InvalidInput);
            };
            let observed = crate::storage::with_wallet(|files| Ok(files.observe(root_fact)))
                .map_err(|_| MultiWalletError::InvalidDocument)?;
            Ok(response(
                OK,
                0,
                &EMPTY_TOKEN,
                &[],
                &[],
                &[observed.state.code(), observed.flags],
            ))
        }
        35 => {
            if f[0].len() != 103
                || f[7].len() != 16
                || f.iter()
                    .enumerate()
                    .any(|(i, field)| ![0, 7].contains(&i) && !field.is_empty())
            {
                return Err(MultiWalletError::InvalidInput);
            }
            let store_id: [u8; 16] = f[7].try_into().expect("fixed store id");
            let _exclusive = storage_writer_exclusion()?;
            crate::storage::with_wallet(|files| {
                if files.is_uncertain() {
                    files.recover_root_record(f[0], &store_id)
                } else {
                    files.write_root_record(f[0], &store_id)
                }
            })
            .map_err(|_| MultiWalletError::InvalidDocument)?;
            Ok(response(OK, 0, &EMPTY_TOKEN, &[], &[], &[]))
        }
        36 => {
            if f.iter().any(|field| !field.is_empty()) {
                return Err(MultiWalletError::InvalidInput);
            }
            let outcome = crate::storage::with_wallet(|files| {
                let uncertain = files.is_uncertain();
                match files.read_root_record() {
                    Ok(Some(record)) => {
                        Ok(Some(response(OK, 0, &EMPTY_TOKEN, &[], &[], &record[..])))
                    }
                    Ok(None) => Ok(None),
                    Err(error)
                        if !uncertain
                            && crate::storage::files::Directory::structural_error(&error) =>
                    {
                        Ok(Some(response(CORRUPT, 0, &EMPTY_TOKEN, &[], &[], &[])))
                    }
                    Err(error) => Err(error),
                }
            });
            match outcome {
                Ok(Some(reply)) => Ok(reply),
                _ => Err(MultiWalletError::InvalidDocument),
            }
        }
        2 => authorization::reserve(f),
        3 => authorization::probe(f),
        4 => settlement::acknowledge(f),
        33 => settlement::commit(f),
        5 => {
            if f.iter()
                .enumerate()
                .any(|(i, field)| ![0, 4, 6, 7].contains(&i) && !field.is_empty())
            {
                return Err(MultiWalletError::InvalidInput);
            }
            let _worker = Worker::begin();
            let root = RootRecord::from_protected_record(f[0])?;
            let document_bytes = crate::storage::with_wallet(|files| files.document_required())
                .map_err(|_| MultiWalletError::InvalidDocument)?;
            let doc = VaultDocument::open(&root, &document_bytes[..])?;
            let (read, granted) = if f[6].is_empty() {
                let auth = {
                    let mut gate = gate()?;
                    {
                        let (token, auth) =
                            gate.read.as_mut().ok_or(MultiWalletError::StaleSelection)?;
                        if f[7] != token.as_slice()
                            || f[4] != auth.intent
                            || auth.deadline <= Instant::now()
                        {
                            return Err(MultiWalletError::StaleSelection);
                        }
                        // Clear the original Gate storage before moving the
                        // authorization out; Drop alone clears only the moved copy.
                        token.zeroize();
                    }
                    gate.read.take().ok_or(MultiWalletError::StaleSelection)?.1
                };
                // The reveal this read allows keeps the read's token, so that
                // releasing or cancelling the read withdraws it.
                let mut token = Zeroizing::new([0u8; 32]);
                token.copy_from_slice(f[7]);
                let read = selection::read_selected_authorized(&doc, &auth.action)?;
                (
                    read,
                    Some(crate::pq_transparent_api::RevealRead::new(
                        auth.intent[0],
                        auth.deadline,
                        auth.action,
                        token,
                    )),
                )
            } else {
                if !f[4].is_empty() || !f[7].is_empty() {
                    return Err(MultiWalletError::InvalidInput);
                }
                (
                    selection::read_selected_for_protected_intent(&doc, network_read_token(f[6])?)?,
                    None,
                )
            };
            let payload = read.canonical_payload()?;
            #[cfg(test)]
            if let Some(hook) = AFTER_SELECTED_PAYLOAD.with(|hook| hook.take()) {
                hook();
            }
            let mut reply =
                Zeroizing::new(response(OK, 0, &EMPTY_TOKEN, &[], &[], payload.as_slice()));
            crate::pq_transparent_api::note_protected_read(granted, payload.as_slice())
                .map_err(|_| MultiWalletError::StaleSelection)?;
            Ok(std::mem::take(&mut *reply))
        }
        6 => {
            let status = selection::lock();
            Ok(response(
                if status == VaultNativeStatus::Ok {
                    OK
                } else if status == VaultNativeStatus::Pending {
                    PENDING
                } else {
                    STORAGE
                },
                0,
                &EMPTY_TOKEN,
                &[],
                &[],
                &[],
            ))
        }
        7 => {
            if f.iter().any(|field| !field.is_empty()) {
                return Err(MultiWalletError::InvalidInput);
            }
            let document = crate::storage::with_wallet(|files| files.document_required())
                .map_err(|_| MultiWalletError::InvalidDocument)?;
            let hint = VaultDocument::startup_hint(&document[..])?;
            let occupied =
                u8::from(hint.screen() == vizor_vault_store::multi_wallet::StartupScreen::Passcode);
            Ok(response(OK, 0, &EMPTY_TOKEN, &[], &[], &[occupied]))
        }
        16 => {
            if f.iter().any(|field| !field.is_empty()) {
                return Err(MultiWalletError::InvalidInput);
            }
            let document = crate::storage::with_wallet(|files| files.document_required())
                .map_err(|_| MultiWalletError::InvalidDocument)?;
            let full = u8::from(VaultDocument::capacity_reached_hint(&document[..])?);
            Ok(response(OK, 0, &EMPTY_TOKEN, &[], &[], &[full]))
        }
        #[cfg(test)]
        9 => addition::finish_addition(f, None),
        #[cfg(not(test))]
        9 => Err(MultiWalletError::InvalidInput),
        14 => {
            if !f[1].is_empty()
                || !f[2].is_empty()
                || !f[5].is_empty()
                || f.iter()
                    .enumerate()
                    .any(|(i, field)| ![0, 3, 4, 6, 7].contains(&i) && !field.is_empty())
            {
                return Err(MultiWalletError::InvalidInput);
            }
            // The original draft snapshot and its account derivation are secret work
            // too. Keep Lock/drain blocked until this entire operation-local copy drops.
            let _worker = Worker::begin();
            let token = Box::new(VaultNativeToken {
                bytes: f[4]
                    .try_into()
                    .map_err(|_| MultiWalletError::InvalidDocument)?,
            });
            let (origin, _) = setup_metadata(f[7])?;
            let restored = origin == SetupOrigin::Restored;
            let payload = crate::vault_api::prepare_wallet_storage(&token, restored, f[3])
                .map_err(|_| MultiWalletError::InvalidDocument)?;
            let mut fields = f;
            fields[3] = &[];
            fields[4] = payload.as_slice();
            addition::finish_addition(fields, Some(token))
        }
        10 => settlement::cancel(f),
        13 => Ok(response(
            OK,
            0,
            &EMPTY_TOKEN,
            &[],
            &[],
            &selection::binding(network_read_token(f[6])?)?,
        )),
        15 => Ok(response(
            OK,
            0,
            &EMPTY_TOKEN,
            &[],
            &[],
            &selection::session()?,
        )),
        22 => {
            if f.iter().any(|field| !field.is_empty()) {
                return Err(MultiWalletError::InvalidInput);
            }
            Ok(response(
                OK,
                0,
                &EMPTY_TOKEN,
                &[],
                &[],
                &selection::credential_identity()?,
            ))
        }
        11 => {
            let value = selection::presentation()?;
            Ok(response(OK, 0, &EMPTY_TOKEN, &[], &[], value.as_slice()))
        }
        12 => {
            if !f[1].is_empty()
                || !f[2].is_empty()
                || f.iter()
                    .enumerate()
                    .any(|(i, field)| ![0, 4, 5, 6, 7].contains(&i) && !field.is_empty())
            {
                return Err(MultiWalletError::InvalidInput);
            }
            let _worker = Worker::begin();
            let mut gate = gate()?;
            if gate.busy
                || gate.entry.is_some()
                || gate.change.is_some()
                || gate.addition.is_some()
                || gate.read.is_some()
            {
                return Err(MultiWalletError::AttemptInProgress);
            }
            let epoch = gate.epoch;
            gate.busy = true;
            gate.entry_deadline = Some(Instant::now() + SESSION_TIMEOUT);
            drop(gate);
            let result = (|| {
                let action = selection::begin_presentation_action(f[6])?;
                let root = RootRecord::from_protected_record(f[0])?;
                let (stored_document, stored_counter) = crate::storage::with_wallet(|files| {
                    Ok((files.document_required()?, files.counter()?))
                })
                .map_err(|_| MultiWalletError::InvalidDocument)?;
                let mut document = VaultDocument::open(&root, &stored_document[..])?;
                let name = std::str::from_utf8(f[4]).map_err(|_| MultiWalletError::InvalidInput)?;
                let [avatar] = f[7] else {
                    return Err(MultiWalletError::InvalidInput);
                };
                if !is_valid_wallet_name(name) || *avatar > 15 {
                    return Err(MultiWalletError::InvalidInput);
                }
                let replacement =
                    selection::rewrite_presentation(&action, &mut document, name, *avatar)?;
                let write = document.prepare_write(&root)?;
                let bytes = Zeroizing::new(write.bytes().to_vec());
                let original_counter = stored_counter.clone();
                let counter = match &original_counter {
                    Some(counter) => counter.clone(),
                    None => Zeroizing::new(
                        AttemptBudget::restore(
                            &root,
                            None,
                            document.occupied() != 0,
                            clock(f[5])?,
                        )?
                        .seal(&root)?,
                    ),
                };
                let handle = token()?;
                publish_prepared(
                    epoch,
                    handle,
                    Prepared {
                        remaining_delay_ms: 0,
                        cleared_failures: 0,
                        original_document: stored_document,
                        original_counter,
                        counter_written: false,
                        document: bytes,
                        counter,
                        publication: Publication::Changed(
                            action,
                            replacement,
                            Proof {
                                draft: None,
                                pending: Some(write),
                                committed: None,
                            },
                        ),
                        receipt: None,
                        session_fence: None,
                        retired_log_wallet: None,
                    },
                )
            })();
            if result.is_err() {
                clear_claim(epoch);
            }
            result
        }
        8 => {
            if !f[1].is_empty()
                || !f[2].is_empty()
                || f.iter()
                    .enumerate()
                    .any(|(i, field)| ![0, 5].contains(&i) && !field.is_empty())
            {
                return Err(MultiWalletError::InvalidInput);
            }
            // A malformed root record is invalid caller input, not a storage
            // read failure; keep it distinct from I/O STORAGE refusals.
            let root = RootRecord::from_protected_record(f[0])
                .map_err(|_| MultiWalletError::InvalidInput)?;
            let _exclusive = storage_writer_exclusion()?;
            let outcome = crate::storage::with_wallet(
                |files| -> std::io::Result<Result<Vec<u8>, MultiWalletError>> {
                    let uncertain = files.is_uncertain();
                    let document = match files.document() {
                        Ok(value) => value,
                        Err(error) => {
                            if !uncertain
                                && crate::storage::files::Directory::structural_error(&error)
                            {
                                return Ok(Ok(response(CORRUPT, 0, &EMPTY_TOKEN, &[], &[], &[])));
                            }
                            return Ok(Err(MultiWalletError::InvalidDocument));
                        }
                    };
                    // Without a custody document there is nothing to authenticate;
                    // do not discard a counter or clear the uncertainty latch.
                    let Some(document) = document else {
                        return Ok(Ok(response(OK, 0, &EMPTY_TOKEN, &[], &[], &[])));
                    };
                    let occupied = match VaultDocument::open(&root, &document[..]) {
                        Ok(document) => document.occupied() != 0,
                        Err(
                            MultiWalletError::InvalidDocument
                            | MultiWalletError::UnsupportedFormat
                            | MultiWalletError::AuthenticationFailed
                            | MultiWalletError::InvalidRoot,
                        ) => {
                            return Ok(Ok(response(CORRUPT, 0, &EMPTY_TOKEN, &[], &[], &[])));
                        }
                        Err(error) => return Ok(Err(error)),
                    };
                    let stored_counter = match files.counter_or_lost() {
                        Ok(value) => value,
                        Err(_) => return Ok(Err(MultiWalletError::InvalidDocument)),
                    };
                    if let Some(counter) = stored_counter.as_ref()
                        && !counter.is_empty()
                    {
                        let now = match clock(f[5]) {
                            Ok(now) => now,
                            Err(error) => return Ok(Err(error)),
                        };
                        if AttemptBudget::restore(&root, Some(&counter[..]), occupied, now).is_err()
                            && files.discard_counter().is_err()
                        {
                            return Ok(Err(MultiWalletError::InvalidDocument));
                        }
                    }
                    files.reconcile_authenticated();
                    Ok(Ok(response(OK, 0, &EMPTY_TOKEN, &[], &[], &[])))
                },
            );
            match outcome {
                Ok(Ok(reply)) => Ok(reply),
                Ok(Err(error)) => Err(error),
                Err(_) => Err(MultiWalletError::InvalidDocument),
            }
        }
        _ => Err(MultiWalletError::InvalidInput),
    }
}

/// Native-only bounded binary request, never a MethodChannel or JSON command.
/// Free the returned allocation exactly once with vault_mobile_free.
/// # Safety
/// `input` is readable and unchanged for `len <= 4096` bytes until return.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_wallet_call(
    command: u32,
    input: *const u8,
    len: usize,
) -> VaultNativeFinishResult {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || !(32..=MAX_PACKET).contains(&len) {
            return Err(MultiWalletError::InvalidInput);
        }
        // SAFETY: The caller promises this bounded request remains valid and immutable.
        let input = unsafe { std::slice::from_raw_parts(input, len) };
        execute(command, fields(input)?)
    }));
    let result = match result {
        Ok(result) => result,
        Err(_) => {
            invalidate_pending();
            let _ = selection::lock();
            Err(MultiWalletError::InvalidDocument)
        }
    };
    VaultNativeFinishResult {
        status: VaultNativeStatus::Ok,
        response: into_buffer(result.unwrap_or_else(refused)),
    }
}

#[cfg(test)]
mod tests;
