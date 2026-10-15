//! Shared mobile request owner and separate JSON/direct-native boundaries.

mod address_api;
mod display;
mod native_api;
mod phrase_api;
#[cfg(target_os = "android")]
mod vault_android;
mod vault_api;
#[cfg(any(target_os = "android", all(test, unix)))]
mod vault_files;
pub use address_api::{
    HazeAddressVerificationResult, haze_address_scan_begin, haze_address_validate_candidate,
    haze_vault_verify_address,
};
pub use native_api::{
    HazeNativeBatchBinding, HazeNativeBinding, HazeNativeDisplayResult, HazeNativeFinishResult,
    HazeNativeLeaseResult, HazeNativeLinkedTexBinding, HazeNativeStatus, HazeNativeToken,
    haze_native_abort, haze_native_begin, haze_native_begin_independent_batch,
    haze_native_begin_linked_tex, haze_native_cancel_handle, haze_native_finish,
    haze_native_render_response, haze_native_status,
};
pub use phrase_api::{HazePhraseBeginResult, haze_phrase_reveal_begin, haze_vault_reveal_phrase};
pub use vault_api::{
    HazeVaultScanResult, haze_vault_abort, haze_vault_begin_independent_batch_review_scan,
    haze_vault_begin_linked_tex_review_scan, haze_vault_begin_mixed_pool_review_scan,
    haze_vault_begin_multiple_recipient_review_scan, haze_vault_begin_review_scan,
    haze_vault_challenge, haze_vault_confirm, haze_vault_create, haze_vault_dictionary,
    haze_vault_export, haze_vault_export_tex_extension, haze_vault_restore, haze_vault_validate,
    haze_vault_words,
};

use std::{
    panic::{AssertUnwindSafe, catch_unwind},
    ptr,
    sync::{Mutex, OnceLock},
    time::{Duration, Instant},
};

use haze_core::independent_batch::{
    IndependentBatchPolicy, IndependentBatchReview, ValidatedIndependentBatchRequest,
    validate_independent_batch_request,
};
use haze_core::linked_tex::{
    LinkedTexReview, ValidatedLinkedTexRequest, validate_linked_tex_request,
};
use haze_core::mixed_pool::{
    MixedPoolPolicy, MixedPoolReview, ValidatedMixedPoolRequest,
    validate_mixed_pool_signing_request,
};
use haze_core::multiple_recipient::{
    MultipleRecipientPolicy, MultipleRecipientReview, ValidatedMultipleRecipientRequest,
    validate_multiple_recipient_signing_request,
};
use haze_core::{AccountContext, Policy, ValidatedRequest, validate_signing_request};
use haze_protocol::{Message, NetworkId, ReceiveStatus, TexAccountExtension, UrReassembler};
use serde::{Deserialize, Serialize};
use zeroize::{Zeroize, Zeroizing};

const MAX_INPUT_BYTES: usize = 256 * 1024;
const MAX_OUTPUT_BYTES: usize = 256 * 1024;
const HANDLE_BYTES: usize = 32;
const SESSION_TIMEOUT: Duration = Duration::from_secs(120);

static OWNER: OnceLock<Mutex<SessionOwner>> = OnceLock::new();

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "lowercase", deny_unknown_fields)]
enum Command {
    DisplayAccount { account: String },
    DisplayTexAccount { extension: String },
    Open { account: String, request: String },
    ScanBegin { account: String },
    ScanFrame { handle: String, fragment: String },
    Review { handle: String },
    Cancel { handle: String },
    Reset {},
}

impl Command {
    fn zeroize(&mut self) {
        match self {
            Self::Open { account, request } => {
                account.zeroize();
                request.zeroize();
            }
            Self::ScanBegin { account } | Self::DisplayAccount { account } => account.zeroize(),
            Self::DisplayTexAccount { extension } => extension.zeroize(),
            Self::ScanFrame { handle, fragment } => {
                handle.zeroize();
                fragment.zeroize();
            }
            Self::Review { handle } | Self::Cancel { handle } => handle.zeroize(),
            Self::Reset {} => {}
        }
    }
}

impl Drop for Command {
    fn drop(&mut self) {
        self.zeroize();
    }
}

struct PendingSession {
    handle: [u8; HANDLE_BYTES],
    opened_at: Instant,
    request: PendingRequest,
}

enum PendingRequest {
    Ordinary(ValidatedRequest),
    MultipleRecipient(ValidatedMultipleRecipientRequest),
    MixedPool(ValidatedMixedPoolRequest),
    IndependentBatch(ValidatedIndependentBatchRequest),
    LinkedTex(Box<ValidatedLinkedTexRequest>),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum SigningProfile {
    Ordinary,
    MultipleRecipientV1,
    MixedPoolV1,
    IndependentTransactionBatchV1,
    LinkedTexV1,
}

impl PendingRequest {
    fn profile(&self) -> SigningProfile {
        match self {
            Self::Ordinary(_) => SigningProfile::Ordinary,
            Self::MultipleRecipient(_) => SigningProfile::MultipleRecipientV1,
            Self::MixedPool(_) => SigningProfile::MixedPoolV1,
            Self::IndependentBatch(_) => SigningProfile::IndependentTransactionBatchV1,
            Self::LinkedTex(_) => SigningProfile::LinkedTexV1,
        }
    }

    fn action_count(&self) -> u32 {
        match self {
            Self::Ordinary(request) => request.review().action_count,
            Self::MultipleRecipient(request) => request.review().action_count,
            Self::MixedPool(request) => {
                request.review().orchard_action_count + request.review().ironwood_action_count
            }
            Self::IndependentBatch(request) => request.review().items.len() as u32,
            Self::LinkedTex(_) => 0,
        }
    }

    #[cfg(test)]
    fn binding_bytes(&self) -> ([u8; 32], [u8; 32], [u8; 32]) {
        match self {
            Self::Ordinary(request) => (
                *request.request_digest().as_bytes(),
                *request.review_hash().as_bytes(),
                *request.effect_hash(),
            ),
            Self::MultipleRecipient(request) => (
                *request.request_digest().as_bytes(),
                *request.review_hash().as_bytes(),
                *request.effect_hash(),
            ),
            Self::MixedPool(request) => (
                *request.request_digest().as_bytes(),
                *request.review_hash().as_bytes(),
                *request.effect_hash(),
            ),
            Self::IndependentBatch(request) => (
                *request.batch_digest().as_bytes(),
                *request.review_hash(),
                [0; 32],
            ),
            Self::LinkedTex(request) => (
                *request.request().linked_digest.as_bytes(),
                *request.review_hash(),
                [0; 32],
            ),
        }
    }
}

enum ScanAuthority {
    Account(AccountContext),
    LinkedTex {
        account: AccountContext,
        extension: TexAccountExtension,
    },
}

impl ScanAuthority {
    fn account(&self) -> &AccountContext {
        match self {
            Self::Account(account) | Self::LinkedTex { account, .. } => account,
        }
    }
}

struct ScanningSession {
    handle: [u8; HANDLE_BYTES],
    opened_at: Instant,
    authority: ScanAuthority,
    profile: SigningProfile,
    reassembler: UrReassembler,
}

#[derive(Default)]
enum SessionState {
    #[default]
    Idle,
    Phrase(phrase_api::PhraseSession),
    Address(address_api::AddressSession),
    Scanning(ScanningSession),
    Reviewing(PendingSession),
    Authorizing(native_api::AuthorizingSession),
    Signing(native_api::SigningSession),
    Responded(native_api::RespondedSession),
}

#[derive(Default)]
struct SessionOwner {
    state: SessionState,
}

#[derive(Clone, Copy, Debug)]
enum StableError {
    InputTooLarge,
    InvalidInput,
    InvalidUtf8,
    InvalidJson,
    InvalidHex,
    InvalidAccount,
    InvalidRequest,
    InvalidFragment,
    TransportLimit,
    WrongNetwork,
    ValidationFailed,
    SessionPending,
    InvalidHandle,
    SessionExpired,
    InternalError,
}

impl StableError {
    const fn code(self) -> &'static str {
        match self {
            Self::InputTooLarge => "input_too_large",
            Self::InvalidInput => "invalid_input",
            Self::InvalidUtf8 => "invalid_utf8",
            Self::InvalidJson => "invalid_json",
            Self::InvalidHex => "invalid_hex",
            Self::InvalidAccount => "invalid_account",
            Self::InvalidRequest => "invalid_request",
            Self::InvalidFragment => "invalid_fragment",
            Self::TransportLimit => "transport_limit",
            Self::WrongNetwork => "wrong_network",
            Self::ValidationFailed => "validation_failed",
            Self::SessionPending => "session_pending",
            Self::InvalidHandle => "invalid_handle",
            Self::SessionExpired => "session_expired",
            Self::InternalError => "internal_error",
        }
    }
}

#[derive(Serialize)]
struct ErrorResponse {
    ok: bool,
    error: &'static str,
}

#[derive(Serialize)]
struct OkResponse {
    ok: bool,
}

#[derive(Serialize)]
struct ScanBeginResponse {
    ok: bool,
    handle: String,
    status: &'static str,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ScanProgressResponse {
    ok: bool,
    handle: String,
    status: &'static str,
    unique_fragments: usize,
    expected_fragments: u32,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ReviewResponse<'a> {
    ok: bool,
    handle: String,
    review: &'a haze_core::Review,
    review_hash: String,
    request_digest: String,
    effect_hash: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct MultipleRecipientReviewResponse<'a> {
    ok: bool,
    handle: String,
    profile: &'static str,
    review: &'a MultipleRecipientReview,
    review_hash: String,
    request_digest: String,
    effect_hash: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct MixedPoolReviewResponse<'a> {
    ok: bool,
    handle: String,
    profile: &'static str,
    review: &'a MixedPoolReview,
    review_hash: String,
    request_digest: String,
    effect_hash: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct IndependentBatchReviewResponse<'a> {
    ok: bool,
    handle: String,
    profile: &'static str,
    review: &'a IndependentBatchReview,
    batch_digest: String,
    review_hash: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct LinkedTexReviewResponse<'a> {
    ok: bool,
    handle: String,
    profile: &'static str,
    review: &'a LinkedTexReview,
    linked_digest: String,
    review_hash: String,
}

impl SessionOwner {
    fn dispatch(&mut self, command: &Command, now: Instant) -> Result<Vec<u8>, StableError> {
        match command {
            Command::DisplayAccount { account } => display::account_display(account),
            Command::DisplayTexAccount { extension } => display::tex_account_display(extension),
            Command::Open { account, request } => self.open(account, request, now),
            Command::ScanBegin { account } => self.scan_begin(account, now),
            Command::ScanFrame { handle, fragment } => self.scan_frame(handle, fragment, now),
            Command::Review { handle } => self.review(handle, now),
            Command::Cancel { handle } => self.cancel(handle, now),
            Command::Reset {} => {
                self.state = SessionState::Idle;
                vault_api::reset_draft();
                serialize_json(&OkResponse { ok: true })
            }
        }
    }

    fn open(
        &mut self,
        account_hex: &str,
        request_hex: &str,
        now: Instant,
    ) -> Result<Vec<u8>, StableError> {
        self.clear_expired(now);
        if !matches!(self.state, SessionState::Idle) || vault_api::has_draft(now) {
            return Err(StableError::SessionPending);
        }

        let account_bytes = Zeroizing::new(decode_hex(account_hex)?);
        let request_bytes = Zeroizing::new(decode_hex(request_hex)?);
        let Message::AccountExport(account_export) =
            Message::decode(&account_bytes).map_err(|_| StableError::InvalidAccount)?
        else {
            return Err(StableError::InvalidAccount);
        };
        let Message::SigningRequest(signing_request) =
            Message::decode(&request_bytes).map_err(|_| StableError::InvalidRequest)?
        else {
            return Err(StableError::InvalidRequest);
        };
        if account_export.network != NetworkId::Testnet
            || signing_request.network != NetworkId::Testnet
        {
            return Err(StableError::WrongNetwork);
        }
        let account = AccountContext::from_ufvk(
            account_export.network,
            &account_export.canonical_ufvk,
            account_export.account_commitment,
        )
        .map_err(|_| StableError::InvalidAccount)?;
        let validated = validate_signing_request(
            Policy::nu6_3(NetworkId::Testnet),
            &signing_request,
            &account,
        )
        .map_err(|_| StableError::ValidationFailed)?;
        let handle = random_handle()?;
        self.state = SessionState::Reviewing(PendingSession {
            handle,
            opened_at: now,
            request: PendingRequest::Ordinary(validated),
        });
        self.review_for_handle(handle)
    }

    fn scan_begin(&mut self, account_hex: &str, now: Instant) -> Result<Vec<u8>, StableError> {
        self.clear_expired(now);
        if !matches!(self.state, SessionState::Idle) || vault_api::has_draft(now) {
            return Err(StableError::SessionPending);
        }

        let account_bytes = Zeroizing::new(decode_hex(account_hex)?);
        let Message::AccountExport(account_export) =
            Message::decode(&account_bytes).map_err(|_| StableError::InvalidAccount)?
        else {
            return Err(StableError::InvalidAccount);
        };
        if account_export.network != NetworkId::Testnet {
            return Err(StableError::WrongNetwork);
        }
        let account = AccountContext::from_ufvk(
            account_export.network,
            &account_export.canonical_ufvk,
            account_export.account_commitment,
        )
        .map_err(|_| StableError::InvalidAccount)?;
        let handle = self.scan_begin_account(account, SigningProfile::Ordinary, now)?;
        serialize_json(&ScanBeginResponse {
            ok: true,
            handle: hex::encode(handle),
            status: "scanning",
        })
    }

    fn scan_begin_account(
        &mut self,
        account: AccountContext,
        profile: SigningProfile,
        now: Instant,
    ) -> Result<[u8; HANDLE_BYTES], StableError> {
        if profile == SigningProfile::LinkedTexV1 {
            return Err(StableError::InvalidRequest);
        }
        self.scan_begin_authority(ScanAuthority::Account(account), profile, now)
    }

    fn scan_begin_linked_tex(
        &mut self,
        account: AccountContext,
        extension: TexAccountExtension,
        now: Instant,
    ) -> Result<[u8; HANDLE_BYTES], StableError> {
        self.scan_begin_authority(
            ScanAuthority::LinkedTex { account, extension },
            SigningProfile::LinkedTexV1,
            now,
        )
    }

    fn scan_begin_authority(
        &mut self,
        authority: ScanAuthority,
        profile: SigningProfile,
        now: Instant,
    ) -> Result<[u8; HANDLE_BYTES], StableError> {
        if !matches!(
            (&authority, profile),
            (ScanAuthority::LinkedTex { .. }, SigningProfile::LinkedTexV1)
                | (ScanAuthority::Account(_), SigningProfile::Ordinary)
                | (
                    ScanAuthority::Account(_),
                    SigningProfile::MultipleRecipientV1
                )
                | (ScanAuthority::Account(_), SigningProfile::MixedPoolV1)
                | (
                    ScanAuthority::Account(_),
                    SigningProfile::IndependentTransactionBatchV1
                )
        ) {
            return Err(StableError::InvalidRequest);
        }
        self.clear_expired(now);
        if !matches!(self.state, SessionState::Idle) || vault_api::has_draft(now) {
            return Err(StableError::SessionPending);
        }
        let handle = random_handle()?;
        self.state = SessionState::Scanning(ScanningSession {
            handle,
            opened_at: now,
            authority,
            profile,
            reassembler: UrReassembler::new(),
        });
        Ok(handle)
    }

    fn scan_frame(
        &mut self,
        handle_hex: &str,
        fragment: &str,
        now: Instant,
    ) -> Result<Vec<u8>, StableError> {
        let handle = decode_handle(handle_hex)?;
        if self.is_expired(now) {
            self.state = SessionState::Idle;
            return Err(StableError::SessionExpired);
        }
        let SessionState::Scanning(scanning) = &self.state else {
            return Err(StableError::InvalidHandle);
        };
        if scanning.handle != handle {
            return Err(StableError::InvalidHandle);
        }

        let SessionState::Scanning(mut scanning) =
            std::mem::replace(&mut self.state, SessionState::Idle)
        else {
            unreachable!("scanning state was checked above")
        };
        let elapsed = now.saturating_duration_since(scanning.opened_at);
        match scanning.reassembler.receive(fragment, elapsed) {
            Ok(ReceiveStatus::Incomplete {
                unique_fragments,
                expected_fragments,
            }) => {
                self.state = SessionState::Scanning(scanning);
                serialize_json(&ScanProgressResponse {
                    ok: true,
                    handle: hex::encode(handle),
                    status: "incomplete",
                    unique_fragments,
                    expected_fragments,
                })
            }
            Ok(ReceiveStatus::Duplicate {
                unique_fragments,
                expected_fragments,
            }) => {
                self.state = SessionState::Scanning(scanning);
                serialize_json(&ScanProgressResponse {
                    ok: true,
                    handle: hex::encode(handle),
                    status: "duplicate",
                    unique_fragments,
                    expected_fragments,
                })
            }
            Ok(ReceiveStatus::Complete(Message::SigningRequest(signing_request))) => {
                if signing_request.network != NetworkId::Testnet {
                    return Err(StableError::WrongNetwork);
                }
                let request = match scanning.profile {
                    SigningProfile::Ordinary => PendingRequest::Ordinary(
                        validate_signing_request(
                            Policy::nu6_3(NetworkId::Testnet),
                            &signing_request,
                            scanning.authority.account(),
                        )
                        .map_err(|_| StableError::ValidationFailed)?,
                    ),
                    SigningProfile::MultipleRecipientV1 => PendingRequest::MultipleRecipient(
                        validate_multiple_recipient_signing_request(
                            MultipleRecipientPolicy::bounded_testnet(),
                            &signing_request,
                            scanning.authority.account(),
                        )
                        .map_err(|_| StableError::ValidationFailed)?,
                    ),
                    SigningProfile::MixedPoolV1 => PendingRequest::MixedPool(
                        validate_mixed_pool_signing_request(
                            MixedPoolPolicy::bounded_testnet(),
                            &signing_request,
                            scanning.authority.account(),
                        )
                        .map_err(|_| StableError::ValidationFailed)?,
                    ),
                    SigningProfile::IndependentTransactionBatchV1 => {
                        return Err(StableError::InvalidRequest);
                    }
                    SigningProfile::LinkedTexV1 => return Err(StableError::InvalidRequest),
                };
                self.state = SessionState::Reviewing(PendingSession {
                    handle,
                    opened_at: scanning.opened_at,
                    request,
                });
                self.review_for_handle(handle)
            }
            Ok(ReceiveStatus::Complete(Message::IndependentBatchRequest(request))) => {
                if scanning.profile != SigningProfile::IndependentTransactionBatchV1
                    || request.network != NetworkId::Testnet
                {
                    return Err(StableError::InvalidRequest);
                }
                let request = validate_independent_batch_request(
                    IndependentBatchPolicy::bounded_testnet(),
                    &request,
                    scanning.authority.account(),
                )
                .map(PendingRequest::IndependentBatch)
                .map_err(|_| StableError::ValidationFailed)?;
                self.state = SessionState::Reviewing(PendingSession {
                    handle,
                    opened_at: scanning.opened_at,
                    request,
                });
                self.review_for_handle(handle)
            }
            Ok(ReceiveStatus::Complete(Message::LinkedTexRequest(request))) => {
                if scanning.profile != SigningProfile::LinkedTexV1 {
                    return Err(StableError::InvalidRequest);
                }
                if request.network != NetworkId::Testnet {
                    return Err(StableError::WrongNetwork);
                }
                let ScanAuthority::LinkedTex { account, extension } = &scanning.authority else {
                    return Err(StableError::InvalidRequest);
                };
                let request = validate_linked_tex_request(
                    Policy::nu6_3(NetworkId::Testnet),
                    &request,
                    extension,
                    account,
                )
                .map(Box::new)
                .map(PendingRequest::LinkedTex)
                .map_err(|_| StableError::ValidationFailed)?;
                self.state = SessionState::Reviewing(PendingSession {
                    handle,
                    opened_at: scanning.opened_at,
                    request,
                });
                self.review_for_handle(handle)
            }
            Ok(ReceiveStatus::Complete(_)) => Err(StableError::InvalidRequest),
            Err(error) => Err(map_transport_error(error)),
        }
    }

    fn review(&mut self, handle_hex: &str, now: Instant) -> Result<Vec<u8>, StableError> {
        let handle = decode_handle(handle_hex)?;
        if self.is_expired(now) {
            self.state = SessionState::Idle;
            return Err(StableError::SessionExpired);
        }
        self.review_for_handle(handle)
    }

    fn cancel(&mut self, handle_hex: &str, now: Instant) -> Result<Vec<u8>, StableError> {
        let handle = decode_handle(handle_hex)?;
        self.cancel_handle(handle, now)?;
        serialize_json(&OkResponse { ok: true })
    }

    fn cancel_handle(
        &mut self,
        handle: [u8; HANDLE_BYTES],
        now: Instant,
    ) -> Result<(), StableError> {
        if self.is_expired(now) {
            self.state = SessionState::Idle;
            return Err(StableError::SessionExpired);
        }
        if self.active_handle() != Some(handle) {
            return Err(StableError::InvalidHandle);
        }
        self.state = SessionState::Idle;
        Ok(())
    }

    fn review_for_handle(&self, handle: [u8; HANDLE_BYTES]) -> Result<Vec<u8>, StableError> {
        let SessionState::Reviewing(pending) = &self.state else {
            return Err(StableError::InvalidHandle);
        };
        if pending.handle != handle {
            return Err(StableError::InvalidHandle);
        }
        match &pending.request {
            PendingRequest::Ordinary(request) => serialize_json(&ReviewResponse {
                ok: true,
                handle: hex::encode(pending.handle),
                review: request.review(),
                review_hash: hex::encode(request.review_hash().as_bytes()),
                request_digest: hex::encode(request.request_digest().as_bytes()),
                effect_hash: hex::encode(request.effect_hash()),
            }),
            PendingRequest::MultipleRecipient(request) => {
                serialize_json(&MultipleRecipientReviewResponse {
                    ok: true,
                    handle: hex::encode(pending.handle),
                    profile: "multiple_recipient_v1",
                    review: request.review(),
                    review_hash: hex::encode(request.review_hash().as_bytes()),
                    request_digest: hex::encode(request.request_digest().as_bytes()),
                    effect_hash: hex::encode(request.effect_hash()),
                })
            }
            PendingRequest::MixedPool(request) => serialize_json(&MixedPoolReviewResponse {
                ok: true,
                handle: hex::encode(pending.handle),
                profile: "mixed_pool_v1",
                review: request.review(),
                review_hash: hex::encode(request.review_hash().as_bytes()),
                request_digest: hex::encode(request.request_digest().as_bytes()),
                effect_hash: hex::encode(request.effect_hash()),
            }),
            PendingRequest::IndependentBatch(request) => {
                serialize_json(&IndependentBatchReviewResponse {
                    ok: true,
                    handle: hex::encode(pending.handle),
                    profile: "independent_transaction_batch_v1",
                    review: request.review(),
                    batch_digest: hex::encode(request.batch_digest().as_bytes()),
                    review_hash: hex::encode(request.review_hash()),
                })
            }
            PendingRequest::LinkedTex(request) => serialize_json(&LinkedTexReviewResponse {
                ok: true,
                handle: hex::encode(pending.handle),
                profile: "linked_tex_v1",
                review: request.review(),
                linked_digest: hex::encode(request.request().linked_digest.as_bytes()),
                review_hash: hex::encode(request.review_hash()),
            }),
        }
    }

    fn is_expired(&self, now: Instant) -> bool {
        match &self.state {
            SessionState::Idle => false,
            SessionState::Phrase(phrase) => {
                now.saturating_duration_since(phrase.opened_at) >= SESSION_TIMEOUT
            }
            SessionState::Address(address) => {
                now.saturating_duration_since(address.opened_at) >= SESSION_TIMEOUT
            }
            SessionState::Scanning(scanning) => {
                now.saturating_duration_since(scanning.opened_at) >= SESSION_TIMEOUT
            }
            SessionState::Reviewing(pending) => {
                now.saturating_duration_since(pending.opened_at) >= SESSION_TIMEOUT
            }
            SessionState::Authorizing(pending) => {
                now.saturating_duration_since(pending.opened_at) >= SESSION_TIMEOUT
            }
            SessionState::Signing(pending) => {
                now.saturating_duration_since(pending.opened_at) >= SESSION_TIMEOUT
            }
            SessionState::Responded(pending) => {
                now.saturating_duration_since(pending.opened_at) >= SESSION_TIMEOUT
            }
        }
    }

    fn clear_expired(&mut self, now: Instant) {
        if self.is_expired(now) {
            self.state = SessionState::Idle;
        }
    }

    fn active_handle(&self) -> Option<[u8; HANDLE_BYTES]> {
        match &self.state {
            SessionState::Idle => None,
            SessionState::Phrase(phrase) => Some(phrase.handle),
            SessionState::Address(address) => Some(address.handle),
            SessionState::Scanning(scanning) => Some(scanning.handle),
            SessionState::Reviewing(pending) => Some(pending.handle),
            SessionState::Authorizing(pending) => Some(pending.handle),
            SessionState::Signing(pending) => Some(pending.handle),
            SessionState::Responded(pending) => Some(pending.handle),
        }
    }
}

fn map_transport_error(error: haze_protocol::Error) -> StableError {
    use haze_protocol::Error;

    match error {
        Error::PcztTooLarge(_)
        | Error::EnvelopeTooLarge(_)
        | Error::UrFragmentTooLarge(_)
        | Error::FragmentDataLimit(_)
        | Error::FragmentCountLimit(_)
        | Error::SequenceNumberLimit(_)
        | Error::ClaimedMessageLength(_)
        | Error::UniqueFragmentLimit
        | Error::IngestAttemptLimit
        | Error::CumulativeByteLimit => StableError::TransportLimit,
        Error::SessionTimedOut => StableError::SessionExpired,
        _ => StableError::InvalidFragment,
    }
}

fn decode_hex(value: &str) -> Result<Vec<u8>, StableError> {
    if value.len() > MAX_INPUT_BYTES * 2 || !value.len().is_multiple_of(2) {
        return Err(StableError::InvalidHex);
    }
    hex::decode(value).map_err(|_| StableError::InvalidHex)
}

fn decode_handle(value: &str) -> Result<[u8; HANDLE_BYTES], StableError> {
    if value.len() != HANDLE_BYTES * 2 {
        return Err(StableError::InvalidHandle);
    }
    let bytes = hex::decode(value).map_err(|_| StableError::InvalidHandle)?;
    bytes.try_into().map_err(|_| StableError::InvalidHandle)
}

fn random_handle() -> Result<[u8; HANDLE_BYTES], StableError> {
    let mut handle = [0u8; HANDLE_BYTES];
    getrandom::fill(&mut handle).map_err(|_| StableError::InternalError)?;
    if handle == [0; HANDLE_BYTES] {
        getrandom::fill(&mut handle).map_err(|_| StableError::InternalError)?;
    }
    if handle == [0; HANDLE_BYTES] {
        return Err(StableError::InternalError);
    }
    Ok(handle)
}

fn serialize_json(value: &impl Serialize) -> Result<Vec<u8>, StableError> {
    let bytes = serde_json::to_vec(value).map_err(|_| StableError::InternalError)?;
    if bytes.len() > MAX_OUTPUT_BYTES {
        return Err(StableError::InternalError);
    }
    Ok(bytes)
}

fn error_json(error: StableError) -> Vec<u8> {
    serialize_json(&ErrorResponse {
        ok: false,
        error: error.code(),
    })
    .unwrap_or_else(|_| br#"{"ok":false,"error":"internal_error"}"#.to_vec())
}

fn dispatch_with_owner(owner: &mut SessionOwner, input: &[u8], now: Instant) -> Vec<u8> {
    if input.len() > MAX_INPUT_BYTES {
        return error_json(StableError::InputTooLarge);
    }
    let Ok(text) = std::str::from_utf8(input) else {
        return error_json(StableError::InvalidUtf8);
    };
    let Ok(command) = serde_json::from_str::<Command>(text) else {
        return error_json(StableError::InvalidJson);
    };
    owner.dispatch(&command, now).unwrap_or_else(error_json)
}

fn dispatch_bytes(input: &[u8], now: Instant) -> Vec<u8> {
    let owner = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
    let Ok(mut owner) = owner.lock() else {
        return error_json(StableError::InternalError);
    };
    dispatch_with_owner(&mut owner, input, now)
}

/// An owned response allocated by Rust. Release it exactly once with
/// [`haze_mobile_free`].
#[repr(C)]
pub struct HazeMobileBuffer {
    pub data: *mut u8,
    pub len: usize,
}

impl HazeMobileBuffer {
    const fn empty() -> Self {
        Self {
            data: ptr::null_mut(),
            len: 0,
        }
    }
}

fn into_buffer(bytes: Vec<u8>) -> HazeMobileBuffer {
    if bytes.is_empty() || bytes.len() > MAX_OUTPUT_BYTES {
        return HazeMobileBuffer::empty();
    }
    let mut boxed = bytes.into_boxed_slice();
    let buffer = HazeMobileBuffer {
        data: boxed.as_mut_ptr(),
        len: boxed.len(),
    };
    std::mem::forget(boxed);
    buffer
}

/// Dispatches one bounded UTF-8 JSON command through the shared owner.
///
/// # Safety
///
/// The caller must provide a readable `input` region of exactly `len` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn haze_mobile_call(input: *const u8, len: usize) -> HazeMobileBuffer {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if len > MAX_INPUT_BYTES {
            return error_json(StableError::InputTooLarge);
        }
        if input.is_null() {
            return error_json(StableError::InvalidInput);
        }
        // SAFETY: The C ABI contract requires a readable region of `len` bytes.
        let input = unsafe { std::slice::from_raw_parts(input, len) };
        dispatch_bytes(input, Instant::now())
    }));
    into_buffer(result.unwrap_or_else(|_| error_json(StableError::InternalError)))
}

/// Zeroizes and releases an owned JSON or direct-native response.
///
/// # Safety
///
/// `buffer` must be an allocation returned by this library that has not
/// previously been freed or modified.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn haze_mobile_free(buffer: HazeMobileBuffer) {
    let _ = catch_unwind(AssertUnwindSafe(|| {
        if buffer.data.is_null() || buffer.len == 0 || buffer.len > MAX_OUTPUT_BYTES {
            return;
        }
        let slice = ptr::slice_from_raw_parts_mut(buffer.data, buffer.len);
        // SAFETY: The buffer was allocated by `into_buffer` and ownership is
        // transferred back exactly once by the C ABI contract.
        let mut boxed = unsafe { Box::from_raw(slice) };
        boxed.as_mut().zeroize();
    }));
}

#[cfg(target_os = "android")]
mod android {
    use super::*;
    use jni::{
        JNIEnv,
        objects::{JByteArray, JObject},
        sys::{jbyteArray, jint},
    };

    pub(super) fn fixed_bytes<const N: usize>(
        env: &JNIEnv<'_>,
        array: &JByteArray<'_>,
    ) -> Result<Zeroizing<Vec<u8>>, HazeNativeStatus> {
        if env
            .get_array_length(array)
            .map_err(|_| HazeNativeStatus::InvalidInput)? as usize
            != N
        {
            return Err(HazeNativeStatus::InvalidInput);
        }
        env.convert_byte_array(array)
            .map(Zeroizing::new)
            .map_err(|_| HazeNativeStatus::InvalidInput)
    }

    pub(super) fn native_token(
        env: &JNIEnv<'_>,
        array: &JByteArray<'_>,
    ) -> Result<HazeNativeToken, HazeNativeStatus> {
        let bytes = fixed_bytes::<HANDLE_BYTES>(env, array)?;
        Ok(HazeNativeToken {
            bytes: bytes
                .as_slice()
                .try_into()
                .map_err(|_| HazeNativeStatus::InvalidInput)?,
        })
    }

    pub(super) fn native_packet(
        env: &JNIEnv<'_>,
        status: HazeNativeStatus,
        payload: &[u8],
    ) -> Result<jbyteArray, HazeNativeStatus> {
        let mut packet = Zeroizing::new(Vec::with_capacity(4 + payload.len()));
        packet.extend_from_slice(&(status as u32).to_be_bytes());
        packet.extend_from_slice(payload);
        env.byte_array_from_slice(&packet)
            .map(|array| array.into_raw())
            .map_err(|_| HazeNativeStatus::Internal)
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_beginNativeOperation<'local>(
        env: JNIEnv<'local>,
        _object: JObject<'local>,
        binding: JByteArray<'local>,
    ) -> jbyteArray {
        let result = catch_unwind(AssertUnwindSafe(|| {
            let bytes = fixed_bytes::<128>(&env, &binding)?;
            let chunk = |offset| {
                bytes[offset..offset + 32]
                    .try_into()
                    .map_err(|_| HazeNativeStatus::InvalidInput)
            };
            Ok::<_, HazeNativeStatus>(haze_native_begin(HazeNativeBinding {
                handle: HazeNativeToken { bytes: chunk(0)? },
                request_digest: chunk(32)?,
                review_hash: chunk(64)?,
                effect_hash: chunk(96)?,
            }))
        }));
        let result = match result {
            Ok(Ok(result)) => result,
            Ok(Err(status)) => HazeNativeLeaseResult {
                status,
                lease: HazeNativeToken { bytes: [0; 32] },
            },
            Err(_) => HazeNativeLeaseResult {
                status: HazeNativeStatus::Internal,
                lease: HazeNativeToken { bytes: [0; 32] },
            },
        };
        native_packet(&env, result.status, &result.lease.bytes).unwrap_or_else(|_| {
            if result.status == HazeNativeStatus::Ok {
                let _ = haze_native_abort(result.lease, 3);
            }
            ptr::null_mut()
        })
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_beginIndependentBatchOperation<
        'local,
    >(
        env: JNIEnv<'local>,
        _object: JObject<'local>,
        binding: JByteArray<'local>,
    ) -> jbyteArray {
        let result = catch_unwind(AssertUnwindSafe(|| {
            let bytes = fixed_bytes::<96>(&env, &binding)?;
            let chunk = |offset| {
                bytes[offset..offset + 32]
                    .try_into()
                    .map_err(|_| HazeNativeStatus::InvalidInput)
            };
            Ok::<_, HazeNativeStatus>(haze_native_begin_independent_batch(
                HazeNativeBatchBinding {
                    handle: HazeNativeToken { bytes: chunk(0)? },
                    batch_digest: chunk(32)?,
                    review_hash: chunk(64)?,
                },
            ))
        }));
        let result = match result {
            Ok(Ok(result)) => result,
            Ok(Err(status)) => HazeNativeLeaseResult::failure(status),
            Err(_) => HazeNativeLeaseResult::failure(HazeNativeStatus::Internal),
        };
        native_packet(&env, result.status, &result.lease.bytes).unwrap_or_else(|_| {
            if result.status == HazeNativeStatus::Ok {
                let _ = haze_native_abort(result.lease, 3);
            }
            ptr::null_mut()
        })
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_beginLinkedTexOperation<'local>(
        env: JNIEnv<'local>,
        _object: JObject<'local>,
        binding: JByteArray<'local>,
    ) -> jbyteArray {
        let result = catch_unwind(AssertUnwindSafe(|| {
            let bytes = fixed_bytes::<96>(&env, &binding)?;
            let chunk = |offset| {
                bytes[offset..offset + 32]
                    .try_into()
                    .map_err(|_| HazeNativeStatus::InvalidInput)
            };
            Ok::<_, HazeNativeStatus>(haze_native_begin_linked_tex(HazeNativeLinkedTexBinding {
                handle: HazeNativeToken { bytes: chunk(0)? },
                linked_digest: chunk(32)?,
                review_hash: chunk(64)?,
            }))
        }));
        let result = match result {
            Ok(Ok(result)) => result,
            Ok(Err(status)) => HazeNativeLeaseResult::failure(status),
            Err(_) => HazeNativeLeaseResult::failure(HazeNativeStatus::Internal),
        };
        native_packet(&env, result.status, &result.lease.bytes).unwrap_or_else(|_| {
            if result.status == HazeNativeStatus::Ok {
                let _ = haze_native_abort(result.lease, 3);
            }
            ptr::null_mut()
        })
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_nativeOperationStatus<'local>(
        env: JNIEnv<'local>,
        _object: JObject<'local>,
        lease: JByteArray<'local>,
    ) -> jint {
        catch_unwind(AssertUnwindSafe(|| {
            native_token(&env, &lease)
                .map(|lease| haze_native_status(lease))
                .unwrap_or_else(|status| status)
        }))
        .unwrap_or(HazeNativeStatus::Internal) as jint
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_abortNativeOperation<'local>(
        env: JNIEnv<'local>,
        _object: JObject<'local>,
        lease: JByteArray<'local>,
        reason: jint,
    ) -> jint {
        catch_unwind(AssertUnwindSafe(|| {
            native_token(&env, &lease)
                .map(|lease| haze_native_abort(lease, reason as u32))
                .unwrap_or_else(|status| status)
        }))
        .unwrap_or(HazeNativeStatus::Internal) as jint
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_finishNativeOperation<'local>(
        env: JNIEnv<'local>,
        _object: JObject<'local>,
        lease: JByteArray<'local>,
        authenticated: JByteArray<'local>,
    ) -> jbyteArray {
        let mut accepted_lease = None;
        let result = catch_unwind(AssertUnwindSafe(|| {
            let lease = native_token(&env, &lease)?;
            accepted_lease = Some(lease);
            let length = env
                .get_array_length(&authenticated)
                .map_err(|_| HazeNativeStatus::InvalidInput)? as usize;
            if length != haze_core::native_vault::PAYLOAD_BYTES {
                return Err(HazeNativeStatus::InvalidInput);
            }
            let bytes = Zeroizing::new(
                env.convert_byte_array(&authenticated)
                    .map_err(|_| HazeNativeStatus::InvalidInput)?,
            );
            native_api::finish_guarded(lease, bytes)
        }));
        if !matches!(result, Ok(Ok(_)))
            && let Some(lease) = accepted_lease
        {
            let _ = haze_native_abort(lease, 3);
        }
        match result {
            Ok(Ok(response)) => native_packet(&env, HazeNativeStatus::Ok, &response),
            Ok(Err(status)) => native_packet(&env, status, &[]),
            Err(_) => native_packet(&env, HazeNativeStatus::Internal, &[]),
        }
        .unwrap_or(ptr::null_mut())
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_renderNativeResponse<'local>(
        env: JNIEnv<'local>,
        _object: JObject<'local>,
        lease: JByteArray<'local>,
        response: JByteArray<'local>,
    ) -> jbyteArray {
        let mut completed_lease = None;
        let result = catch_unwind(AssertUnwindSafe(|| {
            let lease = native_token(&env, &lease)?;
            let length = env
                .get_array_length(&response)
                .map_err(|_| HazeNativeStatus::InvalidInput)? as usize;
            if length == 0 || length > native_api::MAX_RESPONSE_DISPLAY_INPUT {
                return Err(HazeNativeStatus::ResponseLimit);
            }
            let bytes = Zeroizing::new(
                env.convert_byte_array(&response)
                    .map_err(|_| HazeNativeStatus::InvalidInput)?,
            );
            let display = native_api::render_response_guarded(lease, bytes)?;
            completed_lease = Some(lease);
            Ok(display)
        }));
        let packet = match result {
            Ok(Ok(display)) => native_packet(&env, HazeNativeStatus::Ok, &display),
            Ok(Err(status)) => native_packet(&env, status, &[]),
            Err(_) => native_packet(&env, HazeNativeStatus::Internal, &[]),
        };
        packet.unwrap_or_else(|_| {
            // Only successful rendering consumed presentation. Pre-admission
            // errors must never abort another Ready/Rendered response owner.
            if let Some(lease) = completed_lease {
                let _ = haze_native_abort(lease, 3);
            }
            ptr::null_mut()
        })
    }

    #[unsafe(no_mangle)]
    pub extern "system" fn Java_com_chainapsis_seal_NativeBridge_call<'local>(
        env: JNIEnv<'local>,
        _object: JObject<'local>,
        payload: JByteArray<'local>,
    ) -> jbyteArray {
        let result = catch_unwind(AssertUnwindSafe(|| {
            let length = env
                .get_array_length(&payload)
                .map_err(|_| StableError::InvalidInput)? as usize;
            let response = Zeroizing::new(if length > MAX_INPUT_BYTES {
                error_json(StableError::InputTooLarge)
            } else {
                let bytes = Zeroizing::new(
                    env.convert_byte_array(&payload)
                        .map_err(|_| StableError::InvalidInput)?,
                );
                dispatch_bytes(&bytes, Instant::now())
            });
            env.byte_array_from_slice(&response)
                .map(|array| array.into_raw())
                .map_err(|_| StableError::InternalError)
        }));
        match result {
            Ok(Ok(array)) => array,
            Ok(Err(_)) | Err(_) => {
                let response = Zeroizing::new(error_json(StableError::InternalError));
                env.byte_array_from_slice(&response)
                    .map(|array| array.into_raw())
                    .unwrap_or(ptr::null_mut())
            }
        }
    }
}

#[cfg(test)]
fn read_linked_tex_fixture(name: &str, max_bytes: usize) -> Vec<u8> {
    assert!(matches!(
        name,
        "request.cbor" | "tex-account-extension.cbor" | "review.json" | "response.cbor"
    ));
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("test-fixtures/linked-tex-native-vault")
        .join(name);
    let metadata = std::fs::symlink_metadata(&path).expect("linked-TEX fixture metadata");
    assert!(
        metadata.is_file(),
        "linked-TEX fixture must be a regular file"
    );
    assert!(
        metadata.len() <= max_bytes as u64,
        "linked-TEX fixture bound"
    );
    let bytes = std::fs::read(path).expect("linked-TEX fixture bytes");
    assert!(bytes.len() <= max_bytes, "linked-TEX fixture read bound");
    bytes
}

#[cfg(test)]
mod tests {
    use super::*;
    use haze_protocol::{
        AccountCommitment, AccountExport, MAX_FRAGMENT_DATA_BYTES, MAX_INGEST_ATTEMPTS,
        MAX_PCZT_BYTES, Message, RequestId, SigningRequest, UrFragmentEncoder, encode_ur_fragments,
    };
    use serde_json::{Value, json};
    use std::{
        sync::{Arc, Barrier},
        thread,
    };

    const ACCOUNT: &[u8] = include_bytes!("../../../fixtures/ordinary-send/account-export.cbor");
    const REQUEST: &[u8] = include_bytes!("../../../fixtures/ordinary-send/request.cbor");
    const RESPONSE: &[u8] = include_bytes!("../../../fixtures/ordinary-send/response.cbor");
    const WRONG_ACCOUNT_REQUEST: &[u8] =
        include_bytes!("../../../fixtures/ordinary-send/negative/wrong-account-request.cbor");
    const WRONG_NETWORK_REQUEST: &[u8] =
        include_bytes!("../../../fixtures/ordinary-send/negative/wrong-network-request.cbor");
    const TAMPERED_REQUEST: &[u8] = include_bytes!(
        "../../../fixtures/ordinary-send/negative/incorrect-note-commitment-request.cbor"
    );
    const OVERSIZED_LINKED_TEX_SIGNATURE_COUNT_UR: &str = "ur:bytes/hkadbzloadayhdcxbybybybybybybybybybybybybybybybybybybybybybybybybybybybybybybybybybybybyhdcxcpcpcpcpcpcpcpcpcpcpcpcpcpcpcpcpcpcpcpcpcpcpcpcpcpcpcpcpcpcpcpcphdcxeoeoeoeoeoeoeoeoeoeoeoeoeoeoeoeoeoeoeoeoeoeoeoeoeoeoeoeoeoeoeoeohdcxfyfyfyfyfyfyfyfyfyfyfyfyfyfyfyfyfyfyfyfyfyfyfyfyfyfyfyfyfyfyfyfylphdcxgogogogogogogogogogogogogogogogogogogogogogogogogogogogogogogogohdcxiyiyiyiyiyiyiyiyiyiyiyiyiyiyiyiyiyiyiyiyiyiyiyiyiyiyiyiyiyiyiyiyhdcxktktktktktktktktktktktktktktktktktktktktktktktktktktktktktktktkthdcxlolololololololololololololololololololololololololololololololomegwlsgwft";

    fn call(owner: &mut SessionOwner, value: Value, now: Instant) -> Value {
        serde_json::from_slice(&dispatch_with_owner(
            owner,
            &serde_json::to_vec(&value).unwrap(),
            now,
        ))
        .unwrap()
    }

    fn open(owner: &mut SessionOwner, now: Instant) -> Value {
        call(
            owner,
            json!({
                "op": "open",
                "account": hex::encode(ACCOUNT),
                "request": hex::encode(REQUEST),
            }),
            now,
        )
    }

    fn scan_begin(owner: &mut SessionOwner, now: Instant) -> Value {
        call(
            owner,
            json!({
                "op": "scanbegin",
                "account": hex::encode(ACCOUNT),
            }),
            now,
        )
    }

    fn request_fragments() -> Vec<String> {
        encode_ur_fragments(&Message::decode(REQUEST).unwrap()).unwrap()
    }

    fn scan_frame(owner: &mut SessionOwner, handle: &Value, fragment: &str, now: Instant) -> Value {
        call(
            owner,
            json!({
                "op": "scanframe",
                "handle": handle,
                "fragment": fragment,
            }),
            now,
        )
    }

    fn scan_message(owner: &mut SessionOwner, message: Message, now: Instant) -> (Value, Value) {
        let begun = scan_begin(owner, now);
        let mut result = Value::Null;
        for (index, fragment) in encode_ur_fragments(&message).unwrap().iter().enumerate() {
            result = scan_frame(
                owner,
                &begun["handle"],
                fragment,
                now + Duration::from_millis(index as u64 + 1),
            );
        }
        (begun, result)
    }

    fn linked_tex_authority() -> (AccountContext, TexAccountExtension) {
        let account = Message::decode(include_bytes!(
            "../../../fixtures/native-vault-advanced-account/account-export-advanced.cbor"
        ))
        .unwrap();
        let Message::AccountExport(account) = account else {
            panic!("expected native-vault account export")
        };
        let extension = Message::decode(&read_linked_tex_fixture(
            "tex-account-extension.cbor",
            haze_protocol::MAX_ENVELOPE_BYTES,
        ))
        .unwrap();
        let Message::TexAccountExtension(extension) = extension else {
            panic!("expected TEX account extension")
        };
        assert_eq!(
            extension.ordinary_account_commitment,
            account.account_commitment
        );
        let context = AccountContext::from_ufvk(
            account.network,
            &account.canonical_ufvk,
            account.account_commitment,
        )
        .unwrap();
        (context, extension)
    }

    fn scan_linked_message(
        owner: &mut SessionOwner,
        message: Message,
        now: Instant,
    ) -> (String, Value) {
        let (account, extension) = linked_tex_authority();
        let handle = owner
            .scan_begin_linked_tex(account, extension, now)
            .unwrap();
        let handle = hex::encode(handle);
        let mut result = Value::Null;
        for (index, fragment) in encode_ur_fragments(&message).unwrap().iter().enumerate() {
            result = serde_json::from_slice(
                &owner
                    .scan_frame(
                        &handle,
                        fragment,
                        now + Duration::from_millis(index as u64 + 1),
                    )
                    .unwrap_or_else(error_json),
            )
            .unwrap();
        }
        (handle, result)
    }

    #[test]
    fn frozen_request_opens_and_reviews_without_signing() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let opened = open(&mut owner, now);
        assert_eq!(opened["ok"], true);
        assert_eq!(opened["review"]["network"], "testnet");
        assert_eq!(opened["review"]["pool"], "ironwood");
        assert_eq!(opened["review"]["external"]["amount_zat"], 200_000);
        assert_eq!(opened["review"]["change"]["amount_zat"], 790_000);
        assert_eq!(opened["review"]["fee_zat"], 10_000);
        assert_eq!(opened["handle"].as_str().unwrap().len(), HANDLE_BYTES * 2);
        assert_eq!(opened["reviewHash"].as_str().unwrap().len(), 64);
        assert_eq!(opened["requestDigest"].as_str().unwrap().len(), 64);
        assert_eq!(opened["effectHash"].as_str().unwrap().len(), 64);

        let reviewed = call(
            &mut owner,
            json!({"op": "review", "handle": opened["handle"]}),
            now + Duration::from_secs(1),
        );
        assert_eq!(reviewed, opened);
    }

    #[test]
    fn linked_tex_scan_reviews_only_the_dedicated_complete_pair() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let request = Message::decode(&read_linked_tex_fixture(
            "request.cbor",
            haze_protocol::MAX_ENVELOPE_BYTES,
        ))
        .unwrap();
        let Message::LinkedTexRequest(expected_request) = &request else {
            panic!("expected linked-TEX request")
        };
        let expected_linked_digest = *expected_request.linked_digest.as_bytes();
        let (handle, review) = scan_linked_message(&mut owner, request, now);
        let expected_review: Value =
            serde_json::from_slice(&read_linked_tex_fixture("review.json", MAX_OUTPUT_BYTES))
                .unwrap();

        assert_eq!(review["ok"], true);
        assert_eq!(review["handle"], handle);
        assert_eq!(review["profile"], "linked_tex_v1");
        assert_eq!(review["review"], expected_review);
        assert_eq!(review["linkedDigest"], hex::encode(expected_linked_digest));
        assert_eq!(review["reviewHash"].as_str().unwrap().len(), 64);
        assert_eq!(review.as_object().unwrap().len(), 6);
    }

    #[test]
    fn linked_tex_and_existing_scan_profiles_reject_crossovers() {
        let now = Instant::now();
        let linked_bytes =
            read_linked_tex_fixture("request.cbor", haze_protocol::MAX_ENVELOPE_BYTES);
        for profile in [
            SigningProfile::Ordinary,
            SigningProfile::MultipleRecipientV1,
            SigningProfile::MixedPoolV1,
            SigningProfile::IndependentTransactionBatchV1,
        ] {
            let linked = Message::decode(&linked_bytes).unwrap();
            let (account, _) = linked_tex_authority();
            let mut owner = SessionOwner::default();
            let handle = owner.scan_begin_account(account, profile, now).unwrap();
            let mut fragments = encode_ur_fragments(&linked).unwrap().into_iter();
            let last = fragments.next_back().unwrap();
            for fragment in fragments {
                assert!(
                    owner
                        .scan_frame(&hex::encode(handle), &fragment, now)
                        .is_ok()
                );
            }
            let result = owner.scan_frame(&hex::encode(handle), &last, now);
            assert!(matches!(result, Err(StableError::InvalidRequest)));
            assert!(matches!(owner.state, SessionState::Idle));
        }

        for message in [
            Message::decode(REQUEST).unwrap(),
            Message::decode(include_bytes!(
                "../test-fixtures/independent-batch-native-vault/request.cbor"
            ))
            .unwrap(),
        ] {
            let mut linked_owner = SessionOwner::default();
            let (_, rejected) = scan_linked_message(&mut linked_owner, message, now);
            assert_eq!(rejected, json!({"ok": false, "error": "invalid_request"}));
            assert!(matches!(linked_owner.state, SessionState::Idle));
        }
    }

    #[test]
    fn frozen_request_scans_reordered_into_the_existing_review_contract() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let begun = scan_begin(&mut owner, now);
        assert_eq!(begun["ok"], true);
        assert_eq!(begun["status"], "scanning");
        assert_eq!(begun["handle"].as_str().unwrap().len(), HANDLE_BYTES * 2);

        let mut fragments = request_fragments();
        fragments.reverse();
        let mut scanned = Value::Null;
        for (index, fragment) in fragments.iter().enumerate() {
            scanned = scan_frame(
                &mut owner,
                &begun["handle"],
                fragment,
                now + Duration::from_millis(index as u64 + 1),
            );
        }
        assert_eq!(scanned["ok"], true);
        assert_eq!(scanned["handle"], begun["handle"]);
        assert_eq!(scanned["review"]["external"]["amount_zat"], 200_000);

        let mut direct_owner = SessionOwner::default();
        let direct = open(&mut direct_owner, now);
        for field in ["review", "reviewHash", "requestDigest", "effectHash"] {
            assert_eq!(scanned[field], direct[field], "field {field}");
        }
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "review", "handle": begun["handle"]}),
                now + Duration::from_secs(1),
            ),
            scanned
        );
    }

    #[test]
    fn duplicate_frames_report_bounded_progress_without_advancing_unique_count() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let begun = scan_begin(&mut owner, now);
        let fragments = request_fragments();
        assert!(fragments.len() > 1);
        let first = scan_frame(&mut owner, &begun["handle"], &fragments[0], now);
        assert_eq!(first["status"], "incomplete");
        assert_eq!(first["uniqueFragments"], 1);
        let duplicate = scan_frame(
            &mut owner,
            &begun["handle"],
            &fragments[0],
            now + Duration::from_millis(1),
        );
        assert_eq!(duplicate["status"], "duplicate");
        assert_eq!(duplicate["uniqueFragments"], 1);
        assert_eq!(duplicate["expectedFragments"], first["expectedFragments"]);
    }

    #[test]
    fn scan_and_review_share_one_owner_and_stale_handles_cannot_mutate_it() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let first = scan_begin(&mut owner, now);
        assert_eq!(
            scan_begin(&mut owner, now),
            json!({"ok": false, "error": "session_pending"})
        );
        assert_eq!(
            open(&mut owner, now),
            json!({"ok": false, "error": "session_pending"})
        );
        let wrong = Value::String("00".repeat(HANDLE_BYTES));
        assert_eq!(
            scan_frame(&mut owner, &wrong, &request_fragments()[0], now),
            json!({"ok": false, "error": "invalid_handle"})
        );
        assert_eq!(
            call(&mut owner, json!({"op": "cancel", "handle": wrong}), now,),
            json!({"ok": false, "error": "invalid_handle"})
        );
        assert_eq!(
            scan_frame(&mut owner, &first["handle"], &request_fragments()[0], now)["status"],
            "incomplete"
        );

        let old_handle = first["handle"].clone();
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "cancel", "handle": old_handle}),
                now,
            ),
            json!({"ok": true})
        );
        let (second, reviewed) = scan_message(
            &mut owner,
            Message::decode(REQUEST).unwrap(),
            now + Duration::from_secs(1),
        );
        assert_eq!(reviewed["ok"], true);
        assert_eq!(
            scan_frame(
                &mut owner,
                &first["handle"],
                &request_fragments()[0],
                now + Duration::from_secs(2),
            ),
            json!({"ok": false, "error": "invalid_handle"})
        );
        assert_eq!(
            scan_frame(
                &mut owner,
                &second["handle"],
                &request_fragments()[0],
                now + Duration::from_secs(2),
            ),
            json!({"ok": false, "error": "invalid_handle"})
        );
        let still_reviewable = call(
            &mut owner,
            json!({"op": "review", "handle": second["handle"]}),
            now + Duration::from_secs(2),
        );
        assert_eq!(still_reviewable, reviewed);
    }

    #[test]
    fn scan_deadline_starts_at_begin_and_is_not_extended_by_frames_or_completion() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let begun = scan_begin(&mut owner, now);
        let fragments = request_fragments();
        assert_eq!(
            scan_frame(
                &mut owner,
                &begun["handle"],
                &fragments[0],
                now + SESSION_TIMEOUT - Duration::from_millis(1),
            )["status"],
            "incomplete"
        );
        assert_eq!(
            scan_frame(
                &mut owner,
                &begun["handle"],
                &fragments[1],
                now + SESSION_TIMEOUT,
            ),
            json!({"ok": false, "error": "session_expired"})
        );
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "review", "handle": begun["handle"]}),
                now + SESSION_TIMEOUT,
            ),
            json!({"ok": false, "error": "invalid_handle"})
        );

        let (second, reviewed) = scan_message(
            &mut owner,
            Message::decode(REQUEST).unwrap(),
            now + Duration::from_secs(1),
        );
        assert_eq!(reviewed["ok"], true);
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "review", "handle": second["handle"]}),
                now + Duration::from_secs(1) + SESSION_TIMEOUT,
            ),
            json!({"ok": false, "error": "session_expired"})
        );
    }

    #[test]
    fn malformed_wrong_type_and_validation_failures_clear_the_scan() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let begun = scan_begin(&mut owner, now);
        assert_eq!(
            scan_frame(&mut owner, &begun["handle"], "not-a-ur", now),
            json!({"ok": false, "error": "invalid_fragment"})
        );
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "review", "handle": begun["handle"]}),
                now,
            ),
            json!({"ok": false, "error": "invalid_handle"})
        );

        for bytes in [ACCOUNT, RESPONSE] {
            let (begun, rejected) = scan_message(&mut owner, Message::decode(bytes).unwrap(), now);
            assert_eq!(rejected, json!({"ok": false, "error": "invalid_request"}));
            assert_eq!(
                call(
                    &mut owner,
                    json!({"op": "review", "handle": begun["handle"]}),
                    now,
                ),
                json!({"ok": false, "error": "invalid_handle"})
            );
        }

        for (bytes, expected_error) in [
            (WRONG_NETWORK_REQUEST, "wrong_network"),
            (WRONG_ACCOUNT_REQUEST, "validation_failed"),
            (TAMPERED_REQUEST, "validation_failed"),
        ] {
            let (begun, rejected) = scan_message(&mut owner, Message::decode(bytes).unwrap(), now);
            assert_eq!(rejected, json!({"ok": false, "error": expected_error}));
            assert_eq!(
                call(
                    &mut owner,
                    json!({"op": "review", "handle": begun["handle"]}),
                    now,
                ),
                json!({"ok": false, "error": "invalid_handle"})
            );
        }
    }

    #[test]
    fn ordinary_scan_rejects_oversized_linked_tex_signature_count() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let begun = scan_begin(&mut owner, now);

        assert_eq!(
            scan_frame(
                &mut owner,
                &begun["handle"],
                OVERSIZED_LINKED_TEX_SIGNATURE_COUNT_UR,
                now + Duration::from_millis(1),
            ),
            json!({"ok": false, "error": "invalid_fragment"})
        );
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "review", "handle": begun["handle"]}),
                now + Duration::from_millis(2),
            ),
            json!({"ok": false, "error": "invalid_handle"})
        );
    }

    #[test]
    fn transport_limits_clear_the_scan_and_bound_duplicate_ingest() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let begun = scan_begin(&mut owner, now);
        let oversized = "x".repeat(haze_protocol::MAX_UR_FRAGMENT_BYTES + 1);
        assert_eq!(
            scan_frame(&mut owner, &begun["handle"], &oversized, now),
            json!({"ok": false, "error": "transport_limit"})
        );

        let cumulative_message = Message::SigningRequest(
            SigningRequest::new(
                RequestId::new([7; 32]),
                NetworkId::Testnet,
                AccountCommitment::new([8; 32]),
                vec![9; MAX_PCZT_BYTES],
            )
            .unwrap(),
        );
        let cumulative_fragment =
            UrFragmentEncoder::new(&cumulative_message, MAX_FRAGMENT_DATA_BYTES)
                .unwrap()
                .next_fragment()
                .unwrap();
        let begun = scan_begin(&mut owner, now);
        let mut accepted = 0;
        loop {
            let result = scan_frame(&mut owner, &begun["handle"], &cumulative_fragment, now);
            if result["ok"] == true {
                accepted += 1;
                continue;
            }
            assert_eq!(result, json!({"ok": false, "error": "transport_limit"}));
            break;
        }
        assert!(accepted < MAX_INGEST_ATTEMPTS);

        let attempt_message = Message::SigningRequest(
            SigningRequest::new(
                RequestId::new([10; 32]),
                NetworkId::Testnet,
                AccountCommitment::new([11; 32]),
                vec![12; 3000],
            )
            .unwrap(),
        );
        let attempt_fragment = UrFragmentEncoder::new(&attempt_message, 32)
            .unwrap()
            .next_fragment()
            .unwrap();
        assert!(attempt_fragment.len() * MAX_INGEST_ATTEMPTS < 512 * 1024);
        let begun = scan_begin(&mut owner, now);
        for attempt in 0..MAX_INGEST_ATTEMPTS {
            let progress = scan_frame(&mut owner, &begun["handle"], &attempt_fragment, now);
            assert_eq!(progress["ok"], true, "attempt {attempt}: {progress}");
        }
        assert_eq!(
            scan_frame(&mut owner, &begun["handle"], &attempt_fragment, now),
            json!({"ok": false, "error": "transport_limit"})
        );
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "cancel", "handle": begun["handle"]}),
                now,
            ),
            json!({"ok": false, "error": "invalid_handle"})
        );
    }

    #[test]
    fn malformed_oversized_and_unknown_operations_fail_closed() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let malformed: Value =
            serde_json::from_slice(&dispatch_with_owner(&mut owner, br#"{"op":"open""#, now))
                .unwrap();
        assert_eq!(malformed, json!({"ok": false, "error": "invalid_json"}));

        let oversized = vec![b'x'; MAX_INPUT_BYTES + 1];
        let oversized: Value =
            serde_json::from_slice(&dispatch_with_owner(&mut owner, &oversized, now)).unwrap();
        assert_eq!(oversized, json!({"ok": false, "error": "input_too_large"}));

        let invalid_utf8: Value =
            serde_json::from_slice(&dispatch_with_owner(&mut owner, &[0xff], now)).unwrap();
        assert_eq!(invalid_utf8, json!({"ok": false, "error": "invalid_utf8"}));
        assert_eq!(
            call(
                &mut owner,
                json!({
                    "op": "open",
                    "account": "00",
                    "request": hex::encode(REQUEST),
                }),
                now,
            ),
            json!({"ok": false, "error": "invalid_account"})
        );
        assert_eq!(
            call(
                &mut owner,
                json!({
                    "op": "open",
                    "account": hex::encode(ACCOUNT),
                    "request": "00",
                }),
                now,
            ),
            json!({"ok": false, "error": "invalid_request"})
        );

        for op in ["sign", "authorize", "seed", "recover"] {
            let rejected = call(&mut owner, json!({"op": op}), now);
            assert_eq!(rejected, json!({"ok": false, "error": "invalid_json"}));
        }

        for command in [
            json!({
                "op": "open",
                "account": hex::encode(ACCOUNT),
                "request": hex::encode(REQUEST),
                "unexpected": true,
            }),
            json!({
                "op": "review",
                "handle": "00".repeat(HANDLE_BYTES),
                "unexpected": true,
            }),
            json!({
                "op": "cancel",
                "handle": "00".repeat(HANDLE_BYTES),
                "unexpected": true,
            }),
            json!({
                "op": "scanbegin",
                "account": hex::encode(ACCOUNT),
                "unexpected": true,
            }),
            json!({
                "op": "scanframe",
                "handle": "00".repeat(HANDLE_BYTES),
                "fragment": "ur:bytes/example",
                "unexpected": true,
            }),
            json!({"op": "reset", "unexpected": true}),
        ] {
            assert_eq!(
                call(&mut owner, command, now),
                json!({"ok": false, "error": "invalid_json"})
            );
        }

        let duplicate_tag: Value = serde_json::from_slice(&dispatch_with_owner(
            &mut owner,
            br#"{"op":"reset","op":"reset"}"#,
            now,
        ))
        .unwrap();
        assert_eq!(duplicate_tag, json!({"ok": false, "error": "invalid_json"}));

        for duplicate_field in [
            format!(
                r#"{{"op":"scanbegin","account":"{}","account":"{}"}}"#,
                hex::encode(ACCOUNT),
                hex::encode(ACCOUNT)
            ),
            format!(
                r#"{{"op":"scanframe","handle":"{}","fragment":"x","fragment":"x"}}"#,
                "00".repeat(HANDLE_BYTES)
            ),
        ] {
            let rejected: Value = serde_json::from_slice(&dispatch_with_owner(
                &mut owner,
                duplicate_field.as_bytes(),
                now,
            ))
            .unwrap();
            assert_eq!(rejected, json!({"ok": false, "error": "invalid_json"}));
        }
    }

    #[test]
    fn duplicate_cancel_reset_and_wrong_handles_are_isolated() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let first = open(&mut owner, now);
        let handle = first["handle"].clone();
        assert_eq!(
            open(&mut owner, now + Duration::from_secs(1)),
            json!({"ok": false, "error": "session_pending"})
        );
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "review", "handle": "00".repeat(HANDLE_BYTES)}),
                now + Duration::from_secs(1),
            ),
            json!({"ok": false, "error": "invalid_handle"})
        );
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "cancel", "handle": handle}),
                now + Duration::from_secs(2),
            ),
            json!({"ok": true})
        );
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "review", "handle": first["handle"]}),
                now + Duration::from_secs(3),
            ),
            json!({"ok": false, "error": "invalid_handle"})
        );

        let second = open(&mut owner, now + Duration::from_secs(4));
        assert_eq!(second["ok"], true);
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "reset"}),
                now + Duration::from_secs(5)
            ),
            json!({"ok": true})
        );
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "review", "handle": second["handle"]}),
                now + Duration::from_secs(6),
            ),
            json!({"ok": false, "error": "invalid_handle"})
        );
    }

    #[test]
    fn expiry_invalidates_handle_and_allows_a_fresh_open() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let first = open(&mut owner, now);
        assert_eq!(
            call(
                &mut owner,
                json!({"op": "review", "handle": first["handle"]}),
                now + SESSION_TIMEOUT,
            ),
            json!({"ok": false, "error": "session_expired"})
        );
        let replacement = open(&mut owner, now + SESSION_TIMEOUT + Duration::from_secs(1));
        assert_eq!(replacement["ok"], true);
        assert_ne!(replacement["handle"], first["handle"]);
    }

    #[test]
    fn concurrent_open_race_accepts_exactly_one_request() {
        let owner = Arc::new(Mutex::new(SessionOwner::default()));
        let barrier = Arc::new(Barrier::new(3));
        let payload = serde_json::to_vec(&json!({
            "op": "open",
            "account": hex::encode(ACCOUNT),
            "request": hex::encode(REQUEST),
        }))
        .unwrap();
        let now = Instant::now();
        let workers = (0..2)
            .map(|_| {
                let owner = Arc::clone(&owner);
                let barrier = Arc::clone(&barrier);
                let payload = payload.clone();
                thread::spawn(move || {
                    barrier.wait();
                    let mut owner = owner.lock().unwrap();
                    serde_json::from_slice::<Value>(&dispatch_with_owner(&mut owner, &payload, now))
                        .unwrap()
                })
            })
            .collect::<Vec<_>>();
        barrier.wait();
        let results = workers
            .into_iter()
            .map(|worker| worker.join().unwrap())
            .collect::<Vec<_>>();
        assert_eq!(
            results.iter().filter(|value| value["ok"] == true).count(),
            1
        );
        assert_eq!(
            results
                .iter()
                .filter(|value| value["error"] == "session_pending")
                .count(),
            1
        );
    }

    #[test]
    fn mainnet_account_and_request_are_rejected_before_validation() {
        let Message::AccountExport(account) = Message::decode(ACCOUNT).unwrap() else {
            panic!("wrong account fixture kind")
        };
        let Message::SigningRequest(request) = Message::decode(REQUEST).unwrap() else {
            panic!("wrong request fixture kind")
        };
        let mainnet_account = AccountExport::new(
            NetworkId::Mainnet,
            account.account_index,
            account.seed_fingerprint,
            account.canonical_ufvk,
            account.capabilities,
        )
        .unwrap();
        let mainnet_request = SigningRequest::new(
            RequestId::new(*request.request_id.as_bytes()),
            NetworkId::Mainnet,
            mainnet_account.account_commitment,
            request.pczt().to_vec(),
        )
        .unwrap();
        let account_wire = Message::AccountExport(mainnet_account).encode().unwrap();
        let request_wire = Message::SigningRequest(mainnet_request).encode().unwrap();
        let mut owner = SessionOwner::default();
        let rejected = call(
            &mut owner,
            json!({
                "op": "open",
                "account": hex::encode(account_wire),
                "request": hex::encode(request_wire),
            }),
            Instant::now(),
        );
        assert_eq!(rejected, json!({"ok": false, "error": "wrong_network"}));
    }

    #[test]
    fn c_abi_returns_owned_bounded_json_and_free_accepts_it() {
        static ABI_TEST: Mutex<()> = Mutex::new(());
        let _guard = ABI_TEST.lock().unwrap();
        let reset = br#"{"op":"reset"}"#;
        // SAFETY: Test inputs remain readable for the duration of each call,
        // and every returned allocation is copied then freed exactly once.
        unsafe {
            let reset_buffer = haze_mobile_call(reset.as_ptr(), reset.len());
            assert!(!reset_buffer.data.is_null());
            assert!(reset_buffer.len <= MAX_OUTPUT_BYTES);
            let reset_json =
                std::slice::from_raw_parts(reset_buffer.data, reset_buffer.len).to_vec();
            assert_eq!(
                serde_json::from_slice::<Value>(&reset_json).unwrap(),
                json!({"ok": true})
            );
            haze_mobile_free(reset_buffer);

            let invalid = haze_mobile_call(ptr::null(), 0);
            let invalid_json = std::slice::from_raw_parts(invalid.data, invalid.len).to_vec();
            assert_eq!(
                serde_json::from_slice::<Value>(&invalid_json).unwrap(),
                json!({"ok": false, "error": "invalid_input"})
            );
            haze_mobile_free(invalid);

            let oversized = haze_mobile_call(reset.as_ptr(), MAX_INPUT_BYTES + 1);
            let oversized_json = std::slice::from_raw_parts(oversized.data, oversized.len).to_vec();
            assert_eq!(
                serde_json::from_slice::<Value>(&oversized_json).unwrap(),
                json!({"ok": false, "error": "input_too_large"})
            );
            haze_mobile_free(oversized);
        }
    }

    #[test]
    fn public_header_keeps_json_and_fixed_native_operations_separate() {
        let header = include_str!("../include/haze_mobile.h");
        for symbol in [
            "haze_mobile_call",
            "haze_mobile_free",
            "haze_native_begin",
            "HazeNativeLinkedTexBinding",
            "haze_native_begin_linked_tex",
            "haze_native_status",
            "haze_native_abort",
            "haze_native_finish",
            "haze_vault_export_tex_extension",
            "haze_vault_begin_linked_tex_review_scan",
        ] {
            assert!(header.contains(symbol));
        }
        for forbidden in [
            "haze_mobile_sign",
            "haze_mobile_authorize",
            "haze_native_authorize",
            "haze_mobile_recover",
            "haze_mobile_seed",
        ] {
            assert!(!header.to_ascii_lowercase().contains(forbidden));
        }
    }
}
