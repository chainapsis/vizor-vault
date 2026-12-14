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
