# API Reference

These are the parts of the SDK that a wallet uses. For full signatures and comments, build the documentation from your checkout:

```bash
cargo doc --locked --no-deps -p vault-protocol -p vault-core --open
```

## `vault_protocol`

### Messages

| Item | Purpose |
| --- | --- |
| `Message` | One decoded message: an account, a request or a response |
| `Message::decode_for_kind(kind, bytes)` | Decode a complete message, for example from a file |
| `Message::encode`, `encode_sensitive` | Encode it. The second erases its buffer and is required for Sapling keys. |
| `MessageKind` | `Account` (1), `RoundRequest` (4), `RoundResponse` (5) or `Unknown` |
| `frame_kind(bytes)` | Identify a scanned frame without validating it |
| `Error` | Every decoding, encoding and scanning error |

### Accounts

| Item | Purpose |
| --- | --- |
| `AccountExport` | Decoded account fields |
| `AccountCommitment` | Identifies an account on one network |
| `SeedFingerprint` | ZIP 32 fingerprint for key paths |
| `NetworkId` | `Mainnet` (1) or `Testnet` (2) |
| `pq_keys::AccountPqKeys` | Post-quantum key with `binding_digest` and `binding_signature` |

`AccountExport` values compare equal when the network, index, viewing key and commitment match. The name, fingerprint and post-quantum key are ignored.

### Requests and responses

| Item | Purpose |
| --- | --- |
| `SigningRequest::new` | One transaction in a request |
| `signing_round::SigningRoundRequestChild::new` | Gives that transaction its position |
| `signing_round::SigningRoundRequest` | The whole request: `new`, `encode`, `decode` |
| `signing_round::SigningRoundResponse` | The whole response: `children`, `sapling_proof_keys`, `encode_sensitive` |
| `RequestId`, `logical_manifest::LogicalOperationId` | 32-byte random identifiers |
| `ActionSignature` | One signature, with its `pool` and `action_index` |
| `PoolId` | `Transparent`, `Sapling`, `Orchard`, `Ironwood` or `QuantumSafe` |
| `ScopedSaplingProofKey` | Sapling proof key. Erased when dropped. |

### QR codes

| Item | Purpose |
| --- | --- |
| `QrFrameEncoder::for_signing_round_request` | Split a request into frames |
| `QrFrameEncoder::fragment_count` | Number of original frames |
| `QrFrameEncoder::frame_with_sequence(n)` | Frame `n`, from 1. Numbers above the count are repair frames. |
| `QrFrameEncoder::packing`, `with_packing` | Read or reduce the shards in each frame |
| `QrReassembler::new_for`, `new_untimed_for` | Collect frames of one kind |
| `signing_round::SigningRoundResponseReassembler::for_pending_untimed` | Collect the response to a prepared request |

### Limits

Size limits are constants at the root of the crate and in `signing_limits`. Use them instead of copying numbers from this guide. The sample's `tests/book_limits.rs` lists every limit quoted here.

## `vault_core`

### Accounts

| Item | Purpose |
| --- | --- |
| `signing_account::SigningAccountContext::from_account_export` | Validate an account and prepare it for signing checks |
| `signing_account::SigningAccountContext::account_context` | The viewing keys inside it |
| `AccountContext::orchard_receive_address` | Derive a receiving address |
| `AccountContext::transparent_account_pubkey` | Account key for checking a post-quantum signature |

### Signing rounds

These are in `signing_round_verification`.

| Item | Purpose |
| --- | --- |
| `prepare_request` | Validate a request with Vault's rules |
| `SigningRoundLimits::for_signing_request` | The limits Vault uses |
| `PreparedCustodyFreeRound` | A validated request, waiting for its response |
| `PreparedCustodyFreeRound::review`, `member_reviews` | Totals for the round, and details of each transaction |
| `PreparedCustodyFreeRound::requires_bonsai` | Whether to expect post-quantum signatures |
| `PreparedCustodyFreeRound::response_projection` | Expected response size |
| `PreparedCustodyFreeRound::verify_response` | Verify the response and return `VerifiedCustodyFreeRound` |
| `SigningRoundPrepareError`, `SigningRoundVerificationError` | Reasons for failure |

Related items elsewhere in the crate are `SupportedConsensusBranch::from_pczt`, which reads the network upgrade from a PCZT, and `spend::SpendPolicy::provisional_exact`, which sets the rules for it. `spend::SpendReview` holds the details of one payment.

### Addresses

These are in `address_check`.

| Item | Purpose |
| --- | --- |
| `recognize_address` | Read an address's type and network |
| `verify_address` | Check whether an address belongs to the account |
| `verify_address_with_prepared_pq` | The same, for an account with a known post-quantum address |
| `AddressVerdict` | The results listed in [Address Verification](address-verification.md#what-the-phone-can-tell) |

## Not for wallets

Some public functions exist for the signer itself and need the seed, such as `bonsai::sign_coin_member` and `bonsai::prove_own_keys`. A wallet integration never has a seed and should not call them.
