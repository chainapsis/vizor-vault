#ifndef HAZE_MOBILE_H
#define HAZE_MOBILE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct HazeMobileBuffer {
  uint8_t *data;
  size_t len;
} HazeMobileBuffer;

HazeMobileBuffer haze_mobile_call(const uint8_t *input, size_t len);
void haze_mobile_free(HazeMobileBuffer buffer);

/* Direct native custody only. These values never cross a Flutter channel. */
typedef struct HazeNativeToken {
  uint8_t bytes[32];
} HazeNativeToken;

typedef struct HazeNativeBinding {
  HazeNativeToken handle;
  uint8_t request_digest[32];
  uint8_t review_hash[32];
  uint8_t effect_hash[32];
} HazeNativeBinding;

/* Disjoint complete independent-transaction batch binding. There is no
 * synthetic parent request digest or effect hash. */
typedef struct HazeNativeBatchBinding {
  HazeNativeToken handle;
  uint8_t batch_digest[32];
  uint8_t review_hash[32];
} HazeNativeBatchBinding;

/* One immutable linked funding/payment pair, with a distinct native entry. */
typedef struct HazeNativeLinkedTexBinding {
  HazeNativeToken handle;
  uint8_t linked_digest[32];
  uint8_t review_hash[32];
} HazeNativeLinkedTexBinding;

/* Status: 0 ok, 1 invalid input, 2 invalid handle, 3 binding mismatch,
 * 4 pending, 5 expired, 6 invalid lease, 7 unavailable, 8 operation failed,
 * 9 internal, 10 response limit. Failure outputs are empty/zero. */
typedef struct HazeNativeLeaseResult {
  uint32_t status;
  HazeNativeToken lease;
} HazeNativeLeaseResult;

typedef struct HazeNativeFinishResult {
  uint32_t status;
  HazeMobileBuffer response;
} HazeNativeFinishResult;

HazeNativeLeaseResult haze_native_begin(HazeNativeBinding binding);
HazeNativeLeaseResult haze_native_begin_independent_batch(
    HazeNativeBatchBinding binding);
HazeNativeLeaseResult haze_native_begin_linked_tex(
    HazeNativeLinkedTexBinding binding);
uint32_t haze_native_status(HazeNativeToken lease);
/* Exact originating request handle, never an authentication lease. */
uint32_t haze_native_cancel_handle(HazeNativeToken handle);
/* Terminal reason: 1 cancellation, 2 denied, 3 unavailable. Also discards the
 * exact completed-response lease; it cannot authorize or re-sign anything. */
uint32_t haze_native_abort(HazeNativeToken lease, uint32_t reason);
/* Borrowed canonical protected vault payload, exactly 80 bytes. No raw seed.
 * Caller clears its plaintext after
 * return. Success is canonical response CBOR; free with haze_mobile_free. */
HazeNativeFinishResult haze_native_finish(HazeNativeToken lease,
                                        const uint8_t *input, size_t len);

typedef struct HazeNativeDisplayResult {
  uint32_t status;
  HazeMobileBuffer display;
} HazeNativeDisplayResult;
/* Exact completed lease and canonical response CBOR, borrowed, at most 1536
 * bytes. No signing or key access. Success returns bounded QR-matrix JSON;
 * free display once with haze_mobile_free and erase caller-owned CBOR.
 * Wrong input/lease/hash preserves ownership. Post-admission failure aborts
 * only this lease; repeated rendering cannot restart signing or presentation. */
HazeNativeDisplayResult haze_native_render_response(HazeNativeToken lease,
                                                   const uint8_t *input, size_t len);

/* Native recovery UI only. Draft lifetime is 300 seconds from create/restore;
 * reset/background clears it. Words never cross a Flutter channel. */
HazeNativeFinishResult haze_vault_dictionary(void); /* 2048 public words + LF */
HazeNativeLeaseResult haze_vault_create(void);
/* Exactly 24 big-endian u16 English word indices: 48 borrowed secret bytes. */
HazeNativeLeaseResult haze_vault_restore(const uint8_t *input, size_t len);
HazeNativeFinishResult haze_vault_words(HazeNativeToken token); /* 48 secret bytes */
HazeNativeFinishResult haze_vault_challenge(HazeNativeToken token); /* 3 positions */
/* Three big-endian u16 answers; consumes the matching draft even on a wrong
 * answer. Success returns the 80-byte SECRET plaintext to protect atomically.
 * Free every output with haze_mobile_free and clear native caller copies. */
HazeNativeFinishResult haze_vault_confirm(HazeNativeToken token,
                                        const uint8_t *input, size_t len);
uint32_t haze_vault_abort(HazeNativeToken token);
/* Explicit viewing-key disclosure after protected retrieval; canonical CBOR.
 * The native caller supplies exactly 80 bytes and clears its own plaintext. */
HazeNativeFinishResult haze_vault_export(const uint8_t *input, size_t len);
/* Separate private viewing extension, derived from the same protected seed.
 * Requires a deliberate protected reveal; ordinary export bytes stay exact. */
HazeNativeFinishResult haze_vault_export_tex_extension(const uint8_t *input, size_t len);
uint32_t haze_vault_validate(const uint8_t *input, size_t len);

/* Native-only phrase viewing, distinct from draft/signing capabilities.
 * Begin is keyless. Fresh protected retrieval is the platform caller's duty.
 * The exact owner is consumed once, with an original 120-second deadline. */
typedef struct HazePhraseBeginResult {
  uint32_t status;
  HazeNativeToken handle;
} HazePhraseBeginResult;
HazePhraseBeginResult haze_phrase_reveal_begin(void);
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
uint32_t haze_vault_reveal_phrase(HazeNativeToken handle,
    const uint8_t *payload, size_t payload_len, uint8_t *output, size_t output_len);

/* Viewing only: distinct from a draft token or signing authorization lease.
 * Consumes no transaction and exposes no account or protected payload bytes.
 * Native callers must transfer custody resources without resetting the adopted
 * scan, or verify exact-handle cancellation on a failed/late handoff. */
typedef struct HazeVaultScanResult {
  uint32_t status;
  HazeNativeToken handle;
} HazeVaultScanResult;
HazeVaultScanResult haze_vault_begin_review_scan(const uint8_t *input, size_t len);
/* Separate bounded 2..4-recipient authority. It shares the immutable owner and
 * v1 wire binding, but is not reachable through the ordinary Flutter route. */
HazeVaultScanResult haze_vault_begin_multiple_recipient_review_scan(
    const uint8_t *input, size_t len);
/* Fixed Orchard+Ironwood mixed-pool v1 authority. Uses the ordinary three-hash
 * binding shape but retains a disjoint profile through review and approval. */
HazeVaultScanResult haze_vault_begin_mixed_pool_review_scan(
    const uint8_t *input, size_t len);
/* Closed funding/payment pair. The account and TEX extension are derived
 * together from the same freshly retrieved protected native payload. */
HazeVaultScanResult haze_vault_begin_linked_tex_review_scan(
    const uint8_t *input, size_t len);
/* Separate bounded 2..4 independent-transaction batch authority. */
HazeVaultScanResult haze_vault_begin_independent_batch_review_scan(
    const uint8_t *input, size_t len);

/* Plain canonical Testnet Orchard-only UA, 1..128 bytes; no URI/normalization.
 * Begin reserves camera ownership without key access. Candidate validation is
 * stateless. Verification consumes the exact address handle once after fresh
 * protected retrieval; it cannot authorize spending. Cancel with the exact
 * originating handle. The original 120-second deadline is never renewed. */
HazeVaultScanResult haze_address_scan_begin(void);
uint32_t haze_address_validate_candidate(const uint8_t *input, size_t len);
typedef struct HazeAddressVerificationResult {
  uint32_t status;
  uint32_t ownership; /* 1 external, 2 internal/change, 3 not owned */
  uint32_t address_len;
  uint8_t canonical_address[128];
} HazeAddressVerificationResult;
/* Failure fields and unused address tail are zero. A successful not-owned
 * result is not a verified receive address. Internal ownership is distinct.
 * Invalid inputs rejected before claim leave the owner intact. Every platform
 * terminal path must cancel this exact handle and confirm status 0, 2 or 5;
 * unknown cleanup is a sticky custody fault, never a generic reset fallback.
 * Both borrowed inputs remain unchanged for this call; erase native protected
 * bytes and owned result copies after use. No UFVK/diversifier index is returned. */
HazeAddressVerificationResult haze_vault_verify_address(HazeNativeToken handle,
    const uint8_t *payload, size_t payload_len,
    const uint8_t *address, size_t address_len);

#ifdef __cplusplus
}
#endif

#endif
