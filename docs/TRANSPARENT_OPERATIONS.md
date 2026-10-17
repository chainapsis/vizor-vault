# Transparent signing operations

## Scope

The transparent operation profile covers a P2PKH spend of this same account, a bounded
parent/child pair, and shielding funds held by a normal or ephemeral transparent
address. TEX is an optional recipient source restriction within this profile;
it does not define the transaction topology.

The online companion retains the original proposal and PCZTs. It uses Vizor's
existing proposal, shielding and SDK PCZT creation paths. The offline signer
does not select coins, synchronize, generate proofs, finalize or broadcast.

The initial payment surface accepts one final external recipient. Shielding
requires positive owned shielded outputs and no external recipient. Arbitrary
P2SH inputs, foreign inputs, custom scripts, Sapling spends and a partially
authorized group are unsupported. An unsupported shape fails before signing.
The linked companion producer initially accepts P2PKH recipients; a P2SH
recipient fails before proposal adoption rather than bypassing the two-step
policy.

## One account and one Connect scan

The account remains the default shielded account zero. A transparent input or an
intermediate transparent output is a request shape on that account, not another
account type. The existing kind-9 account pairing envelope is the only Connect
QR. It contains the kind-9 base account export, its policy-enabled Sapling
review context and the transparent P2PKH component in the base UFVK. There is
no kind 14, second account QR, pool choice or format choice.

The kind-9 base export contains the exact canonical ZIP-316 UFVK with one
Orchard FVK and one 65-byte P2PKH account public key. Its account commitment is
computed over that complete UFVK. Vizor imports that key on the same account
UUID and can derive and track the account's public receiving, change and refund
addresses. Its default receive address remains shielded. The native Vault
derives both UFVK components from the same freshly retrieved seed. They are
Vault-selected public viewing information, not a host-supplied ownership
assertion. Standalone kind-1 account export and the kind-6 linked-TEX extension
keep their existing shapes and roles.

The canonical kind-9 CBOR always has exactly four elements:

```text
[version, 9, nested_kind_1_bytes, null | sapling_review_context]
```

The earlier five-element draft with a separate transparent component is
rejected. It has no compatibility decoder or migration path.

The operation context commitment is SHA-256 over the ASCII domain
`zcash-offline-signer/account-operation-context/v1`, a zero byte and the complete
canonical kind-9 Connect envelope. There is no independently paired transparent
account identity. Fresh native signing independently checks derived keys against
all public components. Public account material remains private wallet data.

Before shipping, Connect must explain that this public viewing information lets
Vizor create and track account zero's external, change and ephemeral transparent
addresses and follow their public-chain payments and refunds. It also lets Vizor
link those public addresses to this shielded account. It reveals neither the
recovery phrase nor spending keys and is not privacy-neutral.

The companion accepts only the current four-element Connect payload. A stale
five-element draft is not upgraded in place; the user reconnects the account
with the current QR. It must not create another account or send the user to a
separate transparent pairing path. Keys and fingerprints remain off product
screens.

## Request and response

Kind 15 binds the ordered original signer PCZTs and the exact dependency edge:

```text
[version, 15, operation_id, network, account_commitment, context_commitment,
 [[member_request_id, pczt_bytes], ...],
 null | [parent_output_index, child_input_index],
 null | tex_recipient, operation_digest]
```

One member has no edge. Two members have exactly one edge from member zero to
member one. Member identities are unique. The optional TEX string is bounded at
the codec layer; the semantic validator checks its network, checksum, exact
output script and transparent-only source. It cannot override a transaction
effect or turn a regular recipient into a trusted label.

The operation digest is SHA-256 over the domain
`zcash-offline-signer/transparent-operation-request/v1`, a zero byte and the
canonical CBOR sequence after the kind through the optional TEX string.

Kind 16 is one complete response:

```text
[version, 16, operation_id, account_commitment, context_commitment,
 operation_digest, review_hash, [member_kind_3_response_bytes, ...]]
```

Each member response binds its actual request digest, schema-3 review hash and
exact signature locations. A transparent `ActionSignature` uses pool
`Transparent` and canonical compact ECDSA `(r,s)` bytes, 64 bytes total. The
online companion converts this to DER only when applying it to the retained
original PCZT. It uses the bound original input's sighash type; the response
cannot select another sighash or key.

The envelope has one or two members, at most 64 signatures in total and at most
64 KiB of combined signer PCZT bytes. Existing action, review-item and allocation
budgets apply to the complete group as well as each member. The existing 12-frame, 192-KiB native display budget also applies: the synthetic 64-signature two-member response measures 13 frames and is rejected. The signature-count ceiling does not guarantee that a shape fits the response transport. These are software
bounds, not physical QR throughput claims.

## Validation and authorization

Every transparent input must have exactly one canonical account-zero BIP-44
derivation, with the paired ZIP-32 seed fingerprint, supported network coin type
and scope 0, 1 or 2. The signer derives and compares the compressed public key
and P2PKH script. It verifies the outpoint, value and per-input sighash and
accepts only `SIGHASH_ALL`. Existing signatures, custom scripts, preimages and
unrecognized input metadata are rejected. Duplicate outpoints are rejected
within and across members.

Change classification requires verified ownership metadata. An owned scope-zero
address remains a recipient rather than becoming change. An output without
derivation metadata is not assumed to be owned. For a linked temporary output,
the verified child input supplies the independent ownership check: the actual
parent effect txid, output index, amount and script must exactly match the
child's reviewed input. Only that bound intermediate value is excluded from the
group's recipient and change totals. The child spends it completely, with no
additional funding input or second dependency.

Each member reuses the common commitment, output recovery, amount, network,
consensus branch and ZIP-317 fee validation. Schema 3 appends explicit reviewed
transparent outpoints and input sighashes to the common review encoding and
uses the separate `zcash-offline-signer/spend-review/v3` hash domain. Existing
schema-2 canonical bytes and hash domain remain unchanged.

The complete review hash uses
`zcash-offline-signer/transparent-operation-review/v1`, a zero byte, the operation
digest, context commitment, one-byte member count and each ordered member review
hash. Native authorization is bound to that digest and review hash. Fresh
protected retrieval, one-use completion, cancellation, background retirement,
deadlines and exact response display acknowledgement use the common native
session owner. No member response is released on a partial signing failure.

## Product review

The native projection uses profile `transparent_operation_v1`. Dart receives
only an opaque handle, operation digest, review hash and verified review fields.
Keys and raw PCZT/CBOR remain native.

Payments use the shared Vizor order: Amount, To, Message when present and one Tx fee. A linked pair
shows the final recipient amount and the sum of both fees. Intermediate funds
are never counted as a second payment. Technical input and linking details are
collapsed under Details for support.

Shielding uses Amount to shield, the account's shielded balance as destination
and one fee. Total leaving the account is the fee alone. Normal and returned
ephemeral funds use this same verified internal-movement presentation.

## Companion completion

Before accepting a response, the online companion checks every group and member
binding and the complete ordered signature set against its retained originals.
The signer view must exactly reproduce the SDK's compact signer redaction of
those originals, including its recoverable memo transformation. Each signature
is applied to the original PCZT and cryptographically
verified there. A proven copy may add only proofs; extraction must verify all
proofs and spend authorizations without changing either transaction's effects.

The companion checkpoints the complete signed operation before submission. It
submits a linked parent before its child and records partial network outcomes
without claiming atomic broadcast. Returned ephemeral funds are discovered by
Vizor's existing transparent recovery and shielding paths; the signer makes no
network query or balance-discovery claim.

Submission and recovery retain the existing database identity, account binding,
operation digest, ordered effects and proposal owner. Every retained original,
proof copy and signed copy must have the same corresponding effect. Reads,
result writes and acknowledgement use the retained database rather than
reopening a replacement at the same path. Acknowledgement removes the complete
group and releases its exact proposal owner in one transaction.

A partial result never becomes a successful payment. A mined parent with an
expired child requires explicit negative status evidence at or beyond the
child's expiry; a compact scan alone cannot prove a transparent transaction
absent. An accepted parent followed by a rejected child is distinct from a
whole-operation rejection. Uncertain dispatch or local persistence keeps the
group available for reconciliation instead of enabling a replacement send.
