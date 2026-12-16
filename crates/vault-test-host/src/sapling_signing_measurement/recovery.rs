//! Synthetic two-note restart oracle. Trusted history and chain checkpoints
//! live outside SQLite. The account signer still uses today's contract.
use super::*;
use crate::sapling_pairing::{Admission, Mode, Projection, SyntheticExport};
use crate::sapling_recovery::{Authority, Issue, Selection};
use rusqlite::{Connection, params};
use sapling::{CommitmentTree, IncrementalWitness, PaymentAddress, keys::FullViewingKey as View};
use zcash_primitives::merkle_tree::{read_incremental_witness, write_incremental_witness};
use zip32::Scope as KeyScope;

struct Point {
    height: u32,
    root: Node,
    checksums: [[u8; 32]; 2],
}

struct Input {
    note: Note,
    witness: IncrementalWitness,
}

fn save(
    db: &mut Connection,
    height: u32,
    inputs: &[Input; 2],
    spent: Option<[u8; 32]>,
) -> Result<Point> {
    let tx = db.transaction()?;
    // Replace the fork atomically, retaining independently issued addresses.
    tx.execute("DELETE FROM paths WHERE height >= ?", [height])?;
    let root = inputs[0].witness.root();
    let mut checksums = [[0; 32]; 2];
    for (slot, input) in inputs.iter().enumerate() {
        ensure!(input.witness.root() == root);
        let mut bytes = vec![];
        write_incremental_witness(&input.witness, &mut bytes)?;
        checksums[slot] = Sha256::digest(&bytes).into();
        let changed = tx.execute(
            "INSERT INTO paths SELECT ?,slot,?, ?, nf IS ? FROM notes WHERE slot=?",
            params![
                height,
                root.to_bytes().as_slice(),
                bytes,
                spent.as_ref().map(|n| n.as_slice()),
                slot
            ],
        )?;
        ensure!(changed == 1);
    }
    tx.commit()?;
    Ok(Point {
        height,
        root,
        checksums,
    })
}

fn load(db: &Connection, point: &Point, views: &[View; 2]) -> Result<[Input; 2]> {
    let mut inputs = Vec::new();
    for (slot, view) in views.iter().enumerate() {
        let mut stmt = db.prepare(
            "SELECT receiver, amount, seed, pos, cmu, nf, witness
            FROM notes JOIN paths USING(slot) WHERE height=? AND slot=? AND root=?
            AND length(witness) BETWEEN 1 AND 4096 AND spent=0",
        )?;
        let mut rows = stmt.query(params![
            point.height,
            slot,
            point.root.to_bytes().as_slice()
        ])?;
        let row = rows.next()?.context("missing unspent input")?;
        let receiver =
            PaymentAddress::from_bytes(&row.get(0)?).context("invalid fixture receiver")?;
        ensure!(view.vk.to_payment_address(*receiver.diversifier()) == Some(receiver));
        let note = receiver.create_note(
            NoteValue::from_raw(row.get(1)?),
            Rseed::AfterZip212(row.get(2)?),
        );
        let position: u64 = row.get(3)?;
        ensure!(row.get::<_, [u8; 32]>(4)? == note.cmu().to_bytes());
        ensure!(row.get::<_, [u8; 32]>(5)? == note.nf(&view.vk.nk, position).0);
        let bytes: Vec<u8> = row.get(6)?;
        ensure!(<[u8; 32]>::from(Sha256::digest(&bytes)) == point.checksums[slot]);
        let mut reader = bytes.as_slice();
        let witness: IncrementalWitness = read_incremental_witness(&mut reader)?;
        ensure!(reader.is_empty() && u64::from(witness.witnessed_position()) == position);
        ensure!(
            witness
                .path()
                .context("missing path")?
                .root(Node::from_cmu(&note.cmu()))
                == point.root
        );
        inputs.push(Input { note, witness });
    }
    inputs.try_into().map_err(|_| anyhow!("input count"))
}

fn setup(
    db: &mut Connection,
    receivers: [PaymentAddress; 2],
    views: &[View; 2],
    foreign: Node,
) -> Result<Point> {
    db.execute_batch(
        "CREATE TABLE notes(slot INTEGER PRIMARY KEY, receiver BLOB, amount INTEGER,
        seed BLOB, pos INTEGER UNIQUE, cmu BLOB, nf BLOB UNIQUE, idx BLOB) STRICT;
        CREATE TABLE paths(height INTEGER, slot INTEGER, root BLOB, witness BLOB,
        spent INTEGER, PRIMARY KEY(height,slot)) STRICT;",
    )?;
    let mut tree = CommitmentTree::empty();
    let mut inputs: Vec<Input> = vec![];
    for (slot, receiver) in receivers.into_iter().enumerate() {
        let seed = [0x42 + slot as u8; 32];
        let note = receiver.create_note(NoteValue::from_raw(1_000_000), Rseed::AfterZip212(seed));
        let leaf = Node::from_cmu(&note.cmu());
        if slot == 1 {
            tree.append(foreign).unwrap();
            inputs[0].witness.append(foreign).unwrap();
            inputs[0].witness.append(leaf).unwrap();
        }
        tree.append(leaf).unwrap();
        let witness = IncrementalWitness::from_tree(tree.clone()).context("fixture witness")?;
        let pos = u64::from(witness.witnessed_position());
        db.execute(
            "INSERT INTO notes VALUES (?,?,?,?,?,?,?,NULL)",
            params![
                slot,
                receiver.to_bytes().as_slice(),
                note.value().inner(),
                seed.as_slice(),
                pos,
                note.cmu().to_bytes().as_slice(),
                note.nf(&views[slot].vk.nk, pos).0.as_slice()
            ],
        )?;
        inputs.push(Input { note, witness });
    }
    save(
        db,
        100,
        &inputs.try_into().map_err(|_| anyhow!("input count"))?,
        None,
    )
}

fn exercise(network: NetworkId, params_dir: Option<&Path>) -> Result<()> {
    let mut words = [0; 24];
    words[23] = 102;
    let source = VaultDraft::restore_for_network(&words, network)
        .map_err(debug_error)?
        .complete_restore()
        .map_err(debug_error)?
        .account_export()
        .map_err(debug_error)?;
    let pin = Projection::from_local(&source)?.pin()?;
    let frame = SyntheticExport::restore(network, &pin, Mode::Quantum, None)?;
    let (selection, receipt) = Selection::fresh_fixture(network, Mode::Quantum)?;
    let mut history = selection.enroll(Some(&receipt), frame.body())?;
    let views = || -> Result<[View; 2]> {
        let admitted = Admission::verify(frame.body(), &pin, Mode::Quantum)?;
        Ok([
            View::read(&admitted.profile().external()[..])?,
            View::read(&admitted.profile().internal()[..])?,
        ])
    };
    let other = zcash_keys::keys::sapling::spending_key(
        &crate::fixture::SYNTHETIC_RECIPIENT_SEED,
        crate::fixture::synthetic_schedule(network)
            .network_type()
            .coin_type(),
        zip32::AccountId::ZERO,
    )
    .default_address()
    .1;
    let foreign = |tag| {
        Node::from_cmu(
            &other
                .create_note(NoteValue::from_raw(9), Rseed::AfterZip212([tag; 32]))
                .cmu(),
        )
    };
    let dir = tempfile::tempdir()?;
    let path = dir.path().join("public.sqlite");
    let open = || Connection::open(&path);
    let prior = {
        let account = vault_core::AccountContext::from_ufvk(
            network,
            source.local_ufvk()?,
            source.account_commitment,
        )
        .map_err(debug_error)?;
        let dfvk = account.local_sapling_dfvk().context("local issuer")?;
        setup(
            &mut open()?,
            [
                dfvk.find_address(78_001u32.into()).context("address")?.1,
                dfvk.change_address().1,
            ],
            &views()?,
            foreign(1),
        )?
    };
    // First post-restart block spends the external note. Restore the index
    // only from a later confirmed issuance, independently of fork height.
    let abandoned = {
        let mut db = open()?;
        let mut inputs = load(&db, &prior, &views()?)?;
        let mut authority = Authority::open(Some(&mut history))?;
        let mut state = authority.confirmed()?.clone();
        for (slot, scope, issue) in [
            (0, KeyScope::External, Issue::Receive(78_001u32.into())),
            (1, KeyScope::Internal, Issue::DefaultChange),
        ] {
            let address = inputs[slot].note.recipient();
            ensure!(
                authority
                    .issued_index(&state, frame.body(), scope, &address)?
                    .is_none()
            );
            state = authority.prepare(&state, frame.body(), Mode::Quantum, Some(issue))?;
            authority.confirm(&state.fixture_record(), frame.body())?;
            let index = authority
                .issued_index(&state, frame.body(), scope, &address)?
                .context("issued index")?;
            ensure!(
                db.execute(
                    "UPDATE notes SET idx=? WHERE slot=? AND receiver=? AND idx IS NULL",
                    params![
                        index.as_bytes().as_slice(),
                        slot,
                        address.to_bytes().as_slice()
                    ]
                )? == 1
            );
        }
        for input in &mut inputs {
            input.witness.append(foreign(2)).unwrap();
        }
        let spent = inputs[0].note.nf(&views()?[0].vk.nk, 0).0;
        save(&mut db, 101, &inputs, Some(spent))?
    };
    let replacement = {
        let mut db = open()?;
        // Verify exactly which input became unavailable on the first fork.
        let spent_slots = db
            .prepare("SELECT slot FROM paths WHERE height=? AND spent=1 ORDER BY slot")?
            .query_map([abandoned.height], |row| row.get::<_, i64>(0))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        ensure!(spent_slots == [0]);
        ensure!(load(&db, &abandoned, &views()?).is_err());
        let mut restored = load(&db, &prior, &views()?)?;
        for input in &mut restored {
            input.witness.append(foreign(3)).unwrap();
        }
        save(&mut db, 101, &restored, None)?
    };
    let db = open()?;
    let views = views()?;
    ensure!(Authority::open(Some(&mut history))?.confirmed()?.generation == 2);
    verify_restored(
        network,
        params_dir,
        &db,
        &mut history,
        frame.body(),
        views,
        Forks {
            foreign: [foreign(1), foreign(3)],
            replacement,
            abandoned,
        },
    )
}

struct Forks {
    foreign: [Node; 2],
    replacement: Point,
    abandoned: Point,
}

fn verify_restored(
    network: NetworkId,
    params_dir: Option<&Path>,
    db: &Connection,
    history: &mut crate::sapling_recovery::History,
    body: &[u8],
    views: [View; 2],
    forks: Forks,
) -> Result<()> {
    let Forks {
        foreign,
        replacement,
        abandoned,
    } = forks;
    ensure!(load(db, &abandoned, &views).is_err());
    let inputs = load(db, &replacement, &views)?;
    let mut replay = CommitmentTree::empty();
    for node in [
        Node::from_cmu(&inputs[0].note.cmu()),
        foreign[0],
        Node::from_cmu(&inputs[1].note.cmu()),
        foreign[1],
    ] {
        replay.append(node).unwrap();
    }
    ensure!(replay.root() == replacement.root && replacement.root != abandoned.root);
    let authority = Authority::open(Some(history))?;
    let state = authority.confirmed()?;

    for (slot, scope) in [KeyScope::External, KeyScope::Internal]
        .into_iter()
        .enumerate()
    {
        let idx: [u8; 11] =
            db.query_row("SELECT idx FROM notes WHERE slot=?", [slot], |r| r.get(0))?;
        ensure!(
            authority.issued_index(state, body, scope, &inputs[slot].note.recipient())?
                == Some(idx.into())
        );
    }
    authority.check_change(state, body, &inputs[1].note.recipient())?;
    let paths = inputs
        .iter()
        .map(|input| input.witness.path().unwrap())
        .collect();
    let notes = views
        .iter()
        .cloned()
        .zip(inputs.into_iter().map(|i| i.note))
        .collect();
    let dest = Destination::Transparent;
    let original = build_with_paths(
        network,
        2,
        dest,
        Some(notes),
        synthetic_nu6_3_target_height(network)?,
        None,
        Some(paths),
    )?;
    let result = measure_with_views(network, 2, dest, original, params_dir, None, Some(&views))?;
    ensure!(result["scopes"] == 2 && result["pgkPersisted"] == false);
    if params_dir.is_some() {
        ensure!(
            result["proofGenerated"] == true
                && result["transactionBytes"]
                    .as_u64()
                    .is_some_and(|len| len > 0)
        );
    }
    Ok(())
}

#[test]
fn restart_and_reorg_use_persisted_paths_for_both_scopes() -> Result<()> {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        exercise(network, None)?;
    }
    Ok(())
}

#[test]
#[ignore = "requires existing public Sapling proving parameters"]
fn extract_from_reopened_replacement_branch() -> Result<()> {
    let dir = std::env::var_os("VAULT_NU8_SAPLING_PARAMS").context("public parameters required")?;
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        exercise(network, Some(Path::new(&dir)))?;
    }
    Ok(())
}

mod restart;
