use std::path::PathBuf;

use anyhow::{Context, Result};
use vault_test_host::independent_batch_fixture::write_public_vectors;

fn main() -> Result<()> {
    let destination = std::env::args_os()
        .nth(1)
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("fixtures/independent-batch"));
    write_public_vectors(&destination)
        .with_context(|| format!("write vectors to {}", destination.display()))
}
