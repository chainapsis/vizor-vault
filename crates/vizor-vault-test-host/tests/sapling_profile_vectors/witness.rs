//! A one-note restart oracle for the future WalletRead adapter. The chain
//! checkpoint and the non-rewindable pairing authority are separate inputs.
use super::{Authority, Issue, Mode, NETWORKS, Projection, frames, public_export};
use rusqlite::{Connection, params};
use sapling::{
    CommitmentTree, IncrementalWitness, Node, Note, Rseed, keys::FullViewingKey, value::NoteValue,
};
use sha2::{Digest, Sha256};
use vizor_vault_protocol::NetworkId;
use vizor_vault_test_host::sapling_pairing::Admission;
use zcash_primitives::merkle_tree::{read_incremental_witness, write_incremental_witness};
use zcash_protocol::consensus::{NetworkConstants, Parameters};
use zip32::{AccountId, Scope};

struct Checkpoint {
    height: u32,
    root: Node,
    witness_digest: [u8; 32],
}

fn save(
    db: &mut Connection,
    height: u32,
    note: &Note,
    view: &FullViewingKey,
    witness: &IncrementalWitness,
) -> Checkpoint {
    let position = u64::from(witness.witnessed_position());
    let mut bytes = Vec::new();
    write_incremental_witness(witness, &mut bytes).unwrap();
    let root = witness.root();
    let tx = db.transaction().unwrap();
    tx.execute(
        "INSERT INTO notes(height, recipient, cmu, position, nf, root, witness)
        VALUES(?, ?, ?, ?, ?, ?, ?)",
        params![
            height,
            note.recipient().to_bytes().as_slice(),
            note.cmu().to_bytes().as_slice(),
            position,
            note.nf(&view.vk.nk, position).0.as_slice(),
            root.to_bytes().as_slice(),
            &bytes
        ],
    )
    .unwrap();
    tx.commit().unwrap();
    Checkpoint {
        height,
        root,
        witness_digest: Sha256::digest(bytes).into(),
    }
}

fn reopen(
    db: &Connection,
    trusted: &Checkpoint,
    note: &Note,
    view: &FullViewingKey,
) -> Option<IncrementalWitness> {
    // Select by trusted chain metadata and independently computed note data.
    // Only parse a witness matching the fixture's separate known-good digest.
    let (position, nf, bytes): (u64, Vec<u8>, Vec<u8>) = db
        .query_row(
            "SELECT position, nf, substr(witness, 1, 4097) FROM notes
         WHERE height=? AND recipient=? AND cmu=? AND root=? AND length(nf)=32",
            params![
                trusted.height,
                note.recipient().to_bytes().as_slice(),
                note.cmu().to_bytes().as_slice(),
                trusted.root.to_bytes().as_slice()
            ],
            |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
        )
        .ok()?;
    if bytes.len() > 4096 || <[u8; 32]>::from(Sha256::digest(&bytes)) != trusted.witness_digest {
        return None;
    }
    let mut input = bytes.as_slice();
    let witness: IncrementalWitness = read_incremental_witness(&mut input).ok()?;
    let path = witness.path()?;
    (input.is_empty()
        && u64::from(path.position()) == position
        && path.root(Node::from_cmu(&note.cmu())) == trusted.root
        && nf == note.nf(&view.vk.nk, position).0)
        .then_some(witness)
}

fn account(network: NetworkId) -> vizor_vault_core::AccountContext {
    let source = public_export(network, false);
    vizor_vault_core::AccountContext::from_ufvk(
        network,
        &source.canonical_ufvk,
        source.account_commitment,
    )
    .unwrap()
}

#[test]
fn restart_and_fork_replay_preserve_position_and_never_rewind_pairing() {
    for network in NETWORKS {
        let (plain, pq) = frames(network);
        let mut history = super::enroll(network, Mode::Plain, &plain).unwrap();
        let mut authority = Authority::open(Some(&mut history)).unwrap();
        let old = authority.confirmed().unwrap().clone();
        let pin = Projection::from_local(&public_export(network, false))
            .unwrap()
            .pin()
            .unwrap();
        let admitted = Admission::verify(&plain, &pin, Mode::Plain).unwrap();
        let view = FullViewingKey::read(&admitted.profile().external()[..]).unwrap();
        // Only the producer constructs the public fixture notes.
        let (index, address) = account(network)
            .sapling_dfvk()
            .find_address(78_001u32.into())
            .unwrap();
        let params = vizor_vault_core::consensus_parameters::network_parameters(network);
        let foreign = zcash_keys::keys::sapling::spending_key(
            &vizor_vault_test_host::fixture::SYNTHETIC_RECIPIENT_SEED,
            params.network_type().coin_type(),
            AccountId::ZERO,
        )
        .to_diversifiable_full_viewing_key()
        .default_address()
        .1;
        let note = address.create_note(NoteValue::from_raw(50_000), Rseed::AfterZip212([4; 32]));
        let outside = |tag| {
            Node::from_cmu(
                &foreign
                    .create_note(NoteValue::from_raw(12), Rseed::AfterZip212([tag; 32]))
                    .cmu(),
            )
        };
        let leaf = Node::from_cmu(&note.cmu());
        let mut prefix = CommitmentTree::empty();
        prefix.append(outside(1)).unwrap();
        prefix.append(leaf).unwrap();
        let start = IncrementalWitness::from_tree(prefix).unwrap();
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("recovery.sqlite");
        let mut db = Connection::open(&path).unwrap();
        db.execute_batch(
            "CREATE TABLE notes(height INTEGER PRIMARY KEY, recipient BLOB NOT NULL,
            cmu BLOB NOT NULL, position INTEGER NOT NULL, nf BLOB NOT NULL,
            root BLOB NOT NULL, witness BLOB NOT NULL) STRICT",
        )
        .unwrap();
        let prior = save(&mut db, 100, &note, &view, &start);
        drop(db);

        // Discovery did not authorize issuance or change. Only a later
        // authenticated snapshot can associate the receiver with its index.
        assert!(
            authority
                .issued_index(&old, &plain, Scope::External, &address)
                .unwrap()
                .is_none()
        );
        let latest = authority
            .prepare(&old, &pq, Mode::Quantum, Some(Issue::Receive(index)))
            .unwrap();
        authority.confirm(&latest.fixture_record(), &pq).unwrap();
        assert!(
            authority
                .issued_index(&latest, &pq, Scope::External, &address)
                .unwrap()
                == Some(index)
        );
        assert!(
            authority
                .issued_index(&latest, &pq, Scope::Internal, &address)
                .unwrap()
                .is_none()
        );
        assert!(authority.check_change(&latest, &pq, &address).is_err());
        let mut db = Connection::open(&path).unwrap();
        {
            let tx = db.transaction().unwrap();
            tx.execute("UPDATE notes SET position = 0", []).unwrap();
            assert!(reopen(&tx, &prior, &note, &view).is_none());
            tx.rollback().unwrap();
        }
        let internal = FullViewingKey::read(&admitted.profile().internal()[..]).unwrap();
        assert!(reopen(&db, &prior, &note, &internal).is_none());
        let mut resumed = reopen(&db, &prior, &note, &view).unwrap();
        resumed.append(outside(2)).unwrap();
        let branch = save(&mut db, 101, &note, &view, &resumed);
        drop(db);
        let db = Connection::open(&path).unwrap();
        assert!(reopen(&db, &branch, &note, &view).is_some());
        db.execute(
            "UPDATE notes SET witness = zeroblob(16) WHERE height=101",
            [],
        )
        .unwrap();
        assert!(reopen(&db, &branch, &note, &view).is_none());
        let mut replacement = reopen(&db, &prior, &note, &view).unwrap();
        replacement.append(outside(3)).unwrap();
        let mut replay = CommitmentTree::empty();
        for node in [outside(1), leaf, outside(3)] {
            replay.append(node).unwrap();
        }
        assert!(replacement.root() != branch.root);
        assert!(replacement.path().unwrap().root(leaf) == replay.root());
        assert_eq!(u64::from(replacement.witnessed_position()), 1);
        assert!(authority.resume(Some(&old), &plain).is_err());
        authority.resume(Some(&latest), &pq).unwrap();
    }
}
