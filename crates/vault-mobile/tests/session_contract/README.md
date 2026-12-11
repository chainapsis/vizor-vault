# Session lifecycle contract

Checks the session rules in [Security](../../../../docs/SECURITY.md) against the
implemented Rust owners: hidden open/close, managed Lock, wallet switch,
Auto-lock presence/deadlines, private-work retirement, privacy permission and
sticky cleanup faults.

`cases.json` contains each initial state, ordered events, expected status and
final observations. `../session_contract.rs` runs these through the production
Rust APIs. It creates a public synthetic selected wallet, acknowledges its
exact encrypted document in memory and drops the setup material before use.
This is Rust ownership evidence, not OS storage or physical-device evidence.

The lifecycle adapter supplies synthetic OS facts and the native effects of a
real Rust Auto-lock decision: execute managed Lock or close hidden context,
then update the Rust privacy owner. It retains the scheduled timer epoch for
stale-callback cases. Selection, fault, generation and privacy permission are
read from Rust; the adapter does not implement a second policy model. Privacy
permission uses the real Ready protocol with the supplied OS/surface facts and
does not prove pixels or camera callbacks drained.

Private-work cases register synthetic native owners through the real registry.
After a lifecycle/Lock event the adapter reads each exact ticket's Rust
retirement reason and acknowledges its synthetic owner's cleanup. The registry
itself retains retired tickets until that exact acknowledgement. These cases
exercise Rust policy, including busy-work Lock acceptance; they do not execute
the still-incomplete native kind/phase/effect wiring or prove native resource
drain.

Run `cargo test -p vault-mobile --test session_contract`. Supported cases have
`status: passes_today`; ignored cases have `status: ignored` and a specific
missing capability. `registry_matches_the_table` checks IDs, status and ignore
reasons against the independent test registry. Unknown events or observations
fail as unsupported. Process-sticky fault cases execute in separate test
processes, preserving the production contract without a fault-reset API.

## Current contracts

- A close joins the matching Lock receipt and remains pending until its actual
  drain completes. There is no `Superseded` native outcome.
- Each managed Lock advances its existing retirement epoch exactly once.
  Separate, repeated Lock operations each have their own retirement.
- Private-work registration accounts for native cleanup; it does not grant
  wallet-context admission. The session/context owners enforce admission.

## Ignored cases

These three cases are not passing evidence. They remain callable with
`-- --ignored` and fail as unsupported until their missing capability exists.

| Case | Missing capability |
| --- | --- |
| `r1a_lock_between_close_steps_drain_held` | Public ABI cannot retain an authorization claim through a drain |
| `r1b_close_begin_while_lock_drains` | Same held-authorization seam |
| `cover_reads_lock_unconfirmed_while_lock_drains` | Same held-authorization seam |

Actual held-authorization drains, exact receipts, abandoned executors and late
final-fence races are checked with crate-private claims in
`src/viewing_api/session/tests.rs`. Platform-owned private operations remain
covered by their native and Dart tests until their common registry wiring is
complete. An ignored case cannot substitute for those executions.

`hidden_is_never_open_while_unavailable_over_random_sequences` exercises forty
deterministic sequences against the actual owners, checking that an unavailable
viewing context is never reported as an open hidden context.
