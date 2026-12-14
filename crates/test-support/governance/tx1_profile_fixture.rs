use std::{fs, path::PathBuf};

use orchard::primitives::redpallas::{Signature, SpendAuth, VerificationKey};
use pczt::{
    Pczt,
    roles::{signer::Signer, updater::Updater},
};
use serde_json::Value;
use sha2::{Digest, Sha256};
use vault_core::{
    RequestId, SigningRequest, governance::context_key, signing_account::SigningAccountContext,
};
use vault_protocol::{
    Message, NetworkId, UrMessageType,
    logical_manifest::{
        LogicalManifestChild, LogicalManifestRound, LogicalOperationId, LogicalSigningManifest,
    },
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};

use super::support;

pub const HEIGHTS: [u32; 6] = [
    3_543_404, 3_543_405, 3_543_406, 3_684_999, 3_685_000, 3_685_001,
];

pub struct Fixture {
    pub manifest: Value,
    pub original: Vec<u8>,
}

fn root() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../fixtures/governance-tx1-profile-v1")
}

/// Checks the fresh SDK original and its reference signature before Vault sees it.
pub fn load(height: u32) -> Fixture {
    let testnet = [
        4_465_025, 4_465_026, 4_465_027, 4_725_999, 4_726_000, 4_726_001,
    ]
    .contains(&height);
    assert!(HEIGHTS.contains(&height) || testnet);
    let directory = if testnet {
        root().join("testnet")
    } else {
        root()
    }
    .join(height.to_string());
    let manifest: Value =
        serde_json::from_slice(&fs::read(directory.join("manifest.json")).unwrap()).unwrap();
    let original = fs::read(directory.join("original.pczt")).unwrap();
    let effects = fs::read(directory.join("tx1-effects.bin")).unwrap();
    assert_eq!(manifest["synthetic_only"], true);
    assert_eq!(manifest["snapshot_height"], height);
    assert_eq!(
        manifest["sdk_revision"],
        "d09147a20ff07b6dfbc21be63403558d67a0675a"
    );
    assert_eq!(manifest["repeat_request_exact"], true);
    assert_eq!(
        format!("{:x}", Sha256::digest(&original)),
        manifest["original_pczt_sha256"]
    );
    assert_eq!(
        format!("{:x}", Sha256::digest(&effects)),
        manifest["tx1_effects_sha256"]
    );
    assert_eq!(effects.len(), 821);
    assert_eq!(effects[0], 1);
    let pczt = Pczt::parse(&original).unwrap();
    assert_eq!(*pczt.global().tx_version(), 6);
    assert_eq!(*pczt.global().consensus_branch_id(), 0x37a5_165b);
    assert_eq!(pczt.ironwood().actions().len(), 1);
    let rk = *pczt.ironwood().actions()[0].spend().rk();
    let sighash = Signer::new(pczt).unwrap().shielded_sighash();
    assert_eq!(sighash, support::bytes::<32>(&manifest["pczt_sighash_hex"]));
    let signature: [u8; 64] = fs::read(directory.join("reference-signature.bin"))
        .unwrap()
        .try_into()
        .unwrap();
    VerificationKey::<SpendAuth>::try_from(rk)
        .unwrap()
        .verify(&sighash, &Signature::from(signature))
        .unwrap();
    Fixture { manifest, original }
}

pub fn account(network: NetworkId) -> SigningAccountContext {
    let root = match network {
        NetworkId::Mainnet => root(),
        NetworkId::Testnet => root().join("testnet"),
    };
    let pairing = fs::read(root.join("account-export.cbor")).unwrap();
    let Message::AccountExport(export) =
        Message::decode_for_ur_type(UrMessageType::Account.as_str(), &pairing).unwrap()
    else {
        panic!("synthetic Mainnet account export");
    };
    SigningAccountContext::from_account_export(&export).unwrap()
}

pub fn request(fixture: &Fixture) -> SigningRequest {
    let network = match fixture.manifest["network"].as_str().unwrap() {
        "mainnet" => NetworkId::Mainnet,
        "testnet" => NetworkId::Testnet,
        _ => panic!("fixture network"),
    };
    let context = account(network);
    let witness = support::context(&fixture.manifest, &fixture.manifest);
    let decorated = Updater::new(Pczt::parse(&fixture.original).unwrap())
        .update_global_with(|mut global| {
            global.set_proprietary(context_key().into(), witness.encode().unwrap())
        })
        .finish()
        .serialize()
        .unwrap();
    let mut id = [0x74; 32];
    id[..4].copy_from_slice(&witness.snapshot_height.to_le_bytes());
    SigningRequest::new(
        RequestId::new(id),
        context.account_export().network,
        context.account_export().account_commitment,
        decorated,
    )
    .unwrap()
}

pub fn round(fixture: &Fixture) -> SigningRoundRequest {
    let request = request(fixture);
    let manifest = LogicalSigningManifest::new(
        LogicalOperationId::new(Sha256::digest(fixture.original.as_slice()).into()),
        request.network,
        request.account_commitment,
        vec![LogicalManifestChild::new(
            0,
            request.request_id,
            request.request_digest,
        )],
        vec![LogicalManifestRound::new(0, 0, 1)],
        vec![],
    )
    .unwrap();
    SigningRoundRequest::round_zero(manifest, vec![SigningRoundRequestChild::new(0, request)])
        .unwrap()
}
