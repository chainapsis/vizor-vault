# Vizor Offline Wallet PoC

Repository: [chainapsis/vizor-offline-wallet-poc](https://github.com/chainapsis/vizor-offline-wallet-poc) (private). Local workspace: `/Users/rowan/keplr-workspace/vizor-offline-wallet-poc`.

This PoC explores a separate offline Zcash signing app that communicates with Vizor through QR codes. The current interface displays **Vizor Vault**; **Haze** is the internal codename and ronin-in-mist design direction. The final product name remains undecided. The earlier Seal and signet-ring studies are historical; the Dart package, Rust crates and native symbols keep the current `seal` namespace. Bundle, custody, channel and protocol identities remain unchanged, as do Haze-prefixed design components and historical evidence strings. [DESIGN.md](DESIGN.md) defines the current visual system and preserved signing contracts.

The ordinary private companion checkpoint adds direct account connection,
sequential QR signing handoff and safe camera recovery while preserving the
original request lifetime and exact native cleanup. Native iOS account
import/locked restart and two-app ordinary signing pass with eight settled
screens independently reviewed. The core interface checkpoint at
`6870da697bb248009ca7c1bfc84e49a4cad3575e` passes analysis, all 502 Flutter
tests and both actual ordinary/basic Android and iOS app lanes. These app
lanes use synthetic custody and decoded camera input. Both current
Release/AOT artifacts pass inspection; an isolated Android copy signed with
a local test identity also passes emulator installation and actual Welcome
startup without injected input or seed creation. The unsigned iOS artifact
is not an installable device handoff. [Product acceptance](docs/PRODUCT_ACCEPTANCE.md)
records exact revisions and the remaining physical, security/privacy and
distribution gates; this remains a software PoC.

The project contains the **G1 Rust core and protocol reference** using synthetic fixtures: independent transaction review and signing, bounded CBOR/UR transport, receiving-address verification, and a host that verifies signatures against the original PCZT and generates real proofs and final transactions. G2.1 adds a Flutter Android/iOS app, one native Rust session owner and disposable platform capability probes. The subsequent QR software milestone adds native camera adapters and a bounded scan-to-review path with an online-only synthetic QR display. Native vault, recovery controls and signing components have separate emulator/simulator verification. The ordinary app signing flow has Android/iOS software E2E with synthetic custody and independent verification of actual response QR pixels. Private ordinary companion integration is connected, and two-app software E2E has passed with an Android signer/iOS companion, two separate iOS apps and an iOS signer/Android companion. Dedicated multiple-recipient and independent-batch Android-signer/iOS-companion software lanes also pass at their recorded revisions. TEX application acceptance, physical-device acceptance, security/privacy audit closure and verified distribution remain outstanding.

Ordinary single-transaction signing and basic wallet behavior are the primary delivery: create/restore, backup and phrase access, locked Home, account pairing, address verification, complete review, approval, response QR and safe cancellation/recovery. The historical multiple-recipient and independent-batch profiles retain their recorded acceptance; the revised target unifies multiple recipients under single-transaction validation. Linked TEX is a lower-priority extension. Expanded examples and source implementations do not establish application or physical support.

The revised [core transaction requirements](docs/CORE_TRANSACTION_CONTRACT.md)
include existing-producer ZIP-317 MaxSpendable, self payments, multiple inputs,
zero/multiple change and Immediate Orchard-to-Ironwood migration. Shared-spend
validation and app signing have their own software checkpoints in
[product acceptance](docs/PRODUCT_ACCEPTANCE.md); the earlier one-input reference
and human-confirmed reduced-amount mainnet transaction retain their narrower
evidence. Private scheduled migration and its denomination split are deferred.
Software checks do not establish final MVP or supported-device acceptance.

The adopted Flutter interface centers Home on scanning, keeps exact payment/debit/fee and validated-pool details in review, and requires the deliberate slide-to-sign control or its assistive-technology activation before fresh native authentication. Interrupted input and changed owners cancel pending intent. QR-first response presentation, quiet content fades and readable narrow/large-text layouts preserve the existing one-use and cleanup boundaries. Both ordinary two-app software lanes pass; final basic iOS presentation and protected-setup navigation have separate synthetic UI evidence. [Product acceptance](docs/PRODUCT_ACCEPTANCE.md) records the remaining physical and audit requirements.

## Build network

Physical Release builds explicitly select the network with
`--dart-define=SEAL_SIGNER_NETWORK=mainnet` (or `testnet`). Dart and native
bootstrap must agree before setup or unlock; an omitted Release selection
fails packaging. Protected custody is network-bound. A mismatched stored record
does not silently become a signing key for the build's network. The observed
iOS legacy record has a deliberate native-authenticated Mainnet adoption and
interrupted-update reconciliation path that preserves its entropy; Android
unbound legacy custody remains blocked. Bounded multiple-recipient and independent-batch policies now admit the selected public network without converting protected records. Shared-spend Mainnet/Testnet software
evidence is recorded separately from historical ordinary-profile results. See
the [mobile network contract](docs/G2_MOBILE.md#build-selected-signing-network).
These checks do not establish a physical protected-store transition, camera
exchange or live-chain confirmation.

## Start here

The shared Flutter foundation provides storage-aware bootstrap, preparation, distinct protection-profile selection, native vault creation/restoration and protected account QR reveal, plus Home/Security/Settings using the root design contract. A separate real-vault request route asks for camera permission and validates the request against the process viewing identity without a protected read, displays the immutable payment review and waits for a rendered hidden frame before exact-owner cleanup acknowledgement. It never supplies a fixture account. Deliberate approval binds the exact native review to a fresh protected read, one-use signing and transient response QR. Shared Rust implements native-only BIP39 creation/restoration, backup confirmation and canonical vault material, plus one-use ordinary signing through the direct native ABI. Native iOS Keychain and Android Keystore store/coordinator components enforce their own protection policies. Flutter launches native recovery controls and accepts completion only after fresh inventory matches the selected profile. Account reveal requires an explicit viewing-key warning, acknowledgement and protected native retrieval. The bounded QR display expires within its original 120-second window and hides before exact-owner cleanup is acknowledged.

The recorded isolated Android and iOS app lanes before the process-viewing boundary drove actual Flutter setup, native cancellation/restoration, locked Home, account reveal/denial/hide and their then-current protected request review using test-only synthetic custody. Test-only platform views inject decoded public UR frames through the production native camera admission/dispatch/completion path; the real Flutter request screen renders the native review, discards it and opens a second request with a distinct handle. The second request is deliberately approved and signed through the real native signer; an actual Flutter QR screenshot must decode to that fresh canonical response and pass independent original-PCZT signature, proof, finalization and effect checks. Scan acknowledgement clears the QR and waits for exact cleanup before handoff guidance and locked Home. Independent verifiers compare the exact original review and request/review/effect bindings, and extract request frames from the installed app. They bind the selected source, test and installed artifacts to the execution.

Android additionally decodes its actual account QR pixels to the original public account and requires a second fresh reveal after hide. Its lane pre-grants camera permission. iOS retains the actual camera authorization API and requires an authorized state, handling an English or Korean camera prompt when shown; existing TCC permission may avoid the prompt. These are software-composition checks, with no camera acquisition/pixel-decoding, real key-access authentication or physical scan-usability claim. Native component lanes independently verify fresh signatures against the original PCZT. App signing, response presentation and receive-address checks are connected. Shared phrase-viewing primitives connect both protected stores to distinct native six-word pages through a deliberate Flutter warning. iOS borrows Keychain CFData into one native output allocation and keeps expected authentication inactivity behind a cover. Words never enter Dart or the companion protocol. The complete [private Vizor companion](https://github.com/chainapsis/vizor-wallet-offline-companion) retains the original source and Git history; implementation is committed directly there. It includes independent account/UR admission, atomic bindings, Flutter import/bootstrap/onboarding and native ordinary signing ownership. The PoC pins its exact companion commit/tree and canonical validation/fixture revision. Verification runs directly against that committed checkout, with no patch injection. The separate iOS companion lane verifies actual native import and locked process restart using a public synthetic account, injected camera input, inert sync and a narrow test Home. Two-iOS ordinary transaction execution has also passed with those explicit software substitutes; physical camera exchange remains outstanding.

The native ordinary owner binds the production proposal and input lock, proposal-time database identity, authoritative account, immutable review/original PCZT and fixed 120-second exchange window. A complete canonical response returns a receipt while a native worker owns original-PCZT signature verification and real proof/extraction. Admitted verification continues beyond exchange expiry while retaining revocation and exact worker drain. Successful verification starts one fixed 120-second checkpoint window; retries do not refresh it. Cleanup failures retain a blocking retryable owner. Closing an already retired request is idempotent; stale tokens cannot close a replacement or a different active profile. A verified native token atomically checkpoints its signed PCZT and input reservation; SQL failure retains the original verified material without refreshing its deadline. Signer-family isolation and native binding checks protect durable restart metadata, and account deletion refuses unacknowledged Offline work. The paired manifest and exact catalog under `integration/vizor/` are the current source authority. The dated source/host checkpoint in [the companion integration contract](docs/COMPANION_INTEGRATION.md) records the complete strict native execution, later same-Rust source equivalence and Dart-only results without transferring acceptance to another revision. Current-source paired-platform acceptance remains open. Owned native submission commits intent before transport, retains ambiguous outcomes for observation-only recovery and removes final results only with exact transactional ACK. Dedicated ordinary APIs, desktop/mobile routes, lifecycle drains and durable result adoption are implemented with focused component checks. Both ordinary two-app lanes have passed through native signatures, original-PCZT verification, proof/extraction, one submission, history adoption and ACK. Post-ACK refresh remains owned through route disposal. Unsupported ordinary recipient forms reject before review. Generic unsupported transaction gates stay closed. Temporary ordinary-heap copies of request/QR metadata remain a full privacy-audit item.

A bounded inventory service observes public native storage/key metadata and a durable non-secret installation expectation. A supported stored vault performs one credential-protected cold read to install a process-only viewing identity before Home. If that identity is already Ready, public navigation and resume revalidate metadata without another entry prompt. Ready may survive background; an in-flight install is cancelled on actual background. Confirmed custody faults invalidate it. Signing, account reveal and phrase viewing still authenticate independently. The expectation distinguishes missing custody from an initially empty installation; failed publication preserves existing custody. Its `locked` state is not payload validation or a supported-device claim; unknown or inconsistent observations fail closed.

Receive-address verification uses a separate keyless native scan owner. Both platforms freeze a plain canonical Orchard-only address for the build-selected network, acknowledge stopped capture, then perform one-use verification against the process viewing identity without a protected read. Dart sends only version/id and receives the full canonical result with distinct external, internal/change and not-owned states. Exact Rust retirement and worker drain precede result delivery; private presentation remains owned until revoke, a rendered hidden frame and matching ACK. Six original-vault vectors exercise the C ABI and iOS native custody path. The recorded app lanes before this boundary additionally required authentication denial, a rotated external address, internal change and another account, full-address presentation and hidden cleanup back to Home. Plain QR inputs are host-generated and Vision-decoded before injection by excluded test views. Physical camera and OS authentication acceptance remain outstanding.

- [Architecture and QR contract](docs/ARCHITECTURE.md): companion/signer responsibilities, validation boundaries, and proposed modules.
- [Security and key lifecycle](docs/SECURITY.md): trust assumptions, custody, backup, recovery, installation, and updates.
- [Post-MVP custody features](docs/DEFERRED_CUSTODY.md): ephemeral passphrase-wallet input and native ownership on the isolated feature branch, plus physical-dice mixing and native creation controls. Their software and physical acceptance remain separate from the MVP.
- [G1 reference contract](docs/G1_REFERENCE.md): pinned compatibility baseline, supported software profile, assurance matrix, transport, and native boundary.
- [G2 mobile contract](docs/G2_MOBILE.md): implemented native session, platform probes, review UI, build checks and remaining custody requirements.
- [QR transport](docs/QR_TRANSPORT.md): synthetic camera review, bounded native scan sessions and online-only QR display.
- [Private companion integration](docs/COMPANION_INTEGRATION.md): complete private source/history, direct development and paired-revision verification.
- [Product acceptance](docs/PRODUCT_ACCEPTANCE.md): per-platform custody, signing, UX, distribution and physical release requirements.
- [Product UX](docs/PRODUCT_UX.md): proposed whole-app functionality, screen flows, transaction review and standards boundaries.
- [Design contract](DESIGN.md): shared visual language, typography, themes and review hierarchy.
- [Clickable wireframes](design/wireframes/README.md): local, synthetic mobile interaction prototype using Vizor color roles.
- [AGENTS.md](AGENTS.md): instructions for agents working in this repository.

Only product and technical specifications under `docs/` are versioned. The `.gitignore` explicitly allows the specifications linked above. Goals, execution plans, review reports, and research notes remain local and are not required to read a fresh checkout.

Protected retrieval has distinct typed missing/corrupt faults. They block further protected actions after exact cleanup and cannot be cleared by a public metadata check. Recovery guidance separates an ordinary device fault from possible word exposure, keeps words in native recovery UI and never erases or repairs custody. The MVP uses native protection on each key access and lifecycle concealment without a separate custom app PIN. Both native final-confirmation/removal flows are connected. Shared Flutter retirement accepts only an exact native removed receipt plus a fresh empty inventory; both app lanes cover cancellation, corrupt-custody removal, restoration and healthy removal using public fixtures. Physical recovery and deletion acceptance remain outstanding.

## Current decisions

| Status | Decision |
| --- | --- |
| Current design direction | Public app label **Vizor Vault**; Haze internal codename; ronin and mist; **Your own path.** Welcome with bottom create/restore actions |
| User-confirmed | A separate offline signer; QR-only product communication with Vizor |
| User-confirmed | Flutter for the shared app; Android and iOS are product targets |
| User-confirmed | Optimize security and privacy for each mobile platform; use Keystone as an interoperability benchmark, not a custody or operating-system blueprint |
| Implemented native/app boundary | Shared Rust request owner; Kotlin/Swift custody and review owners; deliberate Flutter approval, one-use signing and transient response QR; real OS custody and physical acceptance remain unverified |
| Initial G1 profile | One synthetic seed, ZIP-32 account 0; an ordinary Ironwood-v3 send under V6/NU6.3, with an external recipient, internal change, and a dummy spend; Orchard-only receive-address verification |
| Proposed platform choices | Android: prefer measured StrongBox, evaluate TEE as a distinct profile. iOS: prefer device-only Keychain with authentication on item access; additional Secure Enclave wrapping needs a demonstrated benefit. No silent downgrade |
| Unverified | Supported devices and custody policy on both platforms, iOS offline installation/update feasibility, camera QR limits, and chain integration |

Technical defaults are proposals, distinct from confirmed product requirements. Refine them using implementation evidence. Explain any reduction in the assurance level or expansion of supported scope before changing that contract.

The platform decision matrix in [SECURITY.md](docs/SECURITY.md) covers custody, authentication, screen/input privacy, backup, and distribution. Shared functionality does not imply identical hardware protection or installation procedures. Reuse suitable public PCZT/UR standards while retaining a distinct signer implementation/vendor identity.

The physical validation devices now include an **iPhone 12 mini on iOS 27.0.1** for the signer and a **Samsung SM-A536N on Android 15** for the private companion. Mainnet account QR import, account save and companion Home entry are human-confirmed. This does not establish Android signer custody or full signing/recovery/distribution acceptance; security-patch and supported-device checks remain separate. StrongBox was an agent-proposed Android option, not a user requirement or verified capability.

## Bootstrap scope

The bootstrap baseline consists of `.gitignore`, `README.md`, `AGENTS.md`, and the architecture and security specifications. Goal, review, and research notes remain ignored local files. The private GitHub repository is `chainapsis/vizor-offline-wallet-poc`, connected as `origin`; the final product name remains undecided. The initial branch is `rowan/bootstrap`. Implementation goal execution, device installation, and use of real funds are outside this bootstrap.

The G1 delivery is a reference implementation with synthetic fixtures, local builds, and tests. G2.1 is the first mobile software milestone; the user deferred physical-device details. Full mobile custody and Vizor integration retain their own validation criteria. Software conformance does not establish supported devices, physical air gap, or suitability for real funds.

The Rust workspace contains `seal-core`, `seal-protocol`, the online-only `seal-test-host`, and `seal-mobile`. Select the signer independently to avoid Cargo feature unification with the prover. Rust 1.95.0 is pinned. Flutter 3.47.2 is pinned in `.fvmrc`; `app/` contains the G2.1 synthetic review prototype.

```bash
cargo test --locked -p seal-protocol
cargo test --locked -p seal-core
cargo test --locked -p seal-test-host
python3 scripts/check-signer-boundary.py
python3 scripts/inspect-dependency-pins.py
python3 scripts/check-clean-source.py
bash scripts/verify-g2.sh host
bash scripts/verify-g2.sh android
bash scripts/verify-g2.sh ios
bash scripts/verify-qr.sh host
```

On macOS, `bash scripts/verify-g1.sh` combines formatting, tests, Clippy, the independently selected signer dependency graph, dependency-pin inspection, a measured real proof, and a source-only rebuild with a fresh target directory. Local execution logs and measurement records are ignored artifacts; the fixture manifest and tests preserve the expected reference behavior. A successful software run does not establish mobile custody or chain acceptance.

The host CLI uses only synthetic fixtures; `generate` writes or overwrites its generated artifacts and manifest without removing unrelated destination files, while `reprove` measures proving without altering the frozen input.

Conversation is in Korean. Repository documentation, code, and commit messages are in English.

Existing `seal-*` crate names and other prototype identifiers are technical names, not confirmation of a product brand. Naming documentation does not change the frozen G1 protocol or transaction fixtures.
