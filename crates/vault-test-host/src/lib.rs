//! Online-only synthetic fixture, proving, and finalization host.
//!
//! This crate deliberately contains proving and extraction dependencies. It is
//! not linked into the signer core or either future mobile application.

use std::{fs::File, io::Read, path::Path};

use anyhow::{Result, ensure};

const MAX_CAPTURED_RESPONSE_BYTES: usize = 1_536;

pub fn read_captured_response(path: &Path) -> Result<Vec<u8>> {
    read_captured_response_from(File::open(path)?)
}

fn read_captured_response_from(reader: impl Read) -> Result<Vec<u8>> {
    let mut bytes = Vec::with_capacity(MAX_CAPTURED_RESPONSE_BYTES + 1);
    reader
        .take(MAX_CAPTURED_RESPONSE_BYTES as u64 + 1)
        .read_to_end(&mut bytes)?;
    ensure!(
        bytes.len() <= MAX_CAPTURED_RESPONSE_BYTES,
        "response exceeds mobile display bound"
    );
    Ok(bytes)
}

#[cfg(test)]
mod tests {
    use std::io::Cursor;

    use super::{MAX_CAPTURED_RESPONSE_BYTES, read_captured_response_from};

    #[test]
    fn captured_response_reader_stops_after_cap_plus_one() {
        let expected = vec![0x5a; MAX_CAPTURED_RESPONSE_BYTES];
        let mut exact = Cursor::new(expected.clone());
        assert_eq!(read_captured_response_from(&mut exact).unwrap(), expected);
        assert_eq!(exact.position(), MAX_CAPTURED_RESPONSE_BYTES as u64);

        let mut oversized = Cursor::new(vec![0xa5; MAX_CAPTURED_RESPONSE_BYTES + 512]);
        let error = read_captured_response_from(&mut oversized).unwrap_err();
        assert_eq!(error.to_string(), "response exceeds mobile display bound");
        assert_eq!(
            oversized.position(),
            (MAX_CAPTURED_RESPONSE_BYTES + 1) as u64
        );
    }
}

#[path = "../../test-support/current_account.rs"]
mod current_account;
#[path = "../../test-support/domain_capture.rs"]
mod domain_capture;

#[cfg(test)]
mod anchor_completion;
pub mod binary_qr;
pub mod byte_boundary_fixture;
pub mod dynamic_voting_response;
pub mod finalization;
pub mod fixture;
pub mod governance_app_fixture;
pub mod intake_budget_fixture;
pub mod native_immediate_corpus;
pub mod native_producer_corpus;
pub mod native_producer_finalization;
pub mod native_producer_spend_fixture;
pub mod nu8_export;
pub mod payment_fixture;
pub mod pq_wallet;
pub mod sapling_pairing;
pub mod sapling_recovery;
pub mod sapling_rejection_fixture;
pub mod sapling_signing_measurement;
pub mod sapling_tex_fixture;
pub mod shared_spend_fixture;
pub mod signed_fixture;
pub mod signing_round_verification_fixture;
pub mod tracked_tree;
pub mod transport_boundary_fixture;
pub mod ufvk_round_measurement;

pub mod qr_fixture;
pub mod receive_fixture;
pub mod round_tex_fixture;
pub mod spend_review;
pub mod vault_fixture;

pub mod round_fixture;

#[path = "../../vault-protocol/tests/support/retained_response_facts.rs"]
pub(crate) mod retained_response_facts;
