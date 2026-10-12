# Vizor Offline Wallet PoC

Repository: [chainapsis/vizor-offline-wallet-poc](https://github.com/chainapsis/vizor-offline-wallet-poc) (private). Local workspace: `/Users/rowan/keplr-workspace/vizor-offline-wallet-poc`.

This PoC explores a separate offline Zcash signing app that communicates with Vizor through QR codes. The confirmed **signet ring** concept shares Vizor's medieval setting and complements Vizor's helmet. The product name is undecided: **Seal was tentative**, and `vizor-offline` is a proposed neutral development label.

The project contains the **G1 Rust core and protocol reference** using synthetic fixtures: independent transaction review and signing, bounded CBOR/UR transport, receiving-address verification, and a host that verifies signatures against the original PCZT and generates real proofs and final transactions. There is no Flutter app, Android APK, signed iOS app, physical-device validation, completed security audit, or distribution lane.

## Start here

- [Architecture and QR contract](docs/ARCHITECTURE.md): companion/signer responsibilities, validation boundaries, and proposed modules.
- [Security and key lifecycle](docs/SECURITY.md): trust assumptions, custody, backup, recovery, installation, and updates.
- [G1 reference contract](docs/G1_REFERENCE.md): pinned compatibility baseline, supported software profile, assurance matrix, transport, and native boundary.
- [AGENTS.md](AGENTS.md): instructions for agents working in this repository.

Only product and technical specifications under `docs/` are versioned. The `.gitignore` allowlist includes `ARCHITECTURE.md`, `SECURITY.md`, and `G1_REFERENCE.md`. Goals, execution plans, review reports, and research notes remain local and are not required to read a fresh checkout.

## Current decisions

| Status | Decision |
| --- | --- |
| User-confirmed | Signet ring concept; a separate offline signer; QR-only product communication with Vizor |
| User-confirmed | Flutter for the shared app; Android and iOS are product targets |
| User-confirmed | Optimize security and privacy for each mobile platform; use Keystone as an interoperability benchmark, not a custody or operating-system blueprint |
| Proposed architecture | Shared Rust core; Kotlin Android and Swift iOS custody/authentication adapters |
| Initial G1 profile | One synthetic seed, ZIP-32 account 0; an ordinary Ironwood-v3 send under V6/NU6.3, with an external recipient, internal change, and a dummy spend; Orchard-only receive-address verification |
| Proposed platform choices | Android: prefer measured StrongBox, evaluate TEE as a distinct profile. iOS: prefer device-only Keychain with authentication on item access; additional Secure Enclave wrapping needs a demonstrated benefit. No silent downgrade |
| Unverified | Supported devices and custody policy on both platforms, iOS offline installation/update feasibility, camera QR limits, and chain integration |

Technical defaults are proposals, distinct from confirmed product requirements. Refine them using implementation evidence. Explain any reduction in the assurance level or expansion of supported scope before changing that contract.

The platform decision matrix in [SECURITY.md](docs/SECURITY.md) covers custody, authentication, screen/input privacy, backup, and distribution. Shared functionality does not imply identical hardware protection or installation procedures. Reuse suitable public PCZT/UR standards while retaining a distinct signer implementation/vendor identity.

The user owns a **Samsung budget Android spare phone**. Its model, OS version, security patch, and hardware-backed key capabilities are unknown. Treat it as the first Android validation candidate, not a supported device. No iOS test device has been identified. The first software goal can proceed independently; actual device capabilities and custody policy must be checked in each mobile validation lane. StrongBox was an agent-proposed Android option, not a user requirement or verified capability.

## Bootstrap scope

The bootstrap baseline consists of `.gitignore`, `README.md`, `AGENTS.md`, and the architecture and security specifications. Goal, review, and research notes remain ignored local files. The private GitHub repository is `chainapsis/vizor-offline-wallet-poc`, connected as `origin`; the final product name remains undecided. The initial branch is `rowan/bootstrap`. Implementation goal execution, device installation, and use of real funds are outside this bootstrap.

The G1 delivery is a reference implementation with synthetic fixtures, local builds, and tests. Mobile custody and Vizor integration are subsequent stages with their own validation criteria. Software conformance does not establish supported devices, physical air gap, or suitability for real funds.

The Rust workspace contains `seal-core`, `seal-protocol`, and the online-only `seal-test-host`. Select the signer independently to avoid Cargo feature unification with the prover. Rust 1.95.0 is pinned. The shared Flutter/native app scaffold belongs to G2 and has not been created.

```bash
cargo test --locked -p seal-protocol
cargo test --locked -p seal-core
cargo test --locked -p seal-test-host
python3 scripts/check-signer-boundary.py
python3 scripts/inspect-dependency-pins.py
python3 scripts/check-clean-source.py
```

On macOS, `bash scripts/verify-g1.sh` combines formatting, tests, Clippy, the independently selected signer dependency graph, dependency-pin inspection, a measured real proof, and a source-only rebuild with a fresh target directory. Local execution logs and measurement records are ignored artifacts; the fixture manifest and tests preserve the expected reference behavior. A successful software run does not establish mobile custody or chain acceptance.

The host CLI uses only synthetic fixtures; `generate` writes or overwrites its generated artifacts and manifest without removing unrelated destination files, while `reprove` measures proving without altering the frozen input.

Conversation is in Korean. Repository documentation, code, and commit messages are in English.

Existing `seal-*` crate names and other prototype identifiers are technical names, not confirmation of a product brand. Naming documentation does not change the frozen G1 protocol or transaction fixtures.
