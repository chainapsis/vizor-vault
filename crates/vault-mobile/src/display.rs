//! Bounded QR presentation, with no spending authorization or key access.

#[cfg(test)]
use crate::decode_hex;
use crate::{StableError, selected_network, serialize_json};
use qrcode::{Color, EcLevel, QrCode};
use serde::Serialize;
use vault_core::signing_account::SigningAccountContext;
use vault_protocol::{
    Message, NetworkId, RequestDigest, RequestId, ReviewHash, UrFragmentEncoder, UrMessageType,
    pq_transparent::PqTransparentResponse, signing_round::SigningRoundResponse,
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
    PQ_RESPONSE as PQ_TRANSPARENT_RESPONSE_LIMIT,
    RESPONSE_FRAGMENT_BYTES as SPEND_RESPONSE_FRAGMENT_BYTES,
};
const ACCOUNT_DENSITY_FRAME_COUNTS: [usize; 3] = [2, 4, 8];
const MAX_ACCOUNT_FRAMES: usize = 8;
pub(crate) const MAX_PLAYBACK_FRAMES: usize = {
    let coarse = vault_protocol::MAX_FRAGMENT_COUNT as usize;
    let primary = SIGNING_ROUND_RESPONSE_LIMIT.frames;
    let pq = PQ_TRANSPARENT_RESPONSE_LIMIT.frames;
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
struct QrFrame {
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
    let colors = QrColors(qr.into_colors());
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
            modules: colors
                .0
                .iter()
                .map(|color| if *color == Color::Dark { '1' } else { '0' })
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

fn signing_round_qr_frame(fragment: &str) -> Result<SigningRoundQrFrame, StableError> {
    let qr = ur_qr_code(fragment)?;
    let side = qr.width();
    let colors = QrColors(qr.into_colors());
    if side > MAX_SIDE {
        return Err(StableError::TransportLimit);
    }
    let modules = colors
        .0
        .iter()
        .map(|color| if *color == Color::Dark { b'1' } else { b'0' })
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
    response_geometry(canonical_bytes, SIGNING_ROUND_RESPONSE_LIMIT, &|size| {
        UrFragmentEncoder::for_signing_round_response(response, size)
    })
}

/// Geometry of a post-quantum response, under its own display limit.
pub(crate) fn pq_transparent_response_geometry(
    response: &PqTransparentResponse,
) -> Result<SigningRoundResponseGeometry, StableError> {
    let canonical_bytes = response
        .encode()
        .map_err(|_| StableError::TransportLimit)?
        .len();
    response_geometry(canonical_bytes, PQ_TRANSPARENT_RESPONSE_LIMIT, &|size| {
        UrFragmentEncoder::for_pq_transparent_response(response, size)
    })
}

fn response_geometry(
    canonical_bytes: usize,
    limit: ResponseLimit,
    encoder: ResponseEncoder<'_>,
) -> Result<SigningRoundResponseGeometry, StableError> {
    if canonical_bytes > limit.bytes {
        return Err(StableError::TransportLimit);
    }
    let mut encoder =
        encoder(SPEND_RESPONSE_FRAGMENT_BYTES).map_err(|_| StableError::TransportLimit)?;
    let fragment_count = encoder.fragment_count();
    if fragment_count > limit.frames {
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
    // A repair frame's text grows only with its sequence number, so the one with the largest
    // is the widest that playback shows.
    let widest = encoder
        .repair_tail(ResponseSchedule::new(canonical_bytes)?.repair_budget())
        .map_err(|_| StableError::TransportLimit)?
        .into_iter()
        .max()
        .filter(|sequence| *sequence as usize > fragment_count);
    if let Some(sequence) = widest {
        let fragment = Zeroizing::new(
            encoder
                .fragment_with_sequence(sequence)
                .map_err(|_| StableError::TransportLimit)?,
        );
        max_side = max_side.max(signing_round_qr_frame(&fragment)?.side);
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

/// Describes a post-quantum response as the one round of its own operation.
pub(crate) fn pq_response_display(
    request_id: RequestId,
    request_digest: RequestDigest,
    review: ReviewHash,
    geometry: SigningRoundResponseGeometry,
) -> Result<Zeroizing<Vec<u8>>, StableError> {
    let request_digest = hex::encode(request_digest.as_bytes());
    let schedule = ResponseSchedule::new(geometry.canonical_bytes)?;
    let display = SigningRoundResponseDisplay {
        ok: true,
        kind: "signingRoundResponse",
        protocol_version: NATIVE_DISPLAY_SCHEMA_VERSION,
        operation_id: hex::encode(request_id.as_bytes()),
        request_digest,
        aggregate_review_hash: hex::encode(review.as_bytes()),
        item_count: 1,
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
/// tail length, so native code and Dart only look slots up.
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

fn response_frame(
    expected: SigningRoundResponseGeometry,
    index: usize,
    encoder: ResponseEncoder<'_>,
) -> Result<SigningRoundQrFrame, StableError> {
    let schedule = ResponseSchedule::new(expected.canonical_bytes)?;
    let (piece_size, count, position) = schedule.slot(index).ok_or(StableError::InvalidInput)?;
    let encoder = encoder(piece_size).map_err(|_| StableError::TransportLimit)?;
    if encoder.fragment_count() != count {
        return Err(StableError::TransportLimit);
    }
    let sequence = match position.checked_sub(count) {
        None => u32::try_from(position + 1).map_err(|_| StableError::TransportLimit)?,
        Some(repair) => *encoder
            .repair_tail(schedule.repair_budget())
            .map_err(|_| StableError::TransportLimit)?
            .get(repair)
            .ok_or(StableError::TransportLimit)?,
    };
    let fragment = Zeroizing::new(
        encoder
            .fragment_with_sequence(sequence)
            .map_err(|_| StableError::TransportLimit)?,
    );
    let frame = signing_round_qr_frame(&fragment)?;
    if piece_size == SPEND_RESPONSE_FRAGMENT_BYTES && frame.side > expected.max_side {
        return Err(StableError::TransportLimit);
    }
    Ok(frame)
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

    #[cfg(any(target_arch = "aarch64", target_arch = "x86_64"))]
    #[derive(Clone, Copy, Debug, Default)]
    struct DisplayErasure {
        colors: usize,
        uncleared_colors: usize,
        json: usize,
        uncleared_json: usize,
    }

    #[cfg(any(target_arch = "aarch64", target_arch = "x86_64"))]
    thread_local! {
        static ERASURE: std::cell::Cell<Option<DisplayErasure>> = const {
            std::cell::Cell::new(None)
        };
    }

    #[cfg(any(target_arch = "aarch64", target_arch = "x86_64"))]
    pub(super) fn observe_colors(address: *const Color, capacity: usize) {
        ERASURE.with(|state| {
            let Some(mut observed) = state.get() else {
                return;
            };
            // qrcode 0.14.1 Color is one byte, Light=0 and Dark=1.
            assert_eq!(std::mem::size_of::<Color>(), 1);
            // SAFETY: The guard still exclusively owns this readable Vec
            // allocation. Its capacity bounds every byte, byte loads need no
            // alignment, and field destruction/free occurs after this observer.
            let bytes = unsafe { crate::secret_memory::snapshot(address.cast::<u8>(), capacity) };
            observed.colors += 1;
            observed.uncleared_colors += usize::from(bytes.iter().any(|byte| *byte != 0));
            state.set(Some(observed));
        });
    }

    #[cfg(any(target_arch = "aarch64", target_arch = "x86_64"))]
    pub(super) fn observe_json(address: *const u8, capacity: usize) {
        ERASURE.with(|state| {
            let Some(mut observed) = state.get() else {
                return;
            };
            if capacity == 0 {
                return;
            }
            // SAFETY: The writer's unique Vec still owns this entire allocated
            // capacity, including spare bytes. The architectural observer does
            // not reconstruct uninitialized Rust values; no writer races this
            // byte read and deallocation follows only after Drop returns.
            let bytes = unsafe { crate::secret_memory::snapshot(address, capacity) };
            observed.json += 1;
            observed.uncleared_json += usize::from(bytes.iter().any(|byte| *byte != 0));
            state.set(Some(observed));
        });
    }

    #[cfg(any(target_arch = "aarch64", target_arch = "x86_64"))]
    fn observe_display<R>(action: impl FnOnce() -> R) -> (R, DisplayErasure) {
        ERASURE.with(|state| {
            assert!(state.get().is_none());
            state.set(Some(DisplayErasure::default()));
        });
        let result = action();
        (result, ERASURE.with(|state| state.take().unwrap()))
    }

    #[cfg(any(target_arch = "aarch64", target_arch = "x86_64"))]
    #[test]
    fn owned_display_color_allocations_are_erased_after_account_rendering() {
        let _process_owner = crate::global_c_abi_test_guard();
        let message = public_account_message(selected_network());
        let encoded = message.encode_sensitive().unwrap();
        let (result, observed) = observe_display(|| account_bytes_display(&encoded));
        let output = Zeroizing::new(result.unwrap());
        assert!(!output.is_empty());
        assert_eq!(
            observed.colors,
            ACCOUNT_DENSITY_FRAME_COUNTS.iter().sum::<usize>()
        );
        assert_eq!(observed.uncleared_colors, 0);
    }

    #[cfg(any(target_arch = "aarch64", target_arch = "x86_64"))]
    #[test]
    fn owned_display_colors_are_erased_when_qr_geometry_is_rejected() {
        let input = "A".repeat(2500);
        let (result, observed) = observe_display(|| signing_round_qr_frame(&input));
        assert!(matches!(result, Err(StableError::TransportLimit)));
        assert_eq!(observed.colors, 1);
        assert_eq!(observed.uncleared_colors, 0);
    }

    #[cfg(any(target_arch = "aarch64", target_arch = "x86_64"))]
    #[test]
    fn owned_display_color_guard_erases_unused_capacity() {
        let mut colors = vec![Color::Dark; 16];
        colors.truncate(4);
        let ((), observed) = observe_display(|| drop(QrColors(colors)));
        assert_eq!(observed.colors, 1);
        assert_eq!(observed.uncleared_colors, 0);
    }

    #[cfg(any(target_arch = "aarch64", target_arch = "x86_64"))]
    #[test]
    fn owned_display_json_is_erased_on_partial_serialization_error() {
        struct Failing;
        impl Serialize for Failing {
            fn serialize<S: serde::Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
                use serde::ser::SerializeSeq as _;
                let mut sequence = serializer.serialize_seq(Some(2))?;
                sequence.serialize_element("public synthetic QR modules 0101")?;
                Err(serde::ser::Error::custom("public synthetic failure"))
            }
        }
        let (result, observed) =
            observe_display(|| bounded_output_with_limit(&Failing, MAX_DISPLAY_BYTES));
        assert!(matches!(result, Err(StableError::InternalError)));
        assert_eq!(observed.json, 1);
        assert_eq!(observed.uncleared_json, 0);
    }

    #[cfg(any(target_arch = "aarch64", target_arch = "x86_64"))]
    #[test]
    fn owned_display_json_is_erased_when_the_bound_is_reached() {
        let (result, observed) =
            observe_display(|| bounded_output_with_limit(&"public synthetic QR modules", 4));
        assert!(matches!(result, Err(StableError::TransportLimit)));
        assert_eq!(observed.json, 1);
        assert_eq!(observed.uncleared_json, 0);
    }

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
        // The largest response with all three cycles.
        let bytes = 12_800;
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
        // Then the primary playback continues: one primary frame in every three, with 42
        // repair frames between them.
        assert_eq!(ResponseSchedule::new(bytes).unwrap().repair_budget(), 42);
        for index in 0..63 {
            assert_eq!(
                signing_round_response_slot(bytes, 214 + index),
                Some((600, 22, 22 + index))
            );
        }
        assert_eq!(signing_round_response_slot(bytes, 277), None);
        // Past it the 100-byte cycle would exceed the fragment cap and is left out. The
        // largest response has two cycles, then 114 slots of repair tail.
        let bytes = PQ_TRANSPARENT_RESPONSE_LIMIT.bytes;
        for (start, size, count) in [(0, 600, 40), (40, 200, 120)] {
            assert_eq!(
                signing_round_response_slot(bytes, start),
                Some((size, count, 0))
            );
            assert_eq!(
                signing_round_response_slot(bytes, start + count - 1),
                Some((size, count, count - 1))
            );
        }
        assert_eq!(ResponseSchedule::new(bytes).unwrap().repair_budget(), 96);
        assert_eq!(signing_round_response_slot(bytes, 160), Some((600, 40, 40)));
        assert_eq!(
            signing_round_response_slot(bytes, 273),
            Some((600, 40, 153))
        );
        assert_eq!(signing_round_response_slot(bytes, 274), None);
        // A receiver admits every unique frame of any response in one scan.
        for bytes in 1..=PQ_TRANSPARENT_RESPONSE_LIMIT.bytes {
            let primary = bytes.div_ceil(SPEND_RESPONSE_FRAGMENT_BYTES);
            let schedule = ResponseSchedule::new(bytes).unwrap();
            let cycles: usize = primary + schedule.coarser_frame_counts().sum::<usize>();
            let tail = schedule.repair_frame_count();
            // Preserve the qualified schedule, including repeats, at every
            // currently admitted byte length.
            let previous_budget = 256 - cycles;
            assert_eq!(
                tail,
                vault_protocol::repair_tail_len(primary, previous_budget)
            );
            if primary > 1 {
                assert_eq!(schedule.repair_budget(), previous_budget);
            }
            let repairs = tail - tail / vault_protocol::repair_interval(primary);
            assert!(cycles + repairs <= vault_protocol::MAX_UNIQUE_FRAGMENTS);
        }

        // A single frame needs none. Its coarser cycles have 3 and 6 frames.
        assert_eq!(signing_round_response_slot(600, 0), Some((600, 1, 0)));
        assert_eq!(signing_round_response_slot(600, 9), Some((100, 6, 5)));
        assert_eq!(signing_round_response_slot(600, 10), None);
    }

    /// The first slot after the cycles: primary playback continues there.
    fn repair_slot(canonical_bytes: usize) -> usize {
        (0..)
            .find(
                |slot| match signing_round_response_slot(canonical_bytes, *slot) {
                    Some((size, count, position)) => {
                        size == SPEND_RESPONSE_FRAGMENT_BYTES && position >= count
                    }
                    None => true,
                },
            )
            .unwrap()
    }

    /// The schedule a response's metadata gives, against the slots that Rust serves: the
    /// coarser cycles after the primary one, then the primary playback's repair tail.
    fn assert_metadata_schedule(metadata: &[u8], canonical_bytes: usize) {
        let metadata: serde_json::Value = serde_json::from_slice(metadata).unwrap();
        let frames = metadata["frameCount"].as_u64().unwrap() as usize;
        let (mut coarser, mut index) = (Vec::new(), frames);
        while let Some((size, count, position)) =
            signing_round_response_slot(canonical_bytes, index)
        {
            if size == SPEND_RESPONSE_FRAGMENT_BYTES {
                assert_eq!(position, frames);
                break;
            }
            coarser.push(count);
            index += count;
        }
        let repair = (index..)
            .take_while(|slot| signing_round_response_slot(canonical_bytes, *slot).is_some())
            .count();
        assert_eq!(metadata["coarserFrameCounts"], serde_json::json!(coarser));
        assert_eq!(metadata["repairFrameCount"], serde_json::json!(repair));
    }

    #[test]
    fn response_metadata_adapter_contract_matches_live_owner() {
        use serde_json::{Value, json};
        let round = signing_round_capacity_fixture(SigningRoundCapacityShape::LowIndices).response;
        let geometry = signing_round_response_geometry(&round).unwrap();
        let ordinary = signing_round_response_display(&round, geometry).unwrap();
        let pq = one_signature_response();
        let quantum = pq_response_display(
            pq.request_id(),
            pq.request_digest(),
            ReviewHash::new([0x42; 32]),
            pq_transparent_response_geometry(&pq).unwrap(),
        )
        .unwrap();

        // Only mutate fields that also cross the native-to-Dart receipt boundary.
        let mut cases = Vec::new();
        for (family, bytes) in [("ordinary", ordinary), ("pq", quantum)] {
            let metadata: Value = serde_json::from_slice(&bytes).unwrap();
            let mut add = |id: &str, value: Value| {
                cases.push(json!({"family": family, "id": id, "accepted": id == "valid", "metadata": value}));
            };
            add("valid", metadata.clone());
            for (id, field, value) in [
                ("zero_frames", "frameCount", json!(0)),
                (
                    "too_many_frames",
                    "frameCount",
                    json!(
                        SIGNING_ROUND_RESPONSE_LIMIT
                            .frames
                            .max(PQ_TRANSPARENT_RESPONSE_LIMIT.frames)
                            + 1
                    ),
                ),
                (
                    "repeated_cycle",
                    "coarserFrameCounts",
                    json!([metadata["frameCount"]]),
                ),
                ("negative_repair", "repairFrameCount", json!(-1)),
                (
                    "too_many_slots",
                    "repairFrameCount",
                    json!(vault_protocol::MAX_SIGNING_RESPONSE_SLOTS + 1),
                ),
            ] {
                let mut changed = metadata.clone();
                changed[field] = value;
                add(id, changed);
            }
        }
        crate::adapter_contracts::check(
            "response-metadata.json",
            json!({
                "schema": "vault.response-metadata-adapter-contract.v1",
                "public_fixture": true, "normalized_fields": [], "cases": cases,
            }),
        );
    }

    #[test]
    fn response_metadata_carries_the_slot_schedule() {
        for shape in [
            SigningRoundCapacityShape::LowIndices,
            SigningRoundCapacityShape::WiderIndices,
        ] {
            let fixture = signing_round_capacity_fixture(shape);
            let geometry = signing_round_response_geometry(&fixture.response).unwrap();
            let metadata = signing_round_response_display(&fixture.response, geometry).unwrap();
            assert_metadata_schedule(&metadata, geometry.canonical_bytes);
        }
        let response = one_signature_response();
        let geometry = pq_transparent_response_geometry(&response).unwrap();
        let metadata = pq_response_display(
            response.request_id(),
            response.request_digest(),
            ReviewHash::new([0x42; 32]),
            geometry,
        )
        .unwrap();
        assert_metadata_schedule(&metadata, geometry.canonical_bytes);
    }

    /// The schedules that native code and Dart test their slot lookups against. Each shape is a
    /// response Rust shows: one frame; an ordinary round of 13 frames with both coarser cycles
    /// and of 22 frames, its byte limit; and post-quantum responses of one, two and three
    /// signatures. A slot not listed shows the count of the listed slot before it.
    #[test]
    fn the_schedule_fixture_is_what_rust_shows() {
        let shapes = [600, 7_266, 12_800, 7_890, 15_707, 23_524];
        let cases: Vec<_> = shapes
            .into_iter()
            .map(|bytes| {
                let schedule = ResponseSchedule::new(bytes).unwrap();
                let slots = (0..)
                    .take_while(|index| schedule.slot(*index).is_some())
                    .count();
                // Where each cycle and the tail start, and the last slot.
                let mut starts = Vec::new();
                let mut previous = None;
                for index in 0..slots {
                    let (size, count, position) = schedule.slot(index).unwrap();
                    let part = (size, count, position >= count);
                    if previous != Some(part) {
                        starts.push(serde_json::json!([index, count, size == 600]));
                        previous = Some(part);
                    }
                }
                serde_json::json!({
                    "canonicalBytes": bytes,
                    "frameCount": bytes.div_ceil(SPEND_RESPONSE_FRAGMENT_BYTES),
                    "coarserFrameCounts": schedule.coarser_frame_counts().collect::<Vec<_>>(),
                    "repairFrameCount": schedule.repair_frame_count(),
                    "slotCount": slots,
                    "starts": starts,
                })
            })
            .collect();
        let fixture = serde_json::json!({
            "schema": "response slot schedules; each start is [slot, frame count, primary density]",
            "cases": cases,
        });
        let path = concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../fixtures/mobile/response-schedules.json"
        );
        let text = serde_json::to_string_pretty(&fixture).unwrap() + "\n";
        if std::env::var_os("VAULT_WRITE_RESPONSE_SCHEDULE_FIXTURE").is_some() {
            std::fs::write(path, &text).unwrap();
        }
        assert_eq!(std::fs::read_to_string(path).unwrap(), text);
    }

    fn one_signature_response() -> PqTransparentResponse {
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
        let signature = PqInputSignature::new(0, &[0x3c; PQ_SIGNATURE_BYTES]).unwrap();
        PqTransparentResponse::new(&request, vec![signature]).unwrap()
    }

    /// Every fragment of one primary playback, checked against the frame that its slot
    /// shows: the original cycle, then the repair tail after the coarser cycles.
    fn primary_playback(
        encoder: &UrFragmentEncoder,
        geometry: SigningRoundResponseGeometry,
        frame: &dyn Fn(usize) -> Result<SigningRoundQrFrame, StableError>,
    ) -> Vec<String> {
        let count = geometry.fragment_count;
        let tail_start = repair_slot(geometry.canonical_bytes);
        let tail = encoder
            .repair_tail(vault_protocol::MAX_UNIQUE_FRAGMENTS - tail_start)
            .unwrap();
        let slots = (0..count).chain(tail_start..tail_start + tail.len());
        let sequences = (1..=count as u32).chain(tail.iter().copied());
        let playback: Vec<String> = slots
            .zip(sequences)
            .map(|(slot, sequence)| {
                let fragment = encoder.fragment_with_sequence(sequence).unwrap();
                let shown = frame(slot).unwrap();
                let drawn = signing_round_qr_frame(&fragment).unwrap();
                assert!(*shown.modules == *drawn.modules, "slot {slot}");
                assert!(shown.side <= geometry.max_side);
                fragment
            })
            .collect();
        let end = tail_start + tail.len();
        assert_eq!(
            signing_round_response_slot(geometry.canonical_bytes, end),
            None
        );
        assert!(frame(end).is_err());
        playback
    }

    /// The sequence number and count in a fragment's header.
    fn header(fragment: &str) -> (usize, usize) {
        let (sequence, count) = fragment.split('/').nth(1).unwrap().split_once('-').unwrap();
        (sequence.parse().unwrap(), count.parse().unwrap())
    }

    #[test]
    fn primary_playback_continues_into_scheduled_repair_frames() {
        let response = one_signature_response();
        let geometry = pq_transparent_response_geometry(&response).unwrap();
        let encoder = UrFragmentEncoder::for_pq_transparent_response(
            &response,
            SPEND_RESPONSE_FRAGMENT_BYTES,
        )
        .unwrap();
        let playback = primary_playback(&encoder, geometry, &|slot| {
            pq_transparent_response_frame(&response, geometry, slot)
        });
        let count = geometry.fragment_count;
        assert_eq!(count, 14);
        // One primary frame in every two, starting again from the first, and repair frames
        // in between. Their unique fragments, with the cycles, fill one receiver's limit.
        assert_eq!(playback.len(), count + 246);
        assert_eq!(header(&playback[count]), (1, count));
        assert_eq!(header(&playback[count + 2]), (2, count));
        let mut repairs: Vec<usize> = playback[count..]
            .iter()
            .map(|fragment| header(fragment))
            .inspect(|(_, header_count)| assert_eq!(*header_count, count))
            .filter_map(|(sequence, _)| (sequence > count).then_some(sequence))
            .collect();
        assert_eq!(repairs.len(), 123);
        assert!(header(&playback[count + 1]).0 > count);
        repairs.sort_unstable();
        repairs.dedup();
        assert_eq!(repairs.len(), 123);
        assert!(repairs.iter().all(|sequence| *sequence <= 1024));
        assert_eq!(
            repair_slot(geometry.canonical_bytes) + repairs.len(),
            vault_protocol::MAX_UNIQUE_FRAGMENTS
        );
    }

    /// Pseudo-random misses from a fixed seed.
    struct Misses(u64);
    impl Misses {
        fn missed(&mut self, rate_percent: u64) -> bool {
            self.0 = self
                .0
                .wrapping_mul(6_364_136_223_846_793_005)
                .wrapping_add(1_442_695_040_888_963_407);
            (self.0 >> 33) % 100 < rate_percent
        }
    }

    /// Frames received from `start` in a looping playback until the receiver completes,
    /// skipping those that `missed` drops.
    fn frames_until_complete<T>(
        playback: &[String],
        start: usize,
        mut missed: impl FnMut(usize) -> bool,
        mut receive: impl FnMut(&str) -> Option<T>,
    ) -> (usize, T) {
        for shown in 1..=4 * playback.len() {
            let index = (start + shown - 1) % playback.len();
            if missed(index) {
                continue;
            }
            if let Some(value) = receive(&playback[index]) {
                return (shown, value);
            }
        }
        panic!("no completion from {start}");
    }

    #[test]
    fn the_wallet_receivers_complete_from_repair_frames() {
        use std::time::Duration;
        use vault_protocol::{
            ReassemblyLifetime,
            pq_transparent::{PqTransparentReassembler, PqTransparentReceiveStatus},
            signing_round::{SigningRoundResponseReassembler, SigningRoundResponseReceiveStatus},
        };

        let pq = one_signature_response();
        let pq_geometry = pq_transparent_response_geometry(&pq).unwrap();
        let pq_encoder =
            UrFragmentEncoder::for_pq_transparent_response(&pq, SPEND_RESPONSE_FRAGMENT_BYTES)
                .unwrap();
        let pq_playback = primary_playback(&pq_encoder, pq_geometry, &|slot| {
            pq_transparent_response_frame(&pq, pq_geometry, slot)
        });
        let round =
            signing_round_capacity_fixture(SigningRoundCapacityShape::WiderIndices).response;
        let round_geometry = signing_round_response_geometry(&round).unwrap();
        let round_encoder =
            UrFragmentEncoder::for_signing_round_response(&round, SPEND_RESPONSE_FRAGMENT_BYTES)
                .unwrap();
        let round_playback = primary_playback(&round_encoder, round_geometry, &|slot| {
            signing_round_response_frame(&round, round_geometry, slot)
        });

        // The receivers that Vizor Wallet uses, one per scan.
        let pq_scan = |playback: &[String], start, missed: &mut dyn FnMut(usize) -> bool| {
            let mut receiver = PqTransparentReassembler::responses(ReassemblyLifetime::Untimed);
            frames_until_complete(playback, start, missed, |fragment| {
                match receiver.receive(fragment, Duration::ZERO).unwrap() {
                    PqTransparentReceiveStatus::Complete(value) => {
                        Some(value.encode().unwrap().to_vec())
                    }
                    _ => None,
                }
            })
        };
        let round_scan = |playback: &[String], start, missed: &mut dyn FnMut(usize) -> bool| {
            let mut receiver = SigningRoundResponseReassembler::new_untimed();
            frames_until_complete(playback, start, missed, |fragment| {
                match receiver.receive(fragment, Duration::ZERO).unwrap() {
                    SigningRoundResponseReceiveStatus::Complete(value) => {
                        Some(value.encode().unwrap())
                    }
                    _ => None,
                }
            })
        };
        let pq_bytes = pq.encode().unwrap().to_vec();
        let round_bytes = round.encode().unwrap();
        type Scan<'a> =
            &'a dyn Fn(&[String], usize, &mut dyn FnMut(usize) -> bool) -> (usize, Vec<u8>);
        let cases: [(&[String], Scan<'_>, &[u8], usize); 2] = [
            (
                &pq_playback,
                &pq_scan,
                &pq_bytes,
                pq_geometry.fragment_count,
            ),
            (
                &round_playback,
                &round_scan,
                &round_bytes,
                round_geometry.fragment_count,
            ),
        ];
        for (playback, scan, expected, count) in cases {
            let interval = vault_protocol::repair_interval(count);
            // Any one primary frame missed: the first repair frame that mixes it completes.
            let mut slowest = 0;
            for missed in 0..count {
                let (shown, bytes) = scan(playback, 0, &mut |index| index == missed);
                assert_eq!(bytes, expected);
                slowest = slowest.max(shown);
            }
            assert!(slowest < 2 * count, "{slowest} of {count}");
            // Four primary frames missed, then every third frame.
            let (shown, bytes) = scan(playback, 0, &mut |index| {
                [1, 4, 8, 11].contains(&index) || (index >= count && index % 3 == 0)
            });
            assert_eq!(bytes, expected);
            assert!(shown < 3 * count, "{shown} of {count}");

            // A scan that starts anywhere in the repair frames, missing none, completes
            // within one round of the primary frames among them.
            let mut slowest = 0;
            for start in count..playback.len() {
                let (shown, bytes) = scan(playback, start, &mut |_| false);
                assert_eq!(bytes, expected);
                slowest = slowest.max(shown);
            }
            assert!(slowest <= count * interval, "{slowest} of {count}");

            // A quarter of the frames missed, from any starting frame.
            let mut misses = Misses(count as u64);
            for start in 0..playback.len() {
                let (shown, bytes) = scan(playback, start, &mut |_| misses.missed(25));
                assert_eq!(bytes, expected);
                assert!(shown <= playback.len(), "{shown} from {start}");
            }
        }
    }

    #[test]
    fn the_widest_possible_repair_frame_fits_the_side_limit() {
        // A fragment's text grows only with its type, sequence number and count, and its
        // piece. Take the longest of each that a response display can show: a full
        // 600-byte piece and a four-digit sequence number, each in three CBOR bytes.
        let cbor = 1 + 3 + 1 + 3 + 5 + 3 + SPEND_RESPONSE_FRAGMENT_BYTES;
        let header = format!("ur:{}/1024-22/", UrMessageType::RoundResponse.as_str());
        let text = header + &"a".repeat(2 * (cbor + 4));
        assert!(signing_round_qr_frame(&text).unwrap().side <= MAX_SIDE);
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
            assert!(geometry.canonical_bytes <= PQ_TRANSPARENT_RESPONSE_LIMIT.bytes);
            assert!(geometry.fragment_count <= PQ_TRANSPARENT_RESPONSE_LIMIT.frames);
            assert!(geometry.max_side > 0 && geometry.max_side <= MAX_SIDE);
            // Both coarser cycles remain available, then the primary playback continues.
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
            let last = pq_transparent_response_frame(&response, geometry, 378).unwrap();
            assert!(last.side <= geometry.max_side);
            assert!(pq_transparent_response_frame(&response, geometry, 379).is_err());
        }
    }

    #[test]
    fn signing_round_current_capacity_geometry_is_lazy_and_bounded() {
        for (shape, expected_bytes, expected_frames) in [
            (SigningRoundCapacityShape::LowIndices, 6_810, 12),
            (SigningRoundCapacityShape::HighIndices, 6_906, 12),
            (SigningRoundCapacityShape::WiderIndices, 7_194, 12),
        ] {
            let fixture = signing_round_capacity_fixture(shape);
            let geometry = signing_round_response_geometry(&fixture.response).unwrap();
            assert_eq!(geometry.canonical_bytes, expected_bytes);
            assert_eq!(geometry.fragment_count, expected_frames);
            assert!(geometry.canonical_bytes <= SIGNING_ROUND_RESPONSE_LIMIT.bytes);
            assert!(geometry.fragment_count <= SIGNING_ROUND_RESPONSE_LIMIT.frames);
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
        assert_eq!(value["protocolVersion"], 1);
        assert!(value.get("quantumStorage").is_none());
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
            let source: &[u8] = match network {
                NetworkId::Mainnet => {
                    include_bytes!("../../../fixtures/sapling-viewing-account/mainnet-account.cbor")
                }
                NetworkId::Testnet => {
                    include_bytes!("../../../fixtures/sapling-viewing-account/testnet-account.cbor")
                }
            };
            assert_eq!(
                hex::encode(Sha256::digest(source)),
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
            assert_eq!(bytes, crate::current_account::encoded(source));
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
            &crate::current_account::encoded(include_bytes!(
                "../../../fixtures/sapling-viewing-account/mainnet-wallet-start-419200-account.cbor"
            )),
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
        let keys = vault_protocol::pq_keys::AccountPqKeys::new(vec![[0x5a; 40]; count])
            .unwrap()
            .with_binding_signature([0x42; 64]);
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

    // Render supplied canonical bytes without minting a protected read grant.
    fn render_public_account(
        message: Message,
    ) -> Result<serde_json::Value, crate::VaultNativeStatus> {
        use crate::VaultNativeStatus;
        use crate::viewing_api::wallet_selection::reopen_attempts_on_this_thread as reads;
        use vault_store::native_vault::seed_derivations_on_this_thread as derivations;

        let bytes = message.encode_sensitive().unwrap();
        let before = (reads(), derivations());
        // SAFETY: The canonical map outlives the synchronous render call.
        let result = unsafe { crate::vault_custody_render_account(bytes.as_ptr(), bytes.len()) };
        let shown = if result.status == VaultNativeStatus::Ok {
            assert!(!result.display.data.is_null() && result.display.len != 0);
            // SAFETY: Parse to an owned value while the returned allocation is
            // live, then return the allocation exactly once even on a parse error.
            let parsed = unsafe {
                let data = std::slice::from_raw_parts(result.display.data, result.display.len);
                let parsed = serde_json::from_slice::<serde_json::Value>(data);
                crate::vault_mobile_free(result.display);
                parsed
            };
            Ok(parsed.unwrap())
        } else {
            assert!(result.display.data.is_null() && result.display.len == 0);
            Err(result.status)
        };
        assert_eq!((reads(), derivations()), before);
        shown
    }

    #[test]
    fn keyed_accounts_require_the_selected_network() {
        use crate::VaultNativeStatus;

        let _guard = crate::global_c_abi_test_guard();
        let mut words = [0; WORD_COUNT];
        words[23] = 102;
        let payload = VaultDraft::restore(&words)
            .unwrap()
            .complete_restore()
            .unwrap()
            .protected_payload()
            .unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        for selected in [NetworkId::Mainnet, NetworkId::Testnet] {
            if selected == NetworkId::Testnet {
                let switch = crate::viewing_api::network::begin_with_verified_fixture(
                    selected as u32,
                    &[1; 32],
                );
                assert_eq!(switch.status, VaultNativeStatus::Ok);
                // SAFETY: The public record remains immutable and live for the call.
                let status = unsafe {
                    crate::vault_network_switch_prepare(
                        switch.token.clone(),
                        payload.as_ptr(),
                        payload.len(),
                    )
                };
                assert_eq!(status, VaultNativeStatus::Ok);
                assert_eq!(
                    crate::vault_network_switch_commit(switch.token),
                    VaultNativeStatus::Ok
                );
            }
            assert_eq!(selected_network(), selected);
            for network in [NetworkId::Mainnet, NetworkId::Testnet] {
                for keyed in [false, true] {
                    let message = if keyed {
                        with_keys(network, None, 2)
                    } else {
                        public_account_message(network)
                    };
                    let result = render_public_account(message);
                    if selected != network {
                        assert_eq!(result.err(), Some(VaultNativeStatus::NetworkMismatch));
                        continue;
                    }
                    let shown = result.unwrap();
                    let label = match network {
                        NetworkId::Mainnet => "mainnet",
                        NetworkId::Testnet => "testnet",
                    };
                    assert!(shown["network"] == label);
                    if keyed {
                        assert!(shown["quantumStorage"] == true);
                    } else {
                        assert!(shown.get("quantumStorage").is_none());
                    }
                }
            }
        }
    }

    /// The display says that the QR carries keys from the QR itself.
    #[test]
    fn only_an_account_qr_with_keys_is_marked_as_carrying_them() {
        let network = NetworkId::Testnet;
        let without = public_account_message(network).encode().unwrap();
        let plain = account_bytes_display_for_network(&without, network).unwrap();
        assert!(plain.starts_with(b"{\"ok\":true,\"kind\":\"account\","));
        let plain: serde_json::Value = serde_json::from_slice(&plain).unwrap();
        assert!(plain.get("quantumStorage").is_none());
        let message = with_keys(network, None, 2);
        let bytes = message.encode().unwrap();
        let marked = account_bytes_display_for_network(&bytes, network).unwrap();
        assert!(marked.starts_with(b"{\"ok\":true,\"kind\":\"account\","));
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
    fn display_checks_wire_account_before_rendering() {
        let _process_owner = crate::global_c_abi_test_guard();
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let mut bytes = public_account_message(network).encode().unwrap();
            let display = account_bytes_display_for_network(&bytes, network).unwrap();
            let value: serde_json::Value = serde_json::from_slice(&display).unwrap();
            assert_eq!(value["accountIndex"], 0);
            let offset = bytes.windows(3).position(|w| w == [3, 0, 4]).unwrap();
            bytes[offset + 1] = 1;
            assert!(matches!(
                account_bytes_display_for_network(&bytes, network),
                Err(StableError::InvalidAccount)
            ));
        }
    }

    #[test]
    fn display_rejects_other_messages_networks_accounts_and_oversized_data() {
        let _process_owner = crate::global_c_abi_test_guard();
        assert!(account_display("").is_err());
        assert!(account_display(&"00".repeat(MAX_ACCOUNT_BYTES + 1)).is_err());
        let encoded = crate::current_account::encoded(ACCOUNT);
        let Message::AccountExport(account) =
            Message::decode_for_ur_type(UrMessageType::Account.as_str(), &encoded).unwrap()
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
        let mut trailing = encoded.clone();
        trailing.push(0);
        assert!(account_display(&hex::encode(trailing)).is_err());
        assert!(matches!(
            account_display(&hex::encode(encoded)),
            Err(StableError::InvalidAccount) | Err(StableError::WrongNetwork)
        ));
    }
}
