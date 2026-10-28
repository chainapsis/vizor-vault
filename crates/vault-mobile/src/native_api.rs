//! Fixed-layout native-only access to the same process-wide request owner.

use super::*;
use sha2::{Digest, Sha256};
use vault_core::native_operation::{
    BeginError, IndependentBatchReviewBinding, LinkedTexReviewBinding,
    NativeIndependentBatchOperation, NativeLinkedTexOperation, NativeOperation,
    NativeTransparentOperation, RecoveredNativeRequest, ReviewBinding,
    TransparentOperationReviewBinding,
};

const AUTHENTICATED_BYTES: usize = vault_core::native_vault::PAYLOAD_BYTES;
pub(super) const MAX_RESPONSE_DISPLAY_INPUT: usize = 1536;
pub(super) const MAX_TRANSPARENT_OPERATION_RESPONSE_DISPLAY_INPUT: usize = 8 * 1024;

pub(super) struct AuthorizingSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) lifetime: qr_lifetime::QrLifetime,
    pub(super) action_deadline: Instant,
    operation: NativeSigningOperation,
    binding: Zeroizing<NativeDisplayBinding>,
    authority: ResponseAuthority,
    viewing_generation: u64,
}

pub(super) struct SigningSession {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) lifetime: qr_lifetime::QrLifetime,
    pub(super) action_deadline: Instant,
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
    pub(super) lifetime: qr_lifetime::QrLifetime,
    lease: Zeroizing<[u8; HANDLE_BYTES]>,
    binding: Zeroizing<NativeDisplayBinding>,
    authority: ResponseAuthority,
    response_sha256: Zeroizing<[u8; 32]>,
    render_stage: RenderStage,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct ResponseAuthority {
    pub(super) profile: SigningProfile,
    pub(super) action_count: u32,
    pub(super) linked_funding_index: Option<u32>,
}

enum NativeSigningOperation {
    Ordinary(NativeOperation),
    IndependentBatch(NativeIndependentBatchOperation),
    LinkedTex(Box<NativeLinkedTexOperation>),
    TransparentOperation(Box<NativeTransparentOperation>, one_time_policy::Claim),
}

impl NativeSigningOperation {
    fn lease_bytes(&self) -> &[u8; HANDLE_BYTES] {
        match self {
            Self::Ordinary(operation) => operation.lease_bytes(),
            Self::IndependentBatch(operation) => operation.lease_bytes(),
            Self::LinkedTex(operation) => operation.lease_bytes(),
            Self::TransparentOperation(operation, _) => operation.lease_bytes(),
        }
    }

    fn matches_lease(&self, candidate: &[u8; HANDLE_BYTES]) -> bool {
        match self {
            Self::Ordinary(operation) => operation.matches_lease(candidate),
            Self::IndependentBatch(operation) => operation.matches_lease(candidate),
            Self::LinkedTex(operation) => operation.matches_lease(candidate),
            Self::TransparentOperation(operation, _) => operation.matches_lease(candidate),
        }
    }

    fn into_pending_request(self) -> PendingRequest {
        match self {
            Self::Ordinary(operation) => match operation.into_reviewed_request() {
                RecoveredNativeRequest::Ordinary(request) => PendingRequest::Ordinary(request),
                RecoveredNativeRequest::MultipleRecipient(request) => {
                    PendingRequest::MultipleRecipient(request)
                }
            },
            Self::IndependentBatch(operation) => {
                PendingRequest::IndependentBatch(operation.into_reviewed_request())
            }
            Self::LinkedTex(operation) => {
                PendingRequest::LinkedTex(Box::new(operation.into_reviewed_request()))
            }
            Self::TransparentOperation(operation, policy) => PendingRequest::TransparentOperation(
                Box::new(operation.into_reviewed_request()),
                policy,
            ),
        }
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct VaultNativeRollbackResult {
    pub status: VaultNativeStatus,
    pub lifetime_kind: u32,
    pub remaining_ms: u32,
}

impl VaultNativeRollbackResult {
    pub(crate) const fn failure(status: VaultNativeStatus) -> Self {
        Self {
            status,
            lifetime_kind: 0,
            remaining_ms: 0,
        }
    }
}

#[derive(Clone, Copy)]
pub(super) enum NativeDisplayBinding {
    Ordinary(VaultNativeBinding),
    IndependentBatch(VaultNativeBatchBinding),
    LinkedTex(VaultNativeLinkedTexBinding),
    TransparentOperation(VaultNativeTransparentOperationBinding),
}

impl Zeroize for NativeDisplayBinding {
    fn zeroize(&mut self) {
        match self {
            Self::Ordinary(binding) => binding.zeroize(),
            Self::IndependentBatch(binding) => binding.zeroize(),
            Self::LinkedTex(binding) => binding.zeroize(),
            Self::TransparentOperation(binding) => binding.zeroize(),
        }
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct VaultNativeToken {
    pub bytes: [u8; HANDLE_BYTES],
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct VaultNativeBinding {
    pub handle: VaultNativeToken,
    pub request_digest: [u8; 32],
    pub review_hash: [u8; 32],
    pub effect_hash: [u8; 32],
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct VaultNativeBatchBinding {
    pub handle: VaultNativeToken,
    pub batch_digest: [u8; 32],
    pub review_hash: [u8; 32],
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct VaultNativeLinkedTexBinding {
    pub handle: VaultNativeToken,
    pub linked_digest: [u8; 32],
    pub review_hash: [u8; 32],
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct VaultNativeTransparentOperationBinding {
    pub handle: VaultNativeToken,
    pub operation_digest: [u8; 32],
    pub review_hash: [u8; 32],
}

impl Zeroize for VaultNativeLinkedTexBinding {
    fn zeroize(&mut self) {
        self.handle.zeroize();
        self.linked_digest.zeroize();
        self.review_hash.zeroize();
    }
}

impl Zeroize for VaultNativeTransparentOperationBinding {
    fn zeroize(&mut self) {
        self.handle.zeroize();
        self.operation_digest.zeroize();
        self.review_hash.zeroize();
    }
}

impl Zeroize for VaultNativeToken {
    fn zeroize(&mut self) {
        self.bytes.zeroize();
    }
}

impl Zeroize for VaultNativeBinding {
    fn zeroize(&mut self) {
        self.handle.zeroize();
        self.request_digest.zeroize();
        self.review_hash.zeroize();
        self.effect_hash.zeroize();
    }
}

impl Zeroize for VaultNativeBatchBinding {
    fn zeroize(&mut self) {
        self.handle.zeroize();
        self.batch_digest.zeroize();
        self.review_hash.zeroize();
    }
}

#[repr(u32)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum VaultNativeStatus {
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
    /// A valid protected record for another network; never corrupt custody.
    NetworkMismatch = 11,
    /// A scan or keyless preflight exceeded a supported resource bound.
    ResourceLimit = 13,
    /// No process viewing identity has been installed.
    ViewingUnavailable = 14,
    /// The viewing generation or pending install has been retired.
    ViewingStale = 15,
    /// The two native passphrase entries differ after standard NFKD.
    PassphraseMismatch = 16,
    /// A dice mix has fewer than the required 50 physical rolls.
    InsufficientDiceRolls = 17,
    /// A dice mix has a face whose checked share exceeds 30 percent.
    BiasedDiceRolls = 18,
    /// A request contains a Sapling spend or output, which this signer rejects.
    UnsupportedSapling = 19,
    /// A NU7 transaction expires before its network activates NU7.
    ConsensusBranchExpiry = 20,
    /// Experimental one-time input verification is locally disabled.
    OneTimeAddressVerificationDisabled = 21,
    /// The scanned UR family is not a supported request.
    UnsupportedRequest = 22,
    /// The known request family uses an unsupported data version.
    UnsupportedVersion = 23,
}

#[repr(C)]
pub struct VaultNativeLeaseResult {
    pub status: VaultNativeStatus,
    pub lease: VaultNativeToken,
}

#[repr(C)]
pub struct VaultNativeFinishResult {
    pub status: VaultNativeStatus,
    pub response: VaultMobileBuffer,
}

#[repr(C)]
pub struct VaultNativeDisplayResult {
    pub status: VaultNativeStatus,
    pub display: VaultMobileBuffer,
    pub lifetime_kind: u32,
    pub remaining_ms: u32,
}

impl VaultNativeLeaseResult {
    pub(super) fn failure(status: VaultNativeStatus) -> Self {
        Self {
            status,
            lease: VaultNativeToken {
                bytes: [0; HANDLE_BYTES],
            },
        }
    }
}

pub(super) fn is_linked_tex_token(state: &SessionState, token: &[u8; HANDLE_BYTES]) -> bool {
    match state {
        SessionState::Reviewing(value) => {
            value.handle == *token && matches!(value.request, PendingRequest::LinkedTex(_))
        }
        SessionState::Authorizing(value) => {
            value.authority.profile == SigningProfile::LinkedTexV1
                && (value.handle == *token || value.operation.matches_lease(token))
        }
        SessionState::Signing(value) => {
            value.authority.profile == SigningProfile::LinkedTexV1
                && (value.handle == *token || *value.lease == *token)
        }
        SessionState::Responded(value) => {
            value.authority.profile == SigningProfile::LinkedTexV1
                && (value.handle == *token || *value.lease == *token)
        }
        _ => false,
    }
}

pub(super) fn is_transparent_operation_token(
    state: &SessionState,
    token: &[u8; HANDLE_BYTES],
) -> bool {
    match state {
        SessionState::Reviewing(value) => {
            value.handle == *token
                && matches!(value.request, PendingRequest::TransparentOperation(_, _))
        }
        SessionState::Authorizing(value) => {
            value.authority.profile == SigningProfile::TransparentOperationV1
                && (value.handle == *token || value.operation.matches_lease(token))
        }
        SessionState::Signing(value) => {
            value.authority.profile == SigningProfile::TransparentOperationV1
                && (value.handle == *token || *value.lease == *token)
        }
        SessionState::Responded(value) => {
            value.authority.profile == SigningProfile::TransparentOperationV1
                && (value.handle == *token || *value.lease == *token)
        }
        _ => false,
    }
}

pub(super) fn linked_tex_phase_snapshot(
    state: &SessionState,
    token: &[u8; HANDLE_BYTES],
    now: Instant,
) -> Option<(u32, u32, u32)> {
    if !is_linked_tex_token(state, token) && !is_transparent_operation_token(state, token) {
        return None;
    }
    let (phase, lifetime_kind, remaining_ms, matches) = match state {
        SessionState::Reviewing(value) => (
            5,
            value.lifetime.kind(),
            value.lifetime.remaining_ms_at(now),
            value.handle == *token,
        ),
        SessionState::Authorizing(value) => (
            6,
            qr_lifetime::QR_LIFETIME_TIMED,
            value
                .action_deadline
                .saturating_duration_since(now)
                .as_millis()
                .min(u128::from(u32::MAX)) as u32,
            value.operation.matches_lease(token),
        ),
        SessionState::Signing(value) => (
            7,
            qr_lifetime::QR_LIFETIME_TIMED,
            value
                .action_deadline
                .saturating_duration_since(now)
                .as_millis()
                .min(u128::from(u32::MAX)) as u32,
            *value.lease == *token,
        ),
        SessionState::Responded(value) => (
            8,
            value.lifetime.kind(),
            value.lifetime.remaining_ms_at(now),
            *value.lease == *token,
        ),
        _ => return None,
    };
    if !matches {
        return None;
    }
    Some((phase, lifetime_kind, remaining_ms))
}

impl VaultNativeFinishResult {
    pub(super) fn failure(status: VaultNativeStatus) -> Self {
        Self {
            status,
            response: VaultMobileBuffer::empty(),
        }
    }
}

impl SessionOwner {
    fn native_expiry(&mut self, now: Instant) -> Result<(), VaultNativeStatus> {
        if self.is_expired(now) {
            self.state = SessionState::Idle;
            Err(VaultNativeStatus::Expired)
        } else {
            Ok(())
        }
    }

    fn begin_native(
        &mut self,
        binding: VaultNativeBinding,
        now: Instant,
    ) -> Result<VaultNativeToken, VaultNativeStatus> {
        self.native_expiry(now)?;
        if matches!(
            self.state,
            SessionState::Authorizing(_) | SessionState::Signing(_)
        ) {
            return Err(VaultNativeStatus::Pending);
        }
        let SessionState::Reviewing(pending) = &self.state else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        if pending.handle != binding.handle.bytes {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        let SessionState::Reviewing(pending) =
            std::mem::replace(&mut self.state, SessionState::Idle)
        else {
            unreachable!("review state checked above");
        };
        let authority = ResponseAuthority {
            profile: pending.request.profile(),
            action_count: pending.request.action_count(),
            linked_funding_index: None,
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
            PendingRequest::IndependentBatch(_)
            | PendingRequest::LinkedTex(_)
            | PendingRequest::TransparentOperation(_, _) => Err(BeginError::BindingMismatch),
        }
        .map_err(|error| match error {
            BeginError::BindingMismatch => VaultNativeStatus::BindingMismatch,
            BeginError::EntropyUnavailable => VaultNativeStatus::Unavailable,
        })
        .map(NativeSigningOperation::Ordinary)?;
        let lease = VaultNativeToken {
            bytes: *operation.lease_bytes(),
        };
        self.state = SessionState::Authorizing(AuthorizingSession {
            handle: pending.handle,
            lifetime: pending.lifetime,
            action_deadline: pending.lifetime.bounded_action_deadline(SESSION_TIMEOUT)?,
            operation,
            binding: Zeroizing::new(NativeDisplayBinding::Ordinary(binding)),
            authority,
            viewing_generation: pending.viewing_generation,
        });
        Ok(lease)
    }

    fn begin_native_independent_batch(
        &mut self,
        binding: VaultNativeBatchBinding,
        now: Instant,
    ) -> Result<VaultNativeToken, VaultNativeStatus> {
        self.native_expiry(now)?;
        if matches!(
            self.state,
            SessionState::Authorizing(_) | SessionState::Signing(_)
        ) {
            return Err(VaultNativeStatus::Pending);
        }
        let SessionState::Reviewing(pending) = &self.state else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        if pending.handle != binding.handle.bytes {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        let SessionState::Reviewing(pending) =
            std::mem::replace(&mut self.state, SessionState::Idle)
        else {
            unreachable!("review state checked above");
        };
        let PendingRequest::IndependentBatch(request) = pending.request else {
            return Err(VaultNativeStatus::BindingMismatch);
        };
        let authority = ResponseAuthority {
            profile: SigningProfile::IndependentTransactionBatchV1,
            action_count: request.review().items.len() as u32,
            linked_funding_index: None,
        };
        let operation = NativeIndependentBatchOperation::begin(
            request,
            IndependentBatchReviewBinding::from_bytes(binding.batch_digest, binding.review_hash),
        )
        .map_err(|error| match error {
            BeginError::BindingMismatch => VaultNativeStatus::BindingMismatch,
            BeginError::EntropyUnavailable => VaultNativeStatus::Unavailable,
        })?;
        let lease = VaultNativeToken {
            bytes: *operation.lease_bytes(),
        };
        self.state = SessionState::Authorizing(AuthorizingSession {
            handle: pending.handle,
            lifetime: pending.lifetime,
            action_deadline: pending.lifetime.bounded_action_deadline(SESSION_TIMEOUT)?,
            operation: NativeSigningOperation::IndependentBatch(operation),
            binding: Zeroizing::new(NativeDisplayBinding::IndependentBatch(binding)),
            authority,
            viewing_generation: pending.viewing_generation,
        });
        Ok(lease)
    }

    fn begin_native_linked_tex(
        &mut self,
        binding: VaultNativeLinkedTexBinding,
        now: Instant,
    ) -> Result<VaultNativeToken, VaultNativeStatus> {
        self.native_expiry(now)?;
        if matches!(
            self.state,
            SessionState::Authorizing(_) | SessionState::Signing(_)
        ) {
            return Err(VaultNativeStatus::Pending);
        }
        let SessionState::Reviewing(pending) = &self.state else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        if pending.handle != binding.handle.bytes {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        let SessionState::Reviewing(pending) =
            std::mem::replace(&mut self.state, SessionState::Idle)
        else {
            unreachable!("review state checked above");
        };
        let PendingRequest::LinkedTex(request) = pending.request else {
            return Err(VaultNativeStatus::BindingMismatch);
        };
        let [funding_signature] = request.required_funding_signatures() else {
            return Err(VaultNativeStatus::BindingMismatch);
        };
        if funding_signature.pool != vault_protocol::PoolId::Ironwood {
            return Err(VaultNativeStatus::BindingMismatch);
        }
        let authority = ResponseAuthority {
            profile: SigningProfile::LinkedTexV1,
            action_count: 2,
            linked_funding_index: Some(funding_signature.action_index),
        };
        let operation = NativeLinkedTexOperation::begin(
            *request,
            LinkedTexReviewBinding::from_bytes(binding.linked_digest, binding.review_hash),
        )
        .map_err(|error| match error {
            BeginError::BindingMismatch => VaultNativeStatus::BindingMismatch,
            BeginError::EntropyUnavailable => VaultNativeStatus::Unavailable,
        })?;
        let lease = VaultNativeToken {
            bytes: *operation.lease_bytes(),
        };
        self.state = SessionState::Authorizing(AuthorizingSession {
            handle: pending.handle,
            lifetime: pending.lifetime,
            action_deadline: pending.lifetime.bounded_action_deadline(SESSION_TIMEOUT)?,
            operation: NativeSigningOperation::LinkedTex(Box::new(operation)),
            binding: Zeroizing::new(NativeDisplayBinding::LinkedTex(binding)),
            authority,
            viewing_generation: pending.viewing_generation,
        });
        Ok(lease)
    }

    fn begin_native_transparent_operation(
        &mut self,
        binding: VaultNativeTransparentOperationBinding,
        now: Instant,
    ) -> Result<VaultNativeToken, VaultNativeStatus> {
        self.native_expiry(now)?;
        if matches!(
            self.state,
            SessionState::Authorizing(_) | SessionState::Signing(_)
        ) {
            return Err(VaultNativeStatus::Pending);
        }
        let SessionState::Reviewing(pending) = &self.state else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        if pending.handle != binding.handle.bytes {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        let SessionState::Reviewing(pending) =
            std::mem::replace(&mut self.state, SessionState::Idle)
        else {
            unreachable!("review state checked above");
        };
        let PendingRequest::TransparentOperation(request, policy) = pending.request else {
            return Err(VaultNativeStatus::BindingMismatch);
        };
        policy.check()?;
        let authority = ResponseAuthority {
            profile: SigningProfile::TransparentOperationV1,
            action_count: request.members().len() as u32,
            linked_funding_index: None,
        };
        let operation = NativeTransparentOperation::begin(
            *request,
            TransparentOperationReviewBinding::from_bytes(
                binding.operation_digest,
                binding.review_hash,
            ),
        )
        .map_err(|error| match error {
            BeginError::BindingMismatch => VaultNativeStatus::BindingMismatch,
            BeginError::EntropyUnavailable => VaultNativeStatus::Unavailable,
        })?;
        let lease = VaultNativeToken {
            bytes: *operation.lease_bytes(),
        };
        self.state = SessionState::Authorizing(AuthorizingSession {
            handle: pending.handle,
            lifetime: pending.lifetime,
            action_deadline: pending.lifetime.bounded_action_deadline(SESSION_TIMEOUT)?,
            operation: NativeSigningOperation::TransparentOperation(Box::new(operation), policy),
            binding: Zeroizing::new(NativeDisplayBinding::TransparentOperation(binding)),
            authority,
            viewing_generation: pending.viewing_generation,
        });
        Ok(lease)
    }

    fn matches_native_lease(&self, lease: VaultNativeToken) -> bool {
        match &self.state {
            SessionState::Authorizing(pending) => pending.operation.matches_lease(&lease.bytes),
            SessionState::Signing(pending) => *pending.lease == lease.bytes,
            _ => false,
        }
    }

    fn native_status(&mut self, lease: VaultNativeToken, now: Instant) -> VaultNativeStatus {
        if let Err(error) = self.native_expiry(now) {
            return error;
        }
        if !self.matches_native_lease(lease) {
            return VaultNativeStatus::InvalidLease;
        }
        if matches!(self.state, SessionState::Signing(_)) {
            VaultNativeStatus::Pending
        } else {
            VaultNativeStatus::Ok
        }
    }

    fn rollback_native(
        &mut self,
        lease: VaultNativeToken,
        now: Instant,
    ) -> VaultNativeRollbackResult {
        if let Err(status) = self.native_expiry(now) {
            return VaultNativeRollbackResult::failure(status);
        }
        let SessionState::Authorizing(pending) = &self.state else {
            return VaultNativeRollbackResult::failure(VaultNativeStatus::InvalidLease);
        };
        if !pending.operation.matches_lease(&lease.bytes) {
            return VaultNativeRollbackResult::failure(VaultNativeStatus::InvalidLease);
        }
        let SessionState::Authorizing(pending) =
            std::mem::replace(&mut self.state, SessionState::Idle)
        else {
            unreachable!("authorizing state checked above")
        };
        let lifetime = pending.lifetime;
        self.state = SessionState::Reviewing(PendingSession {
            handle: pending.handle,
            lifetime,
            viewing_generation: pending.viewing_generation,
            request: pending.operation.into_pending_request(),
        });
        VaultNativeRollbackResult {
            status: VaultNativeStatus::Ok,
            lifetime_kind: lifetime.kind(),
            remaining_ms: lifetime.remaining_ms_at(now),
        }
    }

    fn abort_native(&mut self, lease: VaultNativeToken, now: Instant) -> VaultNativeStatus {
        if let Err(error) = self.native_expiry(now) {
            return error;
        }
        let responded = matches!(&self.state, SessionState::Responded(pending) if *pending.lease == lease.bytes);
        if !self.matches_native_lease(lease) && !responded {
            return VaultNativeStatus::InvalidLease;
        }
        self.state = SessionState::Idle;
        VaultNativeStatus::Ok
    }

    fn native_viewing_generation(
        &mut self,
        lease: VaultNativeToken,
        now: Instant,
    ) -> Result<u64, VaultNativeStatus> {
        self.native_expiry(now)?;
        let SessionState::Authorizing(pending) = &self.state else {
            return Err(VaultNativeStatus::InvalidLease);
        };
        if !pending.operation.matches_lease(&lease.bytes) {
            return Err(VaultNativeStatus::InvalidLease);
        }
        Ok(pending.viewing_generation)
    }

    fn take_native_operation(
        &mut self,
        lease: VaultNativeToken,
        now: Instant,
    ) -> Result<NativeSigningOperation, VaultNativeStatus> {
        self.native_expiry(now)?;
        let SessionState::Authorizing(pending) = &self.state else {
            return Err(VaultNativeStatus::InvalidLease);
        };
        if !pending.operation.matches_lease(&lease.bytes) {
            return Err(VaultNativeStatus::InvalidLease);
        }
        let SessionState::Authorizing(pending) =
            std::mem::replace(&mut self.state, SessionState::Idle)
        else {
            unreachable!("authorizing state checked above");
        };
        self.state = SessionState::Signing(SigningSession {
            handle: pending.handle,
            lifetime: pending.lifetime,
            action_deadline: pending.action_deadline,
            lease: Zeroizing::new(lease.bytes),
            binding: pending.binding,
            authority: pending.authority,
        });
        Ok(pending.operation)
    }

    fn commit_native_response(
        &mut self,
        lease: VaultNativeToken,
        response: Result<Zeroizing<Vec<u8>>, VaultNativeStatus>,
        now: Instant,
    ) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
        self.native_expiry(now)?;
        let SessionState::Signing(pending) = &self.state else {
            return Err(VaultNativeStatus::InvalidLease);
        };
        if *pending.lease != lease.bytes {
            return Err(VaultNativeStatus::InvalidLease);
        }
        let SessionState::Signing(pending) = std::mem::replace(&mut self.state, SessionState::Idle)
        else {
            unreachable!("signing state checked above");
        };
        let response = response?;
        if response.is_empty() || response.len() > MAX_OUTPUT_BYTES {
            return Err(VaultNativeStatus::ResponseLimit);
        }
        self.state = SessionState::Responded(RespondedSession {
            handle: pending.handle,
            lifetime: pending.lifetime,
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
        lease: VaultNativeToken,
        response_sha256: &[u8; 32],
        now: Instant,
    ) -> Result<(Zeroizing<NativeDisplayBinding>, ResponseAuthority), VaultNativeStatus> {
        self.native_expiry(now)?;
        let SessionState::Responded(pending) = &mut self.state else {
            return Err(VaultNativeStatus::InvalidLease);
        };
        if *pending.lease != lease.bytes {
            return Err(VaultNativeStatus::InvalidLease);
        }
        if pending.render_stage != RenderStage::Ready {
            return Err(if pending.render_stage == RenderStage::Rendering {
                VaultNativeStatus::Pending
            } else {
                VaultNativeStatus::InvalidLease
            });
        }
        if *pending.response_sha256 != *response_sha256 {
            return Err(VaultNativeStatus::BindingMismatch);
        }
        pending.render_stage = RenderStage::Rendering;
        Ok((Zeroizing::new(*pending.binding), pending.authority))
    }

    fn response_lifetime(
        &mut self,
        lease: VaultNativeToken,
        now: Instant,
    ) -> Result<qr_lifetime::QrLifetime, VaultNativeStatus> {
        self.native_expiry(now)?;
        let SessionState::Responded(pending) = &self.state else {
            return Err(VaultNativeStatus::InvalidLease);
        };
        if *pending.lease != lease.bytes {
            return Err(VaultNativeStatus::InvalidLease);
        }
        Ok(pending.lifetime)
    }

    fn commit_response_display(
        &mut self,
        lease: VaultNativeToken,
        now: Instant,
    ) -> Result<(), VaultNativeStatus> {
        self.native_expiry(now)?;
        let SessionState::Responded(pending) = &mut self.state else {
            return Err(VaultNativeStatus::InvalidLease);
        };
        if *pending.lease != lease.bytes || pending.render_stage != RenderStage::Rendering {
            return Err(VaultNativeStatus::InvalidLease);
        }
        pending.render_stage = RenderStage::Rendered;
        Ok(())
    }
}

fn render_response_with(
    owner: &Mutex<SessionOwner>,
    lease: VaultNativeToken,
    mut response: Zeroizing<Vec<u8>>,
    render: impl FnOnce(&[u8], &NativeDisplayBinding, ResponseAuthority) -> Result<Vec<u8>, StableError>,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    let input_limit = owner
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)
        .map(|owner| match &owner.state {
            SessionState::Responded(value)
                if *value.lease == lease.bytes
                    && value.authority.profile == SigningProfile::TransparentOperationV1 =>
            {
                MAX_TRANSPARENT_OPERATION_RESPONSE_DISPLAY_INPUT
            }
            _ => MAX_RESPONSE_DISPLAY_INPUT,
        })?;
    if response.is_empty() || response.len() > input_limit {
        return Err(VaultNativeStatus::ResponseLimit);
    }
    let mut accepted = false;
    let result = catch_unwind(AssertUnwindSafe(|| {
        let fingerprint = Zeroizing::new(Sha256::digest(response.as_slice()).into());
        let (binding, authority) = owner
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?
            .begin_response_display(lease, &fingerprint, Instant::now())?;
        accepted = true;
        // QR construction never holds the owner lock or a protected seed.
        let output = render(&response, &binding, authority).map(Zeroizing::new);
        response.zeroize();
        let output = output.map_err(|error| match error {
            StableError::TransportLimit => VaultNativeStatus::ResourceLimit,
            _ => VaultNativeStatus::ResponseLimit,
        })?;
        let output_limit = if authority.profile == SigningProfile::TransparentOperationV1 {
            display::MAX_TRANSPARENT_OPERATION_DISPLAY_BYTES
        } else {
            display::MAX_DISPLAY_BYTES
        };
        if output.is_empty() || output.len() > output_limit {
            return Err(VaultNativeStatus::ResponseLimit);
        }
        owner
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?
            .commit_response_display(lease, Instant::now())?;
        Ok(output)
    }))
    .unwrap_or(Err(VaultNativeStatus::Internal));
    if accepted && result.is_err() {
        let _ = owner
            .lock()
            .map(|mut owner| owner.abort_native(lease, Instant::now()));
    }
    result
}

pub(super) fn render_response_guarded(
    lease: VaultNativeToken,
    response: Zeroizing<Vec<u8>>,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    let owner = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
    render_response_with(owner, lease, response, display::signing_response_display)
}

/// Converts the exact completed response once, without signing or key access.
/// Pre-admission failures preserve the owner; accepted conversion failures abort
/// only this lease. The original request deadline also bounds conversion.
///
/// # Safety
/// `input` must remain valid, readable, and unchanged for `len` bytes during
/// this call, with no concurrent mutation. The native caller owns and erases
/// the original CBOR after conversion, including errors.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_native_render_response(
    lease: VaultNativeToken,
    input: *const u8,
    len: usize,
) -> VaultNativeDisplayResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len == 0 {
            return Err(VaultNativeStatus::InvalidInput);
        }
        if len > MAX_TRANSPARENT_OPERATION_RESPONSE_DISPLAY_INPUT {
            return Err(VaultNativeStatus::ResponseLimit);
        }
        // SAFETY: Bounds were checked above, and the caller contract keeps this
        // borrowed region valid and unchanged without concurrent mutation.
        let response = Zeroizing::new(unsafe { std::slice::from_raw_parts(input, len) }.to_vec());
        let lifetime = with_owner(|owner| owner.response_lifetime(lease, Instant::now()))??;
        render_response_guarded(lease, response).map(|display| (display, lifetime))
    }))
    .unwrap_or(Err(VaultNativeStatus::Internal));
    match result {
        Ok((mut display, lifetime)) => VaultNativeDisplayResult {
            status: VaultNativeStatus::Ok,
            display: into_buffer(std::mem::take(&mut *display)),
            lifetime_kind: lifetime.kind(),
            remaining_ms: lifetime.remaining_ms(),
        },
        Err(status) => VaultNativeDisplayResult {
            status,
            display: VaultMobileBuffer::empty(),
            lifetime_kind: 0,
            remaining_ms: 0,
        },
    }
}

pub(super) fn with_owner<T>(
    f: impl FnOnce(&mut SessionOwner) -> T,
) -> Result<T, VaultNativeStatus> {
    let owner = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
    let mut owner = owner.lock().map_err(|_| VaultNativeStatus::Internal)?;
    Ok(f(&mut owner))
}

fn begin_with_viewing_generation(
    handle: VaultNativeToken,
    begin: impl FnOnce(&mut SessionOwner) -> Result<VaultNativeToken, VaultNativeStatus>,
) -> Result<VaultNativeToken, VaultNativeStatus> {
    let generation = with_owner(|owner| match &owner.state {
        SessionState::Reviewing(pending) if pending.handle == handle.bytes => {
            Ok(pending.viewing_generation)
        }
        SessionState::Authorizing(_) | SessionState::Signing(_) => Err(VaultNativeStatus::Pending),
        _ => Err(VaultNativeStatus::InvalidHandle),
    })??;
    viewing_api::with_publication_fence(generation, |owner, current| {
        if !current {
            if matches!(&owner.state, SessionState::Reviewing(pending)
                if pending.handle == handle.bytes)
            {
                owner.state = SessionState::Idle;
            }
            return Err(VaultNativeStatus::ViewingStale);
        }
        begin(owner)
    })?
}

/// Exact request-handle cancellation; it never resets a replacement owner.
#[unsafe(no_mangle)]
pub extern "C" fn vault_native_cancel_handle(handle: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(|| {
        with_owner(
            |owner| match owner.cancel_handle(handle.bytes, Instant::now()) {
                Ok(()) => VaultNativeStatus::Ok,
                Err(StableError::SessionExpired) => VaultNativeStatus::Expired,
                Err(StableError::InvalidHandle) => VaultNativeStatus::InvalidHandle,
                Err(_) => VaultNativeStatus::Internal,
            },
        )
        .unwrap_or(VaultNativeStatus::Internal)
    })
    .unwrap_or(VaultNativeStatus::Internal)
}

fn finish_authenticated(
    owner: &Mutex<SessionOwner>,
    lease: VaultNativeToken,
    authenticated: Zeroizing<Vec<u8>>,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    let generation = owner
        .lock()
        .map_err(|_| VaultNativeStatus::Internal)?
        .native_viewing_generation(lease, Instant::now())?;
    let (authorization, operation) =
        viewing_api::take_selected_authorization_for(owner, generation, |owner| {
            owner.take_native_operation(lease, Instant::now())
        })?;
    // This local is declared after the authorization claim so every later
    // early return erases the Rust-owned protected record before releasing the
    // selected hidden authorization it was checked against.
    let mut authenticated = authenticated;
    let operation = operation?;
    let policy = match &operation {
        NativeSigningOperation::TransparentOperation(_, policy) => Some(*policy),
        _ => None,
    };
    if let NativeSigningOperation::TransparentOperation(_, policy) = &operation
        && let Err(status) = policy.check()
    {
        authenticated.zeroize();
        let _ = owner
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?
            .abort_native(lease, Instant::now());
        return Err(status);
    }
    let material = match vault_api::selected_material(&authenticated) {
        Ok(material) => material,
        Err(status) => {
            authenticated.zeroize();
            let aborted = owner
                .lock()
                .map_err(|_| VaultNativeStatus::Internal)?
                .abort_native(lease, Instant::now());
            return Err(if aborted == VaultNativeStatus::Ok {
                status
            } else {
                aborted
            });
        }
    };
    let fresh_identity = match authorization.passphrase() {
        Some(passphrase) => material.process_viewing_identity_with_passphrase(passphrase),
        None => material.process_viewing_identity(),
    };
    let fresh_identity = match fresh_identity {
        Ok(identity) => identity,
        Err(_) => {
            drop(material);
            authenticated.zeroize();
            let aborted = owner
                .lock()
                .map_err(|_| VaultNativeStatus::Internal)?
                .abort_native(lease, Instant::now());
            return Err(if aborted == VaultNativeStatus::Ok {
                VaultNativeStatus::SigningFailed
            } else {
                aborted
            });
        }
    };
    if !authorization.matches_identity(&fresh_identity) {
        drop(material);
        authenticated.zeroize();
        let aborted = owner
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?
            .abort_native(lease, Instant::now());
        return Err(if aborted == VaultNativeStatus::Ok {
            VaultNativeStatus::BindingMismatch
        } else {
            aborted
        });
    }
    if !viewing_api::selected_authorization_is_current(&authorization)? {
        drop(material);
        authenticated.zeroize();
        let _ = owner
            .lock()
            .map_err(|_| VaultNativeStatus::Internal)?
            .abort_native(lease, Instant::now());
        return Err(VaultNativeStatus::ViewingStale);
    }
    // Signing does not hold the owner lock: background/reset can invalidate it.
    let response = match (operation, authorization.passphrase()) {
        (NativeSigningOperation::Ordinary(operation), Some(passphrase)) => material
            .finish_with_passphrase(operation, &lease.bytes, passphrase)
            .map(Message::SigningResponse),
        (NativeSigningOperation::IndependentBatch(operation), Some(passphrase)) => material
            .finish_independent_batch_with_passphrase(operation, &lease.bytes, passphrase)
            .map(Message::IndependentBatchResponse),
        (NativeSigningOperation::LinkedTex(operation), Some(passphrase)) => material
            .finish_linked_tex_with_passphrase(*operation, &lease.bytes, passphrase)
            .map(|response| Message::LinkedTexResponse(Box::new(response))),
        (NativeSigningOperation::TransparentOperation(operation, _), Some(passphrase)) => material
            .finish_transparent_operation_with_passphrase(*operation, &lease.bytes, passphrase)
            .map(|response| Message::TransparentOperationResponse(Box::new(response))),
        (NativeSigningOperation::Ordinary(operation), None) => material
            .finish(operation, &lease.bytes)
            .map(Message::SigningResponse),
        (NativeSigningOperation::IndependentBatch(operation), None) => material
            .finish_independent_batch(operation, &lease.bytes)
            .map(Message::IndependentBatchResponse),
        (NativeSigningOperation::LinkedTex(operation), None) => material
            .finish_linked_tex(*operation, &lease.bytes)
            .map(|response| Message::LinkedTexResponse(Box::new(response))),
        (NativeSigningOperation::TransparentOperation(operation, _), None) => material
            .finish_transparent_operation(*operation, &lease.bytes)
            .map(|response| Message::TransparentOperationResponse(Box::new(response))),
    };
    drop(material);
    authenticated.zeroize();
    let encoded = response
        .map_err(|_| VaultNativeStatus::SigningFailed)
        .and_then(|response| {
            response
                .encode()
                .map(Zeroizing::new)
                .map_err(|_| VaultNativeStatus::ResponseLimit)
        });
    viewing_api::publish_selected_authorization_for(owner, &authorization, |owner, current| {
        if let Some(policy) = policy
            && let Err(status) = policy.check()
        {
            let _ = owner.abort_native(lease, Instant::now());
            return Err(status);
        }
        if !current {
            let _ = owner.abort_native(lease, Instant::now());
            return Err(VaultNativeStatus::ViewingStale);
        }
        owner.commit_native_response(lease, encoded, Instant::now())
    })?
}

pub(super) fn finish_guarded(
    lease: VaultNativeToken,
    authenticated: Zeroizing<Vec<u8>>,
) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    let result = catch_unwind(AssertUnwindSafe(|| {
        let owner = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        finish_authenticated(owner, lease, authenticated)
    }));
    result.unwrap_or_else(|_| {
        let _ = with_owner(|owner| owner.abort_native(lease, Instant::now()));
        Err(VaultNativeStatus::Internal)
    })
}

/// Begins the native operation for the exact review after deliberate approval.
/// Native callers capture these bindings from the authoritative Rust review.
#[unsafe(no_mangle)]
pub extern "C" fn vault_native_begin(binding: VaultNativeBinding) -> VaultNativeLeaseResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| {
        begin_with_viewing_generation(binding.handle, |owner| {
            owner.begin_native(binding, Instant::now())
        })
    }));
    match result {
        Ok(Ok(lease)) => VaultNativeLeaseResult {
            status: VaultNativeStatus::Ok,
            lease,
        },
        Ok(Err(status)) => VaultNativeLeaseResult::failure(status),
        Err(_) => VaultNativeLeaseResult::failure(VaultNativeStatus::Internal),
    }
}

/// Begins authorization for the exact complete independent transaction batch.
/// This cannot accept ordinary or multiple-recipient review state.
#[unsafe(no_mangle)]
pub extern "C" fn vault_native_begin_independent_batch(
    binding: VaultNativeBatchBinding,
) -> VaultNativeLeaseResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| {
        begin_with_viewing_generation(binding.handle, |owner| {
            owner.begin_native_independent_batch(binding, Instant::now())
        })
    }));
    match result {
        Ok(Ok(lease)) => VaultNativeLeaseResult {
            status: VaultNativeStatus::Ok,
            lease,
        },
        Ok(Err(status)) => VaultNativeLeaseResult::failure(status),
        Err(_) => VaultNativeLeaseResult::failure(VaultNativeStatus::Internal),
    }
}

/// Begins authorization for exactly one complete linked TEX pair.
#[unsafe(no_mangle)]
pub extern "C" fn vault_native_begin_linked_tex(
    binding: VaultNativeLinkedTexBinding,
) -> VaultNativeLeaseResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| {
        begin_with_viewing_generation(binding.handle, |owner| {
            owner.begin_native_linked_tex(binding, Instant::now())
        })
    }));
    match result {
        Ok(Ok(lease)) => VaultNativeLeaseResult {
            status: VaultNativeStatus::Ok,
            lease,
        },
        Ok(Err(status)) => VaultNativeLeaseResult::failure(status),
        Err(_) => VaultNativeLeaseResult::failure(VaultNativeStatus::Internal),
    }
}

/// Begins authorization for one complete general transparent operation.
#[unsafe(no_mangle)]
pub extern "C" fn vault_native_begin_transparent_operation(
    binding: VaultNativeTransparentOperationBinding,
) -> VaultNativeLeaseResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| {
        begin_with_viewing_generation(binding.handle, |owner| {
            owner.begin_native_transparent_operation(binding, Instant::now())
        })
    }));
    match result {
        Ok(Ok(lease)) => VaultNativeLeaseResult {
            status: VaultNativeStatus::Ok,
            lease,
        },
        Ok(Err(status)) => VaultNativeLeaseResult::failure(status),
        Err(_) => VaultNativeLeaseResult::failure(VaultNativeStatus::Internal),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_native_status(lease: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(AssertUnwindSafe(|| {
        with_owner(|owner| owner.native_status(lease, Instant::now()))
            .unwrap_or(VaultNativeStatus::Internal)
    }))
    .unwrap_or(VaultNativeStatus::Internal)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_native_rollback(lease: VaultNativeToken) -> VaultNativeRollbackResult {
    let _network_entry = crate::network_api::entry();
    catch_unwind(AssertUnwindSafe(|| {
        with_owner(|owner| owner.rollback_native(lease, Instant::now()))
            .unwrap_or_else(VaultNativeRollbackResult::failure)
    }))
    .unwrap_or_else(|_| VaultNativeRollbackResult::failure(VaultNativeStatus::Internal))
}

/// Reasons: 1 = user cancellation, 2 = access denied, 3 = unavailable access.
/// No success reason exists; only protected retrieval can reach native finish.
/// Also discards the exact completed response lease without granting reuse.
#[unsafe(no_mangle)]
pub extern "C" fn vault_native_abort(lease: VaultNativeToken, reason: u32) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    if !(1..=3).contains(&reason) {
        return VaultNativeStatus::InvalidInput;
    }
    catch_unwind(AssertUnwindSafe(|| {
        with_owner(|owner| owner.abort_native(lease, Instant::now()))
            .unwrap_or(VaultNativeStatus::Internal)
    }))
    .unwrap_or(VaultNativeStatus::Internal)
}

/// Consumes the matching native operation using protected-retrieval bytes.
/// Returns canonical protocol CBOR, never a JSON success callback.
///
/// # Safety
/// `input` must remain valid, readable, and unchanged for `len` bytes during
/// this call, with no concurrent mutation. The caller retains ownership and
/// must clear its plaintext as soon as the call returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_native_finish(
    lease: VaultNativeToken,
    input: *const u8,
    len: usize,
) -> VaultNativeFinishResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| {
        if input.is_null() || len != AUTHENTICATED_BYTES {
            let _ = with_owner(|owner| owner.abort_native(lease, Instant::now()));
            return Err(VaultNativeStatus::InvalidInput);
        }
        // SAFETY: The exact length was checked above, and the caller contract
        // keeps this region valid and unchanged without concurrent mutation.
        let borrowed = unsafe { std::slice::from_raw_parts(input, len) };
        let authenticated = Zeroizing::new(borrowed.to_vec());
        finish_guarded(lease, authenticated)
    }));
    match result {
        Ok(Ok(mut response)) => VaultNativeFinishResult {
            status: VaultNativeStatus::Ok,
            response: into_buffer(std::mem::take(&mut *response)),
        },
        Ok(Err(status)) => VaultNativeFinishResult::failure(status),
        Err(_) => {
            let _ = with_owner(|owner| owner.abort_native(lease, Instant::now()));
            VaultNativeFinishResult::failure(VaultNativeStatus::Internal)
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
    use vault_protocol::{RequestId, ReviewHash, SigningRequest};

    /// The public synthetic vault encoded for this build's network, the form
    /// fresh custody records take on the device.
    fn synthetic_vault(correct: bool) -> vault_core::native_vault::VaultMaterial {
        synthetic_vault_for(correct, selected_network())
    }

    fn synthetic_vault_for(
        correct: bool,
        network: NetworkId,
    ) -> vault_core::native_vault::VaultMaterial {
        use vault_core::native_vault::{VaultDraft, WORD_COUNT};
        let draft = if correct {
            let mut words = Zeroizing::new([0; WORD_COUNT]);
            words[23] = 102;
            VaultDraft::restore_for_network(words.as_slice(), network).unwrap()
        } else {
            VaultDraft::generate_for_network(network).unwrap()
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

    fn open_hidden_context(payload: &[u8], first: &[u8], confirmation: &[u8]) -> VaultNativeToken {
        crate::install_viewing_for_test(payload);
        let begun = crate::vault_passphrase_context_begin();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        let first_ptr = if first.is_empty() {
            std::ptr::null()
        } else {
            first.as_ptr()
        };
        let confirmation_ptr = if confirmation.is_empty() {
            std::ptr::null()
        } else {
            confirmation.as_ptr()
        };
        assert_eq!(
            unsafe {
                crate::vault_passphrase_context_submit(
                    begun.context,
                    first_ptr,
                    first.len(),
                    confirmation_ptr,
                    confirmation.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            unsafe {
                crate::vault_custody_passphrase_context_prepare(
                    begun.context,
                    payload.as_ptr(),
                    payload.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            crate::vault_passphrase_context_commit(begun.context),
            VaultNativeStatus::Ok
        );
        begun.context
    }

    fn ordinary_wires() -> &'static (Vec<u8>, Vec<u8>) {
        crate::tests::selected_vault_wires()
    }

    fn command(owner: &mut SessionOwner, command: Value, now: Instant) -> Value {
        serde_json::from_slice(&dispatch_with_owner(
            owner,
            &serde_json::to_vec(&command).unwrap(),
            now,
        ))
        .unwrap()
    }

    fn reviewed(owner: &mut SessionOwner, now: Instant) -> VaultNativeBinding {
        let (account, request) = ordinary_wires();
        let value = command(
            owner,
            json!({
                "op": "open",
                "account": hex::encode(account),
                "request": hex::encode(request),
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
        VaultNativeBinding {
            handle: VaultNativeToken {
                bytes: field("handle"),
            },
            request_digest: field("requestDigest"),
            review_hash: field("reviewHash"),
            effect_hash: field("effectHash"),
        }
    }

    fn reviewed_multiple(owner: &mut SessionOwner, now: Instant) -> (VaultNativeBinding, Value) {
        let account = selected_account();
        let context = AccountContext::from_ufvk(
            account.network,
            &account.canonical_ufvk,
            account.account_commitment,
        )
        .unwrap();
        let handle = owner
            .scan_begin_account(context, SigningProfile::MultipleRecipientV1, 0, now)
            .unwrap();
        let request = selected_multiple_recipient_request();
        let mut review = Value::Null;
        for fragment in vault_protocol::encode_ur_fragments(&request).unwrap() {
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
            VaultNativeBinding {
                handle: VaultNativeToken {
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
    ) -> (VaultNativeBatchBinding, Value) {
        let account = selected_account();
        let context = AccountContext::from_ufvk(
            account.network,
            &account.canonical_ufvk,
            account.account_commitment,
        )
        .unwrap();
        let handle = owner
            .scan_begin_account(
                context,
                SigningProfile::IndependentTransactionBatchV1,
                0,
                now,
            )
            .unwrap();
        let request = selected_independent_batch_request();
        let mut review = Value::Null;
        for fragment in vault_protocol::encode_ur_fragments(&request).unwrap() {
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
            VaultNativeBatchBinding {
                handle: VaultNativeToken {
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
    ) -> (VaultNativeLinkedTexBinding, Value) {
        let (account, extension) = synthetic_vault(true)
            .into_linked_tex_review_context()
            .unwrap();
        let request = Message::decode(&crate::tests::selected_linked_tex_wires().0).unwrap();
        let Message::LinkedTexRequest(linked) = &request else {
            panic!("linked TEX fixture request")
        };
        vault_core::linked_tex::validate_linked_tex_request(
            Policy::nu6_3(selected_network()),
            linked,
            &extension,
            &account,
        )
        .unwrap_or_else(|error| panic!("public synthetic linked TEX fixture: {error:?}"));
        let handle = owner
            .scan_begin_linked_tex(account, extension, 0, now)
            .unwrap();
        let mut review = Value::Null;
        for fragment in vault_protocol::encode_ur_fragments(&request).unwrap() {
            review = command(
                owner,
                json!({
                    "op": "scanframe", "handle": hex::encode(handle), "fragment": fragment,
                }),
                now,
            );
        }
        assert_eq!(review["ok"], true, "{review}");
        assert_eq!(review["profile"], "linked_tex_v1");
        assert!(review.get("effectHash").is_none());
        let field = |name: &str| -> [u8; 32] {
            hex::decode(review[name].as_str().unwrap())
                .unwrap()
                .try_into()
                .unwrap()
        };
        (
            VaultNativeLinkedTexBinding {
                handle: VaultNativeToken { bytes: handle },
                linked_digest: field("linkedDigest"),
                review_hash: field("reviewHash"),
            },
            review,
        )
    }

    fn begin_linked_tex(
        owner: &mut SessionOwner,
        now: Instant,
    ) -> (VaultNativeLinkedTexBinding, VaultNativeToken) {
        let (binding, _) = reviewed_linked_tex(owner, now);
        let lease = owner.begin_native_linked_tex(binding, now).unwrap();
        (binding, lease)
    }

    fn responded_linked_tex() -> (
        Arc<Mutex<SessionOwner>>,
        VaultNativeLinkedTexBinding,
        VaultNativeToken,
        Zeroizing<Vec<u8>>,
    ) {
        let mut owner = SessionOwner::default();
        let (binding, lease) = begin_linked_tex(&mut owner, Instant::now());
        let owner = Arc::new(Mutex::new(owner));
        let response = finish_authenticated(&owner, lease, synthetic_payload(true)).unwrap();
        (owner, binding, lease, response)
    }

    #[test]
    fn empty_hidden_context_uses_selected_generic_finish_and_restores_base() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = synthetic_payload(true);
        let context = open_hidden_context(payload.as_slice(), b"", b"");
        let hidden_generation = viewing_api::snapshot().unwrap().generation;

        let mut current = SessionOwner::default();
        let (_, lease) = begin_linked_tex(&mut current, Instant::now());
        let SessionState::Authorizing(authorizing) = &mut current.state else {
            panic!("authorizing linked operation")
        };
        authorizing.viewing_generation = hidden_generation;
        let owner = Mutex::new(current);
        let response = finish_authenticated(&owner, lease, payload.clone()).unwrap();
        assert!(matches!(
            Message::decode(&response).unwrap(),
            Message::LinkedTexResponse(_)
        ));

        let close = crate::vault_passphrase_context_close_begin();
        assert_eq!(close.status, VaultNativeStatus::Ok);
        assert_eq!(close.close.bytes, context.bytes);
        assert_eq!(
            crate::vault_passphrase_context_close_commit(close.close),
            VaultNativeStatus::Ok
        );
        let base_generation = viewing_api::snapshot().unwrap().generation;

        let mut current = SessionOwner::default();
        let (_, lease) = begin_linked_tex(&mut current, Instant::now());
        let SessionState::Authorizing(authorizing) = &mut current.state else {
            panic!("authorizing linked operation")
        };
        authorizing.viewing_generation = base_generation;
        assert!(finish_authenticated(&Mutex::new(current), lease, payload).is_ok());
    }

    #[test]
    fn nfkd_hidden_context_signs_the_generic_multiple_recipient_profile() {
        let _guard = crate::global_c_abi_test_guard();
        let material = synthetic_vault(true);
        let payload = material.protected_payload().unwrap();
        let context = open_hidden_context(payload.as_slice(), "Café".as_bytes(), b"Cafe\xcc\x81");
        let passphrase =
            vault_core::passphrase::NativePassphrase::from_utf8("Café".as_bytes().to_vec().into())
                .unwrap();
        let account = material
            .account_export_with_passphrase(&passphrase)
            .unwrap();
        let seed = hex::decode(concat!(
            "2027607ffd9ff66d6d1eac724af639883bf55433dc21e063afa8678d970e8c8f1",
            "a6bb0904839814b4ea9dabed4f88f532c92209c2dcde33ce7161d89b2095df1"
        ))
        .unwrap();
        let fixture =
            vault_test_host::fixture::build_multiple_recipient_vault_fixture_for_seed_and_network(
                &seed,
                4,
                selected_network(),
            )
            .unwrap();
        assert_eq!(fixture.account_ufvk, account.canonical_ufvk);
        let request = SigningRequest::new(
            RequestId::new([0x65; 32]),
            selected_network(),
            account.account_commitment,
            fixture.signer_pczt.clone(),
        )
        .unwrap();
        let account_context = AccountContext::from_ufvk(
            account.network,
            &account.canonical_ufvk,
            account.account_commitment,
        )
        .unwrap();
        let generation = viewing_api::snapshot().unwrap().generation;
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let handle = owner
            .scan_begin_account(
                account_context,
                SigningProfile::MultipleRecipientV1,
                generation,
                now,
            )
            .unwrap();
        let mut review = Value::Null;
        for fragment in
            vault_protocol::encode_ur_fragments(&Message::SigningRequest(request.clone())).unwrap()
        {
            review = command(
                &mut owner,
                json!({
                    "op": "scanframe", "handle": hex::encode(handle), "fragment": fragment,
                }),
                now,
            );
        }
        assert_eq!(review["ok"], true);
        let binding = VaultNativeBinding {
            handle: VaultNativeToken {
                bytes: review_field(&review, "handle"),
            },
            request_digest: review_field(&review, "requestDigest"),
            review_hash: review_field(&review, "reviewHash"),
            effect_hash: review_field(&review, "effectHash"),
        };
        let lease = owner.begin_native(binding, now).unwrap();
        let response_wire =
            finish_authenticated(&Mutex::new(owner), lease, Zeroizing::new(payload.to_vec()))
                .unwrap();
        let Message::SigningResponse(response) = Message::decode(&response_wire).unwrap() else {
            panic!("kind-3 response")
        };
        let finalized = vault_test_host::finalization::verify_and_finalize(
            &fixture.proven_pczt,
            &request,
            ReviewHash::new(binding.review_hash),
            &response,
        )
        .unwrap();
        assert_eq!(finalized.effect_hash, fixture.effect_hash);
        assert!(!finalized.bytes.is_empty());
        let close = crate::vault_passphrase_context_close_begin();
        assert_eq!(close.status, VaultNativeStatus::Ok);
        assert_eq!(close.close.bytes, context.bytes);
        assert_eq!(
            crate::vault_passphrase_context_close_commit(close.close),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn nfkd_hidden_context_signs_the_complete_generic_independent_batch() {
        let _guard = crate::global_c_abi_test_guard();
        let material = synthetic_vault(true);
        let payload = material.protected_payload().unwrap();
        let context = open_hidden_context(payload.as_slice(), "Café".as_bytes(), b"Cafe\xcc\x81");
        let seed = hex::decode(concat!(
            "2027607ffd9ff66d6d1eac724af639883bf55433dc21e063afa8678d970e8c8f1",
            "a6bb0904839814b4ea9dabed4f88f532c92209c2dcde33ce7161d89b2095df1"
        ))
        .unwrap();
        let fixture = vault_test_host::independent_batch_fixture::sign_independent_batch_fixture_for_seed_and_network(
            &seed,
            true,
            selected_network(),
        )
        .unwrap();
        let account_context = AccountContext::from_ufvk(
            fixture.account_export.network,
            &fixture.account_export.canonical_ufvk,
            fixture.account_export.account_commitment,
        )
        .unwrap();
        let generation = viewing_api::snapshot().unwrap().generation;
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let handle = owner
            .scan_begin_account(
                account_context,
                SigningProfile::IndependentTransactionBatchV1,
                generation,
                now,
            )
            .unwrap();
        let mut review = Value::Null;
        for fragment in vault_protocol::encode_ur_fragments(&Message::IndependentBatchRequest(
            fixture.request.clone(),
        ))
        .unwrap()
        {
            review = command(
                &mut owner,
                json!({
                    "op": "scanframe", "handle": hex::encode(handle), "fragment": fragment,
                }),
                now,
            );
        }
        assert_eq!(review["ok"], true);
        let binding = VaultNativeBatchBinding {
            handle: VaultNativeToken {
                bytes: review_field(&review, "handle"),
            },
            batch_digest: review_field(&review, "batchDigest"),
            review_hash: review_field(&review, "reviewHash"),
        };
        let lease = owner.begin_native_independent_batch(binding, now).unwrap();
        let response_wire =
            finish_authenticated(&Mutex::new(owner), lease, Zeroizing::new(payload.to_vec()))
                .unwrap();
        let Message::IndependentBatchResponse(response) = Message::decode(&response_wire).unwrap()
        else {
            panic!("kind-13 response")
        };
        let originals = fixture
            .fixtures
            .iter()
            .map(|item| item.proven_pczt.as_slice())
            .collect::<Vec<_>>();
        let finalized =
            vault_test_host::independent_batch_fixture::verify_and_finalize_independent_batch(
                &originals,
                &fixture.request,
                &response,
                &fixture.fixtures[0].account_ufvk,
            )
            .unwrap();
        assert_eq!(finalized.len(), fixture.fixtures.len());
        let close = crate::vault_passphrase_context_close_begin();
        assert_eq!(close.status, VaultNativeStatus::Ok);
        assert_eq!(close.close.bytes, context.bytes);
        assert_eq!(
            crate::vault_passphrase_context_close_commit(close.close),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn closing_hidden_after_signing_fences_generic_response_publication() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = synthetic_payload(true);
        let context = open_hidden_context(payload.as_slice(), b"", b"");
        let generation = viewing_api::snapshot().unwrap().generation;
        let now = Instant::now();
        let mut current = SessionOwner::default();
        let (_, lease) = begin_linked_tex(&mut current, now);
        let SessionState::Authorizing(authorizing) = &mut current.state else {
            panic!("authorizing linked operation")
        };
        authorizing.viewing_generation = generation;
        let owner = Mutex::new(current);
        let (authorization, operation) =
            viewing_api::take_selected_authorization_for(&owner, generation, |owner| {
                owner.take_native_operation(lease, now)
            })
            .unwrap();
        let NativeSigningOperation::LinkedTex(operation) = operation.unwrap() else {
            panic!("linked operation")
        };
        let material = vault_api::selected_material(payload.as_slice()).unwrap();
        let response = material
            .finish_linked_tex_with_passphrase(
                *operation,
                &lease.bytes,
                authorization.passphrase().unwrap(),
            )
            .unwrap();
        drop(material);
        let encoded = Zeroizing::new(
            Message::LinkedTexResponse(Box::new(response))
                .encode()
                .unwrap(),
        );
        let close = crate::vault_passphrase_context_close_begin();
        assert_eq!(close.status, VaultNativeStatus::Ok);
        assert_eq!(close.close.bytes, context.bytes);
        assert_eq!(
            crate::vault_passphrase_context_close_commit(close.close),
            VaultNativeStatus::Pending
        );
        let published = viewing_api::publish_selected_authorization_for(
            &owner,
            &authorization,
            |owner, current| {
                if !current {
                    let _ = owner.abort_native(lease, now);
                    return Err(VaultNativeStatus::ViewingStale);
                }
                owner.commit_native_response(lease, Ok(encoded), now)
            },
        )
        .unwrap();
        assert_eq!(published, Err(VaultNativeStatus::ViewingStale));
        assert!(matches!(owner.lock().unwrap().state, SessionState::Idle));
        drop(authorization);
        assert_eq!(
            crate::vault_passphrase_context_close_commit(close.close),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn linked_tex_native_owner_signs_finalizes_and_renders_only_the_complete_pair() {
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
        assert!(matches!(
            finish_authenticated(&shared, lease, synthetic_payload(true)),
            Err(VaultNativeStatus::InvalidLease)
        ));
        let Message::LinkedTexResponse(signed) = Message::decode(&response).unwrap() else {
            panic!("complete linked response")
        };
        assert_eq!(signed.funding.signatures.len(), 1);
        assert_eq!(signed.payment.input_index, 0);

        let Message::LinkedTexRequest(request) =
            Message::decode(&crate::tests::selected_linked_tex_wires().0).unwrap()
        else {
            panic!("linked request fixture")
        };
        assert_eq!(
            review["review"]["recipient_tex_address"].as_str(),
            Some(request.original_tex_address.as_str())
        );
        signed.verify_binding(&request).unwrap();
        if selected_network() == NetworkId::Testnet {
            let (funding, payment) =
                vault_test_host::linked_tex_fixture::verify_and_finalize_linked_tex(
                    include_bytes!("../test-fixtures/linked-tex-native-vault/funding-proven.pczt"),
                    &request,
                    &signed,
                )
                .unwrap();
            assert_eq!(funding.effect_hash, *request.funding.effect_hash.as_bytes());
            assert_eq!(payment.effect_hash, *request.payment.effect_hash.as_bytes());
            assert!(!funding.bytes.is_empty());
            assert!(!payment.bytes.is_empty());
        }
        if selected_network() == NetworkId::Testnet {
            let mut invalid_signature = signed.clone();
            let mut payment_signature = invalid_signature.payment.signature.as_bytes().to_vec();
            *payment_signature.last_mut().unwrap() ^= 1;
            invalid_signature.payment.signature =
                vault_protocol::TransparentDerSignature::new(payment_signature).unwrap();
            let error = vault_test_host::linked_tex_fixture::verify_and_finalize_linked_tex(
                include_bytes!("../test-fixtures/linked-tex-native-vault/funding-proven.pczt"),
                &request,
                &invalid_signature,
            )
            .unwrap_err();
            assert!(
                error.to_string().contains("payment signature"),
                "unexpected verification error: {error:#}"
            );
        }

        let (retained, authority) = {
            let owner = shared.lock().unwrap();
            let SessionState::Responded(pending) = &owner.state else {
                panic!("responded owner")
            };
            (*pending.binding, pending.authority)
        };
        let expected_funding_index = signed.funding.signatures[0].action_index;
        assert_eq!(authority.action_count, 2);
        assert_eq!(authority.linked_funding_index, Some(expected_funding_index));
        let mut wrong_location = signed.clone();
        wrong_location.funding.signatures[0].action_index ^= 1;
        let wrong_location = Message::LinkedTexResponse(wrong_location).encode().unwrap();
        assert!(display::signing_response_display(&wrong_location, &retained, authority).is_err());
        let mut wrong_review = signed.clone();
        wrong_review.payment.review_hash.0[0] ^= 1;
        let wrong_review = Message::LinkedTexResponse(wrong_review).encode().unwrap();
        assert!(display::signing_response_display(&wrong_review, &retained, authority).is_err());

        let display = render_response_with(
            &shared,
            lease,
            response.clone(),
            display::signing_response_display,
        )
        .unwrap();
        let display: Value = serde_json::from_slice(&display).unwrap();
        assert_eq!(display["kind"], "linkedTexResponse");
        assert_eq!(display["profile"], "linked_tex_v1");
        assert_eq!(display["linkedDigest"], hex::encode(binding.linked_digest));
        assert_eq!(display["reviewHash"], hex::encode(binding.review_hash));
        assert!(display.get("effectHash").is_none());
        assert!(matches!(
            render_response_with(&shared, lease, response, display::signing_response_display),
            Err(VaultNativeStatus::InvalidLease)
        ));
        assert_eq!(
            shared.lock().unwrap().abort_native(lease, Instant::now()),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn linked_tex_native_bindings_and_profile_crossovers_fail_closed() {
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
                Err(VaultNativeStatus::BindingMismatch)
            ));
            assert!(matches!(owner.state, SessionState::Idle));
        }

        let mut owner = SessionOwner::default();
        let (binding, _) = reviewed_linked_tex(&mut owner, now);
        let ordinary = VaultNativeBinding {
            handle: binding.handle,
            request_digest: binding.linked_digest,
            review_hash: binding.review_hash,
            effect_hash: [0; 32],
        };
        assert!(matches!(
            owner.begin_native(ordinary, now),
            Err(VaultNativeStatus::BindingMismatch)
        ));

        let (binding, _) = reviewed_linked_tex(&mut owner, now);
        let batch = VaultNativeBatchBinding {
            handle: binding.handle,
            batch_digest: binding.linked_digest,
            review_hash: binding.review_hash,
        };
        assert!(matches!(
            owner.begin_native_independent_batch(batch, now),
            Err(VaultNativeStatus::BindingMismatch)
        ));

        let ordinary = reviewed(&mut owner, now);
        let linked = VaultNativeLinkedTexBinding {
            handle: ordinary.handle,
            linked_digest: ordinary.request_digest,
            review_hash: ordinary.review_hash,
        };
        assert!(matches!(
            owner.begin_native_linked_tex(linked, now),
            Err(VaultNativeStatus::BindingMismatch)
        ));
        assert!(matches!(owner.state, SessionState::Idle));
    }

    #[test]
    fn linked_tex_wrong_seed_and_original_deadline_are_terminal() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let (binding, _) = reviewed_linked_tex(&mut owner, now);
        let SessionState::Reviewing(pending) = &mut owner.state else {
            panic!("reviewing linked TEX request")
        };
        pending
            .lifetime
            .set_deadline_for_test(now + SESSION_TIMEOUT);
        assert!(matches!(
            owner.begin_native_linked_tex(binding, now + SESSION_TIMEOUT),
            Err(VaultNativeStatus::Expired)
        ));
        assert!(matches!(owner.state, SessionState::Idle));

        let (binding, _) = reviewed_linked_tex(&mut owner, now);
        let lease = owner.begin_native_linked_tex(binding, now).unwrap();
        let shared = Mutex::new(owner);
        assert!(matches!(
            finish_authenticated(&shared, lease, synthetic_payload(false)),
            Err(VaultNativeStatus::SigningFailed)
        ));
        assert!(matches!(shared.lock().unwrap().state, SessionState::Idle));
        assert!(matches!(
            finish_authenticated(&shared, lease, synthetic_payload(true)),
            Err(VaultNativeStatus::InvalidLease)
        ));
    }

    #[test]
    fn linked_tex_cancelled_review_cannot_authorize_a_retry() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let (old, _) = reviewed_linked_tex(&mut owner, now);
        owner.cancel_handle(old.handle.bytes, now).unwrap();
        let (current, _) = reviewed_linked_tex(&mut owner, now);
        assert_ne!(old.handle.bytes, current.handle.bytes);
        assert_eq!(old.linked_digest, current.linked_digest);
        assert_eq!(old.review_hash, current.review_hash);
        assert!(matches!(
            owner.begin_native_linked_tex(old, now),
            Err(VaultNativeStatus::InvalidHandle)
        ));
        assert!(owner.review_for_handle(current.handle.bytes).is_ok());
        let lease = owner.begin_native_linked_tex(current, now).unwrap();
        let owner = Mutex::new(owner);
        let response = finish_authenticated(&owner, lease, synthetic_payload(true)).unwrap();
        assert!(matches!(
            Message::decode(&response).unwrap(),
            Message::LinkedTexResponse(_)
        ));
        assert_eq!(
            owner.lock().unwrap().abort_native(lease, Instant::now()),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn linked_tex_cancel_or_reset_discards_the_complete_late_pair() {
        let now = Instant::now();
        for reset in [false, true] {
            let mut owner = SessionOwner::default();
            let (binding, lease) = begin_linked_tex(&mut owner, now);
            let operation = owner.take_native_operation(lease, now).unwrap();
            assert_eq!(owner.native_status(lease, now), VaultNativeStatus::Pending);
            let interrupt = if reset {
                json!({"op":"reset"})
            } else {
                json!({"op":"cancel", "handle":hex::encode(binding.handle.bytes)})
            };
            assert_eq!(command(&mut owner, interrupt, now), json!({"ok":true}));
            let (_, replacement) = begin_linked_tex(&mut owner, now);
            let NativeSigningOperation::LinkedTex(operation) = operation else {
                panic!("linked TEX operation")
            };
            let complete = synthetic_vault(true)
                .finish_linked_tex(*operation, &lease.bytes)
                .unwrap();
            assert_eq!(complete.funding.signatures.len(), 1);
            assert_eq!(complete.payment.input_index, 0);
            let response = Zeroizing::new(
                Message::LinkedTexResponse(Box::new(complete))
                    .encode()
                    .unwrap(),
            );
            assert!(matches!(
                owner.commit_native_response(lease, Ok(response), now),
                Err(VaultNativeStatus::InvalidLease)
            ));
            assert_eq!(
                owner.abort_native(lease, now),
                VaultNativeStatus::InvalidLease
            );
            assert_eq!(owner.native_status(replacement, now), VaultNativeStatus::Ok);
            let owner = Mutex::new(owner);
            assert!(finish_authenticated(&owner, replacement, synthetic_payload(true)).is_ok());
            assert_eq!(
                owner
                    .lock()
                    .unwrap()
                    .abort_native(replacement, Instant::now()),
                VaultNativeStatus::Ok
            );
        }
    }

    #[test]
    fn linked_tex_cancelled_render_cannot_publish_or_abort_a_replacement() {
        let (owner, _, lease, response) = responded_linked_tex();
        let (entered, ready) = std::sync::mpsc::sync_channel(0);
        let (resume, resumed) = std::sync::mpsc::sync_channel(0);
        let worker_owner = Arc::clone(&owner);
        let worker = thread::spawn(move || {
            render_response_with(
                &worker_owner,
                lease,
                response,
                |bytes, binding, authority| {
                    entered.send(()).map_err(|_| StableError::InternalError)?;
                    resumed
                        .recv_timeout(Duration::from_secs(8))
                        .map_err(|_| StableError::InternalError)?;
                    display::signing_response_display(bytes, binding, authority)
                },
            )
        });
        ready
            .recv_timeout(Duration::from_secs(8))
            .expect("renderer reached the controlled boundary");
        let replacement = {
            let mut current = owner.lock().unwrap();
            assert_eq!(
                current.abort_native(lease, Instant::now()),
                VaultNativeStatus::Ok
            );
            begin_linked_tex(&mut current, Instant::now()).1
        };
        resume.send(()).unwrap();
        assert!(matches!(
            worker.join().unwrap(),
            Err(VaultNativeStatus::InvalidLease)
        ));
        assert_eq!(
            owner
                .lock()
                .unwrap()
                .native_status(replacement, Instant::now()),
            VaultNativeStatus::Ok
        );
        assert!(finish_authenticated(&owner, replacement, synthetic_payload(true)).is_ok());
        assert_eq!(
            owner
                .lock()
                .unwrap()
                .abort_native(replacement, Instant::now()),
            VaultNativeStatus::Ok
        );
    }

    fn begin(owner: &mut SessionOwner, now: Instant) -> (VaultNativeBinding, VaultNativeToken) {
        let binding = reviewed(owner, now);
        let lease = owner.begin_native(binding, now).unwrap();
        (binding, lease)
    }

    fn responded() -> (
        Arc<Mutex<SessionOwner>>,
        VaultNativeBinding,
        VaultNativeToken,
        Zeroizing<Vec<u8>>,
    ) {
        let mut owner = SessionOwner::default();
        let (binding, lease) = begin(&mut owner, Instant::now());
        let owner = Arc::new(Mutex::new(owner));
        let response = finish_authenticated(&owner, lease, synthetic_payload(true)).unwrap();
        (owner, binding, lease, response)
    }

    #[test]
    fn selected_network_signing_rejects_a_foreign_record_and_ends_only_its_lease() {
        use vault_core::native_vault::{VaultDraft, WORD_COUNT};
        let mut words = Zeroizing::new([0; WORD_COUNT]);
        words[23] = 102;
        let foreign_network = if selected_network() == NetworkId::Mainnet {
            NetworkId::Testnet
        } else {
            NetworkId::Mainnet
        };
        let draft = VaultDraft::restore_for_network(words.as_slice(), foreign_network).unwrap();
        let answers = Zeroizing::new(
            draft
                .confirmation_positions()
                .map(|position| words[position as usize]),
        );
        let foreign = Zeroizing::new(
            draft
                .confirm(answers.as_slice())
                .unwrap()
                .protected_payload()
                .unwrap()
                .to_vec(),
        );
        let stored = foreign.to_vec();
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let (_, lease) = begin(&mut owner, now);
        let owner = Mutex::new(owner);
        assert!(matches!(
            finish_authenticated(&owner, lease, foreign.clone()),
            Err(VaultNativeStatus::InvalidInput)
        ));
        let mut owner = owner.into_inner().unwrap();
        assert_eq!(
            owner.native_status(lease, now),
            VaultNativeStatus::InvalidLease
        );
        assert!(matches!(owner.state, SessionState::Idle));
        assert_eq!(*foreign, stored);
        // A stale lease is not retired by a later mismatched record.
        let (_, current) = begin(&mut owner, now);
        let owner = Mutex::new(owner);
        assert!(matches!(
            finish_authenticated(&owner, lease, foreign.clone()),
            Err(VaultNativeStatus::InvalidLease)
        ));
        assert_eq!(
            owner.lock().unwrap().native_status(current, now),
            VaultNativeStatus::Ok
        );
        // The same entropy bound to the selected network can still sign.
        assert!(finish_authenticated(&owner, current, synthetic_payload(true)).is_ok());
    }

    fn selected_account() -> vault_protocol::AccountExport {
        vault_core::native_vault::VaultMaterial::from_protected_payload(&synthetic_payload(true))
            .unwrap()
            .account_export()
            .unwrap()
    }

    fn selected_multiple_recipient_request() -> Message {
        if selected_network() == NetworkId::Testnet {
            return Message::decode(include_bytes!(
                "../test-fixtures/multiple-recipient-native-vault/request.cbor"
            ))
            .unwrap();
        }
        let account = selected_account();
        let fixture =
            vault_test_host::fixture::build_multiple_recipient_vault_fixture_for_seed_and_network(
                &vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
                4,
                selected_network(),
            )
            .unwrap();
        assert_eq!(fixture.account_ufvk, account.canonical_ufvk);
        Message::SigningRequest(
            SigningRequest::new(
                RequestId::new([0x61; 32]),
                selected_network(),
                account.account_commitment,
                fixture.signer_pczt,
            )
            .unwrap(),
        )
    }

    fn selected_independent_batch_request() -> Message {
        if selected_network() == NetworkId::Testnet {
            return Message::decode(include_bytes!(
                "../test-fixtures/independent-batch-native-vault/request.cbor"
            ))
            .unwrap();
        }
        static REQUEST: std::sync::OnceLock<Message> = std::sync::OnceLock::new();
        REQUEST
            .get_or_init(|| {
                let fixture =
                    vault_test_host::independent_batch_fixture::sign_independent_batch_fixture_for_seed_and_network(
                        &vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
                        true,
                        selected_network(),
                    )
                    .unwrap();
                assert_eq!(
                    fixture.account_export.account_commitment,
                    selected_account().account_commitment,
                );
                Message::IndependentBatchRequest(fixture.request)
            })
            .clone()
    }

    fn scan_selected_profile(
        owner: &mut SessionOwner,
        profile: SigningProfile,
        request: &Message,
        now: Instant,
    ) -> Value {
        let account = selected_account();
        let context = AccountContext::from_ufvk(
            account.network,
            &account.canonical_ufvk,
            account.account_commitment,
        )
        .unwrap();
        let handle = owner.scan_begin_account(context, profile, 0, now).unwrap();
        let mut review = Value::Null;
        for fragment in vault_protocol::encode_ur_fragments(request).unwrap() {
            review = command(
                owner,
                json!({
                    "op": "scanframe", "handle": hex::encode(handle), "fragment": fragment,
                }),
                now,
            );
        }
        assert_eq!(review["ok"], true);
        assert_eq!(
            review["review"]["network"],
            if selected_network() == NetworkId::Mainnet {
                "mainnet"
            } else {
                "testnet"
            }
        );
        review
    }

    fn review_field(review: &Value, name: &str) -> [u8; 32] {
        hex::decode(review[name].as_str().unwrap())
            .unwrap()
            .try_into()
            .unwrap()
    }

    #[test]
    fn selected_network_multiple_recipient_signatures_finalize_the_original() {
        let account = selected_account();
        let fixture =
            vault_test_host::fixture::build_multiple_recipient_vault_fixture_for_seed_and_network(
                &vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
                4,
                selected_network(),
            )
            .unwrap();
        assert_eq!(fixture.account_ufvk, account.canonical_ufvk);
        let request = SigningRequest::new(
            RequestId::new([0x61; 32]),
            selected_network(),
            account.account_commitment,
            fixture.signer_pczt.clone(),
        )
        .unwrap();
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let review = scan_selected_profile(
            &mut owner,
            SigningProfile::MultipleRecipientV1,
            &Message::SigningRequest(request.clone()),
            now,
        );
        let binding = VaultNativeBinding {
            handle: VaultNativeToken {
                bytes: review_field(&review, "handle"),
            },
            request_digest: review_field(&review, "requestDigest"),
            review_hash: review_field(&review, "reviewHash"),
            effect_hash: review_field(&review, "effectHash"),
        };
        let lease = owner.begin_native(binding, now).unwrap();
        let owner = Mutex::new(owner);
        let payload = synthetic_payload(true);
        let preserved = payload.to_vec();
        let wire = finish_authenticated(&owner, lease, payload.clone()).unwrap();
        assert_eq!(payload.as_slice(), preserved.as_slice());
        let Message::SigningResponse(response) = Message::decode(&wire).unwrap() else {
            panic!("expected a multiple-recipient response")
        };
        let finalized = vault_test_host::finalization::verify_and_finalize(
            &fixture.proven_pczt,
            &request,
            ReviewHash::new(binding.review_hash),
            &response,
        )
        .unwrap();
        assert_eq!(finalized.effect_hash, fixture.effect_hash);
        assert!(!finalized.bytes.is_empty());
        assert!(matches!(
            finish_authenticated(&owner, lease, payload),
            Err(VaultNativeStatus::InvalidLease)
        ));
    }

    #[test]
    fn selected_network_independent_batch_finalizes_every_retained_original() {
        use vault_protocol::{
            BatchId, EffectHash, IndependentBatchRequest, IndependentBatchRequestItem,
        };
        let account = selected_account();
        let context = AccountContext::from_ufvk(
            selected_network(),
            &account.canonical_ufvk,
            account.account_commitment,
        )
        .unwrap();
        let mut originals = Vec::new();
        let mut items = Vec::new();
        for index in 0..3 {
            let fixture =
                vault_test_host::fixture::build_independent_batch_item_for_seed_and_network(
                    &vault_test_host::fixture::SYNTHETIC_VAULT_SEED,
                    index,
                    true,
                    selected_network(),
                )
                .unwrap();
            let request = SigningRequest::new(
                RequestId::new([0x70 + index as u8; 32]),
                selected_network(),
                account.account_commitment,
                fixture.signer_pczt.clone(),
            )
            .unwrap();
            let validated = vault_core::validate_signing_request(
                Policy::nu6_3(selected_network()),
                &request,
                &context,
            )
            .unwrap();
            let review = validated.review();
            let review_hash = *validated.review_hash();
            items.push(
                IndependentBatchRequestItem::new(
                    index as u32,
                    request.request_id,
                    selected_network(),
                    account.account_commitment,
                    request.pczt().to_vec(),
                    review_hash,
                    EffectHash::new(fixture.effect_hash),
                    review.external.amount_zat,
                    review.fee_zat,
                    review.external.amount_zat + review.fee_zat,
                )
                .unwrap(),
            );
            originals.push((fixture, request, review_hash));
        }
        let request = IndependentBatchRequest::new(
            BatchId::new([0x62; 32]),
            selected_network(),
            account.account_commitment,
            items,
        )
        .unwrap();
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let review = scan_selected_profile(
            &mut owner,
            SigningProfile::IndependentTransactionBatchV1,
            &Message::IndependentBatchRequest(request.clone()),
            now,
        );
        let binding = VaultNativeBatchBinding {
            handle: VaultNativeToken {
                bytes: review_field(&review, "handle"),
            },
            batch_digest: review_field(&review, "batchDigest"),
            review_hash: review_field(&review, "reviewHash"),
        };
        let lease = owner.begin_native_independent_batch(binding, now).unwrap();
        let owner = Mutex::new(owner);
        let payload = synthetic_payload(true);
        let preserved = payload.to_vec();
        let wire = finish_authenticated(&owner, lease, payload.clone()).unwrap();
        assert_eq!(payload.as_slice(), preserved.as_slice());
        let Message::IndependentBatchResponse(response) = Message::decode(&wire).unwrap() else {
            panic!("expected a batch response")
        };
        response.verify_binding(&request).unwrap();
        assert_eq!(response.items.len(), originals.len());
        for ((fixture, ordinary, hash), item) in originals.iter().zip(&response.items) {
            let finalized = vault_test_host::finalization::verify_and_finalize(
                &fixture.proven_pczt,
                ordinary,
                *hash,
                &item.response,
            )
            .unwrap();
            assert_eq!(finalized.effect_hash, fixture.effect_hash);
            assert!(!finalized.bytes.is_empty());
        }
        assert!(matches!(
            finish_authenticated(&owner, lease, payload),
            Err(VaultNativeStatus::InvalidLease)
        ));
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
            vault_protocol::UrFragmentEncoder::new(&Message::SigningResponse(signed), 256).unwrap();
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
            Err(VaultNativeStatus::InvalidLease)
        ));
        let mut current = owner.lock().unwrap();
        assert!(
            matches!(&current.state, SessionState::Responded(pending) if pending.render_stage == RenderStage::Rendered)
        );
        assert_eq!(
            current.native_status(lease, Instant::now()),
            VaultNativeStatus::InvalidLease
        );
        assert_eq!(
            current.abort_native(lease, Instant::now()),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn multiple_recipient_profile_owns_review_signing_and_response_display() {
        let now = Instant::now();
        let mut current = SessionOwner::default();
        let (binding, review) = reviewed_multiple(&mut current, now);
        assert_eq!(review["profile"], "multiple_recipient_v1");
        if selected_network() == NetworkId::Testnet {
            let expected_review: Value = serde_json::from_slice(include_bytes!(
                "../test-fixtures/multiple-recipient-native-vault/review.json"
            ))
            .unwrap();
            assert_eq!(review["review"], expected_review);
        }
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
            VaultNativeStatus::Ok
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
            VaultNativeStatus::InvalidLease
        );
    }

    #[test]
    fn independent_batch_binding_and_profile_crossovers_fail_closed() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let (binding, _) = reviewed_independent_batch(&mut owner, now);
        let ordinary = VaultNativeBinding {
            handle: binding.handle,
            request_digest: binding.batch_digest,
            review_hash: binding.review_hash,
            effect_hash: [0; 32],
        };
        assert!(matches!(
            owner.begin_native(ordinary, now),
            Err(VaultNativeStatus::BindingMismatch)
        ));
        assert!(matches!(owner.state, SessionState::Idle));

        let (mut binding, _) = reviewed_independent_batch(&mut owner, now);
        binding.review_hash[0] ^= 1;
        assert!(matches!(
            owner.begin_native_independent_batch(binding, now),
            Err(VaultNativeStatus::BindingMismatch)
        ));
        assert!(matches!(owner.state, SessionState::Idle));
    }

    fn begin_independent_batch(
        owner: &mut SessionOwner,
        now: Instant,
    ) -> (VaultNativeBatchBinding, VaultNativeToken) {
        let (binding, _) = reviewed_independent_batch(owner, now);
        let lease = owner.begin_native_independent_batch(binding, now).unwrap();
        (binding, lease)
    }

    fn responded_independent_batch() -> (
        Arc<Mutex<SessionOwner>>,
        VaultNativeToken,
        Zeroizing<Vec<u8>>,
    ) {
        let mut owner = SessionOwner::default();
        let (_, lease) = begin_independent_batch(&mut owner, Instant::now());
        let owner = Arc::new(Mutex::new(owner));
        let response = finish_authenticated(&owner, lease, synthetic_payload(true)).unwrap();
        (owner, lease, response)
    }

    #[test]
    fn independent_batch_cancelled_review_cannot_authorize_a_replacement() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let (old, _) = reviewed_independent_batch(&mut owner, now);
        owner.cancel_handle(old.handle.bytes, now).unwrap();
        let (current, _) = reviewed_independent_batch(&mut owner, now);
        assert_ne!(old.handle.bytes, current.handle.bytes);
        assert_eq!(old.batch_digest, current.batch_digest);
        assert_eq!(old.review_hash, current.review_hash);
        assert!(matches!(
            owner.begin_native_independent_batch(old, now),
            Err(VaultNativeStatus::InvalidHandle)
        ));
        assert!(owner.review_for_handle(current.handle.bytes).is_ok());
        let lease = owner.begin_native_independent_batch(current, now).unwrap();
        assert_eq!(owner.native_status(lease, now), VaultNativeStatus::Ok);
        assert_eq!(owner.abort_native(lease, now), VaultNativeStatus::Ok);
    }

    #[test]
    fn independent_batch_cancel_or_reset_discards_the_complete_late_signature_set() {
        let now = Instant::now();
        for reset in [false, true] {
            let mut owner = SessionOwner::default();
            let (binding, lease) = begin_independent_batch(&mut owner, now);
            let operation = owner.take_native_operation(lease, now).unwrap();
            assert_eq!(owner.native_status(lease, now), VaultNativeStatus::Pending);
            let cancel = if reset {
                json!({"op":"reset"})
            } else {
                json!({"op":"cancel","handle":hex::encode(binding.handle.bytes)})
            };
            assert_eq!(command(&mut owner, cancel, now), json!({"ok":true}));
            let (_, replacement) = begin_independent_batch(&mut owner, now);
            let NativeSigningOperation::IndependentBatch(operation) = operation else {
                panic!("batch operation")
            };
            let complete = synthetic_vault(true)
                .finish_independent_batch(operation, &lease.bytes)
                .unwrap();
            assert_eq!(complete.items.len(), 3);
            let response = Zeroizing::new(
                Message::IndependentBatchResponse(complete)
                    .encode()
                    .unwrap(),
            );
            assert!(matches!(
                owner.commit_native_response(lease, Ok(response), now),
                Err(VaultNativeStatus::InvalidLease)
            ));
            assert_eq!(
                owner.abort_native(lease, now),
                VaultNativeStatus::InvalidLease
            );
            assert_eq!(owner.native_status(replacement, now), VaultNativeStatus::Ok);
            assert_eq!(owner.abort_native(replacement, now), VaultNativeStatus::Ok);
        }
    }

    #[test]
    fn independent_batch_concurrent_finish_returns_one_complete_response() {
        let mut owner = SessionOwner::default();
        let (_, lease) = begin_independent_batch(&mut owner, Instant::now());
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
            .map(|w| w.join().unwrap())
            .collect::<Vec<_>>();
        assert_eq!(results.iter().filter(|r| r.is_ok()).count(), 1);
        assert_eq!(
            results
                .iter()
                .filter(|r| matches!(r, Err(VaultNativeStatus::InvalidLease)))
                .count(),
            1
        );
        for response in results.into_iter().filter_map(Result::ok) {
            let Message::IndependentBatchResponse(batch) = Message::decode(&response).unwrap()
            else {
                panic!("complete batch")
            };
            assert_eq!(batch.items.len(), 3);
            let output = render_response_with(
                &owner,
                lease,
                response.clone(),
                display::signing_response_display,
            )
            .unwrap();
            assert_eq!(
                serde_json::from_slice::<Value>(&output).unwrap()["itemCount"],
                3
            );
            assert!(matches!(
                render_response_with(&owner, lease, response, display::signing_response_display),
                Err(VaultNativeStatus::InvalidLease)
            ));
        }
        assert_eq!(
            owner.lock().unwrap().abort_native(lease, Instant::now()),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn independent_batch_render_after_cancel_cannot_publish_or_abort_a_replacement() {
        let (owner, lease, response) = responded_independent_batch();
        let (entered, ready) = std::sync::mpsc::sync_channel(0);
        let (resume, resumed) = std::sync::mpsc::sync_channel(0);
        let worker_owner = Arc::clone(&owner);
        let worker = thread::spawn(move || {
            render_response_with(
                &worker_owner,
                lease,
                response,
                |bytes, binding, authority| {
                    entered.send(()).map_err(|_| StableError::InternalError)?;
                    resumed
                        .recv_timeout(Duration::from_secs(8))
                        .map_err(|_| StableError::InternalError)?;
                    display::signing_response_display(bytes, binding, authority)
                },
            )
        });
        ready
            .recv_timeout(Duration::from_secs(8))
            .expect("renderer reached the controlled boundary");
        let replacement = {
            let mut current = owner.lock().unwrap();
            assert_eq!(
                current.abort_native(lease, Instant::now()),
                VaultNativeStatus::Ok
            );
            begin_independent_batch(&mut current, Instant::now()).1
        };
        resume.send(()).unwrap();
        assert!(matches!(
            worker.join().unwrap(),
            Err(VaultNativeStatus::InvalidLease)
        ));
        let mut current = owner.lock().unwrap();
        assert_eq!(
            current.native_status(replacement, Instant::now()),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            current.abort_native(replacement, Instant::now()),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn independent_batch_wrong_response_preserves_ready_owner_and_exact_abort_retires_it() {
        let (owner, lease, response) = responded_independent_batch();
        let mut changed = response.clone();
        changed[0] ^= 1;
        assert!(matches!(
            render_response_with(&owner, lease, changed, display::signing_response_display),
            Err(VaultNativeStatus::BindingMismatch)
        ));
        assert!(
            matches!(&owner.lock().unwrap().state, SessionState::Responded(p) if p.render_stage == RenderStage::Ready)
        );
        assert_eq!(
            owner.lock().unwrap().abort_native(lease, Instant::now()),
            VaultNativeStatus::Ok
        );
        assert!(matches!(
            render_response_with(&owner, lease, response, display::signing_response_display),
            Err(VaultNativeStatus::InvalidLease)
        ));
        let mut current = owner.lock().unwrap();
        let (_, replacement) = begin(&mut current, Instant::now());
        assert_eq!(
            current.abort_native(lease, Instant::now()),
            VaultNativeStatus::InvalidLease
        );
        assert_eq!(
            current.native_status(replacement, Instant::now()),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            current.abort_native(replacement, Instant::now()),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn ordinary_and_multiple_recipient_validation_do_not_cross_profiles() {
        let now = Instant::now();
        let mut ordinary = SessionOwner::default();
        let account = selected_account();
        let context = AccountContext::from_ufvk(
            account.network,
            &account.canonical_ufvk,
            account.account_commitment,
        )
        .unwrap();
        let handle = ordinary
            .scan_begin_account(context, SigningProfile::Ordinary, 0, now)
            .unwrap();
        let request = selected_multiple_recipient_request();
        let mut terminal = Value::Null;
        for fragment in vault_protocol::encode_ur_fragments(&request).unwrap() {
            terminal = command(
                &mut ordinary,
                json!({"op":"scanframe", "handle":hex::encode(handle), "fragment":fragment}),
                now,
            );
        }
        assert_eq!(terminal, json!({"ok":false,"error":"validation_failed"}));
        assert!(matches!(ordinary.state, SessionState::Idle));

        let mut multiple = SessionOwner::default();
        let account = selected_account();
        let context = AccountContext::from_ufvk(
            account.network,
            &account.canonical_ufvk,
            account.account_commitment,
        )
        .unwrap();
        let handle = multiple
            .scan_begin_account(context, SigningProfile::MultipleRecipientV1, 0, now)
            .unwrap();
        let request = Message::decode(&ordinary_wires().1).unwrap();
        for fragment in vault_protocol::encode_ur_fragments(&request).unwrap() {
            terminal = command(
                &mut multiple,
                json!({"op":"scanframe", "handle":hex::encode(handle), "fragment":fragment}),
                now,
            );
        }
        assert_eq!(terminal, json!({"ok":false,"error":"validation_failed"}));
        assert!(matches!(multiple.state, SessionState::Idle));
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
            Err(VaultNativeStatus::InvalidLease)
        ));
        let mut changed = response.clone();
        changed[0] ^= 1;
        assert!(matches!(
            render_response_with(&owner, lease, changed, display::signing_response_display),
            Err(VaultNativeStatus::BindingMismatch)
        ));
        for bytes in [vec![], vec![0; MAX_RESPONSE_DISPLAY_INPUT + 1]] {
            assert!(matches!(
                render_response_with(
                    &owner,
                    lease,
                    Zeroizing::new(bytes),
                    display::signing_response_display
                ),
                Err(VaultNativeStatus::ResponseLimit)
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
            Err(VaultNativeStatus::Pending)
        ));
        owner
            .lock()
            .unwrap()
            .commit_response_display(lease, Instant::now())
            .unwrap();
        assert_eq!(
            owner.lock().unwrap().abort_native(lease, Instant::now()),
            VaultNativeStatus::Ok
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
            if failure == 0 {
                assert_eq!(result, Err(VaultNativeStatus::ResourceLimit));
            } else {
                assert!(result.is_err());
            }
            assert!(matches!(owner.lock().unwrap().state, SessionState::Idle));
            assert_eq!(
                owner.lock().unwrap().native_status(lease, Instant::now()),
                VaultNativeStatus::InvalidLease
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
                VaultNativeStatus::Ok
            );
            begin(&mut current, Instant::now()).1
        };
        resume.wait();
        assert!(matches!(
            worker.join().unwrap(),
            Err(VaultNativeStatus::InvalidLease)
        ));
        assert_eq!(
            owner
                .lock()
                .unwrap()
                .native_status(replacement, Instant::now()),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            owner
                .lock()
                .unwrap()
                .abort_native(replacement, Instant::now()),
            VaultNativeStatus::Ok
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
            pending.lifetime.set_deadline_for_test(Instant::now());
            Ok(output)
        });
        assert!(matches!(result, Err(VaultNativeStatus::Expired)));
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
            Err(VaultNativeStatus::ResponseLimit)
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
            Err(VaultNativeStatus::InvalidHandle)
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
                Err(VaultNativeStatus::BindingMismatch)
            ));
            assert!(matches!(owner.state, SessionState::Idle));
        }
    }

    #[test]
    fn begin_is_exclusive_and_json_cannot_get_a_lease_or_authorize() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let (binding, lease) = begin(&mut owner, now);
        assert_eq!(owner.native_status(lease, now), VaultNativeStatus::Ok);
        assert!(matches!(
            owner.begin_native(binding, now),
            Err(VaultNativeStatus::Pending)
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
            VaultNativeStatus::InvalidLease
        );
    }

    #[test]
    fn authorization_rollback_restores_the_exact_review_with_a_fresh_lease() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let (binding, old_lease) = begin(&mut owner, now);
        let rollback = owner.rollback_native(old_lease, now);
        assert_eq!(rollback.status, VaultNativeStatus::Ok);
        assert_eq!(
            owner.native_status(old_lease, now),
            VaultNativeStatus::InvalidLease
        );

        let fresh_lease = owner.begin_native(binding, now).unwrap();
        assert_ne!(fresh_lease.bytes, old_lease.bytes);
        assert_eq!(owner.native_status(fresh_lease, now), VaultNativeStatus::Ok);
        assert_eq!(
            owner.rollback_native(old_lease, now).status,
            VaultNativeStatus::InvalidLease
        );

        let _signing = owner.take_native_operation(fresh_lease, now).unwrap();
        assert_eq!(
            owner.rollback_native(fresh_lease, now).status,
            VaultNativeStatus::InvalidLease
        );
    }

    #[test]
    fn approval_and_signing_keep_the_original_scan_deadline() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let (account, request) = ordinary_wires();
        let start = command(
            &mut owner,
            json!({
                "op":"scanbegin",
                "account":hex::encode(account),
            }),
            now,
        );
        let message = Message::decode(request).unwrap();
        for fragment in vault_protocol::encode_ur_fragments(&message).unwrap() {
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
        let binding = VaultNativeBinding {
            handle: VaultNativeToken {
                bytes: pending.handle,
            },
            request_digest,
            review_hash,
            effect_hash,
        };
        let SessionState::Reviewing(pending) = &mut owner.state else {
            panic!("review");
        };
        pending
            .lifetime
            .set_deadline_for_test(now + SESSION_TIMEOUT);
        let lease = owner
            .begin_native(binding, now + Duration::from_secs(110))
            .unwrap();
        assert_eq!(
            owner.native_status(lease, now + SESSION_TIMEOUT),
            VaultNativeStatus::Expired
        );
        assert!(matches!(owner.state, SessionState::Idle));
        assert!(matches!(
            owner.take_native_operation(lease, now + SESSION_TIMEOUT),
            Err(VaultNativeStatus::InvalidLease)
        ));
    }

    #[test]
    fn old_status_abort_and_finish_preserve_a_newer_operation() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let (_, old) = begin(&mut owner, now);
        assert_eq!(owner.abort_native(old, now), VaultNativeStatus::Ok);
        let (_, current) = begin(&mut owner, now);
        assert_eq!(
            owner.native_status(old, now),
            VaultNativeStatus::InvalidLease
        );
        assert_eq!(
            owner.abort_native(old, now),
            VaultNativeStatus::InvalidLease
        );
        assert!(matches!(
            owner.take_native_operation(old, now),
            Err(VaultNativeStatus::InvalidLease)
        ));
        assert_eq!(owner.native_status(current, now), VaultNativeStatus::Ok);
    }

    #[test]
    fn cancellation_or_reset_during_signing_withholds_late_output() {
        let now = Instant::now();
        for reset in [false, true] {
            let mut owner = SessionOwner::default();
            let (binding, lease) = begin(&mut owner, now);
            let operation = owner.take_native_operation(lease, now).unwrap();
            assert_eq!(owner.native_status(lease, now), VaultNativeStatus::Pending);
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
                Err(VaultNativeStatus::InvalidLease)
            ));
            assert_eq!(owner.native_status(newer, now), VaultNativeStatus::Ok);
        }
    }

    #[test]
    fn multiple_recipient_cancellation_withholds_late_output_and_preserves_new_owner() {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let (binding, _) = reviewed_multiple(&mut owner, now);
        let lease = owner.begin_native(binding, now).unwrap();
        let operation = owner.take_native_operation(lease, now).unwrap();
        assert_eq!(owner.native_status(lease, now), VaultNativeStatus::Pending);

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
            Err(VaultNativeStatus::InvalidLease)
        ));
        assert_eq!(owner.native_status(newer, now), VaultNativeStatus::Ok);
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
                assert!(matches!(result, Err(VaultNativeStatus::SigningFailed)));
                assert!(matches!(owner.lock().unwrap().state, SessionState::Idle));
            }
            assert!(matches!(
                finish_authenticated(&owner, lease, synthetic_payload(true)),
                Err(VaultNativeStatus::InvalidLease)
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
            VaultNativeStatus::InvalidLease
        );
        assert!(matches!(owner.state, SessionState::Responded(_)));
        assert_eq!(
            owner.native_status(lease, now),
            VaultNativeStatus::InvalidLease
        );
        assert_eq!(owner.abort_native(lease, now), VaultNativeStatus::Ok);
        let (_, replacement) = begin(&mut owner, now);
        assert_eq!(
            owner.abort_native(lease, now),
            VaultNativeStatus::InvalidLease
        );
        assert_eq!(owner.native_status(replacement, now), VaultNativeStatus::Ok);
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
                .filter(|result| matches!(result, Err(VaultNativeStatus::InvalidLease)))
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
            if timeout {
                let SessionState::Signing(pending) = &mut owner.state else {
                    panic!("signing operation")
                };
                pending.action_deadline = completed;
            }
            let response = if timeout {
                Ok(Zeroizing::new(vec![1]))
            } else {
                Err(VaultNativeStatus::ResponseLimit)
            };
            let expected = if timeout {
                VaultNativeStatus::Expired
            } else {
                VaultNativeStatus::ResponseLimit
            };
            assert!(
                matches!(owner.commit_native_response(lease, response, completed), Err(error) if error == expected)
            );
            assert!(matches!(owner.state, SessionState::Idle));
            assert_eq!(
                owner.native_status(lease, completed),
                VaultNativeStatus::InvalidLease
            );
        }
    }
}
