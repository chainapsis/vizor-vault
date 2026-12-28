//! Native-only volatile recovery drafts and authenticated vault payload access.

use super::*;
use vizor_vault_store::native_vault::{PAYLOAD_BYTES, VaultDraft, VaultMaterial, WORD_COUNT};

mod draft;
pub(crate) mod recovery;

pub use recovery::{
    vault_custody_abort, vault_custody_complete_creation, vault_custody_complete_restore,
    vault_custody_create, vault_custody_dictionary, vault_custody_quiz_begin,
    vault_custody_quiz_choose, vault_custody_quiz_resume, vault_custody_quiz_return,
    vault_custody_restore, vault_custody_words,
};

pub(crate) const DRAFT_TIMEOUT: Duration = Duration::from_secs(300);
static DRAFT: OnceLock<Mutex<DraftOwner>> = OnceLock::new();

struct PendingDraft {
    token: Zeroizing<[u8; HANDLE_BYTES]>,
    draft: VaultDraft,
    provenance: BackupProvenance,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum BackupProvenance {
    Generated,
    Restored,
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
    drop(retire_draft());
}

pub(super) struct RetiredDraft(DraftOwner);

impl RetiredDraft {
    pub(super) fn is_empty(&self) -> bool {
        self.0.pending.is_none() && self.0.confirming.is_none()
    }
}

/// Detach only; the caller destroys this owner after releasing cross-owner guards.
pub(super) fn retire_draft() -> RetiredDraft {
    let mut owner = DRAFT
        .get_or_init(|| Mutex::new(DraftOwner::default()))
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    let retired = std::mem::take(&mut *owner);
    drop(owner);
    RetiredDraft(retired)
}

pub(super) fn has_draft(now: Instant) -> bool {
    with_draft(|draft| {
        draft.expire(now);
        draft.pending.is_some() || draft.confirming.is_some()
    })
    .unwrap_or(true)
}

/// Keep draft admission excluded until the caller publishes its fresh setup ticket.
/// Callers that also need Viewing must acquire it before this draft lock.
pub(super) fn without_draft<T>(
    f: impl FnOnce() -> Result<T, VaultNativeStatus>,
) -> Result<T, VaultNativeStatus> {
    with_draft(|draft| {
        draft.expire(Instant::now());
        if draft.pending.is_some() || draft.confirming.is_some() {
            return Err(VaultNativeStatus::Pending);
        }
        f()
    })?
}

/// Snapshot only an already-approved current draft. The bounded entropy copy
/// belongs to this one storage operation; expensive account derivation holds no mutex.
pub(super) fn prepare_wallet_storage(
    token: &VaultNativeToken,
    restored: bool,
    answers: &[u8],
) -> Result<Zeroizing<[u8; PAYLOAD_BYTES]>, VaultNativeStatus> {
    let material = with_draft(|owner| {
        let pending = owner.current(token, Instant::now())?;
        if restored {
            if pending.provenance != BackupProvenance::Restored || !answers.is_empty() {
                return Err(VaultNativeStatus::BindingMismatch);
            }
            pending
                .draft
                .prepare_restored_storage()
                .map_err(|_| VaultNativeStatus::BindingMismatch)
        } else {
            if pending.provenance != BackupProvenance::Generated || !answers.is_empty() {
                return Err(VaultNativeStatus::BindingMismatch);
            }
            pending
                .draft
                .prepare_quiz_confirmed_storage()
                .map_err(|_| VaultNativeStatus::BindingMismatch)
        }
    })??;
    let payload = material
        .protected_payload()
        .map_err(|_| VaultNativeStatus::Internal)?;
    wallet_storage_is_current(token)?;
    Ok(payload)
}

pub(super) fn wallet_storage_is_current(token: &VaultNativeToken) -> Result<(), VaultNativeStatus> {
    with_draft(|owner| owner.current(token, Instant::now()).map(|_| ()))?
}

/// Called only after exact authenticated document readback. Taking this stable
/// owner erases the original draft outside the mutex; pre-ACK failures do not.
pub(super) fn commit_wallet_storage(token: &VaultNativeToken) -> Result<(), VaultNativeStatus> {
    let retired = with_draft(|owner| {
        owner.current(token, Instant::now())?;
        owner.pending.take().ok_or(VaultNativeStatus::InvalidLease)
    })??;
    drop(retired);
    Ok(())
}

/// One displayed backup-quiz issue over the pending setup draft. The packet is
/// the existing twenty-two byte native wire; the metadata stays in Rust.
pub(crate) struct SetupQuiz {
    pub(crate) outcome: u32,
    pub(crate) index: u32,
    pub(crate) remaining: u32,
    pub(crate) generation: u64,
    pub(crate) packet: Zeroizing<Vec<u8>>,
}

pub(crate) fn setup_draft_create() -> Result<(), VaultNativeStatus> {
    with_draft(|owner| owner.setup_create(Instant::now()))?
}

pub(crate) fn setup_draft_restore(words: &[u16]) -> Result<(), VaultNativeStatus> {
    with_draft(|owner| owner.setup_restore(words, Instant::now()))?
}

pub(crate) fn setup_draft_words() -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    with_draft(|owner| owner.setup_words(Instant::now()))?
}

pub(crate) fn setup_draft_quiz_begin() -> Result<SetupQuiz, VaultNativeStatus> {
    with_draft(|owner| owner.setup_quiz(Instant::now(), VaultDraft::begin_backup_quiz))?
}

pub(crate) fn setup_draft_quiz_choose(
    generation: u64,
    position: u8,
) -> Result<SetupQuiz, VaultNativeStatus> {
    with_draft(|owner| {
        owner.setup_quiz(Instant::now(), |phrase| {
            phrase.choose_backup_word(generation, position)
        })
    })?
}

pub(crate) fn setup_draft_quiz_resume(generation: u64) -> Result<SetupQuiz, VaultNativeStatus> {
    with_draft(|owner| {
        owner.setup_quiz(Instant::now(), |phrase| {
            phrase.resume_backup_quiz(generation)
        })
    })?
}

pub(crate) fn setup_draft_quiz_return() -> Result<(), VaultNativeStatus> {
    with_draft(|owner| owner.setup_quiz_return(Instant::now()))?
}

pub(crate) fn setup_draft_token() -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    with_draft(|owner| owner.setup_token(Instant::now()))?
}

pub(crate) fn setup_draft_reset() {
    let _ = with_draft(|owner| {
        owner.reset();
        Ok::<(), VaultNativeStatus>(())
    });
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
            }
        }
        Ok(_) => VaultNativeDisplayResult {
            status: VaultNativeStatus::ResponseLimit,
            display: VaultMobileBuffer::empty(),
        },
        Err(status) => VaultNativeDisplayResult {
            status,
            display: VaultMobileBuffer::empty(),
        },
    }
}

/// Validate the sole custody record completely before explicitly deriving the
/// native-selected transaction network. QR/request data never selects custody.
pub(super) fn material_for_network(
    payload: &[u8],
    network: NetworkId,
) -> Result<VaultMaterial, VaultNativeStatus> {
    vizor_vault_store::native_vault::VerifiedVaultCustody::from_protected_payload(payload)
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

/// Validates canonical custody before deriving the native-selected transaction
/// network: 0 valid, 1 invalid. This grants no request or signing authority.
/// # Safety
/// `input` must remain readable and unchanged for `len` bytes during this call,
/// and the native caller must clear it after the call.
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
        match vizor_vault_store::native_vault::VerifiedVaultCustody::from_protected_payload(
            unsafe { std::slice::from_raw_parts(input, len) },
        ) {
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

#[cfg(all(test, any(target_arch = "aarch64", target_arch = "x86_64")))]
pub(crate) use tests::quiz_memory::RetainedRegion;

#[cfg(test)]
mod tests;
