//! Named Testnet profiles backed by the single current native producer corpus.
//!
//! Historical Sapling-positive profiles are no longer admitted. Keeping one
//! original-PCZT verifier avoids a second fixture schema or projection path.

pub use crate::native_producer_corpus::NativeCorpusRequest as NativeProducerRequest;
use crate::native_producer_corpus::{self, NativeCorpusCase};
use anyhow::Result;
use std::path::Path;
use vault_core::{
    native_vault::{VaultDraft, VaultMaterial},
    spend_v2::ValidatedSpendV2,
};
use vault_protocol::NetworkId;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum NativeProducerProfile {
    MaximumNoChange,
    Ordinary,
    SelfPayment,
}

impl NativeProducerProfile {
    pub const ALL: [Self; 3] = [Self::MaximumNoChange, Self::Ordinary, Self::SelfPayment];
    pub const fn label(self) -> &'static str {
        match self {
            Self::MaximumNoChange => "maximum-no-change",
            Self::Ordinary => "ordinary",
            Self::SelfPayment => "self-payment",
        }
    }
    pub fn parse(value: &str) -> Result<Self> {
        Self::ALL
            .into_iter()
            .find(|profile| profile.label() == value)
            .ok_or_else(|| anyhow::anyhow!("unknown native producer profile"))
    }
    pub const fn case(self) -> NativeCorpusCase {
        match self {
            Self::MaximumNoChange => NativeCorpusCase::TestnetMaximumNoChange,
            Self::Ordinary => NativeCorpusCase::TestnetOrdinary,
            Self::SelfPayment => NativeCorpusCase::TestnetSelfPayment,
        }
    }
    pub fn account_export_bytes(self) -> &'static [u8] {
        self.case().account_export_bytes()
    }
    pub fn compact_pczt(self) -> &'static [u8] {
        self.case().compact_pczt()
    }
    pub fn original_pczt(self) -> &'static [u8] {
        self.case().original_pczt()
    }
    pub fn request_bytes(self) -> &'static [u8] {
        self.case().request_bytes()
    }
    pub fn response_bytes(self) -> &'static [u8] {
        self.case().response_bytes()
    }
}

pub struct ValidatedNativeProducerFixture {
    pub profile: NativeProducerProfile,
    pub request: NativeProducerRequest,
    pub validated: ValidatedSpendV2,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct VerifiedNativeProducerAuthorization {
    pub profile: NativeProducerProfile,
    pub effect_hash: [u8; 32],
    pub signature_count: usize,
    pub proof_and_final_transaction_pending: bool,
}

pub fn public_vault_material() -> Result<VaultMaterial> {
    let mut words = [0_u16; 24];
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(&words, NetworkId::Testnet)
        .map_err(|_| anyhow::anyhow!("restore public native vault failed"))?;
    let answers = draft
        .confirmation_positions()
        .iter()
        .map(|position| words[*position as usize])
        .collect::<Vec<_>>();
    draft
        .confirm(&answers)
        .map_err(|_| anyhow::anyhow!("confirm public native vault failed"))
}

pub fn validate_fixture(profile: NativeProducerProfile) -> Result<ValidatedNativeProducerFixture> {
    let fixture = native_producer_corpus::validate_case(profile.case())?;
    Ok(ValidatedNativeProducerFixture {
        profile,
        request: fixture.request,
        validated: fixture.validated,
    })
}

pub fn verify_response(
    profile: NativeProducerProfile,
    response: &[u8],
) -> Result<VerifiedNativeProducerAuthorization> {
    let count = native_producer_corpus::verify_case_response(profile.case(), response)?;
    let validated = validate_fixture(profile)?;
    Ok(VerifiedNativeProducerAuthorization {
        profile,
        effect_hash: *validated.validated.effect_hash(),
        signature_count: count,
        proof_and_final_transaction_pending: true,
    })
}

pub fn verify_response_file(
    profile: NativeProducerProfile,
    path: &Path,
) -> Result<VerifiedNativeProducerAuthorization> {
    verify_response(profile, &crate::read_captured_response(path)?)
}

#[cfg(test)]
mod tests {
    use super::*;
    use vault_protocol::{Message, ReviewHash};

    #[test]
    fn current_profiles_verify_original_signatures_and_reject_cross_request_responses() {
        for profile in NativeProducerProfile::ALL {
            let result = verify_response(profile, profile.response_bytes()).unwrap();
            assert_eq!(result.profile, profile);
            assert!(result.signature_count >= 2);
            for other in NativeProducerProfile::ALL {
                if other != profile {
                    assert!(verify_response(profile, other.response_bytes()).is_err());
                }
            }
        }
    }

    #[test]
    fn changed_review_or_original_signature_cannot_verify() {
        for profile in NativeProducerProfile::ALL {
            let Message::SigningResponse(mut response) = Message::decode_for_ur_type(
                vault_protocol::UrMessageType::SignResponse.as_str(),
                profile.response_bytes(),
            )
            .unwrap() else {
                panic!("ordinary response")
            };
            let correct = response.review_hash;
            response.review_hash = ReviewHash::new([0; 32]);
            assert!(
                verify_response(
                    profile,
                    &Message::SigningResponse(response.clone()).encode().unwrap()
                )
                .is_err()
            );
            response.review_hash = correct;
            response.signatures[0].signature[0] ^= 1;
            assert!(
                verify_response(
                    profile,
                    &Message::SigningResponse(response).encode().unwrap()
                )
                .is_err()
            );
        }
    }

    #[test]
    fn removed_sapling_profile_names_are_not_admitted() {
        assert!(NativeProducerProfile::parse("v5-external-sapling").is_err());
        assert!(NativeProducerProfile::parse("v5-owned-internal-sapling").is_err());
    }
}
