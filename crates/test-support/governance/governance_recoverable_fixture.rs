use super::fixtures::{self, Fixture};
use sha2::{Digest, Sha256};
use vizor_vault_core::{RequestId, SigningRequest};
use vizor_vault_protocol::{
    logical_manifest::LogicalOperationId,
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
};

macro_rules! fixture {
    ($name:literal, $($index:literal),+) => { Fixture {
        manifest: include_str!(concat!("../../../fixtures/governance-bip39-v1/", $name, "/manifest.json")),
        pairing: include_bytes!(concat!("../../../fixtures/governance-bip39-v1/", $name, "/account-export.pb")),
        pczts: &[$(include_bytes!(concat!("../../../fixtures/governance-bip39-v1/", $name, "/bundle-", $index, ".pczt"))),+],
        signatures: &[$(include_bytes!(concat!("../../../fixtures/governance-bip39-v1/", $name, "/bundle-", $index, "-reference-signature.bin"))),+],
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
    SigningRoundRequest::new(
        LogicalOperationId::new(Sha256::digest(f.manifest.as_bytes()).into()),
        account.network,
        account.account_commitment,
        children,
    )
    .unwrap()
}
