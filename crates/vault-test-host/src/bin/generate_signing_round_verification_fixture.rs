use std::path::Path;

use anyhow::{Result, ensure};
use vault_test_host::signing_round_verification_fixture::{
    FIXTURE_RELATIVE_DESTINATION, InjectedFailure, generate_to_absent_destination,
};

fn main() -> Result<()> {
    ensure!(
        std::env::args_os().len() == 1,
        "this generator accepts no arguments"
    );
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    generate_to_absent_destination(
        &root.join(FIXTURE_RELATIVE_DESTINATION),
        InjectedFailure::None,
    )
}
