use vizor_vault_core::{NetworkId, consensus_parameters::network_parameters};
use zcash_protocol::consensus::{NetworkUpgrade, Parameters};

#[test]
fn mainnet_nu8_activates_at_the_expected_height() {
    let mainnet = network_parameters(NetworkId::Mainnet);
    assert_eq!(
        mainnet
            .activation_height(NetworkUpgrade::Nu8)
            .map(u32::from),
        Some(3_685_000),
    );
    assert!(!mainnet.is_nu_active(NetworkUpgrade::Nu8, 3_684_999.into()));
    assert!(mainnet.is_nu_active(NetworkUpgrade::Nu8, 3_685_000.into()));
    assert!(mainnet.is_nu_active(NetworkUpgrade::Nu8, 3_685_001.into()));
}

#[test]
fn testnet_nu8_activates_at_the_expected_height() {
    assert_eq!(
        network_parameters(NetworkId::Testnet)
            .activation_height(NetworkUpgrade::Nu8)
            .map(u32::from),
        Some(4_726_000),
    );
}
