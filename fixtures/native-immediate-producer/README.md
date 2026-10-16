# Native Immediate producer corpus

This directory preserves the public, synthetic-funds output of the real Vizor
Companion Immediate migration producer at commit
`553d0ca83db427fc1612ae3ed02d67581d89934c` (tree
`807f06f77722ada3366ed0774b7027036f094eb2`). The producer used the public
BIP39 zero-entropy 24-word account and synthetic compact-block funding. No real
wallet material or funds are present.

`INDEX.json` is copied byte-for-byte from the producer handoff. Its SHA-256 is
`d1d19a8d8aa2ee65547bf369c5b3225fa15187ae9a03e5acadae8ea7dbaed3e3` and it
indexes the other 21 captured data files (324,703 bytes). This README is local
provenance and is deliberately outside that producer index.

The four accepted cases are Mainnet and Testnet whole-Orchard Immediate
migrations with 3 and 17 inputs. Each request uses the existing single-spend
kind 2 and response kind 3. The retained original, compact request, response,
reduced review diagnostic, and final transaction are immutable producer
outputs. Proof bytes and binding signatures are randomized, so verification
recreates fresh proofs from the captured original and response and compares
transaction effects rather than requiring byte-identical final transactions.

The captured signing review proves the transaction shape: every required input
is Orchard, the single positive output is owned Ironwood, external payment is
zero, and external debit equals the fee. It does not encode the online wallet's
"all currently spendable Orchard notes" selection intent. That remains a
Companion-native owner and UI fact, not an authority inferred by the offline
signer.
