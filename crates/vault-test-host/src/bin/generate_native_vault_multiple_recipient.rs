use std::{env, path::PathBuf};

use anyhow::{Context, Result, ensure};

fn main() -> Result<()> {
    let mut arguments = env::args_os().skip(1);
    let destination = PathBuf::from(
        arguments
            .next()
            .context("usage: generate_native_vault_multiple_recipient <fresh-destination>")?,
    );
    ensure!(
        arguments.next().is_none(),
        "usage: generate_native_vault_multiple_recipient <fresh-destination>"
    );
    vault_test_host::native_vault_multiple_recipient_fixture::write_public_native_vault_fixture(
        &destination,
    )?;
    println!(
        "Public native-vault multiple-recipient fixture written to {}",
        destination.display()
    );
    Ok(())
}
