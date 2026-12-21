//! Bounded QR presentation, with no spending authorization or key access.

#[cfg(test)]
use crate::decode_hex;
use crate::{StableError, selected_network, serialize_json};
use qrcode::{Color, EcLevel, QrCode};
use serde::Serialize;
use vault_core::signing_account::SigningAccountContext;
use vault_protocol::{
    Message, NetworkId, UrFragmentEncoder, UrMessageType, signing_round::SigningRoundResponse,
};
use zeroize::{Zeroize, Zeroizing};

// Presentation JSON is a local native/Dart contract, independent of the
// versionless QR body.
const NATIVE_DISPLAY_SCHEMA_VERSION: u8 = 1;
const ACCOUNT_DISPLAY_SCHEMA_VERSION: u8 = 1;

pub(super) const MAX_ACCOUNT_BYTES: usize = 2 * 1024;
pub(crate) use vault_protocol::ResponseLimit;
use vault_protocol::signing_limits::COARSER_PIECE_BYTES;
pub(crate) use vault_protocol::signing_limits::{
    MAX_RESPONSE_METADATA_BYTES, MAX_SIDE, ORDINARY_RESPONSE as SIGNING_ROUND_RESPONSE_LIMIT,
    PQ_RESPONSE as BONSAI_RESPONSE_LIMIT, RESPONSE_FRAGMENT_BYTES as SPEND_RESPONSE_FRAGMENT_BYTES,
};
const ACCOUNT_DENSITY_FRAME_COUNTS: [usize; 3] = [2, 4, 8];
const MAX_ACCOUNT_FRAMES: usize = 8;
pub(crate) const MAX_PLAYBACK_FRAMES: usize = {
    let coarse = vault_protocol::MAX_FRAGMENT_COUNT as usize;
    let primary = SIGNING_ROUND_RESPONSE_LIMIT.frames;
    let pq = BONSAI_RESPONSE_LIMIT.frames;
    let larger = if primary > pq { primary } else { pq };
    if larger > coarse { larger } else { coarse }
};
const _: () =
    assert!(MAX_PLAYBACK_FRAMES <= vault_protocol::MAX_SIGNING_RESPONSE_SOURCE_PARTS as usize);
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
pub(crate) struct QrFrame {
    size: usize,
    modules: String,
}

// Own the QR library's returned module allocation until its final use.
struct QrColors(Vec<Color>);

impl Drop for QrColors {
    fn drop(&mut self) {
        for index in 0..self.0.capacity() {
            // SAFETY: This guard exclusively owns the live Vec allocation.
            // Every slot through capacity is valid, aligned writable storage.
            // qrcode 0.14.1 Color is a Copy enum with no resources or Drop;
            // writing Light initializes spare slots and erases populated ones
            // without reading uninitialized values. Vec releases storage once
            // after this guard returns.
            unsafe { self.0.as_mut_ptr().add(index).write_volatile(Color::Light) };
        }
        std::sync::atomic::compiler_fence(std::sync::atomic::Ordering::SeqCst);
        #[cfg(all(test, any(target_arch = "aarch64", target_arch = "x86_64")))]
        tests::observe_colors(self.0.as_ptr(), self.0.capacity());
    }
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
    request_digest: String,
    aggregate_review_hash: String,
    item_count: usize,
    canonical_bytes: usize,
    frame_count: usize,
    max_side: usize,
    /// The schedule of the slots after the primary cycle. Native code and Dart only look
    /// slots up in it; Rust alone derives it.
    coarser_frame_counts: Vec<usize>,
    repair_frame_count: usize,
}

pub(crate) struct SigningRoundQrFrame {
    pub(crate) side: usize,
    pub(crate) modules: Zeroizing<Vec<u8>>,
}

/// My address: one disclosure with both receive addresses of the selected vault.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ReceiveAddressDisplay<'a> {
    ok: bool,
    kind: &'static str,
    network: &'static str,
    address: &'a str,
    frame: QrFrame,
    /// Kept apart so that it is never shown as the Orchard address.
    quantum_safe: QuantumSafeAddressDisplay<'a>,
}

#[derive(Serialize)]
struct QuantumSafeAddressDisplay<'a> {
    address: &'a str,
    frame: QrFrame,
}

pub(super) fn receive_address_display(
    address: &str,
    quantum_safe: &str,
    network: NetworkId,
) -> Result<Vec<u8>, StableError> {
    serialize_json(&ReceiveAddressDisplay {
        ok: true,
        kind: "receiveAddress",
        network: match network {
            NetworkId::Mainnet => "mainnet",
            NetworkId::Testnet => "testnet",
        },
        address,
        frame: address_frame(address)?,
        quantum_safe: QuantumSafeAddressDisplay {
            address: quantum_safe,
            frame: address_frame(quantum_safe)?,
        },
    })
}

fn address_frame(address: &str) -> Result<QrFrame, StableError> {
    let qr = QrCode::with_error_correction_level(address.as_bytes(), EcLevel::M)
        .map_err(|_| StableError::TransportLimit)?;
    let size = qr.width();
    let colors = QrColors(qr.into_colors());
    if size > MAX_SIDE {
        return Err(StableError::TransportLimit);
    }
    Ok(QrFrame {
        size,
        modules: colors
            .0
            .iter()
            .map(|color| if *color == Color::Dark { '1' } else { '0' })
            .collect(),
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
    account_bytes_display_for_network(bytes, selected_network())
}

fn account_bytes_display_for_network(
    bytes: &[u8],
    network: NetworkId,
) -> Result<Vec<u8>, StableError> {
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
    let account_index = SigningAccountContext::from_account_export(account)
        .map_err(|_| StableError::InvalidAccount)?
        .account_context()
        .account_index()
        .value();
    let quantum_storage = account.pq_keys.is_some();
    if account.network != network {
        return Err(StableError::WrongNetwork);
    }
    let canonical = message
        .encode_sensitive()
        .map_err(|_| StableError::InvalidAccount)?;
    if canonical.as_slice() != bytes {
        return Err(StableError::InvalidAccount);
    }
    let [frames, medium_frames, coarse_frames] = account_density_frames(&message, bytes.len())?;
    let display = AccountDisplay {
        ok: true,
        kind: "account",
        protocol_version: ACCOUNT_DISPLAY_SCHEMA_VERSION,
        network: match network {
            NetworkId::Mainnet => "mainnet",
            NetworkId::Testnet => "testnet",
        },
        account_index,
        frames,
        coarser_frames: [medium_frames, coarse_frames],
        quantum_storage,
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

/// Encodes raw Mode B binary `QRFrame` bytes in explicit ISO 18004 Byte mode (`EcLevel::M`)
/// sized up to `MAX_SIDE` (QR Version 25, 117x117 modules).
fn binary_qr_bits(raw_bytes: &[u8]) -> Result<qrcode::bits::Bits, StableError> {
    if raw_bytes.is_empty() {
        return Err(StableError::InvalidInput);
    }
    let max_version =
        i16::try_from((MAX_SIDE - 17) / 4).map_err(|_| StableError::TransportLimit)?;
    for version in 1..=max_version {
        let mut bits = qrcode::bits::Bits::new(qrcode::Version::Normal(version));
        let header_bits = if version < 10 { 12 } else { 20 };
        let needed = raw_bytes
            .len()
            .checked_mul(8)
            .and_then(|n| n.checked_add(header_bits))
            .ok_or(StableError::TransportLimit)?;
        if bits.max_len(EcLevel::M).is_ok_and(|cap| needed <= cap) {
            bits.push_byte_data(raw_bytes)
                .map_err(|_| StableError::TransportLimit)?;
            bits.push_terminator(EcLevel::M)
                .map_err(|_| StableError::TransportLimit)?;
            return Ok(bits);
        }
    }
    Err(StableError::TransportLimit)
}

/// Renders raw Mode B binary `QRFrame` bytes into an ISO 18004 Byte-mode `QrCode` at `EcLevel::M`.
#[allow(dead_code)]
pub(crate) fn binary_qr_code(raw_bytes: &[u8]) -> Result<QrCode, StableError> {
    let bits = binary_qr_bits(raw_bytes)?;
    QrCode::with_bits(bits, EcLevel::M).map_err(|_| StableError::TransportLimit)
}

/// Computes the QR module side length for raw Mode B binary `QRFrame` bytes without
/// constructing the module matrix.
#[allow(dead_code)]
pub(crate) fn binary_qr_side(raw_bytes: &[u8]) -> Result<usize, StableError> {
    let bits = binary_qr_bits(raw_bytes)?;
    let width = bits.version().width();
    drop(Zeroizing::new(bits.into_bytes()));
    usize::try_from(width)
        .ok()
        .filter(|side| (21..=MAX_SIDE).contains(side))
        .ok_or(StableError::TransportLimit)
}

/// Renders one raw binary `QRFrame` into the packed bit-matrix representation used by native playback.
#[allow(dead_code)]
pub(crate) fn binary_signing_round_qr_frame(
    raw_frame: &[u8],
) -> Result<SigningRoundQrFrame, StableError> {
    let qr = binary_qr_code(raw_frame)?;
    let side = qr.width();
    let colors = QrColors(qr.into_colors());
    if side > MAX_SIDE {
        return Err(StableError::TransportLimit);
    }
    let mut modules = Zeroizing::new(vec![0; (side * side).div_ceil(8)]);
    for (index, color) in colors.0.iter().enumerate() {
        if *color == Color::Dark {
            modules[index / 8] |= 0x80 >> (index % 8);
        }
    }
    Ok(SigningRoundQrFrame { side, modules })
}

/// Renders an account export as Mode B binary QR frames for a target frame count.
#[allow(dead_code)]
pub(crate) fn binary_account_frames(
    message: &Message,
    frame_count: usize,
) -> Result<Vec<QrFrame>, StableError> {
    if frame_count == 0 || frame_count > MAX_ACCOUNT_FRAMES {
        return Err(StableError::TransportLimit);
    }
    let body =
        vault_protocol::encode_message_proto(message).map_err(|_| StableError::InvalidAccount)?;
    let piece_size = body.len().div_ceil(frame_count);
    let mut encoder = vault_protocol::BinaryQrEncoder::for_account_multipart(message, piece_size)
        .map_err(|_| StableError::TransportLimit)?;
    if encoder.fragment_count() != frame_count {
        return Err(StableError::TransportLimit);
    }
    (0..encoder.fragment_count())
        .map(|_| {
            let raw = encoder
                .next_fragment_bytes()
                .map_err(|_| StableError::TransportLimit)?;
            let qr = binary_qr_code(&raw)?;
            let size = qr.width();
            let colors = QrColors(qr.into_colors());
            if size > MAX_SIDE {
                return Err(StableError::TransportLimit);
            }
            Ok(QrFrame {
                size,
                modules: colors
                    .0
                    .iter()
                    .map(|color| if *color == Color::Dark { '1' } else { '0' })
                    .collect(),
            })
        })
        .collect()
}

// Use exactly the version selection used by QrCode::with_error_correction_level.
// This accounts for mixed numeric/alphanumeric segments without constructing
// error correction blocks, masking candidates or any module matrix.
fn response_side(fragment: &str) -> Result<usize, StableError> {
    let text = Zeroizing::new(fragment.to_ascii_uppercase());
    let bits = qrcode::bits::encode_auto(text.as_bytes(), EcLevel::M)
        .map_err(|_| StableError::TransportLimit)?;
    let width = bits.version().width();
    drop(Zeroizing::new(bits.into_bytes()));
    usize::try_from(width)
        .ok()
        .filter(|side| (21..=MAX_SIDE).contains(side))
        .ok_or(StableError::TransportLimit)
}

fn signing_round_qr_frame(fragment: &str) -> Result<SigningRoundQrFrame, StableError> {
    let qr = ur_qr_code(fragment)?;
    let side = qr.width();
    let colors = QrColors(qr.into_colors());
    if side > MAX_SIDE {
        return Err(StableError::TransportLimit);
    }
    let mut modules = Zeroizing::new(vec![0; (side * side).div_ceil(8)]);
    for (index, color) in colors.0.iter().enumerate() {
        if *color == Color::Dark {
            modules[index / 8] |= 0x80 >> (index % 8);
        }
    }
    Ok(SigningRoundQrFrame { side, modules })
}

/// Scoped to one immutable response. The encoder owns a zeroizing CBOR
/// payload. Replacing the density drops it, and no matrix is retained.
pub(crate) struct ResponseEncoder {
    piece_size: usize,
    encoder: UrFragmentEncoder,
    repair: Zeroizing<Vec<u32>>,
}

impl ResponseEncoder {
    pub(crate) fn new(
        response: &SigningRoundResponse,
        canonical_bytes: usize,
        piece_size: usize,
    ) -> Result<Self, StableError> {
        let encoder = UrFragmentEncoder::for_signing_round_response(response, piece_size)
            .map_err(|_| StableError::TransportLimit)?;
        let repair = if piece_size == SPEND_RESPONSE_FRAGMENT_BYTES {
            encoder
                .repair_tail(ResponseSchedule::new(canonical_bytes)?.repair_budget())
                .map_err(|_| StableError::TransportLimit)?
        } else {
            Vec::new()
        };
        Ok(Self {
            piece_size,
            encoder,
            repair: Zeroizing::new(repair),
        })
    }

    pub(crate) fn geometry(
        &self,
        canonical_bytes: usize,
        limit: ResponseLimit,
    ) -> Result<SigningRoundResponseGeometry, StableError> {
        if canonical_bytes > limit.bytes || self.piece_size != SPEND_RESPONSE_FRAGMENT_BYTES {
            return Err(StableError::TransportLimit);
        }
        let encoder = &self.encoder;
        let fragment_count = encoder.fragment_count();
        if fragment_count > limit.frames {
            return Err(StableError::TransportLimit);
        }
        let mut max_side = 0usize;
        let mut qr_payload_bytes = 0usize;
        for sequence in 1..=fragment_count {
            let fragment = Zeroizing::new(
                encoder
                    .fragment_with_sequence(sequence as u32)
                    .map_err(|_| StableError::TransportLimit)?,
            );
            let side = response_side(&fragment)?;
            max_side = max_side.max(side);
            qr_payload_bytes = qr_payload_bytes
                .checked_add((side * side).div_ceil(8))
                .and_then(|value| value.checked_add(std::mem::size_of::<QrFrame>()))
                .ok_or(StableError::TransportLimit)?;
        }
        // A repair frame's text grows only with its sequence number, so the one with the largest
        // is the widest that playback shows.
        let widest = self
            .repair
            .iter()
            .copied()
            .max()
            .filter(|sequence| *sequence as usize > fragment_count);
        if let Some(sequence) = widest {
            let fragment = Zeroizing::new(
                encoder
                    .fragment_with_sequence(sequence)
                    .map_err(|_| StableError::TransportLimit)?,
            );
            max_side = max_side.max(response_side(&fragment)?);
        }
        // Diagnostic sum only. Round presentation retains one derived frame at a
        // time, unlike eager response families.
        Ok(SigningRoundResponseGeometry {
            canonical_bytes,
            fragment_count,
            max_side,
            qr_payload_bytes,
        })
    }
}

#[cfg(test)]
fn signing_round_response_geometry(
    response: &SigningRoundResponse,
) -> Result<SigningRoundResponseGeometry, StableError> {
    let size = response
        .encode_sensitive()
        .map_err(|_| StableError::TransportLimit)?
        .len();
    ResponseEncoder::new(response, size, SPEND_RESPONSE_FRAGMENT_BYTES)?
        .geometry(size, response.limit())
}

pub(crate) fn signing_round_response_display(
    response: &SigningRoundResponse,
    geometry: SigningRoundResponseGeometry,
) -> Result<Zeroizing<Vec<u8>>, StableError> {
    let schedule = ResponseSchedule::new(geometry.canonical_bytes)?;
    let display = SigningRoundResponseDisplay {
        ok: true,
        kind: "signingRoundResponse",
        protocol_version: NATIVE_DISPLAY_SCHEMA_VERSION,
        operation_id: hex::encode(response.operation_id().as_bytes()),
        request_digest: hex::encode(response.round_digest().as_bytes()),
        aggregate_review_hash: hex::encode(response.aggregate_review_hash().as_bytes()),
        item_count: response.children().len(),
        canonical_bytes: geometry.canonical_bytes,
        frame_count: geometry.fragment_count,
        max_side: geometry.max_side,
        coarser_frame_counts: schedule.coarser_frame_counts().collect(),
        repair_frame_count: schedule.repair_frame_count(),
    };
    let bytes = bounded_output_with_limit(&display, MAX_RESPONSE_METADATA_BYTES)?;
    Ok(Zeroizing::new(bytes))
}

/// Which frame each display slot of a response shows: the primary cycle, the coarser
/// cycles, then the primary playback's repair tail. It follows from the canonical size
/// alone. Rust derives it here once; the metadata carries the coarser cycle lengths and the
/// tail length, so Dart only looks slots up and native code passes them on.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct ResponseSchedule {
    primary: usize,
    /// Piece size and frame count of each coarser cycle, in display order.
    coarser: [(usize, usize); COARSER_PIECE_BYTES.len()],
    coarser_len: usize,
    repair_budget: usize,
    repair_frames: usize,
}

impl ResponseSchedule {
    /// Charge every offered cycle, even when only the primary plays. The
    /// protocol accounts for repeated originals and unique repairs together.
    pub(crate) fn new(canonical_bytes: usize) -> Result<Self, StableError> {
        let primary = canonical_bytes.div_ceil(SPEND_RESPONSE_FRAGMENT_BYTES);
        let (mut coarser, mut coarser_len, mut previous) =
            ([(0, 0); COARSER_PIECE_BYTES.len()], 0, primary);
        for piece_size in COARSER_PIECE_BYTES {
            let count = canonical_bytes.div_ceil(piece_size);
            if count > vault_protocol::MAX_FRAGMENT_COUNT as usize {
                break;
            }
            if count > previous {
                coarser[coarser_len] = (piece_size, count);
                coarser_len += 1;
                previous = count;
            }
        }
        let counts = coarser.map(|(_, count)| count);
        let repair_budget =
            vault_protocol::signing_response_repair_budget(primary, &counts[..coarser_len])
                .map_err(|_| StableError::TransportLimit)?;
        Ok(Self {
            primary,
            coarser,
            coarser_len,
            repair_budget,
            repair_frames: vault_protocol::repair_tail_len(primary, repair_budget),
        })
    }

    pub(crate) fn coarser_frame_counts(&self) -> impl Iterator<Item = usize> + '_ {
        self.coarser[..self.coarser_len]
            .iter()
            .map(|(_, count)| *count)
    }

    pub(crate) const fn repair_frame_count(&self) -> usize {
        self.repair_frames
    }

    /// The unique repair frames that the primary playback may show.
    const fn repair_budget(&self) -> usize {
        self.repair_budget
    }

    /// Maps an indexed display slot to its piece size, its cycle's length and the frame's
    /// position in that cycle's playback, without changing the primary cycle's indices or the
    /// response handle. The primary playback continues after the cycles with the encoder's
    /// repair tail, at positions from the primary frame count; the coarser cycles have none.
    pub(crate) fn slot(&self, mut index: usize) -> Option<(usize, usize, usize)> {
        let cycles = std::iter::once((SPEND_RESPONSE_FRAGMENT_BYTES, self.primary))
            .chain(self.coarser[..self.coarser_len].iter().copied());
        for (piece_size, count) in cycles {
            if index < count {
                return Some((piece_size, count, index));
            }
            index -= count;
        }
        (index < self.repair_frames).then_some((
            SPEND_RESPONSE_FRAGMENT_BYTES,
            self.primary,
            self.primary + index,
        ))
    }
}

pub(crate) fn signing_round_response_slot(
    canonical_bytes: usize,
    index: usize,
) -> Option<(usize, usize, usize)> {
    ResponseSchedule::new(canonical_bytes).ok()?.slot(index)
}

#[cfg(test)]
fn signing_round_response_frame(
    response: &SigningRoundResponse,
    expected: SigningRoundResponseGeometry,
    index: usize,
) -> Result<SigningRoundQrFrame, StableError> {
    ResponseEncoder::frame(&std::sync::Mutex::new(None), response, expected, index)
}

impl ResponseEncoder {
    pub(crate) fn frame(
        cache: &std::sync::Mutex<Option<Self>>,
        response: &SigningRoundResponse,
        expected: SigningRoundResponseGeometry,
        index: usize,
    ) -> Result<SigningRoundQrFrame, StableError> {
        let schedule = ResponseSchedule::new(expected.canonical_bytes)?;
        let (piece_size, count, position) =
            schedule.slot(index).ok_or(StableError::InvalidInput)?;
        let mut cached = cache.lock().map_err(|_| StableError::TransportLimit)?;
        if cached
            .as_ref()
            .is_none_or(|entry| entry.piece_size != piece_size)
        {
            *cached = None;
            *cached = Some(Self::new(response, expected.canonical_bytes, piece_size)?);
        }
        let entry = cached.as_ref().ok_or(StableError::TransportLimit)?;
        let encoder = &entry.encoder;
        if encoder.fragment_count() != count {
            return Err(StableError::TransportLimit);
        }
        let sequence = match position.checked_sub(count) {
            None => u32::try_from(position + 1).map_err(|_| StableError::TransportLimit)?,
            Some(repair) => *entry
                .repair
                .get(repair)
                .ok_or(StableError::TransportLimit)?,
        };
        let fragment = Zeroizing::new(
            encoder
                .fragment_with_sequence(sequence)
                .map_err(|_| StableError::TransportLimit)?,
        );
        drop(cached);
        let frame = signing_round_qr_frame(&fragment)?;
        if piece_size == SPEND_RESPONSE_FRAGMENT_BYTES && frame.side > expected.max_side {
            return Err(StableError::TransportLimit);
        }
        Ok(frame)
    }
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
            let colors = QrColors(qr.into_colors());
            if size > MAX_SIDE {
                return Err(StableError::TransportLimit);
            }
            Ok(QrFrame {
                size,
                modules: colors
                    .0
                    .iter()
                    .map(|color| if *color == Color::Dark { '1' } else { '0' })
                    .collect(),
            })
        })
        .collect()
}

fn bounded_output(display: &impl Serialize) -> Result<Vec<u8>, StableError> {
    bounded_output_with_limit(display, MAX_DISPLAY_BYTES)
}

// A fixed-capacity display writer owns partial JSON until it transfers the
// successful output. A limit/error cannot grow or abandon an earlier buffer.
struct DisplayJsonWriter {
    bytes: Zeroizing<Vec<u8>>,
    limit: usize,
    overflow: bool,
}

impl std::io::Write for DisplayJsonWriter {
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
        if bytes.len() > self.limit - self.bytes.len() {
            self.overflow = true;
            return Err(std::io::ErrorKind::WriteZero.into());
        }
        self.bytes.extend_from_slice(bytes);
        Ok(bytes.len())
    }

    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

impl Drop for DisplayJsonWriter {
    fn drop(&mut self) {
        self.bytes.zeroize();
        #[cfg(all(test, any(target_arch = "aarch64", target_arch = "x86_64")))]
        tests::observe_json(self.bytes.as_ptr(), self.bytes.capacity());
    }
}

fn bounded_output_with_limit(
    display: &impl Serialize,
    max_bytes: usize,
) -> Result<Vec<u8>, StableError> {
    let mut writer = DisplayJsonWriter {
        bytes: Zeroizing::new(Vec::with_capacity(max_bytes)),
        limit: max_bytes,
        overflow: false,
    };
    if serde_json::to_writer(&mut writer, display).is_err() {
        return Err(if writer.overflow {
            StableError::TransportLimit
        } else {
            StableError::InternalError
        });
    }
    Ok(std::mem::take(&mut *writer.bytes))
}

#[cfg(test)]
mod limits_tests;

#[cfg(test)]
mod producer_tests;

#[cfg(test)]
mod tests;

#[cfg(test)]
mod binary_qr_display_tests {
    use super::*;
    use vault_protocol::{
        AccountCommitment, AccountExport, BinaryQrEncoder, RequestId, SeedFingerprint,
        SigningRequest, UrMessageType,
        logical_manifest::LogicalOperationId,
        signing_round::{SigningRoundRequest, SigningRoundRequestChild},
    };

    #[test]
    fn binary_account_qr_renders_within_max_side_and_smaller_than_ur() {
        let account = Message::AccountExport(
            AccountExport::new(
                NetworkId::Mainnet,
                0,
                SeedFingerprint([0x51; 32]),
                format!("uview1{}", "q".repeat(420)),
            )
            .unwrap()
            .with_display_name(Some("Primary Vault".to_owned()))
            .unwrap(),
        );
        let ur_frames = account_qr_frames(&account).unwrap();
        let bin_frames = binary_account_frames(&account, 2).unwrap();
        assert_eq!(bin_frames.len(), 2);
        for (bin, ur) in bin_frames.iter().zip(ur_frames.iter()) {
            assert!(bin.size <= MAX_SIDE);
            assert!(
                bin.size <= ur.size,
                "binary {} should not exceed UR {}",
                bin.size,
                ur.size
            );
            assert_eq!(bin.modules.len(), bin.size * bin.size);
        }
    }

    #[test]
    fn binary_qr_frame_classifies_through_native_ur_message_type() {
        let account = AccountCommitment::new([0x11; 32]);
        let req = SigningRequest::new(
            RequestId::new([0x22; 32]),
            NetworkId::Mainnet,
            account,
            vec![0x5A; 1200],
        )
        .unwrap();
        let round = SigningRoundRequest::new(
            LogicalOperationId::new([0x33; 32]),
            NetworkId::Mainnet,
            account,
            vec![SigningRoundRequestChild::new(0, req)],
        )
        .unwrap();
        let mut enc = BinaryQrEncoder::for_signing_round_request(&round, 600).unwrap();
        let raw = enc.next_fragment_bytes().unwrap();
        assert_eq!(
            crate::native_ur_message_type(&raw),
            UrMessageType::RoundRequest as u32
        );
        let side = binary_qr_side(&raw).unwrap();
        let packed = binary_signing_round_qr_frame(&raw).unwrap();
        assert_eq!(packed.side, side);
        assert!(packed.side <= MAX_SIDE);
        assert_eq!(packed.modules.len(), (side * side).div_ceil(8));
    }
}
