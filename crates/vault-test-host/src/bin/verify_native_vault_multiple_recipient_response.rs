use std::{env, path::PathBuf};

use anyhow::{Context, Result, ensure};

fn main() -> Result<()> {
    let mut arguments = env::args_os().skip(1);
    let fixture = PathBuf::from(arguments.next().context(
        "usage: verify_native_vault_multiple_recipient_response <fixture-directory> <response.cbor>",
    )?);
    let response = PathBuf::from(arguments.next().context(
        "usage: verify_native_vault_multiple_recipient_response <fixture-directory> <response.cbor>",
    )?);
    ensure!(
        arguments.next().is_none(),
        "usage: verify_native_vault_multiple_recipient_response <fixture-directory> <response.cbor>"
    );
    vault_test_host::native_vault_multiple_recipient_fixture::verify_captured_response(
        &fixture, &response,
    )
}
