//! Host-only, single-device shell over the public mobile ABI.
//!
//! Use `vault-sim stdio` for one JSON line each way or
//! `vault-sim serve --listen 127.0.0.1:0 --port-file <new-path>` for
//! serial POST /command requests (application/json, numeric Host).
//! Start with {"v":2,"seq":1,"op":"open","account":"base","pq_keys":false}.
//! Increment seq per command. See device::Command for the closed schema.
//! In next, slot is the zero-based index within the selected density cycle.
//! The reply identifies the absolute product slot. PNG data is base64.
//! Restart the process to change accounts or reset after a terminal reply.
mod desktop;
mod device;
mod display;
mod http;
mod wallet;
use device::{Command, Device, Request};
use serde_json::json;
use std::{
    io::{self, BufRead, Read, Write},
    process::ExitCode,
};
use vizor_vault_mobile::VaultNativeStatus;
use zeroize::Zeroizing;
const LINE: usize = 8192;
const REVIEW_LINE: usize = LINE + 2 * vizor_vault_protocol::signing_limits::REVIEW_JSON_BYTES;

fn failure(stage: &str, status: VaultNativeStatus) -> (&'static str, &'static str, u8) {
    match status {
        VaultNativeStatus::UnsupportedRequest if stage == "sim" => {
            ("error", "unsupported_by_simulator", 20)
        }
        _ if stage == "sim" => ("error", "bad_command", 20),
        VaultNativeStatus::Pending if stage == "retire" => ("error", "timeout", 30),
        VaultNativeStatus::InvalidHandle => ("error", "bad_state", 20),
        VaultNativeStatus::Internal => ("error", "internal", 30),
        _ if stage == "control" => ("error", "bad_command", 20),
        _ => ("refused", "policy", 10),
    }
}

struct Session {
    device: Option<Device>,
    seq: u32,
}
impl Session {
    fn new() -> Self {
        Self {
            device: None,
            seq: 1,
        }
    }
    fn process(&mut self, line: &[u8]) -> (Zeroizing<Vec<u8>>, Option<u8>) {
        let seq = self.seq;
        let mut stage = "control";
        let result = (|| {
            let Request {
                v,
                seq: received,
                command,
            } = serde_json::from_slice(line).map_err(|_| VaultNativeStatus::InvalidInput)?;
            if v != 2 || seq != received || seq == u32::MAX {
                return Err(VaultNativeStatus::InvalidInput);
            }
            self.seq += 1;
            stage = match &command {
                Command::Open { .. } => "open",
                Command::SwitchNetwork { .. } => "network",
                Command::AccountQr { .. } => "account",
                Command::VerifyAddress { .. } => "verify_address",
                Command::Feed { .. } => "transport",
                Command::Review {} => "review",
                Command::Approve { .. } => "approve",
                Command::Next { .. } | Command::Redisplay {} => "emit",
                _ => "control",
            };
            match (&mut self.device, command) {
                (
                    None,
                    Command::Open {
                        account,
                        pq_keys,
                        network,
                    },
                ) => {
                    let device = Device::open(account, pq_keys, network, &mut wallet::fixture_pin)?;
                    let ready = device.ready();
                    self.device = Some(device);
                    Ok(ready)
                }
                (Some(device), cmd) => device.step(cmd, &mut wallet::fixture_pin, &mut stage),
                _ => Err(VaultNativeStatus::InvalidHandle),
            }
        })();
        let (mut reply, exit) = match result {
            Ok(value) => {
                let exit =
                    matches!(value["event"].as_str(), Some("closed" | "cancelled")).then_some(0);
                (value, exit)
            }
            Err(status) => {
                let (event, code, exit) = failure(stage, status);
                (
                    json!({"event":event,"stage":stage,"code":code,"status":format!("{status:?}")}),
                    Some(exit),
                )
            }
        };
        reply["seq"] = json!(seq);
        reply["v"] = json!(2);
        let limit = if reply["event"] == "reviewed" {
            REVIEW_LINE
        } else {
            LINE
        };
        let mut out = Zeroizing::new(serde_json::to_vec(&reply).expect("JSON value"));
        out.push(b'\n');
        if out.len() > limit {
            let error = json!({
                "v":2, "seq":seq, "event":"error", "stage":"emit",
                "code":"limit", "status":"ResponseLimit"
            });
            return (Zeroizing::new(format!("{error}\n").into_bytes()), Some(30));
        }
        (out, exit)
    }
}

fn stdio() -> io::Result<u8> {
    let mut session = Session::new();
    let mut input = io::stdin().lock();
    let mut out = io::stdout().lock();
    loop {
        let mut line = Zeroizing::new(Vec::with_capacity(LINE));
        input
            .by_ref()
            .take(LINE as u64)
            .read_until(b'\n', &mut line)?;
        if line.last() != Some(&b'\n') {
            return Ok(20);
        }
        let (reply, exit) = session.process(&line);
        out.write_all(&reply)?;
        out.flush()?;
        if let Some(code) = exit {
            return Ok(code);
        }
    }
}
fn run() -> io::Result<u8> {
    let args: Vec<_> = std::env::args().skip(1).collect();
    match args.as_slice() {
        [mode] if mode == "stdio" => stdio(),
        [mode] if mode == "gui-device" => desktop::run(),
        [mode, listen, addr, port, path]
            if mode == "serve" && listen == "--listen" && port == "--port-file" =>
        {
            http::serve(addr, path)
        }
        _ => Ok(20),
    }
}
fn main() -> ExitCode {
    std::panic::set_hook(Box::new(|_| {}));
    std::panic::catch_unwind(run)
        .ok()
        .and_then(io::Result::ok)
        .unwrap_or(30)
        .into()
}

#[cfg(test)]
mod tests;
