# Deferred custody features

## Ephemeral passphrase-derived wallet

Status: important external feedback, retained as a high-priority post-MVP
candidate. This feature is not implemented and does not expand current MVP
acceptance. The product name remains undecided.

### Priority and entry conditions

1. Complete the currently executable MVP work first: private companion
   transaction/API/lifecycle work, supported transaction profiles, Android/iOS
   app E2E and simulator/emulator coverage, and security/privacy audit remediation.
   Previously agreed physical acceptance keeps its existing deferred status;
   this record neither waives those gates nor authorizes physical actions.
2. Treat this as the first planned custody extension after that baseline. Shape
   its session/recovery contract before convenience features or additional custody
   options; implementation requires a separately authorized scope and review.
3. Capture the dependency now without speculative code, storage fields, hidden
   account registries or changes to existing protocol/fixtures. A device-gate
   delay alone does not authorize moving this implementation into the MVP.

### Requested and inherited behavior

- Open a derived wallet from the existing protected mnemonic by entering a
  separate passphrase. Reopening requires the passphrase again; it does not
  require retyping the mnemonic each time.
- Keep the passphrase and derived spending material in memory only. Do not save
  this wallet as another persistent signer account or overwrite the base vault.
- Locking, closing or backgrounding the app ends the hidden session and retires
  its secrets. Background retirement follows the existing native-memory security
  floor. Subsequent actions must not reuse the previous passphrase or derived keys.

### Current baseline and derivation

The current signer uses 24 English BIP39 words and an empty passphrase; native
`VaultMaterial::seed` explicitly has no optional passphrase. The feedback's
reference to existing “25th word” support does not establish support in this PoC.

Use standard mnemonic/passphrase seed derivation as the compatibility candidate,
not an ad hoc transformation of the already-derived base seed. BIP39 specifies
UTF-8 NFKD normalization and derives a valid seed for every passphrase; a typo
therefore cannot be treated as a reliably detectable password error. See the
[BIP39 specification](https://bips.dev/39/). Validate the pinned implementation,
normalization, input bounds and independent vectors before selecting the profile.

### Proposed custody and privacy constraints

- Native input, derivation and secret ownership must retain the existing direct
  JNI/C ABI boundary. No passphrase or derived spending seed/key enters Dart,
  platform channel serialization, QR, logs, diagnostics, clipboard, backups or storage.
  Do not persist a passphrase verifier, wallet-presence marker or hidden-account
  fingerprint on the signer. Memory-only permits shorter per-operation key
  lifetimes; it is not a reason to cache spending keys for the whole session.
- Session-open authentication is not reusable signing/export authorization.
  After each immutable transaction review, freshly retrieve the protected base
  vault, combine it natively with the session passphrase, derive/sign briefly and
  retire derived spending material. Consented account export retains its own
  fresh protected read; review and address verification use only the coherent
  derived viewing context. Preserve the base vault's record and commitment.
  Independently bind review, signing, account export and address verification to
  the derived context, account, network and exact session. A QR request cannot
  select a passphrase or switch contexts.
- Before context replacement, lock, background retirement or removal completes, revoke presentation,
  drain accepted native work, zeroize owned secret buffers and suppress stale
  callbacks. A bounded inactivity policy and its duration require later
  UX/platform review; neither may refresh an operation's deadline.
  Process termination cannot depend on a final lifecycle callback for cleanup.
- No silent fallback to the base wallet after a typo, expired session or failed
  authentication. Recovery requires both the mnemonic and the same passphrase;
  the app cannot recover a forgotten passphrase or infer intent from balance.
- Distinguish signer non-persistence from companion storage. Deliberate pairing
  may give Vizor durable watch-only data; this does not provide hidden existence,
  unlinkability or a guarantee against a compromised OS. Perfect memory erasure
  is not claimed.

### Open authentication decision

The current base-wallet contract permits credential prompts at cold launch,
post-approval signing and post-consent account QR reveal, with phrase viewing
remaining separate. Opening a new passphrase-derived viewing identity later in
the process requires the protected mnemonic again; the base viewing key cannot
derive it. The passphrase extension must reconcile that additional context-open
intent with the agreed authentication points before activation. Do not retain
base entropy or seed across review, reuse a signing authorization, silently add
another prompt or substitute a different derivation to bypass this decision.
This open extension decision does not block the base-wallet viewing boundary.

### Evidence required before implementation acceptance

Verify independent mnemonic/passphrase/ZIP-32 vectors, Unicode normalization and
empty-passphrase/base compatibility; deterministic reopening with the same
passphrase and distinct contexts for different or mistyped passphrases, without
claiming a detectable password error or falling back to the base wallet;
base/hidden request and account isolation; lock, background, expiry, process
restart and stale-worker races on both platforms; native input/capture/IME privacy;
and absence of signer-side persistence in databases, files, protected stores,
logs, backups and restoration state. Exercise deliberate pairing and original-PCZT
verification for the derived account. Re-audit custody and complete a recovery
drill on each supported platform before enabling this feature.

## User-supplied physical dice entropy

Status: authorized post-MVP work, recorded before implementation. This does not
change the current native creation path or establish entropy quality on a device.

Offer this from a secondary action on wallet creation. Keep the ordinary creation
flow available. Accept physical six-sided dice rolls through native controls for
digits 1 through 6, with a count and undo; do not use an IME or simulated dice.
Require at least 50 rolls and warn about highly repetitive or uneven input. A
distribution warning cannot certify randomness, and 50 rolls are not a claim of
256 bits of independently supplied entropy.

Mix the rolls with fresh OS CSPRNG entropy; never replace the OS source or relax
the native RNG-backend guard. Show the pre-mixing base locally before the rolls
are mixed, and provide an offline recomputation procedure. Check the current
[Coldcard dice convention](https://github.com/Coldcard/firmware/blob/master/shared/seed.py)
before fixing the exact input encoding, mixing order and disclosure format. The
roll digit string must have one unambiguous SHA-256 convention with published
synthetic test vectors; do not invent multiple selectable hash modes.

The base and rolls together reveal the resulting wallet entropy. Keep them in
the native secret boundary, without Dart serialization, clipboard, logs, files,
analytics, restoration state or backups. Local disclosure is not permission to
persist or share them. Cancel, real background entry, expiry and completed
creation retire their owned buffers. Reuse the existing native backup
confirmation and protected creation transaction; do not add an alternative
persistence path or a reprotection/migration path for existing vaults.

Acceptance requires independent hash/encoding vectors, exact offline
recomputation, invalid/short input handling, undo and cancellation, native
input/capture/accessibility review, and absence of additional persistent data.
Exercise the complete creation and backup flow on both software platform lanes;
physical entropy, OS protection and capture behavior retain separate device
acceptance.
