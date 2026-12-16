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
mod tests;
