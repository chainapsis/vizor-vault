//! Exercise the same binary and anonymous pipe as the desktop bundle.
use base64::{Engine, engine::general_purpose::STANDARD};
use serde_json::Value;
use std::{
    io::{Read, Write},
    process::{Child, Command, Stdio},
};
use vizor_vault_protocol::{QrFrameEncoder, signing_round::SigningRoundRequest};
use zeroize::Zeroizing;

const TEST_PIN: &[u8] = b"012345";
const PAYMENT: &[u8] = include_bytes!(
    "../../../fixtures/hash-domains-v1/signing-round-v1/testnet/base-ordinary-ironwood/rounds/000-request.pb"
);

struct Window(Child);

impl Window {
    fn start() -> Self {
        Self(
            Command::new(env!("CARGO_BIN_EXE_vault-sim"))
                .arg("gui-device")
                .stdin(Stdio::piped())
                .stdout(Stdio::piped())
                .spawn()
                .unwrap(),
        )
    }

    fn unlock() -> Self {
        let mut window = Self::start();
        window.send(1, &[], "credential");
        let ready = window.send(11, TEST_PIN, "ready");
        assert_eq!(ready["network"], "testnet");
        window
    }

    fn send(&mut self, op: u8, data: &[u8], event: &str) -> Value {
        let input = self.0.stdin.as_mut().unwrap();
        let len = u16::try_from(data.len()).unwrap().to_be_bytes();
        input.write_all(&[op, len[0], len[1]]).unwrap();
        input.write_all(data).unwrap();
        input.flush().unwrap();
        let output = self.0.stdout.as_mut().unwrap();
        let mut header = [0; 4];
        output.read_exact(&mut header).unwrap();
        let size = u32::from_be_bytes(header) as usize;
        assert!(
            (1..=8192 + 2 * vizor_vault_protocol::signing_limits::REVIEW_JSON_BYTES)
                .contains(&size)
        );
        let mut bytes = Zeroizing::new(vec![0; size]);
        output.read_exact(&mut bytes).unwrap();
        if event == "display" {
            assert!((5..=96 * 1024).contains(&size));
            let len = u32::from_be_bytes(bytes[..4].try_into().unwrap()) as usize;
            assert!((1..=1024).contains(&len));
            return serde_json::from_slice(&bytes[4..4 + len]).unwrap();
        }
        let reply: Value = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(reply["event"], event, "unexpected event for opcode {op}");
        reply
    }

    fn review(&mut self) -> Vec<u8> {
        let mut encoder = payment();
        for _ in 1..encoder.fragment_count() {
            self.send(3, &encoder.next_frame().unwrap(), "progress");
        }
        let complete = self.send(3, &encoder.next_frame().unwrap(), "scan_ready");
        assert!(complete.get("binding").is_none() && complete.get("review_json").is_none());
        let reply = self.send(12, &[], "reviewed");
        let raw: Value = serde_json::from_str(reply["review_json"].as_str().unwrap()).unwrap();
        assert!(raw["review_binding"] == reply["binding"] && raw["purpose"] == "payment");
        hex::decode(reply["binding"].as_str().unwrap()).unwrap()
    }

    fn expect_exit(mut self, code: i32) {
        assert_eq!(self.0.wait().unwrap().code(), Some(code));
        let mut byte = [0];
        assert_eq!(self.0.stdout.as_mut().unwrap().read(&mut byte).unwrap(), 0);
    }
}
impl Drop for Window {
    fn drop(&mut self) {
        self.0.stdin.take();
        let _ = self.0.wait();
    }
}

fn payment() -> QrFrameEncoder {
    QrFrameEncoder::for_signing_round_request(&SigningRoundRequest::decode(PAYMENT).unwrap(), 300)
        .unwrap()
}

#[test]
fn desktop_requires_separate_live_pin_prompts_and_renders_the_mobile_grid() {
    let mut window = Window::unlock();
    assert_eq!(window.send(10, &[], "display")["kind"], "receiveAddress");
    for mode in [0, 1] {
        window.send(2, &[mode], "credential");
        let display = window.send(11, TEST_PIN, "display");
        assert_eq!(display["kind"], "account");
        assert_eq!(display["network"], "testnet");
        assert_eq!(
            display["quantumStorage"].as_bool().unwrap_or(false),
            mode == 1
        );
    }
    window.review();
    window.send(6, &[], "rejected");
    let binding = window.review();
    window.send(4, &binding, "credential");
    window.send(11, TEST_PIN, "response_ready");
    let reply = window.send(5, &[0, 0, 0], "frame");
    let size = reply["side"].as_u64().unwrap() as usize;
    let modules = Zeroizing::new(STANDARD.decode(reply["modules"].as_str().unwrap()).unwrap());
    assert_eq!(modules.len(), (size * size).div_ceil(8));
    assert!(reply.get("frame").is_none());
    window.send(7, &[], "ready");
    window.send(8, &[], "cancelled");
    window.expect_exit(0);
}

#[test]
fn desktop_refuses_wrong_digits_and_a_changed_review_before_display() {
    for stage in ["open", "account", "finish"] {
        let mut window = if stage == "open" {
            Window::start()
        } else {
            Window::unlock()
        };
        match stage {
            "open" => {
                window.send(1, &[], "credential");
            }
            "account" => {
                window.send(2, &[0], "credential");
            }
            _ => {
                let binding = window.review();
                window.send(4, &binding, "credential");
            }
        }
        let refusal = window.send(11, b"111111", "refused");
        assert_eq!(refusal["stage"], stage);
        assert!(refusal.get("modules").is_none());
        window.expect_exit(10);
    }
    let mut window = Window::unlock();
    let mut binding = window.review();
    binding[0] ^= 1;
    assert_eq!(
        window.send(4, &binding, "refused")["status"],
        "BindingMismatch"
    );
    window.expect_exit(10);
}

#[test]
fn desktop_closes_on_cancellation_and_unexpected_input() {
    let mut window = Window::unlock();
    window.send(3, &payment().next_frame().unwrap(), "progress");
    window.send(8, &[], "cancelled");
    window.expect_exit(0);
    let mut window = Window::unlock();
    let binding = window.review();
    window.send(4, &binding, "credential");
    window.send(8, &[], "cancelled");
    window.expect_exit(0);

    let mut window = Window::start();
    window.send(11, TEST_PIN, "error");
    window.expect_exit(20);
    let mut window = Window::start();
    window
        .0
        .stdin
        .as_mut()
        .unwrap()
        .write_all(&[3, 0xff, 0xff])
        .unwrap();
    window.expect_exit(20);
}

#[test]
fn desktop_profile_is_bound_to_the_current_mobile_wallet() {
    let mut window = Window::start();
    window.send(1, &[], "credential");
    let ready = window.send(11, TEST_PIN, "ready");
    let mut edit = hex::decode(ready["identity"]["session"].as_str().unwrap()).unwrap();
    edit.extend_from_slice(b"\x03Travel");
    let reply = window.send(14, &edit, "ready");
    assert_eq!(reply["identity"]["name"], "Travel");
    assert_eq!(reply["identity"]["savedName"], "Travel");
    assert_eq!(reply["identity"]["savedAvatar"], 3);
    assert_eq!(
        reply["identity"]["generation"],
        ready["identity"]["generation"]
    );
    assert_ne!(reply["identity"]["session"], ready["identity"]["session"]);
    // The old native selection cannot be reused for another save.
    window.send(14, &edit, "refused");
}

#[test]
fn desktop_cancels_partial_and_complete_captures_before_the_review() {
    let mut window = Window::unlock();
    window.send(3, &[0, 0xff, 0x20], "unsupported");
    let mut frames = payment();
    window.send(3, &frames.next_frame().unwrap(), "progress");
    window.send(13, &[], "cancelled");
    let mut frames = payment();
    for _ in 1..frames.fragment_count() {
        window.send(3, &frames.next_frame().unwrap(), "progress");
    }
    window.send(3, &frames.next_frame().unwrap(), "scan_ready");
    window.send(13, &[], "cancelled");
    window.review();
    window.send(6, &[], "rejected");
}
