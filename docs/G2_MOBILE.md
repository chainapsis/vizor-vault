# Offline Signer Mobile Foundation Contract

The Android/iOS app provides storage-aware bootstrap, profile selection, native vault creation/restoration, protected account QR reveal, synthetic review and platform probes through one Rust session owner. The shared core implements native BIP39 generation/restoration/confirmation and a direct-native one-use signing boundary, exercised with public synthetic vault material through the actual host C ABI and independent host verification. Both platforms implement native protected-store/authentication coordinator components and dedicated recovery controls. Isolated native component lanes exercise those controls with synthetic custody and verify fresh responses independently. Separate Android/iOS app lanes drive actual Flutter setup, native recovery handoff, account reveal/denial/hide and injected-input protected request review. Shared deliberate approval, fresh native protected retrieval, one-use signing, transient response QR and acknowledged handoff are connected. App runners verify the ordinary profile with synthetic custody; full physical custody and private Vizor integration remain outstanding. [QR_TRANSPORT.md](QR_TRANSPORT.md) defines camera review and account QR presentation.

## Components and build profile

| Component | Implemented responsibility |
| --- | --- |
| `app/lib/ui/` | Flutter screen, controller, visible review, lifecycle discard and late-result rejection |
| `app/lib/data/` | Bounded non-secret native service and immutable presentation model |
| `crates/seal-mobile/` | Build-selected network validation, immutable native request ownership, separate JSON and privileged direct-native C/JNI operations |
| `app/android/` | Kotlin bridge, disposable Keystore probe, foreground gate and screen/backup configuration |
| `app/ios/` | Swift bridge, disposable Keychain probe, foreground gate and native snapshot cover |

Flutter 3.47.2 is pinned in `.fvmrc`; Rust 1.95.0 is pinned in `rust-toolchain.toml`. Use `fvm flutter` and `fvm dart`. The small app uses Flutter `ChangeNotifier` and platform channels without third-party runtime Dart packages. It does not inherit Vizor's form-factor build contract.

The current prototype package/bundle identifier is `com.chainapsis.seal` on both platforms; it does not establish a final product name. Seal was tentative, and `vizor-offline` is a proposed development label. This build profile supports arm64 Android, arm64 iOS and arm64 iOS Simulator on an Apple Silicon macOS host. Android min SDK is 30; actual `KeyInfo.securityLevel` inspection requires API 31, so API 30 is explicitly unverified for custody capability. The native build script defaults to NDK 28.2.13676358 and accepts an explicit `ANDROID_NDK_HOME`. SDK/NDK/Xcode availability is a build prerequisite, not a device-support claim.

Android production Release requires the ignored `app/android/key.properties` and its external keystore. Missing signing inputs stop both APK and App Bundle builds. The separate `inspection` build is unsigned, uses the `.inspection` application ID and release/AOT code, and excludes synthetic custody. The installable `.e2e` build uses the Android debug identity and debug Flutter engine. Release artifact inspection requires an explicitly supplied publisher certificate SHA-256. The iOS unsigned build uses `--no-codesign`; signed artifacts have a separate explicit inspection mode below. These build lanes do not establish official distribution, reproducibility or a production signing-key process.

The tracked Gradle 9.3.1 Wrapper JAR and distribution checksum match the [official checksum list](https://gradle.org/release-checksums/). Strict [dependency verification](https://docs.gradle.org/current/userguide/dependency_verification.html) covers artifact bytes and metadata through `app/android/gradle/verification-metadata.xml`, including build plugins and the Flutter included build. The initial checksum baseline uses the existing resolved cache and has no trusted-artifact exemptions. It must be reviewed when dependencies change; recording cached checksums does not independently authenticate every upstream publisher.

Native seed generation and signing use the platform-default RNG paths selected by `getrandom` 0.3 and 0.4. `crates/seal-mobile/build.rs` rejects a global `getrandom_backend` cfg, including 0.4's `extern_impl` selection. After each Cargo build and before copying its library into the app, `scripts/build-mobile-native.sh` runs `scripts/check-rng-backend.py` on that exact unstripped output and records `artifacts/rng-backend-<target>.json`. iOS must import `CCRandomGenerateBytes`; Android must import libc `getrandom` or resolve it through `dlsym`. The checker also rejects fixed custom-backend names for 0.2, 0.3 and 0.4 in symbols and raw bytes. Import presence is artifact-level evidence; attributing the seed/signing paths also depends on source inspection and the build guard. These checks assume the trusted Cargo/build-script and inspection-tool paths; direct compiler invocations, injected prebuilt objects or per-crate wrappers can bypass parts of that argument. Packaged Android libraries supply only positive import evidence because packaging strips the symbol table; a name-free binary alone does not rule out `extern_impl`.

Native builds select `scripts/native-build-rustc.py` as their Cargo compiler
wrapper. It appends source-root and Cargo-home path mappings to
`/vizor-offline/source` and `/cargo` after Cargo resolves compiler flags from its
environment and configuration. It does not replace `RUSTFLAGS` or
`CARGO_ENCODED_RUSTFLAGS`; configured backend selections still reach the RNG
build guard. An environment-selected outer compiler wrapper is chained, and
Cargo retains its workspace wrapper. The native wrapper takes precedence over
a file-configured outer wrapper. Real Cargo/host-compiler tests cover flag
precedence, configured backend rejection, paths with spaces and nested roots.
These tests establish tooling behavior, not reproducible release artifacts.

The iOS Runner Release configuration enables Xcode deployment postprocessing
with `STRIP_STYLE=debugging`. Xcode removes debug-map symbols from the shipped
executable while retaining its global symbols for the existing artifact
inspector. `dwarf-with-dsym` and the executable UUID remain enabled for external
symbolication; copied frameworks retain their existing strip policy. Fresh
Release comparisons must check the raw app bytes, matching executable/dSYM
UUIDs and an app frame resolved through the dSYM. A dSYM's own byte identity
is a separate claim from the installable app's reproducibility.

### Android release artifact inspection

`scripts/inspect-android-artifact.py` inspects either the unsigned inspection
profile or a release APK with an explicit expected publisher-certificate SHA-256.
Manifest, backup resources, signature, native-library and test-exclusion checks
all read one private temporary regular-file copy. Source and copy identities bind
SHA-256, byte size and filesystem identity before and after inspection; observed
replacement or mutation fails the collection. Input symlinks and special files
are rejected without blocking on a FIFO.

The report records the original selected APK path and the inspected copy's hash
and size. Its report and pending paths are checked for lexical/resolved overlap,
leaf symlinks and hard links to the input before any mutation. Once those paths
are safe, a failed source check, SDK lookup or inspection removes stale success
reports; a fresh complete report is published through an atomic replacement.
These checks preserve the exact profile, permission, backup, library and publisher
pin policy. The copy is not an atomic filesystem snapshot. Neither a matching
copy nor a valid signature establishes official provenance, reproducible source
correspondence, signing-key custody, installation, update or physical acceptance.

### iOS release artifact inspection

`scripts/inspect-ios-artifact.py` defaults to unsigned inspection. Explicit
`--mode signed` requires independently established public expectations for the
production bundle, Team ID, application ID, leaf signing authority and certificate
SHA-256, effective app and provisioning-profile entitlement plists, distribution
class, and the code-signature identifiers of App.framework and Flutter.framework.
`--help` lists the required flags. Never derive the expected identity from the
artifact being accepted, and never supply private signing keys to this tool.

Signed mode separately verifies the app and both approved frameworks, binds each
to the exact expected identity and certificate, and checks profile authorization,
certificate membership, distribution flags and validity dates. Both modes retain
the exact production plist, Mach-O/linkage and test-exclusion policy. Inspection
runs against one private temporary copy; source and copy identities include every
directory's path/type/mode and every regular file's path/type/mode/content hash.
Before/after comparisons reject observed changes. This copy is not an atomic
filesystem snapshot and does not observe transient source states between checks.

The report and its pending file must be outside the source bundle and cannot
overlap its ancestors or use leaf symlinks. Lexical and resolved paths are checked
before any write or deletion. The source bundle is never an output destination.
Signature/profile consistency and caller-supplied pins do not establish official
distribution, current Apple trust or revocation, offline launch lifetime,
installation, key custody, backup or update continuity. Those remain separate
platform acceptance requirements.

## Build-selected signing network

`--dart-define=SEAL_SIGNER_NETWORK=mainnet|testnet` selects the signer network
for Dart admission/presentation and the Rust native library. The default
remains testnet for the frozen synthetic software lane. Production Release
packaging requires an explicit network; omission fails the build. Xcode supplies `DART_DEFINES`; Gradle
forwards Flutter's `dart-defines` property to the same strict decoder. Unknown,
duplicate or malformed values fail the native build. Cargo selects exactly
one `seal-mobile` feature using `--no-default-features --features mainnet`
or `testnet`. C/JNI `seal_signer_network` returns the unchanged protocol wire
values: mainnet 1, testnet 2. Incoming QR data never chooses the network.

Before inventory, setup or unlock, Flutter checks the no-argument public
`signerNetwork` method against its selected network. It accepts only the exact
integer wire value and blocks custody routes when the build layers disagree
or the constant cannot be checked. This bootstrap query reserves no custody,
requests no authentication and returns no private wallet data.

The current shared account-zero path follows
[CORE_TRANSACTION_CONTRACT.md](CORE_TRANSACTION_CONTRACT.md), including the
verified V5 Orchard and V6 Orchard/Ironwood spending shapes and supported
outputs. Multiple recipients in that single transaction do not require the
historical multiple-recipient profile. Pairing and address verification retain
their own scoped admission. The parsed account, request and native context
must all match the selected network.

The protected ordinary, multiple-recipient and independent-batch entry points
admit their bounded account-zero policies on the build-selected public network.
The protected record remains network-bound: changing a build does not rederive
or convert stored custody. These profiles do not expand the separate shared
single-transaction capability or imply application acceptance on either network.
Network selection is not chain acceptance evidence.

### Shared request phases

The keyless shared scan has a compiled 120-second native limit. Complete
reassembly starts the 300-second preflight/review window; stopped capture and
hidden-camera acknowledgement precede viewing-only review. Authentication and
signing phases each have their own 120-second bound, and the native response
display has a 120-second bound. `seal_spend_phase` exposes the current remaining
time; UI activity, duplicate frames and retries do not renew it. These phase
limits differ from the historical ordinary entry point's original session
deadline. A measured cycle-derived scan allowance remains separate work.

Shared scan admission returns fixed native status `13` for a request that
exceeds a transport or preflight resource bound. Its failure packet has a zero
handle and zero fragment counts. Existing status numbers and packet layouts do
not change. Malformed input remains invalid input; an upstream custom PCZT
deserialization error alone is not evidence of a collection-budget breach.
Only a matched current scan is discarded. A foreign or stale handle cannot
retire another scan.

Both platform coordinators publish the bounded `resource_limit` error after
exact-owner retirement. The camera's decoded ASCII fragment limit uses
`camera_resource_limit`; empty or non-ASCII frames remain invalid frames.
Native camera admission retires the matched scanning owner with the resource
reason before camera release can report ordinary cancellation. No additional
Flutter command, protected read or signing authority is introduced. Flutter
asks the user to return to Vizor and prepare a new request after cleanup. An
error during signing retains the existing possible-handoff warning instead
of suggesting a safe signing retry.

Once Vizor has completely received the signed response, the user acknowledges
the scan on the Vault to conceal it. That acknowledgement must not depend on
Vizor's proof generation, submission or confirmation, and is not an authenticated
receipt. Vizor's preparation/proof/checkpoint lifetime is a separate online-owner
contract.

Vault storage is an unreleased current-only contract. Creation and restoration
write only the current platform identity bound to the selected network: Android
bound-storage envelope version 2 or iOS device-passcode identity version 3.
Both protect the unchanged canonical plaintext payload version 1. Normal
protected operations require the exact platform identity, network and account
commitment. A current identity for another network remains a real
`networkMismatch` guard and is never re-derived or rewritten for the build
network. On iOS, the historical `vault-v1` directory and expectation format
byte `2` remain the filename and bytes for current identity metadata; they are
not legacy protected-item versions and must not be renamed or re-encoded.
Noncurrent protected items are outside this product contract: the app does not
query, move, delete, migrate or warn about them, and no backward-compatibility
or adoption path exists. Phrase viewing and deliberate removal apply only to
recognized current records. No entropy or seed crosses Dart. Physical update
and custody continuity remain separate acceptance requirements.

## Native boundary

The Flutter channel is `com.chainapsis.seal/native`. It exposes `nativeCall` (raw UTF-8 JSON typed bytes), `probeCapabilities`, `signerNetwork`, `vaultInventory` and `vaultInspect` (the latter four take no arguments), `launchRecovery`, `revealAccount` and `cancelAccountReveal` (exact bounded maps below). Protected request start, approval, revoke and hidden acknowledgement have their separate bounded methods below. Secret bytes must never cross this channel. Account QR matrices, request and review data contain no spending seed but remain private wallet data outside synthetic fixtures.

`vaultInventory` returns only `{version:1,state:<enum>,recoveryEligible:<bool>,profile?:<known profile>,inspectionCode?:<fixed code>}`. States are `empty`, `locked`, `missing`, `inconsistent`, `corrupt`, `unavailable` and `networkMismatch`. Locked custody includes the exact profile; a current platform-identity network mismatch includes it only when native metadata also permits the separate recovery-word path. `recoveryEligible` never authorizes normal custody use, network conversion or signing. A failure code identifies a fixed inspection step and must match its failed state; it contains no item values, OS error text or wallet data. Android inspects the fixed ciphertext file header/metadata and actual key policy under the creation lock, without initializing vault storage, creating a key or decrypting a payload. Before store construction for a reserved native root, Android also reconciles a valid owned-creation journal under the app-private current-UID directory and exclusive process-writer boundary. Exact `PREPARED` may discard only its strict bounded update temporary before rollback. Exact `AUTHORIZED` may discard and recreate only its strict bounded blob/marker temporary at the same random transaction name while the fixed target is absent, then finish marker-last publication. This is independent basename revalidation under an exclusive app writer, not an inode-bound rename. Unsafe metadata, unexpected names, oversized files, fixed-target mismatches and foreign or malformed state are preserved. iOS requests only Keychain attributes using a fresh noninteractive context, validates its fixed policy marker and public access-control/accessibility metadata, and never requests item data or skips authenticated items. Both platforms also read a fixed, non-secret installation expectation without creating storage. Empty requires absent expectation and custody; a valid expectation with absent custody is missing. Custody without an expectation or a profile/component mismatch is inconsistent. Creation publishes the expectation only after custody, and reports success only after durable publication and readback. A failed commit preserves existing custody. Protected retrieval requires the matching expectation before authentication and again before native secret use. The expectation cannot attest hardware, ACL flags, account identity, anti-rollback or uninstall/deletion. Stable key/blob mismatches are inconsistent; inspection/authentication/provider failures cannot become empty or locked. Native lifecycle/admission changes invalidate queued results. The strict Dart parser rejects unknown versions, states, profiles, failure codes, code/state mismatches and extra fields. Metadata inventory does not establish payload integrity, actual credential enforcement, physical support or authorization to sign. A normal locked result additionally requires the native process viewing owner to be Ready for the same custody generation. See [SECURITY.md](SECURITY.md#bootstrap-inventory).

On both platforms, `vaultInventory` remains metadata-only. A supported stored vault without a cold attempt returns only the fixed `vault_authentication_required` failure. Initial loading dispatches no-argument `vaultInspect` once; this performs the actual credential-protected record read and `begin -> prepare -> clear/release -> commit` viewing installation. It is not an attributes-only unlock or preliminary `evaluatePolicy` login. If the native process is already Ready, inspection returns current metadata without a protected read. Cancelled, denied or expired cold attempts require an explicit Unlock vault retry; native process retry state survives host recreation. Resume never automatically retries protected bootstrap. A stale context after a confirmed fault is unavailable rather than a fresh-cold fallback. Fixed diagnostics, including `APP-I10`, stay in Details for support and are omitted from normal authentication retry screens.

Dart holds no verified-session authorization cache. Public navigation and resume recheck metadata against the native viewing owner; a Ready identity may survive background and host recreation. Viewing identity remains process-only, contains no seed or protected payload and holds no storage root. Creation/restoration install it from their already-owned final material after custody commit and before success, without another prompt. Pending cold installs cancel on actual background and cannot publish late. Request/display/approval lifetimes remain independent and still revoke on their existing lifecycle boundaries. Signing after approval, account reveal after consent and phrase viewing each retain a distinct fresh credential-bound protected intent.

Native interrupted-creation recovery precedes fresh inventory under the same storage owner and platform creation lock. Android may retire bounded exact private pre-key prepare temporaries only when no fixed journal exists; no wrapping key, ciphertext or expectation is touched by that orphan cleanup. iOS publishes a protected, backup-excluded 80-byte `PREPARED` journal, advances it to `AUTHORIZED` before Keychain addition, publishes the expectation last and deletes the journal only after readback. The exact authorized transaction can finish a missing marker for only its selected bound identity; ambiguous or foreign custody remains blocked, and K03 does not establish verified storage. Exact bounded prepublication prepare/authorize and creation-marker write cuts are retired only within the ownership/state rules in [SECURITY.md](SECURITY.md#bootstrap-inventory). A missing marker without that journal grants no repair authority. Both platforms preserve fixed corrupt or mismatched custody and require fresh policy inspection before normal use. Synthetic interruption tests and actual emulator/simulator filesystem operations do not establish real process-death, power-loss, OS authentication or physical update behavior.

`launchRecovery` accepts exactly `{version:1,mode:create|restore|createDice,profile:<known platform profile>}`. The optional dice selector carries no base, roll, count, token or entropy fields. Native parsers reject extra fields, noninteger versions, unknown modes and a profile for another platform. A fresh empty inventory and current foreground/admission generation are required before presentation; existing, missing, inconsistent, corrupt or unavailable storage is never replaced. Android keeps StrongBox and TEE distinct and checks the actual generated key against the exact requested profile. iOS uses only its device-only `.devicePasscode` Keychain contract. Native recovery creates only current platform custody: Android bound-storage envelope version 2 or iOS device-passcode identity version 3, both wrapping canonical plaintext payload version 1. Noncurrent protected items have no query, warning, removal, reprotection or migration route. A current identity for another network remains blocked as `networkMismatch`. Mixed or foreign current identities remain inconsistent. A weak engine-scoped plugin registrar supplies the attached iOS Flutter presenter; no global key-window lookup is used. Results arrive after native cleanup and modal dismissal and contain exactly `{version:1,status:completed|cancelled}`. Faults use bounded stable error codes without provider details; a sticky cleanup failure is `vault_storage`, never retryable `vault_busy`. The launch service is independent of the serialized review channel, so lifecycle reset cannot wait behind a user-input operation. No recovery words, answers, drafts, tokens or protected data cross the channel.

Flutter performs inventory after its first active frame and on resume, not before `runApp`. Empty storage reaches setup; supported stored custody reaches the cold protected read before Home, or metadata-only Home when the native process viewing identity is already Ready; failed or invalid observations block setup. Creation shows screen-lock and offline preparation as two plain tasks, with OS-update and private-space guidance in Details, followed by explicit protection inspection. There is no checkbox acknowledgement gate. Restore skips both and starts exactly one noninteractive capability probe. It launches native restore directly when that probe explicitly reports StrongBox available, otherwise measured TEE available, or the current iOS device-passcode profile available. Both creation and restoration select the highest-priority available measured profile automatically; there is no user profile choice. Unknown, unverified, software, unsupported and malformed results never auto-launch and remain on the existing protection guidance. Android 11 or earlier remains rejected, and the persistent key must still pass its selected profile’s exact hardware and authentication checks. The async handoff rechecks its exact restore intent and route epoch, foreground state, selected build network, current empty inventory and every busy/cleanup/custody gate. Back, background, disposal or a superseding route invalidates a late probe result. Native launch repeats its own foreground, admission and empty-storage checks. `physicalValidation` stays false; runtime observation/creation does not establish support. Completed creation/restoration requires fresh locked inventory with the exact selected profile; mismatches remain blocked. Cancel/error also re-inspects storage. Cleanup failure blocks replacement for the process lifetime. Leaving synthetic review waits for native cancellation and refreshes inventory before returning to Home, including a background/resume interleaving.

### Native custody retirement

The iOS native retirement flow connects the shared strict launch/cancel contract to a UIKit final warning, acknowledgement and destructive action. Read-only preparation retains both directory and valid public-marker descriptors. Final commitment requires those same private, protected, backup-excluded inodes at the fixed paths before any Keychain deletion. Identity checks bracket path-based attribute inspection. It deletes only the fixed Keychain identity with a noninteractive context, accepts only verified item absence, and then unlinks the held marker last, flushes the directory and rechecks both stores and the named directory. Replacement, malformed state and unknown I/O fail closed; descriptor-close failure cannot report success. It never requests secret item data. The serial worker owns the whole irreversible attempt across background; failures latch custody closed, including failures after unlink.

The iOS process gate has exact root owners, counted child work, atomic metadata observations and one-use exclusive removal reservations. A closing root remains reserved until its children drain; stale owners cannot release or poison replacements. A committed synchronous removal keeps exclusion through worker completion even if lifecycle cancellation requests closure. Unknown cleanup permanently blocks the gate. Observation validity belongs to the exact live observation, including its generation, rather than a transferable ticket.

The iOS custody coordinator captures a counted use before native begin or protected-worker dispatch. It either reserves a new root or borrows the exact root synchronously supplied by its presentation owner; it cannot discover or join an unrelated root. The use stays live through protected retrieval, retained display, response conversion, exact cancellation and worker drain. Review transfer releases only the coordinator's child and retains a borrowed root for its destination. Closing a root after marker inspection prevents authentication. Ambiguous native begin and cleanup failure poison the shared gate before any failure callback, including same-root reentry into another coordinator. Idle lifecycle reset also participates in custody admission. Internal confirmed removal reserves exclusive admission through the synchronous deletion and terminal callback. Production coordinators use the process gate; test adapters explicitly isolate their synthetic storage.

The production iOS bridge derives its gate from the custody coordinator. Generic dispatch accepts one call through worker execution, main-thread validation and reply; a successful open/scan retains the root for its exact session handle. Stable wrong-handle/session-pending errors preserve that root. Errors that consume or expire the Rust session, malformed/unpublished results and failed first calls require verified fixed reset under the original root, or a sticky fault. Recovery reserves before queued inventory and transfers the same root into the native modal and committer. Plain inventory retains an exact observation through its reply. Account and phrase presentations retain their roots after protected work; review and address presentations retain theirs after viewing-only work. Each remains reserved through actual dismissal or exact rendered-hidden acknowledgement and terminal callbacks.

Camera permission reserves before the OS request and retains exclusion through its exact callback. Background can deliver interruption once but cannot release a live prompt; duplicate or old callbacks cannot close a replacement. Each accepted camera frame captures a counted child before queueing. The platform view also lends a detached child to its serial shutdown queue, including on deallocation. Logical camera revocation or hidden ACK cannot release that child until `stopRunning` returns and `isRunning` is false. An unconfirmed stop blocks custody before completion. Native callback/queue tests and isolated app regression do not establish physical camera acquisition, first-prompt behavior or hardware privacy.

The iOS final-intent flow reserves exclusive removal before serial read-only preparation and retains that same prepared identity through the native warning and final tap. Cancellation, background or verified presentation unavailability before commitment closes the descriptors on the serial worker and returns cancelled without custody mutation. The final tap rechecks foreground and the attached native presentation, commits once before any callback, and survives later lifecycle interruption. Mutation verifies exact Keychain absence before marker-last removal. The flow alone owns the first descriptor-close result; an uncertain close retains the exact prepared resource behind a sticky fault. Actual UIKit disappearance/dismissal and terminal callback drain precede release of process exclusion. The process cache retains immutable status and any unverified file resource, with no old controller, bridge, engine callback or private wallet data. Exact replay does not consume a receipt; stale cancellation cannot affect another attempt. Simulator tests prove software ordering, native admission composition and adversarial replacement behavior, not hardware erasure, OS deletion guarantees or crash durability.

Android reserves one process-wide native root before recovery, phrase viewing, account reveal, viewing-only review/address scanning or generic Rust dispatch. Protected coordinator work and viewing-only workers capture that exact root before native begin and retains child uses through worker drain; stores cannot join a foreign or closed root. Private presentation roots remain reserved through exact retirement and rendered-hidden acknowledgement. Closing a root drains its children before replacement or removal. An uncertain cleanup atomically poisons the exact root, and a stale Activity cannot release or poison its replacement. Rejected cleanup dispatch retains unverified borrowed resources behind that process fault rather than racing erasure or reporting success.

Public inventory uses a distinct metadata observation lease. Root and removal reservations invalidate queued observations, including after cancellation, and exclude new observations until closed. Generic calls reserve before Rust dispatch and clean-close new reservations rejected before JNI. A lost scan-start reply closes the unpublished exact handle and drains native cleanup without waiting for an ACK Flutter cannot send; a published private result still requires its usual hidden ACK. Verified terminal concealment/cleanup may clean-close even when result delivery throws. Account QR delivery uncertainty separately covers and retains its presentation root.

Android camera permission has a separate reservation with a process-unique bounded request code. Background reports interruption once but retains exclusion until the exact OS callback or Activity destruction. Duplicate requests, stale callbacks and another Activity cannot release it. A permission result alone creates no custody, so detached result delivery does not poison storage. These contracts have JVM and excluded app-lane evidence; the app lane pre-grants camera permission and does not establish actual OS-prompt or camera behavior. The iOS native final-intent flow remains outstanding.

Android removal binds the exact process gate and fixed Keystore alias. Rust holds one verified private directory and valid public marker behind an exact random native token. It preflights the fixed ciphertext and owned `.vault-*.tmp` files as private regular single-link files before unlinking, flushes the directory, and verifies absence without reading ciphertext contents. `vault.creation.pending`, every `.creation-*` name and every `.expected-*` name reject removal unchanged; removal never interprets or cleans creation transactions, so a matching stale journal must first reconcile under the storage owner after complete committed-custody verification. Enumeration is capped at 256 entries and 64 ciphertext temporaries; temporary names are at most 64 bytes and files at most 119 bytes. Unknown names in the owned prefix, links, special files, excess entries and I/O failures preserve the marker and fail closed. Keystore deletion and fresh absence checks then precede a second ciphertext check, marker-last unlink/flush, and final file/key absence checks. Neighbor files remain untouched. Closing the reservation during committed work keeps exclusion until the worker drains. Inventory also holds a use lease, and a removal generation invalidates queued observations even after the reservation has closed. These checks establish software ordering, not physical erasure or power-loss durability.

Android `launchVaultRetirement` and `cancelVaultRetirement` accept exactly `{version:1,id:<64 lowercase hex characters>}`. Launch reserves process exclusion before a serial read-only preflight, retains that same directory/marker identity, and presents a native recovery/migration warning. A native checkbox enables the final **Remove wallet** button; neither an approved boolean nor a Flutter confirmation command exists. Foreground and exact attached presentation are rechecked at the final tap. Cancel, Back and background before that tap close the held file resource without changing custody. After commitment, cancellation and Activity destruction join the irreversible serial worker. Actual overlay detachment and callback delivery precede reservation release; an unknown file, provider, dispatch or dismissal failure blocks custody.

Terminal launch replies contain exactly `{version:1,id:<same id>,status:removed|cancelled}`. Cancellation returns `removed`, `cancelled` or `absent` for that exact id. A process-owned immutable receipt survives Activity recreation, can be replayed without consuming it and cannot cancel a replacement. The terminal cache releases Activity/engine callbacks and retains no recovery or viewing data. JVM and emulator native-component cases cover healthy/corrupt fixtures, zero-mutation cancellation, committed Activity recreation and receipt replay without protected retrieval. Those Android native-component cases alone do not establish the Flutter entry, fresh-empty state clearing, iOS behavior or physical erasure.

Both primitives require a readable valid expectation. Missing custody can be explicitly retired while that expectation remains; corrupt/unreadable or absent expectation is never erased or repaired to manufacture empty storage. There is no secret read, automatic deletion on fault, global reset through Flutter, or new signing authority. Before product exposure, native final intent must reserve every recovery, keyless scan, private display, camera permission and cleanup owner through completion; only the exact successful terminal reply followed by fresh empty inventory may release Flutter's established-vault and retained-fault state.

### Shared retirement presentation

Security and eligible storage/recovery guidance open a separate retirement screen. Its action launches the strict native version/id intent; the final checkbox and destructive button remain native. The shared controller reserves one attempt across launch, cancellation, background and result reconciliation. Duplicate actions reuse its pending task, and uncertain replies retain the same id for a later query. A missing attempt or public empty observation alone cannot clear established custody.

Flutter host-view inactivity can also result from presenting native full-screen controls; it is not itself proof that the native scene left the foreground. [Flutter lifecycle documentation](https://api.flutter.dev/flutter/dart-ui/AppLifecycleState.html) describes these view-transition states. Native Activity/scene callbacks own precommit interruption and committed drain. Flutter retains the attempt through inactive/hidden/paused states and reconciles the exact id on resume only if its receipt is still missing. Native cancellation or commitment results remain authoritative.

Only an exact `removed` receipt starts the dedicated post-removal inventory call. Verification waits for foreground, discards observations invalidated by lifecycle/epoch changes, requires `empty`, and rechecks parent and child cleanup gates. Success advances private/account/phrase and child-controller generations before clearing established/expected profiles and semantic custody faults. A late old callback cannot relatch a removed wallet's fault. Cleanup uncertainty remains permanent for that controller. A nonempty/error observation retains the receipt and old state so a retry checks the same removal rather than performing another deletion. Cancelled retirement preserves eligible late faults and returns to the previous public route. Recovery guidance checks faults before returning to Home, avoiding a loading route when cleanup prohibits inventory refresh.

Service/controller tests cover these races; widget checks cover both themes at normal and narrow/large-text sizes. Both isolated app lanes drive healthy cancellation, a persistent corrupt public-fixture record, native final confirmation, exact removed receipt plus fresh empty observation, restoration without replacing the Flutter engine, and healthy removal. iOS additionally drives actual Home/background/return before confirmation and captures its UIKit warning with the destructive action disabled until acknowledgement. Native records require unchanged preconfirm custody/marker bytes, two dedicated empty observations, two verified removals and no protected retrieval during each removal attempt. Installed artifact/source checks and original-PCZT/response-QR regressions still apply. Android mutates its real fixture ciphertext tag; iOS replaces only its excluded in-memory fixture while retaining valid public metadata. The iOS native flow separately verifies queue ordering, real-file identity/close uncertainty, actual serial-worker lifecycle drain, exact channel/replay, actual UIKit attachment/dismissal and callback retention. These adapters use public synthetic custody and prove no Keystore/Keychain, OS-authentication, physical camera or erasure guarantee.

### Protected account reveal

Locked Home exposes **Show account**. The user must acknowledge that the intended companion receives viewing capability and that copied viewing keys cannot be revoked by hiding this screen. `revealAccount` accepts exactly `{version:1,id:<64 lowercase hex characters>}` with an independently random opaque id. Native admission requires foreground activity, safe private presentation and idle custody without a cleanup fault. The native coordinator authenticates protected vault retrieval, derives canonical AccountExport CBOR and converts it through Rust into bounded QR matrices. The original native export is discarded and cleanup is acknowledged before the presentation result crosses to Flutter. No seed, recovery word, vault record, protected-read token or signing authorization crosses this channel.

The result is exactly `{version:1,id:<same id>,display:<typed UTF-8 JSON bytes>}`. The display DTO and its software bounds are specified in [QR_TRANSPORT.md](QR_TRANSPORT.md#account-qr-display). Dart rejects invalid versions, ids, keys, types, sizes or matrices before constructing its presentation model. It copies a bounded engine reply into mutable owned storage before parsing and erases that copy; borrowed platform data may be read-only. Engine/codec copies and garbage-collected strings do not have a memory-erasure guarantee.

The original 120-second monotonic window begins before protected retrieval and includes authentication, conversion, cleanup and presentation. Native expiry installs a cover and sends `privacyRevoked`; it retains the public display owner until Flutter acknowledges a hidden frame. Flutter has its own timer and checks the original monotonic deadline directly before publication, including after waiting for a resumed lifecycle event. An expected OS-authentication handoff may hold the bounded pending model without displaying it; background/privacy revocation, close, timeout and disposal erase owned module buffers and invalidate that continuation. Resume never renews the window.

`cancelAccountReveal` accepts the same exact version/id map. Flutter removes/erases its display, waits for a frame without it, then acknowledges that exact id. Native returns exactly `{version:1,status:closed|absent}` after matching cleanup; a stale id cannot cancel a replacement. iOS retains a cancelled pending owner through both worker cleanup and hidden-frame acknowledgement, including either completion order. Failure latches custody closed rather than permitting a retry. Android covers a published display on pause; iOS uses the attached scene's capture state and snapshot cover. An ordinary iOS screenshot notification is post-capture, so it cannot establish screenshot prevention. Actual platform capture behavior and OS authentication still require physical tests.

`nativeCall` accepts these exact JSON shapes, rejecting unknown fields and operations:

```json
{"op":"open","account":"<hex AccountExport CBOR>","request":"<hex SigningRequest CBOR>"}
{"op":"displayaccount","account":"<hex AccountExport CBOR>"}
{"op":"review","handle":"<64 lowercase hex characters>"}
{"op":"cancel","handle":"<64 lowercase hex characters>"}
{"op":"reset"}
```

Open/review return `ok`, `handle`, the G1-derived `review`, `reviewHash`, `requestDigest` and `effectHash`. `displayaccount` returns the separate account presentation above without changing the signing owner. Cancel/reset return only `{"ok":true}`. Failures return `{"ok":false,"error":"<stable code>"}` without input or cryptographic error details. The parser is capped at 256 KiB, including JSON and hex expansion; Rust/native output is capped at 256 KiB and Dart accepts at most 128 KiB. Account presentation has its smaller 96 KiB cap. G1's independent CBOR/PCZT limits still apply. These are prototype caps pending device measurements.

The JSON C ABI uses `seal_mobile_call` and `seal_mobile_free`, with a pointer/length owned-response structure in `crates/seal-mobile/include/seal_mobile.h`. Swift copies the bounded result before freeing it exactly once. Android's JNI dispatches through the same Rust owner. The separate fixed-layout direct-native interface below is never a Flutter channel operation. Each app links one `seal-mobile` image; no separately linked handle registry exists. Rust catches unwinding panics at the FFI boundary and zeroizes owned working/output buffers where explicitly implemented. This does not promise perfect memory erasure or protection from a compromised process/OS.

The selected mobile graph excludes the proving host, database, network client and `test-authorization` feature. Only `seal-mobile` enables the privileged `seal-core/native-vault` feature; the independently selected core has no authorization feature. Its consuming `VaultMaterial` completion requires a confirmed canonical vault record; the raw-seed operation completion is crate-private. There is no public generic authorization constructor or signing/hash-signing command. The synthetic test-authorization capability remains unavailable through the app.

## Selected-network linked-TEX request route

The selected-network linked-TEX extension uses the same keyless Scan request route
and process-wide request owner as ordinary shared-spend work. Complete QR
reassembly performs bounded public-shape validation without reading custody.
`seal_request_profile` distinguishes the exact current handle or lease only
after native admission; neither Flutter nor the adapter guesses from a token's
size. Stopped capture and a rendered-hidden acknowledgement precede
viewing-only review access. `seal_vault_linked_tex_review` derives and verifies the
account, transparent extension, both transactions and immutable review, then
adopts the existing native linked-request owner. Its 96-byte binding contains the scan
handle, linked digest and review hash; the equally sized independent-batch
binding is a distinct type and cannot authorize a TEX pair.

The installed process viewing identity coherently contains the ordinary account
context and transparent extension derived from the same authenticated vault material. The ordinary export, protected record,
network binding and capabilities remain unchanged. The product uses the same kind-9 Connect envelope and includes policy-enabled transparent viewing data for this same account; it never adds a second pairing path. Connect discloses the public-address and refund-tracking visibility described in [Transparent signing operations](TRANSPARENT_OPERATIONS.md). Historical separate-extension native primitives are not a product pairing surface.

The kind-9 Connect envelope is the exact three-element message
`[1, 9, nested_kind_1_bytes]`. Its nested account export uses an
Orchard-plus-P2PKH ZIP-316 UFVK and the commitment over that complete key. The
standalone kind-1 Orchard export and kind-6 TEX extension retain their existing
wire shapes. The unshipped four-element Sapling-context and five-element
transparent-context drafts are rejected without compatibility or migration.
Every Sapling spend or output, including zero-value and dummy outputs, is
rejected before review. The product asks for a Unified Address or transparent recipient address and exposes no internal Sapling-change route.

The shared channel carries a distinct `linked_tex_v1` review result containing
only the profile, verified review, native remaining lifetime and exact
`{profile, handle, linkedDigest, reviewHash}` binding. The ordinary seven-field
binding and schema-2 wire messages remain unchanged. Dart accepts Mainnet and Testnet with exact native network binding,
checks integer balances and renders Amount, the TEX recipient with its full-address
control, a plain public-payment disclosure and one Tx fee combining both fees.
Verified change and one total debit follow under Not shown on Vizor. The linked
dependency, temporary output/input, individual fees and funding facts stay in a
collapsed Details for support control.
The existing small X and Slide to sign control bind to the frozen review.

Approval consumes the complete funding/payment pair. A second fresh protected retrieval
produces both signatures or no response. Rendering requires the exact completed
lease, canonical response hash, linked/review bindings and verified funding
signature location. Original deadlines, one-use rendering and exact-owner
cancellation apply through retry and delayed worker completion. QR and response
limits are unchanged. The online-only test host independently verifies both
signatures against the original PCZTs and extracts both effect transactions.

Both platform custody coordinators dispatch review, signing, status, rendering
and exact cleanup by the stored native profile. TEX uses the original
120-second native review lifetime through authorization, signing and response;
neither a platform callback nor Dart refreshes it. Responses remain native
allocations; Flutter requests bounded QR matrices lazily and acknowledges exact
concealment before replacement. Raw CBOR, keys and PCZTs do not cross the channel.

Host tests independently verify the actual keyless-to-signing C ABI response
against both original PCZTs. Flutter controller/widget tests cover typed review,
ordinary regression, cancellation, native lifetimes and large-text layouts.
The iOS Simulator native lane runs the real Rust scan/review/sign/render path
with substituted Keychain/authentication and decoded camera input. These checks
do not establish real OS authentication, sensor acquisition, physical QR exchange
or physical Mainnet TEX acceptance.

The excluded Android component lane also drives the production shared-request
coordinator, strict linked review/display parsers and real JNI owner through
scan, stopped/hidden capture, two synthetic protected reads, signing, lazy frame
access, concealment acknowledgement and stale-lease replacement. Fresh responses
from both platform lanes are independently verified against the two original
public-fixture PCZTs, including signature verification, extraction and exact
effect transaction IDs. Android's runtime lane substitutes protected reads;
its separate JVM custody tests cover fresh authenticated Cipher/read dispatch.
Neither layer proves actual Keystore or Keychain authentication enforcement.

## Direct native ordinary-signing boundary

This interface implements shared signing mechanics, not platform authentication. Trusted Kotlin/Swift custody adapters must call it only after deliberate approval and actual protected retrieval; the native coordinators and the deliberate shared-app approval route implement that composition. Rust cannot verify an OS authentication result from plaintext bytes. A native process/OS compromise is outside this enforcement boundary.

- `seal_native_begin` accepts a fixed 128-byte binding: the native review's handle, request digest, review hash and effect hash. It consumes the owned validated request, derives expected bindings internally and creates a random nonzero 32-byte lease. A wrong handle preserves the current review; a matched request with a binding mismatch is discarded and requires rescan. No lease is returned over JSON or Dart.
- `seal_native_status` checks the exact current lease and original deadline. `seal_native_abort` accepts only cancellation, denied or unavailable terminal reasons; there is no successful-authentication reason.
- `seal_native_finish` accepts the exact lease and exactly 80 bytes of canonical vault material through C/JNI only. Raw seeds are rejected. The Rust-owned plaintext copy is zeroized immediately after consuming/revalidating/signing the request. Success returns bounded canonical `SigningResponse` CBOR with a numeric status, using the existing explicit-free ownership contract. Failures return an empty buffer and stable numeric status.
- `seal_native_render_response` accepts the exact completed lease and the canonical CBOR that `finish` produced, at most 1536 bytes. It performs no signing or protected retrieval and is unavailable through the Flutter JSON command API. Success returns a distinct status/display-buffer result containing bounded QR matrices; free it once with `seal_mobile_free`. The native caller still owns and must erase its original CBOR. Native platform buffer transfer, outer approval and strict Flutter matrix presentation are connected below.

The owner transitions Reviewing -> Authorizing -> Signing -> Responded. The initial scan/open timestamp remains authoritative throughout; approval never renews it. Signing releases the owner mutex so reset/cancel/background can invalidate a pending result. Publication rechecks the exact lease and deadline; late output is discarded without touching a newer operation. A current wrong-account or signing/packaging failure is terminal. Responded stores the original handle/deadline and a zeroizing native lease, preventing a lost display result from silently signing again. Exact native abort, JSON cancel or reset discards it. The native lease cannot finish again. The response itself is not persisted by the owner.

Both platform coordinator signing calls additionally require the original caller's monotonic deadline. The native caller captures it before opening the request and carries the same value through approval and authentication; starting a protected read cannot create a fresh 120-second window. Invalid, expired, nonfinite or more-than-120-second remaining deadlines fail before native begin or an authentication prompt. Current-ticket checks also reject expiry during protected retrieval and before response publication, independently of a UI timer. The native review owner propagates that original deadline through shared-app approval, protected retrieval and response display. Component tests exercise direct deadline checks separately from UI timers.

A fixed begin result must contain a nonzero lease only on success and an all-zero token on failure. Both platform adapters reject malformed status/token pairings before protected retrieval. Documented begin rejection statuses grant no lease: invalid input/handle/binding, pending operation, expired request and unavailable entropy do not justify a global reset. Wrong handles preserve another current review. Unknown statuses, malformed packets or uncertain begin ownership latch a custody/storage fault without resetting an unidentified owner. After an accepted nonzero signing lease, cleanup uses only its exact abort: statuses 0, 5 and 6 confirm that verified lease is absent; every unknown/internal/transport result latches a custody fault. Signing cleanup never falls back to a global reset. Android erases the consumed JNI packet on every path; no lease is exported to Flutter.

Completed responses retain the verified approval binding, original timestamp, exact lease and SHA-256 of their canonical CBOR, rather than a second CBOR copy. Conversion admits only `Ready` with a matching lease/hash/deadline, then reserves `Rendering`. Wrong or stale input before that admission preserves the owner. QR construction runs outside the request mutex so cancellation remains possible; publication rechecks the same `Rendering` lease and original deadline before moving to `Rendered`. Duplicate conversion cannot renew presentation, sign again or abort a concurrent first conversion. A post-admission conversion error/panic aborts only that exact lease, and late output cannot clear a replacement. JNI aborts a successfully rendered lease only when Java result packaging fails, not on every rejected call.

The display DTO has exact fields `ok`, `kind:"signingResponse"`, `protocolVersion`, `requestId`, `accountCommitment`, `requestDigest`, `reviewHash`, `effectHash` and `frames`. Each frame contains only `size` and `modules`. The effect hash is native approval metadata, not a field added to the SigningResponse wire. The current ordinary profile requires one Ironwood signature at action 0 or 1 and canonical re-encoding before display. Limits remain six source frames, 256 fragment-data bytes, side length 117 and 96 KiB JSON; these are software bounds pending physical measurement. Protocol version, required signatures and independent original-PCZT verification remain unchanged.

Android JNI accepts only exact-length binding/token arrays, bounds protected bytes before copying, clears Rust-owned copies, and aborts an identified lease on later JNI/panic/packaging failure. Kotlin clears owned plaintext arrays in its encrypted-store component. Swift similarly gates callbacks and borrows protected CFData directly. It owns the original Rust response allocation until native conversion or discard, then retains the resulting QR allocation until coordinator-controlled discard, background or expiry; raw CBOR does not become a production `Data` copy. Original deadlines gate persistence and delivery even without a UI timer. Signing cancellation acknowledgement waits for serial worker cleanup and proof that the exact lease is absent; other operation types retain their separately specified cleanup. Failure blocks replacement custody. The connected Flutter route still requires real key-access authentication and physical-device evidence before custody acceptance.

Both custody coordinators now expose signing readiness as `Unit`/`Void`; the original canonical response allocation never reaches an external completion. Empty or larger-than-1536-byte signing results fail before readiness. A separate native-only `renderSigningResponse` takes no caller bytes or lease. It moves the retained response to the serial worker, keeps the exact accepted lease and original ticket as the busy owner, and erases/frees raw CBOR after conversion on success or failure. Matrix publication additionally checks the same operation, active state and original deadline; stale output is erased. Duplicate conversion cannot replace the pending callback or render again. The resulting native display remains transient until explicit discard, inactivity, expiry or cancellation. On iOS the lease has a boxed owner, cleared only after the worker drains, with temporary C-call copies erased after use.

Cancellation can exact-abort while conversion runs without racing raw-buffer erasure; cleanup acknowledgement and replacement admission wait for the serial worker. A renderer error alone does not establish cleanup, so terminal retirement performs its exact-lease abort handshake even when Rust may already have aborted it. Known absence statuses preserve another owner; an unconfirmed result blocks further custody instead of resetting unidentified state. Android also retires safely if the readiness or display callback throws or reenters. Native tests cover cancellation around conversion/commit/publication, original-deadline expiry without a UI timer, duplicate calls, malformed/oversized results and cleanup faults. Test adapters may retain public synthetic response copies solely for independent host verification; production callbacks receive no raw response.

The host ABI test restores and confirms the public BIP39 fixture through the native vault ABI, then produces a fresh response. `seal-test-host verify-vault-response artifacts/mobile-response.cbor` independently verifies it against that fixture's exact original proven PCZT, required signature set, proof/extraction rules and unchanged transaction effects. `verify-mobile-response` remains a separate verifier for the original raw-seed reference fixture. The iOS test lane exports a fresh actual Swift/native response from its XCTest result and runs the same independent verifier through `scripts/verify-ios-native-vault.py`. Its synthetic Keychain adapter is test-only: this verifies native composition, not OS authentication, whole-app QR E2E, physical custody or chain confirmation.

## Direct native recovery boundary

`seal_vault_create`, `restore`, `words`, `challenge`, `confirm` and `abort` manage one native recovery draft. The direct C/JNI API carries bounded secret dictionary indices and the confirmed 80-byte plaintext record only between native callers and Rust. `seal_vault_validate` validates a protected record without disclosing its UFVK. After account-reveal consent, `seal_vault_export_begin` reserves the selected account, network, export kind and exact intent before protected retrieval. `seal_vault_export_finish` revalidates the fresh record against the retained base and selected viewing identities, then publishes the one-use result under the same generation and intent; `seal_vault_export_cancel` retires only that token. These are native APIs, not Flutter channel commands. See [SECURITY.md](SECURITY.md) for the exact BIP39 profile and record semantics.

Drafts exclude scans and requests. Before restoration has a native draft, foreground word entry uses a 300-second inactivity window. Only an actual input change, edit transition or accepted dictionary word restarts that window; repainting, validation reads and unchanged input do not. Accepting a valid 24-word phrase creates the draft and starts a new fixed 300-second native draft/commit deadline that later activity cannot renew. Creation and dice recovery use that same fixed deadline from draft creation. Confirmation derives outside the draft mutex, then rechecks the exact in-flight token and fixed deadline before releasing material. Cancellation/reset can proceed during derivation and suppress late output without invalidating a replacement. Both platform storage components gate persistence on the current foreground operation, and backgrounding clears the pre-draft editor or active draft instead of preserving either timeout. Native recovery modals own system-keyboard direct word entry and draft cancellation through terminal cleanup. Restore accepts the complete phrase directly; there is no staged three-word route. They keep BIP39 dictionary and checksum validation native and never send words through Dart. Fallback reset requires the current admission generation; a rejected begin cannot reset an existing draft, and stale cleanup preserves a replacement. iOS starts shielded, checks capture before draft creation and immediately before display, and hides content before unexpected disappearance. Unsafe capture, inactivity and cancelled transitions are terminal. Flutter launches these native controls through the bounded recovery channel and separately connects protected account export and deliberate ordinary-transaction signing.

### Physical-dice creation

`seal_vault_create_dice`, `seal_vault_dice_base_words`, `seal_vault_dice_append`,
`seal_vault_dice_undo` and `seal_vault_dice_finish` extend the same native recovery
owner. The base endpoint returns only 24 big-endian BIP39 indices (48 secret
bytes). Mutation results carry native status and a bounded authoritative count;
Android's JNI success payload is exactly two big-endian count bytes after its
standard status, and errors carry no count. No secret or count crosses Flutter.
Status 17 (too few rolls) and 18 (biased rolls) leave the original draft editable;
these native status values do not enable new QR kinds or capabilities.

Both platforms expose a secondary physical-dice entry from creation, retain
ordinary creation as the primary action, erase the starting-word preview before
roll entry, and reuse ordinary backup confirmation/protected persistence after
a valid mix. The original token and 300-second deadline span every phase.
Cancellation, background and expiry use the existing exact-owner cleanup. See
[the custody specification](DEFERRED_CUSTODY.md#user-supplied-physical-dice-entropy)
for the pinned mixing formula, distribution rejection and evidence boundaries.

### Protected phrase-viewing primitive

The shared C/JNI primitive exists. Both platforms connect it to a distinct protected read, a dedicated native viewing modal and a shared Flutter warning/acknowledgement flow. `seal_phrase_reveal_begin` reserves a keyless, purpose-specific owner and returns only `{status:uint32,handle:32 bytes}`. It excludes active drafts, address scans and request/signing owners. It grants neither spending authority nor access to a recovery draft. No JSON or Flutter command returns words.

After fresh protected retrieval, the trusted native caller supplies that exact handle, the canonical 80-byte vault record and a separate, exclusively writable 48-byte output to `seal_vault_reveal_phrase`. Success writes exactly 24 big-endian English dictionary indices, each below 2048. It never returns a secret struct by value. A valid output is zeroed before failure; null or wrong-size output is not written. Null pointers, incorrect sizes or a wrong handle before claim preserve the current owner. Canonical profile, entropy/commitment validation or derivation failure after claim consumes the operation.

The owner transitions `Reserved -> Deriving -> Revealed` once, retaining only its handle and original timestamp. It never retains words. Derivation releases the shared mutex; final exact-handle/deadline commit and the 48-byte output copy occur together under that mutex. Cancellation or expiry before commit suppresses late words and preserves any replacement. The original 120-second lifetime is never renewed by claim, derivation or display. Core expiry cannot retract bytes already returned to native memory: platform presentation must separately shield, discard late delivery and erase its buffers by that deadline, then confirm exact cancellation with status 0, 2 or 5. Unknown cleanup requires a sticky custody fault, never a global reset fallback.

JNI uses zeroizing Rust payload, output and temporary packet buffers. Its result is a status-prefixed 52-byte native-only Java array; the receiving Kotlin owner must erase it on every terminal path. Failed or panicking JNI delivery of successful ownership attempts exact cancellation. A rejected result cannot cancel another owner. Swift callers must own and erase the direct output without converting it into a phrase string, `Data` copy or Dart state. The host and clean-source lanes run `scripts/check-mobile-phrase.py` against the actual C ABI with the public confirmed-vault fixture, output canaries, corrupt records, mutual exclusion and replacement checks. These checks do not establish platform protected access, native phrase UI, JNI runtime delivery or physical capture protection.

Android `PhraseReveal` reserves the original monotonic deadline and keyless Rust handle before preparing its distinct `PHRASE_REVEAL` read. The exact authenticated Cipher decrypts the canonical record; plaintext is erased before result delivery. The coordinator and native painter borrow one validated 52-byte result array. The native grid draws all 24 numbered dictionary words on one screen at normal text size and adapts its columns at large text. Layout changes and scrolling never renew access. No complete phrase string, input connection, clipboard operation or saved UI state is created. Accessibility resolves individual words and remains a trusted OS surface, not a confidentiality guarantee against accessibility services or OS compromise.

`launchPhraseView` and `cancelPhraseView` accept exactly `{version:1,id:<64 lowercase hex>}`. Flutter receives only matching version/id plus `closed`, `cancelled` or a stable failure; cancellation acknowledgement is `closed` or `absent`. Native custody tokens and word indices never cross this channel. Locked inventory and a fresh warning acknowledgement are prerequisites in the shared UI. A missing platform implementation is unavailable, not completed viewing. Unknown/malformed launch results require exact-id cancellation, and uncertain closure blocks subsequent custody. Old asynchronous completions cannot change a replacement route or consent.

Android's native modal hides its accessibility subtree, removes word views and erases the borrowed result before exact-handle retirement. It stays mounted as an opaque surface until serial key-access cleanup completes. Coordinator-driven denial, cancellation, expiry, inactivity or receiver failure invokes the same concealment boundary before erasing delivered bytes. Stale ids cannot cancel another phrase/account operation. An ambiguous begin or unknown exact cleanup latches a custody fault without resetting Rust. Native launch and closure callbacks are isolated so one throwing receiver cannot strand another waiting cancellation. Activity pause/stop/destroy and Back close the modal; the initial warning's close returns to its source section. The excluded Android app lane must verify denial, all four native pages, hide/Back, emulator background/return and callback isolation. Its custody/authentication remain synthetic; physical authentication, screen capture and supported-device acceptance remain separate.

iOS reserves the keyless handle and original 120-second lifetime before protected Keychain retrieval. A fresh `.devicePasscode`-protected read uses a new `LAContext` with zero requested authentication reuse. The canonical 80-byte `CFData` is borrowed directly; C writes into a single exclusively locked 48-byte native allocation. No secret `Data`, array or complete phrase string is constructed. Only validated individual indices are available to the native painter while live. Successful delivery shares the same allocation with the coordinator, and stale or malformed output is erased without publication.

Its separate full-screen UIKit viewer checks foreground attachment, scene identity and capture state before retrieval and immediately before the 24-word grid is exposed. Creation, dice-base display and phrase viewing share the native grid; it changes column count at large text without shrinking the words. The expected protected-read authentication handoff may survive temporary inactivity behind a cover, with delivery deferred until active; visible words, true background, capture notification, expiry and unexpected disappearance are terminal. Screenshot notifications are post-capture and cannot prevent or retract a screenshot. Accessibility resolves individual dictionary words and is part of the trusted OS surface.

The iOS coordinator conceals the exact viewer and accessibility subtree before erasing delivered words, then cancels only its exact Rust handle with status 0, 2 or 5. The serial worker drains in-flight retrieval/derivation before erasing retained native ownership and completing cleanup. The opaque modal remains until that cleanup and actual UIKit dismissal; only then do launch and joined exact-id cancellation receive their three-field terminal replies. Stale ids return absent without cancelling or joining a replacement. Generic reset/camera/custody admission is blocked through presentation and cleanup; ambiguous begin or unknown cancellation latches a storage fault without a reset fallback. Native tests cover these boundaries and a capture change during rendering. The excluded iOS app lane requires denied access, all four public-fixture pages, Done/hide and actual Simulator Home/background/return. These software lanes do not establish real Keychain/LocalAuthentication enforcement or physical privacy.

## Review and lifecycle

### Vault-derived scan primitive

`seal_vault_begin_review_scan` is a direct-native C/JNI primitive with no protected-payload argument. It requires the current process viewing identity installed by cold entry or completed setup. Within the request owner, it rejects an occupied owner or recovery draft and adopts `Scanning` with the exact viewing generation. Its fixed result is `{status:uint32,handle:32 bytes}`; failure handles are zero. It returns no account export, seed, entropy, transaction or signing lease. Missing or stale viewing readiness fails without a lazy protected read.

The bounded frame/review pipeline uses this owner and its original profile deadline. Shared schema-2 signing has separate scan, review, authentication/signing and response phases; historical profiles retain their single original 120-second lifetime. The immutable review requires deliberate approval and a separate fresh protected signing read. `seal_native_cancel_handle` cancels only the exact originating request handle; a stale handle preserves a replacement. JNI packet-delivery failure attempts exact cancellation, and unknown ownership or cleanup latches a fault.

The exact `startVaultReviewScan` channel input is `{version:1,id:<64 lowercase hex>}`. Camera permission precedes admission. Android and iOS use the native process viewing identity to open the request; neither performs protected retrieval or opens an authentication prompt. The destination retains the same token and deadline before transfer, and the serial worker drains before custody admission is released. Failed transfer retires only that originating handle. Neither native callbacks nor Flutter refresh the deadline. The shared keyless schema-2 scanner similarly stops capture and acknowledges its hidden state before viewing-only validation.

Both platform camera registries retain exact view/handle/generation admission. Attachment failure, disposal, expiry, lifecycle loss and fatal frames retire only that owner. Successful final review commits camera completion inside the review owner and rechecks the original deadline, foreground and safe presentation. Old views cannot release a replacement. Review generation remains bound to the installed viewing identity; fresh signing later revalidates that identity and the original request.

Revocation covers private content before notifying Flutter. `cancelVaultReviewScan` accepts the exact version/id and returns `{version:1,status:"revoked"|"absent"}`, retaining terminal ownership. Flutter removes private content, renders a hidden frame, then calls `acknowledgeVaultReviewScanHidden` with the same id. A pre-revocation ACK is busy and is never saved. A matching ACK joins cleanup and returns `{version:1,status:"closed"|"absent"}` only after completion; stale ids preserve a replacement. Unknown cleanup keeps a fault and cover, with no unidentified global-reset fallback. Background, capture, expiry and disposal use the same terminal path. Viewing-only verification has no authentication inactivity exemption.

`PlatformPrivacyEvents` owns the sole incoming Flutter handler. Exact purpose/id revocations and shared-spend events cannot replace another service's handler. Android additionally uses `credentialHandoff` for cold entry and shared signing: a strict versioned BEGIN identifies the exact entry epoch or authorizing request, one-use native token and remaining deadline. Dart's synchronous positive ACK must precede the framework prompt. Matching END completes or revokes the transition; it cannot renew it. Hidden content stays covered, and user departure, detach and expiry invalidate the intent. This transition token carries no custody or signing authority. Framework lifecycle ordering and physical enforcement remain separate acceptance gates.

Existing native and whole-app receipts retain their exact source and authentication contract. A lane that expected protected review does not establish the revised viewing-only path. The assembled feature requires fresh platform and app evidence after this boundary change; sensor acquisition, actual OS authentication and physical QR acceptance remain unverified.

### Native receive-address verification primitive

The direct C/JNI address path reserves the shared Rust owner without retrieving a key. `seal_address_scan_begin` returns an opaque address handle, distinct in purpose from a request-review handle or spending lease. `seal_address_validate_candidate` checks a plain canonical Orchard-only UA for the build-selected network before ownership verification. It rejects UR envelopes, payment URIs, whitespace, uppercase encodings, the other network, unsupported receiver sets and inputs outside 1–128 bytes. This bound belongs to the current account-zero profile, not the general maximum size of a Unified Address.

After a platform freezes its camera candidate, `seal_vault_verify_address` accepts the bounded canonical address and uses the current native process viewing identity. It accepts no protected bytes and performs no authentication. It claims the address handle once, verifies outside the owner mutex and rechecks the same handle, viewing generation and original 120-second deadline before publication. External ownership, internal/change ownership and not-owned are distinct results. Internal and not-owned results must never be presented as verified receive addresses. The fixed 140-byte result returns the full canonical address, with zero failure fields and unused tail. It exports neither a UFVK nor a diversifier index and cannot enter signing authorization. Owned result copies must be cleared by their native owners; the shared process viewing identity remains separate from the address owner.

Malformed inputs rejected before claim leave the owner intact. Every terminal platform path must cancel its exact originating handle and confirm `Ok`, `Expired` or `InvalidHandle`; unknown cleanup is a sticky custody fault. Late derivation or stale cancellation cannot publish data into or erase a replacement. JNI packet-delivery failure attempts exact cancellation, catches cleanup panic and escalates uncertain retirement. The JSON/Dart native command API has no generic address-verification operation.

Rust state-machine tests and the actual host-built C ABI exercise the original confirmed public vault, default/rotated/maximum-diversifier external addresses, internal change, another seed and account 1 of the same seed. Host regeneration must reproduce the exact six-case fixture. Failure-shape, pointer/length, wrong-purpose, one-use, deadline, stale-owner and cleanup-fault checks remain separate from platform integration. It authenticates address ownership only, never the online peer or application identity.

Both platforms connect this primitive through a separate native address owner. The shared app enters from locked-storage Home; camera permission precedes keyless scan admission. The native camera registry assigns receive-address purpose; Dart supplies no purpose, candidate, key, protected record or approval flag. Native preflight freezes a candidate once, releases the source frame, stops capture and acknowledges the stopped state before viewing-only verification can start. An early verification call is busy. Android requires a camera that reached `OPEN` to reach `CLOSED`; iOS waits for `stopRunning` to return on its serial capture queue. Sensor-off latency and physical camera usability remain unverified.

| Vault channel method | Exact request | Successful reply |
| --- | --- | --- |
| `startVaultAddressScan` | `version:1`, lowercase 64-hex `id` | `version`, matching `id`, nonzero opaque `handle` |
| `verifyVaultAddress` | `version:1`, matching `id` | `version`, matching `id`, `verification` |
| `cancelVaultAddressScan` | `version:1`, matching `id` | `version:1`, `status:"revoked"` or `"absent"` |
| `acknowledgeVaultAddressScanHidden` | `version:1`, matching `id` | `version:1`, `status:"closed"` or `"absent"` |

`verification` has exactly `handle`, the build-selected `network`, `accountIndex:0`, `ownership` and the complete canonical `address`. Ownership is `external`, `internal` or `notOwned`. Native copies are validated against the frozen candidate, and the exact address owner is retired before publication. The outer presentation owner remains until revoke, a rendered hidden Flutter frame and matching hidden ACK complete. Unknown cleanup blocks inventory, recovery and replacement custody. The original 120-second deadline includes scan, verification and presentation; native and Dart checks do not rely on UI timers alone.

Camera events contain only `ok:true`, the exact `handle` and `status:"addressAccepted"` or `"addressInvalid"`. The candidate stays native until ownership verification returns its deliberate private presentation. Privacy events identify `kind:"addressScan"` and the exact id. Background, capture, cancellation, expiry and disposal erase owned address/result buffers and suppress late delivery. Viewing-only verification has no protected-read inactivity exemption. Flutter removes the platform view and renders before verification; inactive verification retires its exact owner and rejects late results. A specific native failure delivered after cover/revocation may update the last operation's explanation only after cleanup; it cannot alter a replacement scan.

Native tests cover all six actual Rust vectors, denial, deadlines before/after derivation, worker drain, wrong purpose/id, reentry, camera-stop admission, stale completion and cleanup faults. Shared tests cover strict result parsing, exact-id cleanup, lifecycle races, full-address rendering and narrow large-text layouts. Historical isolated app lanes continued from the restored public vault through denied authentication, rotated external ownership, internal change and not-owned results, then hide/ACK and locked Home. Their protected-address contract must be rerun and updated for the current no-authentication verification path. Host-generated plain-address QR pixels are independently decoded with Vision before their strings enter the excluded test views. The verifiers bind source/build/installed identities, exact vectors and fresh captures to the run. These lanes use synthetic custody and injected decoded input; real OS authentication, CameraX/AVFoundation acquisition, physical QR exchange and private Vizor composition remain outstanding.

### Shared protected request presentation

Locked-vault Home opens a separate `RequestController` and request route. Camera permission precedes the version/id viewing-only native start. Permission results remain hidden during their exact native handoff; verification has no authentication exemption and true background cancels the originating intent. The controller owns only an opaque handle, immutable review, bounded progress and presentation state. It never loads synthetic accounts, supplies protected vault bytes or calls generic reset/open/scanbegin. Its conservative monotonic 120-second deadline starts at request admission; direct deadline checks supplement its timer and cannot extend the native owner's window.

Camera callbacks must match the exact operation and source handle. Completion freezes the native review, ignores later frames and checks the selected profile on the build-selected network. Ordinary reviews require integer V6/NU6.3, two distinct output actions, one real input, canonical empty change memo, bounded values/bytes/addresses and a recomputed input/output/fee balance; expanded reviews add their exact recipient or independent-item bounds and aggregate bindings. Memo-kind consistency follows the pinned protocol implementation; text is decoded before rendering and control characters are escaped. These are presentation checks, not a substitute for Rust's PCZT validation, ownership verification or review-hash binding.

The review presents full recipient and amount, fee, total debit, verified change, full change address, memo bytes, network/pool, expiry and offline limitations. A separate deliberate approval action starts fresh native protected retrieval and one-use signing of this immutable review. Inventory refresh cannot route away from an owned request or its cleanup. Leaving the route first removes camera/review data, revokes the exact native id, waits for a rendered hidden frame and acknowledges that same id; only then can Home inspect storage again. Duplicate events join the same cleanup, late start replies cannot touch a replacement, and unconfirmed cleanup blocks another operation.

Both platform owners capture the 128-byte native binding directly from the exact successful Rust camera response before committing review presentation. The terminal response must have exactly the expected keys, true boolean success, an object review, the matching handle and three 32-byte lowercase hexadecimal bindings. Incoming Flutter approval data does not supply this authoritative copy. A `Completing` phase reserves the handoff before the camera-registry callback, preventing duplicate/reentrant completion. Cancellation, expiry, failure and terminal retirement clear the owned binding; a stale completion cannot adopt a replacement.

### Deliberate approval and transient response

`approveVaultReview` accepts exactly `{version:1,id,handle,requestDigest,reviewHash,effectHash}`. The version is an integer and all five strings are 64 lowercase hexadecimal characters. Admission requires the current native review owner, foreground and safe presentation, the original deadline and no cleanup fault. A stale id or handle preserves the current owner. A matched owner with a binding mismatch is retired before protected retrieval. The owner reserves `Authorizing` before calling custody, so duplicate approval cannot start another read or replace a pending completion. Only its retained native binding and original deadline enter signing.

The coordinator performs a fresh protected read, completes one native signing lease, reports native-only readiness and immediately converts its exclusively owned canonical response to QR matrices. The outer owner checks identity, phase, foreground and deadline again before returning exactly `{version:1,id,display:<typed UTF-8 JSON bytes>}`. No protected bytes, raw response CBOR or lease enters Flutter. Only an exact, one-use credential-transition ticket may retain its current protected intent during the framework prompt transition. Cold entry and shared signing require the synchronous Dart acknowledgement before prompt launch; other native protected intents remain bound to their exact native purpose and busy phase. The original deadline survives completed-END until result cleanup. User departure, expiry, capture, detachment or an unrelated/repeated lifecycle transition retires the intent. Scan, review and rendering/display have no credential exemption. These software transition fences do not prove the cause of an OS lifecycle event or physical enforcement.

The shared controller synchronously reserves approval and checks its original deadline before and after the reply. The response parser validates the exact DTO above, account commitment and all three immutable review hashes; request id is shape-checked because the review DTO does not carry it. Rust retains the exact canonical-response binding, and the independent host verifies it against the original PCZT. Dart owns only bounded mutable QR modules, erases its temporary payload copy and closes partial/late displays. Codec copies and garbage-collected strings have no complete erasure guarantee.

The response screen uses the shared black-on-white square-module player with a four-module quiet zone, 500 ms cadence, pause and manual advance. It keeps full signed payment details reachable and states that Vizor must verify and submit the transaction. **My wallet scanned it** removes and clears the response immediately, revokes the exact owner, waits for a rendered hidden frame and native hidden ACK, then shows **Signed locally** with submission/confirmation guidance. This is a user acknowledgement, not authenticated companion receipt. **Discard response** uses the same exact cleanup and returns to scan; **Back to home** follows the completed handoff. An already copied response cannot be revoked by hiding it. Background, expiry, malformed reply and uncertain cleanup never trigger automatic re-signing, and a cleanup fault blocks replacement.

Controller tests cover lifecycle, original deadlines, malformed native results, stale frames/replies, synchronous privacy reentry and cleanup faults. Widget tests drive the real app route and hidden-frame callback at narrow/large-text and both theme settings, with substituted custody/camera services. They establish shared presentation behavior, not native protected retrieval, camera sensor decoding, OS authentication or a complete signing app flow.

The recorded isolated Android app lane before the process-viewing boundary drove the real Flutter request route after native restoration and account reveal. Only its excluded e2e source set substitutes custody and a platform view: decoded public UR fragments pass through the production exact camera reservation/attachment, worker dispatch, Rust accumulator and final review completion before reaching Flutter's real per-view channel. The visible full recipient, amount, fee, debit, verified change/address, memo, network and expiry match the frozen native-vault review. Discard and rendered hidden ACK must release the owner before a second protected request completes with a distinct handle. A separate host verifier checks every response handle, exact bounded progress/final schemas, stable progress counts, the complete original review and all three bindings. Request frames extracted from the installed test APK must reassemble to the exact original request. Installed app/test APKs are copied back from the emulator and their paths/hashes are checked across the run, so a later local build cannot substitute evidence. The default build also records HEAD and versionable source hashes before compilation and rechecks them before installation and report publication. A changed source or revision invalidates the run. `--skip-build` is explicitly recorded as `freshBuild:false` and does not establish that the installed artifacts were built from those recorded sources. Each run first removes the prior pass report and its request/response/APK evidence.

Run this lane only against an explicitly owned emulator in airplane mode with `python3 scripts/verify-android-recovery.py --serial emulator-NNNN --avd <owned-avd-name> --app-flow`. It pre-grants camera permission to the isolated test package. The injected view, synthetic keys/authenticator and public fixture assets are absent from the inspected Release APK. These checks do not establish CameraX acquisition, ZXing pixel decoding, the OS permission prompt, real Keystore authentication, physical scan usability or custody acceptance. Its app flow also deliberately approves the second request, performs a fresh synthetic authenticated read, signs once and displays the response in Flutter. The runner independently decodes that actual screenshot to the fresh canonical response and verifies its original-PCZT signatures and effects. The scan acknowledgement must hide the response and finish exact cleanup before handoff guidance and Home.

The iOS app lane uses a separate `RunnerAppUITests` UI-test target and an explicit Debug/Simulator build of `com.chainapsis.seal.e2e`. Run `python3 scripts/verify-ios-app.py --simulator <owned-simulator UDID>` only after the task-owned resource record identifies that Simulator. The runner refuses other devices, performs a fresh build-for-testing and executes its exact test-run manifest. It requires the named recovery/account/protected-review case to pass exactly once on that Simulator, with no failed, skipped or expected-failure results. Pre-build source identity, manifest/test-runner hashes and built/installed/post-run app hashes must remain unchanged. It removes the prior pass report before running, independently checks the original native review and all three bindings for two distinct requests, and reassembles exact-original request frames extracted from the installed app.

Only `DEBUG && SEAL_APP_E2E && targetEnvironment(simulator)` includes the synthetic Keychain and injected frame view, with exact isolated bundle and launch-argument preconditions. The coordinator and inventory share one synthetic Keychain and one actual expectation file. A DEBUG-only, explicitly injected per-inode protection observation substitutes the Simulator’s absent `.protectionKey`; the system setter, backup exclusion and filesystem operations still execute. Release excludes this adapter and production never falls back to it. Actual complete-file-protection enforcement remains unverified. Actual Flutter controls perform preparation, native creation cancellation, native restoration/backup confirmation, locked Home, account disclosure acknowledgement, denied and successful protected reveal, hide, complete payment review, discard/hidden ACK and a replacement request. At that revision before the process-viewing boundary, native evidence required one creation and thirteen protected reads: denied and successful account export, two request preparations, a separate fresh signing read, four receive-address checks and four phrase-viewing attempts. That receipt does not establish the current viewing-only review/address path. The injected view retains real `IOSQrFrameCoordinator` backpressure, delivery callbacks, native exact reservation/attachment, Rust worker dispatch and final review commit. Production camera authorization and presentation/capture predicates are not overridden. The runner requires the actual authorized AVFoundation status and handles the isolated app's English/Korean system camera prompt when present; previously granted TCC permission can avoid that prompt. It does not prove a permission prompt occurs on every run.

The iOS Release inspector rejects both synthetic adapter symbols and the test fixture directory. This app lane does not exercise the camera sensor/pixel decoder, real Keychain/LocalAuthentication enforcement, physical capture controls, account QR pixel decoding or physical signing acceptance. Its test-only authentication UIAlert explicitly identifies synthetic key access. No seed or recovery phrase enters Flutter; only the public test fixture's review and bindings are retained as local ignored evidence. Physical privacy, custody, distribution and private Vizor acceptance remain separate gates.

After discarding the first request, the iOS app case explicitly approves the second immutable review, accepts a fresh synthetic key-access prompt and reaches the real Flutter response screen. A test-only sessions adapter records the actual C signer's public response immediately before native conversion; it does not replace signing or return precomputed output. The case retains one named screenshot of the actual response QR, acknowledges the scan, verifies hidden QR content and returns to locked Home. The verifier clears prior raw evidence, requires exactly that passing test and screenshot, then independently decodes the current pixels to the current canonical response and verifies signatures, proofs, finalization and unchanged effects against the original PCZT. A private copy of raw response evidence exists only in the excluded Simulator harness.

Owned entropy, seed and temporary canonical UFVK strings are zeroized when deriving the context. The dependency's `FullViewingKey` and the temporary decoded UFVK types do not provide a complete overwrite guarantee; the context retains private viewing material through scan/review and ordinarily drops it when the owner ends. This limitation does not permit persistence, diagnostics or an unbounded lifetime for the context.

Open runs the profile-specific validator against the decoded account and request under the build-selected NU6.3 policy. Host-provided summaries are not accepted. The Rust owner stores one immutable validated operation, a CSPRNG-generated 32-byte handle, and a monotonic opening time. Duplicate opens fail. Cancel/reset discard it; expired and stale handles fail. Native operations expire at 120 seconds without extending on review. An expired owner is discarded on the next native operation; Flutter also schedules discard before awaiting open so bridge/validation latency does not extend visible lifetime.

The controller rejects late async results using a generation counter and cancels the exact stale handle, which cannot discard a newer request. Platform lifecycle gates close before native reset and reject background calls. iOS additionally rejects callbacks from an older active generation. Background/inactive transitions immediately hide and discard the Flutter review. Process restart starts with an empty owner and no persisted request.

The review screen can load only the frozen synthetic account/request assets and display native-derived network/pool, full recipient address, integer amount/fee/change, full change address, memo, expiry height and all three bindings. Text memos escape C0/C1 and Unicode bidi controls, and exact 512-byte memo hex is expandable. Addresses and hashes remain untruncated and wrap left-to-right. There is no clipboard/share export. Signing remains unavailable in this synthetic screen. Vault creation/restoration is a separate native handoff from Device protection. A successful review is neither a user approval nor an authentication result.

## Platform probes and privacy

### Native passphrase-wallet handoff

The shared Security entry invokes `launchPassphraseWallet` with exactly
`{version:1,id:<64 lowercase hex>}`. Native secure controls collect the two
inputs, Rust validates their UTF-8 bounds and NFKD equivalence, and the platform
performs the separate protected read needed to open the selected viewing
context. The launch result contains only matching version/id and `opened` or
`cancelled`. No text, length, normalized value, seed, UFVK or native custody
token crosses the Flutter channel.

`cancelPassphraseWallet` accepts the same shape and retires only the matching
pending input owner. `closePassphraseWallet` uses a new correlation ID to close
the currently selected hidden context; that ID is not the original opening
token. Its native exact close token remains owned until worker drain completes.
Both replies contain matching version/id and `closed` or `absent`; an ambiguous
reply blocks custody instead of reporting successful cleanup.
`passphraseWalletStatus` accepts only `{version:1}` and returns exactly
`{version:1,kind:"base"|"passphrase"|"unavailable"}`. Pending, malformed or
unknown native state is unavailable, never an inferred base account. Status
checks do not retrieve protected data.

The opening attempt retains its original 120-second deadline through input and
credential denial/retry. Expiration initiates retirement; it neither renews the
attempt nor proves that worker drain completed. The active hidden context has
no elapsed session timeout. Actual background or lock closes it; its own credential
handoff can preserve temporary inactivity only for the exact native intent.
Warm return checks context without a new entry read. Signing and account
sharing keep their own fresh post-approval protected reads. Both platforms'
synthetic app lanes and unit tests remain separate from actual OS credential,
keyboard/capture and physical-custody acceptance.

### Device observations

Every probe response includes `physicalValidation:false`. `available` describes local primitive observations only; it permits an exact-profile setup attempt but cannot authorize key access or signing. `unsupported` describes a known unmet prototype requirement, while incomplete/failed measurements remain `unverified`. Profiles are independent; neither platform silently selects a weaker profile after failure.

| Platform | Prototype observations and controls | Mandatory remaining evidence |
| --- | --- | --- |
| Android | Disposable auth-required AES keys; separate StrongBox/TEE generation and actual `KeyInfo.securityLevel` plus secure-hardware authentication check; alias cleanup; `FLAG_SECURE`, overlay/touch protection; cloud/device-transfer exclusions; final APK permission inspection | Named model/OS/patch, real operation-bound authentication and key invalidation, custody/restore, screenshot/OEM/backup/transfer behavior, offline install/update continuity |
| iOS | LocalAuthentication policy availability; disposable synthetic Keychain item using `WhenPasscodeSetThisDeviceOnly` plus `.devicePasscode`; cleanup and native-buffer overwrite; simulator always unverified; native snapshot cover; file sharing disabled | Physical protected-item read and prompt behavior, reuse/invalidation/passcode changes, custody/restore, screenshots/backup/migration, signed provisioning/expiration/offline update continuity |

Android API flags follow [KeyInfo](https://developer.android.com/reference/android/security/keystore/KeyInfo) and [authentication parameters](https://developer.android.com/reference/android/security/keystore/KeyGenParameterSpec.Builder#setUserAuthenticationParameters(int,int)); they do not prove that a later vault operation enforces the same policy. Backup exclusions use both pre-Android-12 and [Android 12+ extraction rules](https://developer.android.com/identity/data/autobackup), because `allowBackup` alone does not establish device-transfer exclusion across OEMs.

The iOS candidate uses Apple's [device-only passcode accessibility](https://developer.apple.com/documentation/security/ksecattraccessiblewhenpasscodesetthisdeviceonly) and [device-passcode access control](https://developer.apple.com/documentation/security/secaccesscontrolcreateflags/devicepasscode). The historical G2.1 probe does not read/decrypt a protected seed or prove a passcode prompt. iOS provides no Android-style general INTERNET-permission switch. System/Flutter frameworks contain networking APIs; dependency/binary inspection cannot establish runtime network isolation or the device's radio state.

There is no app telemetry, remote crash service, WebView, deep-link import, transport plugin, wallet sync, RPC, proof generation, finalization or broadcast. Camera and QR composition are not implemented in G2.1. App privacy settings do not establish a physical air gap or an uncompromised OS.

## Verification contract

From the repository root:

```bash
bash scripts/verify-g2.sh host
bash scripts/verify-g2.sh android
bash scripts/verify-g2.sh ios
python3 scripts/test-android-capture.py
SEAL_IOS_TEST_DESTINATION='platform=iOS Simulator,id=<simulator UDID>' bash scripts/verify-g2.sh ios-tests
bash scripts/verify-g1.sh
```

The host lane tests Rust sessions/direct-native ownership/FFI, calls the real host-built C ABI with frozen review and BIP39 vault fixtures, including native restore/confirmation and canonical-record signing, independently verifies its produced response in the online host, checks each mobile dependency graph, and runs Flutter formatting/analyzer/controller/widget checks. Android checks the Android-specific Rust/JNI code, builds the unsigned `.inspection` release/AOT APK, runs native classifier tests and inspects packaged permissions, architectures, backup resources and its unsigned state. The `ios` build lane builds Simulator Debug and unsigned device Release, then inspects identity, file-sharing flags, arm64 architecture and Rust symbol definitions across every bundled Mach-O image. The separate `ios-tests` lane runs Swift classifier/lifecycle and native-vault component tests through `RunnerTests` on an explicitly selected simulator; the `ios` build lane alone does not run them. `all` includes the test lane and requires the same explicit simulator destination. These lanes never install on a physical device. They do not constitute complete app signing E2E.

`python3 scripts/check-clean-source.py` copies only versionable source, including pending nonignored changes, into an empty temporary directory with a separate Cargo target. It tests protocol/core/host, native-vault core and mobile, builds the mobile library and exercises its actual C ABI, then checks mobile and independent signer dependency boundaries. It clears an earlier pass report before running and records source hashes only after success. The shared Rust toolchain/download cache remains an input; this is not an independently reproduced production release.

Flutter widget/controller tests cover typed capability gating, bootstrap storage states, exact-profile recovery handoff and completion, cleanup faults, duplicate launches, disposal, inactive/resumed inventory freshness, account warning/reveal/hide, read-only engine replies, hidden-frame acknowledgement, expired pending publication, complete review rendering, memo bytes, deadlines and late-result races. Deterministic captures use bundled application/icon fonts and include 320px width at 200% text scale, enabled profile selection and locked Home. Account QR rasters are decoded independently as specified in [QR_TRANSPORT.md](QR_TRANSPORT.md#account-qr-display). These captures are not camera, biometric, OS snapshot or native-screen evidence.

The optional Android native recovery component lane is run with `python3 scripts/verify-android-recovery.py --serial emulator-<port> --avd <owned-avd-name>`. It refuses physical devices, verifies the selected emulator/AVD and airplane-mode state, and installs only the isolated `.e2e` application and test package. Its debug-engine build uses test-source-only synthetic custody/authentication and public account/request assets. It exercises actual native recovery controls, atomic no-replace JNI storage, explicit viewing-key export, protected scan adoption/transfer without reset, stale exact JNI cancellation preserving a replacement, one-use native signing, response erasure and cleanup-fault gating. Its fresh scan-transfer acknowledgement is mandatory; the transfer check proves coordinator/JNI ownership without claiming the MainActivity channel or camera QR composition. The host independently verifies its fresh response against the exact original PCZT. Production Release inspection rejects the test components/assets. This is a native component lane; it establishes neither whole Flutter app E2E nor real OS authentication, camera exchange, physical air gap or offline distribution.

Adding `--app-flow` runs a distinct app-recovery/account lane. It clears only the explicitly isolated test package's public fixture vault, drives actual Flutter controls through Android accessibility actions, completes preparation and runtime-profile selection, opens/cancels native creation, restores/confirms the public BIP39 fixture in native controls, and requires fresh inventory plus locked Flutter Home. It then follows the viewing-key warning/acknowledgement, denial, fresh protected reveal and hide back to Home. Only the excluded instrumentation target temporarily permits screenshots of that public fixture's actual Flutter QR surface; production has no account-payload observer. Vision decodes these fresh pixels, and the bounded host receiver must reconstruct the exact original account CBOR. A second fresh protected reveal must succeed after hiding, proving that the first native display no longer blocks custody. Native export/signing and independent original-PCZT verification are separately exercised. Its report distinguishes these app flows from component operations. Synthetic observations/custody/authentication and capture relaxation are confined to the excluded E2E target; Release inspection rejects their markers. The recorded app lane before the process-viewing boundary continued through protected request review, deliberate approval, fresh synthetic authentication, one-use signing and actual Flutter response pixels with exact original-PCZT verification, then scan acknowledgement and Home. This does not establish real Keystore authentication or a physical camera exchange.

The iOS `ios-tests` lane additionally presents actual UIKit recovery controls, restores and confirms the public BIP39 fixture, persists through a test-target-only synthetic Keychain, explicitly exports the account and signs the original request through the direct C ABI. The lane exports both that response and the coordinator-only response from XCTest attachments and independently verifies each against the original PCZT. Public-fixture screenshots document the native surface. Separate tests cover unsafe initial capture, a capture change during initial render, accepted-custody cancellation and cancelled disappearance. Release inspection rejects test custody and capture-override symbols. These component tests do not establish whole-app navigation, actual capture signals, OS authentication or physical custody.

The same iOS lane requires named protected-scan test cases in the current result bundle: custody admission, handle-only local derivation, exact no-reset transfer, background before/after adoption, original deadlines before/after native work and transfer, cleanup faults, malformed result uncertainty, stale cancellation preserving a replacement, process-wide camera identities, transfer-drain cancellation, final-commit deadline/reentrancy, separate revoke/hidden ACK, and actual NativeBridge channel/generic-camera lifecycle/malformed-frame dispatch. The verifier clears prior pass reports before inspecting evidence and rejects an older passing bundle without these cases. DEBUG-only adapters and payload-free race barriers must be absent from the unsigned Release artifact. These checks establish native ownership and channel composition with synthetic custody; they do not establish AVFoundation operation, successful full camera/review navigation, Flutter hidden rendering or whole-app signing.

Logs, artifact hashes, execution records, goals and independent reviews are local ignored evidence. Versioned fixtures, source and checks define the repeatable contract. Passing G2.1 leaves full G2 app composition, real authentication, backup/transfer and verified offline distribution mandatory. G3 retains physical QR exchange, separate Vizor integration and test-chain acceptance.
