use std::path::Path;

use anyhow::{Result, ensure};
use vizor_vault_test_host::signing_round_verification_fixture::{
    FIXTURE_RELATIVE_DESTINATION, InjectedFailure, generate_to_absent_destination,
};

fn main() -> Result<()> {
    let mut args = std::env::args_os().skip(1);
    let destination = args
        .next()
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|| {
            Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../..")
                .join(FIXTURE_RELATIVE_DESTINATION)
        });
    ensure!(
        args.next().is_none(),
        "at most one fresh destination argument"
    );
    generate_to_absent_destination(&destination, InjectedFailure::None)
}
