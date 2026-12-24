# Introduction

Vizor Vault is an offline Zcash signer. It runs on a phone that stays disconnected, keeps the recovery phrase and spending keys there, and signs transactions that another wallet prepares. The two exchange data only through QR codes.

This guide is for developers who want their own wallet to work with Vizor Vault. By the end you will have a wallet that can import a Vault account, show a signing request, and verify the signatures that come back.

> **Pre-release.** Vizor Vault has not shipped to production. The SDK is not published, its API and wire format can change without a migration path, and there is no compatibility promise between revisions. Pin one commit and update on purpose.

## Start here

1. **[Run the sample](getting-started.md#run-a-complete-round)** with recorded Testnet data. You only need Rust and a checkout. Nothing is broadcast.
2. **[Pair an account](account-pairing.md)** and [check the first address](address-verification.md) on the phone before accepting deposits.
3. **[Exchange QR frames](qr-transport.md)** and [sign a payment](transaction-signing.md). Your wallet keeps the original transaction and verifies the response.
4. **[Test with the simulator](testing.md#run-the-simulator)**, then [check the release checklist](security-considerations.md#your-checklist).

If you are debugging a failed scan, start with [Error Handling](error-handling.md). For exact Rust names, see the [API Reference](api-reference.md).

## Who does what

| Your wallet (online) | Vizor Vault (offline) |
| --- | --- |
| Syncs the chain and tracks balances | Keeps the seed and spending keys |
| Chooses inputs and builds the transaction | Checks the transaction against its own account |
| Shows the request as QR codes | Shows the user what they are signing |
| Verifies the returned signatures | Signs after the user approves |
| Creates proofs, finalizes and broadcasts | Never connects to a network |

Vault treats your wallet as untrusted. It works out every amount and recipient from the transaction itself, so there is no field where you can describe a payment to the user.

## How a payment works

```text
Your wallet                                    Vizor Vault
-----------                                    -----------
                      account QR
scan and check   <--------------------------   show account
build transaction
check it with vault-core
                      request QR
show request     -------------------------->   scan, check, show review
                                               user approves, Vault signs
                      response QR
scan and verify  <--------------------------   show response
add signatures, prove, finalize, broadcast
```

You pair once per account. Every payment then repeats the request and response steps. Each request stands alone: Vault keeps nothing from one that affects the next.

## What Vault supports

- Mainnet and Testnet. There is no regtest support.
- Account zero of each vault. Other ZIP 32 account indices are refused.
- Payments from Orchard, Ironwood, Sapling, transparent and post-quantum funds, with the limits listed in [Transaction Signing](transaction-signing.md#supported-transactions).
- Voting delegation. It needs extra governance data in the transaction and is outside this guide.

## Share the guide with a coding agent

Use **Copy page** for one chapter or **Copy all docs** in the dropdown for the whole guide. Both include the Rust examples as Markdown. Share only public test data. Never paste real account or transaction data into a chat.

## How to read the code

Rust samples come from `website/examples/companion-wallet`, a small crate that is compiled and tested. Blocks labelled **Pseudocode** show steps that depend on your wallet and are not compiled.

File paths such as `crates/vault-protocol` are relative to the root of the Vizor Vault repository.
