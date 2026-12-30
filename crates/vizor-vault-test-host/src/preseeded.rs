//! Public entropy-zero BIP-39 vector, isolated signing UI targets only.
use anyhow::{Result, anyhow, ensure};
use sha2::{Digest, Sha256};
use std::{collections::BTreeMap, fs, path::Path};
use vizor_vault_protocol::NetworkId;
use vizor_vault_store::{
    multi_wallet::{
        AttemptBudget, AttemptKind, Clock, Passcode, RootRecord, SetupOrigin, VaultDocument,
        WalletPlaintext,
    },
    native_vault::VaultDraft,
};

pub fn write_fixture(directory: &Path) -> Result<()> {
    fs::create_dir_all(directory)?;
    let mut words = [0u16; 24];
    words[23] = 102;
    let material = VaultDraft::restore_for_network(&words, NetworkId::Mainnet)
        .and_then(|draft| draft.complete_restore())
        .map_err(|_| anyhow!("public vector restoration failed"))?;
    let mut wallet = WalletPlaintext::from_material(material, "Calm Falcon", 1)?;
    wallet.set_setup(SetupOrigin::Restored, Some("2026-12"))?;
    let credential = Passcode::from_digits(b"123456")?;
    let root = RootRecord::generate()?;
    let clock = Clock {
        boot: [1; 16],
        milliseconds: 1,
    };
    let mut budget = AttemptBudget::fresh(root.store_id(), clock);
    let mut document = VaultDocument::empty(&root)?;
    let checkpoint = directory.join("attempts.bin");
    let reservation = budget.begin(AttemptKind::Duplicate, clock, &root)?;
    fs::write(&checkpoint, reservation.checkpoint())?;
    let mut permit = budget.acknowledge_reserved(reservation, &fs::read(&checkpoint)?)?;
    document.add(&credential, wallet, &mut permit)?;
    budget.complete(permit, clock)?;
    ensure!(budget.failures() == 1, "unexpected duplicate-probe charge");
    let pending = document.prepare_write(&root)?;
    let path = directory.join("wallets.bin");
    fs::write(&path, pending.bytes())?;
    pending.acknowledge(&fs::read(path)?)?;
    fs::write(checkpoint, budget.seal(&root)?)?;
    fs::write(
        directory.join("root64.bin"),
        root.protected_record()?.as_slice(),
    )?;
    let mut hashes = BTreeMap::new();
    for name in ["wallets.bin", "attempts.bin", "root64.bin"] {
        hashes.insert(
            name,
            hex::encode(Sha256::digest(fs::read(directory.join(name))?)),
        );
    }
    fs::write(
        directory.join("manifest.json"),
        serde_json::to_vec(&hashes)?,
    )?;
    Ok(())
}
