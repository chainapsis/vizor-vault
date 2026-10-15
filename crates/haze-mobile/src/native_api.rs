//! Fixed-layout native-only access to the same process-wide request owner.

use super::*;
use haze_core::SignatureLocation;
use haze_core::native_operation::{
    BeginError, IndependentBatchReviewBinding, LinkedTexReviewBinding,
    NativeIndependentBatchOperation, NativeLinkedTexOperation, NativeOperation, ReviewBinding,
};
use sha2::{Digest, Sha256};

const AUTHENTICATED_BYTES: usize = haze_core::native_vault::PAYLOAD_BYTES;
pub(super) const MAX_RESPONSE_DISPLAY_INPUT: usize = 1536;

pub(super) struct AuthorizingSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) opened_at: Instant,
    operation: NativeSigningOperation,
    binding: Zeroizing<NativeDisplayBinding>,
    authority: ResponseAuthority,
}

pub(super) struct SigningSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) opened_at: Instant,
    lease: Zeroizing<[u8; HANDLE_BYTES]>,
    binding: Zeroizing<NativeDisplayBinding>,
    authority: ResponseAuthority,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum RenderStage {
    Ready,
    Rendering,
    Rendered,
}

pub(super) struct RespondedSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) opened_at: Instant,
    lease: Zeroizing<[u8; HANDLE_BYTES]>,
    binding: Zeroizing<NativeDisplayBinding>,
    authority: ResponseAuthority,
    response_sha256: Zeroizing<[u8; 32]>,
    render_stage: RenderStage,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(super) struct ResponseAuthority {
    pub(super) profile: SigningProfile,
    pub(super) action_count: u32,
    pub(super) required_signatures: Vec<SignatureLocation>,
}

enum NativeSigningOperation {
    Ordinary(NativeOperation),
    IndependentBatch(NativeIndependentBatchOperation),
    LinkedTex(Box<NativeLinkedTexOperation>),
}

impl NativeSigningOperation {
    fn lease_bytes(&self) -> &[u8; HANDLE_BYTES] {
        match self {
            Self::Ordinary(operation) => operation.lease_bytes(),
            Self::IndependentBatch(operation) => operation.lease_bytes(),
            Self::LinkedTex(operation) => operation.lease_bytes(),
        }
    }

    fn matches_lease(&self, candidate: &[u8; HANDLE_BYTES]) -> bool {
        match self {
            Self::Ordinary(operation) => operation.matches_lease(candidate),
            Self::IndependentBatch(operation) => operation.matches_lease(candidate),
            Self::LinkedTex(operation) => operation.matches_lease(candidate),
        }
    }
}

#[derive(Clone, Copy)]
pub(super) enum NativeDisplayBinding {
    Ordinary(HazeNativeBinding),
    IndependentBatch(HazeNativeBatchBinding),
    LinkedTex(HazeNativeLinkedTexBinding),
}

impl Zeroize for NativeDisplayBinding {
    fn zeroize(&mut self) {
        match self {
            Self::Ordinary(binding) => binding.zeroize(),
            Self::IndependentBatch(binding) => binding.zeroize(),
            Self::LinkedTex(binding) => binding.zeroize(),
        }
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct HazeNativeToken {
    pub bytes: [u8; HANDLE_BYTES],
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct HazeNativeBinding {
    pub handle: HazeNativeToken,
    pub request_digest: [u8; 32],
    pub review_hash: [u8; 32],
    pub effect_hash: [u8; 32],
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct HazeNativeBatchBinding {
    pub handle: HazeNativeToken,
    pub batch_digest: [u8; 32],
    pub review_hash: [u8; 32],
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct HazeNativeLinkedTexBinding {
    pub handle: HazeNativeToken,
    pub linked_digest: [u8; 32],
    pub review_hash: [u8; 32],
}

impl Zeroize for HazeNativeToken {
    fn zeroize(&mut self) {
        self.bytes.zeroize();
    }
}

impl Zeroize for HazeNativeBinding {
    fn zeroize(&mut self) {
        self.handle.zeroize();
        self.request_digest.zeroize();
        self.review_hash.zeroize();
        self.effect_hash.zeroize();
    }
}

impl Zeroize for HazeNativeBatchBinding {
    fn zeroize(&mut self) {
        self.handle.zeroize();
        self.batch_digest.zeroize();
        self.review_hash.zeroize();
    }
}

impl Zeroize for HazeNativeLinkedTexBinding {
    fn zeroize(&mut self) {
        self.handle.zeroize();
        self.linked_digest.zeroize();
        self.review_hash.zeroize();
    }
}

#[repr(u32)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum HazeNativeStatus {
    Ok = 0,
    InvalidInput = 1,
    InvalidHandle = 2,
    BindingMismatch = 3,
    Pending = 4,
    Expired = 5,
    InvalidLease = 6,
    Unavailable = 7,
    SigningFailed = 8,
    Internal = 9,
    ResponseLimit = 10,
}

#[repr(C)]
pub struct HazeNativeLeaseResult {
    pub status: HazeNativeStatus,
    pub lease: HazeNativeToken,
}

#[repr(C)]
pub struct HazeNativeFinishResult {
    pub status: HazeNativeStatus,
    pub response: HazeMobileBuffer,
}

#[repr(C)]
pub struct HazeNativeDisplayResult {
    pub status: HazeNativeStatus,
    pub display: HazeMobileBuffer,
}

impl HazeNativeLeaseResult {
    pub(super) fn failure(status: HazeNativeStatus) -> Self {
        Self {
            status,
            lease: HazeNativeToken {
                bytes: [0; HANDLE_BYTES],
            },
        }
    }
}

impl HazeNativeFinishResult {
    pub(super) fn failure(status: HazeNativeStatus) -> Self {
        Self {
            status,
            response: HazeMobileBuffer::empty(),
        }
    }
}

impl SessionOwner {
    fn native_expiry(&mut self, now: Instant) -> Result<(), HazeNativeStatus> {
        if self.is_expired(now) {
            self.state = SessionState::Idle;
            Err(HazeNativeStatus::Expired)
        } else {
            Ok(())
        }
    }

    fn begin_native(
        &mut self,
        binding: HazeNativeBinding,
        now: Instant,
    ) -> Result<HazeNativeToken, HazeNativeStatus> {
        self.native_expiry(now)?;
        if matches!(
            self.state,
            SessionState::Authorizing(_) | SessionState::Signing(_)
        ) {
            return Err(HazeNativeStatus::Pending);
        }
        let SessionState::Reviewing(pending) = &self.state else {
            return Err(HazeNativeStatus::InvalidHandle);
        };
        if pending.handle != binding.handle.bytes {
            return Err(HazeNativeStatus::InvalidHandle);
        }
        let SessionState::Reviewing(pending) =
            std::mem::replace(&mut self.state, SessionState::Idle)
        else {
            unreachable!("review state checked above");
        };
        let authority = ResponseAuthority {
            profile: pending.request.profile(),
            action_count: pending.request.action_count(),
            required_signatures: match &pending.request {
                PendingRequest::Ordinary(request) => request.required_signatures().to_vec(),
                PendingRequest::MultipleRecipient(request) => {
                    request.required_signatures().to_vec()
                }
                PendingRequest::MixedPool(request) => request.required_signatures().to_vec(),
                PendingRequest::IndependentBatch(_) | PendingRequest::LinkedTex(_) => Vec::new(),
            },
        };
        let observed = ReviewBinding::from_bytes(
            binding.request_digest,
            binding.review_hash,
            binding.effect_hash,
        );
        let operation = match pending.request {
            PendingRequest::Ordinary(request) => NativeOperation::begin(request, observed),
            PendingRequest::MultipleRecipient(request) => {
                NativeOperation::begin_multiple_recipient(request, observed)
            }
            PendingRequest::MixedPool(request) => {
                NativeOperation::begin_mixed_pool(request, observed)
            }
            PendingRequest::IndependentBatch(_) | PendingRequest::LinkedTex(_) => {
                Err(BeginError::BindingMismatch)
            }
        }
        .map_err(|error| match error {
            BeginError::BindingMismatch => HazeNativeStatus::BindingMismatch,
            BeginError::EntropyUnavailable => HazeNativeStatus::Unavailable,
        })
        .map(NativeSigningOperation::Ordinary)?;
        let lease = HazeNativeToken {
            bytes: *operation.lease_bytes(),
        };
        self.state = SessionState::Authorizing(AuthorizingSession {
            handle: pending.handle,
            opened_at: pending.opened_at,
            operation,
            binding: Zeroizing::new(NativeDisplayBinding::Ordinary(binding)),
            authority,
        });
        Ok(lease)
    }

    fn begin_native_independent_batch(
        &mut self,
        binding: HazeNativeBatchBinding,
        now: Instant,
    ) -> Result<HazeNativeToken, HazeNativeStatus> {
        self.native_expiry(now)?;
        if matches!(
            self.state,
            SessionState::Authorizing(_) | SessionState::Signing(_)
        ) {
            return Err(HazeNativeStatus::Pending);
        }
        let SessionState::Reviewing(pending) = &self.state else {
            return Err(HazeNativeStatus::InvalidHandle);
        };
        if pending.handle != binding.handle.bytes {
            return Err(HazeNativeStatus::InvalidHandle);
        }
        let SessionState::Reviewing(pending) =
            std::mem::replace(&mut self.state, SessionState::Idle)
        else {
            unreachable!("review state checked above");
        };
        let PendingRequest::IndependentBatch(request) = pending.request else {
            return Err(HazeNativeStatus::BindingMismatch);
        };
        let authority = ResponseAuthority {
            profile: SigningProfile::IndependentTransactionBatchV1,
            action_count: request.review().items.len() as u32,
            required_signatures: Vec::new(),
        };
        let operation = NativeIndependentBatchOperation::begin(
            request,
            IndependentBatchReviewBinding::from_bytes(binding.batch_digest, binding.review_hash),
        )
        .map_err(|error| match error {
            BeginError::BindingMismatch => HazeNativeStatus::BindingMismatch,
            BeginError::EntropyUnavailable => HazeNativeStatus::Unavailable,
        })?;
        let lease = HazeNativeToken {
            bytes: *operation.lease_bytes(),
        };
        self.state = SessionState::Authorizing(AuthorizingSession {
            handle: pending.handle,
            opened_at: pending.opened_at,
            operation: NativeSigningOperation::IndependentBatch(operation),
            binding: Zeroizing::new(NativeDisplayBinding::IndependentBatch(binding)),
            authority,
        });
        Ok(lease)
    }

    fn begin_native_linked_tex(
        &mut self,
        binding: HazeNativeLinkedTexBinding,
        now: Instant,
    ) -> Result<HazeNativeToken, HazeNativeStatus> {
        self.native_expiry(now)?;
        if matches!(
            self.state,
            SessionState::Authorizing(_) | SessionState::Signing(_)
        ) {
            return Err(HazeNativeStatus::Pending);
        }
        let SessionState::Reviewing(pending) = &self.state else {
            return Err(HazeNativeStatus::InvalidHandle);
        };
        if pending.handle != binding.handle.bytes {
            return Err(HazeNativeStatus::InvalidHandle);
        }
        let SessionState::Reviewing(pending) =
            std::mem::replace(&mut self.state, SessionState::Idle)
        else {
            unreachable!("review state checked above");
        };
        let PendingRequest::LinkedTex(request) = pending.request else {
            return Err(HazeNativeStatus::BindingMismatch);
        };
        let authority = ResponseAuthority {
            profile: SigningProfile::LinkedTexV1,
            // Linked plans have a distinct complete-pair contract. This field
            // is used only by single-transaction and independent-batch profiles.
            action_count: 0,
            required_signatures: request.required_funding_signatures().to_vec(),
        };
        let operation = NativeLinkedTexOperation::begin(
            *request,
            LinkedTexReviewBinding::from_bytes(binding.linked_digest, binding.review_hash),
        )
        .map_err(|error| match error {
            BeginError::BindingMismatch => HazeNativeStatus::BindingMismatch,
            BeginError::EntropyUnavailable => HazeNativeStatus::Unavailable,
        })?;
        let lease = HazeNativeToken {
            bytes: *operation.lease_bytes(),
        };
        self.state = SessionState::Authorizing(AuthorizingSession {
            handle: pending.handle,
            opened_at: pending.opened_at,
            operation: NativeSigningOperation::LinkedTex(Box::new(operation)),
            binding: Zeroizing::new(NativeDisplayBinding::LinkedTex(binding)),
            authority,
        });
        Ok(lease)
    }

    fn matches_native_lease(&self, lease: HazeNativeToken) -> bool {
        match &self.state {
            SessionState::Authorizing(pending) => pending.operation.matches_lease(&lease.bytes),
            SessionState::Signing(pending) => *pending.lease == lease.bytes,
            _ => false,
        }
    }

    fn native_status(&mut self, lease: HazeNativeToken, now: Instant) -> HazeNativeStatus {
        if let Err(error) = self.native_expiry(now) {
            return error;
        }
        if !self.matches_native_lease(lease) {
            return HazeNativeStatus::InvalidLease;
        }
        if matches!(self.state, SessionState::Signing(_)) {
            HazeNativeStatus::Pending
        } else {
            HazeNativeStatus::Ok
        }
    }

    fn abort_native(&mut self, lease: HazeNativeToken, now: Instant) -> HazeNativeStatus {
        if let Err(error) = self.native_expiry(now) {
            return error;
        }
        let responded = matches!(&self.state, SessionState::Responded(pending) if *pending.lease == lease.bytes);
        if !self.matches_native_lease(lease) && !responded {
            return HazeNativeStatus::InvalidLease;
        }
        self.state = SessionState::Idle;
        HazeNativeStatus::Ok
    }

    fn take_native_operation(
        &mut self,
        lease: HazeNativeToken,
        now: Instant,
    ) -> Result<NativeSigningOperation, HazeNativeStatus> {
        self.native_expiry(now)?;
        let SessionState::Authorizing(pending) = &self.state else {
            return Err(HazeNativeStatus::InvalidLease);
        };
        if !pending.operation.matches_lease(&lease.bytes) {
            return Err(HazeNativeStatus::InvalidLease);
        }
        let SessionState::Authorizing(pending) =
            std::mem::replace(&mut self.state, SessionState::Idle)
        else {
            unreachable!("authorizing state checked above");
        };
        self.state = SessionState::Signing(SigningSession {
            handle: pending.handle,
            opened_at: pending.opened_at,
            lease: Zeroizing::new(lease.bytes),
            binding: pending.binding,
            authority: pending.authority,
        });
        Ok(pending.operation)
    }

    fn commit_native_response(
        &mut self,
        lease: HazeNativeToken,
        response: Result<Zeroizing<Vec<u8>>, HazeNativeStatus>,
        now: Instant,
    ) -> Result<Zeroizing<Vec<u8>>, HazeNativeStatus> {
        self.native_expiry(now)?;
        let SessionState::Signing(pending) = &self.state else {
            return Err(HazeNativeStatus::InvalidLease);
        };
        if *pending.lease != lease.bytes {
            return Err(HazeNativeStatus::InvalidLease);
        }
        let SessionState::Signing(pending) = std::mem::replace(&mut self.state, SessionState::Idle)
        else {
            unreachable!("signing state checked above");
        };
        let response = response?;
        if response.is_empty() || response.len() > MAX_OUTPUT_BYTES {
            return Err(HazeNativeStatus::ResponseLimit);
        }
        self.state = SessionState::Responded(RespondedSession {
            handle: pending.handle,
            opened_at: pending.opened_at,
            lease: pending.lease,
            binding: pending.binding,
            authority: pending.authority,
            response_sha256: Zeroizing::new(Sha256::digest(response.as_slice()).into()),
            render_stage: RenderStage::Ready,
        });
        Ok(response)
    }

    fn begin_response_display(
        &mut self,
        lease: HazeNativeToken,
        response_sha256: &[u8; 32],
        now: Instant,
    ) -> Result<(Zeroizing<NativeDisplayBinding>, ResponseAuthority), HazeNativeStatus> {
        self.native_expiry(now)?;
        let SessionState::Responded(pending) = &mut self.state else {
            return Err(HazeNativeStatus::InvalidLease);
        };
        if *pending.lease != lease.bytes {
            return Err(HazeNativeStatus::InvalidLease);
        }
        if pending.render_stage != RenderStage::Ready {
            return Err(if pending.render_stage == RenderStage::Rendering {
                HazeNativeStatus::Pending
            } else {
                HazeNativeStatus::InvalidLease
            });
        }
        if *pending.response_sha256 != *response_sha256 {
            return Err(HazeNativeStatus::BindingMismatch);
        }
        pending.render_stage = RenderStage::Rendering;
        Ok((Zeroizing::new(*pending.binding), pending.authority.clone()))
    }

    fn commit_response_display(
        &mut self,
        lease: HazeNativeToken,
        now: Instant,
    ) -> Result<(), HazeNativeStatus> {
        self.native_expiry(now)?;
        let SessionState::Responded(pending) = &mut self.state else {
            return Err(HazeNativeStatus::InvalidLease);
        };
        if *pending.lease != lease.bytes || pending.render_stage != RenderStage::Rendering {
            return Err(HazeNativeStatus::InvalidLease);
        }
        pending.render_stage = RenderStage::Rendered;
        Ok(())
    }
}

fn render_response_with(
    owner: &Mutex<SessionOwner>,
    lease: HazeNativeToken,
    mut response: Zeroizing<Vec<u8>>,
    render: impl FnOnce(&[u8], &NativeDisplayBinding, ResponseAuthority) -> Result<Vec<u8>, StableError>,
) -> Result<Zeroizing<Vec<u8>>, HazeNativeStatus> {
    if response.is_empty() || response.len() > MAX_RESPONSE_DISPLAY_INPUT {
        return Err(HazeNativeStatus::ResponseLimit);
    }
    let mut accepted = false;
    let result = catch_unwind(AssertUnwindSafe(|| {
        let fingerprint = Zeroizing::new(Sha256::digest(response.as_slice()).into());
        let (binding, authority) = owner
            .lock()
            .map_err(|_| HazeNativeStatus::Internal)?
            .begin_response_display(lease, &fingerprint, Instant::now())?;
        accepted = true;
        // QR construction never holds the owner lock or a protected seed.
        let output = render(&response, &binding, authority).map(Zeroizing::new);
        response.zeroize();
        let output = output.map_err(|_| HazeNativeStatus::ResponseLimit)?;
        if output.is_empty() || output.len() > display::MAX_DISPLAY_BYTES {
            return Err(HazeNativeStatus::ResponseLimit);
        }
        owner
            .lock()
            .map_err(|_| HazeNativeStatus::Internal)?
            .commit_response_display(lease, Instant::now())?;
        Ok(output)
    }))
    .unwrap_or(Err(HazeNativeStatus::Internal));
    if accepted && result.is_err() {
        let _ = owner
            .lock()
            .map(|mut owner| owner.abort_native(lease, Instant::now()));
    }
    result
}

pub(super) fn render_response_guarded(
    lease: HazeNativeToken,
    response: Zeroizing<Vec<u8>>,
) -> Result<Zeroizing<Vec<u8>>, HazeNativeStatus> {
    let owner = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
    render_response_with(owner, lease, response, display::signing_response_display)
}

/// Converts the exact completed response once, without signing or key access.
/// Pre-admission failures preserve the owner; accepted conversion failures abort
/// only this lease. The original request deadline also bounds conversion.
///
/// # Safety
/// `input` must remain readable for `len` bytes during this call. The native
/// caller owns and erases the original CBOR after conversion, including errors.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn haze_native_render_response(
    lease: HazeNativeToken,
    input: *const u8,
    len: usize,
) -> HazeNativeDisplayResult {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len == 0 {
            return Err(HazeNativeStatus::InvalidInput);
        }
        if len > MAX_RESPONSE_DISPLAY_INPUT {
            return Err(HazeNativeStatus::ResponseLimit);
        }
        // SAFETY: The native caller supplies a bounded readable borrowed region.
        let response = Zeroizing::new(unsafe { std::slice::from_raw_parts(input, len) }.to_vec());
        render_response_guarded(lease, response)
    }))
    .unwrap_or(Err(HazeNativeStatus::Internal));
    match result {
        Ok(mut display) => HazeNativeDisplayResult {
            status: HazeNativeStatus::Ok,
            display: into_buffer(std::mem::take(&mut *display)),
        },
        Err(status) => HazeNativeDisplayResult {
            status,
            display: HazeMobileBuffer::empty(),
        },
    }
}

pub(super) fn with_owner<T>(f: impl FnOnce(&mut SessionOwner) -> T) -> Result<T, HazeNativeStatus> {
    let owner = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
    let mut owner = owner.lock().map_err(|_| HazeNativeStatus::Internal)?;
    Ok(f(&mut owner))
}

/// Exact request-handle cancellation; it never resets a replacement owner.
#[unsafe(no_mangle)]
pub extern "C" fn haze_native_cancel_handle(handle: HazeNativeToken) -> HazeNativeStatus {
    catch_unwind(|| {
        with_owner(
            |owner| match owner.cancel_handle(handle.bytes, Instant::now()) {
                Ok(()) => HazeNativeStatus::Ok,
                Err(StableError::SessionExpired) => HazeNativeStatus::Expired,
                Err(StableError::InvalidHandle) => HazeNativeStatus::InvalidHandle,
                Err(_) => HazeNativeStatus::Internal,
            },
        )
        .unwrap_or(HazeNativeStatus::Internal)
    })
    .unwrap_or(HazeNativeStatus::Internal)
}

fn finish_authenticated(
    owner: &Mutex<SessionOwner>,
    lease: HazeNativeToken,
    mut authenticated: Zeroizing<Vec<u8>>,
) -> Result<Zeroizing<Vec<u8>>, HazeNativeStatus> {
    let operation = owner
        .lock()
        .map_err(|_| HazeNativeStatus::Internal)?
        .take_native_operation(lease, Instant::now())?;
    // Signing does not hold the owner lock: background/reset can invalidate it.
    let response = haze_core::native_vault::VaultMaterial::from_protected_payload(&authenticated)
        .map_err(|_| HazeNativeStatus::SigningFailed)
        .and_then(|material| match operation {
            NativeSigningOperation::Ordinary(operation) => material
                .finish(operation, &lease.bytes)
                .map(Message::SigningResponse)
                .map_err(|_| HazeNativeStatus::SigningFailed),
            NativeSigningOperation::IndependentBatch(operation) => material
                .finish_independent_batch(operation, &lease.bytes)
                .map(Message::IndependentBatchResponse)
                .map_err(|_| HazeNativeStatus::SigningFailed),
            NativeSigningOperation::LinkedTex(operation) => material
                .finish_linked_tex(*operation, &lease.bytes)
                .map(|response| Message::LinkedTexResponse(Box::new(response)))
                .map_err(|_| HazeNativeStatus::SigningFailed),
        });
    authenticated.zeroize();
    let encoded = response.and_then(|response| {
        response
            .encode()
            .map(Zeroizing::new)
            .map_err(|_| HazeNativeStatus::ResponseLimit)
    });
    owner
        .lock()
        .map_err(|_| HazeNativeStatus::Internal)?
        .commit_native_response(lease, encoded, Instant::now())
}

pub(super) fn finish_guarded(
    lease: HazeNativeToken,
    authenticated: Zeroizing<Vec<u8>>,
) -> Result<Zeroizing<Vec<u8>>, HazeNativeStatus> {
    let result = catch_unwind(AssertUnwindSafe(|| {
        let owner = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        finish_authenticated(owner, lease, authenticated)
    }));
    result.unwrap_or_else(|_| {
        let _ = with_owner(|owner| owner.abort_native(lease, Instant::now()));
        Err(HazeNativeStatus::Internal)
    })
}

/// Begins the native operation for the exact review after deliberate approval.
/// Native callers capture these bindings from the authoritative Rust review.
#[unsafe(no_mangle)]
pub extern "C" fn haze_native_begin(binding: HazeNativeBinding) -> HazeNativeLeaseResult {
    let result = catch_unwind(AssertUnwindSafe(|| {
        with_owner(|owner| owner.begin_native(binding, Instant::now()))?
    }));
    match result {
        Ok(Ok(lease)) => HazeNativeLeaseResult {
            status: HazeNativeStatus::Ok,
            lease,
        },
        Ok(Err(status)) => HazeNativeLeaseResult::failure(status),
        Err(_) => HazeNativeLeaseResult::failure(HazeNativeStatus::Internal),
    }
}

/// Begins authorization for the exact complete independent transaction batch.
/// This cannot adopt ordinary or multiple-recipient review state.
#[unsafe(no_mangle)]
pub extern "C" fn haze_native_begin_independent_batch(
    binding: HazeNativeBatchBinding,
) -> HazeNativeLeaseResult {
    let result = catch_unwind(AssertUnwindSafe(|| {
        with_owner(|owner| owner.begin_native_independent_batch(binding, Instant::now()))?
    }));
    match result {
        Ok(Ok(lease)) => HazeNativeLeaseResult {
            status: HazeNativeStatus::Ok,
            lease,
        },
        Ok(Err(status)) => HazeNativeLeaseResult::failure(status),
        Err(_) => HazeNativeLeaseResult::failure(HazeNativeStatus::Internal),
    }
}

/// Begins one complete linked funding/payment pair after deliberate review.
#[unsafe(no_mangle)]
pub extern "C" fn haze_native_begin_linked_tex(
    binding: HazeNativeLinkedTexBinding,
) -> HazeNativeLeaseResult {
    let result = catch_unwind(AssertUnwindSafe(|| {
        with_owner(|owner| owner.begin_native_linked_tex(binding, Instant::now()))?
    }));
    match result {
        Ok(Ok(lease)) => HazeNativeLeaseResult {
            status: HazeNativeStatus::Ok,
            lease,
        },
        Ok(Err(status)) => HazeNativeLeaseResult::failure(status),
        Err(_) => HazeNativeLeaseResult::failure(HazeNativeStatus::Internal),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn haze_native_status(lease: HazeNativeToken) -> HazeNativeStatus {
    catch_unwind(AssertUnwindSafe(|| {
        with_owner(|owner| owner.native_status(lease, Instant::now()))
            .unwrap_or(HazeNativeStatus::Internal)
    }))
    .unwrap_or(HazeNativeStatus::Internal)
}

/// Reasons: 1 = user cancellation, 2 = access denied, 3 = unavailable access.
/// No success reason exists; only protected retrieval can reach native finish.
/// Also discards the exact completed response lease without granting reuse.
#[unsafe(no_mangle)]
pub extern "C" fn haze_native_abort(lease: HazeNativeToken, reason: u32) -> HazeNativeStatus {
    if !(1..=3).contains(&reason) {
        return HazeNativeStatus::InvalidInput;
    }
    catch_unwind(AssertUnwindSafe(|| {
        with_owner(|owner| owner.abort_native(lease, Instant::now()))
            .unwrap_or(HazeNativeStatus::Internal)
    }))
    .unwrap_or(HazeNativeStatus::Internal)
}

/// Consumes the matching native operation using protected-retrieval bytes.
/// Returns canonical protocol CBOR, never a JSON success callback.
///
/// # Safety
/// `input` must remain readable for `len` bytes during this call. The caller
/// retains ownership and must clear its plaintext as soon as the call returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn haze_native_finish(
    lease: HazeNativeToken,
    input: *const u8,
    len: usize,
) -> HazeNativeFinishResult {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len != AUTHENTICATED_BYTES {
            let _ = with_owner(|owner| owner.abort_native(lease, Instant::now()));
            return Err(HazeNativeStatus::InvalidInput);
        }
        // SAFETY: The native caller supplies a readable borrowed region.
        let borrowed = unsafe { std::slice::from_raw_parts(input, len) };
        let authenticated = Zeroizing::new(borrowed.to_vec());
        finish_guarded(lease, authenticated)
    }));
    match result {
        Ok(Ok(mut response)) => HazeNativeFinishResult {
            status: HazeNativeStatus::Ok,
            response: into_buffer(std::mem::take(&mut *response)),
        },
        Ok(Err(status)) => HazeNativeFinishResult::failure(status),
        Err(_) => {
            let _ = with_owner(|owner| owner.abort_native(lease, Instant::now()));
            HazeNativeFinishResult::failure(HazeNativeStatus::Internal)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{Value, json};
    use std::{
        sync::{Arc, Barrier},
        thread,
    };

    fn synthetic_vault(correct: bool) -> haze_core::native_vault::VaultMaterial {
        use haze_core::native_vault::{VaultDraft, WORD_COUNT};
        let draft = if correct {
            let mut words = Zeroizing::new([0; WORD_COUNT]);
            words[23] = 102;
            VaultDraft::restore(words.as_slice()).unwrap()
        } else {
            VaultDraft::generate().unwrap()
        };
        let words = draft.word_indices().unwrap();
        let answers = Zeroizing::new(
            draft
                .confirmation_positions()
                .map(|position| words[position as usize]),
        );
        draft.confirm(answers.as_slice()).unwrap()
    }

    fn synthetic_payload(correct: bool) -> Zeroizing<Vec<u8>> {
        Zeroizing::new(
            synthetic_vault(correct)
                .protected_payload()
                .unwrap()
                .to_vec(),
        )
    }

    fn command(owner: &mut SessionOwner, command: Value, now: Instant) -> Value {
        serde_json::from_slice(&dispatch_with_owner(
            owner,
            &serde_json::to_vec(&command).unwrap(),
            now,
        ))
        .unwrap()
    }

    fn reviewed(owner: &mut SessionOwner, now: Instant) -> HazeNativeBinding {
        let value = command(
            owner,
            json!({
                "op": "open",
                "account": hex::encode(include_bytes!("../../../fixtures/native-vault/account-export.cbor")),
                "request": hex::encode(include_bytes!("../../../fixtures/native-vault/request.cbor")),
            }),
            now,
        );
        assert_eq!(value["ok"], true);
        let field = |name: &str| -> [u8; 32] {
            hex::decode(value[name].as_str().unwrap())
                .unwrap()
                .try_into()
                .unwrap()
        };
        HazeNativeBinding {
            handle: HazeNativeToken {
                bytes: field("handle"),
            },
            request_digest: field("requestDigest"),
            review_hash: field("reviewHash"),
            effect_hash: field("effectHash"),
        }
    }

    fn reviewed_multiple(owner: &mut SessionOwner, now: Instant) -> (HazeNativeBinding, Value) {
        let Message::AccountExport(account) = Message::decode(include_bytes!(
            "../test-fixtures/multiple-recipient-native-vault/account-export.cbor"
        ))
        .unwrap() else {
            panic!("account fixture")
        };
        assert_eq!(
            account.account_commitment,
            synthetic_vault(true)
                .account_export()
                .unwrap()
                .account_commitment,
            "native multiple-recipient fixture must use the public vault account",
        );
        let context = AccountContext::from_ufvk(
            account.network,
            &account.canonical_ufvk,
            account.account_commitment,
        )
        .unwrap();
        let handle = owner
            .scan_begin_account(context, SigningProfile::MultipleRecipientV1, now)
            .unwrap();
        let request = Message::decode(include_bytes!(
            "../test-fixtures/multiple-recipient-native-vault/request.cbor"
        ))
        .unwrap();
        let mut review = Value::Null;
        for fragment in haze_protocol::encode_ur_fragments(&request).unwrap() {
            review = command(
                owner,
                json!({
                    "op": "scanframe",
                    "handle": hex::encode(handle),
                    "fragment": fragment,
                }),
                now,
            );
        }
        assert_eq!(review["ok"], true);
        let field = |name: &str| -> [u8; 32] {
            hex::decode(review[name].as_str().unwrap())
                .unwrap()
                .try_into()
                .unwrap()
        };
        (
            HazeNativeBinding {
                handle: HazeNativeToken {
                    bytes: field("handle"),
                },
                request_digest: field("requestDigest"),
                review_hash: field("reviewHash"),
                effect_hash: field("effectHash"),
            },
            review,
        )
    }

    fn reviewed_mixed_pool(owner: &mut SessionOwner, now: Instant) -> (HazeNativeBinding, Value) {
        let Message::AccountExport(account) = Message::decode(include_bytes!(
            "../../../fixtures/native-vault-mixed-pool/account-export.cbor"
        ))
        .unwrap() else {
            panic!("mixed-pool account fixture")
        };
        assert_eq!(
            account.account_commitment,
            synthetic_vault(true)
                .account_export()
                .unwrap()
                .account_commitment,
            "native mixed-pool fixture must use the public vault account",
        );
        let context = AccountContext::from_ufvk(
            account.network,
            &account.canonical_ufvk,
            account.account_commitment,
        )
        .unwrap();
        let handle = owner
            .scan_begin_account(context, SigningProfile::MixedPoolV1, now)
            .unwrap();
        let request = Message::decode(include_bytes!(
            "../../../fixtures/native-vault-mixed-pool/request.cbor"
        ))
        .unwrap();
        let mut review = Value::Null;
        for fragment in haze_protocol::encode_ur_fragments(&request).unwrap() {
            review = command(
                owner,
                json!({
                    "op": "scanframe",
                    "handle": hex::encode(handle),
                    "fragment": fragment,
                }),
                now,
            );
        }
        assert_eq!(review["ok"], true);
        let field = |name: &str| -> [u8; 32] {
            hex::decode(review[name].as_str().unwrap())
                .unwrap()
                .try_into()
                .unwrap()
        };
        (
            HazeNativeBinding {
                handle: HazeNativeToken {
                    bytes: field("handle"),
                },
                request_digest: field("requestDigest"),
                review_hash: field("reviewHash"),
                effect_hash: field("effectHash"),
            },
            review,
        )
    }

    fn reviewed_independent_batch(
        owner: &mut SessionOwner,
        now: Instant,
    ) -> (HazeNativeBatchBinding, Value) {
        let Message::AccountExport(account) = Message::decode(include_bytes!(
            "../test-fixtures/independent-batch-native-vault/account-export.cbor"
        ))
        .unwrap() else {
            panic!("batch account fixture")
        };
        let context = AccountContext::from_ufvk(
            account.network,
            &account.canonical_ufvk,
            account.account_commitment,
        )
        .unwrap();
        let handle = owner
            .scan_begin_account(context, SigningProfile::IndependentTransactionBatchV1, now)
            .unwrap();
        let request = Message::decode(include_bytes!(
            "../test-fixtures/independent-batch-native-vault/request.cbor"
        ))
        .unwrap();
        let mut review = Value::Null;
        for fragment in haze_protocol::encode_ur_fragments(&request).unwrap() {
            review = command(
                owner,
                json!({
                    "op": "scanframe",
                    "handle": hex::encode(handle),
                    "fragment": fragment,
                }),
                now,
            );
        }
        assert_eq!(review["ok"], true);
        let field = |name: &str| -> [u8; 32] {
            hex::decode(review[name].as_str().unwrap())
                .unwrap()
                .try_into()
                .unwrap()
        };
        (
            HazeNativeBatchBinding {
                handle: HazeNativeToken {
                    bytes: field("handle"),
                },
                batch_digest: field("batchDigest"),
                review_hash: field("reviewHash"),
            },
            review,
        )
    }

    fn reviewed_linked_tex(
        owner: &mut SessionOwner,
        now: Instant,
    ) -> (HazeNativeLinkedTexBinding, Value) {
        let (account, extension) = synthetic_vault(true)
            .into_linked_tex_review_context()
            .unwrap();
        let handle = owner
            .scan_begin_linked_tex(account, extension, now)
            .unwrap();
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("test-fixtures/linked-tex-native-vault/request.cbor");
        let metadata = std::fs::symlink_metadata(&path).unwrap();
        assert!(metadata.is_file() && metadata.len() <= 256 * 1024);
        let bytes = Zeroizing::new(std::fs::read(path).unwrap());
        let request = Message::decode(&bytes).unwrap();
        let mut review = Value::Null;
        for fragment in haze_protocol::encode_ur_fragments(&request).unwrap() {
            review = command(
                owner,
                json!({
                    "op": "scanframe", "handle": hex::encode(handle), "fragment": fragment,
                }),
                now,
            );
        }
        assert_eq!(review["ok"], true);
        assert_eq!(review["profile"], "linked_tex_v1");
        assert!(review.get("effectHash").is_none());
        let field = |name: &str| -> [u8; 32] {
            hex::decode(review[name].as_str().unwrap())
                .unwrap()
                .try_into()
                .unwrap()
        };
        (
            HazeNativeLinkedTexBinding {
                handle: HazeNativeToken { bytes: handle },
                linked_digest: field("linkedDigest"),
                review_hash: field("reviewHash"),
            },
            review,
        )
    }

    fn capture_linked_tex_evidence(name: &str, bytes: &[u8]) {
        let Ok(directory) = std::env::var("HAZE_MOBILE_LINKED_TEX_CAPTURE") else {
            return;
        };
        assert!(matches!(
            name,
            "native-owner-response.cbor" | "native-owner-display.json"
        ));
        let directory = std::path::PathBuf::from(directory);
        assert!(directory.is_absolute());
        assert!(std::fs::symlink_metadata(&directory).unwrap().is_dir());
        let mut output = std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(directory.join(name))
            .unwrap();
        std::io::Write::write_all(&mut output, bytes).unwrap();
    }

    #[test]
    fn linked_tex_native_owner_signs_and_renders_only_the_complete_pair() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let (binding, review) = reviewed_linked_tex(&mut owner, now);
        assert_eq!(review["review"]["total_debit_zat"], 100_000);
        assert_eq!(review["review"]["funding_fee_zat"], 15_000);
        assert_eq!(review["review"]["payment_fee_zat"], 10_000);
        let lease = owner.begin_native_linked_tex(binding, now).unwrap();
        let shared = Mutex::new(owner);
        let response = finish_authenticated(&shared, lease, synthetic_payload(true)).unwrap();
        assert!(response.len() <= MAX_RESPONSE_DISPLAY_INPUT);
        capture_linked_tex_evidence("native-owner-response.cbor", &response);
        let Message::LinkedTexResponse(signed) = Message::decode(&response).unwrap() else {
            panic!("complete linked response")
        };
        assert_eq!(signed.funding.signatures.len(), 1);
        assert_eq!(signed.payment.input_index, 0);
        let (retained, authority) = {
            let owner = shared.lock().unwrap();
            let SessionState::Responded(pending) = &owner.state else {
                panic!("responded owner")
            };
            (*pending.binding, pending.authority.clone())
        };
        let mut substituted = signed.clone();
        substituted.funding.signatures[0].action_index ^= 1;
        let substituted = Message::LinkedTexResponse(substituted).encode().unwrap();
        assert!(
            display::signing_response_display(&substituted, &retained, authority.clone()).is_err()
        );
        let mut upper_location = signed.clone();
        let mut upper_authority = authority.clone();
        upper_location.funding.signatures[0].action_index = 15;
        upper_authority.required_signatures[0].action_index = 15;
        let upper_location = Message::LinkedTexResponse(upper_location).encode().unwrap();
        assert!(
            display::signing_response_display(&upper_location, &retained, upper_authority).is_ok()
        );
        let mut substituted = signed;
        substituted.payment.review_hash.0[0] ^= 1;
        let substituted = Message::LinkedTexResponse(substituted).encode().unwrap();
        assert!(display::signing_response_display(&substituted, &retained, authority).is_err());
        let display = render_response_with(
            &shared,
            lease,
            response.clone(),
            display::signing_response_display,
        )
        .unwrap();
        capture_linked_tex_evidence("native-owner-display.json", &display);
        let display: Value = serde_json::from_slice(&display).unwrap();
        assert_eq!(display["kind"], "linkedTexResponse");
        assert_eq!(display["profile"], "linked_tex_v1");
        assert_eq!(display["linkedDigest"], hex::encode(binding.linked_digest));
        assert_eq!(display["reviewHash"], hex::encode(binding.review_hash));
        assert!(display.get("effectHash").is_none());
        assert!(
            render_response_with(&shared, lease, response, display::signing_response_display)
                .is_err()
        );
        assert!(finish_authenticated(&shared, lease, synthetic_payload(true)).is_err());
    }

    #[test]
    fn linked_tex_native_bindings_and_entry_point_crossovers_fail_closed() {
        let now = Instant::now();
        for field in 0..2 {
            let mut owner = SessionOwner::default();
            let (mut binding, _) = reviewed_linked_tex(&mut owner, now);
            if field == 0 {
                binding.linked_digest[0] ^= 1;
            } else {
                binding.review_hash[0] ^= 1;
            }
            assert!(matches!(
                owner.begin_native_linked_tex(binding, now),
                Err(HazeNativeStatus::BindingMismatch)
            ));
            assert!(matches!(owner.state, SessionState::Idle));
        }
        let mut owner = SessionOwner::default();
        let (binding, _) = reviewed_linked_tex(&mut owner, now);
        let ordinary = HazeNativeBinding {
            handle: binding.handle,
            request_digest: binding.linked_digest,
            review_hash: binding.review_hash,
            effect_hash: [0; 32],
        };
        assert!(matches!(
            owner.begin_native(ordinary, now),
            Err(HazeNativeStatus::BindingMismatch)
        ));
        let (binding, _) = reviewed_linked_tex(&mut owner, now);
        let batch = HazeNativeBatchBinding {
            handle: binding.handle,
            batch_digest: binding.linked_digest,
            review_hash: binding.review_hash,
        };
        assert!(matches!(
            owner.begin_native_independent_batch(batch, now),
            Err(HazeNativeStatus::BindingMismatch)
        ));
        let ordinary = reviewed(&mut owner, now);
        let linked = HazeNativeLinkedTexBinding {
            handle: ordinary.handle,
            linked_digest: ordinary.request_digest,
            review_hash: ordinary.review_hash,
        };
        assert!(matches!(
            owner.begin_native_linked_tex(linked, now),
            Err(HazeNativeStatus::BindingMismatch)
        ));
        assert!(matches!(owner.state, SessionState::Idle));
    }

    #[test]
    fn linked_tex_wrong_seed_expiry_and_cancel_cannot_publish_a_partial_response() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let (binding, _) = reviewed_linked_tex(&mut owner, now);
        assert!(matches!(
            owner.begin_native_linked_tex(binding, now + Duration::from_secs(121)),
            Err(HazeNativeStatus::Expired)
        ));
        assert!(matches!(owner.state, SessionState::Idle));
        let (binding, _) = reviewed_linked_tex(&mut owner, now);
        let lease = owner.begin_native_linked_tex(binding, now).unwrap();
        let shared = Mutex::new(owner);
        assert!(matches!(
            finish_authenticated(&shared, lease, synthetic_payload(false)),
            Err(HazeNativeStatus::SigningFailed)
        ));
        assert!(matches!(shared.lock().unwrap().state, SessionState::Idle));
        let mut owner = shared.lock().unwrap();
        let (binding, _) = reviewed_linked_tex(&mut owner, now);
        let lease = owner.begin_native_linked_tex(binding, now).unwrap();
        owner.cancel_handle(binding.handle.bytes, now).unwrap();
        let ordinary = reviewed(&mut owner, now);
        let fresh = owner.begin_native(ordinary, now).unwrap();
        drop(owner);
        assert!(matches!(
            finish_authenticated(&shared, lease, synthetic_payload(true)),
            Err(HazeNativeStatus::InvalidLease)
        ));
        assert!(finish_authenticated(&shared, fresh, synthetic_payload(true)).is_ok());
    }

    fn begin(owner: &mut SessionOwner, now: Instant) -> (HazeNativeBinding, HazeNativeToken) {
        let binding = reviewed(owner, now);
        let lease = owner.begin_native(binding, now).unwrap();
        (binding, lease)
    }

    fn responded() -> (
        Arc<Mutex<SessionOwner>>,
        HazeNativeBinding,
        HazeNativeToken,
        Zeroizing<Vec<u8>>,
    ) {
        let mut owner = SessionOwner::default();
        let (binding, lease) = begin(&mut owner, Instant::now());
        let owner = Arc::new(Mutex::new(owner));
        let response = finish_authenticated(&owner, lease, synthetic_payload(true)).unwrap();
        (owner, binding, lease, response)
    }

    #[test]
    fn response_display_contains_only_bound_metadata_and_qr_once() {
        let (owner, binding, lease, response) = responded();
        let output = render_response_with(
            &owner,
            lease,
            response.clone(),
            display::signing_response_display,
        )
        .unwrap();
        assert!(output.len() <= display::MAX_DISPLAY_BYTES);
        let value: Value = serde_json::from_slice(&output).unwrap();
        let keys: std::collections::BTreeSet<_> = value
            .as_object()
            .unwrap()
            .keys()
            .map(String::as_str)
            .collect();
        assert_eq!(
            keys,
            [
                "ok",
                "kind",
                "protocolVersion",
                "requestId",
                "accountCommitment",
                "requestDigest",
                "reviewHash",
                "effectHash",
                "frames"
            ]
            .into()
        );
        assert_eq!(value["kind"], "signingResponse");
        assert_eq!(value["protocolVersion"], 1);
        assert_eq!(value["requestDigest"], hex::encode(binding.request_digest));
        assert_eq!(value["reviewHash"], hex::encode(binding.review_hash));
        assert_eq!(value["effectHash"], hex::encode(binding.effect_hash));
        let Message::SigningResponse(signed) = Message::decode(&response).unwrap() else {
            panic!()
        };
        assert_eq!(value["requestId"], hex::encode(signed.request_id.0));
        assert_eq!(
            value["accountCommitment"],
            hex::encode(signed.account_commitment.0)
        );
        let mut encoder =
            haze_protocol::UrFragmentEncoder::new(&Message::SigningResponse(signed), 256).unwrap();
        let frames = value["frames"].as_array().unwrap();
        assert_eq!(frames.len(), encoder.fragment_count());
        for frame in frames {
            let qr = qrcode::QrCode::with_error_correction_level(
                encoder.next_fragment().unwrap().as_bytes(),
                qrcode::EcLevel::M,
            )
            .unwrap();
            assert_eq!(frame["size"], qr.width());
            assert!(qr.width() <= 117);
            assert!(
                qr.into_colors()
                    .iter()
                    .zip(frame["modules"].as_str().unwrap().bytes())
                    .all(|(color, bit)| (*color == qrcode::Color::Dark) == (bit == b'1'))
            );
        }
        assert!(matches!(
            render_response_with(&owner, lease, response, display::signing_response_display),
            Err(HazeNativeStatus::InvalidLease)
        ));
        let mut current = owner.lock().unwrap();
        assert!(
            matches!(&current.state, SessionState::Responded(pending) if pending.render_stage == RenderStage::Rendered)
        );
        assert_eq!(
            current.native_status(lease, Instant::now()),
            HazeNativeStatus::InvalidLease
        );
        assert_eq!(
            current.abort_native(lease, Instant::now()),
            HazeNativeStatus::Ok
        );
    }

    #[test]
    fn multiple_recipient_profile_owns_review_signing_and_response_display() {
        let now = Instant::now();
        let mut current = SessionOwner::default();
        let (binding, review) = reviewed_multiple(&mut current, now);
        assert_eq!(review["profile"], "multiple_recipient_v1");
        let expected_review: Value = serde_json::from_slice(include_bytes!(
            "../test-fixtures/multiple-recipient-native-vault/review.json"
        ))
        .unwrap();
        assert_eq!(review["review"], expected_review);
        assert_eq!(review["review"]["recipients"].as_array().unwrap().len(), 4);
        assert_eq!(review["review"]["action_count"], 5);
        assert!(review["review"].get("external").is_none());

        let lease = current.begin_native(binding, now).unwrap();
        let owner = Mutex::new(current);
        let response = finish_authenticated(&owner, lease, synthetic_payload(true)).unwrap();
        let Message::SigningResponse(signed) = Message::decode(&response).unwrap() else {
            panic!("response")
        };
        assert_eq!(signed.request_digest.as_bytes(), &binding.request_digest);
        assert_eq!(signed.review_hash.as_bytes(), &binding.review_hash);
        assert_eq!(signed.signatures.len(), 1);
        let display =
            render_response_with(&owner, lease, response, display::signing_response_display)
                .unwrap();
        assert!(!display.is_empty());
        assert_eq!(
            owner.lock().unwrap().abort_native(lease, Instant::now()),
            HazeNativeStatus::Ok
        );
    }

    #[test]
    fn mixed_pool_profile_retains_exact_signature_authority_and_distinct_display() {
        let now = Instant::now();
        let mut current = SessionOwner::default();
        let (binding, review) = reviewed_mixed_pool(&mut current, now);
        assert_eq!(review["profile"], "mixed_pool_v1");
        // Optional evidence contains only this test's public entropy-zero account.
        let capture =
            std::env::var_os("SEAL_PUBLIC_MIXED_TEST_CAPTURE").map(std::path::PathBuf::from);
        if let Some(directory) = &capture {
            std::fs::write(
                directory.join("native-owner-review.json"),
                serde_json::to_vec_pretty(&review).unwrap(),
            )
            .unwrap();
        }
        let expected_review: Value = serde_json::from_slice(include_bytes!(
            "../../../fixtures/native-vault-mixed-pool/review.json"
        ))
        .unwrap();
        assert_eq!(review["review"], expected_review);
        assert_eq!(review["review"]["orchard_action_count"], 2);
        assert_eq!(review["review"]["ironwood_action_count"], 2);
        assert_eq!(
            review["review"]["required_signatures"]
                .as_array()
                .unwrap()
                .len(),
            2
        );

        let lease = current.begin_native(binding, now).unwrap();
        let owner = Mutex::new(current);
        let response = finish_authenticated(&owner, lease, synthetic_payload(true)).unwrap();
        let Message::SigningResponse(signed) = Message::decode(&response).unwrap() else {
            panic!("mixed-pool response")
        };
        if let Some(directory) = &capture {
            std::fs::write(
                directory.join("native-owner-response.cbor"),
                response.as_slice(),
            )
            .unwrap();
        }
        assert_eq!(signed.signatures.len(), 2);
        assert_eq!(signed.signatures[0].pool, haze_protocol::PoolId::Orchard);
        assert_eq!(signed.signatures[1].pool, haze_protocol::PoolId::Ironwood);
        let (retained_binding, retained_authority) = {
            let current = owner.lock().unwrap();
            let SessionState::Responded(pending) = &current.state else {
                panic!("responded owner")
            };
            (*pending.binding, pending.authority.clone())
        };
        let mut missing = signed.clone();
        missing.signatures.pop();
        let missing = Message::SigningResponse(missing).encode().unwrap();
        assert!(
            display::signing_response_display(
                &missing,
                &retained_binding,
                retained_authority.clone()
            )
            .is_err()
        );
        let mut wrong_location = signed.clone();
        wrong_location.signatures[0].action_index ^= 1;
        let wrong_location = Message::SigningResponse(wrong_location).encode().unwrap();
        assert!(
            display::signing_response_display(
                &wrong_location,
                &retained_binding,
                retained_authority
            )
            .is_err()
        );
        let display =
            render_response_with(&owner, lease, response, display::signing_response_display)
                .unwrap();
        let display: Value = serde_json::from_slice(&display).unwrap();
        assert_eq!(display["kind"], "signingResponse");
        assert_eq!(display["profile"], "mixed_pool_v1");
        if let Some(directory) = &capture {
            std::fs::write(
                directory.join("native-owner-display.json"),
                serde_json::to_vec_pretty(&display).unwrap(),
            )
            .unwrap();
        }
        assert_eq!(
            display["requestDigest"],
            hex::encode(binding.request_digest)
        );
        assert_eq!(display["reviewHash"], hex::encode(binding.review_hash));
        assert_eq!(display["effectHash"], hex::encode(binding.effect_hash));
        assert_eq!(
            owner.lock().unwrap().native_status(lease, now),
            HazeNativeStatus::InvalidLease
        );
    }

    #[test]
    fn independent_batch_uses_one_owner_and_publishes_only_the_complete_set() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let (binding, review) = reviewed_independent_batch(&mut owner, now);
        assert_eq!(review["profile"], "independent_transaction_batch_v1");
        assert_eq!(review["review"]["items"].as_array().unwrap().len(), 3);
        assert_eq!(review["batchDigest"], hex::encode(binding.batch_digest));
        assert_eq!(review["reviewHash"], hex::encode(binding.review_hash));

        let lease = owner.begin_native_independent_batch(binding, now).unwrap();
        let shared = Mutex::new(owner);
        let response = finish_authenticated(&shared, lease, synthetic_payload(true)).unwrap();
        let Message::IndependentBatchResponse(batch) = Message::decode(&response).unwrap() else {
            panic!("complete batch response")
        };
        assert_eq!(batch.items.len(), 3);
        assert!(
            batch
                .items
                .iter()
                .all(|item| item.response.signatures.len() == 1)
        );
        assert!(response.len() <= MAX_RESPONSE_DISPLAY_INPUT);

        let display =
            render_response_with(&shared, lease, response, display::signing_response_display)
                .unwrap();
        let display: Value = serde_json::from_slice(&display).unwrap();
        assert_eq!(display["kind"], "independentBatchResponse");
        assert_eq!(display["itemCount"], 3);
        assert_eq!(display["reviewHash"], hex::encode(binding.review_hash));
        assert_eq!(
            shared.lock().unwrap().native_status(lease, now),
            HazeNativeStatus::InvalidLease
        );
    }

    #[test]
    fn independent_batch_binding_and_profile_crossovers_fail_closed() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let (binding, _) = reviewed_independent_batch(&mut owner, now);
        let ordinary = HazeNativeBinding {
            handle: binding.handle,
            request_digest: binding.batch_digest,
            review_hash: binding.review_hash,
            effect_hash: [0; 32],
        };
        assert!(matches!(
            owner.begin_native(ordinary, now),
            Err(HazeNativeStatus::BindingMismatch)
        ));
        assert!(matches!(owner.state, SessionState::Idle));

        let (mut binding, _) = reviewed_independent_batch(&mut owner, now);
        binding.review_hash[0] ^= 1;
        assert!(matches!(
            owner.begin_native_independent_batch(binding, now),
            Err(HazeNativeStatus::BindingMismatch)
        ));
        assert!(matches!(owner.state, SessionState::Idle));
    }

    #[test]
    fn ordinary_multiple_recipient_and_mixed_pool_validation_do_not_cross_profiles() {
        let now = Instant::now();
        let mut ordinary = SessionOwner::default();
        let Message::AccountExport(account) = Message::decode(include_bytes!(
            "../../../fixtures/multiple-recipient/account-export.cbor"
        ))
        .unwrap() else {
            panic!("account fixture")
        };
        let context = AccountContext::from_ufvk(
            account.network,
            &account.canonical_ufvk,
            account.account_commitment,
        )
        .unwrap();
        let handle = ordinary
            .scan_begin_account(context, SigningProfile::Ordinary, now)
            .unwrap();
        let request = Message::decode(include_bytes!(
            "../../../fixtures/multiple-recipient/request.cbor"
        ))
        .unwrap();
        let mut terminal = Value::Null;
        for fragment in haze_protocol::encode_ur_fragments(&request).unwrap() {
            terminal = command(
                &mut ordinary,
                json!({"op":"scanframe", "handle":hex::encode(handle), "fragment":fragment}),
                now,
            );
        }
        assert_eq!(terminal, json!({"ok":false,"error":"validation_failed"}));
        assert!(matches!(ordinary.state, SessionState::Idle));

        let mut multiple = SessionOwner::default();
        let Message::AccountExport(account) = Message::decode(include_bytes!(
            "../../../fixtures/native-vault/account-export.cbor"
        ))
        .unwrap() else {
            panic!("account fixture")
        };
        let context = AccountContext::from_ufvk(
            account.network,
            &account.canonical_ufvk,
            account.account_commitment,
        )
        .unwrap();
        let handle = multiple
            .scan_begin_account(context, SigningProfile::MultipleRecipientV1, now)
            .unwrap();
        let request = Message::decode(include_bytes!(
            "../../../fixtures/native-vault/request.cbor"
        ))
        .unwrap();
        for fragment in haze_protocol::encode_ur_fragments(&request).unwrap() {
            terminal = command(
                &mut multiple,
                json!({"op":"scanframe", "handle":hex::encode(handle), "fragment":fragment}),
                now,
            );
        }
        assert_eq!(terminal, json!({"ok":false,"error":"validation_failed"}));
        assert!(matches!(multiple.state, SessionState::Idle));

        let Message::AccountExport(account) = Message::decode(include_bytes!(
            "../../../fixtures/native-vault-mixed-pool/account-export.cbor"
        ))
        .unwrap() else {
            panic!("mixed-pool account fixture")
        };
        let context = AccountContext::from_ufvk(
            account.network,
            &account.canonical_ufvk,
            account.account_commitment,
        )
        .unwrap();
        let mut ordinary = SessionOwner::default();
        let handle = ordinary
            .scan_begin_account(context, SigningProfile::Ordinary, now)
            .unwrap();
        let request = Message::decode(include_bytes!(
            "../../../fixtures/native-vault-mixed-pool/request.cbor"
        ))
        .unwrap();
        for fragment in haze_protocol::encode_ur_fragments(&request).unwrap() {
            terminal = command(
                &mut ordinary,
                json!({"op":"scanframe", "handle":hex::encode(handle), "fragment":fragment}),
                now,
            );
        }
        assert_eq!(terminal, json!({"ok":false,"error":"validation_failed"}));
        assert!(matches!(ordinary.state, SessionState::Idle));

        let Message::AccountExport(account) = Message::decode(include_bytes!(
            "../../../fixtures/native-vault/account-export.cbor"
        ))
        .unwrap() else {
            panic!("ordinary account fixture")
        };
        let context = AccountContext::from_ufvk(
            account.network,
            &account.canonical_ufvk,
            account.account_commitment,
        )
        .unwrap();
        let mut mixed = SessionOwner::default();
        let handle = mixed
            .scan_begin_account(context, SigningProfile::MixedPoolV1, now)
            .unwrap();
        let request = Message::decode(include_bytes!(
            "../../../fixtures/native-vault/request.cbor"
        ))
        .unwrap();
        for fragment in haze_protocol::encode_ur_fragments(&request).unwrap() {
            terminal = command(
                &mut mixed,
                json!({"op":"scanframe", "handle":hex::encode(handle), "fragment":fragment}),
                now,
            );
        }
        assert_eq!(terminal, json!({"ok":false,"error":"validation_failed"}));
        assert!(matches!(mixed.state, SessionState::Idle));
    }

    #[test]
    fn pre_display_wrong_lease_hash_and_lengths_preserve_ready_owner() {
        let (owner, _, lease, response) = responded();
        let mut wrong = lease;
        wrong.bytes[0] ^= 1;
        assert!(matches!(
            render_response_with(
                &owner,
                wrong,
                response.clone(),
                display::signing_response_display
            ),
            Err(HazeNativeStatus::InvalidLease)
        ));
        let mut changed = response.clone();
        changed[0] ^= 1;
        assert!(matches!(
            render_response_with(&owner, lease, changed, display::signing_response_display),
            Err(HazeNativeStatus::BindingMismatch)
        ));
        for bytes in [vec![], vec![0; MAX_RESPONSE_DISPLAY_INPUT + 1]] {
            assert!(matches!(
                render_response_with(
                    &owner,
                    lease,
                    Zeroizing::new(bytes),
                    display::signing_response_display
                ),
                Err(HazeNativeStatus::ResponseLimit)
            ));
        }
        assert!(
            matches!(&owner.lock().unwrap().state, SessionState::Responded(pending) if pending.render_stage == RenderStage::Ready)
        );
        assert!(
            render_response_with(&owner, lease, response, display::signing_response_display)
                .is_ok()
        );
    }

    #[test]
    fn concurrent_duplicate_render_is_rejected_without_aborting_first() {
        let (owner, _, lease, response) = responded();
        let fingerprint = Sha256::digest(response.as_slice()).into();
        owner
            .lock()
            .unwrap()
            .begin_response_display(lease, &fingerprint, Instant::now())
            .unwrap();
        assert!(matches!(
            render_response_with(&owner, lease, response, display::signing_response_display),
            Err(HazeNativeStatus::Pending)
        ));
        owner
            .lock()
            .unwrap()
            .commit_response_display(lease, Instant::now())
            .unwrap();
        assert_eq!(
            owner.lock().unwrap().abort_native(lease, Instant::now()),
            HazeNativeStatus::Ok
        );
    }

    #[test]
    fn accepted_render_failure_empty_oversize_and_panic_are_terminal() {
        for failure in 0..4 {
            let (owner, _, lease, response) = responded();
            let result = render_response_with(&owner, lease, response, |_, _, _| match failure {
                0 => Err(StableError::TransportLimit),
                1 => Ok(vec![]),
                2 => Ok(vec![0; display::MAX_DISPLAY_BYTES + 1]),
                _ => panic!("test renderer panic"),
            });
            assert!(result.is_err());
            assert!(matches!(owner.lock().unwrap().state, SessionState::Idle));
            assert_eq!(
                owner.lock().unwrap().native_status(lease, Instant::now()),
                HazeNativeStatus::InvalidLease
            );
        }
    }

    #[test]
    fn cancelled_render_cannot_publish_or_abort_a_replacement() {
        let (owner, _, lease, response) = responded();
        let entered = Arc::new(Barrier::new(2));
        let resume = Arc::new(Barrier::new(2));
        let worker_owner = Arc::clone(&owner);
        let worker_entered = Arc::clone(&entered);
        let worker_resume = Arc::clone(&resume);
        let worker = thread::spawn(move || {
            render_response_with(
                &worker_owner,
                lease,
                response,
                |bytes, binding, authority| {
                    worker_entered.wait();
                    worker_resume.wait();
                    display::signing_response_display(bytes, binding, authority)
                },
            )
        });
        entered.wait();
        let replacement = {
            let mut current = owner.lock().unwrap();
            assert_eq!(
                current.abort_native(lease, Instant::now()),
                HazeNativeStatus::Ok
            );
            begin(&mut current, Instant::now()).1
        };
        resume.wait();
        assert!(matches!(
            worker.join().unwrap(),
            Err(HazeNativeStatus::InvalidLease)
        ));
        assert_eq!(
            owner
                .lock()
                .unwrap()
                .native_status(replacement, Instant::now()),
            HazeNativeStatus::Ok
        );
        assert_eq!(
            owner
                .lock()
                .unwrap()
                .abort_native(replacement, Instant::now()),
            HazeNativeStatus::Ok
        );
    }

    #[test]
    fn original_deadline_during_render_withholds_output() {
        let (owner, _, lease, response) = responded();
        let result = render_response_with(&owner, lease, response, |bytes, binding, authority| {
            let output = display::signing_response_display(bytes, binding, authority)?;
            let mut current = owner.lock().unwrap();
            let SessionState::Responded(pending) = &mut current.state else {
                panic!()
            };
            pending.opened_at = Instant::now() - SESSION_TIMEOUT;
            Ok(output)
        });
        assert!(matches!(result, Err(HazeNativeStatus::Expired)));
        assert!(matches!(owner.lock().unwrap().state, SessionState::Idle));
    }

    #[test]
    fn canonical_display_rejection_after_acceptance_retires_its_lease() {
        let mut current = SessionOwner::default();
        let (_, lease) = begin(&mut current, Instant::now());
        current
            .take_native_operation(lease, Instant::now())
            .unwrap();
        let invalid = Zeroizing::new(vec![0xa0]);
        current
            .commit_native_response(lease, Ok(invalid.clone()), Instant::now())
            .unwrap();
        let owner = Mutex::new(current);
        assert!(matches!(
            render_response_with(&owner, lease, invalid, display::signing_response_display),
            Err(HazeNativeStatus::ResponseLimit)
        ));
        assert!(matches!(owner.lock().unwrap().state, SessionState::Idle));
    }

    #[test]
    fn wrong_handle_preserves_review_but_each_wrong_binding_is_terminal() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let binding = reviewed(&mut owner, now);
        let mut wrong = binding;
        wrong.handle.bytes[0] ^= 1;
        assert!(matches!(
            owner.begin_native(wrong, now),
            Err(HazeNativeStatus::InvalidHandle)
        ));
        assert!(matches!(owner.state, SessionState::Reviewing(_)));
        for field in 0..3 {
            let mut owner = SessionOwner::default();
            let mut binding = reviewed(&mut owner, now);
            match field {
                0 => binding.request_digest[0] ^= 1,
                1 => binding.review_hash[0] ^= 1,
                _ => binding.effect_hash[0] ^= 1,
            }
            assert!(matches!(
                owner.begin_native(binding, now),
                Err(HazeNativeStatus::BindingMismatch)
            ));
            assert!(matches!(owner.state, SessionState::Idle));
        }
    }

    #[test]
    fn begin_is_exclusive_and_json_cannot_get_a_lease_or_authorize() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let (binding, lease) = begin(&mut owner, now);
        assert_eq!(owner.native_status(lease, now), HazeNativeStatus::Ok);
        assert!(matches!(
            owner.begin_native(binding, now),
            Err(HazeNativeStatus::Pending)
        ));
        for op in [
            "begin",
            "finish",
            "authorize",
            "sign",
            "seed",
            "nativebegin",
            "nativefinish",
        ] {
            assert_eq!(
                command(&mut owner, json!({"op": op}), now),
                json!({"ok":false,"error":"invalid_json"})
            );
        }
        assert_eq!(
            command(
                &mut owner,
                json!({"op":"review", "handle": hex::encode(binding.handle.bytes)}),
                now
            ),
            json!({"ok":false,"error":"invalid_handle"})
        );
        assert_eq!(
            command(
                &mut owner,
                json!({"op":"cancel", "handle": hex::encode(binding.handle.bytes)}),
                now
            ),
            json!({"ok":true})
        );
        assert_eq!(
            owner.native_status(lease, now),
            HazeNativeStatus::InvalidLease
        );
    }

    #[test]
    fn approval_and_signing_keep_the_original_scan_deadline() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let start = command(
            &mut owner,
            json!({
                "op":"scanbegin",
                "account":hex::encode(include_bytes!("../../../fixtures/native-vault/account-export.cbor")),
            }),
            now,
        );
        let message = Message::decode(include_bytes!(
            "../../../fixtures/native-vault/request.cbor"
        ))
        .unwrap();
        for fragment in haze_protocol::encode_ur_fragments(&message).unwrap() {
            command(
                &mut owner,
                json!({"op":"scanframe", "handle":start["handle"], "fragment":fragment}),
                now + Duration::from_secs(100),
            );
        }
        let SessionState::Reviewing(pending) = &owner.state else {
            panic!("review");
        };
        let (request_digest, review_hash, effect_hash) = pending.request.binding_bytes();
        let binding = HazeNativeBinding {
            handle: HazeNativeToken {
                bytes: pending.handle,
            },
            request_digest,
            review_hash,
            effect_hash,
        };
        let lease = owner
            .begin_native(binding, now + Duration::from_secs(110))
            .unwrap();
        assert_eq!(
            owner.native_status(lease, now + SESSION_TIMEOUT),
            HazeNativeStatus::Expired
        );
        assert!(matches!(owner.state, SessionState::Idle));
        assert!(matches!(
            owner.take_native_operation(lease, now + SESSION_TIMEOUT),
            Err(HazeNativeStatus::InvalidLease)
        ));
    }

    #[test]
    fn old_status_abort_and_finish_preserve_a_newer_operation() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let (_, old) = begin(&mut owner, now);
        assert_eq!(owner.abort_native(old, now), HazeNativeStatus::Ok);
        let (_, current) = begin(&mut owner, now);
        assert_eq!(
            owner.native_status(old, now),
            HazeNativeStatus::InvalidLease
        );
        assert_eq!(owner.abort_native(old, now), HazeNativeStatus::InvalidLease);
        assert!(matches!(
            owner.take_native_operation(old, now),
            Err(HazeNativeStatus::InvalidLease)
        ));
        assert_eq!(owner.native_status(current, now), HazeNativeStatus::Ok);
    }

    #[test]
    fn cancellation_or_reset_during_signing_withholds_late_output() {
        let now = Instant::now();
        for reset in [false, true] {
            let mut owner = SessionOwner::default();
            let (binding, lease) = begin(&mut owner, now);
            let operation = owner.take_native_operation(lease, now).unwrap();
            assert_eq!(owner.native_status(lease, now), HazeNativeStatus::Pending);
            let interrupt = if reset {
                json!({"op":"reset"})
            } else {
                json!({"op":"cancel", "handle":hex::encode(binding.handle.bytes)})
            };
            assert_eq!(command(&mut owner, interrupt, now), json!({"ok":true}));
            let (_, newer) = begin(&mut owner, now);
            let NativeSigningOperation::Ordinary(operation) = operation else {
                panic!("ordinary operation")
            };
            let response = synthetic_vault(true)
                .finish(operation, &lease.bytes)
                .unwrap();
            assert!(matches!(
                owner.commit_native_response(
                    lease,
                    Ok(Zeroizing::new(
                        Message::SigningResponse(response).encode().unwrap()
                    )),
                    now
                ),
                Err(HazeNativeStatus::InvalidLease)
            ));
            assert_eq!(owner.native_status(newer, now), HazeNativeStatus::Ok);
        }
    }

    #[test]
    fn multiple_recipient_cancellation_withholds_late_output_and_preserves_new_owner() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let (binding, _) = reviewed_multiple(&mut owner, now);
        let lease = owner.begin_native(binding, now).unwrap();
        let operation = owner.take_native_operation(lease, now).unwrap();
        assert_eq!(owner.native_status(lease, now), HazeNativeStatus::Pending);

        assert_eq!(
            command(
                &mut owner,
                json!({"op":"cancel", "handle":hex::encode(binding.handle.bytes)}),
                now,
            ),
            json!({"ok":true})
        );
        let (_, newer) = begin(&mut owner, now);
        let NativeSigningOperation::Ordinary(operation) = operation else {
            panic!("multiple-recipient operation")
        };
        let response = synthetic_vault(true)
            .finish(operation, &lease.bytes)
            .unwrap();
        assert!(matches!(
            owner.commit_native_response(
                lease,
                Ok(Zeroizing::new(
                    Message::SigningResponse(response).encode().unwrap()
                )),
                now,
            ),
            Err(HazeNativeStatus::InvalidLease)
        ));
        assert_eq!(owner.native_status(newer, now), HazeNativeStatus::Ok);
    }

    #[test]
    fn real_signing_outputs_cbor_once_and_wrong_account_is_terminal() {
        for correct in [false, true] {
            let now = Instant::now();
            let mut owner = SessionOwner::default();
            let (binding, lease) = begin(&mut owner, now);
            let owner = Mutex::new(owner);
            let result = finish_authenticated(&owner, lease, synthetic_payload(correct));
            if correct {
                let response = result.unwrap();
                let Message::SigningResponse(response) = Message::decode(&response).unwrap() else {
                    panic!("response");
                };
                assert_eq!(*response.request_digest.as_bytes(), binding.request_digest);
                assert_eq!(*response.review_hash.as_bytes(), binding.review_hash);
                assert!(!response.signatures.is_empty());
                assert!(matches!(
                    owner.lock().unwrap().state,
                    SessionState::Responded(_)
                ));
            } else {
                assert!(matches!(result, Err(HazeNativeStatus::SigningFailed)));
                assert!(matches!(owner.lock().unwrap().state, SessionState::Idle));
            }
            assert!(matches!(
                finish_authenticated(&owner, lease, synthetic_payload(true)),
                Err(HazeNativeStatus::InvalidLease)
            ));
        }
    }

    #[test]
    fn completed_response_discard_is_exact_and_cannot_clear_a_replacement() {
        let now = Instant::now();
        let mut state = SessionOwner::default();
        let (_, lease) = begin(&mut state, now);
        let owner = Mutex::new(state);
        assert!(finish_authenticated(&owner, lease, synthetic_payload(true)).is_ok());
        let mut owner = owner.lock().unwrap();
        let mut wrong = lease;
        wrong.bytes[0] ^= 1;
        assert_eq!(
            owner.abort_native(wrong, now),
            HazeNativeStatus::InvalidLease
        );
        assert!(matches!(owner.state, SessionState::Responded(_)));
        assert_eq!(
            owner.native_status(lease, now),
            HazeNativeStatus::InvalidLease
        );
        assert_eq!(owner.abort_native(lease, now), HazeNativeStatus::Ok);
        let (_, replacement) = begin(&mut owner, now);
        assert_eq!(
            owner.abort_native(lease, now),
            HazeNativeStatus::InvalidLease
        );
        assert_eq!(owner.native_status(replacement, now), HazeNativeStatus::Ok);
    }

    #[test]
    fn concurrent_completions_can_publish_only_one_response() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let (_, lease) = begin(&mut owner, now);
        let owner = Arc::new(Mutex::new(owner));
        let barrier = Arc::new(Barrier::new(3));
        let workers = (0..2)
            .map(|_| {
                let owner = Arc::clone(&owner);
                let barrier = Arc::clone(&barrier);
                thread::spawn(move || {
                    barrier.wait();
                    finish_authenticated(&owner, lease, synthetic_payload(true))
                })
            })
            .collect::<Vec<_>>();
        barrier.wait();
        let results = workers
            .into_iter()
            .map(|worker| worker.join().unwrap())
            .collect::<Vec<_>>();
        assert_eq!(results.iter().filter(|result| result.is_ok()).count(), 1);
        assert_eq!(
            results
                .iter()
                .filter(|result| matches!(result, Err(HazeNativeStatus::InvalidLease)))
                .count(),
            1
        );
    }

    #[test]
    fn timeout_and_response_packaging_failure_leave_no_reusable_operation() {
        let now = Instant::now();
        for timeout in [false, true] {
            let mut owner = SessionOwner::default();
            let (_, lease) = begin(&mut owner, now);
            let _operation = owner.take_native_operation(lease, now).unwrap();
            let completed = if timeout { now + SESSION_TIMEOUT } else { now };
            let response = if timeout {
                Ok(Zeroizing::new(vec![1]))
            } else {
                Err(HazeNativeStatus::ResponseLimit)
            };
            let expected = if timeout {
                HazeNativeStatus::Expired
            } else {
                HazeNativeStatus::ResponseLimit
            };
            assert!(
                matches!(owner.commit_native_response(lease, response, completed), Err(error) if error == expected)
            );
            assert!(matches!(owner.state, SessionState::Idle));
            assert_eq!(
                owner.native_status(lease, completed),
                HazeNativeStatus::InvalidLease
            );
        }
    }
}
