//! Bonsai Lite account export and independent HWKS review/authorization.
//!
//! Mainnet stays blocked pending independent Hinoki audit. In Common b0631d3
//! device.rs:204-224 wipes preimage bits, but prover advice containing sk and
//! working memory still need verified erasure on completion, cancellation and
//! failure. Upstream SpendingKey is Copy, so transient copies need review too.
mod facts;
mod policy;
mod review_hash;
mod upstream;

pub use facts::{ExternalOutput, KeySwitchError, KeySwitchMode, Network, PaymentSummary, Summary};
pub use policy::key_switch::{ApprovedKeySwitch, KeySwitchReview};
pub use policy::pq_shielded::{ApprovedPqShieldedPayment, PaymentReview};
pub use review_hash::ReviewedRequest;
pub use upstream::{Account, MAX_REQUEST_BYTES, PaymentSignature, Proof};

use bonsai_lite::{KeyMode, SigningKey};
use orchard::{
    hardware_wallet::{DeviceSecrets, bonsai_viewing_key},
    keys::{FullViewingKey, SpendingKey},
};
use secp256k1::{Message, ecdsa};
use transparent::keys::{
    AccountPrivKey, AccountPubKey, NonHardenedChildIndex, TransparentKeyScope,
};
use vizor_vault_protocol::{AccountExport, pq_keys::ShieldedPqKeys};
use zcash_keys::keys::UnifiedFullViewingKey;
use zeroize::Zeroizing;
use zip32::fingerprint::SeedFingerprint;

use crate::{AccountContext, Error, network_params};

fn signer(secrets: &mut DeviceSecrets) -> SigningKey {
    SigningKey::from_seed(
        KeyMode::Regular,
        &mut secrets.bonsai_secret,
        secrets.bonsai_public_seed,
    )
}

/// Only the worker holding the Orchard spending key constructs this value.
/// The spending key and the Bonsai signing key never leave that worker.
pub struct PreparedShieldedKeys {
    orchard: Zeroizing<[u8; 96]>,
    keys: Box<ShieldedPqKeys>,
}

impl PreparedShieldedKeys {
    pub fn derive(sk: &SpendingKey) -> Self {
        let mut secrets = DeviceSecrets::derive(sk);
        let public_key = signer(&mut secrets).public_key();
        Self {
            orchard: Zeroizing::new(FullViewingKey::from(sk).to_bytes()),
            keys: Box::new(ShieldedPqKeys {
                public_key,
                trapdoor_secret: Zeroizing::new(secrets.trapdoor_secret.to_bytes()),
                binding_signature: [0; 64],
            }),
        }
    }

    pub fn orchard_fvk(&self) -> &[u8; 96] {
        &self.orchard
    }

    /// Bind only freshly derived material to the local export and its child 0/0.
    pub fn bind(
        mut self,
        seed: &[u8],
        transparent: &AccountPrivKey,
        export: &mut AccountExport,
    ) -> Result<(), Error> {
        let commitment = vizor_vault_protocol::compute_account_commitment(
            export.network,
            export.account_index,
            &export.canonical_ufvk,
        )
        .map_err(|_| Error::InvalidQuantumSafeKey)?;
        let ufvk =
            UnifiedFullViewingKey::decode(&network_params(export.network), &export.canonical_ufvk)
                .map_err(|_| Error::InvalidQuantumSafeKey)?;
        let public = transparent.to_account_pubkey();
        if SeedFingerprint::from_seed(seed).map(|fp| fp.to_bytes())
            != Some(*export.seed_fingerprint.as_bytes())
            || ufvk.orchard().map(FullViewingKey::to_bytes) != Some(*self.orchard)
            || ufvk.p2pkh().map(AccountPubKey::serialize) != Some(public.serialize())
            || export.checked_index().is_err()
            || commitment != export.account_commitment
        {
            return Err(Error::InvalidQuantumSafeKey);
        }
        let message = binding_message(&self.keys, export);
        let mut secret = transparent
            .derive_external_secret_key(NonHardenedChildIndex::ZERO)
            .map_err(|_| Error::InvalidQuantumSafeKey)?;
        let signature = ecdsa::sign(message, &secret);
        secret.non_secure_erase();
        self.keys.binding_signature = signature.serialize_compact();
        verify(&self.keys, message, &public)?;
        export.shielded_pq_keys = Some(self.keys);
        Ok(())
    }
}

fn binding_message(keys: &ShieldedPqKeys, export: &AccountExport) -> Message {
    Message::from_digest(keys.binding_digest(&export.account_commitment, &export.seed_fingerprint))
}

fn verify(keys: &ShieldedPqKeys, message: Message, public: &AccountPubKey) -> Result<(), Error> {
    let child = public
        .derive_address_pubkey(TransparentKeyScope::EXTERNAL, NonHardenedChildIndex::ZERO)
        .map_err(|_| Error::InvalidQuantumSafeKey)?;
    let signature = ecdsa::Signature::from_compact(&keys.binding_signature)
        .map_err(|_| Error::InvalidQuantumSafeKey)?;
    // libsecp256k1 rejects high-S encodings during verification.
    ecdsa::verify(&signature, message, &child).map_err(|_| Error::InvalidQuantumSafeKey)
}

/// The account has already checked its canonical UFVK and commitment.
pub(crate) fn switched_fvk(
    account: &AccountContext,
    export: &AccountExport,
    keys: &ShieldedPqKeys,
) -> Result<FullViewingKey, Error> {
    let public = AccountPubKey::deserialize(&account.transparent_account_pubkey())
        .map_err(|_| Error::InvalidQuantumSafeKey)?;
    verify(keys, binding_message(keys, export), &public)?;
    bonsai_viewing_key(&account.orchard_fvk, &keys.public_key).ok_or(Error::InvalidQuantumSafeKey)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        NetworkId,
        address_check::{AddressVerdict, verify_address},
        orchard_only_address,
    };
    use orchard::keys::Scope;
    use sha2::{Digest, Sha256};
    use zcash_protocol::consensus::NetworkConstants;

    pub(super) fn fixture(network: NetworkId, label: &str, seed: &[u8]) -> AccountExport {
        let mut export = crate::public_test_contexts::export(network, label);
        let params = network_params(network);
        let sk =
            SpendingKey::from_zip32_seed(seed, params.coin_type(), zip32::AccountId::ZERO).unwrap();
        let transparent = AccountPrivKey::from_seed(&params, seed, zip32::AccountId::ZERO).unwrap();
        PreparedShieldedKeys::derive(&sk)
            .bind(seed, &transparent, &mut export)
            .unwrap();
        let keys = export.shielded_pq_keys.as_ref().unwrap();
        assert_eq!(keys.public_key.len() + keys.trapdoor_secret.len(), 68);
        assert!(
            keys.trapdoor_secret[..]
                == orchard::hardware_wallet::TrapdoorSecret::from_spending_key(&sk).to_bytes()
        );
        export
    }

    #[test]
    fn account_export_matches_hwks_and_rejects_wrong_seed() {
        let seed = &[0x51; 64];
        let mut export = fixture(NetworkId::Testnet, "address", seed);
        let hwks = Account::derive(Network::Testnet, 0, seed).unwrap();
        assert_eq!(
            &export.shielded_pq_keys.as_ref().unwrap().public_key,
            hwks.public_key()
        );
        let params = network_params(NetworkId::Testnet);
        let sk =
            SpendingKey::from_zip32_seed(seed, params.coin_type(), zip32::AccountId::ZERO).unwrap();
        let transparent = AccountPrivKey::from_seed(&params, seed, zip32::AccountId::ZERO).unwrap();
        assert!(
            PreparedShieldedKeys::derive(&sk)
                .bind(&[19; 64], &transparent, &mut export)
                .is_err()
        );
    }

    #[test]
    fn switched_addresses_check_both_scopes_and_reject_other_keys() {
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let export = fixture(network, "address", &[0x51; 64]);
            let account = AccountContext::from_account_export(&export).unwrap();
            let other = fixture(network, "foreign-address", &[0x72; 64]);
            let foreign = AccountContext::from_account_export(&other).unwrap();
            let switched = bonsai_viewing_key(
                &account.orchard_fvk,
                &export.shielded_pq_keys.as_ref().unwrap().public_key,
            )
            .unwrap();
            let wrong = bonsai_viewing_key(
                &account.orchard_fvk,
                &other.shielded_pq_keys.as_ref().unwrap().public_key,
            )
            .unwrap();
            for (scope, verdict) in [
                (Scope::External, AddressVerdict::OwnedReceive),
                (Scope::Internal, AddressVerdict::OwnedChange),
            ] {
                for index in [0u32, 9] {
                    let check = |key: &FullViewingKey| {
                        let addr = orchard_only_address(network, &key.address_at(index, scope));
                        verify_address(&account, &addr, |_| true).unwrap().verdict()
                    };
                    assert_eq!(check(&account.orchard_fvk), verdict);
                    assert_eq!(check(&switched), verdict);
                    assert_eq!(check(&wrong), AddressVerdict::Foreign);
                    assert_eq!(
                        check(foreign.switched_fvk.as_ref().unwrap()),
                        AddressVerdict::Foreign
                    );
                }
            }
        }
    }

    #[test]
    fn shielded_binding_rejects_substitutions_wrong_domain_and_high_s() {
        let export = fixture(NetworkId::Testnet, "address", &[0x51; 64]);
        let account = AccountContext::from_account_export(&export).unwrap();
        let public = AccountPubKey::deserialize(&account.transparent_account_pubkey()).unwrap();
        let keys = export.shielded_pq_keys.as_ref().unwrap();
        // Independent v1 transcript, including its single separator and profile.
        let digest = |domain: &[u8]| {
            Message::from_digest(
                Sha256::new()
                    .chain_update(domain)
                    .chain_update(export.account_commitment.as_bytes())
                    .chain_update(export.seed_fingerprint.as_bytes())
                    .chain_update([1, 0])
                    .chain_update(keys.public_key)
                    .chain_update(&keys.trapdoor_secret[..])
                    .finalize()
                    .into(),
            )
        };
        verify(
            keys,
            digest(concat!("vizor-vault/", "account-shielded-pq-keys/v1\0").as_bytes()),
            &public,
        )
        .unwrap();
        assert!(
            verify(
                keys,
                digest(b"vizor-vault/account-shielded-pq-keys/v1"),
                &public
            )
            .is_err()
        );
        assert!(
            verify(
                keys,
                digest(vizor_vault_protocol::hash_domains::ACCOUNT_PQ_KEYS),
                &public
            )
            .is_err()
        );
        for change in 0..5 {
            let mut altered = export.clone();
            let k = altered.shielded_pq_keys.as_mut().unwrap();
            match change {
                0 => k.public_key[0] ^= 1,
                1 => k.trapdoor_secret[31] ^= 1,
                2 => altered.account_commitment.0[0] ^= 1,
                3 => altered.seed_fingerprint.0[0] ^= 1,
                _ => {
                    let s = secp256k1::SecretKey::from_secret_bytes(
                        k.binding_signature[32..].try_into().unwrap(),
                    )
                    .unwrap();
                    k.binding_signature[32..].copy_from_slice(&s.negate().to_secret_bytes());
                }
            }
            assert!(
                switched_fvk(
                    &account,
                    &altered,
                    altered.shielded_pq_keys.as_ref().unwrap()
                )
                .is_err()
            );
            assert!(AccountContext::from_account_export(&altered).is_err());
        }
    }
}
