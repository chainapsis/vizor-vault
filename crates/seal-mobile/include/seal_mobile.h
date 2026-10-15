#ifndef SEAL_MOBILE_H
#define SEAL_MOBILE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SealMobileBuffer {
  uint8_t *data;
  size_t len;
} SealMobileBuffer;

SealMobileBuffer seal_mobile_call(const uint8_t *input, size_t len);
void seal_mobile_free(SealMobileBuffer buffer);

/* Direct native custody only. These values never cross a Flutter channel. */
typedef struct SealNativeToken {
  uint8_t bytes[32];
} SealNativeToken;

typedef struct SealNativeBinding {
  SealNativeToken handle;
  uint8_t request_digest[32];
  uint8_t review_hash[32];
  uint8_t effect_hash[32];
} SealNativeBinding;

/* Disjoint complete independent-transaction batch binding. There is no
 * synthetic parent request digest or effect hash. */
typedef struct SealNativeBatchBinding {
  SealNativeToken handle;
  uint8_t batch_digest[32];
  uint8_t review_hash[32];
} SealNativeBatchBinding;

/* Status: 0 ok, 1 invalid input, 2 invalid handle, 3 binding mismatch,
 * 4 pending, 5 expired, 6 invalid lease, 7 unavailable, 8 operation failed,
 * 9 internal, 10 response limit. Failure outputs are empty/zero. */
typedef struct SealNativeLeaseResult {
  uint32_t status;
  SealNativeToken lease;
} SealNativeLeaseResult;

typedef struct SealNativeFinishResult {
  uint32_t status;
  SealMobileBuffer response;
} SealNativeFinishResult;

SealNativeLeaseResult seal_native_begin(SealNativeBinding binding);
SealNativeLeaseResult seal_native_begin_independent_batch(
    SealNativeBatchBinding binding);
uint32_t seal_native_status(SealNativeToken lease);
/* Exact originating request handle, never an authentication lease. */
uint32_t seal_native_cancel_handle(SealNativeToken handle);
/* Terminal reason: 1 cancellation, 2 denied, 3 unavailable. Also discards the
 * exact completed-response lease; it cannot authorize or re-sign anything. */
uint32_t seal_native_abort(SealNativeToken lease, uint32_t reason);
/* Borrowed canonical protected vault payload, exactly 80 bytes. No raw seed.
 * Caller clears its plaintext after
 * return. Success is canonical response CBOR; free with seal_mobile_free. */
SealNativeFinishResult seal_native_finish(SealNativeToken lease,
                                        const uint8_t *input, size_t len);

typedef struct SealNativeDisplayResult {
  uint32_t status;
  SealMobileBuffer display;
} SealNativeDisplayResult;
/* Exact completed lease and canonical response CBOR, borrowed, at most 1536
 * bytes. No signing or key access. Success returns bounded QR-matrix JSON;
 * free display once with seal_mobile_free and erase caller-owned CBOR.
 * Wrong input/lease/hash preserves ownership. Post-admission failure aborts
 * only this lease; repeated rendering cannot restart signing or presentation. */
SealNativeDisplayResult seal_native_render_response(SealNativeToken lease,
                                                   const uint8_t *input, size_t len);

/* Native recovery UI only. Draft lifetime is 300 seconds from create/restore;
 * reset/background clears it. Words never cross a Flutter channel. */
SealNativeFinishResult seal_vault_dictionary(void); /* 2048 public words + LF */
SealNativeLeaseResult seal_vault_create(void);
/* Exactly 24 big-endian u16 English word indices: 48 borrowed secret bytes. */
SealNativeLeaseResult seal_vault_restore(const uint8_t *input, size_t len);
SealNativeFinishResult seal_vault_words(SealNativeToken token); /* 48 secret bytes */
SealNativeFinishResult seal_vault_challenge(SealNativeToken token); /* 3 positions */
/* Three big-endian u16 answers; consumes the matching draft even on a wrong
 * answer. Success returns the 80-byte SECRET plaintext to protect atomically.
 * Free every output with seal_mobile_free and clear native caller copies. */
SealNativeFinishResult seal_vault_confirm(SealNativeToken token,
                                        const uint8_t *input, size_t len);
uint32_t seal_vault_abort(SealNativeToken token);
/* Explicit viewing-key disclosure after protected retrieval; canonical CBOR.
 * The native caller supplies exactly 80 bytes and clears its own plaintext. */
SealNativeFinishResult seal_vault_export(const uint8_t *input, size_t len);
uint32_t seal_vault_validate(const uint8_t *input, size_t len);

/* Native-only phrase viewing, distinct from draft/signing capabilities.
 * Begin is keyless. Fresh protected retrieval is the platform caller's duty.
 * The exact owner is consumed once, with an original 120-second deadline. */
typedef struct SealPhraseBeginResult {
  uint32_t status;
  SealNativeToken handle;
} SealPhraseBeginResult;
SealPhraseBeginResult seal_phrase_reveal_begin(void);
/* Caller-owned output avoids returning a secret struct by value. Success writes
 * exactly 24 big-endian u16 English word indices (each <2048). The 48-byte
 * output is exclusively writable during the call, with no concurrent access,
 * and must not overlap the borrowed 80-byte protected payload.
 * Valid output is zeroed before every failure. Null/wrong-size output is never
 * written. Wrong handle/input size preserves the owner; failure after claim
 * consumes it. No seed, full phrase string, or Flutter/JSON getter is exposed.
 * Erase caller output and protected bytes on every path. The platform must
 * suppress late results, shield and erase displayed words by the original
 * deadline, then confirm exact cancellation with status 0, 2 or 5. Core expiry
 * cannot retract bytes already returned to native memory. */
uint32_t seal_vault_reveal_phrase(SealNativeToken handle,
    const uint8_t *payload, size_t payload_len, uint8_t *output, size_t output_len);

/* Viewing only: distinct from a draft token or signing authorization lease.
 * Consumes no transaction and exposes no account or protected payload bytes.
 * Native callers must transfer custody resources without resetting the adopted
 * scan, or verify exact-handle cancellation on a failed/late handoff. */
typedef struct SealVaultScanResult {
  uint32_t status;
  SealNativeToken handle;
} SealVaultScanResult;
SealVaultScanResult seal_vault_begin_review_scan(const uint8_t *input, size_t len);
/* Separate bounded 2..4-recipient authority. It shares the immutable owner and
 * v1 wire binding, but is not reachable through the ordinary Flutter route. */
SealVaultScanResult seal_vault_begin_multiple_recipient_review_scan(
    const uint8_t *input, size_t len);
/* Fixed Orchard+Ironwood mixed-pool v1 authority. Uses the ordinary three-hash
 * binding shape but retains a disjoint profile through review and approval. */
SealVaultScanResult seal_vault_begin_mixed_pool_review_scan(
    const uint8_t *input, size_t len);
/* Separate bounded 2..4 independent-transaction batch authority. */
SealVaultScanResult seal_vault_begin_independent_batch_review_scan(
    const uint8_t *input, size_t len);

/* Plain canonical Testnet Orchard-only UA, 1..128 bytes; no URI/normalization.
 * Begin reserves camera ownership without key access. Candidate validation is
 * stateless. Verification consumes the exact address handle once after fresh
 * protected retrieval; it cannot authorize spending. Cancel with the exact
 * originating handle. The original 120-second deadline is never renewed. */
SealVaultScanResult seal_address_scan_begin(void);
uint32_t seal_address_validate_candidate(const uint8_t *input, size_t len);
typedef struct SealAddressVerificationResult {
  uint32_t status;
  uint32_t ownership; /* 1 external, 2 internal/change, 3 not owned */
  uint32_t address_len;
  uint8_t canonical_address[128];
} SealAddressVerificationResult;
/* Failure fields and unused address tail are zero. A successful not-owned
 * result is not a verified receive address. Internal ownership is distinct.
 * Invalid inputs rejected before claim leave the owner intact. Every platform
 * terminal path must cancel this exact handle and confirm status 0, 2 or 5;
 * unknown cleanup is a sticky custody fault, never a generic reset fallback.
 * Both borrowed inputs remain unchanged for this call; erase native protected
 * bytes and owned result copies after use. No UFVK/diversifier index is returned. */
SealAddressVerificationResult seal_vault_verify_address(SealNativeToken handle,
    const uint8_t *payload, size_t payload_len,
    const uint8_t *address, size_t address_len);

#ifdef __cplusplus
}
#endif

#endif
