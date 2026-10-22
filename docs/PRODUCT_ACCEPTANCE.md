# Offline Signer Product Acceptance

This specification defines observable acceptance requirements for the Android/iOS offline signer. It does not schedule work, start a goal or establish support for real funds. The user-facing product name is Vizor Vault; Haze is the internal codename. Recorded revisions retain their original display labels until the separate design changes are implemented and verified. [SECURITY.md](SECURITY.md) defines the threat assumptions and platform candidates; [COMPANION_INTEGRATION.md](COMPANION_INTEGRATION.md) defines private Vizor storage and testing.

## Current capability and evidence

Dated checkpoints below retain their exact source revisions and observed read
counts. Checkpoints recorded before the process-viewing boundary used protected
review/address reads; those receipts do not establish the current viewing-only
path. Current authentication policy is defined in [SECURITY.md](SECURITY.md#process-viewing-identity-and-fresh-signing).

### Byte-boundary application acceptance and goal boundary, 2026-10-17 UTC

Before the process-viewing boundary, both Android emulator and iOS Simulator
app lanes passed the exact-byte cases below, followed by a fresh unchanged producer request after each rejection.

| Input | Observed application result |
| --- | --- |
| Valid 65,536-byte PCZT | Exact native review; cancel without signing |
| PCZT field of 65,537 bytes | Resource-limit rejection before protected review retrieval |
| Raw 71,680-byte envelope with unknown message kind | Complete reassembly, then semantic rejection; no protected review retrieval |
| Raw 71,681-byte envelope | Resource-limit rejection before protected review retrieval |

The positive PCZT is an explicitly mutated public Testnet Immediate-17 vector.
Bounded unknown global metadata raises its serialized size to exactly 64 KiB;
independent shared-spend validation confirms the original effect, shielded
sighash, inputs, outputs, amounts, fee and 17 required signatures. The request
digest, review hash and byte-resource fields change and have their own exact
review oracle. This is neither an unchanged producer request nor a 64-input
capacity result. The raw envelope vectors are deliberately invalid messages;
70 KiB reassembly does not establish acceptance of a valid transaction at that
size. Recovery uses the unchanged 20,783-byte producer request and exact review.

Each platform exercises seven distinct owners: one accepted boundary review,
three rejected requests, and three successful recovery reviews. Rejections do
not read protected custody; all accepted reviews cancel without signing or
response rendering. The lanes substitute public fixture custody/authentication
and decoded text, and establish no physical camera or OS-authentication result.
The one-byte-over envelope previously returned `InvalidUrBytesCbor`; the
protocol now returns `EnvelopeTooLarge(71681)`, preserving malformed/trailing
CBOR errors. The first Android run used a wrong test-adapter expectation for
semantic errors: the platform normalizes them to `native`. Its crash evidence
is retained; a corrected excluded adapter/verifier and a fresh full run pass.
No product Android code changed for that correction.

Executions used working source based at
`d12b54d` and match committed application code
`f3cb12c8629be4e5a4060a6ba6bde1c3de5470bd`. Generated/unversioned observations are recorded
separately; this does not claim execution at a later HEAD. Protocol tests,
103 host tests with six existing ignored cases, 108 mobile tests per network,
formatting and warnings-denied all-target protocol/host Clippy pass. Android
and iOS byte-verifier suites pass eight and eleven tests. These are separate
from the strict private Companion acceptance command.

The human separated physical acceptance from the software goal. Its closeout
requires these byte cases, the classification fix, one final main-pin static
security/privacy review, and a same-team signed/inspected Mainnet iOS candidate
without installation or launch. Goal closure must not be reported as full MVP
or supported-device acceptance. Native Reduce Motion; native dark mode and
accessible recovery; Companion saved-response reuse; real-producer 64-input
capacity; and all physical acceptance remain incomplete and require separate
work. Development signing does not establish offline launch or distribution.

### Intake-budget application acceptance, 2026-10-17 UTC

Android emulator and iOS Simulator app cases now verify four intake limits,
exact resource-limit guidance, owner retirement and a fresh valid request after
every rejection. They use the unchanged public 20,783-byte Testnet Immediate-17
request for the three UR cases. Only its transport carriers change.

| Case | Accepted before rejection | Rejected input |
| --- | --- | --- |
| Ingest attempts | 512 attempts; two unique fragments | Attempt 513 |
| Cumulative UR text | 523,740 bytes over 258 attempts | Next 2,030 bytes exceed 512 KiB |
| Unique fragments | 256 incomplete upstream fountain parts | Distinct ingested fragment 257 |
| Decoded input | No accepted input | Synthetic 4,097-byte ASCII string |

Each rejected case performs no protected review read, signing or response
rendering. Each following 104-part request reaches the exact native review and
is cancelled without signing. Eight distinct owners per platform separate the
four failures from their recoveries. Android's decoded-length probe calls the
direct-native/JNI guard through an excluded test adapter; it does not establish
normal camera-guard coverage. iOS's production frame coordinator rejects that
probe before native submission. All inputs are injected decoded text, with
public fixture custody and synthetic authentication.

The executions used working source based at
`e5e33a766b88871bda8296fc5cc9f3f8fa34b233`. All 310 observed Android and 303
versioned iOS source inputs match code commit
`cf2d20b28df616da161677b5797d39ffe0a189c1`; three generated/unversioned iOS
observations are retained separately. This does not claim app execution at a
later Git HEAD. A subsequent host-only change moves an unchanged test module
after CLI helpers: its non-test source and test bodies are preserved, and all
eight regenerated fixture files match byte for byte.

The host suite passes 100 tests with six existing ignored cases, separately
from strict private Companion acceptance. Android and iOS verifier suites pass
seven and eleven tests; their source-part verifier suites pass five and twelve.
Affected compilation, formatting and warnings-denied all-target host Clippy
pass. After the test-module move, two response tests and three intake-fixture
tests pass. The first iOS wrapper run incorrectly expected an extra camera
emission after the owner was retired; its failure is preserved. The verifier
now checks the actual native terminal event and rejects stale camera emissions.
The fresh final application run passes without changing product code.

Unsigned Testnet Android Inspection and Mainnet iPhoneOS Release/AOT artifact
inspection and test-adapter exclusion pass. They reuse existing build caches
and establish neither a new clean reproduction nor a signed release identity.
No physical device was installed or changed. Maximum-byte PCZT/envelope app
acceptance, physical camera and OS authentication, hardware custody,
distribution/update, named-chain confirmation and final audit/MVP gates remain
open. The attended physical session remains deferred by the human.

### Typed scan resource-limit follow-up, 2026-10-17 UTC

The shared scan now distinguishes a resource-budget rejection from malformed
input. Native status 13 publishes only the fixed `resource_limit` category;
Flutter directs the user back to Vizor to prepare a new request after exact-owner
cleanup. The decoded camera frame limit uses the same product guidance, with
resource retirement preceding camera cancellation. Empty/non-ASCII frames and
malformed PCZT custom deserialization errors do not acquire that category.
An authorization/signing failure retains the possible-handoff warning.

Host regressions cover exact-owner retirement and recovery, foreign-handle
isolation, zero/inconsistent framing, malformed PCZT versus wrapper allocation
limits, native packet shape, camera callback order, background/expiry precedence
and Flutter error presentation. The Android JVM slice passes 17 tests; the iOS
native slice passes 241. Flutter passes 56 tests and analysis; the full affected
core suite passes 95, and mobile Rust passes 108 on each network. The host suite
passes 97 with six existing ignored tests; this is not the strict private
Companion acceptance command.

Both isolated source-part app cases pass on the final working implementation:
128-part admission reaches the exact review, the 129-part request produces the
specific limit guidance before any protected review read, and a new 104-part
request reaches the same review. Each accepted review is cancelled without
signing or response rendering. Android's final run also includes the scan-return
background/expiry correction; the earlier successful run is preserved separately.
Actual app executions used working source based at
`983a68a2cd38a30988070220fb8703f9fa287f44`. All 306 Android and 300 versioned
iOS observed inputs match code commit
`54ec04b68b55da544f863b8a745f3c08940ca1fb`; the three unversioned iOS observations
are recorded separately. Source equality does not claim execution at a later
Git HEAD.
The dedicated camera-cap path has native component/widget evidence; these app
cases exercise source-part rejection, not an oversized sensor-decoded frame.

The unsigned Testnet Android Inspection APK and unsigned Mainnet iPhoneOS
Release/AOT bundle pass their artifact inspectors and exclude the source-part
test adapters/fixtures. The unstripped platform libraries pass the RNG-backend
check. These builds reuse existing caches, claim no new clean reproduction,
and were not installed on a physical device.

At that checkpoint, physical camera, OS authentication, hardware custody,
maximum-byte and ingest-budget app acceptance, distribution/update and final MVP
gates remained open. The intake-budget results above are a subsequent slice;
the generic-error checkpoint below is a separate historical result.

### Source-part boundary application checks, 2026-10-17 UTC

Android emulator and iOS Simulator app cases accept the unchanged real-producer
Testnet Immediate-17 request encoded into exactly 128 primary source parts,
reject a 129-part encoding on its first frame, then accept a fresh 104-part
encoding of the same request. Both accepted requests reach the exact native
review and cancel without signing. Each scan uses a distinct native owner;
the cases validate every intermediate native progress response and retirement
before the next request. The rejected request performs no protected review
read. Each accepted request performs one, after capture-stop acknowledgement.
There is no signing or response-QR rendering in this lane.

`vault-test-host source-part-boundary-fixtures` generates the carriers from the
frozen 20,783-byte request. The raw upstream UR decoder independently restores
the 129-part carrier to the same canonical payload; the bounded product
receiver rejects its source count and resets before accepting the 128-part
carrier. Only transport fragmentation changes. These tests do not establish
acceptance of a maximum-byte PCZT or envelope, ingest-attempt/unique-fragment
budgets, camera throughput, OS authentication or physical custody. At that
checkpoint the app presented its generic request-verification error
for the rejected carrier; that execution did not establish the distinct product
resource-limit category described in the follow-up above.

Run the separate cases with `scripts/verify-android-source-parts.py` and
`scripts/verify-ios-source-parts.py` on their explicitly owned software resources.
They use public fixture custody and injected decoded frames. Android's actual
execution was based at `58226ec07a1fa77c56ded376b7f6ba8475ed1daa`, and iOS's at
`33a7be6af4084e413dd845e1c6c0818e4b932408`, with working test changes. All 306
Android and 300 versioned iOS observed inputs match the committed implementation
at `6ff0bf14903c70ff1672a0889b47ca2754de62e3`. Three unchanged, unversioned iOS
observations are preserved separately, as in the creation-mode checkpoint
below. This is source equality, not execution of a later Git HEAD.

Five Android and ten iOS host-verifier tests pass. The unsigned Android
Inspection APK and an unsigned Mainnet iPhoneOS Release/AOT bundle pass their
artifact inspectors and exclude these test adapters and fixtures. Those builds
use existing caches; this is not a new clean-build or reproduction claim. No
physical app was installed, and the physical and final MVP gates remain open.

### Successful create-mode application composition, 2026-10-17 UTC

Dedicated Android emulator and iOS Simulator cases now complete the create-mode
recovery UI: four six-word native reveal pages, three native backup questions,
confirmed native storage, locked Home, a real app-process restart, protected
account export, removal of the isolated public fixture, restoration of the same
account, and native ownership verification of a rotated receiving address.
On both platforms, the account QR screenshots taken after creation, restart and
restoration decode through macOS Vision and match an independently generated
pairing-context CBOR oracle. Android also checks actual compositor QR pixels
before capture, so a clipped or stale semantic frame cannot certify the account.

The cases use a test-target-only adapter that replaces only the create-mode
draft source with native restoration of the public 256-bit BIP39 vector. The
native reveal, challenge, backup confirmation, committer and account derivation
remain connected. This deterministic app case does **not** exercise production
`vault_custody_create()` or its CSPRNG. It does not establish system Keychain,
hardware-backed Android custody, OS authentication, physical file protection
or camera acquisition. The iOS test Keychain persists only the public fixture
across its process restart; it is not a production storage implementation.

The successful executions used working source based at
`692c323a54fe539f999ab3fd669472f5922de542`. All 298 Android and 276 versioned
iOS input digests match the subsequently committed implementation at
`0e0c4ebe8310cc113708d3df1e12192de397178b`. The iOS snapshot also records
three unchanged, unversioned observations: the generated Flutter plugin
registrant header/implementation and a Python bytecode cache. Their original
bytes are retained separately; they are not committed source. This is source
equality, not a claim that the later Git HEAD was used during execution. The dedicated
host verifiers pass 13 Android and eight iOS tests. Android's build invocation
uses the existing incremental Gradle caches; it is not a clean-build claim.
The Android unsigned Inspection APK and a fresh unsigned Mainnet iPhoneOS
Release/AOT bundle pass their artifact inspectors and exclude the new test
adapters. No physical app was installed.

Run the separate application cases with
`scripts/verify-android-creation-mode.py` and
`scripts/verify-ios-creation-mode.py` on their explicitly owned software
resources. The earlier basic application cases retain their unchanged selectors
and evidence schemas. This checkpoint supplements their creation-cancellation
and restoration coverage; it does not replace the separate RNG, signing,
private-companion, physical-device or final MVP gates. The release reproduction
below retains its own exact source revision.

### Reproduced unsigned release outputs, 2026-10-17 UTC

At Vault `86cf2ae6e1e6323e1e0b4b7bbd19247c296b4885`, two fresh standalone
source copies produce byte-identical Mainnet Android unsigned Inspection APKs
and identical unsigned iPhoneOS Release/AOT app trees. Independent comparison
checks the original artifacts without rewriting paths, removing UUIDs or
normalizing bytes. The app-tree comparison includes directory/file paths,
types, modes and file contents, with no shared regular-file identities.

All 1,731 tracked files match across copies and before/after execution. The
38,779 selected Flutter/prebuilt, Cargo, Pub and Gradle inputs match across
lanes and remain unchanged through each build. Native/app compiler outputs,
Gradle generated caches, Xcode DerivedData and module caches start empty and
remain separate. Shared pinned Rust, Xcode, Android/iOS SDKs, NDK and Java,
and the declared prebuilt Flutter engine/tools remain inputs; this is a
same-host reproduction, not a toolchain bootstrap from source.

Both executions pass 22 recorded commands, including the unchanged artifact
inspectors and native RNG checks. Rust path mapping preserves Cargo's resolved
flags. Production iOS Release uses Xcode's debug-only stripping while retaining
global symbols and its UUID. Each dSYM matches its executable UUID and resolves
an actual app Swift frame. The two dSYM trees are preserved but are not
byte-identical to each other.
Unstripped Android and iOS native outputs also match across lanes; Android's
AGP-stripped library matches the APK payload and is distinguished from its
unstripped Cargo/JNI input.

| Artifact | Identical A/B SHA-256 |
| --- | --- |
| Android unsigned APK | `d50bf4368b6775a4758492378629f7f9304c00adac70bee570b8dc4afaba6f19` |
| iOS directory-aware app tree | `4e135e467a4feeff6a6af3417612f41924ecce21e1d976cefd5ad206b92b7d76` |
| iOS Runner | `58eaf15d928bee69f601e1c1271a66acbdc3700c674eb2188c80fbb5fc40fce9` |

Both APKs, app bundles, dSYMs, native libraries and generated configurations
have verified exact preserved copies. These unsigned `0.1.0+1` outputs do not
replace the separately signed Mainnet6 candidate. This comparison closes the
recorded build-path mismatch for this source and input scope. It does not
establish official signing/distribution, offline launch, physical update,
custody, OS authentication, camera usability, named-chain acceptance or a
completed audit/MVP. The earlier raw-byte failure below remains historical.

### Independent clean-output release comparison, 2026-10-17 UTC

At Vault `70cc13567d5f1456818dc1d5e9bf10e655c98446`, two independently
initialized source/build directories on one host each pass Mainnet Android
unsigned Inspection and unsigned iPhoneOS Release/AOT compilation, both artifact
inspectors and the unstripped native RNG checks. All 1,729 tracked files match
before and after each execution. Each directory starts without native/app
outputs and has separate Flutter SDK, Cargo, Pub and Gradle mutable caches,
Rust targets, Xcode DerivedData and Swift/Clang module-cache paths.

Independent review compares 40,508 selected source/tool/dependency input entries:
project source, Flutter sources and prebuilt tools/engine, locked Cargo source
and archives, locked Pub sources and Gradle artifacts. Their content, types and
modes match, with no shared regular-file identities or hard links. Rust 1.95.0,
Xcode 27.0, Android/iOS SDKs, NDK and OpenJDK 17.0.15 are shared pinned toolchain
inputs. Flutter 3.47.2 and its prebuilt engine and Maven dependencies are declared
inputs; this does not bootstrap the entire toolchain from source.

Byte-for-byte reproducibility is not achieved. The Android APKs have the same
361-entry set; only the packaged `libvault_mobile.so` content differs. Both ELF
libraries contain 106 build-directory-specific Cargo paths; their relocation,
read-only data and code sections differ. The iOS bundles have the same 60 files;
only `Runner` differs, in its UUID, Rust/Cargo C strings and debug-map symbol
strings containing source and DerivedData paths. Completed binaries are preserved unchanged.
Compile-time path canonicalization and fresh comparison remain required.

| Artifact | Build A SHA-256 | Build B SHA-256 |
| --- | --- | --- |
| Android unsigned APK | `c3e61e78ea4d017eff25ee377fd42f9dcaf79cfd2212a9da9f61bb2e04241ba6` | `a8c3e10b92677d1c516a1c659b17b34abc092c14eefa4443ce2b57bf2bcf19fb` |
| iOS directory-aware app tree | `311f2fc2c985fff7598c3e11aa1f42f34734c99172046ce8605813e695961443` | `e1eb6d251dc22aba25876a37a4347d16ec9b306a04ab1ff11e8294d024f40f13` |

The empty-cache attempt exposed a missing locked dependency archive before Rust
compilation. A target-specific locked fetch restored it without changing source
or `Cargo.lock`; 298 present archives independently match their lock checksums.
Partial generated outputs were discarded before the successful clean attempts;
failed logs and records remain preserved. Each final APK, bundle, native library
and generated configuration has an exact frozen copy verified against its
original. These unsigned builds do not replace the signed Mainnet6 candidate
or establish installation, physical custody, OS authentication, offline launch,
official distribution or MVP acceptance.

### iOS signing-fault application checkpoint, 2026-10-17 UTC

The excluded Testnet application lane independently accepts nine fault cases
across two source-pinned executions on an owned iOS 27.0 Simulator. Eight
immutable case records come from Vault
`8d3d14e87400e5f41422b27395d5c94571efc76e`; the consumed-lease replay case
comes from `1ab6e6e0522c5b00ff0a9d5f222be7ed18f6786b`. Only four excluded
test/tool files differ, and their production source objects are identical.
This is combined case acceptance, not one successful nine-case execution.

The eight historical cases cover real system camera-permission denial,
review and signing authentication denial, background retirement during held
native signing completion, actual expiry, missing and corrupt synthetic
custody at signing, and response-render rejection. The expiry holds the real
120-second budget and releases after 120,255 ms. Its actual coordinator
callback accepts an already-failed native result, followed by the typed
expired screen; it never enters the successful-result phase. The corrected
consumer validates those original bytes without rewriting or replaying them.
The original wrapper remains failed, and its incomplete replay record remains
rejected even though both original XCTest selectors passed.

The separate replay execution passes exactly one focused XCTest selector and
one strict case. Repeating the exact consumed native lease returns status 6
and no response bytes, with two finish calls and only one successful result.
The UI observes the actual signed-response QR image before Done and Home;
native snapshots independently show the responded owner retaining its response
and frames, then their removal after Done. A replacement scan succeeds and
retires. Across the accepted cases, final native snapshots contain no request
or camera owner, retained response or frames, busy custody or cleanup fault.
Exact source, frozen input, fresh build-product identities, xctestrun
product-path bindings and selector results bind each execution. Separate Root
comparisons verify restoration of the prior absent app/data and exact
camera-permission row and schema.

Custody and key-access authentication are synthetic, and decoded camera input
is injected. The real camera-permission API is exercised; key invalidation,
OS key-access enforcement, physical camera exchange and the complete paired-app
fault matrix remain unverified. Physical and distribution acceptance remain
open.

### Android signing-fault application checkpoint, 2026-10-17 UTC

At Vault `6e35c453c703600a4938752c41d44d46377a806a`, the excluded Testnet
application lane passes nine cases on an owned API-36 arm64 emulator: real
system camera-permission denial, review and signing authentication denial,
background retirement during held native signing completion, actual expiry,
missing and corrupt synthetic custody at signing, response-render rejection,
and reuse of the consumed native signing lease. Independent review matches
both raw instrumentation results to every case, the exact source, fresh build,
installed APK bytes and fixed public fixture package.

The background case observes the actual Activity stop before returning. The
held native worker keeps its owner retiring and custody busy until release;
its late result is discarded. A saved retired authentication callback cannot
change the replacement review. The expiry case retains the real 120-second
budget and releases after 120,253 ms. Missing and corrupt protected data reach
their typed storage-blocked screens. Native response conversion rejects the
altered result; a second finish with the same consumed lease returns status 6
and no response bytes while the first response can still display and close.
Every case ends without request/camera owners, retained response or frames,
busy custody or a cleanup fault.

Earlier failed executions remain failed records: the final corrections observe
a complete background transition and expect the actual typed storage screens.
The run restores the prior APKs, complete app-data manifest and camera grant
and permission flags; a separate Root comparison verifies that restoration.
Key custody and key-access authentication are synthetic, and decoded QR input
is injected. This does not establish real key invalidation, hardware custody,
OS key-access enforcement, physical camera exchange or a complete paired-app
fault matrix. Physical and distribution acceptance remain open.

### iOS request-intake application checkpoint, 2026-10-17 UTC

At the pre-viewing-boundary Vault revision `fd1df875203da7d1b59bd36cabca2b4de5079c00`, the excluded Testnet
application lane passes four focused cases on an owned iOS 27.0 Simulator:
wrong account, wrong network, malformed input, and cancellation from a valid
visible review. Wrong account and valid review each perform one synthetic
protected read and one ordered authentication prompt; network and malformed
input perform none. No case signs or renders a response.

Each case records the exact native camera-frame completion, rejects the retired
native admission, and accepts the indexed valid first frame on a distinct
replacement before cancelling it. The record distinguishes native completion
from downstream UI emission: a rejected request can retire the view before its
coordinator emits the terminal camera reply. Default app lanes retain their
existing observation boundary. The visible review uses the public Cancel
request control. Exact source, fixture and installed-bundle maps match the run;
four focused XCTest results succeed with no skip or expected failure.

Earlier failed runs remain preserved. The first rejected a valid empty Flutter
Debug runtime file during bundle hashing, before cases; the next completed two
UI tests but missed a terminal native reply by observing only the retired view's
UI emission. Both corrections affect excluded test tooling only. Custody and
key-access authentication are synthetic, sensor input is injected, and the lane
does not measure final native owner counts, late protected-read completion,
consumed signing-lease replay or a complete fault matrix. No physical custody,
OS authentication, camera acquisition, air gap or distribution claim follows.

### Android request-intake application checkpoint, 2026-10-17 UTC

At the pre-viewing-boundary Vault revision `50d68273ed923320604ca03f2ffc98121f3dfe66`, the excluded Testnet
application lane passes four cases on a separate owned API-36 arm64 emulator:
wrong-account request, wrong-network request, malformed input, and cancellation
from the valid request's visible review. The wrong-account case requires one
protected review read to check local ownership; wrong-network and malformed
input require none. The valid review is derived after one protected review read.
All four end with zero signing reads, finish calls, response rendering, retained
response/frames or active request/camera owners.

After every case, a fresh scan remains active while the retired scan's original
native camera admission and frame are submitted again. The stale callback is
rejected, the replacement owner is preserved, and cancelling that scan drains
both owners. This observes native camera-frame isolation; it does not establish
stale protected-read completion or consumed signing-lease replay. The packaged
fixture manifest and all four carriers match fresh independent host generation.
Source hashes and installed APK bytes are bound to this execution.

The first attempt failed before the cases because the test expected the signing
Home heading immediately after restoration instead of the connection introduction.
That failed output is preserved; the correction changes only that test wait.
Custody and key-access authentication are synthetic, decoded camera input is
injected and permission is pre-granted. This checkpoint does not complete the
full transaction-fault matrix or establish physical camera, hardware custody,
OS authentication, air gap or distribution acceptance.

### iOS basic application checkpoint, 2026-10-17 UTC

At Vault `08fbd7bf91bada6ad8a761a9ca3936c0bab452fd`, a fresh synthetic Testnet
E2E build passes the complete basic Flutter/native flow on a separate owned
iOS 27.0 Simulator. The build explicitly selects the fixture network. Camera
permission begins unset; the actual Korean system prompt is allowed before the
first address scan. The app reaches the native address-authentication step without
restarting the scan. The iOS permission owner now waits for both the OS result
and the prompt's inactive-to-active return before releasing its keyless owner.
The matching native permission patch, later committed as `280e86f` and unchanged
in this app source, passed all 16 native-owner tests; five cover the new
first-use ordering and background cases.

The app verifies account QR pixels, four address operations including denied
authentication, four six-word native phrase pages and concealment on hide and
background, corrupt-custody guidance, cancelled/confirmed retirement, fresh empty
inventory and restoration. Native evidence contains 11 protected reads and 22
ordered authentication events. Basic Flutter performs no transaction signing.
Earlier failed runs and their diagnostics remain preserved. Test custody and
key-access authentication are synthetic; QR input is injected. The real camera
permission API is exercised, but sensor decoding, physical custody/authentication,
offline launch and phone-to-phone usability remain unverified. Build caches were
reused; this is not an independent clean or reproducible build.

### Android basic application checkpoint, 2026-10-17 UTC

At Vault `3ec82ff6d63d3005cf7496d23a0a79a516a36ef5`, a fresh synthetic Testnet E2E build
passes on a separate owned API-36 arm64 emulator in airplane mode. The app flow
covers creation cancellation, confirmed restoration and fresh inventory,
explicit account export with decoded displayed pairing QR pixels, address
verification, authentication denial, four native phrase pages and concealment,
background/Back cleanup, corrupt-custody guidance, cancelled/confirmed removal,
fresh-empty observation and restoration. The native component sublane separately
verifies publication, ownership, one-use signing and original-PCZT signatures;
the basic Flutter flow performs no transaction signing.

Earlier attempts remain failed: one stopped during test-directory cleanup and
two reached stale Settings/removal navigation expectations. Their outputs are
preserved. Repairs change test harnesses only. This current Android result does
not replace the separately recorded iOS run or remaining transaction-fault app matrix.
Custody/authentication are synthetic; camera input is injected and permission is
pre-granted. Physical hardware/authentication, camera acquisition and device air
gap remain unverified.

### Canonical native integration checkpoint, 2026-10-17 UTC

Pairing/verifier source `7e0b97eb7c48304f8f54fb637f7c7c1ba516058c` passes
the full strict native lane at PRIVATE Companion
`1081cbd2ee9d3c5ee142e9b5ee5b580d9f1ba754` / tree
`04a987905a911522622d9beb8bc6ea13ecf6140e` and canonical SDK
`e6a8719d7ff8e59254a49f4e22875c469659cbe7`. The private canonical branch and
schema-3 manifest now name that exact Companion source.

The run executes 859 normal tests, seven explicit resource tests and two
compile-failure docs, with zero failed or ignored tests. All 31 checks pass,
including exact test catalogs, verified public parameters, original-PCZT
response/proof checks, generated vectors, dependency/source boundaries, complete
independent Git objects, destination guards and before/after preservation.
Independent receipt review passes. The native inventory retains its immutable
`31dbf2e2` provenance because this Companion change touches only three Dart test
files; the new native execution is attributed to `1081cbd2`.

This is a cache-reused native software run, not a clean-cache rebuild or a new
app execution. Current platform app/fault coverage, strict formatting/Clippy,
final audit, physical custody/camera/authentication, offline launch,
distribution/update and named-chain acceptance remain separate open gates.

### iOS signer / Android Vizor core software checkpoint, 2026-10-17 UTC

Six Mainnet synthetic app flows have independent acceptance at Vault
`1241acec80748161bffc4c022b41de0112d80bcb` / tree
`32c6caf5c3e67a557d93dd269293e94a16354a61`, PRIVATE Companion candidate
`1081cbd2ee9d3c5ee142e9b5ee5b580d9f1ba754` / tree
`04a987905a911522622d9beb8bc6ea13ecf6140e`, and canonical SDK
`e6a8719d7ff8e59254a49f4e22875c469659cbe7`:

| Case | Verified shape | Execution boundary |
| --- | --- | --- |
| Ordinary | Recipient payment and verified internal change | Completed app results recovered and independently accepted; original harness failure retained |
| Self | Owned external payment and the complete required set, including an owned zero-value action | Terminal app E2E pass |
| Max | Actual Max button and native ZIP-317 selection, with no change | Terminal app E2E pass |
| Four changes | Four verified owned internal Ironwood outputs and each full address | Terminal app E2E pass |
| Immediate, three inputs | Three required Orchard signatures and an owned Ironwood output | Terminal app E2E pass |
| Immediate, seventeen inputs | Seventeen required Orchard signatures and an owned Ironwood output | Terminal app E2E pass |

Every case connects through displayed account QR pixels, preserves the imported
account across a cold restart, uses the existing native producer and verifies
all required signatures against its retained original PCZT. Displayed request
and response QR pixels match the canonical SDK. Fresh proof/extraction, durable
checkpoint, exactly one loopback submission, native history, result ACK, empty
outbox and both Homes complete. Ordinary's app driver had already exited
successfully when the host checked liveness before reading its published
completion files. Those immutable results were separately recovered and
validated without restarting the app or resubmitting. That original harness
report remains failed; the other five app runs have normal terminal passes.

The seventeen-input request contains 104 primary QR parts. Host screenshots
collect every exact part across repeated cycles, retaining actual observation
order and timestamps before canonical sorting and independent SDK verification.
This host collection takes about 61.7 seconds; it is neither a chronological
single-cycle capture nor a physical phone-camera timing measurement. Earlier
host-sampler and receipt-preflight failures remain failed and preserve their
isolated data. They do not grant acceptance to an incomplete request.

Companion candidate `1081cbd2` changes exactly three test files for Android
screenshot-surface restoration. Its other 3,955 tracked leaf records are
identical to `31dbf2e2`. The native fixture and complete catalog execution stay
at `31dbf2e2`; they are not relabelled as native execution at the candidate.
At this app checkpoint the candidate was published on its private test branch
and the manifest pinned `31dbf2e2`. The later canonical native checkpoint above
records its promotion and fresh native execution without changing these app
execution revisions.

Custody and key-access authentication are synthetic, camera input is injected,
and RPC is loopback. Physical camera acquisition/timing, OS authentication,
physical custody, offline iOS launch, update continuity, named-chain confirmation
and full MVP acceptance remain open. The separate strict formatting/Clippy
failures are unchanged. No physical device or real funds are used here.

### Mainnet release-mode artifact checkpoint, 2026-10-16 UTC

Explicit Mainnet build commands and artifact inspections pass at Vault
`2b66493a9513d60b2c6c97d8db49172129aa80d3` / tree
`d5bb759b1e7dff514c8a0e9ec278a59387623695`. The unsigned Android arm64
`inspection` APK passes all 17 static checks, including permission, backup and
test-code exclusions. The unsigned iPhoneOS Release/AOT bundle passes its
linkage, configuration and test-code/fixture exclusions. Both unstripped native
libraries pass the platform RNG backend check. Exact build logs, inspection
receipts and stable artifact copies have an independent integrity review.

The APK SHA-256 is
`920a21c73149f37f8555edbd369f115d0c60c0162fd374e07a9fec6fe7dcd6e9`;
the iOS bundle tree SHA-256 is
`f687627e914ca02451b62ff26ef10518e677a1750b8f080e619e96c2c1964f80`.
Both are byte-identical to the preserved `df7d688` artifacts. These commands
reuse existing build caches; this is not an independent clean rebuild or
reproducibility result. The observed source snapshot is not embedded
compile-source attestation. RNG imports do not establish physical key custody.

Neither artifact is an officially signed distribution or a same-team signed
iPhone candidate. No device installation or real-wallet operation occurs in
this checkpoint. Existing-install identity, effective Keychain access-group
continuity, provisioning/offline-launch conditions and attended physical
acceptance remain open. Earlier app executions retain their exact revisions.

### Android core paired software checkpoint, 2026-10-16 UTC

Six Mainnet Android-signer/iOS-Vizor cases pass with PRIVATE Companion
`31dbf2e2c1c76da6b0a57abc570ff129de8d9d17` and canonical SDK
`e6a8719d7ff8e59254a49f4e22875c469659cbe7`:

| Case | Verified shape | Vault execution source |
| --- | --- | --- |
| Ordinary | Two funded Ironwood inputs, recipient payment and internal change | `ab188c6997dcfb96dfb74fd9d6b4192b556f64e1` |
| Self | Owned external payment, complete required set including a zero-value input, only fees leaving the account | `ab188c6` |
| Max | Actual native Max selection over three spendable notes, ZIP-317 fee and no change | `ab188c6` |
| Four changes | One Ironwood input, recipient payment and four verified internal outputs | `2186733df4a40b08af0e3b1e10e7d9fd65537755` |
| Immediate, three inputs | Three required Orchard signatures and one owned Ironwood output | `2186733` |
| Immediate, seventeen inputs | Seventeen required Orchard signatures and one owned Ironwood output | `2186733` |

Each case connects through displayed account QR pixels, preserves the connected
account across a cold restart, and uses the existing native producer's retained
original PCZT. Displayed request and response QR pixels are independently
decoded. Every required signature is verified against that original transaction;
fresh proof/extraction, durable checkpoint, exactly one loopback submission,
native history, result acknowledgement, empty outbox and both Homes complete.
Independent receipt reviews pass for all six cases.

The four-change case verifies each full address separately, including repeated
addresses: collapsed, one visible expansion fully inside the review ScrollView,
then collapsed again. Immediate shows the verified migration amount, fee and
account ownership without a completion-time claim. The iOS Vizor updates retain
the original data-container identity and eight earlier public synthetic files.
An initial four-change test stopped before signing because its fourth button
was below the viewport; that failed run remains failed. The successful retry
uses a corrected test locator and a fresh namespace without resetting data.

These Vault changes affect only three excluded Android test files. The actual
application APK is byte-identical before and after the locator correction;
only the instrumentation APK changes. Earlier results retain their execution
sources. JVM tests pass 305 cases; the core host adapters pass 24 cases and the
bounded failed-run resource observation passes six additional host cases.

Custody and key-access authentication are synthetic, camera input is injected,
and RPC is loopback. These selected shapes do not establish physical camera
timing, OS authentication, the full resource envelope, the other paired-platform
combinations, signed distribution, physical update/recovery or full MVP acceptance.

### Complete native catalog checkpoint, 2026-10-16 UTC

This checkpoint is historical evidence from before the current Vault contract
removed Sapling spends and outputs. Its Sapling-positive catalog cases and
parameter-file checks are not current product acceptance and are not claims
about the present request surface.

The complete strict native lane passes with verifier/pairing source
`081b45063405ce744d8b4b305195b7d5aded5490`, PRIVATE Companion
`31dbf2e2c1c76da6b0a57abc570ff129de8d9d17` / tree
`54221ff1a59b93d8d61a71d9cf431f4569560957`, and canonical SDK
`e6a8719d7ff8e59254a49f4e22875c469659cbe7`. All 32 commands complete:
859 normal executions, seven explicit resource-backed executions and two
compile-failure documentation tests pass with no ignored tests. The catalog
and its three manually coordinated app-fixture exclusions are unchanged.
Both canonical Sapling parameter files, the frozen native-producer originals
and the independently accepted response input are verified. Source, tool,
dependency, snapshot, private destination and guard bindings remain intact
before and after execution.

The fixture-only internal Sapling case covers Mainnet and Testnet through
proof, checkpoint, one loopback submission, mined sent/received accounting,
process reopen and result acknowledgement. It preserves the public route's
refusal and cleanup assertions; it does not enable owned-internal Sapling
recipients in the product.

Independent source comparison finds the app/runtime inputs unchanged from the
actual paired app sources `df7d688` / `87a73ead` below. This is source equivalence,
not another app execution or binary reproducibility result. Strict Companion
formatting still fails in 35 files, and all-target Clippy fails with 51 library
and 87 library-test diagnostics; those separate quality gates remain open.
The native pass does not close paired-platform, physical, signed-distribution
or complete MVP acceptance.

### Standalone Sapling paired software checkpoint, 2026-10-16 UTC

This section is historical evidence for a route removed from the current Vault
contract. Current builds reject every Sapling spend or output before review;
the kind-10 and kind-11 forms below are not current protocol surfaces.

Ordinary standalone Sapling recipients are admitted through the normal Vizor
Mainnet and Testnet address flow. Native preparation still requires the paired
capability, matching account view context, verified canonical public parameters
and a supported transaction shape. Sapling spends, owned-internal Sapling
recipients through that public route, transparent/TEX sends and fallback to a
different Unified Address receiver are not admitted by this change.

Two fresh paired app runs pass at Vault
`df7d688b7c6914e8545289137f9ef17df977bf42` and PRIVATE Companion
`87a73ead47a9f9cb7d6b251994eebf18e7ec9317`, with canonical SDK
`e6a8719d7ff8e59254a49f4e22875c469659cbe7`: Android signer/iOS Vizor and two
iOS apps. Each connects through account QR pixels, retains the connected account
across a cold restart and starts from the mobile composer. Newly displayed
kind-9 account, kind-10 request and kind-11 response QR pixels are independently
decoded. The complete dynamic required signature set is verified against each
run's retained original PCZT. Fresh proof/extraction, durable checkpoint, exactly
one loopback submission, native history, result acknowledgement, an empty outbox
and both Homes complete. Independent receipt reviews match all 77 and 70 sealed
inputs respectively. The iOS Vizor update retains the same data-container
identity and eight public synthetic files across its managed path change.

At Vault `df7d688`, fresh explicit Mainnet Android inspection and unsigned iOS
Release/AOT artifacts pass inspection and platform RNG checks. Preserved
artifacts remain attributed to that exact source. At the metadata-only follow-up
`5d2775f38b6ac26035560174bf7455a92f7f592e`, default-parallel and serial
`vault-mobile` tests each pass 105 cases, and all-target Clippy passes without
warnings. This recheck does not claim a fresh execution of the complete mobile
host script. The later test-only Companion fixture repair and complete native
catalog result are recorded separately above; no app execution is relabelled
as a pass at an unexecuted source revision.

Both paired runs use public synthetic custody, test key-access authentication,
injected decoded camera input and loopback RPC. They do not establish physical
camera timing, real OS key-access enforcement, named-chain confirmation, signed
distribution or physical update/custody/recovery acceptance. The selected lanes
do not complete either platform's acceptance matrix or the full MVP. Earlier
native, core-shape and app results retain their exact revisions below.

### Paired multiple-change checkpoint, 2026-10-16 UTC

Two paired iOS app cases pass at Vault
`99a3653f83d45c06fb756bb713ea12b88a90b35a` and PRIVATE Companion
`3927e13f6ada9a63611409db394cb2ff3c0cc288`, with canonical SDK
`e6a8719d7ff8e59254a49f4e22875c469659cbe7`: an ordinary payment with four
owned internal Ironwood outputs, followed by an ordinary-payment regression.
Both use the existing native producer after account QR connection and a cold
restart of the same connected account. Actual request and response QR pixels
are independently decoded, and the complete required signature set is checked
against each run's retained original PCZT. Fresh proving, durable checkpoint,
exactly one loopback submission, native history, result acknowledgement and
Home complete in both cases.

The four change outputs legitimately share one address. Each review row's
amount, pool and ownership text is checked against its own heading. Its full
address is then expanded, checked entirely inside the review viewport, captured
in a separate screenshot and collapsed before checking the next row. This
prevents a previously expanded identical address from satisfying another row's
check. Independent review confirms the transaction, source and retained-evidence
chains and all four expanded-address screenshots.

These are synthetic Mainnet-rule simulator results. Custody, key-access
authentication, decoded camera input and RPC use test substitutions; physical
custody, OS authentication, optical scanning, named-chain confirmation and
signed distribution/update continuity remain unverified. The canonical SDK and
native test catalog are unchanged. Earlier complete native and release-artifact
results retain their own source revisions; this checkpoint does not claim a
fresh complete native lane or a release rebuild at these new revisions.

### Same-candidate paired core checkpoint, 2026-10-16

Five two-iOS software cases pass at Vault
`3c50a6557c3868c4e53468d7d28b4e170aa96b38` and PRIVATE Companion
`c247bb5a5daa3046dfdbf929fab5af1def7687b3`, with canonical SDK
`e6a8719d7ff8e59254a49f4e22875c469659cbe7`: ordinary payment, self payment,
native ZIP-317 Max, and Immediate migration with 3 and 17 Orchard inputs.
Each case connects through actual account QR pixels, retains the connected
account across a cold restart, uses the existing native producer, reviews and
signs on the Vault, and independently decodes the displayed request and response
QR pixels. The complete required signature set is verified against that run's
retained original PCZT. Fresh proving, durable checkpoint, exactly one loopback
submission, native history, result acknowledgement and Home complete for every
case. Exact source pins and input hashes are preserved; each synthetic namespace
is retained before the simulator container is reused.

These results use synthetic custody, synthetic key-access authentication,
injected decoded camera input and loopback RPC. They do not establish physical
camera acquisition, OS key-access enforcement, named-chain confirmation,
same-team signed installation, or distribution and update continuity. This
five-case cohort does not cover every core transaction shape or either
platform's complete acceptance matrix.

At the same Vault revision, the explicit Mainnet Android inspection APK and
unsigned iOS Release/AOT bundle pass their artifact checks. The retained APK and
iOS archive are bound to the inspection reports and source revision. Neither is
a signed physical-device distribution handoff. A separate isolated source audit
at `039b3960309f02c171e8e870696d2372b3680712` has partial coverage; final
assembled security/privacy closure remains open. Earlier checkpoints below
retain their own revisions and narrower evidence scopes.

### Exact shared-spend integration checkpoint, 2026-10-16

The complete source-pinned native lane passes at PRIVATE Companion
`6ca70af945ad3cf3d2b3e181109bea7a73d53528` and canonical SDK
`e6a8719d7ff8e59254a49f4e22875c469659cbe7`: **854 normal executions, six
explicit resource-backed executions and two compile-failure docs**. Source,
tracked bytes, validation graph, toolchain, canonical vectors and cache identity
are preserved. Real proof/finalization cases use the pinned full public Sapling
parameter files. The frozen-response case verifies original PCZTs against the
independently captured synthetic Android responses. This is bounded native
integration acceptance, with cache reuse recorded; it is not a clean release
rebuild, current paired-platform app test, physical custody/camera acceptance or
named-chain confirmation.

The native response receipt now precedes detached signature verification and
proving. Exchange expiry, proof ownership, fixed post-proof checkpoint lifetime,
route teardown, durable recovery and final ACK remain separate invariants.
A separate current **two-iOS ordinary app run passes** at Vault
`68f187fbb1df0df22fe3e4c782bf92d8c741199c` and Companion
`6ca70af945ad3cf3d2b3e181109bea7a73d53528`, using Mainnet rules. Actual account
QR pixels are consumed for connection; the same installation and connected
account are retained across a cold process restart, with synthetic funding
added while the process is stopped. The mobile composer's displayed request
cycle and the Vault's displayed response cycle are
independently decoded. The test exercises the verified review and slide-to-sign.
Its harness acknowledges the Vault display from Vizor's native complete-reception
receipt, allowing the Vault to return Home. This is a test acknowledgement, not
an authenticated receipt protocol between phones. The receipt precedes checkpoint
invocation; detached original-PCZT signature verification and proving run without
a host release barrier. The Companion then
checkpoints, submits once to loopback, observes its native transaction history,
acknowledges the durable result and returns Home with no outbox record.

This app result uses synthetic custody and key-access authentication, injected
decoded request input, a synthetic funded database and loopback RPC. It covers
ordinary signing only. It does not establish physical camera acquisition,
protected-store enforcement, other core transaction shapes in this paired app
lane, named-chain submission/confirmation or release/distribution acceptance.
The earlier failed run at Vault `9b420b9` stopped before signing because its UI
test skipped an offscreen review heading; the accepted run uses a bounded
review-body scroll and retains all address, amount, fee, change and signer checks.
At the accepted Vault revision, the complete mobile host consumer lane also
passes, including default-parallel native tests, all-target Clippy, direct ABI
and boundary checks, response verification, Flutter analysis and 876 Flutter
tests. Native, host and app results retain their separate evidence boundaries.

At Companion `55b017e6e6c4fa79bab724cff1edde4111286eeb`, independent host app
execution passes ten cases on both networks. Six ordinary/self/Max cases use the
actual mobile amount and review widgets. Max is tapped on the amount page; its
single native proposal, amount, fee and flow survive review and signing claim
without another selection. Eight positive signing cases include Immediate and
complete original-PCZT verification, fresh proof/extraction, one loopback
submission, synthetic mining, production history/receipt/debit checks, ACK and
Home. Two public Sapling-quote refusal cases remain negative evidence. The
recipient/initial exact amount, Home/bootstrap/account state, synthetic funding
and software signer are test substitutions. Immediate planning UI, actual Vault
custody, platform shell, optical capture and the current two-app route remain
unverified by this host lane. This later commit changes tests/specs only; it does
not replace the exact native source pin or open a new production profile.

### Shared-spend software checkpoint, 2026-10-16

At `cf0616441a1215dbcbe42cc685617a1a5efbcae2`, the iOS Simulator app passes
Mainnet/Testnet Immediate migration with 3 and 17 required Orchard signatures.
The actual review shows the exact owned Ironwood amount, fee, full destination,
ownership and fee-only external debit. It shows no completion estimate or
broadcast/confirmation guidance. Every current account and response QR
screenshot is independently decoded; each response verifies against its retained
original PCZT before the online host generates fresh proofs and extracts the
final transaction. Custody/authentication and decoded camera input are synthetic.
The offline app does not prove, finalize, broadcast or observe the chain.

The Android checkpoint at `aa933141c1a9dbbed22c307d3de797c35fe98eab` passes
the same Mainnet 3/17 app signing and original-response proof/extraction checks.
It verifies native response matrices rather than screenshot acquisition. Its
interrupted-creation recovery passes 271 JVM tests, 13 Rust storage tests on each
network, and an actual emulator filesystem/JNI probe covering 20 recorded states.
The probe uses a fresh private directory, public fixture keys and controlled
in-process interruption/sync faults. It verifies marker-last convergence,
preservation of unsafe or mismatched custody, removal refusal and exact cleanup;
it does not establish real process-death, power-loss or Keystore durability.
The unsigned Android inspection artifact excludes test custody/fixtures and
network/Bluetooth/NFC permissions. It is not a signed distribution handoff.

The later iOS update-guidance correction distinguishes a process-latched
uncertain commit from a retryable incomplete update, retains the existing
restart-required block through inventory refresh and foreground transitions,
and removes unavailable recovery-word advice. Relevant Flutter tests pass, and
the updated native disclosure assertion executes on the owned Simulator.
These checks do not establish a real interrupted protected-store transition.

Source pairing now uses manifest schema 3: exact Companion commit/tree,
canonical PoC commit/tree and generated validation-snapshot provenance. The
994-file snapshot and production validation graph at the pinned revisions pass
independent source checks. The refreshed exact native lane passes at Companion
`6ca70af945ad` and canonical SDK `e6a8719d`: 854 normal executions, six explicit resource-backed executions
and two one-use compile-failure docs. That two-iOS ordinary app run has separate
acceptance; the later same-candidate cohort above adds self, Max and Immediate.
Physical camera/key-access authentication, custody/update/recovery/distribution,
named-chain confirmation and final assembled security/privacy closure remain
required. Earlier checkpoints retain their own narrower revisions and scopes.

### Core scope and physical checkpoint, 2026-10-15

[CORE_TRANSACTION_CONTRACT.md](CORE_TRANSACTION_CONTRACT.md) defines the
revised core requirements: existing-producer ordinary payments, native ZIP-317
MaxSpendable, self payments, multiple inputs and zero/multiple change,
and Immediate Orchard-to-Ironwood migration. Private scheduled migration and
its Orchard denomination split are deferred pending phone-to-phone QR
measurements; no standalone split entry is required for this MVP. Dependent
whole-operation work remains test-only, with no production kinds 12/13.
Earlier one-input Ironwood fixture results do not establish this scope; later
software results retain their recorded revision and evidence boundaries.

The human confirmed an actual reduced-amount mainnet transaction was signed
on iPhone 12 mini Release 4 (`56aed4d`) and broadcast from Samsung SM-A536N
Companion Release 103 (`1fdd63c8`). Full-amount preparation still failed before
signing. Self-send was separately rejected by that revision's validator. No mining
or chain-confirmation result was reported. Release 104 (`ef215009`) installs
the terminal Done-to-Home correction; its physical retest is outstanding.
Pairing and foreground returns without repeated authentication were separately
confirmed. Custody/privacy, Android signer, recovery, distribution and update
acceptance remain open.

The unified implementation must also fix explicit network custody binding and
verify a deliberate authenticated transition for the already installed legacy
record without losing its seed. Do not install that transition until native,
app and interrupted-commit checks pass. Existing source and platform results
below retain their recorded revisions and narrower evidence boundaries.

| Capability | Current state | Evidence boundary |
| --- | --- | --- |
| Independent PCZT validation, review, signatures and host verification | Synthetic Rust reference implemented | Frozen vectors and host tests; no mobile authorization |
| Bounded QR input and immutable mobile review | Android/iOS software implemented | Native/session/widget tests, raster-to-ABI checks, builds; no physical camera acceptance |
| Native capability inspection | Disposable probes implemented | Candidate primitives, not a vault or supported-device claim |
| Shared direct-native one-use signing | Implemented for the ordinary reference profile | Host C ABI, native platform coordinators and app approval/signing; lifecycle/race tests and independent original-PCZT verification with synthetic custody |
| Shared Flutter product foundation | Vizor Vault Home, Settings/Security, preparation/protection, recovery and account/address tasks connected | Deterministic presentation cases across both themes and narrow/large text; actual Android/iOS basic flows and iOS dark/large-text navigation after synthetic protected restoration. Native words and credentials remain outside Flutter; physical acceptance is separate |
| Vault and native recovery | Native create/restore/confirmation, protected phrase viewing and typed fault guidance connected to Flutter | Protected-store/coordinator, exact cleanup and native presentation tests; typed fault/late-reply and public-guidance controller/widget tests. Isolated app fault lanes use public fixtures and synthetic custody. Full invalidation and physical custody/recovery remain outstanding |
| Deliberate wallet removal | Both native storage/admission/final-intent flows and shared Flutter receipt/fresh-empty flow implemented | Held-file, marker-last and provider-absence tests; exact iOS coordinator/presentation roots, queued dispatch, permission callback, detached camera shutdown, worker drain and terminal reentry tests; Android native component lifecycle/replay cases; strict Flutter service/controller and narrow/large-text widget checks. Both actual app lanes verify healthy cancellation, corrupt-vault removal, exact receipt/fresh-empty state clearing, restoration in the same engine and healthy removal with synthetic custody and no protected read during removal. iOS additionally verifies actual preconfirm Home/background/return, native UIKit attachment/dismissal, real-storage close/identity uncertainty, committed worker drain and immutable channel replay. Physical deletion acceptance remains outstanding |
| Operation-bound platform authorization | Native coordinators and immutable ordinary approval connected through deliberate slide-to-sign approval or assistive-technology activation | Short release, secondary pointer, scroll drag, covered route, focus/lifecycle and changed-binding interruption checks; fresh synthetic protected retrieval/signing in both actual app lanes. Actual OS authentication and physical acceptance remain outstanding |
| Account QR reveal | Explicit warning, protected export and bounded transient display connected | Exact-owner/lifecycle tests and actual Android/iOS app reveal/denial/hide; independent account QR pixel decoding is Android-only. No physical capture or camera acceptance |
| Protected account scan ownership | Native transfer, camera/review owners and shared Flutter presentation connected on both platforms | Native/widget and both app lanes verify review/discard/replacement with synthetic custody. The separate Android virtual-scene lane uses production CameraX/YUV/ZXing with no injected captures and verifies the exact original immutable review. iOS camera acquisition and physical acceptance remain outstanding |
| Mobile signing response and response QR | Native exact-lease conversion, platform buffer transfer and strict Flutter display connected | Native ownership/erasure/deadline/cleanup tests, actual Flutter response screenshots independently decoded to fresh canonical CBOR and original-PCZT signatures/effects on both platforms. Synthetic custody only; the mobile graph excludes test authorization |
| Receive-address ownership | Native-only candidate capture, verification against the current process viewing identity with no protected read, and Flutter result connected | Six original-vault vectors in Rust/C-ABI/iOS native tests; historical app lanes required denial, rotated external, internal/change and not-owned results with full addresses, distinct owners and hidden ACK before Home. Their protected-address contract does not establish the current no-authentication path. Plain QR inputs are Vision-decoded host rasters injected by excluded test views; real camera acquisition remains unverified |
| Real account pairing and Vizor companion flow | Native account import/storage, dedicated onboarding and scoped ordinary transaction UI implemented | Actual iOS import/locked restart with public synthetic input; Android-signer/iOS-companion, two-iOS and iOS-signer/Android-companion ordinary software lanes pass. Physical camera acceptance remains outstanding |
| Native companion ordinary request/response | Authoritative immutable review, original-PCZT verification, real proof/extraction and typed ordinary API implemented | Native substitution/binding tests and both ordinary two-app software lanes verifying fresh native signatures and final transactions. Camera frames and custody are test substitutes |
| Native ordinary proposal and QR ownership | Dedicated proposer, atomic input transfer, original lifetime, cancellation/drain and application ownership implemented | Native SQLite/QR/signature/proof races; focused Flutter lifecycle/route-container teardown and exact checkpoint-retirement tests; both ordinary two-app software lanes |
| Native ordinary submission and result ACK | Native intent/submission/reconcile/ACK plus application adoption/recovery implemented | Native fault/restart/ownership tests and both ordinary two-app software lanes with one submission each, native account history, empty outbox after ACK and retired transient owner. Named-chain submission and confirmation remain unverified |
| Private companion full-source verification | Complete private source/history repository, direct commits and schema-3 paired commit/tree/provenance verifier implemented | Direct clean-checkout verification requires physical tracked-byte/mode hashes, full history, private origin/guard, regenerated public vectors, exact validation source/production graph and exact native test acceptance. The pinned 6ca70af945ad/e6a8719d shared-spend lane passes 854 normal plus six resource-backed executions and two compile-failure docs. Source-only verification remains distinct; later app sources do not inherit paired-platform acceptance. Separate Flutter/app lanes; cache reuse is recorded and not a clean release-build claim |
| Native ordinary durable checkpoint | Exact native publication and application lost-reply recovery implemented | Required native SQL/COMMIT/deadline/family/foreign-file cases and both ordinary two-app software lanes through checkpoint/submission/adoption/ACK. Full grouped-profile and physical acceptance remain required |
| Ordinary app signing software E2E | Ordinary software vertical verified with synthetic custody | Both actual app lanes drive restoration, review, deliberate approval, fresh synthetic authentication, native signing, response QR and cleanup/handoff. Broader fault/profile/restart/rotation/private-companion acceptance remains incomplete |
| Expanded two-app software E2E | Multiple-recipient and independent-batch verticals verified at their recorded revisions | Actual QR pixels, fresh native signatures, immutable-request and signed/proven checkpoint verification, one submission per transaction, native history adoption and complete ACK/cleanup. Synthetic custody, injected camera input, Debug artifacts and loopback RPC; physical and release acceptance remain unverified |
| Android emulator and iOS simulator signing acceptance | Ordinary synthetic software flow verified on both | Fresh app/test/installed-artifact evidence and independent response-pixel verification; Android additionally passes virtual-scene camera request intake. Real OS custody, iOS camera acquisition, physical camera exchange and physical signing acceptance remain unverified |
| Android app-UID network observation | Read-only test-emulator observer implemented and exercised | Two idle observations bind the same boot, unique package UID and installed E2E APK. Both report an absent target row as unavailable, with null counters and exit code 2. This is observer validation, not a measured signing-flow window or network-isolation evidence |
| Security and privacy audit status | Separate complete source scans recorded at PoC `31ab7d5` and companion `352db2f5`; full product closure pending | PoC coverage completes ten surfaces with no deferred surface; its single medium Android artifact-inspection finding has a separately reviewed correction. Companion coverage completes eight surfaces with no deferred surface or reportable finding. Neither scan covers later source changes, runtime, final-artifact, release or physical acceptance |
| Supported-device, offline distribution and update continuity | Unverified | Current Release/AOT artifacts pass inspection. A separate local-test-signed Android copy passes emulator installation and Welcome startup; this does not establish an official publisher, physical custody, distribution or updates. The iOS artifact is unsigned |

Acceptance is recorded separately for Android and iOS. Shared code or a pass on one platform does not complete the other platform. Reports identify the exact source revision, build/profile, device model, OS/security patch, commands and observed result. Software-only evidence must be labeled accordingly.

### Physical mainnet account connection checkpoint

On 2026-10-15, the human confirmed account save and Home entry after an actual
QR connection from the iPhone 12 mini signer to the Samsung SM-A536N companion.
The signer was mainnet Release build 4 at
`56aed4dc848a4ef2208caaf782fb1647a80c910c`, using the same bundle/team as the
existing vault. The companion was mainnet Release `0.0.53(101)` at
`882eedeb584e2ff1b0b972b935c69fddef8dc5fc`, installed over the same package
with data preserved. The iPhone runs iOS 27.0.1; the companion runs Android 15.
Security-patch and general supported-device acceptance remain separate.

This confirms protected account export and physical QR account intake,
native canonical/network validation, account persistence and companion Home
entry. The import initially failed because the final provider guard still
allowed only testnet; its correction admits recognized main/test while
retaining every scanned/stored/current-network equality check. The actual
provider regression reproduced two mainnet failures before the fix; all
65 provider tests pass after it. No vault reset, protected-record rewrite or
funds movement was performed.

The signer now shows a normal unlock screen and reuses only fully verified
public iOS inventory for foreground route returns. The human separately
confirmed that returning from account QR/address-check pages no longer
repeats unlock authentication. Full Flutter 542 tests,
the mainnet Flutter lane 32 tests, six mainnet Rust tests including independent
original-PCZT signature/finalization, and Android native compilation plus
221 JVM tests pass at the recorded software revisions. The latter Android
checks include subsequent portable native-build/test-boundary corrections at
`7352b20`. Both networks' independent mobile production graphs and the signed
iPhone artifact inspections pass.

This checkpoint does not establish physical ordinary signing/response QR,
Android signer custody,
backup/transfer/recovery, runtime network isolation, distribution lifetime,
real-chain broadcast or final MVP acceptance. Historical unsigned/synthetic
checkpoints below describe their own revisions rather than the current
physical installation.

The core interface checkpoint on 2026-10-15 is
`6870da697bb248009ca7c1bfc84e49a4cad3575e`. It incorporates the main-compatible
Vizor Vault UI at `be95dfba90d7b241caa0843f8772ce4a83d5780b` and exact
Android/iOS native-test account-label expectations. Analysis and all 502
Flutter tests pass. Fresh strict Android build/unit checks and both actual
ordinary/basic app lanes pass against a frozen source snapshot; the tested
index tree equals the accepted commit tree. Their response screenshots are
independently decoded and checked against the original PCZT. Authentication,
custody and decoded request input remain test substitutes. A separate
source-only review of `53aebe1..be95dfb` found no new actionable security
defect; it does not close the full product audit.

At that same core revision, fresh Android and iOS Release/AOT artifacts pass
inspection with source and HEAD unchanged. The Android `.inspection` APK
uses the production custody adapters and contains no synthetic test custody.
A separate local-QA-signed copy preserves all 361 inspected ZIP entries,
passes signature and 16 KiB ZIP-alignment checks, and passes installed-byte
readback and actual Welcome startup on the owned emulator without injected
input or seed creation. Its SHA-256 is
`fdba8facf20f060c3552b7cda1374cf582b02655ae03bbe5c7b269cbee99ac07`.
This is an isolated test candidate, not an official publisher or accepted
distribution. The iOS artifact is unsigned and is not a physical-device
handoff. Physical hardware protection, real OS authentication, camera
exchange, runtime network isolation, installation/update/recovery and named
chain acceptance remain unverified.

This core checkpoint does not include the separately developed mixed-pool
native profile or the pending second UI iteration. Previously delivered
expanded implementations remain preserved; their separate acceptance does
not delay the ordinary/basic physical pass.

The ordinary signing composition is verified at signer revision
`451f947b8ad73621ac8f233c3eba49486d2edcea` and private companion revision
`fc24694b8704b252ba76ce4d836a53dff1c4b09f` in both Android-signer/iOS-companion
and two-iOS lanes. Each independently decodes the actual response QR, verifies
the original PCZT and final transaction, observes exactly one submission,
adopts native history and completes durable/transient cleanup. Synthetic
custody, injected camera input and an accepting loopback chain remain explicit.
The shared Flutter suite passes 342 tests at that signer revision. Subsequent
Security action-copy/navigation-contrast changes at
`45a5e15441b9233e49eca19febfd1dc59e4c8d8d` have focused checks, 63 refreshed
captures and separate actual iOS Home/Security/Settings evidence. Those changes
do not modify the signing, native authentication, transaction or owner paths.

The newer private companion checkpoint
`54988ff9477a4d4ce10471040486784c471026e3` adds direct offline-account
connection, verified account/network display, sequential QR handoff and
ordinary camera recovery. A permission dialog preserves only its pending
initialization; real background/route loss immediately conceals the request.
Concurrent cancellation waits for the exact native close, camera-stop
uncertainty remains owned, and temporary read failure retries the existing
request without resetting its lifetime. Permission denial requires a fresh
send after checking system settings. Durable submission still survives Close.

Merged component checks cover 95 desktop cases, 50 mobile onboarding/form
cases, 14 mobile ordinary/recovery cases and five SDK camera contracts. The
same companion source passes native iOS account import/locked process restart
and the two-iOS ordinary round trip with signer app source
`a8e06b867df4e4871249974ee48542bd494dfcd5`. Eight settled UIKit screens
were independently reviewed at 390×844, dark theme, 3× pixel ratio and native
insets; each capture records geometry and hashes. The exact private source,
canonical native validation source and regenerated public vectors also pass
the bounded paired lane with recorded Cargo-cache reuse. These results retain
synthetic custody, decoded-camera injection and loopback-chain limits;
physical and full security/privacy/distribution acceptance remains pending.

The iOS-signer/Android-companion lane now passes at signer execution revision
`9ba8ff22341a047e31a979d21fc602cffeb6e128` and private companion revision
`99efe3a33ad9bf4fec49d6277dcd057d2b088ef8`. It independently decodes the actual
Android request and iOS response QR pixels, verifies original-PCZT signatures
and the final transaction, observes exactly one submission, adopts native
history and acknowledges both durable and transient ownership. Both app test
processes and the synthetic RPC host exit successfully; acquired test transport
and the owned companion process are cleaned up. Four settled Android
FlutterImageView captures pass visual review at their recorded geometry. They
are integration-test captures, not native sensor or physical camera evidence.
The paired native lane also passes 566 tests and two compile-failure docs with
explicit cache reuse. Its canonical validation snapshot remains
`05b1f7574bc7829f398cc7c930778afabe71a22a`; it rejects linked TEX messages before
parsing their payload. The signer revision and its common parser are bound
separately by the application lane. No TEX companion signing authority is added.

The earlier bounded PoC source review is frozen at
`4d4d3823a0e4e4f52b555d6ac87078003adb3f48`. It records one medium QR-decoder
allocation finding and five low findings. The allocation guard is fixed in
`0fa0dff1dd676cecf9ec504018ceab4e5ef438a1`, with 29 protocol and 76 mobile tests
passing, including ordinary-scan rejection and byte-identical ordinary vectors.
The lower-priority TEX semantic findings remain behind their closed product
profile. At `668fcf9`, all three synthetic captured-response verifiers consume
at most 1,537 bytes and accept at most 1,536 bytes. Four focused integration
tests and ten library tests pass; the reader regression measures actual
consumption rather than only checking the returned error. At
`f7f24a18caee8383266b3c122687c26e3f895e93`, the tracked Android wrapper and
distribution checksum are pinned, and strict verification records 768 artifacts
from 429 dependency components without trusted-artifact exemptions. Inspection
and E2E builds pass; altered and missing decoder checksums are rejected. A
fresh isolated wrapper state also rejects a synthetic distribution checksum
mismatch. The unsigned `.inspection` release/AOT APK passes 17 artifact checks,
and both production APK and App Bundle tasks reject absent external signing
inputs. The dependency baseline comes from the existing resolved cache; these
checks do not authenticate every upstream publisher or establish production
key operations, first-install trust, reproducibility or physical update
continuity. That bounded review does not cover the complete private
companion or establish physical custody, runtime network, installation or
update continuity.

The Haze application checkpoint at
`3b14a93d78b2699586726251d9cd18cc12a4d01a` passes 392 Flutter tests and both
complete native application lanes. These drive creation cancellation,
restoration, locked Home, account reveal/denial, ordinary review/signing,
independent response-pixel verification, all three address ownership results,
native phrase pages/concealment, corrupt-custody guidance and wallet removal.
Android additionally exercises modal accessibility isolation and exact sibling
restoration. Recovery words remain native. Full addresses remain readable
without selection, sharing or clipboard actions. Normal-text address dismissal
is docked within the safe area; large-text dismissal stays scrollable with no
fade covering its action. The same exact-owner close and hidden ACK are used.

At `2702204f7477264d570a409566204c15347d8bc2`, the selected iOS navigation
case passes Home → Settings → Security → Back → Settings → Back → locked Home
with dark appearance and the observed `accessibility-medium` OS text category.
Five original captures are retained, and no synthetic key-access alert appears
on those shell transitions. This is an OS text category, not a claimed Flutter
scale percentage. Three UIKit word/prefix layout tests also pass on the owned
Simulator. The later address action correction has its separate full native
application evidence above.

The earlier Haze ordinary two-app lane at
`73e574dd139b7b1581a0a06fa2b4e07942bb6903` with private companion
`99efe3a33ad9bf4fec49d6277dcd057d2b088ef8` passes original-PCZT verification,
one submission, history adoption and durable/transient ACK. Subsequent changes
preserve that protocol and custody path; the final application lanes verify
fresh ordinary signatures and response pixels separately. Synthetic custody,
decoded-camera injection and the loopback-chain boundary remain explicit.

The complete iOS basic app lane passes again at
`59fd87723cd4a5f9c56d4d7e9aab0617dc82e93e`, including independent fresh-response
verification. Seven original onboarding captures come from its exact passing
test: Welcome, preparation, observed protection, creation cancellation, blank
native restoration, public-fixture backup confirmation and persisted locked
Home. Newly generated recovery words are not captured.

At `a7bf9dc72d4bd04986df339795126ad911b07ac9`, common transaction approval
selects the profile retained by the exact native owner. The generic route admits
ordinary/multiple only; independent batches retain their explicit route. All
221 Android JVM tests and six focused iOS approval/binding/deadline/one-use
cases pass. The Android basic app lane passes again at
`69bd66c62b7256df5bd944117d4287a0badbaed0`, including fresh ordinary signing,
actual response-pixel verification, address results, protected phrase viewing,
fault recovery and wallet removal. Its response status-bar pixel contrast gate
passes, with the expected light-background/dark-icon window setting unchanged
before, during and after excluded test screenshot capture. This is light-theme
emulator evidence with synthetic custody and injected input; actual OS
authentication, runtime network and physical acceptance remain unverified.

An isolated diagnostic at `d35fe02a70a44c6c76365e69a50900e4e78c476d`
measures the production entry transition around a public inert scene on the
iOS 27 Simulator in Debug mode. Light/OS `large` and dark/OS
`accessibility-medium` each execute warm-up, two repeats and reduced motion.
All eight windows have complete observed frame-number coverage. The dark
large-text runtime reports an actual 16-point text scale of approximately
1.647; this does not describe every font size or native recovery screen.
Reduced motion observes no reveal and releases the public controls. Each
selected test, installed app, source, test runner, original/injected manifest,
result and exported attachments is bound to its recorded identity; both runs
restore the owned Simulator's appearance and text category.

The normal app does not import the diagnostic, and it invokes no vault,
authorization, camera or wallet service. The bounded collector joins the
engine's frame number exactly and retains missing/partial states. Debug
simulation, observer overhead and an inert scene do not establish whole-app
or physical release performance. No performance threshold is applied; native
background interruption and real persisted-setup motion still have separate
acceptance. Earlier timestamp-based measurements remain partial evidence.

The current value-flow interface derives selected inputs, recipients, fees,
retained change and approval totals from the immutable native review. iOS
ordinary/basic and independent-batch application runs pass at
`4609f21cdfe83aca2003ac9b1a70098188e941b4`; the multiple-recipient run and final
native recovery close control pass at
`a4be6e678f761eed5fe7c5d8d1653140ea7dd9a7`. Each signing run independently
verifies the actual response QR pixels against its original PCZT. The Android
ordinary/basic application run passes at
`239b8c1b2567075883544401c7618f98a3ccafd7`, using APKs selected from the immediately
preceding strict offline build. The runner records that build reuse explicitly.
Its earlier obsolete consent-heading failure remains failed evidence.

Shared Flutter checks pass all 455 cases at `010d85e`; the later protection-theme
change passes fourteen affected cases and analysis at `4609f21`. The final
native close refinements change no Dart signing or custody policy. Reviewed
original iOS images cover setup, Home and all three signing profiles under
light appearance. Identical captures count as one visual state. These software
results retain synthetic custody and injected decoded camera input; they do not
establish protected OS authentication, physical camera usability, runtime network
isolation or release distribution.

At `6ce6e0c628ad238ac0d64001049890673bbde400`, the entry transition also honors
the pinned Flutter engine's distinct `AccessibilityFeatures.reduceMotion` flag,
including a change during an active transition. Twenty affected widget cases
and analysis pass. A separate native test changes the actual iOS Settings
control, observes UIKit and engine values, executes two input-capable transitions
with no diagnostic override or reveal, and restores the original OS setting.
`disableAnimations` remains false in this iOS observation; it is not used as a
substitute for the actual Reduce Motion flag.

The same source passes a scheduled native Home interruption during the normal
transition. All 27 observed engine frames have matching timing records, the
transition was active before backgrounding, and the first resumed frame has no
reveal. A separate persisted-setup case completes public-fixture restoration,
Home, Settings, Back and background/resume with an original SDK video. A separate
review plays that unchanged original at 1x, inspects timestamped visible states
and checks the entry control region across all recorded frames. The recorded
Simulator design scope is accepted, including no second recorded reveal after
Settings/Back or background return. Sampled visual review and variable recording
timestamps do not establish continuous human perception, every display refresh
or physical release performance. The execution receipt retains its original
unreviewed flags; the subsequent visual verdict is recorded separately.

Public native recovery also executes separately under light/default-large and
dark/accessibility-medium OS settings. Both cases complete restoration, backup
confirmation, four six-word viewing pages, their navigation and hidden locked
Home. Each explicit word capture first checks the public fixture; native random
generation is not invoked, automatic video is disabled, and automatic screenshots
are discarded. The runner records actual OS appearance/text readback and restores
the original settings. Independent review of all twenty-eight original images
accepts the page/action/hidden states, including the large-text completion
heading within its content bounds. These synthetic-custody cases do not establish
real authentication, capture prevention or physical-device recovery.

Android ordinary/basic application execution passes at
`905c72ac6e01bfcaff8300eb46336ebec773b8a9`. Native recovery uses a trailing close
control with a full 48-dp target, spoken cancellation label, obscured-touch
filtering and focus ripple. Backup confirmation replaces the word keypad with
completion actions. The actual lane checks these controls and completes ordinary
signing, independent original-PCZT verification of fresh response pixels, address
checking, phrase access, fault handling and removal. Strict offline APK builds
and 230 JVM cases across fifteen suites pass. The app lane explicitly reuses
those selected build artifacts after the owned emulator was restarted without a
data reset; installed APK identities and source remain checked. The prior
absent-target preflight remains a failed attempt, not an application pass.

The iOS artifact inspector additionally has an explicit signed mode with exact
public app/profile/framework identity expectations. Thirty-seven host policy
cases and adversarial path/snapshot checks pass. Both nested frameworks are
individually bound to the expected Team ID and leaf certificate; all artifact
inspection uses one private copy with directory-aware before/after identities.
Report path aliases cannot modify the input bundle. An actual signed bundle and
independently established public expectations remain unverified external inputs;
host checks do not complete signed distribution or physical acceptance.

At `31ab7d5e9bbccaf75bc25d232081651e88b1c259`, all 458 Flutter tests and analysis
pass, and both actual unsigned Release/AOT artifact builds pass their static
inspection. These are separately recorded Android and iOS build results, with no
publisher signature or physical installation claim. The Android inspector's
subsequent correction binds every check to the same private APK copy and rejects
source/snapshot changes. Fourteen host regressions, ten existing build-hardening
cases and independent full-CLI failure/path probes pass. Mocked checks do not
establish actual release certificates or signed distribution.

The separate full-source companion review at
`352db2f5af1e4f407262d190751bcf6266eeaa1f` is complete across eight security
surfaces, with no deferred surface or reportable finding. It covers original-PCZT
binding, bounded QR/CBOR, native authority, account import/storage, durable
submission/replay/ACK, lifecycle, logging and production/test separation in their
reachable source context. It excludes runtime behavior, physical camera and
authentication, separate offline-signer platform custody, installation/update,
signed distribution and named-chain acceptance. This fixed-revision result does
not cover subsequent implementation or naming changes.

The bottom-action and consent presentation is verified at signer revision
`b310c2a646dab4e31c5a8dbbf6ab5fe726234838`. Home retains its centered Scan action;
consent stays immediately above its decision button. Compact layouts retain
readable warning lines above the action group at 320x568 and twice the normal
text size, with the full warning available by scrolling. The exact Flutter
inputs pass 488 tests, clean analysis and 114 capture cases producing 127
widget images. These results preserve native authentication, immutable review,
one-use approval and hidden-display cleanup boundaries.

Both actual Android and iOS basic app lanes pass at that signer revision. They
exercise recovery, account and phrase access, address ownership, request review,
ordinary signing, response and wallet removal. Actual response pixels are
decoded and checked against the fresh native response and original PCZT. The
Android build uses offline strict dependency verification and includes native
JVM checks; the iOS run records and restores the owned Simulator's light/default
text settings. Custody and decoded request input remain explicit test-only
substitutes. These runs do not establish real key-access authentication or
physical camera exchange.

The separate Android camera lane passes at
`6cfd3588ffc73102f5e04b954f3c2db80f1b0738`. It selects the production CameraX
platform view, reads actual ImageProxy YUV through ZXing and records zero
injected request captures. An incomplete original fragment set cannot open
review; supplying its final unique fragment opens the exact original request,
review and effect hashes. Late unrelated and original QR images cannot replace
that review. Discard and the rendered-hidden acknowledgement return locked Home
with the native owner idle. The installed and post-run APK identities agree.
This lane verifies request intake and review; ordinary signing and response
verification retain their separate app evidence above.

The pinned test pose shows the complete public QR without the earlier scene
occlusion. It follows the emulator's version-2
[automation format](https://android.googlesource.com/platform/external/qemu/+/emu-35-4-release/android/emu/protos/automation.proto)
and [camera transform](https://android.googlesource.com/platform/external/qemu/+/emu-35-4-release/android/android-emu/android/virtualscene/SceneCamera.cpp).
The verifier rejects changed installed poster geometry, unsupported console
commands and active instrumentation before positioning, then records the pose
and resource hashes. Twenty-seven Python checks and a separate source review
pass. The full native lane passes at unchanged source and HEAD; its public
preview, command output and generated request PNGs are retained. Earlier failed
placements remain failed evidence. Production camera/decoder code, original QR
fragments, cadence and deadlines are unchanged.

Virtual-scene decoding does not establish physical screen-to-camera usability,
real OS authentication, iOS camera acquisition or runtime network isolation.
Earlier unsigned Release artifact results and fixed-revision security scans do
not extend to this revision; signed distribution, physical custody,
update/recovery and named-chain acceptance remain outstanding.

The ordinary/basic build at
`53aebe1af772c55d7be21705000699159c064558` separately passes current Android
and iOS Release artifact inspection. Android uses the unsigned `.inspection`
identity and an offline, strict-dependency-verification Release/AOT build. All
17 packaged-artifact checks pass, including the exact permission/library sets,
absence of INTERNET/Bluetooth/NFC/microphone permissions, backup exclusions,
and exclusion of test custody components and fixtures. The APK SHA-256 is
`067affbc73a34b2879eeaa73ca5c74656099dbd1d4b72403731dc2b1eb99b382`.

iOS is built with `fvm flutter build ios --release --no-codesign --no-pub`.
The unsigned device bundle passes plist, Mach-O, linkage and test-custody/
fixture exclusion checks. Its directory-aware tree SHA-256 is
`deae3217099c338158492077a6acc7ad483cd8beb39e14fc2e15951f358b63ac`.
Both builders and inspectors exit successfully with their selected sources and
HEAD unchanged. Artifact inspection uses private stable copies and records its
copy/source identity limits. System and Flutter linkage can still perform
networking; this does not prove runtime API non-use or network isolation.
Neither unsigned artifact establishes publisher identity, effective signed
provisioning, physical installation or update continuity. These exact-source
results retain the preceding display labels and do not cover the separately
approved Vizor Vault design or later namespace/profile changes.

The Android UID observer at
`4b2ed72` is separate host test tooling, not an application transport or
telemetry component. Thirteen Python checks cover exact package selection,
counter bounds, unavailable/error handling and comparable snapshot identities.
Actual emulator execution reads the current BPF map twice without installing,
launching or stopping an app, changing radios or forcing a network-statistics
poll. Both observations identify the same installed E2E APK, user-zero UID and
boot, but the target UID has no map row. The collector therefore returns
`unavailable`, null counters and exit code 2; it never substitutes zero.

These idle observations do not measure a signing flow, attempted or blocked
network calls, iOS traffic, physical radios or device integrity. Runtime
privacy acceptance remains open. A usable measured window must retain its
scenario, ordered timestamps, exact artifact/boot/UID identity and observer
source. A missing counter or changed identity cannot establish that window.

## Supported transaction and trust contract

Ordinary single-transaction signing and basic wallet behavior are primary. Core transaction acceptance includes native ZIP-317 MaxSpendable, self payments, multiple inputs, zero/multiple change and Immediate Orchard-to-Ironwood migration through the existing Vizor producers. Private scheduled migration and its Orchard denomination split are deferred pending phone-to-phone QR measurements; this MVP has no standalone split entry. Creation/restoration, backup and protected phrase access, locked Home, pairing, address verification, complete review, approval, response QR, cancellation and recovery are core tasks. Multiple recipients share the unified single-transaction validation contract. Independent batches and linked TEX retain separate acceptance; linked TEX does not delay core delivery. Final security/privacy and both-platform acceptance remain required.

The historical first reference was testnet/account 0 with narrow Ironwood constraints. Current requirements are defined by [CORE_TRANSACTION_CONTRACT.md](CORE_TRANSACTION_CONTRACT.md), including mainnet, the existing V5 Orchard and V6 Orchard/Ironwood producer shapes, and independently validated ordinary output pools. Account 0 remains the current account scope. Network activation, exact consensus/version combinations and resource limits need producer-backed tests before enabling them. There is no blind signing, hash signing, automatic version downgrade in the signer, or weaker custody fallback.

Historical implementations use separate multiple-recipient, independent-batch and linked TEX profiles; the revised target unifies multiple recipients under single-transaction validation. At `86d0eabbd29d1001b2ba5fedc78481c77ce5c353`, Android and iOS each pass the actual one-app multiple-recipient and independent-batch lanes. Multiple-recipient execution signs one transaction with four recipients and a 209-byte response. Independent execution signs three separate transactions and a 730-byte response through a complete three-frame QR cycle. Each lane requires deliberate approval, fresh synthetic protected retrieval, native signatures, actual response-pixel decoding, verification against every original proven PCZT, response acknowledgement and locked Home. Test-only custody and decoded camera input remain explicit substitutes.

The same iOS revision has six original review captures: each profile's upper review, fee/change or batch totals, and stable approval viewport before the hold gesture. Exact independent section headings prevent a merged accessibility ancestor from satisfying a scroll check. The light OS appearance and default large text category are recorded; this does not establish dark, accessibility-size, physical-camera or motion acceptance. QR-image labels retain separate frame-counter semantics. Earlier failed runs remain failed evidence.

The dedicated Android-signer/iOS-companion two-app lanes now pass separately:

- Multiple recipients: PoC `dcabfacd76f93352f988d144757e1400589b674e`
  and companion `108c98f9bf23d80fdd42e89e999ab148a30c1254`; one transaction,
  four recipients, nineteen actual request QR images and one response image.
- Independent batch: PoC `8b9435e65d9a43f6c86096f8f731d7743d49c166`
  and companion `352db2f5af1e4f407262d190751bcf6266eeaa1f`; three ordered
  transactions, twenty-four actual request images and all three response images.

Both bind the exact response-signature set and full signed/proven signature
maps to the immutable request, reconstruct that request byte for byte, preserve
effects and verify proofs/signatures through extraction. The independent lane
also binds all three raw original PCZTs and rejects their substitution. Each
resulting transaction is submitted once. The independent controller adopts all
child history, then calls the parent ACK once; one native transaction atomically
clears the children, parent membership and retained locks. Both lanes retire
transient owners, erase the Android native response file and return the signer
to locked Home. Canonical batch txid recovery rejects raw-order identities;
replaying a final batch makes no additional RPC submission. The strict paired
lane passes 567 cases and two compile-failure docs at this companion revision,
retaining canonical PoC `05b1f7574bc7829f398cc7c930778afabe71a22a` and recorded
cache reuse.

This software evidence uses synthetic custody, injected decoded camera input,
Debug artifacts and loopback RPC. Expanded process restart, sensor acquisition,
real OS authentication, named-chain confirmation, signed release and physical
custody/camera acceptance remain unverified. The separate partial-range scan
and its two remediations are recorded in
[Security verification reporting](SECURITY.md#verification-reporting).
TEX application integration remains unfinished and lower priority; each profile
still requires its own complete acceptance before supported product exposure.

The same native owner must bind account, exact request bytes, immutable review, expiry, authenticated secret access and one-use signing. The production authorization transition must be narrow, bound to an actual platform key/item access operation and unavailable through a generic Dart callback or arbitrary request constructor. The default mobile graph must continue to exclude `test-authorization`, database, networking, proving and broadcast dependencies.

## Platform custody and authentication

| Boundary | Required acceptance |
| --- | --- |
| Android profile | On each named device/OS build, the actual AES wrapping key reports the selected TEE or StrongBox level and the configured authentication is hardware-enforced. Auth-per-use decryption uses the exact authenticated cryptographic operation with `AUTH_DEVICE_CREDENTIAL` key policy and a `DEVICE_CREDENTIAL`-only prompt. StrongBox is this project's preferred candidate, not a universal Android recommendation or an assumed feature of the user's Samsung phone |
| iOS profile | Evidence names the exact Keychain accessibility class and access-control flags. The selected feature-branch policy is `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly` with `.devicePasscode`; biometrics and compatibility with earlier protected-item policies are excluded. Protected retrieval uses a fresh, nonreused authentication context for the reviewed request. Physical tests establish prompt/reuse behavior, reboot, passcode/enrollment changes or removal, update, uninstall/reinstall, backup/transfer and invalidation |
| Native secret boundary | Seed/recovery material never enters Dart, MethodChannel, logs, exceptions, clipboard or persistent UI state. Kotlin/JNI and Swift/C ABI ownership and copy lifetimes are reviewed; owned buffers are cleared on success, error, timeout and cancellation |
| Unsupported protection | Software/unknown Android protection or an unverified platform profile cannot create a custody vault. An authentication failure does not silently change the configured profile |

Requested Android settings or hardware feature flags alone do not prove a key's properties. See [Android Keystore](https://developer.android.com/privacy-and-security/keystore) and [authentication-bound cryptographic operations](https://developer.android.com/identity/sign-in/biometric-auth). The iOS fresh-context rule is project policy built on [protected Keychain retrieval](https://developer.apple.com/documentation/localauthentication/accessing-keychain-items-with-face-id-or-touch-id), not a promise of a platform transaction display or Secure Enclave Zcash signing.

### Dedicated-device OS evidence

Record stock Android/Samsung, supported Pixel + GrapheneOS and iOS independently under the [OS-profile policy](SECURITY.md#dedicated-device-os-profiles). GrapheneOS remains a physical candidate. Its evidence must include:

- current official device support, exact OS/patch and firmware lifecycle, locked bootloader and verified boot-key identity;
- the production-signed release/AOT artifact completing the flow with Network denied and the chosen USB-C, auto-reboot, memory-tagging and dynamic-code controls recorded;
- actual protected-key properties, fresh cryptographic-operation authorization, immutable review and one-use signing under those settings;
- distinct app-lock, screen-lock, reboot/first-unlock, backup/transfer and verified app/OS-maintenance or replacement-device recovery observations.

OS branding, reported build strings, a debug build or an integrity observation alone does not establish these results. Every platform retains the same custody floor and QR-only product contract.

## Vault and recovery

Seed generation uses native CSPRNG entropy. Creation, phrase display/confirmation, phrase restoration and secret viewing have dedicated native UI and lifecycle controls. Backup confirmation precedes routine signing. Vault data and account/network metadata are atomically bound, with defined corruption, missing-key and invalidation behavior.

Acceptance includes creation, restart/reboot, authenticated access, denial/cancellation, background/timeout, invalidated keys, passcode removal, app update, uninstall/reinstall and restoration on a newly prepared offline device. Deliberate vault reset and device retirement require explicit user intent, defined deletion of app-owned custody material and a tested recovery path. Keychain survival after app deletion must be observed rather than assumed away. Cloud backup and cross-device transfer must not restore custody. The recovery phrase restores the same account and receiving-address ownership. An ordinary key fault and possible seed exposure have distinct recovery procedures; the latter requires fresh-seed migration rather than a claim that same-phrase recovery restores secrecy. Automatic vault deletion/reinstallation is not a repair path.

Recovery UI acceptance must demonstrate controls against third-party keyboards/IME or keyboard extensions, autofill, clipboard and content capture wherever supported. Verify Android secure-window, obscured-touch/overlay defenses, background snapshots, and supported iOS recording/mirroring handling and snapshot cover on physical devices. Apply appropriate privacy controls to account export and review too. Record residual accessibility and OS-compromise limits accurately. Android screen protections must not become an equivalent iOS screenshot-prevention claim; an iOS screenshot notification occurs after capture.

The software fault boundary separately tests public observation retry, typed protected missing/corrupt faults and cleanup uncertainty. Confirmed protected faults survive a matching public `locked` observation and block every protected entry. Before/after-cleanup terminal replies, duplicate close, Back intent, replacement operations and guidance background/resume must preserve exact ownership. Generic QR/native-output failures must not classify stored keys as corrupt. The guide has no deletion or repair action; native verified-absence retirement and real replacement-device recovery cannot be satisfied by guidance or simulator fault injection.

## Signing, pairing and user experience

The user must deliberately approve/sign the exact visible immutable review before native authentication and protected seed access. Merely displaying a review and automatically opening an authentication prompt does not count as transaction approval. OS authentication controls key access; it does not establish approval of the transaction contents. Cancellation before or during approval consumes no authorization.

Successful signing consumes that approved native request once, accesses the protected seed, rechecks account/request/review/effects and emits a bounded protocol response. Cancellation, backgrounding, expired sessions, late authentication, request substitution, wrong seed or stale handle cannot authorize a later request. Secret state is cleared before response display. A QR display failure must not cause silent re-signing or persistent response leakage.

The companion verifies the response against the original PCZT and exact required signature set. Valid signatures, unchanged transaction effects and final transaction construction must be demonstrated independently of transport hashes. The signer does not prove, finalize, submit or claim on-chain confirmation.

Real account QR export derives from the local vault and requires explicit UFVK disclosure. Birthday selection is defined by the companion contract. Receiving-address verification derives ownership locally for the exact scanned address, including rotation. The review presents complete recipient, amount, fee, change classification and memo with safe handling for control/bidirectional/non-text content. Unsupported actions fail before approval. Large text, screen readers, permission denial, camera failure, cancellation and recovery have understandable paths without hiding security decisions.

Independent batches require an immutable ordered manifest of exact transactions, per-item full review and signature sets, recomputed aggregate fees/debit, and cross-item rejection of duplicate or conflicting spends. One approved batch may authorize only that exact manifest through one fresh native key-access operation. A change, cancellation, background, timeout or failed item invalidates the entire authorization; no partial response is exported. The companion verifies the complete set before submission and reconciles each transaction's accepted, failed or unknown result. This does not establish atomic on-chain submission. Linked TEX adds local dependency/outpoint and temporary-address ownership checks and its distinct partial-submission recovery. A multiple-recipient transaction retains one transaction fee/expiry/change set and discloses every recipient; it must not be mislabeled as a signing batch.

## Functional app and end-to-end acceptance

The MVP is a working Android and iOS application. Design artifacts, disabled navigation, isolated primitives, component tests and successful builds cannot establish functional completion. The ordinary-send vertical must connect native creation/restoration and backup confirmation, real account export/pairing, request intake, complete immutable review, deliberate approval, protected seed access, one-use signing, response QR and independent verification against the host's original PCZT. The private companion checkout must then prove, finalize, submit and reconcile the transaction. Each grouped profile must pass the same applicable path before it is offered in either app.

Automated app E2E must drive the application and its native adapters, rather than substituting a precomputed signing result or calling only the Rust reference. Record separate Android emulator and iOS simulator runs, exact source/build/test revisions, commands and retained results. Test-target-only secret/authentication adapters may make software behavior deterministic; they must be absent from production artifacts, labeled in evidence, and unable to enable custody in an unsupported release build. A simulator cannot prove hardware custody or real OS authentication.

Both platform lanes cover create and restore of the same synthetic account, backup confirmation, restart, account export, receiving-address rotation/verification, request QR intake, every disclosure, explicit approval, signing and response QR decode into the independent host verifier. They also cover wrong account/network/request/response, signature or effect substitution, duplicate use, malformed and maximum-sized input, camera/permission failure, approval or authentication denial, background/timeout, stale asynchronous completion, lost/corrupt/invalidated vault state and response-display failure. Recovery, security/settings routes, narrow layouts, large text and accessibility must remain usable. Test failures are repaired and rerun at the affected boundary; skipped or mocked platform guarantees remain visibly pending.

The final software report distinguishes core/protocol tests, native platform tests, Flutter component tests, app E2E, Android emulator, iOS simulator and private Vizor integration. No lane is renamed to imply a broader result. Physical installation, actual key-access enforcement and camera measurements retain the separate requirements below.

## Security and privacy audit closure

Audit the implemented MVP and its final Android/iOS artifacts, including the private companion integration. Cover untrusted request/response parsing and bounds; immutable review/signature binding; vault metadata integrity; direct JNI/C ABI lengths, ownership and secret cleanup; authentication and lifecycle races; replay and batch partial-result behavior; and supply-chain, release and recovery assumptions. Use adversarial vectors, property/fuzz tests and independent review where they provide evidence beyond normal success tests.

Privacy review traces secrets and wallet data through native recovery UI, keyboard/IME/extensions, autofill, clipboard/share paths, accessibility, capture/recording/mirroring, background snapshots, logs/exceptions/crash handling, persistent files, backup/transfer, account export and QR/camera lifetimes. Inspect effective Android permissions/backup configuration and iOS entitlements, linked frameworks and dependencies. Observe runtime network behavior on both platforms; a source permission or dependency scan alone does not establish the result.

Record findings with affected revisions, evidence, impact, remediation and focused retest. Findings that violate the signing, custody or privacy contract block acceptance until fixed; other residual risks need explicit acceptance with the claimed platform scope. Finish with an independent review and a reproducible acceptance report showing implemented features, executed tests, unresolved physical gates and remaining limitations. Audit completion means findings have been dispositioned and fixes verified, not merely that a scanner or review was run.

## Installation, updates and maintenance

Each platform must select and substantiate an installation/update lane before claiming durable custody support. iOS distribution feasibility is investigated early rather than deferred until the app is feature-complete.

- Android acceptance pins package/certificate/version and the first-install trust path for the selected lane; pre-seed store installation and verified sideload remain candidates. If sideload is selected, implement and verify the detached release manifest, independently established verifier identity and trust anchor, offline-media transfer, and substitution/wrong-key/hash/rollback rejection. In-place updates preserve the vault and key; key loss has a tested recovery path.
- iOS acceptance identifies the actual distribution class, team/profile eligibility, trust and activation requirements, expiry, relaunch and update behavior. Apple's [development/Ad Hoc PPQ and offline-profile rules](https://developer.apple.com/help/account/provisioning-profiles/provisioning-profile-updates) are lane-specific; a seven-day offline development profile is not a general iOS lifetime. Store distribution avoiding that PPQ rule does not establish an offline maintenance path.
- No maintenance flow silently reconnects a seed-bearing device. OS security updates, app updates, signing-identity rotation, device retirement and compromised-release response have separate operating rules.
- Dependency and final-artifact inspection, independently compared builds, release signing and recovery drills are distinct evidence. A valid platform signature or reproducible build alone is insufficient.

## Physical integration and release acceptance

On each proposed supported platform, use release builds and synthetic test keys to demonstrate verified installation, offline preparation, creation/restoration and backup confirmation, real account pairing, rotating receiving-address verification, request camera scan, complete review, native authentication, signing and response scan into the private companion checkout. Vizor verifies, proves, finalizes and submits to the named test chain. An independent node/query path observes the exact transaction ID and mined confirmation.

Measure ordinary and maximum supported request **and response** frame sets, scan latency/reliability in both directions, lighting/display/camera geometry and interrupted/malformed/reordered input. Verify bounded failure behavior in the signer and Vizor response scanner. Repeat after an in-place app update and replacement-device recovery. Record exact paired revisions and limits without exposing real wallet data. Software vectors and simulator tests cannot substitute for these measurements.

Before any real-funds claim, complete an independent security review, resolve or explicitly accept findings, exercise release and incident procedures, and run a limited supported-device pilot. Both-platform MVP acceptance requires both platform lanes; test-chain success alone does not establish safety for real funds.

## Deferred custody scope

[Ephemeral passphrase-derived wallets](DEFERRED_CUSTODY.md) are retained as an
important post-MVP candidate and the first planned custody extension. They are
not an additional row or completion gate for this MVP. Current implementation,
app E2E, audit/remediation and platform acceptance take priority.
