//! Private synthetic fixture. Only the independent anchor is trusted
//! to survive restoration of the journal and both local replicas.
use super::{Authority, History, Issue, Mode, NetworkId, Selection, Snapshot};
use crate::sapling_pairing::scan_comparison;
use anyhow::{Context, Result, bail, ensure};
use rusqlite::{Connection, OpenFlags, TransactionBehavior, params};
use std::path::Path;
use vizor_vault_protocol::AccountCommitment;

#[derive(PartialEq, Eq)]
pub(crate) struct Comparison {
    network: NetworkId,
    account: AccountCommitment,
    origin: [u8; 32],
    minimum: Mode,
    epoch: [u8; 32],
}

impl Comparison {
    pub(crate) fn challenge(&self) -> [u8; 32] {
        self.epoch
    }

    fn local(snapshot: &Snapshot) -> Self {
        Self {
            network: snapshot.network,
            account: snapshot.id,
            origin: snapshot.fingerprint,
            minimum: snapshot.minimum,
            epoch: snapshot.epoch,
        }
    }

    // The challenge is separate from the unversioned scan. The other
    // four fields come exclusively from the scan, never from the pin.
    pub(crate) fn scanned(body: &[u8], challenge: [u8; 32]) -> Result<Self> {
        let (network, account, origin, minimum) = scan_comparison(body)?;
        Ok(Self {
            network,
            account,
            origin,
            minimum,
            epoch: challenge,
        })
    }
}

pub(crate) struct Registry<'a> {
    pub(crate) root: &'a Path,
    pub(crate) network: NetworkId,
}

pub(crate) enum Step {
    Promote,
    Receive(u32),
    Change,
}

impl Step {
    fn fields(&self) -> (i64, u32) {
        match self {
            Self::Promote => (1, 0),
            Self::Receive(start) => (2, *start),
            Self::Change => (3, 0),
        }
    }
}

fn existing(path: &Path) -> Result<Connection> {
    Ok(Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_WRITE,
    )?)
}

fn vacant(path: &Path) -> Result<Connection> {
    std::fs::File::create_new(path)?;
    existing(path)
}

fn advance(history: &mut History, op: i64, start: u32, body: &[u8]) -> Result<Snapshot> {
    let mut authority = Authority::open(Some(history))?;
    let current = authority.confirmed()?.clone();
    let (mode, issue) = match (op, start) {
        (1, 0) => (Mode::Quantum, None),
        (2, index) => (current.minimum, Some(Issue::Receive(index.into()))),
        (3, 0) => (current.minimum, Some(Issue::DefaultChange)),
        _ => bail!("unknown fixture transition"),
    };
    Ok(authority.prepare(&current, body, mode, issue)?)
}

// Recreate by executing the complete ordered command log under the
// independently restored account. No Wallet blob is decoded as History.
fn replay(db: &Connection, network: NetworkId) -> Result<(History, Vec<u8>)> {
    check_anchor(db)?;
    let (epoch, minimum, tip): ([u8; 32], bool, u64) = db.query_row(
        "SELECT epoch,pq,tip FROM owner WHERE id=1 AND network=?",
        [network as u8],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
    )?;
    let mode = if minimum { Mode::Quantum } else { Mode::Plain };
    let (selection, initial) = Selection::for_epoch(network, mode, epoch)?;
    let mut stmt =
        db.prepare("SELECT generation,op,start,body,record,done FROM events ORDER BY generation")?;
    let mut rows = stmt.query([])?;
    let first = rows.next()?.context("missing enrollment")?;
    ensure!(
        first.get::<_, u64>(0)? == 0
            && first.get::<_, i64>(1)? == 0
            && first.get::<_, u32>(2)? == 0
    );
    let mut body: Vec<u8> = first.get(3)?;
    ensure!(first.get::<_, Vec<u8>>(4)? == initial.fixture_record());
    let mut history = selection.enroll(Some(&initial), &body)?;
    let mut generation = 0;
    if !first.get::<_, bool>(5)? {
        history.pending = Some(initial);
    }
    while let Some(row) = rows.next()? {
        body = row.get(3)?;
        let next = advance(&mut history, row.get(1)?, row.get(2)?, &body)?;
        generation = next.generation;
        let bytes: Vec<u8> = row.get(4)?;
        ensure!(generation == row.get::<_, u64>(0)? && bytes == next.fixture_record());
        if row.get::<_, bool>(5)? {
            Authority::open(Some(&mut history))?.confirm(&bytes, &body)?;
        }
    }
    ensure!(generation == tip);
    Ok((history, body))
}

// This digest is a local equality check, not a signature or a new wire
// format. Only the independent anchor is outside the rollback domain.
fn image(db: &Connection) -> Result<[u8; 32]> {
    use sha2::{Digest, Sha256};
    let mut hash = Sha256::new();
    hash.update(b"synthetic recovery journal v1");
    let (epoch, network, pq, tip): ([u8; 32], u8, u8, i64) = db.query_row(
        "SELECT epoch,network,pq,tip FROM main.owner WHERE id=1",
        [],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
    )?;
    hash.update(epoch);
    hash.update([network, pq]);
    hash.update(tip.to_le_bytes());
    let mut stmt = db.prepare(
        "SELECT generation,op,start,done,body,record FROM main.events ORDER BY generation",
    )?;
    let mut rows = stmt.query([])?;
    while let Some(row) = rows.next()? {
        for i in 0..4 {
            hash.update(row.get::<_, i64>(i)?.to_le_bytes());
        }
        for i in 4..6 {
            let bytes = row.get_ref(i)?.as_blob()?;
            hash.update((bytes.len() as u64).to_le_bytes());
            hash.update(bytes);
        }
    }
    Ok(hash.finalize().into())
}

fn check_anchor(db: &Connection) -> Result<()> {
    let last: [u8; 32] = db.query_row(
        "SELECT digest FROM anchor.seals ORDER BY revision DESC LIMIT 1",
        [],
        |r| r.get(0),
    )?;
    ensure!(last == image(db)?, "rollback against independent anchor");
    Ok(())
}

// One local SQLite super-journal models the owner's atomic compare and
// append. Both files must be real files with rollback journaling enabled.
fn seal(tx: rusqlite::Transaction<'_>) -> Result<()> {
    tx.execute(
        "INSERT INTO anchor.seals(digest) VALUES(?)",
        [image(&tx)?.as_slice()],
    )?;
    tx.commit()?;
    Ok(())
}

impl Registry<'_> {
    fn owner(&self) -> Result<Connection> {
        let db = existing(&self.root.join("journal.sqlite"))?;
        let anchor = self.root.join("anchor.sqlite");
        ensure!(anchor.is_file());
        db.execute(
            "ATTACH DATABASE ? AS anchor",
            [anchor.to_str().context("fixture path")?],
        )?;
        db.execute_batch("PRAGMA main.synchronous=FULL; PRAGMA anchor.synchronous=FULL;")?;
        for pragma in ["PRAGMA main.journal_mode", "PRAGMA anchor.journal_mode"] {
            let mode: String = db.query_row(pragma, [], |r| r.get(0))?;
            ensure!(mode == "delete");
        }
        Ok(db)
    }

    /// One-time ceremony by the independent fixture owner. This is never
    /// called on open errors. Store the challenge before showing it.
    pub(crate) fn commission(&self, minimum: Mode) -> Result<Comparison> {
        let (_, expected) = Selection::fresh_fixture(self.network, minimum)?;
        vacant(&self.root.join("anchor.sqlite"))?.execute_batch(
            "CREATE TABLE seals(revision INTEGER PRIMARY KEY,digest BLOB NOT NULL) STRICT;",
        )?;
        vacant(&self.root.join("journal.sqlite"))?;
        let mut db = self.owner()?;
        let tx = db.transaction()?;
        tx.execute_batch("CREATE TABLE owner(id INTEGER PRIMARY KEY CHECK(id=1),epoch BLOB NOT NULL,network INTEGER NOT NULL,
            pq INTEGER NOT NULL CHECK(pq IN (0,1)),tip INTEGER NOT NULL) STRICT;
            CREATE TABLE events(generation INTEGER PRIMARY KEY,op INTEGER NOT NULL,start INTEGER NOT NULL,
            body BLOB NOT NULL,record BLOB NOT NULL,done INTEGER NOT NULL CHECK(done IN (0,1))) STRICT;")?;
        tx.execute(
            "INSERT INTO owner VALUES(1,?,?,?,-1)",
            params![
                expected.epoch.as_slice(),
                self.network as u8,
                minimum == Mode::Quantum
            ],
        )?;
        seal(tx)?;
        Ok(Comparison::local(&expected))
    }

    pub(crate) fn enroll(&self, body: &[u8], approved: Option<&Comparison>) -> Result<()> {
        let mut db = self.owner()?;
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        check_anchor(&tx)?;
        let (epoch, pq): ([u8; 32], bool) = tx.query_row(
            "SELECT epoch,pq FROM owner WHERE id=1 AND tip=-1 AND network=?",
            [self.network as u8],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?;
        let mode = if pq { Mode::Quantum } else { Mode::Plain };
        let (selection, initial) = Selection::for_epoch(self.network, mode, epoch)?;
        let expected = Comparison::local(&initial);
        ensure!(approved == Some(&expected) && Comparison::scanned(body, epoch)? == expected);
        selection.enroll(Some(&initial), body)?;
        tx.execute(
            "INSERT INTO events VALUES(0,0,0,?,?,0)",
            params![body, initial.fixture_record()],
        )?;
        tx.execute("UPDATE owner SET tip=0", [])?;
        seal(tx)?;
        Ok(())
    }

    fn check_copies(&self, expected: &Snapshot, body: &[u8]) -> Result<()> {
        for file in ["history.sqlite", "wallet.sqlite"] {
            let db = existing(&self.root.join(file))?;
            let valid: bool = db.query_row(
                "SELECT record=? AND body=? FROM replica WHERE id=1",
                params![expected.fixture_record(), body],
                |r| r.get(0),
            )?;
            ensure!(valid, "stale replica");
        }
        Ok(())
    }

    pub(crate) fn prepare(&self, generation: u64, step: Step, body: &[u8]) -> Result<()> {
        let mut db = self.owner()?;
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let (mut history, previous) = replay(&tx, self.network)?;
        let current = Authority::open(Some(&mut history))?.confirmed()?.clone();
        ensure!(current.generation == generation);
        self.check_copies(&current, &previous)?;
        let (op, start) = step.fields();
        let next = advance(&mut history, op, start, body)?;
        tx.execute(
            "INSERT INTO events VALUES(?,?,?,?,?,0)",
            params![next.generation, op, start, body, next.fixture_record()],
        )?;
        tx.execute("UPDATE owner SET tip=?", [next.generation])?;
        seal(tx)?;
        Ok(())
    }

    // A pending transition is the sole repair source. Never authorize from
    // either local copy, even when both report the same generation.
    pub(crate) fn publish(&self, interrupt: impl FnOnce()) -> Result<()> {
        let mut db = self.owner()?;
        let lock = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let (history, body) = replay(&lock, self.network)?;
        let next = history.pending.context("no pending event")?;
        let mut interrupt = Some(interrupt);
        for file in ["history.sqlite", "wallet.sqlite"] {
            let mut local = existing(&self.root.join(file))?;
            let write = local.transaction()?;
            write.execute(
                "INSERT OR REPLACE INTO replica VALUES(1,?,?)",
                params![next.fixture_record(), body],
            )?;
            if file == "wallet.sqlite" {
                interrupt.take().unwrap()();
            }
            write.commit()?;
        }
        lock.commit()?;
        Ok(())
    }

    pub(crate) fn confirm(&self) -> Result<()> {
        let mut db = self.owner()?;
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let (history, body) = replay(&tx, self.network)?;
        let next = history.pending.context("no pending event")?;
        self.check_copies(&next, &body)?;
        ensure!(
            tx.execute(
                "UPDATE events SET done=1 WHERE generation=? AND done=0",
                [next.generation]
            )? == 1
        );
        seal(tx)?;
        Ok(())
    }

    pub(crate) fn read(&self) -> Result<(History, Vec<u8>)> {
        let mut db = self.owner()?;
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let (mut history, body) = replay(&tx, self.network)?;
        self.check_copies(Authority::open(Some(&mut history))?.confirmed()?, &body)?;
        tx.commit()?;
        Ok((history, body))
    }
}

pub(crate) fn initialize_replicas(root: &Path) -> Result<()> {
    for name in ["history.sqlite", "wallet.sqlite"] {
        vacant(&root.join(name))?.execute_batch(
            "CREATE TABLE replica(id INTEGER PRIMARY KEY CHECK(id=1),
            record BLOB NOT NULL,body BLOB NOT NULL) STRICT;",
        )?;
    }
    Ok(())
}
