mod preseeded;
use std::{env, fs, path::PathBuf, process::ExitCode};

use anyhow::{Context, Result, bail};
use vizor_vault_protocol::NetworkId;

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
        Some("preseeded-e2e-wallet-fixture") => {
            let directory = PathBuf::from(args.next().context("expected fixture directory")?);
            if args.next().is_some() {
                bail!("expected only a fixture directory");
            }
            preseeded::write_fixture(&directory)
        }
        Some("byte-boundary-fixtures") => {
            let destination = args
                .next()
                .map(PathBuf::from)
                .context("usage: vault-test-host byte-boundary-fixtures <destination>")?;
            if args.next().is_some() {
                bail!("usage: vault-test-host byte-boundary-fixtures <destination>");
            }
            vizor_vault_test_host::byte_boundary_fixture::write_fixtures(&destination)
        }
        Some("intake-budget-fixtures") => {
            let destination = args
                .next()
                .map(PathBuf::from)
                .context("usage: vault-test-host intake-budget-fixtures <destination>")?;
            if args.next().is_some() {
                bail!("usage: vault-test-host intake-budget-fixtures <destination>");
            }
            vizor_vault_test_host::intake_budget_fixture::write_fixtures(&destination)
        }
        Some("source-part-boundary-fixtures") => {
            let destination = args
                .next()
                .map(PathBuf::from)
                .context("usage: vault-test-host source-part-boundary-fixtures <destination>")?;
            if args.next().is_some() {
                bail!("usage: vault-test-host source-part-boundary-fixtures <destination>");
            }
            vizor_vault_test_host::transport_boundary_fixture::write_fixtures(&destination)
        }
        Some("vault-shared-fixture") => {
            let destination = args
                .next()
                .map(PathBuf::from)
                .unwrap_or_else(|| PathBuf::from("artifacts/vault-shared-fixture"));
            if args.next().is_some() {
                bail!("usage: vault-test-host vault-shared-fixture [destination]");
            }
            vizor_vault_test_host::shared_spend_fixture::write_fixture(&destination)
        }
        Some("verify-vault-shared-response") => {
            let path = args
                .next()
                .map(PathBuf::from)
                .context("usage: vault-test-host verify-vault-shared-response <response.pb>")?;
            if args.next().is_some() {
                bail!("usage: vault-test-host verify-vault-shared-response <response.pb>");
            }
            vizor_vault_test_host::shared_spend_fixture::verify_response(&read_mobile_response(
                path,
            )?)?;
            println!(
                "Shared response: exact original signatures, proofs, finalization and unchanged effects passed (public fixture only)."
            );
            Ok(())
        }
        Some("shared-response-qr-fixture") => {
            let path = args
                .next()
                .map(PathBuf::from)
                .context("expected public shared response.pb")?;
            let destination = args
                .next()
                .map(PathBuf::from)
                .unwrap_or_else(|| PathBuf::from("artifacts/shared-response-qr"));
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host shared-response-qr-fixture <response.pb> [destination]"
                );
            }
            vizor_vault_test_host::qr_fixture::write_shared_response_fixture(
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
                vizor_vault_test_host::native_producer_spend_fixture::NativeProducerProfile::parse(
                    &profile,
                )?;
            vizor_vault_test_host::qr_fixture::write_native_producer_request_fixture(
                &destination,
                profile,
            )
        }
        Some("native-producer-response-qr-fixture") => {
            let profile = args.next().context("expected native producer profile")?;
            let response = args
                .next()
                .map(PathBuf::from)
                .context("expected response.pb")?;
            let destination = args
                .next()
                .map(PathBuf::from)
                .context("expected destination")?;
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host native-producer-response-qr-fixture <profile> <response.pb> <destination>"
                );
            }
            let profile =
                vizor_vault_test_host::native_producer_spend_fixture::NativeProducerProfile::parse(
                    &profile,
                )?;
            vizor_vault_test_host::qr_fixture::write_native_producer_response_fixture(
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
                .context("expected response.pb")?;
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host verify-native-producer-response-frames <profile> <decoded-frames.json> <response.pb>"
                );
            }
            let profile =
                vizor_vault_test_host::native_producer_spend_fixture::NativeProducerProfile::parse(
                    &profile,
                )?;
            vizor_vault_test_host::qr_fixture::verify_native_producer_response_frames(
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
            let case =
                vizor_vault_test_host::native_producer_corpus::NativeCorpusCase::parse(&case)?;
            vizor_vault_test_host::qr_fixture::write_native_corpus_request_fixture(
                &destination,
                case,
            )
        }
        Some("native-corpus-response-qr-fixture") => {
            let case = args.next().context("expected native corpus case")?;
            let response = args
                .next()
                .map(PathBuf::from)
                .context("expected response.pb")?;
            let destination = args
                .next()
                .map(PathBuf::from)
                .context("expected destination")?;
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host native-corpus-response-qr-fixture <case> <response.pb> <destination>"
                );
            }
            let case =
                vizor_vault_test_host::native_producer_corpus::NativeCorpusCase::parse(&case)?;
            vizor_vault_test_host::qr_fixture::write_native_corpus_response_fixture(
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
                .context("expected response.pb")?;
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host verify-native-corpus-response-frames <case> <decoded-frames.json> <response.pb>"
                );
            }
            let case =
                vizor_vault_test_host::native_producer_corpus::NativeCorpusCase::parse(&case)?;
            vizor_vault_test_host::qr_fixture::verify_native_corpus_response_frames(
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
            let case =
                vizor_vault_test_host::native_producer_corpus::NativeCorpusCase::parse(&case)?;
            vizor_vault_test_host::qr_fixture::verify_native_corpus_account_frames(&frames, case)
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
            let case =
                vizor_vault_test_host::native_immediate_corpus::NativeImmediateCase::parse(&case)?;
            vizor_vault_test_host::qr_fixture::write_native_immediate_request_fixture(
                &destination,
                case,
            )
        }
        Some("immediate-corpus-response-qr-fixture") => {
            let case = args.next().context("expected native Immediate case")?;
            let response = args
                .next()
                .map(PathBuf::from)
                .context("expected response.pb")?;
            let destination = args
                .next()
                .map(PathBuf::from)
                .context("expected destination")?;
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host immediate-corpus-response-qr-fixture <case> <response.pb> <destination>"
                );
            }
            let case =
                vizor_vault_test_host::native_immediate_corpus::NativeImmediateCase::parse(&case)?;
            vizor_vault_test_host::qr_fixture::write_native_immediate_response_fixture(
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
                .context("expected response.pb")?;
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host verify-immediate-corpus-response-frames <case> <decoded-frames.json> <response.pb>"
                );
            }
            let case =
                vizor_vault_test_host::native_immediate_corpus::NativeImmediateCase::parse(&case)?;
            vizor_vault_test_host::qr_fixture::verify_native_immediate_response_frames(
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
            let case =
                vizor_vault_test_host::native_immediate_corpus::NativeImmediateCase::parse(&case)?;
            vizor_vault_test_host::qr_fixture::verify_native_immediate_account_frames(&frames, case)
        }
        Some("finalize-immediate-corpus-response") => {
            let case = args.next().context("expected native Immediate case")?;
            let response = args
                .next()
                .map(PathBuf::from)
                .context("expected response.pb")?;
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host finalize-immediate-corpus-response <case> <response.pb>"
                );
            }
            let case =
                vizor_vault_test_host::native_immediate_corpus::NativeImmediateCase::parse(&case)?;
            let txid =
                vizor_vault_test_host::native_immediate_corpus::verify_and_finalize_case_response(
                    case,
                    &read_mobile_response(response)?,
                )?;
            println!(
                "{}",
                serde_json::to_string(&serde_json::json!({
                    "schema": "vault.native-immediate-response-finalization.v1",
                    "case": case.label(),
                    "network": match case.network() {
                        vizor_vault_protocol::NetworkId::Mainnet => "mainnet",
                        vizor_vault_protocol::NetworkId::Testnet => "testnet",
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
                .context("expected response.pb")?;
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host verify-shared-response-frames <decoded-frames.json> <response.pb>"
                );
            }
            vizor_vault_test_host::qr_fixture::verify_shared_response_frames(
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
                .context("expected account-export.pb")?;
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host verify-account-export-frames <decoded-frames.json> <account-export.pb>"
                );
            }
            vizor_vault_test_host::qr_fixture::verify_account_export_frames(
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
                .context("expected account-export.pb")?;
            let display_name = match args.next().as_deref() {
                None => None,
                Some("--display-name") => {
                    Some(args.next().context("expected value after --display-name")?)
                }
                Some(_) => bail!(
                    "usage: vault-test-host verify-account-context-frames <decoded-frames.json> <account-export.pb> [--display-name <name>]"
                ),
            };
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host verify-account-context-frames <decoded-frames.json> <account-export.pb> [--display-name <name>]"
                );
            }
            vizor_vault_test_host::qr_fixture::verify_vault_account_context_frames_named(
                &frames,
                &read_mobile_response(account)?,
                display_name.as_deref(),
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
            vizor_vault_test_host::qr_fixture::write_companion_account_vectors(&destination)
        }
        Some("vault-receive-fixture") => {
            let destination = args
                .next()
                .map(PathBuf::from)
                .unwrap_or_else(|| PathBuf::from("fixtures/native-vault/receive-addresses.json"));
            if args.next().is_some() {
                bail!("usage: vault-test-host vault-receive-fixture [destination]");
            }
            vizor_vault_test_host::receive_fixture::write_fixture(&destination)
        }
        Some("vault-fixture") => {
            let destination = args
                .next()
                .map(PathBuf::from)
                .unwrap_or_else(|| PathBuf::from("fixtures/native-vault"));
            if args.next().is_some() {
                bail!("usage: vault-test-host vault-fixture [destination]");
            }
            vizor_vault_test_host::vault_fixture::write_fixture(&destination)
        }
        Some("vault-mainnet-fixture") => {
            let destination = args
                .next()
                .map(PathBuf::from)
                .unwrap_or_else(|| PathBuf::from("fixtures/native-vault-v2/mainnet"));
            if args.next().is_some() {
                bail!("usage: vault-test-host vault-mainnet-fixture [destination]");
            }
            vizor_vault_test_host::vault_fixture::write_network_fixture(
                &destination,
                vizor_vault_protocol::NetworkId::Mainnet,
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
            vizor_vault_test_host::vault_fixture::write_historical_testnet_manifest(&destination)
        }
        Some("vault-compiled-account-fixture") => {
            let destination = args
                .next()
                .map(PathBuf::from)
                .unwrap_or_else(|| PathBuf::from("artifacts/vault-compiled-account-fixture"));
            if args.next().is_some() {
                bail!("usage: vault-test-host vault-compiled-account-fixture [destination]");
            }
            vizor_vault_test_host::qr_fixture::write_vault_compiled_account_fixture(&destination)
        }
        Some("verify-mobile-response") => {
            let path = args
                .next()
                .map(PathBuf::from)
                .context("usage: vault-test-host verify-mobile-response <response.pb>")?;
            if args.next().is_some() {
                bail!("usage: vault-test-host verify-mobile-response <response.pb>");
            }
            verify_mobile_response(path, false)
        }
        Some("verify-vault-response") => {
            let first = args.next().context(
                "usage: vault-test-host verify-vault-response [--network testnet|mainnet] <response.pb>",
            )?;
            let (network, path) = if first == "--network" {
                let network = parse_vault_network(&args.next().context(
                    "usage: vault-test-host verify-vault-response [--network testnet|mainnet] <response.pb>",
                )?)?;
                let path = args.next().map(PathBuf::from).context(
                    "usage: vault-test-host verify-vault-response [--network testnet|mainnet] <response.pb>",
                )?;
                (network, path)
            } else {
                (NetworkId::Testnet, PathBuf::from(first))
            };
            if args.next().is_some() {
                bail!(
                    "usage: vault-test-host verify-vault-response [--network testnet|mainnet] <response.pb>"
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
            let mut display_name = None;
            let destination = match args.next() {
                None => PathBuf::from(match command {
                    "account-qr-fixture" => "artifacts/account-qr/expected",
                    "vault-request-qr-fixture" => "artifacts/vault-request-qr/expected",
                    "vault-account-context-qr-fixture" => {
                        "artifacts/vault-account-context-qr/expected"
                    }
                    _ => "artifacts/qr-fixture",
                }),
                Some(first)
                    if command == "vault-account-context-qr-fixture"
                        && first == "--display-name" =>
                {
                    display_name =
                        Some(args.next().context("expected value after --display-name")?);
                    args.next().map(PathBuf::from).unwrap_or_else(|| {
                        PathBuf::from("artifacts/vault-account-context-qr/expected")
                    })
                }
                Some(first) => PathBuf::from(first),
            };
            if command == "vault-account-context-qr-fixture"
                && display_name.is_none()
                && let Some(flag) = args.next()
            {
                if flag != "--display-name" {
                    bail!("usage: vault-test-host {command} [destination] [--display-name <name>]");
                }
                display_name = Some(args.next().context("expected value after --display-name")?);
            }
            if args.next().is_some() {
                bail!("usage: vault-test-host {command} [destination]");
            }
            if command == "round-qr-fixture" {
                vizor_vault_test_host::qr_fixture::write_signing_round_fixture(&destination)
            } else if command == "account-qr-fixture" {
                vizor_vault_test_host::qr_fixture::write_account_fixture(&destination)
            } else if command == "vault-request-qr-fixture" {
                vizor_vault_test_host::qr_fixture::write_vault_request_fixture(&destination)
            } else if command == "vault-account-context-qr-fixture" {
                vizor_vault_test_host::qr_fixture::write_vault_account_context_fixture_named(
                    &destination,
                    display_name.as_deref(),
                )
            } else {
                vizor_vault_test_host::qr_fixture::write_fixture(&destination)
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
                vizor_vault_test_host::qr_fixture::verify_account_frames(&path)
            } else {
                vizor_vault_test_host::qr_fixture::verify_vault_request_frames(&path)
            }
        }
        Some("response-qr-fixture") => {
            let response = args
                .next()
                .map(PathBuf::from)
                .context("expected response.pb")?;
            let destination = args
                .next()
                .map(PathBuf::from)
                .unwrap_or_else(|| PathBuf::from("artifacts/response-qr/expected"));
            if args.next().is_some() {
                bail!("usage: vault-test-host response-qr-fixture <response.pb> [destination]");
            }
            let bytes = read_mobile_response(response)?;
            verify_mobile_response_bytes(&bytes, true)?;
            vizor_vault_test_host::qr_fixture::write_response_fixture(&destination, &bytes)
        }
        Some(command @ ("verify-response-frames" | "verify-response-transport")) => {
            let frames = args
                .next()
                .map(PathBuf::from)
                .context("expected decoded-frames.json")?;
            let response = args
                .next()
                .map(PathBuf::from)
                .context("expected response.pb")?;
            if args.next().is_some() {
                bail!("usage: vault-test-host {command} <decoded-frames.json> <response.pb>");
            }
            let bytes = read_mobile_response(response)?;
            vizor_vault_test_host::qr_fixture::verify_response_frames(&frames, &bytes)?;
            if command == "verify-response-frames" {
                verify_mobile_response_bytes(&bytes, true)
            } else {
                Ok(())
            }
        }
        _ => bail!(
            "usage: vault-test-host <companion-account-vectors <destination.json> | qr-fixture [destination] | round-qr-fixture [destination] | account-qr-fixture [destination] | vault-request-qr-fixture [destination] | native-producer-request-qr-fixture <profile> <destination> | native-producer-response-qr-fixture <profile> <response.pb> <destination> | verify-native-producer-response-frames <profile> <decoded-frames.json> <response.pb> | native-corpus-request-qr-fixture <case> <destination> | native-corpus-response-qr-fixture <case> <response.pb> <destination> | verify-native-corpus-account-frames <case> <decoded-frames.json> | verify-native-corpus-response-frames <case> <decoded-frames.json> <response.pb> | immediate-corpus-request-qr-fixture <case> <destination> | immediate-corpus-response-qr-fixture <case> <response.pb> <destination> | verify-immediate-corpus-account-frames <case> <decoded-frames.json> | verify-immediate-corpus-response-frames <case> <decoded-frames.json> <response.pb> | finalize-immediate-corpus-response <case> <response.pb> | vault-account-context-qr-fixture [destination] | vault-compiled-account-fixture [destination] | response-qr-fixture <response.pb> [destination] | verify-response-frames <decoded-frames.json> <response.pb> | verify-response-transport <decoded-frames.json> <response.pb> | verify-account-frames <decoded-frames.json> | verify-vault-request-frames <decoded-frames.json> | verify-account-export-frames <decoded-frames.json> <account-export.pb> | verify-account-context-frames <decoded-frames.json> <account-export.pb> | vault-fixture [destination] | vault-mainnet-fixture [destination] | vault-testnet-catalog [destination] | verify-mobile-response <response.pb> | verify-vault-response [--network testnet|mainnet] <response.pb> | vault-shared-fixture [destination] | verify-shared-response-frames <decoded-frames.json> <response.pb>>"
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
        .take(vizor_vault_protocol::MAX_SIGNING_ENVELOPE_BYTES as u64 + 1)
        .read_to_end(&mut bytes)?;
    Ok(bytes)
}

fn verify_mobile_response_bytes(bytes: &[u8], vault: bool) -> Result<()> {
    verify_response_bytes(bytes, vault.then_some(NetworkId::Testnet))
}

fn verify_response_bytes(bytes: &[u8], vault_network: Option<NetworkId>) -> Result<()> {
    vizor_vault_test_host::shared_spend_fixture::verify_response_for_network(
        bytes,
        vault_network.unwrap_or(NetworkId::Testnet),
    )?;
    Ok(())
}
