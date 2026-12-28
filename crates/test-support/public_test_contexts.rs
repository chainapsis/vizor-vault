//! Public synthetic account exports. Regenerate with vizor-vault-store's
//! public_account_contexts example; this module never accepts seed material.

use vizor_vault_core::{AccountContext, NetworkId};
use vizor_vault_protocol::{AccountExport, SeedFingerprint};

pub fn export(network: NetworkId, label: &str) -> AccountExport {
    let contexts: serde_json::Value =
        serde_json::from_str(include_str!("public_account_contexts.json")).unwrap();
    let network_label = match network {
        NetworkId::Mainnet => "mainnet",
        NetworkId::Testnet => "testnet",
    };
    let value = &contexts[network_label][label];
    let fingerprint: [u8; 32] = serde_json::from_value(value["seed_fingerprint"].clone()).unwrap();
    AccountExport::new(
        network,
        0,
        SeedFingerprint::new(fingerprint),
        value["canonical_ufvk"].as_str().unwrap().to_owned(),
    )
    .unwrap()
}

pub fn account(network: NetworkId, label: &str) -> AccountContext {
    AccountContext::from_account_export(&export(network, label)).unwrap()
}
