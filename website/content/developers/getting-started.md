# Getting Started

First run a recorded Testnet payment on your computer. Then add the two SDK crates to your own wallet. You do not need a phone or funds.

## What you need

- Rust 1.97 or later. The repository pins 1.97.1.
- A checkout of the Vizor Vault repository at a commit you choose.

The SDK is Rust only. If your interface is written in another language, call your Rust code through your existing bridge. `examples/wasm` in the repository shows one way to compile it to WebAssembly.

## Run a complete round

Run the included sample before changing your wallet. From the repository root:

```bash
cargo run --locked --manifest-path website/examples/companion-wallet/Cargo.toml \
  --example offline_round -- fixtures/native-producer-roundtrip/testnet-ordinary
```

```text
paired: Testnet account
prepared: fee 20000 zatoshis
request: recovered after 9 frames with one missing
response: 2 signature(s) verified
signed PCZT: 9760 bytes
```

The program reads a public synthetic account, builds a request, sends it through simulated QR codes with one lost, checks a recorded response, and adds the signatures to the transaction. The final line is the size of the signed PCZT, a partially created Zcash transaction. The example stops before proving or broadcasting.

| What you see | Where to look in the guide |
| --- | --- |
| `paired` | [Checking an account](account-pairing.md#check-the-account) |
| `prepared` | [Reviewing the fee](transaction-signing.md#3-validate-it-first) |
| `request` | [Recovering missing frames](qr-transport.md#frames-and-shards) |
| `response` and `signed PCZT` | [Verifying signatures](transaction-signing.md#5-scan-and-verify-the-response) |

To see the same round signed by Vault's real signing code instead of a recording, run the simulator as described in [Testing](testing.md#run-the-simulator).

## The two crates

| Crate | Use it for |
| --- | --- |
| `vault-protocol` | Messages, QR frames, identifiers and size limits. It has three small dependencies. |
| `vault-core` | Checking accounts, requests, responses and addresses with the same rules as Vault. It depends on the Zcash crates. |

Use both. `vault-protocol` alone can decode a response but cannot tell you whether its signatures are valid.

Do not depend on `vault-store`, `vault-mobile` or `vault-test-host`. They hold the phone's key storage, its native interface and test tools.

## Add the dependencies

The crates are not on crates.io, so use a path to your checkout:

```toml
{{#include ../../examples/companion-wallet/Cargo.toml:dependencies}}
```

Four things to know:

- **Keep the whole checkout.** The crates inherit their version and dependency settings from the repository's root `Cargo.toml`. Copying one crate folder on its own does not build.
- **Match the Zcash crate versions.** `vault-core` uses the `zakura-*` releases with exact versions. Types from a different release of the same crate will not be interchangeable with it.
- **Start from the repository's `Cargo.lock`.** It holds the versions the SDK is tested with. For a new project, copy it next to your `Cargo.toml` before the first build. Without it, Cargo picks newer versions of many indirect dependencies.
- **Record the commit.** A path dependency does not. Use a Git submodule or a vendored copy, and note the revision next to it.

Elliptic-curve code is very slow without optimization, so also add:

```toml
{{#include ../../examples/companion-wallet/Cargo.toml:profile}}
```

Next, [pair your first account](account-pairing.md).
