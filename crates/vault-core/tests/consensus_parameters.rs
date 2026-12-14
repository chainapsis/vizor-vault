use vault_core::{NetworkId, consensus_parameters::network_parameters};
use zcash_protocol::consensus::{Network, NetworkConstants, NetworkUpgrade, Parameters};

const UPGRADES: [NetworkUpgrade; 12] = [
    NetworkUpgrade::Overwinter,
    NetworkUpgrade::Sapling,
    NetworkUpgrade::Blossom,
    NetworkUpgrade::Heartwood,
    NetworkUpgrade::Canopy,
    NetworkUpgrade::Nu5,
    NetworkUpgrade::Nu6,
    NetworkUpgrade::Nu6_1,
    NetworkUpgrade::Nu6_2,
    NetworkUpgrade::Nu6_3,
    NetworkUpgrade::Nu7,
    NetworkUpgrade::Nu8,
];

#[test]
fn configured_mainnet_nu8_preserves_the_existing_height() {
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
fn every_other_network_parameter_is_delegated_to_the_pinned_family() {
    for (id, stock) in [
        (NetworkId::Mainnet, Network::MainNetwork),
        (NetworkId::Testnet, Network::TestNetwork),
    ] {
        let configured = network_parameters(id);
        assert_eq!(configured.network_type(), stock.network_type());
        assert_eq!(configured.coin_type(), stock.coin_type());
        assert_eq!(
            configured.hrp_unified_address(),
            stock.hrp_unified_address()
        );
        assert_eq!(configured.hrp_unified_fvk(), stock.hrp_unified_fvk());
        for upgrade in UPGRADES {
            if id == NetworkId::Mainnet && upgrade == NetworkUpgrade::Nu8 {
                continue;
            }
            assert_eq!(
                configured.activation_height(upgrade),
                stock.activation_height(upgrade)
            );
        }
    }
    assert_eq!(
        network_parameters(NetworkId::Testnet)
            .activation_height(NetworkUpgrade::Nu8)
            .map(u32::from),
        Some(4_726_000),
    );
}
