//! Host-only candidate for comparing independently implemented Wallet encoders.
//! These checksums identify public synthetic test vectors. They are neither
//! account IDs nor authentication. The product wire stays unchanged.

use sha2::{Digest, Sha256};
use vizor_vault_protocol::protobuf;
use vizor_vault_protocol::{AccountExport, Error, Message, NetworkId};
use vizor_vault_store::native_vault::VaultDraft;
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
    let ufvk = UnifiedFullViewingKey::decode(&network, &export.canonical_ufvk).unwrap();
    let sapling = ufvk.sapling().unwrap();
    let orchard = ufvk.orchard().unwrap().to_bytes();
    let transparent = ufvk.p2pkh().unwrap().serialize();
    let external = sapling.fvk().to_bytes();
    let internal = sapling.to_internal_fvk().to_bytes();

    protobuf::encode(512, |w| {
        w.number(2, 1)?;
        w.bytes(3, &orchard)?;
        w.bytes(4, &transparent)?;
        w.bytes(5, &external)?;
        w.bytes(6, &internal)?;
        w.number(7, 1)
    })
    .unwrap()
    .to_vec()
}

fn identity_input(export: &AccountExport) -> Vec<u8> {
    let components = profile(export);
    protobuf::encode(512, |w| {
        w.number(2, export.network as u32)?;
        w.number(3, export.account_index)?;
        w.bytes(5, &components)
    })
    .unwrap()
    .to_vec()
}

// Cross-check the fixed layout without the encoder. Only the reference side
// has the original 128-byte Sapling item. Wallet only needs the two 96-byte slots.
fn check_layout(export: &AccountExport, input: &[u8]) {
    use zcash_address::unified::{Container, Encoding, Fvk, Ufvk};
    let (_, _, raw) = Ufvk::decode(&export.canonical_ufvk).unwrap();
    assert_eq!(input.len(), 370);
    assert!(input.starts_with(&[16, export.network as u8, 42, 0xed, 2, 16, 1, 26, 96]));
    assert!(input[105..107] == [34, 65]);
    assert!(input[172..174] == [42, 96]);
    assert!(input[270..272] == [50, 96]);
    assert!(input[368..] == [56, 1]);
    let items = raw.items();
    assert_eq!(items.len(), 3);
    for item in items {
        match item {
            Fvk::Orchard(key) => assert!(input[9..105] == key),
            Fvk::P2pkh(key) => assert!(input[107..172] == key),
            Fvk::Sapling(key) => {
                let full = sapling::zip32::DiversifiableFullViewingKey::from_bytes(&key).unwrap();
                assert!(input[174..270] == key[..96]);
                assert!(input[272..368] == full.to_internal_fvk().to_bytes());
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
            "4be884ee598e15e98ca5a7beb2f4b923df6cb21cf1ec3d3cf75c56c015a15f61",
        ),
        (
            NetworkId::Testnet,
            "055ca2f4f06e7678c76348275053b60413377ed034f321a10f5bea92ed91a839",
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

// Measure by substituting only the encoded value. The retained old commitment
// and PQ signature are fixed-width placeholders, never valid new bindings.
fn size_probe(export: AccountExport) -> usize {
    let replacement = profile(&export);
    let message = Message::AccountExport(export);
    let mut body = message.encode_zeroizing().unwrap();
    assert!(Message::decode_for_kind(message.message_type(), &body).is_ok());
    let mut d = protobuf::Reader::new(&body);
    d.number(2).unwrap();
    d.number(3).unwrap();
    d.bytes(4).unwrap();
    let old = d.bytes(5).unwrap();
    let end = old.as_ptr() as usize - body.as_ptr() as usize + old.len();
    let width = protobuf::encoded_len(|w| w.bytes(5, old)).unwrap();
    let field = protobuf::encode(512, |w| w.bytes(5, &replacement)).unwrap();
    body.splice(end - width..end, field.iter().copied());
    assert!(matches!(
        Message::decode_for_kind(message.message_type(), &body),
        Err(Error::InvalidProtobuf)
    ));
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
        // Field 25 adds 144 bytes in either mode, independent of the UFVK projection.
        assert_eq!(sizes, [505 + 144, 619 + 144]);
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
