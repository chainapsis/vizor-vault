//! Regenerable linked-TEX evidence for the public entropy-zero native vault.

use std::{
    collections::{BTreeMap, BTreeSet},
    fs::{self, File, OpenOptions},
    io::{Read, Write},
    path::Path,
};

use anyhow::{Context, Result, ensure};
use haze_core::{
    AccountContext, Policy,
    linked_tex::{
        LinkedTexReview, compute_linked_tex_review_hash, sign_linked_tex_authorized,
        validate_linked_tex_request,
    },
};
use haze_protocol::{
    AccountCapabilities, AccountExport, EffectHash, LinkedTexFundingRequest,
    LinkedTexPaymentRequest, LinkedTexRequest, Message, NetworkId, RequestId, ReviewHash,
    SeedFingerprint, SigningRequest, TexAccountExtension, TexCapabilities, UrFragmentEncoder,
};
use pczt::{
    Pczt,
    roles::{
        signer::Signer, spend_finalizer::SpendFinalizer, tx_extractor::TransactionExtractor,
        updater::Updater,
    },
};
use serde_json::json;
use transparent::keys::AccountPrivKey;
use zcash_address::unified::{Encoding, Fvk, Ufvk};
use zcash_protocol::consensus::{NetworkConstants as _, Parameters as _, TEST_NETWORK};

use crate::{
    finalization::verify_and_finalize,
    fixture::{SYNTHETIC_VAULT_SEED, effect_hash, prove_pczt, sha256},
    linked_tex_fixture::{LINKED_TEX_INPUT_VALUE, build_linked_tex_fixture_for_seed},
};

const FUNDING_REQUEST_ID: [u8; 32] = [0x76; 32];
const PAYMENT_REQUEST_ID: [u8; 32] = [0x77; 32];
const LINKED_REQUEST_ID: [u8; 32] = [0x78; 32];
const FRAGMENT_DATA_BYTES: usize = 250;
const EPHEMERAL_VALUE: u64 = 85_000;
const FUNDING_FEE: u64 = 15_000;
const RECIPIENT_VALUE: u64 = 75_000;
const PAYMENT_FEE: u64 = 10_000;
const ARTIFACTS: [(&str, usize); 14] = [
    ("account-export.cbor", haze_protocol::MAX_ENVELOPE_BYTES),
    (
        "tex-account-extension.cbor",
        haze_protocol::MAX_ENVELOPE_BYTES,
    ),
    ("request.cbor", haze_protocol::MAX_ENVELOPE_BYTES),
    ("request-frames.json", haze_protocol::MAX_ENVELOPE_BYTES),
    ("review.json", 16 * 1024),
    ("response.cbor", haze_protocol::MAX_ENVELOPE_BYTES),
    ("funding-base.pczt", haze_protocol::MAX_PCZT_BYTES),
    ("funding-signer.pczt", haze_protocol::MAX_PCZT_BYTES),
    ("funding-proven.pczt", haze_protocol::MAX_PCZT_BYTES),
    ("funding-final.tx", haze_protocol::MAX_PCZT_BYTES),
    ("payment-base.pczt", haze_protocol::MAX_PCZT_BYTES),
    ("payment-signer.pczt", haze_protocol::MAX_PCZT_BYTES),
    ("payment-proven.pczt", haze_protocol::MAX_PCZT_BYTES),
    ("payment-final.tx", haze_protocol::MAX_PCZT_BYTES),
];

/// Writes a fresh public-only linked-TEX fixture and refuses to replace a path.
pub fn write_public_native_vault_fixture(destination: &Path) -> Result<()> {
    ensure!(!destination.exists(), "destination already exists");

    let fixture = build_linked_tex_fixture_for_seed(&SYNTHETIC_VAULT_SEED)?;
    let account = native_vault_account_export()?;
    let account_wire = Message::AccountExport(account.clone()).encode()?;
    ensure!(
        account_wire
            == include_bytes!(
                "../../../fixtures/native-vault-advanced-account/account-export-advanced.cbor"
            ),
        "linked-TEX account export differs from the frozen native-vault account"
    );
    ensure!(
        account.capabilities.0 == 7,
        "ordinary capability bits changed"
    );

    let account_context = AccountContext::from_ufvk(
        account.network,
        &account.canonical_ufvk,
        account.account_commitment,
    )?;
    let extension = native_vault_tex_extension(&account)?;

    let funding_effect = effect_hash(&fixture.funding_pczt)?;
    let payment_effect = effect_hash(&fixture.payment_pczt)?;
    let review = LinkedTexReview {
        network: haze_core::ReviewNetwork::Testnet,
        account_commitment: *account.account_commitment.as_bytes(),
        expiry_height: fixture.expiry_height,
        funding_input_zat: LINKED_TEX_INPUT_VALUE,
        shielded_change_zat: 0,
        ephemeral_value_zat: EPHEMERAL_VALUE,
        funding_fee_zat: FUNDING_FEE,
        recipient_value_zat: RECIPIENT_VALUE,
        payment_fee_zat: PAYMENT_FEE,
        total_debit_zat: LINKED_TEX_INPUT_VALUE,
        ephemeral_index: fixture.ephemeral_index,
        ephemeral_output_index: fixture.ephemeral_output_index,
        recipient_p2pkh_hash: [4; 20],
        recipient_tex_address: fixture.tex_address.clone(),
    };
    let review_hash = ReviewHash(compute_linked_tex_review_hash(&review)?);
    let funding = LinkedTexFundingRequest::new(
        RequestId::new(FUNDING_REQUEST_ID),
        NetworkId::Testnet,
        account.account_commitment,
        fixture.funding_pczt.clone(),
        review_hash,
        EffectHash(funding_effect),
        fixture.ephemeral_index,
        fixture.ephemeral_pubkey,
        fixture.ephemeral_output_index,
        EPHEMERAL_VALUE,
        FUNDING_FEE,
        0,
    )?;
    let payment = LinkedTexPaymentRequest::new(
        RequestId::new(PAYMENT_REQUEST_ID),
        NetworkId::Testnet,
        account.account_commitment,
        fixture.payment_pczt.clone(),
        review_hash,
        EffectHash(payment_effect),
        funding_effect,
        fixture.ephemeral_output_index,
        EPHEMERAL_VALUE,
        RECIPIENT_VALUE,
        PAYMENT_FEE,
    )?;
    let request = LinkedTexRequest::new(
        RequestId::new(LINKED_REQUEST_ID),
        NetworkId::Testnet,
        account.account_commitment,
        extension.tex_context_commitment,
        fixture.expiry_height,
        fixture.tex_address.clone(),
        [4; 20],
        funding,
        payment,
    )?;

    let validated = validate_linked_tex_request(
        Policy::nu6_3(NetworkId::Testnet),
        &request,
        &extension,
        &account_context,
    )?;
    ensure!(
        validated.review() == &review,
        "core review differs from host review"
    );
    ensure!(
        validated.review_hash() == review_hash.as_bytes(),
        "core review hash differs"
    );
    let response =
        sign_linked_tex_authorized(validated.authorize_for_test(), &SYNTHETIC_VAULT_SEED)?;
    response.verify_binding(&request)?;
    ensure!(
        response.funding.signatures.len() == 1,
        "linked funding response signature count"
    );
    ensure!(
        response.payment.input_index == 0
            && response.payment.signature.as_bytes().first() == Some(&0x30),
        "linked payment response signature shape"
    );

    let funding_proven = prove_pczt(request.funding.pczt())?;
    ensure!(
        effect_hash(&funding_proven)? == funding_effect,
        "fresh funding proof changed effects"
    );
    let ordinary_funding_request = SigningRequest::new(
        request.funding.request_id,
        request.network,
        request.account_commitment,
        request.funding.pczt().to_vec(),
    )?;
    let funding_final = verify_and_finalize(
        &funding_proven,
        &ordinary_funding_request,
        request.funding.review_hash,
        &response.funding,
    )?;
    ensure!(
        funding_final.txid == funding_effect && funding_final.effect_hash == funding_effect,
        "funding final transaction effects differ"
    );

    let payment_pczt = Pczt::parse(request.payment.pczt())
        .map_err(|error| anyhow::anyhow!("parse payment PCZT: {error:?}"))?;
    let payment_proven = Updater::new(payment_pczt)
        .update_transparent_with(|mut bundle| {
            bundle.update_input_with(0, |mut input| {
                input.set_hash160_preimage(request.funding.ephemeral_pubkey.to_vec());
                Ok(())
            })
        })
        .map_err(|error| anyhow::anyhow!("complete payment preimage: {error:?}"))?
        .finish();
    let payment_proven = payment_proven
        .serialize()
        .map_err(|error| anyhow::anyhow!("serialize completed payment PCZT: {error:?}"))?;
    ensure!(
        effect_hash(&payment_proven)? == payment_effect,
        "payment completion changed effects"
    );
    let payment_final = finalize_payment(&payment_proven, &request, &response)?;
    ensure!(
        payment_final.0 == payment_effect,
        "payment final transaction effects differ"
    );

    let request_message = Message::LinkedTexRequest(Box::new(request.clone()));
    let mut encoder = UrFragmentEncoder::new(&request_message, FRAGMENT_DATA_BYTES)?;
    let frames = (0..encoder.fragment_count())
        .map(|_| encoder.next_fragment())
        .collect::<Result<Vec<_>, _>>()?;
    let frame_wire = serde_json::to_vec_pretty(&json!({
        "synthetic": true,
        "message": "LinkedTexRequest",
        "maxFragmentDataBytes": FRAGMENT_DATA_BYTES,
        "cadenceMs": 250,
        "quietZoneModules": 4,
        "moduleScale": 4,
        "frames": frames,
    }))?;
    let request_wire = request_message.encode()?;
    let response_wire = Message::LinkedTexResponse(Box::new(response)).encode()?;
    let extension_wire = Message::TexAccountExtension(extension.clone()).encode()?;
    let artifacts = [
        ("account-export.cbor", account_wire),
        ("tex-account-extension.cbor", extension_wire),
        ("request.cbor", request_wire),
        ("request-frames.json", frame_wire),
        ("review.json", serde_json::to_vec_pretty(&review)?),
        ("response.cbor", response_wire),
        ("funding-base.pczt", fixture.funding_pczt.clone()),
        ("funding-signer.pczt", request.funding.pczt().to_vec()),
        ("funding-proven.pczt", funding_proven),
        ("funding-final.tx", funding_final.bytes),
        ("payment-base.pczt", fixture.payment_pczt.clone()),
        ("payment-signer.pczt", request.payment.pczt().to_vec()),
        ("payment-proven.pczt", payment_proven),
        ("payment-final.tx", payment_final.1),
    ];

    fs::create_dir(destination)?;
    let mut hashes = serde_json::Map::new();
    for (name, bytes) in artifacts {
        fs::write(destination.join(name), &bytes)?;
        hashes.insert(
            name.to_owned(),
            json!({"bytes": bytes.len(), "sha256": hex::encode(sha256(&bytes))}),
        );
    }
    fs::write(
        destination.join("manifest.json"),
        serde_json::to_vec_pretty(&json!({
            "schema": "haze-mobile-linked-tex-native-vault-fixture-v1",
            "synthetic_only": true,
            "synthetic_seed_public": true,
            "source": "public BIP39 entropy-zero native vault account",
            "review_provenance": "core linked-TEX validator output; not a captured native app envelope",
            "profile": "linked_tex_v1",
            "request_ids": {
                "linked": hex::encode(LINKED_REQUEST_ID),
                "funding": hex::encode(FUNDING_REQUEST_ID),
                "payment": hex::encode(PAYMENT_REQUEST_ID),
            },
            "bindings": {
                "account_commitment": hex::encode(account.account_commitment.as_bytes()),
                "tex_context_commitment": hex::encode(extension.tex_context_commitment.as_bytes()),
                "linked_digest": hex::encode(request.linked_digest.as_bytes()),
                "review_hash": hex::encode(review_hash.as_bytes()),
                "funding_effect_hash": hex::encode(funding_effect),
                "funding_final_txid": hex::encode(funding_final.txid),
                "payment_effect_hash": hex::encode(payment_effect),
                "payment_final_txid": hex::encode(payment_final.0),
            },
            "verification": {
                "signer": "revalidates and signs the complete linked funding and payment pair",
                "funding_host": "creates a fresh proof, applies the detached Ironwood signature, and extracts the exact effect transaction",
                "payment_host": "applies the detached DER ECDSA signature and cryptographically extracts the exact child transaction",
            },
            "physical_acceptance": "pending",
            "artifacts": hashes,
        }))?,
    )?;
    Ok(())
}

/// Verifies an actual native-owner response against a frozen public fixture and
/// writes a new evidence report without trusting retained final transaction bytes.
pub fn verify_captured_response(
    fixture_directory: &Path,
    response_path: &Path,
    report_path: &Path,
) -> Result<()> {
    ensure!(!report_path.exists(), "report already exists");

    let account_wire = read_bounded(
        &fixture_directory.join("account-export.cbor"),
        haze_protocol::MAX_ENVELOPE_BYTES,
        "account export",
    )?;
    let Message::AccountExport(account) = decode_canonical(&account_wire)? else {
        anyhow::bail!("fixture account export is invalid")
    };
    ensure!(
        account == native_vault_account_export()? && account.capabilities.0 == 7,
        "fixture account is not the public native-vault account"
    );

    let extension_wire = read_bounded(
        &fixture_directory.join("tex-account-extension.cbor"),
        haze_protocol::MAX_ENVELOPE_BYTES,
        "TEX account extension",
    )?;
    let Message::TexAccountExtension(extension) = decode_canonical(&extension_wire)? else {
        anyhow::bail!("fixture TEX account extension is invalid")
    };
    ensure!(
        extension == native_vault_tex_extension(&account)?,
        "fixture TEX account extension differs from the public native vault"
    );

    let request_wire = read_bounded(
        &fixture_directory.join("request.cbor"),
        haze_protocol::MAX_ENVELOPE_BYTES,
        "linked-TEX request",
    )?;
    let Message::LinkedTexRequest(request) = decode_canonical(&request_wire)? else {
        anyhow::bail!("fixture request is not linked TEX")
    };
    let request = *request;
    ensure!(
        request.request_id.as_bytes() == &LINKED_REQUEST_ID
            && request.funding.request_id.as_bytes() == &FUNDING_REQUEST_ID
            && request.payment.request_id.as_bytes() == &PAYMENT_REQUEST_ID,
        "fixture request IDs differ from the closed public profile"
    );
    let context = AccountContext::from_ufvk(
        account.network,
        &account.canonical_ufvk,
        account.account_commitment,
    )?;
    let validated = validate_linked_tex_request(
        Policy::nu6_3(NetworkId::Testnet),
        &request,
        &extension,
        &context,
    )?;

    let review_wire = read_bounded(
        &fixture_directory.join("review.json"),
        16 * 1024,
        "linked-TEX review",
    )?;
    let review: LinkedTexReview = serde_json::from_slice(&review_wire)?;
    ensure!(
        validated.review() == &review,
        "fixture review differs from the core validator"
    );
    let review_hash = ReviewHash(*validated.review_hash());

    let funding_base = read_bounded(
        &fixture_directory.join("funding-base.pczt"),
        haze_protocol::MAX_PCZT_BYTES,
        "funding base PCZT",
    )?;
    let payment_base = read_bounded(
        &fixture_directory.join("payment-base.pczt"),
        haze_protocol::MAX_PCZT_BYTES,
        "payment base PCZT",
    )?;
    ensure!(
        funding_base.as_slice() == request.funding.pczt(),
        "funding request differs from the original base PCZT"
    );
    ensure!(
        payment_base.as_slice() == request.payment.pczt(),
        "payment request differs from the original base PCZT"
    );
    let funding_effect = effect_hash(&funding_base)?;
    let payment_effect = effect_hash(&payment_base)?;
    ensure!(
        funding_effect == *request.funding.effect_hash.as_bytes()
            && payment_effect == *request.payment.effect_hash.as_bytes(),
        "original PCZT effects differ from the linked request"
    );

    let manifest_wire = read_bounded(
        &fixture_directory.join("manifest.json"),
        64 * 1024,
        "linked-TEX manifest",
    )?;
    let manifest: serde_json::Value = serde_json::from_slice(&manifest_wire)?;
    let expected_bindings = json!({
        "account_commitment": hex::encode(account.account_commitment.as_bytes()),
        "tex_context_commitment": hex::encode(extension.tex_context_commitment.as_bytes()),
        "linked_digest": hex::encode(request.linked_digest.as_bytes()),
        "review_hash": hex::encode(review_hash.as_bytes()),
        "funding_effect_hash": hex::encode(funding_effect),
        "funding_final_txid": hex::encode(funding_effect),
        "payment_effect_hash": hex::encode(payment_effect),
        "payment_final_txid": hex::encode(payment_effect),
    });
    let fixture_response =
        validate_fixture_manifest(fixture_directory, &manifest, &expected_bindings)?;

    let response_wire = crate::read_captured_response(response_path)?;
    ensure_distinct_captured_response(
        &fixture_directory.join("response.cbor"),
        response_path,
        &fixture_response,
        &response_wire,
    )?;
    let Message::LinkedTexResponse(response) = decode_canonical(&response_wire)? else {
        anyhow::bail!("captured message is not a linked-TEX response")
    };
    response.verify_binding(&request)?;
    let required = validated
        .required_funding_signatures()
        .iter()
        .map(|location| (location.pool as u8, location.action_index))
        .collect::<BTreeSet<_>>();
    let supplied = response
        .funding
        .signatures
        .iter()
        .map(|signature| (signature.pool as u8, signature.action_index))
        .collect::<BTreeSet<_>>();
    ensure!(
        required.len() == response.funding.signatures.len() && supplied == required,
        "captured funding signature locations differ from the original"
    );

    let funding_proven = prove_pczt(&funding_base)?;
    ensure!(
        effect_hash(&funding_proven)? == funding_effect,
        "fresh funding proof changed effects"
    );
    let funding_request = SigningRequest::new(
        request.funding.request_id,
        request.network,
        request.account_commitment,
        funding_base,
    )?;
    let funding_final = verify_and_finalize(
        &funding_proven,
        &funding_request,
        request.funding.review_hash,
        &response.funding,
    )?;
    ensure!(
        funding_final.txid == funding_effect && funding_final.effect_hash == funding_effect,
        "captured funding response changed effects"
    );

    let payment_pczt = Pczt::parse(&payment_base)
        .map_err(|error| anyhow::anyhow!("parse original payment PCZT: {error:?}"))?;
    let payment_completed = Updater::new(payment_pczt)
        .update_transparent_with(|mut bundle| {
            bundle.update_input_with(0, |mut input| {
                input.set_hash160_preimage(request.funding.ephemeral_pubkey.to_vec());
                Ok(())
            })
        })
        .map_err(|error| anyhow::anyhow!("complete payment preimage: {error:?}"))?
        .finish()
        .serialize()
        .map_err(|error| anyhow::anyhow!("serialize completed payment PCZT: {error:?}"))?;
    ensure!(
        effect_hash(&payment_completed)? == payment_effect,
        "payment completion changed effects"
    );
    let payment_final = finalize_payment(&payment_completed, &request, &response)?;
    ensure!(
        payment_final.0 == payment_effect,
        "captured payment response changed effects"
    );

    let report = json!({
        "schema": "haze-mobile-linked-tex-native-response-verification-v1",
        "synthetic_only": true,
        "profile": "linked_tex_v1",
        "proofsGenerated": true,
        "actualResponse": {
            "bytes": response_wire.len(),
            "sha256": hex::encode(sha256(&response_wire)),
            "provenance": "caller-supplied response path; cryptographic verification alone does not establish native execution; outer actual-capture receipts provide provenance",
        },
        "request": {
            "bytes": request_wire.len(),
            "sha256": hex::encode(sha256(&request_wire)),
            "linkedDigest": hex::encode(request.linked_digest.as_bytes()),
            "reviewHash": hex::encode(review_hash.as_bytes()),
        },
        "fundingFinal": {
            "bytes": funding_final.bytes.len(),
            "sha256": hex::encode(sha256(&funding_final.bytes)),
            "txid": hex::encode(funding_final.txid),
            "effectHash": hex::encode(funding_final.effect_hash),
            "freshProofBytes": funding_proven.len(),
        },
        "paymentFinal": {
            "bytes": payment_final.1.len(),
            "sha256": hex::encode(sha256(&payment_final.1)),
            "txid": hex::encode(payment_final.0),
            "effectHash": hex::encode(payment_effect),
        },
    });
    let mut report_file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(report_path)
        .context("create exclusive linked-TEX verification report")?;
    serde_json::to_writer_pretty(&mut report_file, &report)?;
    report_file.write_all(b"\n")?;
    Ok(())
}

fn validate_fixture_manifest(
    fixture_directory: &Path,
    manifest: &serde_json::Value,
    expected_bindings: &serde_json::Value,
) -> Result<Vec<u8>> {
    let object = manifest.as_object().context("fixture manifest object")?;
    let expected_keys = BTreeSet::from([
        "artifacts",
        "bindings",
        "physical_acceptance",
        "profile",
        "request_ids",
        "review_provenance",
        "schema",
        "source",
        "synthetic_only",
        "synthetic_seed_public",
        "verification",
    ]);
    ensure!(
        object.keys().map(String::as_str).collect::<BTreeSet<_>>() == expected_keys,
        "fixture manifest fields differ from the closed public profile"
    );
    ensure!(
        manifest["schema"] == "haze-mobile-linked-tex-native-vault-fixture-v1"
            && manifest["synthetic_only"] == true
            && manifest["synthetic_seed_public"] == true
            && manifest["source"] == "public BIP39 entropy-zero native vault account"
            && manifest["review_provenance"]
                == "core linked-TEX validator output; not a captured native app envelope"
            && manifest["profile"] == "linked_tex_v1"
            && manifest["physical_acceptance"] == "pending"
            && manifest["request_ids"]
                == json!({
                    "linked": hex::encode(LINKED_REQUEST_ID),
                    "funding": hex::encode(FUNDING_REQUEST_ID),
                    "payment": hex::encode(PAYMENT_REQUEST_ID),
                })
            && manifest.get("bindings") == Some(expected_bindings)
            && manifest["verification"]
                == json!({
                    "signer": "revalidates and signs the complete linked funding and payment pair",
                    "funding_host": "creates a fresh proof, applies the detached Ironwood signature, and extracts the exact effect transaction",
                    "payment_host": "applies the detached DER ECDSA signature and cryptographically extracts the exact child transaction",
                }),
        "fixture manifest provenance or binding is invalid"
    );

    let artifact_entries = manifest["artifacts"]
        .as_object()
        .context("fixture artifact manifest")?;
    ensure!(
        artifact_entries.len() == ARTIFACTS.len(),
        "fixture artifact set differs"
    );
    let mut observed = BTreeMap::new();
    for (name, maximum) in ARTIFACTS {
        let bytes = read_bounded(&fixture_directory.join(name), maximum, name)?;
        ensure!(
            artifact_entries.get(name)
                == Some(&json!({
                    "bytes": bytes.len(),
                    "sha256": hex::encode(sha256(&bytes)),
                })),
            "fixture artifact bytes differ: {name}"
        );
        observed.insert(name, bytes);
    }
    ensure!(
        observed.len() == ARTIFACTS.len(),
        "fixture artifact names are not unique"
    );
    observed
        .remove("response.cbor")
        .context("fixture response artifact")
}

fn ensure_distinct_captured_response(
    fixture_response_path: &Path,
    response_path: &Path,
    fixture_response: &[u8],
    response: &[u8],
) -> Result<()> {
    ensure!(
        !same_file_identity(fixture_response_path, response_path)?,
        "captured response is the fixture-generated response file"
    );
    ensure!(
        response != fixture_response,
        "captured response bytes equal the fixture-generated response"
    );
    Ok(())
}

fn same_file_identity(left: &Path, right: &Path) -> Result<bool> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        let left_metadata = fs::metadata(left)?;
        let right_metadata = fs::metadata(right)?;
        Ok(left_metadata.dev() == right_metadata.dev()
            && left_metadata.ino() == right_metadata.ino())
    }
    #[cfg(not(unix))]
    {
        Ok(fs::canonicalize(left)? == fs::canonicalize(right)?)
    }
}

fn decode_canonical(bytes: &[u8]) -> Result<Message> {
    let message = Message::decode(bytes)?;
    ensure!(
        message.encode()?.as_slice() == bytes,
        "message is not canonical"
    );
    Ok(message)
}

fn read_bounded(path: &Path, maximum: usize, label: &str) -> Result<Vec<u8>> {
    let metadata = fs::symlink_metadata(path)?;
    ensure!(metadata.is_file(), "{label} is not a regular file");
    ensure!(metadata.len() <= maximum as u64, "{label} is oversized");
    let mut bytes = Vec::with_capacity(maximum.min(4096).saturating_add(1));
    File::open(path)?
        .take(maximum as u64 + 1)
        .read_to_end(&mut bytes)?;
    ensure!(bytes.len() <= maximum, "{label} is oversized");
    Ok(bytes)
}

fn native_vault_account_export() -> Result<AccountExport> {
    let coin_type = TEST_NETWORK.network_type().coin_type();
    ensure!(coin_type == 1, "synthetic test-network coin type changed");
    let key = orchard::keys::SpendingKey::from_zip32_seed(
        &SYNTHETIC_VAULT_SEED,
        coin_type,
        zip32::AccountId::ZERO,
    )
    .map_err(|_| anyhow::anyhow!("derive native-vault Orchard key"))?;
    let ufvk = Ufvk::try_from_items(vec![Fvk::Orchard(
        orchard::keys::FullViewingKey::from(&key).to_bytes(),
    )])?
    .encode(&TEST_NETWORK.network_type());
    let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(&SYNTHETIC_VAULT_SEED)
        .context("derive native-vault fingerprint")?;
    let capabilities = AccountCapabilities::new(
        AccountCapabilities::VERIFY_ORCHARD_RECEIVE
            | AccountCapabilities::SIGN_IRONWOOD
            | AccountCapabilities::SIGN_MIXED_POOL_V1,
    )?;
    AccountExport::new(
        NetworkId::Testnet,
        0,
        SeedFingerprint::new(fingerprint.to_bytes()),
        ufvk,
        capabilities,
    )
    .map_err(Into::into)
}

fn native_vault_tex_extension(account: &AccountExport) -> Result<TexAccountExtension> {
    let transparent =
        AccountPrivKey::from_seed(&TEST_NETWORK, &SYNTHETIC_VAULT_SEED, zip32::AccountId::ZERO)
            .map_err(|error| anyhow::anyhow!("derive TEX account key: {error:?}"))?;
    TexAccountExtension::new(
        NetworkId::Testnet,
        0,
        account.account_commitment,
        transparent
            .to_account_pubkey()
            .serialize()
            .as_slice()
            .try_into()
            .context("serialize TEX account public key")?,
        TexCapabilities::new(TexCapabilities::SIGN_LINKED_TEX)?,
    )
    .map_err(Into::into)
}

fn finalize_payment(
    payment_pczt: &[u8],
    request: &LinkedTexRequest,
    response: &haze_protocol::LinkedTexResponse,
) -> Result<([u8; 32], Vec<u8>)> {
    let payment_pczt = Pczt::parse(payment_pczt)
        .map_err(|error| anyhow::anyhow!("parse completed payment PCZT: {error:?}"))?;
    let mut signer = Signer::new(payment_pczt)
        .map_err(|error| anyhow::anyhow!("construct payment signer: {error:?}"))?;
    let signature = secp256k1::ecdsa::Signature::from_der(response.payment.signature.as_bytes())
        .context("parse payment ECDSA signature")?;
    signer
        .append_transparent_signature(response.payment.input_index as usize, signature)
        .map_err(|error| anyhow::anyhow!("apply payment ECDSA signature: {error:?}"))?;
    let finalized = SpendFinalizer::new(signer.finish())
        .finalize_spends()
        .map_err(|error| anyhow::anyhow!("finalize payment spend: {error:?}"))?;
    let transaction = TransactionExtractor::new(finalized)
        .extract()
        .map_err(|error| anyhow::anyhow!("extract payment transaction: {error:?}"))?;
    let txid = *transaction.txid().as_ref();
    ensure!(
        txid == *request.payment.effect_hash.as_bytes(),
        "payment final txid differs from requested effects"
    );
    let mut bytes = Vec::new();
    transaction.write(&mut bytes)?;
    Ok((txid, bytes))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn expected_bindings() -> serde_json::Value {
        json!({
            "account_commitment": "account",
            "tex_context_commitment": "tex",
            "linked_digest": "linked",
            "review_hash": "review",
            "funding_effect_hash": "funding-effect",
            "funding_final_txid": "funding-effect",
            "payment_effect_hash": "payment-effect",
            "payment_final_txid": "payment-effect",
        })
    }

    fn write_manifest_fixture(directory: &Path) -> serde_json::Value {
        let mut artifacts = serde_json::Map::new();
        for (name, _) in ARTIFACTS {
            let bytes = format!("fixture:{name}").into_bytes();
            fs::write(directory.join(name), &bytes).unwrap();
            artifacts.insert(
                name.to_owned(),
                json!({
                    "bytes": bytes.len(),
                    "sha256": hex::encode(sha256(&bytes)),
                }),
            );
        }
        json!({
            "schema": "haze-mobile-linked-tex-native-vault-fixture-v1",
            "synthetic_only": true,
            "synthetic_seed_public": true,
            "source": "public BIP39 entropy-zero native vault account",
            "review_provenance": "core linked-TEX validator output; not a captured native app envelope",
            "profile": "linked_tex_v1",
            "request_ids": {
                "linked": hex::encode(LINKED_REQUEST_ID),
                "funding": hex::encode(FUNDING_REQUEST_ID),
                "payment": hex::encode(PAYMENT_REQUEST_ID),
            },
            "bindings": expected_bindings(),
            "verification": {
                "signer": "revalidates and signs the complete linked funding and payment pair",
                "funding_host": "creates a fresh proof, applies the detached Ironwood signature, and extracts the exact effect transaction",
                "payment_host": "applies the detached DER ECDSA signature and cryptographically extracts the exact child transaction",
            },
            "physical_acceptance": "pending",
            "artifacts": artifacts,
        })
    }

    #[test]
    fn manifest_validation_rejects_changed_and_non_exact_artifact_sets_before_proving() {
        let temporary = tempfile::tempdir().unwrap();
        let mut manifest = write_manifest_fixture(temporary.path());
        validate_fixture_manifest(temporary.path(), &manifest, &expected_bindings()).unwrap();

        let request_frames = temporary.path().join("request-frames.json");
        let original = fs::read(&request_frames).unwrap();
        fs::write(&request_frames, b"changed").unwrap();
        assert!(
            validate_fixture_manifest(temporary.path(), &manifest, &expected_bindings()).is_err()
        );
        fs::write(&request_frames, original).unwrap();

        let removed = manifest["artifacts"]
            .as_object_mut()
            .unwrap()
            .remove("payment-final.tx")
            .unwrap();
        assert!(
            validate_fixture_manifest(temporary.path(), &manifest, &expected_bindings()).is_err()
        );
        manifest["artifacts"]
            .as_object_mut()
            .unwrap()
            .insert("payment-final.tx".to_owned(), removed);
        manifest["artifacts"].as_object_mut().unwrap().insert(
            "unexpected.bin".to_owned(),
            json!({"bytes": 0, "sha256": ""}),
        );
        assert!(
            validate_fixture_manifest(temporary.path(), &manifest, &expected_bindings()).is_err()
        );
    }

    #[test]
    fn manifest_validation_rejects_changed_request_ids_and_bindings_before_proving() {
        let temporary = tempfile::tempdir().unwrap();
        let mut manifest = write_manifest_fixture(temporary.path());
        manifest["request_ids"]["funding"] = json!(hex::encode([0x75; 32]));
        assert!(
            validate_fixture_manifest(temporary.path(), &manifest, &expected_bindings()).is_err()
        );

        manifest = write_manifest_fixture(temporary.path());
        manifest["bindings"]["payment_effect_hash"] = json!("changed");
        assert!(
            validate_fixture_manifest(temporary.path(), &manifest, &expected_bindings()).is_err()
        );
    }

    #[test]
    fn captured_response_must_not_echo_the_fixture_response() {
        let temporary = tempfile::tempdir().unwrap();
        let fixture = temporary.path().join("fixture.cbor");
        let copied = temporary.path().join("copied.cbor");
        fs::write(&fixture, b"fixture response").unwrap();
        fs::write(&copied, b"fixture response").unwrap();

        assert!(
            ensure_distinct_captured_response(
                &fixture,
                &fixture,
                b"fixture response",
                b"fixture response",
            )
            .is_err()
        );
        assert!(
            ensure_distinct_captured_response(
                &fixture,
                &copied,
                b"fixture response",
                b"fixture response",
            )
            .is_err()
        );
        fs::write(&copied, b"captured response").unwrap();
        ensure_distinct_captured_response(
            &fixture,
            &copied,
            b"fixture response",
            b"captured response",
        )
        .unwrap();
    }
}
