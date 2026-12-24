# Testing

You can test almost everything without a phone. Use only the synthetic data in the repository. Never put a real recovery phrase or viewing key into a test, a bug report or the simulator.

## Test against recorded data

Each folder in `fixtures/native-producer-roundtrip` holds one complete payment made from a public test seed:

| File | Content |
| --- | --- |
| `account-export.pb` | Account message, as the QR code carries it |
| `original.pczt` | Unsigned transaction that the wallet keeps |
| `compact.pczt` | Compact view for Vault |
| `request.pb`, `response.pb` | Messages in each direction |
| `signed.pczt` | Original with the signatures added |
| `final.tx` | Finished transaction |

There are three payments for each network. Run the sample's tests for examples of both success and failure:

```bash
cd website/examples/companion-wallet
cargo test --locked
```

They cover a wrong network, a forged post-quantum key, lost and mixed frames, timeouts, a response for another request, and a damaged signature. Write the same cases for your wallet. Success alone does not show that your checks work.

## Run the simulator

`vault-sim` runs Vault's real Rust code for scanning, review and signing on your computer. It has a built-in test account and cannot load another seed. Build it from the root of the repository:

```bash
cargo build --locked -p vault-simulator
```

Then run a complete round against it:

```bash
cd website/examples/companion-wallet
cargo run --locked --example simulator_round -- \
  ../../../target/debug/vault-sim \
  ../../../fixtures/native-producer-roundtrip/testnet-ordinary
```

```text
paired: post-quantum key verified = true
response: 2 signature(s) verified
simulator exit: exit status: 0
```

Unlike the recorded test, this one uses new random identifiers, so the simulator signs a request it has never seen.

### Drive it from your own tests

`vault-sim stdio` reads one JSON command per line and writes one reply. Every command needs `"v": 2` and a `seq` that starts at 1 and goes up by one.

```rust,ignore
{{#include ../../examples/companion-wallet/examples/simulator_round.rs:simulator}}
```

A round then looks like this:

```rust,ignore
{{#include ../../examples/companion-wallet/examples/simulator_round.rs:simulator_round}}
```

| Command | Reply | Purpose |
| --- | --- | --- |
| `open` | `ready` | Choose the account and network. Testnet is the default. |
| `account_qr` | `account_ready` | Start showing the account |
| `next` | `frame` | Get the next QR code as bytes, a PNG image, or both |
| `feed` | `progress` or `reviewed` | Give the simulator one request frame |
| `approve`, `reject` | `response_ready`, `rejected` | Answer the review |
| `verify_address` | `address_verified` | Check a receiving address |
| `switch_network` | `ready` | Change network |
| `done` | `ready` | Close the account or response |
| `close` | `closed` | Finish and exit |

The simulator exits after an error or refusal, and also after `cancel`, so start a new process for the next case. Exit code 10 means that Vault refused the request. Codes 20 and 30 mean a bad command or an internal failure. Tests written in other languages can use the HTTP mode described in `crates/vault-simulator/README.md`.

## What needs a real phone

The simulator reads QR data directly. It says nothing about cameras, screens or the phone app's interface. Before you release, test with a phone and cover:

- your smallest and largest screens, at the sizes you plan to offer
- the largest request you support, in dim and bright light
- dark mode, and your lowest screen brightness
- a user who cancels, locks the phone, or closes your app halfway

There is no public release of the Vizor Vault app yet. Until there is, a phone test needs a development build from the repository.
