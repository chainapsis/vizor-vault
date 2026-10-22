//! Synthetic-only adapter for captures from Vizor's actual PCZT producer.

use std::{fs, path::Path};

use zcash_address::unified::{Container, Encoding};

use anyhow::{Context, Result, ensure};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use vault_core::{
    native_operation::{NativeTransparentOperation, TransparentOperationReviewBinding},
    native_vault::VaultDraft,
    spend_v2::SpendPolicyV2,
    transparent_operation::{TransparentOperationContext, validate_transparent_operation},
};
use vault_protocol::{
    Message, NetworkId, OperationEdge, OperationTransaction, RequestId, TransparentOperationRequest,
};
use vault_test_host::transparent_operation::{
    verify_and_finalize_operation, verify_original_operation,
};

fn bounded_file(path: &Path, limit: usize) -> Result<Vec<u8>> {
    use std::io::Read;
    let mut bytes = Vec::new();
    fs::File::open(path)?
        .take(limit as u64 + 1)
        .read_to_end(&mut bytes)?;
    ensure!(bytes.len() <= limit, "capture exceeds file budget");
    Ok(bytes)
}

fn main() -> Result<()> {
    let args = std::env::args().collect::<Vec<_>>();
    ensure!(
        (3..=5).contains(&args.len())
            && args[3..]
                .iter()
                .all(|flag| flag == "--prove" || flag == "--tex")
            && (args.len() != 5 || args[3] != args[4]),
        "usage: verify_transparent_producer <captured-directory> <output-directory> [--prove] [--tex]"
    );
    let prove = args[3..].iter().any(|flag| flag == "--prove");
    let as_tex = args[3..].iter().any(|flag| flag == "--tex");
    let mut entries = fs::read_dir(&args[1])?.collect::<std::io::Result<Vec<_>>>()?;
    entries.sort_by_key(|entry| entry.file_name());
    let mut results = Vec::new();
    for entry in entries {
        let source = entry.path();
        let linked = source.join("parent.pczt").is_file();
        if !source.join("base.pczt").is_file() && !linked {
            continue;
        }
        let manifest: Value =
            serde_json::from_slice(&bounded_file(&source.join("manifest.json"), 8 * 1024)?)?;
        let network = match manifest["network"].as_str() {
            Some("mainnet") => NetworkId::Mainnet,
            Some("testnet") => NetworkId::Testnet,
            Some("regtest") => continue,
            _ => anyhow::bail!("unknown capture network"),
        };
        ensure!(
            manifest["synthetic_only"] == true
                && manifest["mnemonic_entropy_hex"] == "00".repeat(32)
                && manifest["account_index"] == 0,
            "only the public entropy-zero fixture is accepted"
        );
        let names: &[&str] = if linked {
            &["parent", "child"]
        } else {
            &["base"]
        };
        let originals = names
            .iter()
            .map(|name| bounded_file(&source.join(format!("{name}.pczt")), 128 * 1024))
            .collect::<Result<Vec<_>>>()?;
        let label = source
            .file_name()
            .context("capture name")?
            .to_str()
            .context("capture UTF-8")?;
        let mut words = [0u16; 24];
        words[23] = 102;
        let draft = VaultDraft::restore_for_network(&words, network)
            .map_err(|_| anyhow::anyhow!("restore synthetic vault"))?;
        let answers = draft
            .confirmation_positions()
            .iter()
            .map(|position| words[*position as usize])
            .collect::<Vec<_>>();
        let vault = draft
            .confirm(&answers)
            .map_err(|_| anyhow::anyhow!("confirm synthetic vault"))?;
        let paired = vault_test_host::transparent_operation::vault_pairing(&vault)?;
        let (_, parsed_ufvk) =
            zcash_address::unified::Ufvk::decode(&paired.base_account.canonical_ufvk)
                .map_err(|_| anyhow::anyhow!("paired viewing key"))?;
        let transparent = parsed_ufvk
            .items_as_parsed()
            .iter()
            .find_map(|item| {
                if let zcash_address::unified::Fvk::P2pkh(key) = item {
                    Some(*key)
                } else {
                    None
                }
            })
            .context("paired transparent data")?;
        ensure!(
            hex::encode(transparent) == manifest["transparent_account_pubkey_hex"],
            "producer tpub differs"
        );
        ensure!(
            hex::encode(paired.base_account.seed_fingerprint.as_bytes())
                == manifest["seed_fingerprint_hex"],
            "producer fingerprint differs"
        );
        let context = TransparentOperationContext::from_pairing(&paired)?;
        let operation_id =
            RequestId(Sha256::digest(format!("transparent-operation/{label}")).into());
        let members = originals
            .iter()
            .enumerate()
            .map(|(index, original)| {
                let tag = if linked {
                    format!("transparent-member/{label}/{index}")
                } else {
                    format!("transparent-member/{label}")
                };
                let member_id = RequestId(Sha256::digest(tag).into());
                OperationTransaction::new(
                    member_id,
                    vault_test_host::transparent_operation::signer_view(
                        &pczt::Pczt::parse(original)
                            .map_err(|error| anyhow::anyhow!("producer PCZT: {error:?}"))?,
                    )?,
                )
                .map_err(anyhow::Error::from)
            })
            .collect::<Result<Vec<_>>>()?;
        let edge = if linked {
            ensure!(
                manifest["edge"]["parent_item"] == 0 && manifest["edge"]["child_item"] == 1,
                "unsupported producer edge"
            );
            Some(OperationEdge {
                parent_output_index: manifest["edge"]["parent_output"]
                    .as_u64()
                    .context("parent output")?
                    .try_into()?,
                child_input_index: manifest["edge"]["child_input"]
                    .as_u64()
                    .context("child input")?
                    .try_into()?,
            })
        } else {
            None
        };
        let mut request = TransparentOperationRequest::new(
            operation_id,
            network,
            paired.base_account.account_commitment,
            paired.operation_context_commitment()?,
            members,
            edge,
            None,
        )?;
        if as_tex {
            let ordinary = validate_transparent_operation(
                SpendPolicyV2::provisional(network),
                &request,
                &context,
            )?;
            let recipient = ordinary
                .review()
                .recipient
                .as_ref()
                .context("TEX requires a final external recipient")?;
            let params = match network {
                NetworkId::Mainnet => zcash_protocol::consensus::Network::MainNetwork,
                NetworkId::Testnet => zcash_protocol::consensus::Network::TestNetwork,
            };
            let Some(zcash_keys::address::Address::Transparent(
                transparent::address::TransparentAddress::PublicKeyHash(hash),
            )) = zcash_keys::address::Address::decode(&params, &recipient.address)
            else {
                anyhow::bail!("TEX requires the verified P2PKH recipient");
            };
            let tex = zcash_keys::address::Address::Tex(hash)
                .to_zcash_address(&params)
                .encode();
            // Add the source restriction through the public constructor. The
            // exact retained producer PCZTs and recipient script stay unchanged.
            request = TransparentOperationRequest::new(
                request.operation_id,
                request.network,
                request.account_commitment,
                request.context_commitment,
                request.transactions,
                request.edge,
                Some(tex),
            )?;
        }
        let validated =
            validate_transparent_operation(SpendPolicyV2::provisional(network), &request, &context)
                .with_context(|| format!("validate actual Vizor producer {label}"))?;
        let review = validated.review().clone();
        let binding = TransparentOperationReviewBinding::from_bytes(
            validated.operation_digest().0,
            *validated.review_hash().as_bytes(),
        );
        let operation = NativeTransparentOperation::begin(validated, binding)
            .map_err(|_| anyhow::anyhow!("begin synthetic operation"))?;
        let lease = *operation.lease_bytes();
        let response = vault
            .finish_transparent_operation(operation, &lease)
            .map_err(|_| anyhow::anyhow!("finish synthetic operation"))?;
        let signed = verify_original_operation(&context, &request, &response, &originals)?;
        let destination = Path::new(&args[2]).join(label);
        fs::create_dir_all(&destination)?;
        let request_message = Message::TransparentOperationRequest(Box::new(request.clone()));
        let response_message = Message::TransparentOperationResponse(Box::new(response.clone()));
        let mut artifacts = vec![
            (
                "account.cbor".to_owned(),
                Message::AccountPairingEnvelopeV1(Box::new(paired)).encode()?,
            ),
            ("request.cbor".to_owned(), request_message.encode()?),
            ("response.cbor".to_owned(), response_message.encode()?),
            (
                "request-frames.json".to_owned(),
                serde_json::to_vec_pretty(&vault_protocol::encode_ur_fragments(&request_message)?)?,
            ),
            (
                "review.json".to_owned(),
                serde_json::to_vec_pretty(&review)?,
            ),
        ];
        for (index, original) in originals.iter().enumerate() {
            artifacts.push((format!("{}.pczt", names[index]), original.clone()));
            artifacts.push((
                if linked {
                    format!("{}-signed.pczt", names[index])
                } else {
                    "signed.pczt".to_owned()
                },
                signed[index].clone(),
            ));
        }
        if prove {
            let proven = originals
                .iter()
                .map(|original| {
                    let pczt = pczt::Pczt::parse(original)
                        .map_err(|error| anyhow::anyhow!("prove PCZT: {error:?}"))?;
                    if pczt::roles::prover::Prover::new(pczt).requires_ironwood_proof() {
                        vault_test_host::fixture::prove_pczt(original)
                    } else {
                        Ok(original.clone())
                    }
                })
                .collect::<Result<Vec<_>>>()?;
            let final_transactions =
                verify_and_finalize_operation(&context, &request, &response, &originals, &proven)?;
            for (index, proven) in proven.into_iter().enumerate() {
                artifacts.push((
                    if linked {
                        format!("{}-proven.pczt", names[index])
                    } else {
                        "proven.pczt".to_owned()
                    },
                    proven,
                ));
                artifacts.push((
                    if linked {
                        format!("{}-final.tx", names[index])
                    } else {
                        "final.tx".to_owned()
                    },
                    final_transactions[index].clone(),
                ));
            }
        }
        let mut hashes = serde_json::Map::new();
        for (name, bytes) in artifacts {
            hashes.insert(
                name.clone(),
                json!({"bytes": bytes.len(), "sha256": hex::encode(Sha256::digest(&bytes))}),
            );
            fs::write(destination.join(name), bytes)?;
        }
        let result = json!({"fixture": label, "network": manifest["network"],
            "synthetic_only": true, "producer_manifest": manifest,
            "native_vault_signing": true, "original_pczt_signatures_verified": true,
            "proof_and_final_transaction_verified": prove, "tex_source_restriction": as_tex, "files": hashes});
        fs::write(
            destination.join("manifest.json"),
            serde_json::to_vec_pretty(&result)?,
        )?;
        println!(
            "{label}: native signing, original signatures{} passed",
            if prove { ", proof and extraction" } else { "" }
        );
        results.push(result);
    }
    ensure!(!results.is_empty(), "no supported-network captures found");
    fs::write(
        Path::new(&args[2]).join("summary.json"),
        serde_json::to_vec_pretty(&results)?,
    )?;
    Ok(())
}
