//! Native-only recovery material for the testnet account-zero custody profile.
//!
//! Payloads are plaintext until a platform adapter protects them. They must
//! never be serialized through Dart, logged, or stored without authentication.

use bip39::{Language, Mnemonic};
use haze_protocol::{
    AccountCapabilities, AccountExport, IndependentBatchResponse, LinkedTexResponse,
    SeedFingerprint, SigningResponse, TexAccountExtension, TexCapabilities,
};
use sha2::{Digest as _, Sha256};
use zcash_address::unified::{Encoding, Fvk, Ufvk};
use zcash_protocol::consensus::Parameters as _;
use zeroize::{Zeroize, Zeroizing};

use crate::{
    FullViewingKey, NetworkId,
    native_operation::{
        NativeIndependentBatchOperation, NativeLinkedTexOperation, NativeOperation,
    },
};

pub const WORD_COUNT: usize = 24;
pub const CONFIRMATION_COUNT: usize = 3;
pub const PAYLOAD_BYTES: usize = 80;
const MAGIC: &[u8; 8] = b"VZOFFV1\0";
const VERSION: u16 = 1;
const CONFIRMED: u8 = 1;

#[derive(Debug, PartialEq, Eq)]
pub enum VaultError {
    EntropyUnavailable,
    InvalidWords,
    InvalidConfirmation,
    InvalidPayload,
    DerivationFailed,
    SigningFailed,
}

#[derive(Debug, PartialEq, Eq)]
pub enum VaultAddressError {
    InvalidAddress,
    UnsupportedReceiverSet,
    NotOwned,
    DerivationFailed,
}

/// Owns a phrase only while a native backup-confirmation screen is active.
pub struct VaultDraft {
    material: VaultMaterial,
    positions: [u8; CONFIRMATION_COUNT],
}

/// No Debug, Clone, serialization, or seed accessor is provided.
pub struct VaultMaterial {
    entropy: Zeroizing<[u8; 32]>,
}

impl VaultDraft {
    pub fn generate() -> Result<Self, VaultError> {
        let mut entropy = Zeroizing::new([0; 32]);
        getrandom::fill(entropy.as_mut()).map_err(|_| VaultError::EntropyUnavailable)?;
        Self::new(VaultMaterial { entropy })
    }

    /// Word indices avoid building an immutable full-phrase string in an IME.
    pub fn restore(words: &[u16]) -> Result<Self, VaultError> {
        if words.len() != WORD_COUNT || words.iter().any(|word| *word >= 2048) {
            return Err(VaultError::InvalidWords);
        }
        // Decode the first 256 bits; the final 8 bits are the BIP39 checksum.
        let mut entropy = Zeroizing::new([0; 32]);
        for (index, word) in words.iter().enumerate() {
            for bit in 0..11 {
                let offset = index * 11 + bit;
                if offset < 256 {
                    entropy[offset / 8] |= (((word >> (10 - bit)) & 1) as u8) << (7 - offset % 8);
                }
            }
        }
        let checksum = Zeroizing::new(<[u8; 32]>::from(Sha256::digest(entropy.as_slice())));
        if (words[23] & 0xff) as u8 != checksum[0] {
            return Err(VaultError::InvalidWords);
        }
        Self::new(VaultMaterial { entropy })
    }

    fn new(material: VaultMaterial) -> Result<Self, VaultError> {
        let mut positions = [0; CONFIRMATION_COUNT];
        let mut filled = 0;
        // Bounded rejection sampling avoids modulo bias and duplicate positions.
        for _ in 0..128 {
            let mut sample = Zeroizing::new([0; 1]);
            getrandom::fill(sample.as_mut()).map_err(|_| VaultError::EntropyUnavailable)?;
            if sample[0] >= 240 {
                continue;
            }
            let candidate = sample[0] % WORD_COUNT as u8;
            if !positions[..filled].contains(&candidate) {
                positions[filled] = candidate;
                filled += 1;
                if filled == CONFIRMATION_COUNT {
                    return Ok(Self {
                        material,
                        positions,
                    });
                }
            }
        }
        Err(VaultError::EntropyUnavailable)
    }

    pub fn word_indices(&self) -> Result<Zeroizing<[u16; WORD_COUNT]>, VaultError> {
        self.material.word_indices()
    }

    pub fn confirmation_positions(&self) -> &[u8; CONFIRMATION_COUNT] {
        &self.positions
    }

    /// A wrong confirmation consumes the draft, as does a successful one.
    pub fn confirm(self, answers: &[u16]) -> Result<VaultMaterial, VaultError> {
        let words = self.material.word_indices()?;
        if answers.len() != CONFIRMATION_COUNT
            || self
                .positions
                .iter()
                .zip(answers)
                .any(|(position, answer)| words[*position as usize] != *answer)
        {
            return Err(VaultError::InvalidConfirmation);
        }
        Ok(self.material)
    }
}

impl VaultMaterial {
    fn mnemonic(&self) -> Result<Mnemonic, VaultError> {
        // The pinned dependency clears its owned word indices on Drop.
        Mnemonic::from_entropy(self.entropy.as_slice()).map_err(|_| VaultError::DerivationFailed)
    }

    fn seed(&self) -> Result<Zeroizing<[u8; 64]>, VaultError> {
        // This profile has no optional BIP39 passphrase or alternate derivation.
        Ok(Zeroizing::new(self.mnemonic()?.to_seed_normalized("")))
    }

    pub fn word_indices(&self) -> Result<Zeroizing<[u16; WORD_COUNT]>, VaultError> {
        let mnemonic = self.mnemonic()?;
        let mut words = Zeroizing::new([0; WORD_COUNT]);
        for (target, index) in words.iter_mut().zip(mnemonic.word_indices()) {
            *target = index as u16;
        }
        Ok(words)
    }

    fn account_export_from_seed(&self, seed: &[u8]) -> Result<AccountExport, VaultError> {
        let params = crate::network_params(NetworkId::Testnet);
        let key = crate::derive_spending_key(NetworkId::Testnet, seed)
            .map_err(|_| VaultError::DerivationFailed)?;
        // Receiver set must not depend on Cargo feature unification with a host.
        let ufvk = Ufvk::try_from_items(vec![Fvk::Orchard(FullViewingKey::from(&key).to_bytes())])
            .map_err(|_| VaultError::DerivationFailed)?
            .encode(&params.network_type());
        let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(seed)
            .ok_or(VaultError::DerivationFailed)?;
        let capabilities = AccountCapabilities::new(
            AccountCapabilities::VERIFY_ORCHARD_RECEIVE
                | AccountCapabilities::SIGN_IRONWOOD
                | AccountCapabilities::SIGN_MIXED_POOL_V1,
        )
        .map_err(|_| VaultError::DerivationFailed)?;
        AccountExport::new(
            NetworkId::Testnet,
            0,
            SeedFingerprint::new(fingerprint.to_bytes()),
            ufvk,
            capabilities,
        )
        .map_err(|_| VaultError::DerivationFailed)
    }

    fn tex_account_extension_from_seed(
        &self,
        seed: &[u8],
        export: &AccountExport,
    ) -> Result<TexAccountExtension, VaultError> {
        let params = crate::network_params(NetworkId::Testnet);
        let transparent =
            transparent::keys::AccountPrivKey::from_seed(&params, seed, zip32::AccountId::ZERO)
                .map_err(|_| VaultError::DerivationFailed)?;
        let transparent_account_pubkey = transparent
            .to_account_pubkey()
            .serialize()
            .as_slice()
            .try_into()
            .map_err(|_| VaultError::DerivationFailed)?;
        let capabilities = TexCapabilities::new(TexCapabilities::SIGN_LINKED_TEX)
            .map_err(|_| VaultError::DerivationFailed)?;
        TexAccountExtension::new(
            NetworkId::Testnet,
            0,
            export.account_commitment,
            transparent_account_pubkey,
            capabilities,
        )
        .map_err(|_| VaultError::DerivationFailed)
    }

    /// Export is private wallet data and requires an explicit native reveal.
    pub fn account_export(&self) -> Result<AccountExport, VaultError> {
        let seed = self.seed()?;
        self.account_export_from_seed(seed.as_slice())
    }

    /// Derives the closed linked-TEX capability extension for this exact
    /// ordinary account. The extension is viewing/routing data, not authority.
    pub fn tex_account_extension(&self) -> Result<TexAccountExtension, VaultError> {
        let seed = self.seed()?;
        let mut export = self.account_export_from_seed(seed.as_slice())?;
        let extension = self.tex_account_extension_from_seed(seed.as_slice(), &export);
        drop(seed);
        export.canonical_ufvk.zeroize();
        extension
    }

    /// Consumes authenticated material into a local viewing context. This grants
    /// no signing authority and does not return account bytes to a platform UI.
    pub fn into_review_context(self) -> Result<crate::AccountContext, VaultError> {
        let export = self.account_export()?;
        let canonical = Zeroizing::new(export.canonical_ufvk);
        crate::AccountContext::from_ufvk(
            export.network,
            canonical.as_str(),
            export.account_commitment,
        )
        .map_err(|_| VaultError::DerivationFailed)
    }

    /// Consumes authenticated material into the ordinary viewing context and
    /// its linked-TEX extension, both derived from the same short-lived seed.
    pub fn into_linked_tex_review_context(
        self,
    ) -> Result<(crate::AccountContext, TexAccountExtension), VaultError> {
        let seed = self.seed()?;
        let export = self.account_export_from_seed(seed.as_slice())?;
        let extension = self.tex_account_extension_from_seed(seed.as_slice(), &export);
        drop(seed);
        let canonical = Zeroizing::new(export.canonical_ufvk);
        let extension = extension?;
        let context = crate::AccountContext::from_ufvk(
            export.network,
            canonical.as_str(),
            export.account_commitment,
        )
        .map_err(|_| VaultError::DerivationFailed)?;
        Ok((context, extension))
    }

    /// Canonical plaintext for one authenticated, atomic platform record.
    pub fn protected_payload(&self) -> Result<Zeroizing<[u8; PAYLOAD_BYTES]>, VaultError> {
        let mut payload = Zeroizing::new([0; PAYLOAD_BYTES]);
        payload[..8].copy_from_slice(MAGIC);
        payload[8..10].copy_from_slice(&VERSION.to_be_bytes());
        payload[10] = NetworkId::Testnet as u8;
        payload[11..15].copy_from_slice(&0u32.to_be_bytes());
        payload[15] = CONFIRMED;
        payload[16..48].copy_from_slice(self.entropy.as_slice());
        payload[48..].copy_from_slice(self.account_export()?.account_commitment.as_bytes());
        Ok(payload)
    }

    /// Call only after protected retrieval; this is not an authentication API.
    pub fn from_protected_payload(payload: &[u8]) -> Result<Self, VaultError> {
        if payload.len() != PAYLOAD_BYTES
            || &payload[..8] != MAGIC
            || payload[8..10] != VERSION.to_be_bytes()
            || payload[10] != NetworkId::Testnet as u8
            || payload[11..15] != [0; 4]
            || payload[15] != CONFIRMED
        {
            return Err(VaultError::InvalidPayload);
        }
        let mut entropy = Zeroizing::new([0; 32]);
        entropy.copy_from_slice(&payload[16..48]);
        let material = Self { entropy };
        if material.account_export()?.account_commitment.as_bytes() != &payload[48..] {
            return Err(VaultError::InvalidPayload);
        }
        Ok(material)
    }

    pub fn verify_address(
        &self,
        address: &str,
    ) -> Result<crate::AddressOwnership, VaultAddressError> {
        crate::validate_orchard_only_address_format(NetworkId::Testnet, address).map_err(
            |error| match error {
                crate::Error::UnsupportedReceiverSet => VaultAddressError::UnsupportedReceiverSet,
                _ => VaultAddressError::InvalidAddress,
            },
        )?;
        let seed = self
            .seed()
            .map_err(|_| VaultAddressError::DerivationFailed)?;
        crate::validate_orchard_only_address(NetworkId::Testnet, address, seed.as_slice()).map_err(
            |error| match error {
                crate::Error::AddressNotOwned => VaultAddressError::NotOwned,
                crate::Error::UnsupportedReceiverSet => VaultAddressError::UnsupportedReceiverSet,
                crate::Error::InvalidAddress => VaultAddressError::InvalidAddress,
                _ => VaultAddressError::DerivationFailed,
            },
        )
    }

    /// Consumes the exact operation; the seed never leaves this module.
    ///
    /// ```compile_fail
    /// fn no_reuse(vault: &haze_core::native_vault::VaultMaterial,
    ///             operation: haze_core::native_operation::NativeOperation,
    ///             lease: &[u8; 32]) {
    ///     let _first = vault.finish(operation, lease);
    ///     let _second = vault.finish(operation, lease);
    /// }
    /// ```
    pub fn finish(
        &self,
        operation: NativeOperation,
        lease: &[u8; 32],
    ) -> Result<SigningResponse, VaultError> {
        if operation.account_commitment() != self.account_export()?.account_commitment {
            return Err(VaultError::SigningFailed);
        }
        let seed = self.seed()?;
        operation
            .finish(lease, seed.as_slice())
            .map_err(|_| VaultError::SigningFailed)
    }

    /// Consumes one complete independent batch after one protected retrieval.
    /// No item response is returned unless every item signs successfully.
    pub fn finish_independent_batch(
        &self,
        operation: NativeIndependentBatchOperation,
        lease: &[u8; 32],
    ) -> Result<IndependentBatchResponse, VaultError> {
        if operation.account_commitment() != self.account_export()?.account_commitment {
            return Err(VaultError::SigningFailed);
        }
        let seed = self.seed()?;
        operation
            .finish(lease, seed.as_slice())
            .map_err(|_| VaultError::SigningFailed)
    }

    /// Consumes one exact linked TEX pair after one protected retrieval. No
    /// step response is returned unless both signatures are produced.
    pub fn finish_linked_tex(
        &self,
        operation: NativeLinkedTexOperation,
        lease: &[u8; 32],
    ) -> Result<LinkedTexResponse, VaultError> {
        if operation.account_commitment() != self.account_export()?.account_commitment {
            return Err(VaultError::SigningFailed);
        }
        let seed = self.seed()?;
        operation
            .finish(lease, seed.as_slice())
            .map_err(|_| VaultError::SigningFailed)
    }
}

/// Static public dictionary, not a phrase supplied by a user or vault.
pub fn english_word(index: u16) -> Option<&'static str> {
    Language::English.word_list().get(index as usize).copied()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn address_errors_preserve_not_owned_and_unsupported_types() {
        let vault = confirmed(&synthetic_words());
        let vectors: serde_json::Value = serde_json::from_slice(include_bytes!(
            "../../../fixtures/native-vault/receive-addresses.json"
        ))
        .unwrap();
        for case in vectors["cases"].as_array().unwrap() {
            let result = vault.verify_address(case["address"].as_str().unwrap());
            match case["ownership"].as_str().unwrap() {
                "external" => assert_eq!(result.unwrap().scope, crate::AddressScope::External),
                "internal" => assert_eq!(result.unwrap().scope, crate::AddressScope::Internal),
                "not_owned" => assert_eq!(result.err(), Some(VaultAddressError::NotOwned)),
                _ => unreachable!(),
            }
        }
        assert_eq!(
            vault
                .verify_address("tmHQF7bVtsvvFHtLjR2SWUAhKQTSbpNozsc")
                .err(),
            Some(VaultAddressError::UnsupportedReceiverSet)
        );
        assert_eq!(
            vault.verify_address("not an address").err(),
            Some(VaultAddressError::InvalidAddress)
        );
    }

    fn synthetic_words() -> [u16; WORD_COUNT] {
        // Published BIP39 entropy-zero vector: 23 times abandon, then art.
        let mut words = [0; WORD_COUNT];
        words[23] = 102;
        words
    }

    fn confirmed(words: &[u16]) -> VaultMaterial {
        let draft = VaultDraft::restore(words).unwrap();
        let answers = Zeroizing::new(draft.positions.map(|position| words[position as usize]));
        draft.confirm(answers.as_slice()).unwrap()
    }

    #[test]
    fn known_entropy_vector_round_trips_without_a_phrase_string() {
        let words = synthetic_words();
        let vault = confirmed(&words);
        assert_eq!(*vault.entropy, [0; 32]);
        assert_eq!(*vault.word_indices().unwrap(), words);
        assert_eq!(english_word(0), Some("abandon"));
        assert_eq!(english_word(102), Some("art"));
        assert_eq!(english_word(2048), None);
        let seed = vault.seed().unwrap();
        // Independently fixed PBKDF2-HMAC-SHA512 vector with an empty passphrase.
        let expected: [u8; 64] = [
            0x40, 0x8b, 0x28, 0x5c, 0x12, 0x38, 0x36, 0x00, 0x4f, 0x4b, 0x88, 0x42, 0xc8, 0x93,
            0x24, 0xc1, 0xf0, 0x13, 0x82, 0x45, 0x0c, 0x0d, 0x43, 0x9a, 0xf3, 0x45, 0xba, 0x7f,
            0xc4, 0x9a, 0xcf, 0x70, 0x54, 0x89, 0xc6, 0xfc, 0x77, 0xdb, 0xd4, 0xe3, 0xdc, 0x1d,
            0xd8, 0xcc, 0x6b, 0xc9, 0xf0, 0x43, 0xdb, 0x8a, 0xda, 0x1e, 0x24, 0x3c, 0x4a, 0x0e,
            0xaf, 0xb2, 0x90, 0xd3, 0x99, 0x48, 0x08, 0x40,
        ];
        assert_eq!(*seed, expected);
    }

    #[test]
    fn restore_rejects_length_range_and_checksum() {
        let mut words = synthetic_words();
        assert!(matches!(
            VaultDraft::restore(&words[..12]),
            Err(VaultError::InvalidWords)
        ));
        words[0] = 2048;
        assert!(matches!(
            VaultDraft::restore(&words),
            Err(VaultError::InvalidWords)
        ));
        words[0] = 0;
        words[23] ^= 1;
        assert!(matches!(
            VaultDraft::restore(&words),
            Err(VaultError::InvalidWords)
        ));
    }

    #[test]
    fn confirmation_has_distinct_positions_and_checks_each_answer() {
        for wrong in 0..CONFIRMATION_COUNT {
            let words = synthetic_words();
            let draft = VaultDraft::restore(&words).unwrap();
            let positions = draft.confirmation_positions();
            assert!(
                positions
                    .iter()
                    .all(|position| *position < WORD_COUNT as u8)
            );
            assert_ne!(positions[0], positions[1]);
            assert_ne!(positions[0], positions[2]);
            assert_ne!(positions[1], positions[2]);
            let mut answers = Zeroizing::new(positions.map(|position| words[position as usize]));
            answers[wrong] ^= 1;
            assert!(matches!(
                draft.confirm(answers.as_slice()),
                Err(VaultError::InvalidConfirmation)
            ));
        }
    }

    #[test]
    fn payload_binds_every_header_entropy_and_account_byte() {
        let vault = confirmed(&synthetic_words());
        let payload = vault.protected_payload().unwrap();
        let restored = VaultMaterial::from_protected_payload(payload.as_slice()).unwrap();
        assert_eq!(
            restored.account_export().unwrap(),
            vault.account_export().unwrap()
        );
        assert!(VaultMaterial::from_protected_payload(&payload[..79]).is_err());
        let mut extended = Zeroizing::new(payload.to_vec());
        extended.push(0);
        assert!(VaultMaterial::from_protected_payload(&extended).is_err());
        for index in 0..PAYLOAD_BYTES {
            let mut corrupt = Zeroizing::new(*payload);
            corrupt[index] ^= 1;
            assert!(
                VaultMaterial::from_protected_payload(corrupt.as_slice()).is_err(),
                "byte {index}"
            );
        }
    }

    #[test]
    fn generated_entropy_and_recovery_produce_the_same_account() {
        let draft = VaultDraft::generate().unwrap();
        let words = draft.word_indices().unwrap();
        let answers = Zeroizing::new(draft.positions.map(|position| words[position as usize]));
        let created = draft.confirm(answers.as_slice()).unwrap();
        let recovered = confirmed(words.as_slice());
        assert_eq!(
            created.account_export().unwrap(),
            recovered.account_export().unwrap()
        );
        assert_ne!(*created.entropy, [0; 32]);
        let export = created.account_export().unwrap();
        assert_eq!(export.network, NetworkId::Testnet);
        assert_eq!(export.account_index, 0);
    }

    #[test]
    fn tex_extension_is_bound_to_the_entropy_zero_account_and_round_trips() {
        let vault = confirmed(&synthetic_words());
        let export = vault.account_export().unwrap();
        let extension = vault.tex_account_extension().unwrap();

        assert_eq!(extension.network, NetworkId::Testnet);
        assert_eq!(extension.account_index, 0);
        assert_eq!(
            extension.ordinary_account_commitment,
            export.account_commitment
        );
        assert_eq!(extension.capabilities.0, TexCapabilities::SIGN_LINKED_TEX);

        let seed = vault.seed().unwrap();
        let expected_key = transparent::keys::AccountPrivKey::from_seed(
            &crate::network_params(NetworkId::Testnet),
            seed.as_slice(),
            zip32::AccountId::ZERO,
        )
        .unwrap()
        .to_account_pubkey()
        .serialize();
        assert_eq!(
            extension.transparent_account_pubkey.as_slice(),
            expected_key.as_slice()
        );

        let encoded = haze_protocol::Message::TexAccountExtension(extension.clone())
            .encode()
            .unwrap();
        let haze_protocol::Message::TexAccountExtension(decoded) =
            haze_protocol::Message::decode(&encoded).unwrap()
        else {
            panic!("expected TEX account extension")
        };
        assert_eq!(decoded, extension);
    }

    #[test]
    fn linked_tex_review_context_uses_one_protected_account_identity() {
        let vault = confirmed(&synthetic_words());
        let payload = vault.protected_payload().unwrap();
        let expected_extension = vault.tex_account_extension().unwrap();
        let expected_commitment = vault.account_export().unwrap().account_commitment;

        let restored = VaultMaterial::from_protected_payload(payload.as_slice()).unwrap();
        let (context, extension) = restored.into_linked_tex_review_context().unwrap();
        assert_eq!(context.account_commitment(), expected_commitment);
        assert_eq!(extension, expected_extension);
        assert_eq!(
            extension.ordinary_account_commitment,
            context.account_commitment()
        );

        let other = VaultMaterial {
            entropy: Zeroizing::new([1; 32]),
        };
        let (other_context, other_extension) = other.into_linked_tex_review_context().unwrap();
        assert_ne!(
            other_context.account_commitment(),
            context.account_commitment()
        );
        assert_ne!(
            other_extension.transparent_account_pubkey,
            extension.transparent_account_pubkey
        );
        assert_ne!(
            other_extension.tex_context_commitment,
            extension.tex_context_commitment
        );
    }

    #[test]
    fn export_keeps_the_fixed_orchard_account_identity_with_mixed_capability() {
        let vault = confirmed(&synthetic_words());
        let export = vault.account_export().unwrap();
        assert_eq!(
            export.capabilities.0,
            AccountCapabilities::VERIFY_ORCHARD_RECEIVE
                | AccountCapabilities::SIGN_IRONWOOD
                | AccountCapabilities::SIGN_MIXED_POOL_V1
        );
        let encoded = haze_protocol::Message::AccountExport(export.clone())
            .encode()
            .unwrap();
        assert_eq!(
            encoded.as_slice(),
            include_bytes!(
                "../../../fixtures/native-vault-advanced-account/account-export-advanced.cbor"
            )
            .as_slice()
        );

        let haze_protocol::Message::AccountExport(frozen) = haze_protocol::Message::decode(
            include_bytes!("../../../fixtures/native-vault/account-export.cbor"),
        )
        .unwrap() else {
            panic!("expected frozen account export")
        };
        assert_eq!(
            frozen.capabilities.0,
            AccountCapabilities::VERIFY_ORCHARD_RECEIVE | AccountCapabilities::SIGN_IRONWOOD
        );
        assert_eq!(export.network, frozen.network);
        assert_eq!(export.account_index, frozen.account_index);
        assert_eq!(export.seed_fingerprint, frozen.seed_fingerprint);
        assert_eq!(export.canonical_ufvk, frozen.canonical_ufvk);
        assert_eq!(export.account_commitment, frozen.account_commitment);
    }
}
