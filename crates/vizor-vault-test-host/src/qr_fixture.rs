//! Online-only QR display and independent checks of frozen synthetic messages.

use std::{fs, path::Path};

use anyhow::{Context, Result, ensure};
use qrcode::{Color, QrCode, render::svg};
use serde_json::json;
use vizor_vault_protocol::{AccountExport, Message, MessageKind, NetworkId, QrFrameEncoder};
use vizor_vault_store::native_vault::{VaultDraft, VaultMaterial};

const REQUEST: &[u8] = include_bytes!(
    "../../../fixtures/hash-domains-v1/signing-round-v1/testnet/base-ordinary-ironwood/rounds/000-request.pb"
);
const ACCOUNT: &[u8] =
    include_bytes!("../../../fixtures/hash-domains-v1/native-vault/account-export.pb");
const CURRENT_ACCOUNT: &[u8] = include_bytes!(
    "../../../fixtures/hash-domains-v1/native-producer-roundtrip/testnet-ordinary/account-export.pb"
);
const SHIELDED_ACCOUNT: &[u8] =
    include_bytes!("../../../fixtures/sapling-viewing-account/testnet-shielded-pq.pb");
const VAULT_REQUEST: &[u8] =
    include_bytes!("../../../fixtures/hash-domains-v1/native-vault/request.pb");
const ACCOUNT_FRAGMENT_DATA_BYTES: usize = 400;
const ACCOUNT_PRIMARY_FRAME_COUNT: usize = 2;
const ACCOUNT_FRAME_INTERVAL_MS: usize = 500;
const MAX_FRAGMENT_DATA_BYTES: usize = 250;
const IMMEDIATE_REQUEST_FRAGMENT_DATA_BYTES: usize = 200;
const IMMEDIATE_REQUEST_PRIMARY_FRAME_INTERVAL_MS: usize = 200;
const DEFAULT_FRAME_INTERVAL_MS: usize = 250;
const SCALE: usize = 4;
const QUIET: usize = 4;
pub fn write_fixture(destination: &Path) -> Result<()> {
    write_message(
        destination,
        REQUEST,
        MAX_FRAGMENT_DATA_BYTES,
        MessageKind::RoundRequest,
        "SigningRoundRequest",
    )
}

/// Render the frozen current round request without regenerating its PCZTs.
pub fn write_signing_round_fixture(destination: &Path) -> Result<()> {
    write_message(
        destination,
        include_bytes!(
            "../../../fixtures/hash-domains-v1/signing-round-v1/testnet/base-ordinary-ironwood/rounds/000-request.pb"
        ),
        IMMEDIATE_REQUEST_FRAGMENT_DATA_BYTES,
        MessageKind::RoundRequest,
        "SigningRoundRequest",
    )
}

pub fn write_account_fixture(destination: &Path) -> Result<()> {
    write_message(
        destination,
        ACCOUNT,
        ACCOUNT_FRAGMENT_DATA_BYTES,
        MessageKind::Account,
        "AccountExport",
    )
}

/// Write the canonical unnamed identity fixture for the public synthetic vault.
/// This is not the runtime selected-slot export: native account QR evidence
/// must independently check its selected name and exact shielded disclosure.
pub fn write_vault_compiled_account_fixture(destination: &Path) -> Result<()> {
    fs::create_dir_all(destination)?;
    fs::write(
        destination.join("compiled-account-export.pb"),
        synthetic_vault_compiled_account()?.2,
    )?;
    Ok(())
}

/// Generate the public entropy-zero BIP39 account export used by the protected
/// native-vault policy. This is a frozen synthetic acceptance
/// oracle, not a producer-seed shortcut or a live-account export.
pub fn write_vault_account_context_fixture(destination: &Path) -> Result<()> {
    write_vault_account_context_fixture_named(destination, None)
}

pub fn write_vault_account_context_fixture_named(
    destination: &Path,
    display_name: Option<&str>,
) -> Result<()> {
    let bytes = synthetic_vault_account_context_named(display_name)?;
    let message = Message::decode_for_kind(MessageKind::Account, &bytes)?;
    let fragment_bytes = bytes.len().div_ceil(ACCOUNT_PRIMARY_FRAME_COUNT);
    let mut encoder = QrFrameEncoder::for_account_multipart(&message, fragment_bytes)?;
    ensure!(
        encoder.fragment_count() == ACCOUNT_PRIMARY_FRAME_COUNT,
        "protected account fixture must match the native primary cycle"
    );
    let mut frames = Vec::with_capacity(ACCOUNT_PRIMARY_FRAME_COUNT);
    for _ in 0..ACCOUNT_PRIMARY_FRAME_COUNT {
        frames.push(encoder.next_frame()?);
    }
    write_frames(
        destination,
        frames,
        fragment_bytes,
        "AccountExport",
        ACCOUNT_FRAME_INTERVAL_MS,
    )?;
    fs::write(destination.join("account-export.pb"), bytes)?;
    Ok(())
}

/// Export deterministic public vectors for an independent companion codec.
/// This writes no spending material and does not perform account import.
pub fn write_companion_account_vectors(destination: &Path) -> Result<()> {
    let mut cases = Vec::new();
    for (name, relative, frozen) in [
        (
            "ordinary-send",
            "fixtures/native-producer-roundtrip/testnet-ordinary/account-export.pb",
            include_bytes!(
                "../../../fixtures/native-producer-roundtrip/testnet-ordinary/account-export.pb"
            )
            .as_slice(),
        ),
        (
            "native-vault",
            "fixtures/native-vault/account-export.pb",
            include_bytes!("../../../fixtures/native-vault/account-export.pb").as_slice(),
        ),
    ] {
        let bytes = if let Some(root) = std::env::var_os("VAULT_PROTOCOL_V1_STAGED_ROOT") {
            fs::read(Path::new(&root).join(relative))?
        } else {
            crate::current_account::encoded(frozen)
        };
        let message = Message::decode_for_kind(MessageKind::Account, &bytes)?;
        let Message::AccountExport(account) = &message else {
            anyhow::bail!("expected canonical account export");
        };
        ensure!(
            message.encode()? == bytes,
            "account vector is not canonical"
        );
        let mut single = QrFrameEncoder::for_account(&message)?;
        ensure!(
            single.fragment_count() == 1,
            "account exceeds single vector cap"
        );
        let frame = single.next_frame()?;
        cases.push(json!({
            "name": name,
            "envelope_hex": hex::encode(&bytes),
            "envelope_sha256": hex::encode(crate::fixture::sha256(&bytes)),
            "network_id": account.network as u8,
            "account_index": account.account_index,
            "seed_fingerprint": hex::encode(account.seed_fingerprint.as_bytes()),
            "account_commitment": hex::encode(account.account_commitment.as_bytes()),
            "kind": MessageKind::Account as u32,
            "frame": frame.as_slice(),
        }));
    }
    fs::write(
        destination,
        serde_json::to_vec_pretty(&json!({
            "schema": "vizor.offline-account-vectors.v1",
            "synthetic": true,
            "cases": cases,
        }))?,
    )?;
    Ok(())
}

pub fn write_vault_request_fixture(destination: &Path) -> Result<()> {
    let staged;
    let request = if let Some(root) = std::env::var_os("VAULT_PROTOCOL_V1_STAGED_ROOT") {
        staged = fs::read(Path::new(&root).join("fixtures/native-vault/request.pb"))?;
        staged.as_slice()
    } else {
        VAULT_REQUEST
    };
    write_message(
        destination,
        request,
        MAX_FRAGMENT_DATA_BYTES,
        MessageKind::RoundRequest,
        "SigningRoundRequest",
    )
}

pub fn write_native_producer_request_fixture(
    destination: &Path,
    profile: crate::native_producer_spend_fixture::NativeProducerProfile,
) -> Result<()> {
    let fixture = crate::native_producer_spend_fixture::validate_fixture(profile)?;
    let review = crate::spend_review::encode(
        fixture.validated.review(),
        fixture.validated.review_hash().as_bytes(),
    )?;
    write_message(
        destination,
        profile.request_bytes(),
        MAX_FRAGMENT_DATA_BYTES,
        MessageKind::RoundRequest,
        "NativeProducerSigningRequest",
    )?;
    fs::write(destination.join("review.json"), review)?;
    Ok(())
}

pub fn write_native_producer_response_fixture(
    destination: &Path,
    profile: crate::native_producer_spend_fixture::NativeProducerProfile,
    bytes: &[u8],
) -> Result<()> {
    crate::native_producer_spend_fixture::verify_response(profile, bytes)?;
    write_message(
        destination,
        bytes,
        vizor_vault_protocol::signing_limits::RESPONSE_FRAGMENT_BYTES,
        MessageKind::RoundResponse,
        "NativeProducerSigningResponse",
    )?;
    write_response_matrices(destination, bytes, "native producer response")
}

pub fn verify_native_producer_response_frames(
    path: &Path,
    profile: crate::native_producer_spend_fixture::NativeProducerProfile,
    original: &[u8],
) -> Result<()> {
    crate::native_producer_spend_fixture::verify_response(profile, original)?;
    verify_frames(path, original, 12, MessageKind::RoundResponse)
}

/// Write immutable account/request inputs and the independently derived
/// spend review for one native producer corpus case. This host fixture does
/// not authenticate, sign, prove, or finalize a transaction.
pub fn write_native_corpus_request_fixture(
    destination: &Path,
    case: crate::native_producer_corpus::NativeCorpusCase,
) -> Result<()> {
    let fixture = crate::native_producer_corpus::validate_case(case)?;
    let review = crate::spend_review::encode(
        fixture.validated.review(),
        fixture.validated.review_hash().as_bytes(),
    )?;
    let account_export = case.account_export_bytes();
    let request = case.request_bytes();
    let source_manifest = case.source_manifest();
    create_fresh_directory(destination)?;
    fs::write(destination.join("source-manifest.json"), source_manifest)?;
    fs::write(destination.join("account-export.pb"), account_export)?;
    fs::write(destination.join("request.pb"), request)?;
    fs::write(destination.join("expected-review.json"), &review)?;
    write_message(
        &destination.join("account-qr"),
        account_export,
        256,
        MessageKind::Account,
        "AccountExport",
    )?;
    write_message(
        &destination.join("request-qr"),
        request,
        MAX_FRAGMENT_DATA_BYTES,
        MessageKind::RoundRequest,
        "NativeCorpusSigningRequest",
    )?;
    fs::write(
        destination.join("manifest.json"),
        serde_json::to_vec_pretty(&json!({
            "schema": "vizor.native-corpus-ui-fixture.v1",
            "case": case.label(),
            "network": network(case.network()),
            "account_export": file_commitment(account_export),
            "request": file_commitment(request),
            "expected_review": file_commitment(&review),
            "source_manifest": file_commitment(source_manifest),
            "account_kind": MessageKind::Account as u8,
            "request_kind": MessageKind::RoundRequest as u8,
            "expected_response_kind": MessageKind::RoundResponse as u8,
            "proof_or_finalization_verified": false,
        }))?,
    )?;
    Ok(())
}

/// Verify a fresh response against the retained original PCZT, then write the
/// canonical native display frames and exact QR matrices used by app tests.
pub fn write_native_corpus_response_fixture(
    destination: &Path,
    case: crate::native_producer_corpus::NativeCorpusCase,
    response: &[u8],
) -> Result<()> {
    let signature_count = crate::native_producer_corpus::verify_case_response(case, response)?;
    create_fresh_directory(destination)?;
    fs::write(destination.join("response.pb"), response)?;
    let qr = destination.join("response-qr");
    write_message(
        &qr,
        response,
        vizor_vault_protocol::signing_limits::RESPONSE_FRAGMENT_BYTES,
        MessageKind::RoundResponse,
        "NativeCorpusSigningResponse",
    )?;
    write_response_matrices(&qr, response, "native corpus response")?;
    fs::write(
        destination.join("manifest.json"),
        serde_json::to_vec_pretty(&json!({
            "schema": "vizor.native-corpus-response-fixture.v1",
            "case": case.label(),
            "network": network(case.network()),
            "response": file_commitment(response),
            "signature_count": signature_count,
            "proof_or_finalization_verified": false,
        }))?,
    )?;
    Ok(())
}

pub fn verify_native_corpus_response_frames(
    path: &Path,
    case: crate::native_producer_corpus::NativeCorpusCase,
    response: &[u8],
) -> Result<()> {
    crate::native_producer_corpus::verify_case_response(case, response)?;
    verify_frames(path, response, 12, MessageKind::RoundResponse)
}

/// Verify platform-decoded account frames against the exact immutable account
/// export for one native producer corpus case.
pub fn verify_native_corpus_account_frames(
    path: &Path,
    case: crate::native_producer_corpus::NativeCorpusCase,
) -> Result<()> {
    let fixture = crate::native_producer_corpus::validate_case(case)?;
    ensure!(fixture.case == case, "native corpus case identity differs");
    let account_export = case.account_export_bytes();
    let Message::AccountExport(envelope) =
        Message::decode_for_kind(MessageKind::Account, account_export)?
    else {
        anyhow::bail!("expected native corpus account export");
    };
    ensure!(
        envelope.network == case.network(),
        "native corpus account network differs"
    );
    // validate_case binds these exact O+S+T bytes to the public seed and
    // cryptographically verifies the current round response.
    verify_frames(path, account_export, 6, MessageKind::Account)
}

/// Write the exact public account export, signing request and full
/// review for one immutable Immediate migration capture. This fixture proves
/// transaction effects; it does not prove the producer selected every
/// spendable note in an online wallet.
pub fn write_native_immediate_request_fixture(
    destination: &Path,
    case: crate::native_immediate_corpus::NativeImmediateCase,
) -> Result<()> {
    let fixture = crate::native_immediate_corpus::validate_case(case)?;
    let review = crate::spend_review::encode(&fixture.review, fixture.review_hash.as_bytes())?;
    let account_export = case.account_export_bytes()?;
    let request = case.request_bytes();
    create_fresh_directory(destination)?;
    fs::write(
        destination.join("source-index.json"),
        crate::native_immediate_corpus::index_bytes(),
    )?;
    fs::write(
        destination.join("cases.json"),
        crate::native_immediate_corpus::cases_bytes(),
    )?;
    fs::write(destination.join("account-export.pb"), &account_export)?;
    fs::write(destination.join("request.pb"), request)?;
    fs::write(destination.join("expected-review.json"), &review)?;
    write_message(
        &destination.join("account-qr"),
        &account_export,
        256,
        MessageKind::Account,
        "ImmediateAccountExport",
    )?;
    write_message_with_cadence(
        &destination.join("request-qr"),
        request,
        IMMEDIATE_REQUEST_FRAGMENT_DATA_BYTES,
        MessageKind::RoundRequest,
        "ImmediateSigningRequest",
        IMMEDIATE_REQUEST_PRIMARY_FRAME_INTERVAL_MS,
    )?;
    let request_primary_frame_count = QrFrameEncoder::new(
        &Message::decode_for_kind(MessageKind::RoundRequest, request)
            .context("decode native Immediate request")?,
        IMMEDIATE_REQUEST_FRAGMENT_DATA_BYTES,
    )?
    .fragment_count();
    let output = fixture
        .review
        .outputs
        .iter()
        .find(|output| output.role == vizor_vault_core::spend::OutputRole::OwnedInternal)
        .context("Immediate owned-internal output is missing")?;
    ensure!(
        fixture.review.outputs.len() == 1
            && output.amount_zat == case.migrated_zat()
            && fixture.review.external_payment_zat == 0
            && fixture.review.external_debit_zat == case.fee_zat(),
        "Immediate fixture totals differ"
    );
    fs::write(
        destination.join("manifest.json"),
        serde_json::to_vec_pretty(&json!({
            "schema": "vizor.native-immediate-ui-fixture.v1",
            "synthetic_only": true,
            "case": case.label(),
            "network": network(case.network()),
            "account_export": file_commitment(&account_export),
            "request": file_commitment(request),
            "expected_review": file_commitment(&review),
            "source_index": file_commitment(crate::native_immediate_corpus::index_bytes()),
            "cases": file_commitment(crate::native_immediate_corpus::cases_bytes()),
            "account_kind": MessageKind::Account as u8,
            "request_kind": MessageKind::RoundRequest as u8,
            "expected_response_kind": MessageKind::RoundResponse as u8,
            "request_transport": {
                "fragment_data_bytes": IMMEDIATE_REQUEST_FRAGMENT_DATA_BYTES,
                "primary_frame_interval_ms": IMMEDIATE_REQUEST_PRIMARY_FRAME_INTERVAL_MS,
                "primary_frame_count": request_primary_frame_count,
                "scope": "companion_primary_cycle_configuration",
                "camera_measurement": false,
            },
            "input_count": case.input_count(),
            "required_signature_count": fixture.review.required_signatures.len(),
            "target_amount_zat": case.migrated_zat(),
            "external_payment_zat": 0,
            "external_debit_zat": case.fee_zat(),
            "fee_zat": case.fee_zat(),
            "owned_internal_address": output.address,
            "immutable_binding": {
                "requestId": hex::encode(fixture.review.request_id),
                "requestDigest": hex::encode(fixture.review.request_digest),
                "accountCommitment": hex::encode(fixture.review.account_commitment),
                "reviewHash": hex::encode(fixture.review_hash.as_bytes()),
                "effectHash": hex::encode(fixture.effect_hash),
                "shieldedSighash": hex::encode(fixture.review.shielded_sighash),
            },
            "runtime_binding_fields": [
                "handle", "requestId", "requestDigest", "accountCommitment",
                "reviewHash", "effectHash", "shieldedSighash"
            ],
            "all_note_selection_authenticated": false,
            "proof_or_finalization_verified": false,
        }))?,
    )?;
    Ok(())
}

pub fn write_native_immediate_response_fixture(
    destination: &Path,
    case: crate::native_immediate_corpus::NativeImmediateCase,
    response: &[u8],
) -> Result<()> {
    let signature_count = crate::native_immediate_corpus::verify_case_response(case, response)?;
    create_fresh_directory(destination)?;
    fs::write(destination.join("response.pb"), response)?;
    let qr = destination.join("response-qr");
    write_message(
        &qr,
        response,
        vizor_vault_protocol::signing_limits::RESPONSE_FRAGMENT_BYTES,
        MessageKind::RoundResponse,
        "ImmediateSigningResponse",
    )?;
    write_response_matrices(&qr, response, "native Immediate response")?;
    fs::write(
        destination.join("manifest.json"),
        serde_json::to_vec_pretty(&json!({
            "schema": "vizor.native-immediate-response-fixture.v1",
            "case": case.label(),
            "network": network(case.network()),
            "response": file_commitment(response),
            "signature_count": signature_count,
            "proof_or_finalization_verified": false,
        }))?,
    )?;
    Ok(())
}

pub fn verify_native_immediate_response_frames(
    path: &Path,
    case: crate::native_immediate_corpus::NativeImmediateCase,
    response: &[u8],
) -> Result<()> {
    crate::native_immediate_corpus::verify_case_response(case, response)?;
    verify_frames(path, response, 12, MessageKind::RoundResponse)
}

pub fn verify_native_immediate_account_frames(
    path: &Path,
    case: crate::native_immediate_corpus::NativeImmediateCase,
) -> Result<()> {
    let account_export = case.account_export_bytes()?;
    let Message::AccountExport(envelope) =
        Message::decode_for_kind(MessageKind::Account, &account_export)?
    else {
        anyhow::bail!("expected native Immediate account export");
    };
    ensure!(
        envelope.network == case.network(),
        "native Immediate account identity differs"
    );
    verify_account_export_frames(path, &account_export)
}

pub fn write_response_fixture(destination: &Path, bytes: &[u8]) -> Result<()> {
    ensure!(bytes.len() <= 1536, "response exceeds display input bound");
    let message = Message::decode_for_kind(MessageKind::RoundResponse, bytes)?;
    ensure!(
        matches!(message, Message::SigningRoundResponse(_)),
        "expected signing response"
    );
    ensure!(message.encode()? == bytes, "response must be canonical");
    write_message(
        destination,
        bytes,
        256,
        MessageKind::RoundResponse,
        "SigningRoundResponse",
    )
}

/// Match the native response display and its QR geometry.
pub fn write_shared_response_fixture(destination: &Path, bytes: &[u8]) -> Result<()> {
    crate::shared_spend_fixture::verify_response(bytes)?;
    write_message(
        destination,
        bytes,
        vizor_vault_protocol::signing_limits::RESPONSE_FRAGMENT_BYTES,
        MessageKind::RoundResponse,
        "SigningRoundResponse",
    )?;
    write_response_matrices(destination, bytes, "shared response")
}

fn write_response_matrices(destination: &Path, bytes: &[u8], label: &str) -> Result<()> {
    let message = Message::decode_for_kind(MessageKind::RoundResponse, bytes)?;
    let mut encoder = QrFrameEncoder::new(
        &message,
        vizor_vault_protocol::signing_limits::RESPONSE_FRAGMENT_BYTES,
    )?;
    let count = encoder.fragment_count();
    ensure!(count <= 12, "{label} exceeds native frame bound");
    let frames = (0..count)
        .map(|index| {
            let fragment = encoder.next_frame()?;
            let code = crate::binary_qr::render(&fragment)?;
            let size = code.width();
            ensure!(size <= 117, "{label} exceeds native matrix bound");
            let modules: String = code
                .into_colors()
                .into_iter()
                .map(|color| if color == Color::Dark { '1' } else { '0' })
                .collect();
            Ok(json!({"index": index, "count": count, "size": size, "modules": modules}))
        })
        .collect::<Result<Vec<_>>>()?;
    fs::write(
        destination.join("expected-matrices.json"),
        serde_json::to_vec_pretty(&json!({"version": 1, "frames": frames}))?,
    )?;
    Ok(())
}

pub fn verify_shared_response_frames(path: &Path, original: &[u8]) -> Result<()> {
    crate::shared_spend_fixture::verify_response(original)?;
    verify_frames(path, original, 12, MessageKind::RoundResponse)
}

/// Verify the macOS-decoded QR frames against the exact synthetic account
/// export attached by RunnerTests. The explicit checks keep the semantic
/// account binding visible at this independent host boundary.
pub fn verify_account_export_frames(path: &Path, original: &[u8]) -> Result<()> {
    ensure!(
        !original.is_empty() && original.len() <= 2 * 1024,
        "account export exceeds bound"
    );
    let message = Message::decode_for_kind(MessageKind::Account, original)
        .context("decode account export")?;
    ensure!(
        message.encode_zeroizing()?.as_slice() == original,
        "account export is not canonical"
    );
    let Message::AccountExport(envelope) = &message else {
        anyhow::bail!("expected account export");
    };
    vizor_vault_core::AccountContext::from_account_export(envelope)
        .context("validate paired viewing components")?;
    let base = Message::AccountExport(envelope.clone());
    let base_bytes = base
        .encode_zeroizing()
        .context("encode canonical base account")?;
    ensure!(
        matches!(
            Message::decode_for_kind(MessageKind::Account, &base_bytes)?,
            Message::AccountExport(_)
        ),
        "account export is not canonical"
    );
    verify_frames(path, original, 8, MessageKind::Account)?;
    println!(
        "Verified every native account QR frame and exact canonical account identity (synthetic host only)."
    );
    Ok(())
}

/// Verify the actual platform-decoded transport against the one known public
/// protected-vault account export. Supplying a different, otherwise valid
/// account export as the expected value is deliberately rejected.
pub fn verify_vault_account_context_frames(path: &Path, expected: &[u8]) -> Result<()> {
    verify_vault_account_context_frames_named(path, expected, None)
}

pub fn verify_vault_account_context_frames_named(
    path: &Path,
    expected: &[u8],
    display_name: Option<&str>,
) -> Result<()> {
    let known = synthetic_vault_account_context_named(display_name)?;
    ensure!(
        expected == known.as_slice(),
        "expected account PROTOBUF differs from the public entropy-zero protected-vault context"
    );
    verify_account_export_frames(path, &known)
}

#[cfg(test)]
fn synthetic_vault_account_context() -> Result<zeroize::Zeroizing<Vec<u8>>> {
    synthetic_vault_account_context_named(None)
}

fn synthetic_vault_account_context_named(
    display_name: Option<&str>,
) -> Result<zeroize::Zeroizing<Vec<u8>>> {
    let material = synthetic_vault_material()?;
    let mut paired_account = material
        .account_export()
        .map_err(|_| anyhow::anyhow!("derive public account export"))?;
    if let Some(name) = display_name {
        paired_account = paired_account
            .with_display_name(Some(name.to_owned()))
            .map_err(|_| anyhow::anyhow!("attach public account export display name"))?;
    }
    Ok(Message::AccountExport(paired_account).encode_zeroizing()?)
}

fn synthetic_vault_material() -> Result<VaultMaterial> {
    // BIP39 256-bit entropy zero with an empty passphrase. The final index is
    // its checksum-bearing 24th word. This fixture controls no funds.
    let mut words = [0_u16; 24];
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(&words, NetworkId::Testnet)
        .map_err(|_| anyhow::anyhow!("restore public BIP39 vault fixture"))?;

    draft
        .complete_restore()
        .map_err(|_| anyhow::anyhow!("confirm public BIP39 vault fixture"))
}

#[cfg(test)]
fn foreign_synthetic_vault_account_context() -> Result<zeroize::Zeroizing<Vec<u8>>> {
    use sha2::{Digest, Sha256};

    let entropy = [1_u8; 32];
    let checksum = Sha256::digest(entropy);
    let mut entropy_and_checksum = [0_u8; 33];
    entropy_and_checksum[..32].copy_from_slice(&entropy);
    entropy_and_checksum[32] = checksum[0];
    let words: [u16; 24] = std::array::from_fn(|word| {
        let mut value = 0_u16;
        for bit in 0..11 {
            let offset = word * 11 + bit;
            value = (value << 1)
                | u16::from((entropy_and_checksum[offset / 8] >> (7 - offset % 8)) & 1);
        }
        value
    });
    let draft = VaultDraft::restore_for_network(&words, NetworkId::Testnet)
        .map_err(|_| anyhow::anyhow!("restore foreign public BIP39 vault fixture"))?;

    let material = draft
        .complete_restore()
        .map_err(|_| anyhow::anyhow!("confirm foreign public BIP39 vault fixture"))?;
    let account = material
        .account_export()
        .map_err(|_| anyhow::anyhow!("derive foreign public account export"))?;
    Ok(Message::AccountExport(account).encode_zeroizing()?)
}

fn synthetic_vault_compiled_account()
-> Result<(VaultMaterial, AccountExport, zeroize::Zeroizing<Vec<u8>>)> {
    let material = synthetic_vault_material()?;
    let compiled = material
        .account_export()
        .map_err(|_| anyhow::anyhow!("derive public protected-vault account"))?;
    let staged;
    let canonical = if let Some(root) = std::env::var_os("VAULT_PROTOCOL_V1_STAGED_ROOT") {
        staged = fs::read(Path::new(&root).join("fixtures/native-vault/account-export.pb"))?;
        staged.as_slice()
    } else {
        CURRENT_ACCOUNT
    };
    let Message::AccountExport(frozen) = Message::decode_for_kind(MessageKind::Account, canonical)?
    else {
        anyhow::bail!("protected-vault fixture is not an account message");
    };
    ensure!(
        compiled.display_name.is_none()
            && compiled.pq_keys.is_none()
            && compiled.shielded_pq_keys.is_some()
            && compiled.same_account_and_fingerprint(&frozen)
            && SHIELDED_ACCOUNT.len() == canonical.len() + 144
            && SHIELDED_ACCOUNT.starts_with(canonical)
            && Message::AccountExport(compiled.clone())
                .encode_zeroizing()?
                .as_slice()
                == SHIELDED_ACCOUNT,
        "public BIP39 projection differs from the canonical current fixture"
    );
    let bytes = Message::AccountExport(compiled.clone()).encode_zeroizing()?;
    let Message::AccountExport(decoded) = Message::decode_for_kind(MessageKind::Account, &bytes)?
    else {
        anyhow::bail!("compiled protected-vault fixture is not an account message");
    };
    ensure!(
        decoded == compiled && Message::AccountExport(decoded).encode_zeroizing()? == bytes,
        "compiled protected-vault fixture is not canonical"
    );
    Ok((material, compiled, bytes))
}

fn create_fresh_directory(destination: &Path) -> Result<()> {
    ensure!(
        !destination.exists(),
        "destination already exists: {}",
        destination.display()
    );
    fs::create_dir_all(destination)?;
    Ok(())
}

fn file_commitment(bytes: &[u8]) -> serde_json::Value {
    json!({
        "bytes": bytes.len(),
        "sha256": hex::encode(crate::fixture::sha256(bytes)),
    })
}

fn network(value: NetworkId) -> &'static str {
    match value {
        NetworkId::Mainnet => "mainnet",
        NetworkId::Testnet => "testnet",
    }
}

fn write_message(
    destination: &Path,
    bytes: &[u8],
    fragment_bytes: usize,
    message_kind: MessageKind,
    kind: &str,
) -> Result<()> {
    write_message_with_cadence(
        destination,
        bytes,
        fragment_bytes,
        message_kind,
        kind,
        DEFAULT_FRAME_INTERVAL_MS,
    )
}

fn write_message_with_cadence(
    destination: &Path,
    bytes: &[u8],
    fragment_bytes: usize,
    message_kind: MessageKind,
    kind: &str,
    frame_interval_ms: usize,
) -> Result<()> {
    let message =
        Message::decode_for_kind(message_kind, bytes).context("decode frozen synthetic message")?;
    let mut encoder = QrFrameEncoder::new(&message, fragment_bytes)?;
    let count = encoder.fragment_count();
    let mut frames = Vec::with_capacity(count);
    for _ in 0..count {
        frames.push(encoder.next_frame()?);
    }
    write_frames(destination, frames, fragment_bytes, kind, frame_interval_ms)
}

fn write_frames(
    destination: &Path,
    frames: Vec<zeroize::Zeroizing<Vec<u8>>>,
    fragment_bytes: usize,
    kind: &str,
    frame_interval_ms: usize,
) -> Result<()> {
    let count = frames.len();
    let mut images = Vec::with_capacity(count);
    fs::create_dir_all(destination)?;
    for (index, fragment) in frames.iter().enumerate() {
        let code = crate::binary_qr::render(fragment)?;
        let image = code
            .render::<svg::Color>()
            .dark_color(svg::Color("#000000"))
            .light_color(svg::Color("#ffffff"))
            .quiet_zone(true)
            .module_dimensions(SCALE as u32, SCALE as u32)
            .build();
        let file = format!("frame-{index:03}");
        fs::write(destination.join(format!("{file}.svg")), &image)?;
        fs::write(destination.join(format!("{file}.pgm")), raster(&code))?;
        images.push(image);
    }
    fs::write(
        destination.join("frames.json"),
        serde_json::to_vec(&json!({
            "synthetic": true, "message": kind, "maxFragmentDataBytes": fragment_bytes,
            "cadenceMs": frame_interval_ms, "quietZoneModules": QUIET, "moduleScale": SCALE,
            "frames": frames,
        }))?,
    )?;
    let data = serde_json::to_string(&images)?;
    let html = format!(
        r##"<!doctype html>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'">
<title>Synthetic QR request</title>
<style>body{{font:16px system-ui;max-width:760px;margin:24px auto;padding:0 16px;background:#fff;color:#000}}#qr{{max-width:640px}}svg{{width:100%;height:auto;shape-rendering:crispEdges}}button{{font:inherit;padding:8px 16px}}</style>
<h1>Synthetic QR request</h1>
<p>Frozen test account only. No signing or funds. Scan with the offline review prototype.</p>
<div id="qr"></div><p id="status"></p><button id="pause">Pause</button>
<script>
const frames={data}; let index=0, paused=false;
function draw(){{document.getElementById('qr').innerHTML=frames[index];document.getElementById('status').textContent=`Frame ${{index+1}} / ${{frames.length}} · {frame_interval_ms} ms`;}}
document.getElementById('pause').onclick=()=>{{paused=!paused;document.getElementById('pause').textContent=paused?'Resume':'Pause';}};
document.addEventListener('visibilitychange',()=>{{if(document.hidden){{paused=true;document.getElementById('pause').textContent='Resume';}}}});
draw();setInterval(()=>{{if(!paused&&!document.hidden){{index=(index+1)%frames.length;draw();}}}},{frame_interval_ms});
</script>"##
    );
    fs::write(destination.join("index.html"), html)?;
    println!(
        "Wrote {count} synthetic QR frames and local display to {}",
        destination.display()
    );
    Ok(())
}

pub fn verify_account_frames(path: &Path) -> Result<()> {
    verify_frames(path, ACCOUNT, 1, MessageKind::Account)
}

pub fn verify_vault_request_frames(path: &Path) -> Result<()> {
    verify_frames(path, VAULT_REQUEST, 128, MessageKind::RoundRequest)
}

pub fn verify_response_frames(path: &Path, original: &[u8]) -> Result<()> {
    ensure!(
        original.len() <= 1536,
        "response exceeds display input bound"
    );
    ensure!(
        matches!(
            Message::decode_for_kind(MessageKind::RoundResponse, original)?,
            Message::SigningRoundResponse(_)
        ),
        "expected signing response"
    );
    verify_frames(path, original, 6, MessageKind::RoundResponse)
}

fn verify_frames(
    path: &Path,
    original: &[u8],
    maximum_frames: usize,
    message_kind: MessageKind,
) -> Result<()> {
    use std::{io::Read, time::Duration};
    use vizor_vault_protocol::{QrReassembler, ReceiveStatus};
    #[derive(serde::Deserialize)]
    struct FrameReport {
        frames: Vec<zeroize::Zeroizing<Vec<u8>>>,
    }
    let mut bytes = zeroize::Zeroizing::new(Vec::new());
    fs::File::open(path)?
        .take(96 * 1024 + 1)
        .read_to_end(&mut bytes)?;
    ensure!(bytes.len() <= 96 * 1024, "frame report exceeds bound");
    let FrameReport { frames } =
        serde_json::from_slice(&bytes).map_err(|_| anyhow::anyhow!("invalid frame report"))?;
    ensure!(
        !frames.is_empty() && frames.len() <= maximum_frames,
        "invalid frame count"
    );
    let mut receiver = QrReassembler::new_for(message_kind);
    let mut complete = false;
    for (index, frame) in frames.iter().enumerate() {
        ensure!(
            frame.len() <= vizor_vault_protocol::MAX_QR_FRAME_BYTES,
            "decoded fragment exceeds bound"
        );
        if let ReceiveStatus::Complete(message) = receiver.receive(frame, Duration::ZERO)? {
            ensure!(
                index + 1 == frames.len(),
                "unexpected frames after completion"
            );
            ensure!(
                message.encode_zeroizing()?.as_slice() == original,
                "decoded message differs from original public fixture"
            );
            complete = true;
        }
    }
    ensure!(complete, "QR did not complete");
    println!(
        "Verified QR frames against the exact original public PROTOBUF; companion and camera remain unverified."
    );
    Ok(())
}

fn raster(code: &QrCode) -> Vec<u8> {
    let modules = code.width();
    let width = (modules + 2 * QUIET) * SCALE;
    let mut image = format!("P5\n{width} {width}\n255\n").into_bytes();
    for y in 0..width {
        for x in 0..width {
            let mx = x / SCALE;
            let my = y / SCALE;
            let dark = mx >= QUIET
                && my >= QUIET
                && mx < modules + QUIET
                && my < modules + QUIET
                && code[(mx - QUIET, my - QUIET)] == Color::Dark;
            image.push(if dark { 0 } else { 255 });
        }
    }
    image
}

#[cfg(test)]
mod tests;
