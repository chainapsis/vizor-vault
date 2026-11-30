use std::path::{Path, PathBuf};

use sha2::{Digest as _, Sha256};
use vault_core::{
    native_vault::{VaultDraft, VaultMaterial},
    passphrase::NativePassphrase,
    signing_account::SigningAccountContext,
    signing_round_verification::{SigningRoundLimits, prepare_round_zero},
    spend_v2::SpendPolicyV2,
};
use vault_protocol::{
    AccountExport, Message, NetworkId, PoolId, RequestId, SigningRequest, UrMessageType,
    logical_manifest::{
        LogicalManifestChild, LogicalManifestRound, LogicalOperationId, LogicalSigningManifest,
    },
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};
use zeroize::Zeroizing;

use crate::{VaultNativeStatus, VaultNativeToken};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum RetainedRoundCase {
    Ordinary,
    SelfPayment,
    MaximumNoChange,
    OrdinaryTransparentInput,
    EphemeralRefundShielding,
    LinkedTransparentParent,
    LinkedShieldedParent,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct ExpectedPool {
    pub(super) pool: PoolId,
    pub(super) input_zat: u64,
    pub(super) owned_output_zat: u64,
    pub(super) external_output_zat: u64,
    pub(super) net_zat: i128,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct ExpectedIntermediate {
    pub(super) parent_ordinal: u32,
    pub(super) pool: PoolId,
    pub(super) action_index: u32,
    pub(super) value_zat: u64,
}

#[derive(Clone, Debug)]
pub(super) struct RetainedRoundFixture {
    pub(super) label: &'static str,
    pub(super) network: NetworkId,
    pub(super) account: AccountExport,
    pub(super) request: SigningRoundRequest,
    pub(super) fee_zat: u64,
    pub(super) total_leaving_zat: u64,
    pub(super) pools: Option<[ExpectedPool; 3]>,
    pub(super) intermediate: Option<ExpectedIntermediate>,
}

pub(super) struct InstalledSelection {
    pub(super) material: VaultMaterial,
    pub(super) payload: Zeroizing<Vec<u8>>,
    pub(super) generation: u64,
    pub(super) account_commitment: vault_protocol::AccountCommitment,
    pub(super) hidden_context: Option<VaultNativeToken>,
}

fn fixture_root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures")
}

fn network_label(network: NetworkId) -> &'static str {
    match network {
        NetworkId::Mainnet => "mainnet",
        NetworkId::Testnet => "testnet",
    }
}

fn sha256_hex(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let digest = Sha256::digest(bytes);
    let mut encoded = String::with_capacity(digest.len() * 2);
    for byte in digest {
        encoded.push(HEX[usize::from(byte >> 4)] as char);
        encoded.push(HEX[usize::from(byte & 0x0f)] as char);
    }
    encoded
}

fn read_bound(root: &Path, manifest: &serde_json::Value, key: &str) -> Vec<u8> {
    let descriptor = &manifest["files"][key];
    let relative = descriptor["path"].as_str().unwrap_or(key);
    let bytes = std::fs::read(root.join(relative)).unwrap();
    assert_eq!(descriptor["bytes"].as_u64(), Some(bytes.len() as u64));
    assert_eq!(
        descriptor["sha256"].as_str(),
        Some(sha256_hex(&bytes).as_str())
    );
    bytes
}

pub(super) fn current_public_request(request: &SigningRequest) -> SigningRequest {
    let export = public_bip39_vault(request.network)
        .account_export()
        .unwrap();
    SigningRequest::new(
        request.request_id,
        request.network,
        export.account_commitment,
        request.pczt().to_vec(),
    )
    .unwrap()
}

pub(super) fn current_public_round(request: &SigningRoundRequest) -> SigningRoundRequest {
    assert_eq!(request.round_index(), 0);
    let source = request.manifest().unwrap();
    assert_eq!(source.children().len(), request.children().len());
    let export = public_bip39_vault(request.network())
        .account_export()
        .unwrap();
    let children = request
        .children()
        .iter()
        .map(|child| {
            SigningRoundRequestChild::new(
                child.global_ordinal(),
                current_public_request(child.request()),
            )
        })
        .collect::<Vec<_>>();
    let manifest = LogicalSigningManifest::new(
        source.operation_id(),
        source.network(),
        export.account_commitment,
        children
            .iter()
            .map(|child| {
                LogicalManifestChild::new(
                    child.global_ordinal(),
                    child.request().request_id,
                    child.request().request_digest,
                )
            })
            .collect(),
        source.rounds().to_vec(),
        source.edges().to_vec(),
    )
    .unwrap();
    SigningRoundRequest::round_zero(manifest, children).unwrap()
}

pub(super) fn current_public_round_pair(
    first: &SigningRoundRequest,
    second: &SigningRoundRequest,
) -> [SigningRoundRequest; 2] {
    assert_eq!(first.round_index(), 0);
    assert_eq!(second.round_index(), 1);
    let source = first.manifest().unwrap();
    let export = public_bip39_vault(first.network())
        .account_export()
        .unwrap();
    let first_children = first
        .children()
        .iter()
        .map(|child| {
            SigningRoundRequestChild::new(
                child.global_ordinal(),
                current_public_request(child.request()),
            )
        })
        .collect::<Vec<_>>();
    let second_children = second
        .children()
        .iter()
        .map(|child| {
            SigningRoundRequestChild::new(
                child.global_ordinal(),
                current_public_request(child.request()),
            )
        })
        .collect::<Vec<_>>();
    let manifest = LogicalSigningManifest::new(
        source.operation_id(),
        source.network(),
        export.account_commitment,
        first_children
            .iter()
            .chain(&second_children)
            .map(|child| {
                LogicalManifestChild::new(
                    child.global_ordinal(),
                    child.request().request_id,
                    child.request().request_digest,
                )
            })
            .collect(),
        source.rounds().to_vec(),
        source.edges().to_vec(),
    )
    .unwrap();
    let operation_id = manifest.operation_id();
    let manifest_digest = manifest.digest();
    let current_first = SigningRoundRequest::round_zero(manifest, first_children).unwrap();
    let context = SigningAccountContext::from_account_export(&export).unwrap();
    let prepared = prepare_round_zero(
        &context,
        SpendPolicyV2::provisional(first.network()),
        current_first.clone(),
        SigningRoundLimits::new(64, 4096, 64, 8 * 1024 * 1024, 8 * 1024 * 1024, 64).unwrap(),
    )
    .unwrap();
    let current_second = SigningRoundRequest::later(
        operation_id,
        second.network(),
        export.account_commitment,
        manifest_digest,
        second.round_index(),
        vault_protocol::signing_round::AcceptedPrefixDigest::new(
            prepared.projected_prefix_digest(),
        ),
        second_children,
    )
    .unwrap();
    [current_first, current_second]
}

pub(super) fn public_bip39_vault(network: NetworkId) -> VaultMaterial {
    // Published 256-bit entropy-zero BIP39 vector: 23 `abandon`, then `art`.
    // This is not the raw SDK `[0; 32]` seed used by isolated core tests.
    let mut words = [0_u16; 24];
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(&words, network).unwrap();
    let answers = draft
        .confirmation_positions()
        .iter()
        .map(|position| words[*position as usize])
        .collect::<Vec<_>>();
    draft.confirm(&answers).unwrap()
}

pub(super) fn final_one_child_round(request: SigningRequest) -> SigningRoundRequest {
    let child = LogicalManifestChild::new(0, request.request_id, request.request_digest);
    let operation_id = LogicalOperationId::new(*request.request_id.as_bytes());
    let manifest = LogicalSigningManifest::new(
        operation_id,
        request.network,
        request.account_commitment,
        vec![child],
        vec![LogicalManifestRound::new(0, 0, 1)],
        vec![],
    )
    .unwrap();
    SigningRoundRequest::round_zero(manifest, vec![SigningRoundRequestChild::new(0, request)])
        .unwrap()
}

/// Builds a structurally nonfinal round zero. It does not claim that C8 can
/// admit, retain, or resume the future round.
pub(super) fn nonfinal_first_round(
    first: SigningRequest,
    future: &SigningRequest,
) -> SigningRoundRequest {
    assert_eq!(first.network, future.network);
    assert_eq!(first.account_commitment, future.account_commitment);
    assert_ne!(first.request_id, future.request_id);
    assert_ne!(first.request_digest, future.request_digest);
    let manifest = LogicalSigningManifest::new(
        LogicalOperationId::new(*first.request_id.as_bytes()),
        first.network,
        first.account_commitment,
        vec![
            LogicalManifestChild::new(0, first.request_id, first.request_digest),
            LogicalManifestChild::new(1, future.request_id, future.request_digest),
        ],
        vec![
            LogicalManifestRound::new(0, 0, 1),
            LogicalManifestRound::new(1, 1, 2),
        ],
        vec![],
    )
    .unwrap();
    SigningRoundRequest::round_zero(manifest, vec![SigningRoundRequestChild::new(0, first)])
        .unwrap()
}

pub(super) fn retained_round_fixture(case: RetainedRoundCase) -> RetainedRoundFixture {
    match case {
        RetainedRoundCase::Ordinary
        | RetainedRoundCase::SelfPayment
        | RetainedRoundCase::MaximumNoChange => retained_single(case),
        RetainedRoundCase::OrdinaryTransparentInput => retained_transparent_single(
            "ordinary-transparent-external",
            15_000,
            115_000,
            [
                pool(PoolId::Transparent, 250_000, 0, 100_000, 250_000),
                pool(PoolId::Orchard, 0, 0, 0, 0),
                pool(PoolId::Ironwood, 0, 135_000, 0, -135_000),
            ],
        ),
        RetainedRoundCase::EphemeralRefundShielding => retained_transparent_single(
            "shield-ephemeral",
            15_000,
            15_000,
            [
                pool(PoolId::Transparent, 250_000, 0, 0, 250_000),
                pool(PoolId::Orchard, 0, 0, 0, 0),
                pool(PoolId::Ironwood, 0, 235_000, 0, -235_000),
            ],
        ),
        RetainedRoundCase::LinkedTransparentParent => retained_linked(
            "linked-ordinary-transparent-parent",
            crate::selected_network(),
        ),
        RetainedRoundCase::LinkedShieldedParent => {
            assert_eq!(crate::selected_network(), NetworkId::Testnet);
            retained_linked("linked-ordinary-shielded-parent", NetworkId::Testnet)
        }
    }
}

fn retained_transparent_single(
    prefix: &str,
    fee_zat: u64,
    total_leaving_zat: u64,
    pools: [ExpectedPool; 3],
) -> RetainedRoundFixture {
    let label = match (prefix, crate::selected_network()) {
        ("ordinary-transparent-external", NetworkId::Testnet) => {
            "ordinary-transparent-external-testnet"
        }
        ("ordinary-transparent-external", NetworkId::Mainnet) => {
            "ordinary-transparent-external-mainnet"
        }
        ("shield-ephemeral", NetworkId::Testnet) => "shield-ephemeral-testnet",
        ("shield-ephemeral", NetworkId::Mainnet) => "shield-ephemeral-mainnet",
        _ => panic!("unsupported retained transparent fixture"),
    };
    let root = fixture_root().join("transparent-operations").join(label);
    let manifest: serde_json::Value =
        serde_json::from_slice(&std::fs::read(root.join("manifest.json")).unwrap()).unwrap();
    assert_eq!(manifest["fixture"].as_str(), Some(label));
    assert_eq!(
        manifest["producer_manifest"]["account_index"].as_u64(),
        Some(0)
    );
    assert_eq!(
        manifest["producer_manifest"]["mnemonic_entropy_hex"].as_str(),
        Some("00".repeat(32).as_str())
    );
    let Message::AccountExport(account) = Message::decode_for_ur_type(
        UrMessageType::Account.as_str(),
        &read_bound(&root, &manifest, "account.cbor"),
    )
    .unwrap() else {
        panic!("{label} account shape")
    };
    let Message::SigningRoundRequest(request) = Message::decode_for_ur_type(
        UrMessageType::RoundRequest.as_str(),
        &read_bound(&root, &manifest, "request.cbor"),
    )
    .unwrap() else {
        panic!("{label} signing round shape")
    };
    assert_eq!(request.network(), crate::selected_network());
    assert_eq!(request.account_commitment(), account.account_commitment);
    assert_eq!(request.children().len(), 1);
    assert!(request.manifest().unwrap().edges().is_empty());
    RetainedRoundFixture {
        label,
        network: crate::selected_network(),
        account: public_bip39_vault(request.network())
            .account_export()
            .unwrap(),
        request: current_public_round(&request),
        fee_zat,
        total_leaving_zat,
        pools: Some(pools),
        intermediate: None,
    }
}

fn retained_single(case: RetainedRoundCase) -> RetainedRoundFixture {
    let (suffix, fee_zat, total_leaving_zat, pools) = match case {
        RetainedRoundCase::Ordinary => (
            "ordinary",
            20_000,
            30_000,
            [
                pool(PoolId::Transparent, 0, 0, 0, 0),
                pool(PoolId::Orchard, 100_000, 70_000, 0, 30_000),
                pool(PoolId::Ironwood, 0, 0, 10_000, 0),
            ],
        ),
        RetainedRoundCase::SelfPayment => (
            "self-payment",
            20_000,
            20_000,
            [
                pool(PoolId::Transparent, 0, 0, 0, 0),
                pool(PoolId::Orchard, 100_000, 70_000, 0, 30_000),
                pool(PoolId::Ironwood, 0, 10_000, 0, -10_000),
            ],
        ),
        RetainedRoundCase::MaximumNoChange => (
            "maximum-no-change",
            15_000,
            120_000,
            [
                pool(PoolId::Transparent, 0, 0, 0, 0),
                pool(PoolId::Orchard, 0, 0, 0, 0),
                pool(PoolId::Ironwood, 120_000, 0, 105_000, 120_000),
            ],
        ),
        _ => unreachable!("linked fixture requested through single loader"),
    };
    let label = match (crate::selected_network(), suffix) {
        (NetworkId::Testnet, "ordinary") => "testnet-ordinary",
        (NetworkId::Testnet, "self-payment") => "testnet-self-payment",
        (NetworkId::Testnet, "maximum-no-change") => "testnet-maximum-no-change",
        (NetworkId::Mainnet, "ordinary") => "mainnet-ordinary",
        (NetworkId::Mainnet, "self-payment") => "mainnet-self-payment",
        (NetworkId::Mainnet, "maximum-no-change") => "mainnet-maximum-no-change",
        _ => unreachable!("known selected-network fixture"),
    };
    let root = fixture_root().join("native-producer-roundtrip").join(label);
    let manifest: serde_json::Value =
        serde_json::from_slice(&std::fs::read(root.join("manifest.json")).unwrap()).unwrap();
    assert_eq!(manifest["fixture"].as_str(), Some(label));
    assert_eq!(
        manifest["public_entropy_hex"].as_str(),
        Some("00".repeat(32).as_str())
    );
    let Message::AccountExport(account) = Message::decode_for_ur_type(
        UrMessageType::Account.as_str(),
        &read_bound(&root, &manifest, "account"),
    )
    .unwrap() else {
        panic!("{label} account shape")
    };
    let Message::SigningRequest(request) = Message::decode_for_ur_type(
        UrMessageType::SignRequest.as_str(),
        &read_bound(&root, &manifest, "request"),
    )
    .unwrap() else {
        panic!("{label} request shape")
    };
    assert_eq!(request.network, crate::selected_network());
    assert_eq!(request.account_commitment, account.account_commitment);
    RetainedRoundFixture {
        label,
        network: crate::selected_network(),
        account: public_bip39_vault(request.network)
            .account_export()
            .unwrap(),
        request: final_one_child_round(current_public_request(&request)),
        fee_zat,
        total_leaving_zat,
        pools: Some(pools),
        intermediate: None,
    }
}

fn retained_linked(prefix: &str, network: NetworkId) -> RetainedRoundFixture {
    let label = match (prefix, network) {
        ("linked-ordinary-transparent-parent", NetworkId::Testnet) => {
            "linked-ordinary-transparent-parent-testnet"
        }
        ("linked-ordinary-transparent-parent", NetworkId::Mainnet) => {
            "linked-ordinary-transparent-parent-mainnet"
        }
        ("linked-ordinary-shielded-parent", NetworkId::Testnet) => {
            "linked-ordinary-shielded-parent-testnet"
        }
        _ => panic!("unsupported retained linked fixture"),
    };
    let root = fixture_root()
        .join("transparent-tex-operations")
        .join(label);
    let manifest: serde_json::Value =
        serde_json::from_slice(&std::fs::read(root.join("manifest.json")).unwrap()).unwrap();
    assert_eq!(manifest["fixture"].as_str(), Some(label));
    assert_eq!(manifest["network"].as_str(), Some(network_label(network)));
    assert_eq!(
        manifest["producer_manifest"]["mnemonic_entropy_hex"].as_str(),
        Some("00".repeat(32).as_str())
    );
    let Message::AccountExport(account) = Message::decode_for_ur_type(
        UrMessageType::Account.as_str(),
        &read_bound(&root, &manifest, "account.cbor"),
    )
    .unwrap() else {
        panic!("{label} account shape")
    };
    let Message::SigningRoundRequest(request) = Message::decode_for_ur_type(
        UrMessageType::RoundRequest.as_str(),
        &read_bound(&root, &manifest, "request.cbor"),
    )
    .unwrap() else {
        panic!("{label} signing round shape")
    };
    assert_eq!(request.children().len(), 2);
    assert_eq!(request.network(), network);
    assert_eq!(request.account_commitment(), account.account_commitment);
    let [edge] = request.manifest().unwrap().edges() else {
        panic!("{label} retained linked edge")
    };
    let intermediate = ExpectedIntermediate {
        parent_ordinal: edge.parent_ordinal(),
        pool: edge.parent_pool(),
        action_index: edge.parent_output_index(),
        value_zat: 110_000,
    };
    RetainedRoundFixture {
        label,
        network,
        account: public_bip39_vault(request.network())
            .account_export()
            .unwrap(),
        request: current_public_round(&request),
        fee_zat: 25_000,
        total_leaving_zat: 125_000,
        pools: None,
        intermediate: Some(intermediate),
    }
}

fn pool(
    pool: PoolId,
    input_zat: u64,
    owned_output_zat: u64,
    external_output_zat: u64,
    net_zat: i128,
) -> ExpectedPool {
    ExpectedPool {
        pool,
        input_zat,
        owned_output_zat,
        external_output_zat,
        net_zat,
    }
}

/// Requires the caller to hold the process-owner test guard and start from a
/// reset owner. This uses the real two-phase viewing install and returns the
/// actual nonzero selected generation.
pub(super) fn install_base_selection() -> InstalledSelection {
    let material = public_bip39_vault(crate::selected_network());
    let payload = Zeroizing::new(material.protected_payload().unwrap().to_vec());
    crate::install_viewing_for_test(payload.as_slice());
    let selected = crate::viewing_api::snapshot().unwrap();
    assert_ne!(selected.generation, 0);
    InstalledSelection {
        account_commitment: selected
            .identity
            .signing_account()
            .account_context()
            .account_commitment(),
        material,
        payload,
        generation: selected.generation,
        hidden_context: None,
    }
}

pub(super) fn install_empty_hidden_selection() -> InstalledSelection {
    install_hidden_selection(b"", b"")
}

pub(super) fn install_nfkd_hidden_selection() -> InstalledSelection {
    install_hidden_selection("Café".as_bytes(), b"Cafe\xcc\x81")
}

fn install_hidden_selection(first: &[u8], confirmation: &[u8]) -> InstalledSelection {
    let material = public_bip39_vault(crate::selected_network());
    let payload = Zeroizing::new(material.protected_payload().unwrap().to_vec());
    crate::install_viewing_for_test(payload.as_slice());
    let base_generation = crate::viewing_api::snapshot().unwrap().generation;
    assert_ne!(base_generation, 0);
    let begun = crate::vault_passphrase_context_begin();
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    let first_ptr = if first.is_empty() {
        std::ptr::null()
    } else {
        first.as_ptr()
    };
    let confirmation_ptr = if confirmation.is_empty() {
        std::ptr::null()
    } else {
        confirmation.as_ptr()
    };
    assert_eq!(
        unsafe {
            crate::vault_passphrase_context_submit(
                begun.context,
                first_ptr,
                first.len(),
                confirmation_ptr,
                confirmation.len(),
            )
        },
        VaultNativeStatus::Ok
    );
    assert_eq!(
        unsafe {
            crate::vault_custody_passphrase_context_prepare(
                begun.context,
                payload.as_ptr(),
                payload.len(),
            )
        },
        VaultNativeStatus::Ok
    );
    assert_eq!(
        crate::vault_passphrase_context_commit(begun.context),
        VaultNativeStatus::Ok
    );
    let selected = crate::viewing_api::snapshot().unwrap();
    assert_ne!(selected.generation, 0);
    assert_ne!(selected.generation, base_generation);
    InstalledSelection {
        account_commitment: selected
            .identity
            .signing_account()
            .account_context()
            .account_commitment(),
        material,
        payload,
        generation: selected.generation,
        hidden_context: Some(begun.context),
    }
}

/// Builds a real PCZT from the NFKD-derived seed. The fixture and selected
/// native identity use the same passphrase-derived canonical O+T account.
pub(super) fn nfkd_hidden_request(selection: &InstalledSelection) -> SigningRequest {
    assert!(selection.hidden_context.is_some());
    let passphrase =
        NativePassphrase::from_utf8(Zeroizing::new("Café".as_bytes().to_vec())).unwrap();
    let account = selection
        .material
        .account_export_with_passphrase(&passphrase)
        .unwrap();
    assert_eq!(account.account_commitment, selection.account_commitment);
    let seed = hex::decode(concat!(
        "2027607ffd9ff66d6d1eac724af639883bf55433dc21e063afa8678d970e8c8f1",
        "a6bb0904839814b4ea9dabed4f88f532c92209c2dcde33ce7161d89b2095df1"
    ))
    .unwrap();
    let fixture = vault_test_host::fixture::build_independent_batch_item_for_seed_and_network(
        &seed,
        0,
        true,
        crate::selected_network(),
    )
    .unwrap();
    assert_eq!(fixture.account_ufvk, account.canonical_ufvk);
    SigningRequest::new(
        RequestId::new([0xc8; 32]),
        crate::selected_network(),
        account.account_commitment,
        fixture.signer_pczt,
    )
    .unwrap()
}
