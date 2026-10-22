use super::CONTEXT_KEY;
use super::TransparentOperationContext;
use super::support::context;
use pczt::{Pczt, roles::updater::Updater};
use serde_json::Value;
use vault_protocol::Message;

pub struct Fixture {
    pub manifest: &'static str,
    pub pairing: &'static [u8],
    pub pczts: &'static [&'static [u8]],
    pub signatures: &'static [&'static [u8]],
}

macro_rules! fixture {
    ($name:literal, $($index:literal),+) => { Fixture {
        manifest: include_str!(concat!("../fixtures/governance-v3/", $name, ".json")),
        pairing: include_bytes!(concat!("../fixtures/governance-v3/", $name, ".pairing.cbor")),
        pczts: &[$(include_bytes!(concat!("../fixtures/governance-v3/", $name, "-", $index, ".pczt"))),+],
        signatures: &[$(include_bytes!(concat!("../fixtures/governance-v3/", $name, "-", $index, ".signature.bin"))),+],
    } };
}

pub const FIXTURES: [Fixture; 8] = [
    fixture!("mainnet-1", "0"),
    fixture!("mainnet-5", "0"),
    fixture!("mainnet-6", "0", "1"),
    fixture!("mainnet-10", "0", "1"),
    fixture!("testnet-1", "0"),
    fixture!("testnet-5", "0"),
    fixture!("testnet-6", "0", "1"),
    fixture!("testnet-10", "0", "1"),
];

pub fn paired(fixture: &Fixture) -> TransparentOperationContext {
    let Message::AccountPairingEnvelopeV1(pairing) = Message::decode(fixture.pairing).unwrap()
    else {
        panic!("pinned fixture must be a canonical account envelope");
    };
    TransparentOperationContext::from_pairing(&pairing).unwrap()
}

pub fn decorate(fixture: &Fixture, i: usize) -> Vec<u8> {
    let manifest: Value = serde_json::from_str(fixture.manifest).unwrap();
    let value = context(&manifest, &manifest["bundles"][i])
        .encode()
        .unwrap();
    Updater::new(Pczt::parse(fixture.pczts[i]).unwrap())
        .update_global_with(|mut global| {
            global.set_proprietary(CONTEXT_KEY.into(), value);
        })
        .finish()
        .serialize()
        .unwrap()
}
