# Vizor Vault Demo

An offline browser demo for testing Vizor Vault’s air-gapped QR protocol (`vv-account`, `vv-round-request`, `vv-round-response`) without syncing a node or broadcasting transactions.

## Quick Start

```bash
cd examples
pnpm install
pnpm dev      # Local dev server (http://localhost:5173)
```

Other commands:

```bash
pnpm test        # Run protocol and WASM unit tests
pnpm build       # Type-check and build static bundle into dist/
pnpm preview     # Preview the production dist/ bundle locally
pnpm build:wasm  # Rebuild the Rust WASM bundle (requires wasm32-unknown-unknown + wasm-pack)
```

## Walkthrough

1. **Connect Vizor Vault**
   - In Vizor Vault, open **Connect Vizor Wallet → Show QR** and hold the QR up to the webcam (or click **Use sample Testnet account**).
   - The demo decodes the `vv-account` QR (plain shielded or ZIP-333 Quantum-Safe) and verifies the account commitment locally.
2. **Generate Request QR**
   - Pick a scenario: **Shielded Send** (synthetic Testnet Orchard PCZT with editable amount/memo), **Quantum-Safe** (synthetic Testnet Bonsai v7 PCZT), **Verify Address** (derived receive address QR for Vault’s **Check address** scanner), or **Wrong Network** (Mainnet request against a Testnet account).
   - Scan the animated QR on Vizor Vault, review and approve, then click **Scan signed response →**.
3. **Verify Signed Response**
   - Hold Vizor Vault’s signed `vv-round-response` QR up to the webcam (or click **Simulate signed response**).
   - The demo reassembles the QR and verifies request binding (`round_digest`, `operation_id`), account commitment, network match, and RedPallas / Bonsai cryptographic signatures offline.
