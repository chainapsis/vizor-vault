//! Online-only QR display and independent checks of frozen synthetic messages.

use std::{fs, path::Path};

use anyhow::{Context, Result, ensure};
use haze_protocol::{AccountCapabilities, Message, UrFragmentEncoder};
use qrcode::{Color, EcLevel, QrCode, render::svg};
use serde_json::json;

const REQUEST: &[u8] = include_bytes!("../../../fixtures/ordinary-send/request.cbor");
const ACCOUNT: &[u8] = include_bytes!("../../../fixtures/native-vault/account-export.cbor");
const VAULT_REQUEST: &[u8] = include_bytes!("../../../fixtures/native-vault/request.cbor");
const FROZEN_ACCOUNT_CAPABILITIES: u32 = 3;
const ADVANCED_ACCOUNT_CAPABILITIES: u32 = 7;
const MAX_FRAGMENT_DATA_BYTES: usize = 250;
const SCALE: usize = 4;
const QUIET: usize = 4;

pub fn write_fixture(destination: &Path) -> Result<()> {
    write_message(
        destination,
        REQUEST,
        MAX_FRAGMENT_DATA_BYTES,
        "SigningRequest",
    )
}

pub fn write_account_fixture(destination: &Path) -> Result<()> {
    write_message(destination, ACCOUNT, 256, "AccountExport")
}

pub fn write_advanced_account_fixture(destination: &Path) -> Result<()> {
    let account = advanced_account_bytes()?;
    write_message(destination, &account, 256, "AccountExport")?;
    fs::write(destination.join("account-export.cbor"), account)?;
    Ok(())
}

fn advanced_account_bytes() -> Result<Vec<u8>> {
    advanced_account_bytes_from(ACCOUNT)
}

fn advanced_account_bytes_from(frozen: &[u8]) -> Result<Vec<u8>> {
    let Message::AccountExport(mut account) = Message::decode(frozen)? else {
        anyhow::bail!("expected frozen account export");
    };
    ensure!(
        frozen == ACCOUNT,
        "expected exact frozen native-vault account"
    );
    let known_baseline =
        AccountCapabilities::VERIFY_ORCHARD_RECEIVE | AccountCapabilities::SIGN_IRONWOOD;
    ensure!(
        known_baseline == FROZEN_ACCOUNT_CAPABILITIES
            && account.capabilities.0 == FROZEN_ACCOUNT_CAPABILITIES,
        "expected frozen native-vault capability 3"
    );
    let identity = (
        account.network,
        account.account_index,
        account.seed_fingerprint,
        account.canonical_ufvk.clone(),
        account.account_commitment,
    );
    let fixed_advanced = known_baseline | AccountCapabilities::SIGN_MIXED_POOL_V1;
    ensure!(
        fixed_advanced == ADVANCED_ACCOUNT_CAPABILITIES,
        "expected fixed advanced capability 7"
    );
    account.capabilities = AccountCapabilities::new(fixed_advanced)?;
    let advanced = Message::AccountExport(account).encode()?;
    let Message::AccountExport(decoded) = Message::decode(&advanced)? else {
        anyhow::bail!("expected advanced account export");
    };
    ensure!(
        decoded.capabilities.0 == ADVANCED_ACCOUNT_CAPABILITIES,
        "expected fixed advanced capability 7"
    );
    ensure!(
        (
            decoded.network,
            decoded.account_index,
            decoded.seed_fingerprint,
            decoded.canonical_ufvk,
            decoded.account_commitment,
        ) == identity,
        "advanced account identity differs from frozen native-vault account"
    );
    Ok(advanced)
}

/// Export deterministic public vectors for an independent companion codec.
/// This writes no spending material and does not perform account import.
pub fn write_companion_account_vectors(destination: &Path) -> Result<()> {
    let mut cases = Vec::new();
    for (name, bytes) in [
        (
            "ordinary-send",
            include_bytes!("../../../fixtures/ordinary-send/account-export.cbor").as_slice(),
        ),
        ("native-vault", ACCOUNT),
    ] {
        let message = Message::decode(bytes)?;
        let Message::AccountExport(account) = &message else {
            anyhow::bail!("expected canonical account export");
        };
        ensure!(
            message.encode()? == bytes,
            "account vector is not canonical"
        );
        let mut single = UrFragmentEncoder::new(&message, 1536)?;
        ensure!(
            single.fragment_count() == 1,
            "account exceeds single vector cap"
        );
        let single_ur = single.next_fragment()?;
        let mut multipart = UrFragmentEncoder::new(&message, 256)?;
        let count = multipart.fragment_count();
        let frames = (0..count + 12)
            .map(|_| multipart.next_fragment())
            .collect::<Result<Vec<_>, _>>()?;
        cases.push(json!({
            "name": name,
            "envelope_hex": hex::encode(bytes),
            "envelope_sha256": hex::encode(crate::fixture::sha256(bytes)),
            "network_id": account.network as u8,
            "account_index": account.account_index,
            "seed_fingerprint": hex::encode(account.seed_fingerprint.as_bytes()),
            "capabilities": account.capabilities.0,
            "account_commitment": hex::encode(account.account_commitment.as_bytes()),
            "single_ur": single_ur,
            "fragment_data_bytes": 256,
            "primary_frames": &frames[..count],
            "fountain_frames": frames,
        }));
    }
    fs::write(
        destination,
        serde_json::to_vec_pretty(&json!({
            "schema": "vizor.offline-account-vectors.v1",
            "synthetic": true,
            "cases": cases,
        }))?,
    )?;
    Ok(())
}

pub fn write_vault_request_fixture(destination: &Path) -> Result<()> {
    write_message(
        destination,
        VAULT_REQUEST,
        MAX_FRAGMENT_DATA_BYTES,
        "SigningRequest",
    )
}

pub fn write_response_fixture(destination: &Path, bytes: &[u8]) -> Result<()> {
    ensure!(bytes.len() <= 1536, "response exceeds display input bound");
    let message = Message::decode(bytes)?;
    ensure!(
        matches!(message, Message::SigningResponse(_)),
        "expected signing response"
    );
    ensure!(message.encode()? == bytes, "response must be canonical");
    write_message(destination, bytes, 256, "SigningResponse")
}

fn write_message(
    destination: &Path,
    bytes: &[u8],
    fragment_bytes: usize,
    kind: &str,
) -> Result<()> {
    let message = Message::decode(bytes).context("decode frozen synthetic message")?;
    let mut encoder = UrFragmentEncoder::new(&message, fragment_bytes)?;
    let count = encoder.fragment_count();
    let mut frames = Vec::with_capacity(count);
    let mut images = Vec::with_capacity(count);
    fs::create_dir_all(destination)?;
    for index in 0..count {
        let fragment = encoder.next_fragment()?;
        let code = QrCode::with_error_correction_level(fragment.as_bytes(), EcLevel::M)?;
        let image = code
            .render::<svg::Color>()
            .dark_color(svg::Color("#000000"))
            .light_color(svg::Color("#ffffff"))
            .quiet_zone(true)
            .module_dimensions(SCALE as u32, SCALE as u32)
            .build();
        let file = format!("frame-{index:03}");
        fs::write(destination.join(format!("{file}.svg")), &image)?;
        fs::write(destination.join(format!("{file}.pgm")), raster(&code))?;
        frames.push(fragment);
        images.push(image);
    }
    fs::write(
        destination.join("frames.json"),
        serde_json::to_vec_pretty(&json!({
            "synthetic": true, "message": kind, "maxFragmentDataBytes": fragment_bytes,
            "cadenceMs": 250, "quietZoneModules": QUIET, "moduleScale": SCALE,
            "frames": frames,
        }))?,
    )?;
    let data = serde_json::to_string(&images)?;
    let html = format!(
        r##"<!doctype html>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'">
<title>Synthetic QR request</title>
<style>body{{font:16px system-ui;max-width:760px;margin:24px auto;padding:0 16px;background:#fff;color:#000}}#qr{{max-width:640px}}svg{{width:100%;height:auto;shape-rendering:crispEdges}}button{{font:inherit;padding:8px 16px}}</style>
<h1>Synthetic QR request</h1>
<p>Frozen test account only. No signing or funds. Scan with the offline review prototype.</p>
<div id="qr"></div><p id="status"></p><button id="pause">Pause</button>
<script>
const frames={data}; let index=0, paused=false;
function draw(){{document.getElementById('qr').innerHTML=frames[index];document.getElementById('status').textContent=`Frame ${{index+1}} / ${{frames.length}} · 250 ms`;}}
document.getElementById('pause').onclick=()=>{{paused=!paused;document.getElementById('pause').textContent=paused?'Resume':'Pause';}};
document.addEventListener('visibilitychange',()=>{{if(document.hidden){{paused=true;document.getElementById('pause').textContent='Resume';}}}});
draw();setInterval(()=>{{if(!paused&&!document.hidden){{index=(index+1)%frames.length;draw();}}}},250);
</script>"##
    );
    fs::write(destination.join("index.html"), html)?;
    println!(
        "Wrote {count} synthetic QR frames and local display to {}",
        destination.display()
    );
    Ok(())
}

pub fn verify_account_frames(path: &Path) -> Result<()> {
    verify_frames(path, ACCOUNT, 6)
}

pub fn verify_advanced_account_frames(path: &Path) -> Result<()> {
    verify_frames(path, &advanced_account_bytes()?, 6)
}

pub fn verify_vault_request_frames(path: &Path) -> Result<()> {
    verify_frames(path, VAULT_REQUEST, 128)
}

pub fn verify_response_frames(path: &Path, original: &[u8]) -> Result<()> {
    ensure!(
        original.len() <= 1536,
        "response exceeds display input bound"
    );
    ensure!(
        matches!(Message::decode(original)?, Message::SigningResponse(_)),
        "expected signing response"
    );
    verify_frames(path, original, 6)
}

pub fn verify_linked_tex_response_frames(path: &Path, original: &[u8]) -> Result<()> {
    ensure!(
        original.len() <= 1536,
        "response exceeds display input bound"
    );
    ensure!(
        matches!(Message::decode(original)?, Message::LinkedTexResponse(_)),
        "expected linked-TEX response"
    );
    verify_frames(path, original, 6)
}

pub fn verify_tex_account_extension_frames(path: &Path, original: &[u8]) -> Result<()> {
    ensure!(
        original.len() <= 1536,
        "extension exceeds display input bound"
    );
    let Message::TexAccountExtension(extension) = Message::decode(original)? else {
        anyhow::bail!("expected TEX account extension");
    };
    ensure!(
        extension.network == haze_protocol::NetworkId::Testnet
            && extension.account_index == 0
            && extension.capabilities.0 == haze_protocol::TexCapabilities::SIGN_LINKED_TEX,
        "unsupported TEX account extension"
    );
    verify_frames(path, original, 6)
}

pub fn verify_independent_response_frames(path: &Path, original: &[u8]) -> Result<()> {
    ensure!(
        original.len() <= 1536,
        "response exceeds display input bound"
    );
    ensure!(
        matches!(
            Message::decode(original)?,
            Message::IndependentBatchResponse(_)
        ),
        "expected independent batch response"
    );
    verify_frames(path, original, 6)
}

fn verify_frames(path: &Path, original: &[u8], maximum_frames: usize) -> Result<()> {
    use haze_protocol::{ReceiveStatus, UrReassembler};
    use std::{io::Read, time::Duration};
    let mut bytes = Vec::new();
    fs::File::open(path)?
        .take(96 * 1024 + 1)
        .read_to_end(&mut bytes)?;
    ensure!(bytes.len() <= 96 * 1024, "frame report exceeds bound");
    let report: serde_json::Value = serde_json::from_slice(&bytes)?;
    let frames = report["frames"]
        .as_array()
        .context("missing decoded frames")?;
    ensure!(
        !frames.is_empty() && frames.len() <= maximum_frames,
        "invalid frame count"
    );
    let mut receiver = UrReassembler::new();
    let mut complete = false;
    for (index, frame) in frames.iter().enumerate() {
        let frame = frame.as_str().context("invalid decoded fragment")?;
        ensure!(frame.len() <= 2048, "decoded fragment exceeds bound");
        if let ReceiveStatus::Complete(message) = receiver.receive(frame, Duration::ZERO)? {
            ensure!(
                index + 1 == frames.len(),
                "unexpected frames after completion"
            );
            ensure!(
                message.encode()? == original,
                "decoded message differs from original public fixture"
            );
            complete = true;
        }
    }
    ensure!(complete, "QR did not complete");
    println!(
        "Verified QR frames against the exact original public CBOR; companion and camera remain unverified."
    );
    Ok(())
}

fn raster(code: &QrCode) -> Vec<u8> {
    let modules = code.width();
    let width = (modules + 2 * QUIET) * SCALE;
    let mut image = format!("P5\n{width} {width}\n255\n").into_bytes();
    for y in 0..width {
        for x in 0..width {
            let mx = x / SCALE;
            let my = y / SCALE;
            let dark = mx >= QUIET
                && my >= QUIET
                && mx < modules + QUIET
                && my < modules + QUIET
                && code[(mx - QUIET, my - QUIET)] == Color::Dark;
            image.push(if dark { 0 } else { 255 });
        }
    }
    image
}

#[cfg(test)]
mod tests {
    use super::*;
    use haze_protocol::{ReceiveStatus, UrReassembler};
    use std::time::Duration;

    #[test]
    fn companion_account_vectors_reproduce_both_public_accounts() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("account-vectors.json");
        write_companion_account_vectors(&path).unwrap();
        let actual = fs::read(&path).unwrap();
        assert_eq!(
            actual,
            include_bytes!("../../../fixtures/companion-account/vectors.json")
        );
        let document: serde_json::Value = serde_json::from_slice(&actual).unwrap();
        assert_eq!(document["synthetic"], true);
        let cases = document["cases"].as_array().unwrap();
        assert_eq!(cases.len(), 2);
        for (case, original) in cases.iter().zip([
            include_bytes!("../../../fixtures/ordinary-send/account-export.cbor").as_slice(),
            ACCOUNT,
        ]) {
            assert_eq!(
                hex::decode(case["envelope_hex"].as_str().unwrap()).unwrap(),
                original
            );
            assert_eq!(
                case["envelope_sha256"],
                hex::encode(crate::fixture::sha256(original))
            );
            for key in ["single_ur", "primary_frames", "fountain_frames"] {
                let frames: Vec<&str> = if key == "single_ur" {
                    vec![case[key].as_str().unwrap()]
                } else {
                    let skip = if key == "fountain_frames" {
                        case["primary_frames"].as_array().unwrap().len()
                    } else {
                        0
                    };
                    case[key]
                        .as_array()
                        .unwrap()
                        .iter()
                        .skip(skip)
                        .map(|frame| frame.as_str().unwrap())
                        .collect()
                };
                let mut receiver = UrReassembler::new();
                let mut recovered = None;
                for frame in frames {
                    if let ReceiveStatus::Complete(message) =
                        receiver.receive(frame, Duration::ZERO).unwrap()
                    {
                        recovered = Some(message.encode().unwrap());
                        break;
                    }
                }
                assert_eq!(recovered.as_deref(), Some(original));
            }
        }
    }

    #[test]
    fn generated_frames_reassemble_exact_frozen_request_and_have_white_quiet_zone() {
        let destination = tempfile::tempdir().unwrap();
        write_fixture(destination.path()).unwrap();
        let manifest: serde_json::Value =
            serde_json::from_slice(&fs::read(destination.path().join("frames.json")).unwrap())
                .unwrap();
        let frames = manifest["frames"].as_array().unwrap();
        assert!(frames.len() > 1);
        let mut receiver = UrReassembler::new();
        for (index, frame) in frames.iter().enumerate() {
            let frame = frame.as_str().unwrap();
            let status = receiver.receive(frame, Duration::ZERO).unwrap();
            if index + 1 == frames.len() {
                let ReceiveStatus::Complete(message) = status else {
                    panic!("not complete")
                };
                assert_eq!(message.encode().unwrap(), REQUEST);
            }
            let code = QrCode::with_error_correction_level(frame.as_bytes(), EcLevel::M).unwrap();
            let pgm = fs::read(destination.path().join(format!("frame-{index:03}.pgm"))).unwrap();
            let width = (code.width() + 2 * QUIET) * SCALE;
            let header = format!("P5\n{width} {width}\n255\n");
            assert!(pgm.starts_with(header.as_bytes()));
            let pixels = &pgm[header.len()..];
            assert_eq!(pixels.len(), width * width);
            for y in 0..width {
                for x in 0..width {
                    let pixel = pixels[y * width + x];
                    assert!(pixel == 0 || pixel == 255);
                    if x < QUIET * SCALE
                        || y < QUIET * SCALE
                        || x >= width - QUIET * SCALE
                        || y >= width - QUIET * SCALE
                    {
                        assert_eq!(pixel, 255);
                    }
                }
            }
        }
    }

    #[test]
    fn account_verifier_requires_exact_original_account_and_complete_bounded_frames() {
        let directory = tempfile::tempdir().unwrap();
        write_account_fixture(directory.path()).unwrap();
        let path = directory.path().join("frames.json");
        verify_account_frames(&path).unwrap();
        let mut manifest: serde_json::Value =
            serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        manifest["frames"].as_array_mut().unwrap().pop();
        fs::write(&path, serde_json::to_vec(&manifest).unwrap()).unwrap();
        assert!(verify_account_frames(&path).is_err());
        write_fixture(directory.path()).unwrap();
        assert!(verify_account_frames(&path).is_err());
        fs::write(&path, vec![0; 96 * 1024 + 1]).unwrap();
        assert!(verify_account_frames(&path).is_err());
    }

    #[test]
    fn advanced_account_qr_is_canonical_capability_seven_and_cross_rejected() {
        let advanced = advanced_account_bytes().unwrap();
        let Message::AccountExport(advanced_export) = Message::decode(&advanced).unwrap() else {
            panic!("expected advanced account export")
        };
        let Message::AccountExport(frozen_export) = Message::decode(ACCOUNT).unwrap() else {
            panic!("expected frozen account export")
        };
        assert_eq!(
            advanced_export.capabilities.0,
            ADVANCED_ACCOUNT_CAPABILITIES
        );
        assert_eq!(frozen_export.capabilities.0, FROZEN_ACCOUNT_CAPABILITIES);
        assert_eq!(advanced_export.network, frozen_export.network);
        assert_eq!(advanced_export.account_index, frozen_export.account_index);
        assert_eq!(
            advanced_export.seed_fingerprint,
            frozen_export.seed_fingerprint
        );
        assert_eq!(advanced_export.canonical_ufvk, frozen_export.canonical_ufvk);
        assert_eq!(
            advanced_export.account_commitment,
            frozen_export.account_commitment
        );
        assert_eq!(
            Message::decode(&advanced).unwrap().encode().unwrap(),
            advanced
        );

        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("frames.json");
        write_advanced_account_fixture(directory.path()).unwrap();
        let written = fs::read(directory.path().join("account-export.cbor")).unwrap();
        assert_eq!(written, advanced);
        let Message::AccountExport(written_export) = Message::decode(&written).unwrap() else {
            panic!("expected written advanced account export")
        };
        assert_eq!(written_export.capabilities.0, ADVANCED_ACCOUNT_CAPABILITIES);
        assert_eq!(
            Message::AccountExport(written_export).encode().unwrap(),
            written
        );
        verify_advanced_account_frames(&path).unwrap();
        assert!(verify_account_frames(&path).is_err());
        write_account_fixture(directory.path()).unwrap();
        verify_account_frames(&path).unwrap();
        assert!(verify_advanced_account_frames(&path).is_err());
    }

    #[test]
    fn advanced_account_derivation_rejects_unknown_capability_and_other_account() {
        let mut unknown = ACCOUNT.to_vec();
        // Canonical CBOR encodes this small capability in one byte, before bstr32.
        let capability = unknown.len() - 35;
        assert_eq!(&unknown[capability..capability + 3], &[3, 0x58, 0x20]);
        unknown[capability] = 8;
        assert!(Message::decode(&unknown).is_err());
        assert!(advanced_account_bytes_from(&unknown).is_err());
        let other = include_bytes!("../../../fixtures/ordinary-send/account-export.cbor");
        assert!(advanced_account_bytes_from(other).is_err());

        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("frames.json");
        write_message(directory.path(), other, 256, "AccountExport").unwrap();
        assert!(verify_advanced_account_frames(&path).is_err());
    }

    #[test]
    fn vault_request_frames_require_the_original_vault_account_request() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("frames.json");
        write_vault_request_fixture(directory.path()).unwrap();
        verify_vault_request_frames(&path).unwrap();
        assert!(verify_account_frames(&path).is_err());
        let mut manifest: serde_json::Value =
            serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        manifest["frames"].as_array_mut().unwrap().pop();
        fs::write(&path, serde_json::to_vec(&manifest).unwrap()).unwrap();
        assert!(verify_vault_request_frames(&path).is_err());
        write_fixture(directory.path()).unwrap();
        assert!(verify_vault_request_frames(&path).is_err());
        fs::write(&path, vec![0; 96 * 1024 + 1]).unwrap();
        assert!(verify_vault_request_frames(&path).is_err());
    }

    #[test]
    fn response_frames_require_exact_canonical_complete_response() {
        let original = include_bytes!("../../../fixtures/native-vault/response.cbor");
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("frames.json");
        write_response_fixture(directory.path(), original).unwrap();
        verify_response_frames(&path, original).unwrap();
        assert!(
            verify_response_frames(
                &path,
                include_bytes!("../../../fixtures/ordinary-send/response.cbor")
            )
            .is_err()
        );
        assert!(verify_response_frames(&path, ACCOUNT).is_err());
        assert!(write_response_fixture(directory.path(), ACCOUNT).is_err());
        assert!(write_response_fixture(directory.path(), &vec![0; 1537]).is_err());
        let mut report: serde_json::Value =
            serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        let extra = report["frames"][0].clone();
        report["frames"].as_array_mut().unwrap().push(extra);
        fs::write(&path, serde_json::to_vec(&report).unwrap()).unwrap();
        assert!(verify_response_frames(&path, original).is_err());
        report["frames"] = json!([]);
        fs::write(&path, serde_json::to_vec(&report).unwrap()).unwrap();
        assert!(verify_response_frames(&path, original).is_err());
        fs::write(&path, vec![0; 96 * 1024 + 1]).unwrap();
        assert!(verify_response_frames(&path, original).is_err());
    }

    #[test]
    fn independent_response_frames_require_the_exact_complete_profile() {
        let original = include_bytes!(
            "../../haze-mobile/test-fixtures/independent-batch-native-vault/response.cbor"
        );
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("frames.json");
        write_message(directory.path(), original, 256, "IndependentBatchResponse").unwrap();
        verify_independent_response_frames(&path, original).unwrap();
        assert!(verify_response_frames(&path, original).is_err());
        assert!(verify_independent_response_frames(&path, ACCOUNT).is_err());
        assert!(verify_independent_response_frames(&path, &vec![0; 1537]).is_err());
        assert!(
            verify_independent_response_frames(
                &path,
                include_bytes!("../../../fixtures/native-vault/response.cbor")
            )
            .is_err()
        );
        let report: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        let mut incomplete = report.clone();
        incomplete["frames"].as_array_mut().unwrap().pop();
        fs::write(&path, serde_json::to_vec(&incomplete).unwrap()).unwrap();
        assert!(verify_independent_response_frames(&path, original).is_err());
        let mut duplicated = report.clone();
        duplicated["frames"]
            .as_array_mut()
            .unwrap()
            .push(report["frames"][0].clone());
        fs::write(&path, serde_json::to_vec(&duplicated).unwrap()).unwrap();
        assert!(verify_independent_response_frames(&path, original).is_err());
        fs::write(&path, vec![0; 96 * 1024 + 1]).unwrap();
        assert!(verify_independent_response_frames(&path, original).is_err());
    }

    #[test]
    fn linked_tex_and_extension_qr_verifiers_require_distinct_complete_originals() {
        let response =
            include_bytes!("../../haze-mobile/test-fixtures/linked-tex-native-vault/response.cbor")
                .as_slice();
        let extension = include_bytes!(
            "../../haze-mobile/test-fixtures/linked-tex-native-vault/tex-account-extension.cbor"
        )
        .as_slice();
        type FrameVerifier = fn(&Path, &[u8]) -> Result<()>;
        let cases: [(&[u8], FrameVerifier); 2] = [
            (response, verify_linked_tex_response_frames),
            (extension, verify_tex_account_extension_frames),
        ];
        for (original, verify) in cases {
            let directory = tempfile::tempdir().unwrap();
            let path = directory.path().join("frames.json");
            write_message(directory.path(), original, 256, "public linked-TEX vector").unwrap();
            verify(&path, original).unwrap();
            assert!(verify_response_frames(&path, original).is_err());
            assert!(verify_independent_response_frames(&path, original).is_err());
            assert!(verify(&path, ACCOUNT).is_err());
            assert!(verify(&path, &vec![0; 1537]).is_err());
            let report: serde_json::Value =
                serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
            let mut incomplete = report.clone();
            incomplete["frames"].as_array_mut().unwrap().pop();
            fs::write(&path, serde_json::to_vec(&incomplete).unwrap()).unwrap();
            assert!(verify(&path, original).is_err());
            let mut repeated = report.clone();
            repeated["frames"]
                .as_array_mut()
                .unwrap()
                .push(report["frames"][0].clone());
            fs::write(&path, serde_json::to_vec(&repeated).unwrap()).unwrap();
            assert!(verify(&path, original).is_err());
        }
    }
}
