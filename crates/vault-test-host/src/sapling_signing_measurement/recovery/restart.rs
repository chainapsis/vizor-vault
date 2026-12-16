//! Child processes get only a fixture directory, network and action.
//! The reference branch is independently replayed from public chain data.
use super::*;
use crate::sapling_recovery::persistent::{Comparison, Registry, Step, initialize_replicas};
use std::{env, fs, process::Command};

fn run(root: &Path, network: NetworkId, action: &str) -> Result<()> {
    let reg = Registry { root, network };
    let mut words = [0; 24];
    words[23] = 102;
    let source = VaultDraft::restore_for_network(&words, network)
        .map_err(debug_error)?
        .complete_restore()
        .map_err(debug_error)?
        .account_export()
        .map_err(debug_error)?;
    let pin = Projection::from_local(&source)?.pin()?;
    let plain = SyntheticExport::restore(network, &pin, Mode::Plain, None)?;
    let pq = SyntheticExport::restore(network, &pin, Mode::Quantum, None)?;
    let wallet = || {
        Connection::open_with_flags(
            root.join("wallet.sqlite"),
            rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE,
        )
    };
    let replicas = ["history.sqlite", "wallet.sqlite"];
    match action {
        "enroll" => {
            initialize_replicas(root)?;
            let display = reg.commission(Mode::Plain)?;
            let epoch = display.challenge();
            fs::copy(root.join("journal.sqlite"), root.join("before-enrollment"))?;
            fs::write(root.join("public-challenge"), epoch)?;
            let mut changed = source;
            changed.seed_fingerprint.0[0] ^= 1;
            let wrong = Projection::from_local(&changed)?.encode(None, None)?;
            let circular = Comparison::scanned(&wrong, epoch)?;
            ensure!(display != circular && reg.enroll(&wrong, Some(&circular)).is_err());
            ensure!(reg.enroll(plain.body(), None).is_err());
            for bad in [
                Comparison::scanned(pq.body(), epoch)?,
                Comparison::scanned(plain.body(), [0; 32])?,
            ] {
                ensure!(reg.enroll(plain.body(), Some(&bad)).is_err());
            }
            let receipt = Comparison::scanned(plain.body(), epoch)?;
            ensure!(display == receipt);
            reg.enroll(plain.body(), Some(&receipt))?;
            ensure!(reg.enroll(plain.body(), Some(&receipt)).is_err());
            ensure!(reg.read().is_err());
            reg.publish(|| {})?;
            reg.confirm()?;
            fs::copy(root.join("journal.sqlite"), root.join("journal.old"))?;
            for file in replicas {
                fs::copy(root.join(file), root.join(format!("{file}.old")))?;
            }
            return Ok(());
        }
        "interrupt" => {
            reg.prepare(0, Step::Promote, pq.body())?;
            // Exit without unwinding after history commits but while the
            // wallet transaction remains open. No destructor rolls it back.
            reg.publish(|| std::process::exit(73))?;
            anyhow::bail!("interrupt not reached")
        }
        "repair" => {
            let current: Vec<u8> =
                wallet()?.query_row("SELECT body FROM replica", [], |r| r.get(0))?;
            ensure!(current == plain.body());
            let other: Vec<u8> = Connection::open_with_flags(
                root.join("history.sqlite"),
                rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY,
            )?
            .query_row("SELECT body FROM replica", [], |r| r.get(0))?;
            ensure!(other == pq.body());
            ensure!(reg.read().is_err() && reg.confirm().is_err());
            ensure!(reg.prepare(0, Step::Change, pq.body()).is_err());
            reg.publish(|| {})?;
            ensure!(reg.read().is_err());
            return Ok(());
        }
        "confirm" => {
            ensure!(reg.read().is_err());
            reg.confirm()?;
            ensure!(reg.confirm().is_err());
            ensure!(reg.read()?.1 == pq.body());
            return Ok(());
        }
        "rollback" => {
            for file in replicas {
                fs::copy(root.join(format!("{file}.old")), root.join(file))?;
            }
            ensure!(reg.read().is_err());
            ensure!(reg.prepare(3, Step::Receive(100_000), pq.body()).is_err());
            ensure!(reg.publish(|| {}).is_err());
            ensure!(reg.commission(Mode::Plain).is_err());
            let fresh = rand::random();
            let replay = Comparison::scanned(plain.body(), fresh)?;
            ensure!(reg.enroll(plain.body(), Some(&replay)).is_err());
            fs::copy(root.join("journal.old"), root.join("journal.sqlite"))?;
            ensure!(
                reg.read()
                    .err()
                    .context("accepted old journal")?
                    .to_string()
                    == "rollback against independent anchor"
            );
            ensure!(reg.enroll(plain.body(), Some(&replay)).is_err());
            // Even the genuine original challenge and a pristine pre-enrollment
            // journal cannot authorize a second generation zero.
            let original: [u8; 32] = fs::read(root.join("public-challenge"))?
                .try_into()
                .map_err(|_| anyhow!("challenge length"))?;
            let old = Comparison::scanned(plain.body(), original)?;
            fs::copy(root.join("before-enrollment"), root.join("journal.sqlite"))?;
            ensure!(reg.enroll(plain.body(), Some(&old)).is_err());
            fs::rename(root.join("journal.sqlite"), root.join("offline"))?;
            ensure!(reg.commission(Mode::Plain).is_err());
            ensure!(reg.read().is_err() && reg.enroll(plain.body(), Some(&replay)).is_err());
            ensure!(!root.join("journal.sqlite").exists());
            return Ok(());
        }
        _ => {}
    }
    let (mut history, body) = reg.read()?;
    let admitted = Admission::verify(&body, &pin, Mode::Quantum)?;
    let views = [
        View::read(&admitted.profile().external()[..])?,
        View::read(&admitted.profile().internal()[..])?,
    ];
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
    let account = vault_core::AccountContext::from_ufvk(
        network,
        source.local_ufvk()?,
        source.account_commitment,
    )
    .map_err(debug_error)?;
    let dfvk = account.local_sapling_dfvk().context("local issuer")?;
    let receivers = [
        dfvk.find_address(78_001u32.into()).context("address")?.1,
        dfvk.change_address().1,
    ];
    let mut db = wallet()?;
    if action == "scan" {
        setup(&mut db, receivers, &views, foreign(1))?;
        return Ok(());
    }
    // Reference data is computed independently of persisted Wallet rows.
    let mut reference = Connection::open_in_memory()?;
    let prior = setup(&mut reference, receivers, &views, foreign(1))?;
    let spent = load(&reference, &prior, &views)?[0]
        .note
        .nf(&views[0].vk.nk, 0)
        .0;
    let branch = |db: &mut Connection, tag, spent| -> Result<Point> {
        let mut inputs = load(db, &prior, &views)?;
        for input in &mut inputs {
            input.witness.append(foreign(tag)).unwrap();
        }
        save(db, 101, &inputs, spent)
    };
    if action == "spend" {
        let inputs = load(&db, &prior, &views)?;
        ensure!(
            db.query_row("SELECT count(*) FROM notes WHERE idx IS NULL", [], |r| r
                .get::<_, i64>(0))?
                == 2
        );
        for (slot, step) in [Step::Receive(78_001), Step::Change]
            .into_iter()
            .enumerate()
        {
            reg.prepare(1 + slot as u64, step, &body)?;
            reg.publish(|| {})?;
            reg.confirm()?;
            let (mut fresh, frame) = reg.read()?;
            let authority = Authority::open(Some(&mut fresh))?;
            let recipient = inputs[slot].note.recipient();
            let scope = [KeyScope::External, KeyScope::Internal][slot];
            let index = authority
                .issued_index(authority.confirmed()?, &frame, scope, &recipient)?
                .context("index")?;
            ensure!(
                db.execute(
                    "UPDATE notes SET idx=? WHERE slot=? AND receiver=? AND idx IS NULL",
                    params![
                        index.as_bytes().as_slice(),
                        slot,
                        recipient.to_bytes().as_slice()
                    ]
                )? == 1
            );
        }
        branch(&mut db, 2, Some(spent))?;
        return Ok(());
    }
    let abandoned = branch(&mut reference, 2, Some(spent))?;
    if action == "rewind" {
        ensure!(load(&db, &abandoned, &views).is_err());
        let balance:i64=db.query_row("SELECT sum(amount) FROM notes JOIN paths USING(slot) WHERE height=101 AND spent=0 AND slot=1",[],|r|r.get(0))?;
        ensure!(balance == 1_000_000);
        ensure!(db.query_row(
            "SELECT spent FROM paths WHERE height=101 AND slot=0",
            [],
            |r| r.get::<_, bool>(0)
        )?);
        branch(&mut db, 3, None)?;
        return Ok(());
    }
    ensure!(action == "extract");
    let replacement = branch(&mut reference, 3, None)?;
    let authority = Authority::open(Some(&mut history))?;
    let state = authority.confirmed()?;
    ensure!(state.generation == 3 && state.quantum_since == Some(1));
    let dir = env::var_os("HOST_DK_PUBLIC_PARAMS").map(std::path::PathBuf::from);
    verify_restored(
        network,
        dir.as_deref(),
        &db,
        &mut history,
        &body,
        views,
        Forks {
            foreign: [foreign(1), foreign(3)],
            replacement,
            abandoned,
        },
    )
}

fn exercise_processes(prove: bool) -> Result<()> {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let dir = tempfile::tempdir()?;
        let nonce = rand::random::<u64>().to_string();
        fs::write(dir.path().join("fixture-owner"), &nonce)?;
        for stage in [
            "enroll",
            "interrupt",
            "repair",
            "confirm",
            "scan",
            "spend",
            "rewind",
            "extract",
            "rollback",
        ] {
            let mut command = Command::new(env::current_exe()?);
            command
                .args([
                    "--exact",
                    "sapling_signing_measurement::recovery::restart::interrupted_promotion_and_reorg_across_processes",
                    "--nocapture",
                ])
                .current_dir(dir.path())
                .env("HOST_DK_OWNER",&nonce).env("HOST_DK_STAGE", stage)
                .env("HOST_DK_NETWORK", (network as u8).to_string())
                .env_remove("HOST_DK_PUBLIC_PARAMS");
            if prove && stage == "extract" {
                command.env(
                    "HOST_DK_PUBLIC_PARAMS",
                    fs::canonicalize(
                        env::var_os("VAULT_NU8_SAPLING_PARAMS").context("public params")?,
                    )?,
                );
            }
            let output = command.output()?;
            if stage == "interrupt" {
                ensure!(output.status.code() == Some(73));
            } else {
                ensure!(
                    output.status.success()
                        && String::from_utf8_lossy(&output.stdout).contains("1 passed"),
                    "worker failed at {stage}: {}",
                    String::from_utf8_lossy(&output.stderr)
                );
            }
        }
    }
    Ok(())
}

#[test]
fn interrupted_promotion_and_reorg_across_processes() -> Result<()> {
    let Ok(stage) = env::var("HOST_DK_STAGE") else {
        return exercise_processes(false);
    };
    ensure!(fs::read_to_string("fixture-owner")? == env::var("HOST_DK_OWNER")?);
    let network =
        NetworkId::try_from(env::var("HOST_DK_NETWORK")?.parse::<u8>()?).map_err(debug_error)?;
    run(Path::new("."), network, &stage)
}

#[test]
#[ignore = "requires existing public Sapling proving parameters"]
fn extract_after_process_restart() -> Result<()> {
    exercise_processes(true)
}
