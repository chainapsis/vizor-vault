# Architecture guidance

Unreleased. Software checks do not establish physical custody, release or
paired-Vizor acceptance. Working rules are in [AGENTS.md](../AGENTS.md);
Rust navigation and tests are in [crates/AGENTS.md](../crates/AGENTS.md).

## Responsibility boundaries

| Layer | Responsibility |
| --- | --- |
| Vizor / online test host | Sync, note selection, proposal/PCZT, proofs, original-PCZT signature verification, finalization and broadcast |
| Flutter | Screen selection, transitions, copy, layout, errors, completion screens and verified review |
| `vault-core` | Ownership/policy validation, immutable requests/reviews and response verification; no custody dependency |
| `vault-store` | Custody, storage, native session authority and secret signing; depends on core |
| `vault-protocol` | Bounded QR framing, schemas and request/response binding |
| Android / iOS native | Only the six native responsibilities below |
| JNI / C ABI | Direct native secret access and shared Rust owners; Flutter receives opaque handles and non-secret results |

### Native responsibilities

Native production code is limited to these six responsibilities:

1. **Secret verification and storage.** Accept each submitted credential once,
   bind its operation to a one-use, purpose-bound token, and use Rust for
   verification and storage, attempt limits, key derivation and zeroization.
   Never return secrets or keys to Dart.
2. **OS-only features.** Camera frames, biometric system prompts,
   Keychain/Keystore and file protection, observed connectivity state, and the
   iOS keyboard checkmark toolbar belong in native code when they require an
   OS API.
3. **One app-wide privacy cover.** Synchronously cover the app on inactivity,
   backgrounding, app switching and capture, and enforce Android `FLAG_SECURE`.
   Use one cover for the whole app, not a cover per screen.
4. **Lifecycle authority.** Observe actual background, device-lock and capture
   state, enforce Auto-lock timing, and revoke tokens when locking.
5. **Remaining secret-word surfaces until the Phase 2 decision.** Keep native
   24-word display, quiz, recovery-word entry and extra-word entry until their
   ownership is decided separately.
6. **Minimal glue** required for the five responsibilities above.

Native code must not own screen selection, transitions, copy, layout, error
presentation or completion screens. Ordinary screen transitions must not use
per-screen presentation tickets or conceal/show acknowledgement round trips.
Native UI is limited to the app-wide privacy cover, OS system prompts and the
remaining secret-word surfaces above.

Before adding native code, ask: **Does this need an OS API or handle a secret?
If neither, implement it in Flutter.**

Every PR that changes native code must report iOS and Android production-code
additions, deletions and net change in its description, excluding tests. Each
stage must actually reduce native production LOC from its preceding stage.

The existing Flutter credential presentation protocol conflicts with this
policy and will be replaced in the forthcoming credential simplification PR.
Existing presentation-lease descriptions below record the current implementation;
they do not authorize adding native responsibilities outside this policy.

Both platforms use Flutter; Android and iOS/iPadOS remain product targets.
Keep host proving/network dependencies out of mobile builds and verify their
feature graphs independently. Pinned versions live in manifests and Cargo.lock.
Vizor uses protocol/core only; mobile uses store/core, and the fixture host
enables store test authorization.

## Coordination ownership

```mermaid
flowchart TD
  Scan[Native bounded scan] --> Hidden[Capture stopped and rendered-hidden ACK]
  Hidden --> Review[Verified immutable request and review]
  Review --> Approve[Deliberate approval]
  Approve --> Auth[Native credential, optional biometrics and one-use read grant]
  Auth --> Sign[Fresh identity check and signing]
  Sign --> Response[Native response publication fence]
  Response --> Retained[Retained response and accepted prefix]
  Retained -->|continuation or verified replay| Scan
  Retained -->|Done or terminal exit| Retire[Revoke, hide, acknowledge and drain]
  Lifecycle[Background, Lock or selection replacement] --> Retire
```

- Flutter's presentation lease follows opening, native ownership, closing and
  exact child cleanup. Unknown cleanup blocks replacement. A retained response
  settles presentation while its native session remains owned.
- Native camera and response owners require actual capture stop, publication
  fences and rendered-hidden acknowledgements; see [QR transport](QR_TRANSPORT.md).
- `ViewingOwner` owns selected identity and continuation authority;
  process-wide `SessionOwner` excludes concurrent signing, phrase, address,
  export and scan operations. Rust lock/drain rules are in `crates/AGENTS.md`.
- The native authorization presenter owns credential presentation and revoked
  pending-grant cleanup. Custody retrieval and read-grant consumption remain
  separate operations under [security authorization](SECURITY.md#wallet-custody-and-authorization).
- Security log observers are bounded, best-effort observers. They cannot
  authorize or delay signing; see [local security activity](SECURITY.md#local-security-activity).

Storage observation is triggered by cold entry, protected-storage return,
actual foreground return or explicit retry. Cold entry retains the launch
surface until a verified public route or opaque native entry presentation is
available. Credential completion releases authentication/storage ownership
normally while retaining only wiped public waiting chrome. A separate native
epoch event and matching final rendered Home/failure reply release that visual
lease; they never grant native open or inventory authority. Later checks retain
the last verified surface while pending and block on real faults.
Busy/inactive checks wait for owner-settled or lifecycle events, without
polling or replaying protected actions. Keyless scan cancellation and unused
consent exit schedule no observation; authentication-only inactivity is not a
foreground return.

## Validation and signing

Validate the same immutable request that is reviewed and signed. Fresh native
authorization and an intent-bound one-use grant precede protected retrieval;
store derives a fresh context from that material and compares it with the
current authorization identity. Plain completion APIs are fixture-only.
Cancellation, Lock, background, expiry and replacement invalidate approval.

| Boundary | Required checks |
| --- | --- |
| Structure/policy | Bounded parsing; supported pool, branch, version, flags and action set; opaque metadata only under the protocol policy |
| Real spends | Required note fields, nullifier/rk verification with the local FVK and actual ownership |
| Values/outputs | Value and note commitments, cross-address restrictions, checked totals/fee/value balance |
| Review | Actual receiver and amount, derived change ownership, ordinary memo bound to signed ciphertext; auxiliary UA only after receiver match |
| Dummy/padding | Verify zero value and version-specific dummy rules before excluding actions; no host dummy flag or ordinary-output verification bypass |

Follow the pinned upstream rules for dummy signing principals and zero-value
random ciphertext; do not reject valid padding solely because it cannot be
decrypted. Refuse formats whose ordinary memo cannot be verified/displayed.
Signing API success alone is not semantic validation.

Admission selects exactly NU6.3 or NU7 from bounded PCZT data. Unknown or mixed
round branches fail closed. Governance also binds the selected network's
snapshot-height branch. Nonzero NU7 expiry before that network's activation is
invalid; zero keeps its consensus no-expiry meaning. Signer-side NU7 support
does not establish support in the pinned online voting producer.

Reference-vector shape does not limit the current validator to one input,
recipient or change output. Ordinary self/Max and multiple-owned-output cases,
Immediate migration and ordered rounds have explicit local policies. Preserve
the baseline ordinary flow and the [protocol pool policy](../crates/vault-protocol/PROTOCOL.md#pool-policy).

Each vault currently derives account 0; five vault slots hold different seeds.
Do not add dormant account selection. A future account policy must change
derivation, identity/generation, authorization, continuation and disclosure
together, retiring old grants/requests/responses before replacement. Account QR
name metadata at key 21 remains deferred.

## QR messages

Use the canonical [message schemas](../crates/vault-protocol/PROTOCOL.md#message-schemas)
and [hash definitions](../crates/vault-protocol/PROTOCOL.md#hash-definitions).
Do not redeclare preimages or invent compatibility formats here. Mobile signing
intake admits only `vv-round-request`; TEX dependencies travel inside rounds.
Account export uses `vv-account`. Plain address verification has its own native
purpose and preserves complete receiver coverage.

Response action indices are untrusted selectors: the host matches its original
PCZT and verifies each required signature against the actual rk/sighash.
Request IDs, fingerprints, vendor metadata and transport/review hashes do not
authenticate a peer or replace consensus signature verification. UFVK disclosure
grants viewing capability; account pairing does not authenticate either app.

Account QR and paired-context hashes have no feature words or capability
negotiation. Unsupported wire/review schemas fail closed. Same-account reconnect
replaces invalid pairing data without losing account history/funds; no legacy
decoder, migration or feature default is provided.

## Offline verification limits

Vault checks local key ownership, commitments, policy and request/response
binding. It cannot establish current balances, note existence/unspent state,
chain tip, anchor freshness, mined/confirmed state, release freshness or peer
identity. Completion means Signed, not Sent or Confirmed. Ordinary economic
shape does not reveal whether the host will use it in a swap.

Receive verification uses the selected viewing account, supports exact scoped
Orchard/Sapling and bounded P2PKH/TEX public-child membership, and preserves
partial, unsupported, mixed, inconclusive and network outcomes. Unknown UA,
Sprout and P2SH coverage cannot become whole-address ownership. The native
candidate, cancellation/drain and hidden-frame rules are in [QR transport](QR_TRANSPORT.md#plain-receive-address-scan).

Limits and camera/display contracts are in [QR transport](QR_TRANSPORT.md#bounds).
Custody, privacy, offline-device and distribution requirements are in the
[security baseline](SECURITY.md). Synthetic fixture/proof success does not prove
physical QR exchange, actual OS protection, paired-app acceptance or safe funds.
