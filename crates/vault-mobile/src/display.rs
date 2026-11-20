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
// versionless QR body. Only the account receipt advances to schema 2 here.
const NATIVE_DISPLAY_SCHEMA_VERSION: u8 = 1;
const ACCOUNT_DISPLAY_SCHEMA_VERSION: u8 = 2;

pub(super) const MAX_ACCOUNT_BYTES: usize = 2 * 1024;
#[cfg(test)]
const FRAGMENT_BYTES: usize = 256;
#[cfg(test)]
const MAX_FRAMES: usize = 6;
const SPEND_RESPONSE_FRAGMENT_BYTES: usize = 400;
const MAX_ACCOUNT_FRAMES: usize = 1;
pub(super) const MAX_SIGNING_ROUND_RESPONSE_FRAMES: usize = 32;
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
    wallet_start_height: Option<u32>,
    frames: Vec<QrFrame>,
    coarser_frames: [Vec<QrFrame>; 2],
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
    let frames = account_qr_frames(message)?;
    let half = bytes.len().div_ceil(2);
    let quarter = half.div_ceil(2);
    let coarse = |size, count| {
        let encoder = UrFragmentEncoder::for_account_multipart(message, size)
            .map_err(|_| StableError::TransportLimit)?;
        qr_frames_from_encoder(encoder, count)
    };
    let display = AccountDisplay {
        ok: true,
        kind: "account",
        protocol_version: ACCOUNT_DISPLAY_SCHEMA_VERSION,
        network: match selected_network() {
            NetworkId::Mainnet => "mainnet",
            NetworkId::Testnet => "testnet",
        },
        account_index: account.account_index,
        wallet_start_height: account.wallet_start_height,
        frames,
        coarser_frames: [coarse(half, 2)?, coarse(quarter, 4)?],
    };
    bounded_output(&display)
}

#[cfg(test)]
fn qr_frames(message: &Message) -> Result<Vec<QrFrame>, StableError> {
    qr_frames_with(message, FRAGMENT_BYTES, MAX_FRAMES)
}

fn account_qr_frames(message: &Message) -> Result<Vec<QrFrame>, StableError> {
    let encoder = UrFragmentEncoder::for_account(message).map_err(|error| match error {
        vault_protocol::Error::ResourceLimit
        | vault_protocol::Error::EnvelopeTooLarge(_)
        | vault_protocol::Error::UrFragmentTooLarge(_) => StableError::InputTooLarge,
        _ => StableError::InvalidAccount,
    })?;
    qr_frames_from_encoder(encoder, MAX_ACCOUNT_FRAMES)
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

/// Maps an indexed display slot to its cycle without changing the primary
/// cycle's indices or the response handle. Equal-sized single cycles are omitted.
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
    None
}

pub(crate) fn signing_round_response_frame(
    response: &SigningRoundResponse,
    expected: SigningRoundResponseGeometry,
    index: usize,
) -> Result<SigningRoundQrFrame, StableError> {
    let (piece_size, count, index) = signing_round_response_slot(expected.canonical_bytes, index)
        .ok_or(StableError::InvalidInput)?;
    let mut encoder = UrFragmentEncoder::for_signing_round_response(response, piece_size)
        .map_err(|_| StableError::TransportLimit)?;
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

#[cfg(test)]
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
    use vault_core::signing_round_capacity_fixture::{
        SigningRoundCapacityShape, signing_round_capacity_fixture,
    };
    use vault_core::{
        native_vault::{VaultDraft, WORD_COUNT},
        passphrase::NativePassphrase,
    };

    const ACCOUNT: &[u8] = include_bytes!("../../../fixtures/native-vault/account-export.cbor");

    #[test]
    fn response_slots_span_three_bounded_cycles() {
        // Largest response accepted by the primary frame cap.
        let bytes = SPEND_RESPONSE_FRAGMENT_BYTES * MAX_SIGNING_ROUND_RESPONSE_FRAMES;
        for (start, size, count) in [(0, 400, 32), (32, 200, 64), (96, 100, 128)] {
            assert_eq!(
                signing_round_response_slot(bytes, start),
                Some((size, count, 0))
            );
            assert_eq!(
                signing_round_response_slot(bytes, start + count - 1),
                Some((size, count, count - 1))
            );
        }
        assert_eq!(signing_round_response_slot(bytes, 224), None);
    }

    #[test]
    fn signing_round_current_capacity_geometry_is_lazy_and_bounded() {
        for (shape, expected_bytes, expected_frames) in [
            (SigningRoundCapacityShape::LowIndices, 6_882, 18),
            (SigningRoundCapacityShape::HighIndices, 6_978, 18),
            (SigningRoundCapacityShape::WiderIndices, 7_266, 19),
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
    #[ignore = "writes the public account display fixture through the native renderer"]
    fn export_public_account_display_artifact() {
        let _guard = crate::global_c_abi_test_guard();
        let output = std::path::PathBuf::from(
            std::env::var_os("VAULT_ACCOUNT_DISPLAY_EXPORT_PATH")
                .expect("VAULT_ACCOUNT_DISPLAY_EXPORT_PATH"),
        );
        assert!(!output.exists(), "fixture destination must be fresh");
        let mut words = [0; WORD_COUNT];
        words[23] = 102;
        let material = VaultDraft::restore_for_network(&words, NetworkId::Mainnet)
            .unwrap()
            .complete_restore()
            .unwrap();
        let payload = material.protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        let generation = [1; 32];
        // SAFETY: Public fixture buffers are owned and remain readable for each call.
        let begun =
            unsafe { crate::vault_network_switch_begin(2, generation.as_ptr(), generation.len()) };
        assert_eq!(begun.status, crate::VaultNativeStatus::Ok);
        assert_eq!(
            unsafe {
                crate::vault_network_switch_prepare(begun.token, payload.as_ptr(), payload.len())
            },
            crate::VaultNativeStatus::Ok
        );
        assert_eq!(
            crate::vault_network_switch_commit(begun.token),
            crate::VaultNativeStatus::Ok
        );
        let display = account_display(&hex::encode(ACCOUNT)).unwrap();
        std::fs::write(output, display).unwrap();
    }

    #[test]
    fn account_display_is_bounded_and_contains_exact_encoded_qr_modules() {
        let _process_owner = crate::global_c_abi_test_guard();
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
        assert_eq!(value["protocolVersion"], 2);
        assert!(value.get("walletStartHeight").is_some());
        assert!(value["walletStartHeight"].is_null());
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
        let message =
            Message::decode_for_ur_type(UrMessageType::Account.as_str(), &encoded).unwrap();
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
    fn account_frame_policy_is_one_typed_ur_at_actual_qr_capacity() {
        assert_eq!(FRAGMENT_BYTES, 256);
        assert_eq!(MAX_FRAMES, 6);
        assert_eq!(SPEND_RESPONSE_FRAGMENT_BYTES, 400);
        assert_eq!(MAX_ACCOUNT_FRAMES, 1);

        let frozen = Message::decode_for_ur_type(UrMessageType::Account.as_str(), ACCOUNT).unwrap();
        assert_eq!(account_qr_frames(&frozen).unwrap().len(), 1);
        assert_eq!(qr_frames(&frozen).unwrap().len(), 1);

        let maximum = vault_protocol::AccountExport::new(
            NetworkId::Testnet,
            0,
            vault_protocol::SeedFingerprint::new([0x42; 32]),
            "u".repeat(vault_protocol::MAX_UFVK_BYTES),
        )
        .unwrap()
        .with_display_name(Some("n".repeat(64)))
        .unwrap();
        let maximum = Message::AccountExport(maximum);
        let mut encoder = UrFragmentEncoder::for_account(&maximum).unwrap();
        assert_eq!(encoder.fragment_count(), 1);
        let text = encoder.next_fragment().unwrap();
        assert!(text.len() <= vault_protocol::MAX_UR_FRAGMENT_BYTES);
        assert!(QrCode::with_error_correction_level(text.as_bytes(), EcLevel::M).is_err());
        assert!(matches!(
            account_qr_frames(&maximum),
            Err(StableError::TransportLimit)
        ));
    }

    #[test]
    fn wallet_start_hints_fit_the_existing_single_account_plate() {
        let _guard = crate::global_c_abi_test_guard();
        let mut words = [0u16; WORD_COUNT];
        words[23] = 102;
        let material = VaultDraft::restore_for_network(&words, NetworkId::Mainnet)
            .unwrap()
            .complete_restore()
            .unwrap();
        for height in [
            None,
            Some(419200),
            Some(1643200),
            Some(3493200),
            Some(u32::MAX),
        ] {
            let account = material
                .account_export()
                .unwrap()
                .with_wallet_start_height(height)
                .unwrap();
            let message = Message::AccountExport(account);
            let frames = account_qr_frames(&message).unwrap();
            assert_eq!(frames.len(), 1);
            assert!(frames[0].size <= MAX_SIDE);
            let bytes = message.encode().unwrap();
            let value = account_display(&hex::encode(&bytes)).unwrap();
            let frozen = match height {
                None => include_str!("../../../app/test/fixtures/wallet-start/none.json"),
                Some(419200) => include_str!("../../../app/test/fixtures/wallet-start/419200.json"),
                Some(1643200) => {
                    include_str!("../../../app/test/fixtures/wallet-start/1643200.json")
                }
                Some(3493200) => {
                    include_str!("../../../app/test/fixtures/wallet-start/3493200.json")
                }
                Some(u32::MAX) => {
                    include_str!("../../../app/test/fixtures/wallet-start/4294967295.json")
                }
                _ => unreachable!("bounded public height fixture"),
            };
            let mut display: serde_json::Value = serde_json::from_slice(&value).unwrap();
            let coarse = display
                .as_object_mut()
                .unwrap()
                .remove("coarserFrames")
                .unwrap();
            assert_eq!(
                display,
                serde_json::from_str::<serde_json::Value>(frozen).unwrap()
            );
            let half = bytes.len().div_ceil(2);
            for (level, piece_size) in [half, half.div_ceil(2)].into_iter().enumerate() {
                let matrices = coarse[level].as_array().unwrap();
                let encoder =
                    UrFragmentEncoder::for_account_multipart(&message, piece_size).unwrap();
                let expected = qr_frames_from_encoder(encoder, 2 << level).unwrap();
                assert_eq!(matrices.len(), 2 << level);
                assert!(expected.iter().all(|frame| frame.size < frames[0].size));
                assert_eq!(coarse[level], serde_json::to_value(expected).unwrap());
            }
            if let Some(output) = std::env::var_os("VAULT_WALLET_START_DISPLAY_DIRECTORY") {
                let stem = height.map_or_else(|| "none".to_owned(), |v| v.to_string());
                let output = std::path::PathBuf::from(output);
                std::fs::create_dir_all(&output).unwrap();
                std::fs::write(
                    output.join(format!("{stem}.json")),
                    serde_json::to_vec(&display).unwrap(),
                )
                .unwrap();
                std::fs::write(output.join(format!("{stem}.cbor")), bytes).unwrap();
            }
        }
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
                assert_eq!(account_qr_frames(&message).unwrap().len(), 1);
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
    }
}
