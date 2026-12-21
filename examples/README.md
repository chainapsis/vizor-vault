# Vizor Vault — Demo

A standalone, zero-sync, 100% offline browser playground for testing Vizor Vault’s air-gapped QR protocol (`vv-account`, `vv-round-request`, `vv-round-response`) with a single MacBook/desktop browser and an iPhone running Vizor Vault — designed for App Store Guideline 2.1 review and public trial.

- **Zero chain sync, zero broadcast**: never connects to a Zcash node or broadcasts transactions.
- **Exact wire protocol**: implements canonical CBOR, BCR-2020-005 single-part and multi-part fountain UR encoding/reassembly, SHA-256 domain separation hashes (`vizor-vault/*`), ZIP-316 UFVK decoding, and fail-closed response binding verification matching `crates/vault-protocol`.

## Local Development & Build

```bash
cd examples
pnpm install
pnpm dev      # Local dev server (http://localhost:5173)
pnpm test         # Run protocol, UR fountain, and verification unit tests
pnpm build    # Type-check and build static bundle into dist/
pnpm preview  # Preview the production dist/ bundle locally
```

## 2-Minute App Store Reviewer Walkthrough

1. **Connect Vizor Vault (Step 1)**
   - Open Vizor Vault on iPhone, go to **Connect Vizor Wallet → Show QR**, and hold the QR in front of the desktop webcam.
   - The companion decodes the `vv-account` QR (plain shielded or ZIP-333 Quantum-Safe) and verifies the account commitment digest locally.
   - *No iPhone handy?* Click **Use sample Testnet account** to load the public synthetic Testnet fixture.
2. **Display & Scan Request QR (Step 2)**
   - Choose a scenario from the top pill switcher:
     - **Shielded Send**: offline synthetic Testnet PCZT signing request (`vv-round-request`) with editable amount/memo and adjustable Low / Med / High QR fountain density.
     - **Quantum-Safe**: offline synthetic Testnet Quantum-Safe (NU8 / Bonsai) request (shows guidance if the connected account is shielded-only).
     - **Verify Address**: displays a receive address QR derived from the connected account for Vizor Vault’s **Check address** scanner.
     - **Wrong Network**: emits a Mainnet request against a Testnet account so you can verify Vizor Vault’s fail-closed network refusal.
   - Scan the animated QR on Vizor Vault, review the transaction details on iPhone, approve, and click **Scan signed response →** on desktop.
3. **Verify Signed Response (Step 3)**
   - Hold Vizor Vault’s signed `vv-round-response` QR up to the desktop camera (or click **Simulate signed response** without an iPhone).
   - The companion reassembles the response QR and verifies request binding (`round_digest`, `operation_id`), account commitment, network match, and canonical signature structure offline.

## Current Scope & Phase-2 Note

- **Exact wire & crypto verified today**: `vv-account` decoding & `account_commitment` verification, ZIP-316 UFVK parsing & transparent `0/0` P2PKH derivation, `vv-account` PQ key secp256k1 ECDSA binding verification, BCR-2020-005 multi-part UR fountain encoding/reassembly, `vv-round-request` encoding, and `vv-round-response` binding & signature structure verification.
- **Arbitrary-UFVK live PCZT construction & cryptographic verification (Phase 2 — active)**: A standalone Rust crate in `examples/wasm/` (isolated with its own `[workspace]`) compiles `vault-protocol`, `zakura-orchard`, `zakura-pczt`, `zakura-primitives`, `zakura-keys`, and `zakura-pq-keys` to `wasm32-unknown-unknown`. For **any** freshly scanned Vizor Vault `vv-account` QR, the demo builds real synthetic Testnet Ironwood/Orchard and ZIP-333 Quantum-Safe (Bonsai v7) PCZT signing requests with custom amount/memo, and cryptographically verifies returned RedPallas spend-auth and 7,812-byte Bonsai PQ signatures fail-closed.
- **Rebuilding the WASM bundle**:
  ```sh
  # Requires rustup target add wasm32-unknown-unknown and wasm-pack
  cd examples && pnpm run build:wasm
  # Native Rust end-to-end tests (arbitrary UFVK + RedPallas & Bonsai sign/verify/tamper)
  cd examples/wasm && CARGO_BUILD_JOBS=2 cargo test
  ```
