# Deferred custody features

## Ephemeral passphrase-derived wallet

Status: implemented on the isolated post-MVP feature branch, with native-only
input and a shared Security entry. Implementation and software evidence do not
expand the accepted MVP or establish physical custody, OS authentication,
recovery or distribution acceptance. Vizor Vault remains the temporary product
name.

### Priority and entry conditions

1. Complete the currently executable MVP work first: private companion
   transaction/API/lifecycle work, supported transaction profiles, Android/iOS
   app E2E and simulator/emulator coverage, and security/privacy audit remediation.
   Previously agreed physical acceptance keeps its existing deferred status;
   this record neither waives those gates nor authorizes physical actions.
2. Treat this as the first planned custody extension after that baseline. Shape
   its session/recovery contract before convenience features or additional custody
   options. Implementation is authorized; activation still requires independent
   custody, privacy and application review.
3. Capture the dependency now without speculative code, storage fields, hidden
   account registries or changes to existing protocol/fixtures. A device-gate
   delay alone does not authorize moving this implementation into the MVP.

### Requested and inherited behavior

- Open a derived wallet from the existing protected mnemonic by entering a
  separate passphrase. Reopening requires the passphrase again; it does not
  require retyping the mnemonic each time.
- Keep the session passphrase and coherent viewing identity in native memory
  only. Derive spending material briefly for each authorized operation and erase
  it immediately afterward. Do not save this wallet as another persistent signer
  account or overwrite the base vault.
- Locking, closing or backgrounding the app ends the hidden session and retires
  its secrets. Background retirement follows the existing native-memory security
  floor. Subsequent actions must not reuse the previous passphrase or derived keys.

### Base wallet and derivation

The base wallet uses 24 English BIP39 words and an empty passphrase. A selected
passphrase context derives from that same mnemonic without changing its stored
record. Empty BIP39 passphrases remain valid in the Rust derivation and base-wallet
vectors, but the native hidden-wallet opening UI requires both passphrase
inputs to contain at least one character before authentication. It does not trim
input, so a whitespace-only passphrase remains valid under the existing policy.

Use standard mnemonic/passphrase seed derivation. BIP39 specifies
UTF-8 NFKD normalization and derives a valid seed for every passphrase; a typo
therefore cannot be treated as a reliably detectable password error. See the
[BIP39 specification](https://bips.dev/39/). The native profile accepts at most
256 raw UTF-8 bytes and 1,024 normalized bytes. Reject invalid encoding and
over-limit input; never trim, case-fold, truncate or replace invalid characters.
Compare the two inputs after the same NFKD normalization.

### Custody and privacy constraints

- Native input, derivation and secret ownership must retain the existing direct
  JNI/C ABI boundary. No passphrase or derived spending seed/key enters Dart,
  platform channel serialization, QR, logs, diagnostics, clipboard, backups or storage.
  Do not persist a passphrase verifier, wallet-presence marker or hidden-account
  fingerprint on the signer. Memory-only permits shorter per-operation key
  lifetimes; it is not a reason to cache spending keys for the whole session.
- Session-open authentication is not reusable signing authorization.
  After each immutable transaction review, freshly retrieve the protected base
  vault, combine it natively with the session passphrase, derive/sign briefly and
  retire derived spending material. Consented account export, review and address
  verification use only the coherent derived viewing context, without another
  protected read or authentication. Preserve the base vault's record and commitment.
  Independently bind review, signing, account export and address verification to
  the derived context, account, network and exact session. A QR request cannot
  select a passphrase or switch contexts.
- Before context replacement, lock, background retirement or removal completes, revoke presentation,
  drain accepted native work, zeroize owned secret buffers and suppress stale
  callbacks. The opening attempt has one original 120-second deadline. An
  already opened context has no elapsed-active timeout; lock or actual
  background entry ends it. Neither authentication retries nor context changes
  may refresh an operation's deadline.
  Process termination cannot depend on a final lifecycle callback for cleanup.
- No silent fallback to the base wallet after a typo, expired session or failed
  authentication. Recovery requires both the mnemonic and the same passphrase;
  the app cannot recover a forgotten passphrase or infer intent from balance.
- Distinguish signer non-persistence from companion storage. Deliberate pairing
  may give Vizor durable watch-only data; this does not provide hidden existence,
  unlinkability or a guarantee against a compromised OS. Perfect memory erasure
  is not claimed.

### Decided authentication boundary

The base wallet retains credential prompts at cold launch and post-approval
signing; recovery-word viewing remains separate. Account QR reveal uses the active
viewing context after explicit consent, without a protected read or new prompt.
Deliberately opening a passphrase wallet adds one explicit OS device-credential
authentication. That protected read retrieves the existing mnemonic material,
applies standard BIP39 mnemonic/passphrase derivation, and installs only a
coherent native viewing identity. Erase base and derived spending seeds before
publishing review readiness. Do not transform an already-derived BIP39 seed as
an alternative derivation.

Review and address checking use that viewing identity without authentication or
another protected read. Signing approval requires a fresh protected read bound
to the exact active context, account, network and request. One approved independent
bundle has one such read, not one per child. Account sharing is bound to that
viewing context and its explicit consent, not to reusable credential authorization.
A context-open credential result cannot authorize signing or replace consent.

Actual background entry or locking ends the hidden session: revoke presentation,
drain accepted work, erase the session passphrase and viewing identity, and reject
late results. The temporary inactive transition caused by the operation's own
OS credential sheet does not end the session. Reopening requires the passphrase
and a new deliberate context-open authentication. No spending material is cached
between these operations, and failed or mistyped openings never silently select
the base wallet.

Security exposes Open a passphrase wallet or Close passphrase wallet. Home and
the signing-account row use the fixed local label Passphrase wallet (Account 0);
the base wallet's saved account name is not edited or copied into hidden-wallet
metadata. An unavailable native context shows Wallet unavailable and disables
viewing actions until a keyless check confirms the selected context. Closing
the context restores the retained base viewing identity without another warm
entry prompt. Account QR consent still discloses durable watch-only access in
the receiving wallet app; signer non-persistence does not erase that copy.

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

Status: native ownership, mixing and Android/iOS creation controls are implemented
on the isolated post-MVP feature branch. Complete assembled app acceptance and
physical entropy/protection evidence remain separate gates. Implementation does
not establish entropy quality on a device.

Offer this from a secondary action on wallet creation. Keep the ordinary creation
flow available. Accept physical six-sided dice rolls through native controls for
digits 1 through 6, with a count and undo; do not use an IME or simulated dice.
Require 50 to 256 rolls. Reject the sequence if any face occurs more than 30%
of the time; exactly 30% is allowed. Compare integer counts as
`face_count * 10 > roll_count * 3`, using checked arithmetic. This rejection
cannot certify randomness, and 50 rolls are not a claim of 256 bits of
independently supplied entropy.

The native flow previews the 24 starting words in four six-word pages, clears
that preview before roll entry, and retains only an authoritative count in the
platform UI. Undo and face entry update that count without moving the viewport
or replacing the focused control. Short or biased sequences remain editable
below the limit. A biased 256-roll sequence leaves only cancellation available.
Dice preview, roll entry, final backup display and confirmation editing are
untimed while the exact pending draft remains active. Interaction does not mint
or refresh protected-work authority. The actual final Protect action creates an
authoritative platform ticket capped at 300 seconds; Rust separately starts a
fresh subordinate confirming clock capped at 300 seconds when that pending
draft is admitted to confirmation. The Rust clock cannot extend the platform
ticket, and existing base-install, credential-handoff and cleanup limits may end
work sooner. Ordinary creation and restoration use the same untimed-input and
finite-final-action contract. Explicit cancellation and lifecycle/capture
retirement still discard the pending or in-flight draft.
Both ordinary and dice creation record the same created origin and month,
without a dice flag or additional secret metadata.

Mix the rolls with fresh OS CSPRNG entropy; never replace the OS source or relax
the native RNG-backend guard. Show the pre-mixing base locally before the rolls
are mixed, and provide offline recomputation. The decided 32-byte, 24-word
master-wallet derivation follows Coldcard firmware commit
`f28e1b267dd61bbe5f0844edcd6dbd7fc28ba5b3` exactly:

```text
user   = SHA256(b"CC\x01D" || ASCII(rolls))
mix    = b"CC\x01SMD" || base_raw_32_bytes || user
result = SHA256(SHA256(mix))
```

`base_raw_32_bytes` means fresh raw OS entropy, not Base32-encoded text. The
domain uses master purpose `M` and dice method `D`; no space separates byte
`0x01` from `S`. Encode the final 32 bytes as 24 English BIP39 words. There is no
dice-only, temporary-purpose, 12-word or raw-roll-hash alternative mode.

The pinned sources are
[seed.py](https://github.com/Coldcard/firmware/blob/f28e1b267dd61bbe5f0844edcd6dbd7fc28ba5b3/shared/seed.py)
and [verify_seed_mix.py](https://github.com/Coldcard/firmware/blob/f28e1b267dd61bbe5f0844edcd6dbd7fc28ba5b3/docs/verify_seed_mix.py).
Their SHA-256 values are respectively
`0fd3bd9b8211339de9ed674a186c19a2d7162248881e73001273fa5a70837395`
and `53ea42d33954aa3a63143af74e3b9ebc29438b5aa7b6b4d0ad58d3e57347075e`.
The standalone verifier checks roll length and characters; firmware supplies
the additional distribution rejection. The Vault must enforce both.

Public synthetic reference inputs and outputs are in
[`fixtures/user-entropy/coldcard-vectors.json`](../fixtures/user-entropy/coldcard-vectors.json).
For each vector, run the exact pinned verifier with `python3 verify_seed_mix.py`,
enter `base_bip39_words`, select `d`, enter `rolls_ascii`, and select `24`.
Use neither `--tmp` nor `--codex32`. Compare its printed hex with
`result_entropy_hex` and its numbered words with `result_bip39_words`. These
public test values must never fund a wallet. Real base values and rolls remain
inside the offline native boundary; this public recomputation exercise does not
authorize exporting them to a connected computer.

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
