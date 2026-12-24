# QR Transport

A message is usually too large for one QR code. The SDK splits it into frames, and each frame becomes one QR code in a repeating animation. The receiver can start anywhere, scan in any order, and miss some codes.

## Frames and shards

The encoder cuts a message into **shards** of equal size. For a message of *K* shards it creates another *K* repair shards, and any *K* different shards are enough to rebuild the message. One frame carries one, two or four shards.

You do not need to handle shards yourself. They matter for one thing: progress. The counts in a receive status are shards, not QR codes, so show `unique_fragments / expected_fragments` as a percentage and do not label it as a number of codes.

| Limit | Value |
| --- | --- |
| Message data in one frame | 1,536 bytes |
| Whole frame | 1,568 bytes |
| Account message | 2,048 bytes |
| Request message | 131,072 bytes |
| Response message | 57,570 bytes, or 131,072 with post-quantum signatures |

## Show a request

```rust,ignore
{{#include ../../examples/companion-wallet/src/transport.rs:frame_cycle}}
```

`bytes_per_qr` is the largest amount of message data you want in one code. Smaller codes are easier to scan and take longer to play. Vizor Wallet uses 420 bytes on phones and 882 on desktop screens, which are good starting points.

If the phone struggles, offer smaller codes. `with_packing` splits the same frames further without starting over, so the phone keeps what it has already scanned. It works only when the encoder put two shards in each frame, so check `packing()` before you show the option. Choosing a different `bytes_per_qr` instead begins a new session, and the phone must rescan from the start.

When you draw each code:

- Encode the frame as a single **byte-mode** segment. Do not convert it to text, hex or Base64.
- Use dark modules on a light background with a quiet zone, in dark mode too.
- Keep the screen awake and bright while the animation runs.
- Repeat the full cycle until the user moves on.

Vault plays its own responses at about six codes per second.

## Receive frames

| Reassembler | Accepts |
| --- | --- |
| `QrReassembler::new_for(MessageKind::Account)` | Accounts |
| `SigningRoundResponseReassembler::for_pending_untimed(..)` | Responses to one prepared request |
| `SigningRoundRequestReassembler` | Requests. Vault uses it, and so can your tests. |

Rules that apply to all of them:

- **Pass a steady clock.** The second argument is time since you created the scanner, from a monotonic clock such as `Instant`. Time that goes backwards is an error.
- **An error ends the session.** Everything collected so far is discarded. The same object can start again with the next frame.
- **Duplicates are normal.** A camera sees each code several times. Ignore `Duplicate` and keep scanning.
- **Repeated scans use up a budget.** Every frame you pass in counts, duplicates included. Skip a frame that is identical to the previous one before you call `receive`.
- **Choose a timeout.** `new()` and `new_for(..)` give up 120 seconds after the first frame. The `untimed` versions wait until the user cancels.

Your scanner will also see unrelated QR codes. Call `vault_protocol::frame_kind(bytes)` first and ignore anything that is `Unknown`, so that a stray code does not end the session.

## Writing your own implementation

If you cannot use the Rust SDK, the wire format is defined in `crates/vault-protocol/PROTOCOL.md`, with schemas in `src/frame.proto` and `src/protobuf/body.proto`. It is a strict subset of Protobuf: fields must be in order, integers must use the shortest form, and unknown fields are refused. Check that your Protobuf library can meet all three before you rely on it. `examples/src/protocol` holds a TypeScript version used by the demo.
