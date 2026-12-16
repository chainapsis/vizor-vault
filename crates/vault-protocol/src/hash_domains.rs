//! Vault-owned SHA-256 domains, including their single preimage separator NUL.
//!
//! These are independent of transaction consensus, ZIP derivation and QR schemas.

/// Local custody record integrity only. Never a pairing or transaction ID.
pub const CUSTODY: &[u8] = b"vizor-vault/account/v1\0";
pub const ACCOUNT: &[u8] = b"vizor-vault/scope-account/v1\0";
pub const REQUEST: &[u8] = b"vizor-vault/request/v1\0";
pub const INDEPENDENT_REQUEST: &[u8] = b"vizor-vault/independent-request/v1\0";
pub const PQ_REQUEST: &[u8] = b"vizor-vault/pq-transparent-request/v1\0";
pub const PQ_REVIEW: &[u8] = b"vizor-vault/pq-transparent-review/v1\0";
pub const SPEND_REVIEW: &[u8] = b"vizor-vault/spend-review/v1\0";
pub const INDEPENDENT_REVIEW: &[u8] = b"vizor-vault/independent-review/v1\0";
pub const VOTING_REVIEW: &[u8] = b"vizor-vault/voting-delegation-review/v1\0";
pub const TEX_ACCOUNT: &[u8] = b"vizor-vault/tex-account/v1\0";

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn account_and_request_hashes_keep_their_preimages_and_one_separator() {
        // Public byte-level vectors: account CBOR is the map of keys 2,3,5.
        // The request CBOR is 84 5820 [11;32] 01 5820 account 41 42.
        // Expected SHA-256 values were calculated independently of this crate.
        let account = crate::compute_account_commitment(
            crate::NetworkId::Mainnet,
            0,
            include_str!("../tests/support/scoped/mainnet.txt").trim(),
        )
        .unwrap();
        assert_eq!(
            *account.as_bytes(),
            [
                90, 39, 208, 79, 241, 54, 225, 156, 111, 187, 156, 137, 142, 255, 248, 53, 65, 197,
                29, 12, 8, 161, 22, 73, 83, 122, 113, 95, 252, 32, 192, 21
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
                4, 236, 59, 63, 160, 6, 51, 169, 50, 150, 98, 155, 170, 155, 253, 153, 64, 0, 162,
                179, 130, 82, 131, 236, 220, 226, 246, 109, 252, 162, 200, 30
            ]
        );
    }

    #[test]
    fn all_vault_hash_domains_use_the_current_namespace_and_one_separator() {
        for (domain, purpose) in [
            (CUSTODY, "account"),
            (ACCOUNT, "scope-account"),
            (REQUEST, "request"),
            (INDEPENDENT_REQUEST, "independent-request"),
            (PQ_REQUEST, "pq-transparent-request"),
            (PQ_REVIEW, "pq-transparent-review"),
            (SPEND_REVIEW, "spend-review"),
            (INDEPENDENT_REVIEW, "independent-review"),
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
