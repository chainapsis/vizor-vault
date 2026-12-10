//! Bounded QR presentation, with no spending authorization or key access.

#[cfg(test)]
use crate::decode_hex;
use crate::{StableError, selected_network, serialize_json};
use qrcode::{Color, EcLevel, QrCode};
use serde::Serialize;
use vault_core::signing_account::SigningAccountContext;
use vault_protocol::{
    Message, NetworkId, RequestDigest, RequestId, ReviewHash, UrFragmentEncoder, UrMessageType,
    pq_keys::PqKeysResponse, pq_transparent::PqTransparentResponse,
    signing_round::SigningRoundResponse,
};
use zeroize::{Zeroize, Zeroizing};

// Presentation JSON is a local native/Dart contract, independent of the
// versionless QR body. Only the account receipt advances to schema 2 here.
const NATIVE_DISPLAY_SCHEMA_VERSION: u8 = 1;
const ACCOUNT_DISPLAY_SCHEMA_VERSION: u8 = 2;

pub(super) const MAX_ACCOUNT_BYTES: usize = 2 * 1024;
pub(super) const SPEND_RESPONSE_FRAGMENT_BYTES: usize = 600;
const ACCOUNT_DENSITY_FRAME_COUNTS: [usize; 3] = [2, 4, 8];
const MAX_ACCOUNT_FRAMES: usize = 8;
pub(super) const MAX_SIGNING_ROUND_RESPONSE_FRAMES: usize = 32;
pub(super) const MAX_SIGNING_ROUND_RESPONSE_BYTES: usize = 12_800;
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
    frames: Vec<QrFrame>,
    coarser_frames: [Vec<QrFrame>; 2],
    /// Present, and true, only when the QR carries Quantum storage keys (key 23),
    /// so an account QR without them keeps its exact display.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    quantum_storage: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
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

#[derive(Serialize)]
struct ReceiveAddressDisplay<'a> {
    ok: bool,
    kind: &'static str,
    network: &'static str,
    address: &'a str,
    frame: QrFrame,
}

pub(super) fn receive_address_display(
    address: &str,
    network: NetworkId,
) -> Result<Vec<u8>, StableError> {
    address_display("receiveAddress", address, network)
}

/// The same presentation for the post-quantum receive address, which has its own
/// kind so that it is never shown as the Orchard one.
pub(super) fn pq_receive_address_display(
    address: &str,
    network: NetworkId,
) -> Result<Vec<u8>, StableError> {
    address_display("pqReceiveAddress", address, network)
}

fn address_display(
    kind: &'static str,
    address: &str,
    network: NetworkId,
) -> Result<Vec<u8>, StableError> {
    let qr = QrCode::with_error_correction_level(address.as_bytes(), EcLevel::M)
        .map_err(|_| StableError::TransportLimit)?;
    let size = qr.width();
    if size > MAX_SIDE {
        return Err(StableError::TransportLimit);
    }
    serialize_json(&ReceiveAddressDisplay {
        ok: true,
        kind,
        network: match network {
            NetworkId::Mainnet => "mainnet",
            NetworkId::Testnet => "testnet",
        },
        address,
        frame: QrFrame {
            size,
            modules: qr
                .into_colors()
                .into_iter()
                .map(|color| if color == Color::Dark { '1' } else { '0' })
                .collect(),
        },
    })
}

impl Drop for QrFrame {
    fn drop(&mut self) {
        self.modules.zeroize();
    }
}

#[cfg(test)]
pub(crate) fn account_display(account_hex: &str) -> Result<Vec<u8>, StableError> {
    if account_hex.len() > MAX_ACCOUNT_BYTES * 2 {
        return Err(StableError::InputTooLarge);
    }
    let bytes = Zeroizing::new(decode_hex(account_hex)?);
    account_bytes_display(&bytes)
}

/// Renders one canonical typed account map for native QR presentation. The
/// canonical bytes stay outside Dart; callers receive bounded metadata and QR
/// modules only.
pub(super) fn account_bytes_display(bytes: &[u8]) -> Result<Vec<u8>, StableError> {
    if bytes.is_empty() || bytes.len() > MAX_ACCOUNT_BYTES {
        return Err(StableError::InputTooLarge);
    }
    let message =
        Message::decode_for_ur_type(UrMessageType::Account.as_str(), bytes).map_err(|error| {
            match error {
                vault_protocol::Error::UnsupportedMessageKind(_)
                | vault_protocol::Error::InvalidUrType => StableError::UnsupportedRequest,
                vault_protocol::Error::ResourceLimit => StableError::InputTooLarge,
                _ => StableError::InvalidAccount,
            }
        })?;
    let Message::AccountExport(account) = &message else {
        return Err(StableError::InvalidAccount);
    };
    SigningAccountContext::from_account_export(account).map_err(|_| StableError::InvalidAccount)?;
    account_message_display(&message, account, bytes)
}

fn account_message_display(
    message: &Message,
    account: &vault_protocol::AccountExport,
    bytes: &[u8],
) -> Result<Vec<u8>, StableError> {
    if account.network != selected_network() {
        return Err(StableError::WrongNetwork);
    }
    let canonical = Zeroizing::new(message.encode().map_err(|_| StableError::InvalidAccount)?);
    if account.account_index != 0 || canonical.as_slice() != bytes {
        return Err(StableError::InvalidAccount);
    }
    let [frames, medium_frames, coarse_frames] = account_density_frames(message, bytes.len())?;
    let display = AccountDisplay {
        ok: true,
        kind: "account",
        protocol_version: ACCOUNT_DISPLAY_SCHEMA_VERSION,
        network: match selected_network() {
            NetworkId::Mainnet => "mainnet",
            NetworkId::Testnet => "testnet",
        },
        account_index: account.account_index,
        frames,
        coarser_frames: [medium_frames, coarse_frames],
        quantum_storage: account.pq_keys.is_some(),
    };
    bounded_output(&display)
}

#[cfg(test)]
fn account_qr_frames(message: &Message) -> Result<Vec<QrFrame>, StableError> {
    let canonical_bytes = message
        .encode()
        .map_err(|_| StableError::InvalidAccount)?
        .len();
    let [frames, _, _] = account_density_frames(message, canonical_bytes)?;
    Ok(frames)
}

fn account_density_frames(
    message: &Message,
    canonical_bytes: usize,
) -> Result<[Vec<QrFrame>; 3], StableError> {
    if canonical_bytes == 0 || canonical_bytes > MAX_ACCOUNT_BYTES {
        return Err(StableError::InputTooLarge);
    }
    let frames_for = |frame_count| {
        let piece_size = canonical_bytes.div_ceil(frame_count);
        let encoder = UrFragmentEncoder::for_account_multipart(message, piece_size)
            .map_err(|_| StableError::TransportLimit)?;
        if encoder.fragment_count() != frame_count {
            return Err(StableError::TransportLimit);
        }
        qr_frames_from_encoder(encoder, MAX_ACCOUNT_FRAMES)
    };
    let [primary, medium, coarse] = ACCOUNT_DENSITY_FRAME_COUNTS;
    Ok([
        frames_for(primary)?,
        frames_for(medium)?,
        frames_for(coarse)?,
    ])
}

/// Draws a UR in uppercase, which a QR code stores in fewer modules. Scanners read it in
/// lowercase.
fn ur_qr_code(fragment: &str) -> Result<QrCode, StableError> {
    let text = Zeroizing::new(fragment.to_ascii_uppercase());
    QrCode::with_error_correction_level(text.as_bytes(), EcLevel::M)
        .map_err(|_| StableError::TransportLimit)
}

fn signing_round_qr_frame(fragment: &str) -> Result<SigningRoundQrFrame, StableError> {
    let qr = ur_qr_code(fragment)?;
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

/// One response's fragments of at most the given size.
type ResponseEncoder<'a> = &'a dyn Fn(usize) -> Result<UrFragmentEncoder, vault_protocol::Error>;

pub(crate) fn signing_round_response_geometry(
    response: &SigningRoundResponse,
) -> Result<SigningRoundResponseGeometry, StableError> {
    let canonical = response
        .encode_sensitive()
        .map_err(|_| StableError::TransportLimit)?;
    let canonical_bytes = canonical.len();
    drop(canonical);
    response_geometry(canonical_bytes, &|size| {
        UrFragmentEncoder::for_signing_round_response(response, size)
    })
}

/// Geometry of a post-quantum response, under the signing-round display limits.
pub(crate) fn pq_transparent_response_geometry(
    response: &PqTransparentResponse,
) -> Result<SigningRoundResponseGeometry, StableError> {
    let canonical_bytes = response
        .encode()
        .map_err(|_| StableError::TransportLimit)?
        .len();
    response_geometry(canonical_bytes, &|size| {
        UrFragmentEncoder::for_pq_transparent_response(response, size)
    })
}

/// Geometry of a response with public keys, under the same limits.
pub(crate) fn pq_keys_response_geometry(
    response: &PqKeysResponse,
) -> Result<SigningRoundResponseGeometry, StableError> {
    let canonical_bytes = response
        .encode()
        .map_err(|_| StableError::TransportLimit)?
        .len();
    response_geometry(canonical_bytes, &|size| {
        UrFragmentEncoder::for_pq_keys_response(response, size)
    })
}

fn response_geometry(
    canonical_bytes: usize,
    encoder: ResponseEncoder<'_>,
) -> Result<SigningRoundResponseGeometry, StableError> {
    let mut encoder =
        encoder(SPEND_RESPONSE_FRAGMENT_BYTES).map_err(|_| StableError::TransportLimit)?;
    let fragment_count = encoder.fragment_count();
    if fragment_count > MAX_SIGNING_ROUND_RESPONSE_FRAMES {
        return Err(StableError::TransportLimit);
    }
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
    if fragment_count > 1 {
        // The last repair frame has the longest sequence number, so none is larger.
        for _ in 1..fragment_count {
            drop(Zeroizing::new(
                encoder
                    .next_fragment()
                    .map_err(|_| StableError::TransportLimit)?,
            ));
        }
        let last = Zeroizing::new(
            encoder
                .next_fragment()
                .map_err(|_| StableError::TransportLimit)?,
        );
        max_side = max_side.max(signing_round_qr_frame(&last)?.side);
    }
    drop(encoder);
    // Diagnostic sum only. Round presentation retains one derived frame at a
    // time, unlike eager response families.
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
        protocol_version: NATIVE_DISPLAY_SCHEMA_VERSION,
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

/// Describes a post-quantum response as the one round of its own operation.
pub(crate) fn pq_response_display(
    request_id: RequestId,
    request_digest: RequestDigest,
    review: ReviewHash,
    geometry: SigningRoundResponseGeometry,
) -> Result<Zeroizing<Vec<u8>>, StableError> {
    let request_digest = hex::encode(request_digest.as_bytes());
    let display = SigningRoundResponseDisplay {
        ok: true,
        kind: "signingRoundResponse",
        protocol_version: NATIVE_DISPLAY_SCHEMA_VERSION,
        operation_id: hex::encode(request_id.as_bytes()),
        round_index: 0,
        round_digest: request_digest.clone(),
        aggregate_review_hash: hex::encode(review.as_bytes()),
        accepted_prefix_digest: request_digest,
        item_count: 1,
        canonical_bytes: geometry.canonical_bytes,
        frame_count: geometry.fragment_count,
        max_side: geometry.max_side,
    };
    let bytes = bounded_output_with_limit(&display, MAX_DISPLAY_BYTES)?;
    Ok(Zeroizing::new(bytes))
}

/// Maps an indexed display slot to its piece size, its cycle's length and the frame's
/// position from the encoder, without changing the primary cycle's indices or the
/// response handle. Equal-sized single cycles are omitted. Repair frames for the primary
/// cycle follow the cycles; the coarser ones have none, to stay within the unique
/// fragments that a receiver admits.
pub(crate) fn signing_round_response_slot(
    canonical_bytes: usize,
    mut index: usize,
) -> Option<(usize, usize, usize)> {
    let mut previous_count = 0;
    for piece_size in [SPEND_RESPONSE_FRAGMENT_BYTES, 200, 100] {
        let count = canonical_bytes.div_ceil(piece_size);
        if count > vault_protocol::MAX_FRAGMENT_COUNT as usize {
            break;
        }
        if count > previous_count {
            if index < count {
                return Some((piece_size, count, index));
            }
            index -= count;
            previous_count = count;
        }
    }
    let primary = canonical_bytes.div_ceil(SPEND_RESPONSE_FRAGMENT_BYTES);
    (primary > 1 && index < primary).then_some((
        SPEND_RESPONSE_FRAGMENT_BYTES,
        primary,
        primary + index,
    ))
}

pub(crate) fn signing_round_response_frame(
    response: &SigningRoundResponse,
    expected: SigningRoundResponseGeometry,
    index: usize,
) -> Result<SigningRoundQrFrame, StableError> {
    response_frame(expected, index, &|size| {
        UrFragmentEncoder::for_signing_round_response(response, size)
    })
}

pub(crate) fn pq_transparent_response_frame(
    response: &PqTransparentResponse,
    expected: SigningRoundResponseGeometry,
    index: usize,
) -> Result<SigningRoundQrFrame, StableError> {
    response_frame(expected, index, &|size| {
        UrFragmentEncoder::for_pq_transparent_response(response, size)
    })
}

pub(crate) fn pq_keys_response_frame(
    response: &PqKeysResponse,
    expected: SigningRoundResponseGeometry,
    index: usize,
) -> Result<SigningRoundQrFrame, StableError> {
    response_frame(expected, index, &|size| {
        UrFragmentEncoder::for_pq_keys_response(response, size)
    })
}

fn response_frame(
    expected: SigningRoundResponseGeometry,
    index: usize,
    encoder: ResponseEncoder<'_>,
) -> Result<SigningRoundQrFrame, StableError> {
    let (piece_size, count, index) = signing_round_response_slot(expected.canonical_bytes, index)
        .ok_or(StableError::InvalidInput)?;
    let mut encoder = encoder(piece_size).map_err(|_| StableError::TransportLimit)?;
    if encoder.fragment_count() != count {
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
            if piece_size == SPEND_RESPONSE_FRAGMENT_BYTES && frame.side > expected.max_side {
                return Err(StableError::TransportLimit);
            }
            return Ok(frame);
        }
    }
    Err(StableError::TransportLimit)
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
            let qr = ur_qr_code(&frame)?;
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
    use sha2::{Digest, Sha256};
    use vault_store::signing_round_capacity_fixture::{
        SigningRoundCapacityShape, signing_round_capacity_fixture,
    };
    use vault_store::{
        native_vault::VaultDraft, native_vault::WORD_COUNT, passphrase::NativePassphrase,
    };

    const ACCOUNT: &[u8] = include_bytes!("../../../fixtures/native-vault/account-export.cbor");

    fn public_account_message(network: NetworkId) -> Message {
        let mut words = [0; WORD_COUNT];
        words[23] = 102;
        let material = VaultDraft::restore_for_network(&words, network)
            .unwrap()
            .complete_restore()
            .unwrap();
        Message::AccountExport(material.account_export().unwrap())
    }

    #[test]
    fn response_slots_span_three_bounded_cycles() {
        let bytes = MAX_SIGNING_ROUND_RESPONSE_BYTES;
        for (start, size, count) in [(0, 600, 22), (22, 200, 64), (86, 100, 128)] {
            assert_eq!(
                signing_round_response_slot(bytes, start),
                Some((size, count, 0))
            );
            assert_eq!(
                signing_round_response_slot(bytes, start + count - 1),
                Some((size, count, count - 1))
            );
        }
        // Then repair frames for the first one.
        for index in 0..22 {
            assert_eq!(
                signing_round_response_slot(bytes, 214 + index),
                Some((600, 22, 22 + index))
            );
        }
        assert_eq!(signing_round_response_slot(bytes, 236), None);
        // A receiver admits all of them in one scan.
        const { assert!(236 <= vault_protocol::MAX_UNIQUE_FRAGMENTS) };

        // A single frame needs none. Its coarser cycles have 3 and 6 frames.
        assert_eq!(signing_round_response_slot(600, 0), Some((600, 1, 0)));
        assert_eq!(signing_round_response_slot(600, 9), Some((100, 6, 5)));
        assert_eq!(signing_round_response_slot(600, 10), None);
    }

    #[test]
    fn repair_frames_replace_any_one_missed_frame() {
        use std::time::Duration;
        use vault_protocol::{ReceiveStatus, UrReassembler};
        let response =
            signing_round_capacity_fixture(SigningRoundCapacityShape::WiderIndices).response;
        let geometry = signing_round_response_geometry(&response).unwrap();
        let mut encoder =
            UrFragmentEncoder::for_signing_round_response(&response, SPEND_RESPONSE_FRAGMENT_BYTES)
                .unwrap();
        let count = encoder.fragment_count();
        let frames: Vec<_> = (0..2 * count)
            .map(|_| encoder.next_fragment().unwrap())
            .collect();
        for missed in 0..count {
            let mut receiver = UrReassembler::new_for(UrMessageType::RoundResponse);
            let received = frames
                .iter()
                .enumerate()
                .filter(|(position, _)| *position != missed)
                .find_map(
                    |(position, frame)| match receiver.receive(frame, Duration::ZERO) {
                        Ok(ReceiveStatus::Complete(message)) => Some((position, message)),
                        other => {
                            assert!(matches!(other, Ok(ReceiveStatus::Incomplete { .. })));
                            None
                        }
                    },
                );
            let (position, message) = received.expect("complete without the missed frame");
            assert!(position >= count);
            assert_eq!(message.encode().unwrap(), response.encode().unwrap());
        }
        // Each is shown at its slot, no larger than the metadata says.
        let slots = (0..).take_while(|index| {
            signing_round_response_slot(geometry.canonical_bytes, *index).is_some()
        });
        let total = slots.count();
        for index in total - count..total {
            let frame = signing_round_response_frame(&response, geometry, index).unwrap();
            let drawn = signing_round_qr_frame(&frames[count + index - (total - count)]).unwrap();
            assert_eq!(*frame.modules, *drawn.modules);
        }
        assert!(signing_round_response_frame(&response, geometry, total).is_err());
    }

    #[test]
    fn response_frames_are_no_denser_than_400_bytes_in_lowercase() {
        let response =
            signing_round_capacity_fixture(SigningRoundCapacityShape::WiderIndices).response;
        let geometry = signing_round_response_geometry(&response).unwrap();
        let mut encoder = UrFragmentEncoder::for_signing_round_response(&response, 400).unwrap();
        let fragment = encoder.next_fragment().unwrap();
        let lowercase = QrCode::with_error_correction_level(&fragment, EcLevel::M).unwrap();
        assert!(geometry.max_side <= lowercase.width());
    }

    #[test]
    fn one_pq_signature_fits_the_response_display() {
        use vault_protocol::{
            AccountCommitment, RequestId,
            pq_transparent::{PQ_SIGNATURE_BYTES, PqInputSignature, PqTransparentRequest},
        };
        let request = PqTransparentRequest::new(
            RequestId::new([0xa5; 32]),
            NetworkId::Testnet,
            AccountCommitment::new([0x5a; 32]),
            &[1],
            &[&[1]],
        )
        .unwrap();
        // Byte values do not change the size of any part of a response.
        for byte in [0x00, 0xff] {
            let signature = PqInputSignature::new(0, &[byte; PQ_SIGNATURE_BYTES]).unwrap();
            let response = PqTransparentResponse::new(&request, vec![signature]).unwrap();
            let geometry = pq_transparent_response_geometry(&response).unwrap();
            assert_eq!(geometry.canonical_bytes, 7_890);
            assert_eq!(geometry.fragment_count, 14);
            assert!(geometry.canonical_bytes <= MAX_SIGNING_ROUND_RESPONSE_BYTES);
            assert!(geometry.fragment_count <= MAX_SIGNING_ROUND_RESPONSE_FRAMES);
            assert!(geometry.max_side > 0 && geometry.max_side <= MAX_SIDE);
            // Both coarser cycles remain available, then repair frames for the first.
            for (start, size, count) in [(0, 600, 14), (14, 200, 40), (54, 100, 79)] {
                assert_eq!(
                    signing_round_response_slot(geometry.canonical_bytes, start),
                    Some((size, count, 0))
                );
            }
            assert_eq!(
                signing_round_response_slot(geometry.canonical_bytes, 133),
                Some((600, 14, 14))
            );
            let last = pq_transparent_response_frame(&response, geometry, 146).unwrap();
            assert!(last.side <= geometry.max_side);
            assert!(pq_transparent_response_frame(&response, geometry, 147).is_err());
        }
    }

    #[test]
    fn signing_round_current_capacity_geometry_is_lazy_and_bounded() {
        for (shape, expected_bytes, expected_frames) in [
            (SigningRoundCapacityShape::LowIndices, 6_882, 12),
            (SigningRoundCapacityShape::HighIndices, 6_978, 12),
            (SigningRoundCapacityShape::WiderIndices, 7_266, 13),
        ] {
            let fixture = signing_round_capacity_fixture(shape);
            let geometry = signing_round_response_geometry(&fixture.response).unwrap();
            assert_eq!(geometry.canonical_bytes, expected_bytes);
            assert_eq!(geometry.fragment_count, expected_frames);
            assert!(geometry.fragment_count <= MAX_SIGNING_ROUND_RESPONSE_FRAMES);
            assert!(geometry.max_side <= MAX_SIDE);
            assert!(geometry.qr_payload_bytes <= geometry.fragment_count * MAX_SIDE * MAX_SIDE);

            let metadata = signing_round_response_display(&fixture.response, geometry).unwrap();
            let metadata: serde_json::Value = serde_json::from_slice(&metadata).unwrap();
            assert_eq!(
                metadata["frameCount"].as_u64(),
                Some(expected_frames as u64)
            );
            assert!(metadata.get("frames").is_none());

            let mut total_module_bytes = 0;
            for index in 0..geometry.fragment_count {
                let first =
                    signing_round_response_frame(&fixture.response, geometry, index).unwrap();
                let second =
                    signing_round_response_frame(&fixture.response, geometry, index).unwrap();
                assert_eq!(first.side, second.side);
                assert_eq!(first.modules.as_slice(), second.modules.as_slice());
                assert_eq!(first.modules.len(), first.side * first.side);
                total_module_bytes += first.modules.len();
                assert!(first.modules.iter().all(|byte| matches!(byte, b'0' | b'1')));
            }
            assert_eq!(
                geometry.qr_payload_bytes,
                total_module_bytes + geometry.fragment_count * std::mem::size_of::<QrFrame>()
            );
        }
    }

    #[test]
    fn selected_network_display_accepts_and_labels_derived_export() {
        let _process_owner = crate::global_c_abi_test_guard();
        let encoded = public_account_message(selected_network()).encode().unwrap();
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
    #[ignore = "writes public Orchard+Sapling+transparent account QR measurements"]
    fn export_public_account_qr_artifacts() {
        let output = std::path::PathBuf::from(
            std::env::var_os("VAULT_SAPLING_ACCOUNT_QR_ARTIFACT_DIRECTORY")
                .expect("VAULT_SAPLING_ACCOUNT_QR_ARTIFACT_DIRECTORY"),
        );
        std::fs::create_dir(&output).expect("artifact destination must be fresh");
        let mut measurements = Vec::new();

        for (name, network) in [
            ("mainnet", NetworkId::Mainnet),
            ("testnet", NetworkId::Testnet),
        ] {
            let message = public_account_message(network);
            let bytes = message.encode().unwrap();
            let Message::AccountExport(account) = &message else {
                unreachable!()
            };
            let levels = account_density_frames(&message, bytes.len()).unwrap();
            let qr_sides = levels
                .iter()
                .map(|frames| frames.iter().map(|frame| frame.size).collect::<Vec<_>>())
                .collect::<Vec<_>>();
            let maximum_side = qr_sides.iter().flatten().copied().max().unwrap();
            let piece_bytes = ACCOUNT_DENSITY_FRAME_COUNTS.map(|count| bytes.len().div_ceil(count));
            let [frames, medium_frames, coarse_frames] = levels;
            let display = bounded_output(&AccountDisplay {
                ok: true,
                kind: "account",
                protocol_version: ACCOUNT_DISPLAY_SCHEMA_VERSION,
                network: match network {
                    NetworkId::Mainnet => "mainnet",
                    NetworkId::Testnet => "testnet",
                },
                account_index: account.account_index,
                frames,
                coarser_frames: [medium_frames, coarse_frames],
                quantum_storage: false,
            })
            .unwrap();
            assert!(display.len() <= MAX_DISPLAY_BYTES);
            std::fs::write(output.join(format!("{name}-account.cbor")), &bytes).unwrap();
            std::fs::write(
                output.join(format!("{name}-account-display.json")),
                &display,
            )
            .unwrap();
            measurements.push(serde_json::json!({
                "name": name,
                "network": match network {
                    NetworkId::Mainnet => "mainnet",
                    NetworkId::Testnet => "testnet",
                },
                "canonicalUfvk": account.canonical_ufvk.as_str(),
                "canonicalCborHex": hex::encode(&bytes),
                "canonicalCborSha256": hex::encode(Sha256::digest(&bytes)),
                "canonicalBytes": bytes.len(),
                "displayBytes": display.len(),
                "frameCounts": ACCOUNT_DENSITY_FRAME_COUNTS,
                "pieceBytes": piece_bytes,
                "qrSides": qr_sides,
                "maximumSide": maximum_side,
            }));
        }

        std::fs::write(
            output.join("public-account-vectors.json"),
            serde_json::to_vec_pretty(&measurements).unwrap(),
        )
        .unwrap();
    }

    #[test]
    fn account_display_is_bounded_and_contains_exact_encoded_qr_modules() {
        let _process_owner = crate::global_c_abi_test_guard();
        let message = public_account_message(selected_network());
        let encoded = message.encode().unwrap();
        let display = account_display(&hex::encode(&encoded)).unwrap();
        assert!(display.len() <= MAX_DISPLAY_BYTES);
        let value: serde_json::Value = serde_json::from_slice(&display).unwrap();
        assert_eq!(value["kind"], "account");
        assert_eq!(value["protocolVersion"], 2);
        assert!(value.get("walletStartHeight").is_none());
        assert_eq!(
            value["network"],
            match selected_network() {
                NetworkId::Mainnet => "mainnet",
                NetworkId::Testnet => "testnet",
            },
        );
        let levels = std::iter::once(value["frames"].as_array().unwrap())
            .chain(
                value["coarserFrames"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .map(|frames| frames.as_array().unwrap()),
            )
            .collect::<Vec<_>>();
        for (level, (&expected_count, frames)) in
            ACCOUNT_DENSITY_FRAME_COUNTS.iter().zip(levels).enumerate()
        {
            assert_eq!(frames.len(), expected_count, "density {level}");
            let piece_size = encoded.len().div_ceil(expected_count);
            let mut encoder =
                UrFragmentEncoder::for_account_multipart(&message, piece_size).unwrap();
            assert_eq!(encoder.fragment_count(), expected_count);
            for frame in frames {
                let fragment = encoder.next_fragment().unwrap();
                let draw =
                    |text: &str| QrCode::with_error_correction_level(text, EcLevel::M).unwrap();
                let qr = draw(&fragment.to_ascii_uppercase());
                assert!(qr.width() < draw(&fragment).width());
                assert!(qr.width() <= MAX_SIDE);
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
    }

    #[test]
    fn account_frame_policy_uses_three_exact_bounded_density_cycles() {
        assert_eq!(SPEND_RESPONSE_FRAGMENT_BYTES, 600);
        assert_eq!(ACCOUNT_DENSITY_FRAME_COUNTS, [2, 4, 8]);
        assert_eq!(MAX_ACCOUNT_FRAMES, 8);

        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let message = public_account_message(network);
            let bytes = message.encode().unwrap();
            assert_eq!(
                hex::encode(Sha256::digest(&bytes)),
                match network {
                    NetworkId::Mainnet => {
                        "1b1dc05601fbd99528de5b8a779968ee8e36ed2ae033678ef8558179a609e2b9"
                    }
                    NetworkId::Testnet => {
                        "1f3a3f71eb50048c0ed641027d9b9a6d5d2924c3882122bf072605b16db43c4c"
                    }
                },
                "public Orchard+Sapling+transparent account vector changed",
            );
            let levels = account_density_frames(&message, bytes.len()).unwrap();
            for ((frames, expected_count), expected_side_order) in
                levels.iter().zip(ACCOUNT_DENSITY_FRAME_COUNTS).zip(0..)
            {
                assert_eq!(frames.len(), expected_count);
                assert!(frames.iter().all(|frame| {
                    frame.size <= MAX_SIDE && frame.modules.len() == frame.size * frame.size
                }));
                if expected_side_order > 0 {
                    assert!(frames[0].size < levels[expected_side_order - 1][0].size);
                }
            }
        }
    }

    /// Earlier versions sent a wallet-start height as key 22.
    #[test]
    fn the_account_has_the_id_it_had_with_a_start_height() {
        let former = Message::decode_for_ur_type(
            UrMessageType::Account.as_str(),
            include_bytes!(
                "../../../fixtures/sapling-viewing-account/mainnet-wallet-start-419200-account.cbor"
            ),
        )
        .unwrap();
        let current = public_account_message(NetworkId::Mainnet);
        assert_eq!(former.encode().unwrap(), current.encode().unwrap());
        let (Message::AccountExport(former), Message::AccountExport(current)) = (former, current)
        else {
            unreachable!()
        };
        assert_eq!(former.account_commitment, current.account_commitment);
    }

    #[test]
    fn the_longest_account_fits_all_density_cycles() {
        let _guard = crate::global_c_abi_test_guard();
        let Message::AccountExport(account) = public_account_message(NetworkId::Mainnet) else {
            unreachable!()
        };
        let account = account.with_display_name(Some("n".repeat(64))).unwrap();
        let message = Message::AccountExport(account.clone());
        let bytes = message.encode().unwrap();
        let [frames, medium_frames, coarse_frames] =
            account_density_frames(&message, bytes.len()).unwrap();
        let density_measurements = [&frames, &medium_frames, &coarse_frames]
            .into_iter()
            .zip(ACCOUNT_DENSITY_FRAME_COUNTS)
            .map(|(level, frame_count)| {
                serde_json::json!({
                    "pieceBytes": bytes.len().div_ceil(frame_count),
                    "frameCount": level.len(),
                    "qrMaxSide": level.iter().map(|frame| frame.size).max().unwrap(),
                })
            })
            .collect::<Vec<_>>();
        for (level, frame_count) in [&frames, &medium_frames, &coarse_frames]
            .into_iter()
            .zip(ACCOUNT_DENSITY_FRAME_COUNTS)
        {
            assert_eq!(level.len(), frame_count);
            assert!(level.iter().all(|frame| frame.size <= MAX_SIDE));
        }
        let display = bounded_output(&AccountDisplay {
            ok: true,
            kind: "account",
            protocol_version: ACCOUNT_DISPLAY_SCHEMA_VERSION,
            network: "mainnet",
            account_index: account.account_index,
            frames,
            coarser_frames: [medium_frames, coarse_frames],
            quantum_storage: false,
        })
        .unwrap();
        assert!(display.len() <= MAX_DISPLAY_BYTES);
        if let Some(output) = std::env::var_os("VAULT_MAX_ACCOUNT_DISPLAY_MEASUREMENT_PATH") {
            let artifact = serde_json::json!({
                "network": "mainnet",
                "displayNameBytes": 64,
                "canonicalCborHex": hex::encode(&bytes),
                "canonicalCborSha256": hex::encode(Sha256::digest(&bytes)),
                "canonicalBytes": bytes.len(),
                "densities": density_measurements,
                "displayJsonBytes": display.len(),
            });
            std::fs::write(output, serde_json::to_vec_pretty(&artifact).unwrap()).unwrap();
        }
    }

    fn with_keys(network: NetworkId, name: Option<String>, count: usize) -> Message {
        let Message::AccountExport(account) = public_account_message(network) else {
            unreachable!()
        };
        let keys = vault_protocol::pq_keys::AccountPqKeys::new(vec![[0x5a; 40]; count]).unwrap();
        Message::AccountExport(
            account
                .with_display_name(name)
                .unwrap()
                .with_pq_keys(Some(keys)),
        )
    }

    /// The most keys a decoder admits, after the longest name, still keep every
    /// density cycle within its frame count, side and display bounds.
    #[test]
    fn the_longest_account_with_quantum_storage_keys_fits_all_density_cycles() {
        let _guard = crate::global_c_abi_test_guard();
        for count in [
            usize::from(vault_protocol::pq_keys::ACCOUNT_QR_PQ_KEYS),
            vault_protocol::pq_keys::MAX_PQ_KEYS,
        ] {
            let message = with_keys(NetworkId::Testnet, Some("n".repeat(64)), count);
            let bytes = message.encode().unwrap();
            assert!(bytes.len() <= MAX_ACCOUNT_BYTES);
            let [frames, medium_frames, coarse_frames] =
                account_density_frames(&message, bytes.len()).unwrap();
            for (level, frame_count) in [&frames, &medium_frames, &coarse_frames]
                .into_iter()
                .zip(ACCOUNT_DENSITY_FRAME_COUNTS)
            {
                assert_eq!(level.len(), frame_count);
                assert!(level.iter().all(|frame| frame.size <= MAX_SIDE));
            }
            let display = bounded_output(&AccountDisplay {
                ok: true,
                kind: "account",
                protocol_version: ACCOUNT_DISPLAY_SCHEMA_VERSION,
                network: "testnet",
                account_index: 0,
                frames,
                coarser_frames: [medium_frames, coarse_frames],
                quantum_storage: true,
            })
            .unwrap();
            assert!(display.len() <= MAX_DISPLAY_BYTES);
        }
    }

    /// The display says that the QR carries keys from the QR itself.
    #[test]
    fn only_an_account_qr_with_keys_is_marked_as_carrying_them() {
        let _guard = crate::global_c_abi_test_guard();
        let network = selected_network();
        let without = public_account_message(network).encode().unwrap();
        let plain = account_bytes_display(&without).unwrap();
        assert!(plain.starts_with(b"{\"ok\":true,\"kind\":\"account\","));
        let plain: serde_json::Value = serde_json::from_slice(&plain).unwrap();
        assert!(plain.get("quantumStorage").is_none());
        let message = with_keys(network, None, 2);
        let bytes = message.encode().unwrap();
        let marked = account_bytes_display(&bytes).unwrap();
        assert!(marked.starts_with(b"{\"ok\":true,\"kind\":\"account\","));
        // Android accepts the purpose-6 display only with this exact ending.
        assert!(marked.ends_with(br#","quantumStorage":true}"#));
        assert!(
            !account_bytes_display(&without)
                .unwrap()
                .ends_with(br#"true}"#)
        );
        let marked: serde_json::Value = serde_json::from_slice(&marked).unwrap();
        assert_eq!(marked["quantumStorage"], true);
        // Every other field is that of the same QR's display.
        let frames = account_density_frames(&message, bytes.len()).unwrap();
        for (shown, expected) in marked["frames"].as_array().unwrap().iter().zip(&frames[0]) {
            assert_eq!(shown["size"], expected.size);
            assert_eq!(shown["modules"], expected.modules.as_str());
        }
        let mut stripped = marked.clone();
        stripped.as_object_mut().unwrap().remove("quantumStorage");
        assert_eq!(
            stripped.as_object().unwrap().keys().collect::<Vec<_>>(),
            plain.as_object().unwrap().keys().collect::<Vec<_>>()
        );
    }

    #[test]
    fn base_and_passphrase_accounts_keep_canonical_bytes_and_commitments_on_both_networks() {
        let passphrase = NativePassphrase::from_utf8("Café".as_bytes().to_vec().into()).unwrap();
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let mut words = [0; WORD_COUNT];
            words[23] = 102;
            let draft = VaultDraft::restore_for_network(&words, network).unwrap();

            let material = draft.complete_restore().unwrap();

            let base = material.account_export().unwrap();
            let hidden = material
                .account_export_with_passphrase(&passphrase)
                .unwrap();
            let messages = [Message::AccountExport(base), Message::AccountExport(hidden)];

            for message in messages {
                let before = message.encode().unwrap();
                let Message::AccountExport(account) = &message else {
                    unreachable!()
                };
                let before_commitment = account.account_commitment;
                assert_eq!(
                    Message::decode_for_ur_type(UrMessageType::Account.as_str(), &before)
                        .unwrap()
                        .encode()
                        .unwrap(),
                    before
                );
                assert_eq!(account_qr_frames(&message).unwrap().len(), 2);
                assert_eq!(message.encode().unwrap(), before);
                let Message::AccountExport(account) = &message else {
                    unreachable!()
                };
                let after_commitment = account.account_commitment;
                assert_eq!(after_commitment, before_commitment);
            }
        }
    }

    #[test]
    fn display_rejects_other_messages_networks_accounts_and_oversized_data() {
        let _process_owner = crate::global_c_abi_test_guard();
        assert!(account_display("").is_err());
        assert!(account_display(&"00".repeat(MAX_ACCOUNT_BYTES + 1)).is_err());
        let Message::AccountExport(account) =
            Message::decode_for_ur_type(UrMessageType::Account.as_str(), ACCOUNT).unwrap()
        else {
            panic!()
        };
        assert!(
            vault_protocol::AccountExport::new(
                selected_network(),
                1,
                account.seed_fingerprint,
                account.canonical_ufvk.clone(),
            )
            .is_err()
        );
        for (network, ufvk) in [
            (
                if selected_network() == NetworkId::Mainnet {
                    NetworkId::Testnet
                } else {
                    NetworkId::Mainnet
                },
                account.canonical_ufvk.clone(),
            ),
            (selected_network(), "invalid".to_owned()),
        ] {
            let candidate =
                vault_protocol::AccountExport::new(network, 0, account.seed_fingerprint, ufvk)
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
        assert!(matches!(
            account_display(&hex::encode(ACCOUNT)),
            Err(StableError::InvalidAccount) | Err(StableError::WrongNetwork)
        ));
    }
}
