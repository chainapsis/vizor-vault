//! Bounded QR presentation, with no spending authorization or key access.

use crate::{
    SigningProfile, StableError, decode_hex,
    native_api::{NativeDisplayBinding, ResponseAuthority},
    selected_network, serialize_json,
};
use qrcode::{Color, EcLevel, QrCode};
use serde::Serialize;
use vault_core::{
    AccountContext,
    spend_v2::{ReviewPoolV2, SignatureLocationV2},
    transparent_operation::TransparentOperationContext,
};
use vault_protocol::{
    AccountCapabilities, LINKED_TEX_SIGHASH_ALL, Message, NetworkId, PROTOCOL_VERSION, PoolId,
    UrFragmentEncoder, signing_round::SigningRoundResponse,
};
use zeroize::{Zeroize, Zeroizing};

const MAX_ACCOUNT_BYTES: usize = 1536;
const FRAGMENT_BYTES: usize = 256;
const MAX_FRAMES: usize = 6;
const SPEND_RESPONSE_FRAGMENT_BYTES: usize = 400;
const MAX_ACCOUNT_FRAMES: usize = 1;
const MAX_SPEND_RESPONSE_FRAMES: usize = 12;
pub(super) const MAX_SIGNING_ROUND_RESPONSE_FRAMES: usize = 32;
const MAX_TRANSPARENT_OPERATION_RESPONSE_FRAMES: usize = 12;
const MAX_SIDE: usize = 117;
pub(super) const MAX_DISPLAY_BYTES: usize = 96 * 1024;
pub(super) const MAX_SPEND_DISPLAY_BYTES: usize = 192 * 1024;
pub(super) const MAX_TRANSPARENT_OPERATION_DISPLAY_BYTES: usize = 192 * 1024;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct AccountDisplay {
    ok: bool,
    kind: &'static str,
    protocol_version: u8,
    network: &'static str,
    account_index: u32,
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
struct TexAccountExtensionDisplay {
    ok: bool,
    kind: &'static str,
    protocol_version: u8,
    profile: &'static str,
    network: &'static str,
    account_index: u32,
    ordinary_account_commitment: String,
    tex_context_commitment: String,
    capabilities: u32,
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
#[serde(rename_all = "camelCase")]
struct TransparentOperationResponseDisplay {
    ok: bool,
    kind: &'static str,
    protocol_version: u8,
    profile: &'static str,
    operation_id: String,
    account_commitment: String,
    context_commitment: String,
    operation_digest: String,
    review_hash: String,
    transaction_count: usize,
    frames: Vec<QrFrame>,
}

#[derive(Serialize)]
struct QrFrame {
    size: usize,
    modules: String,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct SigningRoundResponseGeometry {
    pub(crate) canonical_bytes: usize,
    pub(crate) fragment_count: usize,
    pub(crate) max_side: usize,
    pub(crate) qr_payload_bytes: usize,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct SigningRoundResponseDisplay {
    ok: bool,
    kind: &'static str,
    protocol_version: u8,
    operation_id: String,
    round_index: u32,
    round_digest: String,
    aggregate_review_hash: String,
    accepted_prefix_digest: String,
    item_count: usize,
    canonical_bytes: usize,
    frame_count: usize,
    max_side: usize,
}

pub(crate) struct SigningRoundQrFrame {
    pub(crate) side: usize,
    pub(crate) modules: Zeroizing<Vec<u8>>,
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
    AccountContext::from_ufvk(
        account.network,
        &account.canonical_ufvk,
        account.account_commitment,
    )
    .map_err(|_| StableError::InvalidAccount)?;
    account_message_display(&message, account, bytes.as_slice())
}

/// Native-only renderer for an authenticated kind-9 pairing envelope. The
/// canonical payload stays between Rust and the platform; callers receive only
/// bounded display metadata and QR modules.
pub(super) fn pairing_account_display(bytes: &[u8]) -> Result<Vec<u8>, StableError> {
    if bytes.is_empty() || bytes.len() > MAX_ACCOUNT_BYTES {
        return Err(StableError::InputTooLarge);
    }
    let message = Message::decode(bytes).map_err(|_| StableError::InvalidAccount)?;
    let Message::AccountPairingEnvelopeV1(envelope) = &message else {
        return Err(StableError::InvalidAccount);
    };
    if envelope.base_account.capabilities.0 & AccountCapabilities::SIGN_SHARED_SPEND_V2 == 0 {
        return Err(StableError::InvalidAccount);
    }
    AccountContext::from_pairing_envelope(envelope).map_err(|_| StableError::InvalidAccount)?;
    TransparentOperationContext::from_pairing(envelope).map_err(|_| StableError::InvalidAccount)?;
    account_message_display(&message, &envelope.base_account, bytes)
}

fn account_message_display(
    message: &Message,
    account: &vault_protocol::AccountExport,
    bytes: &[u8],
) -> Result<Vec<u8>, StableError> {
    if account.network != selected_network() {
        return Err(StableError::WrongNetwork);
    }
    if account.account_index != 0
        || account.capabilities.0 & AccountCapabilities::LEGACY_ORDINARY_MASK
            != AccountCapabilities::LEGACY_ORDINARY_MASK
        || Zeroizing::new(message.encode().map_err(|_| StableError::InvalidAccount)?).as_slice()
            != bytes
    {
        return Err(StableError::InvalidAccount);
    }
    let frames = account_qr_frames(message)?;
    let display = AccountDisplay {
        ok: true,
        kind: "account",
        protocol_version: PROTOCOL_VERSION,
        network: match selected_network() {
            NetworkId::Mainnet => "mainnet",
            NetworkId::Testnet => "testnet",
        },
        account_index: account.account_index,
        frames,
    };
    bounded_output(&display)
}

pub(crate) fn tex_account_extension_display(bytes: &[u8]) -> Result<Vec<u8>, StableError> {
    let message = Message::decode(bytes).map_err(|_| StableError::InvalidAccount)?;
    let Message::TexAccountExtension(extension) = &message else {
        return Err(StableError::InvalidAccount);
    };
    if extension.network != selected_network()
        || extension.account_index != 0
        || !extension
            .capabilities
            .supports(vault_protocol::TexCapabilities::SIGN_LINKED_TEX)
        || Zeroizing::new(message.encode().map_err(|_| StableError::InvalidAccount)?).as_slice()
            != bytes
    {
        return Err(StableError::InvalidAccount);
    }
    bounded_output(&TexAccountExtensionDisplay {
        ok: true,
        kind: "texAccountExtension",
        protocol_version: PROTOCOL_VERSION,
        profile: "linked_tex_v1",
        network: match extension.network {
            NetworkId::Mainnet => "mainnet",
            NetworkId::Testnet => "testnet",
        },
        account_index: extension.account_index,
        ordinary_account_commitment: hex::encode(extension.ordinary_account_commitment.0),
        tex_context_commitment: hex::encode(extension.tex_context_commitment.0),
        capabilities: extension.capabilities.0,
        frames: qr_frames(&message)?,
    })
}

fn qr_frames(message: &Message) -> Result<Vec<QrFrame>, StableError> {
    qr_frames_with(message, FRAGMENT_BYTES, MAX_FRAMES)
}

fn account_qr_frames(message: &Message) -> Result<Vec<QrFrame>, StableError> {
    qr_frames_with(message, SPEND_RESPONSE_FRAGMENT_BYTES, MAX_ACCOUNT_FRAMES)
}

fn spend_response_qr_frames(message: &Message) -> Result<Vec<QrFrame>, StableError> {
    qr_frames_with(
        message,
        SPEND_RESPONSE_FRAGMENT_BYTES,
        MAX_SPEND_RESPONSE_FRAMES,
    )
}

fn signing_round_encoder(
    response: &SigningRoundResponse,
) -> Result<UrFragmentEncoder, StableError> {
    let encoder =
        UrFragmentEncoder::for_signing_round_response(response, SPEND_RESPONSE_FRAGMENT_BYTES)
            .map_err(|_| StableError::TransportLimit)?;
    if encoder.fragment_count() > MAX_SIGNING_ROUND_RESPONSE_FRAMES {
        return Err(StableError::TransportLimit);
    }
    Ok(encoder)
}

fn signing_round_qr_frame(fragment: &str) -> Result<SigningRoundQrFrame, StableError> {
    let qr = QrCode::with_error_correction_level(fragment.as_bytes(), EcLevel::M)
        .map_err(|_| StableError::TransportLimit)?;
    let side = qr.width();
    if side > MAX_SIDE {
        return Err(StableError::TransportLimit);
    }
    let modules = qr
        .into_colors()
        .into_iter()
        .map(|color| if color == Color::Dark { b'1' } else { b'0' })
        .collect();
    Ok(SigningRoundQrFrame {
        side,
        modules: Zeroizing::new(modules),
    })
}

pub(crate) fn signing_round_response_geometry(
    response: &SigningRoundResponse,
) -> Result<SigningRoundResponseGeometry, StableError> {
    let canonical = response
        .encode_sensitive()
        .map_err(|_| StableError::TransportLimit)?;
    let canonical_bytes = canonical.len();
    drop(canonical);
    let mut encoder = signing_round_encoder(response)?;
    let fragment_count = encoder.fragment_count();
    let mut max_side = 0usize;
    let mut qr_payload_bytes = 0usize;
    for _ in 0..fragment_count {
        let fragment = Zeroizing::new(
            encoder
                .next_fragment()
                .map_err(|_| StableError::TransportLimit)?,
        );
        let frame = signing_round_qr_frame(&fragment)?;
        max_side = max_side.max(frame.side);
        qr_payload_bytes = qr_payload_bytes
            .checked_add(frame.modules.len())
            .and_then(|value| value.checked_add(std::mem::size_of::<QrFrame>()))
            .ok_or(StableError::TransportLimit)?;
        drop(frame);
        drop(fragment);
    }
    drop(encoder);
    // Diagnostic sum only. Round presentation retains one derived frame at a
    // time, unlike eager response families governed by MAX_SPEND_DISPLAY_BYTES.
    Ok(SigningRoundResponseGeometry {
        canonical_bytes,
        fragment_count,
        max_side,
        qr_payload_bytes,
    })
}

pub(crate) fn signing_round_response_display(
    response: &SigningRoundResponse,
    geometry: SigningRoundResponseGeometry,
) -> Result<Zeroizing<Vec<u8>>, StableError> {
    let display = SigningRoundResponseDisplay {
        ok: true,
        kind: "signingRoundResponse",
        protocol_version: PROTOCOL_VERSION,
        operation_id: hex::encode(response.operation_id().as_bytes()),
        round_index: response.round_index(),
        round_digest: hex::encode(response.round_digest().as_bytes()),
        aggregate_review_hash: hex::encode(response.aggregate_review_hash().as_bytes()),
        accepted_prefix_digest: hex::encode(response.accepted_prefix_digest().as_bytes()),
        item_count: response.children().len(),
        canonical_bytes: geometry.canonical_bytes,
        frame_count: geometry.fragment_count,
        max_side: geometry.max_side,
    };
    let bytes = bounded_output_with_limit(&display, MAX_DISPLAY_BYTES)?;
    Ok(Zeroizing::new(bytes))
}

pub(crate) fn signing_round_response_frame(
    response: &SigningRoundResponse,
    expected: SigningRoundResponseGeometry,
    index: usize,
) -> Result<SigningRoundQrFrame, StableError> {
    if index >= expected.fragment_count {
        return Err(StableError::InvalidInput);
    }
    let mut encoder = signing_round_encoder(response)?;
    if encoder.fragment_count() != expected.fragment_count {
        return Err(StableError::TransportLimit);
    }
    for current in 0..=index {
        let fragment = Zeroizing::new(
            encoder
                .next_fragment()
                .map_err(|_| StableError::TransportLimit)?,
        );
        if current == index {
            let frame = signing_round_qr_frame(&fragment)?;
            drop(fragment);
            drop(encoder);
            if frame.side > expected.max_side {
                return Err(StableError::TransportLimit);
            }
            return Ok(frame);
        }
        drop(fragment);
    }
    Err(StableError::TransportLimit)
}

pub(super) fn transparent_operation_response_shape_fits(
    signature_locations: &[&[SignatureLocationV2]],
) -> Result<bool, StableError> {
    Ok(
        transparent_operation_response_fragment_count(signature_locations)?
            <= MAX_TRANSPARENT_OPERATION_RESPONSE_FRAMES,
    )
}

fn transparent_operation_response_fragment_count(
    signature_locations: &[&[SignatureLocationV2]],
) -> Result<usize, StableError> {
    use vault_protocol::{
        AccountCommitment, ActionSignature, OperationContextCommitment, OperationDigest,
        RequestDigest, RequestId, ReviewHash, SigningResponse, TransparentOperationResponse,
    };

    let transactions = signature_locations
        .iter()
        .enumerate()
        .map(|(index, locations)| {
            let request_byte = u8::try_from(index)
                .ok()
                .and_then(|value| value.checked_add(1))
                .ok_or(StableError::TransportLimit)?;
            let signatures = locations
                .iter()
                .map(|location| {
                    let pool = match location.pool {
                        ReviewPoolV2::Transparent => PoolId::Transparent,
                        ReviewPoolV2::Orchard => PoolId::Orchard,
                        ReviewPoolV2::Ironwood => PoolId::Ironwood,
                        ReviewPoolV2::Sapling => return Err(StableError::TransportLimit),
                    };
                    Ok(ActionSignature {
                        pool,
                        action_index: location.action_index,
                        signature: [0; 64],
                    })
                })
                .collect::<Result<Vec<_>, StableError>>()?;
            SigningResponse::new(
                RequestId::new([request_byte; 32]),
                AccountCommitment::new([0x22; 32]),
                RequestDigest::new([request_byte + 10; 32]),
                ReviewHash::new([request_byte + 20; 32]),
                signatures,
            )
            .map_err(|_| StableError::TransportLimit)
        })
        .collect::<Result<Vec<_>, StableError>>()?;
    let response = TransparentOperationResponse::new(
        RequestId::new([0x31; 32]),
        AccountCommitment::new([0x22; 32]),
        OperationContextCommitment([0x32; 32]),
        OperationDigest([0x33; 32]),
        ReviewHash::new([0x34; 32]),
        transactions,
    )
    .map_err(|_| StableError::TransportLimit)?;
    let message = Message::TransparentOperationResponse(Box::new(response));
    let encoder = UrFragmentEncoder::new(&message, SPEND_RESPONSE_FRAGMENT_BYTES)
        .map_err(|_| StableError::TransportLimit)?;
    Ok(encoder.fragment_count())
}

fn transparent_operation_response_qr_frames(
    message: &Message,
) -> Result<Vec<QrFrame>, StableError> {
    qr_frames_with(
        message,
        SPEND_RESPONSE_FRAGMENT_BYTES,
        MAX_TRANSPARENT_OPERATION_RESPONSE_FRAMES,
    )
}

fn qr_frames_with(
    message: &Message,
    fragment_bytes: usize,
    max_frames: usize,
) -> Result<Vec<QrFrame>, StableError> {
    let encoder =
        UrFragmentEncoder::new(message, fragment_bytes).map_err(|_| StableError::TransportLimit)?;
    qr_frames_from_encoder(encoder, max_frames)
}

fn qr_frames_from_encoder(
    mut encoder: UrFragmentEncoder,
    max_frames: usize,
) -> Result<Vec<QrFrame>, StableError> {
    if encoder.fragment_count() > max_frames {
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
        NativeDisplayBinding::TransparentOperation(binding),
        Message::TransparentOperationResponse(response),
        SigningProfile::TransparentOperationV1,
    ) = (binding, &message, authority.profile)
    {
        if response.operation_digest.0 != binding.operation_digest
            || response.review_hash.as_bytes() != &binding.review_hash
            || response.transactions.len() != authority.action_count as usize
            || !(1..=2).contains(&response.transactions.len())
            || Zeroizing::new(message.encode().map_err(|_| StableError::InvalidInput)?).as_slice()
                != bytes
        {
            return Err(StableError::InvalidInput);
        }
        return bounded_output_with_limit(
            &TransparentOperationResponseDisplay {
                ok: true,
                kind: "transparentOperationResponse",
                protocol_version: PROTOCOL_VERSION,
                profile: "transparent_operation_v1",
                operation_id: hex::encode(response.operation_id.0),
                account_commitment: hex::encode(response.account_commitment.0),
                context_commitment: hex::encode(response.context_commitment.0),
                operation_digest: hex::encode(response.operation_digest.0),
                review_hash: hex::encode(response.review_hash.0),
                transaction_count: response.transactions.len(),
                frames: transparent_operation_response_qr_frames(&message)?,
            },
            MAX_TRANSPARENT_OPERATION_DISPLAY_BYTES,
        );
    }
    if let (
        NativeDisplayBinding::LinkedTex(binding),
        Message::LinkedTexResponse(response),
        SigningProfile::LinkedTexV1,
    ) = (binding, &message, authority.profile)
    {
        let signatures_match = authority.action_count == 2
            && response.funding.signatures.len() == 1
            && response.funding.signatures[0].pool == PoolId::Ironwood
            && Some(response.funding.signatures[0].action_index) == authority.linked_funding_index;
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
    let signature_matches_profile = response.signatures.len() == 1
        && response.signatures[0].pool == PoolId::Ironwood
        && match authority.profile {
            SigningProfile::Ordinary => response.signatures[0].action_index <= 1,
            SigningProfile::MultipleRecipientV1 => {
                (3..=5).contains(&authority.action_count)
                    && response.signatures[0].action_index < authority.action_count
            }
            SigningProfile::IndependentTransactionBatchV1
            | SigningProfile::LinkedTexV1
            | SigningProfile::TransparentOperationV1 => false,
        };
    if response.request_digest.as_bytes() != &binding.request_digest
        || response.review_hash.as_bytes() != &binding.review_hash
        || !signature_matches_profile
        || Zeroizing::new(message.encode().map_err(|_| StableError::InvalidInput)?).as_slice()
            != bytes
    {
        return Err(StableError::InvalidInput);
    }
    let display = SigningResponseDisplay {
        ok: true,
        kind: "signingResponse",
        protocol_version: PROTOCOL_VERSION,
        request_id: hex::encode(response.request_id.0),
        account_commitment: hex::encode(response.account_commitment.0),
        request_digest: hex::encode(response.request_digest.0),
        review_hash: hex::encode(response.review_hash.0),
        effect_hash: hex::encode(binding.effect_hash),
        frames: qr_frames(&message)?,
    };
    bounded_output(&display)
}

pub(super) fn spend_response_display(
    bytes: &[u8],
    binding: &crate::VaultSpendBinding,
    required: &[SignatureLocationV2],
) -> Result<Vec<u8>, StableError> {
    let message = Message::decode(bytes).map_err(|_| StableError::InvalidInput)?;
    let Message::SigningResponse(response) = &message else {
        return Err(StableError::InvalidInput);
    };
    let request_id = response.request_id.as_bytes();
    let account_commitment = response.account_commitment.as_bytes();
    let request_digest = response.request_digest.as_bytes();
    let review_hash = response.review_hash.as_bytes();
    let signatures = response.signatures.as_slice();
    let exact_signatures = signatures.len() == required.len()
        && signatures.iter().zip(required).all(|(actual, expected)| {
            let pool = match expected.pool {
                ReviewPoolV2::Orchard => PoolId::Orchard,
                ReviewPoolV2::Ironwood => PoolId::Ironwood,
                ReviewPoolV2::Transparent | ReviewPoolV2::Sapling => return false,
            };
            actual.pool == pool && actual.action_index == expected.action_index
        });
    if request_id != &binding.request_id
        || request_digest != &binding.request_digest
        || account_commitment != &binding.account_commitment
        || review_hash != &binding.review_hash
        || !exact_signatures
        || Zeroizing::new(message.encode().map_err(|_| StableError::InvalidInput)?).as_slice()
            != bytes
    {
        return Err(StableError::InvalidInput);
    }
    bounded_output_with_limit(
        &SigningResponseDisplay {
            ok: true,
            kind: "signingResponse",
            protocol_version: PROTOCOL_VERSION,
            request_id: hex::encode(request_id),
            account_commitment: hex::encode(account_commitment),
            request_digest: hex::encode(request_digest),
            review_hash: hex::encode(review_hash),
            effect_hash: hex::encode(binding.effect_hash),
            frames: spend_response_qr_frames(&message)?,
        },
        MAX_SPEND_DISPLAY_BYTES,
    )
}

fn bounded_output(display: &impl Serialize) -> Result<Vec<u8>, StableError> {
    bounded_output_with_limit(display, MAX_DISPLAY_BYTES)
}

fn bounded_output_with_limit(
    display: &impl Serialize,
    max_bytes: usize,
) -> Result<Vec<u8>, StableError> {
    let mut output = serialize_json(display)?;
    if output.len() > max_bytes {
        output.zeroize();
        return Err(StableError::TransportLimit);
    }
    Ok(output)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::native_api::{
        MAX_RESPONSE_DISPLAY_INPUT, MAX_TRANSPARENT_OPERATION_RESPONSE_DISPLAY_INPUT,
        VaultNativeToken, VaultNativeTransparentOperationBinding,
    };
    use vault_core::signing_round_capacity_fixture::{
        SigningRoundCapacityShape, signing_round_capacity_fixture,
    };
    use vault_core::{
        native_vault::{VaultDraft, WORD_COUNT},
        passphrase::NativePassphrase,
    };
    use vault_protocol::{
        AccountCommitment, ActionSignature, OperationContextCommitment, OperationDigest,
        RequestDigest, RequestId, ReviewHash, SigningResponse, TransparentOperationResponse,
    };

    const ACCOUNT: &[u8] = include_bytes!("../../../fixtures/native-vault/account-export.cbor");

    #[test]
    fn signing_round_capacity_geometry_is_lazy_and_exact_at_32_frames() {
        for (shape, expected_bytes) in [
            (SigningRoundCapacityShape::LowIndices, 12_651),
            (SigningRoundCapacityShape::HighIndices, 12_747),
        ] {
            let fixture = signing_round_capacity_fixture(shape);
            let geometry = signing_round_response_geometry(&fixture.response).unwrap();
            assert_eq!(geometry.canonical_bytes, expected_bytes);
            assert_eq!(geometry.fragment_count, MAX_SIGNING_ROUND_RESPONSE_FRAMES);
            assert!(geometry.max_side <= MAX_SIDE);
            assert!(geometry.qr_payload_bytes > MAX_SPEND_DISPLAY_BYTES);

            let metadata = signing_round_response_display(&fixture.response, geometry).unwrap();
            let metadata: serde_json::Value = serde_json::from_slice(&metadata).unwrap();
            assert_eq!(
                metadata["frameCount"].as_u64(),
                Some(MAX_SIGNING_ROUND_RESPONSE_FRAMES as u64)
            );
            assert!(metadata.get("frames").is_none());

            for index in 0..geometry.fragment_count {
                let first =
                    signing_round_response_frame(&fixture.response, geometry, index).unwrap();
                let second =
                    signing_round_response_frame(&fixture.response, geometry, index).unwrap();
                assert_eq!(first.side, second.side);
                assert_eq!(first.modules.as_slice(), second.modules.as_slice());
                assert_eq!(first.modules.len(), first.side * first.side);
                assert!(first.modules.iter().all(|byte| matches!(byte, b'0' | b'1')));
            }
        }

        let one_over = signing_round_capacity_fixture(SigningRoundCapacityShape::OneOver);
        assert!(matches!(
            signing_round_response_geometry(&one_over.response),
            Err(StableError::TransportLimit)
        ));
    }

    #[test]
    fn selected_network_display_accepts_and_labels_derived_export() {
        let mut words = [0; WORD_COUNT];
        words[23] = 102;
        let draft = VaultDraft::restore_for_network(&words, selected_network()).unwrap();
        let answers = Zeroizing::new(
            draft
                .confirmation_positions()
                .map(|position| words[position as usize]),
        );
        let export = draft
            .confirm(answers.as_slice())
            .unwrap()
            .account_export()
            .unwrap();
        for raw in [
            export.capabilities.0 | (1 << 31),
            1 << 31,
            AccountCapabilities::VERIFY_ORCHARD_RECEIVE | (1 << 31),
            AccountCapabilities::SIGN_IRONWOOD | (1 << 31),
        ] {
            let mut future = export.clone();
            future.capabilities = AccountCapabilities::new(raw).unwrap();
            let bytes = Message::AccountExport(future).encode().unwrap();
            let result = account_display(&hex::encode(bytes));
            if raw & AccountCapabilities::LEGACY_ORDINARY_MASK
                == AccountCapabilities::LEGACY_ORDINARY_MASK
            {
                result.unwrap();
            } else {
                assert!(matches!(result, Err(StableError::InvalidAccount)));
            }
        }
        let encoded = Message::AccountExport(export).encode().unwrap();
        let display = account_display(&hex::encode(encoded)).unwrap();
        let value: serde_json::Value = serde_json::from_slice(&display).unwrap();
        assert_eq!(
            value["network"],
            match selected_network() {
                NetworkId::Mainnet => "mainnet",
                NetworkId::Testnet => "testnet",
            }
        );
    }

    #[test]
    fn account_display_is_bounded_and_contains_exact_encoded_qr_modules() {
        let encoded = match selected_network() {
            NetworkId::Testnet => ACCOUNT.to_vec(),
            NetworkId::Mainnet => {
                assert!(matches!(
                    account_display(&hex::encode(ACCOUNT)),
                    Err(StableError::WrongNetwork)
                ));
                let mut words = [0; WORD_COUNT];
                words[23] = 102;
                let draft = VaultDraft::restore_for_network(&words, NetworkId::Mainnet).unwrap();
                let answers = Zeroizing::new(
                    draft
                        .confirmation_positions()
                        .map(|position| words[position as usize]),
                );
                Message::AccountExport(
                    draft
                        .confirm(answers.as_slice())
                        .unwrap()
                        .account_export()
                        .unwrap(),
                )
                .encode()
                .unwrap()
            }
        };
        let display = account_display(&hex::encode(&encoded)).unwrap();
        assert!(display.len() <= MAX_DISPLAY_BYTES);
        let value: serde_json::Value = serde_json::from_slice(&display).unwrap();
        assert_eq!(value["kind"], "account");
        assert_eq!(
            value["network"],
            match selected_network() {
                NetworkId::Mainnet => "mainnet",
                NetworkId::Testnet => "testnet",
            },
        );
        if selected_network() == NetworkId::Testnet {
            let frozen: serde_json::Value = serde_json::from_str(include_str!(
                "../../../app/test/fixtures/account-display.json"
            ))
            .unwrap();
            assert_eq!(
                value, frozen,
                "Flutter must render the current canonical public fixture"
            );
        }
        let message = Message::decode(&encoded).unwrap();
        let mut encoder = UrFragmentEncoder::new(&message, SPEND_RESPONSE_FRAGMENT_BYTES).unwrap();
        let frames = value["frames"].as_array().unwrap();
        assert_eq!(frames.len(), MAX_ACCOUNT_FRAMES);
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
    fn account_frame_policy_is_one_400_byte_frame_and_rejects_first_overflow() {
        assert_eq!(FRAGMENT_BYTES, 256);
        assert_eq!(MAX_FRAMES, 6);
        assert_eq!(SPEND_RESPONSE_FRAGMENT_BYTES, 400);
        assert_eq!(MAX_ACCOUNT_FRAMES, 1);

        let frozen = Message::decode(ACCOUNT).unwrap();
        assert_eq!(account_qr_frames(&frozen).unwrap().len(), 1);
        assert_eq!(qr_frames(&frozen).unwrap().len(), 2);

        let capabilities =
            AccountCapabilities::new(AccountCapabilities::LEGACY_ORDINARY_MASK).unwrap();
        let mut last_single = None;
        let mut first_overflow = None;
        for ufvk_bytes in 1..=vault_protocol::MAX_UFVK_BYTES {
            let account = vault_protocol::AccountExport::new(
                NetworkId::Testnet,
                0,
                vault_protocol::SeedFingerprint::new([0x42; 32]),
                "u".repeat(ufvk_bytes),
                capabilities,
            )
            .unwrap();
            let message = Message::AccountExport(account);
            if UrFragmentEncoder::new(&message, SPEND_RESPONSE_FRAGMENT_BYTES)
                .unwrap()
                .fragment_count()
                == 1
            {
                last_single = Some(message);
            } else {
                first_overflow = Some(message);
                break;
            }
        }
        let last_single = last_single.unwrap();
        let first_overflow = first_overflow.unwrap();
        assert_eq!(account_qr_frames(&last_single).unwrap().len(), 1);
        assert!(matches!(
            account_qr_frames(&first_overflow),
            Err(StableError::TransportLimit)
        ));
        assert!(qr_frames(&first_overflow).unwrap().len() > 1);
    }

    #[test]
    fn base_and_passphrase_accounts_keep_canonical_bytes_and_commitments_on_both_networks() {
        let passphrase = NativePassphrase::from_utf8("Café".as_bytes().to_vec().into()).unwrap();
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let mut words = [0; WORD_COUNT];
            words[23] = 102;
            let draft = VaultDraft::restore_for_network(&words, network).unwrap();
            let answers = Zeroizing::new(
                draft
                    .confirmation_positions()
                    .map(|position| words[position as usize]),
            );
            let material = draft.confirm(answers.as_slice()).unwrap();

            let base = material.account_export().unwrap();
            let hidden = material
                .account_export_with_passphrase(&passphrase)
                .unwrap();
            let paired = material.paired_account_export().unwrap();
            let paired_hidden = material
                .paired_account_export_with_passphrase(&passphrase)
                .unwrap();
            let messages = [
                Message::AccountExport(base),
                Message::AccountExport(hidden),
                Message::AccountPairingEnvelopeV1(Box::new(
                    material.account_pairing_envelope(paired).unwrap(),
                )),
                Message::AccountPairingEnvelopeV1(Box::new(
                    material
                        .account_pairing_envelope_with_passphrase(paired_hidden, &passphrase)
                        .unwrap(),
                )),
            ];

            for message in messages {
                let before = message.encode().unwrap();
                let before_commitment = match &message {
                    Message::AccountExport(account) => account.account_commitment,
                    Message::AccountPairingEnvelopeV1(envelope) => {
                        envelope.base_account.account_commitment
                    }
                    _ => unreachable!(),
                };
                assert_eq!(Message::decode(&before).unwrap().encode().unwrap(), before);
                assert_eq!(account_qr_frames(&message).unwrap().len(), 1);
                assert_eq!(message.encode().unwrap(), before);
                let after_commitment = match &message {
                    Message::AccountExport(account) => account.account_commitment,
                    Message::AccountPairingEnvelopeV1(envelope) => {
                        envelope.base_account.account_commitment
                    }
                    _ => unreachable!(),
                };
                assert_eq!(after_commitment, before_commitment);
            }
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
            let candidate = vault_protocol::AccountExport::new(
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

    #[test]
    fn maximum_transparent_operation_response_exceeding_twelve_frames_is_rejected() {
        fn member(request: u8, first_action: u32) -> SigningResponse {
            SigningResponse::new(
                RequestId::new([request; 32]),
                AccountCommitment::new([0x33; 32]),
                RequestDigest::new([request + 10; 32]),
                ReviewHash::new([request + 20; 32]),
                (first_action..first_action + 32)
                    .map(|action_index| ActionSignature {
                        pool: PoolId::Transparent,
                        action_index,
                        signature: [action_index as u8; 64],
                    })
                    .collect(),
            )
            .unwrap()
        }

        let operation_digest = [0x55; 32];
        let review_hash = [0x66; 32];
        let message = Message::TransparentOperationResponse(Box::new(
            TransparentOperationResponse::new(
                RequestId::new([0x11; 32]),
                AccountCommitment::new([0x33; 32]),
                OperationContextCommitment([0x44; 32]),
                OperationDigest(operation_digest),
                ReviewHash::new(review_hash),
                vec![member(0x21, 0), member(0x22, 32)],
            )
            .unwrap(),
        ));
        let encoded = message.encode().unwrap();
        assert_eq!(encoded.len(), 4_918);
        assert!(encoded.len() > MAX_RESPONSE_DISPLAY_INPUT);
        assert!(encoded.len() <= MAX_TRANSPARENT_OPERATION_RESPONSE_DISPLAY_INPUT);

        let first = (0..32)
            .map(|action_index| SignatureLocationV2 {
                pool: ReviewPoolV2::Transparent,
                action_index,
            })
            .collect::<Vec<_>>();
        let second = (32..64)
            .map(|action_index| SignatureLocationV2 {
                pool: ReviewPoolV2::Transparent,
                action_index,
            })
            .collect::<Vec<_>>();
        assert!(
            !transparent_operation_response_shape_fits(&[first.as_slice(), second.as_slice()])
                .unwrap()
        );
        assert!(matches!(
            signing_response_display(
                &encoded,
                &NativeDisplayBinding::TransparentOperation(
                    VaultNativeTransparentOperationBinding {
                        handle: VaultNativeToken { bytes: [0x77; 32] },
                        operation_digest,
                        review_hash,
                    },
                ),
                ResponseAuthority {
                    profile: SigningProfile::TransparentOperationV1,
                    action_count: 2,
                    linked_funding_index: None,
                },
            ),
            Err(StableError::TransportLimit)
        ));

        // The aggregate response keeps the existing twelve-frame presentation
        // budget even though its bounded native input can exceed 1,536 bytes.
        assert_eq!(FRAGMENT_BYTES, 256);
        assert_eq!(MAX_FRAMES, 6);
        assert_eq!(MAX_SPEND_RESPONSE_FRAMES, 12);
        assert_eq!(MAX_SIGNING_ROUND_RESPONSE_FRAMES, 32);
        assert_eq!(MAX_TRANSPARENT_OPERATION_RESPONSE_FRAMES, 12);
        assert_eq!(MAX_RESPONSE_DISPLAY_INPUT, 1_536);
        assert_eq!(MAX_TRANSPARENT_OPERATION_RESPONSE_DISPLAY_INPUT, 8 * 1_024);
        assert_eq!(MAX_SIDE, 117);
    }

    #[test]
    fn independent_bundle_response_budget_measures_complete_typed_shapes() {
        use vault_protocol::independent_spend_bundle::{
            IndependentSpendBundleDigest, IndependentSpendBundleId, IndependentSpendBundleResponse,
            IndependentSpendBundleResponseItem, IndependentSpendResponse,
        };

        // Public capacity fixtures with zero-filled signatures. They prove presentation
        // geometry only, not admission, transaction validity, or signing.
        fn response(
            members: usize,
            signatures: usize,
            high_indices: bool,
        ) -> IndependentSpendBundleResponse {
            let account = AccountCommitment([0x22; 32]);
            let items = (0..members)
                .map(|ordinal| {
                    let marker = u8::try_from(ordinal).unwrap() + 1;
                    let count = signatures / members + usize::from(ordinal < signatures % members);
                    let signatures = (0..count)
                        .map(|index| ActionSignature {
                            pool: if ordinal.is_multiple_of(2) {
                                PoolId::Orchard
                            } else {
                                PoolId::Ironwood
                            },
                            action_index: u32::try_from(index).unwrap()
                                + if high_indices { 24 } else { 0 },
                            signature: [0; 64],
                        })
                        .collect();
                    let child = IndependentSpendResponse::Signing(
                        SigningResponse::new(
                            RequestId([marker; 32]),
                            account,
                            RequestDigest([marker + 10; 32]),
                            ReviewHash([marker + 20; 32]),
                            signatures,
                        )
                        .unwrap(),
                    );
                    IndependentSpendBundleResponseItem {
                        ordinal: u32::try_from(ordinal).unwrap(),
                        response: child,
                    }
                })
                .collect();
            IndependentSpendBundleResponse::new(
                IndependentSpendBundleId([0x31; 32]),
                selected_network(),
                account,
                IndependentSpendBundleDigest([0x33; 32]),
                items,
            )
            .unwrap()
        }

        let mut measurements = Vec::new();
        let mut width_boundary = None;
        for members in 2usize..=4 {
            for high_indices in [false, true] {
                let mut last_fitting = None;
                for signatures in members..=vault_protocol::MAX_ACTION_SIGNATURES {
                    let response = response(members, signatures, high_indices);
                    let encoder = UrFragmentEncoder::for_independent_spend_bundle_response(
                        &response,
                        SPEND_RESPONSE_FRAGMENT_BYTES,
                    )
                    .unwrap();
                    if encoder.fragment_count() <= MAX_SPEND_RESPONSE_FRAMES {
                        last_fitting = Some((signatures, response.encode().unwrap().len()));
                    }
                    if !high_indices {
                        let high = response_for_high(&response);
                        let high_encoder =
                            UrFragmentEncoder::for_independent_spend_bundle_response(
                                &high,
                                SPEND_RESPONSE_FRAGMENT_BYTES,
                            )
                            .unwrap();
                        if encoder.fragment_count() == 12 && high_encoder.fragment_count() == 13 {
                            width_boundary = Some((response, high));
                        }
                    }
                }
                let (signatures, envelope_bytes) = last_fitting.unwrap();
                assert!(signatures < vault_protocol::MAX_ACTION_SIGNATURES);
                measurements.push(serde_json::json!({
                    "members": members,
                    "highIndices": high_indices,
                    "maxSignaturesWithin12Frames": signatures,
                    "envelopeBytes": envelope_bytes,
                }));
            }
        }

        fn response_for_high(
            response: &IndependentSpendBundleResponse,
        ) -> IndependentSpendBundleResponse {
            let mut value = response.clone();
            for item in &mut value.items {
                let IndependentSpendResponse::Signing(child) = &mut item.response;
                let signatures = &mut child.signatures;
                for signature in signatures {
                    signature.action_index += 24;
                }
            }
            value
        }

        let (low, high) = width_boundary.expect("exact indices must affect preapproval capacity");
        for (response, expected_count) in [(low, 12), (high, 13)] {
            let mut encoder = UrFragmentEncoder::for_independent_spend_bundle_response(
                &response,
                SPEND_RESPONSE_FRAGMENT_BYTES,
            )
            .unwrap();
            assert_eq!(encoder.fragment_count(), expected_count);
            let mut frames = Vec::with_capacity(expected_count);
            for _ in 0..expected_count {
                let text = Zeroizing::new(encoder.next_fragment().unwrap());
                let qr = QrCode::with_error_correction_level(text.as_bytes(), EcLevel::M).unwrap();
                assert!(qr.width() <= MAX_SIDE);
                frames.push(QrFrame {
                    size: qr.width(),
                    modules: qr
                        .into_colors()
                        .into_iter()
                        .map(|color| if color == Color::Dark { '1' } else { '0' })
                        .collect(),
                });
            }
            assert!(matches!(
                encoder.next_fragment(),
                Err(vault_protocol::Error::EncoderExhausted)
            ));
            let display = serde_json::json!({
                "ok": true,
                "kind": "independentSpendBundleResponse",
                "protocolVersion": PROTOCOL_VERSION,
                "bundleId": hex::encode(response.bundle_id.0),
                "accountCommitment": hex::encode(response.account_commitment.0),
                "bundleDigest": hex::encode(response.bundle_digest.0),
                "reviewHash": hex::encode([0x44; 32]),
                "itemCount": response.items.len(),
                "frames": frames,
            });
            assert!(serde_json::to_vec(&display).unwrap().len() <= MAX_SPEND_DISPLAY_BYTES);
        }
        println!(
            "bundle response capacity: {}",
            serde_json::to_string(&measurements).unwrap()
        );
    }

    #[test]
    fn transparent_response_projection_uses_exact_cbor_width_at_the_frame_boundary() {
        fn locations(count: usize, high_indices: bool) -> Vec<Vec<SignatureLocationV2>> {
            let mut members = vec![Vec::new(), Vec::new()];
            for ordinal in 0..count {
                let member = usize::from(ordinal >= 32);
                let local = ordinal % 32;
                let pool = match local % 3 {
                    0 => ReviewPoolV2::Transparent,
                    1 => ReviewPoolV2::Orchard,
                    _ => ReviewPoolV2::Ironwood,
                };
                members[member].push(SignatureLocationV2 {
                    pool,
                    action_index: u32::try_from(local / 3).unwrap()
                        + if high_indices { 24 } else { 0 },
                });
            }
            members.retain(|member| !member.is_empty());
            members
        }

        fn actual_fragment_count(locations: &[Vec<SignatureLocationV2>]) -> usize {
            let transactions = locations
                .iter()
                .enumerate()
                .map(|(index, member)| {
                    let request_byte = u8::try_from(index).unwrap() + 1;
                    SigningResponse::new(
                        RequestId::new([request_byte; 32]),
                        AccountCommitment::new([0x22; 32]),
                        RequestDigest::new([request_byte + 10; 32]),
                        ReviewHash::new([request_byte + 20; 32]),
                        member
                            .iter()
                            .map(|location| ActionSignature {
                                pool: match location.pool {
                                    ReviewPoolV2::Transparent => PoolId::Transparent,
                                    ReviewPoolV2::Orchard => PoolId::Orchard,
                                    ReviewPoolV2::Ironwood => PoolId::Ironwood,
                                    ReviewPoolV2::Sapling => unreachable!(),
                                },
                                action_index: location.action_index,
                                signature: [0; 64],
                            })
                            .collect(),
                    )
                    .unwrap()
                })
                .collect::<Vec<_>>();
            let message = Message::TransparentOperationResponse(Box::new(
                TransparentOperationResponse::new(
                    RequestId::new([0x31; 32]),
                    AccountCommitment::new([0x22; 32]),
                    OperationContextCommitment([0x32; 32]),
                    OperationDigest([0x33; 32]),
                    ReviewHash::new([0x34; 32]),
                    transactions,
                )
                .unwrap(),
            ));
            UrFragmentEncoder::new(&message, SPEND_RESPONSE_FRAGMENT_BYTES)
                .unwrap()
                .fragment_count()
        }

        let boundary = (1..=64)
            .find(|count| {
                let count = *count;
                let low = locations(count, false);
                let high = locations(count, true);
                let low_refs = low.iter().map(Vec::as_slice).collect::<Vec<_>>();
                let high_refs = high.iter().map(Vec::as_slice).collect::<Vec<_>>();
                let predicted_low =
                    transparent_operation_response_fragment_count(&low_refs).unwrap();
                let predicted_high =
                    transparent_operation_response_fragment_count(&high_refs).unwrap();
                assert_eq!(predicted_low, actual_fragment_count(&low));
                assert_eq!(predicted_high, actual_fragment_count(&high));
                predicted_low <= MAX_TRANSPARENT_OPERATION_RESPONSE_FRAMES
                    && predicted_high > MAX_TRANSPARENT_OPERATION_RESPONSE_FRAMES
            })
            .expect("an action-index CBOR width change must cross the twelve-frame boundary");
        assert_eq!(boundary, 62);
        let low = locations(boundary, false);
        let high = locations(boundary, true);
        let low_refs = low.iter().map(Vec::as_slice).collect::<Vec<_>>();
        let high_refs = high.iter().map(Vec::as_slice).collect::<Vec<_>>();
        assert_eq!(actual_fragment_count(&low), 12);
        assert_eq!(actual_fragment_count(&high), 13);
        assert!(transparent_operation_response_shape_fits(&low_refs).unwrap());
        assert!(!transparent_operation_response_shape_fits(&high_refs).unwrap());
    }
}
