//! Product checks for comparing independently implemented Wallet encoders.
//! These checksums identify public synthetic test vectors. They are neither
//! account IDs nor authentication.

use minicbor::{Decoder, Encoder};
use sha2::{Digest, Sha256};
use vault_protocol::{AccountCommitment, AccountExport, Message, NetworkId};
use vault_store::native_vault::VaultDraft;
use zcash_keys::keys::UnifiedFullViewingKey;
use zcash_protocol::consensus::Network;

fn public_export(network: NetworkId, pq: bool) -> AccountExport {
    // Same public fixture as the scope scanning test.
    let mut words = [0; 24];
    words[23] = 102;
    let vault = VaultDraft::restore_for_network(&words, network)
        .unwrap()
        .complete_restore()
        .unwrap();
    let export = vault.account_export().unwrap();
    if pq {
        let identity = vault.process_viewing_identity().unwrap();
        export.with_pq_keys(Some(vault.pq_account_keys(None, &identity).unwrap()))
    } else {
        export
    }
}

// The alternative map replaces only the value of key 5. It deliberately
// excludes the diversifier key, account name, seed fingerprint and PQ keys.
fn profile(export: &AccountExport) -> Vec<u8> {
    let network = match export.network {
        NetworkId::Mainnet => Network::MainNetwork,
        NetworkId::Testnet => Network::TestNetwork,
    };
    let ufvk = UnifiedFullViewingKey::decode(&network, export.local_ufvk().unwrap()).unwrap();
    let sapling = ufvk.sapling().unwrap();
    let orchard = ufvk.orchard().unwrap().to_bytes();
    let transparent = ufvk.p2pkh().unwrap().serialize();
    let external = sapling.fvk().to_bytes();
    let internal = sapling.to_internal_fvk().to_bytes();

    let mut e = Encoder::new(Vec::new());
    e.map(6).unwrap();
    e.u8(2).unwrap().u8(1).unwrap(); // candidate profile
    for (tag, bytes) in [
        (3, orchard.as_slice()),
        (4, transparent.as_slice()),
        (5, external.as_slice()),
        (6, internal.as_slice()),
    ] {
        e.u8(tag).unwrap().bytes(bytes).unwrap();
    }
    e.u8(7).unwrap().u8(1).unwrap(); // candidate address policy
    e.into_writer()
}

fn identity_input(export: &AccountExport) -> Vec<u8> {
    let mut e = Encoder::new(Vec::new());
    e.map(3).unwrap();
    e.u8(2).unwrap().u8(export.network as u8).unwrap();
    e.u8(3).unwrap().u32(export.account_index).unwrap();
    e.u8(5).unwrap();
    let mut bytes = e.into_writer();
    bytes.extend(profile(export));
    bytes
}

// Cross-check the fixed layout without the encoder. Only the reference side
// has the original 128-byte Sapling item. Wallet only needs the two 96-byte slots.
fn check_layout(export: &AccountExport, input: &[u8]) {
    use zcash_address::unified::{Container, Encoding, Fvk, Ufvk};
    let (_, _, raw) = Ufvk::decode(export.local_ufvk().unwrap()).unwrap();
    assert_eq!(input.len(), 376);
    assert!(input.starts_with(&[
        0xa3,
        2,
        export.network as u8,
        3,
        0,
        5,
        0xa6,
        2,
        1,
        3,
        0x58,
        96
    ]));
    assert!(input[108..111] == [4, 0x58, 65]);
    assert!(input[176..179] == [5, 0x58, 96]);
    assert!(input[275..278] == [6, 0x58, 96]);
    assert!(input[374..] == [7, 1]);
    let items = raw.items();
    assert_eq!(items.len(), 3);
    for item in items {
        match item {
            Fvk::Orchard(key) => assert!(input[12..108] == key),
            Fvk::P2pkh(key) => assert!(input[111..176] == key),
            Fvk::Sapling(key) => {
                let full = sapling::zip32::DiversifiableFullViewingKey::from_bytes(&key).unwrap();
                assert!(input[179..275] == key[..96]);
                assert!(input[278..374] == full.to_internal_fvk().to_bytes());
                assert!(!input.windows(32).any(|w| w == &key[96..]));
            }
            _ => panic!("unexpected public fixture component"),
        }
    }
}

#[test]
fn candidate_identity_vectors_cover_both_networks_and_scope_order() {
    for (network, checksum) in [
        (
            NetworkId::Mainnet,
            "f70b51686bf05e807e01b0a7f100f0a8a50b7c7b777c6f4157c1739a3c991bad",
        ),
        (
            NetworkId::Testnet,
            "2ba2d9232e9b8f94e287114655a748063b12d5721422022efc35bacabafc28c8",
        ),
    ] {
        let mut export = public_export(network, false);
        let input = identity_input(&export);
        check_layout(&export, &input);
        assert!(hex::encode(Sha256::digest(&input)) == checksum);
        // Only the identity projection excludes the origin. This does not
        // change the separate signing-time derivation check.
        export.seed_fingerprint.0[0] ^= 1;
        assert!(identity_input(&export) == input);
    }
}

fn former_id(x: &AccountExport) -> AccountCommitment {
    let mut e = Encoder::new(Vec::new());
    e.array(3)
        .unwrap()
        .u8(x.network as u8)
        .unwrap()
        .u8(0)
        .unwrap()
        .str(x.local_ufvk().unwrap())
        .unwrap();
    AccountCommitment::new(
        Sha256::new()
            .chain_update(vault_protocol::hash_domains::CUSTODY)
            .chain_update(e.into_writer())
            .finalize()
            .into(),
    )
}
fn former_body(x: &AccountExport) -> Vec<u8> {
    let mut e = Encoder::new(Vec::new());
    e.map(5)
        .unwrap()
        .u8(2)
        .unwrap()
        .u8(x.network as u8)
        .unwrap()
        .u8(3)
        .unwrap()
        .u8(0)
        .unwrap()
        .u8(4)
        .unwrap()
        .bytes(x.seed_fingerprint.as_bytes())
        .unwrap()
        .u8(5)
        .unwrap()
        .str(x.local_ufvk().unwrap())
        .unwrap()
        .u8(6)
        .unwrap()
        .bytes(former_id(x).as_bytes())
        .unwrap();
    e.into_writer()
}

fn size_probe(export: AccountExport) -> usize {
    let replacement = profile(&export);
    let message = Message::AccountExport(export);
    let body = message.encode().unwrap();
    assert!(Message::decode_for_ur_type(message.ur_type(), &body).is_ok());
    let mut d = Decoder::new(&body);
    let mut field = None;
    for _ in 0..d.map().unwrap().unwrap() {
        let key = d.u8().unwrap();
        let start = d.position();
        d.skip().unwrap();
        if key == 5 {
            field = Some(start..d.position());
        }
    }
    assert_eq!(d.position(), body.len());
    assert!(body[field.unwrap()] == replacement);
    body.len()
}

#[test]
fn candidate_size_with_maximum_name_and_optional_pq_keys() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let plain = public_export(network, false);
        let pq = public_export(network, true)
            .with_display_name(Some("a".repeat(64)))
            .unwrap();
        assert!(identity_input(&plain) == identity_input(&pq));
        let plain = plain.with_display_name(Some("a".repeat(64))).unwrap();
        let sizes = [size_probe(plain), size_probe(pq)];
        assert_eq!(sizes, [513, 675]);
    }
}

#[path = "sapling_profile_vectors/commitment.rs"]
mod commitment;

#[path = "sapling_profile_vectors/admission.rs"]
mod admission;

#[path = "sapling_profile_vectors/storage.rs"]
mod storage;

#[path = "sapling_profile_vectors/export.rs"]
mod export;
