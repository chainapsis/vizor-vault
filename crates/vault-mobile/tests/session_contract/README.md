# Session lifecycle contract

Pins the intended ordering of session events (hidden open/close, Lock, vault
switch, background, foreground, brief pause, screen off, Auto-lock expiry,
late replies) from `session-state-ownership-20261209.md`, so the refactors that
move session state into Rust can be checked against one table.

- `cases.json` is the contract: per case a start state, ordered events, the
  expected result of each event (`expect`) and the expected end state.
- `../session_contract.rs` is the adapter. Its `Driver` runs events through the
  Rust owner, retaining the internal close-begin/commit semantic probes after
  their native ABI was retired. An event or observation it cannot express fails
  the case as unsupported instead of passing. The production transition ABI's
  exact executor, admission, receipt and delivery-failure races are tested in
  `src/viewing_api/session/tests.rs`.

Run: `cargo test -p vault-mobile --test session_contract`
Run the not-yet-possible cases (they fail until their step lands):
`cargo test -p vault-mobile --test session_contract -- --ignored`

## Status of each case

- `passes_today`: runs against current code and passes.
- `fails_today`: runs, and must disagree with current code. The test asserts the
  disagreement, so it turns red when the fix lands; then set `status` to
  `passes_today` and move the id to `pass` in the macro.
- `needs_later_step`: `#[ignore]` with the migration step (1 to 6) whose Rust
  surface it needs. Implement the event or observation in `Driver`
  (`run`/`observe`) when the step lands, then remove `#[ignore]`.

`registry_matches_the_table` fails if `cases.json` and the macro list in
`session_contract.rs` disagree (ids, status, step).

## Vocabulary

Events: `hidden_open`, `hidden_open_begin`, `hidden_open_commit`, `close_begin`,
`close_commit`, `late_close_commit`, `lock`, `switch_begin`, `switch_poll`,
`late_switch_poll` (runnable today); `hold_drain`, `release_drain`,
`background`, `foreground`, `brief_pause`, `screen_off`, `auto_lock_expiry`,
`close_request`, `admit_work`, `drain_failure` (need a later step or a test seam).
`now_ms` and `delay_ms` carry the sleep-inclusive clock and the Auto-lock delay.

Results are `VaultNativeStatus` names. The implemented Lock rule is #290's
exact close-token and viewing-generation receipt: commit remains `Pending`
while that Lock drains, then returns `Ok` for its matching receipt. It does
not introduce a `Superseded` native status. The ordinary r1a/r1c cases exercise
that implemented rule.

End state: `viewing` (available/unavailable) and `hidden` (none/open/transition)
are read from `vault_passphrase_context_status`; `switch_in_flight` probes
`begin_switch`. `selection`, `cover`, `fault`, `pending_work`, generation and
epoch counters are the future snapshot and are unsupported today.

## Known limits

- A slow drain (a held authorization claim) cannot be created through the
  public C ABI. The two cases that need it (`r1a_..._drain_held`,
  `r1b_...`) are ignored until a held-drain test seam exists.
- Auto-lock's direct Rust unit tests exercise its new event/deadline surface.
  This driver still needs the native-effect adapter and later selection/fault
  observations before its combined lifecycle cases can run; ignored cases are
  not evidence that those later transitions passed.
- `owner_decision` on a case marks behaviour the design leaves to the owner
  (explicit Lock with busy custody; what survives a brief pause). Expectations
  there are the design's recommendation, not a settled rule.
- `hidden_is_never_open_while_unavailable_over_random_sequences` is a small
  deterministic version of the design's property test, limited to today's events.
