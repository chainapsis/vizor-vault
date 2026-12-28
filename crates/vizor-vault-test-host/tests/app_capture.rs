//! Exercise the actual host binaries with an isolated build directory.
use std::{fs, process::Command};
use vizor_vault_protocol::{QrFrameEncoder, signing_round::SigningRoundResponse};

#[test]
fn package_and_cli_share_one_pinned_capture() {
    let temp = tempfile::tempdir().unwrap();
    let dir = temp.path();
    let tool = |binary: &str| {
        let source = std::path::Path::new(binary);
        let local = dir.join(source.file_name().unwrap());
        fs::copy(source, &local).unwrap();
        let mut command = Command::new(local);
        command.env_remove("VAULT_PROTOCOL_V1_STAGED_ROOT");
        command
    };
    let mut packager = tool(env!("CARGO_BIN_EXE_package_signing_round_app_e2e"));
    let mut verifier = tool(env!("CARGO_BIN_EXE_verify_signing_round_app_response"));
    let package = dir.join("package");
    let frame_file = dir.join("frames.json");
    let case = "base-ordinary-ironwood";
    verifier.args([case, "0"]).arg(&frame_file);
    assert!(packager.arg(&package).status().unwrap().success());

    for (index, count) in [11, 3].into_iter().enumerate() {
        let path = package
            .join("base-owned-transparent-two-round/rounds")
            .join(format!("{index:03}-request-frames.json"));
        let request: serde_json::Value = serde_json::from_slice(&fs::read(path).unwrap()).unwrap();
        assert_eq!(request["fragmentDataBytes"], 200);
        assert_eq!(request["frames"].as_array().unwrap().len(), count);
    }

    let authority = dir.join("signing-round-app-authority-protobuf-v1");
    let root = authority.join("originals");
    let response = fs::read(package.join(case).join("rounds/000-response.pb")).unwrap();
    let decoded = SigningRoundResponse::decode(&response).unwrap();
    let mut encoder = QrFrameEncoder::for_signing_round_response(&decoded, 100).unwrap();
    let mut frames = (0..encoder.fragment_count())
        .map(|_| encoder.next_frame().unwrap())
        .collect::<Vec<_>>();
    let write = |frames: &[zeroize::Zeroizing<Vec<u8>>]| {
        fs::write(&frame_file, serde_json::to_vec(frames).unwrap()).unwrap()
    };
    write(&frames);
    let result = verifier.output().unwrap();
    assert!(result.status.success());
    let receipt: serde_json::Value = serde_json::from_slice(&result.stdout).unwrap();
    assert_eq!(receipt["signatureCount"], 1);

    let reject = |command: &mut Command, reason: &str| {
        let output = command.output().unwrap();
        assert!(!output.status.success() && output.stdout.is_empty());
        assert!(String::from_utf8_lossy(&output.stderr).contains(reason));
    };
    frames.insert(1, frames[0].clone());
    write(&frames);
    reject(&mut verifier, "duplicate");
    frames.remove(1);
    write(&frames);
    let saved = dir.join("saved");
    fs::rename(&authority, &saved).unwrap();
    reject(&mut verifier, "missing app capture pin");
    assert!(!authority.exists());
    fs::rename(saved, &authority).unwrap();

    let sums = root.join("SHA256SUMS");
    let inventory = fs::read(&sums).unwrap();
    let mut again = tool(env!("CARGO_BIN_EXE_package_signing_round_app_e2e"));
    assert!(again.arg(dir.join("again")).status().unwrap().success());
    assert_eq!(fs::read(&sums).unwrap(), inventory);
    fs::write(&sums, b"changed").unwrap();
    reject(&mut verifier, "app capture inventory changed");
    let mut mismatch = tool(env!("CARGO_BIN_EXE_package_signing_round_app_e2e"));
    reject(
        mismatch.arg(dir.join("mismatch")),
        "app capture inventory changed",
    );
    assert!(!dir.join("mismatch").exists());
    fs::write(sums, inventory).unwrap();
    let original = root.join("testnet/base-ordinary-ironwood/members/000-original.pczt");
    fs::write(&original, b"changed").unwrap();
    reject(&mut verifier, "digest mismatch");
    fs::remove_file(original).unwrap();
    reject(&mut verifier, "fixture inventory mismatch");
}
