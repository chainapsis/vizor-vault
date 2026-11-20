use std::{env, fs, path::PathBuf, process::ExitCode};

use anyhow::{Context, Result, bail};
use pczt::Pczt;
use serde_json::json;
use vault_core::{AccountContext, Policy, validate_signing_request};
use vault_protocol::{
    AccountCommitment, AccountExport, Message, NetworkId, RequestDigest, RequestId, ReviewHash,
    SigningRequest, SigningResponse,
};
use vault_test_host::{
    finalization::verify_and_finalize,
    fixture::{
        CHANGE_VALUE, EXTERNAL_MEMO_TEXT, EXTERNAL_VALUE, FEE_VALUE, INPUT_VALUE,
        SYNTHETIC_SENDER_SEED, add_unknown_proprietary_metadata, add_unsupported_orchard_pool,
        build_fixture, build_nonowned_change_fixture, build_nonowned_input_fixture, effect_hash,
        inject_dummy_spending_key, inject_incorrect_note_commitment, mutate_consensus_branch,
        mutate_expiry_height, mutate_ironwood_value_sum, mutate_transaction_version, prove_pczt,
        replace_action_randomized_key, replace_action_spend_rho, resign_dummy_action,
        set_reserved_tx_modifiable_bit, sha256,
    },
    signed_fixture::sign_fixture,
};

mod app_fault_fixture;

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("{error:#}");
            ExitCode::FAILURE
        }
    }
}

fn run() -> Result<()> {
    let mut args = env::args().skip(1);
    match args.next().as_deref() {
        Some("fee-review-projections") => {
            let source = args.next().map(PathBuf::from).context("source tree")?;
            let destination = args
                .next()
                .map(PathBuf::from)
                .context("fresh destination")?;
            if args.next().is_some() {
                bail!("usage: vault-test-host fee-review-projections <source> <destination>");
            }
            vault_test_host::schema2_review::write_fee_warning_projections(&source, &destination)
        }
        Some("byte-boundary-fixtures") => {
            let destination = args
                .next()
                .map(PathBuf::from)
                .context("usage: vault-test-host byte-boundary-fixtures <destination>")?;
            if args.next().is_some() {
                bail!("usage: vault-test-host byte-boundary-fixtures <destination>");
            }
            vault_test_host::byte_boundary_fixture::write_fixtures(&destination)
        }
        Some("intake-budget-fixtures") => {
            let destination = args
                .next()
                .map(PathBuf::from)
                .context("usage: vault-test-host intake-budget-fixtures <destination>")?;
            if args.next().is_some() {
                bail!("usage: vault-test-host intake-budget-fixtures <destination>");
            }
            vault_test_host::intake_budget_fixture::write_fixtures(&destination)
        }
        Some("source-part-boundary-fixtures") => {
            let destination = args
                .next()
                .map(PathBuf::from)
                .context("usage: vault-test-host source-part-boundary-fixtures <destination>")?;
            if args.next().is_some() {
                bail!("usage: vault-test-host source-part-boundary-fixtures <destination>");
            }
            vault_test_host::transport_boundary_fixture::write_fixtures(&destination)
        }
        Some("app-fault-fixtures") => {
            let destination = args
                .next()
                .map(PathBuf::from)
                .context("usage: vault-test-host app-fault-fixtures <destination>")?;
            if args.next().is_some() {
                bail!("usage: vault-test-host app-fault-fixtures <destination>");
            }
            app_fault_fixture::write_fixtures(&destination)
        }
        Some("companion-return-faults") => {
            let mut account_export = None;
            let mut account_export_sha256 = None;
            let mut request = None;
            let mut request_sha256 = None;
            let mut response = None;
            let mut response_sha256 = None;
            let mut output = None;
            while let Some(flag) = args.next() {
                let value = args.next().with_context(|| {
                    format!("missing value for companion-return-faults flag {flag}")
                })?;
                let slot = match flag.as_str() {
                    "--account-export" => &mut account_export,
                    "--account-export-sha256" => &mut account_export_sha256,
                    "--request" => &mut request,
                    "--request-sha256" => &mut request_sha256,
                    "--response" => &mut response,
                    "--response-sha256" => &mut response_sha256,
                    "--output" => &mut output,
                    _ => bail!("unknown companion-return-faults flag: {flag}"),
                };
                if slot.replace(value).is_some() {
                    bail!("duplicate companion-return-faults flag: {flag}");
                }
            }
            let required = |value: Option<String>, name: &str| {
                value.with_context(|| format!("missing companion-return-faults flag: {name}"))
            };
            let inputs = app_fault_fixture::CompanionReturnFaultInputs {
                account_export: app_fault_fixture::DigestedInput {
                    path: PathBuf::from(required(account_export, "--account-export")?),
                    sha256: app_fault_fixture::parse_sha256(&required(
                        account_export_sha256,
                        "--account-export-sha256",
                    )?)?,
                },
                request: app_fault_fixture::DigestedInput {
                    path: PathBuf::from(required(request, "--request")?),
                    sha256: app_fault_fixture::parse_sha256(&required(
                        request_sha256,
                        "--request-sha256",
                    )?)?,
                },
                response: app_fault_fixture::DigestedInput {
                    path: PathBuf::from(required(response, "--response")?),
                    sha256: app_fault_fixture::parse_sha256(&required(
                        response_sha256,
                        "--response-sha256",
                    )?)?,
                },
            };
            app_fault_fixture::write_companion_return_faults(
                &inputs,
                &PathBuf::from(required(output, "--output")?),
            )
        }
        Some("vault-shared-fixture") => {
            let destination = args
                .next()
                .map(PathBuf::from)
                .unwrap_or_else(|| PathBuf::from("artifacts/vault-shared-fixture"));
            if args.next().is_some() {
                bail!("usage: vault-test-host vault-shared-fixture [destination]");
            }
            vault_test_host::shared_spend_fixture::write_fixture(&destination)
        }
        Some("verify-vault-shared-response") => {
            let path = args
                .next()
                .map(PathBuf::from)
                .context("usage: vault-test-host verify-vault-shared-response <response.cbor>")?;
            if args.next().is_some() {
                bail!("usage: vault-test-host verify-vault-shared-response <response.cbor>");
            }
            vault_test_host::shared_spend_fixture::verify_response(&read_mobile_response(path)?)?;
            println!(
                "Shared response: schema-2 review, exact original signatures, proofs, finalization and unchanged effects passed (public fixture only)."
            );
            Ok(())
        }
        Some("shared-response-qr-fixture") => {
            let path = args
                .next()
                .map(PathBuf::from)
                .context("expected public shared response.cbor")?;
            let destination = args
                .next()
                .map(PathBuf::from)
                .unwrap_or_else(|| PathBuf::from("artifacts/shared-response-qr"));
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host shared-response-qr-fixture <response.cbor> [destination]"
                );
            }
            vault_test_host::qr_fixture::write_shared_response_fixture(
                &destination,
                &read_mobile_response(path)?,
            )
        }
        Some("native-producer-request-qr-fixture") => {
            let profile = args.next().context("expected native producer profile")?;
            let destination = args
                .next()
                .map(PathBuf::from)
                .context("expected destination")?;
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host native-producer-request-qr-fixture <profile> <destination>"
                );
            }
            let profile =
                vault_test_host::native_producer_spend_fixture::NativeProducerProfile::parse(
                    &profile,
                )?;
            vault_test_host::qr_fixture::write_native_producer_request_fixture(
                &destination,
                profile,
            )
        }
        Some("native-producer-response-qr-fixture") => {
            let profile = args.next().context("expected native producer profile")?;
            let response = args
                .next()
                .map(PathBuf::from)
                .context("expected response.cbor")?;
            let destination = args
                .next()
                .map(PathBuf::from)
                .context("expected destination")?;
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host native-producer-response-qr-fixture <profile> <response.cbor> <destination>"
                );
            }
            let profile =
                vault_test_host::native_producer_spend_fixture::NativeProducerProfile::parse(
                    &profile,
                )?;
            vault_test_host::qr_fixture::write_native_producer_response_fixture(
                &destination,
                profile,
                &read_mobile_response(response)?,
            )
        }
        Some("verify-native-producer-response-frames") => {
            let profile = args.next().context("expected native producer profile")?;
            let frames = args
                .next()
                .map(PathBuf::from)
                .context("expected decoded-frames.json")?;
            let response = args
                .next()
                .map(PathBuf::from)
                .context("expected response.cbor")?;
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host verify-native-producer-response-frames <profile> <decoded-frames.json> <response.cbor>"
                );
            }
            let profile =
                vault_test_host::native_producer_spend_fixture::NativeProducerProfile::parse(
                    &profile,
                )?;
            vault_test_host::qr_fixture::verify_native_producer_response_frames(
                &frames,
                profile,
                &read_mobile_response(response)?,
            )
        }
        Some("native-corpus-request-qr-fixture") => {
            let case = args.next().context("expected native corpus case")?;
            let destination = args
                .next()
                .map(PathBuf::from)
                .context("expected destination")?;
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host native-corpus-request-qr-fixture <case> <destination>"
                );
            }
            let case = vault_test_host::native_producer_corpus::NativeCorpusCase::parse(&case)?;
            vault_test_host::qr_fixture::write_native_corpus_request_fixture(&destination, case)
        }
        Some("native-corpus-response-qr-fixture") => {
            let case = args.next().context("expected native corpus case")?;
            let response = args
                .next()
                .map(PathBuf::from)
                .context("expected response.cbor")?;
            let destination = args
                .next()
                .map(PathBuf::from)
                .context("expected destination")?;
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host native-corpus-response-qr-fixture <case> <response.cbor> <destination>"
                );
            }
            let case = vault_test_host::native_producer_corpus::NativeCorpusCase::parse(&case)?;
            vault_test_host::qr_fixture::write_native_corpus_response_fixture(
                &destination,
                case,
                &read_mobile_response(response)?,
            )
        }
        Some("verify-native-corpus-response-frames") => {
            let case = args.next().context("expected native corpus case")?;
            let frames = args
                .next()
                .map(PathBuf::from)
                .context("expected decoded-frames.json")?;
            let response = args
                .next()
                .map(PathBuf::from)
                .context("expected response.cbor")?;
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host verify-native-corpus-response-frames <case> <decoded-frames.json> <response.cbor>"
                );
            }
            let case = vault_test_host::native_producer_corpus::NativeCorpusCase::parse(&case)?;
            vault_test_host::qr_fixture::verify_native_corpus_response_frames(
                &frames,
                case,
                &read_mobile_response(response)?,
            )
        }
        Some("verify-native-corpus-account-frames") => {
            let case = args.next().context("expected native corpus case")?;
            let frames = args
                .next()
                .map(PathBuf::from)
                .context("expected decoded-frames.json")?;
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host verify-native-corpus-account-frames <case> <decoded-frames.json>"
                );
            }
            let case = vault_test_host::native_producer_corpus::NativeCorpusCase::parse(&case)?;
            vault_test_host::qr_fixture::verify_native_corpus_account_frames(&frames, case)
        }
        Some("immediate-corpus-request-qr-fixture") => {
            let case = args.next().context("expected native Immediate case")?;
            let destination = args
                .next()
                .map(PathBuf::from)
                .context("expected destination")?;
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host immediate-corpus-request-qr-fixture <case> <destination>"
                );
            }
            let case = vault_test_host::native_immediate_corpus::NativeImmediateCase::parse(&case)?;
            vault_test_host::qr_fixture::write_native_immediate_request_fixture(&destination, case)
        }
        Some("immediate-corpus-response-qr-fixture") => {
            let case = args.next().context("expected native Immediate case")?;
            let response = args
                .next()
                .map(PathBuf::from)
                .context("expected response.cbor")?;
            let destination = args
                .next()
                .map(PathBuf::from)
                .context("expected destination")?;
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host immediate-corpus-response-qr-fixture <case> <response.cbor> <destination>"
                );
            }
            let case = vault_test_host::native_immediate_corpus::NativeImmediateCase::parse(&case)?;
            vault_test_host::qr_fixture::write_native_immediate_response_fixture(
                &destination,
                case,
                &read_mobile_response(response)?,
            )
        }
        Some("verify-immediate-corpus-response-frames") => {
            let case = args.next().context("expected native Immediate case")?;
            let frames = args
                .next()
                .map(PathBuf::from)
                .context("expected decoded-frames.json")?;
            let response = args
                .next()
                .map(PathBuf::from)
                .context("expected response.cbor")?;
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host verify-immediate-corpus-response-frames <case> <decoded-frames.json> <response.cbor>"
                );
            }
            let case = vault_test_host::native_immediate_corpus::NativeImmediateCase::parse(&case)?;
            vault_test_host::qr_fixture::verify_native_immediate_response_frames(
                &frames,
                case,
                &read_mobile_response(response)?,
            )
        }
        Some("verify-immediate-corpus-account-frames") => {
            let case = args.next().context("expected native Immediate case")?;
            let frames = args
                .next()
                .map(PathBuf::from)
                .context("expected decoded-frames.json")?;
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host verify-immediate-corpus-account-frames <case> <decoded-frames.json>"
                );
            }
            let case = vault_test_host::native_immediate_corpus::NativeImmediateCase::parse(&case)?;
            vault_test_host::qr_fixture::verify_native_immediate_account_frames(&frames, case)
        }
        Some("finalize-immediate-corpus-response") => {
            let case = args.next().context("expected native Immediate case")?;
            let response = args
                .next()
                .map(PathBuf::from)
                .context("expected response.cbor")?;
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host finalize-immediate-corpus-response <case> <response.cbor>"
                );
            }
            let case = vault_test_host::native_immediate_corpus::NativeImmediateCase::parse(&case)?;
            let txid = vault_test_host::native_immediate_corpus::verify_and_finalize_case_response(
                case,
                &read_mobile_response(response)?,
            )?;
            println!(
                "{}",
                serde_json::to_string(&serde_json::json!({
                    "schema": "vault.native-immediate-response-finalization.v1",
                    "case": case.label(),
                    "network": match case.network() {
                        vault_protocol::NetworkId::Mainnet => "mainnet",
                        vault_protocol::NetworkId::Testnet => "testnet",
                    },
                    "txid": hex::encode(txid),
                    "proof_and_extraction_verified": true,
                    "all_note_selection_authenticated": false,
                }))?
            );
            Ok(())
        }
        Some("verify-shared-response-frames") => {
            let frames = args
                .next()
                .map(PathBuf::from)
                .context("expected decoded-frames.json")?;
            let response = args
                .next()
                .map(PathBuf::from)
                .context("expected response.cbor")?;
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host verify-shared-response-frames <decoded-frames.json> <response.cbor>"
                );
            }
            vault_test_host::qr_fixture::verify_shared_response_frames(
                &frames,
                &read_mobile_response(response)?,
            )
        }
        Some("verify-account-export-frames") => {
            let frames = args
                .next()
                .map(PathBuf::from)
                .context("expected decoded-frames.json")?;
            let account_export = args
                .next()
                .map(PathBuf::from)
                .context("expected account-export.cbor")?;
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host verify-account-export-frames <decoded-frames.json> <account-export.cbor>"
                );
            }
            vault_test_host::qr_fixture::verify_account_export_frames(
                &frames,
                &read_mobile_response(account_export)?,
            )
        }
        Some("verify-account-context-frames") => {
            let frames = args
                .next()
                .map(PathBuf::from)
                .context("expected decoded-frames.json")?;
            let account = args
                .next()
                .map(PathBuf::from)
                .context("expected account-export.cbor")?;
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host verify-account-context-frames <decoded-frames.json> <account-export.cbor>"
                );
            }
            vault_test_host::qr_fixture::verify_vault_account_context_frames(
                &frames,
                &read_mobile_response(account)?,
            )
        }
        Some("companion-account-vectors") => {
            let destination = args
                .next()
                .map(PathBuf::from)
                .context("usage: vault-test-host companion-account-vectors <destination.json>")?;
            if args.next().is_some() {
                bail!("usage: vault-test-host companion-account-vectors <destination.json>");
            }
            vault_test_host::qr_fixture::write_companion_account_vectors(&destination)
        }
        Some("vault-receive-fixture") => {
            let destination = args
                .next()
                .map(PathBuf::from)
                .unwrap_or_else(|| PathBuf::from("fixtures/native-vault/receive-addresses.json"));
            if args.next().is_some() {
                bail!("usage: vault-test-host vault-receive-fixture [destination]");
            }
            vault_test_host::receive_fixture::write_fixture(&destination)
        }
        Some("vault-fixture") => {
            let destination = args
                .next()
                .map(PathBuf::from)
                .unwrap_or_else(|| PathBuf::from("fixtures/native-vault"));
            if args.next().is_some() {
                bail!("usage: vault-test-host vault-fixture [destination]");
            }
            vault_test_host::vault_fixture::write_fixture(&destination)
        }
        Some("vault-mainnet-fixture") => {
            let destination = args
                .next()
                .map(PathBuf::from)
                .unwrap_or_else(|| PathBuf::from("fixtures/native-vault-v2/mainnet"));
            if args.next().is_some() {
                bail!("usage: vault-test-host vault-mainnet-fixture [destination]");
            }
            vault_test_host::vault_fixture::write_network_fixture(
                &destination,
                vault_protocol::NetworkId::Mainnet,
            )
        }
        Some("vault-testnet-catalog") => {
            let destination = args
                .next()
                .map(PathBuf::from)
                .unwrap_or_else(|| PathBuf::from("fixtures/native-vault-v2/testnet"));
            if args.next().is_some() {
                bail!("usage: vault-test-host vault-testnet-catalog [destination]");
            }
            vault_test_host::vault_fixture::write_historical_testnet_manifest(&destination)
        }
        Some("vault-compiled-account-fixture") => {
            let destination = args
                .next()
                .map(PathBuf::from)
                .unwrap_or_else(|| PathBuf::from("artifacts/vault-compiled-account-fixture"));
            if args.next().is_some() {
                bail!("usage: vault-test-host vault-compiled-account-fixture [destination]");
            }
            vault_test_host::qr_fixture::write_vault_compiled_account_fixture(&destination)
        }
        Some("verify-mobile-response") => {
            let path = args
                .next()
                .map(PathBuf::from)
                .context("usage: vault-test-host verify-mobile-response <response.cbor>")?;
            if args.next().is_some() {
                bail!("usage: vault-test-host verify-mobile-response <response.cbor>");
            }
            verify_mobile_response(path, false)
        }
        Some("verify-vault-response") => {
            let first = args.next().context(
                "usage: vault-test-host verify-vault-response [--network testnet|mainnet] <response.cbor>",
            )?;
            let (network, path) = if first == "--network" {
                let network = parse_vault_network(&args.next().context(
                    "usage: vault-test-host verify-vault-response [--network testnet|mainnet] <response.cbor>",
                )?)?;
                let path = args.next().map(PathBuf::from).context(
                    "usage: vault-test-host verify-vault-response [--network testnet|mainnet] <response.cbor>",
                )?;
                (network, path)
            } else {
                (NetworkId::Testnet, PathBuf::from(first))
            };
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host verify-vault-response [--network testnet|mainnet] <response.cbor>"
                );
            }
            verify_vault_response(path, network)
        }
        Some(
            command @ ("qr-fixture"
            | "round-qr-fixture"
            | "account-qr-fixture"
            | "vault-request-qr-fixture"
            | "vault-account-context-qr-fixture"),
        ) => {
            let destination = args.next().map(PathBuf::from).unwrap_or_else(|| {
                PathBuf::from(match command {
                    "account-qr-fixture" => "artifacts/account-qr/expected",
                    "vault-request-qr-fixture" => "artifacts/vault-request-qr/expected",
                    "vault-account-context-qr-fixture" => {
                        "artifacts/vault-account-context-qr/expected"
                    }
                    _ => "artifacts/qr-fixture",
                })
            });
            if args.next().is_some() {
                bail!("usage: vault-test-host {command} [destination]");
            }
            if command == "round-qr-fixture" {
                vault_test_host::qr_fixture::write_signing_round_fixture(&destination)
            } else if command == "account-qr-fixture" {
                vault_test_host::qr_fixture::write_account_fixture(&destination)
            } else if command == "vault-request-qr-fixture" {
                vault_test_host::qr_fixture::write_vault_request_fixture(&destination)
            } else if command == "vault-account-context-qr-fixture" {
                vault_test_host::qr_fixture::write_vault_account_context_fixture(&destination)
            } else {
                vault_test_host::qr_fixture::write_fixture(&destination)
            }
        }
        Some(command @ ("verify-account-frames" | "verify-vault-request-frames")) => {
            let path = args.next().map(PathBuf::from).with_context(|| {
                format!("usage: vault-test-host {command} <decoded-frames.json>")
            })?;
            if args.next().is_some() {
                bail!("usage: vault-test-host {command} <decoded-frames.json>");
            }
            if command == "verify-account-frames" {
                vault_test_host::qr_fixture::verify_account_frames(&path)
            } else {
                vault_test_host::qr_fixture::verify_vault_request_frames(&path)
            }
        }
        Some("response-qr-fixture") => {
            let response = args
                .next()
                .map(PathBuf::from)
                .context("expected response.cbor")?;
            let destination = args
                .next()
                .map(PathBuf::from)
                .unwrap_or_else(|| PathBuf::from("artifacts/response-qr/expected"));
            if args.next().is_some() {
                bail!("usage: vault-test-host response-qr-fixture <response.cbor> [destination]");
            }
            let bytes = read_mobile_response(response)?;
            verify_mobile_response_bytes(&bytes, true)?;
            vault_test_host::qr_fixture::write_response_fixture(&destination, &bytes)
        }
        Some(
            command @ ("verify-response-frames"
            | "verify-response-transport"
            | "verify-independent-response-transport"),
        ) => {
            let frames = args
                .next()
                .map(PathBuf::from)
                .context("expected decoded-frames.json")?;
            let response = args
                .next()
                .map(PathBuf::from)
                .context("expected response.cbor")?;
            if args.next().is_some() {
                bail!("usage: vault-test-host {command} <decoded-frames.json> <response.cbor>");
            }
            let bytes = read_mobile_response(response)?;
            if command == "verify-independent-response-transport" {
                vault_test_host::qr_fixture::verify_independent_response_frames(&frames, &bytes)?;
            } else {
                vault_test_host::qr_fixture::verify_response_frames(&frames, &bytes)?;
            }
            if command == "verify-response-frames" {
                verify_mobile_response_bytes(&bytes, true)
            } else {
                Ok(())
            }
        }
        Some("generate") => {
            let destination = args
                .next()
                .map(PathBuf::from)
                .unwrap_or_else(|| PathBuf::from("fixtures/ordinary-send"));
            if args.next().is_some() {
                bail!("usage: vault-test-host generate [destination]");
            }
            generate(destination)
        }
        Some("reprove") => {
            let base = args
                .next()
                .map(PathBuf::from)
                .unwrap_or_else(|| PathBuf::from("fixtures/ordinary-send/base.pczt"));
            if args.next().is_some() {
                bail!("usage: vault-test-host reprove [base.pczt]");
            }
            reprove(base)
        }
        _ => bail!(
            "usage: vault-test-host <app-fault-fixtures <destination> | companion-account-vectors <destination.json> | generate [destination] | reprove [base.pczt] | qr-fixture [destination] | round-qr-fixture [destination] | account-qr-fixture [destination] | vault-request-qr-fixture [destination] | native-producer-request-qr-fixture <profile> <destination> | native-producer-response-qr-fixture <profile> <response.cbor> <destination> | verify-native-producer-response-frames <profile> <decoded-frames.json> <response.cbor> | native-corpus-request-qr-fixture <case> <destination> | native-corpus-response-qr-fixture <case> <response.cbor> <destination> | verify-native-corpus-account-frames <case> <decoded-frames.json> | verify-native-corpus-response-frames <case> <decoded-frames.json> <response.cbor> | immediate-corpus-request-qr-fixture <case> <destination> | immediate-corpus-response-qr-fixture <case> <response.cbor> <destination> | verify-immediate-corpus-account-frames <case> <decoded-frames.json> | verify-immediate-corpus-response-frames <case> <decoded-frames.json> <response.cbor> | finalize-immediate-corpus-response <case> <response.cbor> | vault-pairing-context-qr-fixture [destination] | vault-compiled-account-fixture [destination] | response-qr-fixture <response.cbor> [destination] | verify-response-frames <decoded-frames.json> <response.cbor> | verify-response-transport <decoded-frames.json> <response.cbor> | verify-account-frames <decoded-frames.json> | verify-vault-request-frames <decoded-frames.json> | verify-account-export-frames <decoded-frames.json> <account-export.cbor> | verify-pairing-context-frames <decoded-frames.json> <expected-kind9.cbor> | vault-fixture [destination] | vault-mainnet-fixture [destination] | vault-testnet-catalog [destination] | verify-mobile-response <response.cbor> | verify-vault-response [--network testnet|mainnet] <response.cbor> | vault-shared-fixture [destination] | verify-shared-response-frames <decoded-frames.json> <response.cbor>>"
        ),
    }
}

fn verify_mobile_response(path: PathBuf, vault: bool) -> Result<()> {
    verify_mobile_response_bytes(&read_mobile_response(path)?, vault)
}

fn verify_vault_response(path: PathBuf, network: NetworkId) -> Result<()> {
    verify_response_bytes(&read_mobile_response(path)?, Some(network))
}

fn parse_vault_network(value: &str) -> Result<NetworkId> {
    match value {
        "testnet" => Ok(NetworkId::Testnet),
        "mainnet" => Ok(NetworkId::Mainnet),
        _ => bail!("vault response network must be testnet or mainnet"),
    }
}

fn read_mobile_response(path: PathBuf) -> Result<Vec<u8>> {
    use std::io::Read;
    // Fixed public fixtures: this CLI never accepts a production account/key.
    let mut bytes = Vec::new();
    fs::File::open(path)?
        .take(vault_protocol::MAX_ENVELOPE_BYTES as u64 + 1)
        .read_to_end(&mut bytes)?;
    Ok(bytes)
}

fn verify_mobile_response_bytes(bytes: &[u8], vault: bool) -> Result<()> {
    verify_response_bytes(bytes, vault.then_some(NetworkId::Testnet))
}

fn verify_response_bytes(bytes: &[u8], vault_network: Option<NetworkId>) -> Result<()> {
    let message =
        Message::decode_for_ur_type(vault_protocol::UrMessageType::SignResponse.as_str(), bytes)?;
    if message.encode()? != bytes {
        bail!("response must be canonical");
    }
    let Message::SigningResponse(response) = message else {
        bail!("expected a canonical signing response");
    };
    let (request_bytes, manifest_bytes, proven_bytes): (&[u8], &[u8], &[u8]) = match vault_network {
        Some(NetworkId::Testnet) => (
            include_bytes!("../../../fixtures/native-vault/request.cbor"),
            include_bytes!("../../../fixtures/native-vault/manifest.json"),
            include_bytes!("../../../fixtures/native-vault/proven.pczt"),
        ),
        Some(NetworkId::Mainnet) => (
            include_bytes!(concat!(
                "../../../fixtures/native-vault-v2/mainnet/",
                "mainnet-request.cbor"
            )),
            include_bytes!(concat!(
                "../../../fixtures/native-vault-v2/mainnet/",
                "mainnet-manifest.json"
            )),
            include_bytes!(concat!(
                "../../../fixtures/native-vault-v2/mainnet/",
                "mainnet-proven.pczt"
            )),
        ),
        None => (
            include_bytes!("../../../fixtures/ordinary-send/request.cbor"),
            include_bytes!("../../../fixtures/ordinary-send/manifest.json"),
            include_bytes!("../../../fixtures/ordinary-send/proven.pczt"),
        ),
    };
    let Message::SigningRequest(request) = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::SignRequest.as_str(),
        request_bytes,
    )?
    else {
        bail!("invalid request fixture");
    };
    let manifest: serde_json::Value = serde_json::from_slice(manifest_bytes)?;
    let expected_review = ReviewHash::new(
        hex::decode(
            manifest["review_hash"]
                .as_str()
                .context("missing frozen review hash")?,
        )?
        .try_into()
        .map_err(|_| anyhow::anyhow!("invalid frozen review hash"))?,
    );
    let finalized = verify_and_finalize(proven_bytes, &request, expected_review, &response)?;
    if finalized.txid != finalized.effect_hash || finalized.bytes.is_empty() {
        bail!("final transaction effects differ");
    }
    println!(
        "Native response: exact original PCZT, required signatures, proofs, finalization and unchanged effects passed (synthetic host only)."
    );
    Ok(())
}

fn generate(destination: PathBuf) -> Result<()> {
    let fixture = build_fixture()?;
    let signed = sign_fixture(&fixture)?;
    let review_hash = signed.response.review_hash;
    let account = AccountContext::from_ufvk(
        signed.account_export.network,
        &signed.account_export.canonical_ufvk,
        signed.account_export.account_commitment,
    )
    .context("construct account context for negative vectors")?;

    let mut artifacts = vec![
        ("base.pczt".to_owned(), fixture.base_pczt.clone()),
        ("signer-view.pczt".to_owned(), fixture.signer_pczt.clone()),
        ("proven.pczt".to_owned(), fixture.proven_pczt.clone()),
        (
            "account-export.cbor".to_owned(),
            signed.account_wire.clone(),
        ),
        ("request.cbor".to_owned(), signed.request_wire.clone()),
        ("response.cbor".to_owned(), signed.response_wire.clone()),
        (
            "review.json".to_owned(),
            serde_json::to_vec_pretty(&signed.review)?,
        ),
        ("final.tx".to_owned(), signed.finalized.bytes.clone()),
        (
            "addresses.json".to_owned(),
            serde_json::to_vec_pretty(&json!({
                "network": "testnet",
                "account_index": 0,
                "sender": &fixture.sender_address,
                "external_recipient": &fixture.recipient_address,
                "internal_change": &fixture.change_address,
            }))?,
        ),
        (
            "negative/unsupported-batch-signer-view.pczt".to_owned(),
            fixture.unsupported_batch_pczt.clone(),
        ),
    ];

    let mut positive_vectors = Vec::new();
    let mut negative_vectors = Vec::new();
    let response_mutations = [
        (
            "wrong-request-response",
            "replace response.request_id with 0x52 repeated 32 times",
            SigningResponse {
                request_id: RequestId::new([0x52; 32]),
                ..signed.response.clone()
            },
        ),
        (
            "wrong-digest-response",
            "replace response.request_digest with 0x53 repeated 32 times",
            SigningResponse {
                request_digest: RequestDigest::new([0x53; 32]),
                ..signed.response.clone()
            },
        ),
        (
            "wrong-review-response",
            "replace response.review_hash with 0x54 repeated 32 times",
            SigningResponse {
                review_hash: ReviewHash::new([0x54; 32]),
                ..signed.response.clone()
            },
        ),
        (
            "unexpected-index-response",
            "toggle the sole signature action index between the two padded actions",
            {
                let mut response = signed.response.clone();
                response.signatures[0].action_index ^= 1;
                response
            },
        ),
        (
            "corrupt-signature-response",
            "flip bit 0 of byte 0 in the sole RedPallas signature",
            {
                let mut response = signed.response.clone();
                response.signatures[0].signature[0] ^= 1;
                response
            },
        ),
    ];
    for (name, mutation, response) in response_mutations {
        let wire_name = format!("negative/{name}.cbor");
        let wire = Message::SigningResponse(response.clone())
            .encode()
            .map_err(|error| anyhow::anyhow!("encode {name}: {error}"))?;
        let error = verify_and_finalize(
            &fixture.proven_pczt,
            &signed.request,
            review_hash,
            &response,
        )
        .expect_err("adversarial response must fail host verification");
        negative_vectors.push(json!({
            "name": name,
            "wire_artifact": wire_name,
            "mutation": mutation,
            "protocol_decode": "accepted",
            "expected_host_error": format!("{error:?}"),
            "expected_host_display": error.to_string(),
        }));
        artifacts.push((wire_name, wire));
    }

    let missing = SigningResponse {
        signatures: vec![],
        ..signed.response.clone()
    };
    let missing_host =
        verify_and_finalize(&fixture.proven_pczt, &signed.request, review_hash, &missing)
            .expect_err("missing signature must fail host verification");
    let missing_protocol = Message::SigningResponse(missing)
        .encode()
        .expect_err("protocol must reject an empty signature set");
    let missing_descriptor = json!({
        "name": "missing-signature",
        "base_artifact": "response.cbor",
        "transformation": "replace the signatures array with an empty array",
        "concrete_result": { "signatures": [] },
        "protocol_encode_error": format!("{missing_protocol:?}"),
        "protocol_encode_display": missing_protocol.to_string(),
        "expected_host_error": format!("{missing_host:?}"),
        "expected_host_display": missing_host.to_string(),
    });
    artifacts.push((
        "negative/missing-signature.json".to_owned(),
        serde_json::to_vec_pretty(&missing_descriptor)?,
    ));
    negative_vectors.push(missing_descriptor);

    let duplicate = SigningResponse {
        signatures: vec![signed.response.signatures[0].clone(); 2],
        ..signed.response.clone()
    };
    let duplicate_host = verify_and_finalize(
        &fixture.proven_pczt,
        &signed.request,
        review_hash,
        &duplicate,
    )
    .expect_err("duplicate signature must fail host verification");
    let duplicate_protocol = Message::SigningResponse(duplicate)
        .encode()
        .expect_err("protocol must reject duplicate signature locations");
    let duplicate_descriptor = json!({
        "name": "duplicate-signature",
        "base_artifact": "response.cbor",
        "transformation": "duplicate the sole action-signature tuple without modification",
        "protocol_encode_error": format!("{duplicate_protocol:?}"),
        "protocol_encode_display": duplicate_protocol.to_string(),
        "expected_host_error": format!("{duplicate_host:?}"),
        "expected_host_display": duplicate_host.to_string(),
    });
    artifacts.push((
        "negative/duplicate-signature.json".to_owned(),
        serde_json::to_vec_pretty(&duplicate_descriptor)?,
    ));
    negative_vectors.push(duplicate_descriptor);

    let real_action_index = usize::try_from(fixture.expected_signing_actions[0].action_index)
        .context("real action index fits usize")?;
    let dummy_action_index = (0..2)
        .find(|index| *index != real_action_index)
        .context("padded dummy action exists")?;

    let foreign_pczt = resign_dummy_action(
        &mutate_expiry_height(&fixture.signer_pczt, fixture.target_height + 1)?,
        dummy_action_index,
        fixture.dummy_spending_key,
    )
    .context("resign foreign-request padded action")?;
    let foreign_request = SigningRequest::new(
        RequestId::new([0x5f; 32]),
        signed.account_export.network,
        signed.account_export.account_commitment,
        foreign_pczt.clone(),
    )
    .map_err(|error| anyhow::anyhow!("construct foreign signing request: {error}"))?;
    let foreign_validated = validate_signing_request(
        Policy::nu6_3(signed.account_export.network),
        &foreign_request,
        &account,
    )
    .context("validate foreign expiry-height request")?;
    let foreign_bound_response = vault_core::sign_authorized(
        foreign_validated.authorize_for_test(),
        &SYNTHETIC_SENDER_SEED,
    )
    .context("sign foreign expiry-height request")?;
    let foreign_response = SigningResponse {
        request_id: signed.response.request_id,
        account_commitment: signed.response.account_commitment,
        request_digest: signed.response.request_digest,
        review_hash: signed.response.review_hash,
        signatures: foreign_bound_response.signatures,
    };
    let foreign_error = verify_and_finalize(
        &fixture.proven_pczt,
        &signed.request,
        review_hash,
        &foreign_response,
    )
    .expect_err("signature from a different sighash must fail host verification");
    if !matches!(
        foreign_error,
        vault_test_host::finalization::HostVerificationError::InvalidSignature(_)
    ) {
        bail!("foreign signature failed at wrong host stage: {foreign_error:?}");
    }
    let foreign_response_wire = Message::SigningResponse(foreign_response)
        .encode()
        .map_err(|error| anyhow::anyhow!("encode foreign response: {error}"))?;
    let foreign_request_wire = Message::SigningRequest(foreign_request.clone())
        .encode()
        .map_err(|error| anyhow::anyhow!("encode foreign request: {error}"))?;
    let foreign_descriptor = json!({
        "name": "foreign-request-signature-response",
        "wire_artifact": "negative/foreign-request-signature-response.cbor",
        "source_pczt_artifact": "negative/foreign-request-signature-source.pczt",
        "source_request_artifact": "negative/foreign-request-signature-source-request.cbor",
        "mutation": "sign a canonical expiry-height + 1 request, then bind that valid signature to the original request and review fields",
        "source_request_digest": hex::encode(foreign_request.request_digest.as_bytes()),
        "original_request_digest": hex::encode(signed.request.request_digest.as_bytes()),
        "protocol_decode": "accepted",
        "expected_host_error": format!("{foreign_error:?}"),
        "expected_host_display": foreign_error.to_string(),
    });
    artifacts.push((
        "negative/foreign-request-signature-response.cbor".to_owned(),
        foreign_response_wire,
    ));
    artifacts.push((
        "negative/foreign-request-signature-source.pczt".to_owned(),
        foreign_pczt,
    ));
    artifacts.push((
        "negative/foreign-request-signature-source-request.cbor".to_owned(),
        foreign_request_wire,
    ));
    artifacts.push((
        "negative/foreign-request-signature-response.json".to_owned(),
        serde_json::to_vec_pretty(&foreign_descriptor)?,
    ));
    negative_vectors.push(foreign_descriptor);

    let metadata_pczt = add_unknown_proprietary_metadata(
        &fixture.signer_pczt,
        usize::try_from(signed.review.external.action_index)
            .context("external output action index fits usize")?,
    )?;
    let metadata_request = SigningRequest::new(
        RequestId::new([0x60; 32]),
        signed.account_export.network,
        signed.account_export.account_commitment,
        metadata_pczt.clone(),
    )
    .map_err(|error| anyhow::anyhow!("construct unknown metadata request: {error}"))?;
    let metadata_validated = validate_signing_request(
        Policy::nu6_3(signed.account_export.network),
        &metadata_request,
        &account,
    )
    .context("bounded unknown proprietary metadata must be accepted")?;
    if metadata_validated.review() != &signed.review
        || metadata_validated.effect_hash() != &fixture.effect_hash
        || metadata_validated.review_hash() != &review_hash
        || metadata_request.request_digest == signed.request.request_digest
    {
        bail!(
            "unknown metadata changed economic review/effects or failed to change request digest"
        );
    }
    let metadata_request_wire = Message::SigningRequest(metadata_request.clone())
        .encode()
        .map_err(|error| anyhow::anyhow!("encode unknown metadata request: {error}"))?;
    let metadata_descriptor = json!({
        "name": "bounded-unknown-proprietary-metadata",
        "pczt_artifact": "positive/bounded-unknown-proprietary-metadata.pczt",
        "request_artifact": "positive/bounded-unknown-proprietary-metadata-request.cbor",
        "mutation": "add bounded unknown global and output proprietary entries",
        "request_digest": hex::encode(metadata_request.request_digest.as_bytes()),
        "baseline_request_digest": hex::encode(signed.request.request_digest.as_bytes()),
        "review_hash": hex::encode(metadata_validated.review_hash().as_bytes()),
        "effect_hash": hex::encode(metadata_validated.effect_hash()),
        "expected_result": "accepted with identical economic review, review hash, and effect hash",
    });
    artifacts.push((
        "positive/bounded-unknown-proprietary-metadata.pczt".to_owned(),
        metadata_pczt,
    ));
    artifacts.push((
        "positive/bounded-unknown-proprietary-metadata-request.cbor".to_owned(),
        metadata_request_wire,
    ));
    artifacts.push((
        "positive/bounded-unknown-proprietary-metadata.json".to_owned(),
        serde_json::to_vec_pretty(&metadata_descriptor)?,
    ));
    positive_vectors.push(metadata_descriptor);
    let core_vectors = [
        (
            "value-sum-positive-mismatch",
            0x70,
            "set the declared Ironwood value_sum to fee + 1 while retaining the verified notes",
            resign_dummy_action(
                &mutate_ironwood_value_sum(&fixture.signer_pczt, FEE_VALUE + 1, false)?,
                dummy_action_index,
                fixture.dummy_spending_key,
            )?,
            "InvalidBalance",
        ),
        (
            "value-sum-negative",
            0x71,
            "set the declared Ironwood value_sum sign to negative while retaining its magnitude",
            resign_dummy_action(
                &mutate_ironwood_value_sum(&fixture.signer_pczt, FEE_VALUE, true)?,
                dummy_action_index,
                fixture.dummy_spending_key,
            )?,
            "InvalidBalance",
        ),
        (
            "reserved-tx-modifiable-bit",
            0x72,
            "set reserved global tx_modifiable bit 3",
            set_reserved_tx_modifiable_bit(&fixture.signer_pczt)?,
            "ModifiableTransaction",
        ),
        (
            "provided-real-action-dummy-sk",
            0x73,
            "insert a valid dummy_sk into the real-spend action",
            inject_dummy_spending_key(&fixture.signer_pczt, real_action_index)?,
            "signer view contains dummy spending key",
        ),
        (
            "provided-dummy-action-dummy-sk",
            0x74,
            "insert a valid dummy_sk into the preauthorized padded action",
            inject_dummy_spending_key(&fixture.signer_pczt, dummy_action_index)?,
            "signer view contains dummy spending key",
        ),
        (
            "incorrect-note-commitment",
            0x77,
            "inject the other action's valid cmx into the external output without changing its note plaintext",
            {
                let external_index = usize::try_from(signed.review.external.action_index)
                    .context("external action index fits usize")?;
                let source_index = (0..2)
                    .find(|index| *index != external_index)
                    .context("other output action exists")?;
                let base = Pczt::parse(&fixture.base_pczt)
                    .map_err(|error| anyhow::anyhow!("parse base for cmx: {error:?}"))?;
                let wrong_cmx = *base.ironwood().actions()[source_index]
                    .output()
                    .cmx()
                    .as_ref()
                    .context("source action has cmx")?;
                inject_incorrect_note_commitment(&fixture.signer_pczt, external_index, wrong_cmx)?
            },
            "note commitment",
        ),
        (
            "incorrect-nullifier",
            0x78,
            "replace the real spend note rho with the padded action's valid rho while retaining its declared nullifier",
            resign_dummy_action(
                &replace_action_spend_rho(
                    &fixture.signer_pczt,
                    real_action_index,
                    dummy_action_index,
                )?,
                dummy_action_index,
                fixture.dummy_spending_key,
            )
            .context("resign incorrect-nullifier vector")?,
            "nullifier/ownership",
        ),
        (
            "incorrect-randomized-key",
            0x79,
            "replace the real spend randomized key with the padded action's valid randomized key",
            resign_dummy_action(
                &replace_action_randomized_key(
                    &fixture.signer_pczt,
                    real_action_index,
                    dummy_action_index,
                )?,
                dummy_action_index,
                fixture.dummy_spending_key,
            )
            .context("resign incorrect-randomized-key vector")?,
            "invalid rk",
        ),
        (
            "unsupported-transaction-version",
            0x7a,
            "replace transaction version 6 with version 5",
            mutate_transaction_version(&fixture.signer_pczt, 5)?,
            "UnsupportedTransactionVersion",
        ),
        (
            "unsupported-consensus-branch",
            0x7b,
            "replace the NU6.3 consensus branch ID with a distinct branch ID",
            mutate_consensus_branch(
                &fixture.signer_pczt,
                u32::from(zcash_protocol::consensus::BranchId::Nu6_3) ^ 1,
            )?,
            "UnsupportedConsensusBranch",
        ),
        (
            "unsupported-orchard-pool",
            0x7f,
            "duplicate the canonical Ironwood v2 bundle into the Orchard slot while retaining Ironwood",
            add_unsupported_orchard_pool(&fixture.signer_pczt)?,
            "UnsupportedPools",
        ),
        (
            "nonowned-change",
            0x75,
            "rebuild the change note and commitments consistently for a different synthetic account",
            build_nonowned_change_fixture()?.signer_pczt,
            "external output",
        ),
        (
            "nonowned-input",
            0x76,
            "rebuild the input note, nullifier, randomized key, and commitments consistently for a different synthetic account",
            build_nonowned_input_fixture()?.signer_pczt,
            "ownership",
        ),
    ];
    for (name, request_tag, mutation, pczt, expected_error_fragment) in core_vectors {
        record_core_rejection(
            &mut artifacts,
            &mut negative_vectors,
            &signed.account_export,
            &account,
            name,
            request_tag,
            mutation,
            pczt,
            expected_error_fragment,
        )?;
    }

    let wrong_network = SigningRequest::new(
        RequestId::new([0x7c; 32]),
        NetworkId::Mainnet,
        signed.account_export.account_commitment,
        fixture.signer_pczt.clone(),
    )
    .map_err(|error| anyhow::anyhow!("construct wrong-network request: {error}"))?;
    record_request_core_rejection(
        &mut artifacts,
        &mut negative_vectors,
        &account,
        "wrong-network",
        "bind the testnet account and PCZT to a mainnet request",
        wrong_network,
        "NetworkMismatch",
    )?;
    let wrong_account = SigningRequest::new(
        RequestId::new([0x7d; 32]),
        signed.account_export.network,
        AccountCommitment::new([0x7d; 32]),
        fixture.signer_pczt.clone(),
    )
    .map_err(|error| anyhow::anyhow!("construct wrong-account request: {error}"))?;
    record_request_core_rejection(
        &mut artifacts,
        &mut negative_vectors,
        &account,
        "wrong-account",
        "bind the PCZT to an account commitment different from the paired export",
        wrong_account,
        "AccountCommitmentMismatch",
    )?;

    let mut inconsistent_digest = signed.request.clone();
    inconsistent_digest.request_digest = RequestDigest::new([0x7e; 32]);
    let digest_core_error = validate_signing_request(
        Policy::nu6_3(signed.account_export.network),
        &inconsistent_digest,
        &account,
    )
    .err()
    .context("incorrect digest object must fail core validation")?;
    let digest_encode_error = Message::SigningRequest(inconsistent_digest)
        .encode()
        .expect_err("incorrect digest object must fail protocol encoding");
    let mut digest_wire = signed.request_wire.clone();
    let digest_offset = digest_wire
        .windows(32)
        .rposition(|window| window == signed.request.request_digest.as_bytes())
        .context("request digest bytes occur in canonical request wire")?;
    digest_wire[digest_offset] ^= 1;
    let digest_decode_error = Message::decode_for_ur_type(
        vault_protocol::UrMessageType::SignRequest.as_str(),
        &digest_wire,
    )
    .expect_err("incorrect digest wire must fail protocol decoding");
    let digest_descriptor = json!({
        "name": "incorrect-request-digest",
        "malformed_request_artifact": "negative/incorrect-request-digest.cbor",
        "base_artifact": "request.cbor",
        "transformation": "flip bit 0 of the first request_digest byte without changing request fields",
        "expected_protocol_decode_error": format!("{digest_decode_error:?}"),
        "expected_protocol_decode_display": digest_decode_error.to_string(),
        "expected_protocol_encode_error": format!("{digest_encode_error:?}"),
        "expected_core_error": format!("{digest_core_error:?}"),
        "expected_core_display": digest_core_error.to_string(),
    });
    artifacts.push((
        "negative/incorrect-request-digest.cbor".to_owned(),
        digest_wire,
    ));
    artifacts.push((
        "negative/incorrect-request-digest.json".to_owned(),
        serde_json::to_vec_pretty(&digest_descriptor)?,
    ));
    negative_vectors.push(digest_descriptor);

    let unsupported_request = SigningRequest::new(
        RequestId::new([0x62; 32]),
        signed.account_export.network,
        signed.account_export.account_commitment,
        fixture.unsupported_batch_pczt.clone(),
    )
    .map_err(|error| anyhow::anyhow!("construct unsupported batch request: {error}"))?;
    let unsupported_error = validate_signing_request(
        Policy::nu6_3(signed.account_export.network),
        &unsupported_request,
        &account,
    )
    .err()
    .context("unsupported batch signer view unexpectedly passed core validation")?;
    let unsupported_descriptor = json!({
        "name": "unsupported-batch-signer-view",
        "pczt_artifact": "negative/unsupported-batch-signer-view.pczt",
        "expected_stage": "seal_core::validate_signing_request",
        "expected_core_error": format!("{unsupported_error:?}"),
        "expected_core_display": unsupported_error.to_string(),
        "purpose": "The pinned batch view strips the dummy FVK, alpha, and signature and is not supported by the G1 high-level signer profile."
    });
    artifacts.push((
        "negative/unsupported-batch-signer-view.json".to_owned(),
        serde_json::to_vec_pretty(&unsupported_descriptor)?,
    ));
    negative_vectors.push(unsupported_descriptor);

    fs::create_dir_all(destination.join("negative"))?;
    fs::create_dir_all(destination.join("positive"))?;
    for (name, bytes) in &artifacts {
        fs::write(destination.join(name), bytes).with_context(|| format!("write {name}"))?;
    }

    let artifact_manifest = artifacts
        .iter()
        .map(|(name, bytes)| {
            (
                name.clone(),
                json!({
                    "bytes": bytes.len(),
                    "sha256": hex::encode(sha256(bytes)),
                }),
            )
        })
        .collect::<serde_json::Map<_, _>>();
    let baseline_manifest_bytes = fs::read("fixtures/baseline/manifest.json")
        .context("read frozen Vizor dependency baseline manifest")?;
    let baseline_manifest: serde_json::Value = serde_json::from_slice(&baseline_manifest_bytes)
        .context("parse frozen Vizor dependency baseline manifest")?;
    let manifest = json!({
        "schema": "seal-g1-ordinary-send-fixture-v2",
        "synthetic_only": true,
        "network": "testnet",
        "synthetic_scenario": "standard-nu6.3-activation-plus-20",
        "target_height": fixture.target_height,
        "consensus_branch": "Nu6_3",
        "transaction_version": 6,
        "shielded_pool": "ironwood_v3",
        "account_index": 0,
        "amounts_zat": {
            "input": INPUT_VALUE,
            "external": EXTERNAL_VALUE,
            "change": CHANGE_VALUE,
            "fee": FEE_VALUE,
        },
        "external_memo_utf8": EXTERNAL_MEMO_TEXT,
        "required_signatures": fixture.expected_signing_actions,
        "account_commitment": hex::encode(signed.account_export.account_commitment.as_bytes()),
        "request_id": hex::encode(signed.request.request_id.as_bytes()),
        "request_digest": hex::encode(signed.request.request_digest.as_bytes()),
        "review_hash": hex::encode(review_hash.as_bytes()),
        "effect_hash": hex::encode(fixture.effect_hash),
        "final_txid": zcash_protocol::TxId::from_bytes(signed.finalized.txid).to_string(),
        "final_txid_bytes": hex::encode(signed.finalized.txid),
        "proof": "real randomized PostNu6_3 Ironwood proof",
        "signer_view": "zakura_client_backend::data_api::wallet::redact_pczt_for_signer(SignerView::Compact)",
        "generation": {
            "command": "cargo run --release -p vault-test-host -- generate fixtures/ordinary-send",
            "generator_source": "crates/vault-test-host/src/main.rs",
            "fixture_builder_source": "crates/vault-test-host/src/fixture.rs",
            "signing_pipeline_source": "crates/vault-test-host/src/signed_fixture.rs",
        },
        "vizor_dependency_baseline": {
            "manifest_path": "fixtures/baseline/manifest.json",
            "manifest_sha256": hex::encode(sha256(&baseline_manifest_bytes)),
            "manifest": baseline_manifest,
        },
        "implementation_boundary": {
            "independent": [
                "seal-protocol canonical CBOR and bounded UR transport",
                "seal-core database-free semantic validation, review hashing, authorization, and signing",
                "seal-test-host response binding, exact signature-set verification, and final extraction"
            ],
            "shared_with_vizor_baseline": [
                "pinned zakura PCZT representation and role APIs",
                "pinned zakura Orchard/Ironwood and transaction primitives",
                "zakura-client-backend compact signer-view redaction"
            ]
        },
        "positive_vectors": positive_vectors,
        "negative_vectors": negative_vectors,
        "artifacts": artifact_manifest,
    });
    fs::write(
        destination.join("manifest.json"),
        serde_json::to_vec_pretty(&manifest)?,
    )?;
    println!(
        "{}",
        serde_json::to_string(&json!({
            "result": "generated",
            "destination": destination,
            "request_digest": hex::encode(signed.request.request_digest.as_bytes()),
            "review_hash": hex::encode(review_hash.as_bytes()),
            "effect_hash": hex::encode(fixture.effect_hash),
            "final_txid": zcash_protocol::TxId::from_bytes(signed.finalized.txid).to_string(),
            "final_txid_bytes": hex::encode(signed.finalized.txid),
            "base_sha256": hex::encode(sha256(&fixture.base_pczt)),
            "proven_sha256": hex::encode(sha256(&fixture.proven_pczt)),
        }))?
    );
    Ok(())
}

#[allow(clippy::too_many_arguments)]
fn record_core_rejection(
    artifacts: &mut Vec<(String, Vec<u8>)>,
    negative_vectors: &mut Vec<serde_json::Value>,
    account_export: &AccountExport,
    account: &AccountContext,
    name: &str,
    request_tag: u8,
    mutation: &str,
    pczt: Vec<u8>,
    expected_error_fragment: &str,
) -> Result<()> {
    let request = SigningRequest::new(
        RequestId::new([request_tag; 32]),
        account_export.network,
        account_export.account_commitment,
        pczt.clone(),
    )
    .map_err(|error| anyhow::anyhow!("construct {name} request: {error}"))?;
    record_request_core_rejection(
        artifacts,
        negative_vectors,
        account,
        name,
        mutation,
        request,
        expected_error_fragment,
    )
}

fn record_request_core_rejection(
    artifacts: &mut Vec<(String, Vec<u8>)>,
    negative_vectors: &mut Vec<serde_json::Value>,
    account: &AccountContext,
    name: &str,
    mutation: &str,
    request: SigningRequest,
    expected_error_fragment: &str,
) -> Result<()> {
    let error = validate_signing_request(Policy::nu6_3(request.network), &request, account)
        .err()
        .with_context(|| format!("{name} unexpectedly passed core validation"))?;
    let error_debug = format!("{error:?}");
    if !error_debug.contains(expected_error_fragment)
        && !error.to_string().contains(expected_error_fragment)
    {
        bail!(
            "{name} failed at the wrong stage: expected {expected_error_fragment:?}, got {error_debug}"
        );
    }
    let pczt_name = format!("negative/{name}.pczt");
    let request_name = format!("negative/{name}-request.cbor");
    let descriptor_name = format!("negative/{name}.json");
    let request_wire = Message::SigningRequest(request.clone())
        .encode()
        .map_err(|error| anyhow::anyhow!("encode {name} request: {error}"))?;
    let descriptor = json!({
        "name": name,
        "pczt_artifact": pczt_name,
        "request_artifact": request_name,
        "mutation": mutation,
        "request_digest": hex::encode(request.request_digest.as_bytes()),
        "expected_stage": "seal_core::validate_signing_request",
        "expected_core_error": error_debug,
        "expected_core_display": error.to_string(),
    });
    artifacts.push((pczt_name, request.pczt().to_vec()));
    artifacts.push((request_name, request_wire));
    artifacts.push((descriptor_name, serde_json::to_vec_pretty(&descriptor)?));
    negative_vectors.push(descriptor);
    Ok(())
}

fn reprove(base: PathBuf) -> Result<()> {
    let base_bytes = fs::read(&base).with_context(|| format!("read {}", base.display()))?;
    let before = effect_hash(&base_bytes)?;
    let proven = prove_pczt(&base_bytes)?;
    let after = effect_hash(&proven)?;
    if before != after {
        bail!("proof generation changed the transaction effects");
    }
    println!(
        "{}",
        serde_json::to_string(&json!({
            "result": "proof_created",
            "effect_hash": hex::encode(before),
            "proof_pczt_sha256": hex::encode(sha256(&proven)),
            "proof_pczt_bytes": proven.len(),
        }))?
    );
    Ok(())
}

#[cfg(test)]
mod response_verification_tests {
    use super::*;

    const TESTNET_RESPONSE: &[u8] = include_bytes!("../../../fixtures/native-vault/response.cbor");
    const MAINNET_RESPONSE: &[u8] = include_bytes!(concat!(
        "../../../fixtures/native-vault-v2/mainnet/",
        "mainnet-response.cbor"
    ));

    #[test]
    fn vault_response_verification_is_bound_to_the_selected_network() {
        verify_response_bytes(TESTNET_RESPONSE, Some(NetworkId::Testnet)).unwrap();
        verify_response_bytes(MAINNET_RESPONSE, Some(NetworkId::Mainnet)).unwrap();
        assert!(verify_response_bytes(TESTNET_RESPONSE, Some(NetworkId::Mainnet)).is_err());
        assert!(verify_response_bytes(MAINNET_RESPONSE, Some(NetworkId::Testnet)).is_err());
    }

    #[test]
    fn vault_response_network_selector_is_exact() {
        assert_eq!(parse_vault_network("testnet").unwrap(), NetworkId::Testnet);
        assert_eq!(parse_vault_network("mainnet").unwrap(), NetworkId::Mainnet);
        assert!(parse_vault_network("Mainnet").is_err());
        assert!(parse_vault_network("regtest").is_err());
    }
}
