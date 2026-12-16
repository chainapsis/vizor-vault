//! The independent authority never comes from the wallet's database.
use super::{NETWORKS, public_export};
use vault_protocol::NetworkId;
use vault_store::{native_vault::VaultDraft, passphrase::NativePassphrase};
use vault_test_host::{
    sapling_pairing::{Admission, Mode, Projection, SyntheticExport},
    sapling_recovery::{Authority, Failure, History, Issue, Purpose, Selection},
};
use zip32::Scope;

fn frames(network: NetworkId) -> (Vec<u8>, Vec<u8>) {
    let pin = Projection::from_local(&public_export(network, false))
        .unwrap()
        .pin()
        .unwrap();
    let export = |mode| {
        SyntheticExport::restore(network, &pin, mode, None)
            .unwrap()
            .body()
            .to_vec()
    };
    (export(Mode::Plain), export(Mode::Quantum))
}

fn enroll(network: NetworkId, minimum: Mode, frame: &[u8]) -> Result<History, Failure> {
    let (selection, independent) = Selection::fresh_fixture(network, minimum)?;
    selection.enroll(Some(&independent), frame)
}

#[test]
fn enrollment_requires_a_separate_source_and_a_confirmed_operation() {
    for network in NETWORKS {
        let (plain, quantum) = frames(network);
        assert!(matches!(
            Selection::fresh_fixture(network, Mode::Plain)
                .unwrap()
                .0
                .enroll(None, &plain),
            Err(Failure::Comparison)
        ));
        assert!(enroll(network, Mode::Plain, &quantum).is_err());
        assert!(enroll(network, Mode::Quantum, &plain).is_err());
        let mut source = public_export(network, false);
        source.seed_fingerprint.0[0] ^= 1;
        let altered = Projection::from_local(&source).unwrap();
        let wrong = altered.encode(None, None).unwrap();
        // The circular comparison succeeds. The independent one must fail.
        assert!(Admission::verify(&wrong, &altered.pin().unwrap(), Mode::Plain).is_ok());
        assert!(enroll(network, Mode::Plain, &wrong).is_err());
        let mut words = [0; 24];
        words[23] = 102;
        let phrase = NativePassphrase::from_utf8(b"public alternate".to_vec().into()).unwrap();
        let other = VaultDraft::restore_for_network(&words, network)
            .unwrap()
            .complete_restore()
            .unwrap()
            .account_export_with_passphrase(&phrase)
            .unwrap();
        let mixed = Projection::from_local(&other)
            .unwrap()
            .encode(None, None)
            .unwrap();
        assert!(enroll(network, Mode::Plain, &mixed).is_err());

        // Splice only the internal scope from another source on the same
        // network. Recompute key 6 so a stale ID cannot mask the wrong pair.
        let mut hybrid = plain.clone();
        let mut input = super::identity_input(&public_export(network, false));
        let alternate = super::identity_input(&other);
        input[278..374].copy_from_slice(&alternate[278..374]);
        hybrid[40..411].copy_from_slice(&input[5..]);
        hybrid[414..].copy_from_slice(super::super::commitment::candidate_id(&input).as_bytes());
        assert!(enroll(network, Mode::Plain, &hybrid).is_err());
    }
}

#[test]
fn both_sides_of_an_interrupted_write_remain_blocked_until_readback() {
    for network in NETWORKS {
        let (plain, pq) = frames(network);
        let fresh = || enroll(network, Mode::Plain, &plain).unwrap();
        let mut history = fresh();
        let mut authority = Authority::open(Some(&mut history)).unwrap();
        let old = authority.confirmed().unwrap().clone();
        assert_eq!(authority.resume(None, &plain), Err(Failure::Stale));
        authority.resume(Some(&old), &plain).unwrap();
        let next = authority
            .prepare(&old, &pq, Mode::Quantum, Some(Issue::DefaultChange))
            .unwrap();
        assert!(authority.resume(Some(&old), &plain).is_err());
        assert!(authority.resume(Some(&next), &pq).is_err());
        assert!(authority.prepare(&old, &pq, Mode::Quantum, None).is_err());
        assert!(authority.confirm(&old.fixture_record(), &plain).is_err());
        assert!(authority.confirm(&next.fixture_record(), &plain).is_err());
        assert!(authority.confirmed().is_err());
        authority.confirm(&next.fixture_record(), &pq).unwrap();
        authority.resume(Some(&next), &pq).unwrap();
        assert!(authority.confirm(&next.fixture_record(), &pq).is_err());
        assert!(
            authority
                .prepare(
                    &next,
                    &plain,
                    Mode::Plain,
                    Some(Issue::Receive(0u32.into()))
                )
                .is_err()
        );
        // Restore the body, mode, generation and list together.
        assert_eq!(authority.resume(Some(&old), &plain), Err(Failure::Stale));
        assert!(authority.resume(Some(&next), &plain).is_err());
        assert!(authority.resume(Some(&old), &pq).is_err());
        // The same fixture and empty list no longer produce the same epoch.
        let (selection, _) = Selection::fresh_fixture(network, Mode::Plain).unwrap();
        assert!(selection.enroll(Some(&old), &plain).is_err());
        let mut new_history = fresh();
        let new = Authority::open(Some(&mut new_history)).unwrap();
        assert_eq!(new.resume(Some(&old), &plain), Err(Failure::Stale));
        assert!(new.recover(&old.fixture_record(), &plain).is_err());
        assert!(Authority::open(None).is_err());
    }
}

#[test]
fn issuance_authenticates_every_entry_and_change_requires_the_local_source() {
    for network in NETWORKS {
        let (plain, _) = frames(network);
        let mut history = enroll(network, Mode::Plain, &plain).unwrap();
        let mut authority = Authority::open(Some(&mut history)).unwrap();
        let empty = authority.confirmed().unwrap().clone();
        let receive = || Issue::Receive(78_001u32.into());
        let first = authority
            .prepare(&empty, &plain, Mode::Plain, Some(receive()))
            .unwrap();
        authority.confirm(&first.fixture_record(), &plain).unwrap();
        assert!(
            authority
                .prepare(&first, &plain, Mode::Plain, Some(receive()))
                .is_err()
        );
        let second = authority
            .prepare(&first, &plain, Mode::Plain, Some(Issue::DefaultChange))
            .unwrap();
        let change = second.issued[1].recipient;
        authority.confirm(&second.fixture_record(), &plain).unwrap();
        assert!(second.id == empty.id && second.generation == 2);
        assert!(authority.resume(Some(&first), &plain).is_err());
        assert!(
            authority
                .check_change(&second, &plain, &first.issued[0].recipient)
                .is_err()
        );
        authority.check_change(&second, &plain, &change).unwrap();
        for mutation in 0..14 {
            let mut bad = second.clone();
            match mutation {
                0 => bad.issued.clear(),
                1 => bad.issued.swap(0, 1),
                2 => bad.issued.push(first.issued[0].clone()),
                3 => bad.issued[1].purpose = Purpose::Receive,
                4 => bad.issued[1].scope = Scope::External,
                5 => bad.issued[1].index = u32::MAX.into(),
                6 => bad.issued[1].recipient = first.issued[0].recipient,
                7 => bad.fingerprint[0] ^= 1,
                8 => bad.generation -= 1,
                9 => bad.id = super::super::former_id(&public_export(network, false)),
                10 => bad.minimum = Mode::Quantum,
                11 => bad.issued[1].generation -= 1,
                12 => bad.quantum_since = Some(1),
                _ => {
                    bad.network = if network == NetworkId::Mainnet {
                        NetworkId::Testnet
                    } else {
                        NetworkId::Mainnet
                    }
                }
            }
            assert_eq!(
                authority.check_change(&bad, &plain, &change),
                Err(Failure::Stale)
            );
        }
    }
}

#[test]
fn full_viewing_containers_are_never_recovery_inputs() {
    for network in NETWORKS {
        let (plain, _) = frames(network);
        let mut history = enroll(network, Mode::Plain, &plain).unwrap();
        let authority = Authority::open(Some(&mut history)).unwrap();
        let source = public_export(network, false);
        let account = vault_core::AccountContext::from_ufvk(
            network,
            source.local_ufvk().unwrap(),
            source.account_commitment,
        )
        .unwrap();
        let sapling = account.local_sapling_dfvk().unwrap();
        let params = vault_core::consensus_parameters::network_parameters(network);
        let ufvk =
            zcash_keys::keys::UnifiedFullViewingKey::decode(&params, source.local_ufvk().unwrap())
                .unwrap();
        let uivk = ufvk
            .to_unified_incoming_viewing_key()
            .encode(&params)
            .unwrap();
        let parsed = zcash_keys::keys::UnifiedIncomingViewingKey::decode(&params, &uivk).unwrap();
        assert!(parsed.encode(&params).unwrap() == uivk);
        let dfvk = sapling.to_bytes();
        let incoming = sapling.to_external_ivk().to_bytes();
        assert!(dfvk[96..] == incoming[..32]);
        for payload in [
            &dfvk[..],
            &incoming[..],
            &incoming[..32],
            source.local_ufvk().unwrap().as_bytes(),
            uivk.as_bytes(),
        ] {
            assert!(
                authority
                    .resume(authority.confirmed().ok(), payload)
                    .is_err()
            );
            // Try to attach the container to an otherwise genuine body
            // under a fresh optional-looking field, preserving its ID.
            let mut augmented = plain.clone();
            assert_eq!(augmented[0], 0xa5);
            augmented[0] = 0xa6;
            let mut e = minicbor::Encoder::new(&mut augmented);
            e.u8(22).unwrap().bytes(payload).unwrap();
            assert!(
                authority
                    .resume(authority.confirmed().ok(), &augmented)
                    .is_err()
            );
        }
        let old = super::super::former_body(&source);
        assert!(authority.resume(authority.confirmed().ok(), &old).is_err());
    }
}

#[path = "witness.rs"]
mod witness;

#[test]
fn independent_selection_binds_origin_floor_and_epoch() {
    for network in NETWORKS {
        let (plain, pq) = frames(network);
        for field in 0..4 {
            let (selection, mut receipt) =
                Selection::fresh_fixture(network, Mode::Quantum).unwrap();
            match field {
                0 => receipt.minimum = Mode::Plain,
                1 => receipt.fingerprint[0] ^= 1,
                2 => receipt.quantum_since = None,
                _ => receipt = Selection::fresh_fixture(network, Mode::Quantum).unwrap().1,
            }
            assert!(matches!(
                selection.enroll(Some(&receipt), &pq),
                Err(Failure::Comparison)
            ));
        }
        let mut history = enroll(network, Mode::Quantum, &pq).unwrap();
        let authority = Authority::open(Some(&mut history)).unwrap();
        let current = authority.confirmed().unwrap();
        assert_eq!(current.quantum_since, Some(0));
        assert!(
            authority
                .recover(&current.fixture_record(), &plain)
                .is_err()
        );
        assert!(authority.recover(&plain, &plain).is_err());
    }
}

#[test]
fn disk_readback_binds_pending_promotion_and_unused_addresses() -> anyhow::Result<()> {
    use rusqlite::Connection;
    for network in NETWORKS {
        let dir = tempfile::tempdir()?;
        let path = dir.path().join("public-replica.sqlite");
        let open = || Connection::open(&path);
        open()?.execute_batch(
            "CREATE TABLE replica(slot INTEGER PRIMARY KEY CHECK(slot=1),
            state BLOB NOT NULL, body BLOB NOT NULL) STRICT",
        )?;
        let write = |record: &[u8], frame: &[u8], commit: bool| -> rusqlite::Result<()> {
            let mut db = open()?;
            let tx = db.transaction()?;
            tx.execute(
                "INSERT OR REPLACE INTO replica VALUES(1,?,?)",
                [record, frame],
            )?;
            if commit { tx.commit() } else { tx.rollback() }
        };
        let read = || -> rusqlite::Result<(Vec<u8>, Vec<u8>)> {
            open()?.query_row(
                "SELECT state,body FROM replica WHERE slot=1
                AND length(state)<=4096 AND length(body)<=2048",
                [],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
        };
        let (plain, pq) = frames(network);
        let mut history = enroll(network, Mode::Plain, &plain)?;
        let mut authority = Authority::open(Some(&mut history))?;
        let initial = authority.confirmed()?.clone();
        write(&initial.fixture_record(), &plain, true)?;
        let pending =
            authority.prepare(&initial, &pq, Mode::Quantum, Some(Issue::DefaultChange))?;
        write(&pending.fixture_record(), &pq, false)?;
        let (stale, old_body) = read()?;
        let mut restarted = Authority::open(Some(&mut history))?;
        assert!(restarted.recover(&stale, &old_body).is_err());
        assert!(restarted.confirm(&stale, &old_body).is_err());
        assert!(
            restarted
                .confirm(&pending.fixture_record(), &old_body)
                .is_err()
        );
        write(&pending.fixture_record(), &pq, true)?;
        let (promoted, body) = read()?;
        let mut reopened = Authority::open(Some(&mut history))?;
        assert!(reopened.recover(&promoted, &body).is_err());
        reopened.confirm(&promoted, &body)?;
        let confirmed = reopened.recover(&promoted, &body)?.clone();
        assert_eq!(confirmed.quantum_since, Some(1));
        reopened.check_change(&confirmed, &body, &confirmed.issued[0].recipient)?;
        let unused = reopened.prepare(
            &confirmed,
            &body,
            Mode::Quantum,
            Some(Issue::Receive(91u32.into())),
        )?;
        write(&unused.fixture_record(), &body, true)?;
        let (record, body) = read()?;
        let mut current = Authority::open(Some(&mut history))?;
        current.confirm(&record, &body)?;
        assert_eq!(current.recover(&record, &body)?.issued.len(), 2);
        for at in 0..record.len() {
            let mut changed = record.clone();
            changed[at] ^= 1;
            assert!(current.recover(&changed, &body).is_err());
        }
        // A valid earlier PQ snapshot still omits the unused receiver.
        for (bytes, frame) in [(&promoted, &pq), (&stale, &plain)] {
            write(bytes, frame, true)?;
            let (bad, old_frame) = read()?;
            let mut open_again = Authority::open(Some(&mut history))?;
            assert!(open_again.recover(&bad, &old_frame).is_err());
            assert!(
                open_again
                    .prepare(
                        &confirmed,
                        &pq,
                        Mode::Quantum,
                        Some(Issue::Receive(99u32.into()))
                    )
                    .is_err()
            );
        }
    }
    Ok(())
}
