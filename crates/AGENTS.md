# Rust implementation rules

Applies under crates/; inherit the [root instructions](../AGENTS.md).

- Treat each secret copy as a security decision. Use the existing zeroizing
  owners on early return and cancellation, and check the underlying key type's
  cleanup. Review Copy, Clone, Debug and serialization individually; ordinary
  Drop is not erasure of that buffer or its copies.
- Bound derivation reuse by the current owner, authentication, account, network
  and retirement. A speed improvement does not authorize longer secret lifetime
  or a process-wide secret cache. Distinguish public viewing-data caches.
- Keep expected failures typed. Reserve expect for justified internal invariants
  with non-sensitive context. Panic recovery is not input validation.
- Do not add lint allowances to hide a new warning, or Default,
  non_exhaustive or a wildcard success arm to bypass required validation.
- Separate raw-buffer unsafe code from transaction policy. Document each
  caller's # Safety obligations and each block's SAFETY argument: validity,
  length, alignment, ownership, lifetime and exact release as applicable.
  FFI catch_unwind is only a last-resort guard when unwinding is enabled; it
  neither replaces validation nor establishes successful cleanup.
- Preserve serialization, lock order, cancellation fences, stale-callback
  rejection and committed-work drain. Acquire nested owners in
  Gate -> Viewing -> Session -> Draft order;
  standalone paths may take an ordered subset. Validate/sign and destroy
  detached payloads outside owner locks.
  A drain claim releases its count only after payload, authorization and
  identity drop; retain sticky accounting faults and exact closing-marker
  matching through retirement escalation. Handle poison through the existing
  fail-closed cleanup contract.
- Set Zakura and Zcash crate versions only in the root
  [workspace manifest](../Cargo.toml); the comment on its
  `[workspace.dependencies]` table says how to bump them.
- Keep signer and host-prover feature graphs separate. An all-features workspace
  build does not validate that boundary. Use this worktree's target directory.
- Documentation-only work needs link, scope and diff checks, not native rebuilds.

## Test placement

Keep private unit tests in their owning module, inline or in a cfg(test) child.
Use the crate's top-level tests/ for integration tests of its public interface.
Do not widen production visibility merely to move a private unit test.
