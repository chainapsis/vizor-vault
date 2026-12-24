//! Runs a signing round against the Vault simulator, which uses the same Rust
//! signing code as the phone app.
//!
//! cargo run --example simulator_round -- <path to vault-sim> \
//!   <vault>/fixtures/native-producer-roundtrip/testnet-ordinary

use std::{
    error::Error,
    fs,
    io::{BufRead, BufReader, Write},
    path::PathBuf,
    process::{Child, ChildStdout, Command, Stdio},
};

use companion_wallet::{
    pairing::AccountScanner,
    signing::{self, ResponseScanner, Transaction},
    transport::FrameCycle,
};
use serde_json::{Value, json};
use vault_protocol::NetworkId;

type Result<T> = std::result::Result<T, Box<dyn Error>>;

// ANCHOR: simulator
struct Simulator {
    child: Child,
    output: BufReader<ChildStdout>,
    seq: u32,
}

impl Simulator {
    fn start(path: &str) -> Result<Self> {
        let mut child = Command::new(path)
            .arg("stdio")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()?;
        let output = BufReader::new(child.stdout.take().ok_or("no output")?);
        Ok(Self {
            child,
            output,
            seq: 0,
        })
    }

    /// Sends one command and returns the reply if it is the expected event.
    fn send(&mut self, mut command: Value, event: &str) -> Result<Value> {
        self.seq += 1;
        command["v"] = json!(2);
        command["seq"] = json!(self.seq);
        writeln!(self.child.stdin.as_ref().ok_or("closed")?, "{command}")?;
        let mut line = String::new();
        self.output.read_line(&mut line)?;
        let reply: Value = serde_json::from_str(&line)?;
        if reply["event"] != event {
            // Name the step only. Replies can hold addresses and amounts.
            return Err(format!(
                "expected {event}, got {} {} {}",
                reply["event"], reply["stage"], reply["status"]
            )
            .into());
        }
        Ok(reply)
    }

    fn next_frame(&mut self) -> Result<Vec<u8>> {
        let mut reply = self.send(json!({"op": "next", "render": "bytes"}), "frame")?;
        Ok(serde_json::from_value(reply["frame"].take())?)
    }
}
// ANCHOR_END: simulator

fn random_id() -> Result<[u8; 32]> {
    let mut id = [0; 32];
    getrandom::fill(&mut id).map_err(|_| "no randomness")?;
    Ok(id)
}

fn main() -> Result<()> {
    let mut args = std::env::args().skip(1);
    let mut vault = Simulator::start(&args.next().ok_or("pass the vault-sim path")?)?;
    let fixtures = PathBuf::from(args.next().ok_or("pass the fixture directory")?);

    // ANCHOR: simulator_round
    // Pair with the simulated phone, including its post-quantum key.
    vault.send(
        json!({"op": "open", "account": "base", "pq_keys": true, "network": "testnet"}),
        "ready",
    )?;
    vault.send(json!({"op": "account_qr", "density": 0}), "account_ready")?;
    let mut scanner = AccountScanner::new(NetworkId::Testnet);
    let account = loop {
        if let Some(account) = scanner.receive(&vault.next_frame()?)? {
            break account;
        }
    };
    vault.send(json!({"op": "done"}), "ready")?;
    println!(
        "paired: post-quantum key verified = {}",
        account.quantum_safe_key().is_some()
    );

    // Build a new request around a synthetic transaction.
    let transaction = Transaction {
        request_id: random_id()?,
        compact_pczt: fs::read(fixtures.join("compact.pczt"))?,
    };
    let request = signing::build_request(&account, random_id()?, vec![transaction])?;
    let prepared = signing::prepare(&account, request.clone())?;

    // Show it until the phone has the whole request and displays its review.
    let mut frames = FrameCycle::for_request(&request, 420)?;
    let originals = frames.len() / 2;
    let mut binding = Value::Null;
    for shown in 1..=originals {
        let event = if shown == originals {
            "reviewed"
        } else {
            "progress"
        };
        let frame = frames.next_frame()?;
        let mut reply = vault.send(json!({"op": "feed", "frame": frame.as_slice()}), event)?;
        binding = reply["binding"].take();
    }

    // Approve on the simulated phone, then scan and verify the response.
    vault.send(
        json!({"op": "approve", "binding": binding}),
        "response_ready",
    )?;
    let mut scanner = ResponseScanner::new(&prepared);
    let response = loop {
        if let Some(response) = scanner.receive(&vault.next_frame()?)? {
            break response;
        }
    };
    let verified = signing::verify(prepared, &response)?;
    // ANCHOR_END: simulator_round
    println!(
        "response: {} signature(s) verified",
        verified.response().children()[0].signatures().len()
    );
    vault.send(json!({"op": "done"}), "ready")?;
    vault.send(json!({"op": "close"}), "closed")?;
    println!("simulator exit: {}", vault.child.wait()?);
    Ok(())
}
