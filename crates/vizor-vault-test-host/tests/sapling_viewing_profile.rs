//! Public synthetic host experiment. The two slots are test inputs, not a wire
//! format or an authentication mechanism. The product still exports a DFVK.

use rand::{SeedableRng, rngs::StdRng};
use sapling::{
    Note, Nullifier, Rseed,
    keys::FullViewingKey,
    note_encryption::{SaplingDomain, sapling_note_encryption},
    value::NoteValue,
    zip32::DiversifiableFullViewingKey,
};
use vizor_vault_protocol::NetworkId;
use vizor_vault_store::native_vault::VaultDraft;
use vizor_vault_test_host::fixture::SYNTHETIC_RECIPIENT_SEED;
use zcash_client_backend::{
    proto::compact_formats::{
        ChainMetadata, CompactBlock, CompactSaplingOutput, CompactSaplingSpend, CompactTx,
    },
    scanning::{Nullifiers, ScanningKey, ScanningKeyOps, ScanningKeys, scan_block},
};
use zcash_keys::keys::UnifiedFullViewingKey;
use zcash_note_encryption::{COMPACT_NOTE_SIZE, Domain};
use zcash_protocol::consensus::{Network, NetworkConstants, Parameters};
use zip32::{AccountId, Scope};

const NETWORK: Network = Network::TestNetwork;
const ACCOUNT: u32 = 1;

struct ScopeViews {
    external: [u8; 96],
    internal: [u8; 96],
}

fn public_export() -> vizor_vault_protocol::AccountExport {
    // Same public test account as sapling_owned_padding.
    let mut words = [0; 24];
    words[23] = 102;
    VaultDraft::restore_for_network(&words, NetworkId::Testnet)
        .unwrap()
        .complete_restore()
        .unwrap()
        .account_export()
        .unwrap()
}

fn public_account() -> DiversifiableFullViewingKey {
    let export = public_export();
    UnifiedFullViewingKey::decode(&NETWORK, &export.canonical_ufvk)
        .unwrap()
        .sapling()
        .unwrap()
        .clone()
}

fn project(account: &DiversifiableFullViewingKey) -> ScopeViews {
    ScopeViews {
        external: account.fvk().to_bytes(),
        internal: account.to_internal_fvk().to_bytes(),
    }
}

// The consumer takes only two non-diversifiable FVKs. Never manufacture a
// placeholder dk or obtain scope information from the fixture's account.
fn scanner(views: &ScopeViews) -> ScanningKeys<u32, Scope> {
    let mut keys = std::collections::HashMap::new();
    for (scope, bytes) in [
        (Scope::External, &views.external),
        (Scope::Internal, &views.internal),
    ] {
        let view = FullViewingKey::read(&bytes[..]).unwrap();
        let key = ScanningKey::new(view.vk.ivk(), Some(view.vk.nk), ACCOUNT, Some(scope));
        let key: Box<dyn ScanningKeyOps<SaplingDomain, u32, Nullifier> + Send + Sync> =
            Box::new(key);
        keys.insert(scope, key);
    }
    ScanningKeys::new(keys, Default::default(), Default::default())
}

fn output(note: Note, rng: &mut StdRng) -> CompactSaplingOutput {
    let cmu = note.cmu().to_bytes().to_vec();
    let enc = sapling_note_encryption(None, note, [0; 512], rng);
    CompactSaplingOutput {
        cmu,
        ephemeral_key: SaplingDomain::epk_bytes(enc.epk()).as_ref().to_vec(),
        ciphertext: enc.encrypt_note_plaintext()[..COMPACT_NOTE_SIZE].to_vec(),
    }
}

fn block(n: u8, tx: CompactTx) -> CompactBlock {
    CompactBlock {
        height: 2_000_000 + u64::from(n),
        hash: vec![n; 32],
        prev_hash: vec![n - 1; 32],
        vtx: vec![CompactTx {
            index: 1,
            txid: vec![n; 32],
            ..tx
        }],
        chain_metadata: Some(ChainMetadata {
            // The block begins after 73 earlier commitments.
            sapling_commitment_tree_size: 76,
            ..Default::default()
        }),
        ..Default::default()
    }
}

#[test]
fn scope_slots_preserve_viewing_components() {
    let account = public_account();
    let views = project(&account);
    for (scope, bytes) in [
        (Scope::External, views.external),
        (Scope::Internal, views.internal),
    ] {
        let view = FullViewingKey::read(&bytes[..]).unwrap();
        assert!(view.vk.ak == account.fvk().vk.ak);
        assert!(view.vk.nk == account.to_nk(scope));
        assert!(view.ovk == account.to_ovk(scope));
    }
}

#[test]
fn scoped_views_track_receipts_change_and_spends_at_global_positions() {
    let account = public_account();
    let views = project(&account);
    use vizor_vault_test_host::sapling_pairing::{Admission, Mode, Projection};
    let pin = Projection::from_local(&public_export())
        .unwrap()
        .pin()
        .unwrap();
    let frame = Projection::from_local(&public_export())
        .unwrap()
        .encode(None, None)
        .unwrap();
    let verified = Admission::verify(&frame, &pin, Mode::Plain).unwrap();
    let received = ScopeViews {
        external: *verified.profile().external(),
        internal: *verified.profile().internal(),
    };
    assert!(views.external == received.external && views.internal == received.internal);
    let scans = scanner(&received);
    let foreign = zcash_keys::keys::sapling::spending_key(
        &SYNTHETIC_RECIPIENT_SEED,
        NETWORK.network_type().coin_type(),
        AccountId::ZERO,
    )
    .to_diversifiable_full_viewing_key();
    let external = account.find_address(78_001u32.into()).unwrap().1;
    assert!(external != account.default_address().1);
    let notes = [
        (external, 41),
        (foreign.default_address().1, 42),
        (account.change_address().1, 43),
    ]
    .map(|(addr, tag)| {
        addr.create_note(NoteValue::from_raw(50_000), Rseed::AfterZip212([tag; 32]))
    });
    let mut rng = StdRng::from_seed([71; 32]);
    let outputs = notes.iter().cloned().map(|n| output(n, &mut rng)).collect();
    let receive = block(
        1,
        CompactTx {
            outputs,
            ..Default::default()
        },
    );
    let mut tracked = Nullifiers::empty();
    let found = scan_block(&NETWORK, receive, &scans, &tracked, None).unwrap();
    assert_eq!(found.transactions().len(), 1);
    let owned = found.transactions()[0].sapling_outputs();
    assert_eq!(owned.len(), 2);
    for (index, position, scope) in [(0, 73, Scope::External), (2, 75, Scope::Internal)] {
        let item = owned.iter().find(|o| o.index() == index).unwrap();
        let note = &notes[index];
        assert_eq!(*item.account_id(), ACCOUNT);
        assert_eq!(item.recipient_key_scope(), Some(scope));
        assert_eq!(u64::from(item.note_commitment_tree_position()), position);
        assert!(item.note() == note);
        assert!(item.nf() == Some(&note.nf(&account.to_nk(scope), position)));
    }
    tracked.update_with(&found);
    assert_eq!(tracked.sapling().len(), 2);
    let mut prior = found.to_block_metadata();
    // Neither a wrong scope nor skipping the foreign commitment identifies a spend.
    for (height, nf, remaining) in [
        (2, notes[2].nf(&account.to_nk(Scope::External), 75), 2),
        (3, notes[2].nf(&account.to_nk(Scope::Internal), 74), 2),
        (4, notes[2].nf(&account.to_nk(Scope::Internal), 75), 1),
        (5, notes[0].nf(&account.to_nk(Scope::External), 73), 0),
    ] {
        let spends = vec![CompactSaplingSpend { nf: nf.0.to_vec() }];
        let next = block(
            height,
            CompactTx {
                spends,
                ..Default::default()
            },
        );
        let result = scan_block(&NETWORK, next, &scans, &tracked, Some(&prior)).unwrap();
        if remaining == 2 {
            assert!(result.transactions().is_empty());
        } else {
            assert_eq!(result.transactions().len(), 1);
            let matched = result.transactions()[0].sapling_spends();
            assert_eq!(matched.len(), 1);
            assert_eq!(*matched[0].account_id(), ACCOUNT);
            assert!(matched[0].nf() == &nf);
        }
        tracked.update_with(&result);
        assert_eq!(tracked.sapling().len(), remaining);
        prior = result.to_block_metadata();
    }
}
