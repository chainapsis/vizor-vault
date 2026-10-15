//! Test-only protected validation of producer migration graphs.
//!
//! This is evidence for a future atomic operation contract. It is deliberately
//! not an admission API and does not enable dependent signing in production.

use std::{
    collections::{BTreeMap, BTreeSet},
    fs,
    path::Path,
};

use orchard::{Note, keys::Scope, note::ExtractedNoteCommitment, value::NoteValue};
#[cfg(feature = "native-vault")]
use pczt::roles::signer::{Signer, SpendAuthSignature, extract_orchard_spend_auth_signatures};
use pczt::{Pczt, roles::verifier::Verifier};
#[cfg(feature = "native-vault")]
use seal_protocol::ActionSignature;
use seal_protocol::{
    AccountPairingEnvelopeV1, Message, PoolId, RequestId, ReviewContextCapabilities,
    ReviewContextCommitment, SaplingReviewContextV1,
};
use serde_json::Value;
use sha2::{Digest as _, Sha256};

use crate::{
    AccountContext, NetworkId,
    operation_candidate::{
        FixtureScheduleEntry, KeylessOperationCandidate, ResourceUsage, decode_fixture_candidate,
        refresh_fixture_candidate, revalidate_candidate,
    },
    spend_v2::{
        OutputRoleV2, ReviewPoolV2, SignatureLocationV2, SpendPolicyV2, SpendScopeV2,
        validate_spend_v2,
    },
    transaction_effect_hash,
};

const FIXTURE_SEED: [u8; 32] = [0; 32];
const NODE_DOMAIN: &[u8] = b"zcash-offline-signer/whole-operation-node/test-v1";
const LINK_DOMAIN: &[u8] = b"zcash-offline-signer/whole-operation-link/test-v1";
const OPERATION_DOMAIN: &[u8] = b"zcash-offline-signer/whole-operation-review/test-v1";
const SCHEDULED_OPERATION_DOMAIN: &[u8] = b"zcash-offline-signer/whole-operation-schedule/test-v1";
#[cfg(feature = "native-vault")]
const SIGNED_OPERATION_DOMAIN: &[u8] = b"zcash-offline-signer/whole-operation-signed/test-v1";
// Pinned producer policy at source commit 633ef3f: Standard90Minutes on
// testnet retains ZIP318_TRANSFER_MAX_DELAY_BLOCKS.
const PRODUCER_MAX_SCHEDULE_GAP_BLOCKS: u32 = 576;
const ZIP318_EXPIRY_MODULUS: u32 = 34_560;

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
enum NodeCoordinate {
    Stage { stage: u32, depth: u32 },
    ScheduledPart { part: u32 },
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct CandidateNode {
    fixture: String,
    /// Fixture coordinates remain diagnostic provenance only.
    coordinate: NodeCoordinate,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct InputFact {
    pool: PoolId,
    action: u32,
    value: u64,
    nullifier: [u8; 32],
    recipient: [u8; 43],
    rho: [u8; 32],
    rseed: [u8; 32],
    commitment: [u8; 32],
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct OutputFact {
    pool: PoolId,
    action: u32,
    value: u64,
    nullifier: [u8; 32],
    recipient: [u8; 43],
    rho: [u8; 32],
    rseed: [u8; 32],
    commitment: [u8; 32],
    owned: bool,
    counted_external_payment: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct ProjectedNode {
    candidate: CandidateNode,
    node_id: [u8; 32],
    role: NodeRole,
    effecting_txid: [u8; 32],
    shielded_sighash: [u8; 32],
    required: Vec<SignatureLocationV2>,
    required_inputs: Vec<(ReviewPoolV2, u32, [u8; 32])>,
    expiry_height: u32,
    inputs: Vec<InputFact>,
    outputs: Vec<OutputFact>,
    fee_zat: u64,
    external_payment_zat: u64,
    orchard_output_zat: u64,
    ironwood_output_zat: u64,
    ironwood_positive_outputs: usize,
    ironwood_owned_positive_outputs: usize,
    other_output_zat: u64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum NodeRole {
    Preparation,
    MigrationChild,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct InternalEdge {
    pool: PoolId,
    parent: [u8; 32],
    parent_action: u32,
    child: [u8; 32],
    child_action: u32,
    value: u64,
    receiver: [u8; 43],
    note_commitment: [u8; 32],
    nullifier: [u8; 32],
    spend_link: [u8; 32],
    parent_counted_external_payment: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct ExternalOwnedRoot {
    pool: PoolId,
    node: [u8; 32],
    action: u32,
    value: u64,
    receiver: [u8; 43],
    note_commitment: [u8; 32],
    nullifier: [u8; 32],
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct RetainedOrchardOutput {
    node: [u8; 32],
    action: u32,
    value: u64,
    receiver: [u8; 43],
    note_commitment: [u8; 32],
    nullifier: [u8; 32],
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct GraphNodeReview {
    node_id: [u8; 32],
    role: NodeRole,
    topological_depth: u32,
    effect_hash: [u8; 32],
    shielded_sighash: [u8; 32],
    required: Vec<SignatureLocationV2>,
    fee_zat: u64,
    external_payment_zat: u64,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct DeferredSelector {
    node: [u8; 32],
    pool: ReviewPoolV2,
    action_index: u32,
    nullifier: [u8; 32],
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct GraphTotals {
    required_signatures: u32,
    fee_zat: u64,
    external_payment_zat: u64,
    internal_edge_zat: u64,
    external_root_zat: u64,
    terminal_orchard_output_zat: u64,
    terminal_ironwood_output_zat: u64,
    terminal_other_output_zat: u64,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct ScheduleUnvalidated {
    missing: [&'static str; 4],
}

struct CanonicalTopology {
    order: Vec<[u8; 32]>,
    depth: BTreeMap<[u8; 32], u32>,
}

struct GraphReviewParts<'a> {
    network: NetworkId,
    account_commitment: [u8; 32],
    nodes: &'a [GraphNodeReview],
    edges: &'a [InternalEdge],
    roots: &'a [ExternalOwnedRoot],
    retained_orchard_outputs: &'a [RetainedOrchardOutput],
    selectors: &'a [DeferredSelector],
    totals: &'a GraphTotals,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct OperationProjection {
    network: NetworkId,
    account_commitment: [u8; 32],
    nodes: Vec<GraphNodeReview>,
    edges: Vec<InternalEdge>,
    roots: Vec<ExternalOwnedRoot>,
    retained_orchard_outputs: Vec<RetainedOrchardOutput>,
    deferred_selectors: Vec<DeferredSelector>,
    totals: GraphTotals,
    digest: [u8; 32],
    schedule: ScheduleUnvalidated,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct ValidatedScheduleEntry {
    part_index: u32,
    child_node_id: [u8; 32],
    value_zat: u64,
    block_offset: u32,
    scheduled_height: u32,
    expiry_height: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct ScheduleResourceUsage {
    encoded_bytes: u64,
    aggregate_node_bytes: u64,
    decoder_allocation_bytes: u64,
    node_count: u32,
    schedule_entry_count: u32,
    aggregate_actions: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct ScheduleValidatedProjection {
    graph: OperationProjection,
    review_context_commitment: ReviewContextCommitment,
    correlation_id: [u8; 32],
    keyless_candidate_digest: [u8; 32],
    schedule_origin_height: u32,
    schedule: Vec<ValidatedScheduleEntry>,
    resources: ScheduleResourceUsage,
    approval_digest: [u8; 32],
}

#[derive(Debug, PartialEq, Eq)]
enum ProjectionError {
    Fixture(String),
    InvalidPczt(String),
    ForeignOrMalformedSpend(String),
    AmbiguousInternalEdge,
    DuplicateInternalOutput,
    DuplicateOwnedSpend,
    DuplicateNode,
    InvalidNodeBinding,
    Cycle,
    OrphanNode,
    InvalidProfile,
    InvalidPairing,
    InvalidSchedule,
    KeylessCandidate,
    Overflow,
}

#[cfg(feature = "native-vault")]
#[derive(Clone, Debug, PartialEq, Eq)]
struct SignedOperationNode {
    node_id: [u8; 32],
    request_digest: [u8; 32],
    review_hash: [u8; 32],
    effect_hash: [u8; 32],
    shielded_sighash: [u8; 32],
    signatures: Vec<ActionSignature>,
}

#[cfg(feature = "native-vault")]
#[derive(Clone, Debug, PartialEq, Eq)]
struct SignedWholeOperation {
    /// This test prototype deliberately uses the approved digest as its opaque
    /// operation identity. There is no caller-selected or host-authored ID.
    operation_id: [u8; 32],
    nodes: Vec<SignedOperationNode>,
    response_digest: [u8; 32],
}

#[cfg(feature = "native-vault")]
#[derive(Debug, PartialEq, Eq)]
enum OperationSigningError {
    Projection(ProjectionError),
    ApprovalMismatch,
    LeaseMismatch,
    EntropyUnavailable,
    PairingMismatch,
    NodeBinding,
    SignatureSet,
    SignatureInvalid,
    ResponseBounds,
    InjectedFault,
}

#[cfg(feature = "native-vault")]
struct ProtectedTestSeed {
    bytes: zeroize::Zeroizing<Vec<u8>>,
    drop_observer: Option<std::sync::Arc<std::sync::atomic::AtomicUsize>>,
}

#[cfg(feature = "native-vault")]
impl ProtectedTestSeed {
    fn new(
        bytes: Vec<u8>,
        drop_observer: Option<std::sync::Arc<std::sync::atomic::AtomicUsize>>,
    ) -> Self {
        Self {
            bytes: zeroize::Zeroizing::new(bytes),
            drop_observer,
        }
    }

    fn as_slice(&self) -> &[u8] {
        self.bytes.as_slice()
    }
}

#[cfg(feature = "native-vault")]
impl Drop for ProtectedTestSeed {
    fn drop(&mut self) {
        if let Some(observer) = &self.drop_observer {
            observer.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        }
    }
}

#[cfg(feature = "native-vault")]
struct TestOperationLease(zeroize::Zeroizing<[u8; 32]>);

#[cfg(feature = "native-vault")]
struct WholeOperationSigningOwner {
    evidence: ApprovedFixtureEvidence,
    frozen: ScheduleValidatedProjection,
    lease: TestOperationLease,
}

#[cfg(feature = "native-vault")]
#[derive(Clone, Copy)]
enum TestSigningFault {
    BeforeNode(usize),
    AfterNode(usize),
}

/// Models protected test custody without exposing seed bytes to the projection.
struct SyntheticProtectedAccount(AccountContext);

impl SyntheticProtectedAccount {
    fn open() -> Self {
        Self(
            AccountContext::from_synthetic_seed(NetworkId::Testnet, &FIXTURE_SEED)
                .expect("fixture account derives"),
        )
    }

    fn context(&self) -> &AccountContext {
        &self.0
    }
}

fn fixture_root() -> std::path::PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/producer-contract")
}

fn number(details: &Value, field: &str) -> Result<u32, ProjectionError> {
    details[field]
        .as_u64()
        .and_then(|value| u32::try_from(value).ok())
        .ok_or_else(|| ProjectionError::Fixture(format!("missing {field}")))
}

fn load_candidates(graph_name: &str) -> Result<Vec<CandidateNode>, ProjectionError> {
    let bytes = fs::read(fixture_root().join(graph_name))
        .map_err(|error| ProjectionError::Fixture(error.to_string()))?;
    let graph: Value = serde_json::from_slice(&bytes)
        .map_err(|error| ProjectionError::Fixture(error.to_string()))?;
    let mut nodes = Vec::new();
    for entry in graph["stages"]
        .as_array()
        .ok_or_else(|| ProjectionError::Fixture("stages".to_owned()))?
    {
        let details = &entry["details"];
        nodes.push(CandidateNode {
            fixture: entry["fixture"]
                .as_str()
                .ok_or_else(|| ProjectionError::Fixture("stage fixture".to_owned()))?
                .to_owned(),
            coordinate: NodeCoordinate::Stage {
                stage: number(details, "stage_index")?,
                depth: number(details, "depth")?,
            },
        });
    }
    for entry in graph["children"]
        .as_array()
        .ok_or_else(|| ProjectionError::Fixture("children".to_owned()))?
    {
        let details = &entry["details"];
        nodes.push(CandidateNode {
            fixture: entry["fixture"]
                .as_str()
                .ok_or_else(|| ProjectionError::Fixture("child fixture".to_owned()))?
                .to_owned(),
            coordinate: NodeCoordinate::ScheduledPart {
                part: number(details, "part_index")?,
            },
        });
    }
    Ok(nodes)
}

fn project_node(
    candidate: CandidateNode,
    account: &AccountContext,
) -> Result<ProjectedNode, ProjectionError> {
    let bytes = fs::read(fixture_root().join(&candidate.fixture).join("signer.pczt"))
        .map_err(|error| ProjectionError::Fixture(error.to_string()))?;
    let request = seal_protocol::SigningRequest::new(
        RequestId::new([0x42; 32]),
        NetworkId::Testnet,
        account.account_commitment(),
        bytes.clone(),
    )
    .map_err(|error| ProjectionError::InvalidPczt(error.to_string()))?;
    project_exact_node(candidate, bytes, request, account)
}

fn project_exact_node(
    candidate: CandidateNode,
    bytes: Vec<u8>,
    request: seal_protocol::SigningRequest,
    account: &AccountContext,
) -> Result<ProjectedNode, ProjectionError> {
    if request.network != account.network()
        || request.account_commitment != account.account_commitment()
        || request.pczt() != bytes
    {
        return Err(ProjectionError::InvalidPairing);
    }
    // Single scope invokes the complete existing ownership, commitment, fee,
    // effect and signature-set validator, but grants no dependent authority.
    // This test-only layer derives dependency facts and remains explicitly
    // schedule-unvalidated.
    let validated = validate_spend_v2(
        SpendPolicyV2::provisional(NetworkId::Testnet),
        &request,
        account,
        SpendScopeV2::Single,
    )
    .map_err(|error| ProjectionError::ForeignOrMalformedSpend(error.to_string()))?;
    let review = validated.review();
    let orchard_output_zat = review
        .pool_balances
        .iter()
        .find(|balance| balance.pool == ReviewPoolV2::Orchard)
        .ok_or(ProjectionError::InvalidProfile)?
        .output_zat;
    let ironwood_output_zat = review
        .pool_balances
        .iter()
        .find(|balance| balance.pool == ReviewPoolV2::Ironwood)
        .ok_or(ProjectionError::InvalidProfile)?
        .output_zat;
    let ironwood_positive_outputs = review
        .outputs
        .iter()
        .filter(|output| output.pool == ReviewPoolV2::Ironwood && output.amount_zat > 0)
        .count();
    let ironwood_owned_positive_outputs = review
        .outputs
        .iter()
        .filter(|output| {
            output.pool == ReviewPoolV2::Ironwood
                && output.amount_zat > 0
                && matches!(
                    output.role,
                    OutputRoleV2::OwnedExternalPayment | OutputRoleV2::OwnedInternal
                )
        })
        .count();
    let other_output_zat = review
        .pool_balances
        .iter()
        .filter(|balance| {
            matches!(
                balance.pool,
                ReviewPoolV2::Transparent | ReviewPoolV2::Sapling
            )
        })
        .try_fold(0u64, |total, balance| total.checked_add(balance.output_zat))
        .ok_or(ProjectionError::Overflow)?;
    let role = if review
        .outputs
        .iter()
        .any(|output| output.pool == ReviewPoolV2::Ironwood && output.amount_zat > 0)
    {
        NodeRole::MigrationChild
    } else {
        NodeRole::Preparation
    };
    let shielded_sighash = *validated.shielded_sighash();
    let required = validated.required_signatures().to_vec();
    let required_inputs = review
        .inputs
        .iter()
        .filter(|input| input.authorization == crate::spend_v2::InputAuthorizationV2::Required)
        .map(|input| (input.pool, input.action_index, input.nullifier))
        .collect();
    let mut pczt =
        Pczt::parse(&bytes).map_err(|error| ProjectionError::InvalidPczt(format!("{error:?}")))?;
    pczt.resolve_fields()
        .map_err(|error| ProjectionError::InvalidPczt(format!("{error:?}")))?;
    let effecting_txid = transaction_effect_hash(pczt.clone())
        .map_err(|error| ProjectionError::InvalidPczt(error.to_string()))?;
    let mut inputs = Vec::new();
    let mut outputs = Vec::new();
    Verifier::new(pczt)
        .with_orchard::<String, _>(|bundle| {
            for (index, action) in bundle.actions().iter().enumerate() {
                action
                    .output()
                    .verify_note_commitment(action.spend())
                    .map_err(pczt::roles::verifier::OrchardError::Verify)?;
                let spend_value = action
                    .spend()
                    .value()
                    .ok_or_else(|| pczt::roles::verifier::OrchardError::Custom("value".into()))?
                    .inner();
                if spend_value > 0 {
                    action
                        .spend()
                        .verify_nullifier(Some(&account.orchard_fvk))
                        .map_err(pczt::roles::verifier::OrchardError::Verify)?;
                    action
                        .spend()
                        .verify_rk(Some(&account.orchard_fvk))
                        .map_err(pczt::roles::verifier::OrchardError::Verify)?;
                    let recipient = action.spend().recipient().ok_or_else(|| {
                        pczt::roles::verifier::OrchardError::Custom("recipient".into())
                    })?;
                    let rho = action
                        .spend()
                        .rho()
                        .ok_or_else(|| pczt::roles::verifier::OrchardError::Custom("rho".into()))?;
                    let rseed = action.spend().rseed().ok_or_else(|| {
                        pczt::roles::verifier::OrchardError::Custom("rseed".into())
                    })?;
                    let note = Note::from_parts(
                        recipient,
                        NoteValue::from_raw(spend_value),
                        rho,
                        rseed,
                        *action.spend().note_version(),
                    )
                    .into_option()
                    .ok_or_else(|| pczt::roles::verifier::OrchardError::Custom("note".into()))?;
                    inputs.push(InputFact {
                        pool: PoolId::Orchard,
                        action: index as u32,
                        value: spend_value,
                        nullifier: action.spend().nullifier().to_bytes(),
                        recipient: recipient.to_raw_address_bytes(),
                        rho: rho.to_bytes(),
                        rseed: *rseed.as_bytes(),
                        commitment: ExtractedNoteCommitment::from(note.commitment()).to_bytes(),
                    });
                }

                let output_value = action
                    .output()
                    .value()
                    .ok_or_else(|| pczt::roles::verifier::OrchardError::Custom("value".into()))?
                    .inner();
                if output_value > 0 {
                    let recipient = action.output().recipient().ok_or_else(|| {
                        pczt::roles::verifier::OrchardError::Custom("recipient".into())
                    })?;
                    let rseed = action.output().rseed().ok_or_else(|| {
                        pczt::roles::verifier::OrchardError::Custom("rseed".into())
                    })?;
                    let rho =
                        orchard::note::Rho::from_bytes(&action.spend().nullifier().to_bytes())
                            .into_option()
                            .ok_or_else(|| {
                                pczt::roles::verifier::OrchardError::Custom("rho".into())
                            })?;
                    let note = Note::from_parts(
                        recipient,
                        NoteValue::from_raw(output_value),
                        rho,
                        rseed,
                        *action.output().note_version(),
                    )
                    .into_option()
                    .ok_or_else(|| pczt::roles::verifier::OrchardError::Custom("note".into()))?;
                    let commitment = ExtractedNoteCommitment::from(note.commitment()).to_bytes();
                    if commitment != action.output().cmx().to_bytes() {
                        return Err(pczt::roles::verifier::OrchardError::Custom(
                            "commitment".into(),
                        ));
                    }
                    outputs.push(OutputFact {
                        pool: PoolId::Orchard,
                        action: index as u32,
                        value: output_value,
                        nullifier: note.nullifier(&account.orchard_fvk).to_bytes(),
                        recipient: recipient.to_raw_address_bytes(),
                        rho: rho.to_bytes(),
                        rseed: *rseed.as_bytes(),
                        commitment,
                        owned: account.orchard_fvk.scope_for_address(&recipient).is_some(),
                        counted_external_payment: matches!(
                            account.orchard_fvk.scope_for_address(&recipient),
                            Some(Scope::External)
                        ),
                    });
                }
            }
            Ok(())
        })
        .map_err(|error| ProjectionError::ForeignOrMalformedSpend(format!("{error:?}")))?;
    Ok(ProjectedNode {
        candidate,
        node_id: hash_node(effecting_txid, shielded_sighash, &required),
        role,
        effecting_txid,
        shielded_sighash,
        required,
        required_inputs,
        expiry_height: review.expiry_height,
        inputs,
        outputs,
        fee_zat: review.fee_zat,
        external_payment_zat: review.external_payment_zat,
        orchard_output_zat,
        ironwood_output_zat,
        ironwood_positive_outputs,
        ironwood_owned_positive_outputs,
        other_output_zat,
    })
}

fn hash_node(
    effect_hash: [u8; 32],
    shielded_sighash: [u8; 32],
    required: &[SignatureLocationV2],
) -> [u8; 32] {
    let mut hash = Sha256::new();
    hash.update(NODE_DOMAIN);
    hash.update(effect_hash);
    hash.update(shielded_sighash);
    hash.update((required.len() as u32).to_be_bytes());
    for location in required {
        hash.update([location.pool as u8]);
        hash.update(location.action_index.to_be_bytes());
    }
    hash.finalize().into()
}

fn same_note(output: &OutputFact, input: &InputFact) -> bool {
    output.pool == input.pool
        && output.value == input.value
        && output.nullifier == input.nullifier
        && output.recipient == input.recipient
        && output.rho == input.rho
        && output.rseed == input.rseed
        && output.commitment == input.commitment
}

fn hash_link(
    parent: [u8; 32],
    output: &OutputFact,
    child: [u8; 32],
    input: &InputFact,
) -> [u8; 32] {
    let mut hash = Sha256::new();
    hash.update(LINK_DOMAIN);
    hash.update([output.pool as u8]);
    hash.update(parent);
    hash.update(output.action.to_be_bytes());
    hash.update(child);
    hash.update(input.action.to_be_bytes());
    hash.update(input.value.to_be_bytes());
    hash.update(input.recipient);
    hash.update(input.commitment);
    hash.update(input.nullifier);
    hash.finalize().into()
}

fn project_graph(graph_name: &str) -> Result<OperationProjection, ProjectionError> {
    let custody = SyntheticProtectedAccount::open();
    let candidates = load_candidates(graph_name)?;
    let nodes = candidates
        .into_iter()
        .map(|candidate| project_node(candidate, custody.context()))
        .collect::<Result<Vec<_>, _>>()?;
    assemble_projection(nodes, custody.context())
}

#[derive(Clone)]
struct ApprovedFixtureEvidence {
    account: AccountContext,
    review_context_commitment: ReviewContextCommitment,
    #[cfg(feature = "native-vault")]
    pairing_bytes: Vec<u8>,
    candidate: KeylessOperationCandidate,
    projected: Vec<([u8; 32], ProjectedNode)>,
}

fn approved_fixture_root() -> std::path::PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/approved-schedule-producer")
}

fn fixture_u64(value: &Value, field: &str) -> Result<u64, ProjectionError> {
    value[field]
        .as_u64()
        .ok_or_else(|| ProjectionError::Fixture(format!("missing {field}")))
}

fn authenticated_pairing_context(
    pairing_bytes: &[u8],
    authenticated_seed: &[u8],
) -> Result<(AccountContext, ReviewContextCommitment), ProjectionError> {
    let Message::AccountPairingEnvelopeV1(pairing) =
        Message::decode(pairing_bytes).map_err(|_| ProjectionError::InvalidPairing)?
    else {
        return Err(ProjectionError::InvalidPairing);
    };
    let account = AccountContext::from_pairing_envelope(&pairing)
        .map_err(|_| ProjectionError::InvalidPairing)?;
    let derived = AccountContext::from_synthetic_seed(NetworkId::Testnet, authenticated_seed)
        .map_err(|_| ProjectionError::InvalidPairing)?;
    if account.network() != NetworkId::Testnet
        || account.account_commitment() != pairing.base_account.account_commitment
        || account.orchard_fvk.to_bytes() != derived.orchard_fvk.to_bytes()
        || account.sapling_fvk.as_ref().map(|key| key.to_bytes())
            != derived.sapling_fvk.as_ref().map(|key| key.to_bytes())
    {
        return Err(ProjectionError::InvalidPairing);
    }
    let review_context_commitment = account
        .review_context_commitment()
        .ok_or(ProjectionError::InvalidPairing)?;
    Ok((account, review_context_commitment))
}

fn load_approved_fixture(
    fixture_name: &str,
    authenticated_seed: &[u8],
) -> Result<ApprovedFixtureEvidence, ProjectionError> {
    let root = approved_fixture_root().join(fixture_name);
    let manifest_bytes = fs::read(root.join("manifest.json"))
        .map_err(|e| ProjectionError::Fixture(e.to_string()))?;
    let manifest: Value = serde_json::from_slice(&manifest_bytes)
        .map_err(|e| ProjectionError::Fixture(e.to_string()))?;
    if manifest["schema"].as_str() != Some("vizor.producer-approved-schedule.fixture.v1")
        || manifest["network"].as_str() != Some("testnet")
        || manifest["public_seed_hex"].as_str() != Some(&"00".repeat(32))
    {
        return Err(ProjectionError::Fixture("fixture identity".to_owned()));
    }

    let pairing_bytes = fs::read(root.join("account-pairing.cbor"))
        .map_err(|e| ProjectionError::Fixture(e.to_string()))?;
    let (account, review_context_commitment) =
        authenticated_pairing_context(&pairing_bytes, authenticated_seed)?;

    let node_values = manifest["nodes"]
        .as_array()
        .ok_or_else(|| ProjectionError::Fixture("nodes".to_owned()))?;
    let mut node_bytes = Vec::with_capacity(node_values.len());
    let mut request_bytes = Vec::with_capacity(node_values.len());
    let mut expected_roles = Vec::with_capacity(node_values.len());
    for (index, node) in node_values.iter().enumerate() {
        if fixture_u64(node, "local_pczt_index")? != index as u64 {
            return Err(ProjectionError::Fixture(
                "non-canonical local index".to_owned(),
            ));
        }
        let role = match node["role"].as_str() {
            Some("preparation") => NodeRole::Preparation,
            Some("migration") => NodeRole::MigrationChild,
            _ => return Err(ProjectionError::Fixture("node role".to_owned())),
        };
        let directory = root.join(format!("nodes/{index:03}"));
        node_bytes.push(
            fs::read(directory.join("compact.pczt"))
                .map_err(|e| ProjectionError::Fixture(e.to_string()))?,
        );
        request_bytes.push(
            fs::read(directory.join("single-request.cbor"))
                .map_err(|e| ProjectionError::Fixture(e.to_string()))?,
        );
        expected_roles.push(role);
    }

    let schedule_value = &manifest["schedule"];
    let schedule_origin_height =
        u32::try_from(fixture_u64(schedule_value, "schedule_origin_height")?)
            .map_err(|_| ProjectionError::Overflow)?;
    let entries = schedule_value["entries"]
        .as_array()
        .ok_or_else(|| ProjectionError::Fixture("schedule entries".to_owned()))?;
    let schedule = entries
        .iter()
        .map(|entry| {
            Ok(FixtureScheduleEntry {
                part_index: u32::try_from(fixture_u64(entry, "part_index")?)
                    .map_err(|_| ProjectionError::Overflow)?,
                local_child_pczt_index: usize::try_from(fixture_u64(
                    entry,
                    "local_child_pczt_index",
                )?)
                .map_err(|_| ProjectionError::Overflow)?,
                value_zat: fixture_u64(entry, "value_zat")?,
                block_offset: u32::try_from(fixture_u64(entry, "block_offset")?)
                    .map_err(|_| ProjectionError::Overflow)?,
            })
        })
        .collect::<Result<Vec<_>, ProjectionError>>()?;
    let correlation_id: [u8; 32] = Sha256::digest(&manifest_bytes).into();
    let candidate = decode_fixture_candidate(
        NetworkId::Testnet,
        correlation_id,
        schedule_origin_height,
        &node_bytes,
        &schedule,
    )
    .map_err(|_| ProjectionError::KeylessCandidate)?;

    let mut projected = Vec::with_capacity(candidate.nodes.len());
    for candidate_node in &candidate.nodes {
        let local_index = node_bytes
            .iter()
            .position(|bytes| bytes == &candidate_node.pczt)
            .ok_or(ProjectionError::KeylessCandidate)?;
        let Message::SigningRequest(request) = Message::decode(&request_bytes[local_index])
            .map_err(|_| ProjectionError::InvalidPairing)?
        else {
            return Err(ProjectionError::InvalidPairing);
        };
        let part = schedule
            .iter()
            .find(|entry| entry.local_child_pczt_index == local_index)
            .map(|entry| entry.part_index);
        let coordinate = match expected_roles[local_index] {
            NodeRole::Preparation => NodeCoordinate::Stage {
                stage: u32::try_from(local_index).map_err(|_| ProjectionError::Overflow)?,
                depth: 0,
            },
            NodeRole::MigrationChild => NodeCoordinate::ScheduledPart {
                part: part.ok_or(ProjectionError::InvalidSchedule)?,
            },
        };
        let node = project_exact_node(
            CandidateNode {
                fixture: format!(
                    "approved-schedule-producer/{fixture_name}/nodes/{local_index:03}"
                ),
                coordinate,
            },
            candidate_node.pczt.clone(),
            request,
            &account,
        )?;
        if node.role != expected_roles[local_index] {
            return Err(ProjectionError::InvalidProfile);
        }
        projected.push((candidate_node.provisional_identity, node));
    }
    Ok(ApprovedFixtureEvidence {
        account,
        review_context_commitment,
        #[cfg(feature = "native-vault")]
        pairing_bytes,
        candidate,
        projected,
    })
}

fn project_approved_fixture(
    fixture_name: &str,
) -> Result<ScheduleValidatedProjection, ProjectionError> {
    let evidence = load_approved_fixture(fixture_name, &FIXTURE_SEED)?;
    finalize_approved_schedule(evidence)
}

fn refresh_approved_candidate(
    evidence: &mut ApprovedFixtureEvidence,
) -> Result<(), ProjectionError> {
    evidence.candidate = refresh_fixture_candidate(&evidence.candidate)
        .map_err(|_| ProjectionError::KeylessCandidate)?;
    Ok(())
}

fn assemble_projection(
    nodes: Vec<ProjectedNode>,
    account: &AccountContext,
) -> Result<OperationProjection, ProjectionError> {
    let mut owned_spends = BTreeSet::new();
    for node in &nodes {
        let mut required = node.required.clone();
        required.sort_by_key(|location| (location.pool as u8, location.action_index));
        if required != node.required
            || required.windows(2).any(|pair| pair[0] == pair[1])
            || hash_node(node.effecting_txid, node.shielded_sighash, &node.required) != node.node_id
        {
            return Err(ProjectionError::InvalidNodeBinding);
        }
        let expected = required
            .iter()
            .map(|location| (location.pool as u8, location.action_index))
            .collect::<Vec<_>>();
        let mut actual = node
            .required_inputs
            .iter()
            .map(|(pool, action, _)| (*pool as u8, *action))
            .collect::<Vec<_>>();
        actual.sort_unstable();
        if actual != expected || actual.windows(2).any(|pair| pair[0] == pair[1]) {
            return Err(ProjectionError::InvalidNodeBinding);
        }
        for (pool, _, nullifier) in &node.required_inputs {
            if !owned_spends.insert((*pool as u8, *nullifier)) {
                return Err(ProjectionError::DuplicateOwnedSpend);
            }
        }
    }
    let mut unique_nodes = BTreeSet::new();
    if nodes.iter().any(|node| !unique_nodes.insert(node.node_id)) {
        return Err(ProjectionError::DuplicateNode);
    }
    let mut edges = Vec::new();
    let mut roots = Vec::new();
    let mut consumed = BTreeSet::new();
    for child_index in 0..nodes.len() {
        for input in &nodes[child_index].inputs {
            let matches = nodes
                .iter()
                .enumerate()
                .filter(|(parent_index, _)| *parent_index != child_index)
                .flat_map(|(parent_index, parent)| {
                    parent
                        .outputs
                        .iter()
                        .filter(move |output| same_note(output, input))
                        .map(move |output| (parent_index, output))
                })
                .collect::<Vec<_>>();
            if matches.is_empty() {
                roots.push(ExternalOwnedRoot {
                    pool: input.pool,
                    node: nodes[child_index].node_id,
                    action: input.action,
                    value: input.value,
                    receiver: input.recipient,
                    note_commitment: input.commitment,
                    nullifier: input.nullifier,
                });
                continue;
            }
            if matches.len() != 1 {
                return Err(ProjectionError::AmbiguousInternalEdge);
            }
            let (parent_index, output) = matches[0];
            if !consumed.insert((nodes[parent_index].node_id, output.action)) {
                return Err(ProjectionError::DuplicateInternalOutput);
            }
            edges.push(InternalEdge {
                pool: input.pool,
                parent: nodes[parent_index].node_id,
                parent_action: output.action,
                child: nodes[child_index].node_id,
                child_action: input.action,
                value: input.value,
                receiver: input.recipient,
                note_commitment: input.commitment,
                nullifier: input.nullifier,
                spend_link: hash_link(
                    nodes[parent_index].node_id,
                    output,
                    nodes[child_index].node_id,
                    input,
                ),
                parent_counted_external_payment: output.counted_external_payment,
            });
        }
    }

    let topology = canonical_topological_order(&nodes, &edges)?;
    validate_plan_first_profiles(&nodes, &edges)?;
    reject_orphans(&nodes, &edges)?;
    edges.sort_by_key(|edge| {
        (
            edge.parent,
            edge.parent_action,
            edge.child,
            edge.child_action,
        )
    });
    roots.sort_by_key(|root| (root.pool as u8, root.nullifier, root.node, root.action));
    let mut retained_orchard_outputs = nodes
        .iter()
        .filter(|node| node.role == NodeRole::Preparation)
        .flat_map(|node| {
            node.outputs
                .iter()
                .filter(|output| !consumed.contains(&(node.node_id, output.action)))
                .map(|output| RetainedOrchardOutput {
                    node: node.node_id,
                    action: output.action,
                    value: output.value,
                    receiver: output.recipient,
                    note_commitment: output.commitment,
                    nullifier: output.nullifier,
                })
        })
        .collect::<Vec<_>>();
    retained_orchard_outputs.sort_by_key(|output| (output.node, output.action));
    let by_id = nodes
        .iter()
        .map(|node| (node.node_id, node))
        .collect::<BTreeMap<_, _>>();
    let incoming = edges.iter().map(|edge| edge.child).collect::<BTreeSet<_>>();
    let mut deferred_selectors = Vec::new();
    for node_id in &topology.order {
        let node = by_id[node_id];
        if node.role == NodeRole::MigrationChild || incoming.contains(node_id) {
            for location in &node.required {
                let input = node
                    .required_inputs
                    .iter()
                    .find(|(pool, action, _)| {
                        *pool == location.pool && *action == location.action_index
                    })
                    .ok_or(ProjectionError::InvalidNodeBinding)?;
                deferred_selectors.push(DeferredSelector {
                    node: *node_id,
                    pool: location.pool,
                    action_index: location.action_index,
                    nullifier: input.2,
                });
            }
        }
    }
    deferred_selectors.sort_by_key(|selector| {
        (
            selector.node,
            selector.pool as u8,
            selector.action_index,
            selector.nullifier,
        )
    });
    let reviews = topology
        .order
        .iter()
        .map(|node_id| {
            let node = by_id[node_id];
            GraphNodeReview {
                node_id: *node_id,
                role: node.role,
                topological_depth: topology.depth[node_id],
                effect_hash: node.effecting_txid,
                shielded_sighash: node.shielded_sighash,
                required: node.required.clone(),
                fee_zat: node.fee_zat,
                external_payment_zat: node.external_payment_zat,
            }
        })
        .collect::<Vec<_>>();
    let gross_external_payment_zat =
        checked_sum(reviews.iter().map(|node| node.external_payment_zat))?;
    let internal_review_payment_zat = checked_sum(
        edges
            .iter()
            .filter(|edge| edge.parent_counted_external_payment)
            .map(|edge| edge.value),
    )?;
    let internal_edge_zat = checked_sum(edges.iter().map(|edge| edge.value))?;
    let gross_orchard_output_zat = checked_sum(nodes.iter().map(|node| node.orchard_output_zat))?;
    let external_root_zat = checked_sum(roots.iter().map(|root| root.value))?;
    let terminal_orchard_output_zat = gross_orchard_output_zat
        .checked_sub(internal_edge_zat)
        .ok_or(ProjectionError::Overflow)?;
    let terminal_ironwood_output_zat =
        checked_sum(nodes.iter().map(|node| node.ironwood_output_zat))?;
    let terminal_other_output_zat = checked_sum(nodes.iter().map(|node| node.other_output_zat))?;
    let fee_zat = checked_sum(reviews.iter().map(|node| node.fee_zat))?;
    let balanced = terminal_orchard_output_zat
        .checked_add(terminal_ironwood_output_zat)
        .and_then(|value| value.checked_add(terminal_other_output_zat))
        .and_then(|value| value.checked_add(fee_zat))
        .ok_or(ProjectionError::Overflow)?;
    if balanced != external_root_zat {
        return Err(ProjectionError::InvalidProfile);
    }
    let totals = GraphTotals {
        required_signatures: reviews
            .iter()
            .try_fold(0u32, |total, node| {
                total.checked_add(u32::try_from(node.required.len()).ok()?)
            })
            .ok_or(ProjectionError::Overflow)?,
        fee_zat,
        external_payment_zat: gross_external_payment_zat
            .checked_sub(internal_review_payment_zat)
            .ok_or(ProjectionError::Overflow)?,
        internal_edge_zat,
        external_root_zat,
        terminal_orchard_output_zat,
        terminal_ironwood_output_zat,
        terminal_other_output_zat,
    };
    let account_commitment = *account.account_commitment().as_bytes();
    let digest = hash_operation(GraphReviewParts {
        network: account.network(),
        account_commitment,
        nodes: &reviews,
        edges: &edges,
        roots: &roots,
        retained_orchard_outputs: &retained_orchard_outputs,
        selectors: &deferred_selectors,
        totals: &totals,
    });
    Ok(OperationProjection {
        network: account.network(),
        account_commitment,
        nodes: reviews,
        edges,
        roots,
        retained_orchard_outputs,
        deferred_selectors,
        totals,
        digest,
        schedule: ScheduleUnvalidated {
            missing: [
                "schedule_origin_height",
                "execution_order",
                "part_index",
                "block_offset",
            ],
        },
    })
}

fn canonical_zip318_expiry(scheduled_height: u32) -> Result<u32, ProjectionError> {
    let boundary = scheduled_height - (scheduled_height % ZIP318_EXPIRY_MODULUS);
    boundary
        .checked_add(
            ZIP318_EXPIRY_MODULUS
                .checked_mul(2)
                .ok_or(ProjectionError::Overflow)?,
        )
        .ok_or(ProjectionError::Overflow)
}

fn schedule_resources(resources: &ResourceUsage) -> Result<ScheduleResourceUsage, ProjectionError> {
    Ok(ScheduleResourceUsage {
        encoded_bytes: u64::try_from(resources.encoded_bytes)
            .map_err(|_| ProjectionError::Overflow)?,
        aggregate_node_bytes: u64::try_from(resources.aggregate_node_bytes)
            .map_err(|_| ProjectionError::Overflow)?,
        decoder_allocation_bytes: u64::try_from(resources.decoder_allocation_bytes)
            .map_err(|_| ProjectionError::Overflow)?,
        node_count: u32::try_from(resources.node_count).map_err(|_| ProjectionError::Overflow)?,
        schedule_entry_count: u32::try_from(resources.schedule_entry_count)
            .map_err(|_| ProjectionError::Overflow)?,
        aggregate_actions: u32::try_from(resources.aggregate_actions)
            .map_err(|_| ProjectionError::Overflow)?,
    })
}

fn finalize_approved_schedule(
    evidence: ApprovedFixtureEvidence,
) -> Result<ScheduleValidatedProjection, ProjectionError> {
    revalidate_candidate(&evidence.candidate).map_err(|_| ProjectionError::KeylessCandidate)?;
    if evidence.candidate.network != evidence.account.network()
        || evidence.review_context_commitment
            != evidence
                .account
                .review_context_commitment()
                .ok_or(ProjectionError::InvalidPairing)?
    {
        return Err(ProjectionError::InvalidPairing);
    }
    let projected_by_provisional = evidence
        .projected
        .iter()
        .map(|(provisional, node)| (*provisional, node))
        .collect::<BTreeMap<_, _>>();
    if projected_by_provisional.len() != evidence.projected.len() {
        return Err(ProjectionError::InvalidNodeBinding);
    }
    let candidate_nodes = evidence
        .candidate
        .nodes
        .iter()
        .map(|node| node.provisional_identity)
        .collect::<BTreeSet<_>>();
    if candidate_nodes != projected_by_provisional.keys().copied().collect() {
        return Err(ProjectionError::InvalidNodeBinding);
    }
    // Cached projection facts must come from the exact frozen PCZT selected by
    // each provisional identity. Equal key sets cannot bind tuple values.
    for candidate in &evidence.candidate.nodes {
        let projected = projected_by_provisional
            .get(&candidate.provisional_identity)
            .ok_or(ProjectionError::InvalidNodeBinding)?;
        let request = seal_protocol::SigningRequest::new(
            RequestId::new(evidence.candidate.correlation_id),
            evidence.candidate.network,
            evidence.account.account_commitment(),
            candidate.pczt.clone(),
        )
        .map_err(|_| ProjectionError::InvalidNodeBinding)?;
        let rebuilt = project_exact_node(
            projected.candidate.clone(),
            candidate.pczt.clone(),
            request,
            &evidence.account,
        )?;
        if rebuilt != **projected {
            return Err(ProjectionError::InvalidNodeBinding);
        }
    }
    let projected_nodes = evidence
        .projected
        .iter()
        .map(|(_, node)| node.clone())
        .collect::<Vec<_>>();
    let migration_nodes = projected_nodes
        .iter()
        .filter(|node| node.role == NodeRole::MigrationChild)
        .map(|node| node.node_id)
        .collect::<BTreeSet<_>>();
    let graph = assemble_projection(projected_nodes, &evidence.account)?;

    let mut previous_offset = 0u32;
    let mut seen_parts = BTreeSet::new();
    let mut seen_nodes = BTreeSet::new();
    let mut schedule = Vec::with_capacity(evidence.candidate.schedule.len());
    for entry in &evidence.candidate.schedule {
        let gap = entry
            .block_offset
            .checked_sub(previous_offset)
            .ok_or(ProjectionError::InvalidSchedule)?;
        if gap > PRODUCER_MAX_SCHEDULE_GAP_BLOCKS || !seen_parts.insert(entry.part_index) {
            return Err(ProjectionError::InvalidSchedule);
        }
        let node = projected_by_provisional
            .get(&entry.child_provisional_identity)
            .ok_or(ProjectionError::InvalidSchedule)?;
        if node.role != NodeRole::MigrationChild
            || !seen_nodes.insert(node.node_id)
            || node.ironwood_output_zat != entry.value_zat
            || node.inputs.len() != 1
            || node.inputs[0].value
                != entry
                    .value_zat
                    .checked_add(node.fee_zat)
                    .ok_or(ProjectionError::Overflow)?
        {
            return Err(ProjectionError::InvalidSchedule);
        }
        let scheduled_height = evidence
            .candidate
            .schedule_origin_height
            .checked_add(entry.block_offset)
            .ok_or(ProjectionError::Overflow)?;
        let expiry_height = canonical_zip318_expiry(scheduled_height)?;
        if expiry_height != node.expiry_height {
            return Err(ProjectionError::InvalidSchedule);
        }
        schedule.push(ValidatedScheduleEntry {
            part_index: entry.part_index,
            child_node_id: node.node_id,
            value_zat: entry.value_zat,
            block_offset: entry.block_offset,
            scheduled_height,
            expiry_height,
        });
        previous_offset = entry.block_offset;
    }
    if seen_nodes != migration_nodes
        || seen_parts.len() != migration_nodes.len()
        || evidence.candidate.resources.schedule_entry_count != migration_nodes.len()
    {
        return Err(ProjectionError::InvalidSchedule);
    }
    let resources = schedule_resources(&evidence.candidate.resources)?;
    let approval_digest = hash_scheduled_operation(
        &graph,
        evidence.review_context_commitment,
        evidence.candidate.correlation_id,
        evidence.candidate.candidate_digest,
        evidence.candidate.schedule_origin_height,
        &schedule,
        &resources,
    );
    Ok(ScheduleValidatedProjection {
        graph,
        review_context_commitment: evidence.review_context_commitment,
        correlation_id: evidence.candidate.correlation_id,
        keyless_candidate_digest: evidence.candidate.candidate_digest,
        schedule_origin_height: evidence.candidate.schedule_origin_height,
        schedule,
        resources,
        approval_digest,
    })
}

#[allow(clippy::too_many_arguments)]
fn hash_scheduled_operation(
    graph: &OperationProjection,
    review_context_commitment: ReviewContextCommitment,
    correlation_id: [u8; 32],
    candidate_digest: [u8; 32],
    schedule_origin_height: u32,
    schedule: &[ValidatedScheduleEntry],
    resources: &ScheduleResourceUsage,
) -> [u8; 32] {
    let mut hash = Sha256::new();
    hash.update(SCHEDULED_OPERATION_DOMAIN);
    hash.update([graph.network as u8]);
    hash.update(graph.account_commitment);
    hash.update(review_context_commitment.as_bytes());
    hash.update(correlation_id);
    hash.update(candidate_digest);
    hash.update(graph.digest);
    hash.update(schedule_origin_height.to_be_bytes());
    hash.update((schedule.len() as u32).to_be_bytes());
    for entry in schedule {
        hash.update(entry.part_index.to_be_bytes());
        hash.update(entry.child_node_id);
        hash.update(entry.value_zat.to_be_bytes());
        hash.update(entry.block_offset.to_be_bytes());
        hash.update(entry.scheduled_height.to_be_bytes());
        hash.update(entry.expiry_height.to_be_bytes());
    }
    hash.update(resources.encoded_bytes.to_be_bytes());
    hash.update(resources.aggregate_node_bytes.to_be_bytes());
    hash.update(resources.decoder_allocation_bytes.to_be_bytes());
    hash.update(resources.node_count.to_be_bytes());
    hash.update(resources.schedule_entry_count.to_be_bytes());
    hash.update(resources.aggregate_actions.to_be_bytes());
    hash.finalize().into()
}

fn validate_plan_first_profiles(
    nodes: &[ProjectedNode],
    edges: &[InternalEdge],
) -> Result<(), ProjectionError> {
    let outgoing = edges
        .iter()
        .map(|edge| edge.parent)
        .collect::<BTreeSet<_>>();
    for node in nodes {
        if node
            .required_inputs
            .iter()
            .any(|(pool, _, _)| *pool != ReviewPoolV2::Orchard)
        {
            return Err(ProjectionError::InvalidProfile);
        }
        match node.role {
            NodeRole::Preparation => {
                if node.ironwood_output_zat != 0
                    || node.other_output_zat != 0
                    || node.outputs.iter().any(|output| !output.owned)
                {
                    return Err(ProjectionError::InvalidProfile);
                }
            }
            NodeRole::MigrationChild => {
                if outgoing.contains(&node.node_id)
                    || node.inputs.len() != 1
                    || node.orchard_output_zat != 0
                    || node.other_output_zat != 0
                    || node.ironwood_positive_outputs != 1
                    || node.ironwood_owned_positive_outputs != 1
                    || node.ironwood_output_zat == 0
                    || node.inputs[0].value
                        != node
                            .ironwood_output_zat
                            .checked_add(node.fee_zat)
                            .ok_or(ProjectionError::Overflow)?
                {
                    return Err(ProjectionError::InvalidProfile);
                }
                let funding = &node.inputs[0];
                if !node
                    .required_inputs
                    .iter()
                    .any(|(pool, action, nullifier)| {
                        *pool == ReviewPoolV2::Orchard
                            && *action == funding.action
                            && *nullifier == funding.nullifier
                    })
                {
                    return Err(ProjectionError::InvalidProfile);
                }
            }
        }
    }
    Ok(())
}

fn checked_sum(mut values: impl Iterator<Item = u64>) -> Result<u64, ProjectionError> {
    values
        .try_fold(0u64, |total, value| total.checked_add(value))
        .ok_or(ProjectionError::Overflow)
}

fn canonical_topological_order(
    nodes: &[ProjectedNode],
    edges: &[InternalEdge],
) -> Result<CanonicalTopology, ProjectionError> {
    let mut indegree = nodes
        .iter()
        .map(|node| (node.node_id, 0usize))
        .collect::<BTreeMap<_, _>>();
    let mut children = BTreeMap::<[u8; 32], Vec<[u8; 32]>>::new();
    for edge in edges {
        *indegree
            .get_mut(&edge.child)
            .ok_or(ProjectionError::Cycle)? += 1;
        children.entry(edge.parent).or_default().push(edge.child);
    }
    for child_ids in children.values_mut() {
        child_ids.sort_unstable();
    }
    let mut ready = indegree
        .iter()
        .filter_map(|(id, count)| (*count == 0).then_some(*id))
        .collect::<BTreeSet<_>>();
    let mut order = Vec::with_capacity(nodes.len());
    let mut depth = nodes
        .iter()
        .map(|node| (node.node_id, 0u32))
        .collect::<BTreeMap<_, _>>();
    while let Some(node_id) = ready.pop_first() {
        order.push(node_id);
        for child in children.get(&node_id).into_iter().flatten() {
            let next_depth = depth[&node_id]
                .checked_add(1)
                .ok_or(ProjectionError::Overflow)?;
            depth
                .entry(*child)
                .and_modify(|current| *current = (*current).max(next_depth));
            let count = indegree.get_mut(child).ok_or(ProjectionError::Cycle)?;
            *count -= 1;
            if *count == 0 {
                ready.insert(*child);
            }
        }
    }
    if order.len() != nodes.len() {
        return Err(ProjectionError::Cycle);
    }
    order.sort_by_key(|node_id| (depth[node_id], *node_id));
    Ok(CanonicalTopology { order, depth })
}

fn reject_orphans(nodes: &[ProjectedNode], edges: &[InternalEdge]) -> Result<(), ProjectionError> {
    let mut reaches_migration = nodes
        .iter()
        .filter(|node| node.role == NodeRole::MigrationChild)
        .map(|node| node.node_id)
        .collect::<BTreeSet<_>>();
    let mut changed = true;
    while changed {
        changed = false;
        for edge in edges {
            if reaches_migration.contains(&edge.child) && reaches_migration.insert(edge.parent) {
                changed = true;
            }
        }
    }
    if reaches_migration.len() != nodes.len() {
        return Err(ProjectionError::OrphanNode);
    }
    Ok(())
}

fn hash_operation(review: GraphReviewParts<'_>) -> [u8; 32] {
    let mut hash = Sha256::new();
    hash.update(OPERATION_DOMAIN);
    hash.update([review.network as u8]);
    hash.update(review.account_commitment);
    hash.update((review.nodes.len() as u32).to_be_bytes());
    hash.update(review.totals.required_signatures.to_be_bytes());
    hash.update(review.totals.fee_zat.to_be_bytes());
    hash.update(review.totals.external_payment_zat.to_be_bytes());
    hash.update(review.totals.internal_edge_zat.to_be_bytes());
    hash.update(review.totals.external_root_zat.to_be_bytes());
    hash.update(review.totals.terminal_orchard_output_zat.to_be_bytes());
    hash.update(review.totals.terminal_ironwood_output_zat.to_be_bytes());
    hash.update(review.totals.terminal_other_output_zat.to_be_bytes());
    for node in review.nodes {
        hash.update(node.node_id);
        hash.update([node.role as u8]);
        hash.update(node.topological_depth.to_be_bytes());
        hash.update(node.effect_hash);
        hash.update(node.shielded_sighash);
        hash.update((node.required.len() as u32).to_be_bytes());
        for location in &node.required {
            hash.update([location.pool as u8]);
            hash.update(location.action_index.to_be_bytes());
        }
        hash.update(node.fee_zat.to_be_bytes());
        hash.update(node.external_payment_zat.to_be_bytes());
    }
    hash.update((review.edges.len() as u32).to_be_bytes());
    for edge in review.edges {
        hash.update(edge.spend_link);
    }
    hash.update((review.roots.len() as u32).to_be_bytes());
    for root in review.roots {
        hash.update(root.node);
        hash.update([root.pool as u8]);
        hash.update(root.action.to_be_bytes());
        hash.update(root.value.to_be_bytes());
        hash.update(root.receiver);
        hash.update(root.note_commitment);
        hash.update(root.nullifier);
    }
    hash.update((review.retained_orchard_outputs.len() as u32).to_be_bytes());
    for output in review.retained_orchard_outputs {
        hash.update(output.node);
        hash.update(output.action.to_be_bytes());
        hash.update(output.value.to_be_bytes());
        hash.update(output.receiver);
        hash.update(output.note_commitment);
        hash.update(output.nullifier);
    }
    hash.update((review.selectors.len() as u32).to_be_bytes());
    for selector in review.selectors {
        hash.update(selector.node);
        hash.update([selector.pool as u8]);
        hash.update(selector.action_index.to_be_bytes());
        hash.update(selector.nullifier);
    }
    hash.finalize().into()
}

#[cfg(feature = "native-vault")]
fn begin_whole_operation_signing(
    evidence: ApprovedFixtureEvidence,
    observed_approval_digest: [u8; 32],
) -> Result<([u8; 32], WholeOperationSigningOwner), OperationSigningError> {
    let frozen =
        finalize_approved_schedule(evidence.clone()).map_err(OperationSigningError::Projection)?;
    if frozen.approval_digest != observed_approval_digest {
        return Err(OperationSigningError::ApprovalMismatch);
    }
    let mut lease_bytes = [0; 32];
    for _ in 0..3 {
        getrandom::fill(&mut lease_bytes).map_err(|_| OperationSigningError::EntropyUnavailable)?;
        if lease_bytes != [0; 32] {
            let lease = TestOperationLease(zeroize::Zeroizing::new(lease_bytes));
            return Ok((
                lease_bytes,
                WholeOperationSigningOwner {
                    evidence,
                    frozen,
                    lease,
                },
            ));
        }
    }
    Err(OperationSigningError::EntropyUnavailable)
}

#[cfg(feature = "native-vault")]
impl WholeOperationSigningOwner {
    fn finish(
        self,
        lease: &[u8; 32],
        seed: ProtectedTestSeed,
    ) -> Result<SignedWholeOperation, OperationSigningError> {
        self.finish_with_fault(lease, seed, None)
    }

    fn finish_with_fault(
        self,
        lease: &[u8; 32],
        seed: ProtectedTestSeed,
        fault: Option<TestSigningFault>,
    ) -> Result<SignedWholeOperation, OperationSigningError> {
        let WholeOperationSigningOwner {
            mut evidence,
            frozen,
            lease: expected_lease,
        } = self;
        if &*expected_lease.0 != lease {
            return Err(OperationSigningError::LeaseMismatch);
        }

        let (fresh_account, fresh_context) =
            authenticated_pairing_context(&evidence.pairing_bytes, seed.as_slice())
                .map_err(|_| OperationSigningError::PairingMismatch)?;
        evidence.account = fresh_account;
        evidence.review_context_commitment = fresh_context;
        let rebuilt = finalize_approved_schedule(evidence.clone())
            .map_err(OperationSigningError::Projection)?;
        if rebuilt != frozen {
            return Err(OperationSigningError::ApprovalMismatch);
        }

        let projected_by_node = evidence
            .projected
            .iter()
            .map(|(provisional, node)| (node.node_id, (*provisional, node)))
            .collect::<BTreeMap<_, _>>();
        if projected_by_node.len() != frozen.graph.nodes.len() {
            return Err(OperationSigningError::NodeBinding);
        }
        let candidate_by_provisional = evidence
            .candidate
            .nodes
            .iter()
            .map(|node| (node.provisional_identity, node))
            .collect::<BTreeMap<_, _>>();

        let expected_signature_count = frozen
            .graph
            .nodes
            .iter()
            .try_fold(0usize, |total, node| total.checked_add(node.required.len()))
            .ok_or(OperationSigningError::ResponseBounds)?;
        if expected_signature_count > frozen.resources.aggregate_actions as usize {
            return Err(OperationSigningError::ResponseBounds);
        }
        let max_response_bytes = (frozen.resources.node_count as usize)
            .checked_mul(32 * 5)
            .and_then(|value| {
                value.checked_add((frozen.resources.aggregate_actions as usize).checked_mul(69)?)
            })
            .ok_or(OperationSigningError::ResponseBounds)?;
        let exact_response_bytes = frozen
            .graph
            .nodes
            .len()
            .checked_mul(32 * 5)
            .and_then(|value| value.checked_add(expected_signature_count.checked_mul(69)?))
            .ok_or(OperationSigningError::ResponseBounds)?;
        if exact_response_bytes > max_response_bytes {
            return Err(OperationSigningError::ResponseBounds);
        }

        let mut nodes = Vec::new();
        nodes
            .try_reserve_exact(frozen.graph.nodes.len())
            .map_err(|_| OperationSigningError::ResponseBounds)?;
        for (index, graph_node) in frozen.graph.nodes.iter().enumerate() {
            if matches!(fault, Some(TestSigningFault::BeforeNode(target)) if target == index) {
                return Err(OperationSigningError::InjectedFault);
            }
            let (provisional, projected) = projected_by_node
                .get(&graph_node.node_id)
                .ok_or(OperationSigningError::NodeBinding)?;
            let candidate = candidate_by_provisional
                .get(provisional)
                .ok_or(OperationSigningError::NodeBinding)?;
            if projected.effecting_txid != graph_node.effect_hash
                || projected.shielded_sighash != graph_node.shielded_sighash
                || projected.required != graph_node.required
            {
                return Err(OperationSigningError::NodeBinding);
            }
            let request = seal_protocol::SigningRequest::new(
                RequestId::new(frozen.correlation_id),
                frozen.graph.network,
                evidence.account.account_commitment(),
                candidate.pczt.clone(),
            )
            .map_err(|_| OperationSigningError::NodeBinding)?;
            let validated = validate_spend_v2(
                SpendPolicyV2::provisional(frozen.graph.network),
                &request,
                &evidence.account,
                SpendScopeV2::Single,
            )
            .map_err(|_| OperationSigningError::NodeBinding)?;
            if validated.effect_hash() != &graph_node.effect_hash
                || validated.shielded_sighash() != &graph_node.shielded_sighash
                || validated.required_signatures() != graph_node.required
            {
                return Err(OperationSigningError::NodeBinding);
            }
            let signed =
                crate::spend_v2::sign_validated_operation_node_for_test(validated, seed.as_slice())
                    .map_err(|_| OperationSigningError::SignatureInvalid)?;
            if signed.effect_hash != graph_node.effect_hash
                || signed.shielded_sighash != graph_node.shielded_sighash
                || signed.required != graph_node.required
            {
                return Err(OperationSigningError::NodeBinding);
            }
            verify_node_signature_set(&candidate.pczt, &graph_node.required, &signed.signatures)?;
            nodes.push(SignedOperationNode {
                node_id: graph_node.node_id,
                request_digest: signed.request_digest,
                review_hash: signed.review_hash,
                effect_hash: signed.effect_hash,
                shielded_sighash: signed.shielded_sighash,
                signatures: signed.signatures,
            });
            if matches!(fault, Some(TestSigningFault::AfterNode(target)) if target == index) {
                return Err(OperationSigningError::InjectedFault);
            }
        }

        let response_digest = hash_signed_operation(frozen.approval_digest, &nodes);
        Ok(SignedWholeOperation {
            operation_id: frozen.approval_digest,
            nodes,
            response_digest,
        })
    }
}

#[cfg(feature = "native-vault")]
fn verify_node_signature_set(
    pczt_bytes: &[u8],
    required: &[SignatureLocationV2],
    signatures: &[ActionSignature],
) -> Result<(), OperationSigningError> {
    let expected = required
        .iter()
        .map(|location| {
            let pool = match location.pool {
                ReviewPoolV2::Orchard => PoolId::Orchard,
                ReviewPoolV2::Ironwood => PoolId::Ironwood,
                ReviewPoolV2::Transparent | ReviewPoolV2::Sapling => {
                    return Err(OperationSigningError::SignatureSet);
                }
            };
            Ok((pool as u8, location.action_index))
        })
        .collect::<Result<BTreeSet<_>, OperationSigningError>>()?;
    if expected.len() != required.len() {
        return Err(OperationSigningError::SignatureSet);
    }
    let actual = signatures
        .iter()
        .map(|signature| (signature.pool as u8, signature.action_index))
        .collect::<BTreeSet<_>>();
    if actual.len() != signatures.len() || actual != expected {
        return Err(OperationSigningError::SignatureSet);
    }

    let mut pczt = Pczt::parse(pczt_bytes).map_err(|_| OperationSigningError::SignatureInvalid)?;
    pczt.resolve_fields()
        .map_err(|_| OperationSigningError::SignatureInvalid)?;
    let baseline = extract_orchard_spend_auth_signatures(&pczt);
    let baseline_locations = baseline
        .iter()
        .map(|signature| {
            (
                match signature.value_pool() {
                    orchard::ValuePool::Orchard => PoolId::Orchard as u8,
                    orchard::ValuePool::Ironwood => PoolId::Ironwood as u8,
                },
                signature.action_index() as u32,
            )
        })
        .collect::<BTreeSet<_>>();
    if baseline_locations.len() != baseline.len() || !baseline_locations.is_disjoint(&expected) {
        return Err(OperationSigningError::SignatureSet);
    }
    let mut signer = Signer::new(pczt).map_err(|_| OperationSigningError::SignatureInvalid)?;
    for signature in signatures {
        let value_pool = match signature.pool {
            PoolId::Orchard => orchard::ValuePool::Orchard,
            PoolId::Ironwood => orchard::ValuePool::Ironwood,
            PoolId::Transparent | PoolId::Sapling => {
                return Err(OperationSigningError::SignatureSet);
            }
        };
        let signature = SpendAuthSignature::from_parts(
            value_pool,
            usize::try_from(signature.action_index)
                .map_err(|_| OperationSigningError::SignatureSet)?,
            signature.signature,
        );
        signer
            .apply_orchard_spend_auth_signature(&signature)
            .map_err(|_| OperationSigningError::SignatureInvalid)?;
    }
    let extracted = extract_orchard_spend_auth_signatures(&signer.finish());
    let expected_final = baseline
        .iter()
        .map(|signature| {
            (
                match signature.value_pool() {
                    orchard::ValuePool::Orchard => PoolId::Orchard as u8,
                    orchard::ValuePool::Ironwood => PoolId::Ironwood as u8,
                },
                signature.action_index() as u32,
                *signature.signature(),
            )
        })
        .chain(signatures.iter().map(|signature| {
            (
                signature.pool as u8,
                signature.action_index,
                signature.signature,
            )
        }))
        .collect::<BTreeSet<_>>();
    let actual_final = extracted
        .iter()
        .map(|signature| {
            (
                match signature.value_pool() {
                    orchard::ValuePool::Orchard => PoolId::Orchard as u8,
                    orchard::ValuePool::Ironwood => PoolId::Ironwood as u8,
                },
                signature.action_index() as u32,
                *signature.signature(),
            )
        })
        .collect::<BTreeSet<_>>();
    if expected_final.len() != baseline.len() + signatures.len()
        || actual_final.len() != extracted.len()
        || actual_final != expected_final
    {
        return Err(OperationSigningError::SignatureSet);
    }
    Ok(())
}

#[cfg(feature = "native-vault")]
fn hash_signed_operation(operation_id: [u8; 32], nodes: &[SignedOperationNode]) -> [u8; 32] {
    let mut hash = Sha256::new();
    hash.update(SIGNED_OPERATION_DOMAIN);
    hash.update(operation_id);
    hash.update((nodes.len() as u32).to_be_bytes());
    for node in nodes {
        hash.update(node.node_id);
        hash.update(node.request_digest);
        hash.update(node.review_hash);
        hash.update(node.effect_hash);
        hash.update(node.shielded_sighash);
        hash.update((node.signatures.len() as u32).to_be_bytes());
        for signature in &node.signatures {
            hash.update([signature.pool as u8]);
            hash.update(signature.action_index.to_be_bytes());
            hash.update(signature.signature);
        }
    }
    hash.finalize().into()
}

#[test]
fn projects_all_four_actual_producer_graphs_from_pczt_facts() {
    let cases = [
        ("preparation-direct-canonical-graph.json", 1, 0, 1, 0),
        ("preparation-consolidation-graph.json", 3, 2, 2, 1),
        ("preparation-fanout-graph.json", 15, 14, 14, 1),
        ("preparation-multi-stage-graph.json", 61, 60, 60, 1),
    ];
    for (
        graph,
        expected_nodes,
        expected_edges,
        expected_deferred_nodes,
        expected_retained_outputs,
    ) in cases
    {
        let projection = project_graph(graph).unwrap_or_else(|error| panic!("{graph}: {error:?}"));
        assert_eq!(projection.nodes.len(), expected_nodes, "{graph}");
        assert_eq!(projection.edges.len(), expected_edges, "{graph}");
        assert!(!projection.roots.is_empty(), "{graph}");
        assert_eq!(
            projection
                .deferred_selectors
                .iter()
                .map(|selector| selector.node)
                .collect::<BTreeSet<_>>()
                .len(),
            expected_deferred_nodes,
            "{graph}"
        );
        assert_eq!(projection.schedule.missing.len(), 4, "{graph}");
        assert_eq!(
            projection.retained_orchard_outputs.len(),
            expected_retained_outputs,
            "{graph}"
        );
        assert_ne!(projection.digest, [0; 32], "{graph}");
        if graph == "preparation-fanout-graph.json" {
            assert_eq!(
                projection.digest,
                [
                    0x18, 0x23, 0xc6, 0x93, 0x62, 0x35, 0x4d, 0xb1, 0x0f, 0x18, 0x25, 0xce, 0xb9,
                    0x19, 0x8d, 0x8d, 0xbc, 0x5a, 0xb2, 0x5c, 0x58, 0xe6, 0xee, 0x83, 0x62, 0x53,
                    0x29, 0x4d, 0x2c, 0x18, 0x24, 0x2c,
                ],
                "protected aggregate review golden changed"
            );
        }
    }
}

#[test]
fn canonical_review_is_invariant_to_candidate_arrival_order() {
    let custody = SyntheticProtectedAccount::open();
    for graph in [
        "preparation-direct-canonical-graph.json",
        "preparation-consolidation-graph.json",
        "preparation-fanout-graph.json",
        "preparation-multi-stage-graph.json",
    ] {
        let nodes = projected_nodes(graph, custody.context());
        let baseline = assemble_projection(nodes.clone(), custody.context()).unwrap();
        let mut reversed = nodes;
        reversed.reverse();
        assert_eq!(
            assemble_projection(reversed, custody.context()).unwrap(),
            baseline,
            "{graph}"
        );
    }
}

#[test]
fn rejects_ambiguous_consumption_cycles_orphans_and_foreign_custody() {
    let custody = SyntheticProtectedAccount::open();
    let nodes = projected_nodes("preparation-consolidation-graph.json", custody.context());

    let mut ambiguous = nodes.clone();
    let repeated_output = ambiguous[0].outputs[0].clone();
    ambiguous[0].outputs.push(repeated_output);
    assert_eq!(
        assemble_projection(ambiguous, custody.context()),
        Err(ProjectionError::AmbiguousInternalEdge)
    );

    let mut duplicate_consumption = nodes.clone();
    duplicate_consumption[2].inputs[0] = duplicate_consumption[1].inputs[0].clone();
    assert_eq!(
        assemble_projection(duplicate_consumption, custody.context()),
        Err(ProjectionError::DuplicateInternalOutput)
    );

    let mut cycle = nodes.clone();
    let root_input = cycle[0].inputs[0].clone();
    cycle[2].outputs.push(OutputFact {
        pool: root_input.pool,
        action: 99,
        value: root_input.value,
        nullifier: root_input.nullifier,
        recipient: root_input.recipient,
        rho: root_input.rho,
        rseed: root_input.rseed,
        commitment: root_input.commitment,
        owned: true,
        counted_external_payment: true,
    });
    assert_eq!(
        assemble_projection(cycle, custody.context()),
        Err(ProjectionError::Cycle)
    );

    let mut orphan = nodes;
    orphan[0].outputs.clear();
    assert_eq!(
        assemble_projection(orphan, custody.context()),
        Err(ProjectionError::OrphanNode)
    );

    let foreign = AccountContext::from_synthetic_seed(NetworkId::Testnet, &[7; 32]).unwrap();
    let candidate = load_candidates("preparation-direct-canonical-graph.json")
        .unwrap()
        .remove(0);
    assert!(matches!(
        project_node(candidate, &foreign),
        Err(ProjectionError::ForeignOrMalformedSpend(_))
    ));
}

#[test]
fn immutable_review_binds_node_identity_and_checked_totals() {
    let custody = SyntheticProtectedAccount::open();
    let mut nodes = projected_nodes("preparation-fanout-graph.json", custody.context());
    nodes[0].effecting_txid[0] ^= 1;
    assert_eq!(
        assemble_projection(nodes, custody.context()),
        Err(ProjectionError::InvalidNodeBinding)
    );

    let mut nodes = projected_nodes("preparation-fanout-graph.json", custody.context());
    nodes[0].shielded_sighash[0] ^= 1;
    assert_eq!(
        assemble_projection(nodes, custody.context()),
        Err(ProjectionError::InvalidNodeBinding)
    );

    let mut nodes = projected_nodes("preparation-fanout-graph.json", custody.context());
    nodes[0].required[0].action_index ^= 1;
    assert_eq!(
        assemble_projection(nodes, custody.context()),
        Err(ProjectionError::InvalidNodeBinding)
    );

    let mut nodes = projected_nodes("preparation-fanout-graph.json", custody.context());
    nodes[0].fee_zat += 1;
    assert_eq!(
        assemble_projection(nodes, custody.context()),
        Err(ProjectionError::InvalidProfile)
    );
}

#[test]
fn rejects_note_and_role_mutations_that_break_the_exact_graph() {
    let custody = SyntheticProtectedAccount::open();
    let nodes = projected_nodes("preparation-consolidation-graph.json", custody.context());

    let mut value = nodes.clone();
    value[1].inputs[0].value += 1;
    assert_eq!(
        assemble_projection(value, custody.context()),
        Err(ProjectionError::OrphanNode)
    );

    let mut commitment = nodes.clone();
    commitment[1].inputs[0].commitment[0] ^= 1;
    assert_eq!(
        assemble_projection(commitment, custody.context()),
        Err(ProjectionError::OrphanNode)
    );

    let mut role = nodes;
    role[2].role = NodeRole::Preparation;
    assert_eq!(
        assemble_projection(role, custody.context()),
        Err(ProjectionError::InvalidProfile)
    );
}

#[test]
fn rejects_duplicate_spends_and_stale_required_bindings_before_value_accounting() {
    let custody = SyntheticProtectedAccount::open();
    let mut nodes = projected_nodes("preparation-direct-canonical-graph.json", custody.context());
    let mut duplicate = nodes[0].clone();
    duplicate.effecting_txid[0] ^= 1;
    duplicate.node_id = hash_node(
        duplicate.effecting_txid,
        duplicate.shielded_sighash,
        &duplicate.required,
    );
    nodes.push(duplicate);
    assert_eq!(
        assemble_projection(nodes, custody.context()),
        Err(ProjectionError::DuplicateOwnedSpend)
    );

    let mut nodes = projected_nodes("preparation-fanout-graph.json", custody.context());
    let positive_actions = nodes[0]
        .inputs
        .iter()
        .map(|input| input.action)
        .collect::<BTreeSet<_>>();
    let zero_spend_nullifier = nodes[0]
        .required_inputs
        .iter()
        .find(|(_, action, _)| !positive_actions.contains(action))
        .expect("padded preparation has owned zero-valued spends")
        .2;
    nodes[1].required_inputs[0].2 = zero_spend_nullifier;
    assert_eq!(
        assemble_projection(nodes, custody.context()),
        Err(ProjectionError::DuplicateOwnedSpend)
    );

    let mut nodes = projected_nodes("preparation-fanout-graph.json", custody.context());
    nodes[0].required.remove(0);
    assert_eq!(
        assemble_projection(nodes, custody.context()),
        Err(ProjectionError::InvalidNodeBinding)
    );

    let mut nodes = projected_nodes("preparation-fanout-graph.json", custody.context());
    nodes[0].required_inputs.remove(0);
    assert_eq!(
        assemble_projection(nodes, custody.context()),
        Err(ProjectionError::InvalidNodeBinding)
    );

    let mut nodes = projected_nodes("preparation-fanout-graph.json", custody.context());
    nodes[0].node_id[0] ^= 1;
    assert_eq!(
        assemble_projection(nodes, custody.context()),
        Err(ProjectionError::InvalidNodeBinding)
    );
}

#[test]
fn enforces_preparation_and_terminal_migration_profiles() {
    let custody = SyntheticProtectedAccount::open();
    let nodes = projected_nodes("preparation-consolidation-graph.json", custody.context());

    let mut two_funding_notes = nodes.clone();
    let mut second = two_funding_notes[2].inputs[0].clone();
    second.action = 99;
    second.nullifier[0] ^= 1;
    second.commitment[0] ^= 1;
    two_funding_notes[2].inputs.push(second);
    assert_eq!(
        assemble_projection(two_funding_notes, custody.context()),
        Err(ProjectionError::InvalidProfile)
    );

    let mut nonterminal = nodes.clone();
    nonterminal[1].role = NodeRole::MigrationChild;
    assert_eq!(
        assemble_projection(nonterminal, custody.context()),
        Err(ProjectionError::InvalidProfile)
    );

    let mut mixed_child = nodes.clone();
    mixed_child[2].orchard_output_zat = 1;
    assert_eq!(
        assemble_projection(mixed_child, custody.context()),
        Err(ProjectionError::InvalidProfile)
    );

    let mut foreign_terminal = nodes.clone();
    foreign_terminal[2].ironwood_owned_positive_outputs = 0;
    assert_eq!(
        assemble_projection(foreign_terminal, custody.context()),
        Err(ProjectionError::InvalidProfile)
    );

    let mut side_payment = nodes;
    side_payment[0].outputs[0].owned = false;
    assert_eq!(
        assemble_projection(side_payment, custody.context()),
        Err(ProjectionError::InvalidProfile)
    );
}

#[test]
fn canonical_order_is_depth_then_identity_and_roots_follow_plan_order() {
    let custody = SyntheticProtectedAccount::open();
    let mut nodes = projected_nodes("preparation-consolidation-graph.json", custody.context());
    nodes.extend(projected_nodes(
        "preparation-direct-canonical-graph.json",
        custody.context(),
    ));
    let projection = assemble_projection(nodes, custody.context()).unwrap();
    assert!(projection.nodes.windows(2).all(|pair| {
        (pair[0].topological_depth, pair[0].node_id) <= (pair[1].topological_depth, pair[1].node_id)
    }));
    assert!(projection.roots.windows(2).all(|pair| {
        (
            pair[0].pool as u8,
            pair[0].nullifier,
            pair[0].node,
            pair[0].action,
        ) <= (
            pair[1].pool as u8,
            pair[1].nullifier,
            pair[1].node,
            pair[1].action,
        )
    }));
}

#[test]
fn validates_all_actual_approved_schedules_under_the_paired_seed() {
    let cases = [
        (
            "direct-canonical",
            1usize,
            1usize,
            2_452usize,
            [
                150, 228, 54, 141, 172, 191, 74, 2, 8, 61, 203, 247, 11, 229, 68, 54, 133, 217,
                222, 2, 215, 203, 117, 254, 216, 229, 37, 71, 126, 63, 6, 235,
            ],
        ),
        (
            "consolidation",
            3,
            1,
            29_927,
            [
                159, 132, 98, 223, 193, 229, 130, 36, 217, 131, 219, 218, 111, 13, 19, 239, 166,
                129, 160, 69, 144, 192, 54, 91, 104, 218, 11, 59, 25, 195, 234, 71,
            ],
        ),
        (
            "fanout",
            15,
            14,
            36_369,
            [
                0, 225, 209, 40, 193, 127, 160, 163, 189, 202, 245, 162, 98, 29, 243, 73, 20, 174,
                0, 19, 103, 91, 83, 97, 213, 253, 116, 177, 38, 112, 74, 85,
            ],
        ),
        (
            "multi-stage",
            61,
            56,
            153_513,
            [
                198, 220, 49, 228, 249, 171, 201, 50, 182, 92, 2, 195, 44, 124, 98, 51, 4, 17, 215,
                253, 209, 143, 150, 97, 57, 49, 173, 172, 32, 199, 89, 163,
            ],
        ),
    ];
    for (fixture, expected_nodes, expected_children, expected_pczt_bytes, expected_approval) in
        cases
    {
        let projection = project_approved_fixture(fixture)
            .unwrap_or_else(|error| panic!("{fixture}: {error:?}"));
        assert_eq!(projection.graph.nodes.len(), expected_nodes, "{fixture}");
        assert_eq!(projection.schedule.len(), expected_children, "{fixture}");
        assert_eq!(
            projection.resources.node_count as usize, expected_nodes,
            "{fixture}"
        );
        assert_eq!(
            projection.resources.schedule_entry_count as usize, expected_children,
            "{fixture}"
        );
        assert_eq!(
            projection.resources.aggregate_node_bytes as usize, expected_pczt_bytes,
            "{fixture}"
        );
        assert_eq!(projection.approval_digest, expected_approval, "{fixture}");
        assert_ne!(projection.keyless_candidate_digest, [0; 32], "{fixture}");
        assert!(projection.schedule.windows(2).all(|entries| {
            entries[0].block_offset <= entries[1].block_offset
                && entries[1].block_offset - entries[0].block_offset
                    <= PRODUCER_MAX_SCHEDULE_GAP_BLOCKS
        }));
        assert!(projection.schedule.iter().all(|entry| {
            entry.scheduled_height == projection.schedule_origin_height + entry.block_offset
                && canonical_zip318_expiry(entry.scheduled_height) == Ok(entry.expiry_height)
        }));
    }
}

#[test]
fn rejects_foreign_pairing_and_incomplete_or_mutated_terminal_mappings() {
    assert_eq!(
        load_approved_fixture("fanout", &[1; 32]).map(|_| ()),
        Err(ProjectionError::InvalidPairing)
    );

    let pairing_bytes =
        fs::read(approved_fixture_root().join("fanout/account-pairing.cbor")).unwrap();
    let Message::AccountPairingEnvelopeV1(pairing) = Message::decode(&pairing_bytes).unwrap()
    else {
        panic!("fixture must contain the pairing envelope");
    };
    let without_review_context = Message::AccountPairingEnvelopeV1(Box::new(
        AccountPairingEnvelopeV1::new(pairing.base_account.clone(), None).unwrap(),
    ))
    .encode()
    .unwrap();
    assert_eq!(
        authenticated_pairing_context(&without_review_context, &FIXTURE_SEED).map(|_| ()),
        Err(ProjectionError::InvalidPairing)
    );

    let foreign = AccountContext::from_synthetic_seed(NetworkId::Testnet, &[1; 32]).unwrap();
    let foreign_review_context = SaplingReviewContextV1::new(
        pairing.base_account.account_commitment,
        foreign.sapling_fvk.unwrap().to_bytes(),
        ReviewContextCapabilities::new(ReviewContextCapabilities::VERIFY_SAPLING_OUTPUTS_V1)
            .unwrap(),
    )
    .unwrap();
    let substituted_pairing = Message::AccountPairingEnvelopeV1(Box::new(
        AccountPairingEnvelopeV1::new(pairing.base_account.clone(), Some(foreign_review_context))
            .unwrap(),
    ))
    .encode()
    .unwrap();
    assert_eq!(
        authenticated_pairing_context(&substituted_pairing, &FIXTURE_SEED).map(|_| ()),
        Err(ProjectionError::InvalidPairing)
    );

    let mut evidence = load_approved_fixture("fanout", &FIXTURE_SEED).unwrap();
    evidence.candidate.network = NetworkId::Mainnet;
    refresh_approved_candidate(&mut evidence).unwrap();
    assert_eq!(
        finalize_approved_schedule(evidence),
        Err(ProjectionError::InvalidPairing)
    );

    let mut evidence = load_approved_fixture("fanout", &FIXTURE_SEED).unwrap();
    evidence.review_context_commitment = ReviewContextCommitment::new([0x55; 32]);
    assert_eq!(
        finalize_approved_schedule(evidence),
        Err(ProjectionError::InvalidPairing)
    );

    let mut evidence = load_approved_fixture("fanout", &FIXTURE_SEED).unwrap();
    let highest_part = evidence
        .candidate
        .schedule
        .iter()
        .enumerate()
        .max_by_key(|(_, entry)| entry.part_index)
        .unwrap()
        .0;
    evidence.candidate.schedule.remove(highest_part);
    refresh_approved_candidate(&mut evidence).unwrap();
    assert_eq!(
        finalize_approved_schedule(evidence),
        Err(ProjectionError::InvalidSchedule)
    );

    let mut evidence = load_approved_fixture("fanout", &FIXTURE_SEED).unwrap();
    evidence.candidate.schedule[1].child_provisional_identity =
        evidence.candidate.schedule[0].child_provisional_identity;
    assert_eq!(
        finalize_approved_schedule(evidence),
        Err(ProjectionError::KeylessCandidate)
    );

    let mut evidence = load_approved_fixture("fanout", &FIXTURE_SEED).unwrap();
    let preparation = evidence
        .projected
        .iter()
        .find(|(_, node)| node.role == NodeRole::Preparation)
        .expect("fanout fixture has a preparation node")
        .0;
    evidence.candidate.schedule[0].child_provisional_identity = preparation;
    refresh_approved_candidate(&mut evidence).unwrap();
    assert_eq!(
        finalize_approved_schedule(evidence),
        Err(ProjectionError::InvalidSchedule)
    );

    let mut evidence = load_approved_fixture("fanout", &FIXTURE_SEED).unwrap();
    evidence.candidate.schedule[0].value_zat += 1;
    refresh_approved_candidate(&mut evidence).unwrap();
    assert_eq!(
        finalize_approved_schedule(evidence),
        Err(ProjectionError::InvalidSchedule)
    );

    let mut evidence = load_approved_fixture("fanout", &FIXTURE_SEED).unwrap();
    evidence.candidate.schedule[1].part_index = evidence.candidate.schedule[0].part_index;
    assert_eq!(
        finalize_approved_schedule(evidence),
        Err(ProjectionError::KeylessCandidate)
    );

    let mut evidence = load_approved_fixture("fanout", &FIXTURE_SEED).unwrap();
    for entry in &mut evidence.candidate.schedule {
        entry.block_offset += PRODUCER_MAX_SCHEDULE_GAP_BLOCKS + 1;
    }
    refresh_approved_candidate(&mut evidence).unwrap();
    assert_eq!(
        finalize_approved_schedule(evidence),
        Err(ProjectionError::InvalidSchedule)
    );

    let mut evidence = load_approved_fixture("fanout", &FIXTURE_SEED).unwrap();
    evidence
        .projected
        .iter_mut()
        .find(|(_, node)| node.role == NodeRole::MigrationChild)
        .expect("fanout fixture has a migration child")
        .1
        .expiry_height ^= 1;
    assert_eq!(
        finalize_approved_schedule(evidence),
        Err(ProjectionError::InvalidNodeBinding)
    );
}

#[test]
fn rejects_projection_key_swaps_and_mutated_cached_facts() {
    let mut evidence = load_approved_fixture("fanout", &FIXTURE_SEED).unwrap();
    let children = evidence
        .projected
        .iter()
        .enumerate()
        .filter(|(_, (_, node))| node.role == NodeRole::MigrationChild)
        .map(|(index, _)| index)
        .take(2)
        .collect::<Vec<_>>();
    assert_eq!(children.len(), 2);
    let first = evidence.projected[children[0]].0;
    evidence.projected[children[0]].0 = evidence.projected[children[1]].0;
    evidence.projected[children[1]].0 = first;
    assert_eq!(
        finalize_approved_schedule(evidence),
        Err(ProjectionError::InvalidNodeBinding)
    );

    let mut evidence = load_approved_fixture("fanout", &FIXTURE_SEED).unwrap();
    let output = evidence
        .projected
        .iter_mut()
        .find_map(|(_, node)| node.outputs.first_mut())
        .expect("fanout contains an owned Orchard output");
    output.owned = !output.owned;
    assert_eq!(
        finalize_approved_schedule(evidence),
        Err(ProjectionError::InvalidNodeBinding)
    );

    let mut evidence = load_approved_fixture("fanout", &FIXTURE_SEED).unwrap();
    let input = evidence
        .projected
        .iter_mut()
        .find_map(|(_, node)| node.inputs.first_mut())
        .expect("fanout contains an owned Orchard input");
    input.nullifier[0] ^= 1;
    assert_eq!(
        finalize_approved_schedule(evidence),
        Err(ProjectionError::InvalidNodeBinding)
    );
}

#[test]
fn rejects_mutable_candidate_state_after_bounded_decode() {
    let mut evidence = load_approved_fixture("fanout", &FIXTURE_SEED).unwrap();
    evidence.candidate.schedule[0].part_index =
        u32::try_from(evidence.candidate.schedule.len()).unwrap();
    assert_eq!(
        finalize_approved_schedule(evidence),
        Err(ProjectionError::KeylessCandidate)
    );

    let mut evidence = load_approved_fixture("fanout", &FIXTURE_SEED).unwrap();
    evidence.candidate.candidate_digest[0] ^= 1;
    assert_eq!(
        finalize_approved_schedule(evidence),
        Err(ProjectionError::KeylessCandidate)
    );

    macro_rules! assert_resource_counter_rejected {
        ($field:ident) => {{
            let mut evidence = load_approved_fixture("fanout", &FIXTURE_SEED).unwrap();
            evidence.candidate.resources.$field += 1;
            assert_eq!(
                finalize_approved_schedule(evidence),
                Err(ProjectionError::KeylessCandidate),
                stringify!($field)
            );
        }};
    }
    assert_resource_counter_rejected!(encoded_bytes);
    assert_resource_counter_rejected!(aggregate_node_bytes);
    assert_resource_counter_rejected!(decoder_allocation_bytes);
    assert_resource_counter_rejected!(node_count);
    assert_resource_counter_rejected!(schedule_entry_count);
    assert_resource_counter_rejected!(aggregate_actions);

    let mut evidence = load_approved_fixture("fanout", &FIXTURE_SEED).unwrap();
    evidence.candidate.nodes[0].action_count += 1;
    assert_eq!(
        finalize_approved_schedule(evidence),
        Err(ProjectionError::KeylessCandidate)
    );

    let mut evidence = load_approved_fixture("fanout", &FIXTURE_SEED).unwrap();
    evidence.candidate.nodes[0].provisional_identity[0] ^= 1;
    assert_eq!(
        finalize_approved_schedule(evidence),
        Err(ProjectionError::KeylessCandidate)
    );

    let mut evidence = load_approved_fixture("fanout", &FIXTURE_SEED).unwrap();
    evidence.candidate.nodes[0].pczt[0] ^= 1;
    assert_eq!(
        finalize_approved_schedule(evidence),
        Err(ProjectionError::KeylessCandidate)
    );

    let mut evidence = load_approved_fixture("fanout", &FIXTURE_SEED).unwrap();
    let preparation = evidence
        .projected
        .iter()
        .find(|(_, node)| node.role == NodeRole::Preparation)
        .expect("fanout fixture has a preparation node")
        .0;
    let foreign = load_approved_fixture("direct-canonical", &FIXTURE_SEED).unwrap();
    let foreign_node = foreign.candidate.nodes[0].clone();
    let preparation_index = evidence
        .candidate
        .nodes
        .iter()
        .position(|node| node.provisional_identity == preparation)
        .unwrap();
    evidence.candidate.nodes[preparation_index] = foreign_node;
    refresh_approved_candidate(&mut evidence).unwrap();
    assert_eq!(
        finalize_approved_schedule(evidence),
        Err(ProjectionError::InvalidNodeBinding)
    );
}

#[test]
fn approval_binds_execution_order_even_when_equal_offsets_can_be_permuted() {
    let baseline = project_approved_fixture("multi-stage").unwrap();
    let mut evidence = load_approved_fixture("multi-stage", &FIXTURE_SEED).unwrap();
    let equal = evidence
        .candidate
        .schedule
        .windows(2)
        .position(|entries| entries[0].block_offset == entries[1].block_offset)
        .expect("fixture preserves two children at the same block offset");
    evidence.candidate.schedule.swap(equal, equal + 1);
    refresh_approved_candidate(&mut evidence).unwrap();
    let permuted = finalize_approved_schedule(evidence).unwrap();
    assert_ne!(baseline.schedule, permuted.schedule);
    assert_ne!(baseline.approval_digest, permuted.approval_digest);
    assert_eq!(baseline.graph, permuted.graph);
}

#[cfg(feature = "native-vault")]
fn observed_approval(evidence: &ApprovedFixtureEvidence) -> [u8; 32] {
    finalize_approved_schedule(evidence.clone())
        .unwrap()
        .approval_digest
}

#[cfg(feature = "native-vault")]
fn protected_fixture_seed(
    observer: Option<std::sync::Arc<std::sync::atomic::AtomicUsize>>,
) -> ProtectedTestSeed {
    ProtectedTestSeed::new(FIXTURE_SEED.to_vec(), observer)
}

#[cfg(feature = "native-vault")]
#[test]
fn consumes_whole_operation_and_signs_all_actual_graphs_atomically() {
    for fixture in ["direct-canonical", "consolidation", "fanout", "multi-stage"] {
        let evidence = load_approved_fixture(fixture, &FIXTURE_SEED).unwrap();
        let projection = finalize_approved_schedule(evidence.clone()).unwrap();
        let (lease, owner) =
            begin_whole_operation_signing(evidence, projection.approval_digest).unwrap();
        let response = owner
            .finish(&lease, protected_fixture_seed(None))
            .unwrap_or_else(|error| panic!("{fixture}: {error:?}"));
        assert_eq!(
            response.operation_id, projection.approval_digest,
            "{fixture}"
        );
        assert_eq!(
            response.nodes.len(),
            projection.graph.nodes.len(),
            "{fixture}"
        );
        assert_eq!(
            response
                .nodes
                .iter()
                .map(|node| node.node_id)
                .collect::<Vec<_>>(),
            projection
                .graph
                .nodes
                .iter()
                .map(|node| node.node_id)
                .collect::<Vec<_>>(),
            "{fixture}"
        );
        assert_eq!(
            response.response_digest,
            hash_signed_operation(response.operation_id, &response.nodes),
            "{fixture}"
        );
        for (signed, reviewed) in response.nodes.iter().zip(&projection.graph.nodes) {
            assert_eq!(signed.effect_hash, reviewed.effect_hash, "{fixture}");
            assert_eq!(
                signed.shielded_sighash, reviewed.shielded_sighash,
                "{fixture}"
            );
            assert_eq!(
                signed.signatures.len(),
                reviewed.required.len(),
                "{fixture}"
            );
            assert_eq!(
                signed
                    .signatures
                    .iter()
                    .map(|signature| (signature.pool as u8, signature.action_index))
                    .collect::<Vec<_>>(),
                reviewed
                    .required
                    .iter()
                    .map(|required| {
                        (
                            match required.pool {
                                ReviewPoolV2::Orchard => PoolId::Orchard as u8,
                                ReviewPoolV2::Ironwood => PoolId::Ironwood as u8,
                                _ => unreachable!(),
                            },
                            required.action_index,
                        )
                    })
                    .collect::<Vec<_>>(),
                "{fixture}"
            );
        }
    }
}

#[cfg(feature = "native-vault")]
#[test]
fn verifies_orchard_and_ironwood_signatures_against_the_original_pczt() {
    let pczt_bytes = fs::read(fixture_root().join("v6-both-input-pools/signer.pczt")).unwrap();
    let account = AccountContext::from_synthetic_seed(NetworkId::Testnet, &FIXTURE_SEED).unwrap();
    let request = seal_protocol::SigningRequest::new(
        RequestId::new([0x91; 32]),
        NetworkId::Testnet,
        account.account_commitment(),
        pczt_bytes.clone(),
    )
    .unwrap();
    let validated = validate_spend_v2(
        SpendPolicyV2::provisional(NetworkId::Testnet),
        &request,
        &account,
        SpendScopeV2::Single,
    )
    .unwrap();
    let zero_required = validated
        .review()
        .inputs
        .iter()
        .filter(|input| {
            input.value_zat == 0
                && input.authorization == crate::spend_v2::InputAuthorizationV2::Required
        })
        .map(|input| (input.pool, input.action_index))
        .collect::<Vec<_>>();
    let dummy = validated
        .review()
        .inputs
        .iter()
        .filter(|input| {
            input.authorization == crate::spend_v2::InputAuthorizationV2::PreauthorizedDummy
        })
        .map(|input| (input.pool, input.action_index))
        .collect::<Vec<_>>();
    assert!(!zero_required.is_empty());
    assert!(!dummy.is_empty());
    assert!(zero_required.iter().all(|location| {
        validated
            .required_signatures()
            .iter()
            .any(|required| (required.pool, required.action_index) == *location)
    }));
    assert!(dummy.iter().all(|location| {
        !validated
            .required_signatures()
            .iter()
            .any(|required| (required.pool, required.action_index) == *location)
    }));
    let signed =
        crate::spend_v2::sign_validated_operation_node_for_test(validated, &FIXTURE_SEED).unwrap();
    assert!(
        signed
            .signatures
            .iter()
            .any(|item| item.pool == PoolId::Orchard)
    );
    assert!(
        signed
            .signatures
            .iter()
            .any(|item| item.pool == PoolId::Ironwood)
    );
    verify_node_signature_set(&pczt_bytes, &signed.required, &signed.signatures).unwrap();

    let mut missing = signed.signatures.clone();
    missing.pop();
    assert_eq!(
        verify_node_signature_set(&pczt_bytes, &signed.required, &missing),
        Err(OperationSigningError::SignatureSet)
    );
    let mut duplicate = signed.signatures.clone();
    duplicate.push(duplicate[0].clone());
    assert_eq!(
        verify_node_signature_set(&pczt_bytes, &signed.required, &duplicate),
        Err(OperationSigningError::SignatureSet)
    );
    let mut wrong_location = signed.signatures.clone();
    wrong_location[0].action_index = u32::MAX;
    assert_eq!(
        verify_node_signature_set(&pczt_bytes, &signed.required, &wrong_location),
        Err(OperationSigningError::SignatureSet)
    );
    let mut wrong_pool = signed.signatures.clone();
    wrong_pool[0].pool = match wrong_pool[0].pool {
        PoolId::Orchard => PoolId::Ironwood,
        PoolId::Ironwood => PoolId::Orchard,
        _ => unreachable!(),
    };
    assert_eq!(
        verify_node_signature_set(&pczt_bytes, &signed.required, &wrong_pool),
        Err(OperationSigningError::SignatureSet)
    );
    let mut wrong_signature = signed.signatures.clone();
    wrong_signature[0].signature[0] ^= 1;
    assert_eq!(
        verify_node_signature_set(&pczt_bytes, &signed.required, &wrong_signature),
        Err(OperationSigningError::SignatureInvalid)
    );
}

#[cfg(feature = "native-vault")]
#[test]
fn consumes_authority_on_wrong_lease_and_rejects_replay() {
    let evidence = load_approved_fixture("direct-canonical", &FIXTURE_SEED).unwrap();
    let approval = observed_approval(&evidence);
    let (lease, owner) = begin_whole_operation_signing(evidence, approval).unwrap();
    let mut owner_slot = Some(owner);
    let consumed = owner_slot.take().unwrap();
    let mut wrong = lease;
    wrong[0] ^= 1;
    assert_eq!(
        consumed.finish(&wrong, protected_fixture_seed(None)),
        Err(OperationSigningError::LeaseMismatch)
    );
    assert!(owner_slot.take().is_none());
}

#[cfg(feature = "native-vault")]
#[test]
fn rejects_approval_pairing_and_frozen_pczt_substitution() {
    let evidence = load_approved_fixture("fanout", &FIXTURE_SEED).unwrap();
    let approval = observed_approval(&evidence);
    let mut wrong_approval = approval;
    wrong_approval[0] ^= 1;
    assert!(matches!(
        begin_whole_operation_signing(evidence.clone(), wrong_approval),
        Err(OperationSigningError::ApprovalMismatch)
    ));

    let (lease, owner) = begin_whole_operation_signing(evidence.clone(), approval).unwrap();
    assert_eq!(
        owner.finish(
            &lease,
            ProtectedTestSeed::new(vec![1; FIXTURE_SEED.len()], None)
        ),
        Err(OperationSigningError::PairingMismatch)
    );

    let (lease, mut owner) = begin_whole_operation_signing(evidence, approval).unwrap();
    owner.evidence.candidate.nodes[0].pczt[0] ^= 1;
    assert_eq!(
        owner.finish(&lease, protected_fixture_seed(None)),
        Err(OperationSigningError::Projection(
            ProjectionError::KeylessCandidate
        ))
    );

    let evidence = load_approved_fixture("fanout", &FIXTURE_SEED).unwrap();
    let approval = observed_approval(&evidence);
    let (lease, mut owner) = begin_whole_operation_signing(evidence.clone(), approval).unwrap();
    owner.frozen.approval_digest[0] ^= 1;
    assert_eq!(
        owner.finish(&lease, protected_fixture_seed(None)),
        Err(OperationSigningError::ApprovalMismatch)
    );

    let (lease, mut owner) = begin_whole_operation_signing(evidence.clone(), approval).unwrap();
    owner.evidence.pairing_bytes[0] ^= 1;
    assert_eq!(
        owner.finish(&lease, protected_fixture_seed(None)),
        Err(OperationSigningError::PairingMismatch)
    );

    let (lease, mut owner) = begin_whole_operation_signing(evidence.clone(), approval).unwrap();
    let Message::AccountPairingEnvelopeV1(pairing) =
        Message::decode(&owner.evidence.pairing_bytes).unwrap()
    else {
        unreachable!()
    };
    let foreign = AccountContext::from_synthetic_seed(NetworkId::Testnet, &[1; 32]).unwrap();
    let foreign_context = SaplingReviewContextV1::new(
        pairing.base_account.account_commitment,
        foreign.sapling_fvk.unwrap().to_bytes(),
        ReviewContextCapabilities::new(ReviewContextCapabilities::VERIFY_SAPLING_OUTPUTS_V1)
            .unwrap(),
    )
    .unwrap();
    owner.evidence.pairing_bytes = Message::AccountPairingEnvelopeV1(Box::new(
        AccountPairingEnvelopeV1::new(pairing.base_account.clone(), Some(foreign_context)).unwrap(),
    ))
    .encode()
    .unwrap();
    assert_eq!(
        owner.finish(&lease, protected_fixture_seed(None)),
        Err(OperationSigningError::PairingMismatch)
    );

    let (lease, mut owner) = begin_whole_operation_signing(evidence, approval).unwrap();
    owner.evidence.projected[0].1.required.clear();
    assert_eq!(
        owner.finish(&lease, protected_fixture_seed(None)),
        Err(OperationSigningError::Projection(
            ProjectionError::InvalidNodeBinding
        ))
    );
}

#[cfg(feature = "native-vault")]
#[test]
fn faults_before_or_after_any_node_return_no_partial_response_and_drop_seed() {
    let evidence = load_approved_fixture("fanout", &FIXTURE_SEED).unwrap();
    let approval = observed_approval(&evidence);
    let last = evidence.candidate.nodes.len() - 1;
    for fault in [
        TestSigningFault::BeforeNode(0),
        TestSigningFault::AfterNode(evidence.candidate.nodes.len() / 2),
        TestSigningFault::AfterNode(last),
    ] {
        let observer = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let (lease, owner) = begin_whole_operation_signing(evidence.clone(), approval).unwrap();
        assert_eq!(
            owner.finish_with_fault(
                &lease,
                protected_fixture_seed(Some(observer.clone())),
                Some(fault),
            ),
            Err(OperationSigningError::InjectedFault)
        );
        assert_eq!(observer.load(std::sync::atomic::Ordering::SeqCst), 1);
    }
}

fn projected_nodes(graph: &str, account: &AccountContext) -> Vec<ProjectedNode> {
    load_candidates(graph)
        .unwrap()
        .into_iter()
        .map(|candidate| project_node(candidate, account))
        .collect::<Result<Vec<_>, _>>()
        .unwrap()
}
