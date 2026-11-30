//! Deterministic public fixtures for app-level signer and Companion fault tests.
//!
//! The typed cases use the current ordinary and self-payment producer
//! profiles. Both contain only supported pools and retain independent PCZTs.
//! The two envelope-size cases intentionally bypass `Message`: they exercise
//! the native UR decoder's public byte-envelope boundary, not transaction
//! finalization or PCZT effect verification.

use std::{
    fs::{self, File, Metadata, OpenOptions},
    io::Read,
    path::{Path, PathBuf},
    time::Duration,
};

#[cfg(unix)]
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};

use anyhow::{Context, Result, bail, ensure};
use pczt::{
    Pczt,
    roles::signer::{Signer, SpendAuthSignature},
};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use vault_core::{
    AccountContext,
    spend_v2::{ReviewPoolV2, SpendPolicyV2, ValidatedSpendV2, preflight_spend_v2},
};
use vault_protocol::{
    AccountCommitment, ActionSignature, Error as ProtocolError, MAX_CUMULATIVE_UR_BYTES,
    MAX_ENVELOPE_BYTES, MAX_FRAGMENT_COUNT, MAX_FRAGMENT_DATA_BYTES, MAX_UR_FRAGMENT_BYTES,
    Message, NetworkId, PoolId, ReceiveStatus, SigningRequest, SigningResponse, UrMessageType,
    UrReassembler,
};
use vault_test_host::{
    fixture::sha256,
    native_producer_corpus,
    native_producer_spend_fixture::{NativeProducerProfile, public_vault_material},
};

const FRAGMENT_DATA_BYTES: usize = 800;
const APP_FRAME_BYTES: usize = 2_048;
const APP_FRAMES_JSON_BYTES: usize = 96 * 1_024;

struct CurrentFixture {
    profile: NativeProducerProfile,
    request: SigningRequest,
    response: SigningResponse,
    account: AccountContext,
}

struct TransportArtifact {
    payload_bytes: usize,
    payload_sha256: String,
    frame_count: usize,
    maximum_frame_bytes: usize,
    frames_json_bytes: usize,
    app_qr_transport_eligible: bool,
}

#[derive(Clone, Debug)]
pub struct DigestedInput {
    pub path: PathBuf,
    pub sha256: [u8; 32],
}

#[derive(Clone, Debug)]
pub struct CompanionReturnFaultInputs {
    pub account_export: DigestedInput,
    pub request: DigestedInput,
    pub response: DigestedInput,
}

struct InputBytes {
    bytes: Vec<u8>,
    sha256: String,
}

pub fn write_fixtures(destination: &Path) -> Result<()> {
    ensure!(
        !destination.exists(),
        "destination already exists: {}",
        destination.display()
    );
    fs::create_dir_all(destination).with_context(|| format!("create {}", destination.display()))?;

    let result = write_fixtures_inner(destination);
    if result.is_err() {
        let _ = fs::remove_dir_all(destination);
    }
    result
}

fn write_fixtures_inner(destination: &Path) -> Result<()> {
    let a = current_fixture(NativeProducerProfile::Ordinary)?;
    let b = current_fixture(NativeProducerProfile::SelfPayment)?;

    verify_current_profile_response(a.profile, &encode_response(&a.response)?)
        .context("verify regenerated ordinary app-fault response")?;
    verify_current_profile_response(b.profile, &encode_response(&b.response)?)
        .context("verify regenerated self-payment app-fault response")?;

    let mut signer_cases = Vec::new();
    let a_request = encode_request(&a.request)?;
    signer_cases.push(write_case(
        destination,
        "signer",
        "valid-current-request",
        &a_request,
        frames_for_message(&Message::SigningRequest(a.request.clone()))?,
        Some(UrMessageType::SignRequest),
        "SigningRequest",
        "accepted",
        "accepted-current-testnet-platform-e2e",
        false,
        json!({
            "profile": a.profile.label(),
            "validation": "seal_core::preflight_spend_v2(...).validate(account)",
        }),
    )?);

    let wrong_account = SigningRequest::new(
        a.request.request_id,
        a.request.network,
        AccountCommitment::new([0xa5; 32]),
        a.request.pczt().to_vec(),
    )?;
    let wrong_account_error = preflight_spend_v2(
        SpendPolicyV2::provisional(NetworkId::Testnet),
        wrong_account.clone(),
    )?
    .validate(&a.account)
    .err()
    .context("wrong-account request unexpectedly validated")?;
    ensure!(
        format!("{wrong_account_error:?}").contains("AccountMismatch"),
        "wrong-account request failed unexpectedly: {wrong_account_error:?}"
    );
    let wrong_account_bytes = encode_request(&wrong_account)?;
    signer_cases.push(write_case(
        destination,
        "signer",
        "wrong-account-request",
        &wrong_account_bytes,
        frames_for_message(&Message::SigningRequest(wrong_account))?,
        Some(UrMessageType::SignRequest),
        "SigningRequest",
        "rejected",
        "rejected",
        false,
        json!({
            "expectedStage": "seal_core context validation",
            "observedError": wrong_account_error.to_string(),
        }),
    )?);

    let wrong_network = SigningRequest::new(
        a.request.request_id,
        NetworkId::Mainnet,
        a.request.account_commitment,
        a.request.pczt().to_vec(),
    )?;
    let wrong_network_error = preflight_spend_v2(
        SpendPolicyV2::provisional(NetworkId::Testnet),
        wrong_network.clone(),
    )
    .err()
    .context("wrong-network request unexpectedly passed preflight")?;
    ensure!(
        format!("{wrong_network_error:?}").contains("NetworkMismatch"),
        "wrong-network request failed unexpectedly: {wrong_network_error:?}"
    );
    let wrong_network_bytes = encode_request(&wrong_network)?;
    signer_cases.push(write_case(
        destination,
        "signer",
        "wrong-network-request",
        &wrong_network_bytes,
        frames_for_message(&Message::SigningRequest(wrong_network))?,
        Some(UrMessageType::SignRequest),
        "SigningRequest",
        "rejected",
        "rejected",
        false,
        json!({
            "expectedStage": "seal_core context preflight",
            "observedError": wrong_network_error.to_string(),
        }),
    )?);

    let malformed = vec![0xa1, 0x02, 0x00];
    let malformed_frames =
        frames_for_raw_envelope(&malformed, UrMessageType::SignRequest.as_str())?;
    let malformed_error = reassembly_error(&malformed_frames)?;
    signer_cases.push(write_case(
        destination,
        "signer",
        "malformed-envelope",
        &malformed,
        malformed_frames,
        None,
        "raw-envelope",
        "rejected",
        "rejected",
        false,
        json!({
            "expectedStage": "seal_protocol UR completion",
            "observedError": format!("{malformed_error:?}"),
        }),
    )?);

    let mut maximum = vec![0_u8; MAX_ENVELOPE_BYTES];
    maximum[..3].copy_from_slice(&[0xa1, 0x02, 0x00]);
    let maximum_frames = frames_for_raw_envelope(&maximum, UrMessageType::SignRequest.as_str())?;
    let maximum_error = reassembly_error(&maximum_frames)?;
    ensure!(
        maximum_error == ProtocolError::TrailingCbor,
        "maximum envelope failed unexpectedly: {maximum_error:?}"
    );
    signer_cases.push(write_case(
        destination,
        "signer",
        "maximum-envelope",
        &maximum,
        maximum_frames,
        None,
        "raw-envelope",
        "rejected-after-complete-reassembly",
        "not-admitted-through-static-app-fixture",
        true,
        json!({
            "expectedStage": "seal_protocol message decode",
            "observedError": format!("{maximum_error:?}"),
            "boundary": "exactly MAX_ENVELOPE_BYTES",
        }),
    )?);

    let mut over_maximum = vec![0_u8; MAX_ENVELOPE_BYTES + 1];
    over_maximum[..3].copy_from_slice(&[0xa1, 0x02, 0x00]);
    let over_maximum_frames =
        frames_for_raw_envelope(&over_maximum, UrMessageType::SignRequest.as_str())?;
    let over_maximum_error = reassembly_error(&over_maximum_frames)?;
    let claimed_payload_length = u32::try_from(over_maximum.len())?;
    ensure!(
        over_maximum_error == ProtocolError::ClaimedMessageLength(claimed_payload_length),
        "over-maximum envelope failed unexpectedly: {over_maximum_error:?}"
    );
    signer_cases.push(write_case(
        destination,
        "signer",
        "over-maximum-envelope",
        &over_maximum,
        over_maximum_frames,
        None,
        "raw-envelope",
        "rejected-at-fragment-preflight",
        "not-admitted-through-static-app-fixture",
        true,
        json!({
            "expectedStage": "seal_protocol UR fragment preflight",
            "observedError": format!("{over_maximum_error:?}"),
            "boundary": "MAX_ENVELOPE_BYTES + 1",
        }),
    )?);

    let mut companion_cases = Vec::new();
    let a_response = encode_response(&a.response)?;
    let b_response = encode_response(&b.response)?;
    let b_request = encode_request(&b.request)?;
    companion_cases.push(write_response_case(
        destination,
        "valid-current-response-a",
        &a_response,
        a.profile,
        "accepted",
        "accepted-current-testnet-platform-e2e",
        json!({"requestProfile": a.profile.label()}),
    )?);
    companion_cases.push(write_response_case(
        destination,
        "valid-self-payment-response-b",
        &b_response,
        b.profile,
        "accepted-self-payment-mutation-source",
        "accepted",
        json!({
            "requestProfile": b.profile.label(),
            "purpose": "a valid response for a different supported request",
        }),
    )?);

    let wrong_request_error = verify_current_profile_response(a.profile, &b_response)
        .expect_err("response for request B unexpectedly verified against request A");
    companion_cases.push(write_case(
        destination,
        "companion",
        "wrong-request-response",
        &b_response,
        frames_for_message(&Message::SigningResponse(b.response.clone()))?,
        Some(UrMessageType::SignResponse),
        "SigningResponse",
        "rejected",
        "rejected",
        false,
        json!({
            "requestProfile": a.profile.label(),
            "responseProfile": b.profile.label(),
            "observedError": wrong_request_error.to_string(),
        }),
    )?);

    let mut foreign_signature = a.response.clone();
    ensure!(
        !foreign_signature.signatures.is_empty() && !b.response.signatures.is_empty(),
        "current responses must contain signatures"
    );
    foreign_signature.signatures[0].signature = b.response.signatures[0].signature;
    let foreign_signature_bytes = encode_response(&foreign_signature)?;
    let foreign_signature_error =
        verify_current_profile_response(a.profile, &foreign_signature_bytes)
            .expect_err("foreign signature unexpectedly verified");
    companion_cases.push(write_case(
        destination,
        "companion",
        "foreign-signature-response",
        &foreign_signature_bytes,
        frames_for_message(&Message::SigningResponse(foreign_signature))?,
        Some(UrMessageType::SignResponse),
        "SigningResponse",
        "rejected",
        "rejected",
        false,
        json!({
            "requestProfile": a.profile.label(),
            "mutation": "response A binding and signature location with response B signature bytes",
            "observedError": foreign_signature_error.to_string(),
        }),
    )?);

    let mut substituted_digest = a.response.clone();
    substituted_digest.request_digest = b.request.request_digest;
    let substituted_digest_bytes = encode_response(&substituted_digest)?;
    let substituted_digest_error =
        verify_current_profile_response(a.profile, &substituted_digest_bytes)
            .expect_err("substituted request digest unexpectedly verified");
    companion_cases.push(write_case(
        destination,
        "companion",
        "request-digest-substitution",
        &substituted_digest_bytes,
        frames_for_message(&Message::SigningResponse(substituted_digest))?,
        Some(UrMessageType::SignResponse),
        "SigningResponse",
        "rejected",
        "rejected",
        false,
        json!({
            "requestProfile": a.profile.label(),
            "substitutionSourceProfile": b.profile.label(),
            "observedError": substituted_digest_error.to_string(),
        }),
    )?);

    let mut substituted_review = a.response.clone();
    substituted_review.review_hash = b.response.review_hash;
    let substituted_review_bytes = encode_response(&substituted_review)?;
    let substituted_review_error =
        verify_current_profile_response(a.profile, &substituted_review_bytes)
            .expect_err("substituted review hash unexpectedly verified");
    companion_cases.push(write_case(
        destination,
        "companion",
        "review-hash-substitution",
        &substituted_review_bytes,
        frames_for_message(&Message::SigningResponse(substituted_review))?,
        Some(UrMessageType::SignResponse),
        "SigningResponse",
        "rejected",
        "rejected",
        false,
        json!({
            "requestProfile": a.profile.label(),
            "substitutionSourceProfile": b.profile.label(),
            "observedError": substituted_review_error.to_string(),
        }),
    )?);

    companion_cases.push(write_case(
        destination,
        "companion",
        "duplicate-callback-response",
        &a_response,
        frames_for_message(&Message::SigningResponse(a.response.clone()))?,
        Some(UrMessageType::SignResponse),
        "SigningResponse",
        "first-callback-accepted-second-callback-rejected-by-app",
        "accepted-first-callback-only",
        false,
        json!({
            "requestProfile": a.profile.label(),
            "delivery": "invoke the same one-use operation handle callback twice",
            "cryptographicPayload": "valid on both invocations",
            "freshIdenticalRequestExpected": "accepted",
        }),
    )?);

    let source_directory = destination.join("source");
    fs::create_dir_all(&source_directory)?;
    fs::write(source_directory.join("request-a.cbor"), &a_request)?;
    fs::write(source_directory.join("request-b.cbor"), &b_request)?;
    fs::write(source_directory.join("response-a.cbor"), &a_response)?;
    fs::write(source_directory.join("response-b.cbor"), &b_response)?;
    fs::write(
        source_directory.join("account-export-a.cbor"),
        a.profile.account_export_bytes(),
    )?;
    fs::write(
        source_directory.join("account-export-b.cbor"),
        b.profile.account_export_bytes(),
    )?;

    let manifest = json!({
        "schema": "vizor.app-fault-fixtures.v2",
        "synthetic": true,
        "publicTestMaterialOnly": true,
        "protocol": {
            "requestUrType": UrMessageType::SignRequest.as_str(),
            "responseUrType": UrMessageType::SignResponse.as_str(),
            "maxEnvelopeBytes": MAX_ENVELOPE_BYTES,
            "fragmentDataBytes": FRAGMENT_DATA_BYTES,
            "maxFragmentDataBytes": MAX_FRAGMENT_DATA_BYTES,
            "maxUrFragmentBytes": MAX_UR_FRAGMENT_BYTES,
            "maxFragmentCount": MAX_FRAGMENT_COUNT,
            "maxCumulativeUrBytes": MAX_CUMULATIVE_UR_BYTES,
        },
        "fieldSemantics": {
            "appQrTransportEligible": "the generated frames fit the static app fixture carrier; this does not claim product admission",
            "productAdmission": "the expected public app decision for the named operation and profile",
        },
        "source": {
            "producer": "seal-test-host native_producer_spend_fixture",
            "profiles": [a.profile.label(), b.profile.label()],
            "profileRoles": [
                {
                    "profile": a.profile.label(),
                    "role": "current-testnet-platform-e2e-positive",
                    "productAdmission": "accepted",
                },
                {
                    "profile": b.profile.label(),
                    "role": "accepted-self-payment-mutation-source",
                    "productAdmission": "accepted",
                },
            ],
            "requestA": source_file("source/request-a.cbor", &a_request),
            "requestB": source_file("source/request-b.cbor", &b_request),
            "responseA": source_file("source/response-a.cbor", &a_response),
            "responseB": source_file("source/response-b.cbor", &b_response),
            "accountExportA": source_file(
                "source/account-export-a.cbor",
                a.profile.account_export_bytes(),
            ),
            "accountExportB": source_file(
                "source/account-export-b.cbor",
                b.profile.account_export_bytes(),
            ),
        },
        "coverage": {
            "signerBoundary": signer_cases,
            "companionBoundary": companion_cases,
            "duplicateSemantics": "same one-use operation handle callback; identical bytes for a fresh operation remain valid",
            "finalEffectSubstitutionCovered": false,
            "finalEffectSubstitutionReason": "SigningResponse has no final PCZT or effect field; a native finalizer seam is required",
            "nativeOriginalPcztMutationCovered": false,
        },
    });
    fs::write(
        destination.join("manifest.json"),
        serde_json::to_vec_pretty(&manifest)?,
    )?;
    Ok(())
}

pub fn parse_sha256(value: &str) -> Result<[u8; 32]> {
    ensure!(
        value.len() == 64
            && value
                .bytes()
                .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte)),
        "expected a lowercase SHA-256 digest"
    );
    let decoded = hex::decode(value)?;
    decoded
        .try_into()
        .map_err(|_| anyhow::anyhow!("expected a 32-byte SHA-256 digest"))
}

pub fn write_companion_return_faults(
    inputs: &CompanionReturnFaultInputs,
    destination: &Path,
) -> Result<()> {
    ensure!(
        !destination.exists(),
        "destination already exists: {}",
        destination.display()
    );

    let account_input = read_digested_input(&inputs.account_export, "account export")?;
    let request_input = read_digested_input(&inputs.request, "request")?;
    let response_input = read_digested_input(&inputs.response, "response")?;

    let account_message = decode_canonical(
        &account_input.bytes,
        vault_protocol::UrMessageType::Account,
        "account export",
    )?;
    let Message::AccountExport(pairing) = account_message else {
        bail!("account input is not an account export")
    };
    let request_message = decode_canonical(
        &request_input.bytes,
        vault_protocol::UrMessageType::SignRequest,
        "request",
    )?;
    let Message::SigningRequest(request) = request_message else {
        bail!("request input is not a sign-request")
    };
    let response_message = decode_canonical(
        &response_input.bytes,
        vault_protocol::UrMessageType::SignResponse,
        "response",
    )?;
    let Message::SigningResponse(response) = response_message else {
        bail!("response input is not a sign-response")
    };

    let account = AccountContext::from_account_export(&pairing)?;
    ensure!(
        account.network() == request.network,
        "pairing and request networks differ"
    );
    let validated =
        preflight_spend_v2(SpendPolicyV2::provisional(request.network), request.clone())?
            .validate(&account)?;
    verify_compact_response(&request, &response, &validated)
        .context("baseline A compact response validation")?;

    let donor = current_fixture(NativeProducerProfile::SelfPayment)?;
    let donor_bytes = encode_response(&donor.response)?;
    verify_current_profile_response(donor.profile, &donor_bytes)?;

    let wrong_request = donor.response.clone();
    ensure!(
        encode_response(&wrong_request)? == donor_bytes,
        "whole B response substitution differs from the validated donor"
    );
    ensure!(
        !response_changed_fields(&response, &wrong_request).is_empty(),
        "frozen B response unexpectedly equals runtime A"
    );
    ensure_protocol_error(
        wrong_request.verify_binding(&request, *validated.review_hash()),
        ProtocolError::RequestBindingMismatch,
        "whole B response substitution",
    )?;

    ensure!(
        !response.signatures.is_empty() && !donor.response.signatures.is_empty(),
        "runtime A and donor B must contain signatures"
    );
    let replaced_index = 0;
    let donor_signature = donor.response.signatures[0].signature;
    ensure!(
        response.signatures[replaced_index].signature != donor_signature,
        "selected B signature equals the selected A signature"
    );
    let mut foreign_signature = response.clone();
    foreign_signature.signatures[replaced_index].signature = donor_signature;
    ensure_signature_only_changed(&response, &foreign_signature, replaced_index)?;
    verify_bindings_and_locations(&request, &foreign_signature, &validated)?;
    ensure_compact_signature_rejected(
        &request,
        &foreign_signature.signatures[replaced_index],
        &validated,
    )?;

    ensure!(
        response.request_digest != donor.request.request_digest,
        "B request digest is not distinct from runtime A"
    );
    let mut request_digest = response.clone();
    request_digest.request_digest = donor.request.request_digest;
    ensure_only_changed(&response, &request_digest, &["requestDigest"])?;
    ensure_protocol_error(
        request_digest.verify_binding(&request, *validated.review_hash()),
        ProtocolError::RequestBindingMismatch,
        "request digest substitution",
    )?;

    ensure!(
        response.review_hash != donor.response.review_hash,
        "B review hash is not distinct from runtime A"
    );
    let mut review_hash = response.clone();
    review_hash.review_hash = donor.response.review_hash;
    ensure_only_changed(&response, &review_hash, &["reviewHash"])?;
    ensure_protocol_error(
        review_hash.verify_binding(&request, *validated.review_hash()),
        ProtocolError::ReviewBindingMismatch,
        "review hash substitution",
    )?;

    fs::create_dir(destination).with_context(|| format!("create {}", destination.display()))?;
    let result = write_companion_return_faults_inner(
        destination,
        &account_input,
        &request_input,
        &response_input,
        &request,
        &response,
        &validated,
        &wrong_request,
        &foreign_signature,
        &request_digest,
        &review_hash,
        replaced_index,
        &donor_bytes,
    );
    if result.is_err() {
        let _ = fs::remove_dir_all(destination);
    }
    result
}

#[allow(clippy::too_many_arguments)]
fn write_companion_return_faults_inner(
    destination: &Path,
    account_input: &InputBytes,
    request_input: &InputBytes,
    response_input: &InputBytes,
    request: &SigningRequest,
    response: &SigningResponse,
    validated: &ValidatedSpendV2,
    wrong_request: &SigningResponse,
    foreign_signature: &SigningResponse,
    request_digest: &SigningResponse,
    review_hash: &SigningResponse,
    replaced_index: usize,
    donor_bytes: &[u8],
) -> Result<()> {
    let baseline = write_return_artifact(
        destination,
        "baseline-a",
        response,
        "none",
        "compact-validation-pass",
        &[],
    )?;
    let wrong_request_changed = response_changed_fields(response, wrong_request);
    let cases = vec![
        write_return_artifact(
            destination,
            "wrong-request-response",
            wrong_request,
            "whole-sdk-valid-frozen-b-response-substitution",
            "request-binding-mismatch",
            &wrong_request_changed,
        )?,
        write_return_artifact(
            destination,
            "foreign-signature-response",
            foreign_signature,
            "one-verified-b-signature-byte-array-in-a",
            "compact-signature-invalid",
            &["signatures"],
        )?,
        write_return_artifact(
            destination,
            "request-digest-substitution",
            request_digest,
            "request-digest-only",
            "request-binding-mismatch",
            &["requestDigest"],
        )?,
        write_return_artifact(
            destination,
            "review-hash-substitution",
            review_hash,
            "review-hash-only",
            "review-binding-mismatch",
            &["reviewHash"],
        )?,
    ];

    let selected = &response.signatures[replaced_index];
    let donor_selected = donor_response_signature(donor_bytes, replaced_index)?;
    let generator = generator_receipt()?;
    let manifest = json!({
        "schema": "vizor.companion-return-faults.v1",
        "syntheticOnly": true,
        "network": network_label(request.network),
        "inputs": {
            "accountExport": input_receipt(account_input, UrMessageType::Account),
            "request": input_receipt(request_input, UrMessageType::SignRequest),
            "response": input_receipt(response_input, UrMessageType::SignResponse),
        },
        "generator": generator,
        "baseline": baseline,
        "compactValidation": {
            "accountContextValidated": true,
            "requestPreflightValidated": true,
            "responseBindingValidated": true,
            "requiredSignatureLocationsValidated": true,
            "compactSignaturesValidated": true,
            "reviewHash": hex::encode(validated.review_hash().as_bytes()),
            "effectHash": hex::encode(validated.effect_hash()),
            "shieldedSighash": hex::encode(validated.shielded_sighash()),
            "requiredSignatureCount": validated.required_signatures().len(),
            "scope": "displayed compact PCZT only",
            "retainedOriginalCompared": false,
            "finalEffectSubstitutionCovered": false,
        },
        "donor": {
            "profile": NativeProducerProfile::SelfPayment.label(),
            "sdkValidated": true,
            "productAdmission": "accepted",
            "responseBytes": donor_bytes.len(),
            "responseSha256": hex::encode(sha256(donor_bytes)),
            "sameAEffectTest": false,
        },
        "foreignSignatureLocation": {
            "pool": pool_label(selected.pool),
            "actionIndex": selected.action_index,
            "signatureIndex": replaced_index,
            "donorPool": pool_label(donor_selected.pool),
            "donorActionIndex": donor_selected.action_index,
            "signatureCountOrderAndLocationsUnchanged": true,
            "allOtherSignatureBytesUnchanged": true,
        },
        "cases": cases,
        "applicationOutcomeEstablished": false,
    });
    fs::write(
        destination.join("manifest.json"),
        serde_json::to_vec_pretty(&manifest)?,
    )?;
    Ok(())
}

fn read_digested_input(input: &DigestedInput, name: &str) -> Result<InputBytes> {
    let link_metadata = fs::symlink_metadata(&input.path)
        .with_context(|| format!("inspect {name} input {}", input.path.display()))?;
    ensure!(
        !link_metadata.file_type().is_symlink() && link_metadata.file_type().is_file(),
        "{name} input must be a regular non-symlink file"
    );
    ensure!(
        link_metadata.len() > 0 && link_metadata.len() <= MAX_ENVELOPE_BYTES as u64,
        "{name} input has an invalid byte length"
    );
    let mut options = OpenOptions::new();
    options.read(true);
    #[cfg(unix)]
    options.custom_flags(libc::O_NOFOLLOW);
    let mut file = options
        .open(&input.path)
        .with_context(|| format!("open {name} input {}", input.path.display()))?;
    let before = file.metadata()?;
    ensure!(
        before.is_file(),
        "{name} input handle is not a regular file"
    );
    let mut bytes = Vec::with_capacity(before.len() as usize);
    file.read_to_end(&mut bytes)?;
    let after = file.metadata()?;
    let final_path_metadata = fs::symlink_metadata(&input.path)?;
    ensure!(
        same_file_identity(&link_metadata, &before)
            && same_file_identity(&before, &after)
            && same_file_identity(&after, &final_path_metadata)
            && !final_path_metadata.file_type().is_symlink()
            && before.len() == after.len()
            && before.modified().ok() == after.modified().ok()
            && bytes.len() == after.len() as usize,
        "{name} input changed while being read"
    );
    let actual = sha256(&bytes);
    ensure!(actual == input.sha256, "{name} input digest mismatch");
    Ok(InputBytes {
        bytes,
        sha256: hex::encode(actual),
    })
}

#[cfg(unix)]
fn same_file_identity(left: &Metadata, right: &Metadata) -> bool {
    left.is_file()
        && right.is_file()
        && left.dev() == right.dev()
        && left.ino() == right.ino()
        && left.len() == right.len()
}

#[cfg(not(unix))]
fn same_file_identity(left: &Metadata, right: &Metadata) -> bool {
    left.is_file()
        && right.is_file()
        && left.len() == right.len()
        && left.modified().ok() == right.modified().ok()
}

fn decode_canonical(
    bytes: &[u8],
    ur_type: vault_protocol::UrMessageType,
    name: &str,
) -> Result<Message> {
    let message = Message::decode_for_ur_type(ur_type.as_str(), bytes)
        .with_context(|| format!("decode {name} input"))?;
    ensure!(message.encode()? == bytes, "{name} input is not canonical");
    Ok(message)
}

fn verify_compact_response(
    request: &SigningRequest,
    response: &SigningResponse,
    validated: &ValidatedSpendV2,
) -> Result<()> {
    verify_bindings_and_locations(request, response, validated)?;
    apply_compact_signatures(request, response, validated)
}

fn verify_bindings_and_locations(
    request: &SigningRequest,
    response: &SigningResponse,
    validated: &ValidatedSpendV2,
) -> Result<()> {
    response.verify_binding(request, *validated.review_hash())?;
    let expected = validated
        .required_signatures()
        .iter()
        .map(|location| {
            Ok((
                match location.pool {
                    ReviewPoolV2::Orchard => PoolId::Orchard,
                    ReviewPoolV2::Ironwood => PoolId::Ironwood,
                    ReviewPoolV2::Transparent | ReviewPoolV2::Sapling => {
                        bail!("compact response requires an unsupported signature pool")
                    }
                },
                location.action_index,
            ))
        })
        .collect::<Result<Vec<_>>>()?;
    let mut expected = expected
        .into_iter()
        .map(|(pool, index)| (pool as u8, index))
        .collect::<Vec<_>>();
    let mut actual = response
        .signatures
        .iter()
        .map(|signature| (signature.pool as u8, signature.action_index))
        .collect::<Vec<_>>();
    expected.sort_unstable();
    actual.sort_unstable();
    ensure!(actual == expected, "response signature locations differ");
    Ok(())
}

fn apply_compact_signatures(
    request: &SigningRequest,
    response: &SigningResponse,
    validated: &ValidatedSpendV2,
) -> Result<()> {
    let mut pczt = Pczt::parse(request.pczt())
        .map_err(|error| anyhow::anyhow!("parse compact PCZT: {error:?}"))?;
    pczt.resolve_fields()
        .map_err(|error| anyhow::anyhow!("resolve compact PCZT: {error:?}"))?;
    let mut signer = Signer::new(pczt)
        .map_err(|error| anyhow::anyhow!("open compact PCZT signer: {error:?}"))?;
    ensure!(
        signer.shielded_sighash() == *validated.shielded_sighash(),
        "compact signer sighash differs from validated review"
    );
    for signature in &response.signatures {
        signer
            .apply_orchard_spend_auth_signature(&to_spend_auth_signature(signature)?)
            .map_err(|error| anyhow::anyhow!("compact signature invalid: {error:?}"))?;
    }
    let _ = signer.finish();
    Ok(())
}

fn ensure_compact_signature_rejected(
    request: &SigningRequest,
    signature: &ActionSignature,
    validated: &ValidatedSpendV2,
) -> Result<()> {
    let mut pczt = Pczt::parse(request.pczt())
        .map_err(|error| anyhow::anyhow!("parse compact PCZT: {error:?}"))?;
    pczt.resolve_fields()
        .map_err(|error| anyhow::anyhow!("resolve compact PCZT: {error:?}"))?;
    let mut signer = Signer::new(pczt)
        .map_err(|error| anyhow::anyhow!("open compact PCZT signer: {error:?}"))?;
    ensure!(
        signer.shielded_sighash() == *validated.shielded_sighash(),
        "compact signer sighash differs from validated review"
    );
    let signature = to_spend_auth_signature(signature)?;
    ensure!(
        signer
            .apply_orchard_spend_auth_signature(&signature)
            .is_err(),
        "foreign B signature unexpectedly verifies against compact A"
    );
    Ok(())
}

fn to_spend_auth_signature(signature: &ActionSignature) -> Result<SpendAuthSignature> {
    let pool = match signature.pool {
        PoolId::Orchard => orchard::ValuePool::Orchard,
        PoolId::Ironwood => orchard::ValuePool::Ironwood,
        PoolId::Transparent | PoolId::Sapling => bail!("unsupported response signature pool"),
    };
    Ok(SpendAuthSignature::from_parts(
        pool,
        usize::try_from(signature.action_index).context("signature action index")?,
        signature.signature,
    ))
}

fn ensure_protocol_error<T>(
    result: std::result::Result<T, ProtocolError>,
    expected: ProtocolError,
    mutation: &str,
) -> Result<()> {
    let actual = result
        .err()
        .with_context(|| format!("{mutation} unexpectedly passed target validation"))?;
    ensure!(
        actual == expected,
        "{mutation} failed at the wrong stage: {actual:?}"
    );
    Ok(())
}

fn response_changed_fields(
    baseline: &SigningResponse,
    mutant: &SigningResponse,
) -> Vec<&'static str> {
    let mut changed = Vec::new();
    if baseline.request_id != mutant.request_id {
        changed.push("requestId");
    }
    if baseline.account_commitment != mutant.account_commitment {
        changed.push("accountCommitment");
    }
    if baseline.request_digest != mutant.request_digest {
        changed.push("requestDigest");
    }
    if baseline.review_hash != mutant.review_hash {
        changed.push("reviewHash");
    }
    if baseline.signatures != mutant.signatures {
        changed.push("signatures");
    }
    changed
}

fn ensure_only_changed(
    baseline: &SigningResponse,
    mutant: &SigningResponse,
    expected: &[&str],
) -> Result<()> {
    ensure!(
        response_changed_fields(baseline, mutant) == expected,
        "mutation changed fields outside its closed target"
    );
    Ok(())
}

fn ensure_signature_only_changed(
    baseline: &SigningResponse,
    mutant: &SigningResponse,
    changed_index: usize,
) -> Result<()> {
    ensure_only_changed(baseline, mutant, &["signatures"])?;
    ensure!(
        baseline.signatures.len() == mutant.signatures.len()
            && changed_index < baseline.signatures.len(),
        "signature substitution changed the signature count"
    );
    for (index, (before, after)) in baseline
        .signatures
        .iter()
        .zip(&mutant.signatures)
        .enumerate()
    {
        ensure!(
            before.pool == after.pool && before.action_index == after.action_index,
            "signature substitution changed a signature location"
        );
        ensure!(
            if index == changed_index {
                before.signature != after.signature
            } else {
                before.signature == after.signature
            },
            "signature substitution changed the wrong signature bytes"
        );
    }
    Ok(())
}

fn write_return_artifact(
    destination: &Path,
    name: &str,
    response: &SigningResponse,
    mutation: &str,
    expected_failure: &str,
    changed_fields: &[&str],
) -> Result<Value> {
    let message = Message::SigningResponse(response.clone());
    let payload = message.encode()?;
    ensure!(
        decode_canonical(&payload, vault_protocol::UrMessageType::SignResponse, name,)? == message,
        "{name} typed round trip differs"
    );
    let frames = frames_for_message(&message)?;
    ensure_frame_roundtrip(&frames, &payload, name)?;
    let directory = destination.join(name);
    fs::create_dir_all(&directory)?;
    fs::write(directory.join("response.cbor"), &payload)?;
    let frames_json = serde_json::to_vec_pretty(&json!({
        "synthetic": true,
        "urType": UrMessageType::SignResponse.as_str(),
        "frames": frames,
    }))?;
    fs::write(directory.join("frames.json"), &frames_json)?;
    let frame_value: Value = serde_json::from_slice(&frames_json)?;
    let frames = frame_value["frames"]
        .as_array()
        .context("generated frames are not an array")?;
    let maximum_frame_bytes = frames
        .iter()
        .map(|frame| frame.as_str().map(str::len).unwrap_or_default())
        .max()
        .unwrap_or_default();
    ensure!(
        frames.len() <= MAX_FRAGMENT_COUNT as usize
            && maximum_frame_bytes <= APP_FRAME_BYTES
            && frames_json.len() <= APP_FRAMES_JSON_BYTES,
        "{name} does not fit the existing app QR carrier"
    );
    Ok(json!({
        "id": name,
        "directory": name,
        "response": "response.cbor",
        "frames": "frames.json",
        "urType": UrMessageType::SignResponse.as_str(),
        "mutation": mutation,
        "changedFields": changed_fields,
        "nonTargetFieldsUnchanged": true,
        "expectedHostValidation": expected_failure,
        "responseBytes": payload.len(),
        "responseSha256": hex::encode(sha256(&payload)),
        "frameCount": frames.len(),
        "maximumFrameBytes": maximum_frame_bytes,
        "framesJsonBytes": frames_json.len(),
    }))
}

fn ensure_frame_roundtrip(frames: &[String], expected: &[u8], name: &str) -> Result<()> {
    let mut reassembler = UrReassembler::new_for(UrMessageType::SignResponse);
    let mut complete = None;
    for (index, frame) in frames.iter().enumerate() {
        match reassembler.receive(frame, Duration::from_millis(index as u64))? {
            ReceiveStatus::Incomplete { .. } | ReceiveStatus::Duplicate { .. } => {}
            ReceiveStatus::Complete(message) => complete = Some(message.encode()?),
        }
    }
    ensure!(
        complete.as_deref() == Some(expected),
        "{name} UR frames do not round trip to the typed response"
    );
    Ok(())
}

fn input_receipt(input: &InputBytes, ur_type: UrMessageType) -> Value {
    json!({
        "urType": ur_type.as_str(),
        "bytes": input.bytes.len(),
        "sha256": input.sha256,
    })
}

fn generator_receipt() -> Result<Value> {
    let source = include_bytes!("app_fault_fixture.rs");
    let executable = std::env::current_exe().context("resolve generator executable")?;
    let (binary_sha256, binary_bytes) = sha256_regular_file(&executable)?;
    Ok(json!({
        "sourceBytes": source.len(),
        "sourceSha256": hex::encode(sha256(source)),
        "binaryBytes": binary_bytes,
        "binarySha256": hex::encode(binary_sha256),
    }))
}

fn sha256_regular_file(path: &Path) -> Result<([u8; 32], u64)> {
    let mut file = File::open(path)?;
    let metadata = file.metadata()?;
    ensure!(
        metadata.is_file(),
        "generator executable is not a regular file"
    );
    let mut hasher = Sha256::new();
    let mut buffer = [0_u8; 64 * 1024];
    let mut bytes = 0_u64;
    loop {
        let read = file.read(&mut buffer)?;
        if read == 0 {
            break;
        }
        hasher.update(&buffer[..read]);
        bytes = bytes
            .checked_add(read as u64)
            .context("generator executable length overflow")?;
    }
    ensure!(
        bytes == metadata.len(),
        "generator executable changed while hashing"
    );
    Ok((hasher.finalize().into(), bytes))
}

fn network_label(network: NetworkId) -> &'static str {
    match network {
        NetworkId::Mainnet => "mainnet",
        NetworkId::Testnet => "testnet",
    }
}

fn pool_label(pool: PoolId) -> &'static str {
    match pool {
        PoolId::Transparent => "transparent",
        PoolId::Sapling => "sapling",
        PoolId::Orchard => "orchard",
        PoolId::Ironwood => "ironwood",
    }
}

fn donor_response_signature(bytes: &[u8], index: usize) -> Result<ActionSignature> {
    let Message::SigningResponse(response) = decode_canonical(
        bytes,
        vault_protocol::UrMessageType::SignResponse,
        "donor response",
    )?
    else {
        bail!("donor response has the wrong kind")
    };
    response
        .signatures
        .get(index)
        .cloned()
        .context("donor response does not contain the selected signature")
}

fn current_fixture(profile: NativeProducerProfile) -> Result<CurrentFixture> {
    let current = native_producer_corpus::validate_case(profile.case())?;
    let response_bytes = frozen_response(profile)?;
    let Message::SigningResponse(source_response) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::SignResponse.as_str(),
        response_bytes,
    )?
    else {
        bail!("{} frozen response has the wrong kind", profile.label());
    };
    let current_account = public_vault_material()?
        .account_export()
        .map_err(|error| anyhow::anyhow!("derive current public account: {error:?}"))?;
    let account = AccountContext::from_account_export(&current_account)?;
    let request = current.current_request;
    let validated = current.validated;
    let response = SigningResponse::new(
        request.request_id,
        request.account_commitment,
        request.request_digest,
        *validated.review_hash(),
        source_response.signatures,
    )?;
    verify_compact_response(&request, &response, &validated)
        .context("regenerated current fixture response")?;
    Ok(CurrentFixture {
        profile,
        request,
        response,
        account,
    })
}

fn verify_current_profile_response(
    profile: NativeProducerProfile,
    response_bytes: &[u8],
) -> Result<()> {
    let fixture = current_fixture(profile)?;
    let Message::SigningResponse(response) =
        Message::decode_for_ur_type(UrMessageType::SignResponse.as_str(), response_bytes)?
    else {
        bail!("{} response has the wrong kind", profile.label());
    };
    ensure!(
        Message::SigningResponse(response.clone()).encode()? == response_bytes,
        "{} response is not canonical",
        profile.label()
    );
    let validated = preflight_spend_v2(
        SpendPolicyV2::provisional(fixture.request.network),
        fixture.request.clone(),
    )?
    .validate(&fixture.account)?;
    verify_compact_response(&fixture.request, &response, &validated)
}

fn frozen_response(profile: NativeProducerProfile) -> Result<&'static [u8]> {
    Ok(profile.response_bytes())
}

fn write_response_case(
    destination: &Path,
    name: &str,
    payload: &[u8],
    profile: NativeProducerProfile,
    expectation: &str,
    product_admission: &str,
    details: Value,
) -> Result<Value> {
    verify_current_profile_response(profile, payload)?;
    let message = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::SignResponse.as_str(),
        payload,
    )?;
    let Message::SigningResponse(response) = message else {
        bail!("{name} is not an ordinary response");
    };
    write_case(
        destination,
        "companion",
        name,
        payload,
        frames_for_message(&Message::SigningResponse(response))?,
        Some(UrMessageType::SignResponse),
        "SigningResponse",
        expectation,
        product_admission,
        false,
        details,
    )
}

#[allow(clippy::too_many_arguments)]
fn write_case(
    destination: &Path,
    lane: &str,
    name: &str,
    payload: &[u8],
    frames: Vec<String>,
    ur_type: Option<UrMessageType>,
    wire_type: &str,
    expectation: &str,
    product_admission: &str,
    direct_native_only: bool,
    details: Value,
) -> Result<Value> {
    let relative = PathBuf::from(lane).join(name);
    let directory = destination.join(&relative);
    fs::create_dir_all(&directory)?;
    fs::write(directory.join("payload.cbor"), payload)?;
    let frame_count = frames.len();
    let maximum_frame_bytes = frames.iter().map(String::len).max().unwrap_or_default();
    let frames_json = serde_json::to_vec_pretty(&json!({
        "synthetic": true,
        "message": wire_type,
        "maxFragmentDataBytes": FRAGMENT_DATA_BYTES,
        "frames": frames,
    }))?;
    fs::write(directory.join("frames.json"), &frames_json)?;

    let transport = TransportArtifact {
        payload_bytes: payload.len(),
        payload_sha256: hex::encode(sha256(payload)),
        frame_count,
        maximum_frame_bytes,
        frames_json_bytes: frames_json.len(),
        app_qr_transport_eligible: !direct_native_only
            && frame_count <= MAX_FRAGMENT_COUNT as usize
            && maximum_frame_bytes <= APP_FRAME_BYTES
            && frames_json.len() <= APP_FRAMES_JSON_BYTES,
    };
    ensure!(
        transport.frame_count <= MAX_FRAGMENT_COUNT as usize
            && transport.maximum_frame_bytes <= MAX_UR_FRAGMENT_BYTES
            && transport
                .frame_count
                .checked_mul(transport.maximum_frame_bytes)
                .is_some_and(|upper_bound| upper_bound <= MAX_CUMULATIVE_UR_BYTES),
        "{lane}/{name} exceeds a protocol transport cap"
    );
    if direct_native_only {
        ensure!(
            transport.frames_json_bytes > APP_FRAMES_JSON_BYTES,
            "{lane}/{name} unexpectedly fits the app QR JSON carrier"
        );
    }
    Ok(json!({
        "name": name,
        "lane": lane,
        "directory": relative.to_string_lossy(),
        "payload": "payload.cbor",
        "frames": "frames.json",
        "urType": ur_type.map(UrMessageType::as_str),
        "wireType": wire_type,
        "expectation": expectation,
        "directNativeOnly": direct_native_only,
        "appQrTransportEligible": transport.app_qr_transport_eligible,
        "productAdmission": product_admission,
        "payloadBytes": transport.payload_bytes,
        "payloadSha256": transport.payload_sha256,
        "frameCount": transport.frame_count,
        "maximumFrameBytes": transport.maximum_frame_bytes,
        "framesJsonBytes": transport.frames_json_bytes,
        "details": details,
    }))
}

fn encode_request(request: &SigningRequest) -> Result<Vec<u8>> {
    Ok(Message::SigningRequest(request.clone()).encode()?)
}

fn encode_response(response: &SigningResponse) -> Result<Vec<u8>> {
    Ok(Message::SigningResponse(response.clone()).encode()?)
}

fn frames_for_message(message: &Message) -> Result<Vec<String>> {
    frames_for_raw_envelope(&message.encode()?, message.ur_type())
}

fn frames_for_raw_envelope(envelope: &[u8], ur_type: &str) -> Result<Vec<String>> {
    if envelope.len() <= FRAGMENT_DATA_BYTES {
        return Ok(vec![ur::encode(envelope, ur_type)]);
    }
    let mut encoder = ur::Encoder::new(envelope, FRAGMENT_DATA_BYTES, ur_type)
        .map_err(|error| anyhow::anyhow!("create UR encoder: {error:?}"))?;
    let count = encoder.fragment_count();
    ensure!(
        count <= MAX_FRAGMENT_COUNT as usize,
        "fixture requires {count} UR fragments"
    );
    (0..count)
        .map(|_| {
            encoder
                .next_part()
                .map_err(|error| anyhow::anyhow!("encode UR fragment: {error:?}"))
        })
        .collect()
}

fn reassembly_error(frames: &[String]) -> Result<ProtocolError> {
    let mut reassembler = UrReassembler::new_for(UrMessageType::SignRequest);
    for (index, frame) in frames.iter().enumerate() {
        match reassembler.receive(frame, Duration::from_millis(index as u64)) {
            Ok(ReceiveStatus::Incomplete { .. } | ReceiveStatus::Duplicate { .. }) => {}
            Ok(ReceiveStatus::Complete(_)) => bail!("fault fixture unexpectedly decoded"),
            Err(error) => return Ok(error),
        }
    }
    bail!("fault fixture did not finish reassembly")
}

fn source_file(path: &str, bytes: &[u8]) -> Value {
    json!({
        "path": path,
        "bytes": bytes.len(),
        "sha256": hex::encode(sha256(bytes)),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn generated_fault_contract_is_deterministic_and_self_verifying() {
        let root = tempfile::tempdir().unwrap();
        let first = root.path().join("first");
        let second = root.path().join("second");
        write_fixtures(&first).unwrap();
        write_fixtures(&second).unwrap();
        let first_snapshot = snapshot(&first);
        let second_snapshot = snapshot(&second);
        assert_eq!(first_snapshot.len(), second_snapshot.len());
        for ((first_path, first_bytes), (second_path, second_bytes)) in
            first_snapshot.iter().zip(&second_snapshot)
        {
            assert_eq!(first_path, second_path);
            assert_eq!(
                sha256(first_bytes),
                sha256(second_bytes),
                "generated bytes differ for {}",
                first_path.display()
            );
        }
        // The historical O+T snapshot was
        // 9b58bd64f5b3f81a1a0c2d881cf6051d6574cf6d9d4da33344479468aeb84467.
        // Current wrappers bind the same captured PCZT/signatures to O+S+T.
        assert_eq!(
            snapshot_digest(&first_snapshot),
            "6aa4d3e29bac50b327619104334284244784a99d13af505e55df951e88f0ac00",
            "current O+S+T app-fault-fixtures v2 output changed"
        );

        let manifest: Value =
            serde_json::from_slice(&fs::read(first.join("manifest.json")).unwrap()).unwrap();
        assert_eq!(manifest["schema"], "vizor.app-fault-fixtures.v2");
        assert_eq!(
            manifest["source"]["profileRoles"][0]["role"],
            "current-testnet-platform-e2e-positive"
        );
        assert_eq!(
            manifest["source"]["profileRoles"][1]["role"],
            "accepted-self-payment-mutation-source"
        );
        assert_eq!(
            manifest["source"]["profileRoles"][1]["productAdmission"],
            "accepted"
        );
        assert_eq!(
            manifest["coverage"]["finalEffectSubstitutionCovered"],
            false
        );
        assert_eq!(
            manifest["coverage"]["nativeOriginalPcztMutationCovered"],
            false
        );
        assert_eq!(
            manifest["coverage"]["signerBoundary"]
                .as_array()
                .unwrap()
                .len(),
            6
        );
        assert_eq!(
            manifest["coverage"]["companionBoundary"]
                .as_array()
                .unwrap()
                .len(),
            7
        );
        let signer = manifest["coverage"]["signerBoundary"].as_array().unwrap();
        assert_eq!(
            signer[0]["productAdmission"],
            "accepted-current-testnet-platform-e2e"
        );
        let companion = manifest["coverage"]["companionBoundary"]
            .as_array()
            .unwrap();
        assert_eq!(
            companion[0]["productAdmission"],
            "accepted-current-testnet-platform-e2e"
        );
        assert_eq!(companion[1]["name"], "valid-self-payment-response-b");
        assert_eq!(
            companion[1]["expectation"],
            "accepted-self-payment-mutation-source"
        );
        assert_eq!(companion[1]["productAdmission"], "accepted");
        for case in signer.iter().chain(companion) {
            assert!(case.get("appQrTransportEligible").is_some());
            assert!(case.get("appQrEligible").is_none());
            assert!(case.get("productAdmission").is_some());
        }
        assert!(write_fixtures(&first).is_err());
    }

    #[test]
    fn dynamic_return_faults_bind_explicit_a_and_are_deterministic() {
        let root = tempfile::tempdir().unwrap();
        let inputs = current_a_file_inputs(root.path());
        let first = root.path().join("first");
        let second = root.path().join("second");
        write_companion_return_faults(&inputs, &first).unwrap();
        write_companion_return_faults(&inputs, &second).unwrap();
        assert_eq!(snapshot(&first), snapshot(&second));

        let manifest: Value =
            serde_json::from_slice(&fs::read(first.join("manifest.json")).unwrap()).unwrap();
        assert_eq!(manifest["schema"], "vizor.companion-return-faults.v1");
        assert_eq!(manifest["network"], "testnet");
        assert_eq!(
            manifest["compactValidation"]["compactSignaturesValidated"],
            true
        );
        assert_eq!(
            manifest["compactValidation"]["retainedOriginalCompared"],
            false
        );
        assert_eq!(
            manifest["compactValidation"]["finalEffectSubstitutionCovered"],
            false
        );
        assert_eq!(manifest["donor"]["productAdmission"], "accepted");
        assert_eq!(manifest["applicationOutcomeEstablished"], false);
        let cases = manifest["cases"].as_array().unwrap();
        assert_eq!(
            cases
                .iter()
                .map(|case| case["id"].as_str().unwrap())
                .collect::<Vec<_>>(),
            vec![
                "wrong-request-response",
                "foreign-signature-response",
                "request-digest-substitution",
                "review-hash-substitution",
            ]
        );
        assert_eq!(cases[1]["changedFields"], json!(["signatures"]));
        assert_eq!(cases[2]["changedFields"], json!(["requestDigest"]));
        assert_eq!(cases[3]["changedFields"], json!(["reviewHash"]));
        assert_eq!(
            manifest["foreignSignatureLocation"]["signatureCountOrderAndLocationsUnchanged"],
            true
        );
        let manifest_text = fs::read_to_string(first.join("manifest.json")).unwrap();
        assert!(!manifest_text.to_ascii_lowercase().contains("ur:bytes/"));

        let baseline = decode_response_file(&first.join("baseline-a/response.cbor"));
        let foreign = decode_response_file(&first.join("foreign-signature-response/response.cbor"));
        ensure_signature_only_changed(&baseline, &foreign, 0).unwrap();
        let digest = decode_response_file(&first.join("request-digest-substitution/response.cbor"));
        ensure_only_changed(&baseline, &digest, &["requestDigest"]).unwrap();
        let review = decode_response_file(&first.join("review-hash-substitution/response.cbor"));
        ensure_only_changed(&baseline, &review, &["reviewHash"]).unwrap();

        assert!(write_companion_return_faults(&inputs, &first).is_err());
    }

    #[test]
    fn dynamic_return_faults_reject_unbound_inputs_without_output() {
        let root = tempfile::tempdir().unwrap();
        let mut wrong_digest = current_a_file_inputs(root.path());
        wrong_digest.response.sha256[0] ^= 1;
        let digest_output = root.path().join("digest-output");
        assert!(write_companion_return_faults(&wrong_digest, &digest_output).is_err());
        assert!(!digest_output.exists());

        let mut wrong_pairing = current_a_file_inputs(root.path());
        wrong_pairing.account_export = digested_input(repo_path(
            "fixtures/native-producer-roundtrip/testnet-ordinary/request.cbor",
        ));
        let pairing_output = root.path().join("pairing-output");
        assert!(write_companion_return_faults(&wrong_pairing, &pairing_output).is_err());
        assert!(!pairing_output.exists());

        let mut wrong_account = current_a_file_inputs(root.path());
        let request_bytes = fs::read(&wrong_account.request.path).unwrap();
        let Message::SigningRequest(request) = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::SignRequest.as_str(),
            &request_bytes,
        )
        .unwrap() else {
            panic!("frozen A request has the wrong kind")
        };
        let request = SigningRequest::new(
            request.request_id,
            request.network,
            AccountCommitment::new([0xa5; 32]),
            request.pczt().to_vec(),
        )
        .unwrap();
        let wrong_account_path = root.path().join("wrong-account-request.cbor");
        fs::write(
            &wrong_account_path,
            Message::SigningRequest(request).encode().unwrap(),
        )
        .unwrap();
        wrong_account.request = digested_input(wrong_account_path);
        let account_output = root.path().join("account-output");
        assert!(write_companion_return_faults(&wrong_account, &account_output).is_err());
        assert!(!account_output.exists());
    }

    #[cfg(unix)]
    #[test]
    fn dynamic_return_faults_reject_symlink_inputs() {
        use std::os::unix::fs::symlink;

        let root = tempfile::tempdir().unwrap();
        let mut inputs = current_a_file_inputs(root.path());
        let link = root.path().join("pairing-link.cbor");
        symlink(&inputs.account_export.path, &link).unwrap();
        inputs.account_export.path = link;
        let output = root.path().join("output");
        assert!(write_companion_return_faults(&inputs, &output).is_err());
        assert!(!output.exists());
    }

    #[test]
    fn raw_envelope_boundaries_reach_the_intended_terminal_errors() {
        let malformed = vec![0xa1, 0x02, 0x00];
        let malformed_error = reassembly_error(
            &frames_for_raw_envelope(&malformed, UrMessageType::SignRequest.as_str()).unwrap(),
        )
        .unwrap();
        assert_ne!(
            malformed_error,
            ProtocolError::ClaimedMessageLength(u32::try_from(MAX_ENVELOPE_BYTES + 1).unwrap())
        );

        let mut maximum = vec![0_u8; MAX_ENVELOPE_BYTES];
        maximum[..3].copy_from_slice(&[0xa1, 0x02, 0x00]);
        let maximum_frames =
            frames_for_raw_envelope(&maximum, UrMessageType::SignRequest.as_str()).unwrap();
        let maximum_error = reassembly_error(&maximum_frames).unwrap();
        assert_ne!(
            maximum_error,
            ProtocolError::ClaimedMessageLength(u32::try_from(MAX_ENVELOPE_BYTES + 1).unwrap())
        );
        assert!(maximum_frames.len() <= MAX_FRAGMENT_COUNT as usize);
        assert!(
            maximum_frames
                .iter()
                .all(|frame| frame.len() <= MAX_UR_FRAGMENT_BYTES)
        );

        let mut over_maximum = vec![0_u8; MAX_ENVELOPE_BYTES + 1];
        over_maximum[..3].copy_from_slice(&[0xa1, 0x02, 0x00]);
        assert_eq!(
            reassembly_error(
                &frames_for_raw_envelope(&over_maximum, UrMessageType::SignRequest.as_str(),)
                    .unwrap(),
            )
            .unwrap(),
            ProtocolError::ClaimedMessageLength(u32::try_from(MAX_ENVELOPE_BYTES + 1).unwrap())
        );
    }

    fn snapshot(root: &Path) -> Vec<(PathBuf, Vec<u8>)> {
        let mut pending = vec![root.to_path_buf()];
        let mut files = Vec::new();
        while let Some(path) = pending.pop() {
            for entry in fs::read_dir(path).unwrap() {
                let entry = entry.unwrap();
                if entry.file_type().unwrap().is_dir() {
                    pending.push(entry.path());
                } else {
                    files.push((
                        entry.path().strip_prefix(root).unwrap().to_path_buf(),
                        fs::read(entry.path()).unwrap(),
                    ));
                }
            }
        }
        files.sort_by(|left, right| left.0.cmp(&right.0));
        files
    }

    fn snapshot_digest(snapshot: &[(PathBuf, Vec<u8>)]) -> String {
        let mut bytes = Vec::new();
        for (path, contents) in snapshot {
            let path = path.to_string_lossy();
            bytes.extend_from_slice(&(path.len() as u64).to_be_bytes());
            bytes.extend_from_slice(path.as_bytes());
            bytes.extend_from_slice(&(contents.len() as u64).to_be_bytes());
            bytes.extend_from_slice(contents);
        }
        hex::encode(sha256(&bytes))
    }

    fn current_a_file_inputs(root: &Path) -> CompanionReturnFaultInputs {
        let fixture = current_fixture(NativeProducerProfile::Ordinary).unwrap();
        let account = public_vault_material().unwrap().account_export().unwrap();
        let directory = root.join("current-a-inputs");
        fs::create_dir_all(&directory).unwrap();
        let account_path = directory.join("account-export.cbor");
        let request_path = directory.join("request.cbor");
        let response_path = directory.join("response.cbor");
        fs::write(
            &account_path,
            Message::AccountExport(account).encode().unwrap(),
        )
        .unwrap();
        fs::write(&request_path, encode_request(&fixture.request).unwrap()).unwrap();
        fs::write(&response_path, encode_response(&fixture.response).unwrap()).unwrap();
        CompanionReturnFaultInputs {
            account_export: digested_input(account_path),
            request: digested_input(request_path),
            response: digested_input(response_path),
        }
    }

    fn digested_input(path: PathBuf) -> DigestedInput {
        DigestedInput {
            sha256: sha256(&fs::read(&path).unwrap()),
            path,
        }
    }

    fn repo_path(relative: &str) -> PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../..")
            .join(relative)
    }

    fn decode_response_file(path: &Path) -> SigningResponse {
        let bytes = fs::read(path).unwrap();
        let Message::SigningResponse(response) = Message::decode_for_ur_type(
            vault_protocol::UrMessageType::SignResponse.as_str(),
            &bytes,
        )
        .unwrap() else {
            panic!("generated response has the wrong kind")
        };
        assert_eq!(
            Message::SigningResponse(response.clone()).encode().unwrap(),
            bytes
        );
        response
    }
}
