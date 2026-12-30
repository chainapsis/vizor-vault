//! Private child of the standalone desktop window. One synthetic Testnet device
//! per process. No network listener, control files, or automatic credentials.
//!
//! Each packet is an opcode, a big-endian u16 length, then bounded binary data.
//! Only a live mobile credential reservation can prompt for six ASCII digits.
//! The reply to a prompt is binary. PINs never enter JSON or argv.
use crate::{
    device::{Account, Command, Device, Network},
    display::Render,
    wallet::Result,
};
use serde_json::{Value, json};
use std::io::{self, IsTerminal, Read, Write};
use vizor_vault_mobile::VaultNativeStatus as Status;
use vizor_vault_protocol::MAX_QR_FRAME_BYTES;
use zeroize::{Zeroize, Zeroizing};

fn step(
    device: &mut Option<Device>,
    op: u8,
    data: Zeroizing<Vec<u8>>,
    credential: crate::wallet::ReadPin<'_>,
    stage: &mut &'static str,
) -> Result<Value> {
    let cmd = match (op, data.as_slice()) {
        (1, []) if device.is_none() => {
            *stage = "open";
            let vault = Device::open(Account::Base, false, Network::Testnet, credential)?;
            let ready = vault.desktop_ready()?;
            *device = Some(vault);
            return Ok(ready);
        }
        (3, [_, ..]) => {
            if !vizor_vault_protocol::is_protocol_frame(&data) {
                return Ok(json!({"event":"unsupported"}));
            }
            *stage = "transport";
            return device
                .as_mut()
                .ok_or(Status::InvalidHandle)?
                .camera_frame(data);
        }
        (4, _) if data.len() == 32 => {
            *stage = "approve";
            let binding = hex::encode(&*data);
            Command::Approve { binding }
        }
        (5, &[density, hi, lo]) => {
            *stage = "emit";
            Command::Next {
                density: Some(density as usize),
                slot: Some(u16::from_be_bytes([hi, lo]) as usize),
                render: Render::Modules,
            }
        }
        (6, []) => Command::Reject {},
        (7, []) => Command::Done {},
        (8, []) => Command::Cancel {},
        (9, []) => Command::Redisplay {},
        (12, []) => {
            return device
                .as_mut()
                .ok_or(Status::InvalidHandle)?
                .camera_hidden(stage);
        }
        (13, []) => Command::Cancel {},
        (14, edit) => {
            *stage = "profile";
            return device
                .as_ref()
                .ok_or(Status::InvalidHandle)?
                .desktop_profile(edit);
        }
        _ => return Err(Status::InvalidInput),
    };
    let device = device.as_mut().ok_or(Status::InvalidHandle)?;
    let mut reply = device.step(cmd, credential, stage)?;
    if matches!(op, 4 | 9) {
        reply["canonical_bytes"] = json!(device.desktop_response_bytes()?);
    }
    Ok(reply)
}

fn send(output: &mut impl Write, bytes: &[u8]) -> io::Result<()> {
    output.write_all(&(bytes.len() as u32).to_be_bytes())?;
    output.write_all(bytes)?;
    output.flush()
}

fn serve(mut input: impl Read, mut output: impl Write) -> io::Result<u8> {
    let mut device: Option<Device> = None;
    loop {
        let mut header = [0; 3];
        input.read_exact(&mut header)?;
        let [op, hi, lo] = header;
        let len = u16::from_be_bytes([hi, lo]) as usize;
        if len > MAX_QR_FRAME_BYTES {
            return Ok(20);
        }
        let mut data = Zeroizing::new(vec![0; len]);
        input.read_exact(&mut data)?;
        let mut stage = "control";
        // The first open authorizes Testnet activation and reads the selected
        // account commitment. Never retain that input across GUI commands.
        let mut digits = None::<Zeroizing<[u8; 6]>>;
        let mut cancelled = false;
        let mut prompt = |kind| {
            if !matches!((op, kind), (1, 8 | 9) | (2, 7 | 8) | (4, 7)) {
                return Err(Status::InvalidLease);
            }
            if let Some(pin) = &digits {
                return Ok(pin.clone());
            }
            send(&mut output, br#"{"event":"credential"}"#).map_err(|_| Status::Unavailable)?;
            let mut next = [0; 3];
            input
                .read_exact(&mut next)
                .map_err(|_| Status::Unavailable)?;
            if next == [8, 0, 0] {
                cancelled = true;
                return Err(Status::InvalidLease);
            }
            if next != [11, 0, 6] {
                return Err(Status::InvalidInput);
            }
            let mut pin = Zeroizing::new([0u8; 6]);
            input
                .read_exact(&mut pin[..])
                .map_err(|_| Status::Unavailable)?;
            if !pin.iter().all(u8::is_ascii_digit) {
                return Err(Status::InvalidInput);
            }
            if op == 1 {
                digits = Some(pin.clone());
            }
            Ok(pin)
        };
        let result = if matches!((op, data.as_slice()), (2, [0 | 1]) | (10, [])) {
            let account = data.first().map(|value| *value == 1);
            stage = if account.is_some() {
                "account"
            } else {
                "address"
            };
            match device
                .as_mut()
                .ok_or(Status::InvalidHandle)
                .and_then(|d| d.desktop_display(account, &mut prompt))
            {
                Ok(display)
                    if !display.bytes().is_empty() && display.bytes().len() <= 96 * 1024 =>
                {
                    send(&mut output, display.bytes())?;
                    continue;
                }
                Ok(_) => Err(Status::Internal),
                Err(status) => Err(status),
            }
        } else {
            step(&mut device, op, data, &mut prompt, &mut stage)
        };
        drop(digits);
        if cancelled {
            send(&mut output, br#"{"event":"cancelled"}"#)?;
            return Ok(0);
        }
        let (mut reply, exit) = match result {
            Ok(reply) => (reply, (op == 8).then_some(0)),
            Err(status) => {
                let (event, code, exit) = crate::failure(stage, status);
                (
                    json!({"event":event,"stage":stage,"code":code,"status":format!("{status:?}")}),
                    Some(exit),
                )
            }
        };
        let bytes = Zeroizing::new(serde_json::to_vec(&reply)?);
        if let Some(Value::Object(identity)) = reply.get_mut("identity") {
            for value in identity.values_mut() {
                if let Value::String(text) = value {
                    text.zeroize();
                }
            }
        }
        for key in ["modules", "review_json"] {
            if let Some(Value::String(value)) = reply.get_mut(key) {
                value.zeroize();
            }
        }
        if bytes.len() > crate::REVIEW_LINE {
            return Ok(30);
        }
        send(&mut output, &bytes)?;
        if let Some(code) = exit {
            return Ok(code);
        }
    }
}

pub(super) fn run() -> io::Result<u8> {
    if io::stdin().is_terminal() || io::stdout().is_terminal() {
        return Ok(20);
    }
    serve(io::stdin().lock(), io::stdout().lock())
}
