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

/* Current native-selected protocol network: mainnet = 1, testnet = 2. */
uint32_t seal_signer_network(void);
/* Direct native custody only. These values never cross a Flutter channel. */
typedef struct SealNativeToken {
  uint8_t bytes[32];
} SealNativeToken;

/* One process defaults to Mainnet. Switching never changes QR NetworkId bytes. */
typedef struct SealNetworkStateResult {
  uint32_t status;
  uint32_t network;
  uint64_t epoch;
} SealNetworkStateResult;
typedef struct SealNetworkSwitchResult {
  uint32_t status;
  SealNativeToken token;
  uint32_t requires_read;
} SealNetworkSwitchResult;
SealNetworkStateResult seal_network_state(void);
/* Native platform only, after confirmed empty custody and complete cleanup. */
uint32_t seal_network_wallet_removed(void);
uint32_t seal_network_bind_current(const uint8_t *generation, size_t len);
SealNetworkSwitchResult seal_network_switch_begin(
    uint32_t target, const uint8_t *generation, size_t len);
uint32_t seal_network_switch_prepare(
    SealNativeToken token, const uint8_t *payload, size_t len);
uint32_t seal_network_switch_commit(SealNativeToken token);
uint32_t seal_network_switch_cancel(SealNativeToken token);
/* Exact native route after keyless preflight: 0 unknown, 1 shared spend,
 * 2 linked TEX, 3 general transparent operation.
 * The token is an owned handle/lease, never inferred by byte size. */
uint32_t seal_request_profile(SealNativeToken token);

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

/* Distinct linked-pair authority, even though its size equals the batch binding. */
typedef struct SealNativeLinkedTexBinding {
  SealNativeToken handle;
  uint8_t linked_digest[32];
  uint8_t review_hash[32];
} SealNativeLinkedTexBinding;

/* General one- or two-transaction transparent-operation binding. */
typedef struct SealNativeTransparentOperationBinding {
  SealNativeToken handle;
  uint8_t operation_digest[32];
  uint8_t review_hash[32];
} SealNativeTransparentOperationBinding;

/* Status: 0 ok, 1 invalid input, 2 invalid handle, 3 binding mismatch,
 * 4 pending, 5 expired, 6 invalid lease, 7 unavailable, 8 operation failed,
 * 9 internal, 10 response limit, 11 selected transaction network mismatch,
 * 13 scan/preflight resource limit (the matched scan owner is discarded),
 * 14 process viewing identity unavailable, 15 stale viewing generation/install,
 * 16 passphrase entries differ after standard NFKD normalization,
 * 17 fewer than 50 physical dice rolls, 18 a dice face exceeds 30 percent,
 * 19 unsupported Sapling spend or output (the matched scan owner is discarded),
 * 20 NU7 expiry precedes network activation (no signing authority is granted).
 * 11 describes request/selection mismatch, never corrupt custody.
 * Failure outputs are empty/zero. */
typedef struct SealNativeLeaseResult {
  uint32_t status;
  SealNativeToken lease;
} SealNativeLeaseResult;

/* Authoritative process policy for newly admitted QR exchanges. Kinds:
 * 1 timed, 2 untimed. Revision starts at 1 and changes only when the kind
 * changes. Existing exchanges retain their captured lifetime. */
typedef struct SealQrLifetimePolicyResult {
  uint32_t status;
  uint32_t lifetime_kind;
  uint64_t revision;
} SealQrLifetimePolicyResult;
SealQrLifetimePolicyResult seal_qr_lifetime_policy(void);
SealQrLifetimePolicyResult seal_qr_lifetime_policy_set(uint32_t lifetime_kind);

typedef struct SealQrLifetimeLeaseResult {
  uint32_t status;
  SealNativeToken lease;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
} SealQrLifetimeLeaseResult;

typedef struct SealNativeFinishResult {
  uint32_t status;
  SealMobileBuffer response;
} SealNativeFinishResult;

SealNativeLeaseResult seal_native_begin(SealNativeBinding binding);
SealNativeLeaseResult seal_native_begin_independent_batch(
    SealNativeBatchBinding binding);
SealNativeLeaseResult seal_native_begin_linked_tex(SealNativeLinkedTexBinding binding);
SealNativeLeaseResult seal_native_begin_transparent_operation(
    SealNativeTransparentOperationBinding binding);
/* Complete keyless capture must be stopped and acknowledged first. Reviews use
 * the process viewing identity and perform no protected read. */
SealNativeFinishResult seal_vault_linked_tex_review(SealNativeToken handle);
/* General transparent-input, linked-pair and return-shielding review. The
 * complete kind-15 capture must be stopped and acknowledged first. */
SealNativeFinishResult seal_vault_transparent_operation_review(
    SealNativeToken handle);
uint32_t seal_native_status(SealNativeToken lease);
typedef struct SealNativeRollbackResult {
  uint32_t status;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
} SealNativeRollbackResult;
/* Recovers the exact reviewed request only while this lease still owns the
 * authorizing phase. The lease is consumed and cannot be reused. */
SealNativeRollbackResult seal_native_rollback(SealNativeToken lease);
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
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
} SealNativeDisplayResult;
/* Exact completed lease and canonical response CBOR, borrowed. Legacy profiles
 * remain capped at 1536 bytes; profile 3 alone permits 8192 bytes. No signing
 * or key access. Success returns bounded QR-matrix JSON; free display once
 * with seal_mobile_free and erase caller-owned CBOR.
 * Wrong input/lease/hash preserves ownership. Post-admission failure aborts
 * only this lease; repeated rendering cannot restart signing or presentation. */
SealNativeDisplayResult seal_native_render_response(SealNativeToken lease,
                                                   const uint8_t *input, size_t len);

/* Closed native signing-round intake. Admission creates the scan capability in
 * Rust with explicit native policy and limits; this ABI exposes no defaults. */
typedef struct SealRoundScanResult {
  uint32_t status;
  SealNativeToken scan;
  uint32_t unique_fragments;
  uint32_t expected_fragments;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
  uint32_t frame_state; /* 0 ordinary begin, 1 incomplete, 2 duplicate, 3 request ready, 4 final replay-or-replacement begin */
} SealRoundScanResult;

typedef struct SealRoundScanStatusResult {
  uint32_t status;
  uint32_t phase; /* 1 collecting, 2 receiving, 3 camera stop, 4 hidden ack, 5 preparing */
  uint32_t unique_fragments;
  uint32_t expected_fragments;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
} SealRoundScanStatusResult;

typedef struct SealRoundHiddenResult {
  uint32_t status;
  SealNativeToken hidden;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
} SealRoundHiddenResult;

typedef struct SealRoundResponseHandle {
  SealNativeToken display;
  SealNativeToken acknowledgement;
} SealRoundResponseHandle;

typedef struct SealRoundHiddenAcknowledgeResult {
  uint32_t status;
  uint32_t outcome; /* 1 reviewed, 2 replay, 3 reviewed replacement */
  SealNativeToken review;
  SealNativeToken request_retire;
  SealNativeToken terminal_cancel;
  SealRoundResponseHandle response;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
} SealRoundHiddenAcknowledgeResult;

typedef struct SealRoundReviewResult {
  uint32_t status;
  SealNativeToken review;
  uint8_t review_binding[32];
  SealMobileBuffer review_json;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
} SealRoundReviewResult;

typedef struct SealRoundLeaseResult {
  uint32_t status;
  SealNativeToken lease;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
} SealRoundLeaseResult;

typedef struct SealRoundResponseResult {
  uint32_t status;
  SealRoundResponseHandle response;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
} SealRoundResponseResult;

typedef struct SealRoundDisplayResult {
  uint32_t status;
  SealMobileBuffer response_json;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
} SealRoundDisplayResult;

typedef struct SealRoundDeliveryResult {
  uint32_t status;
  uint32_t delivery_state; /* 4 lost */
} SealRoundDeliveryResult;

SealRoundScanResult seal_vault_round_scan_begin(void);
SealRoundScanResult seal_round_scan_frame(SealNativeToken scan,
    const uint8_t *fragment, size_t len);
SealRoundScanStatusResult seal_round_scan_status(SealNativeToken scan);
SealRoundHiddenResult seal_round_camera_stopped(SealNativeToken scan);
SealRoundHiddenAcknowledgeResult seal_round_acknowledge_hidden(SealNativeToken hidden);
uint32_t seal_round_cancel_intake(SealNativeToken scan);
SealRoundReviewResult seal_vault_round_review(SealNativeToken review);
SealRoundLeaseResult seal_round_approve(SealNativeToken review,
                                        const uint8_t *observed_binding,
                                        size_t observed_len);
SealNativeRollbackResult seal_round_rollback(SealNativeToken lease);
SealRoundResponseResult seal_vault_round_finish(SealNativeToken lease,
                                                const uint8_t *protected_record,
                                                size_t len);
SealRoundDisplayResult seal_round_redisplay(SealRoundResponseHandle response);
SealRoundDeliveryResult seal_round_mark_delivery_lost(SealRoundResponseHandle response);
uint32_t seal_round_conceal_request(SealNativeToken request_retire);
uint32_t seal_round_terminal_cancel(SealNativeToken terminal_cancel);

/* Schema-2 single-transaction path. Scanning is keyless. A complete kind-2
 * message is structurally preflighted before the platform stops and hides the
 * camera, acknowledges that transition, and verifies the review using only
 * the current process viewing identity. Fresh protected retrieval follows
 * approval only. No account, seed, PCZT or blind hash crosses a Flutter
 * channel. Scan, review, signing authentication and response each have
 * separate bounded lifetimes. */
typedef struct SealSpendScanResult {
  uint32_t status;
  SealNativeToken handle;
  uint32_t unique_fragments;
  uint32_t expected_fragments;
} SealSpendScanResult;

typedef struct SealSpendBinding {
  SealNativeToken handle;
  uint8_t request_id[32];
  uint8_t request_digest[32];
  uint8_t account_commitment[32];
  uint8_t review_hash[32];
  uint8_t effect_hash[32];
  uint8_t shielded_sighash[32];
} SealSpendBinding;

typedef struct SealSpendReviewResult {
  uint32_t status;
  SealSpendBinding binding;
  SealMobileBuffer review_json;
} SealSpendReviewResult;

typedef struct SealSpendPhaseResult {
  uint32_t status;
  uint32_t phase;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
} SealSpendPhaseResult;

SealSpendScanResult seal_spend_scan_begin(void);
SealSpendScanResult seal_spend_scan_frame(SealNativeToken handle,
    const uint8_t *fragment, size_t len);
/* Exact active handle before approval, or exact lease after approval. Phases:
 * 0 none, 1 scanning, 2 awaiting camera stop, 3 awaiting review,
 * 4 review authentication, 5 review, 6 signing authentication, 7 signing,
 * 8 response. Remaining time is monotonic-deadline based and never renews a
 * phase. */
SealSpendPhaseResult seal_spend_phase(SealNativeToken handle_or_lease);
/* Call only after the platform has stopped and hidden the camera. */
uint32_t seal_spend_camera_stopped(SealNativeToken handle);
/* Uses only the process viewing identity. Success returns bounded, strict
 * schema-2 JSON and its complete immutable native binding. */
SealSpendReviewResult seal_vault_spend_review(SealNativeToken handle);
/* Deliberate approval starts a consumed operation. Finish requires another
 * fresh protected retrieval and returns only canonical wire-v1 response CBOR. */
SealNativeLeaseResult seal_spend_begin(SealSpendBinding binding);
SealNativeRollbackResult seal_spend_rollback(SealNativeToken lease);
SealNativeFinishResult seal_vault_spend_finish(SealNativeToken lease,
    const uint8_t *payload, size_t len);
SealNativeDisplayResult seal_spend_render_response(SealNativeToken lease,
    const uint8_t *input, size_t len);
uint32_t seal_spend_status(SealNativeToken lease);
uint32_t seal_spend_abort(SealNativeToken lease);

/* Native recovery UI only. Draft lifetime is 300 seconds from create/restore;
 * reset/background clears it. Words never cross a Flutter channel. */
SealNativeFinishResult seal_vault_dictionary(void); /* 2048 public words + LF */
SealNativeLeaseResult seal_vault_create(void);
/* Optional physical-dice creation. The same token and original 300-second
 * deadline continue into the ordinary backup-confirmation flow. */
SealNativeLeaseResult seal_vault_create_dice(void);
/* The raw 32-byte OS base represented reversibly as exactly 24 big-endian
 * BIP39 word indices (48 secret bytes). These are pre-mix recomputation words,
 * not the final wallet backup. */
SealNativeFinishResult seal_vault_dice_base_words(SealNativeToken token);
typedef struct SealDiceMutationResult {
  uint32_t status;
  uint16_t count;
  uint16_t reserved;
} SealDiceMutationResult;
SealDiceMutationResult seal_vault_dice_append(SealNativeToken token,
    uint32_t face);
SealDiceMutationResult seal_vault_dice_undo(SealNativeToken token);
/* Status 17 and 18 leave the same draft editable. Success transitions the
 * same token to the ordinary backup draft without renewing its deadline. */
uint32_t seal_vault_dice_finish(SealNativeToken token);
/* Exactly 24 big-endian u16 English word indices: 48 borrowed secret bytes. */
SealNativeLeaseResult seal_vault_restore(const uint8_t *input, size_t len);
/* Completes only the exact checksum-validated restore draft. Success returns
 * the same 80-byte SECRET plaintext as backup confirmation. */
SealNativeFinishResult seal_vault_complete_restore(SealNativeToken token);
SealNativeFinishResult seal_vault_words(SealNativeToken token); /* 48 secret bytes */
SealNativeFinishResult seal_vault_challenge(SealNativeToken token); /* 3 positions */
/* Three big-endian u16 answers; consumes the matching creation draft even on
 * a wrong answer. Restored drafts use seal_vault_complete_restore instead.
 * Success returns the 80-byte SECRET plaintext to protect atomically.
 * Free every output with seal_mobile_free and clear native caller copies. */
SealNativeFinishResult seal_vault_confirm(SealNativeToken token,
                                        const uint8_t *input, size_t len);
uint32_t seal_vault_abort(SealNativeToken token);
/* Explicit selected-context account disclosure. Kinds are canonical protocol
 * kinds: 1 account, 6 TEX extension, 9 pairing envelope. Begin binds the kind,
 * exact 32-byte UI intent, selected viewing generation and one original
 * 120-second deadline, native network epoch and viewing identity. Finish
 * reconstructs canonical CBOR from that viewing-only claim; it accepts no seed,
 * protected record or passphrase. No unavailable-context fallback exists. */
SealQrLifetimeLeaseResult seal_vault_export_begin(uint32_t kind,
    const uint8_t *intent, size_t intent_len);
SealNativeFinishResult seal_vault_export_finish(SealNativeToken lease);
uint32_t seal_vault_export_cancel(SealNativeToken lease);
/* Separate public renderer for a completed kind-6 disclosure. */
SealNativeDisplayResult seal_vault_render_tex_account_extension(
    const uint8_t *input, size_t len);
/* Native QR renderer for the exact kind-9 bytes; returns bounded metadata and
 * modules without publishing the pairing CBOR through the Dart channel. */
SealNativeDisplayResult seal_vault_render_pairing_context(
    const uint8_t *input, size_t len);
/* Validate the complete canonical Mainnet custody record. Noncanonical
 * record domains fail; request-network checks are separate. */
uint32_t seal_vault_validate(const uint8_t *input, size_t len);
/* Validate canonical custody before native-selected network derivation:
 * 0 valid, 1 invalid. Grants no request or signing authority. */
uint32_t seal_vault_network_status(const uint8_t *input, size_t len);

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

/* Process viewing identity installation. Prepare derives and stages viewing
 * data but never publishes it. The platform clears protected plaintext and
 * releases its storage owner before commit makes the identity available. */
typedef struct SealViewingInstallResult {
  uint32_t status;
  SealNativeToken install;
} SealViewingInstallResult;
SealViewingInstallResult seal_viewing_install_begin(void);
uint32_t seal_vault_viewing_install_prepare(SealNativeToken install,
    const uint8_t *payload, size_t len);
uint32_t seal_viewing_install_commit(SealNativeToken install);
uint32_t seal_viewing_install_cancel(SealNativeToken install);
uint32_t seal_viewing_invalidate(void);
uint32_t seal_viewing_status(void);

/* Native-only ephemeral BIP39 passphrase viewing context. The two UTF-8
 * entries are NFKD-normalized and compared inside Rust. Prepare consumes the
 * authenticated custody material before staging only viewing identity.
 * Commit keeps the installed base identity for background restoration. */
typedef struct SealPassphraseContextBeginResult {
  uint32_t status;
  SealNativeToken context;
} SealPassphraseContextBeginResult;
typedef struct SealPassphraseContextCloseResult {
  uint32_t status;
  SealNativeToken close;
} SealPassphraseContextCloseResult;
typedef struct SealPassphraseContextStateResult {
  uint32_t status;
  uint32_t kind; /* 0 unavailable, 1 base, 2 passphrase-derived */
} SealPassphraseContextStateResult;
SealPassphraseContextBeginResult seal_passphrase_context_begin(void);
uint32_t seal_passphrase_context_submit(SealNativeToken context,
    const uint8_t *first, size_t first_len,
    const uint8_t *confirmation, size_t confirmation_len);
uint32_t seal_vault_passphrase_context_prepare(SealNativeToken context,
    const uint8_t *payload, size_t len);
uint32_t seal_passphrase_context_commit(SealNativeToken context);
/* Cancel only a pending open; preserve any current base-wallet request.
 * Close is global lock/background cleanup: revoke the selected hidden context
 * (or pending open), cancel the current request, then drain authorization and
 * viewing claims before close_commit reports success. */
uint32_t seal_passphrase_context_cancel(SealNativeToken context);
SealPassphraseContextCloseResult seal_passphrase_context_close_begin(void);
uint32_t seal_passphrase_context_close_commit(SealNativeToken close);
SealPassphraseContextStateResult seal_passphrase_context_status(void);

/* Viewing only: distinct from a draft token or signing authorization lease.
 * These calls use the installed process identity and perform no protected read. */
typedef struct SealVaultScanResult {
  uint32_t status;
  SealNativeToken handle;
  uint32_t lifetime_kind;
  uint32_t remaining_ms;
} SealVaultScanResult;
SealVaultScanResult seal_vault_begin_review_scan(void);
/* Separate bounded 2..4-recipient authority. It shares the immutable owner and
 * v1 wire binding, but is not reachable through the ordinary Flutter route. */
SealVaultScanResult seal_vault_begin_multiple_recipient_review_scan(
    void);
/* Separate bounded 2..4 independent-transaction batch authority. */
SealVaultScanResult seal_vault_begin_independent_batch_review_scan(
    void);

/* Closed selected-network linked funding/payment pair. */
SealVaultScanResult seal_vault_begin_linked_tex_review_scan(
    void);

/* Plain canonical selected-network Orchard-only UA, 1..128 bytes; no URI/normalization.
 * Begin reserves camera ownership without key access. Candidate validation is
 * stateless. Verification consumes the exact address handle once using the
 * installed viewing identity; it cannot authorize spending. Cancel with the exact
 * originating handle. The original 120-second deadline is never renewed. */
SealQrLifetimeLeaseResult seal_address_scan_begin(void);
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
 * The borrowed address remains unchanged for this call; erase owned result
 * copies after use. No UFVK/diversifier index is returned. */
SealAddressVerificationResult seal_vault_verify_address(SealNativeToken handle,
    const uint8_t *address, size_t address_len);

#ifdef __cplusplus
}
#endif

#endif
