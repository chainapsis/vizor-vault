//! Online-only QR display and independent checks of frozen synthetic messages.

use std::{fs, path::Path};

use anyhow::{Context, Result, ensure};
use qrcode::{Color, EcLevel, QrCode, render::svg};
use serde_json::json;
use vault_core::native_vault::{VaultDraft, VaultMaterial};
use vault_protocol::{AccountCapabilities, AccountExport, Message, NetworkId, UrFragmentEncoder};

const CURRENT_SINGLE_SPEND_CAPABILITIES: u32 =
    AccountCapabilities::LEGACY_ORDINARY_MASK | AccountCapabilities::SIGN_SHARED_SPEND_V2;

const REQUEST: &[u8] = include_bytes!("../../../fixtures/ordinary-send/request.cbor");
const ACCOUNT: &[u8] = include_bytes!("../../../fixtures/native-vault/account-export.cbor");
const VAULT_REQUEST: &[u8] = include_bytes!("../../../fixtures/native-vault/request.cbor");
const ACCOUNT_FRAGMENT_DATA_BYTES: usize = 400;
const MAX_FRAGMENT_DATA_BYTES: usize = 250;
const IMMEDIATE_REQUEST_FRAGMENT_DATA_BYTES: usize = 200;
const IMMEDIATE_REQUEST_PRIMARY_FRAME_INTERVAL_MS: usize = 200;
const DEFAULT_FRAME_INTERVAL_MS: usize = 250;
const SCALE: usize = 4;
const QUIET: usize = 4;
const NATIVE_CORPUS_INDEX_SHA256: &str =
    "0436541e25f564876d69d10e9cd358101f277d2fa15f00270cabc13b88032b40";
const NATIVE_CORPUS_PRODUCER_COMMIT: &str = "cee14604d3e6ef7855f44a277ce63f9303a1183e";

pub fn write_fixture(destination: &Path) -> Result<()> {
    write_message(
        destination,
        REQUEST,
        MAX_FRAGMENT_DATA_BYTES,
        "SigningRequest",
    )
}

pub fn write_account_fixture(destination: &Path) -> Result<()> {
    write_message(
        destination,
        ACCOUNT,
        ACCOUNT_FRAGMENT_DATA_BYTES,
        "AccountExport",
    )
}

/// Write the canonical kind-1 account export produced by this mobile build.
/// The checked-in kind-1 fixture remains the historical capability-3 record;
/// this excluded E2E oracle projects its exact identity to capability 7.
pub fn write_vault_compiled_account_fixture(destination: &Path) -> Result<()> {
    fs::create_dir_all(destination)?;
    fs::write(
        destination.join("compiled-account-export.cbor"),
        synthetic_vault_compiled_account()?.2,
    )?;
    Ok(())
}

/// Generate the same public entropy-zero BIP39 account pairing envelope used
/// by the protected native-vault policy. This is a frozen synthetic acceptance
/// oracle, not a producer-seed shortcut or a live-account export.
pub fn write_vault_pairing_context_fixture(destination: &Path) -> Result<()> {
    let bytes = synthetic_vault_pairing_context()?;
    write_message(
        destination,
        &bytes,
        ACCOUNT_FRAGMENT_DATA_BYTES,
        "AccountPairingEnvelopeV1",
    )?;
    fs::write(destination.join("pairing-context.cbor"), bytes)?;
    Ok(())
}

/// Export deterministic public vectors for an independent companion codec.
/// This writes no spending material and does not perform account import.
pub fn write_companion_account_vectors(destination: &Path) -> Result<()> {
    let mut cases = Vec::new();
    for (name, bytes) in [
        (
            "ordinary-send",
            include_bytes!("../../../fixtures/ordinary-send/account-export.cbor").as_slice(),
        ),
        ("native-vault", ACCOUNT),
    ] {
        let message = Message::decode(bytes)?;
        let Message::AccountExport(account) = &message else {
            anyhow::bail!("expected canonical account export");
        };
        ensure!(
            message.encode()? == bytes,
            "account vector is not canonical"
        );
        let mut single = UrFragmentEncoder::new(&message, 1536)?;
        ensure!(
            single.fragment_count() == 1,
            "account exceeds single vector cap"
        );
        let single_ur = single.next_fragment()?;
        let mut multipart = UrFragmentEncoder::new(&message, 256)?;
        let count = multipart.fragment_count();
        let frames = (0..count + 12)
            .map(|_| multipart.next_fragment())
            .collect::<Result<Vec<_>, _>>()?;
        cases.push(json!({
            "name": name,
            "envelope_hex": hex::encode(bytes),
            "envelope_sha256": hex::encode(crate::fixture::sha256(bytes)),
            "network_id": account.network as u8,
            "account_index": account.account_index,
            "seed_fingerprint": hex::encode(account.seed_fingerprint.as_bytes()),
            "capabilities": account.capabilities.0,
            "account_commitment": hex::encode(account.account_commitment.as_bytes()),
            "single_ur": single_ur,
            "fragment_data_bytes": 256,
            "primary_frames": &frames[..count],
            "fountain_frames": frames,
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
    write_message(
        destination,
        VAULT_REQUEST,
        MAX_FRAGMENT_DATA_BYTES,
        "SigningRequest",
    )
}

pub fn write_native_producer_request_fixture(
    destination: &Path,
    profile: crate::native_producer_spend_fixture::NativeProducerProfile,
) -> Result<()> {
    let fixture = crate::native_producer_spend_fixture::validate_fixture(profile)?;
    let review = crate::schema2_review::encode(
        fixture.validated.review(),
        fixture.validated.review_hash().as_bytes(),
    )?;
    write_message(
        destination,
        profile.request_bytes(),
        MAX_FRAGMENT_DATA_BYTES,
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
    write_message(destination, bytes, 400, "NativeProducerSigningResponse")?;
    write_response_matrices(destination, bytes, "native producer response")
}

pub fn verify_native_producer_response_frames(
    path: &Path,
    profile: crate::native_producer_spend_fixture::NativeProducerProfile,
    original: &[u8],
) -> Result<()> {
    crate::native_producer_spend_fixture::verify_response(profile, original)?;
    verify_frames(path, original, 12)
}

/// Write immutable pairing/request inputs and the independently derived
/// schema-2 review for one native producer corpus case. This host fixture does
/// not authenticate, sign, prove, or finalize a transaction.
pub fn write_native_corpus_request_fixture(
    destination: &Path,
    case: crate::native_producer_corpus::NativeCorpusCase,
) -> Result<()> {
    let fixture = crate::native_producer_corpus::validate_case(case)?;
    let review = crate::schema2_review::encode(
        fixture.validated.review(),
        fixture.validated.review_hash().as_bytes(),
    )?;
    let pairing = case.pairing_bytes();
    let request = case.request_bytes();
    let source_manifest = case.source_manifest();
    create_fresh_directory(destination)?;
    fs::write(destination.join("source-manifest.json"), source_manifest)?;
    fs::write(destination.join("account-pairing.cbor"), pairing)?;
    fs::write(destination.join("request.cbor"), request)?;
    fs::write(destination.join("expected-review.json"), &review)?;
    write_message(
        &destination.join("pairing-qr"),
        pairing,
        256,
        "AccountPairingEnvelopeV1",
    )?;
    write_message(
        &destination.join("request-qr"),
        request,
        MAX_FRAGMENT_DATA_BYTES,
        "NativeCorpusSigningRequest",
    )?;
    let request_kind = "signing_request";
    let response_kind = "signing_response";
    fs::write(
        destination.join("manifest.json"),
        serde_json::to_vec_pretty(&json!({
            "schema": "vizor.native-corpus-ui-fixture.v1",
            "case": case.label(),
            "network": network(case.network()),
            "source": {
                "producer_commit": NATIVE_CORPUS_PRODUCER_COMMIT,
                "corpus_index_sha256": NATIVE_CORPUS_INDEX_SHA256,
            },
            "pairing": file_commitment(pairing),
            "request": file_commitment(request),
            "expected_review": file_commitment(&review),
            "source_manifest": file_commitment(source_manifest),
            "request_message_kind": request_kind,
            "expected_response_message_kind": response_kind,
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
    write_message(&qr, response, 400, "NativeCorpusSigningResponse")?;
    write_response_matrices(&qr, response, "native corpus response")?;
    fs::write(
        destination.join("manifest.json"),
        serde_json::to_vec_pretty(&json!({
            "schema": "vizor.native-corpus-response-fixture.v1",
            "case": case.label(),
            "network": network(case.network()),
            "source": {
                "producer_commit": NATIVE_CORPUS_PRODUCER_COMMIT,
                "corpus_index_sha256": NATIVE_CORPUS_INDEX_SHA256,
            },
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
    verify_frames(path, response, 12)
}

/// Verify platform-decoded pairing frames against the exact immutable kind-9
/// envelope for one native producer corpus case.
pub fn verify_native_corpus_pairing_frames(
    path: &Path,
    case: crate::native_producer_corpus::NativeCorpusCase,
) -> Result<()> {
    let fixture = crate::native_producer_corpus::validate_case(case)?;
    ensure!(fixture.case == case, "native corpus case identity differs");
    let pairing = case.pairing_bytes();
    let Message::AccountPairingEnvelopeV1(envelope) = Message::decode(pairing)? else {
        anyhow::bail!("expected native corpus kind-9 pairing envelope");
    };
    ensure!(
        envelope.base_account.network == case.network(),
        "native corpus pairing network differs"
    );
    ensure!(
        envelope.base_account.capabilities.0 == CURRENT_SINGLE_SPEND_CAPABILITIES,
        "native corpus pairing capabilities differ"
    );
    verify_pairing_frames(path, pairing)
}

/// Write the exact public account pairing, kind-2 request and full schema-2
/// review for one immutable Immediate migration capture. This fixture proves
/// transaction effects; it does not prove the producer selected every
/// spendable note in an online wallet.
pub fn write_native_immediate_request_fixture(
    destination: &Path,
    case: crate::native_immediate_corpus::NativeImmediateCase,
) -> Result<()> {
    let fixture = crate::native_immediate_corpus::validate_case(case)?;
    let review = crate::schema2_review::encode(&fixture.review, fixture.review_hash.as_bytes())?;
    let pairing = case.pairing_bytes()?;
    let request = case.request_bytes();
    create_fresh_directory(destination)?;
    fs::write(
        destination.join("source-index.json"),
        crate::native_immediate_corpus::INDEX_BYTES,
    )?;
    fs::write(
        destination.join("cases.json"),
        crate::native_immediate_corpus::CASES_BYTES,
    )?;
    fs::write(destination.join("account-pairing.cbor"), &pairing)?;
    fs::write(destination.join("request.cbor"), request)?;
    fs::write(destination.join("expected-review.json"), &review)?;
    write_message(
        &destination.join("pairing-qr"),
        &pairing,
        256,
        "ImmediateAccountPairingEnvelopeV1",
    )?;
    write_message_with_cadence(
        &destination.join("request-qr"),
        request,
        IMMEDIATE_REQUEST_FRAGMENT_DATA_BYTES,
        "ImmediateSigningRequest",
        IMMEDIATE_REQUEST_PRIMARY_FRAME_INTERVAL_MS,
    )?;
    let request_primary_frame_count = UrFragmentEncoder::new(
        &Message::decode(request).context("decode native Immediate request")?,
        IMMEDIATE_REQUEST_FRAGMENT_DATA_BYTES,
    )?
    .fragment_count();
    let output = fixture
        .review
        .outputs
        .iter()
        .find(|output| output.role == vault_core::spend_v2::OutputRoleV2::OwnedInternal)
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
            "source": {
                "producer_commit": crate::native_immediate_corpus::PRODUCER_COMMIT,
                "corpus_index_sha256": crate::native_immediate_corpus::INDEX_SHA256,
            },
            "pairing": file_commitment(&pairing),
            "request": file_commitment(request),
            "expected_review": file_commitment(&review),
            "source_index": file_commitment(crate::native_immediate_corpus::INDEX_BYTES),
            "cases": file_commitment(crate::native_immediate_corpus::CASES_BYTES),
            "request_message_kind": "signing_request",
            "expected_response_message_kind": "signing_response",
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
    write_message(&qr, response, 400, "ImmediateSigningResponse")?;
    write_response_matrices(&qr, response, "native Immediate response")?;
    fs::write(
        destination.join("manifest.json"),
        serde_json::to_vec_pretty(&json!({
            "schema": "vizor.native-immediate-response-fixture.v1",
            "case": case.label(),
            "network": network(case.network()),
            "source": {
                "producer_commit": crate::native_immediate_corpus::PRODUCER_COMMIT,
                "corpus_index_sha256": crate::native_immediate_corpus::INDEX_SHA256,
            },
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
    verify_frames(path, response, 12)
}

pub fn verify_native_immediate_pairing_frames(
    path: &Path,
    case: crate::native_immediate_corpus::NativeImmediateCase,
) -> Result<()> {
    let pairing = case.pairing_bytes()?;
    let Message::AccountPairingEnvelopeV1(envelope) = Message::decode(&pairing)? else {
        anyhow::bail!("expected native Immediate kind-9 pairing envelope");
    };
    ensure!(
        envelope.base_account.network == case.network()
            && envelope.base_account.capabilities.0 == CURRENT_SINGLE_SPEND_CAPABILITIES,
        "native Immediate pairing identity differs"
    );
    verify_pairing_frames(path, &pairing)
}

pub fn write_response_fixture(destination: &Path, bytes: &[u8]) -> Result<()> {
    ensure!(bytes.len() <= 1536, "response exceeds display input bound");
    let message = Message::decode(bytes)?;
    ensure!(
        matches!(message, Message::SigningResponse(_)),
        "expected signing response"
    );
    ensure!(message.encode()? == bytes, "response must be canonical");
    write_message(destination, bytes, 256, "SigningResponse")
}

/// Match the shared native response renderer's 400-byte transport profile.
pub fn write_shared_response_fixture(destination: &Path, bytes: &[u8]) -> Result<()> {
    crate::shared_spend_fixture::verify_response(bytes)?;
    write_message(destination, bytes, 400, "SigningResponse")?;
    write_response_matrices(destination, bytes, "shared response")
}

fn write_response_matrices(destination: &Path, bytes: &[u8], label: &str) -> Result<()> {
    let message = Message::decode(bytes)?;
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
    verify_frames(path, original, 12)
}

/// Verify the macOS-decoded QR frames against the exact synthetic kind-9
/// envelope attached by RunnerTests. The protocol decoder validates the base
/// account and envelope; the explicit checks keep the context binding visible
/// at this independent host boundary.
pub fn verify_pairing_frames(path: &Path, original: &[u8]) -> Result<()> {
    ensure!(
        !original.is_empty()
            && original.len() <= vault_protocol::MAX_ACCOUNT_PAIRING_ENVELOPE_BYTES,
        "pairing envelope exceeds bound"
    );
    let message = Message::decode(original).context("decode pairing envelope")?;
    ensure!(
        message.encode()? == original,
        "pairing envelope is not canonical"
    );
    let Message::AccountPairingEnvelopeV1(envelope) = &message else {
        anyhow::bail!("expected kind-9 pairing envelope");
    };
    vault_core::AccountContext::from_pairing_envelope(envelope)
        .context("validate paired viewing components")?;
    let base = Message::AccountExport(envelope.base_account.clone());
    let base_bytes = base.encode().context("encode canonical base account")?;
    ensure!(
        matches!(Message::decode(&base_bytes)?, Message::AccountExport(_)),
        "pairing base account is not canonical"
    );
    verify_frames(path, original, 6)?;
    println!(
        "Verified every native pairing QR frame, exact canonical kind-9 CBOR, complete account identity (synthetic host only)."
    );
    Ok(())
}

/// Verify the actual platform-decoded transport against the one known public
/// protected-vault pairing context. Supplying a different, otherwise valid
/// kind-9 envelope as the expected value is deliberately rejected.
pub fn verify_vault_pairing_context_frames(path: &Path, expected: &[u8]) -> Result<()> {
    let known = synthetic_vault_pairing_context()?;
    ensure!(
        expected == known,
        "expected pairing CBOR differs from the public entropy-zero protected-vault context"
    );
    verify_pairing_frames(path, &known)
}

fn synthetic_vault_pairing_context() -> Result<Vec<u8>> {
    let material = synthetic_vault_material()?;
    let paired_account = material
        .paired_account_export()
        .map_err(|_| anyhow::anyhow!("derive public paired account"))?;
    let envelope = material
        .account_pairing_envelope(paired_account)
        .map_err(|_| anyhow::anyhow!("derive public protected-vault pairing context"))?;
    Ok(Message::AccountPairingEnvelopeV1(Box::new(envelope)).encode()?)
}

fn synthetic_vault_material() -> Result<VaultMaterial> {
    // BIP39 256-bit entropy zero with an empty passphrase. The final index is
    // its checksum-bearing 24th word. This fixture controls no funds.
    let mut words = [0_u16; 24];
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(&words, NetworkId::Testnet)
        .map_err(|_| anyhow::anyhow!("restore public BIP39 vault fixture"))?;
    let answers: Vec<_> = draft
        .confirmation_positions()
        .iter()
        .map(|position| words[*position as usize])
        .collect();
    draft
        .confirm(&answers)
        .map_err(|_| anyhow::anyhow!("confirm public BIP39 vault fixture"))
}

fn synthetic_vault_compiled_account() -> Result<(VaultMaterial, AccountExport, Vec<u8>)> {
    let material = synthetic_vault_material()?;
    let historical = material
        .account_export()
        .map_err(|_| anyhow::anyhow!("derive public protected-vault account"))?;
    let Message::AccountExport(frozen) = Message::decode(ACCOUNT)? else {
        anyhow::bail!("historical protected-vault fixture is not kind 1");
    };
    ensure!(
        historical == frozen
            && Message::AccountExport(historical.clone())
                .encode()?
                .as_slice()
                == ACCOUNT,
        "public BIP39 projection differs from the canonical historical fixture"
    );
    ensure!(
        historical.capabilities.0 == AccountCapabilities::LEGACY_ORDINARY_MASK,
        "historical protected-vault fixture has unexpected capabilities"
    );
    let mut compiled = historical.clone();
    compiled.capabilities = AccountCapabilities::new(
        historical.capabilities.0 | AccountCapabilities::SIGN_SHARED_SPEND_V2,
    )?;
    ensure_same_account_identity(&historical, &compiled)?;
    let bytes = Message::AccountExport(compiled.clone()).encode()?;
    let Message::AccountExport(decoded) = Message::decode(&bytes)? else {
        anyhow::bail!("compiled protected-vault fixture is not kind 1");
    };
    ensure!(
        decoded == compiled && Message::AccountExport(decoded).encode()? == bytes,
        "compiled protected-vault fixture is not canonical"
    );
    Ok((material, compiled, bytes))
}

fn ensure_same_account_identity(
    historical: &AccountExport,
    compiled: &AccountExport,
) -> Result<()> {
    ensure!(
        compiled.capabilities.0 == CURRENT_SINGLE_SPEND_CAPABILITIES
            && historical.network == compiled.network
            && historical.account_index == compiled.account_index
            && historical.seed_fingerprint == compiled.seed_fingerprint
            && historical.canonical_ufvk == compiled.canonical_ufvk
            && historical.account_commitment == compiled.account_commitment,
        "compiled export differs from the historical account outside capabilities"
    );
    Ok(())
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
    kind: &str,
) -> Result<()> {
    write_message_with_cadence(
        destination,
        bytes,
        fragment_bytes,
        kind,
        DEFAULT_FRAME_INTERVAL_MS,
    )
}

fn write_message_with_cadence(
    destination: &Path,
    bytes: &[u8],
    fragment_bytes: usize,
    kind: &str,
    frame_interval_ms: usize,
) -> Result<()> {
    let message = Message::decode(bytes).context("decode frozen synthetic message")?;
    let mut encoder = UrFragmentEncoder::new(&message, fragment_bytes)?;
    let count = encoder.fragment_count();
    let mut frames = Vec::with_capacity(count);
    let mut images = Vec::with_capacity(count);
    fs::create_dir_all(destination)?;
    for index in 0..count {
        let fragment = encoder.next_fragment()?;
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
        frames.push(fragment);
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
    verify_frames(path, ACCOUNT, 1)
}

pub fn verify_vault_request_frames(path: &Path) -> Result<()> {
    verify_frames(path, VAULT_REQUEST, 128)
}

pub fn verify_response_frames(path: &Path, original: &[u8]) -> Result<()> {
    ensure!(
        original.len() <= 1536,
        "response exceeds display input bound"
    );
    ensure!(
        matches!(Message::decode(original)?, Message::SigningResponse(_)),
        "expected signing response"
    );
    verify_frames(path, original, 6)
}

pub fn verify_independent_response_frames(path: &Path, original: &[u8]) -> Result<()> {
    ensure!(
        original.len() <= 1536,
        "response exceeds display input bound"
    );
    ensure!(
        matches!(
            Message::decode(original)?,
            Message::IndependentBatchResponse(_)
        ),
        "expected independent batch response"
    );
    verify_frames(path, original, 6)
}

fn verify_frames(path: &Path, original: &[u8], maximum_frames: usize) -> Result<()> {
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
    let mut receiver = UrReassembler::new();
    let mut complete = false;
    for (index, frame) in frames.iter().enumerate() {
        let frame = frame.as_str().context("invalid decoded fragment")?;
        ensure!(frame.len() <= 2048, "decoded fragment exceeds bound");
        if let ReceiveStatus::Complete(message) = receiver.receive(frame, Duration::ZERO)? {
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
    use vault_protocol::{AccountPairingEnvelopeV1, ReceiveStatus, UrReassembler};

    const REVIEW_KEYS: [&str; 23] = [
        "account_commitment",
        "action_counts",
        "consensus_branch_id",
        "conventional_fee_zat",
        "effect_hash",
        "expiry_height",
        "external_debit_zat",
        "external_payment_zat",
        "fee_overpay_zat",
        "fee_zat",
        "inputs",
        "network",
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
            include_bytes!("../../../fixtures/ordinary-send/account-export.cbor").as_slice(),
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
            for key in ["single_ur", "primary_frames", "fountain_frames"] {
                let frames: Vec<&str> = if key == "single_ur" {
                    vec![case[key].as_str().unwrap()]
                } else {
                    let skip = if key == "fountain_frames" {
                        case["primary_frames"].as_array().unwrap().len()
                    } else {
                        0
                    };
                    case[key]
                        .as_array()
                        .unwrap()
                        .iter()
                        .skip(skip)
                        .map(|frame| frame.as_str().unwrap())
                        .collect()
                };
                let mut receiver = UrReassembler::new();
                let mut recovered = None;
                for frame in frames {
                    if let ReceiveStatus::Complete(message) =
                        receiver.receive(frame, Duration::ZERO).unwrap()
                    {
                        recovered = Some(message.encode().unwrap());
                        break;
                    }
                }
                assert_eq!(recovered.as_deref(), Some(original));
            }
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
            assert_eq!(review["schema_version"], 2);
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
                fs::read(destination.join("account-pairing.cbor")).unwrap(),
                case.pairing_bytes()
            );
            assert_eq!(
                fs::read(destination.join("request.cbor")).unwrap(),
                case.request_bytes()
            );
            assert_eq!(
                fs::read(destination.join("source-manifest.json")).unwrap(),
                case.source_manifest()
            );
            verify_pairing_frames(
                &destination.join("pairing-qr/frames.json"),
                case.pairing_bytes(),
            )
            .unwrap();
            verify_frames(
                &destination.join("request-qr/frames.json"),
                case.request_bytes(),
                128,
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
            assert_eq!(review["schema_version"], 2);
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
            assert_eq!(
                manifest["source"]["producer_commit"],
                NATIVE_CORPUS_PRODUCER_COMMIT
            );
            assert_eq!(
                manifest["source"]["corpus_index_sha256"],
                NATIVE_CORPUS_INDEX_SHA256
            );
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
    fn native_corpus_pairing_transport_accepts_exact_mainnet_and_testnet_cases() {
        use crate::native_producer_corpus::NativeCorpusCase;

        let root = tempfile::tempdir().unwrap();
        for case in [
            NativeCorpusCase::TestnetMaximumNoChange,
            NativeCorpusCase::MainnetOrdinary,
        ] {
            let destination = root.path().join(case.label());
            write_message(
                &destination,
                case.pairing_bytes(),
                256,
                "AccountPairingEnvelopeV1",
            )
            .unwrap();
            verify_native_corpus_pairing_frames(&destination.join("frames.json"), case)
                .unwrap_or_else(|error| panic!("{}: {error:#}", case.label()));
        }
    }

    #[test]
    fn native_corpus_pairing_transport_rejects_substitution_and_bad_frames() {
        use crate::native_producer_corpus::NativeCorpusCase;

        let mainnet = NativeCorpusCase::MainnetOrdinary;
        let directory = tempfile::tempdir().unwrap();
        let pairing = directory.path().join("pairing");
        write_message(
            &pairing,
            mainnet.pairing_bytes(),
            256,
            "AccountPairingEnvelopeV1",
        )
        .unwrap();
        let frames = pairing.join("frames.json");
        assert!(
            verify_native_corpus_pairing_frames(&frames, NativeCorpusCase::TestnetMaximumNoChange,)
                .is_err()
        );

        let wrong_message = directory.path().join("wrong-message");
        write_message(
            &wrong_message,
            mainnet.request_bytes(),
            250,
            "SigningRequest",
        )
        .unwrap();
        assert!(
            verify_native_corpus_pairing_frames(&wrong_message.join("frames.json"), mainnet)
                .is_err()
        );

        let report: serde_json::Value =
            serde_json::from_slice(&fs::read(&frames).unwrap()).unwrap();
        let mut incomplete = report.clone();
        incomplete["frames"].as_array_mut().unwrap().pop();
        fs::write(&frames, serde_json::to_vec(&incomplete).unwrap()).unwrap();
        assert!(verify_native_corpus_pairing_frames(&frames, mainnet).is_err());

        fs::write(&frames, b"{\"frames\":[7]}").unwrap();
        assert!(verify_native_corpus_pairing_frames(&frames, mainnet).is_err());
    }

    #[test]
    fn native_immediate_request_fixtures_bind_all_four_effects_and_full_reviews() {
        use crate::native_immediate_corpus::{
            INDEX_SHA256, NativeImmediateCase, PRODUCER_COMMIT, validate_case,
        };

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
                fs::read(destination.join("account-pairing.cbor")).unwrap(),
                case.pairing_bytes().unwrap()
            );
            verify_native_immediate_pairing_frames(
                &destination.join("pairing-qr/frames.json"),
                case,
            )
            .unwrap();
            verify_frames(
                &destination.join("request-qr/frames.json"),
                case.request_bytes(),
                128,
            )
            .unwrap();
            let request_frames: serde_json::Value = serde_json::from_slice(
                &fs::read(destination.join("request-qr/frames.json")).unwrap(),
            )
            .unwrap();
            let expected_primary_frames = match case.input_count() {
                3 => 22,
                17 => 104,
                count => panic!("unexpected Immediate input count: {count}"),
            };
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
            assert_eq!(manifest["source"]["producer_commit"], PRODUCER_COMMIT);
            assert_eq!(manifest["source"]["corpus_index_sha256"], INDEX_SHA256);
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
            verify_native_immediate_pairing_frames(
                &root.path().join("main-immediate-3/pairing-qr/frames.json"),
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
        let mut receiver = UrReassembler::new();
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
                include_bytes!("../../../fixtures/ordinary-send/response.cbor")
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
    fn independent_response_frames_require_the_exact_complete_profile() {
        let original = include_bytes!(
            "../../vault-mobile/test-fixtures/independent-batch-native-vault/response.cbor"
        );
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("frames.json");
        write_message(directory.path(), original, 256, "IndependentBatchResponse").unwrap();
        verify_independent_response_frames(&path, original).unwrap();
        assert!(verify_response_frames(&path, original).is_err());
        assert!(verify_independent_response_frames(&path, ACCOUNT).is_err());
        assert!(verify_independent_response_frames(&path, &vec![0; 1537]).is_err());
        assert!(
            verify_independent_response_frames(
                &path,
                include_bytes!("../../../fixtures/native-vault/response.cbor")
            )
            .is_err()
        );
        let report: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        let mut incomplete = report.clone();
        incomplete["frames"].as_array_mut().unwrap().pop();
        fs::write(&path, serde_json::to_vec(&incomplete).unwrap()).unwrap();
        assert!(verify_independent_response_frames(&path, original).is_err());
        let mut duplicated = report.clone();
        duplicated["frames"]
            .as_array_mut()
            .unwrap()
            .push(report["frames"][0].clone());
        fs::write(&path, serde_json::to_vec(&duplicated).unwrap()).unwrap();
        assert!(verify_independent_response_frames(&path, original).is_err());
        fs::write(&path, vec![0; 96 * 1024 + 1]).unwrap();
        assert!(verify_independent_response_frames(&path, original).is_err());
    }

    #[test]
    fn pairing_frames_require_exact_kind_nine_context_and_complete_transport() {
        let original = synthetic_vault_pairing_context().unwrap();
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("frames.json");
        write_message(directory.path(), &original, 256, "AccountPairingEnvelopeV1").unwrap();
        verify_pairing_frames(&path, &original).unwrap();
        assert!(verify_pairing_frames(&path, ACCOUNT).is_err());

        let report: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        let mut incomplete = report.clone();
        incomplete["frames"].as_array_mut().unwrap().pop();
        fs::write(&path, serde_json::to_vec(&incomplete).unwrap()).unwrap();
        assert!(verify_pairing_frames(&path, &original).is_err());

        let base_only = Message::AccountPairingEnvelopeV1(Box::new(
            AccountPairingEnvelopeV1::new(match Message::decode(ACCOUNT).unwrap() {
                Message::AccountExport(account) => account,
                _ => unreachable!(),
            })
            .unwrap(),
        ))
        .encode()
        .unwrap();
        assert!(verify_pairing_frames(&path, &base_only).is_err());
    }

    #[test]
    fn protected_vault_pairing_fixture_rejects_every_other_expected_identity() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("frames.json");
        write_vault_pairing_context_fixture(directory.path()).unwrap();
        let expected = fs::read(directory.path().join("pairing-context.cbor")).unwrap();
        let manifest: serde_json::Value =
            serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        assert_eq!(
            manifest["maxFragmentDataBytes"],
            ACCOUNT_FRAGMENT_DATA_BYTES
        );
        assert_eq!(manifest["frames"].as_array().unwrap().len(), 1);
        verify_vault_pairing_context_frames(&path, &expected).unwrap();

        let Message::AccountPairingEnvelopeV1(envelope) = Message::decode(&expected).unwrap()
        else {
            panic!("kind-9 fixture")
        };
        assert_ne!(
            Message::AccountExport(envelope.base_account.clone())
                .encode()
                .unwrap(),
            {
                let Message::AccountExport(mut historical) = Message::decode(ACCOUNT).unwrap()
                else {
                    panic!("historical account")
                };
                historical.capabilities = envelope.base_account.capabilities;
                Message::AccountExport(historical).encode().unwrap()
            }
        );
        assert!(verify_vault_pairing_context_frames(&path, ACCOUNT).is_err());

        let mut foreign = envelope.as_ref().clone();
        foreign.base_account.seed_fingerprint = vault_protocol::SeedFingerprint::new([0x17; 32]);
        let foreign = Message::AccountPairingEnvelopeV1(Box::new(foreign))
            .encode()
            .unwrap();
        assert!(verify_vault_pairing_context_frames(&path, &foreign).is_err());

        let report: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        let mut incomplete = report.clone();
        incomplete["frames"].as_array_mut().unwrap().pop();
        fs::write(&path, serde_json::to_vec(&incomplete).unwrap()).unwrap();
        assert!(verify_vault_pairing_context_frames(&path, &expected).is_err());
        fs::write(&path, vec![0; 96 * 1024 + 1]).unwrap();
        assert!(verify_vault_pairing_context_frames(&path, &expected).is_err());
    }

    #[test]
    fn legacy_compiled_kind_one_stays_stable_while_pairing_uses_orchard_and_transparent() {
        let (_, compiled, bytes) = synthetic_vault_compiled_account().unwrap();
        let Message::AccountExport(historical) = Message::decode(ACCOUNT).unwrap() else {
            panic!("historical kind-1 account")
        };
        assert_eq!(
            historical.capabilities.0,
            AccountCapabilities::LEGACY_ORDINARY_MASK
        );
        assert_eq!(compiled.capabilities.0, CURRENT_SINGLE_SPEND_CAPABILITIES);
        ensure_same_account_identity(&historical, &compiled).unwrap();
        assert_ne!(bytes.as_slice(), ACCOUNT);
        assert_eq!(
            bytes,
            Message::AccountExport(compiled.clone()).encode().unwrap()
        );
        let Message::AccountPairingEnvelopeV1(pairing) =
            Message::decode(&synthetic_vault_pairing_context().unwrap()).unwrap()
        else {
            panic!("kind-9 pairing context")
        };
        assert_ne!(pairing.base_account.canonical_ufvk, compiled.canonical_ufvk);
        assert_ne!(
            pairing.base_account.account_commitment,
            compiled.account_commitment
        );
        assert_eq!(pairing.base_account.network, compiled.network);
        assert_eq!(pairing.base_account.account_index, compiled.account_index);
        assert_eq!(
            pairing.base_account.seed_fingerprint,
            compiled.seed_fingerprint
        );
        vault_core::AccountContext::from_pairing_envelope(&pairing).unwrap();

        let directory = tempfile::tempdir().unwrap();
        write_vault_compiled_account_fixture(directory.path()).unwrap();
        assert_eq!(
            fs::read(directory.path().join("compiled-account-export.cbor")).unwrap(),
            Message::AccountExport(compiled).encode().unwrap()
        );
    }
}
