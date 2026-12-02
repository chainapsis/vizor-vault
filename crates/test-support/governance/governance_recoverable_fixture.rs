use super::fixtures::{self, Fixture};
use sha2::{Digest, Sha256};
use vault_core::{RequestId, SigningRequest};
use vault_protocol::{
    logical_manifest::{
        LogicalManifestChild, LogicalManifestRound, LogicalOperationId, LogicalSigningManifest,
    },
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};

macro_rules! fixture {
    ($name:literal, $($index:literal),+) => { Fixture {
        manifest: include_str!(concat!("../../../../fixtures/governance-bip39-v1/", $name, "/manifest.json")),
        pairing: include_bytes!(concat!("../../../../fixtures/governance-bip39-v1/", $name, "/account-export.cbor")),
        pczts: &[$(include_bytes!(concat!("../../../../fixtures/governance-bip39-v1/", $name, "/bundle-", $index, ".pczt"))),+],
        signatures: &[$(include_bytes!(concat!("../../../../fixtures/governance-bip39-v1/", $name, "/bundle-", $index, "-reference-signature.bin"))),+],
    } };
}

pub const FIXTURES: [Fixture; 8] = [
    fixture!("mainnet-1-notes", "0"),
    fixture!("mainnet-5-notes", "0"),
    fixture!("mainnet-6-notes", "0", "1"),
    fixture!("mainnet-10-notes", "0", "1"),
    fixture!("testnet-1-notes", "0"),
    fixture!("testnet-5-notes", "0"),
    fixture!("testnet-6-notes", "0", "1"),
    fixture!("testnet-10-notes", "0", "1"),
];

pub fn request(f: &fixtures::Fixture) -> SigningRoundRequest {
    let context = fixtures::account(f);
    let account = context.account_export();
    let children: Vec<_> = (0..f.pczts.len())
        .map(|index| {
            let mut id = [0x63; 32];
            id[0] = index as u8;
            SigningRoundRequestChild::new(
                index as u32,
                SigningRequest::new(
                    RequestId::new(id),
                    account.network,
                    account.account_commitment,
                    fixtures::decorate(f, index),
                )
                .unwrap(),
            )
        })
        .collect();
    let manifest = LogicalSigningManifest::new(
        LogicalOperationId::new(Sha256::digest(f.manifest.as_bytes()).into()),
        account.network,
        account.account_commitment,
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
        vec![LogicalManifestRound::new(0, 0, children.len() as u32)],
        vec![],
    )
    .unwrap();
    SigningRoundRequest::round_zero(manifest, children).unwrap()
}
