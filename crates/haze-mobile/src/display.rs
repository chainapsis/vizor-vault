//! Bounded QR presentation, with no spending authorization or key access.

use crate::{
    SigningProfile, StableError, decode_hex,
    native_api::{NativeDisplayBinding, ResponseAuthority},
    serialize_json,
};
use haze_core::AccountContext;
use haze_protocol::{
    AccountCapabilities, LINKED_TEX_SIGHASH_ALL, Message, NetworkId, PROTOCOL_VERSION, PoolId,
    TexCapabilities, UrFragmentEncoder,
};
use qrcode::{Color, EcLevel, QrCode};
use serde::Serialize;
use zeroize::{Zeroize, Zeroizing};

const MAX_ACCOUNT_BYTES: usize = 1536;
const FRAGMENT_BYTES: usize = 256;
const MAX_FRAMES: usize = 6;
const MAX_SIDE: usize = 117;
pub(super) const MAX_DISPLAY_BYTES: usize = 96 * 1024;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct AccountDisplay {
    ok: bool,
    kind: &'static str,
    protocol_version: u8,
    network: &'static str,
    account_index: u32,
    account_commitment: String,
    seed_fingerprint: String,
    frames: Vec<QrFrame>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct TexAccountDisplay {
    ok: bool,
    kind: &'static str,
    protocol_version: u8,
    network: &'static str,
    account_index: u32,
    account_commitment: String,
    tex_context_commitment: String,
    capabilities: u32,
    frames: Vec<QrFrame>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct SigningResponseDisplay {
    ok: bool,
    kind: &'static str,
    protocol_version: u8,
    request_id: String,
    account_commitment: String,
    request_digest: String,
    review_hash: String,
    effect_hash: String,
    frames: Vec<QrFrame>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ProfiledSigningResponseDisplay {
    ok: bool,
    kind: &'static str,
    protocol_version: u8,
    profile: &'static str,
    request_id: String,
    account_commitment: String,
    request_digest: String,
    review_hash: String,
    effect_hash: String,
    frames: Vec<QrFrame>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct IndependentBatchResponseDisplay {
    ok: bool,
    kind: &'static str,
    protocol_version: u8,
    profile: &'static str,
    batch_id: String,
    account_commitment: String,
    batch_digest: String,
    review_hash: String,
    item_count: usize,
    frames: Vec<QrFrame>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct LinkedTexResponseDisplay {
    ok: bool,
    kind: &'static str,
    protocol_version: u8,
    profile: &'static str,
    request_id: String,
    account_commitment: String,
    tex_context_commitment: String,
    linked_digest: String,
    review_hash: String,
    frames: Vec<QrFrame>,
}

#[derive(Serialize)]
struct QrFrame {
    size: usize,
    modules: String,
}

impl Drop for QrFrame {
    fn drop(&mut self) {
        self.modules.zeroize();
    }
}

pub(crate) fn account_display(account_hex: &str) -> Result<Vec<u8>, StableError> {
    if account_hex.len() > MAX_ACCOUNT_BYTES * 2 {
        return Err(StableError::InputTooLarge);
    }
    let bytes = Zeroizing::new(decode_hex(account_hex)?);
    let message = Message::decode(&bytes).map_err(|_| StableError::InvalidAccount)?;
    let Message::AccountExport(account) = &message else {
        return Err(StableError::InvalidAccount);
    };
    if account.network != NetworkId::Testnet {
        return Err(StableError::WrongNetwork);
    }
    if account.account_index != 0
        || account.capabilities.0 & AccountCapabilities::PAIRING_REQUIRED
            != AccountCapabilities::PAIRING_REQUIRED
        || Zeroizing::new(message.encode().map_err(|_| StableError::InvalidAccount)?).as_slice()
            != bytes.as_slice()
    {
        return Err(StableError::InvalidAccount);
    }
    AccountContext::from_ufvk(
        account.network,
        &account.canonical_ufvk,
        account.account_commitment,
    )
    .map_err(|_| StableError::InvalidAccount)?;
    let frames = qr_frames(&message)?;
    let display = AccountDisplay {
        ok: true,
        kind: "account",
        protocol_version: PROTOCOL_VERSION,
        network: "testnet",
        account_index: account.account_index,
        account_commitment: hex::encode(account.account_commitment.0),
        seed_fingerprint: hex::encode(account.seed_fingerprint.0),
        frames,
    };
    bounded_output(&display)
}

/// Presentation only. Protected native export derives the public key; this
/// conversion neither admits a paired account nor grants signing authority.
pub(crate) fn tex_account_display(extension_hex: &str) -> Result<Vec<u8>, StableError> {
    if extension_hex.len() > MAX_ACCOUNT_BYTES * 2 {
        return Err(StableError::InputTooLarge);
    }
    let bytes = Zeroizing::new(decode_hex(extension_hex)?);
    let message = Message::decode(&bytes).map_err(|_| StableError::InvalidAccount)?;
    let Message::TexAccountExtension(extension) = &message else {
        return Err(StableError::InvalidAccount);
    };
    if extension.network != NetworkId::Testnet {
        return Err(StableError::WrongNetwork);
    }
    if extension.account_index != 0
        || extension.capabilities.0 != TexCapabilities::SIGN_LINKED_TEX
        || Zeroizing::new(message.encode().map_err(|_| StableError::InvalidAccount)?).as_slice()
            != bytes.as_slice()
    {
        return Err(StableError::InvalidAccount);
    }
    bounded_output(&TexAccountDisplay {
        ok: true,
        kind: "texAccountExtension",
        protocol_version: PROTOCOL_VERSION,
        network: "testnet",
        account_index: extension.account_index,
        account_commitment: hex::encode(extension.ordinary_account_commitment.0),
        tex_context_commitment: hex::encode(extension.tex_context_commitment.0),
        capabilities: extension.capabilities.0,
        frames: qr_frames(&message)?,
    })
}

fn qr_frames(message: &Message) -> Result<Vec<QrFrame>, StableError> {
    let mut encoder =
        UrFragmentEncoder::new(message, FRAGMENT_BYTES).map_err(|_| StableError::TransportLimit)?;
    if encoder.fragment_count() > MAX_FRAMES {
        return Err(StableError::TransportLimit);
    }
    (0..encoder.fragment_count())
        .map(|_| {
            let frame = Zeroizing::new(
                encoder
                    .next_fragment()
                    .map_err(|_| StableError::TransportLimit)?,
            );
            let qr = QrCode::with_error_correction_level(frame.as_bytes(), EcLevel::M)
                .map_err(|_| StableError::TransportLimit)?;
            let size = qr.width();
            if size > MAX_SIDE {
                return Err(StableError::TransportLimit);
            }
            Ok(QrFrame {
                size,
                modules: qr
                    .into_colors()
                    .into_iter()
                    .map(|color| if color == Color::Dark { '1' } else { '0' })
                    .collect(),
            })
        })
        .collect()
}

pub(super) fn signing_response_display(
    bytes: &[u8],
    binding: &NativeDisplayBinding,
    authority: ResponseAuthority,
) -> Result<Vec<u8>, StableError> {
    let message = Message::decode(bytes).map_err(|_| StableError::InvalidInput)?;
    if let (
        NativeDisplayBinding::LinkedTex(binding),
        Message::LinkedTexResponse(response),
        SigningProfile::LinkedTexV1,
    ) = (binding, &message, authority.profile)
    {
        let signatures_match = authority.required_signatures.len() == 1
            && response.funding.signatures.len() == 1
            && authority.required_signatures[0].pool == PoolId::Ironwood
            && response.funding.signatures[0].pool == authority.required_signatures[0].pool
            && response.funding.signatures[0].action_index
                == authority.required_signatures[0].action_index;
        if response.linked_digest.as_bytes() != &binding.linked_digest
            || response.funding.review_hash.as_bytes() != &binding.review_hash
            || response.payment.review_hash.as_bytes() != &binding.review_hash
            || response.funding.account_commitment != response.account_commitment
            || !signatures_match
            || response.payment.input_index != 0
            || response.payment.sighash_type != LINKED_TEX_SIGHASH_ALL
            || Zeroizing::new(message.encode().map_err(|_| StableError::InvalidInput)?).as_slice()
                != bytes
        {
            return Err(StableError::InvalidInput);
        }
        return bounded_output(&LinkedTexResponseDisplay {
            ok: true,
            kind: "linkedTexResponse",
            protocol_version: PROTOCOL_VERSION,
            profile: "linked_tex_v1",
            request_id: hex::encode(response.request_id.0),
            account_commitment: hex::encode(response.account_commitment.0),
            tex_context_commitment: hex::encode(response.tex_context_commitment.0),
            linked_digest: hex::encode(response.linked_digest.0),
            review_hash: hex::encode(binding.review_hash),
            frames: qr_frames(&message)?,
        });
    }
    if let (
        NativeDisplayBinding::IndependentBatch(binding),
        Message::IndependentBatchResponse(response),
        SigningProfile::IndependentTransactionBatchV1,
    ) = (binding, &message, authority.profile)
    {
        if response.batch_digest.as_bytes() != &binding.batch_digest
            || response.items.len() != authority.action_count as usize
            || !(2..=4).contains(&response.items.len())
            || response.items.iter().enumerate().any(|(index, item)| {
                item.index != index as u32
                    || item.response.signatures.len() != 1
                    || item.response.signatures[0].pool != PoolId::Ironwood
            })
            || Zeroizing::new(message.encode().map_err(|_| StableError::InvalidInput)?).as_slice()
                != bytes
        {
            return Err(StableError::InvalidInput);
        }
        return bounded_output(&IndependentBatchResponseDisplay {
            ok: true,
            kind: "independentBatchResponse",
            protocol_version: PROTOCOL_VERSION,
            profile: "independent_transaction_batch_v1",
            batch_id: hex::encode(response.batch_id.0),
            account_commitment: hex::encode(response.account_commitment.0),
            batch_digest: hex::encode(response.batch_digest.0),
            review_hash: hex::encode(binding.review_hash),
            item_count: response.items.len(),
            frames: qr_frames(&message)?,
        });
    }
    let NativeDisplayBinding::Ordinary(binding) = binding else {
        return Err(StableError::InvalidInput);
    };
    let Message::SigningResponse(response) = &message else {
        return Err(StableError::InvalidInput);
    };
    let signatures_match_authority = response.signatures.len()
        == authority.required_signatures.len()
        && response
            .signatures
            .iter()
            .zip(&authority.required_signatures)
            .all(|(signature, expected)| {
                signature.pool == expected.pool && signature.action_index == expected.action_index
            });
    let signature_matches_profile = signatures_match_authority
        && match authority.profile {
            SigningProfile::Ordinary => {
                authority.required_signatures.len() == 1
                    && authority.required_signatures[0].pool == PoolId::Ironwood
                    && authority.required_signatures[0].action_index <= 1
            }
            SigningProfile::MultipleRecipientV1 => {
                authority.required_signatures.len() == 1
                    && authority.required_signatures[0].pool == PoolId::Ironwood
                    && (3..=5).contains(&authority.action_count)
                    && authority.required_signatures[0].action_index < authority.action_count
            }
            SigningProfile::MixedPoolV1 => {
                authority.action_count == 4
                    && authority.required_signatures.len() == 2
                    && authority
                        .required_signatures
                        .iter()
                        .filter(|location| location.pool == PoolId::Orchard)
                        .count()
                        == 1
                    && authority
                        .required_signatures
                        .iter()
                        .filter(|location| location.pool == PoolId::Ironwood)
                        .count()
                        == 1
                    && authority
                        .required_signatures
                        .iter()
                        .all(|location| location.action_index <= 1)
            }
            SigningProfile::IndependentTransactionBatchV1 | SigningProfile::LinkedTexV1 => false,
        };
    if response.request_digest.as_bytes() != &binding.request_digest
        || response.review_hash.as_bytes() != &binding.review_hash
        || !signature_matches_profile
        || Zeroizing::new(message.encode().map_err(|_| StableError::InvalidInput)?).as_slice()
            != bytes
    {
        return Err(StableError::InvalidInput);
    }
    if authority.profile == SigningProfile::MixedPoolV1 {
        return bounded_output(&ProfiledSigningResponseDisplay {
            ok: true,
            kind: "signingResponse",
            protocol_version: PROTOCOL_VERSION,
            profile: "mixed_pool_v1",
            request_id: hex::encode(response.request_id.0),
            account_commitment: hex::encode(response.account_commitment.0),
            request_digest: hex::encode(response.request_digest.0),
            review_hash: hex::encode(response.review_hash.0),
            effect_hash: hex::encode(binding.effect_hash),
            frames: qr_frames(&message)?,
        });
    }
    bounded_output(&SigningResponseDisplay {
        ok: true,
        kind: "signingResponse",
        protocol_version: PROTOCOL_VERSION,
        request_id: hex::encode(response.request_id.0),
        account_commitment: hex::encode(response.account_commitment.0),
        request_digest: hex::encode(response.request_digest.0),
        review_hash: hex::encode(response.review_hash.0),
        effect_hash: hex::encode(binding.effect_hash),
        frames: qr_frames(&message)?,
    })
}

fn bounded_output(display: &impl Serialize) -> Result<Vec<u8>, StableError> {
    let mut output = serialize_json(display)?;
    if output.len() > MAX_DISPLAY_BYTES {
        output.zeroize();
        return Err(StableError::TransportLimit);
    }
    Ok(output)
}

#[cfg(test)]
mod tests {
    use super::*;

    const ACCOUNT: &[u8] = include_bytes!("../../../fixtures/native-vault/account-export.cbor");

    #[test]
    fn tex_account_display_preserves_the_distinct_canonical_extension() {
        let bytes =
            include_bytes!("../test-fixtures/linked-tex-native-vault/tex-account-extension.cbor");
        let message = Message::decode(bytes).unwrap();
        let Message::TexAccountExtension(extension) = &message else {
            panic!()
        };
        let display = tex_account_display(&hex::encode(bytes)).unwrap();
        let value: serde_json::Value = serde_json::from_slice(&display).unwrap();
        assert!(display.len() <= MAX_DISPLAY_BYTES);
        assert_eq!(value.as_object().unwrap().len(), 9);
        assert_eq!(value["kind"], "texAccountExtension");
        assert_eq!(value["network"], "testnet");
        assert_eq!(value["accountIndex"], 0);
        assert_eq!(
            value["accountCommitment"],
            hex::encode(extension.ordinary_account_commitment.0)
        );
        assert_eq!(
            value["texContextCommitment"],
            hex::encode(extension.tex_context_commitment.0)
        );
        assert_eq!(value["capabilities"], TexCapabilities::SIGN_LINKED_TEX);
        assert!(value.get("seedFingerprint").is_none());
        let mut encoder = UrFragmentEncoder::new(&message, FRAGMENT_BYTES).unwrap();
        let frames = value["frames"].as_array().unwrap();
        assert_eq!(frames.len(), encoder.fragment_count());
        for frame in frames {
            let qr = QrCode::with_error_correction_level(
                encoder.next_fragment().unwrap().as_bytes(),
                EcLevel::M,
            )
            .unwrap();
            assert_eq!(frame["size"], qr.width());
            let modules = frame["modules"].as_str().unwrap();
            assert_eq!(modules.len(), qr.width() * qr.width());
            assert!(
                qr.into_colors()
                    .iter()
                    .zip(modules.bytes())
                    .all(|(color, bit)| (*color == Color::Dark) == (bit == b'1'))
            );
        }
        assert!(account_display(&hex::encode(bytes)).is_err());
        assert!(tex_account_display(&hex::encode(ACCOUNT)).is_err());
        let mut trailing = bytes.to_vec();
        trailing.push(0);
        assert!(tex_account_display(&hex::encode(trailing)).is_err());
        assert!(tex_account_display(&"00".repeat(MAX_ACCOUNT_BYTES + 1)).is_err());
        let mainnet = haze_protocol::TexAccountExtension::new(
            NetworkId::Mainnet,
            0,
            extension.ordinary_account_commitment,
            extension.transparent_account_pubkey,
            extension.capabilities,
        )
        .unwrap();
        assert!(
            tex_account_display(&hex::encode(
                Message::TexAccountExtension(mainnet).encode().unwrap()
            ))
            .is_err()
        );
    }

    #[test]
    fn linked_tex_schema_max_signature_fits_the_response_frame_budget() {
        let Message::LinkedTexResponse(mut response) = Message::decode(include_bytes!(
            "../test-fixtures/linked-tex-native-vault/response.cbor"
        ))
        .unwrap() else {
            panic!("expected the public linked response")
        };
        assert_eq!(response.funding.signatures.len(), 1);
        response.funding.signatures[0].action_index = 15;
        // This placeholder measures the schema bound, not signature validity.
        let mut largest_der = vec![0; 73];
        largest_der[0] = 0x30;
        response.payment.signature =
            haze_protocol::TransparentDerSignature::new(largest_der).unwrap();
        let message = Message::LinkedTexResponse(response);
        let wire = message.encode().unwrap();
        assert_eq!(wire.len(), 560);
        assert!(wire.len() <= crate::native_api::MAX_RESPONSE_DISPLAY_INPUT);
        let encoder = UrFragmentEncoder::new(&message, FRAGMENT_BYTES).unwrap();
        assert_eq!(encoder.fragment_count(), 3);
        assert!(encoder.fragment_count() <= MAX_FRAMES);
    }

    #[test]
    fn account_display_requires_the_pairing_floor_for_each_known_subset() {
        let Message::AccountExport(account) = Message::decode(ACCOUNT).unwrap() else {
            panic!("expected public account export")
        };
        for bits in 0..=7 {
            let candidate = haze_protocol::AccountExport::new(
                account.network,
                account.account_index,
                account.seed_fingerprint,
                account.canonical_ufvk.clone(),
                AccountCapabilities::new(bits).unwrap(),
            )
            .unwrap();
            let wire = Message::AccountExport(candidate).encode().unwrap();
            assert_eq!(
                account_display(&hex::encode(wire)).is_ok(),
                matches!(bits, 3 | 7),
                "capability bits {bits}",
            );
        }
    }

    #[test]
    fn account_display_is_bounded_and_contains_exact_encoded_qr_modules() {
        let display = account_display(&hex::encode(ACCOUNT)).unwrap();
        assert!(display.len() <= MAX_DISPLAY_BYTES);
        let value: serde_json::Value = serde_json::from_slice(&display).unwrap();
        let frozen: serde_json::Value = serde_json::from_str(include_str!(
            "../../../app/test/fixtures/account-display.json"
        ))
        .unwrap();
        assert_eq!(
            value, frozen,
            "Flutter must render the current canonical public fixture"
        );
        assert_eq!(value["kind"], "account");
        assert_eq!(value["network"], "testnet");
        let message = Message::decode(ACCOUNT).unwrap();
        let mut encoder = UrFragmentEncoder::new(&message, FRAGMENT_BYTES).unwrap();
        let frames = value["frames"].as_array().unwrap();
        assert_eq!(frames.len(), encoder.fragment_count());
        for frame in frames {
            let qr = QrCode::with_error_correction_level(
                encoder.next_fragment().unwrap().as_bytes(),
                EcLevel::M,
            )
            .unwrap();
            assert_eq!(frame["size"], qr.width());
            let modules = frame["modules"].as_str().unwrap();
            assert_eq!(modules.len(), qr.width() * qr.width());
            assert!(
                qr.into_colors()
                    .iter()
                    .zip(modules.bytes())
                    .all(|(color, bit)| (*color == Color::Dark) == (bit == b'1'))
            );
        }
    }

    #[test]
    fn display_rejects_other_messages_networks_accounts_capabilities_and_oversized_data() {
        assert!(account_display("").is_err());
        assert!(account_display(&"00".repeat(MAX_ACCOUNT_BYTES + 1)).is_err());
        let Message::AccountExport(account) = Message::decode(ACCOUNT).unwrap() else {
            panic!()
        };
        for (network, index, capabilities, ufvk) in [
            (
                NetworkId::Mainnet,
                0,
                AccountCapabilities::KNOWN_MASK,
                account.canonical_ufvk.clone(),
            ),
            (
                NetworkId::Testnet,
                1,
                AccountCapabilities::KNOWN_MASK,
                account.canonical_ufvk.clone(),
            ),
            (NetworkId::Testnet, 0, 0, account.canonical_ufvk.clone()),
            (
                NetworkId::Testnet,
                0,
                AccountCapabilities::KNOWN_MASK,
                "invalid".to_owned(),
            ),
        ] {
            let candidate = haze_protocol::AccountExport::new(
                network,
                index,
                account.seed_fingerprint,
                ufvk,
                AccountCapabilities(capabilities),
            )
            .unwrap();
            assert!(
                account_display(&hex::encode(
                    Message::AccountExport(candidate).encode().unwrap()
                ))
                .is_err()
            );
        }
        let request = include_bytes!("../../../fixtures/native-vault/request.cbor");
        assert!(account_display(&hex::encode(request)).is_err());
        let mut trailing = ACCOUNT.to_vec();
        trailing.push(0);
        assert!(account_display(&hex::encode(trailing)).is_err());
    }
}
