# Vizor Offline Wallet PoC

Repository: [chainapsis/vizor-offline-wallet-poc](https://github.com/chainapsis/vizor-offline-wallet-poc) (private). Local workspace: `/Users/rowan/keplr-workspace/vizor-offline-wallet-poc`.

Seal is a separate offline Zcash signing app that communicates with Vizor through QR codes. Its **signet ring** concept shares Vizor's medieval setting and complements Vizor's helmet.

The project is at the **repository bootstrap and goal-definition** stage. There is no app, cryptographic implementation, signer core, Android APK, or signed iOS app yet. Implementation, physical-device validation, security auditing, and distribution have not been completed.

## Start here

- [Architecture and QR contract](docs/ARCHITECTURE.md): companion/signer responsibilities, validation boundaries, and proposed modules.
- [Security and key lifecycle](docs/SECURITY.md): trust assumptions, custody, backup, recovery, installation, and updates.
- [AGENTS.md](AGENTS.md): instructions for agents working in this repository.

Only product and technical specifications under `docs/` are versioned. The `.gitignore` allowlist currently includes `ARCHITECTURE.md` and `SECURITY.md`. Goals, execution plans, review reports, and research notes remain local and are not required to read a fresh checkout.

## Current decisions

| Status | Decision |
| --- | --- |
| User-confirmed | Seal / signet ring concept; a separate offline signer; QR-only product communication with Vizor |
| User-confirmed | Flutter for the shared app; Android and iOS are product targets |
| User-confirmed | Optimize security and privacy for each mobile platform; use Keystone as an interoperability benchmark, not a custody or operating-system blueprint |
| Proposed architecture | Shared Rust core; Kotlin Android and Swift iOS custody/authentication adapters |
| Initial G1 profile | One seed, ZIP-32 account 0; ordinary Orchard/Ironwood shielded sends; Android-first physical validation is a separate scheduling proposal |
| Proposed platform choices | Android: prefer measured StrongBox, evaluate TEE as a distinct profile. iOS: prefer device-only Keychain with authentication on item access; additional Secure Enclave wrapping needs a demonstrated benefit. No silent downgrade |
| Unverified | Supported devices and custody policy on both platforms, iOS offline installation/update feasibility, exact PCZT versions/fields/transaction combinations, and QR resource limits |

Technical defaults are proposals, distinct from confirmed product requirements. Refine them using implementation evidence. Explain any reduction in the assurance level or expansion of supported scope before changing that contract.

The platform decision matrix in [SECURITY.md](docs/SECURITY.md) covers custody, authentication, screen/input privacy, backup, and distribution. Shared functionality does not imply identical hardware protection or installation procedures. Reuse suitable public PCZT/UR standards while retaining Seal's own product identity.

The user owns a **Samsung budget Android spare phone**. Its model, OS version, security patch, and hardware-backed key capabilities are unknown. Treat it as the first Android validation candidate, not a supported device. No iOS test device has been identified. The first software goal can proceed independently; actual device capabilities and custody policy must be checked in each mobile validation lane. StrongBox was an agent-proposed Android option, not a user requirement or verified capability.

## Bootstrap scope

The bootstrap baseline consists of `.gitignore`, `README.md`, `AGENTS.md`, and the architecture and security specifications. Goal, review, and research notes remain ignored local files. The private GitHub repository is `chainapsis/vizor-offline-wallet-poc`, connected as `origin`; Seal remains the product concept name. The initial branch is `rowan/bootstrap`. Implementation goal execution, device installation, and use of real funds are outside this bootstrap.

Create the Rust workspace and app/framework scaffold when their implementation stage begins, after confirming the necessary contracts. There are no runnable app or test commands yet.

Conversation is in Korean. Repository documentation, code, and commit messages are in English.
