//! Direct native-only multi-wallet commit protocol. No JSON/Flutter dispatch can reach it.
//! Inputs are eight length-prefixed binary fields; credentials/root/material never become strings.

use super::*;
use std::sync::atomic::{AtomicUsize, Ordering};
use vault_store::multi_wallet::{
    AttemptBudget, AttemptKind, AttemptReservation, Clock, CommittedDocument, MultiWalletError,
    Passcode, PasscodeChange, PendingWrite, PreparedAddition, RootRecord, SelectedWallet,
    SetupOrigin, UnlockedWallet, VAULT_NAME_ADJECTIVES, VAULT_NAME_ARCHETYPES, VaultDocument,
    WalletPlaintext, is_setup_month, is_valid_wallet_name,
};
use viewing_api::wallet_selection::{self as selection, SwitchTicket, WalletAction};

#[cfg(test)]
thread_local! {
    /// Runs once on this thread between a selected read's last currentness check and
    /// the reveal grant it leaves.
    static AFTER_SELECTED_PAYLOAD: std::cell::Cell<Option<fn()>> =
        const { std::cell::Cell::new(None) };
}

const MAX_PACKET: usize = 4096;
const OK: u32 = 0;
const MISMATCH: u32 = 1;
const DUPLICATE: u32 = 2;
const FULL: u32 = 3;
const DELAYED: u32 = 4;
const STORAGE: u32 = 5;
const STALE: u32 = 6;
const PENDING: u32 = 7;
const INVALID: u32 = 8;
const EMPTY_TOKEN: [u8; 32] = [0; 32];
const VAULT_AVATAR_COUNT: usize = 15;

static GATE: OnceLock<Mutex<Gate>> = OnceLock::new();
static WORKERS: AtomicUsize = AtomicUsize::new(0);

// Moving an admission out of the gate must leave no inline token bytes behind.
// The allocation stays with the claim through retries and is wiped at final drop.
type GateToken = Box<VaultNativeToken>;

#[derive(Default)]
struct Gate {
    epoch: u64,
    busy: bool,
    entry: Option<(GateToken, Entry)>,
    entry_deadline: Option<Instant>,
    change: Option<(GateToken, Authorization)>,
    addition: Option<(GateToken, AdditionAuthorization)>,
    read: Option<(Zeroizing<[u8; 32]>, ReadAuthorization)>,
}
enum Entry {
    Reserved(Reserved),
    Prepared(Prepared),
    Cancelling(SwitchTicket),
}
struct Authorization {
    action: WalletAction,
    change: PasscodeChange,
    deadline: Instant,
}
struct AdditionAuthorization {
    ticket: selection::SetupTicket,
    prepared: PreparedAddition,
    document: Vec<u8>,
    counter: Vec<u8>,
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
    snapshot: Vec<u8>,
    budget: AttemptBudget,
    reservation: AttemptReservation,
    operation: Operation,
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
    original_document: Vec<u8>,
    document: Vec<u8>,
    counter: Vec<u8>,
    publication: Publication,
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

/// A successful unlock or PIN check carries one byte of wrong entries when there are enough to report.
fn cleared_extra(cleared_failures: u8) -> Vec<u8> {
    if cleared_failures == 0 {
        Vec::new()
    } else {
        vec![cleared_failures]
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

fn reserve(f: [&[u8]; 8]) -> Result<Vec<u8>, MultiWalletError> {
    // Read purposes: 1 ordinary signing, 2 shared spend, 3 signing round, 4 recovery
    // phrase, 6 account QR with post-quantum keys. Purpose 5 is not accepted.
    // Each one-use grant is bound to its intent.
    let read_intent = if f[7] == [7] {
        let intent: [u8; 33] = f[4]
            .try_into()
            .map_err(|_| MultiWalletError::InvalidInput)?;
        if !matches!(intent[0], 1 | 2 | 3 | 4 | 6) || intent[1..] == EMPTY_TOKEN {
            return Err(MultiWalletError::InvalidInput);
        }
        Some(intent)
    } else {
        None
    };
    let root = RootRecord::from_protected_record(f[0])?;
    let document = VaultDocument::open(&root, f[1])?;
    let now = clock(f[5])?;
    let mut budget = AttemptBudget::restore(
        &root,
        (!f[2].is_empty()).then_some(f[2]),
        document.occupied() != 0,
        now,
    )?;
    if f[2].is_empty() && document.occupied() != 0 {
        // Persist loss recovery before showing the delay. Recreating this checkpoint on
        // every retry would restart the maximum wait forever, even without a reboot.
        return Ok(response(
            DELAYED,
            vault_store::multi_wallet::FAILURE_DECAY_MS,
            &EMPTY_TOKEN,
            &budget.seal(&root)?,
            &[],
            &[],
        ));
    }
    let kind = match f[7] {
        [1] => AttemptKind::Unlock,
        [6] | [6, 1] | [4] => AttemptKind::Duplicate,
        [3] => AttemptKind::Change,
        [5] => AttemptKind::Delete,
        [7] | [8] | [9] => AttemptKind::Reauthorize,
        _ => return Err(MultiWalletError::InvalidInput),
    };
    let mut gate = gate()?;
    if gate.busy
        || gate.entry.is_some()
        || gate.addition.is_some()
        || gate.read.is_some()
        || workers_pending()
    {
        return Err(MultiWalletError::AttemptInProgress);
    }
    let reservation = match budget.begin(kind, now, &root) {
        Ok(reservation) => reservation,
        Err(MultiWalletError::Delayed(remaining)) => {
            // restore/begin may have rebased this wait after reboot or clock rollback.
            // Native must durably publish the new clock before reporting the delay;
            // otherwise every retry restores the old boot and restarts the wait.
            return Ok(response(
                DELAYED,
                remaining,
                &EMPTY_TOKEN,
                &budget.seal(&root)?,
                &[],
                &[],
            ));
        }
        Err(error) => return Err(error),
    };
    let operation = match f[7] {
        [1] => {
            Operation::Open(selection::begin_setup().map_err(|_| MultiWalletError::StaleSelection)?)
        }
        [6] | [6, 1] => {
            let ticket = if document.occupied() == 0 {
                selection::begin_setup()
            } else {
                selection::take_addition_setup()
            }
            .map_err(|_| MultiWalletError::StaleSelection)?;
            let lifetime = if f[7] == [6, 1] {
                AdditionLifetime::RecoveryOwner
            } else {
                AdditionLifetime::Immediate
            };
            Operation::Add(ticket, lifetime)
        }
        [3] => {
            let action = selection::begin_action().map_err(|_| MultiWalletError::StaleSelection)?;
            if !selection::document_is_current(&action, &document) {
                return Err(MultiWalletError::StaleSelection);
            }
            Operation::BeginChange(action)
        }
        [4] => {
            let (handle, auth) = gate
                .change
                .as_ref()
                .ok_or(MultiWalletError::StaleSelection)?;
            if f[6] != handle.bytes || !selection::document_is_current(&auth.action, &document) {
                return Err(MultiWalletError::StaleSelection);
            }
            let (_, auth) = gate.change.take().ok_or(MultiWalletError::StaleSelection)?;
            Operation::Change(auth)
        }
        [5] => {
            let action = selection::begin_action().map_err(|_| MultiWalletError::StaleSelection)?;
            if !selection::document_is_current(&action, &document) {
                return Err(MultiWalletError::StaleSelection);
            }
            Operation::Remove(action)
        }
        [7] => {
            let action = selection::begin_read_authorization(f[6])?;
            if !selection::document_is_current(&action, &document) {
                return Err(MultiWalletError::StaleSelection);
            }
            Operation::Reauthorize(ReadAuthorization {
                action,
                intent: read_intent.ok_or(MultiWalletError::InvalidInput)?,
                deadline: Instant::now() + SESSION_TIMEOUT,
            })
        }
        [8] => {
            let action = selection::begin_read_authorization(f[6])?;
            if !selection::document_is_current(&action, &document) {
                return Err(MultiWalletError::StaleSelection);
            }
            let export = crate::export_api::capture_account_authorization(f[4])
                .map_err(|_| MultiWalletError::StaleSelection)?;
            if !selection::action_is_current(&action) {
                return Err(MultiWalletError::StaleSelection);
            }
            Operation::VerifyAccountReveal(action, export)
        }
        [9] => {
            let action = selection::begin_read_authorization(f[6])?;
            if !selection::document_is_current(&action, &document) {
                return Err(MultiWalletError::StaleSelection);
            }
            let authorization = crate::network_api::capture_switch_authorization(f[4])
                .map_err(|_| MultiWalletError::StaleSelection)?;
            if !selection::action_is_current(&action) {
                return Err(MultiWalletError::StaleSelection);
            }
            Operation::VerifyNetworkSwitch(action, authorization)
        }
        _ => return Err(MultiWalletError::InvalidDocument),
    };
    let handle = token()?;
    let result = response(OK, 0, &handle.bytes, reservation.checkpoint(), &[], &[]);
    gate.entry_deadline = Some(match &operation {
        Operation::Change(auth) => auth.deadline,
        Operation::Reauthorize(auth) => auth.deadline,
        Operation::VerifyAccountReveal(_, export) => export.deadline(),
        Operation::VerifyNetworkSwitch(_, authorization) => authorization.deadline(),
        _ => Instant::now() + SESSION_TIMEOUT,
    });
    gate.entry = Some((
        handle,
        Entry::Reserved(Reserved {
            snapshot: f[1].to_vec(),
            budget,
            reservation,
            operation,
        }),
    ));
    Ok(result)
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
        let unpublished = match &entry {
            Entry::Prepared(prepared)
                if matches!(
                    &prepared.publication,
                    Publication::Changed(..) | Publication::Removal(_)
                ) =>
            {
                Some(prepared.original_document.clone())
            }
            _ => None,
        };
        retire_claim(epoch, token, entry, unpublished.as_deref())?;
        return Err(MultiWalletError::StaleSelection);
    }
    if matches!(entry, Entry::Cancelling(_)) {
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

// Retire every detached transition, including wrong-command and failed publication
// paths. A pending ticket contains no wallet entropy and stays exact-token owned.
fn retire_claim(
    epoch: u64,
    handle: GateToken,
    entry: Entry,
    unchanged_document: Option<&[u8]>,
) -> Result<bool, MultiWalletError> {
    if matches!(
        &entry,
        Entry::Prepared(Prepared {
            publication: Publication::Changed(..) | Publication::Removal(_),
            ..
        })
    ) {
        if let Entry::Prepared(prepared) = &entry
            && unchanged_document.is_some_and(|document| {
                !document.is_empty() && document == prepared.original_document
            })
        {
            // Native attests exact current readback under the same single-writer
            // and action-owner fence used for publication. A counter settlement
            // is not refunded. Rust binds the evidence to this exact candidate.
            drop(entry);
            clear_claim(epoch);
            return Ok(false);
        }
        // Rust cannot distinguish pre-write cancellation from a durable native
        // write whose ACK has not arrived. Invalidate the former selected key,
        // and require authenticated storage reconciliation instead of claiming
        // that no mutation happened.
        drop(entry);
        let _ = selection::lock();
        return Err(MultiWalletError::InvalidDocument);
    }
    let ticket = match entry {
        Entry::Cancelling(ticket) => Some(ticket),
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
                gate.entry = Some((handle, Entry::Cancelling(ticket)));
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
    Ok(false)
}

// Native owns the wall-clock deadline timer. Every ABI entry additionally expires
// forgotten authorizations and staged secret owners before admitting another call.
fn expire_pending(now: Instant) -> Result<(), MultiWalletError> {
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
        if !gate.busy
            && (gate.entry_deadline.is_some_and(|deadline| deadline <= now)
                || matches!(gate.entry.as_ref(), Some((_, Entry::Cancelling(_)))))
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
    if let Some((_worker, epoch, handle, entry)) = expired {
        if matches!(
            &entry,
            Entry::Prepared(Prepared {
                publication: Publication::Changed(..)
                    | Publication::Removal(_)
                    | Publication::RemovalDraining(_),
                ..
            })
        ) {
            drop(entry);
            let _ = selection::lock();
        } else {
            retire_claim(epoch, handle, entry, None)?;
        }
    }
    Ok(())
}

fn probe(f: [&[u8]; 8]) -> Result<Vec<u8>, MultiWalletError> {
    let (_worker, epoch, handle, entry) = claim(f[6])?;
    let Entry::Reserved(mut reserved) = entry else {
        if retire_claim(epoch, handle, entry, None)? {
            return pending_reply(f[6]);
        }
        return Err(MultiWalletError::InvalidAttempt);
    };
    let result = (|| {
        if reserved.snapshot != f[1] {
            return Err(MultiWalletError::StaleSelection);
        }
        let root = RootRecord::from_protected_record(f[0])?;
        let (mut document, committed) = VaultDocument::open_committed(&root, f[1])?;
        let mut attempt = reserved
            .budget
            .acknowledge_reserved(reserved.reservation, f[2])?;
        let pin = Passcode::from_bytes(f[3])?;
        let publication = match reserved.operation {
            Operation::Open(ticket) => match document.unlock(&pin, &mut attempt) {
                Ok(opened) => Publication::Open(
                    ticket,
                    opened,
                    Proof {
                        draft: None,
                        pending: None,
                        committed: Some(committed),
                    },
                ),
                Err(error) => Publication::Failure(error, None),
            },
            Operation::Add(ticket, lifetime) => match document.prepare_add(&pin, &mut attempt) {
                Ok(prepared) if selection::setup_is_current(&ticket) => {
                    Publication::AdditionAuthorization(ticket, prepared, lifetime)
                }
                Ok(_) => Publication::Failure(MultiWalletError::StaleSelection, None),
                Err(MultiWalletError::DuplicatePasscode) if document.occupied() != 0 => {
                    Publication::AdditionRetry(MultiWalletError::DuplicatePasscode, ticket)
                }
                Err(error) => Publication::Failure(error, None),
            },
            Operation::BeginChange(action) => {
                match document.begin_passcode_change(action.selection(), &pin, &mut attempt) {
                    Ok(change) => Publication::ChangeAuthorization(Authorization {
                        action,
                        change,
                        deadline: Instant::now() + SESSION_TIMEOUT,
                    }),
                    Err(error) => Publication::Failure(error, None),
                }
            }
            Operation::Change(mut auth) => match selection::finish_passcode_change(
                &auth.action,
                &mut document,
                &mut auth.change,
                &pin,
                &mut attempt,
            ) {
                Ok(replacement) => Publication::Changed(
                    auth.action,
                    replacement,
                    Proof {
                        draft: None,
                        pending: Some(document.prepare_write(&root)?),
                        committed: None,
                    },
                ),
                Err(error) => Publication::Failure(error, Some(auth)),
            },
            Operation::Remove(action) => {
                match selection::prepare_remove(action, &mut document, &root, &pin, &mut attempt) {
                    Ok(removal) => Publication::Removal(removal),
                    Err(error) => Publication::Failure(error, None),
                }
            }
            Operation::Reauthorize(auth) => {
                match document.verify_selected_passcode(auth.action.selection(), &pin, &mut attempt)
                {
                    Ok(()) if selection::document_is_current(&auth.action, &document) => {
                        Publication::ReadAuthorization(auth)
                    }
                    Ok(()) => Publication::Failure(MultiWalletError::StaleSelection, None),
                    Err(error) => Publication::Failure(error, None),
                }
            }
            Operation::VerifyAccountReveal(action, export) => {
                match document.verify_selected_passcode(action.selection(), &pin, &mut attempt) {
                    Ok(()) if selection::document_is_current(&action, &document) => {
                        Publication::AccountRevealVerified(action, export)
                    }
                    Ok(()) => Publication::Failure(MultiWalletError::StaleSelection, None),
                    Err(error) => Publication::Failure(error, None),
                }
            }
            Operation::VerifyNetworkSwitch(action, authorization) => {
                match document.verify_selected_passcode(action.selection(), &pin, &mut attempt) {
                    Ok(()) if selection::document_is_current(&action, &document) => {
                        Publication::NetworkSwitchVerified(action, authorization)
                    }
                    Ok(()) => Publication::Failure(MultiWalletError::StaleSelection, None),
                    Err(error) => Publication::Failure(error, None),
                }
            }
        };
        let cleared_failures = match reserved.budget.complete(attempt, clock(f[5])?) {
            Ok(cleared) => reported_failures(cleared),
            Err(MultiWalletError::InvalidAttempt) => {
                reserved.budget.abandon()?;
                0
            }
            Err(error) => return Err(error),
        };
        let counter = reserved.budget.seal(&root)?;
        let original_document = reserved.snapshot.clone();
        let staged = match &publication {
            Publication::Open(
                _,
                _,
                Proof {
                    pending: Some(write),
                    ..
                },
            )
            | Publication::Changed(
                _,
                _,
                Proof {
                    pending: Some(write),
                    ..
                },
            ) => write.bytes().to_vec(),
            Publication::Removal(removal) => removal.bytes().to_vec(),
            _ => reserved.snapshot,
        };
        let remaining_delay_ms = reserved.budget.remaining_delay_ms();
        publish_prepared(
            epoch,
            handle,
            Prepared {
                remaining_delay_ms,
                cleared_failures,
                original_document,
                document: staged,
                counter,
                publication,
            },
        )
    })();
    if result.is_err() {
        clear_claim(epoch);
    }
    result
}

fn acknowledge(f: [&[u8]; 8]) -> Result<Vec<u8>, MultiWalletError> {
    let (_worker, epoch, handle, entry) = claim(f[6])?;
    let Entry::Prepared(mut prepared) = entry else {
        if retire_claim(epoch, handle, entry, None)? {
            return pending_reply(f[6]);
        }
        return Err(MultiWalletError::InvalidAttempt);
    };
    let cleared_failures = prepared.cleared_failures;
    let must_lock_on_failure = matches!(
        &prepared.publication,
        Publication::Changed(..) | Publication::Removal(_) | Publication::RemovalDraining(_)
    );
    if prepared.counter != f[2] || prepared.document != f[1] {
        if must_lock_on_failure {
            drop(prepared);
            let _ = selection::lock();
        } else {
            retire_claim(epoch, handle, Entry::Prepared(prepared), None)?;
        }
        return Err(MultiWalletError::InvalidDocument);
    }
    let result = (|| {
        if let Publication::Opening(ticket, _, _) = &prepared.publication {
            let status = selection::poll_switch(ticket);
            if status == VaultNativeStatus::Pending {
                publish(epoch, handle, Entry::Prepared(prepared))?;
                return pending_reply(f[6]);
            }
            if status != VaultNativeStatus::Ok {
                retire_claim(epoch, handle, Entry::Prepared(prepared), None)?;
                return Err(MultiWalletError::StaleSelection);
            }
        }
        let status = match prepared.publication {
            Publication::Open(ticket, opened, proof) => {
                let committed = proof.acknowledge(f[1])?;
                let ticket = selection::commit_setup_switch(ticket)
                    .map_err(|_| MultiWalletError::StaleSelection)?;
                let status = selection::poll_switch(&ticket);
                if status == VaultNativeStatus::Pending {
                    prepared.publication = Publication::Opening(ticket, opened, committed);
                    publish(epoch, handle, Entry::Prepared(prepared))?;
                    return pending_reply(f[6]);
                }
                if status != VaultNativeStatus::Ok {
                    let _ = selection::cancel_switch(&ticket);
                    return Err(MultiWalletError::StaleSelection);
                }
                let status = selection::commit_switch(ticket, opened, &committed);
                if status != VaultNativeStatus::Ok {
                    let _ = selection::lock();
                }
                status
            }
            Publication::Opening(ticket, opened, committed) => {
                let status = selection::commit_switch(ticket, opened, &committed);
                if status != VaultNativeStatus::Ok {
                    let _ = selection::lock();
                }
                status
            }
            Publication::Changed(action, selected, proof) => {
                selection::commit_passcode_change(action, selected, &proof.acknowledge(f[1])?)
            }
            Publication::AdditionAuthorization(ticket, addition, lifetime) => {
                if !selection::setup_is_current(&ticket) {
                    return Err(MultiWalletError::StaleSelection);
                }
                let token = token()?;
                let mut gate = gate()?;
                if gate.epoch != epoch || !gate.busy {
                    return Err(MultiWalletError::StaleSelection);
                }
                let reply = response(
                    OK,
                    0,
                    &token.bytes,
                    &[],
                    &[],
                    &cleared_extra(cleared_failures),
                );
                gate.addition = Some((
                    token,
                    AdditionAuthorization {
                        ticket,
                        prepared: addition,
                        document: prepared.document,
                        counter: prepared.counter,
                        deadline: match lifetime {
                            AdditionLifetime::Immediate => Some(Instant::now() + SESSION_TIMEOUT),
                            AdditionLifetime::RecoveryOwner => None,
                        },
                    },
                ));
                gate.busy = false;
                gate.entry_deadline = None;
                return Ok(reply);
            }
            Publication::AdditionRetry(error, ticket) => {
                selection::return_addition_setup(ticket)
                    .map_err(|_| MultiWalletError::StaleSelection)?;
                clear_claim(epoch);
                let (code, wait) = outcome(&error);
                return Ok(response(
                    code,
                    wait.max(prepared.remaining_delay_ms),
                    &EMPTY_TOKEN,
                    &[],
                    &[],
                    &[],
                ));
            }
            Publication::ChangeAuthorization(auth) => {
                if auth.deadline <= Instant::now() || !selection::action_is_current(&auth.action) {
                    return Err(MultiWalletError::StaleSelection);
                }
                let token = token()?;
                let mut gate = gate()?;
                if gate.epoch != epoch || !gate.busy {
                    return Err(MultiWalletError::StaleSelection);
                }
                let reply = response(
                    OK,
                    0,
                    &token.bytes,
                    &[],
                    &[],
                    &cleared_extra(cleared_failures),
                );
                gate.change = Some((token, auth));
                gate.busy = false;
                gate.entry_deadline = None;
                return Ok(reply);
            }
            Publication::ReadAuthorization(auth) => {
                if auth.deadline <= Instant::now() || !selection::action_is_current(&auth.action) {
                    return Err(MultiWalletError::StaleSelection);
                }
                let mut token = Zeroizing::new(EMPTY_TOKEN);
                fill_token(&mut token)?;
                let mut gate = gate()?;
                if gate.epoch != epoch || !gate.busy || auth.deadline <= Instant::now() {
                    return Err(MultiWalletError::StaleSelection);
                }
                let reply = response(OK, 0, &token, &[], &[], &cleared_extra(cleared_failures));
                gate.read = Some((token, auth));
                gate.busy = false;
                gate.entry_deadline = None;
                return Ok(reply);
            }
            Publication::AccountRevealVerified(action, export) => {
                if !selection::action_is_current(&action) {
                    return Err(MultiWalletError::StaleSelection);
                }
                // Serialize publication with exact wallet-attempt invalidation,
                // as with a read grant, without creating any read authority.
                let gate = gate()?;
                if gate.epoch != epoch || !gate.busy {
                    return Err(MultiWalletError::StaleSelection);
                }
                crate::export_api::authorize_account(export)
                    .map_err(|_| MultiWalletError::StaleSelection)?;
                drop(gate);
                VaultNativeStatus::Ok
            }
            Publication::NetworkSwitchVerified(action, authorization) => {
                if !selection::action_is_current(&action) {
                    return Err(MultiWalletError::StaleSelection);
                }
                let gate = gate()?;
                if gate.epoch != epoch || !gate.busy {
                    return Err(MultiWalletError::StaleSelection);
                }
                crate::network_api::authorize_switch(authorization)
                    .map_err(|_| MultiWalletError::StaleSelection)?;
                drop(gate);
                VaultNativeStatus::Ok
            }
            Publication::Failure(error, retry) => {
                if error == MultiWalletError::Full {
                    crate::vault_api::reset_draft();
                }
                let (code, wait) = outcome(&error);
                let delay = wait.max(prepared.remaining_delay_ms);
                let reply = if let Some(auth) = retry
                    && selection::action_is_current(&auth.action)
                {
                    let token = token()?;
                    let mut gate = gate()?;
                    if gate.epoch != epoch || !gate.busy {
                        return Err(MultiWalletError::StaleSelection);
                    }
                    let reply = response(code, delay, &token.bytes, &[], &[], &[]);
                    gate.change = Some((token, auth));
                    reply
                } else {
                    response(code, delay, &EMPTY_TOKEN, &[], &[], &[])
                };
                clear_claim(epoch);
                return Ok(reply);
            }
            Publication::Removal(removal) => {
                let mut removal = removal.acknowledge(f[1])?;
                let status = selection::commit_remove(&mut removal);
                if status == VaultNativeStatus::Pending {
                    prepared.publication = Publication::RemovalDraining(removal);
                    publish(epoch, handle, Entry::Prepared(prepared))?;
                    return pending_reply(f[6]);
                }
                status
            }
            Publication::RemovalDraining(mut removal) => {
                let status = selection::commit_remove(&mut removal);
                if status == VaultNativeStatus::Pending {
                    prepared.publication = Publication::RemovalDraining(removal);
                    publish(epoch, handle, Entry::Prepared(prepared))?;
                    return pending_reply(f[6]);
                }
                status
            }
        };
        if status != VaultNativeStatus::Ok {
            return Err(MultiWalletError::StaleSelection);
        }
        clear_claim(epoch);
        Ok(response(
            OK,
            0,
            &EMPTY_TOKEN,
            &[],
            &[],
            &cleared_extra(cleared_failures),
        ))
    })();
    if result.is_err() {
        if must_lock_on_failure {
            let _ = selection::lock();
        }
        clear_claim(epoch);
    }
    result
}

fn finish_addition(
    f: [&[u8]; 8],
    draft: Option<Box<VaultNativeToken>>,
) -> Result<Vec<u8>, MultiWalletError> {
    let _worker = Worker::begin();
    let (epoch, handle, mut auth) = {
        let mut gate = gate()?;
        if gate.busy || gate.entry.is_some() {
            return Err(MultiWalletError::AttemptInProgress);
        }
        if !gate
            .addition
            .as_ref()
            .is_some_and(|(token, _)| f[6] == token.bytes)
        {
            return Err(MultiWalletError::StaleSelection);
        }
        let (handle, auth) = gate
            .addition
            .take()
            .ok_or(MultiWalletError::StaleSelection)?;
        gate.busy = true;
        gate.entry_deadline = Some(
            auth.deadline
                .unwrap_or_else(|| Instant::now() + SESSION_TIMEOUT),
        );
        (gate.epoch, handle, auth)
    };
    let result = (|| {
        if auth.deadline.is_some_and(|deadline| deadline <= Instant::now())
            || (auth.deadline.is_none() && draft.is_none())
            || auth.document != f[1]
            // An exact active addition already owns its authenticated, durably
            // settled checkpoint. Losing auxiliary bytes does not revoke that
            // authorization or grant another probe. A different present checkpoint
            // still indicates a conflicting write and must fail closed.
            || (!f[2].is_empty() && auth.counter != f[2])
            || !selection::setup_is_current(&auth.ticket)
        {
            return Err(MultiWalletError::StaleSelection);
        }
        let root = RootRecord::from_protected_record(f[0])?;
        let mut document = VaultDocument::open(&root, f[1])?;
        let material =
            vault_store::native_vault::VerifiedVaultCustody::from_protected_payload(f[4])
                .map_err(|_| MultiWalletError::InvalidDocument)?
                .derive_network_material(NetworkId::Mainnet);
        let (name, avatar) = random_vault_presentation()?;
        let mut plaintext = WalletPlaintext::from_material(material, &name, avatar)?;
        if !f[7].is_empty() {
            let (origin, month) = setup_metadata(f[7])?;
            plaintext.set_setup(origin, Some(month))?;
        }
        if let Some(token) = &draft {
            crate::vault_api::wallet_storage_is_current(token)
                .map_err(|_| MultiWalletError::StaleSelection)?;
        }
        let opened = document.finish_add(&mut auth.prepared, plaintext)?;
        let ticket = auth.ticket;
        let write = document.prepare_write(&root)?;
        let bytes = write.bytes().to_vec();
        publish_prepared(
            epoch,
            handle,
            Prepared {
                remaining_delay_ms: 0,
                cleared_failures: 0,
                original_document: f[1].to_vec(),
                document: bytes,
                counter: auth.counter,
                publication: Publication::Open(
                    ticket,
                    opened,
                    Proof {
                        draft,
                        pending: Some(write),
                        committed: None,
                    },
                ),
            },
        )
    })();
    if result.is_err() {
        clear_claim(epoch);
    }
    result
}

fn cancel(handle: &[u8], unchanged_document: &[u8]) -> Result<Vec<u8>, MultiWalletError> {
    if handle.len() != 32 || handle == EMPTY_TOKEN {
        return Err(MultiWalletError::InvalidAttempt);
    }
    // A read that already returned its record may still allow one reveal. Its
    // release withdraws that first, even while other work keeps the gate busy.
    crate::pq_transparent_api::withdraw_reveal_grant_for(handle);
    let entry = {
        let worker;
        let mut gate = gate()?;
        if gate.busy || workers_pending() {
            return Err(MultiWalletError::AttemptInProgress);
        }
        if gate
            .change
            .as_ref()
            .is_some_and(|(token, _)| handle == token.bytes)
        {
            gate.change = None;
        }
        if gate
            .read
            .as_ref()
            .is_some_and(|(token, _)| handle == token.as_slice())
        {
            gate.read = None;
        }
        if gate
            .addition
            .as_ref()
            .is_some_and(|(token, _)| handle == token.bytes)
        {
            gate.addition = None;
        }
        if gate
            .entry
            .as_ref()
            .is_some_and(|(token, _)| handle == token.bytes)
        {
            worker = Worker::begin();
            let (token, entry) = gate.entry.take().ok_or(MultiWalletError::InvalidAttempt)?;
            gate.busy = true;
            Some((worker, gate.epoch, token, entry))
        } else {
            None
        }
    };
    if let Some((_worker, epoch, claimed, entry)) = entry
        && retire_claim(
            epoch,
            claimed,
            entry,
            (!unchanged_document.is_empty()).then_some(unchanged_document),
        )?
    {
        return pending_reply(handle);
    }
    Ok(response(OK, 0, &EMPTY_TOKEN, &[], &[], &[]))
}

fn addition_entry(command: u32, f: [&[u8]; 8]) -> Result<Vec<u8>, MultiWalletError> {
    if f.iter().any(|field| !field.is_empty()) {
        return Err(MultiWalletError::InvalidInput);
    }
    let (epoch, _worker) = {
        let mut gate = gate()?;
        if gate.busy
            || gate.entry.is_some()
            || gate.change.is_some()
            || gate.addition.is_some()
            || gate.read.is_some()
        {
            return Err(MultiWalletError::StaleSelection);
        }
        let worker = Worker::begin();
        gate.busy = true;
        (gate.epoch, worker)
    };
    let result = if command == 17 {
        selection::begin_addition().map(|ready| (ready, Vec::new()))
    } else {
        selection::claim_addition().map(|epoch| (true, epoch.to_be_bytes().to_vec()))
    };
    clear_claim(epoch);
    match result {
        Ok((ready, attempt)) => Ok(response(
            if ready { OK } else { PENDING },
            0,
            &EMPTY_TOKEN,
            &[],
            &[],
            &attempt,
        )),
        Err(VaultNativeStatus::Internal) => Err(MultiWalletError::InvalidDocument),
        Err(_) => Err(MultiWalletError::StaleSelection),
    }
}

fn renew_addition(f: [&[u8]; 8]) -> Result<Vec<u8>, MultiWalletError> {
    let attempt = u64::from_be_bytes(
        f[6].try_into()
            .map_err(|_| MultiWalletError::InvalidInput)?,
    );
    if f.iter()
        .enumerate()
        .any(|(i, value)| ![1, 6].contains(&i) && !value.is_empty())
    {
        return Err(MultiWalletError::InvalidInput);
    }
    let (epoch, _worker) = {
        let mut gate = gate()?;
        if gate.busy
            || gate.entry.is_some()
            || gate.change.is_some()
            || gate.addition.is_some()
            || gate.read.is_some()
            || workers_pending()
        {
            return Err(MultiWalletError::AttemptInProgress);
        }
        gate.busy = true;
        (gate.epoch, Worker::begin())
    };
    let result = (|| {
        if crate::vault_api::has_draft(Instant::now()) {
            return Err(MultiWalletError::AttemptInProgress);
        }
        let capacity = match VaultDocument::capacity_reached_hint(f[1]) {
            Ok(full) => !full,
            Err(_) => {
                selection::renew_addition_setup(attempt, false)
                    .map_err(|_| MultiWalletError::StaleSelection)?;
                return Err(MultiWalletError::InvalidDocument);
            }
        };
        selection::renew_addition_setup(attempt, capacity).map_err(|status| match status {
            VaultNativeStatus::Pending => MultiWalletError::AttemptInProgress,
            _ => MultiWalletError::StaleSelection,
        })?;
        if !capacity {
            return Err(MultiWalletError::Full);
        }
        Ok(response(OK, 0, &EMPTY_TOKEN, &[], &[], &[]))
    })();
    clear_claim(epoch);
    result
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
    expire_pending(Instant::now())?;
    match command {
        17 | 18 => addition_entry(command, f),
        26 => renew_addition(f),
        25 => {
            if f[6].len() != 8
                || f[7].len() != 16
                || f.iter()
                    .enumerate()
                    .any(|(i, field)| ![6, 7].contains(&i) && !field.is_empty())
            {
                return Err(MultiWalletError::InvalidInput);
            }
            selection::activity_is_current(f[6], f[7])?;
            Ok(response(OK, 0, &EMPTY_TOKEN, &[], &[], &[]))
        }
        // Security log: 28 append and 29 read the standard vault's sealed file bytes;
        // 30 append and 31 read the extra-word vault's log held only in memory, and 32
        // returns the generation that the extra-word commands must present.
        32 => {
            if f[6].len() != 8
                || f.iter()
                    .enumerate()
                    .any(|(i, field)| i != 6 && !field.is_empty())
            {
                return Err(MultiWalletError::InvalidInput);
            }
            let binding = selection::hidden_activity_binding(f[6])?;
            Ok(response(OK, 0, &EMPTY_TOKEN, &[], &[], &binding))
        }
        28..=31 => {
            let hidden = command >= 30;
            let append = matches!(command, 28 | 30);
            let sealed_bytes = vault_store::multi_wallet::security_log_sealed_bytes();
            if f[6].len() != 8
                || f[7].len() != if hidden { 8 } else { 16 }
                || f[5].len() != if append { 6 } else { 4 }
                || (hidden && !f[4].is_empty())
                || (!f[4].is_empty() && f[4].len() != sealed_bytes)
                || f.iter()
                    .enumerate()
                    .any(|(i, field)| ![4, 5, 6, 7].contains(&i) && !field.is_empty())
            {
                return Err(MultiWalletError::InvalidInput);
            }
            let day = u32::from_be_bytes(
                f[5][usize::from(append)..usize::from(append) + 4]
                    .try_into()
                    .map_err(|_| MultiWalletError::InvalidInput)?,
            );
            let event = selection::ActivityEvent {
                kind: f[5][0],
                day,
                count: *f[5].last().ok_or(MultiWalletError::InvalidInput)?,
            };
            let value = match (hidden, append) {
                (false, true) => selection::activity_append(f[6], f[7], f[4], event)?,
                (false, false) => selection::activity_read(f[6], f[7], f[4], day)?,
                (true, true) => {
                    selection::hidden_activity_append(f[6], f[7], event)?;
                    Zeroizing::new(Vec::new())
                }
                (true, false) => selection::hidden_activity_read(f[6], f[7], day)?,
            };
            Ok(response(OK, 0, &EMPTY_TOKEN, &[], &[], &value))
        }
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
            let root = RootRecord::generate()?;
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
            let root = RootRecord::from_protected_record(f[0])?;
            let doc = VaultDocument::empty(&root)?.seal(&root)?;
            Ok(response(OK, 0, &EMPTY_TOKEN, &[], &doc, &[]))
        }
        2 => reserve(f),
        3 => probe(f),
        4 => acknowledge(f),
        5 => {
            let _worker = Worker::begin();
            let root = RootRecord::from_protected_record(f[0])?;
            let doc = VaultDocument::open(&root, f[1])?;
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
            let hint = VaultDocument::startup_hint(f[1])?;
            let occupied =
                u8::from(hint.screen() == vault_store::multi_wallet::StartupScreen::Passcode);
            Ok(response(OK, 0, &EMPTY_TOKEN, &[], &[], &[occupied]))
        }
        16 => {
            let full = u8::from(VaultDocument::capacity_reached_hint(f[1])?);
            Ok(response(OK, 0, &EMPTY_TOKEN, &[], &[], &[full]))
        }
        #[cfg(test)]
        9 => finish_addition(f, None),
        #[cfg(not(test))]
        9 => Err(MultiWalletError::InvalidInput),
        14 => {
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
            finish_addition(fields, Some(token))
        }
        10 => cancel(f[6], f[1]),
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
                let mut document = VaultDocument::open(&root, f[1])?;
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
                let bytes = write.bytes().to_vec();
                let counter = if f[2].is_empty() {
                    // The auxiliary checkpoint is not custody. Rebuild only the
                    // conservative maximum wait; never grant a fresh probe.
                    AttemptBudget::restore(&root, None, document.occupied() != 0, clock(f[5])?)?
                        .seal(&root)?
                } else {
                    f[2].to_vec()
                };
                let handle = token()?;
                publish_prepared(
                    epoch,
                    handle,
                    Prepared {
                        remaining_delay_ms: 0,
                        cleared_failures: 0,
                        original_document: f[1].to_vec(),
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
                    },
                )
            })();
            if result.is_err() {
                clear_claim(epoch);
            }
            result
        }
        8 => {
            let root = RootRecord::from_protected_record(f[0])?;
            let occupied = if f[1].is_empty() {
                false
            } else {
                VaultDocument::open(&root, f[1])?.occupied() != 0
            };
            if !f[2].is_empty() {
                // Validation never publishes the locally advanced budget. The actual
                // reserve still returns the checkpoint that native must durably store.
                AttemptBudget::restore(&root, Some(f[2]), occupied, clock(f[5])?)?;
            }
            Ok(response(OK, 0, &EMPTY_TOKEN, &[], &[], &[]))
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
mod tests {
    use super::*;
    mod account_name {
        include!("wallet_api_account_name_tests.rs");
    }
    #[test]
    fn display_identity_command_requires_current_selection_and_exact_fields() {
        let _serial = crate::global_c_abi_test_guard();
        let _ = selection::lock();
        let mut fields: [&[u8]; 8] = [&[]; 8];
        fields[6] = &[0; 8];
        assert_eq!(execute(27, fields), Err(MultiWalletError::InvalidInput));
        fields[7] = &[0; 8];
        assert_eq!(execute(27, fields), Err(MultiWalletError::StaleSelection));
        fields[0] = &[1];
        assert_eq!(execute(27, fields), Err(MultiWalletError::InvalidInput));
        fields[0] = &[];
        fields[6] = &[0; 7];
        assert_eq!(execute(27, fields), Err(MultiWalletError::InvalidInput));
    }
    #[derive(Default)]
    struct RetirementPause {
        armed: bool,
        reached: bool,
        released: bool,
    }
    static RETIREMENT_PAUSE: OnceLock<(Mutex<RetirementPause>, std::sync::Condvar)> =
        OnceLock::new();

    pub(super) fn pause_retired_admissions_drop() {
        let (state, wake) = RETIREMENT_PAUSE.get_or_init(Default::default);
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
        *state = RetirementPause::default();
    }
    struct Reply {
        code: u32,
        wait: u64,
        token: Vec<u8>,
        counter: Vec<u8>,
        doc: Vec<u8>,
        extra: Zeroizing<Vec<u8>>,
    }
    fn call(command: u32, f: [&[u8]; 8]) -> Reply {
        let mut input = Zeroizing::new(Vec::new());
        for field in f {
            input.extend_from_slice(&(field.len() as u32).to_be_bytes());
            input.extend_from_slice(field);
        }
        // SAFETY: This owned, immutable bounded input remains live until the C ABI returns.
        let result = unsafe { vault_wallet_call(command, input.as_ptr(), input.len()) };
        assert_eq!(result.status, VaultNativeStatus::Ok);
        // SAFETY: A successful ABI result owns this allocation until its paired free below.
        let bytes = Zeroizing::new(unsafe {
            std::slice::from_raw_parts(result.response.data, result.response.len).to_vec()
        });
        // SAFETY: This exact allocation came from the successful C ABI call and is freed once.
        unsafe { crate::vault_mobile_free(result.response) };
        let code = u32::from_be_bytes(bytes[..4].try_into().unwrap());
        let token = bytes[12..44].to_vec();
        let mut cursor = 44;
        let mut next = || {
            let n = u32::from_be_bytes(bytes[cursor..cursor + 4].try_into().unwrap()) as usize;
            cursor += 4;
            let value = bytes[cursor..cursor + n].to_vec();
            cursor += n;
            value
        };
        Reply {
            code,
            wait: u64::from_be_bytes(bytes[4..12].try_into().unwrap()),
            token,
            counter: next(),
            doc: next(),
            extra: Zeroizing::new(next()),
        }
    }
    fn clock() -> [u8; 24] {
        let mut b = [0; 24];
        b[..16].fill(1);
        b
    }
    fn material() -> Zeroizing<[u8; 80]> {
        let mut words = [0; 24];
        words[23] = 102;
        vault_store::native_vault::VaultDraft::restore_for_network(&words, NetworkId::Mainnet)
            .unwrap()
            .complete_restore()
            .unwrap()
            .protected_payload()
            .unwrap()
    }
    fn presentation_name_avatar(bytes: &[u8]) -> (String, u8) {
        assert_eq!(bytes.len(), 149);
        let name_len = usize::from(u16::from_be_bytes(bytes[..2].try_into().unwrap()));
        let name = std::str::from_utf8(&bytes[2..2 + name_len])
            .unwrap()
            .to_owned();
        (name, bytes[130])
    }
    fn assert_generated_presentation(bytes: &[u8]) -> (String, u8) {
        let (name, avatar) = presentation_name_avatar(bytes);
        let (adjective, archetype) = name.split_once(' ').unwrap();
        assert!(VAULT_NAME_ADJECTIVES.contains(&adjective));
        assert!(VAULT_NAME_ARCHETYPES.contains(&archetype));
        assert!((1..=VAULT_AVATAR_COUNT as u8).contains(&avatar));
        (name, avatar)
    }

    fn copied_native(result: VaultNativeFinishResult) -> Zeroizing<Vec<u8>> {
        assert_eq!(result.status, VaultNativeStatus::Ok);
        assert!(!result.response.data.is_null());
        // SAFETY: The Rust-owned result remains live until the paired free below.
        let bytes = Zeroizing::new(unsafe {
            std::slice::from_raw_parts(result.response.data, result.response.len).to_vec()
        });
        // SAFETY: This exact successful allocation is returned once.
        unsafe { crate::vault_mobile_free(result.response) };
        bytes
    }

    #[test]
    fn every_vizor_vault_persona_combination_is_unique_and_within_native_bounds() {
        let mut names = std::collections::BTreeSet::new();
        for adjective in 0..VAULT_NAME_ADJECTIVES.len() {
            for archetype in 0..VAULT_NAME_ARCHETYPES.len() {
                let name = vault_persona_name(adjective, archetype);
                assert!(name.is_ascii());
                // Every ASCII byte is one extended grapheme cluster.
                assert!(name.len() <= 20, "{name:?}");
                assert!(is_valid_wallet_name(&name));
                assert!(!name.chars().any(char::is_control));
                assert!(names.insert(name));
            }
        }
        assert_eq!(names.len(), 400);
    }

    #[test]
    fn addition_metadata_is_an_origin_and_a_month() {
        for bytes in [
            &[][..],
            &[2],
            b"\x022026-1",
            b"\x022026-11\x00",
            b"\x022026-11\x00\x00\x00\x00\x00",
            b"\x002026-11",
            b"\x032026-11",
            b"\x022026-13",
            b"\x020000-11",
        ] {
            assert!(setup_metadata(bytes).is_err());
        }
        let (origin, month) = setup_metadata(b"\x022026-11").unwrap();
        assert!(origin == SetupOrigin::Restored);
        assert_eq!(month, "2026-11");
    }

    #[test]
    fn created_draft_command_14_accepts_exact_8_byte_metadata() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        crate::vault_api::reset_draft();
        let root = call(0, [&[]; 8]).extra;
        let doc = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let created = crate::vault_custody_create();
        assert_eq!(created.status, VaultNativeStatus::Ok);
        let words = copied_native(crate::vault_custody_words(created.lease.clone()));
        assert_eq!(
            crate::vault_api::prepare_wallet_storage(&created.lease, false, &[]).err(),
            Some(VaultNativeStatus::BindingMismatch)
        );
        let mut quiz = copied_native(crate::vault_custody_quiz_begin(created.lease.clone()));
        for (index, word) in words.chunks_exact(2).enumerate() {
            assert_eq!(usize::from(quiz[2]), index);
            let generation = u64::from_be_bytes(quiz[4..12].try_into().unwrap());
            let option = quiz[12..]
                .chunks_exact(2)
                .position(|option| option == word)
                .unwrap();
            quiz = copied_native(crate::vault_custody_quiz_choose(
                created.lease.clone(),
                generation,
                option as u8,
            ));
        }
        assert_eq!(&quiz[..4], &[1, 4, 23, 3]);
        assert_eq!(
            crate::vault_api::prepare_wallet_storage(&created.lease, false, &[0; 6]).err(),
            Some(VaultNativeStatus::BindingMismatch)
        );

        let reserved = call(2, [&root, &doc, &[], &[], &[], &clock(), &[], &[6]]);
        assert_eq!(reserved.code, OK);
        let checked = call(
            3,
            [
                &root,
                &doc,
                &reserved.counter,
                b"012345",
                &[],
                &clock(),
                &reserved.token,
                &[],
            ],
        );
        assert_eq!(checked.code, PENDING);
        let authorized = call(
            4,
            [
                &[],
                &checked.doc,
                &checked.counter,
                &[],
                &[],
                &[],
                &checked.token,
                &[],
            ],
        );
        assert_eq!(authorized.code, OK);
        let metadata = b"\x012026-11";
        assert_eq!(metadata.len(), 8);
        let staged = call(
            14,
            [
                &root,
                &doc,
                &checked.counter,
                &[],
                &created.lease.bytes,
                &[],
                &authorized.token,
                metadata,
            ],
        );
        assert_eq!(staged.code, PENDING);
        let done = call(
            4,
            [
                &[],
                &staged.doc,
                &staged.counter,
                &[],
                &[],
                &[],
                &staged.token,
                &[],
            ],
        );
        assert_eq!(done.code, OK);
        let presentation = call(11, [&[]; 8]).extra;
        assert_eq!(presentation.len(), 149);
        assert_generated_presentation(&presentation);
        assert_eq!(presentation[132], SetupOrigin::Created as u8);
        assert_eq!(&presentation[133..141], b"\x012026-11");
        let session = &presentation[141..];
        assert_eq!(session, call(15, [&[]; 8]).extra.as_slice());
        // Formerly the wallet-start height.
        assert_eq!(
            call(19, [&[], &[], &[], &[], &[], &[], session, &[]]).code,
            INVALID
        );
        call(6, [&[]; 8]);
    }

    #[test]
    fn setup_persona_survives_hidden_context_reopen_and_rename() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (mut added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let original = call(11, [&[]; 8]).extra;
        let (_, avatar) = assert_generated_presentation(&original);

        call(6, [&[]; 8]);
        let (opened, unlocked) = round(&root, &added.doc, &added.counter, b"012345", &[], 1, &[]);
        assert_eq!(unlocked.code, OK);
        added.counter = opened.counter;
        let reopened = call(11, [&[]; 8]).extra;
        assert_eq!(&reopened[..131], &original[..131]);

        let hidden = crate::vault_passphrase_context_begin();
        assert_eq!(hidden.status, VaultNativeStatus::Ok);
        let passphrase = b"hidden";
        // SAFETY: Both immutable passphrase buffers remain readable for this call.
        assert_eq!(
            unsafe {
                crate::vault_passphrase_context_submit(
                    hidden.context.clone(),
                    passphrase.as_ptr(),
                    passphrase.len(),
                    passphrase.as_ptr(),
                    passphrase.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        let hidden_material = material();
        // SAFETY: The protected fixture remains readable for this call.
        assert_eq!(
            unsafe {
                crate::vault_custody_passphrase_context_prepare(
                    hidden.context.clone(),
                    hidden_material.as_ptr(),
                    hidden_material.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            crate::vault_passphrase_context_commit(hidden.context),
            VaultNativeStatus::Ok
        );
        assert_eq!(call(11, [&[]; 8]).code, STALE);
        let closing = crate::vault_passphrase_context_close_begin();
        assert_eq!(closing.status, VaultNativeStatus::Ok);
        assert_eq!(
            crate::vault_passphrase_context_close_commit(closing.close),
            VaultNativeStatus::Ok
        );
        let after_hidden = call(11, [&[]; 8]).extra;
        assert_eq!(&after_hidden[..131], &original[..131]);

        for rejected in ["line\nbreak", " padded", "e\u{301}", "left\u{202E}right"] {
            let refused = call(
                12,
                [
                    &root,
                    &added.doc,
                    &added.counter,
                    &[],
                    rejected.as_bytes(),
                    &clock(),
                    &call(15, [&[]; 8]).extra,
                    &[avatar],
                ],
            );
            assert_eq!(refused.code, INVALID, "{rejected:?}");
        }
        // One rule on both platforms: emoji, variation selectors and Thai marks.
        let renamed_name = "Renamed \u{1F600}\u{2764}\u{FE0F} \u{0E2A}\u{0E27}\u{0E31}";
        let renamed = renamed_name.as_bytes();
        let staged = call(
            12,
            [
                &root,
                &added.doc,
                &added.counter,
                &[],
                renamed,
                &clock(),
                &call(15, [&[]; 8]).extra,
                &[avatar],
            ],
        );
        assert_eq!(staged.code, PENDING);
        assert_eq!(&call(11, [&[]; 8]).extra[..131], &original[..131]);
        let committed = call(
            4,
            [
                &[],
                &staged.doc,
                &staged.counter,
                &[],
                &[],
                &[],
                &staged.token,
                &[],
            ],
        );
        assert_eq!(committed.code, OK);
        let shown = call(11, [&[]; 8]).extra;
        assert_eq!(
            presentation_name_avatar(&shown),
            (renamed_name.to_owned(), avatar)
        );

        call(6, [&[]; 8]);
        let (_, unlocked) = round(&root, &staged.doc, &staged.counter, b"012345", &[], 1, &[]);
        assert_eq!(unlocked.code, OK);
        assert_eq!(
            presentation_name_avatar(&call(11, [&[]; 8]).extra),
            (renamed_name.to_owned(), avatar)
        );
        call(6, [&[]; 8]);
    }
    fn round(
        root: &[u8],
        doc: &[u8],
        counter: &[u8],
        pin: &[u8],
        material: &[u8],
        kind: u8,
        auth: &[u8],
    ) -> (Reply, Reply) {
        let clock = clock();
        let reserved = call(2, [root, doc, counter, &[], &[], &clock, auth, &[kind]]);
        assert_eq!(reserved.code, OK);
        let prepared = call(
            3,
            [
                root,
                doc,
                &reserved.counter,
                pin,
                material,
                &clock,
                &reserved.token,
                &[],
            ],
        );
        assert_eq!(prepared.code, PENDING);
        let committed = call(
            4,
            [
                &[],
                &prepared.doc,
                &prepared.counter,
                &[],
                &[],
                &[],
                &prepared.token,
                &[],
            ],
        );
        if kind == 6 && committed.code == OK {
            let staged = call(
                9,
                [
                    root,
                    &prepared.doc,
                    &prepared.counter,
                    &[],
                    material,
                    &[],
                    &committed.token,
                    &[],
                ],
            );
            assert_eq!(staged.code, PENDING);
            let done = call(
                4,
                [
                    &[],
                    &staged.doc,
                    &staged.counter,
                    &[],
                    &[],
                    &[],
                    &staged.token,
                    &[],
                ],
            );
            (staged, done)
        } else {
            (prepared, committed)
        }
    }
    #[test]
    fn activity_abi_is_bounded_and_fenced_to_exact_open_vault() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (_, opened) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(opened.code, OK);
        let session = call(15, [&[]; 8]).extra;
        let identity = call(22, [&[]; 8]).extra;
        // Signed request on day 20000, count 1.
        let event = [3, 0, 0, 0x4e, 0x20, 1];
        let day = [0, 0, 0x4e, 0x20];
        let append = [
            &[][..],
            &[],
            &[],
            &[],
            &[],
            &event,
            session.as_slice(),
            &identity[1..],
        ];
        let mut current = append;
        current[5] = &[];
        assert_eq!(call(25, current).code, OK);
        assert_ne!(call(25, append).code, OK);
        let sealed = call(28, append);
        assert_eq!(sealed.code, OK);
        assert_eq!(sealed.extra.len(), 211);
        let mut read = append;
        read[4] = &sealed.extra;
        read[5] = &day;
        assert_eq!(
            call(29, read).extra.as_slice(),
            &[1, 1, 3, 0, 0, 0x4e, 0x20, 1]
        );
        let mut again = append;
        again[4] = &sealed.extra;
        let merged = call(28, again);
        assert_eq!(merged.code, OK);
        read[4] = &merged.extra;
        assert_eq!(
            call(29, read).extra.as_slice(),
            &[1, 1, 3, 0, 0, 0x4e, 0x20, 2]
        );
        // The retired v1 commands no longer exist.
        assert_ne!(call(23, append).code, OK);
        assert_ne!(call(24, read).code, OK);
        let mut wrong = append;
        wrong[7] = &[0; 16];
        assert_ne!(call(28, wrong).code, OK);
        wrong = append;
        wrong[0] = &[1];
        assert_ne!(call(28, wrong).code, OK);
        wrong = append;
        wrong[4] = &[0; 212];
        assert_ne!(call(28, wrong).code, OK);
        wrong = append;
        wrong[5] = &day;
        assert_ne!(call(28, wrong).code, OK);
        wrong = read;
        wrong[5] = &event;
        assert_ne!(call(29, wrong).code, OK);
        for invalid in [
            [0, 0, 0, 0x4e, 0x20, 1],
            [9, 0, 0, 0x4e, 0x20, 1],
            [3, 0, 0, 0x4e, 0x20, 0],
        ] {
            wrong = append;
            wrong[5] = &invalid;
            assert_ne!(call(28, wrong).code, OK);
        }
        // Without an open extra-word vault the binding and the in-memory commands refuse.
        let mut binding = current;
        binding[7] = &[];
        assert_ne!(call(32, binding).code, OK);
        let mut hidden = append;
        hidden[7] = &[0; 8];
        assert_ne!(call(30, hidden).code, OK);
        let mut hidden_read = hidden;
        hidden_read[5] = &day;
        assert_ne!(call(31, hidden_read).code, OK);
        wrong = hidden;
        wrong[4] = &sealed.extra;
        assert_ne!(call(30, wrong).code, OK);
        call(6, [&[]; 8]);
        assert_ne!(call(28, append).code, OK);
        assert_ne!(call(29, read).code, OK);
        assert_ne!(call(25, current).code, OK);
    }

    #[test]
    fn extra_word_log_commands_work_through_the_abi_with_the_context_binding() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (_, opened) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(opened.code, OK);
        let session = call(15, [&[]; 8]).extra;
        let identity = call(22, [&[]; 8]).extra;
        let hidden = crate::vault_passphrase_context_begin();
        assert_eq!(hidden.status, VaultNativeStatus::Ok);
        let passphrase = b"public extra word";
        // SAFETY: Both immutable passphrase buffers remain readable for this call.
        assert_eq!(
            unsafe {
                crate::vault_passphrase_context_submit(
                    hidden.context.clone(),
                    passphrase.as_ptr(),
                    passphrase.len(),
                    passphrase.as_ptr(),
                    passphrase.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        let hidden_material = material();
        // SAFETY: The protected fixture remains readable for this call.
        assert_eq!(
            unsafe {
                crate::vault_custody_passphrase_context_prepare(
                    hidden.context.clone(),
                    hidden_material.as_ptr(),
                    hidden_material.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            crate::vault_passphrase_context_commit(hidden.context),
            VaultNativeStatus::Ok
        );
        let mut ask = [&[][..]; 8];
        ask[6] = &session;
        let binding = call(32, ask);
        assert_eq!(binding.code, OK);
        assert_eq!(binding.extra.len(), 8);
        let event = [3, 0, 0, 0x4e, 0x20, 1];
        let day = [0, 0, 0x4e, 0x20];
        let append = [
            &[][..],
            &[],
            &[],
            &[],
            &[],
            &event,
            session.as_slice(),
            binding.extra.as_slice(),
        ];
        let mut read = append;
        read[5] = &day;
        assert_eq!(call(30, append).code, OK);
        assert_eq!(call(30, append).code, OK);
        assert_eq!(
            call(31, read).extra.as_slice(),
            &[1, 1, 3, 0, 0, 0x4e, 0x20, 2]
        );
        // The standard log is out of reach while the extra-word vault is open.
        let mut standard = append;
        standard[7] = &identity[1..];
        assert_ne!(call(28, standard).code, OK);
        let closing = crate::vault_passphrase_context_close_begin();
        assert_eq!(closing.status, VaultNativeStatus::Ok);
        assert_eq!(
            crate::vault_passphrase_context_close_commit(closing.close),
            VaultNativeStatus::Ok
        );
        assert_ne!(call(31, read).code, OK);
        assert_ne!(call(30, append).code, OK);
        assert_ne!(call(32, ask).code, OK);
        assert_eq!(call(28, standard).code, OK);
        call(6, [&[]; 8]);
    }

    #[test]
    fn cleared_failures_are_reported_from_three_and_saturate() {
        assert_eq!(reported_failures(0), 0);
        assert_eq!(reported_failures(2), 0);
        assert_eq!(reported_failures(3), 3);
        assert_eq!(reported_failures(255), 255);
        assert_eq!(reported_failures(300), 255);
        assert_eq!(reported_failures(u32::MAX), 255);
        assert!(cleared_extra(0).is_empty());
        assert_eq!(cleared_extra(3), [3]);
    }

    fn wrong_then_right(
        root: &[u8],
        doc: &[u8],
        counter: &[u8],
        wrong: usize,
        intent: &[u8],
        session: &[u8],
    ) -> (Reply, Reply) {
        let (mut doc, mut counter) = (doc.to_vec(), counter.to_vec());
        for _ in 0..wrong {
            let (prepared, refused) = reauthorize(root, &doc, &counter, b"999999", intent, session);
            assert_eq!(refused.code, MISMATCH);
            (doc, counter) = (prepared.doc.clone(), prepared.counter.clone());
        }
        reauthorize(root, &doc, &counter, b"012345", intent, session)
    }

    #[test]
    fn a_successful_pin_check_reports_the_wrong_entries_since_the_last_one() {
        let _serial = crate::global_c_abi_test_guard();
        let mut intent = [17; 33];
        intent[0] = 3;
        // Creating the vault leaves its new-PIN uniqueness check charged; it is not a wrong entry.
        for (wrong, reported) in [(2, &[][..]), (3, &[3][..]), (4, &[4][..])] {
            assert_eq!(call(6, [&[]; 8]).code, OK);
            let root = call(0, [&[]; 8]).extra;
            let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
            let (opened, done) =
                round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
            assert_eq!(done.code, OK);
            let session = call(15, [&[]; 8]).extra;
            let (cleared, granted) = wrong_then_right(
                &root,
                &opened.doc,
                &opened.counter,
                wrong,
                &intent,
                &session,
            );
            assert_eq!(granted.code, OK);
            assert_eq!(granted.extra.as_slice(), reported, "{wrong} wrong entries");
            // Release the read grant this check produced before the next check.
            assert_eq!(
                call(10, [&[], &[], &[], &[], &[], &[], &granted.token, &[]]).code,
                OK
            );
            if wrong == 3 {
                // Wrong entries are reported again even though the hourly budget reset is not.
                let (_, again) =
                    wrong_then_right(&root, &cleared.doc, &cleared.counter, 3, &intent, &session);
                assert_eq!(again.code, OK);
                assert_eq!(again.extra.as_slice(), [3]);
            }
        }
        call(6, [&[]; 8]);
    }

    fn admit_next_addition() {
        // Fixture preparation uses the same exact open-selection transfer as native UI.
        assert_eq!(call(17, [&[]; 8]).code, OK);
        assert_eq!(call(18, [&[]; 8]).code, OK);
    }
    #[test]
    fn ordinary_selected_payload_requires_fresh_passcode_authorization() {
        let _serial = crate::global_c_abi_test_guard();
        assert_eq!(call(6, [&[]; 8]).code, OK);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let unsigned = call(5, [&root, &added.doc, &[], &[], &[], &[], &[], &[]]);
        assert_eq!(
            unsigned.code, STALE,
            "selected secret material must not be returned without fresh passcode approval"
        );
        assert!(unsigned.extra.is_empty());
        assert_eq!(call(6, [&[]; 8]).code, OK);
    }

    fn reveal_prepared(root: &[u8], added: &Reply, pin: &[u8], lease: &[u8]) -> Reply {
        verification_prepared(root, added, pin, lease, 8)
    }

    fn verification_prepared(
        root: &[u8],
        added: &Reply,
        pin: &[u8],
        lease: &[u8],
        kind: u8,
    ) -> Reply {
        let now = clock();
        let selected = call(15, [&[]; 8]);
        let reserved = call(
            2,
            [
                root,
                &added.doc,
                &added.counter,
                &[],
                lease,
                &now,
                &selected.extra,
                &[kind],
            ],
        );
        assert_eq!(reserved.code, OK);
        let prepared = call(
            3,
            [
                root,
                &added.doc,
                &reserved.counter,
                pin,
                &[],
                &now,
                &reserved.token,
                &[],
            ],
        );
        assert_eq!(prepared.code, PENDING);
        assert_eq!(prepared.extra.len(), 17);
        prepared
    }

    fn reveal_ack(prepared: &Reply) -> Reply {
        call(
            4,
            [
                &[],
                &prepared.doc,
                &prepared.counter,
                &[],
                &[],
                &[],
                &prepared.token,
                &[],
            ],
        )
    }

    fn authorize_network_fixture(root: &[u8], added: &Reply, binding: &[u8]) -> VaultNativeToken {
        // SAFETY: The fixture binding remains live for this synchronous call.
        let challenge =
            unsafe { crate::vault_network_authorization_begin(binding.as_ptr(), binding.len()) };
        assert_eq!(challenge.status, VaultNativeStatus::Ok);
        let prepared = verification_prepared(root, added, b"012345", &challenge.token.bytes, 9);
        assert_eq!(reveal_ack(&prepared).code, OK);
        challenge.token
    }

    #[test]
    fn testnet_activation_requires_exact_fresh_credential_ack_even_for_cached_views() {
        let _serial = crate::global_c_abi_test_guard();
        for pin in [b"012345".as_slice(), b"ExactCase1!".as_slice()] {
            assert_eq!(call(6, [&[]; 8]).code, OK);
            let root = call(0, [&[]; 8]).extra;
            let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
            let (mut added, done) = round(&root, &empty, &[], pin, material().as_slice(), 6, &[]);
            assert_eq!(done.code, OK);
            let binding = call(13, [&[]; 8]).extra;
            // SAFETY: The owned fixture binding is immutable for these calls.
            assert_eq!(
                unsafe { crate::vault_network_bind_current(binding.as_ptr(), binding.len()) },
                VaultNativeStatus::Ok
            );
            for cached in [false, true] {
                assert_eq!(crate::selected_network(), NetworkId::Mainnet);
                // An open vault, a prior unlock and a cached target are insufficient.
                assert_eq!(
                    unsafe {
                        crate::vault_network_switch_begin(
                            2,
                            binding.as_ptr(),
                            binding.len(),
                            std::ptr::null(),
                            0,
                        )
                    }
                    .status,
                    VaultNativeStatus::InvalidLease
                );
                let challenge = unsafe {
                    crate::vault_network_authorization_begin(binding.as_ptr(), binding.len())
                };
                assert_eq!(challenge.status, VaultNativeStatus::Ok);
                assert_eq!(
                    unsafe {
                        crate::vault_network_switch_begin(
                            2,
                            binding.as_ptr(),
                            binding.len(),
                            std::ptr::null(),
                            0,
                        )
                    }
                    .status,
                    VaultNativeStatus::InvalidLease
                );
                let prepared = verification_prepared(&root, &added, pin, &challenge.token.bytes, 9);
                // Prepared PIN verification and biometric preparation cannot activate.
                assert_eq!(
                    unsafe {
                        crate::vault_network_switch_begin(
                            2,
                            binding.as_ptr(),
                            binding.len(),
                            std::ptr::null(),
                            0,
                        )
                    }
                    .status,
                    VaultNativeStatus::InvalidLease
                );
                let ack = reveal_ack(&prepared);
                assert_eq!(ack.code, OK);
                assert!(ack.extra.is_empty());
                assert_eq!(
                    ack.token, &EMPTY_TOKEN,
                    "verification must issue no read grant"
                );
                added.counter = prepared.counter.clone();
                assert_eq!(
                    unsafe {
                        crate::vault_network_switch_begin(
                            2,
                            binding.as_ptr(),
                            binding.len(),
                            [7u8; 32].as_ptr(),
                            32,
                        )
                    }
                    .status,
                    VaultNativeStatus::InvalidLease
                );
                let pending = unsafe {
                    crate::vault_network_switch_begin(
                        2,
                        binding.as_ptr(),
                        binding.len(),
                        challenge.token.bytes.as_ptr(),
                        32,
                    )
                };
                assert_eq!(pending.status, VaultNativeStatus::Ok);
                assert_eq!(pending.requires_read, u32::from(!cached));
                assert_ne!(reveal_ack(&prepared).code, OK, "credential ACK is one-use");
                if !cached {
                    let payload = call(
                        5,
                        [
                            &root,
                            &added.doc,
                            &[],
                            &[],
                            &[],
                            &[],
                            &pending.token.bytes,
                            &[],
                        ],
                    );
                    assert_eq!(payload.code, OK);
                    assert_eq!(
                        unsafe {
                            crate::vault_network_switch_prepare(
                                pending.token.clone(),
                                payload.extra.as_ptr(),
                                payload.extra.len(),
                            )
                        },
                        VaultNativeStatus::Ok
                    );
                }
                assert_eq!(
                    crate::vault_network_switch_commit(pending.token),
                    VaultNativeStatus::Ok
                );
                let back = unsafe {
                    crate::vault_network_switch_begin(
                        1,
                        binding.as_ptr(),
                        binding.len(),
                        std::ptr::null(),
                        0,
                    )
                };
                assert_eq!(
                    back.status,
                    VaultNativeStatus::Ok,
                    "Mainnet needs no credential"
                );
                assert_eq!(back.requires_read, 0);
                assert_eq!(
                    crate::vault_network_switch_commit(back.token),
                    VaultNativeStatus::Ok
                );
                assert_ne!(
                    crate::vault_network_switch_cancel(challenge.token),
                    VaultNativeStatus::Ok
                );
            }
        }
        assert_eq!(call(6, [&[]; 8]).code, OK);
    }

    #[test]
    fn cancelling_testnet_authorization_before_or_after_preparation_never_changes_mainnet() {
        let _serial = crate::global_c_abi_test_guard();
        for phase in 0..=2 {
            assert_eq!(call(6, [&[]; 8]).code, OK);
            let root = call(0, [&[]; 8]).extra;
            let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
            let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
            assert_eq!(done.code, OK);
            let binding = call(13, [&[]; 8]).extra;
            // SAFETY: Every binding is owned and unchanged throughout the call.
            assert_eq!(
                unsafe { crate::vault_network_bind_current(binding.as_ptr(), binding.len()) },
                VaultNativeStatus::Ok
            );
            let challenge = unsafe {
                crate::vault_network_authorization_begin(binding.as_ptr(), binding.len())
            };
            assert_eq!(challenge.status, VaultNativeStatus::Ok);
            let prepared = (phase > 0).then(|| {
                verification_prepared(&root, &added, b"012345", &challenge.token.bytes, 9)
            });
            if phase == 2 {
                assert_eq!(reveal_ack(prepared.as_ref().unwrap()).code, OK);
            }
            assert_eq!(
                crate::vault_network_switch_cancel(challenge.token),
                VaultNativeStatus::Ok
            );
            if let Some(prepared) = prepared {
                assert_ne!(reveal_ack(&prepared).code, OK);
            }
            assert_eq!(crate::selected_network(), NetworkId::Mainnet);
            assert_eq!(
                call(13, [&[]; 8]).code,
                OK,
                "the original viewing context remains usable"
            );
            assert_eq!(
                unsafe {
                    crate::vault_network_switch_begin(
                        2,
                        binding.as_ptr(),
                        binding.len(),
                        std::ptr::null(),
                        0,
                    )
                }
                .status,
                VaultNativeStatus::InvalidLease
            );
        }
        assert_eq!(call(6, [&[]; 8]).code, OK);
    }

    #[test]
    fn wrong_testnet_credential_and_lock_cannot_activate_the_target() {
        let _serial = crate::global_c_abi_test_guard();
        assert_eq!(call(6, [&[]; 8]).code, OK);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (mut added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let binding = call(13, [&[]; 8]).extra;
        // SAFETY: Every fixture buffer remains live and immutable for its bounded call.
        assert_eq!(
            unsafe { crate::vault_network_bind_current(binding.as_ptr(), binding.len()) },
            VaultNativeStatus::Ok
        );
        let challenge =
            unsafe { crate::vault_network_authorization_begin(binding.as_ptr(), binding.len()) };
        assert_eq!(challenge.status, VaultNativeStatus::Ok);
        let session = call(15, [&[]; 8]).extra;
        let reserved = call(
            2,
            [
                &root,
                &added.doc,
                &added.counter,
                &[],
                &challenge.token.bytes,
                &clock(),
                &session,
                &[9],
            ],
        );
        assert_eq!(reserved.code, OK);
        let wrong = call(
            3,
            [
                &root,
                &added.doc,
                &reserved.counter,
                b"999999",
                &[],
                &clock(),
                &reserved.token,
                &[],
            ],
        );
        assert_eq!(wrong.code, PENDING);
        assert_eq!(reveal_ack(&wrong).code, MISMATCH);
        assert_ne!(
            wrong.counter, added.counter,
            "A wrong Testnet credential uses the shared attempt budget"
        );
        added.counter = wrong.counter.clone();
        assert_eq!(
            unsafe {
                crate::vault_network_switch_begin(
                    2,
                    binding.as_ptr(),
                    binding.len(),
                    challenge.token.bytes.as_ptr(),
                    32,
                )
            }
            .status,
            VaultNativeStatus::InvalidLease
        );
        assert_eq!(
            crate::vault_network_switch_cancel(challenge.token),
            VaultNativeStatus::Ok
        );
        let proof = authorize_network_fixture(&root, &added, &binding);
        assert_eq!(call(6, [&[]; 8]).code, OK);
        assert_ne!(
            unsafe {
                crate::vault_network_switch_begin(
                    2,
                    binding.as_ptr(),
                    binding.len(),
                    proof.bytes.as_ptr(),
                    32,
                )
            }
            .status,
            VaultNativeStatus::Ok
        );
        assert_eq!(crate::vault_network_state().network, 1);
    }

    #[test]
    fn account_reveal_verifies_both_methods_without_a_read_grant_and_is_one_use() {
        let _serial = crate::global_c_abi_test_guard();
        for pin in [b"012345".as_slice(), b"ExactCase1!".as_slice()] {
            assert_eq!(call(6, [&[]; 8]).code, OK);
            let root = call(0, [&[]; 8]).extra;
            let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
            let (added, done) = round(&root, &empty, &[], pin, material().as_slice(), 6, &[]);
            assert_eq!(done.code, OK);
            let intent = [0x61; 32];
            // SAFETY: The fixed public intent is readable for this call.
            let begun =
                unsafe { crate::vault_custody_export_begin(1, intent.as_ptr(), intent.len()) };
            assert_eq!(begun.status, VaultNativeStatus::Ok);
            let denied = crate::vault_custody_export_finish(begun.lease.clone());
            assert_eq!(denied.status, VaultNativeStatus::InvalidLease);
            assert!(denied.response.data.is_null());
            let prepared = reveal_prepared(&root, &added, pin, &begun.lease.bytes);
            assert!(gate().unwrap().read.is_none());
            let ack = reveal_ack(&prepared);
            assert_eq!(ack.code, OK);
            assert!(ack.token.iter().all(|b| *b == 0));
            assert!(ack.extra.is_empty() && ack.doc.is_empty() && ack.counter.is_empty());
            assert!(gate().unwrap().read.is_none());
            for token in [&prepared.token, &ack.token] {
                let read = call(5, [&root, &added.doc, &[], &[], &[], &[], token, &[]]);
                assert_eq!(read.code, STALE);
                assert!(read.extra.is_empty());
            }
            assert_eq!(reveal_ack(&prepared).code, STALE);
            let finished = crate::vault_custody_export_finish(begun.lease.clone());
            assert_eq!(finished.status, VaultNativeStatus::Ok);
            assert!(!finished.response.data.is_null());
            // SAFETY: Finish transfers its unique native buffer to the caller.
            unsafe { crate::vault_mobile_free(finished.response) };
            assert_eq!(
                crate::vault_custody_export_finish(begun.lease).status,
                VaultNativeStatus::InvalidLease
            );
        }
        assert_eq!(call(6, [&[]; 8]).code, OK);
    }

    #[test]
    fn account_reveal_rejects_foreign_receive_cancelled_tampered_and_late_claims() {
        let _serial = crate::global_c_abi_test_guard();
        for failure in 0..7 {
            assert_eq!(call(6, [&[]; 8]).code, OK);
            let root = call(0, [&[]; 8]).extra;
            let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
            let (added, _) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
            let intent = [0x62; 32];
            let kind = if failure == 0 { 2 } else { 1 };
            // SAFETY: The fixed public intent is readable for this call.
            let begun =
                unsafe { crate::vault_custody_export_begin(kind, intent.as_ptr(), intent.len()) };
            assert_eq!(begun.status, VaultNativeStatus::Ok);
            if failure <= 1 {
                let selected = call(15, [&[]; 8]);
                let foreign = [0xFF; 32];
                let lease = if failure == 0 {
                    &begun.lease.bytes
                } else {
                    &foreign
                };
                let rejected = call(
                    2,
                    [
                        &root,
                        &added.doc,
                        &added.counter,
                        &[],
                        lease,
                        &clock(),
                        &selected.extra,
                        &[8],
                    ],
                );
                assert_ne!(rejected.code, OK);
                if failure == 0 {
                    let received = crate::vault_custody_export_finish(begun.lease);
                    assert_eq!(received.status, VaultNativeStatus::Ok);
                    // SAFETY: Finish transfers this unique buffer to the caller.
                    unsafe { crate::vault_mobile_free(received.response) };
                } else {
                    assert_eq!(
                        crate::vault_custody_export_cancel(begun.lease),
                        VaultNativeStatus::Ok
                    );
                }
                continue;
            }
            let mut prepared = reveal_prepared(&root, &added, b"012345", &begun.lease.bytes);
            match failure {
                2 => assert_eq!(
                    crate::vault_custody_export_cancel(begun.lease.clone()),
                    VaultNativeStatus::Ok
                ),
                3 => prepared.counter[0] ^= 1,
                4 => gate().unwrap().entry_deadline = Some(Instant::now() - Duration::from_secs(1)),
                5 => {
                    assert_eq!(call(6, [&[]; 8]).code, OK);
                }
                6 => {
                    assert_eq!(
                        call(10, [&[], &[], &[], &[], &[], &[], &prepared.token, &[]]).code,
                        OK
                    );
                }
                _ => unreachable!(),
            }
            assert_ne!(reveal_ack(&prepared).code, OK);
            assert!(gate().unwrap().read.is_none());
            assert_eq!(
                crate::vault_custody_export_finish(begun.lease.clone()).status,
                VaultNativeStatus::InvalidLease
            );
            let _ = crate::vault_custody_export_cancel(begun.lease);
        }
        assert_eq!(call(6, [&[]; 8]).code, OK);
    }

    fn reauthorize(
        root: &[u8],
        doc: &[u8],
        counter: &[u8],
        pin: &[u8],
        intent: &[u8],
        session: &[u8],
    ) -> (Reply, Reply) {
        let now = clock();
        let reserved = call(2, [root, doc, counter, &[], intent, &now, session, &[7]]);
        assert_eq!(reserved.code, OK);
        let prepared = call(
            3,
            [
                root,
                doc,
                &reserved.counter,
                pin,
                &[],
                &now,
                &reserved.token,
                &[],
            ],
        );
        assert_eq!(prepared.code, PENDING);
        let committed = call(
            4,
            [
                &[],
                &prepared.doc,
                &prepared.counter,
                &[],
                &[],
                &[],
                &prepared.token,
                &[],
            ],
        );
        (prepared, committed)
    }

    #[test]
    fn password_method_and_wallet_id_are_provisional_and_selected_scoped() {
        let _serial = crate::global_c_abi_test_guard();
        assert_eq!(call(6, [&[]; 8]).code, OK);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let password = b"ExactCase1!";
        let (added, done) = round(&root, &empty, &[], password, material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        assert_eq!(added.extra.len(), 17);
        assert_eq!(added.extra[0], 2);
        assert!(added.extra[1..].iter().any(|byte| *byte != 0));
        let selected = call(22, [&[]; 8]);
        assert_eq!(selected.code, OK);
        assert_eq!(selected.extra.as_slice(), added.extra.as_slice());

        let session = call(15, [&[]; 8]).extra;
        let mut intent = [7; 33];
        intent[0] = 1;
        let (prepared, grant) = reauthorize(
            &root,
            &added.doc,
            &added.counter,
            password,
            &intent,
            &session,
        );
        assert_eq!(prepared.extra.as_slice(), selected.extra.as_slice());
        assert_eq!(grant.code, OK);
        assert_eq!(
            call(10, [&[], &[], &[], &[], &[], &[], &grant.token, &[]]).code,
            OK
        );
        assert_eq!(call(6, [&[]; 8]).code, OK);
        assert_eq!(call(22, [&[]; 8]).code, STALE);
    }

    fn assert_selected_payload_readable(root: &[u8], doc: &[u8], counter: &mut Vec<u8>) {
        let mut intent = [0x35; 33];
        intent[0] = 1;
        let session = call(15, [&[]; 8]).extra;
        let (prepared, grant) = reauthorize(root, doc, counter, b"012345", &intent, &session);
        assert_eq!(grant.code, OK);
        *counter = prepared.counter;
        let read = call(5, [root, doc, &[], &[], &intent, &[], &[], &grant.token]);
        assert_eq!(
            read.code, OK,
            "the selected wallet must still permit a fresh authorized read"
        );
        assert_eq!(read.extra.as_slice(), material().as_slice());
        assert_eq!(
            call(5, [root, doc, &[], &[], &intent, &[], &[], &grant.token]).code,
            STALE
        );
    }

    #[cfg(any(target_arch = "aarch64", target_arch = "x86_64"))]
    #[test]
    fn read_grant_retirement_clears_the_original_owner_slot() {
        let _serial = crate::global_c_abi_test_guard();
        assert_eq!(call(6, [&[]; 8]).code, OK);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (mut current, done) =
            round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let mut intent = [42; 33];
        intent[0] = 1;
        for retirement in 0..4 {
            let session = call(15, [&[]; 8]).extra;
            let (next, granted) = reauthorize(
                &root,
                &current.doc,
                &current.counter,
                b"012345",
                &intent,
                &session,
            );
            assert_eq!(granted.code, OK);
            let (address, deadline) = {
                let gate = gate().unwrap();
                let (token, auth) = gate.read.as_ref().unwrap();
                assert_eq!(token.as_slice(), granted.token.as_slice());
                (token.as_ptr(), auth.deadline)
            };
            match retirement {
                0 => assert_eq!(
                    call(
                        5,
                        [
                            &root,
                            &next.doc,
                            &[],
                            &[],
                            &intent,
                            &[],
                            &[],
                            &granted.token
                        ],
                    )
                    .code,
                    OK,
                ),
                1 => assert_eq!(
                    call(10, [&[], &[], &[], &[], &[], &[], &granted.token, &[]]).code,
                    OK,
                ),
                2 => expire_pending(deadline).unwrap(),
                3 => invalidate_pending(),
                _ => unreachable!(),
            }
            let retired = gate().unwrap();
            assert!(retired.read.is_none());
            // SAFETY: The process-wide Gate remains allocated, and its mutex
            // excludes mutation. Observe storage, never a moved Rust value.
            let bytes = unsafe { crate::secret_memory::snapshot(address, 32) };
            assert!(
                bytes.iter().all(|byte| *byte == 0),
                "read-grant retirement {retirement} left the original owner slot uncleared",
            );
            drop(retired);
            current = next;
        }
        assert_eq!(call(6, [&[]; 8]).code, OK);
    }

    #[test]
    fn read_release_deadline_matches_the_original_reservation() {
        let _serial = crate::global_c_abi_test_guard();
        let (root, current) = open_quantum_safe_wallet();
        let session = call(15, [&[]; 8]).extra;
        let mut intent = [42; 33];
        intent[0] = 3;
        let now = clock();
        let reserved = call(
            2,
            [
                &root,
                &current.doc,
                &current.counter,
                &[],
                &intent,
                &now,
                &session,
                &[7],
            ],
        );
        assert_eq!(reserved.code, OK);
        let deadline = gate().unwrap().entry_deadline.unwrap();
        let prepared = call(
            3,
            [
                &root,
                &current.doc,
                &reserved.counter,
                b"012345",
                &[],
                &now,
                &reserved.token,
                &[],
            ],
        );
        assert_eq!(prepared.code, PENDING);
        let grant = call(
            4,
            [
                &[],
                &prepared.doc,
                &prepared.counter,
                &[],
                &[],
                &[],
                &prepared.token,
                &[],
            ],
        );
        assert_eq!(grant.code, OK);
        let actual = gate().unwrap().read.as_ref().unwrap().1.deadline;
        assert_eq!(actual, deadline);
        expire_pending(deadline).unwrap();
        assert!(gate().unwrap().read.is_none());
        assert_eq!(call(6, [&[]; 8]).code, OK);
    }

    #[test]
    fn read_release_deadline_refuses_late_payload_and_reveal() {
        let _serial = crate::global_c_abi_test_guard();
        let (root, mut current) = open_quantum_safe_wallet();
        for purpose in [1, 2, 3, 4, 6] {
            let session = call(15, [&[]; 8]).extra;
            let mut intent = [42; 33];
            intent[0] = purpose;
            let (next, grant) = reauthorize(
                &root,
                &current.doc,
                &current.counter,
                b"012345",
                &intent,
                &session,
            );
            assert_eq!(grant.code, OK);
            let deadline = gate().unwrap().read.as_ref().unwrap().1.deadline;
            let read = || {
                call(
                    5,
                    [&root, &next.doc, &[], &[], &intent, &[], &[], &grant.token],
                )
            };
            RELEASE_TIME.set(Some(deadline));
            let late = read();
            RELEASE_TIME.set(None);
            assert_eq!(late.code, STALE);
            assert!(late.extra.is_empty());
            assert_eq!(read().code, STALE);
            assert_eq!(
                reveal_account_qr(&material()[..]),
                VaultNativeStatus::BindingMismatch
            );
            current = next;
        }
        let (record, _) = account_qr_read(&root, &mut current);
        assert_eq!(reveal_account_qr(&record), VaultNativeStatus::Ok);
        assert_eq!(call(6, [&[]; 8]).code, OK);
    }

    #[test]
    fn selected_secret_read_grant_requires_durable_ack_and_is_exact_and_one_use() {
        let _serial = crate::global_c_abi_test_guard();
        assert_eq!(call(6, [&[]; 8]).code, OK);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (mut current, done) =
            round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        for purpose in [1, 2, 3, 4, 6] {
            let mut intent = [42; 33];
            intent[0] = purpose;
            let session = call(15, [&[]; 8]).extra;
            let now = clock();
            let reservation = call(
                2,
                [
                    &root,
                    &current.doc,
                    &current.counter,
                    &[],
                    &intent,
                    &now,
                    &session,
                    &[7],
                ],
            );
            assert_eq!(reservation.code, OK);
            let unacknowledged = call(
                3,
                [
                    &root,
                    &current.doc,
                    &current.counter,
                    b"012345",
                    &[],
                    &now,
                    &reservation.token,
                    &[],
                ],
            );
            assert_eq!(
                unacknowledged.code, STALE,
                "PIN cannot be probed without the persisted reservation"
            );
            // Wrong readback consumes the exact reservation; it never grants a payload.
            assert_eq!(
                call(
                    5,
                    [
                        &root,
                        &current.doc,
                        &[],
                        &[],
                        &intent,
                        &[],
                        &[],
                        &reservation.token
                    ]
                )
                .code,
                STALE
            );
            let (next, granted) = reauthorize(
                &root,
                &current.doc,
                &reservation.counter,
                b"012345",
                &intent,
                &session,
            );
            assert_eq!(granted.code, OK);
            assert!(granted.extra.is_empty());
            let mut other = intent;
            other[32] ^= 1;
            assert_eq!(
                call(
                    5,
                    [&root, &next.doc, &[], &[], &other, &[], &[], &granted.token]
                )
                .code,
                STALE
            );
            // The same operation under another purpose, such as the Quantum-Safe
            // address for the account QR with keys, is another intent.
            let mut other_purpose = intent;
            other_purpose[0] = if purpose == 6 { 5 } else { 6 };
            assert_eq!(
                call(
                    5,
                    [
                        &root,
                        &next.doc,
                        &[],
                        &[],
                        &other_purpose,
                        &[],
                        &[],
                        &granted.token
                    ]
                )
                .code,
                STALE
            );
            let read = call(
                5,
                [
                    &root,
                    &next.doc,
                    &[],
                    &[],
                    &intent,
                    &[],
                    &[],
                    &granted.token,
                ],
            );
            assert_eq!(read.code, OK);
            assert_eq!(read.extra.len(), 80);
            assert_eq!(
                call(
                    5,
                    [
                        &root,
                        &next.doc,
                        &[],
                        &[],
                        &intent,
                        &[],
                        &[],
                        &granted.token
                    ]
                )
                .code,
                STALE
            );
            current = next;
        }
        assert_eq!(call(6, [&[]; 8]).code, OK);
    }

    /// A selected wallet opened and switched to Testnet through the production commands.
    fn open_quantum_safe_wallet() -> (Vec<u8>, Reply) {
        open_account_wallet(NetworkId::Testnet)
    }

    fn open_account_wallet(network: NetworkId) -> (Vec<u8>, Reply) {
        assert_eq!(call(6, [&[]; 8]).code, OK);
        let root = call(0, [&[]; 8]).extra.to_vec();
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (current, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        // Native code binds the custody generation it opened, as the viewing fixture does.
        // SAFETY: The fixed fixture generation remains readable for this call.
        assert_eq!(
            unsafe { crate::vault_network_bind_current([1u8; 32].as_ptr(), 32) },
            VaultNativeStatus::Ok
        );
        if network == NetworkId::Mainnet {
            assert_eq!(crate::selected_network(), network);
            return (root, current);
        }
        let switch = crate::viewing_api::network::begin_with_verified_fixture(
            NetworkId::Testnet as u32,
            &[1; 32],
        );
        assert_eq!(switch.status, VaultNativeStatus::Ok);
        let record = material();
        // SAFETY: The test-owned record remains readable for this call.
        assert_eq!(
            unsafe {
                crate::vault_network_switch_prepare(
                    switch.token.clone(),
                    record.as_ptr(),
                    record.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            crate::vault_network_switch_commit(switch.token),
            VaultNativeStatus::Ok
        );
        (root, current)
    }

    /// The protected read native code makes for the Quantum-Safe account QR: a PIN
    /// reauthorization for purpose 6, then command 5. Returns the record and the
    /// read's token.
    fn account_qr_read(root: &[u8], current: &mut Reply) -> (Zeroizing<Vec<u8>>, Vec<u8>) {
        let session = call(15, [&[]; 8]).extra;
        let mut intent = [42; 33];
        intent[0] = 6;
        let (next, granted) = reauthorize(
            root,
            &current.doc,
            &current.counter,
            b"012345",
            &intent,
            &session,
        );
        assert_eq!(granted.code, OK);
        let read = call(
            5,
            [root, &next.doc, &[], &[], &intent, &[], &[], &granted.token],
        );
        assert_eq!(read.code, OK);
        current.doc = next.doc;
        current.counter = next.counter;
        (read.extra, granted.token)
    }

    fn reveal_account_qr(record: &[u8]) -> VaultNativeStatus {
        // SAFETY: The test-owned record remains readable for this call.
        let result = unsafe { crate::vault_custody_pq_account_qr(record.as_ptr(), record.len()) };
        if result.status == VaultNativeStatus::Ok {
            // SAFETY: The library returned this buffer, and it is freed once.
            unsafe { crate::vault_mobile_free(result.response) };
        } else {
            assert!(result.response.data.is_null() && result.response.len == 0);
        }
        result.status
    }

    fn verified_plain_account(root: &[u8], current: &mut Reply) -> Zeroizing<Vec<u8>> {
        let reads = selection::reopen_attempts_on_this_thread();
        let intent = [0x61; 32];
        // SAFETY: This fixed test intent is readable for the entire call.
        let begun = unsafe { crate::vault_custody_export_begin(1, intent.as_ptr(), intent.len()) };
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        // Operation 8 verifies the exact kind-1 lease without a command-5 read.
        let prepared = reveal_prepared(root, current, b"012345", &begun.lease.bytes);
        let ack = reveal_ack(&prepared);
        assert_eq!(ack.code, OK);
        assert!(ack.token.iter().all(|b| *b == 0) && ack.extra.is_empty());
        assert!(gate().unwrap().read.is_none());
        *current = prepared;
        let result = crate::vault_custody_export_finish(begun.lease.clone());
        assert_eq!(
            result.status,
            VaultNativeStatus::Ok,
            "verified plain export"
        );
        let plain = copied_native(result);
        let replay = crate::vault_custody_export_finish(begun.lease);
        assert_eq!(replay.status, VaultNativeStatus::InvalidLease);
        assert!(replay.response.data.is_null() && replay.response.len == 0);
        assert_eq!(selection::reopen_attempts_on_this_thread(), reads);
        plain
    }

    #[test]
    fn plain_verification_and_keyed_reads_are_separate_for_each_selected_account() {
        use vault_store::passphrase::NativePassphrase;
        use vault_test_host::pq_wallet::PqWallet;

        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let _serial = crate::global_c_abi_test_guard();
            let (root, mut current) = open_account_wallet(network);
            assert_eq!(crate::selected_network(), network);
            let record = material();
            for word in ["", "public extra word"] {
                if !word.is_empty() {
                    open_hidden_account(&record[..], word);
                }
                let selected = crate::viewing_api::snapshot().unwrap();
                let plain = verified_plain_account(&root, &mut current);
                let Message::AccountExport(account) =
                    Message::decode_for_ur_type("vv-account", &plain).unwrap()
                else {
                    panic!("expected account export")
                };
                assert_eq!(account.network, network);
                assert!(
                    account
                        .same_account_and_fingerprint(&selected.identity.account_export().unwrap())
                );
                assert!(account.pq_keys.is_none() && account.display_name.is_some());
                let rendered = crate::display::account_bytes_display(&plain).unwrap();
                let plain_display: serde_json::Value = serde_json::from_slice(&rendered).unwrap();
                assert!(plain_display.get("quantumStorage").is_none());
                let ungranted = reveal_account_qr(&record[..]);

                let before = selection::reopen_attempts_on_this_thread();
                let (payload, _) = account_qr_read(&root, &mut current);
                assert_eq!(selection::reopen_attempts_on_this_thread(), before + 1);
                assert!(payload.as_slice() == &record[..]);
                // SAFETY: The one-use read's owned record stays live through this call.
                let result =
                    unsafe { crate::vault_custody_pq_account_qr(payload.as_ptr(), payload.len()) };
                assert_eq!(result.status, VaultNativeStatus::Ok, "purpose 6 account QR");
                let actual = copied_native(result);
                assert_eq!(ungranted, VaultNativeStatus::BindingMismatch);
                assert_eq!(
                    reveal_account_qr(&payload),
                    VaultNativeStatus::BindingMismatch
                );
                assert_eq!(selection::reopen_attempts_on_this_thread(), before + 1);

                // Build the expected map from the exact plain export, including
                // its native name, and the host's two independently derived keys.
                let keys = PqWallet::public_on(network, word)
                    .unwrap()
                    .public_keys(0, 2)
                    .unwrap();
                let phrase = (!word.is_empty()).then(|| {
                    NativePassphrase::from_utf8(Zeroizing::new(word.as_bytes().to_vec())).unwrap()
                });
                let bound =
                    vault_store::native_vault::VerifiedVaultCustody::from_protected_payload(
                        &record[..],
                    )
                    .unwrap()
                    .derive_network_material(network)
                    .pq_account_keys(phrase.as_ref(), &selected.identity)
                    .unwrap();
                assert!(bound.public_keys() == keys);
                assert!(bound.binding_signature().is_some());
                let keyed = Message::AccountExport(account.with_pq_keys(Some(bound)));
                let canonical = keyed.encode_sensitive().unwrap();
                let expected = crate::display::account_bytes_display(&canonical).unwrap();
                assert!(actual.as_slice() == expected.as_slice());
                let shown: serde_json::Value = serde_json::from_slice(&actual).unwrap();
                assert!(shown["quantumStorage"] == true);
                assert_eq!(shown["frames"].as_array().unwrap().len(), 2);
                assert_eq!(shown["coarserFrames"][0].as_array().unwrap().len(), 4);
                assert_eq!(shown["coarserFrames"][1].as_array().unwrap().len(), 8);
            }
            assert_eq!(call(6, [&[]; 8]).code, OK);
        }
    }

    #[test]
    fn account_qr_truncates_an_edited_multibyte_name_at_64_bytes() {
        let _serial = crate::global_c_abi_test_guard();
        let (root, current) = open_quantum_safe_wallet();
        let name = "😀".repeat(20);
        let staged = call(
            12,
            [
                &root,
                &current.doc,
                &current.counter,
                &[],
                name.as_bytes(),
                &clock(),
                &call(15, [&[]; 8]).extra,
                &[3],
            ],
        );
        assert_eq!(staged.code, PENDING);
        assert_eq!(
            call(
                4,
                [
                    &[],
                    &staged.doc,
                    &staged.counter,
                    &[],
                    &[],
                    &[],
                    &staged.token,
                    &[]
                ]
            )
            .code,
            OK
        );
        let exported = copied_native(crate::export_api::export_for_test(1));
        let Message::AccountExport(account) =
            Message::decode_for_ur_type("vv-account", &exported).unwrap()
        else {
            panic!("account")
        };
        assert_eq!(account.display_name, Some("😀".repeat(16)));
        assert_eq!(call(6, [&[]; 8]).code, OK);
    }

    #[test]
    fn account_qr_exports_the_stored_generated_name_in_both_forms() {
        let _serial = crate::global_c_abi_test_guard();
        let (root, current) = open_quantum_safe_wallet();
        let original = call(11, [&[]; 8]).extra;
        let (name, avatar) = presentation_name_avatar(&original);
        let exported = copied_native(crate::export_api::export_for_test(1));
        let Message::AccountExport(account) =
            Message::decode_for_ur_type("vv-account", &exported).unwrap()
        else {
            panic!("account")
        };
        assert_eq!(account.display_name.as_deref(), Some(name.as_str()));
        let staged = call(
            12,
            [
                &root,
                &current.doc,
                &current.counter,
                &[],
                name.as_bytes(),
                &clock(),
                &call(15, [&[]; 8]).extra,
                &[avatar],
            ],
        );
        assert_eq!(staged.code, PENDING);
        let committed = call(
            4,
            [
                &[],
                &staged.doc,
                &staged.counter,
                &[],
                &[],
                &[],
                &staged.token,
                &[],
            ],
        );
        assert_eq!(committed.code, OK);
        let exported = copied_native(crate::export_api::export_for_test(1));
        let Message::AccountExport(account) =
            Message::decode_for_ur_type("vv-account", &exported).unwrap()
        else {
            panic!("account")
        };
        assert_eq!(account.display_name.as_deref(), Some(name.as_str()));
        assert_eq!(call(6, [&[]; 8]).code, OK);
    }

    #[test]
    fn a_quantum_safe_reveal_needs_the_read_action_still_current() {
        let _serial = crate::global_c_abi_test_guard();
        let (root, mut current) = open_quantum_safe_wallet();
        // A real read reveals once.
        let (record, _) = account_qr_read(&root, &mut current);
        assert_eq!(reveal_account_qr(&record), VaultNativeStatus::Ok);
        // A profile rewrite of the same vault, acknowledged between the read and the
        // reveal, ends the read's wallet action, so the reveal is refused.
        let (record, _) = account_qr_read(&root, &mut current);
        let staged = call(
            12,
            [
                &root,
                &current.doc,
                &[],
                &[],
                b"Public fixture",
                &clock(),
                &call(15, [&[]; 8]).extra,
                &[3],
            ],
        );
        assert_eq!(staged.code, PENDING);
        let done = call(
            4,
            [
                &[],
                &staged.doc,
                &staged.counter,
                &[],
                &[],
                &[],
                &staged.token,
                &[],
            ],
        );
        assert_eq!(done.code, OK);
        assert_eq!(
            reveal_account_qr(&record),
            VaultNativeStatus::BindingMismatch
        );
        assert_eq!(call(6, [&[]; 8]).code, OK);
    }

    fn open_hidden_account(record: &[u8], word: &str) {
        let begun = crate::vault_passphrase_context_begin();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        // SAFETY: The public extra word and record remain readable for each call.
        unsafe {
            assert_eq!(
                crate::vault_passphrase_context_submit(
                    begun.context.clone(),
                    word.as_ptr(),
                    word.len(),
                    word.as_ptr(),
                    word.len(),
                ),
                VaultNativeStatus::Ok
            );
            assert_eq!(
                crate::vault_custody_passphrase_context_prepare(
                    begun.context.clone(),
                    record.as_ptr(),
                    record.len(),
                ),
                VaultNativeStatus::Ok
            );
        }
        assert_eq!(
            crate::vault_passphrase_context_commit(begun.context),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn a_hidden_close_during_the_read_leaves_no_quantum_safe_reveal() {
        let _serial = crate::global_c_abi_test_guard();
        let (root, mut current) = open_quantum_safe_wallet();
        open_hidden_account(&material()[..], "public extra word");
        // The hidden vault closes after the read's last currentness check and before
        // the read leaves its grant. The record is the same for the base vault, so
        // only the read's own action can tell that the base session never read it.
        fn close_hidden() {
            let close = crate::vault_passphrase_context_close_begin();
            assert_eq!(close.status, VaultNativeStatus::Ok);
            assert_eq!(
                crate::vault_passphrase_context_close_commit(close.close),
                VaultNativeStatus::Ok
            );
        }
        AFTER_SELECTED_PAYLOAD.with(|hook| hook.set(Some(close_hidden)));
        let (record, _) = account_qr_read(&root, &mut current);
        // The hook ran: the base vault is selected again.
        assert_eq!(crate::vault_passphrase_context_status().kind, 1);
        assert_eq!(
            reveal_account_qr(&record),
            VaultNativeStatus::BindingMismatch
        );
        assert_eq!(call(6, [&[]; 8]).code, OK);
    }

    #[test]
    fn cancelling_a_read_withdraws_its_quantum_safe_reveal() {
        let _serial = crate::global_c_abi_test_guard();
        let (root, mut current) = open_quantum_safe_wallet();
        let (record, token) = account_qr_read(&root, &mut current);
        // Native code releases the read's token after command 5, as on cancel before
        // the reveal derives. That withdraws the reveal the read allowed.
        assert_eq!(
            call(10, [&[], &[], &[], &[], &[], &[], &token, &[]]).code,
            OK
        );
        assert_eq!(
            reveal_account_qr(&record),
            VaultNativeStatus::BindingMismatch
        );
        // Another read's token leaves the grant alone.
        let (record, _) = account_qr_read(&root, &mut current);
        assert_eq!(
            call(10, [&[], &[], &[], &[], &[], &[], &[9; 32], &[]]).code,
            OK
        );
        assert_eq!(reveal_account_qr(&record), VaultNativeStatus::Ok);
        assert_eq!(call(6, [&[]; 8]).code, OK);
    }

    #[test]
    fn selected_secret_read_refuses_an_unknown_purpose() {
        let _serial = crate::global_c_abi_test_guard();
        assert_eq!(call(6, [&[]; 8]).code, OK);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (current, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let session = call(15, [&[]; 8]).extra;
        let now = clock();
        let reserve = |purpose: u8| {
            let mut intent = [42; 33];
            intent[0] = purpose;
            let fields: [&[u8]; 8] = [
                &root,
                &current.doc,
                &current.counter,
                &[],
                &intent,
                &now,
                &session,
                &[7],
            ];
            call(2, fields).code
        };
        for purpose in [0, 5, 7, u8::MAX] {
            assert_eq!(reserve(purpose), INVALID, "purpose {purpose}");
        }
        assert_eq!(reserve(6), OK);
        assert_eq!(call(6, [&[]; 8]).code, OK);
    }

    #[test]
    fn selected_reauthorization_charges_another_wallet_pin_and_rejects_cancel_lock_and_stale_session()
     {
        let _serial = crate::global_c_abi_test_guard();
        assert_eq!(call(6, [&[]; 8]).code, OK);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (first, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        admit_next_addition();
        let (second, done) = round(
            &root,
            &first.doc,
            &first.counter,
            b"123456",
            material().as_slice(),
            6,
            &[],
        );
        assert_eq!(done.code, OK);
        let session = call(15, [&[]; 8]).extra;
        let binding = call(13, [&[]; 8]).extra;
        let mut intent = [17; 33];
        intent[0] = 3;
        let (mut current, wrong) = reauthorize(
            &root,
            &second.doc,
            &second.counter,
            b"012345",
            &intent,
            &session,
        );
        assert_eq!(wrong.code, MISMATCH);
        assert_ne!(
            current.counter, second.counter,
            "wrong selected-wallet PIN must consume the shared budget"
        );
        assert!(
            call(13, [&[]; 8]).extra.as_slice() == binding.as_slice(),
            "a valid PIN for another wallet must not switch wallets"
        );
        let root_record = RootRecord::from_protected_record(&root).unwrap();
        let failures = |counter: &[u8]| {
            AttemptBudget::restore(
                &root_record,
                Some(counter),
                true,
                Clock {
                    boot: [1; 16],
                    milliseconds: 0,
                },
            )
            .unwrap()
            .failures()
        };
        assert_eq!(failures(&current.counter), failures(&second.counter) + 1);
        while failures(&current.counter) < 6 {
            let (next, wrong) = reauthorize(
                &root,
                &current.doc,
                &current.counter,
                b"012345",
                &intent,
                &session,
            );
            assert_eq!(wrong.code, MISMATCH);
            current = next;
            if failures(&current.counter) == 6 {
                assert_eq!(wrong.wait, 60_000);
            }
        }
        // A different native intent still sees the same durable delay.
        intent[32] ^= 1;
        assert_eq!(
            call(
                2,
                [
                    &root,
                    &current.doc,
                    &current.counter,
                    &[],
                    &intent,
                    &clock(),
                    &session,
                    &[7]
                ]
            )
            .code,
            DELAYED
        );
        assert_eq!(call(6, [&[]; 8]).code, OK);
    }

    #[test]
    fn selected_read_authorization_cancel_or_lock_never_returns_payload() {
        let _serial = crate::global_c_abi_test_guard();
        assert_eq!(call(6, [&[]; 8]).code, OK);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (mut current, done) =
            round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let mut intent = [31; 33];
        intent[0] = 4;
        let session = call(15, [&[]; 8]).extra;
        let (next, granted) = reauthorize(
            &root,
            &current.doc,
            &current.counter,
            b"012345",
            &intent,
            &session,
        );
        assert_eq!(granted.code, OK);
        current = next;
        assert_eq!(
            call(10, [&[], &[], &[], &[], &[], &[], &granted.token, &[]]).code,
            OK
        );
        assert_eq!(
            call(
                5,
                [
                    &root,
                    &current.doc,
                    &[],
                    &[],
                    &intent,
                    &[],
                    &[],
                    &granted.token
                ]
            )
            .code,
            STALE
        );
        let (next, granted) = reauthorize(
            &root,
            &current.doc,
            &current.counter,
            b"012345",
            &intent,
            &session,
        );
        assert_eq!(granted.code, OK);
        current = next;
        assert_eq!(call(6, [&[]; 8]).code, OK);
        assert_eq!(
            call(
                5,
                [
                    &root,
                    &current.doc,
                    &[],
                    &[],
                    &intent,
                    &[],
                    &[],
                    &granted.token
                ]
            )
            .code,
            STALE
        );
        let (opened, done) = round(
            &root,
            &current.doc,
            &current.counter,
            b"012345",
            &[],
            1,
            &[],
        );
        assert_eq!(done.code, OK);
        assert_eq!(
            call(
                2,
                [
                    &root,
                    &opened.doc,
                    &opened.counter,
                    &[],
                    &intent,
                    &clock(),
                    &session,
                    &[7]
                ]
            )
            .code,
            STALE
        );
        assert_eq!(call(6, [&[]; 8]).code, OK);
    }

    #[test]
    fn passphrase_payload_read_requires_the_exact_submitted_native_intent() {
        let _serial = crate::global_c_abi_test_guard();
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let parsed_root = RootRecord::from_protected_record(&root).unwrap();
        let parsed_document = VaultDocument::open(&parsed_root, &added.doc).unwrap();
        let ordinary = selection::read_selected(&parsed_document).unwrap();
        assert!(ordinary.canonical_payload().is_ok());
        drop(ordinary);
        let begun = crate::vault_passphrase_context_begin();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        let token = begun.context.bytes;
        assert_eq!(
            call(5, [&root, &added.doc, &[], &[], &[], &[], &token, &[]]).code,
            STALE
        );
        // SAFETY: These public fixture bytes remain unchanged during each bounded call.
        assert_eq!(
            unsafe {
                crate::vault_passphrase_context_submit(
                    begun.context.clone(),
                    b"hidden".as_ptr(),
                    6,
                    b"hidden".as_ptr(),
                    6,
                )
            },
            VaultNativeStatus::Ok
        );
        assert!(
            selection::read_selected(&parsed_document).is_err(),
            "ordinary scope, which read successfully before this intent, must be refused while it is pending"
        );
        assert_eq!(
            call(5, [&root, &added.doc, &[], &[], &[], &[], &[7; 32], &[]]).code,
            STALE
        );
        assert_eq!(
            call(5, [&root, &added.doc, &[], &[], &[], &[], &[7; 31], &[]]).code,
            INVALID
        );
        // A protected read token is not authority for presentation or a network binding.
        assert_eq!(
            call(13, [&[], &[], &[], &[], &[], &[], &token, &[]]).code,
            STALE
        );
        assert_eq!(call(11, [&[]; 8]).code, STALE);
        let selected = call(5, [&root, &added.doc, &[], &[], &[], &[], &token, &[]]);
        assert_eq!(
            selected.code, OK,
            "the exact submitted passphrase owner must read its wallet"
        );
        assert_eq!(selected.extra.len(), 80);
        // SAFETY: The selected native packet is retained through this bounded prepare call.
        assert_eq!(
            unsafe {
                crate::vault_custody_passphrase_context_prepare(
                    begun.context.clone(),
                    selected.extra.as_ptr(),
                    selected.extra.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            crate::vault_passphrase_context_commit(begun.context),
            VaultNativeStatus::Ok
        );
        let selected_credential = call(22, [&[]; 8]);
        assert_eq!(selected_credential.code, OK);
        assert_eq!(selected_credential.extra.as_slice(), added.extra.as_slice());
        assert_eq!(
            call(5, [&root, &added.doc, &[], &[], &[], &[], &token, &[]]).code,
            STALE
        );
        assert_eq!(call(6, [&[]; 8]).code, OK);
    }
    #[test]
    fn cancelled_or_locked_passphrase_read_cannot_keep_payload_authority() {
        let _serial = crate::global_c_abi_test_guard();
        for lock in [false, true] {
            let root_bytes = call(0, [&[]; 8]).extra;
            let empty = call(1, [&root_bytes, &[], &[], &[], &[], &[], &[], &[]]).doc;
            let (added, done) = round(
                &root_bytes,
                &empty,
                &[],
                b"012345",
                material().as_slice(),
                6,
                &[],
            );
            assert_eq!(done.code, OK);
            let begun = crate::vault_passphrase_context_begin();
            assert_eq!(begun.status, VaultNativeStatus::Ok);
            // SAFETY: These public fixture bytes remain immutable for the call.
            assert_eq!(
                unsafe {
                    crate::vault_passphrase_context_submit(
                        begun.context.clone(),
                        b"hidden".as_ptr(),
                        6,
                        b"hidden".as_ptr(),
                        6,
                    )
                },
                VaultNativeStatus::Ok
            );
            let root = RootRecord::from_protected_record(&root_bytes).unwrap();
            let doc = VaultDocument::open(&root, &added.doc).unwrap();
            let read =
                selection::read_selected_for_protected_intent(&doc, Some(begun.context.clone()))
                    .unwrap();
            assert!(read.canonical_payload().is_ok());
            if lock {
                assert_eq!(call(6, [&[]; 8]).code, PENDING);
            } else {
                assert_eq!(
                    crate::vault_passphrase_context_cancel(begun.context.clone()),
                    VaultNativeStatus::Ok
                );
            }
            assert!(!read.is_current());
            assert!(read.canonical_payload().is_err());
            drop(read);
            assert_eq!(
                call(
                    5,
                    [
                        &root_bytes,
                        &added.doc,
                        &[],
                        &[],
                        &[],
                        &[],
                        &begun.context.bytes,
                        &[]
                    ]
                )
                .code,
                STALE
            );
            assert_eq!(call(6, [&[]; 8]).code, OK);
        }
    }
    #[test]
    fn network_switch_reads_and_binding_require_the_exact_pending_token() {
        let _serial = crate::global_c_abi_test_guard();
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let parsed_root = RootRecord::from_protected_record(&root).unwrap();
        let parsed_document = VaultDocument::open(&parsed_root, &added.doc).unwrap();
        let ordinary = selection::read_selected(&parsed_document).unwrap();
        assert!(ordinary.canonical_payload().is_ok());
        drop(ordinary);
        let binding = call(13, [&[]; 8]).extra;
        // SAFETY: Public native fixture metadata remains immutable for each bounded call.
        assert_eq!(
            unsafe { crate::vault_network_bind_current(binding.as_ptr(), binding.len()) },
            VaultNativeStatus::Ok
        );
        let authorization = authorize_network_fixture(&root, &added, &binding);
        let pending = unsafe {
            crate::vault_network_switch_begin(
                2,
                binding.as_ptr(),
                binding.len(),
                authorization.bytes.as_ptr(),
                authorization.bytes.len(),
            )
        };
        assert_eq!(pending.status, VaultNativeStatus::Ok);
        assert_eq!(pending.requires_read, 1);
        let token = pending.token.bytes;
        assert!(
            selection::read_selected(&parsed_document).is_err(),
            "ordinary scope, which read successfully before this intent, must be refused while it is pending"
        );
        assert_eq!(call(13, [&[]; 8]).code, STALE);
        assert_eq!(
            call(5, [&root, &added.doc, &[], &[], &[], &[], &[7; 32], &[]]).code,
            STALE
        );
        let selected = call(5, [&root, &added.doc, &[], &[], &[], &[], &token, &[]]);
        assert_eq!(
            selected.code, OK,
            "the exact network intent must be able to read its selected wallet"
        );
        assert_eq!(selected.extra.len(), 80);
        let bound = call(13, [&[], &[], &[], &[], &[], &[], &token, &[]]);
        assert_eq!(
            call(13, [&[], &[], &[], &[], &[], &[], &[7; 32], &[]]).code,
            STALE
        );
        assert_eq!(
            call(13, [&[], &[], &[], &[], &[], &[], &[7; 31], &[]]).code,
            INVALID
        );
        assert_eq!(
            call(5, [&root, &added.doc, &[], &[], &[], &[], &[7; 31], &[]]).code,
            INVALID
        );
        assert_eq!(call(11, [&[]; 8]).code, STALE);
        assert_eq!(bound.code, OK);
        assert_eq!(bound.extra.as_slice(), binding.as_slice());
        assert_eq!(
            unsafe {
                crate::vault_network_switch_prepare(
                    pending.token.clone(),
                    selected.extra.as_ptr(),
                    selected.extra.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            call(13, [&[], &[], &[], &[], &[], &[], &token, &[]]).code,
            OK
        );
        assert_eq!(
            crate::vault_network_switch_commit(pending.token),
            VaultNativeStatus::Ok
        );
        assert_eq!(crate::selected_network(), NetworkId::Testnet);
        assert_eq!(
            call(5, [&root, &added.doc, &[], &[], &[], &[], &token, &[]]).code,
            STALE
        );
        assert_eq!(
            call(13, [&[], &[], &[], &[], &[], &[], &token, &[]]).code,
            STALE
        );
        assert_eq!(call(13, [&[]; 8]).code, OK);
        // Returning to the already authorized network needs no fresh payload read,
        // but still proves the same selected wallet under its exact pending intent.
        // SAFETY: The fixture binding remains immutable throughout this bounded call.
        let cached = unsafe {
            crate::vault_network_switch_begin(
                1,
                binding.as_ptr(),
                binding.len(),
                std::ptr::null(),
                0,
            )
        };
        assert_eq!(cached.status, VaultNativeStatus::Ok);
        assert_eq!(cached.requires_read, 0);
        assert_eq!(
            call(
                5,
                [
                    &root,
                    &added.doc,
                    &[],
                    &[],
                    &[],
                    &[],
                    &cached.token.bytes,
                    &[]
                ]
            )
            .code,
            STALE
        );
        assert_eq!(
            call(13, [&[], &[], &[], &[], &[], &[], &cached.token.bytes, &[]]).code,
            OK
        );
        assert_eq!(
            crate::vault_network_switch_commit(cached.token),
            VaultNativeStatus::Ok
        );
        assert_eq!(crate::selected_network(), NetworkId::Mainnet);
        assert_eq!(call(6, [&[]; 8]).code, OK);
    }
    #[test]
    fn cancelled_network_read_claim_and_lock_never_preserve_payload_authority() {
        let _serial = crate::global_c_abi_test_guard();
        for lock in [false, true] {
            let root_bytes = call(0, [&[]; 8]).extra;
            let empty = call(1, [&root_bytes, &[], &[], &[], &[], &[], &[], &[]]).doc;
            let (added, done) = round(
                &root_bytes,
                &empty,
                &[],
                b"012345",
                material().as_slice(),
                6,
                &[],
            );
            assert_eq!(done.code, OK);
            let binding = call(13, [&[]; 8]).extra;
            // SAFETY: The public fixture binding remains valid and unchanged for each call.
            assert_eq!(
                unsafe { crate::vault_network_bind_current(binding.as_ptr(), binding.len()) },
                VaultNativeStatus::Ok
            );
            let target = if crate::selected_network() == NetworkId::Mainnet {
                2
            } else {
                1
            };
            let authorization =
                (target == 2).then(|| authorize_network_fixture(&root_bytes, &added, &binding));
            // SAFETY: The fixture metadata remains immutable for the bounded call.
            let pending = unsafe {
                crate::vault_network_switch_begin(
                    target,
                    binding.as_ptr(),
                    binding.len(),
                    authorization
                        .as_ref()
                        .map_or(std::ptr::null(), |value| value.bytes.as_ptr()),
                    authorization.as_ref().map_or(0, |value| value.bytes.len()),
                )
            };
            assert_eq!(pending.status, VaultNativeStatus::Ok);
            let root = RootRecord::from_protected_record(&root_bytes).unwrap();
            let doc = VaultDocument::open(&root, &added.doc).unwrap();
            let read =
                selection::read_selected_for_network(&doc, Some(pending.token.clone())).unwrap();
            assert!(read.canonical_payload().is_ok());
            if lock {
                // An in-flight plaintext owner holds the drain, but loses authority immediately.
                assert_eq!(call(6, [&[]; 8]).code, PENDING);
            } else {
                assert_eq!(
                    crate::vault_network_switch_cancel(pending.token.clone()),
                    VaultNativeStatus::Ok
                );
            }
            assert!(!read.is_current());
            assert!(read.canonical_payload().is_err());
            drop(read);
            assert_eq!(
                call(
                    13,
                    [&[], &[], &[], &[], &[], &[], &pending.token.bytes, &[]]
                )
                .code,
                STALE
            );
            assert_eq!(call(6, [&[]; 8]).code, OK);
        }
    }
    #[test]
    fn corrupt_counter_is_repaired_by_the_actual_abi_before_waiting() {
        let _serial = crate::global_c_abi_test_guard();
        for malformed_length in [false, true] {
            call(6, [&[]; 8]);
            let root = call(0, [&[]; 8]).extra;
            let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
            let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
            assert_eq!(done.code, OK);
            call(6, [&[]; 8]);
            let mut corrupted = added.counter.clone();
            if malformed_length {
                corrupted.truncate(17);
            } else {
                corrupted[20] ^= 1;
            }
            let now = clock();
            assert_eq!(
                call(8, [&root, &added.doc, &corrupted, &[], &[], &now, &[], &[]]).code,
                OK
            );
            let delayed = call(
                2,
                [&root, &added.doc, &corrupted, &[], &[], &now, &[], &[1]],
            );
            assert_eq!(delayed.code, DELAYED);
            assert_eq!(delayed.counter.len(), 128);
            assert_eq!(delayed.token, EMPTY_TOKEN);
            // The adapter persists this returned checkpoint before showing the delay.
            let mut later = clock();
            later[16..].copy_from_slice(&vault_store::multi_wallet::FAILURE_DECAY_MS.to_be_bytes());
            let admitted = call(
                2,
                [
                    &root,
                    &added.doc,
                    &delayed.counter,
                    &[],
                    &[],
                    &later,
                    &[],
                    &[1],
                ],
            );
            assert_eq!(admitted.code, OK);
            let checked = call(
                3,
                [
                    &root,
                    &added.doc,
                    &admitted.counter,
                    b"012345",
                    &[],
                    &later,
                    &admitted.token,
                    &[],
                ],
            );
            assert_eq!(checked.code, PENDING);
            assert_eq!(
                call(
                    4,
                    [
                        &[],
                        &checked.doc,
                        &checked.counter,
                        &[],
                        &[],
                        &[],
                        &checked.token,
                        &[]
                    ]
                )
                .code,
                OK
            );
            // The relaxation is only for auxiliary state, never a damaged custody document.
            let mut corrupt_doc = added.doc.clone();
            corrupt_doc[200] ^= 1;
            assert_eq!(
                call(
                    8,
                    [&root, &corrupt_doc, &corrupted, &[], &[], &now, &[], &[]]
                )
                .code,
                STORAGE
            );
        }
        call(6, [&[]; 8]);
    }

    #[test]
    fn ambiguous_public_slots_are_refused_by_the_actual_abi_without_selection() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let fixture: serde_json::Value = serde_json::from_str(include_str!(
            "../../../fixtures/mobile/multi-wallet-ambiguous-public.json"
        ))
        .unwrap();
        assert_eq!(fixture["public_fixture_only"], true);
        let root = Zeroizing::new(hex::decode(fixture["root64_hex"].as_str().unwrap()).unwrap());
        let doc = hex::decode(fixture["document_hex"].as_str().unwrap()).unwrap();
        let pin = Zeroizing::new(
            fixture["public_pin"]["value"]
                .as_str()
                .unwrap()
                .as_bytes()
                .to_vec(),
        );
        let now = clock();
        let waiting = call(2, [&root, &doc, &[], &[], &[], &now, &[], &[1]]);
        assert_eq!(waiting.code, DELAYED);
        assert_eq!(waiting.counter.len(), 128);
        let mut later = clock();
        later[16..].copy_from_slice(&vault_store::multi_wallet::FAILURE_DECAY_MS.to_be_bytes());
        let reserved = call(
            2,
            [&root, &doc, &waiting.counter, &[], &[], &later, &[], &[1]],
        );
        assert_eq!(reserved.code, OK);
        let refused = call(
            3,
            [
                &root,
                &doc,
                &reserved.counter,
                &pin,
                &[],
                &later,
                &reserved.token,
                &[],
            ],
        );
        assert_eq!(refused.code, PENDING);
        assert!(refused.extra.is_empty());
        assert_eq!(refused.doc, doc);
        // Even a refused probe durably settles its reserved attempt before its outcome.
        let settled = call(
            4,
            [
                &[],
                &refused.doc,
                &refused.counter,
                &[],
                &[],
                &[],
                &refused.token,
                &[],
            ],
        );
        assert_eq!(settled.code, STORAGE);
        assert!(settled.extra.is_empty());
        assert!(selection::begin_action().is_err());
        assert_ne!(
            call(5, [&root, &doc, &[], &[], &[], &[], &[], &[]]).code,
            OK
        );
        assert_ne!(call(13, [&[]; 8]).code, OK);
        call(6, [&[]; 8]);
    }

    #[test]
    fn abi_persists_restarted_delay_before_reporting_reboot_or_clock_rollback() {
        use std::io::Write;
        let _serial = crate::global_c_abi_test_guard();
        fn at(boot: u8, milliseconds: u64) -> [u8; 24] {
            let mut bytes = [boot; 24];
            bytes[16..].copy_from_slice(&milliseconds.to_be_bytes());
            bytes
        }
        fn persist(path: &std::path::Path, bytes: &[u8]) -> Vec<u8> {
            let temporary = path.with_extension("tmp");
            let mut file = std::fs::File::create(&temporary).unwrap();
            file.write_all(bytes).unwrap();
            file.sync_all().unwrap();
            drop(file);
            std::fs::rename(&temporary, path).unwrap();
            std::fs::File::open(path.parent().unwrap())
                .unwrap()
                .sync_all()
                .unwrap();
            std::fs::read(path).unwrap()
        }
        for (case, boot, start) in [("reboot", 2, 10), ("rollback", 1, 4)] {
            call(6, [&[]; 8]);
            let root = call(0, [&[]; 8]).extra;
            let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
            let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
            assert_eq!(done.code, OK);
            call(6, [&[]; 8]);
            let directory =
                std::env::temp_dir().join(format!("vault-delay-{}-{case}", std::process::id()));
            std::fs::create_dir_all(&directory).unwrap();
            let path = directory.join("attempts.bin");
            let mut disk = persist(&path, &added.counter);
            for offset in 0..5 {
                let now = at(1, 1_000 + offset);
                let reserved = call(2, [&root, &added.doc, &disk, &[], &[], &now, &[], &[1]]);
                assert_eq!(reserved.code, OK);
                disk = persist(&path, &reserved.counter);
                let checked = call(
                    3,
                    [
                        &root,
                        &added.doc,
                        &disk,
                        b"999999",
                        &[],
                        &now,
                        &reserved.token,
                        &[],
                    ],
                );
                assert_eq!(checked.code, PENDING);
                disk = persist(&path, &checked.counter);
                let done = call(
                    4,
                    [&[], &checked.doc, &disk, &[], &[], &[], &checked.token, &[]],
                );
                assert_eq!(done.code, MISMATCH);
                assert_eq!(
                    done.wait,
                    if offset == 4 { 60_000 } else { 0 },
                    "the triggering wrong PIN carries its committed remaining wait"
                );
            }
            let now = at(boot, start);
            let delayed = call(2, [&root, &added.doc, &disk, &[], &[], &now, &[], &[1]]);
            assert_eq!(delayed.code, DELAYED);
            assert_eq!(
                delayed.counter.len(),
                128,
                "{case}: changed clock checkpoint must be durably published"
            );
            disk = persist(&path, &delayed.counter);
            let now = at(boot, start + 60_000);
            let reserved = call(2, [&root, &added.doc, &disk, &[], &[], &now, &[], &[1]]);
            assert_eq!(
                reserved.code, OK,
                "{case}: waiting once must admit a new attempt"
            );
            disk = persist(&path, &reserved.counter);
            let checked = call(
                3,
                [
                    &root,
                    &added.doc,
                    &disk,
                    b"012345",
                    &[],
                    &now,
                    &reserved.token,
                    &[],
                ],
            );
            assert_eq!(checked.code, PENDING);
            disk = persist(&path, &checked.counter);
            let done = call(
                4,
                [&[], &checked.doc, &disk, &[], &[], &[], &checked.token, &[]],
            );
            assert_eq!(done.code, OK);
            call(6, [&[]; 8]);
            std::fs::remove_dir_all(directory).unwrap();
        }
    }

    #[test]
    fn draft_addition_keeps_original_until_exact_durable_ack() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        crate::vault_api::reset_draft();
        let root = call(0, [&[]; 8]).extra;
        let doc = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let mut indices = [0; 48];
        indices[47] = 102;
        // SAFETY: This immutable public-fixture word packet has exactly 24 u16 indices.
        let draft = unsafe { crate::vault_custody_restore(indices.as_ptr(), indices.len()) };
        assert_eq!(draft.status, VaultNativeStatus::Ok);
        let now = clock();
        let mut counter = Vec::new();
        for disposition in ["cancel", "invalid-readback", "commit"] {
            let reserved = call(2, [&root, &doc, &counter, &[], &[], &now, &[], &[6]]);
            assert_eq!(reserved.code, OK);
            counter = reserved.counter;
            let checked = call(
                3,
                [
                    &root,
                    &doc,
                    &counter,
                    b"012345",
                    &[],
                    &now,
                    &reserved.token,
                    &[],
                ],
            );
            assert_eq!(checked.code, PENDING);
            counter = checked.counter;
            let authorized = call(
                4,
                [
                    &[],
                    &checked.doc,
                    &counter,
                    &[],
                    &[],
                    &[],
                    &checked.token,
                    &[],
                ],
            );
            assert_eq!(authorized.code, OK);
            let staged = call(
                14,
                [
                    &root,
                    &doc,
                    &counter,
                    &[],
                    &draft.lease.bytes,
                    &[],
                    &authorized.token,
                    b"\x022026-11",
                ],
            );
            assert_eq!(staged.code, PENDING);
            let words = crate::vault_custody_words(draft.lease.clone());
            assert_eq!(
                words.status,
                VaultNativeStatus::Ok,
                "staging is not consumption"
            );
            // SAFETY: Free the exact allocation returned by the native words primitive once.
            unsafe { crate::vault_mobile_free(words.response) };
            if disposition == "cancel" {
                assert_eq!(
                    call(10, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]).code,
                    OK
                );
            } else if disposition == "invalid-readback" {
                let mut invalid = staged.doc.clone();
                invalid[30] ^= 1;
                let refused = call(
                    4,
                    [
                        &[],
                        &invalid,
                        &staged.counter,
                        &[],
                        &[],
                        &[],
                        &staged.token,
                        &[],
                    ],
                );
                assert_ne!(refused.code, OK);
                let words = crate::vault_custody_words(draft.lease.clone());
                assert_eq!(
                    words.status,
                    VaultNativeStatus::Ok,
                    "invalid readback cannot consume draft"
                );
                // SAFETY: Free this exact successful native words result once.
                unsafe { crate::vault_mobile_free(words.response) };
            } else {
                let done = call(
                    4,
                    [
                        &[],
                        &staged.doc,
                        &staged.counter,
                        &[],
                        &[],
                        &[],
                        &staged.token,
                        &[],
                    ],
                );
                assert_eq!(done.code, OK);
                let presentation = call(11, [&[]; 8]);
                assert_eq!(presentation.code, OK);
                assert_eq!(presentation.extra.len(), 149);
                assert_eq!(&presentation.extra[132..141], b"\x02\x012026-11");
                assert_eq!(
                    &presentation.extra[141..],
                    call(15, [&[]; 8]).extra.as_slice()
                );
                let words = crate::vault_custody_words(draft.lease.clone());
                assert_ne!(
                    words.status,
                    VaultNativeStatus::Ok,
                    "exact ACK consumes the original draft"
                );
                // SAFETY: Native failure buffers are also owned by this one result.
                unsafe { crate::vault_mobile_free(words.response) };
            }
        }
        call(6, [&[]; 8]);
    }

    #[test]
    fn replacement_lock_waits_for_detached_recovery_draft_destruction() {
        for release_event in [4, 5] {
            let _serial = crate::global_c_abi_test_guard();
            let draft = crate::vault_custody_create();
            assert_eq!(draft.status, VaultNativeStatus::Ok);
            let transition = crate::viewing_api::vault_session_transition;
            let original = transition(2, 0, 0);
            assert_eq!(original.status, VaultNativeStatus::Ok);
            let original_id = original.ticket;
            let (state, wake) = RETIREMENT_PAUSE.get_or_init(Default::default);
            *state.lock().unwrap() = RetirementPause {
                armed: true,
                ..RetirementPause::default()
            };
            let worker = std::thread::spawn(move || transition(3, 1, original_id).status);
            let paused = state.lock().unwrap();
            let (paused, timeout) = wake
                .wait_timeout_while(paused, Duration::from_secs(10), |state| !state.reached)
                .unwrap();
            let reached = !timeout.timed_out();
            drop(paused);
            let observed = std::panic::catch_unwind(|| {
                assert!(reached);
                assert!(workers_pending());
                assert!(!crate::vault_api::has_draft(Instant::now()));
                let words = crate::vault_custody_words(draft.lease);
                let status = words.status;
                // SAFETY: This failed ABI result is owned and released once.
                unsafe { crate::vault_mobile_free(words.response) };
                assert_eq!(status, VaultNativeStatus::InvalidLease);
                assert_eq!(
                    transition(release_event, 2, original_id).status,
                    VaultNativeStatus::Ok
                );
                let now = 3;
                let replacement = transition(2, now, 0);
                assert_eq!(replacement.status, VaultNativeStatus::Ok);
                assert_ne!(replacement.ticket, original_id);
                assert_eq!(
                    transition(3, now + 1, replacement.ticket).status,
                    VaultNativeStatus::Pending
                );
                assert_eq!(
                    transition(12, now + 1, replacement.ticket).status,
                    VaultNativeStatus::ViewingStale
                );
                assert_eq!(
                    crate::vault_custody_create().status,
                    VaultNativeStatus::Pending
                );
                (replacement.ticket, now)
            });
            state.lock().unwrap().released = true;
            wake.notify_all();
            let old_status = worker.join().unwrap();
            let (replacement, now) = observed.unwrap();
            assert_eq!(old_status, VaultNativeStatus::ViewingStale);
            assert!(!workers_pending());
            assert_eq!(
                transition(3, now + 2, replacement).status,
                VaultNativeStatus::Ok
            );
            assert_eq!(
                transition(12, now + 3, replacement).status,
                VaultNativeStatus::Ok
            );
        }
    }

    #[test]
    fn expired_executor_keeps_detached_recovery_draft_in_the_successor_drain() {
        let _serial = crate::global_c_abi_test_guard();
        let draft = crate::vault_custody_create();
        assert_eq!(draft.status, VaultNativeStatus::Ok);
        let transition = crate::viewing_api::vault_session_transition;
        let original = transition(2, 0, 0);
        assert_eq!(original.status, VaultNativeStatus::Ok);
        // Retain a real production-detached draft while its executor is idle
        // between polls; expiration must not mistake the empty Draft slot for drain.
        let retired = transition_gate().unwrap().invalidate_for_lock();
        assert!(workers_pending());
        assert_eq!(
            transition(3, 120_000, original.ticket).status,
            VaultNativeStatus::Expired
        );
        let replacement = transition(2, 120_001, 0);
        assert_eq!(replacement.status, VaultNativeStatus::Ok);
        assert_eq!(
            transition(3, 120_002, replacement.ticket).status,
            VaultNativeStatus::Pending
        );
        assert_eq!(
            transition(12, 120_003, replacement.ticket).status,
            VaultNativeStatus::ViewingStale
        );
        drop(retired);
        assert_eq!(
            transition(3, 120_004, replacement.ticket).status,
            VaultNativeStatus::Ok
        );
        let fresh = crate::vault_custody_create();
        assert_eq!(fresh.status, VaultNativeStatus::Ok);
        assert_eq!(
            transition(3, 120_005, original.ticket).status,
            VaultNativeStatus::ViewingStale
        );
        let words = crate::vault_custody_words(fresh.lease.clone());
        let status = words.status;
        // SAFETY: Release this exact result once, without exposing the word packet.
        unsafe { crate::vault_mobile_free(words.response) };
        assert_eq!(status, VaultNativeStatus::Ok);
        assert_eq!(
            crate::vault_custody_abort(fresh.lease),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn replacement_lock_waits_for_detached_staged_unlock_payload() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        call(6, [&[]; 8]);
        let _prepared = staged_action(&root, &added.doc, &added.counter, b"012345", 1, &[]);
        assert!(matches!(
            gate().unwrap().entry.as_ref(),
            Some((
                _,
                Entry::Prepared(Prepared {
                    publication: Publication::Open(..),
                    ..
                })
            ))
        ));
        assert!(!workers_pending());
        let transition = crate::viewing_api::vault_session_transition;
        let original = transition(2, 0, 0);
        assert_eq!(original.status, VaultNativeStatus::Ok);
        let (state, wake) = RETIREMENT_PAUSE.get_or_init(Default::default);
        *state.lock().unwrap() = RetirementPause {
            armed: true,
            ..RetirementPause::default()
        };
        let original_id = original.ticket;
        let worker = std::thread::spawn(move || transition(3, 1, original_id).status);
        let paused = state.lock().unwrap();
        let (paused, timeout) = wake
            .wait_timeout_while(paused, Duration::from_secs(10), |state| !state.reached)
            .unwrap();
        let reached = !timeout.timed_out();
        drop(paused);
        // Do not strand the paused worker if an assertion fails.
        let observed = std::panic::catch_unwind(|| {
            assert!(reached);
            assert!(gate().unwrap().entry.is_none());
            assert!(
                workers_pending(),
                "detached opened wallet still owns a drain claim"
            );
            assert_eq!(transition(4, 2, original_id).status, VaultNativeStatus::Ok);
            let replacement = transition(2, 3, 0);
            assert_eq!(replacement.status, VaultNativeStatus::Ok);
            assert_ne!(replacement.ticket, original_id);
            assert_eq!(
                transition(3, 4, replacement.ticket).status,
                VaultNativeStatus::Pending
            );
            assert_eq!(
                transition(12, 4, replacement.ticket).status,
                VaultNativeStatus::ViewingStale
            );
            replacement.ticket
        });
        state.lock().unwrap().released = true;
        wake.notify_all();
        let old_status = worker.join().unwrap();
        let replacement = observed.unwrap();
        assert_eq!(old_status, VaultNativeStatus::ViewingStale);
        assert!(!workers_pending());
        assert_eq!(transition(3, 5, replacement).status, VaultNativeStatus::Ok);
        assert_eq!(transition(12, 6, replacement).status, VaultNativeStatus::Ok);
        assert!(gate().unwrap().entry.is_none());
    }

    #[test]
    fn lock_waits_for_claimed_ack_material_outside_gate() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        call(6, [&[]; 8]);
        let now = clock();
        let reserved = call(
            2,
            [&root, &added.doc, &added.counter, &[], &[], &now, &[], &[1]],
        );
        let prepared = call(
            3,
            [
                &root,
                &added.doc,
                &reserved.counter,
                b"012345",
                &[],
                &now,
                &reserved.token,
                &[],
            ],
        );
        assert_eq!(prepared.code, PENDING);
        // Freeze at the actual claim boundary, before ACK begins deriving/publishing.
        let (worker, _, _, claimed) = claim(&prepared.token).unwrap();
        assert_eq!(
            call(6, [&[]; 8]).code,
            PENDING,
            "Lock must drain the detached ACK entropy owner"
        );
        drop(claimed);
        drop(worker);
        assert_eq!(call(6, [&[]; 8]).code, OK);
    }

    fn assert_poisoned_lock_drops_prepared_wallet(event: Option<u32>) {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        call(6, [&[]; 8]);
        let _prepared = staged_action(&root, &added.doc, &added.counter, b"012345", 1, &[]);
        assert!(matches!(
            gate().unwrap().entry.as_ref(),
            Some((
                _,
                Entry::Prepared(Prepared {
                    publication: Publication::Open(..) | Publication::Opening(..),
                    ..
                })
            ))
        ));
        let ticket = if event == Some(3) {
            let claim = crate::vault_session_transition(2, 0, 0);
            assert_eq!(claim.status, VaultNativeStatus::Ok);
            claim.ticket
        } else {
            0
        };
        crate::vault_api::poison_with_draft_for_test();
        let status = match event {
            Some(event) => crate::vault_session_transition(event, 1, ticket).status,
            None => selection::lock(),
        };
        assert_eq!(status, VaultNativeStatus::Internal);
        assert!(
            gate().unwrap().entry.is_none(),
            "failed Lock must drop the prepared decrypted wallet"
        );
        crate::vault_api::assert_draft_empty_for_test();
        assert!(crate::ensure_custody_healthy().is_err());
    }

    #[test]
    fn poisoned_lock_sync_drops_prepared_wallet() {
        assert_poisoned_lock_drops_prepared_wallet(None);
    }
    #[test]
    fn poisoned_lock_fence_drops_prepared_wallet() {
        assert_poisoned_lock_drops_prepared_wallet(Some(1));
    }
    #[test]
    fn poisoned_lock_claim_drops_prepared_wallet() {
        assert_poisoned_lock_drops_prepared_wallet(Some(2));
    }
    #[test]
    fn poisoned_lock_step_drops_prepared_wallet() {
        assert_poisoned_lock_drops_prepared_wallet(Some(3));
    }

    fn assert_poisoned_lock_gate_erases_viewing_and_recovery_draft(event: Option<u32>) {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        crate::install_viewing_for_test(material().as_slice());
        let draft = crate::vault_custody_create();
        assert_eq!(draft.status, VaultNativeStatus::Ok);
        assert_eq!(
            crate::vault_session_transition(1, 0, 0).status,
            VaultNativeStatus::Ok
        );
        let ticket = if event == Some(3) {
            let claim = crate::vault_session_transition(2, 0, 0);
            assert_eq!(claim.status, VaultNativeStatus::Ok);
            claim.ticket
        } else {
            0
        };
        assert!(
            std::panic::catch_unwind(|| {
                let _gate = GATE.get().unwrap().lock().unwrap();
                panic!("test-only wallet gate poison");
            })
            .is_err()
        );
        let status = match event {
            Some(event) => crate::vault_session_transition(event, 1, ticket).status,
            None => selection::lock(),
        };
        let viewing = crate::vault_viewing_status();
        // Restore only the test-owned poison after recording the real cleanup.
        // Other tests share this process; normal admission never clears it.
        GATE.get().unwrap().clear_poison();
        assert_eq!(status, VaultNativeStatus::Internal);
        assert_eq!(viewing, VaultNativeStatus::ViewingUnavailable);
        crate::vault_api::assert_draft_empty_for_test();
    }

    #[test]
    fn poisoned_lock_gate_still_erases_viewing_and_recovery_draft() {
        assert_poisoned_lock_gate_erases_viewing_and_recovery_draft(None);
    }

    #[test]
    fn poisoned_lock_gate_abi_step_erases_viewing_and_recovery_draft() {
        assert_poisoned_lock_gate_erases_viewing_and_recovery_draft(Some(3));
    }

    #[test]
    fn poisoned_lock_gate_abi_fence_erases_viewing_and_recovery_draft() {
        assert_poisoned_lock_gate_erases_viewing_and_recovery_draft(Some(1));
    }

    #[test]
    fn poisoned_lock_gate_abi_claim_erases_viewing_and_recovery_draft() {
        assert_poisoned_lock_gate_erases_viewing_and_recovery_draft(Some(2));
    }

    #[test]
    fn poisoned_lock_fence_and_claim_retire_registered_setup_without_erasing_its_debt() {
        use crate::viewing_api::private_work::{
            VAULT_WORK_RETIRE_LOCK, VAULT_WORK_SETUP, vault_work_begin, vault_work_end,
            vault_work_pending, vault_work_retirement,
        };
        for event in [1, 2] {
            let _serial = crate::global_c_abi_test_guard();
            call(6, [&[]; 8]);
            crate::install_viewing_for_test(material().as_slice());
            let setup = vault_work_begin(VAULT_WORK_SETUP);
            assert_ne!(setup, 0);
            assert_eq!(vault_work_retirement(setup), 0);
            assert!(
                std::panic::catch_unwind(|| {
                    let _gate = GATE.get().unwrap().lock().unwrap();
                    panic!("test-only wallet gate poison");
                })
                .is_err()
            );
            let status = crate::vault_session_transition(event, 0, 0).status;
            let retirement = vault_work_retirement(setup);
            let pending = vault_work_pending();
            let still_poisoned = GATE.get().unwrap().is_poisoned();
            // Only this fixture may clear its own poison after observations.
            GATE.get().unwrap().clear_poison();
            assert_eq!(status, VaultNativeStatus::Internal);
            assert!(still_poisoned);
            assert_eq!(retirement, VAULT_WORK_RETIRE_LOCK);
            assert_eq!(pending, 1 << VAULT_WORK_SETUP);
            assert_eq!(vault_work_end(setup), VaultNativeStatus::Ok);
        }
    }

    fn assert_failed_managed_lock_erases_gate_and_draft(failure: u8) {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        call(6, [&[]; 8]);
        let _prepared = staged_action(&root, &added.doc, &added.counter, b"012345", 1, &[]);
        assert!(gate().unwrap().entry.is_some());
        assert_eq!(crate::vault_custody_create().status, VaultNativeStatus::Ok);
        let claim = crate::vault_session_transition(2, if failure == 2 { u64::MAX } else { 0 }, 0);
        if failure == 3 {
            assert_eq!(claim.status, VaultNativeStatus::Ok);
            assert_eq!(
                crate::vault_session_transition(3, 1, claim.ticket + 1).status,
                VaultNativeStatus::ViewingStale
            );
            assert!(
                gate().unwrap().entry.is_some(),
                "A stale executor cannot erase the current executor's owner"
            );
            assert_eq!(
                crate::vault_session_transition(3, 2, claim.ticket).status,
                VaultNativeStatus::Ok
            );
            crate::vault_api::assert_draft_empty_for_test();
            return;
        }
        let status = if failure == 2 {
            claim.status
        } else {
            assert_eq!(claim.status, VaultNativeStatus::Ok);
            if failure == 0 {
                crate::viewing_api::owner()
                    .lock()
                    .unwrap()
                    .round
                    .set_worker_fault_for_test(true);
            }
            crate::vault_session_transition(3, if failure == 1 { 120_000 } else { 1 }, claim.ticket)
                .status
        };
        assert_eq!(
            status,
            if failure == 1 {
                VaultNativeStatus::Expired
            } else {
                VaultNativeStatus::Internal
            }
        );
        assert!(
            gate().unwrap().entry.is_none(),
            "A failed managed Lock must erase prepared Gate authorization"
        );
        crate::vault_api::assert_draft_empty_for_test();
        let state = crate::vault_session_transition(8, 120_001, 0);
        assert_ne!(
            state.flags & 1,
            0,
            "A failed Lock retains its admission fence"
        );
        if failure == 0 {
            assert!(
                crate::viewing_api::owner()
                    .lock()
                    .unwrap()
                    .round
                    .worker_faulted()
            );
            assert_ne!(
                crate::vault_session_transition(12, 120_001, claim.ticket).status,
                VaultNativeStatus::Ok
            );
            let retry = crate::vault_session_transition(2, 120_002, 0);
            assert_eq!(retry.status, VaultNativeStatus::Ok);
            assert_eq!(
                crate::vault_session_transition(3, 120_003, retry.ticket).status,
                VaultNativeStatus::Internal
            );
        }
    }

    #[test]
    fn failed_managed_lock_round_preflight_erases_gate_and_draft() {
        assert_failed_managed_lock_erases_gate_and_draft(0);
    }

    #[test]
    fn failed_managed_lock_expiry_erases_gate_and_draft() {
        assert_failed_managed_lock_erases_gate_and_draft(1);
    }

    #[test]
    fn failed_managed_lock_claim_overflow_erases_gate_and_draft() {
        assert_failed_managed_lock_erases_gate_and_draft(2);
    }

    #[test]
    fn failed_managed_lock_stale_step_preserves_the_current_executor() {
        assert_failed_managed_lock_erases_gate_and_draft(3);
    }

    #[test]
    fn addition_entry_occupied_store_cannot_reserve_without_a_claimed_permission() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        call(6, [&[]; 8]);
        let now = clock();
        let refused = call(
            2,
            [&root, &added.doc, &added.counter, &[], &[], &now, &[], &[6]],
        );
        assert_eq!(refused.code, STALE);
        assert!(refused.counter.is_empty());
        assert!(refused.extra.is_empty());
        assert_eq!(call(18, [&[]; 8]).code, STALE);
        call(6, [&[]; 8]);
    }

    #[test]
    fn addition_entry_pending_permission_requires_claim_before_reservation() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        assert_eq!(call(17, [&[]; 8]).code, OK);
        let now = clock();
        let unclaimed = call(
            2,
            [&root, &added.doc, &added.counter, &[], &[], &now, &[], &[6]],
        );
        assert_eq!(unclaimed.code, STALE);
        assert!(unclaimed.counter.is_empty());
        assert!(unclaimed.token.iter().all(|byte| *byte == 0));
        assert_eq!(call(18, [&[]; 8]).code, OK);
        let claimed = call(
            2,
            [&root, &added.doc, &added.counter, &[], &[], &now, &[], &[6]],
        );
        assert_eq!(claimed.code, OK);
        assert_eq!(call(18, [&[]; 8]).code, STALE);
        call(6, [&[]; 8]);
        assert_eq!(call(18, [&[]; 8]).code, STALE);
    }

    #[test]
    fn addition_entry_transfers_once_and_preserves_the_admitted_duplicate_retry() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        assert_eq!(call(17, [&[]; 8]).code, OK);
        assert_eq!(call(13, [&[]; 8]).code, STALE);
        assert_eq!(call(17, [&[]; 8]).code, STALE);
        assert_eq!(call(18, [&[]; 8]).code, OK);
        assert_eq!(call(18, [&[]; 8]).code, STALE);
        let (charged, duplicate) = round(&root, &added.doc, &added.counter, b"012345", &[], 6, &[]);
        assert_eq!(duplicate.code, DUPLICATE);
        assert_eq!(charged.doc, added.doc);
        assert_ne!(charged.counter, added.counter);
        let (_, done) = round(
            &root,
            &charged.doc,
            &charged.counter,
            b"123456",
            material().as_slice(),
            6,
            &[],
        );
        assert_eq!(done.code, OK);
        assert_eq!(call(18, [&[]; 8]).code, STALE);
        assert_eq!(call(13, [&[]; 8]).code, OK);
        call(6, [&[]; 8]);
    }

    #[test]
    fn recovery_pin_check_charges_once_without_a_draft_and_retires_with_its_owner() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        admit_next_addition();
        let now = clock();
        let check = |counter: &[u8], pin: &[u8]| {
            let reserved = call(
                2,
                [&root, &added.doc, counter, &[], &[], &now, &[], &[6, 1]],
            );
            assert_eq!(reserved.code, OK);
            let settled = call(
                3,
                [
                    &root,
                    &added.doc,
                    &reserved.counter,
                    pin,
                    &[],
                    &now,
                    &reserved.token,
                    &[],
                ],
            );
            assert_eq!(settled.code, PENDING);
            assert_eq!(settled.doc, added.doc);
            assert_ne!(settled.counter, counter);
            let grant = call(
                4,
                [
                    &[],
                    &settled.doc,
                    &settled.counter,
                    &[],
                    &[],
                    &[],
                    &settled.token,
                    &[],
                ],
            );
            (settled, grant)
        };
        let (charged, duplicate) = check(&added.counter, b"012345");
        assert_eq!(duplicate.code, DUPLICATE);
        assert_eq!(duplicate.token, EMPTY_TOKEN);
        let (_, grant) = check(&charged.counter, b"123456");
        assert_eq!(grant.code, OK);
        assert_ne!(grant.token, EMPTY_TOKEN);
        expire_pending(Instant::now() + Duration::from_secs(10_000)).unwrap();
        {
            let gate = gate().unwrap();
            assert_eq!(
                &gate.addition.as_ref().unwrap().0.bytes[..],
                grant.token.as_slice()
            );
            assert!(gate.entry.is_none());
        }
        assert_eq!(call(6, [&[]; 8]).code, OK);
        assert!(gate().unwrap().addition.is_none());
        assert_eq!(call(18, [&[]; 8]).code, STALE);
    }

    #[test]
    fn cancelled_addition_yields_only_one_fresh_keyless_attempt() {
        let _serial = crate::global_c_abi_test_guard();
        for taken in [false, true] {
            call(6, [&[]; 8]);
            let root = call(0, [&[]; 8]).extra;
            let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
            let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
            assert_eq!(done.code, OK);
            assert_eq!(call(17, [&[]; 8]).code, OK);
            let attempt = call(18, [&[]; 8]);
            assert_eq!(attempt.code, OK);
            assert_eq!(attempt.extra.len(), 8);
            if taken {
                let now = clock();
                let reserved = call(
                    2,
                    [
                        &root,
                        &added.doc,
                        &added.counter,
                        &[],
                        &[],
                        &now,
                        &[],
                        &[6, 1],
                    ],
                );
                assert_eq!(reserved.code, OK);
                assert_eq!(
                    call(
                        26,
                        [&[], &added.doc, &[], &[], &[], &[], &attempt.extra, &[]]
                    )
                    .code,
                    PENDING
                );
                assert_eq!(
                    call(10, [&[], &[], &[], &[], &[], &[], &reserved.token, &[]]).code,
                    OK
                );
            }
            assert_eq!(
                call(
                    26,
                    [&[], &added.doc, &[], &[], &[], &[], &attempt.extra, &[]]
                )
                .code,
                OK
            );
            assert_eq!(
                call(
                    26,
                    [&[], &added.doc, &[], &[], &[], &[], &attempt.extra, &[]]
                )
                .code,
                STALE
            );
            assert_eq!(call(13, [&[]; 8]).code, STALE);
            assert_eq!(call(15, [&[]; 8]).code, STALE);
            let successor = call(18, [&[]; 8]);
            assert_eq!(successor.code, OK);
            assert_ne!(successor.extra, attempt.extra);
            assert_eq!(
                call(
                    26,
                    [&[], &added.doc, &[], &[], &[], &[], &attempt.extra, &[]]
                )
                .code,
                STALE
            );
            assert_eq!(call(18, [&[]; 8]).code, STALE);
            assert_eq!(
                call(
                    26,
                    [&[], &added.doc, &[], &[], &[], &[], &successor.extra, &[]]
                )
                .code,
                OK
            );
        }
        call(6, [&[]; 8]);
    }

    #[test]
    fn addition_renewal_waits_for_draft_and_workers_and_cannot_survive_lock() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        assert_eq!(call(17, [&[]; 8]).code, OK);
        let attempt = call(18, [&[]; 8]);
        let renew = || {
            call(
                26,
                [&[], &added.doc, &[], &[], &[], &[], &attempt.extra, &[]],
            )
            .code
        };
        let draft = crate::vault_api::vault_custody_create();
        assert_eq!(draft.status, VaultNativeStatus::Ok);
        assert_eq!(renew(), PENDING);
        assert_eq!(
            crate::vault_api::vault_custody_abort(draft.lease),
            VaultNativeStatus::Ok
        );
        let worker = Worker::begin();
        assert_eq!(renew(), PENDING);
        drop(worker);
        assert_eq!(call(6, [&[]; 8]).code, OK);
        assert_eq!(renew(), STALE);
        assert_eq!(call(18, [&[]; 8]).code, STALE);
    }

    #[test]
    fn invalid_document_revokes_only_its_exact_addition_retry() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (_, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        assert_eq!(call(17, [&[]; 8]).code, OK);
        let attempt = call(18, [&[]; 8]);
        assert_eq!(
            call(26, [&[], &[], &[], &[], &[], &[], &attempt.extra, &[]]).code,
            STORAGE
        );
        assert_eq!(call(18, [&[]; 8]).code, STALE);
        call(6, [&[]; 8]);
    }

    #[test]
    fn addition_entry_is_untimed_but_lock_revokes_pending_and_claimed_permission() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let mut counter = added.counter;
        for claim in [false, true] {
            assert_eq!(call(17, [&[]; 8]).code, OK);
            expire_pending(Instant::now() + Duration::from_secs(10_000)).unwrap();
            if claim {
                assert_eq!(call(18, [&[]; 8]).code, OK);
            }
            assert_eq!(call(6, [&[]; 8]).code, OK);
            assert_eq!(call(18, [&[]; 8]).code, STALE);
            let (opened, reopened) = round(&root, &added.doc, &counter, b"012345", &[], 1, &[]);
            assert_eq!(reopened.code, OK);
            counter = opened.counter;
        }
        call(6, [&[]; 8]);
    }

    #[test]
    fn addition_entry_waits_for_the_exact_old_read_and_lock_revokes_its_drain() {
        let _serial = crate::global_c_abi_test_guard();
        for cancel in [false, true] {
            call(6, [&[]; 8]);
            let root = call(0, [&[]; 8]).extra;
            let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
            let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
            assert_eq!(done.code, OK);
            let document = VaultDocument::open(
                &RootRecord::from_protected_record(&root).unwrap(),
                &added.doc,
            )
            .unwrap();
            let read = selection::read_selected(&document).unwrap();
            assert_eq!(call(17, [&[]; 8]).code, PENDING);
            assert_eq!(call(18, [&[]; 8]).code, STALE);
            assert_eq!(call(13, [&[]; 8]).code, STALE);
            if cancel {
                assert_eq!(call(6, [&[]; 8]).code, PENDING);
            }
            drop(read);
            if cancel {
                assert_eq!(call(6, [&[]; 8]).code, OK);
                assert_eq!(call(17, [&[]; 8]).code, STALE);
                assert_eq!(call(18, [&[]; 8]).code, STALE);
            } else {
                assert_eq!(call(17, [&[]; 8]).code, OK);
                assert_eq!(call(18, [&[]; 8]).code, OK);
            }
            call(6, [&[]; 8]);
        }
    }

    #[test]
    fn addition_entry_refuses_nonempty_fields_and_new_selection_revokes_permission() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        for command in [17, 18] {
            for index in 0..8 {
                let mut fields: [&[u8]; 8] = [&[]; 8];
                fields[index] = &[1];
                assert_eq!(call(command, fields).code, INVALID);
                assert_eq!(call(13, [&[]; 8]).code, OK);
            }
        }
        assert_eq!(call(17, [&[]; 8]).code, OK);
        let attempt = call(18, [&[]; 8]);
        assert_eq!(attempt.code, OK);
        let (_, reopened) = round(&root, &added.doc, &added.counter, b"012345", &[], 1, &[]);
        assert_eq!(reopened.code, OK);
        assert_eq!(call(18, [&[]; 8]).code, STALE);
        assert_eq!(
            call(
                26,
                [&[], &added.doc, &[], &[], &[], &[], &attempt.extra, &[]]
            )
            .code,
            STALE
        );
        assert_eq!(call(13, [&[]; 8]).code, OK);
        call(6, [&[]; 8]);
    }

    #[test]
    fn addition_entry_preserves_active_hidden_support_but_refuses_pending_hidden() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let begun = crate::vault_passphrase_context_begin();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        // SAFETY: Only these fixed public fixture bytes are supplied for this bounded call.
        assert_eq!(
            unsafe {
                crate::vault_passphrase_context_submit(
                    begun.context.clone(),
                    b"hidden".as_ptr(),
                    6,
                    b"hidden".as_ptr(),
                    6,
                )
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(call(17, [&[]; 8]).code, STALE);
        let selected = call(
            5,
            [
                &root,
                &added.doc,
                &[],
                &[],
                &[],
                &[],
                &begun.context.bytes,
                &[],
            ],
        );
        assert_eq!(selected.code, OK);
        // SAFETY: The native owned public-fixture packet remains live throughout preparation.
        assert_eq!(
            unsafe {
                crate::vault_custody_passphrase_context_prepare(
                    begun.context.clone(),
                    selected.extra.as_ptr(),
                    selected.extra.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        drop(selected);
        assert_eq!(
            crate::vault_passphrase_context_commit(begun.context),
            VaultNativeStatus::Ok
        );
        admit_next_addition();
        assert_eq!(call(13, [&[]; 8]).code, STALE);
        let (_, done) = round(
            &root,
            &added.doc,
            &added.counter,
            b"123456",
            material().as_slice(),
            6,
            &[],
        );
        assert_eq!(done.code, OK);
        assert_eq!(call(13, [&[]; 8]).code, OK);
        call(6, [&[]; 8]);
    }

    #[test]
    fn native_add_change_delete_use_durable_acks_and_fresh_root_reads() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        assert_eq!(root.len(), 64);
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (mut added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let now = clock();
        assert_eq!(
            call(
                8,
                [&root, &added.doc, &added.counter, &[], &[], &now, &[], &[]]
            )
            .code,
            OK
        );
        let mut corrupt_counter = added.counter.clone();
        corrupt_counter[20] ^= 1;
        assert_eq!(
            call(
                8,
                [
                    &root,
                    &added.doc,
                    &corrupt_counter,
                    &[],
                    &[],
                    &now,
                    &[],
                    &[]
                ]
            )
            .code,
            OK
        );
        let mut intent = [23; 33];
        intent[0] = 1;
        let session = call(15, [&[]; 8]).extra;
        let (authorized, grant) = reauthorize(
            &root,
            &added.doc,
            &added.counter,
            b"012345",
            &intent,
            &session,
        );
        assert_eq!(grant.code, OK);
        added.counter = authorized.counter;
        let read = call(
            5,
            [&root, &added.doc, &[], &[], &intent, &[], &[], &grant.token],
        );
        assert_eq!(read.code, OK);
        assert!(read.extra.as_slice() == material().as_slice());
        let (old, auth) = round(&root, &added.doc, &added.counter, b"012345", &[], 3, &[]);
        assert_eq!(auth.code, OK);
        let (changed, done) = round(
            &root,
            &old.doc,
            &old.counter,
            b"123456",
            &[],
            4,
            &auth.token,
        );
        assert_eq!(done.code, OK);
        let (wrong, refused) = round(
            &root,
            &changed.doc,
            &changed.counter,
            b"012345",
            &[],
            5,
            &[],
        );
        assert_eq!(refused.code, MISMATCH);
        assert_eq!(wrong.doc, changed.doc);
        let (removed, done) = round(&root, &wrong.doc, &wrong.counter, b"123456", &[], 5, &[]);
        assert_eq!(done.code, OK);
        let doc = VaultDocument::open(
            &RootRecord::from_protected_record(&root).unwrap(),
            &removed.doc,
        )
        .unwrap();
        assert_eq!(doc.occupied(), 0);
        assert!(selection::begin_action().is_err());
        call(6, [&[]; 8]);
    }
    fn staged_action(
        root: &[u8],
        doc: &[u8],
        counter: &[u8],
        pin: &[u8],
        kind: u8,
        auth: &[u8],
    ) -> Reply {
        let now = clock();
        let reserved = call(2, [root, doc, counter, &[], &[], &now, auth, &[kind]]);
        assert_eq!(reserved.code, OK);
        let prepared = call(
            3,
            [
                root,
                doc,
                &reserved.counter,
                pin,
                &[],
                &now,
                &reserved.token,
                &[],
            ],
        );
        assert_eq!(prepared.code, PENDING);
        prepared
    }

    #[test]
    fn draining_removal_cancel_or_wrong_command_cleans_exact_transition() {
        let _serial = crate::global_c_abi_test_guard();
        for command in [10, 3, 4] {
            call(6, [&[]; 8]);
            let root = call(0, [&[]; 8]).extra;
            let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
            let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
            assert_eq!(done.code, OK);
            let document = VaultDocument::open(
                &RootRecord::from_protected_record(&root).unwrap(),
                &added.doc,
            )
            .unwrap();
            let read = selection::read_selected(&document).unwrap();
            let staged = staged_action(&root, &added.doc, &added.counter, b"012345", 5, &[]);
            let pending = call(
                4,
                [
                    &[],
                    &staged.doc,
                    &staged.counter,
                    &[],
                    &[],
                    &[],
                    &staged.token,
                    &[],
                ],
            );
            assert_eq!(pending.code, PENDING);
            let stopped = call(command, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
            if command == 4 {
                assert_eq!(
                    stopped.code, STORAGE,
                    "bad readback of a possible committed removal must fail closed"
                );
            } else {
                assert_eq!(stopped.code, PENDING);
            }
            drop(read);
            let cleaned = call(10, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
            assert_eq!(cleaned.code, OK);
            assert!(
                selection::begin_setup().is_ok(),
                "discarded removal must not leave transition set"
            );
        }
        call(6, [&[]; 8]);
    }

    #[test]
    fn next_abi_access_finishes_a_cancelled_keyless_drain_after_worker_release() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let document = VaultDocument::open(
            &RootRecord::from_protected_record(&root).unwrap(),
            &added.doc,
        )
        .unwrap();
        let read = selection::read_selected(&document).unwrap();
        let staged = staged_action(&root, &added.doc, &added.counter, b"012345", 5, &[]);
        assert_eq!(
            call(
                4,
                [
                    &[],
                    &staged.doc,
                    &staged.counter,
                    &[],
                    &[],
                    &[],
                    &staged.token,
                    &[]
                ]
            )
            .code,
            PENDING
        );
        assert_eq!(
            call(10, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]).code,
            PENDING
        );
        assert!(matches!(
            gate().unwrap().entry,
            Some((_, Entry::Cancelling(_)))
        ));
        assert_eq!(
            call(7, [&[], &added.doc, &[], &[], &[], &[], &[], &[]]).code,
            OK
        );
        assert!(matches!(
            gate().unwrap().entry,
            Some((_, Entry::Cancelling(_)))
        ));
        drop(read);
        // The original cancel callback can be gone; ordinary admission polls its exact ticket.
        assert_eq!(
            call(7, [&[], &added.doc, &[], &[], &[], &[], &[], &[]]).code,
            OK
        );
        assert!(gate().unwrap().entry.is_none());
        assert!(selection::begin_setup().is_ok());
        call(6, [&[]; 8]);
    }

    #[test]
    fn capacity_command_returns_only_a_full_boolean() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let mut document = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let mut counter = Vec::new();
        for (index, passcode) in [b"100000", b"200000", b"300000", b"400000", b"500000"]
            .into_iter()
            .enumerate()
        {
            if index != 0 {
                admit_next_addition();
            }
            let (prepared, done) = round(
                &root,
                &document,
                &counter,
                passcode,
                material().as_slice(),
                6,
                &[],
            );
            assert_eq!(done.code, OK);
            document = prepared.doc;
            counter = prepared.counter;
            let hint = call(16, [&[], &document, &[], &[], &[], &[], &[], &[]]);
            assert_eq!(hint.code, OK);
            assert_eq!(hint.extra.as_slice(), &[u8::from(index == 4)]);
        }
        call(6, [&[]; 8]);
    }

    #[test]
    fn exact_unchanged_document_abort_preserves_selection_without_refunding_counter() {
        let _serial = crate::global_c_abi_test_guard();
        for removal in [false, true] {
            call(6, [&[]; 8]);
            let root = call(0, [&[]; 8]).extra;
            let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
            let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
            assert_eq!(done.code, OK);
            let staged = if removal {
                staged_action(&root, &added.doc, &added.counter, b"012345", 5, &[])
            } else {
                call(
                    12,
                    [
                        &root,
                        &added.doc,
                        &added.counter,
                        &[],
                        b"Public fixture",
                        &clock(),
                        &call(15, [&[]; 8]).extra,
                        &[2],
                    ],
                )
            };
            assert_eq!(staged.code, PENDING);
            let mut settled_counter = staged.counter.clone();
            // Native provides this only while its writer owns exact unchanged disk readback.
            let closed = call(
                10,
                [&[], &added.doc, &[], &[], &[], &[], &staged.token, &[]],
            );
            assert_eq!(closed.code, OK);
            assert!(selection::begin_action().is_ok());
            assert_selected_payload_readable(&root, &added.doc, &mut settled_counter);
            assert_eq!(call(13, [&[]; 8]).code, OK);
            let (removed, done) =
                round(&root, &added.doc, &settled_counter, b"012345", &[], 5, &[]);
            assert_eq!(done.code, OK);
            assert_eq!(
                call(7, [&[], &removed.doc, &[], &[], &[], &[], &[], &[]])
                    .extra
                    .as_slice(),
                &[0]
            );
        }
        call(6, [&[]; 8]);
    }

    #[test]
    fn mismatched_unwritten_abort_proof_locks_and_reports_storage() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let staged = staged_action(&root, &added.doc, &added.counter, b"012345", 5, &[]);
        let closed = call(
            10,
            [&[], &staged.doc, &[], &[], &[], &[], &staged.token, &[]],
        );
        assert_eq!(closed.code, STORAGE);
        assert!(selection::begin_action().is_err());
        call(6, [&[]; 8]);
    }

    #[test]
    fn pre_ack_mutation_cancel_and_wrong_stage_lock_the_old_selection() {
        let _serial = crate::global_c_abi_test_guard();
        for command in [10, 3] {
            for removal in [false, true] {
                call(6, [&[]; 8]);
                let root = call(0, [&[]; 8]).extra;
                let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
                let (added, done) =
                    round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
                assert_eq!(done.code, OK);
                let staged = if removal {
                    staged_action(&root, &added.doc, &added.counter, b"012345", 5, &[])
                } else {
                    call(
                        12,
                        [
                            &root,
                            &added.doc,
                            &added.counter,
                            &[],
                            b"Public fixture",
                            &clock(),
                            &call(15, [&[]; 8]).extra,
                            &[2],
                        ],
                    )
                };
                assert_eq!(staged.code, PENDING);
                assert!(staged.doc != added.doc);
                // Native may already have published these bytes before cancel reaches Rust.
                let failed = call(command, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
                assert_eq!(
                    failed.code, STORAGE,
                    "post-write status cannot be harmless cancellation"
                );
                assert!(
                    selection::begin_action().is_err(),
                    "a former selected key must be invalidated"
                );
                assert!(call(5, [&root, &added.doc, &[], &[], &[], &[], &[], &[]]).code != OK);
            }
        }
        call(6, [&[]; 8]);
    }

    #[test]
    fn late_changed_publication_failure_locks_old_selected_key() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let staged = call(
            12,
            [
                &root,
                &added.doc,
                &added.counter,
                &[],
                b"Public fixture",
                &clock(),
                &call(15, [&[]; 8]).extra,
                &[2],
            ],
        );
        assert_eq!(staged.code, PENDING);
        // Simulate a post-write owner revocation without the caller's later full Lock.
        selection::revoke_action_epoch_for_test();
        let failed = call(
            4,
            [
                &[],
                &staged.doc,
                &staged.counter,
                &[],
                &[],
                &[],
                &staged.token,
                &[],
            ],
        );
        assert_eq!(failed.code, STALE);
        assert!(
            selection::begin_action().is_err(),
            "old key must not survive a committed publication failure"
        );
        assert!(call(13, [&[]; 8]).code != OK);
        call(6, [&[]; 8]);
    }

    #[test]
    fn wrong_new_pin_authorization_token_does_not_consume_the_real_one() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let (old, auth) = round(&root, &added.doc, &added.counter, b"012345", &[], 3, &[]);
        let now = clock();
        let wrong = call(
            2,
            [
                &root,
                &old.doc,
                &old.counter,
                &[],
                &[],
                &now,
                &[9; 32],
                &[4],
            ],
        );
        assert_eq!(wrong.code, STALE);
        let (_, done) = round(
            &root,
            &old.doc,
            &old.counter,
            b"123456",
            &[],
            4,
            &auth.token,
        );
        assert_eq!(done.code, OK);
        call(6, [&[]; 8]);
    }

    #[test]
    fn duplicate_change_retry_preserves_the_original_authorization_deadline() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (first, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        admit_next_addition();
        let (second, done) = round(
            &root,
            &first.doc,
            &first.counter,
            b"123456",
            material().as_slice(),
            6,
            &[],
        );
        assert_eq!(done.code, OK);
        let (authorized, authorization) =
            round(&root, &second.doc, &second.counter, b"123456", &[], 3, &[]);
        assert_eq!(authorization.code, OK);
        let original_deadline = gate().unwrap().change.as_ref().unwrap().1.deadline;

        let (unchanged, duplicate) = round(
            &root,
            &authorized.doc,
            &authorized.counter,
            b"012345",
            &[],
            4,
            &authorization.token,
        );
        assert_eq!(duplicate.code, DUPLICATE);
        assert_eq!(unchanged.doc, authorized.doc);
        assert_eq!(
            gate().unwrap().change.as_ref().unwrap().1.deadline,
            original_deadline
        );

        let now = clock();
        let reserved = call(
            2,
            [
                &root,
                &unchanged.doc,
                &unchanged.counter,
                &[],
                &[],
                &now,
                &duplicate.token,
                &[4],
            ],
        );
        assert_eq!(reserved.code, OK);
        let active_gate = gate().unwrap();
        assert_eq!(active_gate.entry_deadline, Some(original_deadline));
        assert!(matches!(
            active_gate.entry.as_ref(),
            Some((_, Entry::Reserved(Reserved {
                operation: Operation::Change(Authorization { deadline, .. }),
                ..
            }))) if *deadline == original_deadline
        ));
        drop(active_gate);
        expire_pending(original_deadline).unwrap();
        assert!(gate().unwrap().entry.is_none());
        call(6, [&[]; 8]);
    }

    #[test]
    fn expired_authorizations_do_not_block_a_fresh_reservation() {
        let _serial = crate::global_c_abi_test_guard();
        for kind in [3, 6] {
            call(6, [&[]; 8]);
            let root = call(0, [&[]; 8]).extra;
            let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
            let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
            assert_eq!(done.code, OK);
            if kind == 6 {
                admit_next_addition();
            }
            let (prepared, _) = if kind == 6 {
                // Authorize only; do not stage the material or consume an original draft.
                let staged = staged_action(&root, &added.doc, &added.counter, b"123456", 6, &[]);
                let auth = call(
                    4,
                    [
                        &[],
                        &staged.doc,
                        &staged.counter,
                        &[],
                        &[],
                        &[],
                        &staged.token,
                        &[],
                    ],
                );
                assert_eq!(auth.code, OK);
                (staged, auth)
            } else {
                round(&root, &added.doc, &added.counter, b"012345", &[], 3, &[])
            };
            {
                let mut gate = gate().unwrap();
                if let Some((_, auth)) = gate.change.as_mut() {
                    auth.deadline = Instant::now();
                }
                if let Some((_, auth)) = gate.addition.as_mut() {
                    auth.deadline = Some(Instant::now());
                }
            }
            let now = clock();
            let next = call(
                2,
                [
                    &root,
                    &prepared.doc,
                    &prepared.counter,
                    &[],
                    &[],
                    &now,
                    &[],
                    &[kind],
                ],
            );
            if kind == 6 {
                assert_eq!(
                    next.code, STALE,
                    "an expired native add cannot recreate setup authority"
                );
                let (opened, unlocked) = round(
                    &root,
                    &prepared.doc,
                    &prepared.counter,
                    b"012345",
                    &[],
                    1,
                    &[],
                );
                assert_eq!(unlocked.code, OK, "expiry must not hold the admission gate");
                admit_next_addition();
                let renewed = call(
                    2,
                    [
                        &root,
                        &opened.doc,
                        &opened.counter,
                        &[],
                        &[],
                        &now,
                        &[],
                        &[6],
                    ],
                );
                assert_eq!(renewed.code, OK);
            } else {
                assert_eq!(
                    next.code, OK,
                    "expired authorization must not hold admission"
                );
            }
        }
        call(6, [&[]; 8]);
    }

    #[test]
    fn presentation_input_errors_use_invalid_outcome_without_locking_wallet() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let bad = call(
            12,
            [
                &root,
                &added.doc,
                &added.counter,
                &[],
                b"name\t",
                &clock(),
                &call(15, [&[]; 8]).extra,
                &[2],
            ],
        );
        assert_eq!(bad.code, INVALID);
        assert_selected_payload_readable(&root, &added.doc, &mut added.counter.clone());
        assert_eq!(call(13, [&[]; 8]).code, OK);
        call(6, [&[]; 8]);
    }

    #[test]
    fn native_lock_and_inexact_readback_never_publish_wallet_material() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        call(6, [&[]; 8]);
        let prepared = staged_action(&root, &added.doc, &added.counter, b"012345", 1, &[]);
        assert!(
            matches!(
                gate().unwrap().entry.as_ref(),
                Some((
                    _,
                    Entry::Prepared(Prepared {
                        publication: Publication::Open(..),
                        ..
                    })
                ))
            ),
            "the ABI reached a real opened entropy owner, not a duplicate check"
        );
        let wrong = call(
            4,
            [&[], &prepared.doc, &[], &[], &[], &[], &prepared.token, &[]],
        );
        assert_eq!(wrong.code, STORAGE);
        assert!(selection::begin_action().is_err());
        let prepared = staged_action(&root, &added.doc, &prepared.counter, b"012345", 1, &[]);
        assert!(matches!(
            gate().unwrap().entry.as_ref(),
            Some((
                _,
                Entry::Prepared(Prepared {
                    publication: Publication::Open(..),
                    ..
                })
            ))
        ));
        call(6, [&[]; 8]);
        let stale = call(
            4,
            [
                &[],
                &prepared.doc,
                &prepared.counter,
                &[],
                &[],
                &[],
                &prepared.token,
                &[],
            ],
        );
        assert_eq!(stale.code, STALE);
        assert!(selection::begin_action().is_err());
    }

    #[test]
    fn cross_wallet_pin_cannot_remove_selected_or_become_its_new_pin() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (first, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        admit_next_addition();
        let (second, done) = round(
            &root,
            &first.doc,
            &first.counter,
            b"123456",
            material().as_slice(),
            6,
            &[],
        );
        assert_eq!(done.code, OK);
        let second_binding = call(13, [&[]; 8]).extra;
        call(6, [&[]; 8]);
        let (opened, done) = round(&root, &second.doc, &second.counter, b"012345", &[], 1, &[]);
        assert_eq!(done.code, OK);
        let first_binding = call(13, [&[]; 8]).extra;
        assert!(first_binding.as_slice() != second_binding.as_slice());
        let now = clock();
        for kind in [3, 5] {
            assert_eq!(
                call(
                    2,
                    [
                        &root,
                        &first.doc,
                        &opened.counter,
                        &[],
                        &[],
                        &now,
                        &[],
                        &[kind]
                    ]
                )
                .code,
                STALE,
                "an old document cannot authorize a current selected slot"
            );
        }
        assert_eq!(
            call(5, [&root, &first.doc, &[], &[], &[], &[], &[], &[]]).code,
            STALE
        );
        assert_eq!(
            call(
                12,
                [
                    &root,
                    &first.doc,
                    &opened.counter,
                    &[],
                    b"Public fixture",
                    &clock(),
                    &[],
                    &[2]
                ]
            )
            .code,
            STALE
        );

        let now = clock();
        assert_eq!(
            call(
                2,
                [
                    &root,
                    &opened.doc,
                    &opened.counter,
                    &[],
                    &[],
                    &now,
                    &[],
                    &[1]
                ]
            )
            .code,
            STALE,
            "two wallets must not be selected simultaneously"
        );
        let (wrong, denied) = round(&root, &opened.doc, &opened.counter, b"123456", &[], 5, &[]);
        assert_eq!(denied.code, MISMATCH);
        assert!(wrong.doc == opened.doc);
        assert!(call(13, [&[]; 8]).extra.as_slice() == first_binding.as_slice());
        let (old, auth) = round(&root, &wrong.doc, &wrong.counter, b"012345", &[], 3, &[]);
        let (duplicate, retry) = round(
            &root,
            &old.doc,
            &old.counter,
            b"123456",
            &[],
            4,
            &auth.token,
        );
        assert_eq!(retry.code, DUPLICATE);
        assert!(duplicate.doc == old.doc);
        let (_, done) = round(
            &root,
            &duplicate.doc,
            &duplicate.counter,
            b"234567",
            &[],
            4,
            &retry.token,
        );
        assert_eq!(done.code, OK);
        assert!(call(13, [&[]; 8]).extra.as_slice() == first_binding.as_slice());
        call(6, [&[]; 8]);
    }

    #[test]
    fn full_capacity_is_terminal_for_the_unused_native_draft() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let mut doc = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let mut counter = Vec::new();
        for (index, pin) in [b"012345", b"123456", b"234567", b"345678", b"456789"]
            .into_iter()
            .enumerate()
        {
            if index != 0 {
                admit_next_addition();
            }
            let (added, done) = round(&root, &doc, &counter, pin, material().as_slice(), 6, &[]);
            assert_eq!(done.code, OK);
            doc = added.doc;
            counter = added.counter;
        }
        assert_eq!(call(17, [&[]; 8]).code, OK);
        let attempt = call(18, [&[]; 8]);
        assert_eq!(attempt.code, OK);
        assert_eq!(
            call(26, [&[], &doc, &[], &[], &[], &[], &attempt.extra, &[]]).code,
            FULL
        );
        assert_eq!(call(18, [&[]; 8]).code, STALE);
        let (opened, done) = round(&root, &doc, &counter, b"456789", &[], 1, &[]);
        assert_eq!(done.code, OK);
        counter = opened.counter;
        admit_next_addition();
        let mut words = [0; 48];
        words[47] = 102;
        // SAFETY: Public BIP39 fixture indices, exactly 48 immutable bytes.
        let draft = unsafe { crate::vault_custody_restore(words.as_ptr(), words.len()) };
        assert_eq!(draft.status, VaultNativeStatus::Ok);
        assert!(crate::vault_api::has_draft(Instant::now()));
        let (_, full) = round(&root, &doc, &counter, b"567890", &[], 6, &[]);
        assert_eq!(full.code, FULL);
        assert!(
            !crate::vault_api::has_draft(Instant::now()),
            "full capacity must discard only the unused setup draft"
        );
        call(6, [&[]; 8]);
    }

    #[test]
    fn staged_unlock_entropy_expires_before_the_next_abi_call() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        call(6, [&[]; 8]);
        let staged = staged_action(&root, &added.doc, &added.counter, b"012345", 1, &[]);
        assert!(gate().unwrap().entry.is_some());
        gate().unwrap().entry_deadline = Some(Instant::now());
        assert_eq!(
            call(
                4,
                [
                    &[],
                    &staged.doc,
                    &staged.counter,
                    &[],
                    &[],
                    &[],
                    &staged.token,
                    &[]
                ]
            )
            .code,
            STALE
        );
        assert!(gate().unwrap().entry.is_none());
        assert!(selection::begin_action().is_err());
        let (_, opened) = round(&root, &staged.doc, &staged.counter, b"012345", &[], 1, &[]);
        assert_eq!(opened.code, OK);
        call(6, [&[]; 8]);
    }

    #[test]
    fn duplicate_check_preserves_the_real_native_restore_draft() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        admit_next_addition();
        let mut words = [0u8; 48];
        words[47] = 102;
        let draft = unsafe { crate::vault_api::vault_custody_restore(words.as_ptr(), words.len()) };
        assert_eq!(draft.status, VaultNativeStatus::Ok);
        assert!(crate::vault_api::has_draft(Instant::now()));
        let (refused, duplicate) = round(&root, &added.doc, &added.counter, b"012345", &[], 6, &[]);
        assert_eq!(duplicate.code, DUPLICATE);
        assert!(crate::vault_api::has_draft(Instant::now()));
        let clock = clock();
        let reserve = call(
            2,
            [
                &root,
                &refused.doc,
                &refused.counter,
                &[],
                &[],
                &clock,
                &call(15, [&[]; 8]).extra,
                &[6],
            ],
        );
        let prepared = call(
            3,
            [
                &root,
                &refused.doc,
                &reserve.counter,
                b"123456",
                &[],
                &clock,
                &reserve.token,
                &[],
            ],
        );
        let checked = call(
            4,
            [
                &[],
                &prepared.doc,
                &prepared.counter,
                &[],
                &[],
                &[],
                &prepared.token,
                &[],
            ],
        );
        assert_eq!(checked.code, OK);
        assert!(crate::vault_api::has_draft(Instant::now()));
        let completed = crate::vault_api::vault_custody_complete_restore(draft.lease);
        assert_eq!(completed.status, VaultNativeStatus::Ok);
        let material = completed.response;
        // No secret buffer or error Debug is printed by this assertion.
        let bytes = unsafe { std::slice::from_raw_parts(material.data, material.len) };
        let staged = call(
            9,
            [
                &root,
                &prepared.doc,
                &prepared.counter,
                &[],
                bytes,
                &[],
                &checked.token,
                b"\x022026-11",
            ],
        );
        unsafe {
            vault_mobile_free(material);
        }
        assert_eq!(staged.code, PENDING);
        let done = call(
            4,
            [
                &[],
                &staged.doc,
                &staged.counter,
                &[],
                &[],
                &[],
                &staged.token,
                &[],
            ],
        );
        assert_eq!(done.code, OK);
        let shown = call(11, [&[]; 8]);
        assert_eq!(shown.code, OK);
        assert_eq!(&shown.extra[132..141], b"\x02\x012026-11");
        assert!(!crate::vault_api::has_draft(Instant::now()));
        call(6, [&[]; 8]);
    }

    #[test]
    fn presentation_write_recovers_missing_attempts_with_maximum_delay() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let session = call(15, [&[]; 8]).extra;
        let prepared = call(
            12,
            [
                &root,
                &added.doc,
                &[],
                &[],
                b"Public",
                &clock(),
                &session,
                &[2],
            ],
        );
        assert_eq!(prepared.code, PENDING);
        assert_eq!(prepared.counter.len(), 128);
        let done = call(
            4,
            [
                &[],
                &prepared.doc,
                &prepared.counter,
                &[],
                &[],
                &[],
                &prepared.token,
                &[],
            ],
        );
        assert_eq!(done.code, OK);
        call(6, [&[]; 8]);
        let probe = call(
            2,
            [
                &root,
                &prepared.doc,
                &prepared.counter,
                &[],
                &[],
                &clock(),
                &[],
                &[1],
            ],
        );
        assert_eq!(probe.code, DELAYED);
        assert_eq!(probe.wait, vault_store::multi_wallet::FAILURE_DECAY_MS);
        call(6, [&[]; 8]);
    }

    #[test]
    fn addition_continuation_recovers_only_an_absent_auxiliary_checkpoint() {
        let _serial = crate::global_c_abi_test_guard();
        for absent in [true, false] {
            call(6, [&[]; 8]);
            let root = call(0, [&[]; 8]).extra;
            let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
            let prepared = staged_action(&root, &empty, &[], b"012345", 6, &[]);
            let authorized = call(
                4,
                [
                    &[],
                    &prepared.doc,
                    &prepared.counter,
                    &[],
                    &[],
                    &[],
                    &prepared.token,
                    &[],
                ],
            );
            assert_eq!(authorized.code, OK);
            let other = [9; 128];
            let supplied: &[u8] = if absent { &[] } else { &other };
            let staged = call(
                9,
                [
                    &root,
                    &prepared.doc,
                    supplied,
                    &[],
                    material().as_slice(),
                    &[],
                    &authorized.token,
                    &[],
                ],
            );
            if absent {
                assert_eq!(staged.code, PENDING);
                assert_eq!(staged.counter, prepared.counter);
                let done = call(
                    4,
                    [
                        &[],
                        &staged.doc,
                        &staged.counter,
                        &[],
                        &[],
                        &[],
                        &staged.token,
                        &[],
                    ],
                );
                assert_eq!(done.code, OK);
                assert_eq!(call(11, [&[]; 8]).code, OK);
            } else {
                assert_eq!(staged.code, STALE);
            }
        }
        call(6, [&[]; 8]);
    }

    #[test]
    fn stale_editor_session_cannot_mutate_even_the_same_reopened_slot() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let old = call(15, [&[]; 8]).extra;
        assert_eq!(old.len(), 8);
        assert_eq!(&call(11, [&[]; 8]).extra[141..], old.as_slice());
        call(6, [&[]; 8]);
        let (_, done) = round(&root, &added.doc, &added.counter, b"012345", &[], 1, &[]);
        assert_eq!(done.code, OK);
        assert_ne!(call(15, [&[]; 8]).extra, old);
        let stale = call(
            12,
            [
                &root,
                &added.doc,
                &added.counter,
                &[],
                b"Old",
                &clock(),
                &old,
                &[1],
            ],
        );
        assert_eq!(stale.code, STALE);
        assert_eq!(call(11, [&[]; 8]).extra[0], 0);
        call(6, [&[]; 8]);
    }

    #[test]
    fn exact_cancellation_and_presentation_ack_preserve_the_selected_wallet() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (mut added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        let binding = call(13, [&[]; 8]).extra;
        let (_, old) = round(&root, &added.doc, &added.counter, b"012345", &[], 3, &[]);
        assert_eq!(old.code, OK);
        assert_eq!(
            call(10, [&[], &[], &[], &[], &[], &[], &old.token, &[]]).code,
            OK
        );
        assert_selected_payload_readable(&root, &added.doc, &mut added.counter);
        assert_eq!(call(13, [&[]; 8]).code, OK);
        let original_presentation = call(11, [&[]; 8]).extra;
        let staged = call(
            12,
            [
                &root,
                &added.doc,
                &[],
                &[],
                b"Public fixture",
                &clock(),
                &call(15, [&[]; 8]).extra,
                &[3],
            ],
        );
        assert_eq!(staged.code, PENDING);
        let before = call(11, [&[]; 8]);
        assert_eq!(&before.extra[..131], &original_presentation[..131]);
        let done = call(
            4,
            [
                &[],
                &staged.doc,
                &staged.counter,
                &[],
                &[],
                &[],
                &staged.token,
                &[],
            ],
        );
        assert_eq!(done.code, OK);
        let shown = call(11, [&[]; 8]);
        assert_eq!(&shown.extra[2..16], b"Public fixture");
        assert_eq!(shown.extra[130], 3);
        assert!(binding.as_slice() == call(13, [&[]; 8]).extra.as_slice());
        call(6, [&[]; 8]);
        assert_eq!(call(11, [&[]; 8]).code, STALE);
        let (opened, unlocked) = round(&root, &staged.doc, &added.counter, b"012345", &[], 1, &[]);
        assert_eq!(unlocked.code, OK);
        added.counter = opened.counter;
        admit_next_addition();
        let clock = clock();
        let reserve = call(
            2,
            [
                &root,
                &staged.doc,
                &added.counter,
                &[],
                &[],
                &clock,
                &[],
                &[6],
            ],
        );
        assert_eq!(reserve.code, OK);
        let foreign = [1u8; 32];
        assert_eq!(
            call(10, [&[], &[], &[], &[], &[], &[], &foreign, &[]]).code,
            OK
        );
        assert_eq!(
            call(
                2,
                [
                    &root,
                    &staged.doc,
                    &added.counter,
                    &[],
                    &[],
                    &clock,
                    &[],
                    &[6]
                ]
            )
            .code,
            PENDING
        );
        assert_eq!(
            call(10, [&[], &[], &[], &[], &[], &[], &reserve.token, &[]]).code,
            OK
        );
        let next = call(
            2,
            [
                &root,
                &staged.doc,
                &reserve.counter,
                &[],
                &[],
                &clock,
                &[],
                &[6],
            ],
        );
        assert_eq!(next.code, STALE, "exact cancel consumes this add entry");
        let (_, unlocked) = round(&root, &staged.doc, &reserve.counter, b"012345", &[], 1, &[]);
        assert_eq!(
            unlocked.code, OK,
            "cancel must release admission for a fresh unlock"
        );
        call(6, [&[]; 8]);
    }
    #[test]
    fn failed_or_cancelled_unlock_can_retry_without_another_global_lock() {
        let _serial = crate::global_c_abi_test_guard();
        call(6, [&[]; 8]);
        let root = call(0, [&[]; 8]).extra;
        let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
        let (added, done) = round(&root, &empty, &[], b"012345", material().as_slice(), 6, &[]);
        assert_eq!(done.code, OK);
        call(6, [&[]; 8]);
        let (wrong, refused) = round(&root, &added.doc, &added.counter, b"999999", &[], 1, &[]);
        assert_eq!(refused.code, MISMATCH);
        let (opened, done) = round(&root, &wrong.doc, &wrong.counter, b"012345", &[], 1, &[]);
        assert_eq!(done.code, OK);
        // Keep one real, already-revoked worker alive through a replacement's ACK.
        let document = VaultDocument::open(
            &RootRecord::from_protected_record(&root).unwrap(),
            &opened.doc,
        )
        .unwrap();
        let read = selection::read_selected(&document).unwrap();
        assert_eq!(call(6, [&[]; 8]).code, PENDING);
        let now = clock();
        let reserved = call(
            2,
            [
                &root,
                &opened.doc,
                &opened.counter,
                &[],
                &[],
                &now,
                &[],
                &[1],
            ],
        );
        assert_eq!(reserved.code, OK);
        let prepared = call(
            3,
            [
                &root,
                &opened.doc,
                &reserved.counter,
                b"012345",
                &[],
                &now,
                &reserved.token,
                &[],
            ],
        );
        assert_eq!(prepared.code, PENDING);
        let pending = call(
            4,
            [
                &[],
                &prepared.doc,
                &prepared.counter,
                &[],
                &[],
                &[],
                &prepared.token,
                &[],
            ],
        );
        assert_eq!(pending.code, PENDING);
        assert_eq!(
            call(10, [&[], &[], &[], &[], &[], &[], &prepared.token, &[]]).code,
            PENDING
        );
        drop(read);
        assert_eq!(
            call(10, [&[], &[], &[], &[], &[], &[], &prepared.token, &[]]).code,
            OK
        );
        let (_, done) = round(
            &root,
            &prepared.doc,
            &prepared.counter,
            b"012345",
            &[],
            1,
            &[],
        );
        assert_eq!(done.code, OK);
        call(6, [&[]; 8]);
    }
}
