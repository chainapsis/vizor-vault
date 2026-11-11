//! Native-only volatile recovery drafts and authenticated vault payload access.

use super::*;
use vault_core::dice_entropy::DiceEntropyDraft;
use vault_core::native_vault::{
    BackupConfirmation, CONFIRMATION_COUNT, PAYLOAD_BYTES, VaultDraft, VaultError, VaultMaterial,
    WORD_COUNT, english_word,
};
#[cfg(test)]
use vault_protocol::AccountExport;

const DRAFT_TIMEOUT: Duration = Duration::from_secs(300);
#[cfg(test)]
const LEGACY_DICE_DRAFT_TIMEOUT: Duration = Duration::from_secs(900);
static DRAFT: OnceLock<Mutex<DraftOwner>> = OnceLock::new();

/// A viewing-session handle, distinct from a recovery token or signing lease.
#[repr(C)]
pub struct VaultScanResult {
    pub status: VaultNativeStatus,
    pub handle: VaultNativeToken,
    pub lifetime_kind: u32,
    pub remaining_ms: u32,
}

impl VaultScanResult {
    fn failure(status: VaultNativeStatus) -> Self {
        Self {
            status,
            handle: VaultNativeToken {
                bytes: [0; HANDLE_BYTES],
            },
            lifetime_kind: 0,
            remaining_ms: 0,
        }
    }

    fn success(handle: VaultNativeToken, lifetime: qr_lifetime::QrLifetime) -> Self {
        Self {
            status: VaultNativeStatus::Ok,
            handle,
            lifetime_kind: lifetime.kind(),
            remaining_ms: lifetime.remaining_ms(),
        }
    }
}

/// Fixed native backup-check facts; never contains an answer or payload.
#[repr(C)]
pub struct VaultBackupCheckResult {
    pub status: VaultNativeStatus,
    pub attempts_remaining: u32,
}

impl VaultBackupCheckResult {
    fn failure(status: VaultNativeStatus) -> Self {
        Self {
            status,
            attempts_remaining: 0,
        }
    }
}

/// Fixed, allocation-free result for one dice mutation.
#[repr(C)]
pub struct VaultDiceMutationResult {
    pub status: VaultNativeStatus,
    pub count: u16,
    pub reserved: u16,
}

impl VaultDiceMutationResult {
    fn success(count: u16) -> Self {
        Self {
            status: VaultNativeStatus::Ok,
            count,
            reserved: 0,
        }
    }

    fn failure(status: VaultNativeStatus) -> Self {
        Self {
            status,
            count: 0,
            reserved: 0,
        }
    }
}

#[cfg(any(test, target_os = "android"))]
pub(super) fn deliver_scan_handle<T>(
    result: VaultScanResult,
    deliver: impl FnOnce(VaultNativeStatus, &[u8]) -> Result<T, VaultNativeStatus>,
    cancel: impl FnOnce(VaultNativeToken) -> VaultNativeStatus,
) -> Result<T, VaultNativeStatus> {
    let mut packet = [0u8; 40];
    packet[..32].copy_from_slice(&result.handle.bytes);
    packet[32..36].copy_from_slice(&result.lifetime_kind.to_be_bytes());
    packet[36..40].copy_from_slice(&result.remaining_ms.to_be_bytes());
    let delivered = catch_unwind(AssertUnwindSafe(|| deliver(result.status, &packet)))
        .unwrap_or(Err(VaultNativeStatus::Internal));
    if delivered.is_err() && result.status == VaultNativeStatus::Ok {
        // Attempt exact cleanup before reporting failed delivery. A stale
        // handle cancellation still preserves any independently replaced owner.
        let cleaned = catch_unwind(AssertUnwindSafe(|| cancel(result.handle)))
            .unwrap_or(VaultNativeStatus::Internal);
        if !matches!(
            cleaned,
            VaultNativeStatus::Ok | VaultNativeStatus::Expired | VaultNativeStatus::InvalidHandle
        ) {
            return Err(VaultNativeStatus::Internal);
        }
    }
    delivered
}

struct PendingDraft {
    token: Zeroizing<[u8; HANDLE_BYTES]>,
    state: PendingDraftState,
}

enum PendingDraftState {
    Dice(Box<DiceEntropyDraft>),
    Backup {
        draft: VaultDraft,
        provenance: BackupProvenance,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum BackupProvenance {
    Generated,
    Restored,
    Dice,
}

struct ConfirmingDraft {
    token: Zeroizing<[u8; HANDLE_BYTES]>,
    opened_at: Instant,
    timeout: Duration,
}

#[derive(Default)]
struct DraftOwner {
    pending: Option<PendingDraft>,
    confirming: Option<ConfirmingDraft>,
}

impl DraftOwner {
    fn expire(&mut self, now: Instant) -> bool {
        let lifetime = self
            .confirming
            .as_ref()
            .map(|pending| (pending.opened_at, pending.timeout));
        if lifetime
            .is_some_and(|(opened_at, timeout)| now.saturating_duration_since(opened_at) >= timeout)
        {
            self.reset();
            true
        } else {
            false
        }
    }

    fn begin(
        &mut self,
        words: Option<&[u16]>,
        now: Instant,
    ) -> Result<VaultNativeToken, VaultNativeStatus> {
        self.expire(now);
        if self.pending.is_some() || self.confirming.is_some() {
            return Err(VaultNativeStatus::Pending);
        }
        let (draft, provenance) = match words {
            Some(words) => (
                VaultDraft::restore_for_network(words, NetworkId::Mainnet)
                    .map_err(|_| VaultNativeStatus::InvalidInput)?,
                BackupProvenance::Restored,
            ),
            None => (
                VaultDraft::generate_for_network(NetworkId::Mainnet)
                    .map_err(|_| VaultNativeStatus::Unavailable)?,
                BackupProvenance::Generated,
            ),
        };
        let token = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
        self.pending = Some(PendingDraft {
            token: Zeroizing::new(token),
            state: PendingDraftState::Backup { draft, provenance },
        });
        Ok(VaultNativeToken { bytes: token })
    }

    fn begin_dice(&mut self, now: Instant) -> Result<VaultNativeToken, VaultNativeStatus> {
        self.expire(now);
        if self.pending.is_some() || self.confirming.is_some() {
            return Err(VaultNativeStatus::Pending);
        }
        let dice = DiceEntropyDraft::generate_for_network(NetworkId::Mainnet)
            .map_err(|_| VaultNativeStatus::Unavailable)?;
        let token = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
        self.pending = Some(PendingDraft {
            token: Zeroizing::new(token),
            state: PendingDraftState::Dice(Box::new(dice)),
        });
        Ok(VaultNativeToken { bytes: token })
    }

    fn current(
        &mut self,
        token: VaultNativeToken,
        now: Instant,
    ) -> Result<&PendingDraft, VaultNativeStatus> {
        if self.expire(now) {
            return Err(VaultNativeStatus::Expired);
        }
        if self
            .confirming
            .as_ref()
            .is_some_and(|pending| *pending.token == token.bytes)
        {
            return Err(VaultNativeStatus::Pending);
        }
        self.pending
            .as_ref()
            .filter(|pending| *pending.token == token.bytes)
            .ok_or(VaultNativeStatus::InvalidLease)
    }

    fn current_mut(
        &mut self,
        token: VaultNativeToken,
        now: Instant,
    ) -> Result<&mut PendingDraft, VaultNativeStatus> {
        if self.expire(now) {
            return Err(VaultNativeStatus::Expired);
        }
        if self
            .confirming
            .as_ref()
            .is_some_and(|pending| *pending.token == token.bytes)
        {
            return Err(VaultNativeStatus::Pending);
        }
        self.pending
            .as_mut()
            .filter(|pending| *pending.token == token.bytes)
            .ok_or(VaultNativeStatus::InvalidLease)
    }

    fn words(
        &mut self,
        token: VaultNativeToken,
        now: Instant,
    ) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
        let PendingDraftState::Backup { draft, .. } = &self.current(token, now)?.state else {
            return Err(VaultNativeStatus::Pending);
        };
        let words = draft
            .word_indices()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let mut bytes = Zeroizing::new(Vec::with_capacity(WORD_COUNT * 2));
        for word in words.iter() {
            bytes.extend_from_slice(&word.to_be_bytes());
        }
        Ok(bytes)
    }

    fn dice_base_words(
        &mut self,
        token: VaultNativeToken,
        now: Instant,
    ) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
        let PendingDraftState::Dice(dice) = &self.current(token, now)?.state else {
            return Err(VaultNativeStatus::BindingMismatch);
        };
        let words = dice
            .base_word_indices()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let mut bytes = Zeroizing::new(Vec::with_capacity(WORD_COUNT * 2));
        for word in words.iter() {
            bytes.extend_from_slice(&word.to_be_bytes());
        }
        Ok(bytes)
    }

    fn dice_append(
        &mut self,
        token: VaultNativeToken,
        face: u32,
        now: Instant,
    ) -> Result<u16, VaultNativeStatus> {
        let face = u8::try_from(face).map_err(|_| VaultNativeStatus::InvalidInput)?;
        let PendingDraftState::Dice(dice) = &mut self.current_mut(token, now)?.state else {
            return Err(VaultNativeStatus::BindingMismatch);
        };
        let count = dice.append_roll(face).map_err(|error| match error {
            VaultError::InvalidDiceRoll => VaultNativeStatus::InvalidInput,
            VaultError::DiceRollLimit => VaultNativeStatus::ResourceLimit,
            _ => VaultNativeStatus::Internal,
        })?;
        u16::try_from(count).map_err(|_| VaultNativeStatus::Internal)
    }

    fn dice_undo(
        &mut self,
        token: VaultNativeToken,
        now: Instant,
    ) -> Result<u16, VaultNativeStatus> {
        let PendingDraftState::Dice(dice) = &mut self.current_mut(token, now)?.state else {
            return Err(VaultNativeStatus::BindingMismatch);
        };
        dice.undo_roll().map_err(|_| VaultNativeStatus::Internal)?;
        u16::try_from(dice.roll_count()).map_err(|_| VaultNativeStatus::Internal)
    }

    fn dice_finish(
        &mut self,
        token: VaultNativeToken,
        now: Instant,
    ) -> Result<(), VaultNativeStatus> {
        let PendingDraftState::Dice(dice) = &self.current(token, now)?.state else {
            return Err(VaultNativeStatus::BindingMismatch);
        };
        dice.validate().map_err(|error| match error {
            VaultError::InsufficientDiceRolls => VaultNativeStatus::InsufficientDiceRolls,
            VaultError::BiasedDiceRolls => VaultNativeStatus::BiasedDiceRolls,
            VaultError::DiceRollLimit => VaultNativeStatus::ResourceLimit,
            _ => VaultNativeStatus::Internal,
        })?;

        let pending = self.pending.take().ok_or(VaultNativeStatus::InvalidLease)?;
        let PendingDraftState::Dice(dice) = pending.state else {
            return Err(VaultNativeStatus::BindingMismatch);
        };
        let draft = dice.finish_boxed().map_err(|error| match error {
            VaultError::EntropyUnavailable => VaultNativeStatus::Unavailable,
            _ => VaultNativeStatus::Internal,
        })?;
        self.pending = Some(PendingDraft {
            token: pending.token,
            state: PendingDraftState::Backup {
                draft,
                provenance: BackupProvenance::Dice,
            },
        });
        Ok(())
    }

    fn challenge(
        &mut self,
        token: VaultNativeToken,
        now: Instant,
    ) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
        let PendingDraftState::Backup { draft, provenance } = &self.current(token, now)?.state
        else {
            return Err(VaultNativeStatus::Pending);
        };
        if *provenance == BackupProvenance::Restored {
            return Err(VaultNativeStatus::BindingMismatch);
        }
        Ok(Zeroizing::new(draft.confirmation_positions().to_vec()))
    }

    fn check_confirmation(
        &mut self,
        token: VaultNativeToken,
        answers: &[u16],
        now: Instant,
    ) -> Result<VaultBackupCheckResult, VaultNativeStatus> {
        let PendingDraftState::Backup { draft, provenance } =
            &mut self.current_mut(token, now)?.state
        else {
            return Err(VaultNativeStatus::Pending);
        };
        if *provenance == BackupProvenance::Restored {
            return Err(VaultNativeStatus::BindingMismatch);
        }
        let outcome = draft
            .check_confirmation(answers)
            .map_err(|_| VaultNativeStatus::InvalidInput)?;
        Ok(match outcome {
            BackupConfirmation::Matched { attempts_remaining } => VaultBackupCheckResult {
                status: VaultNativeStatus::Ok,
                attempts_remaining: u32::from(attempts_remaining),
            },
            BackupConfirmation::Mismatch { attempts_remaining } => VaultBackupCheckResult {
                status: VaultNativeStatus::BackupMismatch,
                attempts_remaining: u32::from(attempts_remaining),
            },
            BackupConfirmation::Exhausted => {
                // The core erased the entropy; drop only the exact locked owner.
                self.pending = None;
                VaultBackupCheckResult::failure(VaultNativeStatus::BackupExhausted)
            }
        })
    }

    fn take_confirmation(
        &mut self,
        token: VaultNativeToken,
        now: Instant,
    ) -> Result<VaultDraft, VaultNativeStatus> {
        let PendingDraftState::Backup { draft, provenance } = &self.current(token, now)?.state
        else {
            return Err(VaultNativeStatus::Pending);
        };
        if *provenance == BackupProvenance::Restored || !draft.confirmation_verified() {
            return Err(VaultNativeStatus::BindingMismatch);
        }
        let pending = self.pending.take().ok_or(VaultNativeStatus::InvalidLease)?;
        self.confirming = Some(ConfirmingDraft {
            token: pending.token,
            opened_at: now,
            timeout: DRAFT_TIMEOUT,
        });
        let PendingDraftState::Backup { draft, .. } = pending.state else {
            unreachable!("backup state checked before ownership transfer")
        };
        Ok(draft)
    }

    fn take_restore_completion(
        &mut self,
        token: VaultNativeToken,
        now: Instant,
    ) -> Result<VaultDraft, VaultNativeStatus> {
        let PendingDraftState::Backup { provenance, .. } = &self.current(token, now)?.state else {
            return Err(VaultNativeStatus::BindingMismatch);
        };
        if *provenance != BackupProvenance::Restored {
            return Err(VaultNativeStatus::BindingMismatch);
        }
        let pending = self.pending.take().ok_or(VaultNativeStatus::InvalidLease)?;
        self.confirming = Some(ConfirmingDraft {
            token: pending.token,
            opened_at: now,
            timeout: DRAFT_TIMEOUT,
        });
        let PendingDraftState::Backup { draft, .. } = pending.state else {
            unreachable!("restore provenance checked before ownership transfer")
        };
        Ok(draft)
    }

    fn commit_confirmation(
        &mut self,
        token: VaultNativeToken,
        payload: Result<Zeroizing<Vec<u8>>, VaultNativeStatus>,
        now: Instant,
    ) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
        if self.expire(now) {
            return Err(VaultNativeStatus::Expired);
        }
        if self
            .confirming
            .as_ref()
            .is_none_or(|pending| *pending.token != token.bytes)
        {
            return Err(VaultNativeStatus::InvalidLease);
        }
        self.confirming = None;
        payload
    }

    fn reset(&mut self) {
        self.pending = None;
        self.confirming = None;
    }

    fn abort(&mut self, token: VaultNativeToken, now: Instant) -> VaultNativeStatus {
        if self.expire(now) {
            return VaultNativeStatus::Expired;
        }
        let matches = self
            .pending
            .as_ref()
            .is_some_and(|pending| *pending.token == token.bytes)
            || self
                .confirming
                .as_ref()
                .is_some_and(|pending| *pending.token == token.bytes);
        if !matches {
            return VaultNativeStatus::InvalidLease;
        }
        self.reset();
        VaultNativeStatus::Ok
    }
}

fn with_draft<T>(f: impl FnOnce(&mut DraftOwner) -> T) -> Result<T, VaultNativeStatus> {
    crate::ensure_custody_healthy()?;
    let mut draft = DRAFT
        .get_or_init(|| Mutex::new(DraftOwner::default()))
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)?;
    Ok(f(&mut draft))
}

pub(super) fn is_poisoned() -> bool {
    DRAFT.get().is_some_and(Mutex::is_poisoned)
}

/// Terminal erasure only; never clear poison or admit a new draft here.
pub(super) fn reset_draft() {
    let mut owner = DRAFT
        .get_or_init(|| Mutex::new(DraftOwner::default()))
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    let retired = std::mem::take(&mut *owner);
    drop(owner);
    drop(retired);
}

pub(super) fn has_draft(now: Instant) -> bool {
    with_draft(|draft| {
        draft.expire(now);
        draft.pending.is_some() || draft.confirming.is_some()
    })
    .unwrap_or(true)
}

/// Snapshot only an already-approved current draft. The bounded entropy copy
/// belongs to this one storage operation; expensive account derivation holds no mutex.
pub(super) fn prepare_wallet_storage(
    token: VaultNativeToken,
    restored: bool,
    answers: &[u8],
) -> Result<Zeroizing<[u8; PAYLOAD_BYTES]>, VaultNativeStatus> {
    let material = with_draft(|owner| {
        let PendingDraftState::Backup { draft, provenance } =
            &owner.current(token, Instant::now())?.state
        else {
            return Err(VaultNativeStatus::BindingMismatch);
        };
        if restored {
            if *provenance != BackupProvenance::Restored || !answers.is_empty() {
                return Err(VaultNativeStatus::BindingMismatch);
            }
            draft
                .prepare_restored_storage()
                .map_err(|_| VaultNativeStatus::BindingMismatch)
        } else {
            if *provenance == BackupProvenance::Restored || answers.len() != CONFIRMATION_COUNT * 2
            {
                return Err(VaultNativeStatus::BindingMismatch);
            }
            let words = decode_words(answers, CONFIRMATION_COUNT)?;
            draft
                .prepare_confirmed_storage(&words)
                .map_err(|_| VaultNativeStatus::BindingMismatch)
        }
    })??;
    let payload = material
        .protected_payload()
        .map_err(|_| VaultNativeStatus::Internal)?;
    wallet_storage_is_current(token)?;
    Ok(payload)
}

pub(super) fn wallet_storage_is_current(token: VaultNativeToken) -> Result<(), VaultNativeStatus> {
    with_draft(|owner| owner.current(token, Instant::now()).map(|_| ()))?
}

/// Called only after exact authenticated document readback. Taking this stable
/// owner erases the original draft outside the mutex; pre-ACK failures do not.
pub(super) fn commit_wallet_storage(token: VaultNativeToken) -> Result<(), VaultNativeStatus> {
    let retired = with_draft(|owner| {
        owner.current(token, Instant::now())?;
        owner.pending.take().ok_or(VaultNativeStatus::InvalidLease)
    })??;
    drop(retired);
    Ok(())
}

fn derive_confirmed_payload(
    draft: VaultDraft,
    answers: &[u16],
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    let material = draft
        .confirm(answers)
        .map_err(|_| VaultNativeStatus::InvalidInput)?;
    let payload = material
        .protected_payload()
        .map_err(|_| VaultNativeStatus::Internal)?;
    Ok(Zeroizing::new(payload.to_vec()))
}

fn derive_restored_payload(draft: VaultDraft) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    let material = draft
        .complete_restore()
        .map_err(|_| VaultNativeStatus::BindingMismatch)?;
    let payload = material
        .protected_payload()
        .map_err(|_| VaultNativeStatus::Internal)?;
    Ok(Zeroizing::new(payload.to_vec()))
}

fn begin(words: Option<&[u16]>) -> Result<VaultNativeToken, VaultNativeStatus> {
    // All cross-owner acquisition uses request -> draft order.
    native_api::with_owner(|owner| {
        owner.clear_expired(Instant::now());
        if !owner.is_idle() {
            return Err(VaultNativeStatus::Pending);
        }
        with_draft(|draft| draft.begin(words, Instant::now()))?
    })?
}

fn begin_dice() -> Result<VaultNativeToken, VaultNativeStatus> {
    // All cross-owner acquisition uses request -> draft order.
    native_api::with_owner(|owner| {
        owner.clear_expired(Instant::now());
        if !owner.is_idle() {
            return Err(VaultNativeStatus::Pending);
        }
        with_draft(|draft| draft.begin_dice(Instant::now()))?
    })?
}

fn lease_result(result: Result<VaultNativeToken, VaultNativeStatus>) -> VaultNativeLeaseResult {
    match result {
        Ok(lease) => VaultNativeLeaseResult {
            status: VaultNativeStatus::Ok,
            lease,
        },
        Err(status) => VaultNativeLeaseResult::failure(status),
    }
}

fn buffer_result(result: Result<Zeroizing<Vec<u8>>, VaultNativeStatus>) -> VaultNativeFinishResult {
    match result {
        Ok(mut bytes) => VaultNativeFinishResult {
            status: VaultNativeStatus::Ok,
            response: into_buffer(std::mem::take(&mut *bytes)),
        },
        Err(status) => VaultNativeFinishResult::failure(status),
    }
}

/// Public English dictionary only; individual words are static public data.
#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_dictionary() -> VaultNativeFinishResult {
    let _network_entry = crate::network_api::entry();
    buffer_result(
        catch_unwind(|| {
            let mut bytes = Zeroizing::new(Vec::with_capacity(16 * 1024));
            for index in 0..2048 {
                bytes.extend_from_slice(
                    english_word(index)
                        .ok_or(VaultNativeStatus::Internal)?
                        .as_bytes(),
                );
                bytes.push(b'\n');
            }
            Ok(bytes)
        })
        .unwrap_or(Err(VaultNativeStatus::Internal)),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_create() -> VaultNativeLeaseResult {
    let _network_entry = crate::network_api::entry();
    lease_result(catch_unwind(|| begin(None)).unwrap_or(Err(VaultNativeStatus::Internal)))
}

/// Starts one optional physical-dice creation draft. The returned pending
/// token remains untimed through preview, roll entry and backup editing.
#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_create_dice() -> VaultNativeLeaseResult {
    let _network_entry = crate::network_api::entry();
    lease_result(catch_unwind(begin_dice).unwrap_or(Err(VaultNativeStatus::Internal)))
}

/// Returns the fresh raw 32-byte OS base as its reversible 24-word BIP39 index
/// representation. These are pre-mix recomputation words, not the final backup.
#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_dice_base_words(
    token: VaultNativeToken,
) -> VaultNativeFinishResult {
    let _network_entry = crate::network_api::entry();
    buffer_result(
        catch_unwind(|| with_draft(|draft| draft.dice_base_words(token, Instant::now()))?)
            .unwrap_or(Err(VaultNativeStatus::Internal)),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_dice_append(
    token: VaultNativeToken,
    face: u32,
) -> VaultDiceMutationResult {
    let _network_entry = crate::network_api::entry();
    let result =
        catch_unwind(|| with_draft(|draft| draft.dice_append(token, face, Instant::now()))?)
            .unwrap_or(Err(VaultNativeStatus::Internal));
    match result {
        Ok(count) => VaultDiceMutationResult::success(count),
        Err(status) => VaultDiceMutationResult::failure(status),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_dice_undo(token: VaultNativeToken) -> VaultDiceMutationResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(|| with_draft(|draft| draft.dice_undo(token, Instant::now()))?)
        .unwrap_or(Err(VaultNativeStatus::Internal));
    match result {
        Ok(count) => VaultDiceMutationResult::success(count),
        Err(status) => VaultDiceMutationResult::failure(status),
    }
}

/// Consumes a valid dice mix into the ordinary backup draft under the same
/// untimed pending token. Short or biased input remains editable. The finite
/// confirming clock starts only when final confirmation claims the draft.
#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_dice_finish(token: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    match catch_unwind(|| with_draft(|draft| draft.dice_finish(token, Instant::now()))?) {
        Ok(Ok(())) => VaultNativeStatus::Ok,
        Ok(Err(status)) => status,
        Err(_) => VaultNativeStatus::Internal,
    }
}

fn decode_words(bytes: &[u8], count: usize) -> Result<Zeroizing<Vec<u16>>, VaultNativeStatus> {
    if bytes.len() != count * 2 {
        return Err(VaultNativeStatus::InvalidInput);
    }
    let mut words = Zeroizing::new(Vec::with_capacity(count));
    for pair in bytes.chunks_exact(2) {
        let word = u16::from_be_bytes([pair[0], pair[1]]);
        if word >= 2048 {
            return Err(VaultNativeStatus::InvalidInput);
        }
        words.push(word);
    }
    Ok(words)
}

/// # Safety
/// `input` must remain valid, readable, and unchanged for `len` bytes during
/// this call, with no concurrent mutation. The native caller clears it after
/// the call returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_custody_restore(
    input: *const u8,
    len: usize,
) -> VaultNativeLeaseResult {
    let _network_entry = crate::network_api::entry();
    lease_result(
        catch_unwind(AssertUnwindSafe(|| {
            if input.is_null() || len != WORD_COUNT * 2 {
                return Err(VaultNativeStatus::InvalidInput);
            }
            // SAFETY: The exact length was checked above, and the caller
            // contract keeps this region valid and unchanged without concurrent
            // mutation.
            let words = decode_words(
                unsafe { std::slice::from_raw_parts(input, len) },
                WORD_COUNT,
            )?;
            begin(Some(&words))
        }))
        .unwrap_or(Err(VaultNativeStatus::Internal)),
    )
}

/// Completes only the exact checksum-validated restore draft. Generated and
/// dice-created drafts remain in the ordinary backup-confirmation flow.
#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_complete_restore(
    token: VaultNativeToken,
) -> VaultNativeFinishResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| {
        let draft = with_draft(|owner| owner.take_restore_completion(token, Instant::now()))??;
        // Derivation holds no mutex, so background/reset can invalidate it.
        let payload = derive_restored_payload(draft);
        with_draft(|owner| owner.commit_confirmation(token, payload, Instant::now()))?
    }))
    .unwrap_or_else(|_| {
        let _ = with_draft(|draft| draft.abort(token, Instant::now()));
        Err(VaultNativeStatus::Internal)
    });
    buffer_result(result)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_words(token: VaultNativeToken) -> VaultNativeFinishResult {
    let _network_entry = crate::network_api::entry();
    buffer_result(
        catch_unwind(|| with_draft(|draft| draft.words(token, Instant::now()))?)
            .unwrap_or(Err(VaultNativeStatus::Internal)),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_challenge(token: VaultNativeToken) -> VaultNativeFinishResult {
    let _network_entry = crate::network_api::entry();
    buffer_result(
        catch_unwind(|| with_draft(|draft| draft.challenge(token, Instant::now()))?)
            .unwrap_or(Err(VaultNativeStatus::Internal)),
    )
}

/// Checks one answer set against the exact Rust-owned draft without consuming it.
/// No protected-work clock or payload is created.
///
/// # Safety
/// `input` must be readable and unchanged for exactly `len` bytes during this
/// call. Only three big-endian u16 dictionary indices are admitted.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_custody_check_confirmation(
    token: VaultNativeToken,
    input: *const u8,
    len: usize,
) -> VaultBackupCheckResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len != CONFIRMATION_COUNT * 2 {
            return Err(VaultNativeStatus::InvalidInput);
        }
        // SAFETY: Exact size checked; caller keeps the native answer bytes valid.
        let words = decode_words(
            unsafe { std::slice::from_raw_parts(input, len) },
            CONFIRMATION_COUNT,
        )?;
        with_draft(|draft| draft.check_confirmation(token, &words, Instant::now()))?
    }))
    .unwrap_or_else(|_| {
        let _ = with_draft(|draft| draft.abort(token, Instant::now()));
        Err(VaultNativeStatus::Internal)
    });
    result.unwrap_or_else(VaultBackupCheckResult::failure)
}

/// # Safety
/// `input` must remain valid, readable, and unchanged for `len` bytes during
/// this call, with no concurrent mutation. It contains three big-endian word
/// indices for a generated or dice-created draft only; restored drafts use
/// [`vault_custody_complete_restore`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_custody_confirm(
    token: VaultNativeToken,
    input: *const u8,
    len: usize,
) -> VaultNativeFinishResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len != CONFIRMATION_COUNT * 2 {
            let _ = with_draft(|draft| draft.abort(token, Instant::now()));
            return Err(VaultNativeStatus::InvalidInput);
        }
        // SAFETY: The exact length was checked above, and the caller contract
        // keeps this region valid and unchanged without concurrent mutation.
        let words = match decode_words(
            unsafe { std::slice::from_raw_parts(input, len) },
            CONFIRMATION_COUNT,
        ) {
            Ok(words) => words,
            Err(status) => {
                let _ = with_draft(|draft| draft.abort(token, Instant::now()));
                return Err(status);
            }
        };
        let draft = with_draft(|owner| owner.take_confirmation(token, Instant::now()))??;
        // Derivation holds no mutex, so background/reset can invalidate it.
        let payload = derive_confirmed_payload(draft, &words);
        with_draft(|owner| owner.commit_confirmation(token, payload, Instant::now()))?
    }))
    .unwrap_or_else(|_| {
        let _ = with_draft(|draft| draft.abort(token, Instant::now()));
        Err(VaultNativeStatus::Internal)
    });
    buffer_result(result)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_abort(token: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    if viewing_api::cleanup_if_poisoned() {
        return VaultNativeStatus::Internal;
    }
    catch_unwind(|| {
        with_draft(|draft| draft.abort(token, Instant::now()))
            .unwrap_or(VaultNativeStatus::Internal)
    })
    .unwrap_or(VaultNativeStatus::Internal)
}

/// Renders one canonical protocol-v1 account map for native QR presentation.
/// The input is public account data, but remains outside the Dart channel.
///
/// # Safety
/// `input` must remain valid, readable, and unchanged for `len` bytes during
/// this call, with no concurrent mutation.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_custody_render_account(
    input: *const u8,
    len: usize,
) -> VaultNativeDisplayResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len == 0 || len > display::MAX_ACCOUNT_BYTES {
            return Err(if len > display::MAX_ACCOUNT_BYTES {
                VaultNativeStatus::ResourceLimit
            } else {
                VaultNativeStatus::InvalidInput
            });
        }
        // SAFETY: Null and bounds were checked above, and the caller contract
        // keeps this region valid and unchanged without concurrent mutation.
        display::account_bytes_display(unsafe { std::slice::from_raw_parts(input, len) }).map_err(
            |error| match error {
                StableError::WrongNetwork => VaultNativeStatus::NetworkMismatch,
                StableError::UnsupportedRequest => VaultNativeStatus::UnsupportedRequest,
                StableError::UnsupportedVersion => VaultNativeStatus::UnsupportedVersion,
                StableError::InputTooLarge | StableError::TransportLimit => {
                    VaultNativeStatus::ResourceLimit
                }
                _ => VaultNativeStatus::InvalidInput,
            },
        )
    }))
    .unwrap_or(Err(VaultNativeStatus::Internal));
    match result {
        Ok(output) if !output.is_empty() && output.len() <= display::MAX_DISPLAY_BYTES => {
            VaultNativeDisplayResult {
                status: VaultNativeStatus::Ok,
                display: into_buffer(output),
                lifetime_kind: 0,
                remaining_ms: 0,
            }
        }
        Ok(_) => VaultNativeDisplayResult {
            status: VaultNativeStatus::ResponseLimit,
            display: VaultMobileBuffer::empty(),
            lifetime_kind: 0,
            remaining_ms: 0,
        },
        Err(status) => VaultNativeDisplayResult {
            status,
            display: VaultMobileBuffer::empty(),
            lifetime_kind: 0,
            remaining_ms: 0,
        },
    }
}

/// Validate the sole custody record completely before explicitly deriving the
/// native-selected transaction network. QR/request data never selects custody.
pub(super) fn material_for_network(
    payload: &[u8],
    network: NetworkId,
) -> Result<VaultMaterial, VaultNativeStatus> {
    vault_core::native_vault::VerifiedVaultCustody::from_protected_payload(payload)
        .map(|custody| custody.derive_network_material(network))
        .map_err(|_| VaultNativeStatus::InvalidInput)
}

pub(super) fn selected_material(payload: &[u8]) -> Result<VaultMaterial, VaultNativeStatus> {
    material_for_network(payload, selected_network())
}

fn network_status(payload: &[u8]) -> VaultNativeStatus {
    match selected_material(payload) {
        Ok(_) => VaultNativeStatus::Ok,
        Err(status) => status,
    }
}

#[cfg(test)]
pub(super) fn compiled_account_export(
    material: &VaultMaterial,
) -> Result<AccountExport, VaultNativeStatus> {
    let export = material
        .account_export()
        .map_err(|_| VaultNativeStatus::Internal)?;
    Ok(export)
}

#[cfg(test)]
fn export_account(payload: &[u8]) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    let material = selected_material(payload)?;
    let export = compiled_account_export(&material)?;
    Message::AccountExport(export)
        .encode()
        .map(Zeroizing::new)
        .map_err(|_| VaultNativeStatus::ResponseLimit)
}

fn begin_review_scan_with_context(
    owner: &mut SessionOwner,
    account: SigningAccountContext,
    profile: SigningProfile,
    viewing_generation: u64,
    now: Instant,
) -> Result<(VaultNativeToken, qr_lifetime::QrLifetime), VaultNativeStatus> {
    owner.clear_expired(now);
    if !owner.is_idle() || has_draft(now) {
        return Err(VaultNativeStatus::Pending);
    }
    let handle = owner
        .scan_begin_account(account, profile, viewing_generation, now)
        .map(|bytes| VaultNativeToken { bytes })
        .map_err(|error| match error {
            StableError::SessionPending => VaultNativeStatus::Pending,
            _ => VaultNativeStatus::Internal,
        })?;
    let SessionState::Scanning(value) = &owner.state else {
        return Err(VaultNativeStatus::Internal);
    };
    Ok((handle, value.lifetime))
}

/// Adopts a vault-derived viewing context in the shared scan/review owner.
/// This performs no approval or signing. The trusted native caller must enforce
/// protected retrieval and exact-owner transfer/cleanup before exposing a handle.
#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_begin_review_scan() -> VaultScanResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| {
        let snapshot = viewing_api::snapshot()?;
        viewing_api::with_publication_fence(snapshot.generation, |owner, current| {
            if !current {
                return Err(VaultNativeStatus::ViewingStale);
            }
            begin_review_scan_with_context(
                owner,
                snapshot.identity.signing_account().clone(),
                SigningProfile::Ordinary,
                snapshot.generation,
                Instant::now(),
            )
        })?
    }))
    .unwrap_or(Err(VaultNativeStatus::Internal));
    match result {
        Ok((handle, lifetime)) => VaultScanResult::success(handle, lifetime),
        Err(status) => VaultScanResult::failure(status),
    }
}

/// Adopts a vault-derived context for the exact bounded two-to-four recipient
/// profile. This entry point is native-only and is not dispatched by Flutter.
#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_begin_multiple_recipient_review_scan() -> VaultScanResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| {
        let snapshot = viewing_api::snapshot()?;
        viewing_api::with_publication_fence(snapshot.generation, |owner, current| {
            if !current {
                return Err(VaultNativeStatus::ViewingStale);
            }
            begin_review_scan_with_context(
                owner,
                snapshot.identity.signing_account().clone(),
                SigningProfile::MultipleRecipientV1,
                snapshot.generation,
                Instant::now(),
            )
        })?
    }))
    .unwrap_or(Err(VaultNativeStatus::Internal));
    match result {
        Ok((handle, lifetime)) => VaultScanResult::success(handle, lifetime),
        Err(status) => VaultScanResult::failure(status),
    }
}

/// Adopts a vault-derived context for the exact bounded independent transaction
/// batch profile. It performs no approval, signing, or response publication.
#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_begin_independent_batch_review_scan() -> VaultScanResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| {
        let snapshot = viewing_api::snapshot()?;
        viewing_api::with_publication_fence(snapshot.generation, |owner, current| {
            if !current {
                return Err(VaultNativeStatus::ViewingStale);
            }
            begin_review_scan_with_context(
                owner,
                snapshot.identity.signing_account().clone(),
                SigningProfile::IndependentTransactionBatchV1,
                snapshot.generation,
                Instant::now(),
            )
        })?
    }))
    .unwrap_or(Err(VaultNativeStatus::Internal));
    match result {
        Ok((handle, lifetime)) => VaultScanResult::success(handle, lifetime),
        Err(status) => VaultScanResult::failure(status),
    }
}

#[cfg(test)]
fn begin_review_scan(
    owner: &mut SessionOwner,
    payload: &[u8],
    profile: SigningProfile,
    now: Instant,
) -> Result<VaultNativeToken, VaultNativeStatus> {
    let identity = selected_material(payload)?
        .into_process_viewing_identity()
        .map_err(|_| VaultNativeStatus::Internal)?;
    begin_review_scan_with_context(owner, identity.signing_account().clone(), profile, 0, now)
        .map(|(handle, _)| handle)
}

/// Validates canonical custody before deriving the native-selected transaction
/// network: 0 valid, 1 invalid. Noncanonical record domains are invalid.
/// This grants no request or signing authority.
/// # Safety
/// `input` must remain valid, readable, and unchanged for `len` bytes during
/// this call, with no concurrent mutation, and be cleared by the native caller.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_custody_network_status(
    input: *const u8,
    len: usize,
) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len != PAYLOAD_BYTES {
            return VaultNativeStatus::InvalidInput;
        }
        // SAFETY: The exact length was checked above, and the caller contract
        // keeps this region valid and unchanged without concurrent mutation.
        network_status(unsafe { std::slice::from_raw_parts(input, len) })
    }))
    .unwrap_or(VaultNativeStatus::Internal)
}

/// Validates the complete canonical Mainnet custody record. Noncanonical
/// record domains fail validation; request NetworkId checks are separate.
/// # Safety
/// `input` must remain valid, readable, and unchanged for `len` bytes during
/// this call, with no concurrent mutation, and be cleared by the native caller.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_custody_validate(input: *const u8, len: usize) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len != PAYLOAD_BYTES {
            return VaultNativeStatus::InvalidInput;
        }
        // SAFETY: The exact length was checked above, and the caller contract
        // keeps this region valid and unchanged without concurrent mutation.
        match vault_core::native_vault::VerifiedVaultCustody::from_protected_payload(unsafe {
            std::slice::from_raw_parts(input, len)
        }) {
            Ok(_) => VaultNativeStatus::Ok,
            Err(_) => VaultNativeStatus::InvalidInput,
        }
    }))
    .unwrap_or(VaultNativeStatus::Internal)
}

#[cfg(test)]
pub(super) fn reset_poison_for_test() {
    reset_draft();
    if let Some(owner) = DRAFT.get() {
        owner.clear_poison();
    }
}

#[cfg(test)]
pub(super) fn poison_with_draft_for_test() -> VaultNativeToken {
    let token = with_draft(|owner| owner.begin(None, Instant::now()))
        .unwrap()
        .unwrap();
    let panic = catch_unwind(|| {
        let _draft = DRAFT.get().unwrap().lock().unwrap();
        panic!("test-only draft owner poison");
    });
    assert!(panic.is_err());
    token
}

#[cfg(test)]
pub(super) fn assert_draft_empty_for_test() {
    let owner = DRAFT
        .get_or_init(|| Mutex::new(DraftOwner::default()))
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    assert!(owner.pending.is_none());
    assert!(owner.confirming.is_none());
}

#[cfg(test)]
mod tests {
    use super::*;
    use sha2::{Digest as _, Sha256};
    use vault_core::dice_entropy::MAX_DICE_ROLLS;

    #[cfg(any(target_arch = "aarch64", target_arch = "x86_64"))]
    fn check_secret_source_slot_after_draft_transfer(restored: bool) {
        let _global = crate::global_c_abi_test_guard();
        reset_draft();
        let mut owner = DRAFT.get().unwrap().lock().unwrap();
        let now = Instant::now();
        let restore_words = words_from_entropy([0x42; 32]);
        let token = owner
            .begin(restored.then_some(restore_words.as_slice()), now)
            .unwrap();
        let words = packet_words(owner.words(token, now).unwrap().as_slice());
        let entropy = Zeroizing::new(entropy_from_words(&words));
        let address = std::ptr::from_ref(&*owner).cast::<u8>();
        let length = std::mem::size_of_val(&*owner);
        let draft = if restored {
            owner.take_restore_completion(token, now).unwrap()
        } else {
            let positions = owner.challenge(token, now).unwrap();
            let answers = positions
                .iter()
                .map(|p| words[*p as usize])
                .collect::<Vec<_>>();
            assert_eq!(
                owner
                    .check_confirmation(token, &answers, now)
                    .unwrap()
                    .status,
                VaultNativeStatus::Ok
            );
            std::hint::black_box(&mut *owner);
            owner.take_confirmation(token, now).unwrap()
        };
        let moved_words_match = draft.word_indices().unwrap().as_slice() == words.as_slice();
        // SAFETY: DRAFT's mutex still owns the original live allocation and
        // excludes mutation. The observer does not read a moved Rust value.
        let bytes = unsafe { crate::secret_memory::snapshot(address, length) };
        let residue = bytes
            .windows(entropy.len())
            .any(|value| value == entropy.as_slice());
        drop(owner);
        reset_draft();
        drop(draft);
        assert!(moved_words_match);
        assert!(
            !residue,
            "the original draft owner still contains moved entropy"
        );
    }

    #[cfg(any(target_arch = "aarch64", target_arch = "x86_64"))]
    #[test]
    fn secret_source_slot_is_clear_after_create_transfer() {
        check_secret_source_slot_after_draft_transfer(false);
    }

    #[cfg(any(target_arch = "aarch64", target_arch = "x86_64"))]
    #[test]
    fn secret_source_slot_is_clear_after_restore_transfer() {
        check_secret_source_slot_after_draft_transfer(true);
    }

    fn confirm(
        owner: &mut DraftOwner,
        token: VaultNativeToken,
        answers: &[u16],
        now: Instant,
    ) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
        let checked = owner.check_confirmation(token, answers, now)?;
        if checked.status != VaultNativeStatus::Ok {
            return Err(checked.status);
        }
        let draft = owner.take_confirmation(token, now)?;
        let payload = derive_confirmed_payload(draft, answers);
        owner.commit_confirmation(token, payload, now)
    }

    fn complete_restore(
        owner: &mut DraftOwner,
        token: VaultNativeToken,
        now: Instant,
    ) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
        let draft = owner.take_restore_completion(token, now)?;
        let payload = derive_restored_payload(draft);
        owner.commit_confirmation(token, payload, now)
    }

    fn words() -> Zeroizing<Vec<u16>> {
        let mut words = Zeroizing::new(vec![0; WORD_COUNT]);
        words[23] = 102;
        words
    }

    fn packet_words(bytes: &[u8]) -> [u16; WORD_COUNT] {
        assert_eq!(bytes.len(), WORD_COUNT * 2);
        let mut words = [0; WORD_COUNT];
        for (target, pair) in words.iter_mut().zip(bytes.chunks_exact(2)) {
            *target = u16::from_be_bytes([pair[0], pair[1]]);
        }
        words
    }

    fn entropy_from_words(words: &[u16; WORD_COUNT]) -> [u8; 32] {
        let mut entropy = [0; 32];
        for (index, word) in words.iter().enumerate() {
            for bit in 0..11 {
                let offset = index * 11 + bit;
                if offset < 256 {
                    entropy[offset / 8] |= (((word >> (10 - bit)) & 1) as u8) << (7 - offset % 8);
                }
            }
        }
        let checksum = <[u8; 32]>::from(Sha256::digest(entropy));
        assert_eq!((words[23] & 0xff) as u8, checksum[0]);
        entropy
    }

    fn words_from_entropy(entropy: [u8; 32]) -> [u16; WORD_COUNT] {
        let checksum = <[u8; 32]>::from(Sha256::digest(entropy));
        let mut bits = [0; 33];
        bits[..32].copy_from_slice(&entropy);
        bits[32] = checksum[0];
        let mut words = [0; WORD_COUNT];
        for (index, target) in words.iter_mut().enumerate() {
            let mut word = 0u16;
            for bit in 0..11 {
                let offset = index * 11 + bit;
                word |= u16::from((bits[offset / 8] >> (7 - offset % 8)) & 1) << (10 - bit);
            }
            *target = word;
        }
        words
    }

    fn coldcard_result_words(base_words: &[u16; WORD_COUNT], rolls: &[u8]) -> [u16; WORD_COUNT] {
        let mut user = Sha256::new();
        user.update(b"CC\x01D");
        user.update(rolls);
        let user = <[u8; 32]>::from(user.finalize());

        let mut mix = Sha256::new();
        mix.update(b"CC\x01SMD");
        mix.update(entropy_from_words(base_words));
        mix.update(user);
        let first = <[u8; 32]>::from(mix.finalize());
        words_from_entropy(<[u8; 32]>::from(Sha256::digest(first)))
    }

    fn append_faces(owner: &mut DraftOwner, token: VaultNativeToken, now: Instant, faces: &[u8]) {
        for (index, face) in faces.iter().copied().enumerate() {
            assert_eq!(
                owner.dice_append(token, u32::from(face), now).unwrap(),
                u16::try_from(index + 1).unwrap()
            );
        }
    }

    fn review_payload() -> Zeroizing<[u8; PAYLOAD_BYTES]> {
        network_payload(selected_network())
    }

    fn network_payload(network: NetworkId) -> Zeroizing<[u8; PAYLOAD_BYTES]> {
        let words = words();
        let draft = VaultDraft::restore_for_network(&words, network).unwrap();
        let answers = Zeroizing::new(
            draft
                .confirmation_positions()
                .iter()
                .map(|position| words[*position as usize])
                .collect::<Vec<_>>(),
        );
        draft
            .confirm(&answers)
            .unwrap()
            .protected_payload()
            .unwrap()
    }

    fn foreign_network() -> NetworkId {
        match selected_network() {
            NetworkId::Mainnet => NetworkId::Testnet,
            NetworkId::Testnet => NetworkId::Mainnet,
        }
    }

    fn expected_mismatch() -> VaultNativeStatus {
        VaultNativeStatus::InvalidInput
    }

    #[test]
    fn selected_network_record_exports_and_opens_its_own_review() {
        let _global = crate::global_c_abi_test_guard();
        let payload = network_payload(selected_network());
        let stored = payload.to_vec();
        let historical = selected_material(payload.as_slice())
            .unwrap()
            .account_export()
            .unwrap();

        let encoded = export_account(payload.as_slice()).unwrap();
        let Message::AccountExport(export) =
            Message::decode_for_ur_type(UrMessageType::Account.as_str(), encoded.as_slice())
                .unwrap()
        else {
            panic!("expected account export")
        };
        assert_eq!(export.network, selected_network());

        assert_eq!(export.account_commitment, historical.account_commitment);
        assert_eq!(payload.as_slice(), stored.as_slice());
        // SAFETY: Exact readable payload region.
        let status = unsafe { vault_custody_network_status(payload.as_ptr(), payload.len()) };
        assert_eq!(status, VaultNativeStatus::Ok);

        let mut owner = SessionOwner::default();
        begin_review_scan(
            &mut owner,
            payload.as_slice(),
            SigningProfile::Ordinary,
            Instant::now(),
        )
        .unwrap();
        let SessionState::Scanning(scanning) = &owner.state else {
            panic!("expected scanning owner")
        };
        assert_eq!(scanning.authority.account().network(), selected_network());
    }

    #[test]
    fn foreign_record_rejected_by_protected_policy_while_disclosure_uses_selected_view() {
        let _global = crate::global_c_abi_test_guard();
        let payload = network_payload(foreign_network());
        let stored = *payload;
        assert_eq!(
            export_account(payload.as_slice()).err(),
            Some(expected_mismatch())
        );
        let selected = network_payload(selected_network());
        crate::install_viewing_for_test(selected.as_slice());
        // SAFETY: Exact readable payload regions for every direct ABI call.
        unsafe {
            let exported = crate::export_api::export_for_test(1);
            assert_eq!(exported.status, VaultNativeStatus::Ok);
            let encoded = std::slice::from_raw_parts(exported.response.data, exported.response.len);
            let Message::AccountExport(account) =
                Message::decode_for_ur_type(UrMessageType::Account.as_str(), encoded).unwrap()
            else {
                panic!("selected viewing account")
            };
            assert_eq!(account.network, selected_network());
            vault_mobile_free(exported.response);
            // A different record domain is not the canonical custody record.
            assert_eq!(
                vault_custody_validate(payload.as_ptr(), payload.len()),
                VaultNativeStatus::InvalidInput
            );
            assert_eq!(
                vault_custody_network_status(payload.as_ptr(), payload.len()),
                expected_mismatch()
            );
        }
        let mut corrupt = Zeroizing::new(*payload);
        corrupt[48] ^= 1;
        // SAFETY: Exact readable payload regions.
        unsafe {
            assert_eq!(
                vault_custody_network_status(corrupt.as_ptr(), corrupt.len()),
                VaultNativeStatus::InvalidInput
            );
            assert_eq!(
                vault_custody_network_status(ptr::null(), PAYLOAD_BYTES),
                VaultNativeStatus::InvalidInput
            );
        }
        for profile in [
            SigningProfile::Ordinary,
            SigningProfile::MultipleRecipientV1,
            SigningProfile::IndependentTransactionBatchV1,
        ] {
            let mut owner = SessionOwner::default();
            let rejected =
                begin_review_scan(&mut owner, payload.as_slice(), profile, Instant::now());
            assert_eq!(rejected.err(), Some(expected_mismatch()));
            assert!(matches!(owner.state, SessionState::Idle));
        }
        assert_eq!(*payload, stored);
    }

    #[test]
    fn expanded_scan_matches_the_selected_network_policy() {
        let _global = crate::global_c_abi_test_guard();
        let payload = review_payload();
        for profile in [
            SigningProfile::MultipleRecipientV1,
            SigningProfile::IndependentTransactionBatchV1,
        ] {
            let mut owner = SessionOwner::default();
            let now = Instant::now();
            let result = begin_review_scan(&mut owner, payload.as_slice(), profile, now);
            let token = result.unwrap();
            let SessionState::Scanning(scanning) = &owner.state else {
                panic!("expected a scanning owner");
            };
            assert_eq!(scanning.profile, profile);
            assert_eq!(scanning.authority.account().network(), selected_network());
            assert!(owner.cancel_handle(token.bytes, now).is_ok());
        }
    }

    #[test]
    fn protected_review_scan_derives_the_local_account_and_only_reaches_review() {
        let _global = crate::global_c_abi_test_guard();
        let now = Instant::now();
        let payload = review_payload();
        let mut owner = SessionOwner::default();
        let token = begin_review_scan(
            &mut owner,
            payload.as_slice(),
            SigningProfile::Ordinary,
            now,
        )
        .unwrap();
        assert_ne!(token.bytes, [0; HANDLE_BYTES]);
        assert!(matches!(owner.state, SessionState::Scanning(_)));
        let request = Message::decode_for_ur_type(
            UrMessageType::SignRequest.as_str(),
            &crate::tests::selected_vault_wires().1,
        )
        .unwrap();
        let mut encoder = vault_protocol::UrFragmentEncoder::new(&request, 250).unwrap();
        for _ in 0..encoder.fragment_count() {
            owner
                .scan_frame(
                    &hex::encode(token.bytes),
                    &encoder.next_fragment().unwrap(),
                    now,
                )
                .unwrap();
        }
        assert!(matches!(owner.state, SessionState::Reviewing(_)));
        let review: serde_json::Value =
            serde_json::from_slice(&owner.review(&hex::encode(token.bytes), now).unwrap()).unwrap();
        let expected: serde_json::Value = serde_json::from_str(include_str!(
            "../../../fixtures/native-vault/native-review.json"
        ))
        .unwrap();
        match selected_network() {
            NetworkId::Testnet => assert_eq!(review["review"], expected),
            NetworkId::Mainnet => {
                // Policy and values match the frozen pair. The dynamic Mainnet
                // scenario has its own supported height and shuffled action order.
                let actual = &review["review"];
                assert_eq!(actual["network"], "mainnet");
                let account = VaultMaterial::from_protected_payload(payload.as_slice())
                    .unwrap()
                    .account_export()
                    .unwrap();
                assert_eq!(
                    actual["account_commitment"],
                    serde_json::json!(account.account_commitment.as_bytes())
                );
                for pointer in [
                    "/transaction_version",
                    "/consensus_branch_id",
                    "/pool",
                    "/inputs/0/value_zat",
                    "/external/amount_zat",
                    "/external/memo",
                    "/external/memo_kind",
                    "/change/amount_zat",
                    "/change/memo_kind",
                    "/fee_zat",
                    "/action_count",
                ] {
                    assert_eq!(
                        actual.pointer(pointer),
                        expected.pointer(pointer),
                        "{pointer}"
                    );
                }
                let Message::SigningRequest(request) = &request else {
                    panic!("ordinary request");
                };
                let original = pczt::Pczt::parse(request.pczt()).unwrap();
                let spend_index = original
                    .ironwood()
                    .actions()
                    .iter()
                    .position(|action| action.spend().spend_auth_sig().is_none())
                    .unwrap();
                assert_eq!(actual["inputs"][0]["action_index"], spend_index);
                for (pointer, value) in [
                    (
                        "/external/action_index",
                        vault_test_host::fixture::EXTERNAL_VALUE,
                    ),
                    (
                        "/change/action_index",
                        vault_test_host::fixture::CHANGE_VALUE,
                    ),
                ] {
                    let index = original
                        .ironwood()
                        .actions()
                        .iter()
                        .position(|action| *action.output().value() == Some(value))
                        .unwrap();
                    assert_eq!(
                        actual.pointer(pointer),
                        Some(&serde_json::json!(index)),
                        "{pointer}"
                    );
                }
                assert_eq!(actual["expiry_height"], *original.global().expiry_height());
                for pointer in ["/external/address", "/change/address"] {
                    assert!(
                        actual
                            .pointer(pointer)
                            .unwrap()
                            .as_str()
                            .unwrap()
                            .starts_with("u1")
                    );
                }
            }
        }
        assert_eq!(review["handle"], hex::encode(token.bytes));
    }

    #[test]
    fn protected_multiple_recipient_scan_retains_its_explicit_profile() {
        let _global = crate::global_c_abi_test_guard();
        let now = Instant::now();
        let payload = review_payload();
        let mut owner = SessionOwner::default();
        let token = begin_review_scan(
            &mut owner,
            payload.as_slice(),
            SigningProfile::MultipleRecipientV1,
            now,
        )
        .unwrap();
        let request = if selected_network() == NetworkId::Testnet {
            Message::decode_for_ur_type(
                UrMessageType::SignRequest.as_str(),
                include_bytes!("../test-fixtures/multiple-recipient-native-vault/request.cbor"),
            )
            .unwrap()
        } else {
            let material = VaultMaterial::from_protected_payload(payload.as_slice()).unwrap();
            let account = material.account_export().unwrap();
            let fixture = vault_test_host::fixture::build_multiple_recipient_vault_fixture_for_seed_and_network(
                &vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
                4,
                selected_network(),
            )
            .unwrap();
            assert_eq!(fixture.account_ufvk, account.canonical_ufvk);
            Message::SigningRequest(
                vault_protocol::SigningRequest::new(
                    vault_protocol::RequestId::new([0x61; 32]),
                    selected_network(),
                    account.account_commitment,
                    fixture.signer_pczt,
                )
                .unwrap(),
            )
        };
        for fragment in vault_protocol::encode_ur_fragments(&request).unwrap() {
            owner
                .scan_frame(&hex::encode(token.bytes), &fragment, now)
                .unwrap();
        }
        let review: serde_json::Value =
            serde_json::from_slice(&owner.review(&hex::encode(token.bytes), now).unwrap()).unwrap();
        assert_eq!(review["profile"], "multiple_recipient_v1");
        if selected_network() == NetworkId::Testnet {
            let expected: serde_json::Value = serde_json::from_slice(include_bytes!(
                "../test-fixtures/multiple-recipient-native-vault/native-review.json"
            ))
            .unwrap();
            assert_eq!(review["review"], expected);
        } else {
            assert_eq!(review["review"]["network"], "mainnet");
            assert_eq!(review["review"]["recipients"].as_array().unwrap().len(), 4);
        }
        assert!(owner.cancel_handle(token.bytes, now).is_ok());
    }

    #[test]
    fn rejected_payload_never_opens_a_scan_or_replaces_an_occupied_owner() {
        let _global = crate::global_c_abi_test_guard();
        let now = Instant::now();
        let payload = review_payload();
        let mut owner = SessionOwner::default();
        for length in [0, 32, 64, 79, 81] {
            let mut invalid = Zeroizing::new(vec![0; length]);
            let count = length.min(payload.len());
            invalid[..count].copy_from_slice(&payload[..count]);
            assert!(matches!(
                begin_review_scan(&mut owner, &invalid, SigningProfile::Ordinary, now),
                Err(VaultNativeStatus::InvalidInput)
            ));
            assert!(matches!(owner.state, SessionState::Idle));
        }
        for index in [0, 8, 10, 11, 15, 16, 48, 79] {
            let mut corrupt = Zeroizing::new(*payload);
            corrupt[index] ^= 1;
            assert!(matches!(
                begin_review_scan(
                    &mut owner,
                    corrupt.as_slice(),
                    SigningProfile::Ordinary,
                    now
                ),
                Err(VaultNativeStatus::InvalidInput)
            ));
            assert!(matches!(owner.state, SessionState::Idle));
        }
        let first = begin_review_scan(
            &mut owner,
            payload.as_slice(),
            SigningProfile::Ordinary,
            now,
        )
        .unwrap();
        assert!(matches!(
            begin_review_scan(
                &mut owner,
                payload.as_slice(),
                SigningProfile::Ordinary,
                now
            ),
            Err(VaultNativeStatus::Pending)
        ));
        owner.cancel(&hex::encode(first.bytes), now).unwrap();
        let second = begin_review_scan(
            &mut owner,
            payload.as_slice(),
            SigningProfile::Ordinary,
            now,
        )
        .unwrap();
        assert_ne!(first.bytes, second.bytes);
        assert!(owner.cancel(&hex::encode(first.bytes), now).is_err());
        assert!(
            matches!(&owner.state, SessionState::Scanning(scan) if scan.handle == second.bytes)
        );
    }

    #[test]
    fn protected_scan_keeps_its_original_deadline_through_frames_and_duplicates() {
        let _global = crate::global_c_abi_test_guard();
        let now = Instant::now();
        let payload = review_payload();
        let mut owner = SessionOwner::default();
        let handle = begin_review_scan(
            &mut owner,
            payload.as_slice(),
            SigningProfile::Ordinary,
            now,
        )
        .unwrap();
        let SessionState::Scanning(scanning) = &mut owner.state else {
            panic!("protected review scan")
        };
        scanning
            .lifetime
            .set_deadline_for_test(now + SESSION_TIMEOUT);
        let request = Message::decode_for_ur_type(
            UrMessageType::SignRequest.as_str(),
            include_bytes!("../../../fixtures/native-vault/request.cbor"),
        )
        .unwrap();
        let mut encoder = vault_protocol::UrFragmentEncoder::new(&request, 250).unwrap();
        assert!(encoder.fragment_count() > 1);
        let first = encoder.next_fragment().unwrap();
        owner
            .scan_frame(
                &hex::encode(handle.bytes),
                &first,
                now + Duration::from_secs(59),
            )
            .unwrap();
        owner
            .scan_frame(
                &hex::encode(handle.bytes),
                &first,
                now + Duration::from_secs(119),
            )
            .unwrap();
        assert!(matches!(
            owner.scan_frame(
                &hex::encode(handle.bytes),
                &encoder.next_fragment().unwrap(),
                now + SESSION_TIMEOUT
            ),
            Err(StableError::SessionExpired)
        ));
        assert!(matches!(owner.state, SessionState::Idle));
    }

    #[test]
    fn scan_abi_is_handle_only_and_requires_process_viewing_identity() {
        let _global = crate::global_c_abi_test_guard();
        assert_eq!(std::mem::size_of::<VaultScanResult>(), 44);
        let result = vault_custody_begin_review_scan();
        assert_eq!(result.status, VaultNativeStatus::ViewingUnavailable);
        assert_eq!(result.handle.bytes, [0; HANDLE_BYTES]);
        let payload = review_payload();
        crate::install_viewing_for_test(payload.as_slice());
        let result = vault_custody_begin_review_scan();
        assert_eq!(result.status, VaultNativeStatus::Ok);
        assert_ne!(result.handle.bytes, [0; HANDLE_BYTES]);
        assert_eq!(
            vault_native_cancel_handle(result.handle),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn failed_or_panicking_handle_delivery_cancels_only_its_accepted_scan() {
        let _global = crate::global_c_abi_test_guard();
        let payload = review_payload();
        let now = Instant::now();
        for panic_delivery in [false, true] {
            let mut owner = SessionOwner::default();
            let handle = begin_review_scan(
                &mut owner,
                payload.as_slice(),
                SigningProfile::Ordinary,
                now,
            )
            .unwrap();
            let result: Result<(), VaultNativeStatus> = deliver_scan_handle(
                VaultScanResult {
                    status: VaultNativeStatus::Ok,
                    handle,
                    lifetime_kind: qr_lifetime::QR_LIFETIME_UNTIMED,
                    remaining_ms: 0,
                },
                |_, _| {
                    if panic_delivery {
                        panic!("controlled native packet failure");
                    }
                    Err(VaultNativeStatus::Internal)
                },
                |handle| match owner.cancel_handle(handle.bytes, now) {
                    Ok(()) => VaultNativeStatus::Ok,
                    Err(_) => VaultNativeStatus::Internal,
                },
            );
            assert_eq!(result, Err(VaultNativeStatus::Internal));
            assert!(matches!(owner.state, SessionState::Idle));
        }
        let mut owner = SessionOwner::default();
        let first = begin_review_scan(
            &mut owner,
            payload.as_slice(),
            SigningProfile::Ordinary,
            now,
        )
        .unwrap();
        owner.cancel_handle(first.bytes, now).unwrap();
        let newer = begin_review_scan(
            &mut owner,
            payload.as_slice(),
            SigningProfile::Ordinary,
            now,
        )
        .unwrap();
        let result: Result<(), VaultNativeStatus> = deliver_scan_handle(
            VaultScanResult {
                status: VaultNativeStatus::Ok,
                handle: first,
                lifetime_kind: qr_lifetime::QR_LIFETIME_UNTIMED,
                remaining_ms: 0,
            },
            |_, _| Err(VaultNativeStatus::Internal),
            |handle| match owner.cancel_handle(handle.bytes, now) {
                Err(StableError::InvalidHandle) => VaultNativeStatus::InvalidHandle,
                _ => panic!("stale cancellation changed owner"),
            },
        );
        assert_eq!(result, Err(VaultNativeStatus::Internal));
        assert!(matches!(&owner.state, SessionState::Scanning(scan) if scan.handle == newer.bytes));
    }

    #[test]
    fn backup_check_result_layout_and_statuses_are_fixed() {
        assert_eq!(std::mem::size_of::<VaultBackupCheckResult>(), 8);
        assert_eq!(std::mem::align_of::<VaultBackupCheckResult>(), 4);
        assert_eq!(
            std::mem::offset_of!(VaultBackupCheckResult, attempts_remaining),
            4
        );
        assert_eq!(VaultNativeStatus::BackupMismatch as u32, 24);
        assert_eq!(VaultNativeStatus::BackupExhausted as u32, 25);
    }

    #[test]
    fn backup_check_budget_is_nonconsuming_and_correct_third_is_idempotent() {
        let mut owner = DraftOwner::default();
        let now = Instant::now();
        let token = owner.begin(None, now).unwrap();
        assert_eq!(
            owner.take_confirmation(token, now).err(),
            Some(VaultNativeStatus::BindingMismatch)
        );
        let words = packet_words(&owner.words(token, now).unwrap());
        let positions = owner.challenge(token, now).unwrap();
        let correct = Zeroizing::new(
            positions
                .iter()
                .map(|p| words[*p as usize])
                .collect::<Vec<_>>(),
        );
        let mut wrong = Zeroizing::new(correct.to_vec());
        wrong[0] = (wrong[0] + 1) % 2048;
        for remaining in [2, 1] {
            let result = owner.check_confirmation(token, &wrong, now).unwrap();
            assert_eq!(result.status, VaultNativeStatus::BackupMismatch);
            assert_eq!(result.attempts_remaining, remaining);
            assert_eq!(*owner.challenge(token, now).unwrap(), *positions);
            assert_eq!(packet_words(&owner.words(token, now).unwrap()), words);
            assert!(owner.confirming.is_none());
        }
        for _ in 0..2 {
            let result = owner.check_confirmation(token, &correct, now).unwrap();
            assert_eq!(result.status, VaultNativeStatus::Ok);
            assert_eq!(result.attempts_remaining, 0);
            assert!(owner.confirming.is_none());
        }
        assert!(confirm(&mut owner, token, &correct, now).is_ok());
        assert_eq!(
            owner.check_confirmation(token, &correct, now).err(),
            Some(VaultNativeStatus::InvalidLease)
        );
    }

    #[test]
    fn exhausted_and_stale_checks_cannot_reset_a_replacement() {
        let mut owner = DraftOwner::default();
        let now = Instant::now();
        let token = owner.begin(None, now).unwrap();
        let words = packet_words(&owner.words(token, now).unwrap());
        let positions = owner.challenge(token, now).unwrap();
        let mut wrong = Zeroizing::new(
            positions
                .iter()
                .map(|p| (words[*p as usize] + 1) % 2048)
                .collect::<Vec<_>>(),
        );
        for status in [
            VaultNativeStatus::BackupMismatch,
            VaultNativeStatus::BackupMismatch,
            VaultNativeStatus::BackupExhausted,
        ] {
            assert_eq!(
                owner.check_confirmation(token, &wrong, now).unwrap().status,
                status
            );
        }
        assert!(owner.pending.is_none() && owner.confirming.is_none());
        assert_eq!(
            owner.take_confirmation(token, now).err(),
            Some(VaultNativeStatus::InvalidLease)
        );
        let next = owner.begin(None, now).unwrap();
        assert_eq!(
            owner.check_confirmation(token, &wrong, now).err(),
            Some(VaultNativeStatus::InvalidLease)
        );
        assert_eq!(owner.abort(token, now), VaultNativeStatus::InvalidLease);
        wrong[0] = 2048;
        assert_eq!(
            owner.check_confirmation(next, &wrong, now).err(),
            Some(VaultNativeStatus::InvalidInput)
        );
        let words = packet_words(&owner.words(next, now).unwrap());
        let positions = owner.challenge(next, now).unwrap();
        let answers = Zeroizing::new(
            positions
                .iter()
                .map(|p| words[*p as usize])
                .collect::<Vec<_>>(),
        );
        let result = owner.check_confirmation(next, &answers, now).unwrap();
        assert_eq!(result.status, VaultNativeStatus::Ok);
        assert_eq!(result.attempts_remaining, 2);
    }

    #[test]
    fn draft_confirmation_is_one_use_and_stale_tokens_preserve_replacement() {
        let mut owner = DraftOwner::default();
        let now = Instant::now();
        let token = owner.begin(None, now).unwrap();
        let word_packet = owner.words(token, now).unwrap();
        let words = packet_words(&word_packet);
        assert_eq!(
            owner.begin(None, now).err(),
            Some(VaultNativeStatus::Pending)
        );
        let positions = owner.challenge(token, now).unwrap();
        assert_eq!(*owner.challenge(token, now).unwrap(), *positions);
        let answers = Zeroizing::new(
            positions
                .iter()
                .map(|position| words[*position as usize])
                .collect::<Vec<_>>(),
        );
        let payload = confirm(&mut owner, token, &answers, now).unwrap();
        assert_eq!(payload.len(), PAYLOAD_BYTES);
        assert!(VaultMaterial::from_protected_payload(&payload).is_ok());
        assert_eq!(
            confirm(&mut owner, token, &answers, now).err(),
            Some(VaultNativeStatus::InvalidLease)
        );
        let next = owner.begin(None, now).unwrap();
        assert_eq!(owner.abort(token, now), VaultNativeStatus::InvalidLease);
        assert_eq!(
            owner.words(token, now).err(),
            Some(VaultNativeStatus::InvalidLease)
        );
        assert!(owner.words(next, now).is_ok());
        assert_eq!(owner.abort(next, now), VaultNativeStatus::Ok);
    }

    #[test]
    fn restore_completion_is_one_use_and_creation_drafts_cannot_bypass_confirmation() {
        let now = Instant::now();
        let mut owner = DraftOwner::default();
        let words = words();
        let restored = owner.begin(Some(&words), now).unwrap();
        assert_eq!(
            owner.challenge(restored, now).err(),
            Some(VaultNativeStatus::BindingMismatch)
        );
        assert_eq!(
            owner.take_confirmation(restored, now).err(),
            Some(VaultNativeStatus::BindingMismatch)
        );
        let payload = complete_restore(&mut owner, restored, now).unwrap();
        assert_eq!(payload.len(), PAYLOAD_BYTES);
        assert!(VaultMaterial::from_protected_payload(&payload).is_ok());
        assert_eq!(
            complete_restore(&mut owner, restored, now).err(),
            Some(VaultNativeStatus::InvalidLease)
        );

        let generated = owner.begin(None, now).unwrap();
        assert_eq!(
            owner.take_restore_completion(generated, now).err(),
            Some(VaultNativeStatus::BindingMismatch)
        );
        assert!(owner.challenge(generated, now).is_ok());
        assert_eq!(owner.abort(generated, now), VaultNativeStatus::Ok);

        let dice = owner.begin_dice(now).unwrap();
        append_faces(
            &mut owner,
            dice,
            now,
            &(1u8..=6).cycle().take(50).collect::<Vec<_>>(),
        );
        owner.dice_finish(dice, now).unwrap();
        assert_eq!(
            owner.take_restore_completion(dice, now).err(),
            Some(VaultNativeStatus::BindingMismatch)
        );
        assert!(owner.challenge(dice, now).is_ok());
        assert_eq!(owner.abort(dice, now), VaultNativeStatus::Ok);
    }

    #[test]
    fn restore_completion_uses_a_fresh_bounded_confirmation_and_cancels_before_publication() {
        let now = Instant::now();
        let mut owner = DraftOwner::default();
        let mut invalid = words();
        invalid[23] ^= 1;
        assert_eq!(
            owner.begin(Some(&invalid), now).err(),
            Some(VaultNativeStatus::InvalidInput)
        );

        let delayed = owner.begin(Some(&words()), now).unwrap();
        let submitted_at = now + DRAFT_TIMEOUT + Duration::from_secs(1);
        let draft = owner
            .take_restore_completion(delayed, submitted_at)
            .unwrap();
        let confirming = owner.confirming.as_ref().unwrap();
        assert_eq!(confirming.opened_at, submitted_at);
        assert_eq!(confirming.timeout, DRAFT_TIMEOUT);
        assert!(!owner.expire(submitted_at + DRAFT_TIMEOUT - Duration::from_nanos(1)));
        assert!(owner.expire(submitted_at + DRAFT_TIMEOUT));
        assert_eq!(
            owner
                .commit_confirmation(delayed, derive_restored_payload(draft), submitted_at)
                .err(),
            Some(VaultNativeStatus::InvalidLease)
        );

        let cancelled = owner.begin(Some(&words()), now).unwrap();
        let draft = owner.take_restore_completion(cancelled, now).unwrap();
        let payload = derive_restored_payload(draft);
        assert_eq!(owner.abort(cancelled, now), VaultNativeStatus::Ok);
        assert_eq!(
            owner.commit_confirmation(cancelled, payload, now).err(),
            Some(VaultNativeStatus::InvalidLease)
        );
        assert!(owner.pending.is_none());
        assert!(owner.confirming.is_none());
    }

    #[test]
    fn restore_completion_c_abi_returns_the_exact_payload_and_preserves_creation_challenge() {
        let _global = crate::global_c_abi_test_guard();
        reset_draft();
        let encoded = Zeroizing::new(
            words()
                .iter()
                .flat_map(|word| word.to_be_bytes())
                .collect::<Vec<_>>(),
        );
        // SAFETY: The encoded 24-word region remains readable for the call.
        let restored = unsafe { vault_custody_restore(encoded.as_ptr(), encoded.len()) };
        assert_eq!(restored.status, VaultNativeStatus::Ok);
        let obsolete_challenge = vault_custody_challenge(restored.lease);
        assert_eq!(
            obsolete_challenge.status,
            VaultNativeStatus::BindingMismatch
        );
        assert!(obsolete_challenge.response.data.is_null());
        assert_eq!(obsolete_challenge.response.len, 0);
        let completed = vault_custody_complete_restore(restored.lease);
        assert_eq!(completed.status, VaultNativeStatus::Ok);
        assert_eq!(completed.response.len, PAYLOAD_BYTES);
        let payload = unsafe {
            std::slice::from_raw_parts(completed.response.data, completed.response.len).to_vec()
        };
        unsafe { vault_mobile_free(completed.response) };
        assert!(VaultMaterial::from_protected_payload(&payload).is_ok());
        let replay = vault_custody_complete_restore(restored.lease);
        assert_eq!(replay.status, VaultNativeStatus::InvalidLease);
        assert!(replay.response.data.is_null());
        assert_eq!(replay.response.len, 0);

        let created = vault_custody_create();
        assert_eq!(created.status, VaultNativeStatus::Ok);
        let bypass = vault_custody_complete_restore(created.lease);
        assert_eq!(bypass.status, VaultNativeStatus::BindingMismatch);
        assert!(bypass.response.data.is_null());
        assert_eq!(bypass.response.len, 0);
        let challenge = vault_custody_challenge(created.lease);
        assert_eq!(challenge.status, VaultNativeStatus::Ok);
        assert_eq!(challenge.response.len, CONFIRMATION_COUNT);
        unsafe { vault_mobile_free(challenge.response) };
        assert_eq!(vault_custody_abort(created.lease), VaultNativeStatus::Ok);
        reset_draft();
    }

    #[test]
    fn wrong_confirmation_untimed_pending_and_reset_drop_secret_drafts() {
        let mut owner = DraftOwner::default();
        let now = Instant::now();
        let token = owner.begin(None, now).unwrap();
        let words = packet_words(&owner.words(token, now).unwrap());
        let positions = owner.challenge(token, now).unwrap();
        let mut answers = positions
            .iter()
            .map(|position| words[*position as usize])
            .collect::<Vec<_>>();
        answers[0] = (answers[0] + 1) % 2048;
        assert_eq!(
            confirm(&mut owner, token, &answers, now).err(),
            Some(VaultNativeStatus::BackupMismatch)
        );
        assert!(owner.pending.is_some());
        assert_eq!(
            confirm(&mut owner, token, &answers, now).err(),
            Some(VaultNativeStatus::BackupMismatch)
        );
        assert_eq!(
            confirm(&mut owner, token, &answers, now).err(),
            Some(VaultNativeStatus::BackupExhausted)
        );
        assert!(owner.pending.is_none());
        let token = owner.begin(None, now).unwrap();
        let after_old_deadline = now + DRAFT_TIMEOUT + Duration::from_secs(1);
        assert!(owner.words(token, after_old_deadline).is_ok());
        assert_eq!(
            owner.abort(token, after_old_deadline),
            VaultNativeStatus::Ok
        );
        let token = owner.begin(None, after_old_deadline).unwrap();
        owner.reset();
        assert_eq!(
            owner.words(token, now).err(),
            Some(VaultNativeStatus::InvalidLease)
        );
    }

    #[test]
    fn word_packets_have_exact_lengths_and_ranges() {
        assert_eq!(decode_words(&[0; 48], 24).unwrap().len(), 24);
        assert!(decode_words(&[0; 47], 24).is_err());
        assert!(decode_words(&[0; 49], 24).is_err());
        assert!(decode_words(&[8, 0], 1).is_err());
        assert_eq!(*decode_words(&[7, 255], 1).unwrap(), vec![2047]);
    }

    #[test]
    fn reset_abort_and_timeout_withhold_inflight_confirmation_and_preserve_newer_draft() {
        for interruption in 0..3 {
            let mut owner = DraftOwner::default();
            let now = Instant::now();
            let token = owner.begin(None, now).unwrap();
            let words = packet_words(&owner.words(token, now).unwrap());
            let positions = owner.challenge(token, now).unwrap();
            let answers = Zeroizing::new(
                positions
                    .iter()
                    .map(|p| words[*p as usize])
                    .collect::<Vec<_>>(),
            );
            assert_eq!(
                owner
                    .check_confirmation(token, &answers, now)
                    .unwrap()
                    .status,
                VaultNativeStatus::Ok
            );
            let draft = owner.take_confirmation(token, now).unwrap();
            assert!(matches!(
                owner.take_confirmation(token, now),
                Err(VaultNativeStatus::Pending)
            ));
            assert_eq!(
                owner.begin(None, now).err(),
                Some(VaultNativeStatus::Pending)
            );
            let later = if interruption == 2 {
                now + DRAFT_TIMEOUT
            } else {
                now
            };
            match interruption {
                0 => owner.reset(),
                1 => assert_eq!(owner.abort(token, now), VaultNativeStatus::Ok),
                _ => assert!(owner.expire(later)),
            }
            let next = owner.begin(None, later).unwrap();
            let payload = derive_confirmed_payload(draft, &answers);
            assert_eq!(
                owner.commit_confirmation(token, payload, later).err(),
                Some(VaultNativeStatus::InvalidLease)
            );
            assert!(owner.words(next, later).is_ok());
        }
    }

    #[test]
    fn generated_and_dice_confirmation_start_fresh_subordinate_300_second_bounds() {
        let now = Instant::now();

        let mut generated = DraftOwner::default();
        let generated_token = generated.begin(None, now).unwrap();
        let generated_submit = now + DRAFT_TIMEOUT + Duration::from_secs(1);
        let words = packet_words(&generated.words(generated_token, generated_submit).unwrap());
        let positions = generated
            .challenge(generated_token, generated_submit)
            .unwrap();
        let answers = Zeroizing::new(
            positions
                .iter()
                .map(|p| words[*p as usize])
                .collect::<Vec<_>>(),
        );
        assert_eq!(
            generated
                .check_confirmation(generated_token, &answers, generated_submit)
                .unwrap()
                .status,
            VaultNativeStatus::Ok
        );
        let _generated_draft = generated
            .take_confirmation(generated_token, generated_submit)
            .unwrap();
        let generated_confirming = generated.confirming.as_ref().unwrap();
        assert_eq!(generated_confirming.opened_at, generated_submit);
        assert_eq!(generated_confirming.timeout, DRAFT_TIMEOUT);
        assert!(!generated.expire(generated_submit + DRAFT_TIMEOUT - Duration::from_nanos(1)));
        assert!(generated.expire(generated_submit + DRAFT_TIMEOUT));

        let mut dice = DraftOwner::default();
        let dice_token = dice.begin_dice(now).unwrap();
        let faces = (1u8..=6).cycle().take(50).collect::<Vec<_>>();
        let dice_submit = now + LEGACY_DICE_DRAFT_TIMEOUT + Duration::from_secs(1);
        append_faces(&mut dice, dice_token, dice_submit, &faces);
        dice.dice_finish(dice_token, dice_submit).unwrap();
        let words = packet_words(&dice.words(dice_token, dice_submit).unwrap());
        let positions = dice.challenge(dice_token, dice_submit).unwrap();
        let answers = Zeroizing::new(
            positions
                .iter()
                .map(|p| words[*p as usize])
                .collect::<Vec<_>>(),
        );
        assert_eq!(
            dice.check_confirmation(dice_token, &answers, dice_submit)
                .unwrap()
                .status,
            VaultNativeStatus::Ok
        );
        let _dice_draft = dice.take_confirmation(dice_token, dice_submit).unwrap();
        let dice_confirming = dice.confirming.as_ref().unwrap();
        assert_eq!(dice_confirming.opened_at, dice_submit);
        assert_eq!(dice_confirming.timeout, DRAFT_TIMEOUT);
        assert!(!dice.expire(dice_submit + DRAFT_TIMEOUT - Duration::from_nanos(1)));
        assert!(dice.expire(dice_submit + DRAFT_TIMEOUT));
    }

    #[test]
    fn dice_owner_recomputes_the_coldcard_mix_and_enters_the_existing_backup_flow() {
        let mut owner = DraftOwner::default();
        let now = Instant::now();
        let token = owner.begin_dice(now).unwrap();
        let base_packet = owner.dice_base_words(token, now).unwrap();
        let base_words = packet_words(&base_packet);
        assert_eq!(
            owner.words(token, now).err(),
            Some(VaultNativeStatus::Pending)
        );
        assert_eq!(
            owner.challenge(token, now).err(),
            Some(VaultNativeStatus::Pending)
        );

        let mut faces = (1u8..=6).cycle().take(50).collect::<Vec<_>>();
        append_faces(&mut owner, token, now, &faces);
        assert_eq!(owner.dice_undo(token, now).unwrap(), 49);
        faces.pop();
        let replacement = 6u8;
        assert_eq!(
            owner
                .dice_append(token, u32::from(replacement), now)
                .unwrap(),
            50
        );
        faces.push(replacement);
        let rolls = faces.iter().map(|face| b'0' + face).collect::<Vec<_>>();

        let expected = coldcard_result_words(&base_words, &rolls);
        let after_ordinary_deadline = now + DRAFT_TIMEOUT + Duration::from_secs(1);
        owner.dice_finish(token, after_ordinary_deadline).unwrap();
        assert_eq!(
            packet_words(&owner.words(token, after_ordinary_deadline).unwrap()),
            expected
        );
        assert_eq!(
            owner.dice_base_words(token, after_ordinary_deadline).err(),
            Some(VaultNativeStatus::BindingMismatch)
        );
        assert_eq!(
            owner.dice_append(token, 1, after_ordinary_deadline).err(),
            Some(VaultNativeStatus::BindingMismatch)
        );

        let positions = owner.challenge(token, after_ordinary_deadline).unwrap();
        let answers = Zeroizing::new(
            positions
                .iter()
                .map(|position| expected[*position as usize])
                .collect::<Vec<_>>(),
        );
        let payload = confirm(&mut owner, token, &answers, after_ordinary_deadline).unwrap();
        assert_eq!(payload.len(), PAYLOAD_BYTES);
        assert!(VaultMaterial::from_protected_payload(&payload).is_ok());
    }

    #[test]
    fn dice_validation_limits_are_atomic_and_recoverable_under_the_same_token() {
        let now = Instant::now();

        let mut short = DraftOwner::default();
        let token = short.begin_dice(now).unwrap();
        let faces = (1..=6).cycle().take(49).collect::<Vec<_>>();
        append_faces(&mut short, token, now, &faces);
        assert_eq!(
            short.dice_finish(token, now).err(),
            Some(VaultNativeStatus::InsufficientDiceRolls)
        );
        assert_eq!(short.dice_append(token, 2, now).unwrap(), 50);
        short.dice_finish(token, now).unwrap();
        assert!(short.words(token, now).is_ok());

        let mut biased = DraftOwner::default();
        let token = biased.begin_dice(now).unwrap();
        let mut faces = vec![1; 16];
        faces.extend((2..=6).cycle().take(34));
        append_faces(&mut biased, token, now, &faces);
        assert_eq!(
            biased.dice_finish(token, now).err(),
            Some(VaultNativeStatus::BiasedDiceRolls)
        );
        for face in 2..=5 {
            biased.dice_append(token, face, now).unwrap();
        }
        biased.dice_finish(token, now).unwrap();

        let mut exact = DraftOwner::default();
        let token = exact.begin_dice(now).unwrap();
        let mut faces = vec![1; 15];
        for face in 2..=6 {
            faces.extend(std::iter::repeat_n(face, 7));
        }
        assert_eq!(faces.len(), 50);
        append_faces(&mut exact, token, now, &faces);
        exact.dice_finish(token, now).unwrap();

        let mut bounded = DraftOwner::default();
        let token = bounded.begin_dice(now).unwrap();
        assert_eq!(bounded.dice_undo(token, now).unwrap(), 0);
        for invalid in [0, 7, 256] {
            assert_eq!(
                bounded.dice_append(token, invalid, now).err(),
                Some(VaultNativeStatus::InvalidInput)
            );
        }
        let faces = (1..=6).cycle().take(MAX_DICE_ROLLS).collect::<Vec<_>>();
        append_faces(&mut bounded, token, now, &faces);
        assert_eq!(
            bounded.dice_append(token, 1, now).err(),
            Some(VaultNativeStatus::ResourceLimit)
        );
        assert_eq!(
            bounded.dice_undo(token, now).unwrap(),
            u16::try_from(MAX_DICE_ROLLS - 1).unwrap()
        );
    }

    #[test]
    fn dice_input_is_untimed_and_abort_retires_only_the_exact_owner() {
        let mut owner = DraftOwner::default();
        let now = Instant::now();
        let first = owner.begin_dice(now).unwrap();
        assert_eq!(
            owner.begin(Some(&words()), now).err(),
            Some(VaultNativeStatus::Pending)
        );
        let after_old_deadline = now + LEGACY_DICE_DRAFT_TIMEOUT + Duration::from_secs(1);
        assert_eq!(owner.dice_append(first, 1, after_old_deadline).unwrap(), 1);
        assert!(owner.pending.is_some());

        assert_eq!(
            owner.abort(first, after_old_deadline),
            VaultNativeStatus::Ok
        );
        let replacement = owner.begin_dice(after_old_deadline).unwrap();
        assert_eq!(
            owner.abort(first, after_old_deadline),
            VaultNativeStatus::InvalidLease
        );
        assert_eq!(
            owner
                .dice_append(replacement, 3, after_old_deadline)
                .unwrap(),
            1
        );
        assert_eq!(
            owner.abort(replacement, after_old_deadline),
            VaultNativeStatus::Ok
        );
        assert!(owner.pending.is_none());
    }

    #[test]
    fn dice_c_abi_has_fixed_shapes_and_reuses_exact_abort() {
        let _global = crate::global_c_abi_test_guard();
        reset_draft();
        use std::mem::{align_of, offset_of, size_of};
        assert_eq!(size_of::<VaultDiceMutationResult>(), 8);
        assert_eq!(align_of::<VaultDiceMutationResult>(), 4);
        assert_eq!(offset_of!(VaultDiceMutationResult, status), 0);
        assert_eq!(offset_of!(VaultDiceMutationResult, count), 4);
        assert_eq!(offset_of!(VaultDiceMutationResult, reserved), 6);
        assert_eq!(VaultNativeStatus::InsufficientDiceRolls as u32, 17);
        assert_eq!(VaultNativeStatus::BiasedDiceRolls as u32, 18);
        assert_eq!(VaultNativeStatus::UnsupportedSapling as u32, 19);

        let begun = vault_custody_create_dice();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        let base = vault_custody_dice_base_words(begun.lease);
        assert_eq!(base.status, VaultNativeStatus::Ok);
        assert_eq!(base.response.len, WORD_COUNT * 2);
        unsafe { vault_mobile_free(base.response) };
        let appended = vault_custody_dice_append(begun.lease, 1);
        assert_eq!(appended.status, VaultNativeStatus::Ok);
        assert_eq!(appended.count, 1);
        assert_eq!(appended.reserved, 0);
        let invalid = vault_custody_dice_append(begun.lease, 7);
        assert_eq!(invalid.status, VaultNativeStatus::InvalidInput);
        assert_eq!(invalid.count, 0);
        assert_eq!(invalid.reserved, 0);
        assert_eq!(
            vault_custody_dice_finish(begun.lease),
            VaultNativeStatus::InsufficientDiceRolls
        );
        assert_eq!(vault_custody_abort(begun.lease), VaultNativeStatus::Ok);
        assert_eq!(
            vault_custody_dice_base_words(begun.lease).status,
            VaultNativeStatus::InvalidLease
        );
        reset_draft();
    }
}
