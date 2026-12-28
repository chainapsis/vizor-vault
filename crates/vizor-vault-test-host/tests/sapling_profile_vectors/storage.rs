//! Synthetic single-account SQLite model. Trust and the minimum permitted
//! mode are supplied by the caller across restart, never read from this row.

use super::public_export;
use rusqlite::{Connection, OptionalExtension, TransactionBehavior};
use vizor_vault_protocol::NetworkId;
use vizor_vault_test_host::sapling_pairing::{Admission, Mode, Pin, Projection, SyntheticExport};

#[derive(Debug, thiserror::Error)]
enum Failure {
    #[error("database failure")]
    Storage(#[from] rusqlite::Error),
    #[error("pairing rejected")]
    Invalid(#[from] vizor_vault_test_host::sapling_pairing::Error),
    #[error("unexpected stored state")]
    State,
}

type Result<T> = std::result::Result<T, Failure>;

fn read(db: &Connection, pin: &Pin, expected: Mode) -> Result<Option<Vec<u8>>> {
    let row = db
        .query_row(
            "SELECT substr(body, 1, 2049) FROM pairing WHERE slot = 1",
            [],
            |row| row.get::<_, Vec<u8>>(0),
        )
        .optional()?;
    if let Some(frame) = &row {
        Admission::verify(frame, pin, expected)?;
    }
    Ok(row)
}

// First import requires an empty slot. Rescans require the expected prior
// mode, and a valid plain rescan cannot erase an admitted PQ extension.
fn import(
    db: &mut Connection,
    pin: &Pin,
    previous: Option<Mode>,
    requested: Mode,
    body: &[u8],
) -> Result<()> {
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let incoming = Admission::verify(body, pin, requested)?;
    if let Some(mode) = previous {
        let row = read(&tx, pin, mode)?.ok_or(Failure::State)?;
        let stored = Admission::verify(&row, pin, mode)?;
        if stored.profile().identity_input()? != incoming.profile().identity_input()? {
            return Err(Failure::State);
        }
        if let Some(old) = stored.pq_keys() {
            if let Some(new) = incoming.pq_keys()
                && old.public_keys() != new.public_keys()
            {
                return Err(Failure::State);
            }
            // Preserve the original record, including its untrusted label.
            return Ok(tx.commit()?);
        }
        tx.execute("UPDATE pairing SET body = ?1 WHERE slot = 1", [body])?;
    } else {
        tx.execute("INSERT INTO pairing(slot,body) VALUES (1,?1)", [body])?;
    }
    Ok(tx.commit()?)
}

#[test]
fn reopen_rechecks_binding_and_rescans_preserve_admitted_keys() -> Result<()> {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("synthetic.sqlite");
    let network = NetworkId::Testnet;
    let export = public_export(network, false);
    let local = Projection::from_local(&export)?;
    let selected = local.pin()?;
    let plain = SyntheticExport::restore(network, &selected, Mode::Plain, None)?
        .body()
        .to_vec();
    let pq = SyntheticExport::restore(network, &selected, Mode::Quantum, None)?
        .body()
        .to_vec();
    let mut corrupt = pq.clone();
    *corrupt.last_mut().unwrap() ^= 1;
    {
        let mut db = Connection::open(&path)?;
        db.execute_batch(
            "CREATE TABLE pairing(slot INTEGER PRIMARY KEY CHECK(slot=1),
            body BLOB NOT NULL CHECK(length(body) BETWEEN 1 AND 2048)) STRICT;",
        )?;
        let pin = local.pin()?;
        assert!(import(&mut db, &pin, None, Mode::Quantum, &corrupt).is_err());
        assert!(read(&db, &pin, Mode::Plain)?.is_none());
        import(&mut db, &pin, None, Mode::Plain, &plain)?;
        assert!(import(&mut db, &pin, None, Mode::Quantum, &pq).is_err());
        assert!(import(&mut db, &pin, Some(Mode::Plain), Mode::Quantum, &corrupt).is_err());
        assert!(read(&db, &pin, Mode::Plain)?.unwrap() == plain);
        import(&mut db, &pin, Some(Mode::Plain), Mode::Quantum, &pq)?;
    }
    let restored = Projection::from_local(&public_export(network, false))?.pin()?;
    {
        let mut db = Connection::open(&path)?;
        assert!(read(&db, &restored, Mode::Quantum)?.unwrap() == pq);
        import(&mut db, &restored, Some(Mode::Quantum), Mode::Plain, &plain)?;
        import(&mut db, &restored, Some(Mode::Quantum), Mode::Quantum, &pq)?;
        assert!(read(&db, &restored, Mode::Quantum)?.unwrap() == pq);
        db.execute("UPDATE pairing SET body = ?1", [&corrupt])?;
    }
    let mut db = Connection::open(&path)?;
    assert!(matches!(
        read(&db, &restored, Mode::Quantum),
        Err(Failure::Invalid(_))
    ));
    assert!(import(&mut db, &restored, Some(Mode::Quantum), Mode::Quantum, &pq).is_err());
    db.execute("UPDATE pairing SET body = ?1", [&plain])?;
    assert!(matches!(
        read(&db, &restored, Mode::Quantum),
        Err(Failure::Invalid(_))
    ));
    Ok(())
}
