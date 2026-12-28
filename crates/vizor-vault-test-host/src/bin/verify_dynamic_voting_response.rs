//! Checks captured voting signatures against the exact ordered producer PCZTs.

use std::{env, fs::File, io::Read, path::Path, process::ExitCode};

use anyhow::{Context, Result, ensure};
use vizor_vault_test_host::dynamic_voting_response::verify_dynamic_voting_response;

const USAGE: &str = "usage: verify_dynamic_voting_response <pairing.pb> <request.pb> <response.pb> <original-0.pczt> [<original-1.pczt>]";

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("{error:#}");
            ExitCode::FAILURE
        }
    }
}

fn read_bounded(path: &Path, limit: usize) -> Result<Vec<u8>> {
    let mut data = Vec::new();
    File::open(path)
        .with_context(|| format!("open {}", path.display()))?
        .take(limit as u64 + 1)
        .read_to_end(&mut data)?;
    ensure!(data.len() <= limit, "capture file exceeds its byte bound");
    Ok(data)
}

fn run() -> Result<()> {
    let args = env::args_os().skip(1).collect::<Vec<_>>();
    ensure!((4..=5).contains(&args.len()), USAGE);
    let pairing = read_bounded(Path::new(&args[0]), 2048)?;
    let request = read_bounded(Path::new(&args[1]), 64 * 1024)?;
    let response = read_bounded(Path::new(&args[2]), 64 * 1024)?;
    let originals = args[3..]
        .iter()
        .map(|path| read_bounded(Path::new(path), vizor_vault_protocol::MAX_PCZT_BYTES))
        .collect::<Result<Vec<_>>>()?;
    let original_refs = originals.iter().map(Vec::as_slice).collect::<Vec<_>>();
    let receipt = verify_dynamic_voting_response(&pairing, &request, &response, &original_refs)?;
    println!("{}", serde_json::to_string(&receipt)?);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn capture_file_reader_rejects_one_byte_over_the_bound() {
        let directory = tempfile::tempdir().unwrap();
        let file = directory.path().join("public-bytes");
        std::fs::write(&file, [1, 2, 3, 4]).unwrap();
        assert_eq!(read_bounded(&file, 4).unwrap(), [1, 2, 3, 4]);
        assert!(read_bounded(&file, 3).is_err());
    }
}
