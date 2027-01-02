# Vizor Vault Demo

An offline browser demo for testing Vizor Vault’s air-gapped QR protocol (`vv-account`, `vv-round-request`, `vv-round-response`) without syncing a node or broadcasting transactions.

The static build serves its fonts, QR scanner and WASM from the same origin. After installing dependencies and building, serve `dist/` on localhost to use the demo without internet access. Font licenses are in `public/licenses/`.

## Quick Start

```bash
cd examples
pnpm install
pnpm dev      # Local dev server (http://localhost:5173)
```

Other commands:

```bash
cargo test --locked --manifest-path wasm/Cargo.toml  # Real Vault review, signing and verification
pnpm test        # Run protocol and WASM unit tests
pnpm build       # Type-check and build static bundle into dist/
pnpm preview     # Preview the production dist/ bundle locally
pnpm build:wasm  # Rebuild after changing wasm/src (requires wasm32-unknown-unknown + wasm-pack)
```

## Walkthrough

1. **Connect Vizor Vault**
   - In Vizor Vault, open **Connect Vizor Wallet → Show QR** and hold the QR up to the webcam.
   - The demo decodes the `vv-account` QR (plain shielded or ZIP-333 post-quantum) and verifies the account commitment and every key binding signature locally.
2. **Generate Request QR**
   - Pick a scenario from **Shielded & post-quantum**: **Shielded Send** (synthetic NU7 Ironwood PCZT with editable amount/memo), **Post-quantum** (synthetic NU8 Bonsai v7 PCZT with editable amount; its transparent output has no memo), **Verify Address** (external Orchard index-0 Unified Address QR to scan from **My address** with the scan icon at the top right), or **Wrong Network** (opposite-network request for a clean refusal).
   - Or pick one from **NU9 & hybrid**: **Key Upgrade**, **NU9 Shielded**, **Hybrid Send** or **Verify Hybrid**. See [NU9 and hybrid scenarios](#nu9-and-hybrid-scenarios).
   - If only Shielded keys are connected, choose **Post-quantum → Scan account QR**. In Vault, open **Connect Vizor Wallet** for the same account, turn on **Post-quantum transparent**, and tap **Show QR**. Scan the new QR to resume the request.
   - Every request uses the scanned account’s network (Mainnet or Testnet). In Vizor Vault, tap **Scan request** and scan the animated QR, review and approve, then click **Scan signed response →**.
3. **Verify Signed Response**
   - Hold Vizor Vault’s signed `vv-round-response` QR up to the webcam.
   - With the offline WASM verifier active, the demo reassembles the QR and verifies request binding (`round_digest`, `operation_id`), account commitment, network match, and RedPallas / Bonsai cryptographic signatures offline.
   - For an NU9 request it checks the device proof of a key upgrade, or the post-quantum signature of a payment, against the transaction it built.

## NU9 and hybrid scenarios

These four scenarios exercise the NU9 flows with nothing but a browser and a phone. They need an account QR that carries NU9 shielded keys, which a Vizor Vault build with NU9 support adds to **Connect Vizor Wallet → Show QR**. With an older account QR each of them asks you to scan a new one.

The demo plays the wallet. It derives the account’s post-upgrade viewing key from the scanned QR and builds a real HWKS v16 request over synthetic notes, with the fee the NU9 fee rule asks for. Vault rebuilds the transaction from the request, shows what it found and authorizes only that. The notes exist on no chain, so nothing here can be mined.

- **Key Upgrade** builds a self key switch (`HWKS` `10 01`): one JoinSplit of ten old-key inputs that moves the amount you enter to the account’s own new keys. Vault reviews it as a self upgrade and returns a device proof of about 56 KB, which takes a moment to generate and about sixty QR frames to show. The demo verifies that proof against the key commitment of the transaction.
- **NU9 Shielded** builds a payment from the new keys (`10 03`) to a classic shielded address, with change back to the account and no transparent coins. Amount and memo are editable. Vault returns an 8,954-byte post-quantum signature, and the demo verifies it under the key bound to the scanned account.
- **Hybrid Send** builds the same payment to a hybrid receiver. The recipient and the change are both delivered with ML-KEM, each with its own note key, so Vault shows the payment as hybrid encrypted and displays the full hybrid address.
- **Verify Hybrid** shows the account’s own hybrid receive address: 2,621 characters on Mainnet, 2,625 on Testnet. It is one byte-mode QR (version 38), with the text beside it to copy. In Vizor Vault, open **My address**, tap the scan icon at the top right and scan it. **Enlarge QR** fills the window, which helps a phone camera resolve a code this dense.

Vault shows an NU9 memo only if it is printable ASCII and refuses any other, so the demo asks for a plain-text memo before it builds these payments. A key upgrade carries no memo.

## Tests

`cargo test` restores the public BIP-39 zero-entropy test wallet, lets the real Vault crates review, approve and sign every request the WASM engine builds, on Mainnet and Testnet, and verifies each response. It also checks that Vault recognizes the derived hybrid address as its own.

The QR frames under `tests/fixtures/` come from those runs, and `pnpm test` feeds them through the TypeScript decoder, the WASM verifier and the page logic. After a change to a request builder, regenerate them:

```bash
UPDATE_DEMO_FIXTURES=1 cargo test --locked --manifest-path wasm/Cargo.toml
```
