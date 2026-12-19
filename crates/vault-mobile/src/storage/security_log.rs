//! Process-wide local security log owner: ticket capture, source selection,
//! bounded FIFO write queue, delete retirement fence, cleared-failure wait
//! count and worker flush/read.
//!
//! Lock order:
//! - `AREAS -> LOG_DIR` (security-log area install).
//! - `GATE -> LOG_DIR -> LOG_STATE` (delete commit retirement).
//! - `LOG_DIR -> LOG_STATE` and `LOG_DIR -> VIEWING` (worker flush/read).
//! - `VIEWING -> LOG_STATE` (hidden context retirement and Lock drop hidden
//!   queued events and capture tickets).
//! - `POLICY_OWNER -> VIEWING` and `POLICY_OWNER -> LOG_STATE` (policy SET).
//! - `LOG_DIR` is separate from `AREAS` (`vault` and `policy`), so log disk
//!   syncs never block wallet transactions or settings writes.
//! - `LOG_STATE` never acquires `LOG_DIR`, `VIEWING`, `GATE`, `AREAS` or
//!   `POLICY_OWNER`.

use std::{
    collections::{BTreeSet, VecDeque},
    ffi::CString,
    io,
    panic::{AssertUnwindSafe, catch_unwind},
    slice,
    sync::Mutex,
};

use sha2::{Digest, Sha256};
use vault_store::multi_wallet::{
    ACTIVITY_MAX_DAY, ActivityKind, MultiWalletError, security_log_sealed_bytes,
};
use zeroize::Zeroizing;

use super::files::Directory;
use crate::{
    VaultMobileBuffer, into_buffer,
    native_api::{VaultNativeFinishResult, VaultNativeStatus},
    viewing_api::{
        VaultLifecycleResult,
        admission::{VAULT_FACT_CLEANUP_FAULT, VAULT_FACT_FOREGROUND},
        wallet_selection::{self, ActivityEvent, ActivityTarget},
    },
};

pub const VAULT_SECURITY_EVENT_BEGIN: u32 = 1;
pub const VAULT_SECURITY_EVENT_END: u32 = 2;
pub const VAULT_SECURITY_EVENT_CANCEL: u32 = 3;
pub const VAULT_SECURITY_EVENT_RECORD: u32 = 4;
pub const VAULT_SECURITY_EVENT_FLUSH_PENDING: u32 = 5;

pub const VAULT_SECURITY_SOURCE_SETUP_CREATED: u32 = 1;
pub const VAULT_SECURITY_SOURCE_SETUP_RESTORED: u32 = 2;
pub const VAULT_SECURITY_SOURCE_ROUND_RESPONSE: u32 = 3;
pub const VAULT_SECURITY_SOURCE_PASSCODE_CHANGED: u32 = 4;
pub const VAULT_SECURITY_SOURCE_BIOMETRICS_CONFIGURED: u32 = 5;
pub const VAULT_SECURITY_SOURCE_SIGNING_SETTINGS_CONFIGURED: u32 = 6;
pub const VAULT_SECURITY_SOURCE_PHRASE_PUBLISHED: u32 = 7;
pub const VAULT_SECURITY_SOURCE_NETWORK: u32 = 8;
pub const VAULT_SECURITY_SOURCE_IGNORED: u32 = 9;

/// Set in `VaultLifecycleResult.flags` and `VaultPolicyResult.flags` when
/// native should dispatch `vault_security_log_flush` on the log worker.
/// Lifecycle flags use bits 1, 2, 4 and 8; this flag owns bit 16.
pub const VAULT_SECURITY_FLAG_LOG_FLUSH: u32 = 16;

const SECURITY_KNOWN_FACTS: u32 = VAULT_FACT_FOREGROUND | VAULT_FACT_CLEANUP_FAULT;
const QUEUE_CAPACITY: usize = 64;
const CAPTURE_CAPACITY: usize = 64;
const KEY_DOMAIN: &[u8] = b"vizor-vault-security-log-v1";

#[derive(Clone, Copy, PartialEq, Eq)]
enum Source {
    SetupCreated,
    SetupRestored,
    RoundResponse,
    PasscodeChanged,
    BiometricsConfigured,
    SigningSettingsConfigured,
    PhrasePublished,
    Network,
    Ignored,
}

impl Source {
    const fn from_code(code: u32) -> Option<Self> {
        match code {
            VAULT_SECURITY_SOURCE_SETUP_CREATED => Some(Self::SetupCreated),
            VAULT_SECURITY_SOURCE_SETUP_RESTORED => Some(Self::SetupRestored),
            VAULT_SECURITY_SOURCE_ROUND_RESPONSE => Some(Self::RoundResponse),
            VAULT_SECURITY_SOURCE_PASSCODE_CHANGED => Some(Self::PasscodeChanged),
            VAULT_SECURITY_SOURCE_BIOMETRICS_CONFIGURED => Some(Self::BiometricsConfigured),
            VAULT_SECURITY_SOURCE_SIGNING_SETTINGS_CONFIGURED => {
                Some(Self::SigningSettingsConfigured)
            }
            VAULT_SECURITY_SOURCE_PHRASE_PUBLISHED => Some(Self::PhrasePublished),
            VAULT_SECURITY_SOURCE_NETWORK => Some(Self::Network),
            VAULT_SECURITY_SOURCE_IGNORED => Some(Self::Ignored),
            _ => None,
        }
    }

    const fn kind(self) -> ActivityKind {
        match self {
            Self::SetupCreated => ActivityKind::Created,
            Self::SetupRestored => ActivityKind::Restored,
            Self::RoundResponse => ActivityKind::Signed,
            Self::PasscodeChanged
            | Self::BiometricsConfigured
            | Self::SigningSettingsConfigured => ActivityKind::Settings,
            Self::PhrasePublished => ActivityKind::PhraseViewed,
            Self::Network => ActivityKind::Network,
            Self::Ignored => ActivityKind::Ignored,
        }
    }

    const fn allows_begin(self) -> bool {
        matches!(
            self,
            Self::RoundResponse
                | Self::PasscodeChanged
                | Self::BiometricsConfigured
                | Self::SigningSettingsConfigured
                | Self::PhrasePublished
        )
    }

    const fn allows_record(self) -> bool {
        matches!(self, Self::SetupCreated | Self::SetupRestored)
    }

    const fn allows_signal(self) -> bool {
        matches!(self, Self::Network | Self::Ignored)
    }

    const fn allows_hidden(self) -> bool {
        matches!(self, Self::RoundResponse | Self::Network | Self::Ignored)
    }

    const fn expects_successor_session(self) -> bool {
        matches!(self, Self::PasscodeChanged)
    }
}

enum TicketTarget {
    Standard {
        wallet_id: Zeroizing<[u8; 16]>,
        key: [u8; 32],
    },
    Hidden {
        generation: u64,
    },
}

impl TicketTarget {
    fn from_activity(target: ActivityTarget) -> (u64, Self) {
        match target {
            ActivityTarget::Standard { session, wallet_id } => {
                let key = wallet_key(&wallet_id);
                (session, Self::Standard { wallet_id, key })
            }
            ActivityTarget::Hidden {
                session,
                generation,
            } => (session, Self::Hidden { generation }),
        }
    }

    fn matches(&self, other: &Self) -> bool {
        match (self, other) {
            (
                Self::Standard {
                    wallet_id: a,
                    key: ka,
                },
                Self::Standard {
                    wallet_id: b,
                    key: kb,
                },
            ) => **a == **b && ka == kb,
            (Self::Hidden { generation: a }, Self::Hidden { generation: b }) => a == b,
            _ => false,
        }
    }

    fn standard_key(&self) -> Option<[u8; 32]> {
        match self {
            Self::Standard { key, .. } => Some(*key),
            Self::Hidden { .. } => None,
        }
    }
}

pub(crate) struct PolicyCapture {
    session: u64,
    target: TicketTarget,
    revision: u64,
}

struct CapturedEntry {
    id: u64,
    source: Source,
    session: u64,
    target: TicketTarget,
    revision: u64,
}

struct LogJob {
    session: u64,
    target: TicketTarget,
    event: ActivityEvent,
    revision: u64,
}

struct SecurityLogState {
    next_ticket: u64,
    captures: VecDeque<CapturedEntry>,
    queue: VecDeque<LogJob>,
    waiting_failures: u8,
    revision: u64,
    retired: BTreeSet<[u8; 32]>,
}

impl SecurityLogState {
    const fn new() -> Self {
        Self {
            next_ticket: 0,
            captures: VecDeque::new(),
            queue: VecDeque::new(),
            waiting_failures: 0,
            revision: 0,
            retired: BTreeSet::new(),
        }
    }

    fn allocate_ticket(&mut self) -> Option<u64> {
        let next = self.next_ticket.checked_add(1)?;
        if next >= (1_u64 << 63) {
            return None;
        }
        self.next_ticket = next;
        Some(next)
    }

    fn push_capture(&mut self, entry: CapturedEntry) {
        if self.captures.len() >= CAPTURE_CAPACITY {
            self.captures.pop_front();
        }
        self.captures.push_back(entry);
    }

    fn take_capture(&mut self, id: u64) -> Option<CapturedEntry> {
        let position = self.captures.iter().position(|entry| entry.id == id)?;
        self.captures.remove(position)
    }

    fn is_retired(&self, target: &TicketTarget) -> bool {
        target
            .standard_key()
            .is_some_and(|key| self.retired.contains(&key))
    }

    fn enqueue(&mut self, job: LogJob) -> bool {
        if self.queue.len() >= QUEUE_CAPACITY {
            return false;
        }
        self.queue.push_back(job);
        true
    }

    fn enqueue_waiting_failures(
        &mut self,
        session: u64,
        wallet_id: Zeroizing<[u8; 16]>,
        key: [u8; 32],
        local_day: u32,
    ) -> bool {
        if self.waiting_failures == 0
            || self.retired.contains(&key)
            || self.queue.len() >= QUEUE_CAPACITY
        {
            return false;
        }
        let count = self.waiting_failures;
        self.waiting_failures = 0;
        let revision = self.revision;
        let job = LogJob {
            session,
            target: TicketTarget::Standard { wallet_id, key },
            event: ActivityEvent {
                kind: ActivityKind::FailedUnlock as u8,
                day: local_day,
                count,
            },
            revision,
        };
        if !self.enqueue(job) {
            self.waiting_failures = self.waiting_failures.saturating_add(count);
            return false;
        }
        true
    }
}

static LOG_DIR: Mutex<Option<Directory>> = Mutex::new(None);
static LOG_STATE: Mutex<SecurityLogState> = Mutex::new(SecurityLogState::new());

fn wallet_key(wallet_id: &[u8; 16]) -> [u8; 32] {
    let mut hash = Sha256::new();
    hash.update(KEY_DOMAIN);
    hash.update(wallet_id);
    let mut out = [0_u8; 32];
    out.copy_from_slice(&hash.finalize());
    out
}

fn key_hex(key: &[u8; 32]) -> String {
    hex::encode(key)
}

fn key_cstr(hex_name: &str) -> io::Result<CString> {
    CString::new(hex_name).map_err(|_| io::Error::from(io::ErrorKind::InvalidData))
}

fn legacy_temp_cstr(hex_name: &str) -> io::Result<CString> {
    CString::new(format!(".{hex_name}.tmp"))
        .map_err(|_| io::Error::from(io::ErrorKind::InvalidData))
}

#[cfg(test)]
pub(crate) fn hidden_entries_for_test() -> (usize, usize) {
    LOG_STATE.lock().map_or((0, 0), |state| {
        let captures = state
            .captures
            .iter()
            .filter(|entry| matches!(entry.target, TicketTarget::Hidden { .. }))
            .count();
        let queue = state
            .queue
            .iter()
            .filter(|job| matches!(job.target, TicketTarget::Hidden { .. }))
            .count();
        (captures, queue)
    })
}

fn result(status: VaultNativeStatus, flags: u32, ticket: u64) -> VaultLifecycleResult {
    VaultLifecycleResult {
        status,
        effects: 0,
        reply: 0,
        flags,
        ticket,
        wake_ms: 0,
    }
}

fn empty_finish(status: VaultNativeStatus) -> VaultNativeFinishResult {
    VaultNativeFinishResult {
        status,
        response: VaultMobileBuffer::empty(),
    }
}

fn facts_admit(facts: u32) -> bool {
    facts & VAULT_FACT_FOREGROUND != 0 && facts & VAULT_FACT_CLEANUP_FAULT == 0
}

fn valid_day(local_day: u32) -> bool {
    local_day <= ACTIVITY_MAX_DAY
}

fn valid_facts(facts: u32) -> bool {
    facts & !SECURITY_KNOWN_FACTS == 0
}

/// Installs the security log directory once per process (called via
/// `vault_storage_install(VAULT_STORAGE_AREA_SECURITY_LOG, ...)`).
pub(super) fn install(directory: Directory) -> io::Result<()> {
    let mut slot = LOG_DIR
        .lock()
        .map_err(|_| io::Error::other("security log lock poisoned"))?;
    if slot.is_some() {
        return Err(io::Error::from(io::ErrorKind::AlreadyExists));
    }
    directory.remove_abandoned_hex_temporaries()?;
    *slot = Some(directory);
    Ok(())
}

pub(crate) fn is_installed() -> bool {
    LOG_DIR.lock().is_ok_and(|slot| slot.is_some())
}

/// Records cleared wrong-entry failures reported by a successful wallet ACK.
/// Lives in process memory only and saturates at 255.
pub(crate) fn note_cleared_failures(count: u8) {
    if count == 0 {
        return;
    }
    if let Ok(mut state) = LOG_STATE.lock() {
        state.waiting_failures = state.waiting_failures.saturating_add(count);
    }
}

/// Fences queued writes and deletes final and temporary log files for the
/// removal target before the custody document is mutated. Fails closed if
/// deletion or directory synchronization fails.
pub(crate) fn retire(wallet_id: &[u8; 16]) -> io::Result<()> {
    let key = wallet_key(wallet_id);
    {
        let mut state = LOG_STATE
            .lock()
            .map_err(|_| io::Error::other("security log state lock poisoned"))?;
        state.revision = state.revision.wrapping_add(1);
        state.retired.insert(key);
    }
    let dir_guard = LOG_DIR
        .lock()
        .map_err(|_| io::Error::other("security log dir lock poisoned"))?;
    let directory = dir_guard
        .as_ref()
        .ok_or_else(|| io::Error::new(io::ErrorKind::NotFound, "security log not installed"))?;
    directory.require_directory()?;
    let hex_name = key_hex(&key);
    let main_name = key_cstr(&hex_name)?;
    let legacy_tmp = legacy_temp_cstr(&hex_name)?;
    directory.unlink_if_present(&main_name)?;
    directory.unlink_if_present(&legacy_tmp)?;
    directory.remove_abandoned_temporaries(&[hex_name.as_bytes()])?;
    directory.sync_directory()?;
    Ok(())
}

/// Releases the delete fence for `wallet_id` only after exact proof that the
/// custody document was not modified.
pub(crate) fn release_retirement(wallet_id: &[u8; 16]) {
    let key = wallet_key(wallet_id);
    let Ok(_dir_guard) = LOG_DIR.lock() else {
        return;
    };
    if let Ok(mut state) = LOG_STATE.lock() {
        state.revision = state.revision.wrapping_add(1);
        state.retired.remove(&key);
    }
}

/// Drops queued hidden events and capture tickets for one retired extra-word
/// context generation so they cannot stay in process-wide lists after close.
pub(crate) fn retire_hidden(generation: u64) {
    if let Ok(mut state) = LOG_STATE.lock() {
        state.captures.retain(|entry| {
            !matches!(entry.target, TicketTarget::Hidden { generation: current } if current == generation)
        });
        state.queue.retain(|job| {
            !matches!(job.target, TicketTarget::Hidden { generation: current } if current == generation)
        });
    }
}

/// Drops every queued hidden event and capture ticket on Lock or poisoned
/// terminal cleanup.
pub(crate) fn retire_all_hidden() {
    if let Ok(mut state) = LOG_STATE.lock() {
        state
            .captures
            .retain(|entry| !matches!(entry.target, TicketTarget::Hidden { .. }));
        state
            .queue
            .retain(|job| !matches!(job.target, TicketTarget::Hidden { .. }));
    }
}

/// Captures the active base or hidden target before a settings policy write.
pub(super) fn begin_policy_capture(facts: u32) -> Option<PolicyCapture> {
    if !facts_admit(facts) {
        return None;
    }
    let active = wallet_selection::current_activity_target(None)?;
    let (session, target) = TicketTarget::from_activity(active);
    let state = LOG_STATE.lock().ok()?;
    if state.is_retired(&target) {
        return None;
    }
    Some(PolicyCapture {
        session,
        target,
        revision: state.revision,
    })
}

/// Enqueues `ActivityKind::Settings` after a changed policy write if the same
/// base or hidden target is still current and foreground. Returns
/// `VAULT_SECURITY_FLAG_LOG_FLUSH` when a flush is needed, or 0 otherwise.
pub(super) fn complete_policy_change(initial: PolicyCapture, facts: u32, local_day: u32) -> u32 {
    if !facts_admit(facts) || !valid_day(local_day) {
        return 0;
    }
    let Some(active) = wallet_selection::current_activity_target(Some(initial.session)) else {
        return 0;
    };
    let (session, current) = TicketTarget::from_activity(active);
    if !initial.target.matches(&current) {
        return 0;
    }
    let Ok(mut state) = LOG_STATE.lock() else {
        return 0;
    };
    if state.revision != initial.revision || state.is_retired(&current) {
        return 0;
    }
    let revision = state.revision;
    let job = LogJob {
        session,
        target: current,
        event: ActivityEvent {
            kind: ActivityKind::Settings as u8,
            day: local_day,
            count: 1,
        },
        revision,
    };
    let _ = state.enqueue(job);
    if state.queue.is_empty() {
        0
    } else {
        VAULT_SECURITY_FLAG_LOG_FLUSH
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum WriteOutcome {
    Landed,
    NotLanded,
}

fn write_standard_event(
    session: u64,
    wallet_id: &[u8; 16],
    key: [u8; 32],
    expected_revision: u64,
    event: ActivityEvent,
) -> WriteOutcome {
    let Ok(dir_guard) = LOG_DIR.lock() else {
        return WriteOutcome::NotLanded;
    };
    {
        let Ok(state) = LOG_STATE.lock() else {
            return WriteOutcome::NotLanded;
        };
        if state.revision != expected_revision || state.retired.contains(&key) {
            return WriteOutcome::NotLanded;
        }
    }
    let Some(directory) = dir_guard.as_ref() else {
        return WriteOutcome::NotLanded;
    };
    let session_bytes = session.to_le_bytes();
    if wallet_selection::activity_is_current_foreground(&session_bytes, wallet_id).is_err() {
        return WriteOutcome::NotLanded;
    }
    let hex_name = key_hex(&key);
    let Ok(name) = key_cstr(&hex_name) else {
        return WriteOutcome::NotLanded;
    };
    let sealed_bytes = security_log_sealed_bytes();
    let existing = match directory.read_exact(&name, sealed_bytes) {
        Ok(Some(bytes)) => Zeroizing::new(bytes),
        Ok(None) => Zeroizing::new(Vec::new()),
        Err(_) => return WriteOutcome::NotLanded,
    };
    let sealed = match wallet_selection::activity_append_foreground(
        &session_bytes,
        wallet_id,
        &existing,
        event,
    ) {
        Ok(bytes) if bytes.len() == sealed_bytes => bytes,
        _ => return WriteOutcome::NotLanded,
    };
    match directory.write_atomic_disposition(&name, &sealed) {
        Ok(()) => WriteOutcome::Landed,
        // Once renameat succeeded, the event is already in the file even if
        // post-rename protection verification or directory fsync fails.
        Err((_, true)) => WriteOutcome::Landed,
        Err((_, false)) => WriteOutcome::NotLanded,
    }
}

fn flush_pending_jobs() -> Result<(), VaultNativeStatus> {
    for _ in 0..QUEUE_CAPACITY {
        let next = {
            let Ok(mut state) = LOG_STATE.lock() else {
                return Err(VaultNativeStatus::Internal);
            };
            state.queue.pop_front()
        };
        let Some(job) = next else {
            break;
        };
        match job.target {
            TicketTarget::Hidden { generation } => {
                let _ = wallet_selection::hidden_activity_append_foreground(
                    &job.session.to_le_bytes(),
                    &generation.to_le_bytes(),
                    job.event,
                );
            }
            TicketTarget::Standard { wallet_id, key } => {
                let outcome =
                    write_standard_event(job.session, &wallet_id, key, job.revision, job.event);
                if outcome == WriteOutcome::NotLanded
                    && job.event.kind == ActivityKind::FailedUnlock as u8
                    && let Ok(mut state) = LOG_STATE.lock()
                {
                    state.waiting_failures = state.waiting_failures.saturating_add(job.event.count);
                }
            }
        }
    }
    Ok(())
}

fn handle_begin(facts: u32, arg: u64) -> VaultLifecycleResult {
    let Ok(code) = u32::try_from(arg) else {
        return result(VaultNativeStatus::InvalidInput, 0, 0);
    };
    let Some(source) = Source::from_code(code).filter(|source| source.allows_begin()) else {
        return result(VaultNativeStatus::InvalidInput, 0, 0);
    };
    if !facts_admit(facts) {
        return result(VaultNativeStatus::Ok, 0, 0);
    }
    let Some(active) = wallet_selection::current_activity_target(None) else {
        return result(VaultNativeStatus::Ok, 0, 0);
    };
    if matches!(active, ActivityTarget::Hidden { .. }) && !source.allows_hidden() {
        return result(VaultNativeStatus::Ok, 0, 0);
    }
    let (session, target) = TicketTarget::from_activity(active);
    let Ok(mut state) = LOG_STATE.lock() else {
        return result(VaultNativeStatus::Internal, 0, 0);
    };
    if state.is_retired(&target) {
        return result(VaultNativeStatus::Ok, 0, 0);
    }
    let Some(id) = state.allocate_ticket() else {
        return result(VaultNativeStatus::Internal, 0, 0);
    };
    let revision = state.revision;
    state.push_capture(CapturedEntry {
        id,
        source,
        session,
        target,
        revision,
    });
    result(VaultNativeStatus::Ok, 0, id)
}

fn handle_end(facts: u32, arg: u64, local_day: u32) -> VaultLifecycleResult {
    let capture = {
        let Ok(mut state) = LOG_STATE.lock() else {
            return result(VaultNativeStatus::Internal, 0, 0);
        };
        if arg == 0 {
            None
        } else {
            state.take_capture(arg)
        }
    };
    if !valid_day(local_day) {
        return result(VaultNativeStatus::InvalidInput, 0, 0);
    }
    let Some(capture) = capture else {
        return result(VaultNativeStatus::Ok, 0, 0);
    };
    if !facts_admit(facts) {
        return result(VaultNativeStatus::Ok, 0, 0);
    }
    let expected_session = if capture.source.expects_successor_session() {
        match capture.session.checked_add(1) {
            Some(next) => next,
            None => return result(VaultNativeStatus::Ok, 0, 0),
        }
    } else {
        capture.session
    };
    let Some(active) = wallet_selection::current_activity_target(Some(expected_session)) else {
        return result(VaultNativeStatus::Ok, 0, 0);
    };
    let (session, current) = TicketTarget::from_activity(active);
    if !capture.target.matches(&current) {
        return result(VaultNativeStatus::Ok, 0, 0);
    }
    let Ok(mut state) = LOG_STATE.lock() else {
        return result(VaultNativeStatus::Internal, 0, 0);
    };
    if state.revision != capture.revision || state.is_retired(&current) {
        return result(VaultNativeStatus::Ok, 0, 0);
    }
    let revision = state.revision;
    let job = LogJob {
        session,
        target: current,
        event: ActivityEvent {
            kind: capture.source.kind() as u8,
            day: local_day,
            count: 1,
        },
        revision,
    };
    let _ = state.enqueue(job);
    let flags = if state.queue.is_empty() {
        0
    } else {
        VAULT_SECURITY_FLAG_LOG_FLUSH
    };
    result(VaultNativeStatus::Ok, flags, 0)
}

fn handle_cancel(arg: u64) -> VaultLifecycleResult {
    if arg != 0 {
        let Ok(mut state) = LOG_STATE.lock() else {
            return result(VaultNativeStatus::Internal, 0, 0);
        };
        let _ = state.take_capture(arg);
    }
    result(VaultNativeStatus::Ok, 0, 0)
}

fn handle_record(facts: u32, arg: u64, local_day: u32) -> VaultLifecycleResult {
    let Ok(code) = u32::try_from(arg) else {
        return result(VaultNativeStatus::InvalidInput, 0, 0);
    };
    let Some(source) = Source::from_code(code).filter(|source| source.allows_record()) else {
        return result(VaultNativeStatus::InvalidInput, 0, 0);
    };
    if !valid_day(local_day) {
        return result(VaultNativeStatus::InvalidInput, 0, 0);
    }
    if !facts_admit(facts) {
        return result(VaultNativeStatus::Ok, 0, 0);
    }
    let Some(ActivityTarget::Standard { session, wallet_id }) =
        wallet_selection::current_activity_target(None)
    else {
        return result(VaultNativeStatus::Ok, 0, 0);
    };
    let key = wallet_key(&wallet_id);
    let Ok(mut state) = LOG_STATE.lock() else {
        return result(VaultNativeStatus::Internal, 0, 0);
    };
    if state.retired.contains(&key) {
        return result(VaultNativeStatus::Ok, 0, 0);
    }
    let revision = state.revision;
    let job = LogJob {
        session,
        target: TicketTarget::Standard { wallet_id, key },
        event: ActivityEvent {
            kind: source.kind() as u8,
            day: local_day,
            count: 1,
        },
        revision,
    };
    let _ = state.enqueue(job);
    let flags = if state.queue.is_empty() {
        0
    } else {
        VAULT_SECURITY_FLAG_LOG_FLUSH
    };
    result(VaultNativeStatus::Ok, flags, 0)
}

fn handle_flush_pending(facts: u32, arg: u64, local_day: u32) -> VaultLifecycleResult {
    if arg != 0 || !valid_day(local_day) {
        return result(VaultNativeStatus::InvalidInput, 0, 0);
    }
    let target = if facts_admit(facts) {
        wallet_selection::current_activity_target(None)
    } else {
        None
    };
    let Ok(mut state) = LOG_STATE.lock() else {
        return result(VaultNativeStatus::Internal, 0, 0);
    };
    if let Some(ActivityTarget::Standard { session, wallet_id }) = target {
        let key = wallet_key(&wallet_id);
        let _ = state.enqueue_waiting_failures(session, wallet_id, key, local_day);
    }
    let flags = if state.queue.is_empty() {
        0
    } else {
        VAULT_SECURITY_FLAG_LOG_FLUSH
    };
    result(VaultNativeStatus::Ok, flags, 0)
}

/// Reports one native security-log event (ticket capture, completion, cancel,
/// completed setup record or pending-failure flush check). Never touches disk
/// or blocks the caller; when `flags & VAULT_SECURITY_FLAG_LOG_FLUSH != 0`,
/// native schedules `vault_security_log_flush` on the log worker.
#[unsafe(no_mangle)]
pub extern "C" fn vault_security_event(
    event: u32,
    facts: u32,
    arg: u64,
    local_day: u32,
) -> VaultLifecycleResult {
    catch_unwind(AssertUnwindSafe(|| {
        if !valid_facts(facts) {
            return result(VaultNativeStatus::InvalidInput, 0, 0);
        }
        match event {
            VAULT_SECURITY_EVENT_BEGIN => handle_begin(facts, arg),
            VAULT_SECURITY_EVENT_END => handle_end(facts, arg, local_day),
            VAULT_SECURITY_EVENT_CANCEL => handle_cancel(arg),
            VAULT_SECURITY_EVENT_RECORD => handle_record(facts, arg, local_day),
            VAULT_SECURITY_EVENT_FLUSH_PENDING => handle_flush_pending(facts, arg, local_day),
            _ => result(VaultNativeStatus::InvalidInput, 0, 0),
        }
    }))
    .unwrap_or_else(|_| result(VaultNativeStatus::Internal, 0, 0))
}

/// Records one Flutter-submitted connection signal (`NETWORK` or `IGNORED`)
/// bound to the exact 8-byte selection session. Enqueues any waiting cleared
/// failures ahead of the signal when the open vault is standard.
///
/// # Safety
/// `session` must be valid for `session_len` readable bytes for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_security_signal(
    source: u32,
    session: *const u8,
    session_len: usize,
    local_day: u32,
    facts: u32,
) -> VaultLifecycleResult {
    catch_unwind(AssertUnwindSafe(|| {
        let Some(source) = Source::from_code(source).filter(|source| source.allows_signal()) else {
            return result(VaultNativeStatus::InvalidInput, 0, 0);
        };
        if !valid_facts(facts) || !valid_day(local_day) || session.is_null() || session_len != 8 {
            return result(VaultNativeStatus::InvalidInput, 0, 0);
        }
        // SAFETY: the caller guarantees 8 readable bytes at `session` for this call.
        let session_bytes = unsafe { slice::from_raw_parts(session, 8) };
        let expected_session =
            u64::from_le_bytes(session_bytes.try_into().expect("8-byte session"));
        if expected_session == 0 {
            return result(VaultNativeStatus::InvalidInput, 0, 0);
        }
        if !facts_admit(facts) {
            return result(VaultNativeStatus::Unavailable, 0, 0);
        }
        let Some(active) = wallet_selection::current_activity_target(Some(expected_session)) else {
            return result(VaultNativeStatus::Unavailable, 0, 0);
        };
        let Ok(mut state) = LOG_STATE.lock() else {
            return result(VaultNativeStatus::Internal, 0, 0);
        };
        match active {
            ActivityTarget::Standard { session, wallet_id } => {
                let key = wallet_key(&wallet_id);
                if state.retired.contains(&key) {
                    return result(VaultNativeStatus::Unavailable, 0, 0);
                }
                let _ = state.enqueue_waiting_failures(
                    session,
                    Zeroizing::new(*wallet_id),
                    key,
                    local_day,
                );
                let revision = state.revision;
                let job = LogJob {
                    session,
                    target: TicketTarget::Standard { wallet_id, key },
                    event: ActivityEvent {
                        kind: source.kind() as u8,
                        day: local_day,
                        count: 1,
                    },
                    revision,
                };
                let _ = state.enqueue(job);
            }
            ActivityTarget::Hidden {
                session,
                generation,
            } => {
                let revision = state.revision;
                let job = LogJob {
                    session,
                    target: TicketTarget::Hidden { generation },
                    event: ActivityEvent {
                        kind: source.kind() as u8,
                        day: local_day,
                        count: 1,
                    },
                    revision,
                };
                let _ = state.enqueue(job);
            }
        }
        let flags = if state.queue.is_empty() {
            0
        } else {
            VAULT_SECURITY_FLAG_LOG_FLUSH
        };
        result(VaultNativeStatus::Ok, flags, 0)
    }))
    .unwrap_or_else(|_| result(VaultNativeStatus::Internal, 0, 0))
}

/// Drains queued security-log writes on the dedicated log worker thread.
/// Never call on the main thread.
#[unsafe(no_mangle)]
pub extern "C" fn vault_security_log_flush() -> VaultNativeStatus {
    catch_unwind(AssertUnwindSafe(|| match flush_pending_jobs() {
        Ok(()) => VaultNativeStatus::Ok,
        Err(status) => status,
    }))
    .unwrap_or(VaultNativeStatus::Internal)
}

/// Reads the visible plaintext rows (`[1][rows][kind, day BE32, count]...`)
/// for the open standard or extra-word vault on the dedicated log worker.
/// Flushes queued writes and, for a standard vault, any waiting cleared
/// failures before reading. Free the returned buffer once with
/// `vault_mobile_free`.
///
/// # Safety
/// `session` must be valid for `session_len` readable bytes for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_security_log_read(
    session: *const u8,
    session_len: usize,
    local_day: u32,
    facts: u32,
) -> VaultNativeFinishResult {
    catch_unwind(AssertUnwindSafe(|| {
        if !valid_facts(facts) || !valid_day(local_day) || session.is_null() || session_len != 8 {
            return empty_finish(VaultNativeStatus::InvalidInput);
        }
        // SAFETY: the caller guarantees 8 readable bytes at `session` for this call.
        let session_bytes = unsafe { slice::from_raw_parts(session, 8) };
        let expected_session =
            u64::from_le_bytes(session_bytes.try_into().expect("8-byte session"));
        if expected_session == 0 {
            return empty_finish(VaultNativeStatus::InvalidInput);
        }
        if !facts_admit(facts) {
            return empty_finish(VaultNativeStatus::Unavailable);
        }
        let Some(active) = wallet_selection::current_activity_target(Some(expected_session)) else {
            return empty_finish(VaultNativeStatus::ViewingStale);
        };
        if let Err(status) = flush_pending_jobs() {
            return empty_finish(status);
        }
        match active {
            ActivityTarget::Hidden {
                session,
                generation,
            } => {
                match wallet_selection::hidden_activity_read_foreground(
                    &session.to_le_bytes(),
                    &generation.to_le_bytes(),
                    local_day,
                ) {
                    Ok(mut plain) => VaultNativeFinishResult {
                        status: VaultNativeStatus::Ok,
                        response: into_buffer(std::mem::take(&mut *plain)),
                    },
                    Err(MultiWalletError::StaleSelection) => {
                        empty_finish(VaultNativeStatus::ViewingStale)
                    }
                    Err(_) => empty_finish(VaultNativeStatus::Unavailable),
                }
            }
            ActivityTarget::Standard { session, wallet_id } => {
                let key = wallet_key(&wallet_id);
                let pending_failures = {
                    let Ok(mut state) = LOG_STATE.lock() else {
                        return empty_finish(VaultNativeStatus::Internal);
                    };
                    if state.retired.contains(&key) {
                        return empty_finish(VaultNativeStatus::ViewingStale);
                    }
                    let count = state.waiting_failures;
                    if count > 0 {
                        state.waiting_failures = 0;
                        Some((count, state.revision))
                    } else {
                        None
                    }
                };
                if let Some((count, revision)) = pending_failures {
                    let outcome = write_standard_event(
                        session,
                        &wallet_id,
                        key,
                        revision,
                        ActivityEvent {
                            kind: ActivityKind::FailedUnlock as u8,
                            day: local_day,
                            count,
                        },
                    );
                    if outcome == WriteOutcome::NotLanded
                        && let Ok(mut state) = LOG_STATE.lock()
                    {
                        state.waiting_failures = state.waiting_failures.saturating_add(count);
                    }
                }
                let Ok(dir_guard) = LOG_DIR.lock() else {
                    return empty_finish(VaultNativeStatus::Internal);
                };
                {
                    let Ok(state) = LOG_STATE.lock() else {
                        return empty_finish(VaultNativeStatus::Internal);
                    };
                    if state.retired.contains(&key) {
                        return empty_finish(VaultNativeStatus::ViewingStale);
                    }
                }
                let Some(directory) = dir_guard.as_ref() else {
                    return empty_finish(VaultNativeStatus::Unavailable);
                };
                let session_le = session.to_le_bytes();
                if wallet_selection::activity_is_current_foreground(&session_le, &wallet_id[..])
                    .is_err()
                {
                    return empty_finish(VaultNativeStatus::ViewingStale);
                }
                let hex_name = key_hex(&key);
                let Ok(name) = key_cstr(&hex_name) else {
                    return empty_finish(VaultNativeStatus::Unavailable);
                };
                let sealed_bytes = security_log_sealed_bytes();
                let existing = match directory.read_exact(&name, sealed_bytes) {
                    Ok(Some(bytes)) => Zeroizing::new(bytes),
                    Ok(None) => Zeroizing::new(Vec::new()),
                    Err(_) => return empty_finish(VaultNativeStatus::Unavailable),
                };
                match wallet_selection::activity_read_foreground(
                    &session_le,
                    &wallet_id[..],
                    &existing,
                    local_day,
                ) {
                    Ok(mut plain) => VaultNativeFinishResult {
                        status: VaultNativeStatus::Ok,
                        response: into_buffer(std::mem::take(&mut *plain)),
                    },
                    Err(MultiWalletError::StaleSelection) => {
                        empty_finish(VaultNativeStatus::ViewingStale)
                    }
                    Err(_) => empty_finish(VaultNativeStatus::Unavailable),
                }
            }
        }
    }))
    .unwrap_or_else(|_| empty_finish(VaultNativeStatus::Internal))
}

#[cfg(test)]
pub(crate) fn waiting_failures_for_test() -> u8 {
    LOG_STATE.lock().map_or(0, |state| state.waiting_failures)
}

#[cfg(test)]
pub(crate) fn queue_len_for_test() -> usize {
    LOG_STATE.lock().map_or(0, |state| state.queue.len())
}

#[cfg(test)]
pub(crate) fn captures_len_for_test() -> usize {
    LOG_STATE.lock().map_or(0, |state| state.captures.len())
}

#[cfg(test)]
pub(crate) fn reset_for_test() {
    if let Ok(mut dir) = LOG_DIR.lock() {
        *dir = None;
    } else {
        let mut dir = LOG_DIR
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        *dir = None;
        LOG_DIR.clear_poison();
    }
    if let Ok(mut state) = LOG_STATE.lock() {
        *state = SecurityLogState::new();
    } else {
        let mut state = LOG_STATE
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        *state = SecurityLogState::new();
        LOG_STATE.clear_poison();
    }
}

#[cfg(test)]
mod tests;
