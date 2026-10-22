use std::{env, path::PathBuf};

use anyhow::{Context, Result, ensure};

fn main() -> Result<()> {
    let mut arguments = env::args_os().skip(1);
    let destination = PathBuf::from(
        arguments
            .next()
            .context("usage: generate_multiple_recipient <destination>")?,
    );
    ensure!(
        arguments.next().is_none(),
        "usage: generate_multiple_recipient <destination>"
    );
    vault_test_host::multiple_recipient_fixture::write_public_vectors(&destination)?;
    println!(
        "Synthetic multiple-recipient host vector written to {}",
        destination.display()
    );
    Ok(())
}
