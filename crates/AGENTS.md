# Rust implementation rules

Applies to every crate under `crates/`. Inherit the repository's
[root instructions](../AGENTS.md). The existing
[security contract](../docs/SECURITY.md), the [QR contract](../docs/QR_TRANSPORT.md)
and the verification rules in the root instructions remain authoritative.
These rules guide authorized changes; they do not authorize a refactor,
dependency update, protocol change or broader key access.

1. **Use the pinned tools and local patterns.** Follow the repository's Rust
   toolchain, rustfmt and Clippy configuration. Apply these rules to new or
   changed handwritten code; keep unrelated formatting and renaming out of the
   diff. Do not add lint allowances just to make a new warning disappear.

2. **Make ownership visible.** Prefer `&str`, `&[T]` and borrowed domain types
   when the callee only reads data. Move owned values when ownership actually
   transfers. For a deep copy, identify its consumer and lifetime; borrowing
   should not require a more complicated or less reliable ownership design.

3. **Treat secret copies as security decisions.** Use the existing zeroizing
   owners for sensitive buffers, including early returns and cancellation.
   Check the underlying key type's cleanup behavior; ordinary `Drop` alone is
   not evidence of erasure. Review `Copy`, `Clone`, `Debug` and serialization
   implementations on sensitive types individually. Zeroizing one buffer does
   not erase its other copies or guarantee deletion against a compromised OS.

4. **Bound derivation reuse by the existing authorization.** Any secret key
   reuse must preserve the current owner, authentication, account, network and
   retirement boundaries. A speed improvement does not justify extending
   secret lifetime or adding a process-wide secret cache. Distinguish public
   viewing-data caches from secret caches and measure optimization claims.

5. **Express the actual domain.** Use named fields and domain types where
   positional arguments, flags or aliases can confuse identity, units or
   state. Keep construction-time validation and closed protocol matches.
   Do not add `Default`, `#[non_exhaustive]` or a wildcard success path to bypass
   required validation. Preserve wire representations and upstream contracts.

6. **Keep failures typed and private.** Untrusted QR/PCZT input and expected
   operational failures return the established `Result`/error types. Match
   values directly rather than check-then-unwrap. Reserve `expect` for justified
   internal invariants with non-sensitive context; tests may assert and unwrap.
   Panic recovery is not input validation. Errors, assertions and logs must
   follow the existing private-wallet-data restrictions.

7. **Make unsafe boundaries auditable.** Prefer safe code. Where raw native
   buffers require unsafe code, keep it separate from transaction policy.
   Document the caller's `# Safety` obligations and each block's `SAFETY:`
   argument: validity, length, alignment, ownership, lifetime and exact release
   as applicable. Preserve paired allocation/free and zeroization contracts.
   FFI `catch_unwind` is only a last-resort guard when unwinding is enabled;
   it cannot replace validation or establish successful cleanup.

8. **Preserve concurrency semantics.** Use `Arc` or another shared owner when
   asynchronous work actually needs it. Keep operation serialization, lock
   ordering, cancellation fences, committed-work drain and stale-callback
   rejection intact. Handle poison through the existing fail-closed/cleanup
   contract; never resume signing from uncertain state merely to keep running.
   When both are needed, lock Viewing before Session. Validate/sign and destroy
   detached payloads outside owner locks. A drain claim releases its count only
   after payload, authorization and identity drop; preserve sticky accounting
   faults and exact closing-marker matching through retirement escalation.

9. **Use the smallest useful abstraction.** Start with concrete functions and
   existing types. Add traits, generics, macros or crates for an actual caller
   or boundary. Preserve Cargo's current layout and feature separation; do not
   introduce a miniature framework to organize one implementation. Generated
   interfaces and vendored upstream code follow their existing update process.

10. **Verify the changed boundary.** Follow the root verification rules:
    formatting, affected-crate static checks and focused tests, then the required
    signer/native/protocol checks for the change. Preserve the independent
    signer and host-prover feature graphs; a workspace-wide all-features run is
    not a substitute. Build into your own worktree's `target/`, as
    `scripts/verify.sh` does, not a target directory shared with another
    task. Documentation-only work needs link, scope and diff checks, not a
    native rebuild. Report unrun checks and keep host evidence separate from
    physical acceptance.

## Source map

- `vault-core/`: custody-free transaction validation, immutable reviews and
  response verification. `vault-store/`: custody, storage, native authorization
  and secret signing. Store depends on core; core never depends on store.
  `vault-protocol/`: bounded QR framing and request/response binding.
- `vault-mobile/src/lib.rs`: C ABI entry points and the process-wide
  `SessionOwner`. `viewing_api.rs` owns `VIEWING`, selection and cleanup.
- `vault-mobile/src/round_api.rs`: shared round types, runtime, ledger and guards.
  Its `round_api/` children separate intake, signing, response and retirement.
- `vault-mobile/src/viewing_api/`: base installation, temporary passphrase
  contexts, network activation and wallet selection under the shared owner.
- `vault-test-host/`: synthetic producers, proving, finalization and response
  verification. Keep its dependencies out of the mobile signer.

## Test placement

Keep private unit tests in their owning module, either inline or in a
`#[cfg(test)]` child such as `round_api/tests.rs` or `viewing_api/tests.rs`.
Use each crate's top-level `tests/` for integration tests of its public interface.
Do not widen production visibility merely to relocate a private unit test.

References: [official Rust style](https://doc.rust-lang.org/style-guide/),
[Rust API Guidelines](https://rust-lang.github.io/api-guidelines/) and selected
[Google Rust design guidance](https://google.github.io/styleguide/rustguide.html).
Google's Chromium/Fuchsia build-layout and runtime restrictions do not apply
here; project security, dependency and ABI contracts take precedence.
