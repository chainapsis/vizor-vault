//! Public account identity used by every protocol-v1 signing path.

use minicbor::Encoder;
use sha2::{Digest, Sha256};
use transparent::keys::AccountPubKey;
use vault_protocol::{AccountCommitment, AccountExport, NetworkId};

use crate::{
    ACCOUNT_INDEX, AccountContext, Error,
    spend_v2::{
        SpendError, SpendPolicyV2, SpendScopeV2, ValidatedSpendV2,
        validate_spend_with_transparent_context,
    },
    transparent_inputs::TransparentAccountContext,
};

const TEX_CONTEXT_DOMAIN: &[u8] = b"zcash-offline-signer/tex-account/v1";

/// Computes the retained semantic TEX account hash from authoritative account
/// fields. This value is not a wire message or an admission credential.
pub fn compute_tex_context_commitment(
    network: NetworkId,
    account_index: u32,
    account_commitment: AccountCommitment,
    transparent_account_pubkey: &[u8; 65],
) -> Result<[u8; 32], Error> {
    if account_index != ACCOUNT_INDEX {
        return Err(Error::InvalidAccountContext(
            "TEX context is not for account zero".to_owned(),
        ));
    }
    let key = AccountPubKey::deserialize(transparent_account_pubkey)
        .map_err(|_| Error::InvalidAccountContext("invalid transparent account key".to_owned()))?;
    if key.serialize().as_slice() != transparent_account_pubkey {
        return Err(Error::InvalidAccountContext(
            "non-canonical transparent account key".to_owned(),
        ));
    }
    let mut encoder = Encoder::new(Vec::new());
    encoder
        .array(4)
        .map_err(|_| Error::Internal("TEX context encoding".to_owned()))?
        .u8(network as u8)
        .map_err(|_| Error::Internal("TEX context encoding".to_owned()))?
        .u32(account_index)
        .map_err(|_| Error::Internal("TEX context encoding".to_owned()))?
        .bytes(account_commitment.as_bytes())
        .map_err(|_| Error::Internal("TEX context encoding".to_owned()))?
        .bytes(transparent_account_pubkey)
        .map_err(|_| Error::Internal("TEX context encoding".to_owned()))?;
    let mut hash = Sha256::new();
    hash.update(TEX_CONTEXT_DOMAIN);
    hash.update([0]);
    hash.update(encoder.into_writer());
    Ok(hash.finalize().into())
}

/// Semantic, non-secret account state shared by signing-round validators.
///
/// The transparent context is derived from the canonical UFVK. Optional
/// account-export metadata is retained for display only and is never signing
/// authority.
#[derive(Clone)]
pub struct SigningAccountContext {
    account_export: AccountExport,
    account: AccountContext,
    transparent: TransparentAccountContext,
}

impl SigningAccountContext {
    pub fn from_account_export(export: &AccountExport) -> Result<Self, Error> {
        let account = AccountContext::from_account_export(export)?;
        let transparent_account_pubkey = account.transparent_account_pubkey();
        let transparent = TransparentAccountContext::new(
            &account,
            export.account_index,
            *export.seed_fingerprint.as_bytes(),
            transparent_account_pubkey,
        )
        .map_err(|error| Error::InvalidAccountContext(error.to_string()))?;
        Ok(Self {
            account_export: export.clone(),
            account,
            transparent,
        })
    }

    pub fn account_context(&self) -> &AccountContext {
        &self.account
    }

    pub fn transparent_context(&self) -> &TransparentAccountContext {
        &self.transparent
    }

    pub fn account_export(&self) -> &AccountExport {
        &self.account_export
    }

    /// Validates one immutable payment member with the complete canonical
    /// account viewing context. This grants no approval or signing authority.
    pub fn validate_member(
        &self,
        policy: SpendPolicyV2,
        request: &vault_protocol::SigningRequest,
        scope: SpendScopeV2,
    ) -> Result<ValidatedSpendV2, SpendError> {
        validate_spend_with_transparent_context(
            policy,
            request,
            &self.account,
            &self.transparent,
            scope,
        )
    }
}
