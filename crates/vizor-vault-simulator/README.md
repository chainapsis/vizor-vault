# Vault simulator v2

Use public synthetic fixtures only. The host creates temporary custody storage.
It accepts no real seed or passcode. Keep addresses, review data and frames out
of logs. Run one process per device and restart after a terminal reply.

- `vault-sim stdio` reads one JSON object per line and writes one reply.
- `vault-sim serve --listen 127.0.0.1:0 --port-file <new-path>` writes the
  bound port. POST one JSON object to `/command` with the numeric Host and port,
  Content-Type application/json and Content-Length. Read the event even on HTTP 200.

Both transports require `v: 2` and consecutive `seq` numbers starting at 1.

```json
{"v":2,"seq":1,"op":"open","account":"base","pq_keys":false,"network":"mainnet"}
{"v":2,"seq":2,"op":"switch_network","network":"testnet"}
{"v":2,"seq":3,"op":"verify_address","payload":"<synthetic address>"}
{"v":2,"seq":4,"op":"close"}
```

Omitting network on open selects Testnet. Accounts are base, pass-a, pass-a-nfd
and pass-b. Switch only while idle and use the new ready.account_commitment
for subsequent requests. Mobile owns switch authorization and admission.

## One-time receive check

An idle verify_address runs a fresh address-only scan and retires the result
before replying. The address_verified event echoes the exact address and
returns the mobile ABI verdict, address_kind, active_network, detected_network,
receiver_mask, unsupported_mask, orchard_state, sapling_state, transparent_state
and search_limit. Mainnet is 1 and Testnet is 2 in this result.

Only verdict 1 means owned receive. Preserve 2 change, 3 mixed ownership,
4 foreign, 5 inconclusive, 6 partial, 7 mixed mismatch, 8 unsupported,
9 wrong network and 10 unavailable network. Transparent and TEX searches are
bounded. Only the prepared PQ receive address gets the PQ ownership mask.
Malformed inputs can produce a terminal refusal.

Request account QR frames with `{"v":2,"seq":2,"op":"account_qr","density":0}`
after opening the account. The simulator replies with `account_ready`.
Use the next sequence number for each command. For `next`, set `render` to
`bytes`, `png` or `both`. Optional `density` overrides the current cycle
(0 for primary). Optional `slot` selects a zero-based index in that cycle.
Use `done` to retire the account display and return to idle.

## Signing rounds

Send one frame per `feed` command. Its JSON field `frame` is an array of
integers from 0 to 255 and contains the exact Protobuf bytes read from the QR.
Each frame is at most 1,568 bytes. To test Reed-Solomon recovery, omit a
primary frame, reorder or duplicate others and continue with repair frames.
The progress event reports unique and expected shard counts. `cancel`
retires the current state and ends the session, even during a partial scan.
The reviewed event includes the original review_json string
(parse it as JSON), purpose (payment or voting_delegation) and binding.
Use review to read it again, reject to return to idle, or approve with the
observed binding. Read response_ready.frame_count primary slots using next
with `render` set to `bytes`, `png` or `both`. The simulator reads the actual
mobile QR grid. It returns the decoded byte array in `frame`, the Base64
image in `png`, or both fields.
Use redisplay to restart the response or done to retire it and return to idle.

Terminal refused replies (exit 10) carry stage, code policy and the specific
status, including NetworkMismatch, BindingMismatch, UnsupportedRequest,
ResourceLimit and InvalidInput. Handle error separately for invalid control
commands, bad session state and simulator failures.
