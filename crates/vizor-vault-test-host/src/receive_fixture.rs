//! Public receive vectors bound to the frozen account-zero viewing key.
//! A separate account-one negative uses the explicitly public fixture seed.

use std::{fs, path::Path};

use anyhow::{Context, Result, bail};
use orchard::keys::Scope;
use serde_json::json;
use vizor_vault_protocol::{Message, NetworkId};
use zcash_keys::{
    address::UnifiedAddress,
    keys::{UnifiedAddressRequest, UnifiedFullViewingKey, UnifiedSpendingKey},
};
use zcash_protocol::consensus::Network;
use zip32::{AccountId, DiversifierIndex};

/// Derive the first external hybrid receiver from a public test account.
pub fn hybrid_receive_address(
    account: &vizor_vault_core::signing_account::SigningAccountContext,
) -> Result<String> {
    use orchard::{hardware_wallet::bonsai_viewing_key, keys::FullViewingKey};
    use zcash_keys::hybrid::HybridViewingKey;
    use zcash_protocol::consensus::NetworkType;

    let export = account.account_export();
    let keys = export
        .shielded_pq_keys
        .as_ref()
        .context("missing shielded PQ keys")?;
    let legacy = FullViewingKey::from_bytes(&account.account_context().orchard_fvk_bytes())
        .context("invalid Orchard FVK")?;
    let switched_fvk =
        bonsai_viewing_key(&legacy, &keys.public_key).context("invalid switched FVK")?;
    let network = match export.network {
        NetworkId::Mainnet => NetworkType::Main,
        NetworkId::Testnet => NetworkType::Test,
    };
    Ok(HybridViewingKey::new(switched_fvk)
        .receiver_at(0u32, Scope::External)
        .encode(network))
}

fn fixture_for(
    network_id: NetworkId,
    account_bytes: &[u8],
    review_bytes: &[u8],
) -> Result<serde_json::Value> {
    let Message::AccountExport(account) =
        Message::decode_for_kind(vizor_vault_protocol::MessageKind::Account, account_bytes)?
    else {
        bail!("expected public native-vault account fixture");
    };
    if account.network != network_id || account.account_index != 0 {
        bail!("unsupported public fixture account");
    }
    let network = match network_id {
        NetworkId::Mainnet => Network::MainNetwork,
        NetworkId::Testnet => Network::TestNetwork,
    };
    let ufvk = UnifiedFullViewingKey::decode(&network, &account.canonical_ufvk)
        .map_err(|_| anyhow::anyhow!("invalid public fixture UFVK"))?;
    let mut cases = Vec::new();
    for (name, index) in [
        ("default_external", [0; 11]),
        ("rotated_external", [42; 11]),
        ("maximum_diversifier", [255; 11]),
    ] {
        let address = ufvk
            .address(
                DiversifierIndex::from(index),
                UnifiedAddressRequest::ORCHARD,
            )?
            .encode(&network);
        cases.push(json!({"name":name,"address":address,"ownership":"external"}));
    }
    let internal = ufvk
        .orchard()
        .context("missing public Orchard FVK")?
        .address_at(DiversifierIndex::from([1; 11]), Scope::Internal);
    let internal = UnifiedAddress::from_receivers(Some(internal), None, None, None, None)
        .context("invalid internal fixture")?
        .encode(&network);
    cases.push(json!({"name":"internal_change","address":internal,"ownership":"internal"}));
    let original: serde_json::Value = serde_json::from_slice(review_bytes)?;
    let external = original["outputs"]
        .as_array()
        .context("current payment outputs")?
        .iter()
        .find(|o| o["role"] == "external_payment")
        .context("external payment receiver")?["address"]
        .as_str()
        .context("external address")?;
    cases.push(json!({"name":"other_account","address":external,"ownership":"not_owned"}));
    let other = UnifiedSpendingKey::from_seed(
        &network,
        &crate::fixture::SYNTHETIC_VAULT_SEED,
        AccountId::try_from(1).unwrap(),
    )
    .map_err(|_| anyhow::anyhow!("synthetic account-one derivation failed"))?
    .to_unified_full_viewing_key()
    .address(
        DiversifierIndex::from([0; 11]),
        UnifiedAddressRequest::ORCHARD,
    )?
    .encode(&network);
    cases.push(json!({"name":"same_seed_account_one","address":other,"ownership":"not_owned"}));
    Ok(json!({
        "schema":"seal.native-vault-receive.v1", "syntheticOnly":true,
        "network": match network_id { NetworkId::Mainnet => "mainnet", NetworkId::Testnet => "testnet" },
        "accountIndex":0,
        "accountCommitment":hex::encode(account.account_commitment.as_bytes()), "cases":cases,
    }))
}

fn fixture() -> Result<serde_json::Value> {
    fixture_for(
        NetworkId::Testnet,
        include_bytes!("../../../fixtures/hash-domains-v1/native-vault/account-export.pb"),
        include_bytes!("../../../fixtures/hash-domains-v1/native-vault/review.json"),
    )
}

pub fn fixture_for_network(
    network: NetworkId,
    account_bytes: &[u8],
    review_bytes: &[u8],
) -> Result<Vec<u8>> {
    Ok(serde_json::to_vec_pretty(&fixture_for(
        network,
        account_bytes,
        review_bytes,
    )?)?)
}

pub fn write_fixture(destination: &Path) -> Result<()> {
    let bytes = serde_json::to_vec_pretty(&fixture()?)?;
    if let Some(parent) = destination.parent() {
        fs::create_dir_all(parent)?;
    }
    fs::write(destination, bytes)?;
    println!(
        "Public native-vault receive vectors bound to the original UFVK; no custody or companion claim."
    );
    Ok(())
}

#[cfg(test)]
mod tests {
    #[test]
    fn frozen_receive_vectors_reproduce_from_the_original_account() {
        let expected: serde_json::Value = serde_json::from_slice(include_bytes!(
            "../../../fixtures/hash-domains-v1/native-vault/receive-addresses.json"
        ))
        .unwrap();
        assert_eq!(super::fixture().unwrap(), expected);
    }
}
