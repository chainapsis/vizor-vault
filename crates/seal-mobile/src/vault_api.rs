//! Native-only volatile recovery drafts and authenticated vault payload access.

use super::*;
use haze_core::native_vault::{
    CONFIRMATION_COUNT, PAYLOAD_BYTES, VaultDraft, VaultMaterial, WORD_COUNT, english_word,
};

const DRAFT_TIMEOUT: Duration = Duration::from_secs(300);
static DRAFT: OnceLock<Mutex<DraftOwner>> = OnceLock::new();

/// A viewing-session handle, distinct from a recovery token or signing lease.
#[repr(C)]
pub struct SealVaultScanResult {
    pub status: SealNativeStatus,
    pub handle: SealNativeToken,
}

impl SealVaultScanResult {
    fn failure(status: SealNativeStatus) -> Self {
        Self {
            status,
            handle: SealNativeToken {
                bytes: [0; HANDLE_BYTES],
            },
        }
    }
}

#[cfg(any(test, target_os = "android"))]
pub(super) fn deliver_scan_handle<T>(
    result: SealVaultScanResult,
    deliver: impl FnOnce(SealNativeStatus, &[u8]) -> Result<T, SealNativeStatus>,
    cancel: impl FnOnce(SealNativeToken) -> SealNativeStatus,
) -> Result<T, SealNativeStatus> {
    let delivered = catch_unwind(AssertUnwindSafe(|| {
        deliver(result.status, &result.handle.bytes)
    }))
    .unwrap_or(Err(SealNativeStatus::Internal));
    if delivered.is_err() && result.status == SealNativeStatus::Ok {
        // Attempt exact cleanup before reporting failed delivery. A stale
        // handle cancellation still preserves any independently replaced owner.
        let cleaned = catch_unwind(AssertUnwindSafe(|| cancel(result.handle)))
            .unwrap_or(SealNativeStatus::Internal);
        if !matches!(
            cleaned,
            SealNativeStatus::Ok | SealNativeStatus::Expired | SealNativeStatus::InvalidHandle
        ) {
            return Err(SealNativeStatus::Internal);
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
    ) -> Result<SealNativeToken, SealNativeStatus> {
        self.expire(now);
        if self.pending.is_some() || self.confirming.is_some() {
            return Err(SealNativeStatus::Pending);
        }
        let draft = match words {
            Some(words) => {
                VaultDraft::restore(words).map_err(|_| SealNativeStatus::InvalidInput)?
            }
            None => VaultDraft::generate().map_err(|_| SealNativeStatus::Unavailable)?,
        };
        let token = random_handle().map_err(|_| SealNativeStatus::Unavailable)?;
        self.pending = Some(PendingDraft {
            token: Zeroizing::new(token),
            opened_at: now,
            draft,
        });
        Ok(SealNativeToken { bytes: token })
    }

    fn current(
        &mut self,
        token: SealNativeToken,
        now: Instant,
    ) -> Result<&PendingDraft, SealNativeStatus> {
        if self.expire(now) {
            return Err(SealNativeStatus::Expired);
        }
        if self
            .confirming
            .as_ref()
            .is_some_and(|pending| *pending.token == token.bytes)
        {
            return Err(SealNativeStatus::Pending);
        }
        self.pending
            .as_ref()
            .filter(|pending| *pending.token == token.bytes)
            .ok_or(SealNativeStatus::InvalidLease)
    }

    fn words(
        &mut self,
        token: SealNativeToken,
        now: Instant,
    ) -> Result<Zeroizing<Vec<u8>>, SealNativeStatus> {
        let words = self
            .current(token, now)?
            .draft
            .word_indices()
            .map_err(|_| SealNativeStatus::Internal)?;
        let mut bytes = Zeroizing::new(Vec::with_capacity(WORD_COUNT * 2));
        for word in words.iter() {
            bytes.extend_from_slice(&word.to_be_bytes());
        }
        Ok(bytes)
    }

    fn challenge(
        &mut self,
        token: SealNativeToken,
        now: Instant,
    ) -> Result<Zeroizing<Vec<u8>>, SealNativeStatus> {
        Ok(Zeroizing::new(
            self.current(token, now)?
                .draft
                .confirmation_positions()
                .to_vec(),
        ))
    }

    fn take_confirmation(
        &mut self,
        token: SealNativeToken,
        now: Instant,
    ) -> Result<VaultDraft, SealNativeStatus> {
        self.current(token, now)?;
        let pending = self.pending.take().ok_or(SealNativeStatus::InvalidLease)?;
        self.confirming = Some(ConfirmingDraft {
            token: pending.token,
            opened_at: pending.opened_at,
        });
        Ok(pending.draft)
    }

    fn commit_confirmation(
        &mut self,
        token: SealNativeToken,
        payload: Result<Zeroizing<Vec<u8>>, SealNativeStatus>,
        now: Instant,
    ) -> Result<Zeroizing<Vec<u8>>, SealNativeStatus> {
        if self.expire(now) {
            return Err(SealNativeStatus::Expired);
        }
        if self
            .confirming
            .as_ref()
            .is_none_or(|pending| *pending.token != token.bytes)
        {
            return Err(SealNativeStatus::InvalidLease);
        }
        self.confirming = None;
        payload
    }

    fn reset(&mut self) {
        self.pending = None;
        self.confirming = None;
    }

    fn abort(&mut self, token: SealNativeToken, now: Instant) -> SealNativeStatus {
        if self.expire(now) {
            return SealNativeStatus::Expired;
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
            return SealNativeStatus::InvalidLease;
        }
        self.reset();
        SealNativeStatus::Ok
    }
}

fn with_draft<T>(f: impl FnOnce(&mut DraftOwner) -> T) -> Result<T, SealNativeStatus> {
    let mut draft = DRAFT
        .get_or_init(|| Mutex::new(DraftOwner::default()))
        .lock()
        .map_err(|_| SealNativeStatus::Internal)?;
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
) -> Result<Zeroizing<Vec<u8>>, SealNativeStatus> {
    let material = draft
        .confirm(answers)
        .map_err(|_| SealNativeStatus::InvalidInput)?;
    let payload = material
        .protected_payload()
        .map_err(|_| SealNativeStatus::Internal)?;
    Ok(Zeroizing::new(payload.to_vec()))
}

fn begin(words: Option<&[u16]>) -> Result<SealNativeToken, SealNativeStatus> {
    // All cross-owner acquisition uses request -> draft order.
    native_api::with_owner(|owner| {
        owner.clear_expired(Instant::now());
        if !matches!(owner.state, SessionState::Idle) {
            return Err(SealNativeStatus::Pending);
        }
        with_draft(|draft| draft.begin(words, Instant::now()))?
    })?
}

fn lease_result(result: Result<SealNativeToken, SealNativeStatus>) -> SealNativeLeaseResult {
    match result {
        Ok(lease) => SealNativeLeaseResult {
            status: SealNativeStatus::Ok,
            lease,
        },
        Err(status) => SealNativeLeaseResult::failure(status),
    }
}

fn buffer_result(result: Result<Zeroizing<Vec<u8>>, SealNativeStatus>) -> SealNativeFinishResult {
    match result {
        Ok(mut bytes) => SealNativeFinishResult {
            status: SealNativeStatus::Ok,
            response: into_buffer(std::mem::take(&mut *bytes)),
        },
        Err(status) => SealNativeFinishResult::failure(status),
    }
}

/// Public English dictionary only; individual words are static public data.
#[unsafe(no_mangle)]
pub extern "C" fn seal_vault_dictionary() -> SealNativeFinishResult {
    buffer_result(
        catch_unwind(|| {
            let mut bytes = Zeroizing::new(Vec::with_capacity(16 * 1024));
            for index in 0..2048 {
                bytes.extend_from_slice(
                    english_word(index)
                        .ok_or(SealNativeStatus::Internal)?
                        .as_bytes(),
                );
                bytes.push(b'\n');
            }
            Ok(bytes)
        })
        .unwrap_or(Err(SealNativeStatus::Internal)),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_vault_create() -> SealNativeLeaseResult {
    lease_result(catch_unwind(|| begin(None)).unwrap_or(Err(SealNativeStatus::Internal)))
}

fn decode_words(bytes: &[u8], count: usize) -> Result<Zeroizing<Vec<u16>>, SealNativeStatus> {
    if bytes.len() != count * 2 {
        return Err(SealNativeStatus::InvalidInput);
    }
    let mut words = Zeroizing::new(Vec::with_capacity(count));
    for pair in bytes.chunks_exact(2) {
        let word = u16::from_be_bytes([pair[0], pair[1]]);
        if word >= 2048 {
            return Err(SealNativeStatus::InvalidInput);
        }
        words.push(word);
    }
    Ok(words)
}

/// # Safety
/// `input` must be readable for `len` bytes. Native caller clears it afterwards.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_vault_restore(input: *const u8, len: usize) -> SealNativeLeaseResult {
    lease_result(
        catch_unwind(AssertUnwindSafe(|| {
            if input.is_null() || len != WORD_COUNT * 2 {
                return Err(SealNativeStatus::InvalidInput);
            }
            // SAFETY: Native caller's borrowed region is valid for the call.
            let words = decode_words(
                unsafe { std::slice::from_raw_parts(input, len) },
                WORD_COUNT,
            )?;
            begin(Some(&words))
        }))
        .unwrap_or(Err(SealNativeStatus::Internal)),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_vault_words(token: SealNativeToken) -> SealNativeFinishResult {
    buffer_result(
        catch_unwind(|| with_draft(|draft| draft.words(token, Instant::now()))?)
            .unwrap_or(Err(SealNativeStatus::Internal)),
    )
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_vault_challenge(token: SealNativeToken) -> SealNativeFinishResult {
    buffer_result(
        catch_unwind(|| with_draft(|draft| draft.challenge(token, Instant::now()))?)
            .unwrap_or(Err(SealNativeStatus::Internal)),
    )
}

/// # Safety
/// `input` must be readable for `len` bytes. Three big-endian word indices only.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_vault_confirm(
    token: SealNativeToken,
    input: *const u8,
    len: usize,
) -> SealNativeFinishResult {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len != CONFIRMATION_COUNT * 2 {
            let _ = with_draft(|draft| draft.abort(token, Instant::now()));
            return Err(SealNativeStatus::InvalidInput);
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
        Err(SealNativeStatus::Internal)
    });
    buffer_result(result)
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_vault_abort(token: SealNativeToken) -> SealNativeStatus {
    catch_unwind(|| {
        with_draft(|draft| draft.abort(token, Instant::now())).unwrap_or(SealNativeStatus::Internal)
    })
    .unwrap_or(SealNativeStatus::Internal)
}

/// Protected payload only; no seed or entropy bytes are returned to callers.
/// # Safety
/// `input` must be readable for `len` bytes and cleared by the native caller.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_vault_export(input: *const u8, len: usize) -> SealNativeFinishResult {
    buffer_result(
        catch_unwind(AssertUnwindSafe(|| {
            if input.is_null() || len != PAYLOAD_BYTES {
                return Err(SealNativeStatus::InvalidInput);
            }
            // SAFETY: Native caller's borrowed region is valid for the call.
            let material = VaultMaterial::from_protected_payload(unsafe {
                std::slice::from_raw_parts(input, len)
            })
            .map_err(|_| SealNativeStatus::InvalidInput)?;
            let export = material
                .account_export()
                .map_err(|_| SealNativeStatus::Internal)?;
            Message::AccountExport(export)
                .encode()
                .map(Zeroizing::new)
                .map_err(|_| SealNativeStatus::ResponseLimit)
        }))
        .unwrap_or(Err(SealNativeStatus::Internal)),
    )
}

fn begin_review_scan(
    owner: &mut SessionOwner,
    payload: &[u8],
    profile: SigningProfile,
    now: Instant,
) -> Result<SealNativeToken, SealNativeStatus> {
    owner.clear_expired(now);
    if !matches!(owner.state, SessionState::Idle) || has_draft(now) {
        return Err(SealNativeStatus::Pending);
    }
    let context = VaultMaterial::from_protected_payload(payload)
        .map_err(|_| SealNativeStatus::InvalidInput)?
        .into_review_context()
        .map_err(|_| SealNativeStatus::Internal)?;
    owner
        .scan_begin_account(context, profile, now)
        .map(|bytes| SealNativeToken { bytes })
        .map_err(|error| match error {
            StableError::SessionPending => SealNativeStatus::Pending,
            _ => SealNativeStatus::Internal,
        })
}

/// Adopts a vault-derived viewing context in the shared scan/review owner.
/// This performs no approval or signing. The trusted native caller must enforce
/// protected retrieval and exact-owner transfer/cleanup before exposing a handle.
/// # Safety
/// `input` must be readable for `len` bytes and cleared by the native caller.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_vault_begin_review_scan(
    input: *const u8,
    len: usize,
) -> SealVaultScanResult {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len != PAYLOAD_BYTES {
            return Err(SealNativeStatus::InvalidInput);
        }
        // SAFETY: The native caller borrows this fixed payload for the call.
        let payload = unsafe { std::slice::from_raw_parts(input, len) };
        native_api::with_owner(|owner| {
            begin_review_scan(owner, payload, SigningProfile::Ordinary, Instant::now())
        })?
    }))
    .unwrap_or(Err(SealNativeStatus::Internal));
    match result {
        Ok(handle) => SealVaultScanResult {
            status: SealNativeStatus::Ok,
            handle,
        },
        Err(status) => SealVaultScanResult::failure(status),
    }
}

/// Adopts a vault-derived context for the exact bounded two-to-four recipient
/// profile. This entry point is native-only and is not dispatched by Flutter.
/// # Safety
/// `input` must be readable for `len` bytes and cleared by the native caller.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_vault_begin_multiple_recipient_review_scan(
    input: *const u8,
    len: usize,
) -> SealVaultScanResult {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len != PAYLOAD_BYTES {
            return Err(SealNativeStatus::InvalidInput);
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
    .unwrap_or(Err(SealNativeStatus::Internal));
    match result {
        Ok(handle) => SealVaultScanResult {
            status: SealNativeStatus::Ok,
            handle,
        },
        Err(status) => SealVaultScanResult::failure(status),
    }
}

/// Adopts a vault-derived context for the exact bounded Orchard-plus-Ironwood
/// profile. This dedicated entry point prevents request bytes from selecting a
/// wider validator and performs no approval, signing, or response publication.
/// # Safety
/// `input` must be readable for `len` bytes and cleared by the native caller.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_vault_begin_mixed_pool_review_scan(
    input: *const u8,
    len: usize,
) -> SealVaultScanResult {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len != PAYLOAD_BYTES {
            return Err(SealNativeStatus::InvalidInput);
        }
        // SAFETY: The native caller borrows this fixed payload for the call.
        let payload = unsafe { std::slice::from_raw_parts(input, len) };
        native_api::with_owner(|owner| {
            begin_review_scan(owner, payload, SigningProfile::MixedPoolV1, Instant::now())
        })?
    }))
    .unwrap_or(Err(SealNativeStatus::Internal));
    match result {
        Ok(handle) => SealVaultScanResult {
            status: SealNativeStatus::Ok,
            handle,
        },
        Err(status) => SealVaultScanResult::failure(status),
    }
}

/// Adopts a vault-derived context for the exact bounded independent transaction
/// batch profile. It performs no approval, signing, or response publication.
/// # Safety
/// `input` must be readable for `len` bytes and cleared by the native caller.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_vault_begin_independent_batch_review_scan(
    input: *const u8,
    len: usize,
) -> SealVaultScanResult {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len != PAYLOAD_BYTES {
            return Err(SealNativeStatus::InvalidInput);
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
    .unwrap_or(Err(SealNativeStatus::Internal));
    match result {
        Ok(handle) => SealVaultScanResult {
            status: SealNativeStatus::Ok,
            handle,
        },
        Err(status) => SealVaultScanResult::failure(status),
    }
}

/// Validates an authenticated payload without disclosing a viewing key.
/// # Safety
/// `input` must be readable for `len` bytes and cleared by the native caller.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_vault_validate(input: *const u8, len: usize) -> SealNativeStatus {
    catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len != PAYLOAD_BYTES {
            return SealNativeStatus::InvalidInput;
        }
        // SAFETY: Native caller's borrowed region is valid for the call.
        match VaultMaterial::from_protected_payload(unsafe {
            std::slice::from_raw_parts(input, len)
        }) {
            Ok(_) => SealNativeStatus::Ok,
            Err(_) => SealNativeStatus::InvalidInput,
        }
    }))
    .unwrap_or(SealNativeStatus::Internal)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn confirm(
        owner: &mut DraftOwner,
        token: SealNativeToken,
        answers: &[u16],
        now: Instant,
    ) -> Result<Zeroizing<Vec<u8>>, SealNativeStatus> {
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
                Err(SealNativeStatus::InvalidInput)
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
                Err(SealNativeStatus::InvalidInput)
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
            Err(SealNativeStatus::Pending)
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
        assert_eq!(std::mem::size_of::<SealVaultScanResult>(), 36);
        for length in [0, 32, 64, 79, 80, 81, usize::MAX] {
            // SAFETY: Null regions are rejected before any dereference.
            let result = unsafe { seal_vault_begin_review_scan(std::ptr::null(), length) };
            assert_eq!(result.status, SealNativeStatus::InvalidInput);
            assert_eq!(result.handle.bytes, [0; HANDLE_BYTES]);
            // SAFETY: The dedicated mixed-pool entry applies the same region contract.
            let result =
                unsafe { seal_vault_begin_mixed_pool_review_scan(std::ptr::null(), length) };
            assert_eq!(result.status, SealNativeStatus::InvalidInput);
            assert_eq!(result.handle.bytes, [0; HANDLE_BYTES]);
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
            let result: Result<(), SealNativeStatus> = deliver_scan_handle(
                SealVaultScanResult {
                    status: SealNativeStatus::Ok,
                    handle,
                },
                |_, _| {
                    if panic_delivery {
                        panic!("controlled native packet failure");
                    }
                    Err(SealNativeStatus::Internal)
                },
                |handle| match owner.cancel_handle(handle.bytes, now) {
                    Ok(()) => SealNativeStatus::Ok,
                    Err(_) => SealNativeStatus::Internal,
                },
            );
            assert_eq!(result, Err(SealNativeStatus::Internal));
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
        let result: Result<(), SealNativeStatus> = deliver_scan_handle(
            SealVaultScanResult {
                status: SealNativeStatus::Ok,
                handle: first,
            },
            |_, _| Err(SealNativeStatus::Internal),
            |handle| match owner.cancel_handle(handle.bytes, now) {
                Err(StableError::InvalidHandle) => SealNativeStatus::InvalidHandle,
                _ => panic!("stale cancellation changed owner"),
            },
        );
        assert_eq!(result, Err(SealNativeStatus::Internal));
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
            Some(SealNativeStatus::Pending)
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
            Some(SealNativeStatus::InvalidLease)
        );
        let next = owner.begin(Some(&words), now).unwrap();
        assert_eq!(owner.abort(token, now), SealNativeStatus::InvalidLease);
        assert_eq!(
            owner.words(token, now).err(),
            Some(SealNativeStatus::InvalidLease)
        );
        assert!(owner.words(next, now).is_ok());
        assert_eq!(owner.abort(next, now), SealNativeStatus::Ok);
    }

    #[test]
    fn wrong_confirmation_expiry_and_reset_drop_secret_drafts() {
        let mut owner = DraftOwner::default();
        let now = Instant::now();
        let token = owner.begin(Some(&words()), now).unwrap();
        assert_eq!(
            confirm(&mut owner, token, &[2047; 3], now).err(),
            Some(SealNativeStatus::InvalidInput)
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
            Some(SealNativeStatus::Expired)
        );
        assert!(owner.pending.is_none());
        let token = owner.begin(None, now).unwrap();
        owner.reset();
        assert_eq!(
            owner.words(token, now).err(),
            Some(SealNativeStatus::InvalidLease)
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
                Err(SealNativeStatus::Pending)
            ));
            assert_eq!(
                owner.begin(None, now).err(),
                Some(SealNativeStatus::Pending)
            );
            let later = if interruption == 2 {
                now + DRAFT_TIMEOUT
            } else {
                now
            };
            match interruption {
                0 => owner.reset(),
                1 => assert_eq!(owner.abort(token, now), SealNativeStatus::Ok),
                _ => assert!(owner.expire(later)),
            }
            let next = owner.begin(Some(&words), later).unwrap();
            let payload = derive_confirmed_payload(draft, &answers);
            assert_eq!(
                owner.commit_confirmation(token, payload, later).err(),
                Some(SealNativeStatus::InvalidLease)
            );
            assert!(owner.words(next, later).is_ok());
        }
    }
}
