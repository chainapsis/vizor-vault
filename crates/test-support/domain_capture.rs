//! Immutable synthetic captures indexed by SHA-256 of the complete source.
//! Account rows contain the current encoded account. Request rows contain
//! the current account ID followed by each ordered child digest.
use sha2::{Digest, Sha256};

pub fn fields(source: &[u8]) -> Vec<Vec<u8>> {
    let key = format!("{:x}", Sha256::digest(source));
    let mut matches = include_str!("../../fixtures/hash-domains-v1/retained-bindings.tsv")
        .lines()
        .filter_map(|line| line.split_once('\t'))
        .filter(|(digest, _)| *digest == key);
    let (_, row) = matches.next().expect("missing pinned synthetic source");
    assert!(matches.next().is_none(), "duplicate synthetic source");
    row.split('\t')
        .map(|field| {
            assert_eq!(field.len() % 2, 0);
            (0..field.len())
                .step_by(2)
                .map(|i| u8::from_str_radix(&field[i..i + 2], 16).unwrap())
                .collect()
        })
        .collect()
}
