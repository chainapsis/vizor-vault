use std::{env, path::PathBuf};

use anyhow::{Context, Result, ensure};

fn main() -> Result<()> {
    let mut arguments = env::args_os().skip(1);
    let destination = PathBuf::from(
        arguments
            .next()
            .context("usage: generate_native_vault_mixed_pool <fresh-destination>")?,
    );
    ensure!(
        arguments.next().is_none(),
        "usage: generate_native_vault_mixed_pool <fresh-destination>"
    );
    haze_test_host::native_vault_mixed_pool_fixture::write_public_native_vault_fixture(&destination)
}
