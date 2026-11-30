use std::{env, path::PathBuf};

use anyhow::{Context, Result, ensure};

fn main() -> Result<()> {
    let mut arguments = env::args_os().skip(1);
    let destination = PathBuf::from(
        arguments
            .next()
            .context("usage: generate_native_vault_independent_batch <fresh-destination>")?,
    );
    ensure!(
        arguments.next().is_none(),
        "usage: generate_native_vault_independent_batch <fresh-destination>"
    );
    vault_test_host::native_vault_independent_batch_fixture::write_public_native_vault_batch_fixture(&destination)?;
    println!(
        "Public native-vault independent-batch fixture written to {}",
        destination.display()
    );
    Ok(())
}
