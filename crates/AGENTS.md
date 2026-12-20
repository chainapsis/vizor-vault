# Rust implementation rules

Applies under `crates/`; inherits [AGENTS.md](../AGENTS.md).

- **Secrets**: Treat every secret copy as a security decision. Use existing zeroizing owners on early return and cancellation; review `Copy`, `Clone`, `Debug` and serialization individually (`Drop` alone does not erase copies). Bound derivation reuse by owner, auth, account, network and retirement — no process-wide secret caches.
- **Errors & exhaustiveness**: Keep expected failures typed. Reserve `expect` for justified internal invariants with non-sensitive context. Never use `Default`, `non_exhaustive`, wildcard success arms, or lint allowances to bypass validation or warnings.
- **Unsafe & FFI**: Document every `unsafe fn` with `# Safety` and every `unsafe` block with `// SAFETY:` (validity, length, alignment, ownership, lifetime, release). `catch_unwind` is a last-resort FFI guard, not validation or cleanup.
- **Lock order & drain**: Acquire nested owners strictly in `Gate -> Viewing -> Session -> Draft` order (standalone paths may take an ordered subset). Validate, sign and destroy detached payloads outside owner locks. Release drain claims only after payload, authorization and identity drop; retain sticky accounting faults through retirement escalation.
- **Test placement**: Keep private unit tests in their owning module (`#[cfg(test)]`); use top-level `tests/` for public-interface integration tests. Never widen production visibility solely for tests.
