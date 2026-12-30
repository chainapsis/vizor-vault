//! Reuse the adapter's synthetic host without shipping host code in the device archive.
#[path = "../../src/upstream/tests/host.rs"]
mod host;
#[path = "../../src/upstream/tests/hybrid.rs"]
mod hybrid;

use orchard::{
    hardware_wallet::{TrapdoorSecret, bonsai_viewing_key},
    keys::{FullViewingKey, SpendingKey},
};
use vault_nu9_adapter::{Account as Device, Network};

struct Account {
    legacy: FullViewingKey,
    switched: FullViewingKey,
    secret: TrapdoorSecret,
}

fn main() {
    let device = Device::derive(Network::Regtest, 0, &[7; 32]).unwrap();
    let sk = SpendingKey::from_zip32_seed(&[7; 32], 1, zip32::AccountId::ZERO).unwrap();
    let legacy = FullViewingKey::from(&sk);
    let account = Account {
        switched: bonsai_viewing_key(&legacy, device.public_key()).unwrap(),
        secret: TrapdoorSecret::from_spending_key(&sk),
        legacy,
    };
    let tx = host::build(&account, host::Options::default());
    let request = tx.bytes();
    assert_eq!(
        device.review(&request, 999).unwrap().summary().sighash,
        tx.digest
    );
    let mut fixture = request;
    fixture.extend(tx.commitment.to_bytes());
    fixture.extend(tx.digest);
    std::fs::write(concat!(env!("CARGO_MANIFEST_DIR"), "/regtest.bin"), fixture).unwrap();
}
