# Native Immediate producer corpus

This directory retains public synthetic output from the actual Companion
Immediate producer at `cee14604d3e6ef7855f44a277ce63f9303a1183e`
(tree `222a51431c5614aac3194b7b040978ddb268af40`). All 21 data files are copied
byte for byte from the frozen producer executable: the public zero-entropy
BIP39 account, synthetic compact-block funding, both networks and whole-Orchard
migrations with 3 and 17 inputs. No real keys or funds are present.

INDEX.json is capture metadata assembled from those exact bytes, the clean
source manifest, frozen build receipt and producer execution receipt. It binds
the actual executable and SDK provenance as well as each data file; it is not
a second transaction producer. This README is outside its file index.

Requests use ordinary kind 2 and responses kind 3, with current three-item
Orchard + transparent account pairing. Every required input is Orchard, the
positive output is owned Ironwood, external payment is zero and external debit
is the fee. The offline signer verifies that shape; the Companion owns the
selection of all currently spendable Orchard notes.

Proofs and final binding signatures are randomized. Fresh proof/extraction
must preserve the txid and shape rather than reproduce diagnostic transaction
bytes. Host and app tests do not prove custody, operating-system authentication,
optical QR timing, chain confirmation or Release acceptance.
