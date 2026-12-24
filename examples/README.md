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
   - The demo decodes the `vv-account` QR (plain shielded or ZIP-333 Quantum-Safe) and verifies the account commitment and Quantum-Safe PQ key binding signature locally.
2. **Generate Request QR**
   - Pick a scenario: **Shielded Send** (synthetic NU7 Ironwood PCZT with editable amount/memo), **Quantum-Safe** (synthetic NU8 Bonsai v7 PCZT with editable amount; its transparent output has no memo), **Verify Address** (external Orchard index-0 Unified Address QR to scan from **My address** with the scan icon at the top right), or **Wrong Network** (opposite-network request for a clean refusal).
   - If only Shielded keys are connected, choose **Quantum-Safe → Scan account QR**. In Vault, open **Connect Vizor Wallet** for the same account, select **Shielded + Quantum-Safe keys**, and tap **Show QR**. Scan the new QR to resume the request.
   - Both sends use the scanned account’s network (Mainnet or Testnet). In Vizor Vault, tap **Scan request** and scan the animated QR, review and approve, then click **Scan signed response →**.
3. **Verify Signed Response**
   - Hold Vizor Vault’s signed `vv-round-response` QR up to the webcam.
   - With the offline WASM verifier active, the demo reassembles the QR and verifies request binding (`round_digest`, `operation_id`), account commitment, network match, and RedPallas / Bonsai cryptographic signatures offline.
