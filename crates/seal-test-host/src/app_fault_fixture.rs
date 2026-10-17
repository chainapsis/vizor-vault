//! Deterministic public fixtures for app-level signer and Companion fault tests.
//!
//! The typed cases use current native-producer context request profiles. The
//! external-Sapling profile is the app-positive input; the owned-internal-
//! Sapling profile remains an SDK-valid mutation source whose request shape is
//! refused by the public Companion as `unsupportedRecipient`.
//! The two envelope-size cases intentionally bypass `Message`: they exercise
//! the native UR decoder's public byte-envelope boundary, not transaction
//! finalization or PCZT effect verification.

use std::{
    fs,
    path::{Path, PathBuf},
    time::Duration,
};

use anyhow::{Context, Result, bail, ensure};
use seal_core::{
    AccountContext,
    spend_v2::{SpendPolicyV2, preflight_context_spend_v2},
};
use seal_protocol::{
    AccountCommitment, ContextSigningRequest, ContextSigningResponse, Error as ProtocolError,
    MAX_CUMULATIVE_UR_BYTES, MAX_ENVELOPE_BYTES, MAX_FRAGMENT_COUNT, MAX_FRAGMENT_DATA_BYTES,
    MAX_UR_FRAGMENT_BYTES, Message, NetworkId, ReceiveStatus, UrReassembler,
};
use seal_test_host::{
    fixture::sha256,
    native_producer_spend_fixture::{
        NativeProducerProfile, NativeProducerRequest, validate_fixture, verify_response,
    },
};
use serde_json::{Value, json};

const FRAGMENT_DATA_BYTES: usize = 800;
const APP_FRAME_BYTES: usize = 2_048;
const APP_FRAMES_JSON_BYTES: usize = 96 * 1_024;

struct CurrentFixture {
    profile: NativeProducerProfile,
    request: ContextSigningRequest,
    response: ContextSigningResponse,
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
    let a = current_fixture(NativeProducerProfile::V5ExternalSapling)?;
    let b = current_fixture(NativeProducerProfile::V5OwnedInternalSapling)?;

    verify_response(a.profile, &encode_response(&a.response)?)?;
    verify_response(b.profile, &encode_response(&b.response)?)?;

    let mut signer_cases = Vec::new();
    let a_request = encode_request(&a.request)?;
    signer_cases.push(write_case(
        destination,
        "signer",
        "valid-current-request",
        &a_request,
        frames_for_message(&Message::ContextSigningRequest(a.request.clone()))?,
        Some(10),
        "ContextSigningRequest",
        "accepted",
        "accepted-current-testnet-platform-e2e",
        false,
        json!({
            "profile": a.profile.label(),
            "validation": "seal_core::preflight_context_spend_v2(...).validate(account)",
        }),
    )?);

    let wrong_account = ContextSigningRequest::new(
        a.request.request_id,
        a.request.network,
        AccountCommitment::new([0xa5; 32]),
        a.request.review_context_commitment,
        a.request.pczt().to_vec(),
    )?;
    let wrong_account_error = preflight_context_spend_v2(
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
        frames_for_message(&Message::ContextSigningRequest(wrong_account))?,
        Some(10),
        "ContextSigningRequest",
        "rejected",
        "rejected",
        false,
        json!({
            "expectedStage": "seal_core context validation",
            "observedError": wrong_account_error.to_string(),
        }),
    )?);

    let wrong_network = ContextSigningRequest::new(
        a.request.request_id,
        NetworkId::Mainnet,
        a.request.account_commitment,
        a.request.review_context_commitment,
        a.request.pczt().to_vec(),
    )?;
    let wrong_network_error = preflight_context_spend_v2(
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
        frames_for_message(&Message::ContextSigningRequest(wrong_network))?,
        Some(10),
        "ContextSigningRequest",
        "rejected",
        "rejected",
        false,
        json!({
            "expectedStage": "seal_core context preflight",
            "observedError": wrong_network_error.to_string(),
        }),
    )?);

    let malformed = vec![0x82, 0x01, 0x18, 0xfe];
    let malformed_frames = frames_for_raw_envelope(&malformed)?;
    let malformed_error = reassembly_error(&malformed_frames)?;
    ensure!(
        malformed_error == ProtocolError::UnsupportedMessageKind(254),
        "malformed envelope failed unexpectedly: {malformed_error:?}"
    );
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
    maximum[..4].copy_from_slice(&[0x82, 0x01, 0x18, 0xff]);
    let maximum_frames = frames_for_raw_envelope(&maximum)?;
    let maximum_error = reassembly_error(&maximum_frames)?;
    ensure!(
        maximum_error == ProtocolError::UnsupportedMessageKind(255),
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
    over_maximum[..4].copy_from_slice(&[0x82, 0x01, 0x18, 0xff]);
    let over_maximum_frames = frames_for_raw_envelope(&over_maximum)?;
    let over_maximum_error = reassembly_error(&over_maximum_frames)?;
    ensure!(
        over_maximum_error == ProtocolError::InvalidUrBytesCbor,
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
        "rejected-after-complete-reassembly",
        "not-admitted-through-static-app-fixture",
        true,
        json!({
            "expectedStage": "seal_protocol UR bytes-envelope decode",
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
        "sdk-valid-mutation-source-response-b",
        &b_response,
        b.profile,
        "sdk-valid-mutation-source",
        "refused-unsupportedRecipient",
        json!({
            "requestProfile": b.profile.label(),
            "productRefusal": "unsupportedRecipient",
        }),
    )?);

    let wrong_request_error = verify_response(a.profile, &b_response)
        .expect_err("response for request B unexpectedly verified against request A");
    companion_cases.push(write_case(
        destination,
        "companion",
        "wrong-request-response",
        &b_response,
        frames_for_message(&Message::ContextSigningResponse(b.response.clone()))?,
        Some(11),
        "ContextSigningResponse",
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
    let foreign_signature_error = verify_response(a.profile, &foreign_signature_bytes)
        .expect_err("foreign signature unexpectedly verified");
    companion_cases.push(write_case(
        destination,
        "companion",
        "foreign-signature-response",
        &foreign_signature_bytes,
        frames_for_message(&Message::ContextSigningResponse(foreign_signature))?,
        Some(11),
        "ContextSigningResponse",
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
    let substituted_digest_error = verify_response(a.profile, &substituted_digest_bytes)
        .expect_err("substituted request digest unexpectedly verified");
    companion_cases.push(write_case(
        destination,
        "companion",
        "request-digest-substitution",
        &substituted_digest_bytes,
        frames_for_message(&Message::ContextSigningResponse(substituted_digest))?,
        Some(11),
        "ContextSigningResponse",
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
    let substituted_review_error = verify_response(a.profile, &substituted_review_bytes)
        .expect_err("substituted review hash unexpectedly verified");
    companion_cases.push(write_case(
        destination,
        "companion",
        "review-hash-substitution",
        &substituted_review_bytes,
        frames_for_message(&Message::ContextSigningResponse(substituted_review))?,
        Some(11),
        "ContextSigningResponse",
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
        frames_for_message(&Message::ContextSigningResponse(a.response.clone()))?,
        Some(11),
        "ContextSigningResponse",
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
        source_directory.join("account-pairing-a.cbor"),
        a.profile.pairing_bytes(),
    )?;
    fs::write(
        source_directory.join("account-pairing-b.cbor"),
        b.profile.pairing_bytes(),
    )?;

    let manifest = json!({
        "schema": "vizor.app-fault-fixtures.v2",
        "synthetic": true,
        "publicTestMaterialOnly": true,
        "protocol": {
            "contextSigningRequestKind": 10,
            "contextSigningResponseKind": 11,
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
                    "role": "sdk-valid-mutation-source",
                    "productAdmission": "refused-unsupportedRecipient",
                },
            ],
            "requestA": source_file("source/request-a.cbor", &a_request),
            "requestB": source_file("source/request-b.cbor", &b_request),
            "responseA": source_file("source/response-a.cbor", &a_response),
            "responseB": source_file("source/response-b.cbor", &b_response),
            "accountPairingA": source_file(
                "source/account-pairing-a.cbor",
                a.profile.pairing_bytes(),
            ),
            "accountPairingB": source_file(
                "source/account-pairing-b.cbor",
                b.profile.pairing_bytes(),
            ),
        },
        "coverage": {
            "signerBoundary": signer_cases,
            "companionBoundary": companion_cases,
            "duplicateSemantics": "same one-use operation handle callback; identical bytes for a fresh operation remain valid",
            "finalEffectSubstitutionCovered": false,
            "finalEffectSubstitutionReason": "ContextSigningResponse has no final PCZT or effect field; a native finalizer seam is required",
            "nativeOriginalPcztMutationCovered": false,
        },
    });
    fs::write(
        destination.join("manifest.json"),
        serde_json::to_vec_pretty(&manifest)?,
    )?;
    Ok(())
}

fn current_fixture(profile: NativeProducerProfile) -> Result<CurrentFixture> {
    let fixture = validate_fixture(profile)?;
    let NativeProducerRequest::Context(request) = fixture.request else {
        bail!("{} is not a current context request", profile.label());
    };
    let response_bytes = frozen_response(profile)?;
    verify_response(profile, response_bytes)?;
    let Message::ContextSigningResponse(response) = Message::decode(response_bytes)? else {
        bail!("{} frozen response has the wrong kind", profile.label());
    };
    let pairing = match Message::decode(profile.pairing_bytes())? {
        Message::AccountPairingEnvelopeV1(pairing) => pairing,
        _ => bail!("{} pairing has the wrong kind", profile.label()),
    };
    let account = AccountContext::from_pairing_envelope(&pairing)?;
    Ok(CurrentFixture {
        profile,
        request,
        response,
        account,
    })
}

fn frozen_response(profile: NativeProducerProfile) -> Result<&'static [u8]> {
    match profile {
        NativeProducerProfile::V5ExternalSapling => Ok(include_bytes!(
            "../../../fixtures/native-vault-producer-proofs/v5-external-sapling/response.cbor"
        )),
        NativeProducerProfile::V5OwnedInternalSapling => Ok(include_bytes!(
            "../../../fixtures/native-vault-producer-proofs/v5-owned-internal-sapling/response.cbor"
        )),
        NativeProducerProfile::MaximumNoChange => {
            bail!("legacy maximum profile is outside the current context fixture")
        }
    }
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
    verify_response(profile, payload)?;
    let message = Message::decode(payload)?;
    let Message::ContextSigningResponse(response) = message else {
        bail!("{name} is not a context response");
    };
    write_case(
        destination,
        "companion",
        name,
        payload,
        frames_for_message(&Message::ContextSigningResponse(response))?,
        Some(11),
        "ContextSigningResponse",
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
    message_kind: Option<u8>,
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
        "messageKind": message_kind,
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

fn encode_request(request: &ContextSigningRequest) -> Result<Vec<u8>> {
    Ok(Message::ContextSigningRequest(request.clone()).encode()?)
}

fn encode_response(response: &ContextSigningResponse) -> Result<Vec<u8>> {
    Ok(Message::ContextSigningResponse(response.clone()).encode()?)
}

fn frames_for_message(message: &Message) -> Result<Vec<String>> {
    frames_for_raw_envelope(&message.encode()?)
}

fn frames_for_raw_envelope(envelope: &[u8]) -> Result<Vec<String>> {
    let payload = cbor_byte_string(envelope)?;
    if payload.len() <= FRAGMENT_DATA_BYTES {
        return Ok(vec![ur::encode(&payload, seal_protocol::UR_TYPE)]);
    }
    let mut encoder = ur::Encoder::new(&payload, FRAGMENT_DATA_BYTES, seal_protocol::UR_TYPE)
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

fn cbor_byte_string(bytes: &[u8]) -> Result<Vec<u8>> {
    let length = bytes.len();
    let mut encoded = Vec::with_capacity(length + 5);
    match length {
        0..=23 => encoded.push(0x40 | length as u8),
        24..=0xff => encoded.extend_from_slice(&[0x58, length as u8]),
        0x100..=0xffff => {
            encoded.push(0x59);
            encoded.extend_from_slice(&(length as u16).to_be_bytes());
        }
        _ if u32::try_from(length).is_ok() => {
            encoded.push(0x5a);
            encoded.extend_from_slice(&(length as u32).to_be_bytes());
        }
        _ => bail!("fixture envelope is too large for canonical CBOR"),
    }
    encoded.extend_from_slice(bytes);
    Ok(encoded)
}

fn reassembly_error(frames: &[String]) -> Result<ProtocolError> {
    let mut reassembler = UrReassembler::new();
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

        let manifest: Value =
            serde_json::from_slice(&fs::read(first.join("manifest.json")).unwrap()).unwrap();
        assert_eq!(manifest["schema"], "vizor.app-fault-fixtures.v2");
        assert_eq!(
            manifest["source"]["profileRoles"][0]["role"],
            "current-testnet-platform-e2e-positive"
        );
        assert_eq!(
            manifest["source"]["profileRoles"][1]["role"],
            "sdk-valid-mutation-source"
        );
        assert_eq!(
            manifest["source"]["profileRoles"][1]["productAdmission"],
            "refused-unsupportedRecipient"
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
        assert_eq!(companion[1]["name"], "sdk-valid-mutation-source-response-b");
        assert_eq!(companion[1]["expectation"], "sdk-valid-mutation-source");
        assert_eq!(
            companion[1]["productAdmission"],
            "refused-unsupportedRecipient"
        );
        for case in signer.iter().chain(companion) {
            assert!(case.get("appQrTransportEligible").is_some());
            assert!(case.get("appQrEligible").is_none());
            assert!(case.get("productAdmission").is_some());
        }
        assert!(write_fixtures(&first).is_err());
    }

    #[test]
    fn raw_envelope_boundaries_reach_the_intended_terminal_errors() {
        let malformed = vec![0x82, 0x01, 0x18, 0xfe];
        assert_eq!(
            reassembly_error(&frames_for_raw_envelope(&malformed).unwrap()).unwrap(),
            ProtocolError::UnsupportedMessageKind(254)
        );

        let mut maximum = vec![0_u8; MAX_ENVELOPE_BYTES];
        maximum[..4].copy_from_slice(&[0x82, 0x01, 0x18, 0xff]);
        let maximum_frames = frames_for_raw_envelope(&maximum).unwrap();
        assert_eq!(
            reassembly_error(&maximum_frames).unwrap(),
            ProtocolError::UnsupportedMessageKind(255)
        );
        assert!(maximum_frames.len() <= MAX_FRAGMENT_COUNT as usize);
        assert!(
            maximum_frames
                .iter()
                .all(|frame| frame.len() <= MAX_UR_FRAGMENT_BYTES)
        );

        let mut over_maximum = vec![0_u8; MAX_ENVELOPE_BYTES + 1];
        over_maximum[..4].copy_from_slice(&[0x82, 0x01, 0x18, 0xff]);
        assert_eq!(
            reassembly_error(&frames_for_raw_envelope(&over_maximum).unwrap()).unwrap(),
            ProtocolError::InvalidUrBytesCbor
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
}
