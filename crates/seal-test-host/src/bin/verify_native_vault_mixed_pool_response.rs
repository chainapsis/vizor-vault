use std::{env, path::PathBuf};

use anyhow::{Context, Result, ensure};

fn main() -> Result<()> {
    let mut arguments = env::args_os().skip(1);
    let usage =
        "usage: verify_native_vault_mixed_pool_response <fixture-directory> <response.cbor>";
    let fixture = PathBuf::from(arguments.next().context(usage)?);
    let response = PathBuf::from(arguments.next().context(usage)?);
    ensure!(arguments.next().is_none(), usage);
    seal_test_host::native_vault_mixed_pool_fixture::verify_captured_response(&fixture, &response)
}
