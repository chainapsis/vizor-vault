use vault_protocol::{AccountExport, NetworkId, SeedFingerprint};
use zcash_address::unified::{Encoding, Fvk, Ufvk};
use zcash_keys::keys::UnifiedSpendingKey;
use zcash_protocol::consensus::{Network, Parameters};
use zip32::AccountId;

pub fn account_export_from_seed(network: NetworkId, seed: &[u8]) -> AccountExport {
    let params = match network {
        NetworkId::Mainnet => Network::MainNetwork,
        NetworkId::Testnet => Network::TestNetwork,
    };
    let full = UnifiedSpendingKey::from_seed(&params, seed, AccountId::ZERO)
        .unwrap()
        .to_unified_full_viewing_key();
    let orchard = full.orchard().unwrap();
    let sapling = full.sapling().unwrap();
    let transparent: [u8; 65] = full.transparent().unwrap().serialize().try_into().unwrap();
    let ufvk = Ufvk::try_from_items(vec![
        Fvk::Orchard(orchard.to_bytes()),
        Fvk::Sapling(sapling.to_bytes()),
        Fvk::P2pkh(transparent),
    ])
    .unwrap()
    .encode(&params.network_type());
    AccountExport::new(
        network,
        0,
        SeedFingerprint::new(
            zip32::fingerprint::SeedFingerprint::from_seed(seed)
                .unwrap()
                .to_bytes(),
        ),
        ufvk,
    )
    .unwrap()
}
