# Errors, limits and testing

## Handle errors

**While scanning.** After any error the session is empty and the user scans from the start. [Filter the frames](pairing.md#scan-the-account) so that a stray code does not cause one.

```rust,ignore
{{#include ../../examples/companion-wallet/src/lib.rs:transport_errors}}
```

**Before you show a request.** `prepare_request` names most rules that failed, such as `ExpiryOutOfRange`. The sample reports `InvalidTransaction` only as `Invalid`, so look at the `SpendError` inside it while you develop. Keep transaction details out of logs.

Two errors do not name the rule. `Validation`, which the sample often reports as `Unsupported`, means that a field is not allowed. For version 7, compare the transaction with [Post-quantum funds](signing.md#post-quantum-funds). Otherwise look for a name that starts with `vv:`. `Graph` means that Vault refuses the way the transactions are linked, for example in a TEX payment.

**After you scan a response.** `verify_response` consumes the prepared request, even when it fails. Prepare the request again before another attempt.

| Error | Cause |
| --- | --- |
| `Binding` | The response is for another request. The phone may still show an older one. |
| `Coordinates` | A signature is missing or in the wrong place. In version 7, also a transparent signature that is not valid. |
| `Signature` | A signature is not valid. If this happens twice, stop and create a new request. |
| `Protocol`, `ResourceLimit` | The data is not a valid response or exceeds a limit. |

**If your app closes.** Before you show a request, save it securely with the original PCZT and mark its inputs as in use. The phone may have signed even if you never saw the response. Release the inputs only when the user cancels, and remember that a response scanned later stays valid until the transaction expires.

## Limits

Use the constants in `vizor_vault_protocol` and `vizor_vault_protocol::signing_limits` instead of copying these numbers.

| Limit | Value |
| --- | --- |
| Account message | 2,048 bytes |
| Request | 131,072 bytes |
| Response | 57,570 bytes, or 131,072 with post-quantum signatures |
| One compact PCZT | 65,536 bytes, or 8,448 when coins fund a version 7 transaction (6,390 without the Ironwood witnesses) |
| All PCZTs in a request | 130,843 bytes |
| Actions | 64 per shielded pool, 128 per transaction |
| Items to review | 128 per transaction. An Orchard or Ironwood action counts as at least two, any other input or output as one. |
| Signatures | 64 per transaction, 817 per request |
| Post-quantum inputs | 16 per request |
| Post-quantum outputs | 16 per transaction. When coins pay, transparent outputs count too. Ironwood outputs, two at most, always take two. |
| Transparent inputs that move funds to post-quantum | 20 per transaction |
| Scan time | 120 seconds, or no limit with the `untimed` scanners |

## Test without a phone

Never put a real recovery phrase or viewing key into a test. Run these commands from the repository root.

The sample’s tests cover mixed frames, a wrong network, a forged post-quantum key, a response for another request and a damaged signature. The `offline_round` example also loses a frame. Write the same cases for your wallet.

```bash
cargo test --locked --manifest-path website/examples/companion-wallet/Cargo.toml
```

`vault-sim` runs Vault’s real scanning, review and signing code with a built-in test account. Its commands are in `crates/vizor-vault-simulator/README.md`.

```bash
cargo build --locked -p vizor-vault-simulator
cargo run --locked --manifest-path website/examples/companion-wallet/Cargo.toml \
  --example simulator_round -- target/debug/vault-sim \
  fixtures/native-producer-roundtrip/testnet-ordinary
```

Cameras and screens need a real phone, which for now means a development build of Vizor Vault. Try your smallest and largest screens, the largest request, dim and bright light, dark mode and a user who cancels halfway.

## More detail

- **Every type** · `cargo doc --locked --no-deps -p vizor-vault-protocol -p vizor-vault-core --open`
- **Wire format** · `crates/vizor-vault-protocol/PROTOCOL.md`, if you cannot use Rust
- **Vulnerabilities** · Report them in private, as described in `SECURITY.md`
