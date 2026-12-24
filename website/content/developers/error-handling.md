# Error Handling

Your wallet can detect failures at four stages.

| Where | What it means | What to do |
| --- | --- | --- |
| While scanning | The code is damaged, unrelated or incomplete | Keep the camera open, or start a new scan |
| While pairing | The account is not usable | Stop and explain. Save nothing. |
| Before showing a request | Vault would refuse this transaction | Change the transaction |
| After scanning a response | The signatures cannot be trusted | Discard the response and scan again |

A refusal on the phone sends no response. Keep a way to cancel the scan.

## Refusals on the phone

There is no "refused" message. When Vault declines a request, or the user does, the phone shows a reason and your wallet receives nothing. Plan the screen for this:

- Always offer **Cancel** next to the request animation.
- Do not treat silence as failure. The user may take minutes to review.
- Ask what the phone says. These are common reasons:

| The phone says | Likely cause |
| --- | --- |
| "This vault can't sign this request." | Another vault or account is open |
| "This request is for Zcash …" | The phone and the request use different networks |
| "One-time addresses are off" | The transaction spends from a one-time address and that setting is off |
| "Check for a Vizor Vault update" | The request uses a newer format |
| "This request expires too early" | The expiry height is below the network upgrade |

These texts can change between versions, so do not match on them.

A request that passed `prepare` in your wallet can still be refused for the first four reasons.

## Scanning errors

After any error from `receive`, the session is empty and the user has to scan the whole animation again. The sample groups the SDK's errors by what the wallet should do:

```rust,ignore
{{#include ../../examples/companion-wallet/src/lib.rs:transport_errors}}
```

| Error | Cause |
| --- | --- |
| `UnsupportedRequest` | Not a Vault frame, or a different kind of message |
| `InvalidQrFrame` | Damaged or invalid frame |
| `MixedSession` | Frames from two different messages |
| `SessionTimedOut` | More than 120 seconds with a timed scanner |
| `IngestAttemptLimit`, `CumulativeByteLimit` | Too many frames in one session. Skip repeated frames. |
| `ClockWentBackwards` | The time you passed in decreased |

## Request errors

`prepare_request` returns a `SigningRoundPrepareError`. It says which rule failed, but not which input or output:

```rust,ignore
{{#include ../../examples/companion-wallet/src/signing.rs:refusal}}
```

| Error | What to check |
| --- | --- |
| `Binding` | Check the account, seed fingerprint and review binding. |
| `InvalidTransaction(error)` | Inspect the nested `SpendError` during development. The sample's original PCZT fails with `MissingData(Memo)`. Send the compact signer view for that fixture. |
| `Validation` | Check the voting request. Voting is outside this guide. |

Keep transaction details out of logs. For a single payment you can also call `SigningAccountContext::validate_member` while developing.

## Response errors

`verify_response` consumes the prepared request, even when it fails. Prepare the request again before another attempt.

| Error | Cause |
| --- | --- |
| `Protocol` | Not a valid response for this kind of request |
| `Binding` | For a different request, account or review |
| `Coordinates` | A signature is missing or in the wrong place |
| `Signature` | A signature is not valid |
| `ResourceLimit` | A size limit was exceeded |

`Binding` usually means that the phone is still showing an older response. Ask the user to close it and scan the current request. If the same response fails with `Signature` twice, stop and create a new request.

## If your app closes halfway

Before you show a request, securely save it with the original PCZT and mark its inputs as in use. Then a restart cannot spend them twice. The phone may have signed even if you never saw the response, so do not assume that an interrupted round was refused. Release the inputs only when the user cancels, and remember that a response scanned later is still valid until the transaction expires.
