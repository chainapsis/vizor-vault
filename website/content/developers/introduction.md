# Integrate Vizor Vault

Your wallet stays online and builds transactions. Vizor Vault keeps the keys on an offline phone, shows the user what they are signing and returns the signatures. The two exchange data only through QR codes.

> **Pre-release.** The SDK is not published. Its API and wire format can change between revisions, so pin one commit.

## How a payment works

```text
Your wallet                                    Vizor Vault
-----------                                    -----------
                      account QR
scan and check   <--------------------------   show account
build and validate
                      request QR
show request     -------------------------->   scan, check, show review
                                               user approves, Vault signs
                      response QR
scan and verify  <--------------------------   show response
add signatures, prove, finalize, broadcast
```

You pair once per account. Every payment then repeats the request and response.

Vault treats your wallet as untrusted. It reads every amount and recipient from the transaction, so there is no field where you can describe a payment to the user.

## Run the sample

You need Rust 1.97 or later and a checkout of the Vizor Vault repository. You do not need a phone or funds. From the repository root:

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

The sample pairs a public test account, builds a request, passes it through simulated QR codes and verifies recorded signatures. It stops before proving and broadcasting. The Rust code in this guide comes from the same crate, `website/examples/companion-wallet`.

## Add the crates

`vizor-vault-protocol` has the messages, QR frames and limits. `vizor-vault-core` checks accounts, requests and responses with the same rules as Vault. Use both. They are not on crates.io, so point to your checkout:

```toml
{{#include ../../examples/companion-wallet/Cargo.toml:dependencies}}
```

- Keep the whole checkout. The crates inherit settings from the root `Cargo.toml`.
- Use the exact `zakura-*` versions shown here and start from the repository’s `Cargo.lock`. Types from another release do not fit.
- Record the commit you use. A path dependency does not.
- Do not depend on `vizor-vault-store`, `vizor-vault-mobile` or `vizor-vault-test-host`. They hold the phone’s key storage and test tools.

Elliptic-curve code is very slow without optimization, so add this as well:

```toml
{{#include ../../examples/companion-wallet/Cargo.toml:profile}}
```

Next, [pair an account](pairing.md).
