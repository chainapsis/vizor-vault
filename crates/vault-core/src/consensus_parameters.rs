//! Vault's configured consensus schedule over the pinned Zakura parameters.

use zcash_protocol::consensus::{BlockHeight, Network, NetworkType, NetworkUpgrade, Parameters};

use crate::NetworkId;

/// The existing Mainnet NU8 activation; independent of PQ signing availability.
pub const NU8_MAINNET_ACTIVATION_HEIGHT: u32 = 3_685_000;

/// Selected-network parameters with Vault's configured Mainnet NU8 activation.
#[derive(Clone, Copy, Debug)]
pub struct NetworkParameters(Network);

pub fn network_parameters(network: NetworkId) -> NetworkParameters {
    NetworkParameters(match network {
        NetworkId::Mainnet => Network::MainNetwork,
        NetworkId::Testnet => Network::TestNetwork,
    })
}

impl Parameters for NetworkParameters {
    fn network_type(&self) -> NetworkType {
        self.0.network_type()
    }

    fn activation_height(&self, upgrade: NetworkUpgrade) -> Option<BlockHeight> {
        if self.0 == Network::MainNetwork && upgrade == NetworkUpgrade::Nu8 {
            Some(NU8_MAINNET_ACTIVATION_HEIGHT.into())
        } else {
            self.0.activation_height(upgrade)
        }
    }
}
