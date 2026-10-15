//! Native-only volatile recovery drafts and authenticated vault payload access.

use super::*;
use haze_core::native_vault::{
    CONFIRMATION_COUNT, PAYLOAD_BYTES, VaultDraft, VaultMaterial, WORD_COUNT, english_word,
};

const DRAFT_TIMEOUT: Duration = Duration::from_secs(300);
static DRAFT: OnceLock<Mutex<DraftOwner>> = OnceLock::new();

/// A viewing-session handle, distinct from a recovery token or signing lease.
#[repr(C)]
pub struct HazeVaultScanResult {
    pub status: HazeNativeStatus,
    pub handle: HazeNativeToken,
}

impl HazeVaultScanResult {
    fn failure(status: HazeNativeStatus) -> Self {
        Self {
            status,
            handle: HazeNativeToken {
                bytes: [0; HANDLE_BYTES],
            },
        }
    }
}

#[cfg(any(test, target_os = "android"))]
pub(super) fn deliver_scan_handle<T>(
    result: HazeVaultScanResult,
    deliver: impl FnOnce(HazeNativeStatus, &[u8]) -> Result<T, HazeNativeStatus>,
    cancel: impl FnOnce(HazeNativeToken) -> HazeNativeStatus,
) -> Result<T, HazeNativeStatus> {
    let delivered = catch_unwind(AssertUnwindSafe(|| {
        deliver(result.status, &result.handle.bytes)
    }))
    .unwrap_or(Err(HazeNativeStatus::Internal));
    if delivered.is_err() && result.status == HazeNativeStatus::Ok {
        // Attempt exact cleanup before reporting failed delivery. A stale
        // handle cancellation still preserves any independently replaced owner.
        let cleaned = catch_unwind(AssertUnwindSafe(|| cancel(result.handle)))
            .unwrap_or(HazeNativeStatus::Internal);
        if !matches!(
            cleaned,
            HazeNativeStatus::Ok | HazeNativeStatus::Expired | HazeNativeStatus::InvalidHandle
        ) {
            return Err(HazeNativeStatus::Internal);
        }
    }
    delivered
}

struct PendingDraft {
    token: Zeroizing<[u8; HANDLE_BYTES]>,
    opened_at: Instant,
    draft: VaultDraft,
}

struct ConfirmingDraft {
    token: Zeroizing<[u8; HANDLE_BYTES]>,
    opened_at: Instant,
}

#[derive(Default)]
struct DraftOwner {
    pending: Option<PendingDraft>,
    confirming: Option<ConfirmingDraft>,
}

impl DraftOwner {
    fn expire(&mut self, now: Instant) -> bool {
        let opened_at = self
            .pending
            .as_ref()
            .map(|pending| pending.opened_at)
            .or_else(|| self.confirming.as_ref().map(|pending| pending.opened_at));
        if opened_at
            .is_some_and(|opened_at| now.saturating_duration_since(opened_at) >= DRAFT_TIMEOUT)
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
    ) -> Result<HazeNativeToken, HazeNativeStatus> {
        self.expire(now);
        if self.pending.is_some() || self.confirming.is_some() {
            return Err(HazeNativeStatus::Pending);
        }
        let draft = match words {
            Some(words) => {
                VaultDraft::restore(words).map_err(|_| HazeNativeStatus::InvalidInput)?
            }
            None => VaultDraft::generate().map_err(|_| HazeNativeStatus::Unavailable)?,
        };
        let token = random_handle().map_err(|_| HazeNativeStatus::Unavailable)?;
        self.pending = Some(PendingDraft {
            token: Zeroizing::new(token),
            opened_at: now,
            draft,
        });
        Ok(HazeNativeToken { bytes: token })
    }

    fn current(
        &mut self,
        token: HazeNativeToken,
        now: Instant,
    ) -> Result<&PendingDraft, HazeNativeStatus> {
        if self.expire(now) {
            return Err(HazeNativeStatus::Expired);
        }
        if self
            .confirming
            .as_ref()
            .is_some_and(|pending| *pending.token == token.bytes)
        {
            return Err(HazeNativeStatus::Pending);
        }
        self.pending
            .as_ref()
            .filter(|pending| *pending.token == token.bytes)
            .ok_or(HazeNativeStatus::InvalidLease)
    }

    fn words(
        &mut self,
        token: HazeNativeToken,
        now: Instant,
    ) -> Result<Zeroizing<Vec<u8>>, HazeNativeStatus> {
        let words = self
            .current(token, now)?
            .draft
            .word_indices()
            .map_err(|_| HazeNativeStatus::Internal)?;
        let mut bytes = Zeroizing::new(Vec::with_capacity(WORD_COUNT * 2));
        for word in words.iter() {
            bytes.extend_from_slice(&word.to_be_bytes());
        }
        Ok(bytes)
    }

    fn challenge(
        &mut self,
        token: HazeNativeToken,
        now: Instant,
    ) -> Result<Zeroizing<Vec<u8>>, HazeNativeStatus> {
        Ok(Zeroizing::new(
            self.current(token, now)?
                .draft
                .confirmation_positions()
                .to_vec(),
        ))
    }

    fn take_confirmation(
        &mut self,
        token: HazeNativeToken,
        now: Instant,
    ) -> Result<VaultDraft, HazeNativeStatus> {
        self.current(token, now)?;
        let pending = self.pending.take().ok_or(HazeNativeStatus::InvalidLease)?;
        self.confirming = Some(ConfirmingDraft {
            token: pending.token,
            opened_at: pending.opened_at,
        });
        Ok(pending.draft)
    }

    fn commit_confirmation(
        &mut self,
        token: HazeNativeToken,
        payload: Result<Zeroizing<Vec<u8>>, HazeNativeStatus>,
        now: Instant,
    ) -> Result<Zeroizing<Vec<u8>>, HazeNativeStatus> {
        if self.expire(now) {
            return Err(HazeNativeStatus::Expired);
        }
        if self
            .confirming
            .as_ref()
            .is_none_or(|pending| *pending.token != token.bytes)
        {
            return Err(HazeNativeStatus::InvalidLease);
        }
        self.confirming = None;
        payload
    }

    fn reset(&mut self) {
        self.pending = None;
        self.confirming = None;
    }

    fn abort(&mut self, token: HazeNativeToken, now: Instant) -> HazeNativeStatus {
        if self.expire(now) {
            return HazeNativeStatus::Expired;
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
            return HazeNativeStatus::InvalidLease;
        }
        self.reset();
        HazeNativeStatus::Ok
    }
}

fn with_draft<T>(f: impl FnOnce(&mut DraftOwner) -> T) -> Result<T, HazeNativeStatus> {
    let mut draft = DRAFT
        .get_or_init(|| Mutex::new(DraftOwner::default()))
        .lock()
        .map_err(|_| HazeNativeStatus::Internal)?;
    Ok(f(&mut draft))
}

pub(super) fn reset_draft() {
    let _ = with_draft(DraftOwner::reset);
}

pub(super) fn has_draft(now: Instant) -> bool {
    with_draft(|draft| {
        draft.expire(now);
        draft.pending.is_some() || draft.confirming.is_some()
    })
    .unwrap_or(true)
}

fn derive_confirmed_payload(
    draft: VaultDraft,
    answers: &[u16],
) -> Result<Zeroizing<Vec<u8>>, HazeNativeStatus> {
    let material = draft
        .confirm(answers)
        .map_err(|_| HazeNativeStatus::InvalidInput)?;
    let payload = material
        .protected_payload()
        .map_err(|_| HazeNativeStatus::Internal)?;
    Ok(Zeroizing::new(payload.to_vec()))
}

fn begin(words: Option<&[u16]>) -> Result<HazeNativeToken, HazeNativeStatus> {
    // All cross-owner acquisition uses request -> draft order.
    native_api::with_owner(|owner| {
        owner.clear_expired(Instant::now());
        if !matches!(owner.state, SessionState::Idle) {
            return Err(HazeNativeStatus::Pending);
        }
        with_draft(|draft| draft.begin(words, Instant::now()))?
    })?
}

fn lease_result(result: Result<HazeNativeToken, HazeNativeStatus>) -> HazeNativeLeaseResult {
    match result {
        Ok(lease) => HazeNativeLeaseResult {
            status: HazeNativeStatus::Ok,
            lease,
        },
        Err(status) => HazeNativeLeaseResult::failure(status),
    }
}

fn buffer_result(result: Result<Zeroizing<Vec<u8>>, HazeNativeStatus>) -> HazeNativeFinishResult {
    match result {
        Ok(mut bytes) => HazeNativeFinishResult {
            status: HazeNativeStatus::Ok,
            response: into_buffer(std::mem::take(&mut *bytes)),
        },
        Err(status) => HazeNativeFinishResult::failure(status),
    }
}

/// Public English dictionary only; individual words are static public data.
#[unsafe(no_mangle)]
pub extern "C" fn haze_vault_dictionary() -> HazeNativeFinishResult {
    buffer_result(
        catch_unwind(|| {
            let mut bytes = Zeroizing::new(Vec::with_capacity(16 * 1024));
            for index in 0..2048 {
                bytes.extend_from_slice(
                    english_word(index)
                        .ok_or(HazeNativeStatus::Internal)?
                        .as_bytes(),
                );
                bytes.push(b'\n');
            }
            Ok(bytes)
        })
        .unwrap_or(Err(HazeNativeStatus::Internal)),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn haze_vault_create() -> HazeNativeLeaseResult {
    lease_result(catch_unwind(|| begin(None)).unwrap_or(Err(HazeNativeStatus::Internal)))
}

fn decode_words(bytes: &[u8], count: usize) -> Result<Zeroizing<Vec<u16>>, HazeNativeStatus> {
    if bytes.len() != count * 2 {
        return Err(HazeNativeStatus::InvalidInput);
    }
    let mut words = Zeroizing::new(Vec::with_capacity(count));
    for pair in bytes.chunks_exact(2) {
        let word = u16::from_be_bytes([pair[0], pair[1]]);
        if word >= 2048 {
            return Err(HazeNativeStatus::InvalidInput);
        }
        words.push(word);
    }
    Ok(words)
}

/// # Safety
/// `input` must be readable for `len` bytes. Native caller clears it afterwards.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn haze_vault_restore(input: *const u8, len: usize) -> HazeNativeLeaseResult {
    lease_result(
        catch_unwind(AssertUnwindSafe(|| {
            if input.is_null() || len != WORD_COUNT * 2 {
                return Err(HazeNativeStatus::InvalidInput);
            }
            // SAFETY: Native caller's borrowed region is valid for the call.
            let words = decode_words(
                unsafe { std::slice::from_raw_parts(input, len) },
                WORD_COUNT,
            )?;
            begin(Some(&words))
        }))
        .unwrap_or(Err(HazeNativeStatus::Internal)),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn haze_vault_words(token: HazeNativeToken) -> HazeNativeFinishResult {
    buffer_result(
        catch_unwind(|| with_draft(|draft| draft.words(token, Instant::now()))?)
            .unwrap_or(Err(HazeNativeStatus::Internal)),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn haze_vault_challenge(token: HazeNativeToken) -> HazeNativeFinishResult {
    buffer_result(
        catch_unwind(|| with_draft(|draft| draft.challenge(token, Instant::now()))?)
            .unwrap_or(Err(HazeNativeStatus::Internal)),
    )
}

/// # Safety
/// `input` must be readable for `len` bytes. Three big-endian word indices only.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn haze_vault_confirm(
    token: HazeNativeToken,
    input: *const u8,
    len: usize,
) -> HazeNativeFinishResult {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len != CONFIRMATION_COUNT * 2 {
            let _ = with_draft(|draft| draft.abort(token, Instant::now()));
            return Err(HazeNativeStatus::InvalidInput);
        }
        // SAFETY: Native caller's borrowed region is valid for the call.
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
        Err(HazeNativeStatus::Internal)
    });
    buffer_result(result)
}

#[unsafe(no_mangle)]
pub extern "C" fn haze_vault_abort(token: HazeNativeToken) -> HazeNativeStatus {
    catch_unwind(|| {
        with_draft(|draft| draft.abort(token, Instant::now())).unwrap_or(HazeNativeStatus::Internal)
    })
    .unwrap_or(HazeNativeStatus::Internal)
}

/// Protected payload only; no seed or entropy bytes are returned to callers.
/// # Safety
/// `input` must be readable for `len` bytes and cleared by the native caller.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn haze_vault_export(input: *const u8, len: usize) -> HazeNativeFinishResult {
    buffer_result(
        catch_unwind(AssertUnwindSafe(|| {
            if input.is_null() || len != PAYLOAD_BYTES {
                return Err(HazeNativeStatus::InvalidInput);
            }
            // SAFETY: Native caller's borrowed region is valid for the call.
            let material = VaultMaterial::from_protected_payload(unsafe {
                std::slice::from_raw_parts(input, len)
            })
            .map_err(|_| HazeNativeStatus::InvalidInput)?;
            let export = material
                .account_export()
                .map_err(|_| HazeNativeStatus::Internal)?;
            Message::AccountExport(export)
                .encode()
                .map(Zeroizing::new)
                .map_err(|_| HazeNativeStatus::ResponseLimit)
        }))
        .unwrap_or(Err(HazeNativeStatus::Internal)),
    )
}

/// Protected payload only; returns the canonical linked-TEX account extension
/// without exposing the seed or changing the ordinary account export.
/// # Safety
/// `input` must be readable for `len` bytes and cleared by the native caller.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn haze_vault_export_tex_extension(
    input: *const u8,
    len: usize,
) -> HazeNativeFinishResult {
    buffer_result(
        catch_unwind(AssertUnwindSafe(|| {
            if input.is_null() || len != PAYLOAD_BYTES {
                return Err(HazeNativeStatus::InvalidInput);
            }
            // SAFETY: Native caller's borrowed region is valid for the call.
            let material = VaultMaterial::from_protected_payload(unsafe {
                std::slice::from_raw_parts(input, len)
            })
            .map_err(|_| HazeNativeStatus::InvalidInput)?;
            let extension = material
                .tex_account_extension()
                .map_err(|_| HazeNativeStatus::Internal)?;
            Message::TexAccountExtension(extension)
                .encode()
                .map(Zeroizing::new)
                .map_err(|_| HazeNativeStatus::ResponseLimit)
        }))
        .unwrap_or(Err(HazeNativeStatus::Internal)),
    )
}

fn begin_review_scan(
    owner: &mut SessionOwner,
    payload: &[u8],
    profile: SigningProfile,
    now: Instant,
) -> Result<HazeNativeToken, HazeNativeStatus> {
    owner.clear_expired(now);
    if !matches!(owner.state, SessionState::Idle) || has_draft(now) {
        return Err(HazeNativeStatus::Pending);
    }
    let context = VaultMaterial::from_protected_payload(payload)
        .map_err(|_| HazeNativeStatus::InvalidInput)?
        .into_review_context()
        .map_err(|_| HazeNativeStatus::Internal)?;
    owner
        .scan_begin_account(context, profile, now)
        .map(|bytes| HazeNativeToken { bytes })
        .map_err(|error| match error {
            StableError::SessionPending => HazeNativeStatus::Pending,
            _ => HazeNativeStatus::Internal,
        })
}

fn begin_linked_tex_review_scan(
    owner: &mut SessionOwner,
    payload: &[u8],
    now: Instant,
) -> Result<HazeNativeToken, HazeNativeStatus> {
    owner.clear_expired(now);
    if !matches!(owner.state, SessionState::Idle) || has_draft(now) {
        return Err(HazeNativeStatus::Pending);
    }
    let (context, extension) = VaultMaterial::from_protected_payload(payload)
        .map_err(|_| HazeNativeStatus::InvalidInput)?
        .into_linked_tex_review_context()
        .map_err(|_| HazeNativeStatus::Internal)?;
    owner
        .scan_begin_linked_tex(context, extension, now)
        .map(|bytes| HazeNativeToken { bytes })
        .map_err(|error| match error {
            StableError::SessionPending => HazeNativeStatus::Pending,
            _ => HazeNativeStatus::Internal,
        })
}

/// Adopts a vault-derived viewing context in the shared scan/review owner.
/// This performs no approval or signing. The trusted native caller must enforce
/// protected retrieval and exact-owner transfer/cleanup before exposing a handle.
/// # Safety
/// `input` must be readable for `len` bytes and cleared by the native caller.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn haze_vault_begin_review_scan(
    input: *const u8,
    len: usize,
) -> HazeVaultScanResult {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len != PAYLOAD_BYTES {
            return Err(HazeNativeStatus::InvalidInput);
        }
        // SAFETY: The native caller borrows this fixed payload for the call.
        let payload = unsafe { std::slice::from_raw_parts(input, len) };
        native_api::with_owner(|owner| {
            begin_review_scan(owner, payload, SigningProfile::Ordinary, Instant::now())
        })?
    }))
    .unwrap_or(Err(HazeNativeStatus::Internal));
    match result {
        Ok(handle) => HazeVaultScanResult {
            status: HazeNativeStatus::Ok,
            handle,
        },
        Err(status) => HazeVaultScanResult::failure(status),
    }
}

/// Adopts a vault-derived context for the exact bounded two-to-four recipient
/// profile. This entry point is native-only and is not dispatched by Flutter.
/// # Safety
/// `input` must be readable for `len` bytes and cleared by the native caller.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn haze_vault_begin_multiple_recipient_review_scan(
    input: *const u8,
    len: usize,
) -> HazeVaultScanResult {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len != PAYLOAD_BYTES {
            return Err(HazeNativeStatus::InvalidInput);
        }
        // SAFETY: The native caller borrows this fixed payload for the call.
        let payload = unsafe { std::slice::from_raw_parts(input, len) };
        native_api::with_owner(|owner| {
            begin_review_scan(
                owner,
                payload,
                SigningProfile::MultipleRecipientV1,
                Instant::now(),
            )
        })?
    }))
    .unwrap_or(Err(HazeNativeStatus::Internal));
    match result {
        Ok(handle) => HazeVaultScanResult {
            status: HazeNativeStatus::Ok,
            handle,
        },
        Err(status) => HazeVaultScanResult::failure(status),
    }
}

/// Adopts a vault-derived context for the exact bounded Orchard-plus-Ironwood
/// profile. This dedicated entry point prevents request bytes from selecting a
/// wider validator and performs no approval, signing, or response publication.
/// # Safety
/// `input` must be readable for `len` bytes and cleared by the native caller.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn haze_vault_begin_mixed_pool_review_scan(
    input: *const u8,
    len: usize,
) -> HazeVaultScanResult {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len != PAYLOAD_BYTES {
            return Err(HazeNativeStatus::InvalidInput);
        }
        // SAFETY: The native caller borrows this fixed payload for the call.
        let payload = unsafe { std::slice::from_raw_parts(input, len) };
        native_api::with_owner(|owner| {
            begin_review_scan(owner, payload, SigningProfile::MixedPoolV1, Instant::now())
        })?
    }))
    .unwrap_or(Err(HazeNativeStatus::Internal));
    match result {
        Ok(handle) => HazeVaultScanResult {
            status: HazeNativeStatus::Ok,
            handle,
        },
        Err(status) => HazeVaultScanResult::failure(status),
    }
}

/// Adopts a vault-derived context for the exact bounded independent transaction
/// batch profile. It performs no approval, signing, or response publication.
/// # Safety
/// `input` must be readable for `len` bytes and cleared by the native caller.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn haze_vault_begin_independent_batch_review_scan(
    input: *const u8,
    len: usize,
) -> HazeVaultScanResult {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len != PAYLOAD_BYTES {
            return Err(HazeNativeStatus::InvalidInput);
        }
        // SAFETY: The native caller borrows this fixed payload for the call.
        let payload = unsafe { std::slice::from_raw_parts(input, len) };
        native_api::with_owner(|owner| {
            begin_review_scan(
                owner,
                payload,
                SigningProfile::IndependentTransactionBatchV1,
                Instant::now(),
            )
        })?
    }))
    .unwrap_or(Err(HazeNativeStatus::Internal));
    match result {
        Ok(handle) => HazeVaultScanResult {
            status: HazeNativeStatus::Ok,
            handle,
        },
        Err(status) => HazeVaultScanResult::failure(status),
    }
}

/// Adopts the same protected account and TEX extension into one exact linked
/// review scan. It performs no approval, signing, or response publication.
/// # Safety
/// `input` must be readable for `len` bytes and cleared by the native caller.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn haze_vault_begin_linked_tex_review_scan(
    input: *const u8,
    len: usize,
) -> HazeVaultScanResult {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len != PAYLOAD_BYTES {
            return Err(HazeNativeStatus::InvalidInput);
        }
        // SAFETY: The native caller borrows this fixed payload for the call.
        let payload = unsafe { std::slice::from_raw_parts(input, len) };
        native_api::with_owner(|owner| {
            begin_linked_tex_review_scan(owner, payload, Instant::now())
        })?
    }))
    .unwrap_or(Err(HazeNativeStatus::Internal));
    match result {
        Ok(handle) => HazeVaultScanResult {
            status: HazeNativeStatus::Ok,
            handle,
        },
        Err(status) => HazeVaultScanResult::failure(status),
    }
}

/// Validates an authenticated payload without disclosing a viewing key.
/// # Safety
/// `input` must be readable for `len` bytes and cleared by the native caller.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn haze_vault_validate(input: *const u8, len: usize) -> HazeNativeStatus {
    catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len != PAYLOAD_BYTES {
            return HazeNativeStatus::InvalidInput;
        }
        // SAFETY: Native caller's borrowed region is valid for the call.
        match VaultMaterial::from_protected_payload(unsafe {
            std::slice::from_raw_parts(input, len)
        }) {
            Ok(_) => HazeNativeStatus::Ok,
            Err(_) => HazeNativeStatus::InvalidInput,
        }
    }))
    .unwrap_or(HazeNativeStatus::Internal)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn confirm(
        owner: &mut DraftOwner,
        token: HazeNativeToken,
        answers: &[u16],
        now: Instant,
    ) -> Result<Zeroizing<Vec<u8>>, HazeNativeStatus> {
        let draft = owner.take_confirmation(token, now)?;
        let payload = derive_confirmed_payload(draft, answers);
        owner.commit_confirmation(token, payload, now)
    }

    fn words() -> Zeroizing<Vec<u16>> {
        let mut words = Zeroizing::new(vec![0; WORD_COUNT]);
        words[23] = 102;
        words
    }

    fn review_payload() -> Zeroizing<[u8; PAYLOAD_BYTES]> {
        let words = words();
        let draft = VaultDraft::restore(&words).unwrap();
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

    #[test]
    fn protected_review_scan_derives_the_local_account_and_only_reaches_review() {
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
        let request = Message::decode(include_bytes!(
            "../../../fixtures/native-vault/request.cbor"
        ))
        .unwrap();
        let mut encoder = haze_protocol::UrFragmentEncoder::new(&request, 250).unwrap();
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
        let expected: serde_json::Value =
            serde_json::from_str(include_str!("../../../fixtures/native-vault/review.json"))
                .unwrap();
        assert_eq!(review["review"], expected);
        assert_eq!(review["handle"], hex::encode(token.bytes));
    }

    #[test]
    fn protected_multiple_recipient_scan_retains_its_explicit_profile() {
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
        let request = Message::decode(include_bytes!(
            "../test-fixtures/multiple-recipient-native-vault/request.cbor"
        ))
        .unwrap();
        for fragment in haze_protocol::encode_ur_fragments(&request).unwrap() {
            owner
                .scan_frame(&hex::encode(token.bytes), &fragment, now)
                .unwrap();
        }
        let review: serde_json::Value =
            serde_json::from_slice(&owner.review(&hex::encode(token.bytes), now).unwrap()).unwrap();
        let expected: serde_json::Value = serde_json::from_slice(include_bytes!(
            "../test-fixtures/multiple-recipient-native-vault/review.json"
        ))
        .unwrap();
        assert_eq!(review["profile"], "multiple_recipient_v1");
        assert_eq!(review["review"], expected);
        assert!(owner.cancel_handle(token.bytes, now).is_ok());
    }

    #[test]
    fn protected_mixed_pool_scan_retains_its_explicit_profile() {
        let now = Instant::now();
        let payload = review_payload();
        let mut owner = SessionOwner::default();
        let token = begin_review_scan(
            &mut owner,
            payload.as_slice(),
            SigningProfile::MixedPoolV1,
            now,
        )
        .unwrap();
        let request = Message::decode(include_bytes!(
            "../../../fixtures/native-vault-mixed-pool/request.cbor"
        ))
        .unwrap();
        for fragment in haze_protocol::encode_ur_fragments(&request).unwrap() {
            owner
                .scan_frame(&hex::encode(token.bytes), &fragment, now)
                .unwrap();
        }
        let review: serde_json::Value =
            serde_json::from_slice(&owner.review(&hex::encode(token.bytes), now).unwrap()).unwrap();
        let expected: serde_json::Value = serde_json::from_slice(include_bytes!(
            "../../../fixtures/native-vault-mixed-pool/review.json"
        ))
        .unwrap();
        assert_eq!(review["profile"], "mixed_pool_v1");
        assert_eq!(review["review"], expected);
        assert!(owner.cancel_handle(token.bytes, now).is_ok());
    }

    #[test]
    fn protected_linked_tex_export_and_scan_share_the_exact_extension() {
        let now = Instant::now();
        let payload = review_payload();
        let expected_extension = read_linked_tex_fixture(
            "tex-account-extension.cbor",
            haze_protocol::MAX_ENVELOPE_BYTES,
        );
        let exported = unsafe { haze_vault_export_tex_extension(payload.as_ptr(), payload.len()) };
        assert_eq!(exported.status, HazeNativeStatus::Ok);
        let exported_bytes = unsafe {
            std::slice::from_raw_parts(exported.response.data, exported.response.len).to_vec()
        };
        // SAFETY: This is the exact owned buffer returned above and is freed once.
        unsafe { haze_mobile_free(exported.response) };
        assert_eq!(exported_bytes, expected_extension);

        let mut owner = SessionOwner::default();
        let token = begin_linked_tex_review_scan(&mut owner, payload.as_slice(), now).unwrap();
        let request = Message::decode(&read_linked_tex_fixture(
            "request.cbor",
            haze_protocol::MAX_ENVELOPE_BYTES,
        ))
        .unwrap();
        for fragment in haze_protocol::encode_ur_fragments(&request).unwrap() {
            owner
                .scan_frame(&hex::encode(token.bytes), &fragment, now)
                .unwrap();
        }
        let review: serde_json::Value =
            serde_json::from_slice(&owner.review(&hex::encode(token.bytes), now).unwrap()).unwrap();
        let expected_review: serde_json::Value =
            serde_json::from_slice(&read_linked_tex_fixture("review.json", MAX_OUTPUT_BYTES))
                .unwrap();
        assert_eq!(review["profile"], "linked_tex_v1");
        assert_eq!(review["review"], expected_review);
        assert_eq!(review.as_object().unwrap().len(), 6);
        assert!(owner.cancel_handle(token.bytes, now).is_ok());
    }

    #[test]
    fn rejected_payload_never_opens_a_scan_or_replaces_an_occupied_owner() {
        let now = Instant::now();
        let payload = review_payload();
        let mut owner = SessionOwner::default();
        for length in [0, 32, 64, 79, 81] {
            let mut invalid = Zeroizing::new(vec![0; length]);
            let count = length.min(payload.len());
            invalid[..count].copy_from_slice(&payload[..count]);
            assert!(matches!(
                begin_review_scan(&mut owner, &invalid, SigningProfile::Ordinary, now),
                Err(HazeNativeStatus::InvalidInput)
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
                Err(HazeNativeStatus::InvalidInput)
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
            Err(HazeNativeStatus::Pending)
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
        let request = Message::decode(include_bytes!(
            "../../../fixtures/native-vault/request.cbor"
        ))
        .unwrap();
        let mut encoder = haze_protocol::UrFragmentEncoder::new(&request, 250).unwrap();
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
    fn scan_abi_is_handle_only_and_rejects_invalid_regions_with_zero_output() {
        assert_eq!(std::mem::size_of::<HazeVaultScanResult>(), 36);
        for length in [0, 32, 64, 79, 80, 81, usize::MAX] {
            // SAFETY: Null regions are rejected before any dereference.
            let result = unsafe { haze_vault_begin_review_scan(std::ptr::null(), length) };
            assert_eq!(result.status, HazeNativeStatus::InvalidInput);
            assert_eq!(result.handle.bytes, [0; HANDLE_BYTES]);
            // SAFETY: The dedicated mixed-pool entry applies the same region contract.
            let result =
                unsafe { haze_vault_begin_mixed_pool_review_scan(std::ptr::null(), length) };
            assert_eq!(result.status, HazeNativeStatus::InvalidInput);
            assert_eq!(result.handle.bytes, [0; HANDLE_BYTES]);
            // SAFETY: The linked-TEX entry applies the same fixed payload contract.
            let result =
                unsafe { haze_vault_begin_linked_tex_review_scan(std::ptr::null(), length) };
            assert_eq!(result.status, HazeNativeStatus::InvalidInput);
            assert_eq!(result.handle.bytes, [0; HANDLE_BYTES]);
            // SAFETY: The extension export rejects null before dereferencing it.
            let result = unsafe { haze_vault_export_tex_extension(std::ptr::null(), length) };
            assert_eq!(result.status, HazeNativeStatus::InvalidInput);
            assert!(result.response.data.is_null());
            assert_eq!(result.response.len, 0);
        }
    }

    #[test]
    fn failed_or_panicking_handle_delivery_cancels_only_its_accepted_scan() {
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
            let result: Result<(), HazeNativeStatus> = deliver_scan_handle(
                HazeVaultScanResult {
                    status: HazeNativeStatus::Ok,
                    handle,
                },
                |_, _| {
                    if panic_delivery {
                        panic!("controlled native packet failure");
                    }
                    Err(HazeNativeStatus::Internal)
                },
                |handle| match owner.cancel_handle(handle.bytes, now) {
                    Ok(()) => HazeNativeStatus::Ok,
                    Err(_) => HazeNativeStatus::Internal,
                },
            );
            assert_eq!(result, Err(HazeNativeStatus::Internal));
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
        let result: Result<(), HazeNativeStatus> = deliver_scan_handle(
            HazeVaultScanResult {
                status: HazeNativeStatus::Ok,
                handle: first,
            },
            |_, _| Err(HazeNativeStatus::Internal),
            |handle| match owner.cancel_handle(handle.bytes, now) {
                Err(StableError::InvalidHandle) => HazeNativeStatus::InvalidHandle,
                _ => panic!("stale cancellation changed owner"),
            },
        );
        assert_eq!(result, Err(HazeNativeStatus::Internal));
        assert!(matches!(&owner.state, SessionState::Scanning(scan) if scan.handle == newer.bytes));
    }

    #[test]
    fn draft_confirmation_is_one_use_and_stale_tokens_preserve_replacement() {
        let mut owner = DraftOwner::default();
        let now = Instant::now();
        let words = words();
        let token = owner.begin(Some(&words), now).unwrap();
        assert_eq!(
            owner.begin(None, now).err(),
            Some(HazeNativeStatus::Pending)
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
            Some(HazeNativeStatus::InvalidLease)
        );
        let next = owner.begin(Some(&words), now).unwrap();
        assert_eq!(owner.abort(token, now), HazeNativeStatus::InvalidLease);
        assert_eq!(
            owner.words(token, now).err(),
            Some(HazeNativeStatus::InvalidLease)
        );
        assert!(owner.words(next, now).is_ok());
        assert_eq!(owner.abort(next, now), HazeNativeStatus::Ok);
    }

    #[test]
    fn wrong_confirmation_expiry_and_reset_drop_secret_drafts() {
        let mut owner = DraftOwner::default();
        let now = Instant::now();
        let token = owner.begin(Some(&words()), now).unwrap();
        assert_eq!(
            confirm(&mut owner, token, &[2047; 3], now).err(),
            Some(HazeNativeStatus::InvalidInput)
        );
        assert!(owner.pending.is_none());
        let token = owner.begin(None, now).unwrap();
        assert!(
            owner
                .words(token, now + DRAFT_TIMEOUT - Duration::from_nanos(1))
                .is_ok()
        );
        assert_eq!(
            owner.words(token, now + DRAFT_TIMEOUT).err(),
            Some(HazeNativeStatus::Expired)
        );
        assert!(owner.pending.is_none());
        let token = owner.begin(None, now).unwrap();
        owner.reset();
        assert_eq!(
            owner.words(token, now).err(),
            Some(HazeNativeStatus::InvalidLease)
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
            let words = words();
            let token = owner.begin(Some(&words), now).unwrap();
            let positions = owner.challenge(token, now).unwrap();
            let answers = Zeroizing::new(
                positions
                    .iter()
                    .map(|p| words[*p as usize])
                    .collect::<Vec<_>>(),
            );
            let draft = owner.take_confirmation(token, now).unwrap();
            assert!(matches!(
                owner.take_confirmation(token, now),
                Err(HazeNativeStatus::Pending)
            ));
            assert_eq!(
                owner.begin(None, now).err(),
                Some(HazeNativeStatus::Pending)
            );
            let later = if interruption == 2 {
                now + DRAFT_TIMEOUT
            } else {
                now
            };
            match interruption {
                0 => owner.reset(),
                1 => assert_eq!(owner.abort(token, now), HazeNativeStatus::Ok),
                _ => assert!(owner.expire(later)),
            }
            let next = owner.begin(Some(&words), later).unwrap();
            let payload = derive_confirmed_payload(draft, &answers);
            assert_eq!(
                owner.commit_confirmation(token, payload, later).err(),
                Some(HazeNativeStatus::InvalidLease)
            );
            assert!(owner.words(next, later).is_ok());
        }
    }
}
