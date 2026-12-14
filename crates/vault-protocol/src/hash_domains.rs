//! Vault-owned SHA-256 domains, including their single preimage separator NUL.
//!
//! These are independent of transaction consensus, ZIP derivation and QR schemas.

pub const ACCOUNT: &[u8] = b"vizor-vault/account/v1\0";
pub const REQUEST: &[u8] = b"vizor-vault/request/v1\0";
pub const ROUND_REQUEST: &[u8] = b"vizor-vault/unified-spend-round/request/v1\0";
pub const PQ_REQUEST: &[u8] = b"vizor-vault/pq-transparent-request/v1\0";
pub const PQ_REVIEW: &[u8] = b"vizor-vault/pq-transparent-review/v1\0";
pub const SPEND_REVIEW: &[u8] = b"vizor-vault/spend-review/v1\0";
pub const SIGNING_ROUND_REVIEW: &[u8] = b"vizor-vault/native-signing-round-review/v1\0";
pub const VOTING_ROUND_REVIEW: &[u8] = b"vizor-vault/native-voting-round-review/v1\0";
pub const SPEND_PREFIX: &[u8] = b"vizor-vault/unified-spend-prefix/v1\0";
pub const LOGICAL_MANIFEST: &[u8] = b"vizor-vault/logical-spend-manifest/v1\0";
pub const VOTING_PREFIX: &[u8] = b"vizor-vault/voting-delegation-prefix/v1\0";
pub const VOTING_REVIEW: &[u8] = b"vizor-vault/voting-delegation-review/v1\0";
pub const TEX_ACCOUNT: &[u8] = b"vizor-vault/tex-account/v1\0";

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn account_and_request_hashes_keep_their_preimages_and_one_separator() {
        // Public byte-level vectors: account CBOR is 83 01 00 6b followed by
        // "public-ufvk"; request CBOR is 84 5820 [11;32] 01 5820 account 41 42.
        // Expected SHA-256 values were calculated independently of this crate.
        let account =
            crate::compute_account_commitment(crate::NetworkId::Mainnet, 0, "public-ufvk").unwrap();
        assert_eq!(
            *account.as_bytes(),
            [
                0x90, 0x15, 0x51, 0xc7, 0xa1, 0x6d, 0xf0, 0xec, 0xcf, 0xe9, 0x7c, 0x7b, 0xcb, 0xd8,
                0x72, 0x8c, 0xb4, 0x75, 0x8c, 0xe2, 0xf6, 0x6d, 0x62, 0x96, 0xe4, 0xa9, 0x49, 0xdc,
                0xa8, 0x93, 0xf4, 0xb2
            ]
        );
        let request = crate::compute_request_digest(
            crate::RequestId::new([0x11; 32]),
            crate::NetworkId::Mainnet,
            account,
            &[0x42],
        )
        .unwrap();
        assert_eq!(
            *request.as_bytes(),
            [
                0x54, 0xde, 0x78, 0xe7, 0xcd, 0x14, 0x87, 0x89, 0x78, 0xe6, 0x76, 0x8a, 0xe2, 0x1f,
                0x37, 0x99, 0x3a, 0xe7, 0x7a, 0x21, 0xa2, 0x27, 0x91, 0x94, 0xc0, 0x25, 0xde, 0xff,
                0x8d, 0xc3, 0xdc, 0x32
            ]
        );
    }

    #[test]
    fn all_vault_hash_domains_use_the_current_namespace_and_one_separator() {
        for (domain, purpose) in [
            (ACCOUNT, "account"),
            (REQUEST, "request"),
            (ROUND_REQUEST, "unified-spend-round/request"),
            (PQ_REQUEST, "pq-transparent-request"),
            (PQ_REVIEW, "pq-transparent-review"),
            (SPEND_REVIEW, "spend-review"),
            (SIGNING_ROUND_REVIEW, "native-signing-round-review"),
            (VOTING_ROUND_REVIEW, "native-voting-round-review"),
            (SPEND_PREFIX, "unified-spend-prefix"),
            (LOGICAL_MANIFEST, "logical-spend-manifest"),
            (VOTING_PREFIX, "voting-delegation-prefix"),
            (VOTING_REVIEW, "voting-delegation-review"),
            (TEX_ACCOUNT, "tex-account"),
        ] {
            assert_eq!(
                domain,
                format!("vizor-vault/{purpose}/v1\0").as_bytes(),
                "{purpose}"
            );
            assert_eq!(domain.iter().filter(|byte| **byte == 0).count(), 1);
        }
    }
}
