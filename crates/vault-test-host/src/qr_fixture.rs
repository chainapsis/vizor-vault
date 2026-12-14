//! Online-only QR display and independent checks of frozen synthetic messages.

use std::{fs, path::Path};

use anyhow::{Context, Result, ensure};
use qrcode::{Color, EcLevel, QrCode, render::svg};
use serde_json::json;
use vault_protocol::{AccountExport, Message, NetworkId, UrFragmentEncoder, UrMessageType};
use vault_store::native_vault::{VaultDraft, VaultMaterial};

const REQUEST: &[u8] = include_bytes!(
    "../../../fixtures/signing-round-v1/testnet/base-ordinary-ironwood/rounds/000-request.cbor"
);
const ACCOUNT: &[u8] = include_bytes!("../../../fixtures/native-vault/account-export.cbor");
const CURRENT_ACCOUNT: &[u8] =
    include_bytes!("../../../fixtures/sapling-viewing-account/testnet-account.cbor");
const VAULT_REQUEST: &[u8] = include_bytes!("../../../fixtures/native-vault/request.cbor");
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
        UrMessageType::RoundRequest,
        "SigningRoundRequest",
    )
}

/// Render the frozen current round request without regenerating its PCZTs.
pub fn write_signing_round_fixture(destination: &Path) -> Result<()> {
    write_message(
        destination,
        include_bytes!(
            "../../../fixtures/signing-round-v1/testnet/base-ordinary-ironwood/rounds/000-request.cbor"
        ),
        IMMEDIATE_REQUEST_FRAGMENT_DATA_BYTES,
        UrMessageType::RoundRequest,
        "SigningRoundRequest",
    )
}

pub fn write_account_fixture(destination: &Path) -> Result<()> {
    write_message(
        destination,
        ACCOUNT,
        ACCOUNT_FRAGMENT_DATA_BYTES,
        UrMessageType::Account,
        "AccountExport",
    )
}

/// Write the canonical unnamed identity fixture for the public synthetic vault.
/// This is not the runtime selected-slot export: native account QR evidence
/// must independently check its selected name and exact six-key plain map.
pub fn write_vault_compiled_account_fixture(destination: &Path) -> Result<()> {
    fs::create_dir_all(destination)?;
    fs::write(
        destination.join("compiled-account-export.cbor"),
        synthetic_vault_compiled_account()?.2,
    )?;
    Ok(())
}

/// Generate the public entropy-zero BIP39 account export used by the protected
/// native-vault policy. This is a frozen synthetic acceptance
/// oracle, not a producer-seed shortcut or a live-account export.
pub fn write_vault_account_context_fixture(destination: &Path) -> Result<()> {
    let bytes = synthetic_vault_account_context()?;
    let message = Message::decode_for_ur_type(UrMessageType::Account.as_str(), &bytes)?;
    let fragment_bytes = bytes.len().div_ceil(ACCOUNT_PRIMARY_FRAME_COUNT);
    let mut encoder = UrFragmentEncoder::for_account_multipart(&message, fragment_bytes)?;
    ensure!(
        encoder.fragment_count() == ACCOUNT_PRIMARY_FRAME_COUNT,
        "protected account fixture must match the native primary cycle"
    );
    let mut frames = Vec::with_capacity(ACCOUNT_PRIMARY_FRAME_COUNT);
    for _ in 0..ACCOUNT_PRIMARY_FRAME_COUNT {
        frames.push(encoder.next_fragment()?.to_ascii_uppercase());
    }
    write_frames(
        destination,
        frames,
        fragment_bytes,
        "AccountExport",
        ACCOUNT_FRAME_INTERVAL_MS,
    )?;
    fs::write(destination.join("account-export.cbor"), bytes)?;
    Ok(())
}

/// Export deterministic public vectors for an independent companion codec.
/// This writes no spending material and does not perform account import.
pub fn write_companion_account_vectors(destination: &Path) -> Result<()> {
    let mut cases = Vec::new();
    for (name, relative, frozen) in [
        (
            "ordinary-send",
            "fixtures/native-producer-roundtrip/testnet-ordinary/account-export.cbor",
            include_bytes!(
                "../../../fixtures/native-producer-roundtrip/testnet-ordinary/account-export.cbor"
            )
            .as_slice(),
        ),
        (
            "native-vault",
            "fixtures/native-vault/account-export.cbor",
            ACCOUNT,
        ),
    ] {
        let bytes = if let Some(root) = std::env::var_os("VAULT_PROTOCOL_V1_STAGED_ROOT") {
            fs::read(Path::new(&root).join(relative))?
        } else {
            frozen.to_vec()
        };
        let message = Message::decode_for_ur_type(UrMessageType::Account.as_str(), &bytes)?;
        let Message::AccountExport(account) = &message else {
            anyhow::bail!("expected canonical account export");
        };
        ensure!(
            message.encode()? == bytes,
            "account vector is not canonical"
        );
        let mut single = UrFragmentEncoder::for_account(&message)?;
        ensure!(
            single.fragment_count() == 1,
            "account exceeds single vector cap"
        );
        let single_ur = single.next_fragment()?;
        cases.push(json!({
            "name": name,
            "envelope_hex": hex::encode(&bytes),
            "envelope_sha256": hex::encode(crate::fixture::sha256(&bytes)),
            "network_id": account.network as u8,
            "account_index": account.account_index,
            "seed_fingerprint": hex::encode(account.seed_fingerprint.as_bytes()),
            "account_commitment": hex::encode(account.account_commitment.as_bytes()),
            "ur_type": UrMessageType::Account.as_str(),
            "single_ur": single_ur,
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

fn vault_request_bytes() -> Result<Vec<u8>> {
    if let Some(root) = std::env::var_os("VAULT_PROTOCOL_V1_STAGED_ROOT") {
        return Ok(fs::read(
            Path::new(&root).join("fixtures/native-vault/request.cbor"),
        )?);
    }
    let manifest: serde_json::Value = serde_json::from_slice(include_bytes!(
        "../../../fixtures/native-vault/manifest.json"
    ))?;
    ensure!(
        manifest["files"]["request.cbor"] == hex::encode(crate::fixture::sha256(VAULT_REQUEST))
    );
    Ok(crate::round_fixture::retained_public_request(VAULT_REQUEST).encode()?)
}

pub fn write_vault_request_fixture(destination: &Path) -> Result<()> {
    let request = vault_request_bytes()?;
    write_message(
        destination,
        &request,
        MAX_FRAGMENT_DATA_BYTES,
        UrMessageType::RoundRequest,
        "SigningRoundRequest",
    )?;
    fs::write(destination.join("request.cbor"), request)?;
    Ok(())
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
        UrMessageType::RoundRequest,
        "NativeProducerSigningRequest",
    )?;
    fs::write(destination.join("request.cbor"), profile.request_bytes())?;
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
        400,
        UrMessageType::RoundResponse,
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
    verify_frames(path, original, 12, UrMessageType::RoundResponse)
}

/// Write immutable account/request inputs and the independently derived
/// schema-2 review for one native producer corpus case. This host fixture does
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
    fs::write(destination.join("account-export.cbor"), account_export)?;
    fs::write(destination.join("request.cbor"), request)?;
    fs::write(destination.join("expected-review.json"), &review)?;
    write_message(
        &destination.join("account-qr"),
        account_export,
        256,
        UrMessageType::Account,
        "AccountExport",
    )?;
    write_message(
        &destination.join("request-qr"),
        request,
        MAX_FRAGMENT_DATA_BYTES,
        UrMessageType::RoundRequest,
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
            "account_ur_type": UrMessageType::Account.as_str(),
            "request_ur_type": UrMessageType::RoundRequest.as_str(),
            "expected_response_ur_type": UrMessageType::RoundResponse.as_str(),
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
    fs::write(destination.join("response.cbor"), response)?;
    let qr = destination.join("response-qr");
    write_message(
        &qr,
        response,
        400,
        UrMessageType::RoundResponse,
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
    verify_frames(path, response, 12, UrMessageType::RoundResponse)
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
        Message::decode_for_ur_type(UrMessageType::Account.as_str(), account_export)?
    else {
        anyhow::bail!("expected native corpus account export");
    };
    ensure!(
        envelope.network == case.network(),
        "native corpus account network differs"
    );
    // validate_case binds these exact O+S+T bytes to the public seed and
    // cryptographically verifies the current round response.
    verify_frames(path, account_export, 6, UrMessageType::Account)
}

/// Write the exact public account export, signing request and full schema-2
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
    fs::write(destination.join("account-export.cbor"), &account_export)?;
    fs::write(destination.join("request.cbor"), request)?;
    fs::write(destination.join("expected-review.json"), &review)?;
    write_message(
        &destination.join("account-qr"),
        &account_export,
        256,
        UrMessageType::Account,
        "ImmediateAccountExport",
    )?;
    write_message_with_cadence(
        &destination.join("request-qr"),
        request,
        IMMEDIATE_REQUEST_FRAGMENT_DATA_BYTES,
        UrMessageType::RoundRequest,
        "ImmediateSigningRequest",
        IMMEDIATE_REQUEST_PRIMARY_FRAME_INTERVAL_MS,
    )?;
    let request_primary_frame_count = UrFragmentEncoder::new(
        &Message::decode_for_ur_type(UrMessageType::RoundRequest.as_str(), request)
            .context("decode native Immediate request")?,
        IMMEDIATE_REQUEST_FRAGMENT_DATA_BYTES,
    )?
    .fragment_count();
    let output = fixture
        .review
        .outputs
        .iter()
        .find(|output| output.role == vault_core::spend::OutputRole::OwnedInternal)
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
            "account_ur_type": UrMessageType::Account.as_str(),
            "request_ur_type": UrMessageType::RoundRequest.as_str(),
            "expected_response_ur_type": UrMessageType::RoundResponse.as_str(),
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
    fs::write(destination.join("response.cbor"), response)?;
    let qr = destination.join("response-qr");
    write_message(
        &qr,
        response,
        400,
        UrMessageType::RoundResponse,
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
    verify_frames(path, response, 12, UrMessageType::RoundResponse)
}

pub fn verify_native_immediate_account_frames(
    path: &Path,
    case: crate::native_immediate_corpus::NativeImmediateCase,
) -> Result<()> {
    let account_export = case.account_export_bytes()?;
    let Message::AccountExport(envelope) =
        Message::decode_for_ur_type(UrMessageType::Account.as_str(), &account_export)?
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
    let message = Message::decode_for_ur_type(UrMessageType::RoundResponse.as_str(), bytes)?;
    ensure!(
        matches!(message, Message::SigningRoundResponse(_)),
        "expected signing response"
    );
    ensure!(message.encode()? == bytes, "response must be canonical");
    write_message(
        destination,
        bytes,
        256,
        UrMessageType::RoundResponse,
        "SigningRoundResponse",
    )
}

/// Pieces of 400 bytes. A receiver accepts any size.
pub fn write_shared_response_fixture(destination: &Path, bytes: &[u8]) -> Result<()> {
    crate::shared_spend_fixture::verify_response(bytes)?;
    write_message(
        destination,
        bytes,
        400,
        UrMessageType::RoundResponse,
        "SigningRoundResponse",
    )?;
    write_response_matrices(destination, bytes, "shared response")
}

fn write_response_matrices(destination: &Path, bytes: &[u8], label: &str) -> Result<()> {
    let message = Message::decode_for_ur_type(UrMessageType::RoundResponse.as_str(), bytes)?;
    let mut encoder = UrFragmentEncoder::new(&message, 400)?;
    let count = encoder.fragment_count();
    ensure!(count <= 12, "{label} exceeds native frame bound");
    let frames = (0..count)
        .map(|index| {
            let fragment = encoder.next_fragment()?;
            let code = QrCode::with_error_correction_level(fragment.as_bytes(), EcLevel::M)?;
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
    verify_frames(path, original, 12, UrMessageType::RoundResponse)
}

/// Verify the macOS-decoded QR frames against the exact synthetic account
/// export attached by RunnerTests. The explicit checks keep the semantic
/// account binding visible at this independent host boundary.
pub fn verify_account_export_frames(path: &Path, original: &[u8]) -> Result<()> {
    ensure!(
        !original.is_empty() && original.len() <= 2 * 1024,
        "account export exceeds bound"
    );
    let message = Message::decode_for_ur_type(UrMessageType::Account.as_str(), original)
        .context("decode account export")?;
    ensure!(
        message.encode()? == original,
        "account export is not canonical"
    );
    let Message::AccountExport(envelope) = &message else {
        anyhow::bail!("expected account export");
    };
    vault_core::AccountContext::from_account_export(envelope)
        .context("validate paired viewing components")?;
    let base = Message::AccountExport(envelope.clone());
    let base_bytes = base.encode().context("encode canonical base account")?;
    ensure!(
        matches!(
            Message::decode_for_ur_type(UrMessageType::Account.as_str(), &base_bytes)?,
            Message::AccountExport(_)
        ),
        "account export is not canonical"
    );
    verify_frames(path, original, 8, UrMessageType::Account)?;
    println!(
        "Verified every native account QR frame and exact canonical account identity (synthetic host only)."
    );
    Ok(())
}

/// Verify the actual platform-decoded transport against the one known public
/// protected-vault account export. Supplying a different, otherwise valid
/// account export as the expected value is deliberately rejected.
pub fn verify_vault_account_context_frames(path: &Path, expected: &[u8]) -> Result<()> {
    let known = synthetic_vault_account_context()?;
    ensure!(
        expected == known,
        "expected account CBOR differs from the public entropy-zero protected-vault context"
    );
    verify_account_export_frames(path, &known)
}

fn synthetic_vault_account_context() -> Result<Vec<u8>> {
    let material = synthetic_vault_material()?;
    let paired_account = material
        .account_export()
        .map_err(|_| anyhow::anyhow!("derive public account export"))?;
    Ok(Message::AccountExport(paired_account).encode()?)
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
fn foreign_synthetic_vault_account_context() -> Result<Vec<u8>> {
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
    Ok(Message::AccountExport(account).encode()?)
}

fn synthetic_vault_compiled_account() -> Result<(VaultMaterial, AccountExport, Vec<u8>)> {
    let material = synthetic_vault_material()?;
    let compiled = material
        .account_export()
        .map_err(|_| anyhow::anyhow!("derive public protected-vault account"))?;
    let staged;
    let canonical = if let Some(root) = std::env::var_os("VAULT_PROTOCOL_V1_STAGED_ROOT") {
        staged = fs::read(Path::new(&root).join("fixtures/native-vault/account-export.cbor"))?;
        staged.as_slice()
    } else {
        CURRENT_ACCOUNT
    };
    let Message::AccountExport(frozen) =
        Message::decode_for_ur_type(UrMessageType::Account.as_str(), canonical)?
    else {
        anyhow::bail!("protected-vault fixture is not an account message");
    };
    ensure!(
        compiled.display_name.is_none()
            && compiled.pq_keys.is_none()
            && compiled == frozen
            && Message::AccountExport(compiled.clone())
                .encode()?
                .as_slice()
                == canonical,
        "public BIP39 projection differs from the canonical current fixture"
    );
    let bytes = Message::AccountExport(compiled.clone()).encode()?;
    let Message::AccountExport(decoded) =
        Message::decode_for_ur_type(UrMessageType::Account.as_str(), &bytes)?
    else {
        anyhow::bail!("compiled protected-vault fixture is not an account message");
    };
    ensure!(
        decoded == compiled && Message::AccountExport(decoded).encode()? == bytes,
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
    ur_type: UrMessageType,
    kind: &str,
) -> Result<()> {
    write_message_with_cadence(
        destination,
        bytes,
        fragment_bytes,
        ur_type,
        kind,
        DEFAULT_FRAME_INTERVAL_MS,
    )
}

fn write_message_with_cadence(
    destination: &Path,
    bytes: &[u8],
    fragment_bytes: usize,
    ur_type: UrMessageType,
    kind: &str,
    frame_interval_ms: usize,
) -> Result<()> {
    let message = Message::decode_for_ur_type(ur_type.as_str(), bytes)
        .context("decode frozen synthetic message")?;
    let mut encoder = UrFragmentEncoder::new(&message, fragment_bytes)?;
    let count = encoder.fragment_count();
    let mut frames = Vec::with_capacity(count);
    for _ in 0..count {
        frames.push(encoder.next_fragment()?);
    }
    write_frames(destination, frames, fragment_bytes, kind, frame_interval_ms)
}

fn write_frames(
    destination: &Path,
    frames: Vec<String>,
    fragment_bytes: usize,
    kind: &str,
    frame_interval_ms: usize,
) -> Result<()> {
    let count = frames.len();
    let mut images = Vec::with_capacity(count);
    fs::create_dir_all(destination)?;
    for (index, fragment) in frames.iter().enumerate() {
        let code = QrCode::with_error_correction_level(fragment.as_bytes(), EcLevel::M)?;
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
        serde_json::to_vec_pretty(&json!({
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
    verify_frames(path, ACCOUNT, 1, UrMessageType::Account)
}

pub fn verify_vault_request_frames(path: &Path) -> Result<()> {
    verify_frames(
        path,
        &vault_request_bytes()?,
        128,
        UrMessageType::RoundRequest,
    )
}

pub fn verify_response_frames(path: &Path, original: &[u8]) -> Result<()> {
    ensure!(
        original.len() <= 1536,
        "response exceeds display input bound"
    );
    ensure!(
        matches!(
            Message::decode_for_ur_type(UrMessageType::RoundResponse.as_str(), original)?,
            Message::SigningRoundResponse(_)
        ),
        "expected signing response"
    );
    verify_frames(path, original, 6, UrMessageType::RoundResponse)
}

fn verify_frames(
    path: &Path,
    original: &[u8],
    maximum_frames: usize,
    ur_type: UrMessageType,
) -> Result<()> {
    use std::{io::Read, time::Duration};
    use vault_protocol::{ReceiveStatus, UrReassembler};
    let mut bytes = Vec::new();
    fs::File::open(path)?
        .take(96 * 1024 + 1)
        .read_to_end(&mut bytes)?;
    ensure!(bytes.len() <= 96 * 1024, "frame report exceeds bound");
    let report: serde_json::Value = serde_json::from_slice(&bytes)?;
    let frames = report["frames"]
        .as_array()
        .context("missing decoded frames")?;
    ensure!(
        !frames.is_empty() && frames.len() <= maximum_frames,
        "invalid frame count"
    );
    let mut receiver = UrReassembler::new_for(ur_type);
    let mut complete = false;
    for (index, frame) in frames.iter().enumerate() {
        let frame = frame.as_str().context("invalid decoded fragment")?;
        ensure!(frame.len() <= 2048, "decoded fragment exceeds bound");
        // Native matrices encode uppercase QR text. Raster verification checks
        // that exact text; UR reassembly consumes its case-insensitive form.
        if let ReceiveStatus::Complete(message) =
            receiver.receive(&frame.to_ascii_lowercase(), Duration::ZERO)?
        {
            ensure!(
                index + 1 == frames.len(),
                "unexpected frames after completion"
            );
            ensure!(
                message.encode()? == original,
                "decoded message differs from original public fixture"
            );
            complete = true;
        }
    }
    ensure!(complete, "QR did not complete");
    println!(
        "Verified QR frames against the exact original public CBOR; companion and camera remain unverified."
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
mod tests {
    use super::*;
    use std::time::Duration;
    use vault_protocol::{ReceiveStatus, UrReassembler};

    const REVIEW_KEYS: [&str; 26] = [
        "account_commitment",
        "action_counts",
        "change_index_unusual",
        "consensus_branch_id",
        "conventional_fee_zat",
        "effect_hash",
        "expiry_height",
        "external_debit_zat",
        "external_payment_zat",
        "fee_above_standard",
        "fee_overpay_zat",
        "fee_zat",
        "inputs",
        "network",
        "opaque_zero_outputs",
        "outputs",
        "pool_balances",
        "request_digest",
        "request_id",
        "required_signatures",
        "resource_usage",
        "review_hash",
        "schema_version",
        "scope",
        "shielded_sighash",
        "transaction_version",
    ];

    #[test]
    fn signing_round_qr_fixture_preserves_the_frozen_request() {
        let directory = tempfile::tempdir().unwrap();
        write_signing_round_fixture(directory.path()).unwrap();
        let value: serde_json::Value =
            serde_json::from_slice(&fs::read(directory.path().join("frames.json")).unwrap())
                .unwrap();
        assert_eq!(value["message"], "SigningRoundRequest");
        assert_eq!(value["maxFragmentDataBytes"], 200);
        let mut decoder = UrReassembler::new_for(UrMessageType::RoundRequest);
        let mut complete = None;
        for (index, frame) in value["frames"].as_array().unwrap().iter().enumerate() {
            let fragment = frame.as_str().unwrap();
            assert!(fragment.starts_with("ur:vv-round-request/"));
            if let ReceiveStatus::Complete(message) = decoder
                .receive(fragment, Duration::from_millis(index as u64))
                .unwrap()
            {
                complete = Some(message);
            }
        }
        assert_eq!(
            complete.unwrap().encode().unwrap(),
            include_bytes!(
                "../../../fixtures/signing-round-v1/testnet/base-ordinary-ironwood/rounds/000-request.cbor"
            )
        );
    }

    #[test]
    fn companion_account_vectors_reproduce_both_public_accounts() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("account-vectors.json");
        write_companion_account_vectors(&path).unwrap();
        let actual = fs::read(&path).unwrap();
        assert_eq!(
            actual,
            include_bytes!("../../../fixtures/companion-account/vectors.json")
        );
        let document: serde_json::Value = serde_json::from_slice(&actual).unwrap();
        assert_eq!(document["synthetic"], true);
        let cases = document["cases"].as_array().unwrap();
        assert_eq!(cases.len(), 2);
        for (case, original) in cases.iter().zip([
            include_bytes!(
                "../../../fixtures/native-producer-roundtrip/testnet-ordinary/account-export.cbor"
            )
            .as_slice(),
            ACCOUNT,
        ]) {
            assert_eq!(
                hex::decode(case["envelope_hex"].as_str().unwrap()).unwrap(),
                original
            );
            assert_eq!(
                case["envelope_sha256"],
                hex::encode(crate::fixture::sha256(original))
            );
            assert_eq!(case["ur_type"], UrMessageType::Account.as_str());
            assert!(case.get("fragment_data_bytes").is_none());
            assert!(case.get("primary_frames").is_none());
            assert!(case.get("fountain_frames").is_none());
            let single_ur = case["single_ur"].as_str().unwrap();
            assert_eq!(
                vault_protocol::ur_message_type(single_ur),
                UrMessageType::Account
            );
            let mut receiver = UrReassembler::new_for(UrMessageType::Account);
            let ReceiveStatus::Complete(message) =
                receiver.receive(single_ur, Duration::ZERO).unwrap()
            else {
                panic!("single account UR must complete immediately")
            };
            assert_eq!(message.encode().unwrap(), original);
        }
    }

    #[test]
    fn native_producer_profiles_include_the_review_bound_to_the_exact_request() {
        use crate::native_producer_spend_fixture::{NativeProducerProfile, validate_fixture};

        for profile in NativeProducerProfile::ALL {
            let directory = tempfile::tempdir().unwrap();
            write_native_producer_request_fixture(directory.path(), profile).unwrap();
            let review: serde_json::Value =
                serde_json::from_slice(&fs::read(directory.path().join("review.json")).unwrap())
                    .unwrap();
            let fixture = validate_fixture(profile).unwrap();
            assert_eq!(review["schema_version"], 3);
            assert_eq!(
                review["request_digest"],
                hex::encode(fixture.validated.request_digest().as_bytes())
            );
            assert_eq!(
                review["review_hash"],
                hex::encode(fixture.validated.review_hash().as_bytes())
            );
            assert_eq!(
                review["required_signatures"].as_array().unwrap().len(),
                fixture.validated.required_signatures().len()
            );
            verify_frames(
                &directory.path().join("frames.json"),
                profile.request_bytes(),
                128,
                UrMessageType::RoundRequest,
            )
            .unwrap();
        }
    }

    #[test]
    fn native_corpus_request_fixtures_cover_all_eight_exact_inputs_and_reviews() {
        use crate::native_producer_corpus::{NativeCorpusCase, validate_case};

        let root = tempfile::tempdir().unwrap();
        for case in NativeCorpusCase::ALL {
            let destination = root.path().join(case.label());
            write_native_corpus_request_fixture(&destination, case)
                .unwrap_or_else(|error| panic!("{}: {error:#}", case.label()));
            assert_eq!(
                fs::read(destination.join("account-export.cbor")).unwrap(),
                case.account_export_bytes()
            );
            assert_eq!(
                fs::read(destination.join("request.cbor")).unwrap(),
                case.request_bytes()
            );
            assert_eq!(
                fs::read(destination.join("source-manifest.json")).unwrap(),
                case.source_manifest()
            );
            verify_native_corpus_account_frames(&destination.join("account-qr/frames.json"), case)
                .unwrap();
            verify_frames(
                &destination.join("request-qr/frames.json"),
                case.request_bytes(),
                128,
                UrMessageType::RoundRequest,
            )
            .unwrap();
            let review_bytes = fs::read(destination.join("expected-review.json")).unwrap();
            assert!(review_bytes.len() <= 128 * 1024);
            let review: serde_json::Value = serde_json::from_slice(&review_bytes).unwrap();
            let keys = review
                .as_object()
                .unwrap()
                .keys()
                .map(String::as_str)
                .collect::<Vec<_>>();
            assert_eq!(keys, REVIEW_KEYS);
            let validated = validate_case(case).unwrap();
            assert_eq!(review["schema_version"], 3);
            assert_eq!(review["network"], network(case.network()));
            assert_eq!(
                review["review_hash"],
                hex::encode(validated.validated.review_hash().as_bytes())
            );
            assert_eq!(review["scope"], json!({"kind": "single"}));

            let manifest: serde_json::Value =
                serde_json::from_slice(&fs::read(destination.join("manifest.json")).unwrap())
                    .unwrap();
            assert_eq!(manifest["case"], case.label());
            assert_eq!(manifest["network"], network(case.network()));
            assert!(manifest.get("source").is_none());
            assert_eq!(manifest["proof_or_finalization_verified"], false);
            assert!(write_native_corpus_request_fixture(&destination, case).is_err());
        }
    }

    #[test]
    fn native_corpus_response_fixtures_verify_authorization_and_exact_transport() {
        use crate::native_producer_corpus::NativeCorpusCase;

        let root = tempfile::tempdir().unwrap();
        for case in NativeCorpusCase::ALL {
            let destination = root.path().join(case.label());
            write_native_corpus_response_fixture(&destination, case, case.response_bytes())
                .unwrap_or_else(|error| panic!("{}: {error:#}", case.label()));
            assert_eq!(
                fs::read(destination.join("response.cbor")).unwrap(),
                case.response_bytes()
            );
            let frames = destination.join("response-qr/frames.json");
            verify_native_corpus_response_frames(&frames, case, case.response_bytes()).unwrap();
            let matrices: serde_json::Value = serde_json::from_slice(
                &fs::read(destination.join("response-qr/expected-matrices.json")).unwrap(),
            )
            .unwrap();
            let entries = matrices["frames"].as_array().unwrap();
            assert!(!entries.is_empty() && entries.len() <= 12);
            for (index, entry) in entries.iter().enumerate() {
                let size = entry["size"].as_u64().unwrap() as usize;
                assert!(size <= 117);
                assert_eq!(entry["index"], index);
                assert_eq!(entry["count"], entries.len());
                let modules = entry["modules"].as_str().unwrap();
                assert_eq!(modules.len(), size * size);
                assert!(modules.bytes().all(|byte| matches!(byte, b'0' | b'1')));
            }
            assert!(
                write_native_corpus_response_fixture(&destination, case, case.response_bytes())
                    .is_err()
            );
        }
    }

    #[test]
    fn native_corpus_response_transport_rejects_case_substitution() {
        use crate::native_producer_corpus::NativeCorpusCase;

        let case = NativeCorpusCase::MainnetOrdinary;
        let directory = tempfile::tempdir().unwrap();
        let destination = directory.path().join("response");
        write_native_corpus_response_fixture(&destination, case, case.response_bytes()).unwrap();
        assert!(
            verify_native_corpus_response_frames(
                &destination.join("response-qr/frames.json"),
                NativeCorpusCase::MainnetSelfPayment,
                case.response_bytes(),
            )
            .is_err()
        );
    }

    #[test]
    fn native_corpus_account_transport_accepts_exact_mainnet_and_testnet_cases() {
        use crate::native_producer_corpus::NativeCorpusCase;

        let root = tempfile::tempdir().unwrap();
        for case in [
            NativeCorpusCase::TestnetMaximumNoChange,
            NativeCorpusCase::MainnetOrdinary,
        ] {
            let destination = root.path().join(case.label());
            write_message(
                &destination,
                case.account_export_bytes(),
                256,
                UrMessageType::Account,
                "AccountExport",
            )
            .unwrap();
            verify_native_corpus_account_frames(&destination.join("frames.json"), case)
                .unwrap_or_else(|error| panic!("{}: {error:#}", case.label()));
        }
    }

    #[test]
    fn native_corpus_account_transport_rejects_substitution_and_bad_frames() {
        use crate::native_producer_corpus::NativeCorpusCase;

        let mainnet = NativeCorpusCase::MainnetOrdinary;
        let directory = tempfile::tempdir().unwrap();
        let account = directory.path().join("account");
        write_message(
            &account,
            mainnet.account_export_bytes(),
            256,
            UrMessageType::Account,
            "AccountExport",
        )
        .unwrap();
        let frames = account.join("frames.json");
        assert!(
            verify_native_corpus_account_frames(&frames, NativeCorpusCase::TestnetMaximumNoChange,)
                .is_err()
        );

        let wrong_message = directory.path().join("wrong-message");
        write_message(
            &wrong_message,
            mainnet.request_bytes(),
            250,
            UrMessageType::RoundRequest,
            "SigningRoundRequest",
        )
        .unwrap();
        assert!(
            verify_native_corpus_account_frames(&wrong_message.join("frames.json"), mainnet)
                .is_err()
        );

        let report: serde_json::Value =
            serde_json::from_slice(&fs::read(&frames).unwrap()).unwrap();
        let mut incomplete = report.clone();
        incomplete["frames"].as_array_mut().unwrap().pop();
        fs::write(&frames, serde_json::to_vec(&incomplete).unwrap()).unwrap();
        assert!(verify_native_corpus_account_frames(&frames, mainnet).is_err());

        fs::write(&frames, b"{\"frames\":[7]}").unwrap();
        assert!(verify_native_corpus_account_frames(&frames, mainnet).is_err());
    }

    #[test]
    fn native_immediate_request_fixtures_bind_all_four_effects_and_full_reviews() {
        use crate::native_immediate_corpus::{NativeImmediateCase, validate_case};

        let root = tempfile::tempdir().unwrap();
        for case in NativeImmediateCase::ALL {
            let destination = root.path().join(case.label());
            write_native_immediate_request_fixture(&destination, case)
                .unwrap_or_else(|error| panic!("{}: {error:#}", case.label()));
            assert_eq!(
                fs::read(destination.join("request.cbor")).unwrap(),
                case.request_bytes()
            );
            assert_eq!(
                fs::read(destination.join("account-export.cbor")).unwrap(),
                case.account_export_bytes().unwrap()
            );
            verify_native_immediate_account_frames(
                &destination.join("account-qr/frames.json"),
                case,
            )
            .unwrap();
            verify_frames(
                &destination.join("request-qr/frames.json"),
                case.request_bytes(),
                128,
                UrMessageType::RoundRequest,
            )
            .unwrap();
            let request_frames: serde_json::Value = serde_json::from_slice(
                &fs::read(destination.join("request-qr/frames.json")).unwrap(),
            )
            .unwrap();
            let expected_primary_frames = match case.input_count() {
                // Independent framing adds 152 bytes to the pinned single PCZT.
                3 => 22,
                17 => 105,
                count => panic!("unexpected Immediate input count: {count}"),
            };
            let expected_bytes = match case {
                NativeImmediateCase::MainnetThree => 4_349,
                NativeImmediateCase::TestnetThree => 4_348,
                NativeImmediateCase::MainnetSeventeen => 20_827,
                NativeImmediateCase::TestnetSeventeen => 20_826,
            };
            assert_eq!(case.request_bytes().len(), expected_bytes);
            assert_eq!(
                expected_bytes.div_ceil(IMMEDIATE_REQUEST_FRAGMENT_DATA_BYTES),
                expected_primary_frames
            );
            assert_eq!(
                request_frames["maxFragmentDataBytes"],
                IMMEDIATE_REQUEST_FRAGMENT_DATA_BYTES
            );
            assert_eq!(
                request_frames["cadenceMs"],
                IMMEDIATE_REQUEST_PRIMARY_FRAME_INTERVAL_MS
            );
            assert_eq!(
                request_frames["frames"].as_array().unwrap().len(),
                expected_primary_frames
            );

            let review: serde_json::Value = serde_json::from_slice(
                &fs::read(destination.join("expected-review.json")).unwrap(),
            )
            .unwrap();
            assert_eq!(
                review
                    .as_object()
                    .unwrap()
                    .keys()
                    .map(String::as_str)
                    .collect::<Vec<_>>(),
                REVIEW_KEYS
            );
            let validated = validate_case(case).unwrap();
            assert_eq!(review["network"], network(case.network()));
            assert_eq!(review["external_payment_zat"], 0);
            assert_eq!(review["external_debit_zat"], case.fee_zat());
            assert_eq!(review["fee_zat"], case.fee_zat());
            assert_eq!(review["outputs"].as_array().unwrap().len(), 1);
            assert_eq!(review["outputs"][0]["role"], "owned_internal");
            assert_eq!(review["outputs"][0]["amount_zat"], case.migrated_zat());
            assert_eq!(
                review["outputs"][0]["address"],
                validated.review.outputs[0].address
            );
            assert_eq!(
                review["required_signatures"].as_array().unwrap().len(),
                case.input_count()
            );

            let manifest: serde_json::Value =
                serde_json::from_slice(&fs::read(destination.join("manifest.json")).unwrap())
                    .unwrap();
            assert_eq!(manifest["synthetic_only"], true);
            assert!(manifest.get("source").is_none());
            assert_eq!(manifest["target_amount_zat"], case.migrated_zat());
            assert_eq!(manifest["external_payment_zat"], 0);
            assert_eq!(
                manifest["request_transport"]["fragment_data_bytes"],
                IMMEDIATE_REQUEST_FRAGMENT_DATA_BYTES
            );
            assert_eq!(
                manifest["request_transport"]["primary_frame_interval_ms"],
                IMMEDIATE_REQUEST_PRIMARY_FRAME_INTERVAL_MS
            );
            assert_eq!(
                manifest["request_transport"]["primary_frame_count"],
                expected_primary_frames
            );
            assert_eq!(
                manifest["request_transport"]["scope"],
                "companion_primary_cycle_configuration"
            );
            assert_eq!(manifest["request_transport"]["camera_measurement"], false);
            assert_eq!(manifest["all_note_selection_authenticated"], false);
            assert_eq!(manifest["proof_or_finalization_verified"], false);
            assert_eq!(
                manifest["immutable_binding"]["reviewHash"],
                hex::encode(validated.review_hash.as_bytes())
            );
            assert!(write_native_immediate_request_fixture(&destination, case).is_err());
        }
        assert!(
            verify_native_immediate_account_frames(
                &root.path().join("main-immediate-3/account-qr/frames.json"),
                NativeImmediateCase::TestnetThree,
            )
            .is_err()
        );
    }

    #[test]
    fn native_immediate_response_fixtures_bind_case_signatures_and_transport() {
        use crate::native_immediate_corpus::NativeImmediateCase;

        let root = tempfile::tempdir().unwrap();
        for case in NativeImmediateCase::ALL {
            let destination = root.path().join(case.label());
            write_native_immediate_response_fixture(&destination, case, case.response_bytes())
                .unwrap_or_else(|error| panic!("{}: {error:#}", case.label()));
            assert_eq!(
                fs::read(destination.join("response.cbor")).unwrap(),
                case.response_bytes()
            );
            verify_native_immediate_response_frames(
                &destination.join("response-qr/frames.json"),
                case,
                case.response_bytes(),
            )
            .unwrap();
            let manifest: serde_json::Value =
                serde_json::from_slice(&fs::read(destination.join("manifest.json")).unwrap())
                    .unwrap();
            assert_eq!(manifest["signature_count"], case.input_count());
            assert_eq!(manifest["proof_or_finalization_verified"], false);
        }

        assert!(
            verify_native_immediate_response_frames(
                &root.path().join("main-immediate-3/response-qr/frames.json"),
                NativeImmediateCase::TestnetThree,
                NativeImmediateCase::MainnetThree.response_bytes(),
            )
            .is_err()
        );
    }

    #[test]
    fn generated_frames_reassemble_exact_frozen_request_and_have_white_quiet_zone() {
        let destination = tempfile::tempdir().unwrap();
        write_fixture(destination.path()).unwrap();
        let manifest: serde_json::Value =
            serde_json::from_slice(&fs::read(destination.path().join("frames.json")).unwrap())
                .unwrap();
        assert_eq!(manifest["maxFragmentDataBytes"], MAX_FRAGMENT_DATA_BYTES);
        assert_eq!(manifest["cadenceMs"], DEFAULT_FRAME_INTERVAL_MS);
        let frames = manifest["frames"].as_array().unwrap();
        assert!(frames.len() > 1);
        let mut receiver = UrReassembler::new_for(UrMessageType::RoundRequest);
        for (index, frame) in frames.iter().enumerate() {
            let frame = frame.as_str().unwrap();
            let status = receiver.receive(frame, Duration::ZERO).unwrap();
            if index + 1 == frames.len() {
                let ReceiveStatus::Complete(message) = status else {
                    panic!("not complete")
                };
                assert_eq!(message.encode().unwrap(), REQUEST);
            }
            let code = QrCode::with_error_correction_level(frame.as_bytes(), EcLevel::M).unwrap();
            let pgm = fs::read(destination.path().join(format!("frame-{index:03}.pgm"))).unwrap();
            let width = (code.width() + 2 * QUIET) * SCALE;
            let header = format!("P5\n{width} {width}\n255\n");
            assert!(pgm.starts_with(header.as_bytes()));
            let pixels = &pgm[header.len()..];
            assert_eq!(pixels.len(), width * width);
            for y in 0..width {
                for x in 0..width {
                    let pixel = pixels[y * width + x];
                    assert!(pixel == 0 || pixel == 255);
                    if x < QUIET * SCALE
                        || y < QUIET * SCALE
                        || x >= width - QUIET * SCALE
                        || y >= width - QUIET * SCALE
                    {
                        assert_eq!(pixel, 255);
                    }
                }
            }
        }
    }

    #[test]
    fn account_verifier_requires_exact_original_account_and_complete_bounded_frames() {
        let directory = tempfile::tempdir().unwrap();
        write_account_fixture(directory.path()).unwrap();
        let path = directory.path().join("frames.json");
        let manifest: serde_json::Value =
            serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        assert_eq!(
            manifest["maxFragmentDataBytes"],
            ACCOUNT_FRAGMENT_DATA_BYTES
        );
        assert_eq!(manifest["frames"].as_array().unwrap().len(), 1);
        verify_account_frames(&path).unwrap();
        let mut manifest = manifest;
        manifest["frames"].as_array_mut().unwrap().pop();
        fs::write(&path, serde_json::to_vec(&manifest).unwrap()).unwrap();
        assert!(verify_account_frames(&path).is_err());
        write_fixture(directory.path()).unwrap();
        assert!(verify_account_frames(&path).is_err());
        fs::write(&path, vec![0; 96 * 1024 + 1]).unwrap();
        assert!(verify_account_frames(&path).is_err());
    }

    #[test]
    fn vault_request_frames_require_the_original_vault_account_request() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("frames.json");
        write_vault_request_fixture(directory.path()).unwrap();
        verify_vault_request_frames(&path).unwrap();
        assert!(verify_account_frames(&path).is_err());
        let mut manifest: serde_json::Value =
            serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        manifest["frames"].as_array_mut().unwrap().pop();
        fs::write(&path, serde_json::to_vec(&manifest).unwrap()).unwrap();
        assert!(verify_vault_request_frames(&path).is_err());
        write_fixture(directory.path()).unwrap();
        assert!(verify_vault_request_frames(&path).is_err());
        fs::write(&path, vec![0; 96 * 1024 + 1]).unwrap();
        assert!(verify_vault_request_frames(&path).is_err());
    }

    #[test]
    fn response_frames_require_exact_canonical_complete_response() {
        let original = include_bytes!("../../../fixtures/native-vault/response.cbor");
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("frames.json");
        write_response_fixture(directory.path(), original).unwrap();
        verify_response_frames(&path, original).unwrap();
        assert!(
            verify_response_frames(
                &path,
                include_bytes!(
                    "../../../fixtures/native-producer-roundtrip/testnet-ordinary/response.cbor"
                )
            )
            .is_err()
        );
        assert!(verify_response_frames(&path, ACCOUNT).is_err());
        assert!(write_response_fixture(directory.path(), ACCOUNT).is_err());
        assert!(write_response_fixture(directory.path(), &vec![0; 1537]).is_err());
        let mut report: serde_json::Value =
            serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        let extra = report["frames"][0].clone();
        report["frames"].as_array_mut().unwrap().push(extra);
        fs::write(&path, serde_json::to_vec(&report).unwrap()).unwrap();
        assert!(verify_response_frames(&path, original).is_err());
        report["frames"] = json!([]);
        fs::write(&path, serde_json::to_vec(&report).unwrap()).unwrap();
        assert!(verify_response_frames(&path, original).is_err());
        fs::write(&path, vec![0; 96 * 1024 + 1]).unwrap();
        assert!(verify_response_frames(&path, original).is_err());
    }

    #[test]
    fn account_frames_require_exact_context_and_complete_transport() {
        let original = synthetic_vault_account_context().unwrap();
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("frames.json");
        write_message(
            directory.path(),
            &original,
            256,
            UrMessageType::Account,
            "AccountExport",
        )
        .unwrap();
        verify_account_export_frames(&path, &original).unwrap();
        assert_eq!(original.as_slice(), CURRENT_ACCOUNT);
        verify_account_export_frames(&path, CURRENT_ACCOUNT).unwrap();
        assert_eq!(original.as_slice(), ACCOUNT);
        assert!(
            verify_account_export_frames(
                &path,
                &foreign_synthetic_vault_account_context().unwrap()
            )
            .is_err()
        );

        let report: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        let mut incomplete = report.clone();
        incomplete["frames"].as_array_mut().unwrap().pop();
        fs::write(&path, serde_json::to_vec(&incomplete).unwrap()).unwrap();
        assert!(verify_account_export_frames(&path, &original).is_err());
    }

    #[test]
    fn protected_vault_account_fixture_matches_native_primary_cycle() {
        let directory = tempfile::tempdir().unwrap();
        write_vault_account_context_fixture(directory.path()).unwrap();
        let expected = fs::read(directory.path().join("account-export.cbor")).unwrap();
        let path = directory.path().join("frames.json");
        let manifest: serde_json::Value =
            serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        let frames = manifest["frames"].as_array().unwrap();
        assert_eq!(
            frames.len(),
            2,
            "native account display starts with two primary frames"
        );
        let message =
            Message::decode_for_ur_type(UrMessageType::Account.as_str(), &expected).unwrap();
        let mut native =
            UrFragmentEncoder::for_account_multipart(&message, expected.len().div_ceil(2)).unwrap();
        for frame in frames {
            assert_eq!(
                frame.as_str().unwrap(),
                native.next_fragment().unwrap().to_ascii_uppercase()
            );
        }
        verify_vault_account_context_frames(&path, &expected).unwrap();
    }

    #[test]
    fn protected_vault_account_fixture_uses_native_qr_case() {
        let directory = tempfile::tempdir().unwrap();
        write_vault_account_context_fixture(directory.path()).unwrap();
        let manifest: serde_json::Value =
            serde_json::from_slice(&fs::read(directory.path().join("frames.json")).unwrap())
                .unwrap();
        for frame in manifest["frames"].as_array().unwrap() {
            let frame = frame.as_str().unwrap();
            assert!(
                frame == frame.to_ascii_uppercase(),
                "native QR matrices encode uppercase UR text"
            );
        }
    }

    #[test]
    fn protected_vault_account_fixture_rejects_every_other_expected_identity() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("frames.json");
        write_vault_account_context_fixture(directory.path()).unwrap();
        let expected = fs::read(directory.path().join("account-export.cbor")).unwrap();
        let manifest: serde_json::Value =
            serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        assert_eq!(manifest["maxFragmentDataBytes"], expected.len().div_ceil(2));
        assert_eq!(manifest["frames"].as_array().unwrap().len(), 2);
        assert_eq!(manifest["cadenceMs"], 500);
        verify_vault_account_context_frames(&path, &expected).unwrap();

        assert_eq!(expected.as_slice(), CURRENT_ACCOUNT);
        verify_vault_account_context_frames(&path, CURRENT_ACCOUNT).unwrap();
        assert_eq!(expected.as_slice(), ACCOUNT);
        let Message::AccountExport(expected_account) =
            Message::decode_for_ur_type(UrMessageType::Account.as_str(), &expected).unwrap()
        else {
            panic!("expected account export fixture")
        };

        let foreign = foreign_synthetic_vault_account_context().unwrap();
        assert_ne!(foreign, expected);
        let Message::AccountExport(foreign_account) =
            Message::decode_for_ur_type(UrMessageType::Account.as_str(), &foreign).unwrap()
        else {
            panic!("foreign account export fixture")
        };
        vault_core::AccountContext::from_account_export(&foreign_account).unwrap();
        assert_eq!(foreign_account.network, expected_account.network);
        assert_eq!(
            foreign_account.account_index,
            expected_account.account_index
        );
        assert_ne!(
            foreign_account.seed_fingerprint,
            expected_account.seed_fingerprint
        );
        assert_ne!(
            foreign_account.canonical_ufvk,
            expected_account.canonical_ufvk
        );
        assert_ne!(
            foreign_account.account_commitment,
            expected_account.account_commitment
        );
        assert!(verify_vault_account_context_frames(&path, &foreign).is_err());

        let report: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        let mut incomplete = report.clone();
        incomplete["frames"].as_array_mut().unwrap().pop();
        fs::write(&path, serde_json::to_vec(&incomplete).unwrap()).unwrap();
        assert!(verify_vault_account_context_frames(&path, &expected).is_err());
        fs::write(&path, vec![0; 96 * 1024 + 1]).unwrap();
        assert!(verify_vault_account_context_frames(&path, &expected).is_err());
    }

    #[test]
    fn account_export_uses_canonical_orchard_sapling_and_transparent_components() {
        let (_, compiled, bytes) = synthetic_vault_compiled_account().unwrap();
        assert_eq!(bytes.as_slice(), CURRENT_ACCOUNT);
        assert_eq!(bytes.as_slice(), ACCOUNT);
        assert_eq!(
            bytes,
            Message::AccountExport(compiled.clone()).encode().unwrap()
        );
        let Message::AccountExport(pairing) = Message::decode_for_ur_type(
            UrMessageType::Account.as_str(),
            &synthetic_vault_account_context().unwrap(),
        )
        .unwrap() else {
            panic!("account export context")
        };
        assert_eq!(pairing, compiled);
        vault_core::AccountContext::from_account_export(&pairing).unwrap();

        let directory = tempfile::tempdir().unwrap();
        write_vault_compiled_account_fixture(directory.path()).unwrap();
        assert_eq!(
            fs::read(directory.path().join("compiled-account-export.cbor")).unwrap(),
            Message::AccountExport(compiled).encode().unwrap()
        );
    }
}
